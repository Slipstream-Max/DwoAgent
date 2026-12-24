mod client;
mod event;
mod pbbp2;

use std::collections::HashMap;
use std::path::Path;
use std::sync::Arc;
use std::time::Duration;

use anyhow::{Context, Result, bail, ensure};
use async_trait::async_trait;
use dwo_agent_service::{
    ActiveToolCall, ContentBlock, MessageContent, PendingPermission, SessionId, TurnId,
};
use serde::Serialize;
use serde_json::{Value, json};
use tokio::sync::{Mutex, mpsc};
use tokio::time::Instant;
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use self::client::{FeishuClient, QueuedPayload, payload_channel, run_connection, run_ws_once};
#[cfg(test)]
use self::client::{PAYLOAD_BYTES, PAYLOAD_QUEUE_BYTES, handle_ws_data_frame};
pub use self::event::bind_identity;
use self::event::{
    IncomingMedia, IncomingMessage, RecentMessages, feishu_markdown_card, feishu_permission_card,
    image_filename_and_mime, parse_feishu_action, parse_incoming,
};
#[cfg(test)]
use self::pbbp2::{FRAME_METHOD_DATA, assemble_frame};
use crate::core::bridge::{
    ChannelIngress, ConversationId, ConversationTransport, InboundOutcome, LiveStream,
    SelectedSessionState, dispatch_inbound,
};
#[cfg(test)]
use crate::core::command::render_command_help;
use crate::core::gateway::{
    ChannelAdapter, ChannelBinder, ChannelRuntime, ChannelStarter, PreparedChannel,
};
use crate::core::manager::{ChannelState, FeishuSecret, PendingBindStore, PendingLookup};
use crate::core::outbox::DeferredTransport;
use crate::core::permission::{
    PermissionActionStore, PermissionCard, PermissionCardStore, put_card, register_pair,
    remove_group, take_action, take_card,
};
use crate::shared::attachments::save_inbound;
use crate::shared::markdown::{FenceState, balance_fences};
use crate::shared::render::{CHANNEL_TEXT_CHUNK_CHARS, render_permission_request, split_message};
use crate::{
    ChannelBindingProgress, ChannelHost, ChannelKind, ChannelLanguage, ChannelManager,
    ChannelPollParams,
};

// 卡片 JSON 有约 30KB 大小上限，多字节文本按 3 字节/字符留足余量。
const FEISHU_TEXT_CHUNK_CHARS: usize = CHANNEL_TEXT_CHUNK_CHARS;

#[derive(Debug, Clone, Serialize)]
struct FeishuBindStart {
    binding_id: String,
    code: String,
}

struct PendingFeishuBind {
    credentials: FeishuSecret,
    code: String,
    receiver: mpsc::Receiver<QueuedPayload>,
    cancel: CancellationToken,
    task: tokio::task::JoinHandle<Result<(), String>>,
}

impl Drop for PendingFeishuBind {
    fn drop(&mut self) {
        self.cancel.cancel();
        self.task.abort();
    }
}

pub struct FeishuAdapter {
    pending: Arc<PendingBindStore<PendingFeishuBind>>,
}

impl FeishuAdapter {
    pub fn new() -> Self {
        Self {
            pending: Arc::new(PendingBindStore::new()),
        }
    }
}

#[async_trait]
impl ChannelBinder for FeishuAdapter {
    async fn begin_bind(
        &self,
        _host: Arc<dyn ChannelHost>,
        channels: Arc<ChannelManager>,
    ) -> Result<Value> {
        let (app_id, app_secret) = channels.load_feishu_credentials().await?;
        channels
            .ensure_new_account(ChannelKind::Feishu, &app_id, "")
            .await?;
        let credentials = FeishuSecret {
            app_id: Some(app_id.clone()),
            app_secret: Some(app_secret.clone()),
            ..Default::default()
        };
        let client = FeishuClient::new(app_id, app_secret);
        client.validate_credentials().await?;

        let binding_id = format!("binding-{}", Uuid::new_v4());
        let code = Uuid::new_v4().simple().to_string()[..8].to_ascii_uppercase();
        let (handler, receiver) = payload_channel(Some(code.clone()));
        let cancel = CancellationToken::new();
        let task_cancel = cancel.clone();
        let ws_client = client.clone();
        let expires_at = Instant::now() + Duration::from_secs(10 * 60);
        let task = tokio::spawn(async move {
            run_ws_once(&ws_client, &handler, &task_cancel)
                .await
                .map_err(|error| format!("{error:#}"))
        });
        self.pending
            .insert_with_timeout(
                binding_id.clone(),
                PendingFeishuBind {
                    credentials,
                    code: code.clone(),
                    receiver,
                    cancel,
                    task,
                },
                expires_at,
                true,
            )
            .await;
        Ok(serde_json::to_value(FeishuBindStart { binding_id, code })?)
    }

