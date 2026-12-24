mod api;
mod crypto;

use std::path::{Path, PathBuf};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

use anyhow::{Context, Result, bail};
use async_trait::async_trait;
use dwo_agent_service::{ContentBlock, MessageContent, SessionId};
use serde::Serialize;
use tokio::sync::Mutex;
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use self::api::{
    BACKOFF_DELAY, DEFAULT_BASE_URL, DEFAULT_LONG_POLL_TIMEOUT, InboundMessage, LoginStatus,
    MAX_CONSECUTIVE_FAILURES, MediaInfo, MediaType, QrLoginSession, RETRY_DELAY,
    STALE_TOKEN_ERRCODE, STALE_TOKEN_PAUSE, WEIXIN_TEXT_CHUNK_CHARS, WeixinApi,
    parse_inbound_message, should_process, sleep_or_cancel,
};
#[cfg(test)]
use self::api::{GetUpdatesResponse, validate_send_message_response};
#[cfg(test)]
use self::crypto::{
    aes_ecb_decrypt, aes_ecb_encrypt, aes_ecb_padded_size, bytes_to_hex, hex_to_bytes,
    parse_aes_key,
};
use crate::core::bridge::{
    ChannelIngress, ConversationId, ConversationTransport, InboundOutcome, SelectedSessionState,
    dispatch_inbound,
};
use crate::core::gateway::{
    ChannelAdapter, ChannelBinder, ChannelRuntime, ChannelStarter, PreparedChannel,
};
use crate::core::manager::{
    PendingBindStore, PendingLookup, WeixinChannelState, WeixinSecret, WeixinTransportState,
};
#[cfg(test)]
use crate::shared::attachments::file_uri_from_path;
use crate::shared::attachments::{local_file_resource, media_mime_type, reserve_inbound_path};
use crate::shared::render::split_message_trimmed;
use crate::{
    ChannelBindingProgress, ChannelHost, ChannelKind, ChannelManager, ChannelPollParams, OutputMode,
};

#[derive(Debug, Clone, Serialize)]
struct WeixinLoginStart {
    binding_id: String,
    qrcode: String,
}

struct PendingLogin {
    qrcode: String,
    api: Arc<WeixinApi>,
}

/// 拉一枪微信二维码 —— 上游接口无超时兜底，这儿包一层：每枪 15s，失败再补一枪。
async fn request_weixin_qrcode(api: &WeixinApi, existing: &[String]) -> Result<QrLoginSession> {
    const ATTEMPT_TIMEOUT: Duration = Duration::from_secs(15);
    let mut last_error: Option<anyhow::Error> = None;
    for attempt in 1..=2 {
        match tokio::time::timeout(ATTEMPT_TIMEOUT, api.start_qr_login(existing)).await {
            Ok(Ok(session)) => return Ok(session),
            Ok(Err(error)) => {
                tracing::warn!(attempt, error = %error, "weixin qrcode request failed");
                last_error = Some(error);
            }
            Err(_) => {
                tracing::warn!(attempt, "weixin qrcode request timed out");
                last_error = Some(anyhow::anyhow!("weixin qrcode request timed out"));
            }
        }
    }
    Err(last_error.unwrap_or_else(|| anyhow::anyhow!("weixin qrcode request failed")))
}

pub struct WeixinAdapter {
    pending: PendingBindStore<Arc<Mutex<PendingLogin>>>,
}

impl WeixinAdapter {
    pub fn new() -> Self {
        Self {
            pending: PendingBindStore::new(),
        }
    }
}

#[async_trait]
impl ChannelBinder for WeixinAdapter {
    async fn begin_bind(
        &self,
        _host: Arc<dyn ChannelHost>,
        channels: Arc<ChannelManager>,
    ) -> Result<serde_json::Value> {
        let api = Arc::new(WeixinApi::new(DEFAULT_BASE_URL, String::new()));
        let existing = channels.existing_weixin_tokens().await?;
        self.pending
            .retain_fresh(|slot| slot.try_lock().is_err())
            .await;
        let session = request_weixin_qrcode(&api, &existing).await?;
        let binding_id = format!("binding-{}", Uuid::new_v4());
        let qrcode = session.qrcode_img_content;
        self.pending
            .insert(
                binding_id.clone(),
                Arc::new(Mutex::new(PendingLogin {
                    qrcode: session.qrcode,
                    api,
                })),
                Duration::from_secs(15 * 60),
                false,
            )
            .await;
        Ok(serde_json::to_value(WeixinLoginStart {
            binding_id,
            qrcode,
        })?)
    }

