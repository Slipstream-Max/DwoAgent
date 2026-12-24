mod api;
pub(crate) mod stream;

use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant};

use anyhow::{Context as _, Result, bail, ensure};
use async_trait::async_trait;
use dwo_agent_service::{
    ActiveToolCall, ContentBlock, MessageContent, PendingPermission, SessionId, TurnId,
};
use futures::{SinkExt, StreamExt};
use reqwest::header::AUTHORIZATION;
use serde::Serialize;
use serde_json::{Value, json};
use tokio::sync::Mutex;
use tokio::time::{Instant as TokioInstant, sleep, sleep_until};
use tokio_tungstenite::tungstenite::Message as WsMessage;
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use self::api::{
    C2CMessage, C2CMessageRequest, Keyboard, KeyboardButton, KeyboardButtonAction,
    KeyboardButtonPermission, KeyboardButtonRenderData, KeyboardContent, KeyboardRow,
    MarkdownPayload, OP_DISPATCH, OP_HEARTBEAT, OP_HEARTBEAT_ACK, OP_HELLO, OP_INVALID_SESSION,
    OP_RECONNECT, QQ_MAX_FILE_BYTES, QqApi, QqAttachment, QqInteraction, QqQrPoll, QqToken,
    bind_qr_url, create_bind_task, file_upload_body, identify_payload, poll_bind_task,
    qq_file_type, qq_http_client, resume_payload, validate_credentials,
};
#[cfg(test)]
use self::api::{OP_IDENTIFY, OP_RESUME, QQ_INTENTS, decrypt_bind_secret};
use self::stream::{QqLiveStream, QqStreamSegment, QqStreamWriter};
use crate::core::bridge::{
    ChannelIngress, ConversationId, ConversationTransport, InboundOutcome, LiveStream,
    SelectedSessionState, dispatch_inbound,
};
use crate::core::gateway::{
    ChannelAdapter, ChannelBinder, ChannelRuntime, ChannelStarter, PreparedChannel,
};
use crate::core::manager::{ChannelState, PendingBindStore, PendingLookup, QqSecret};
use crate::core::outbox::DeferredTransport;
use crate::core::permission::{PermissionActionStore, register_pair, remove_group, take_action};
use crate::shared::attachments::{sanitize_filename, save_inbound};
use crate::shared::render::{CHANNEL_TEXT_CHUNK_CHARS, render_permission_request, split_message};
use crate::shared::transport;
use crate::{
    ChannelBindingProgress, ChannelHost, ChannelKind, ChannelLanguage, ChannelManager,
    ChannelPollParams,
};

pub(super) const QQ_TEXT_CHUNK_CHARS: usize = CHANNEL_TEXT_CHUNK_CHARS;
const QQ_PASSIVE_REPLY_MAX_MESSAGES: u32 = 4;
const QQ_PASSIVE_REPLY_WINDOW: Duration = Duration::from_secs(60 * 60);

#[derive(Debug, Clone, Serialize)]
struct QqBindStart {
    binding_id: String,
    qrcode: String,
}

#[derive(Clone)]
struct PendingQqBind {
    task_id: String,
    key: String,
}

pub struct QqAdapter {
    pending: PendingBindStore<PendingQqBind>,
}

impl QqAdapter {
    pub fn new() -> Self {
        Self {
            pending: PendingBindStore::new(),
        }
    }
}

#[async_trait]
impl ChannelBinder for QqAdapter {
    async fn begin_bind(
        &self,
        _host: Arc<dyn ChannelHost>,
        _channels: Arc<ChannelManager>,
    ) -> Result<Value> {
        let task = create_bind_task().await?;
        let binding_id = format!("binding-{}", Uuid::new_v4());
        let qrcode = bind_qr_url(&task.task_id);
        self.pending
            .insert(
                binding_id.clone(),
                PendingQqBind {
                    task_id: task.task_id,
                    key: task.key,
                },
                Duration::from_secs(10 * 60),
                true,
            )
            .await;
        Ok(serde_json::to_value(QqBindStart { binding_id, qrcode })?)
    }

    async fn poll_bind(
        &self,
        _host: Arc<dyn ChannelHost>,
        channels: Arc<ChannelManager>,
        params: ChannelPollParams,
    ) -> Result<ChannelBindingProgress> {
        let binding_id = params.binding_id.as_str();
        let binding = match self.pending.get_cloned(binding_id).await {
            PendingLookup::Found(binding) => binding,
            PendingLookup::Expired => return Ok(ChannelBindingProgress::Expired),
            PendingLookup::Missing => bail!("unknown or completed binding: {binding_id}"),
        };

        match poll_bind_task(&binding.task_id, &binding.key).await? {
            QqQrPoll::Waiting => Ok(ChannelBindingProgress::Waiting),
            QqQrPoll::Expired => {
                self.pending.remove(binding_id).await;
                Ok(ChannelBindingProgress::Expired)
            }
            QqQrPoll::Completed {
                app_id,
                app_secret,
                user_openid,
            } => {
                self.pending.remove(binding_id).await;
                let Some(bound_user_openid) = user_openid.filter(|value| !value.trim().is_empty())
                else {
                    return Ok(ChannelBindingProgress::Failed {
                        message: "QQ QR binding did not return userOpenid; single-user binding cannot be established"
                            .to_string(),
                    });
                };
                if let Err(error) = validate_credentials(&app_id, &app_secret).await {
                    return Ok(ChannelBindingProgress::Failed {
                        message: format!("validate QQ credentials: {error:#}"),
                    });
                }
                channels
                    .save_qq(QqSecret {
                        app_id,
                        app_secret,
                        bound_user_openid,
                    })
                    .await?;
                let channel = channels.summary(ChannelKind::Qq).await?;
                Ok(ChannelBindingProgress::Confirmed { channel })
            }
        }
    }