    async fn poll_bind(
        &self,
        _host: Arc<dyn ChannelHost>,
        channels: Arc<ChannelManager>,
        params: ChannelPollParams,
    ) -> Result<ChannelBindingProgress> {
        enum PollStep {
            Confirmed((String, String)),
            Finished,
            Waiting,
        }

        let step = match self
            .pending
            .with_entry_mut(&params.binding_id, |binding| {
                while let Ok(payload) = binding.receiver.try_recv() {
                    if let Some(found) = bind_identity(&payload.data, &binding.code) {
                        return PollStep::Confirmed(found);
                    }
                }
                if binding.task.is_finished() {
                    PollStep::Finished
                } else {
                    PollStep::Waiting
                }
            })
            .await
        {
            PendingLookup::Found(step) => step,
            PendingLookup::Expired | PendingLookup::Missing => {
                return Ok(ChannelBindingProgress::Expired);
            }
        };

        match step {
            PollStep::Confirmed((bound_open_id, bound_chat_id)) => {
                let Some(binding) = self.pending.take(&params.binding_id).await else {
                    return Ok(ChannelBindingProgress::Expired);
                };
                binding.cancel.cancel();
                binding.task.abort();
                let mut secret = binding.credentials.clone();
                secret.bound_open_id = bound_open_id.clone();
                secret.bound_chat_id = bound_chat_id;
                channels.save_feishu(secret).await?;
                if let Err(error) = channels
                    .clear_draft_if_secret(ChannelKind::Feishu, &binding.credentials)
                    .await
                {
                    tracing::warn!(%error, "Feishu bound, but clearing draft credentials failed");
                }
                let channel = channels.summary(ChannelKind::Feishu).await?;
                Ok(ChannelBindingProgress::Confirmed { channel })
            }
            PollStep::Finished => {
                let Some(mut binding) = self.pending.take(&params.binding_id).await else {
                    return Ok(ChannelBindingProgress::Expired);
                };
                let message = match (&mut binding.task).await {
                    Ok(Ok(())) => "Feishu long connection closed".to_string(),
                    Ok(Err(error)) => error,
                    Err(error) => error.to_string(),
                };
                Ok(ChannelBindingProgress::Failed { message })
            }
            PollStep::Waiting => Ok(ChannelBindingProgress::Waiting),
        }
    }

    async fn cancel_bind(&self, binding_id: &str) {
        self.pending.remove(binding_id).await;
    }

    async fn clear_pending_binds(&self) {
        self.pending.clear().await;
    }
}

struct FeishuStarter {
    host: Arc<dyn ChannelHost>,
    api: FeishuApi,
    access: FeishuAccess,
    approvals: Arc<PermissionActionStore>,
    cards: Arc<PermissionCardStore>,
}

pub struct RunningFeishu {
    api: FeishuApi,
    connection_task: tokio::task::JoinHandle<()>,
    message_task: tokio::task::JoinHandle<()>,
    cancel: CancellationToken,
}