    async fn poll_bind(
        &self,
        _host: Arc<dyn ChannelHost>,
        channels: Arc<ChannelManager>,
        params: ChannelPollParams,
    ) -> Result<ChannelBindingProgress> {
        let binding_id = params.binding_id.as_str();
        let login_slot = match self.pending.get_cloned(binding_id).await {
            PendingLookup::Found(slot) => slot,
            PendingLookup::Expired => return Ok(ChannelBindingProgress::Expired),
            PendingLookup::Missing => bail!("unknown or completed binding: {binding_id}"),
        };
        let login = login_slot.lock().await;
        let status = login
            .api
            .poll_qr_status(&login.qrcode, params.verify_code.as_deref())
            .await?;
        let (progress, completed) = match status {
            LoginStatus::Wait => (ChannelBindingProgress::Waiting, false),
            LoginStatus::Scanned => (ChannelBindingProgress::Scanned, false),
            LoginStatus::Expired => (ChannelBindingProgress::Expired, true),
            LoginStatus::NeedVerifyCode => (ChannelBindingProgress::NeedVerifyCode, false),
            LoginStatus::Confirmed {
                bot_token,
                ilink_bot_id,
                base_url,
                ilink_user_id,
            } => {
                channels
                    .save_weixin(WeixinSecret {
                        bot_token,
                        base_url,
                        ilink_bot_id,
                        bound_user_id: ilink_user_id,
                    })
                    .await?;
                let channel = channels.summary(ChannelKind::Weixin).await?;
                (ChannelBindingProgress::Confirmed { channel }, true)
            }
            LoginStatus::VerifyCodeBlocked | LoginStatus::BindedRedirect => (
                ChannelBindingProgress::Failed {
                    message: "Weixin rejected this QR login".to_string(),
                },
                true,
            ),
        };
        drop(login);
        if completed {
            self.pending
                .remove_if(binding_id, |current| Arc::ptr_eq(current, &login_slot))
                .await;
        }
        Ok(progress)
    }

    async fn cancel_bind(&self, binding_id: &str) {
        self.pending.remove(binding_id).await;
    }

    async fn clear_pending_binds(&self) {
        self.pending.clear().await;
    }
}

struct WeixinStarter {
    host: Arc<dyn ChannelHost>,
    target: String,
    media_input: bool,
    bot_token: String,
    base_url: String,
    state: Arc<Mutex<WeixinChannelState>>,
    api_ref: Arc<OnceLock<Arc<WeixinApi>>>,
    conversation: Arc<WeixinConversation>,
}

pub struct RunningWeixin {
    api: Arc<WeixinApi>,
    target: String,
    conversation: Arc<WeixinConversation>,
    cancel: CancellationToken,
    client_task: tokio::task::JoinHandle<()>,
}

#[async_trait]
impl ChannelAdapter for WeixinAdapter {
    async fn prepare(
        &self,
        host: Arc<dyn ChannelHost>,
        channels: Arc<ChannelManager>,
        account_id: &str,
    ) -> Result<PreparedChannel> {
        let (config, state, secret) = channels
            .load_account::<WeixinSecret, WeixinChannelState>(ChannelKind::Weixin, account_id)
            .await?;
        secret.validate()?;
        let target = secret.bound_user_id.clone();
        let (session_state, selected_session_id) =
            SelectedSessionState::new(channels, ChannelKind::Weixin, account_id, state);
        let state = session_state.state().clone();
        let api_ref = Arc::new(OnceLock::new());
        let conversation = Arc::new(WeixinConversation {
            target: target.clone(),
            session_state,
            api: api_ref.clone(),
        });
        Ok(PreparedChannel {
            conversation: ConversationId::new("weixin", account_id),
            replay_turns: config.replay_turns,
            // Weixin only ever posts the final answer: the platform rate-limits
            // per-user sends, so a stored `immediate` degrades to `last`.
            output_mode: OutputMode::Last,
            selected_session_id,
            transport: conversation.clone(),
            starter: Box::new(WeixinStarter {
                host,
                target,
                media_input: true,
                bot_token: secret.bot_token,
                base_url: secret.base_url,
                state,
                api_ref,
                conversation,
            }),
        })
    }
}