    async fn cancel_bind(&self, binding_id: &str) {
        self.pending.remove(binding_id).await;
    }

    async fn clear_pending_binds(&self) {
        self.pending.clear().await;
    }
}

struct QqStarter {
    host: Arc<dyn ChannelHost>,
    api: QqApi,
    openid: String,
    media_input: bool,
    conversation: Arc<QqConversation>,
}

pub struct RunningQq {
    api: QqApi,
    openid: String,
    task: tokio::task::JoinHandle<()>,
    cancel: CancellationToken,
}

#[async_trait]
impl ChannelAdapter for QqAdapter {
    async fn prepare(
        &self,
        host: Arc<dyn ChannelHost>,
        channels: Arc<ChannelManager>,
        account_id: &str,
    ) -> Result<PreparedChannel> {
        let (config, state, secret) = channels
            .load_account::<QqSecret, ChannelState>(ChannelKind::Qq, account_id)
            .await?;
        secret.validate()?;
        let token = QqToken::new(secret.app_id.clone(), secret.app_secret.clone());
        token.validate()?;
        let api = QqApi::new(token);
        api.get_bot_info().await.context("connect QQ bot")?;

        let (session_state, selected_session_id) =
            SelectedSessionState::new(channels, ChannelKind::Qq, account_id, state);
        let deferred = session_state.clone();
        let approvals = Arc::new(PermissionActionStore::default());
        let handle = QqStreamHandle {
            api: api.clone(),
            openid: secret.bound_user_openid.clone(),
            reply: Arc::new(Mutex::new(None)),
        };
        let conversation = Arc::new(QqConversation {
            streaming: config.streaming,
            handle,
            session_state,
            approvals,
        });
        let transport = Arc::new(DeferredTransport::new(conversation.clone(), deferred));
        transport.spawn_initial_flush();
        Ok(PreparedChannel {
            conversation: ConversationId::new("qq", account_id),
            replay_turns: config.replay_turns,
            output_mode: config.output_mode,
            selected_session_id,
            transport,
            starter: Box::new(QqStarter {
                host,
                api,
                openid: secret.bound_user_openid,
                media_input: true,
                conversation,
            }),
        })
    }
}

#[async_trait]
impl ChannelStarter for QqStarter {
    async fn start(
        self: Box<Self>,
        ingress: Arc<dyn ChannelIngress>,
    ) -> Result<Box<dyn ChannelRuntime>> {
        let cancel = CancellationToken::new();
        let handler = Arc::new(QqHandler {
            host: self.host,
            ingress,
            api: self.api.clone(),
            conversation: self.conversation,
            bound_user_openid: self.openid.clone(),
            media_input: self.media_input,
            cancel: cancel.clone(),
        });
        let loop_cancel = cancel.clone();
        let api = self.api.clone();
        let task = tokio::spawn(async move {
            run_gateway_loop(api, handler, loop_cancel).await;
        });

        Ok(Box::new(RunningQq {
            api: self.api,
            openid: self.openid,
            task,
            cancel,
        }))
    }
}

#[async_trait]
impl ChannelRuntime for RunningQq {
    async fn stop(self: Box<Self>) {
        self.cancel.cancel();
        let mut task = self.task;
        if tokio::time::timeout(Duration::from_secs(3), &mut task)
            .await
            .is_err()
        {
            task.abort();
        }
    }

    async fn send_message(&self, text: &str) -> Result<()> {
        send_c2c_text(&self.api, &self.openid, text, None).await
    }

    async fn send_file(&self, path: &Path) -> Result<()> {
        send_local_file(&self.api, &self.openid, path, None).await
    }
}

#[derive(Default)]
struct GatewaySession {
    session_id: Option<String>,
    last_seq: Option<u64>,
}

async fn run_gateway_loop(api: QqApi, handler: Arc<QqHandler>, cancel: CancellationToken) {
    let mut session = GatewaySession::default();
    let mut backoff = Duration::from_secs(2);
    loop {
        if cancel.is_cancelled() {
            break;
        }
        let started = Instant::now();
        let outcome = run_gateway_once(&api, &handler, &mut session, &cancel).await;
        if cancel.is_cancelled() {
            break;
        }
        if started.elapsed() >= Duration::from_secs(30) {
            backoff = Duration::from_secs(2);
        }
        if let Err(error) = outcome {
            tracing::warn!(
                event = "channel.qq_gateway_disconnected",
                retry_secs = backoff.as_secs(),
                error = %format!("{error:#}"),
                "QQ gateway disconnected; reconnecting"
            );
        }
        tokio::select! {
            _ = cancel.cancelled() => break,
            _ = sleep(backoff) => {}
        }
        backoff = (backoff * 2).min(Duration::from_secs(30));
    }
}