#[async_trait]
impl ChannelAdapter for FeishuAdapter {
    async fn prepare(
        &self,
        host: Arc<dyn ChannelHost>,
        channels: Arc<ChannelManager>,
        account_id: &str,
    ) -> Result<PreparedChannel> {
        let (channel_config, state, secret) = channels
            .load_account::<FeishuSecret, ChannelState>(ChannelKind::Feishu, account_id)
            .await?;
        secret.validate()?;
        ensure!(secret.is_bound(), "channels.feishu is not bound yet");
        let (app_id, app_secret) = secret
            .credentials()
            .context("feishu App ID / Secret are not set")?;
        let client = FeishuClient::new(app_id, app_secret);
        client.validate_credentials().await?;

        let (session_state, selected_session_id) =
            SelectedSessionState::new(channels, ChannelKind::Feishu, account_id, state);
        let deferred = session_state.clone();
        let approvals = Arc::new(Mutex::new(HashMap::new()));
        let cards: Arc<PermissionCardStore> = Arc::new(Mutex::new(HashMap::new()));
        let api = FeishuApi {
            client,
            open_id: secret.bound_open_id.clone(),
        };
        let conversation = Arc::new(FeishuConversation {
            streaming: channel_config.streaming,
            api: api.clone(),
            session_state,
            approvals: approvals.clone(),
            cards: cards.clone(),
        });
        let access = FeishuAccess {
            open_id: secret.bound_open_id,
            chat_id: secret.bound_chat_id,
            media_input: true,
        };
        let transport = Arc::new(DeferredTransport::new(conversation, deferred));
        transport.spawn_initial_flush();
        Ok(PreparedChannel {
            conversation: ConversationId::new("feishu", account_id),
            replay_turns: channel_config.replay_turns,
            output_mode: channel_config.output_mode,
            selected_session_id,
            transport,
            starter: Box::new(FeishuStarter {
                host,
                api,
                access,
                approvals,
                cards,
            }),
        })
    }
}

#[async_trait]
impl ChannelStarter for FeishuStarter {
    async fn start(
        self: Box<Self>,
        ingress: Arc<dyn ChannelIngress>,
    ) -> Result<Box<dyn ChannelRuntime>> {
        let (handler, payload_rx) = payload_channel(None);
        let cancel = CancellationToken::new();
        let connection_task = tokio::spawn(run_connection(
            self.api.client.clone(),
            handler,
            cancel.child_token(),
        ));
        let message_task = tokio::spawn(run_messages(MessageRuntime {
            host: self.host,
            ingress,
            api: self.api.clone(),
            access: self.access.clone(),
            approvals: self.approvals,
            cards: self.cards,
            payload_rx,
            cancel: cancel.child_token(),
        }));
        Ok(Box::new(RunningFeishu {
            api: self.api,
            connection_task,
            message_task,
            cancel,
        }))
    }
}

#[async_trait]
impl ChannelRuntime for RunningFeishu {
    async fn stop(self: Box<Self>) {
        self.cancel.cancel();
        stop_task(self.connection_task).await;
        stop_task(self.message_task).await;
    }

    async fn send_message(&self, text: &str) -> Result<()> {
        self.api.send_text(text).await
    }

    async fn send_file(&self, path: &Path) -> Result<()> {
        self.api.send_file(path).await
    }
}

async fn stop_task(mut task: tokio::task::JoinHandle<()>) {
    if tokio::time::timeout(Duration::from_secs(2), &mut task)
        .await
        .is_err()
    {
        task.abort();
    }
}

struct MessageRuntime {
    host: Arc<dyn ChannelHost>,
    ingress: Arc<dyn ChannelIngress>,
    api: FeishuApi,
    access: FeishuAccess,
    approvals: Arc<PermissionActionStore>,
    cards: Arc<PermissionCardStore>,
    payload_rx: mpsc::Receiver<QueuedPayload>,
    cancel: CancellationToken,
}