#[async_trait]
impl ChannelStarter for WeixinStarter {
    async fn start(
        self: Box<Self>,
        ingress: Arc<dyn ChannelIngress>,
    ) -> Result<Box<dyn ChannelRuntime>> {
        let api = Arc::new(WeixinApi::new(&self.base_url, self.bot_token));
        let (context_tokens, context_token_sends, initial_sync_buf) = {
            let state = self.state.lock().await;
            (
                state.adapter.context_tokens.clone(),
                state.adapter.context_token_sends.clone(),
                state.adapter.sync_buf.clone(),
            )
        };
        api.import_context_tokens(context_tokens, context_token_sends);
        let _ = self.api_ref.set(api.clone());

        let cancel = CancellationToken::new();
        let handler = WeixinHandler {
            host: self.host.clone(),
            bound_user_id: self.target.clone(),
            media_input: self.media_input,
            ingress,
            api: api.clone(),
            conversation: self.conversation.clone(),
        };
        let task_cancel = cancel.clone();
        let client_task = tokio::spawn(async move {
            run_weixin_monitor(handler, initial_sync_buf, task_cancel).await;
        });
        Ok(Box::new(RunningWeixin {
            api,
            target: self.target,
            conversation: self.conversation,
            cancel,
            client_task,
        }))
    }
}

#[async_trait]
impl ChannelRuntime for RunningWeixin {
    async fn stop(self: Box<Self>) {
        self.cancel.cancel();
        let mut client_task = self.client_task;
        if tokio::time::timeout(Duration::from_secs(5), &mut client_task)
            .await
            .is_err()
        {
            client_task.abort();
        }
    }

    async fn send_message(&self, text: &str) -> Result<()> {
        self.conversation.deliver(text).await
    }

    async fn send_file(&self, path: &Path) -> Result<()> {
        if !path.is_file() {
            bail!("file does not exist: {}", path.display());
        }
        let context_token = self.api.get_context_token(&self.target);
        self.api
            .send_media(&self.target, path, context_token.as_deref())
            .await?;
        self.conversation
            .persist_runtime_best_effort("outbound")
            .await;
        Ok(())
    }
}

struct WeixinConversation {
    target: String,
    session_state: SelectedSessionState<WeixinTransportState>,
    api: Arc<OnceLock<Arc<WeixinApi>>>,
}

fn is_context_token_error(error: &anyhow::Error) -> bool {
    let text = format!("{error:#}");
    text.contains("ret=-2") || text.contains("ret=-14")
}

impl WeixinConversation {
    fn api(&self) -> Result<Arc<WeixinApi>> {
        self.api
            .get()
            .cloned()
            .context("Weixin client is not ready")
    }

    async fn save_runtime(&self, sync_buf: Option<&str>) -> Result<()> {
        let snapshot = self.api.get().map(|api| api.export_context_state());
        self.session_state
            .update_and_save(|state| {
                if let Some(sync_buf) = sync_buf {
                    state.adapter.sync_buf = Some(sync_buf.to_string());
                }
                if let Some((tokens, sends)) = snapshot {
                    state.adapter.context_tokens = tokens;
                    state.adapter.context_token_sends = sends;
                }
            })
            .await
    }

    async fn persist_runtime_best_effort(&self, state: &'static str) {
        if let Err(error) = self.save_runtime(None).await {
            tracing::warn!(
                event = "channel.runtime_save_failed",
                channel = "weixin",
                state,
                error = %format!("{error:#}"),
                "save channel runtime state failed"
            );
        }
    }

    /// Send now, or remember the text when WeChat rejected the context token.
    async fn deliver(&self, text: &str) -> Result<()> {
        match self.deliver_chunks(text).await {
            Ok(()) => Ok(()),
            Err(error) if is_context_token_error(&error) => {
                self.session_state.defer_text(text).await;
                Err(error)
            }
            Err(error) => Err(error),
        }
    }