async fn run_gateway_once(
    api: &QqApi,
    handler: &Arc<QqHandler>,
    session: &mut GatewaySession,
    cancel: &CancellationToken,
) -> Result<()> {
    let url = tokio::select! {
        _ = cancel.cancelled() => return Ok(()),
        result = api.get_gateway_url() => result?,
    };
    let ws = tokio::select! {
        _ = cancel.cancelled() => return Ok(()),
        result = transport::dial(&url, None) => result?,
    };
    run_gateway_session(ws, api, handler, session, cancel).await
}

#[async_trait]
trait QqGatewaySink: Send + Sync + 'static {
    async fn c2c_message_create(&self, message: C2CMessage);
    async fn interaction_create(&self, interaction: QqInteraction);
}

#[async_trait]
impl QqGatewaySink for QqHandler {
    async fn c2c_message_create(&self, message: C2CMessage) {
        QqHandler::c2c_message_create(self, message).await;
    }

    async fn interaction_create(&self, interaction: QqInteraction) {
        QqHandler::interaction_create(self, interaction).await;
    }
}

async fn run_gateway_session<S: QqGatewaySink>(
    mut ws: transport::Ws,
    api: &QqApi,
    handler: &Arc<S>,
    session: &mut GatewaySession,
    cancel: &CancellationToken,
) -> Result<()> {
    let mut heartbeat_interval: Option<Duration> = None;
    let mut next_heartbeat: Option<TokioInstant> = None;
    let mut heartbeat_acked = true;

    loop {
        let frame = match next_heartbeat {
            Some(deadline) => tokio::select! {
                _ = cancel.cancelled() => {
                    let _ = ws.close(None).await;
                    return Ok(());
                }
                _ = sleep_until(deadline) => {
                    if !heartbeat_acked {
                        bail!("QQ gateway heartbeat ack missed");
                    }
                    heartbeat_acked = false;
                    let payload = json!({"op": OP_HEARTBEAT, "d": session.last_seq});
                    ws.send(WsMessage::Text(payload.to_string().into())).await?;
                    if let Some(interval) = heartbeat_interval {
                        next_heartbeat = Some(TokioInstant::now() + interval);
                    }
                    continue;
                }
                msg = ws.next() => msg,
            },
            None => tokio::select! {
                _ = cancel.cancelled() => {
                    let _ = ws.close(None).await;
                    return Ok(());
                }
                msg = ws.next() => msg,
            },
        };

        let Some(frame) = frame else {
            bail!("QQ gateway closed unexpectedly");
        };
        match frame? {
            WsMessage::Text(text) => {
                let event: Value =
                    serde_json::from_str(&text).context("decode QQ gateway frame")?;
                if let Some(seq) = event["s"].as_u64() {
                    session.last_seq = Some(seq);
                }
                match event["op"].as_u64() {
                    Some(OP_HELLO) => {
                        let ms = event["d"]["heartbeat_interval"]
                            .as_u64()
                            .unwrap_or(45_000)
                            .max(1_000);
                        let interval = Duration::from_millis(ms);
                        heartbeat_interval = Some(interval);
                        next_heartbeat = Some(TokioInstant::now() + interval);
                        heartbeat_acked = true;
                        let auth_payload = if let Some(session_id) = session.session_id.as_deref() {
                            let raw = api.token.raw_access_token().await?;
                            resume_payload(&raw, session_id, session.last_seq.unwrap_or(0))
                        } else {
                            let auth = api.token.authorization_header().await?;
                            identify_payload(&auth)
                        };
                        ws.send(WsMessage::Text(auth_payload.to_string().into()))
                            .await?;
                    }
                    Some(OP_HEARTBEAT) => {
                        let payload = json!({"op": OP_HEARTBEAT, "d": session.last_seq});
                        ws.send(WsMessage::Text(payload.to_string().into())).await?;
                    }
                    Some(OP_HEARTBEAT_ACK) => {
                        heartbeat_acked = true;
                    }
                    Some(OP_RECONNECT) => {
                        let _ = ws.close(None).await;
                        return Ok(());
                    }
                    Some(OP_INVALID_SESSION) => {
                        session.session_id = None;
                        session.last_seq = None;
                        let _ = ws.close(None).await;
                        return Ok(());
                    }
                    Some(OP_DISPATCH) => {
                        let event_type = event["t"].as_str().unwrap_or_default();
                        match event_type {
                            "READY" => {
                                if let Some(id) = event["d"]["session_id"].as_str() {
                                    session.session_id = Some(id.to_string());
                                }
                            }
                            "RESUMED" => {}
                            "C2C_MESSAGE_CREATE" => {
                                match serde_json::from_value::<C2CMessage>(event["d"].clone()) {
                                    Ok(message) => {
                                        let handler = handler.clone();
                                        tokio::spawn(async move {
                                            handler.c2c_message_create(message).await;
                                        });
                                    }
                                    Err(error) => {
                                        tracing::warn!(
                                            event = "channel.qq_event_parse_failed",
                                            kind = "C2C_MESSAGE_CREATE",
                                            error = %error,
                                            "failed to parse QQ C2C message"
                                        );
                                    }
                                }
                            }
                            "INTERACTION_CREATE" => {
                                match serde_json::from_value::<QqInteraction>(event["d"].clone()) {
                                    Ok(interaction) => {
                                        let handler = handler.clone();
                                        tokio::spawn(async move {
                                            handler.interaction_create(interaction).await;
                                        });
                                    }
                                    Err(error) => {
                                        tracing::warn!(
                                            event = "channel.qq_event_parse_failed",
                                            kind = "INTERACTION_CREATE",
                                            error = %error,
                                            "failed to parse QQ interaction"
                                        );
                                    }
                                }
                            }
                            _ => {}
                        }
                    }
                    _ => {}
                }
            }
            WsMessage::Ping(payload) => {
                ws.send(WsMessage::Pong(payload)).await?;
            }
            WsMessage::Close(_) => return Ok(()),
            _ => {}
        }
    }
}