async fn run_messages(runtime: MessageRuntime) {
    let MessageRuntime {
        host,
        ingress,
        api,
        access,
        approvals,
        cards,
        mut payload_rx,
        cancel,
    } = runtime;
    let mut recent = RecentMessages::default();
    loop {
        let payload = tokio::select! {
            _ = cancel.cancelled() => break,
            payload = payload_rx.recv() => match payload {
                Some(payload) => payload,
                None => break,
            }
        };
        match parse_feishu_action(&payload.data) {
            Ok(Some(action)) => {
                if action.open_id != access.open_id || action.chat_id != access.chat_id {
                    continue;
                }
                if let Some(pending) = take_action(&approvals, &action.action_id).await {
                    tracing::info!(
                        event = "channel.feishu_permission_action",
                        allowed = pending.allowed,
                        "Feishu permission action received"
                    );
                    if let Err(error) = ingress
                        .resolve_permission(
                            &pending.session_id,
                            &pending.request_id,
                            pending.allowed,
                        )
                        .await
                    {
                        tracing::debug!(
                            event = "channel.feishu_permission_already_resolved",
                            error = %format!("{error:#}"),
                            "Feishu permission action lost the cross-channel race"
                        );
                    }
                    // 卡片收口：去掉按钮、标上结果 —— 按过就不能再按。
                    if let Some(card) = take_card(&cards, &pending.group_id).await
                        && let Err(error) = api
                            .close_permission_card(&card.message_id, &card.text, pending.allowed)
                            .await
                    {
                        tracing::warn!(
                            event = "channel.feishu_card_patch_failed",
                            error = %format!("{error:#}"),
                            "close Feishu permission card failed"
                        );
                    }
                }
                continue;
            }
            Ok(None) => {}
            Err(error) => {
                tracing::warn!(
                    event = "channel.event_parse_failed",
                    channel = "feishu",
                    kind = "card_action",
                    error = %format!("{error:#}"),
                    "parse channel card action failed"
                );
                continue;
            }
        }
        let incoming = match parse_incoming(&payload.data) {
            Ok(Some(incoming)) => incoming,
            Ok(None) => continue,
            Err(error) => {
                tracing::warn!(
                    event = "channel.event_parse_failed",
                    channel = "feishu",
                    error = %format!("{error:#}"),
                    "parse channel event failed"
                );
                continue;
            }
        };
        if incoming.open_id != access.open_id
            || incoming.chat_id != access.chat_id
            || !recent.insert(&incoming.message_id)
        {
            continue;
        }
        let result = process_bound_message(
            host.as_ref(),
            ingress.as_ref(),
            &api,
            incoming,
            access.media_input,
        )
        .await;
        match result {
            Ok(messages) => {
                for message in messages {
                    if let Err(error) = api.send_text(&message).await {
                        tracing::warn!(
                            event = "channel.message_send_failed",
                            channel = "feishu",
                            kind = "command_response",
                            error = %format!("{error:#}"),
                            "send channel message failed"
                        );
                    }
                }
            }
            Err(error) => {
                if let Err(send_error) = api.send_text(&format!("dwoagent error: {error:#}")).await
                {
                    tracing::warn!(
                        event = "channel.message_send_failed",
                        channel = "feishu",
                        kind = "error_response",
                        error = %format!("{send_error:#}"),
                        "send channel message failed"
                    );
                }
            }
        }
    }
}

async fn process_bound_message(
    host: &dyn ChannelHost,
    ingress: &dyn ChannelIngress,
    api: &FeishuApi,
    incoming: IncomingMessage,
    media_input: bool,
) -> Result<Vec<String>> {
    let text = incoming.text.as_deref().unwrap_or_default().to_string();
    let has_media = incoming.media.is_some();
    match dispatch_inbound(ingress, &text, has_media, |session_id| async move {
        prompt_content(host, api, incoming, media_input, &session_id).await
    })
    .await?
    {
        InboundOutcome::CommandReplies(replies) => Ok(replies),
        InboundOutcome::PromptSubmitted => Ok(Vec::new()),
    }
}

async fn prompt_content(
    host: &dyn ChannelHost,
    api: &FeishuApi,
    incoming: IncomingMessage,
    media_input: bool,
    session_id: &SessionId,
) -> Result<MessageContent> {
    let mut blocks = Vec::new();
    if let Some(text) = incoming.text.filter(|text| !text.is_empty()) {
        blocks.push(ContentBlock::text(text));
    }
    if let Some(media) = incoming.media {
        if !media_input {
            bail!("Feishu media input is disabled");
        }
        blocks.push(download_media(host, api, &incoming.message_id, media, session_id).await?);
    }
    Ok(MessageContent::blocks(blocks))
}

async fn download_media(
    host: &dyn ChannelHost,
    api: &FeishuApi,
    message_id: &str,
    media: IncomingMedia,
    session_id: &SessionId,
) -> Result<ContentBlock> {
    let (key, filename, resource_type, is_image, fallback_mime) = match media {
        IncomingMedia::Image { image_key } => (
            image_key,
            format!("image-{message_id}.img"),
            "image",
            true,
            "application/octet-stream",
        ),
        IncomingMedia::File {
            file_key,
            file_name,
        } => (
            file_key,
            file_name,
            "file",
            false,
            "application/octet-stream",
        ),
    };
    let bytes = api
        .client
        .get_message_resource(message_id, &key, resource_type)
        .await?;
    let (filename, fallback_mime) = if is_image {
        image_filename_and_mime(message_id, &bytes)
    } else {
        (filename, fallback_mime.to_string())
    };
    save_inbound(
        host.profile_root_path(),
        "feishu",
        session_id,
        &filename,
        "attachment.bin",
        &bytes,
        &fallback_mime,
    )
    .await
}