    async fn deliver_chunks(&self, text: &str) -> Result<()> {
        let api = self.api()?;
        let mut first_error = None;
        let mut any_sent = false;
        for chunk in split_logical_message(text) {
            let context_token = api.get_context_token(&self.target);
            match api
                .send_text(&self.target, &chunk, context_token.as_deref())
                .await
            {
                Ok(()) => any_sent = true,
                Err(error) => {
                    if is_context_token_error(&error)
                        && let Some(token) = context_token.as_deref()
                    {
                        // The rest of this message would fail the same way.
                        api.invalidate_context_token(&self.target, token);
                    }
                    if first_error.is_none() {
                        first_error = Some(error);
                    }
                    if first_error
                        .as_ref()
                        .is_some_and(|error: &anyhow::Error| is_context_token_error(error))
                    {
                        break;
                    }
                }
            }
        }
        if any_sent {
            self.persist_runtime_best_effort("outbound").await;
        }
        if let Some(error) = first_error {
            return Err(error);
        }
        Ok(())
    }

    /// A fresh inbound `context_token` re-arms replies; flush what was held.
    async fn flush_undelivered(&self) {
        let queued = self.session_state.take_deferred().await;
        if queued.is_empty() {
            return;
        }
        let mut failed_at = None;
        for (index, text) in queued.iter().enumerate() {
            if let Err(error) = self.deliver_chunks(text).await {
                tracing::warn!(
                    event = "channel.weixin_deferred_send_failed",
                    error = %format!("{error:#}"),
                    "send deferred Weixin message failed"
                );
                failed_at = Some(index);
                break;
            }
        }
        if let Some(index) = failed_at {
            self.session_state
                .restore_deferred(queued[index..].to_vec())
                .await;
        }
    }
}

#[async_trait]
impl ConversationTransport for WeixinConversation {
    fn completion_settle(&self) -> std::time::Duration {
        // A turn can be followed by a background wake that carries the real
        // result. WeChat only allows a handful of replies per inbound message,
        // so wait briefly and post the latest answer once.
        std::time::Duration::from_secs(2)
    }

    async fn send_text(&self, text: &str) -> Result<()> {
        self.deliver(text).await
    }

    async fn save_selected_session(&self, session_id: Option<&str>) -> Result<()> {
        self.session_state.save_selected_session(session_id).await
    }
}

struct WeixinHandler {
    host: Arc<dyn ChannelHost>,
    bound_user_id: String,
    media_input: bool,
    ingress: Arc<dyn ChannelIngress>,
    api: Arc<WeixinApi>,
    conversation: Arc<WeixinConversation>,
}