struct QqHandler {
    host: Arc<dyn ChannelHost>,
    ingress: Arc<dyn ChannelIngress>,
    api: QqApi,
    conversation: Arc<QqConversation>,
    bound_user_openid: String,
    media_input: bool,
    cancel: CancellationToken,
}

impl QqHandler {
    async fn c2c_message_create(&self, message: C2CMessage) {
        if self.cancel.is_cancelled() {
            return;
        }
        let openid = message.openid();
        if openid.is_empty() || openid != self.bound_user_openid {
            return;
        }
        let text = message.content.trim().to_string();
        if text.is_empty() && message.attachments.is_empty() {
            return;
        }
        let message_id = message.id.as_str();
        if message_id.is_empty() {
            tracing::warn!(
                event = "channel.qq_message_without_id",
                "ignore QQ message without id"
            );
            return;
        }
        self.conversation.begin_reply(message_id).await;

        let msg_ref = &message;
        let text_ref = text.as_str();
        let result = dispatch_inbound(
            self.ingress.as_ref(),
            text_ref,
            false,
            |session_id| async move { self.prompt_content(msg_ref, text_ref, &session_id).await },
        )
        .await;
        match result {
            Ok(InboundOutcome::CommandReplies(messages)) => {
                for response in messages {
                    if let Err(error) = self.conversation.send_text(&response).await {
                        tracing::warn!(
                            event = "channel.qq_message_send_failed",
                            error = %format!("{error:#}"),
                            "send QQ response failed"
                        );
                    }
                }
            }
            Ok(InboundOutcome::PromptSubmitted) => {}
            Err(error) => {
                let _ = self
                    .conversation
                    .send_text(&format!("dwoagent error: {error:#}"))
                    .await;
            }
        }
    }

    async fn interaction_create(&self, interaction: QqInteraction) {
        if self.cancel.is_cancelled()
            || interaction.user_openid.as_deref() != Some(self.bound_user_openid.as_str())
        {
            return;
        }
        let Some(interaction_id) = interaction.id.as_deref() else {
            return;
        };
        let action_id = interaction.data.resolved.button_data.as_str();
        let Some(action_id) = (!action_id.is_empty()).then_some(action_id) else {
            return;
        };
        let action = take_action(&self.conversation.approvals, action_id).await;
        let ack = json!({"code": 0});
        let Some(action) = action else {
            let _ = self.api.put_interaction(interaction_id, &ack).await;
            return;
        };
        let _ = self.api.put_interaction(interaction_id, &ack).await;
        if let Err(error) = self
            .ingress
            .resolve_permission(&action.session_id, &action.request_id, action.allowed)
            .await
        {
            tracing::warn!(
                event = "channel.qq_permission_resolve_failed",
                error = %format!("{error:#}"),
                "resolve QQ permission failed"
            );
        }
    }

    async fn prompt_content(
        &self,
        message: &C2CMessage,
        text: &str,
        session_id: &SessionId,
    ) -> Result<MessageContent> {
        let mut blocks = Vec::new();
        if !text.is_empty() {
            blocks.push(ContentBlock::text(text));
        }
        if !message.attachments.is_empty() {
            ensure!(self.media_input, "QQ media input is disabled");
            for (index, attachment) in message.attachments.iter().enumerate() {
                blocks.push(
                    download_attachment(self.host.as_ref(), session_id, attachment, index).await?,
                );
            }
        }
        Ok(MessageContent::blocks(blocks))
    }
}

struct ReplyContext {
    msg_id: String,
    next_seq: u32,
    remaining: u32,
    expires_at: Instant,
}

#[derive(Clone)]
struct QqStreamHandle {
    api: QqApi,
    openid: String,
    reply: Arc<Mutex<Option<ReplyContext>>>,
}

impl QqStreamHandle {
    async fn begin_reply(&self, msg_id: &str) {
        *self.reply.lock().await = Some(ReplyContext {
            msg_id: msg_id.to_string(),
            next_seq: 1,
            remaining: QQ_PASSIVE_REPLY_MAX_MESSAGES,
            expires_at: Instant::now() + QQ_PASSIVE_REPLY_WINDOW,
        });
    }