#[derive(Clone, Debug)]
struct FeishuApi {
    client: FeishuClient,
    open_id: String,
}

impl FeishuApi {
    async fn send_text(&self, text: &str) -> Result<()> {
        send_text_to(&self.client, &self.open_id, text).await
    }

    async fn send_file(&self, path: &Path) -> Result<()> {
        if !path.is_file() {
            bail!("file does not exist: {}", path.display());
        }
        let file_name = path
            .file_name()
            .and_then(|name| name.to_str())
            .context("Feishu file name must be valid UTF-8")?
            .to_string();
        let bytes = tokio::fs::read(path)
            .await
            .with_context(|| format!("read file {}", path.display()))?;
        let file_key = self.client.upload_file(file_name, bytes).await?;
        let content = json!({ "file_key": file_key }).to_string();
        self.client
            .create_message(&self.open_id, "file", content)
            .await
            .context("send Feishu file")?;
        Ok(())
    }

    async fn send_permission_card(
        &self,
        text: &str,
        allow: &str,
        deny: &str,
        language: ChannelLanguage,
    ) -> Result<String> {
        let content = serde_json::to_string(&feishu_permission_card(text, allow, deny, language))?;
        self.client
            .create_message(&self.open_id, "interactive", content)
            .await
            .context("send Feishu permission card")
    }

    /// 收口那张权限卡片：去掉按钮、标上结果 —— 「按过就不能再按」。
    async fn close_permission_card(
        &self,
        message_id: &str,
        text: &str,
        allowed: bool,
    ) -> Result<()> {
        // 没记到 message id 的老卡片就跳过（结果在会话里还有上下文）。
        if message_id.is_empty() {
            return Ok(());
        }
        let status = if allowed {
            "✅ **已允许**"
        } else {
            "⛔ **已拒绝**"
        };
        let card = json!({
            "schema": "2.0",
            "config": {"update_multi": true},
            "body": {"elements": [
                {"tag": "markdown", "content": format!("{status}\n{text}")}
            ]}
        });
        self.client
            .patch_card(message_id, serde_json::to_string(&card)?)
            .await
            .context("patch Feishu permission card")
    }
}

pub async fn send_text_to(client: &FeishuClient, open_id: &str, text: &str) -> Result<()> {
    if text.is_empty() {
        bail!("Feishu message must not be empty");
    }
    let mut fence = FenceState::default();
    for chunk in split_logical_message(text) {
        // 正文原样包成 markdown 卡片；围栏被切在两半时补平。
        // 失败不回退 —— 记 ERROR 并抛出。
        let balanced = balance_fences(&chunk, &mut fence);
        let content = serde_json::to_string(&feishu_markdown_card(&balanced))?;
        client
            .create_message(open_id, "interactive", content)
            .await
            .inspect_err(|error| {
                tracing::error!(
                    event = "channel.feishu_message_failed",
                    error = %format!("{error:#}"),
                    "Feishu markdown card failed"
                );
            })
            .context("send Feishu markdown card")?;
    }
    Ok(())
}

fn split_logical_message(text: &str) -> Vec<String> {
    split_message(text, FEISHU_TEXT_CHUNK_CHARS)
}

#[derive(Clone)]
struct FeishuAccess {
    open_id: String,
    chat_id: String,
    media_input: bool,
}

struct FeishuConversation {
    streaming: bool,
    api: FeishuApi,
    session_state: SelectedSessionState,
    approvals: Arc<PermissionActionStore>,
    cards: Arc<PermissionCardStore>,
}

#[async_trait]
impl ConversationTransport for FeishuConversation {
    fn stream_interval(&self) -> Duration {
        Duration::from_millis(350)
    }

    async fn begin_stream(&self, _turn_id: &TurnId) -> Option<Box<dyn LiveStream>> {
        self.streaming.then(|| {
            Box::new(FeishuLiveStream {
                api: self.api.clone(),
                message_id: None,
            }) as Box<dyn LiveStream>
        })
    }

    async fn send_text(&self, text: &str) -> Result<()> {
        self.api.send_text(text).await
    }