async fn run_weixin_monitor(
    handler: WeixinHandler,
    initial_sync_buf: Option<String>,
    cancel: CancellationToken,
) {
    handler.api.notify_start().await;

    let mut get_updates_buf = initial_sync_buf.unwrap_or_default();
    let mut next_timeout = DEFAULT_LONG_POLL_TIMEOUT;
    let mut consecutive_failures: u32 = 0;
    let mut stale_until: Option<Instant> = None;

    loop {
        if cancel.is_cancelled() {
            break;
        }
        if let Some(until) = stale_until {
            let now = Instant::now();
            if now < until {
                sleep_or_cancel(until - now, &cancel).await;
                continue;
            }
            stale_until = None;
        }

        let resp = tokio::select! {
            () = cancel.cancelled() => break,
            result = handler.api.get_updates(&get_updates_buf, next_timeout) => {
                match result {
                    Ok(resp) => resp,
                    Err(error) => {
                        consecutive_failures += 1;
                        tracing::warn!(
                            failures = consecutive_failures,
                            error = %error,
                            "Weixin getUpdates failed"
                        );
                        let delay = if consecutive_failures >= MAX_CONSECUTIVE_FAILURES {
                            consecutive_failures = 0;
                            BACKOFF_DELAY
                        } else {
                            RETRY_DELAY
                        };
                        sleep_or_cancel(delay, &cancel).await;
                        continue;
                    }
                }
            }
        };

        if let Some(timeout_ms) = resp.longpolling_timeout_ms
            && timeout_ms > 0
        {
            next_timeout = Duration::from_millis(timeout_ms);
        }

        let is_error = resp.ret.unwrap_or(0) != 0 || resp.errcode.unwrap_or(0) != 0;
        if is_error {
            let errcode = resp.errcode.or(resp.ret).unwrap_or(0);
            if errcode == STALE_TOKEN_ERRCODE {
                stale_until = Some(Instant::now() + STALE_TOKEN_PAUSE);
                consecutive_failures = 0;
                tracing::error!(
                    errcode,
                    pause_min = STALE_TOKEN_PAUSE.as_secs() / 60,
                    "Weixin bot token is stale, pausing poll loop"
                );
                sleep_or_cancel(STALE_TOKEN_PAUSE, &cancel).await;
                continue;
            }
            consecutive_failures += 1;
            tracing::warn!(
                ret = resp.ret,
                errcode = resp.errcode,
                errmsg = resp.errmsg.as_deref().unwrap_or(""),
                failures = consecutive_failures,
                "Weixin getUpdates API error"
            );
            let delay = if consecutive_failures >= MAX_CONSECUTIVE_FAILURES {
                consecutive_failures = 0;
                BACKOFF_DELAY
            } else {
                RETRY_DELAY
            };
            sleep_or_cancel(delay, &cancel).await;
            continue;
        }

        consecutive_failures = 0;

        let msgs = resp.msgs.unwrap_or_default();
        let mut token_changed = false;
        for msg in &msgs {
            if !should_process(msg) {
                continue;
            }
            if let (Some(from), Some(token)) = (&msg.from_user_id, &msg.context_token)
                && handler.api.set_context_token(from, token)
            {
                token_changed = true;
            }
        }

        let new_buf = resp
            .get_updates_buf
            .as_deref()
            .or(resp.sync_buf.as_deref())
            .filter(|value| !value.is_empty());
        if let Some(new_buf) = new_buf {
            get_updates_buf = new_buf.to_string();
        }
        if (new_buf.is_some() || token_changed)
            && let Err(error) = handler.conversation.save_runtime(new_buf).await
        {
            tracing::warn!(
                event = "channel.runtime_save_failed",
                channel = "weixin",
                state = "sync",
                error = %format!("{error:#}"),
                "save channel runtime state failed"
            );
        }
        if token_changed {
            handler.conversation.flush_undelivered().await;
        }

        for msg in msgs {
            if !should_process(&msg) {
                continue;
            }
            let inbound = parse_inbound_message(&msg);
            handler.on_message(&inbound).await;
        }
    }

    handler.api.notify_stop().await;
    handler
        .conversation
        .persist_runtime_best_effort("shutdown")
        .await;
}

impl WeixinHandler {
    async fn on_message(&self, msg: &InboundMessage) {
        if msg.from != self.bound_user_id {
            return;
        }
        let text = msg.body.as_deref().unwrap_or("").trim();
        if text.is_empty() && msg.media.is_none() {
            return;
        }
        if let Err(error) = self.handle_inbound(msg, text).await
            && self
                .api
                .send_text(
                    &msg.from,
                    &format!("dwoagent error: {error:#}"),
                    msg.context_token.as_deref(),
                )
                .await
                .is_ok()
        {
            self.conversation
                .persist_runtime_best_effort("outbound")
                .await;
        }
    }

    async fn handle_inbound(&self, msg: &InboundMessage, text: &str) -> Result<()> {
        let mut typing_started = false;
        let outcome = dispatch_inbound(self.ingress.as_ref(), text, false, |session_id| {
            let typing_started = &mut typing_started;
            async move {
                *typing_started = match self
                    .api
                    .send_typing(&msg.from, msg.context_token.as_deref(), true)
                    .await
                {
                    Ok(()) => true,
                    Err(error) => {
                        tracing::warn!(
                            event = "channel.typing_send_failed",
                            channel = "weixin",
                            error = %error,
                            "send channel typing indicator failed"
                        );
                        false
                    }
                };
                self.prompt_content(msg, text, &session_id).await
            }
        })
        .await;
        match outcome {
            Ok(InboundOutcome::CommandReplies(messages)) => {
                let mut any_sent = false;
                let mut send_result = Ok(());
                for message in messages {
                    for chunk in split_logical_message(&message) {
                        match self
                            .api
                            .send_text(&msg.from, &chunk, msg.context_token.as_deref())
                            .await
                        {
                            Ok(()) => any_sent = true,
                            Err(error) => {
                                send_result = Err(error);
                                break;
                            }
                        }
                    }
                    if send_result.is_err() {
                        break;
                    }
                }
                if any_sent {
                    self.conversation
                        .persist_runtime_best_effort("outbound")
                        .await;
                }
                send_result
            }
            Ok(InboundOutcome::PromptSubmitted) => Ok(()),
            Err(error) => {
                if typing_started
                    && let Err(cancel_error) = self
                        .api
                        .send_typing(&msg.from, msg.context_token.as_deref(), false)
                        .await
                {
                    tracing::warn!(
                        event = "channel.typing_cancel_failed",
                        channel = "weixin",
                        error = %cancel_error,
                        "cancel channel typing indicator failed"
                    );
                }
                Err(error)
            }
        }
    }