    async fn reserve_reply(&self) -> Option<(String, u32)> {
        let mut reply = self.reply.lock().await;
        let context = reply.as_mut()?;
        if Instant::now() >= context.expires_at {
            *reply = None;
            return None;
        }
        if context.remaining == 0 {
            return None;
        }
        let msg_id = context.msg_id.clone();
        let msg_seq = context.next_seq;
        context.next_seq = context.next_seq.saturating_add(1);
        context.remaining -= 1;
        Some((msg_id, msg_seq))
    }

    async fn send_text(&self, text: &str) -> Result<()> {
        ensure!(!text.is_empty(), "QQ message must not be empty");
        let chunks = split_text(text);
        let mut replies = vec![None; chunks.len()];
        if let Some(reply) = self.reserve_reply().await {
            replies[0] = Some(reply);
        }
        send_c2c_chunks(&self.api, &self.openid, chunks, replies).await
    }
}

struct QqConversation {
    streaming: bool,
    handle: QqStreamHandle,
    session_state: SelectedSessionState,
    approvals: Arc<PermissionActionStore>,
}

impl QqConversation {
    async fn begin_reply(&self, msg_id: &str) {
        self.handle.begin_reply(msg_id).await;
    }
}

#[async_trait]
impl ConversationTransport for QqConversation {
    fn stream_interval(&self) -> Duration {
        Duration::from_millis(350)
    }

    async fn begin_stream(&self, _turn_id: &TurnId) -> Option<Box<dyn LiveStream>> {
        self.streaming
            .then(|| Box::new(QqLiveStream::new(self.handle.clone())) as Box<dyn LiveStream>)
    }

    async fn send_text(&self, text: &str) -> Result<()> {
        self.handle.send_text(text).await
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
        let keyboard = Keyboard {
            id: None,
            content: Some(KeyboardContent {
                rows: Some(vec![KeyboardRow {
                    buttons: Some(vec![
                        permission_button(
                            "allow",
                            if language == ChannelLanguage::Zh {
                                "允许"
                            } else {
                                "Allow"
                            },
                            if language == ChannelLanguage::Zh {
                                "已允许"
                            } else {
                                "Allowed"
                            },
                            &pair.allow_id,
                            1,
                        ),
                        permission_button(
                            "deny",
                            if language == ChannelLanguage::Zh {
                                "拒绝"
                            } else {
                                "Deny"
                            },
                            if language == ChannelLanguage::Zh {
                                "已拒绝"
                            } else {
                                "Denied"
                            },
                            &pair.deny_id,
                            0,
                        ),
                    ]),
                }]),
            }),
        };
        let mut params = C2CMessageRequest {
            msg_type: 2,
            markdown: Some(MarkdownPayload {
                content: Some(render_permission_request(call, permission, language)),
            }),
            keyboard: Some(keyboard),
            ..Default::default()
        };
        if let Some((msg_id, msg_seq)) = self.handle.reserve_reply().await {
            params.msg_id = Some(msg_id);
            params.msg_seq = Some(msg_seq);
        }
        if let Err(error) = self
            .handle
            .api
            .send_c2c_message(&self.handle.openid, &params)
            .await
        {
            remove_group(&self.approvals, &pair.group_id).await;
            return Err(error);
        }
        Ok(())
    }

    async fn save_selected_session(&self, session_id: Option<&str>) -> Result<()> {
        self.session_state.save_selected_session(session_id).await
    }
}

fn permission_button(
    id: &str,
    label: &str,
    visited_label: &str,
    data: &str,
    style: u32,
) -> KeyboardButton {
    KeyboardButton {
        id: Some(id.to_string()),
        render_data: Some(KeyboardButtonRenderData {
            label: Some(label.to_string()),
            visited_label: Some(visited_label.to_string()),
            style: Some(style),
        }),
        action: Some(KeyboardButtonAction {
            action_type: Some(1),
            permission: Some(KeyboardButtonPermission {
                permission_type: Some(2),
            }),
            click_limit: Some(1),
            data: Some(data.to_string()),
        }),
        group_id: Some("permission".to_string()),
    }
}

#[async_trait]
impl QqStreamWriter for QqStreamHandle {
    async fn write_frame(
        &self,
        segment: &mut QqStreamSegment,
        text: &str,
        done: bool,
    ) -> Result<()> {
        if segment.reply.is_none() {
            segment.reply = self.reserve_reply().await;
        }
        let body = segment.request_body(text, done)?;
        let response: Value = self
            .api
            .http()
            .post(format!(
                "{}/v2/users/{}/stream_messages",
                self.api.api_base(),
                self.openid
            ))
            .timeout(Duration::from_secs(15))
            .header(AUTHORIZATION, self.api.token.authorization_header().await?)
            .header("X-Union-Appid", self.api.token.app_id())
            .json(&body)
            .send()
            .await?
            .error_for_status()?
            .json()
            .await?;
        ensure!(
            response.get("code").and_then(Value::as_i64).unwrap_or(0) == 0,
            "QQ stream API rejected frame: {}",
            response
        );
        if segment.id.is_none() {
            segment.id = Some(
                response["id"]
                    .as_str()
                    .filter(|id| !id.is_empty())
                    .context("missing QQ stream id")?
                    .to_owned(),
            );
        }
        Ok(())
    }