    async fn send_permission_request(
        &self,
        session_id: &SessionId,
        call: &ActiveToolCall,
        permission: &PendingPermission,
        language: ChannelLanguage,
    ) -> Result<()> {
        let pair = register_pair(
            &self.approvals,
            session_id,
            &permission.request_id,
            Duration::from_secs(10 * 60),
        )
        .await?;
        let text = render_permission_request(call, permission, language);
        match self
            .api
            .send_permission_card(&text, &pair.allow_id, &pair.deny_id, language)
            .await
        {
            Ok(message_id) => {
                put_card(
                    &self.cards,
                    &pair.group_id,
                    PermissionCard {
                        message_id,
                        text,
                        expires_at: pair.expires_at,
                    },
                )
                .await;
                Ok(())
            }
            Err(error) => {
                remove_group(&self.approvals, &pair.group_id).await;
                Err(error)
            }
        }
    }

    async fn save_selected_session(&self, session_id: Option<&str>) -> Result<()> {
        self.session_state.save_selected_session(session_id).await
    }
}

#[derive(Debug)]

struct FeishuLiveStream {
    api: FeishuApi,
    message_id: Option<String>,
}

impl FeishuLiveStream {
    async fn upsert_card(&mut self, text: &str, send_overflow: bool) -> Result<()> {
        let end = text
            .char_indices()
            .nth(FEISHU_TEXT_CHUNK_CHARS)
            .map_or(text.len(), |(i, _)| i);
        let card = serde_json::to_string(&feishu_markdown_card(&text[..end]))?;
        if let Some(id) = &self.message_id {
            self.api.client.patch_card(id, card).await?;
        } else {
            let id = self
                .api
                .client
                .create_message(&self.api.open_id, "interactive", card)
                .await?;
            ensure!(!id.is_empty(), "missing Feishu card id");
            self.message_id = Some(id);
        }
        if send_overflow && end < text.len() {
            self.api.send_text(&text[end..]).await?;
        }
        Ok(())
    }
}

#[async_trait]
impl LiveStream for FeishuLiveStream {
    async fn update(&mut self, accumulated: &str) -> Result<()> {
        self.upsert_card(accumulated, false).await
    }

    async fn finish(mut self: Box<Self>, final_text: &str) -> Result<()> {
        if self.message_id.is_none() {
            return self.api.send_text(final_text).await;
        }
        self.upsert_card(final_text, true).await
    }