    async fn prompt_content(
        &self,
        msg: &InboundMessage,
        text: &str,
        session_id: &SessionId,
    ) -> Result<MessageContent> {
        let mut blocks = Vec::new();
        if !text.is_empty() {
            blocks.push(ContentBlock::text(text));
        }
        if let Some(media) = &msg.media {
            if !self.media_input {
                bail!("Weixin media input is disabled");
            }
            let path = self.download_media(media, session_id).await?;
            blocks.push(resource_link_for_media(&path, media.media_type)?);
        }
        Ok(MessageContent::blocks(blocks))
    }

    async fn download_media(&self, media: &MediaInfo, session_id: &SessionId) -> Result<PathBuf> {
        let default_name = default_media_filename(media.media_type);
        let destination = reserve_inbound_path(
            self.host.profile_root_path(),
            "weixin",
            session_id,
            media.file_name.as_deref().unwrap_or(""),
            &default_name,
        )
        .await?;
        self.api.download_media(media, &destination).await
    }
}

fn default_media_filename(media_type: MediaType) -> String {
    match media_type {
        MediaType::Image => "image.jpg",
        MediaType::Video => "video.mp4",
        MediaType::Voice => "voice.dat",
        MediaType::File => "file.bin",
    }
    .to_string()
}

fn resource_link_for_media(path: &Path, media_type: MediaType) -> Result<ContentBlock> {
    let fallback = match media_type {
        MediaType::Image => "image/jpeg",
        MediaType::Voice => "audio/mpeg",
        MediaType::Video => "video/mp4",
        MediaType::File => "application/octet-stream",
    };
    let mime_type = media_mime_type(path, fallback);
    local_file_resource(path, &mime_type)
}