    async fn write_chunk(&self, text: &str) -> Result<()> {
        self.send_text(text).await
    }
}

async fn send_c2c_text(
    api: &QqApi,
    openid: &str,
    text: &str,
    reply: Option<(String, u32)>,
) -> Result<()> {
    ensure!(!text.is_empty(), "QQ message must not be empty");
    let chunks = split_text(text);
    let replies = match reply {
        Some((msg_id, msg_seq)) => chunks
            .iter()
            .enumerate()
            .map(|(index, _)| Some((msg_id.clone(), msg_seq.saturating_add(index as u32))))
            .collect(),
        None => vec![None; chunks.len()],
    };
    send_c2c_chunks(api, openid, chunks, replies).await
}

async fn send_c2c_chunks(
    api: &QqApi,
    openid: &str,
    chunks: Vec<String>,
    replies: Vec<Option<(String, u32)>>,
) -> Result<()> {
    ensure!(
        chunks.len() == replies.len(),
        "QQ chunks and reply plans differ"
    );
    for (chunk, reply) in chunks.into_iter().zip(replies) {
        let (msg_id, msg_seq) = reply.map_or((None, None), |(id, seq)| (Some(id), Some(seq)));
        // QQ renders Markdown only for rich-text messages (msg_type 2); plain-text
        // messages show the raw syntax.
        let params = C2CMessageRequest {
            msg_type: 2,
            markdown: Some(MarkdownPayload {
                content: Some(chunk),
            }),
            msg_id,
            msg_seq,
            ..Default::default()
        };
        api.send_c2c_message(openid, &params).await?;
    }
    Ok(())
}

fn split_text(text: &str) -> Vec<String> {
    split_message(text, QQ_TEXT_CHUNK_CHARS)
}

async fn download_attachment(
    host: &dyn ChannelHost,
    session_id: &SessionId,
    attachment: &QqAttachment,
    index: usize,
) -> Result<ContentBlock> {
    let raw_url = attachment.url.as_str();
    ensure!(!raw_url.is_empty(), "QQ attachment omitted URL");
    let url = if raw_url.starts_with("//") {
        format!("https:{raw_url}")
    } else {
        raw_url.to_string()
    };
    ensure!(
        url.starts_with("https://"),
        "QQ attachment URL must use HTTPS"
    );
    ensure!(
        attachment.size as usize <= QQ_MAX_FILE_BYTES,
        "QQ attachment exceeds 20 MiB"
    );
    let default_name = format!("attachment-{index}.bin");
    let response = qq_http_client()
        .get(&url)
        .timeout(Duration::from_secs(60))
        .send()
        .await
        .context("download QQ attachment")?
        .error_for_status()
        .context("QQ attachment returned an HTTP error")?;
    let mut stream = response.bytes_stream();
    let mut bytes = Vec::new();
    while let Some(chunk) = stream.next().await {
        let chunk = chunk.context("read QQ attachment")?;
        ensure!(
            bytes.len() + chunk.len() <= QQ_MAX_FILE_BYTES,
            "QQ attachment exceeds 20 MiB"
        );
        bytes.extend_from_slice(&chunk);
    }
    let fallback_mime = if attachment.content_type.is_empty() {
        "application/octet-stream"
    } else {
        attachment.content_type.as_str()
    };
    save_inbound(
        host.profile_root_path(),
        "qq",
        session_id,
        attachment.filename.as_str(),
        &default_name,
        &bytes,
        fallback_mime,
    )
    .await
}