    async fn abort(mut self: Box<Self>, partial_text: &str) -> Result<()> {
        if partial_text.trim().is_empty() {
            return Ok(());
        }
        if self.message_id.is_none() {
            return self.api.send_text(partial_text).await;
        }
        self.upsert_card(partial_text, true).await
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn pbbp2_frame_round_trips_and_handles_card_frames_and_fragments() {
        let frame = pbbp2::Frame {
            seq_id: 42,
            log_id: 99999999,
            service: 1001,
            method: FRAME_METHOD_DATA,
            headers: vec![
                pbbp2::Header {
                    key: "type".into(),
                    value: "card".into(),
                },
                pbbp2::Header {
                    key: "message_id".into(),
                    value: "m1".into(),
                },
            ],
            payload_encoding: Some("none".into()),
            payload_type: Some("json".into()),
            payload: Some(br#"{"ok":true}"#.to_vec()),
            log_id_new: Some("log-new".into()),
        };
        let encoded = pbbp2::encode_frame(&frame);
        let decoded = pbbp2::decode_frame(&encoded).unwrap();
        assert_eq!(decoded, frame);

        // Multi-part frame reassembly + card dispatch + 200 ACK encoding.
        let (handler, mut rx) = payload_channel(None);
        let mut buffers = HashMap::new();
        let part0 = pbbp2::Frame {
            seq_id: 1,
            log_id: 2,
            service: 3,
            method: FRAME_METHOD_DATA,
            headers: vec![
                pbbp2::Header {
                    key: "type".into(),
                    value: "card".into(),
                },
                pbbp2::Header {
                    key: "message_id".into(),
                    value: "split-1".into(),
                },
                pbbp2::Header {
                    key: "sum".into(),
                    value: "2".into(),
                },
                pbbp2::Header {
                    key: "seq".into(),
                    value: "0".into(),
                },
            ],
            payload: Some(b"hello ".to_vec()),
            ..Default::default()
        };
        assert!(assemble_frame(&mut buffers, part0).is_none());
        let part1 = pbbp2::Frame {
            seq_id: 1,
            log_id: 2,
            service: 3,
            method: FRAME_METHOD_DATA,
            headers: vec![
                pbbp2::Header {
                    key: "type".into(),
                    value: "card".into(),
                },
                pbbp2::Header {
                    key: "message_id".into(),
                    value: "split-1".into(),
                },
                pbbp2::Header {
                    key: "sum".into(),
                    value: "2".into(),
                },
                pbbp2::Header {
                    key: "seq".into(),
                    value: "1".into(),
                },
            ],
            payload: Some(b"card".to_vec()),
            ..Default::default()
        };
        let assembled = assemble_frame(&mut buffers, part1).unwrap();
        let reply = handle_ws_data_frame(assembled, &handler).unwrap();
        let ack: Value = serde_json::from_slice(reply.payload.as_deref().unwrap()).unwrap();
        assert_eq!(ack["code"], 200);
        assert_eq!(rx.try_recv().unwrap().data, b"hello card");
    }

    #[tokio::test]
    async fn abandoned_feishu_binding_expires_without_a_poll_and_cancels_its_connection() {
        let store = Arc::new(PendingBindStore::<PendingFeishuBind>::new());
        let (handler, receiver) = payload_channel(Some("CODE".into()));
        let (closed, wait_closed) = tokio::sync::oneshot::channel::<()>();
        let cancel = CancellationToken::new();
        let task = tokio::spawn(async move {
            let _closed = closed;
            let _handler = handler;
            std::future::pending::<Result<(), String>>().await
        });
        let deadline = Instant::now() + Duration::from_millis(15);
        store
            .insert_with_timeout(
                "binding".into(),
                PendingFeishuBind {
                    credentials: FeishuSecret::default(),
                    code: "CODE".into(),
                    receiver,
                    cancel,
                    task,
                },
                deadline,
                true,
            )
            .await;
        assert!(
            tokio::time::timeout(Duration::from_secs(1), wait_closed)
                .await
                .unwrap()
                .is_err()
        );
        assert!(store.is_empty().await);
    }

    #[tokio::test]
    async fn slow_payload_consumer_is_bounded_and_rejected_events_can_be_retried() {
        let (handler, mut receiver) = payload_channel(None);
        let payload = vec![b' '; PAYLOAD_BYTES];
        for _ in 0..PAYLOAD_QUEUE_BYTES / PAYLOAD_BYTES {
            handler.enqueue(&payload).unwrap();
        }
        assert!(handler.enqueue(&payload).is_err());
        let first = receiver.recv().await.unwrap();
        assert!(
            handler.enqueue(&payload).is_err(),
            "in-flight payload still owns its budget"
        );
        drop(first);
        handler.enqueue(&payload).unwrap();
        assert!(handler.enqueue(&vec![0; PAYLOAD_BYTES + 1]).is_err());
        drop(receiver);
        assert!(handler.enqueue(b"{}").is_err());

        let (handler, mut receiver) = payload_channel(Some("CODE".into()));
        for _ in 0..100 {
            handler
                .enqueue(&message_payload("text", json!({"text":"unrelated"})))
                .unwrap();
        }
        assert!(receiver.try_recv().is_err());
        handler
            .enqueue(&message_payload("text", json!({"text":"/bind CODE"})))
            .unwrap();
        assert!(bind_identity(&receiver.recv().await.unwrap().data, "CODE").is_some());
    }

    fn message_payload(message_type: &str, content: Value) -> Vec<u8> {
        serde_json::to_vec(&json!({
            "header": {"event_type": "im.message.receive_v1"},
            "event": {
                "sender": {"sender_id": {"open_id": "ou_user"}},
                "message": {
                    "message_id": "om_message",
                    "chat_id": "oc_chat",
                    "chat_type": "p2p",
                    "message_type": message_type,
                    "content": content.to_string()
                }
            }
        }))
        .unwrap()
    }

    #[test]
    fn private_text_and_bind_command_are_parsed() {
        let payload = message_payload("text", json!({"text": "/bind A1B2C3D4"}));
        let incoming = parse_incoming(&payload).unwrap().unwrap();

        assert_eq!(incoming.open_id, "ou_user");
        assert_eq!(incoming.chat_id, "oc_chat");
        assert_eq!(incoming.text.as_deref(), Some("/bind A1B2C3D4"));
        assert_eq!(
            bind_identity(&payload, "A1B2C3D4"),
            Some(("ou_user".to_string(), "oc_chat".to_string()))
        );
        assert_eq!(bind_identity(&payload, "WRONG"), None);
    }

    #[test]
    fn image_and_file_messages_become_media_prompts() {
        let image = parse_incoming(&message_payload("image", json!({"image_key": "img_1"})))
            .unwrap()
            .unwrap();
        assert!(matches!(
            image.media,
            Some(IncomingMedia::Image { ref image_key }) if image_key == "img_1"
        ));

        let file = parse_incoming(&message_payload(
            "file",
            json!({"file_key": "file_1", "file_name": "report.pdf"}),
        ))
        .unwrap()
        .unwrap();
        assert!(matches!(
            file.media,
            Some(IncomingMedia::File { ref file_key, ref file_name })
                if file_key == "file_1" && file_name == "report.pdf"
        ));
    }

    #[test]
    fn messages_split_without_changing_model_output() {
        let text = format!("  {}\n\n{}  ", "front".repeat(5000), "back".repeat(3000));
        let chunks = split_logical_message(&text);

        assert_eq!(chunks.concat(), text);
        assert!(
            chunks
                .iter()
                .all(|chunk| chunk.chars().count() <= FEISHU_TEXT_CHUNK_CHARS)
        );
    }

    #[test]
    fn duplicate_message_ids_are_ignored() {
        let mut recent = RecentMessages::default();
        assert!(recent.insert("om_1"));
        assert!(!recent.insert("om_1"));
    }

    #[test]
    fn command_help_is_shared_with_other_channels() {
        assert!(render_command_help().contains("/allow"));
        assert!(render_command_help().contains("/deny"));
    }

    #[test]
    fn permission_card_contains_allow_and_deny_action_ids() {
        let card = feishu_permission_card("tool", "allow-id", "deny-id", ChannelLanguage::Zh);
        assert_eq!(card["body"]["elements"][0]["tag"], "markdown");
        assert_eq!(card["body"]["elements"][1]["tag"], "column_set");
        let columns = &card["body"]["elements"][1]["columns"];
        assert_eq!(
            columns[0]["elements"][0]["behaviors"][0]["value"]["action_id"],
            "allow-id"
        );
        assert_eq!(
            columns[1]["elements"][0]["behaviors"][0]["value"]["action_id"],
            "deny-id"
        );
        assert_eq!(columns[0]["elements"][0]["tag"], "button");
        assert_eq!(columns[1]["elements"][0]["tag"], "button");
    }

    #[test]
    fn markdown_card_wraps_outbound_text() {
        let card = feishu_markdown_card("**加粗**\n\n```rust\nlet a = 1;\n```");
        assert_eq!(card["schema"], "2.0");
        assert_eq!(card["body"]["elements"][0]["tag"], "markdown");
        assert_eq!(
            card["body"]["elements"][0]["content"],
            "**加粗**\n\n```rust\nlet a = 1;\n```"
        );
    }

    #[test]
    fn card_action_is_parsed_for_the_bound_identity() {
        let payload = serde_json::to_vec(&json!({
            "header": {"event_type": "card.action.trigger"},
            "event": {
                "operator": {"open_id": "ou_user"},
                "action": {"value": {"action_id": "allow-id"}},
                "context": {"open_chat_id": "oc_chat"}
            }
        }))
        .unwrap();
        let action = parse_feishu_action(&payload).unwrap().unwrap();

        assert_eq!(action.open_id, "ou_user");
        assert_eq!(action.chat_id, "oc_chat");
        assert_eq!(action.action_id, "allow-id");
    }

    #[test]
    fn card_action_accepts_nested_operator_identity_for_compatible_providers() {
        let payload = serde_json::to_vec(&json!({
            "header": {"event_type": "card.action.trigger"},
            "event": {
                "operator": {"operator_id": {"open_id": "ou_nested"}},
                "action": {"value": {"action_id": "deny-id"}},
                "context": {"open_chat_id": "oc_chat"}
            }
        }))
        .unwrap();
        let action = parse_feishu_action(&payload).unwrap().unwrap();

        assert_eq!(action.open_id, "ou_nested");
        assert_eq!(action.action_id, "deny-id");
    }
}