fn split_logical_message(text: &str) -> Vec<String> {
    split_message_trimmed(text, WEIXIN_TEXT_CHUNK_CHARS)
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::Engine as _;
    use base64::engine::general_purpose::STANDARD as BASE64_STANDARD;

    #[test]
    fn dead_context_tokens_are_recognized_and_bounded_in_the_defer_queue() {
        assert!(is_context_token_error(&anyhow::anyhow!(
            "Weixin sendMessage failed (ret=-2): prepare failed"
        )));
        assert!(is_context_token_error(&anyhow::anyhow!(
            "Weixin sendMessage failed (ret=-14): stale token"
        )));
        assert!(!is_context_token_error(&anyhow::anyhow!(
            "connection reset by peer"
        )));
    }

    #[test]
    fn logical_messages_split_at_the_shared_channel_limit() {
        let text = "字".repeat(WEIXIN_TEXT_CHUNK_CHARS * 2 + 5);
        let chunks = split_logical_message(&text);

        assert_eq!(chunks.len(), 3);
        assert!(
            chunks
                .iter()
                .all(|chunk| chunk.chars().count() <= WEIXIN_TEXT_CHUNK_CHARS)
        );
        assert_eq!(chunks.concat(), text);
    }

    #[test]
    fn media_resource_includes_file_uri_mime_size_and_local_path() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("paper example.pdf");
        std::fs::write(&path, b"pdf").unwrap();

        let block = resource_link_for_media(&path, MediaType::File).unwrap();
        let ContentBlock::ResourceLink {
            uri,
            mime_type,
            description,
            size,
            ..
        } = block
        else {
            panic!("expected resource link");
        };
        assert!(uri.ends_with("paper%20example.pdf"));
        assert_eq!(mime_type.as_deref(), Some("application/pdf"));
        assert_eq!(size, Some(3));
        assert!(description.unwrap().contains("paper example.pdf"));
    }

    #[test]
    fn windows_verbatim_paths_are_hidden_in_file_uris() {
        let path = Path::new(r"\\?\C:\Users\Example User\paper.pdf");
        assert_eq!(
            file_uri_from_path(path),
            "file:///C:/Users/Example%20User/paper.pdf"
        );
    }

    #[test]
    fn aes_ecb_encrypt_decrypt_roundtrip_and_padding() {
        let key = [0xABu8; 16];
        for len in [0usize, 1, 15, 16, 17, 31, 32, 63] {
            let plaintext: Vec<u8> = (0..len).map(|i| (i % 251) as u8).collect();
            let ciphertext = aes_ecb_encrypt(&plaintext, &key);
            assert_eq!(ciphertext.len(), aes_ecb_padded_size(len));
            assert_eq!(aes_ecb_decrypt(&ciphertext, &key).unwrap(), plaintext);
        }
        assert!(aes_ecb_decrypt(&[0u8; 15], &key).is_err());
        assert!(aes_ecb_decrypt(&[], &key).is_err());
    }

    #[test]
    fn parse_aes_key_handles_raw_16_and_hex_32_and_rejects_invalid() {
        let raw = [0x01u8; 16];
        let raw_b64 = BASE64_STANDARD.encode(raw);
        assert_eq!(parse_aes_key(&raw_b64).unwrap(), raw);

        let hex_str = "0123456789abcdef0123456789abcdef";
        let hex_b64 = BASE64_STANDARD.encode(hex_str.as_bytes());
        assert_eq!(
            parse_aes_key(&hex_b64).unwrap().as_slice(),
            hex_to_bytes(hex_str).unwrap().as_slice()
        );

        let bad = BASE64_STANDARD.encode([0u8; 5]);
        assert!(parse_aes_key(&bad).is_err());
    }

    #[test]
    fn validate_send_message_response_handles_empty_missing_zero_and_error() {
        assert!(validate_send_message_response("").is_ok());
        assert!(validate_send_message_response("  \n").is_ok());
        assert!(validate_send_message_response("{}").is_ok());
        assert!(validate_send_message_response(r#"{"message_id":42}"#).is_ok());
        assert!(validate_send_message_response(r#"{"ret":0}"#).is_ok());
        assert!(validate_send_message_response(r#"{"ret":-14,"errmsg":"stale"}"#).is_err());
        assert!(validate_send_message_response("not json").is_err());
    }

    #[test]
    fn inbound_message_parses_quote_voice_image_hex_key_and_unknown_items() {
        let json = r#"{
            "ret": 0,
            "msgs": [
                {
                    "message_type": 1,
                    "from_user_id": "u1",
                    "context_token": "ctx-1",
                    "item_list": [
                        {
                            "type": 1,
                            "text_item": { "text": "reply" },
                            "ref_msg": {
                                "title": "Alice",
                                "message_item": { "type": 1, "text_item": { "text": "orig" } }
                            }
                        },
                        {
                            "type": 2,
                            "image_item": {
                                "aeskey": "00112233445566778899aabbccddeeff",
                                "media": { "encrypt_query_param": "p1" }
                            }
                        }
                    ]
                },
                {
                    "message_type": 1,
                    "from_user_id": "u1",
                    "item_list": [
                        { "type": 3, "voice_item": { "text": "spoken text", "media": { "encrypt_query_param": "v1" } } },
                        { "type": 99 }
                    ]
                },
                {
                    "message_type": 2,
                    "from_user_id": "bot"
                }
            ]
        }"#;
        let resp: GetUpdatesResponse = serde_json::from_str(json).unwrap();
        let msgs = resp.msgs.unwrap();
        assert!(should_process(&msgs[0]));
        assert!(should_process(&msgs[1]));
        assert!(!should_process(&msgs[2]));

        let first = parse_inbound_message(&msgs[0]);
        assert_eq!(first.body.as_deref(), Some("[引用: Alice | orig]\nreply"));
        let media = first.media.unwrap();
        assert_eq!(media.media_type, MediaType::Image);
        let key = parse_aes_key(media.aes_key_base64.as_deref().unwrap()).unwrap();
        assert_eq!(bytes_to_hex(&key), "00112233445566778899aabbccddeeff");

        let second = parse_inbound_message(&msgs[1]);
        assert_eq!(second.body.as_deref(), Some("spoken text"));
        assert!(second.media.is_none());
    }
}