async fn send_local_file(
    api: &QqApi,
    openid: &str,
    path: &Path,
    reply: Option<(String, u32)>,
) -> Result<()> {
    ensure!(path.is_file(), "file does not exist: {}", path.display());
    let metadata = tokio::fs::metadata(path).await?;
    ensure!(
        metadata.len() as usize <= QQ_MAX_FILE_BYTES,
        "QQ file exceeds 20 MiB"
    );
    let bytes = tokio::fs::read(path).await?;
    let file_name = path
        .file_name()
        .and_then(|value| value.to_str())
        .map(sanitize_filename)
        .filter(|value| !value.is_empty())
        .unwrap_or_else(|| "attachment.bin".to_string());
    let file_type = qq_file_type(&file_name);
    let upload_body = file_upload_body(file_type, &bytes, &file_name);
    let media = api.upload_c2c_file(openid, &upload_body).await?;
    let (msg_id, msg_seq) = reply.map_or((None, None), |(id, seq)| (Some(id), Some(seq)));
    api.send_c2c_message(
        openid,
        &C2CMessageRequest {
            msg_type: 7,
            media: Some(media),
            msg_id,
            msg_seq,
            ..Default::default()
        },
    )
    .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use aes_gcm::aead::{Aead, KeyInit, generic_array::GenericArray};
    use base64::{Engine as _, engine::general_purpose::STANDARD};

    #[test]
    fn qr_secret_decrypt_matches_official_iv_ciphertext_tag_layout() {
        let key = [0x21_u8; 32];
        let iv = [0x42_u8; 12];
        let cipher = aes_gcm::Aes256Gcm::new(GenericArray::from_slice(&key));
        let encrypted = cipher
            .encrypt(GenericArray::from_slice(&iv), b"qq-secret".as_slice())
            .unwrap();
        let mut wire = iv.to_vec();
        wire.extend_from_slice(&encrypted);
        let result = decrypt_bind_secret(&STANDARD.encode(wire), &STANDARD.encode(key)).unwrap();
        assert_eq!(result, "qq-secret");
    }

    #[test]
    fn text_chunks_preserve_message_content() {
        let text = format!("{}\n{}", "a".repeat(2000), "b".repeat(2000));
        assert_eq!(split_text(&text).concat(), text);
        assert!(
            split_text(&text)
                .iter()
                .all(|chunk| chunk.chars().count() <= QQ_TEXT_CHUNK_CHARS)
        );
    }

    #[test]
    fn permission_keyboard_uses_callback_actions() {
        let keyboard = Keyboard {
            id: None,
            content: Some(KeyboardContent {
                rows: Some(vec![KeyboardRow {
                    buttons: Some(vec![permission_button("allow", "允许", "已允许", "a", 1)]),
                }]),
            }),
        };
        let value = serde_json::to_value(keyboard).unwrap();
        assert_eq!(
            value["content"]["rows"][0]["buttons"][0]["action"]["type"],
            1
        );
        assert_eq!(
            value["content"]["rows"][0]["buttons"][0]["action"]["data"],
            "a"
        );
    }

    #[test]
    fn generic_file_upload_includes_name_but_image_upload_does_not() {
        let file = file_upload_body(4, b"hello", "report.txt");
        assert_eq!(file["file_name"], "report.txt");
        assert_eq!(file["file_data"], STANDARD.encode(b"hello"));
        let image = file_upload_body(1, b"image", "photo.png");
        assert!(image.get("file_name").is_none());
    }

    #[test]
    fn gateway_identify_and_resume_match_qq_wire_format() {
        let identify = identify_payload("QQBot TOKEN_X");
        assert_eq!(identify["op"], OP_IDENTIFY);
        assert_eq!(identify["d"]["token"], "QQBot TOKEN_X");
        assert_eq!(identify["d"]["intents"], QQ_INTENTS);
        assert_eq!(identify["d"]["shard"], json!([0, 1]));

        let resume = resume_payload("TOKEN_X", "sess-1", 42);
        assert_eq!(resume["op"], OP_RESUME);
        assert_eq!(resume["d"]["token"], "TOKEN_X");
        assert_eq!(resume["d"]["session_id"], "sess-1");
        assert_eq!(resume["d"]["seq"], 42);
    }

    #[test]
    fn c2c_and_interaction_events_deserialize_from_gateway_payload() {
        let msg: C2CMessage = serde_json::from_value(json!({
            "id": "msg-1",
            "content": "hello",
            "author": {"id": "u1", "user_openid": "open-1"},
            "attachments": [{"filename": "a.png", "content_type": "image/png", "size": 12, "url": "https://cdn.example/a.png"}]
        }))
        .unwrap();
        assert_eq!(msg.openid(), "open-1");
        assert_eq!(msg.attachments.len(), 1);

        let interaction: QqInteraction = serde_json::from_value(json!({
            "id": "int-1",
            "user_openid": "open-1",
            "data": {"resolved": {"button_data": "allow-1"}}
        }))
        .unwrap();
        assert_eq!(interaction.id.as_deref(), Some("int-1"));
        assert_eq!(interaction.data.resolved.button_data, "allow-1");
    }

    #[tokio::test]
    async fn gateway_ws_session_handles_identify_heartbeat_dispatch_reconnect_and_resume() {
        use crate::adapters::mock_http::{MockResponse, MockServer, loopback_ws_pair};

        struct RecordingSink {
            messages: Mutex<Vec<C2CMessage>>,
            interactions: Mutex<Vec<QqInteraction>>,
        }

        #[async_trait]
        impl QqGatewaySink for RecordingSink {
            async fn c2c_message_create(&self, message: C2CMessage) {
                self.messages.lock().await.push(message);
            }

            async fn interaction_create(&self, interaction: QqInteraction) {
                self.interactions.lock().await.push(interaction);
            }
        }

        let auth_server = MockServer::start(|_| {
            MockResponse::json(
                200,
                json!({ "access_token": "RAW_TOKEN_42", "expires_in": 7200 }),
            )
        })
        .await;
        let token =
            QqToken::with_token_url("app-1", "sec-1", format!("{}/token", auth_server.base_url));
        let api = QqApi::with_base_url(token, &auth_server.base_url);
        let sink = Arc::new(RecordingSink {
            messages: Mutex::new(Vec::new()),
            interactions: Mutex::new(Vec::new()),
        });
        let mut session = GatewaySession::default();
        let cancel = CancellationToken::new();

        // Connection 1: HELLO -> IDENTIFY ("QQBot RAW_TOKEN_42") -> READY -> server OP_HEARTBEAT -> C2C + INTERACTION -> OP_RECONNECT
        let (mut server_ws, client_ws) = loopback_ws_pair().await;
        let server_task = tokio::spawn(async move {
            server_ws
                .send(WsMessage::Text(
                    json!({ "op": OP_HELLO, "d": { "heartbeat_interval": 60_000 } })
                        .to_string()
                        .into(),
                ))
                .await
                .unwrap();

            let identify_frame = match server_ws.next().await.unwrap().unwrap() {
                WsMessage::Text(text) => serde_json::from_str::<Value>(&text).unwrap(),
                other => panic!("expected IDENTIFY text frame, got {other:?}"),
            };
            assert_eq!(identify_frame["op"], OP_IDENTIFY);
            assert_eq!(identify_frame["d"]["token"], "QQBot RAW_TOKEN_42");
            assert_eq!(identify_frame["d"]["intents"], QQ_INTENTS);

            server_ws
                .send(WsMessage::Text(
                    json!({ "op": OP_DISPATCH, "s": 1, "t": "READY", "d": { "session_id": "sess-xyz" } })
                        .to_string()
                        .into(),
                ))
                .await
                .unwrap();
            server_ws
                .send(WsMessage::Text(
                    json!({
                        "op": OP_DISPATCH,
                        "s": 7,
                        "t": "C2C_MESSAGE_CREATE",
                        "d": {
                            "id": "msg-77",
                            "content": "hello from mock qq",
                            "author": { "id": "u1", "user_openid": "open-1" }
                        }
                    })
                    .to_string()
                    .into(),
                ))
                .await
                .unwrap();
            server_ws
                .send(WsMessage::Text(
                    json!({
                        "op": OP_DISPATCH,
                        "s": 8,
                        "t": "INTERACTION_CREATE",
                        "d": {
                            "id": "int-88",
                            "user_openid": "open-1",
                            "data": { "resolved": { "button_data": "allow-9" } }
                        }
                    })
                    .to_string()
                    .into(),
                ))
                .await
                .unwrap();
            // Trigger immediate heartbeat from server to verify client replies with latest seq=8.
            server_ws
                .send(WsMessage::Text(
                    json!({ "op": OP_HEARTBEAT }).to_string().into(),
                ))
                .await
                .unwrap();
            let hb = match server_ws.next().await.unwrap().unwrap() {
                WsMessage::Text(text) => serde_json::from_str::<Value>(&text).unwrap(),
                other => panic!("expected HEARTBEAT text frame, got {other:?}"),
            };
            assert_eq!(hb["op"], OP_HEARTBEAT);
            assert_eq!(hb["d"], 8);

            server_ws
                .send(WsMessage::Text(
                    json!({ "op": OP_RECONNECT }).to_string().into(),
                ))
                .await
                .unwrap();
        });

        run_gateway_session(client_ws, &api, &sink, &mut session, &cancel)
            .await
            .unwrap();
        server_task.await.unwrap();
        assert_eq!(session.session_id.as_deref(), Some("sess-xyz"));
        assert_eq!(session.last_seq, Some(8));

        // Give spawned dispatch handlers a brief moment to record events.
        for _ in 0..20 {
            if !sink.messages.lock().await.is_empty() && !sink.interactions.lock().await.is_empty()
            {
                break;
            }
            sleep(Duration::from_millis(10)).await;
        }
        assert_eq!(sink.messages.lock().await.len(), 1);
        assert_eq!(sink.messages.lock().await[0].content, "hello from mock qq");
        assert_eq!(sink.interactions.lock().await.len(), 1);
        assert_eq!(
            sink.interactions.lock().await[0].data.resolved.button_data,
            "allow-9"
        );

        // Connection 2: HELLO -> RESUME (raw token WITHOUT "QQBot " prefix, exact session_id & seq=8)
        let (mut server_ws2, client_ws2) = loopback_ws_pair().await;
        let server_task2 = tokio::spawn(async move {
            server_ws2
                .send(WsMessage::Text(
                    json!({ "op": OP_HELLO, "d": { "heartbeat_interval": 60_000 } })
                        .to_string()
                        .into(),
                ))
                .await
                .unwrap();
            let resume_frame = match server_ws2.next().await.unwrap().unwrap() {
                WsMessage::Text(text) => serde_json::from_str::<Value>(&text).unwrap(),
                other => panic!("expected RESUME text frame, got {other:?}"),
            };
            assert_eq!(resume_frame["op"], OP_RESUME);
            assert_eq!(resume_frame["d"]["token"], "RAW_TOKEN_42");
            assert_eq!(resume_frame["d"]["session_id"], "sess-xyz");
            assert_eq!(resume_frame["d"]["seq"], 8);

            // OP_INVALID_SESSION must clear stored session_id and last_seq.
            server_ws2
                .send(WsMessage::Text(
                    json!({ "op": OP_INVALID_SESSION, "d": false })
                        .to_string()
                        .into(),
                ))
                .await
                .unwrap();
        });

        run_gateway_session(client_ws2, &api, &sink, &mut session, &cancel)
            .await
            .unwrap();
        server_task2.await.unwrap();
        assert!(session.session_id.is_none());
        assert!(session.last_seq.is_none());
    }
}
