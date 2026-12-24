mod api;

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use anyhow::{Context, Result, bail, ensure};
use async_trait::async_trait;
use dwo_agent_service::{
    ActiveToolCall, ContentBlock, MessageContent, PendingPermission, SessionId, TurnId,
};
use serde::Serialize;
use serde_json::Value;
use tokio::sync::Mutex;
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

pub(crate) use self::api::TgUpdate;
#[cfg(test)]
use self::api::rich_message_body;
use self::api::{
    InlineKeyboardButton, InlineKeyboardMarkup, TELEGRAM_POLL_TIMEOUT_SECS, TelegramApi,
    TgCallbackQuery, TgMessage,
};
use crate::core::bridge::{
    ChannelIngress, ConversationId, ConversationTransport, InboundOutcome, LiveStream,
    SelectedSessionState, dispatch_inbound,
};
use crate::core::command::command_descriptions_for;
use crate::core::gateway::{
    ChannelAdapter, ChannelBinder, ChannelRuntime, ChannelStarter, PreparedChannel,
};
use crate::core::manager::{ChannelState, PendingBindStore, PendingLookup, TelegramSecret};
use crate::core::outbox::DeferredTransport;
use crate::core::permission::{PermissionActionStore, register_pair, remove_group, take_action};
use crate::shared::attachments::{local_file_resource, media_mime_type, reserve_inbound_path};
use crate::shared::markdown::{FenceState, balance_fences};
use crate::shared::render::{CHANNEL_TEXT_CHUNK_CHARS, render_permission_request, split_message};
use crate::{
    ChannelBindingProgress, ChannelHost, ChannelKind, ChannelLanguage, ChannelManager,
    ChannelPollParams,
};

const TELEGRAM_TEXT_CHUNK_CHARS: usize = CHANNEL_TEXT_CHUNK_CHARS;

#[derive(Debug, Clone, Serialize)]
struct TelegramBindStart {
    binding_id: String,
    code: String,
    bot_username: String,
}

struct PendingTelegramBind {
    api: TelegramApi,
    bot_token: String,
    bot_id: u64,
    bot_username: String,
    code: String,
    offset: i64,
}

pub struct TelegramAdapter {
    pending: PendingBindStore<PendingTelegramBind>,
}

impl TelegramAdapter {
    pub fn new() -> Self {
        Self {
            pending: PendingBindStore::new(),
        }
    }
}

#[async_trait]
impl ChannelBinder for TelegramAdapter {
    async fn begin_bind(
        &self,
        _host: Arc<dyn ChannelHost>,
        channels: Arc<ChannelManager>,
    ) -> Result<Value> {
        let config = channels.config(ChannelKind::Telegram);
        let proxy = config.proxy.as_deref();
        let token = channels.load_telegram_token().await?;
        let api = TelegramApi::new(&token, proxy, true)?;
        let me = api
            .get_me()
            .await
            .map_err(|error| anyhow::anyhow!("{}", telegram_connect_hint(&error, proxy)))?;
        channels
            .ensure_new_account(ChannelKind::Telegram, &me.id.to_string(), "")
            .await?;
        let binding_id = format!("binding-{}", Uuid::new_v4());
        let code = Uuid::new_v4().simple().to_string()[..8].to_ascii_uppercase();
        let bot_username = me.username.unwrap_or_default();
        self.pending
            .insert(
                binding_id.clone(),
                PendingTelegramBind {
                    api,
                    bot_token: token,
                    bot_id: me.id,
                    bot_username: bot_username.clone(),
                    code: code.clone(),
                    offset: 0,
                },
                Duration::from_secs(10 * 60),
                true,
            )
            .await;
        Ok(serde_json::to_value(TelegramBindStart {
            binding_id,
            code,
            bot_username,
        })?)
    }

    async fn poll_bind(
        &self,
        _host: Arc<dyn ChannelHost>,
        channels: Arc<ChannelManager>,
        params: ChannelPollParams,
    ) -> Result<ChannelBindingProgress> {
        let binding_id = params.binding_id.as_str();
        let (api, code, offset, bot_id, bot_username, bot_token) = match self
            .pending
            .with_entry_mut(binding_id, |binding| {
                (
                    binding.api.clone(),
                    binding.code.clone(),
                    binding.offset,
                    binding.bot_id,
                    binding.bot_username.clone(),
                    binding.bot_token.clone(),
                )
            })
            .await
        {
            PendingLookup::Found(tuple) => tuple,
            PendingLookup::Expired => return Ok(ChannelBindingProgress::Expired),
            PendingLookup::Missing => bail!("unknown or completed binding: {binding_id}"),
        };

        let updates = api.get_updates(offset, 100, 0).await?;
        let next_offset = updates
            .last()
            .map_or(offset, |update| update.update_id.saturating_add(1));
        let matched = updates
            .iter()
            .find_map(|update| telegram_bind_identity(update, &code));

        match self
            .pending
            .with_entry_mut(binding_id, |binding| binding.offset = next_offset)
            .await
        {
            PendingLookup::Found(()) => {}
            PendingLookup::Expired => return Ok(ChannelBindingProgress::Expired),
            PendingLookup::Missing => bail!("unknown or completed binding: {binding_id}"),
        }
        let Some((bound_user_id, bound_chat_id)) = matched else {
            return Ok(ChannelBindingProgress::Waiting);
        };

        // Confirm the matching update before the long-polling runtime takes over.
        api.get_updates(next_offset, 1, 0).await?;
        channels
            .save_telegram(TelegramSecret {
                bot_token: Some(bot_token.clone()),
                bot_id,
                bot_username,
                bound_user_id,
                bound_chat_id,
            })
            .await?;
        self.pending.remove(binding_id).await;
        if let Err(error) = channels
            .clear_draft_if_secret(
                ChannelKind::Telegram,
                &TelegramSecret {
                    bot_token: Some(bot_token),
                    ..Default::default()
                },
            )
            .await
        {
            tracing::warn!(%error, "Telegram bound, but clearing draft credentials failed");
        }
        let channel = channels.summary(ChannelKind::Telegram).await?;
        Ok(ChannelBindingProgress::Confirmed { channel })
    }

    async fn cancel_bind(&self, binding_id: &str) {
        self.pending.remove(binding_id).await;
    }

    async fn clear_pending_binds(&self) {
        self.pending.clear().await;
    }
}

fn telegram_connect_hint(error: &anyhow::Error, proxy: Option<&str>) -> String {
    let detail = format!("{error:#}");
    let lowered = detail.to_ascii_lowercase();
    let proxy_note = match proxy {
        Some(proxy) => format!("当前代理 {proxy}"),
        None => "当前未设置代理（直连）".to_string(),
    };
    if lowered.contains("invalid token")
        || lowered.contains("invalidtoken")
        || lowered.contains("unauthorized")
        || lowered.contains("401")
    {
        return "Bot Token 无效：请和 @BotFather 里给的 token 完整核对一遍。".to_string();
    }
    if lowered.contains("refused") || lowered.contains("10061") {
        return format!(
            "{proxy_note}：连接被拒绝——检查代理软件是否开着、地址端口是否填对；\
             如果本来就是直连，说明当前网络直连不通，需要配代理。"
        );
    }
    if lowered.contains("timed out") || lowered.contains("timeout") {
        return format!("{proxy_note}：连接超时——网络到 Telegram 不通，检查代理后重试。");
    }
    if lowered.contains("dns") || lowered.contains("lookup") || lowered.contains("resolve") {
        return format!("{proxy_note}：域名解析失败——直连很容易这样，建议配置代理。");
    }
    if lowered.contains("tls")
        || lowered.contains("handshake")
        || lowered.contains("eof")
        || lowered.contains("connection closed")
    {
        return format!("{proxy_note}：连接被重置（TLS 握手失败）——通常需要代理。");
    }
    format!("{proxy_note}：连接失败——{detail}")
}

pub(crate) fn telegram_bind_identity(update: &TgUpdate, code: &str) -> Option<(u64, i64)> {
    let message = update.message.as_ref()?;
    let user = message.from.as_ref()?;
    let text = message.text.as_deref()?.trim();
    let mut parts = text.split_whitespace();
    let command = parts.next()?;
    let command = command.split_once('@').map_or(command, |(name, _)| name);
    (message.chat.is_private()
        && !user.is_bot
        && command == "/bind"
        && parts.next() == Some(code)
        && parts.next().is_none())
    .then_some((user.id, message.chat.id))
}

struct TelegramStarter {
    api: Arc<TelegramApi>,
    host: Arc<dyn ChannelHost>,
    access: TelegramAccess,
    approvals: Arc<PermissionActionStore>,
}

pub struct RunningTelegram {
    api: Arc<TelegramApi>,
    chat_id: i64,
    task: tokio::task::JoinHandle<()>,
    cancel: CancellationToken,
}

#[async_trait]
impl ChannelAdapter for TelegramAdapter {
    async fn prepare(
        &self,
        host: Arc<dyn ChannelHost>,
        channels: Arc<ChannelManager>,
        account_id: &str,
    ) -> Result<PreparedChannel> {
        let (config, state, secret) = channels
            .load_account::<TelegramSecret, ChannelState>(ChannelKind::Telegram, account_id)
            .await?;
        secret.validate()?;
        ensure!(secret.is_bound(), "channels.telegram is not bound yet");
        let bot_token = secret
            .token()
            .context("telegram bot token is not set")?
            .to_string();
        let api = Arc::new(TelegramApi::new(
            &bot_token,
            config.proxy.as_deref(),
            false,
        )?);
        let me = api.get_me().await?;
        ensure!(
            me.id == secret.bot_id,
            "Telegram token belongs to bot {}, but the channel is bound to bot {}",
            me.id,
            secret.bot_id
        );
        let commands = command_descriptions_for(host.channel_language().await);
        api.set_my_commands(&commands).await?;

        let (session_state, selected_session_id) =
            SelectedSessionState::new(channels, ChannelKind::Telegram, account_id, state);
        let deferred = session_state.clone();
        let chat_id = secret.bound_chat_id;
        let approvals = Arc::new(Mutex::new(HashMap::new()));
        let conversation = Arc::new(TelegramConversation {
            streaming: config.streaming,
            chat_id,
            session_state,
            approvals: approvals.clone(),
            api: api.clone(),
        });
        let access = TelegramAccess {
            user_id: secret.bound_user_id,
            chat_id,
            media_input: true,
        };
        let transport = Arc::new(DeferredTransport::new(conversation, deferred));
        transport.spawn_initial_flush();
        Ok(PreparedChannel {
            conversation: ConversationId::new("telegram", account_id),
            replay_turns: config.replay_turns,
            output_mode: config.output_mode,
            selected_session_id,
            transport,
            starter: Box::new(TelegramStarter {
                api,
                host,
                access,
                approvals,
            }),
        })
    }
}

#[async_trait]
impl ChannelStarter for TelegramStarter {
    async fn start(
        self: Box<Self>,
        ingress: Arc<dyn ChannelIngress>,
    ) -> Result<Box<dyn ChannelRuntime>> {
        let cancel = CancellationToken::new();
        let poll_cancel = cancel.clone();
        let api = self.api.clone();
        let host = self.host;
        let access = self.access;
        let approvals = self.approvals;
        let task = tokio::spawn(async move {
            run_polling_loop(api, host, ingress, access, approvals, poll_cancel).await;
        });
        Ok(Box::new(RunningTelegram {
            api: self.api,
            chat_id: self.access.chat_id,
            task,
            cancel,
        }))
    }
}

async fn run_polling_loop(
    api: Arc<TelegramApi>,
    host: Arc<dyn ChannelHost>,
    ingress: Arc<dyn ChannelIngress>,
    access: TelegramAccess,
    approvals: Arc<PermissionActionStore>,
    cancel: CancellationToken,
) {
    let mut offset: i64 = 0;
    let mut backoff_secs: u64 = 1;
    loop {
        let fetched = tokio::select! {
            _ = cancel.cancelled() => break,
            result = api.get_updates(offset, 100, TELEGRAM_POLL_TIMEOUT_SECS) => result,
        };
        match fetched {
            Ok(updates) => {
                backoff_secs = 1;
                for update in updates {
                    offset = offset.max(update.update_id.saturating_add(1));
                    if let Some(message) = update.message
                        && let Err(error) =
                            handle_message(&api, message, &host, &ingress, access).await
                    {
                        tracing::warn!(
                            error = %format!("{error:#}"),
                            "Telegram message handler failed"
                        );
                    }
                    if let Some(query) = update.callback_query
                        && let Err(error) =
                            handle_callback_query(&api, query, &ingress, access, &approvals).await
                    {
                        tracing::warn!(
                            error = %format!("{error:#}"),
                            "Telegram callback query handler failed"
                        );
                    }
                }
            }
            Err(error) => {
                tracing::warn!(
                    backoff_secs,
                    error = %format!("{error:#}"),
                    "Telegram getUpdates failed; retrying"
                );
                tokio::select! {
                    _ = cancel.cancelled() => break,
                    _ = tokio::time::sleep(Duration::from_secs(backoff_secs)) => {}
                }
                backoff_secs = (backoff_secs * 2).min(15);
            }
        }
    }
}

#[async_trait]
impl ChannelRuntime for RunningTelegram {
    async fn stop(self: Box<Self>) {
        self.cancel.cancel();
        let mut task = self.task;
        if tokio::time::timeout(Duration::from_secs(5), &mut task)
            .await
            .is_err()
        {
            task.abort();
        }
    }

    async fn send_message(&self, text: &str) -> Result<()> {
        send_chunks(&self.api, self.chat_id, text, None).await
    }

    async fn send_file(&self, path: &Path) -> Result<()> {
        self.api.send_document(self.chat_id, path).await
    }
}

#[derive(Clone, Copy)]
struct TelegramAccess {
    user_id: u64,
    chat_id: i64,
    media_input: bool,
}

async fn handle_message(
    api: &TelegramApi,
    message: TgMessage,
    host: &Arc<dyn ChannelHost>,
    ingress: &Arc<dyn ChannelIngress>,
    access: TelegramAccess,
) -> Result<()> {
    let Some(user) = message.from.as_ref() else {
        return Ok(());
    };
    if !message.chat.is_private() || user.id != access.user_id || message.chat.id != access.chat_id
    {
        return Ok(());
    }

    let text = message
        .text
        .as_deref()
        .or(message.caption.as_deref())
        .map(str::trim)
        .unwrap_or("");
    let media = incoming_media(&message);
    if text.is_empty() && media.is_none() {
        return Ok(());
    }
    let result = process_bound_message(
        api,
        host.as_ref(),
        ingress.as_ref(),
        text,
        media,
        access.media_input,
    )
    .await;
    match result {
        Ok(messages) => {
            for text in messages {
                send_chunks(api, message.chat.id, &text, None).await?;
            }
        }
        Err(error) => {
            send_chunks(
                api,
                message.chat.id,
                &format!("dwoagent error: {error:#}"),
                None,
            )
            .await?;
        }
    }
    Ok(())
}

async fn handle_callback_query(
    api: &TelegramApi,
    query: TgCallbackQuery,
    ingress: &Arc<dyn ChannelIngress>,
    access: TelegramAccess,
    approvals: &Arc<PermissionActionStore>,
) -> Result<()> {
    if query.from.id != access.user_id {
        return Ok(());
    }
    let Some(message) = query.message.as_ref() else {
        return Ok(());
    };
    if message.chat.id != access.chat_id {
        return Ok(());
    }
    let Some(action_id) = query.data.as_deref() else {
        return Ok(());
    };
    api.answer_callback_query(&query.id).await?;
    let action = take_action(approvals, action_id).await;
    let Some(action) = action else {
        return Ok(());
    };
    if let Err(error) = ingress
        .resolve_permission(&action.session_id, &action.request_id, action.allowed)
        .await
    {
        tracing::debug!(
            event = "channel.telegram_permission_already_resolved",
            error = %format!("{error:#}"),
            "Telegram permission action lost the cross-channel race"
        );
    }
    Ok(())
}

async fn process_bound_message(
    api: &TelegramApi,
    host: &dyn ChannelHost,
    ingress: &dyn ChannelIngress,
    text: &str,
    media: Option<IncomingMedia>,
    media_input: bool,
) -> Result<Vec<String>> {
    match dispatch_inbound(ingress, text, false, |session_id| async move {
        prompt_content(api, host, text, media, media_input, &session_id).await
    })
    .await?
    {
        InboundOutcome::CommandReplies(replies) => Ok(replies),
        InboundOutcome::PromptSubmitted => Ok(Vec::new()),
    }
}

#[derive(Clone)]
struct IncomingMedia {
    file_id: String,
    filename: String,
    mime_type: String,
}

fn incoming_media(message: &TgMessage) -> Option<IncomingMedia> {
    if let Some(photo) = message.photo.as_deref().and_then(|photos| {
        photos.iter().max_by_key(|photo| {
            (
                u64::from(photo.width) * u64::from(photo.height),
                photo.file_size,
            )
        })
    }) {
        return Some(IncomingMedia {
            file_id: photo.file_id.clone(),
            filename: format!("photo-{}.jpg", message.message_id),
            mime_type: "image/jpeg".to_string(),
        });
    }
    if let Some(document) = message.document.as_ref() {
        return Some(IncomingMedia {
            file_id: document.file_id.clone(),
            filename: document
                .file_name
                .clone()
                .unwrap_or_else(|| format!("document-{}.bin", message.message_id)),
            mime_type: document
                .mime_type
                .clone()
                .unwrap_or_else(|| "application/octet-stream".to_string()),
        });
    }
    message.video.as_ref().map(|video| IncomingMedia {
        file_id: video.file_id.clone(),
        filename: video
            .file_name
            .clone()
            .unwrap_or_else(|| format!("video-{}.mp4", message.message_id)),
        mime_type: video
            .mime_type
            .clone()
            .unwrap_or_else(|| "video/mp4".to_string()),
    })
}

async fn prompt_content(
    api: &TelegramApi,
    host: &dyn ChannelHost,
    text: &str,
    media: Option<IncomingMedia>,
    media_input: bool,
    session_id: &SessionId,
) -> Result<MessageContent> {
    let mut blocks = Vec::new();
    if !text.is_empty() {
        blocks.push(ContentBlock::text(text));
    }
    if let Some(media) = media {
        if !media_input {
            bail!("Telegram media input is disabled");
        }
        let path = download_media(api, host, &media, session_id).await?;
        let mime_type = media_mime_type(&path, &media.mime_type);
        blocks.push(local_file_resource(&path, &mime_type)?);
    }
    Ok(MessageContent::blocks(blocks))
}

async fn download_media(
    api: &TelegramApi,
    host: &dyn ChannelHost,
    media: &IncomingMedia,
    session_id: &SessionId,
) -> Result<PathBuf> {
    let destination = reserve_inbound_path(
        host.profile_root_path(),
        "telegram",
        session_id,
        &media.filename,
        "attachment.bin",
    )
    .await?;
    let file_path = api.get_file_path(&media.file_id).await?;
    let mut output = tokio::fs::File::create(&destination)
        .await
        .with_context(|| format!("create Telegram attachment {}", destination.display()))?;
    if let Err(error) = api.download_file(&file_path, &mut output).await {
        drop(output);
        let _ = tokio::fs::remove_file(&destination).await;
        return Err(error);
    }
    Ok(destination)
}

struct TelegramConversation {
    streaming: bool,
    chat_id: i64,
    session_state: SelectedSessionState,
    approvals: Arc<PermissionActionStore>,
    api: Arc<TelegramApi>,
}

#[async_trait]
impl ConversationTransport for TelegramConversation {
    fn stream_interval(&self) -> Duration {
        Duration::from_millis(850)
    }

    async fn begin_stream(&self, _turn_id: &TurnId) -> Option<Box<dyn LiveStream>> {
        self.streaming.then(|| {
            let draft_id = (Uuid::new_v4().as_u128() as i32 & i32::MAX).max(1);
            Box::new(TelegramLiveStream {
                api: self.api.clone(),
                chat_id: self.chat_id,
                draft_id,
            }) as Box<dyn LiveStream>
        })
    }

    async fn send_text(&self, text: &str) -> Result<()> {
        send_chunks(&self.api, self.chat_id, text, None).await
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
        let keyboard = InlineKeyboardMarkup {
            inline_keyboard: vec![vec![
                InlineKeyboardButton {
                    text: match language {
                        ChannelLanguage::Zh => "允许",
                        ChannelLanguage::En => "Allow",
                    }
                    .to_string(),
                    callback_data: pair.allow_id,
                },
                InlineKeyboardButton {
                    text: match language {
                        ChannelLanguage::Zh => "拒绝",
                        ChannelLanguage::En => "Deny",
                    }
                    .to_string(),
                    callback_data: pair.deny_id,
                },
            ]],
        };
        let result = send_chunks(
            &self.api,
            self.chat_id,
            &render_permission_request(call, permission, language),
            Some(keyboard),
        )
        .await;
        if result.is_err() {
            remove_group(&self.approvals, &pair.group_id).await;
        }
        result?;
        Ok(())
    }

    async fn save_selected_session(&self, session_id: Option<&str>) -> Result<()> {
        self.session_state.save_selected_session(session_id).await
    }
}

fn split_logical_message(text: &str) -> Vec<String> {
    split_message(text, TELEGRAM_TEXT_CHUNK_CHARS)
}

async fn send_chunks(
    api: &TelegramApi,
    chat_id: i64,
    text: &str,
    markup: Option<InlineKeyboardMarkup>,
) -> Result<()> {
    if chat_id <= 0 {
        bail!("Telegram private chat id must be positive");
    }
    let mut fence = FenceState::default();
    for chunk in split_logical_message(text) {
        // 围栏跨段补平后原样走 Rich message：markdown 是唯一事实来源，
        // 不转换、不回退 —— 发送失败就记 ERROR 并抛出。
        let balanced = balance_fences(&chunk, &mut fence);
        api.send_markdown(chat_id, &balanced, markup.as_ref())
            .await
            .inspect_err(|error| {
                tracing::error!(
                    event = "channel.telegram_message_failed",
                    chat_id,
                    error = %format!("{error:#}"),
                    "Telegram rich message failed"
                );
            })?;
    }
    tracing::info!(
        event = "channel.telegram_rich_message_sent",
        chat_id,
        "Telegram rich messages sent"
    );
    Ok(())
}

struct TelegramLiveStream {
    api: Arc<TelegramApi>,
    chat_id: i64,
    draft_id: i32,
}

#[async_trait]
impl LiveStream for TelegramLiveStream {
    async fn update(&mut self, accumulated: &str) -> Result<()> {
        let preview: String = accumulated.chars().take(2048).collect();
        self.api
            .send_message_draft(self.chat_id, self.draft_id, &preview)
            .await
    }

    async fn finish(self: Box<Self>, final_text: &str) -> Result<()> {
        send_chunks(&self.api, self.chat_id, final_text, None).await
    }

    async fn abort(self: Box<Self>, partial_text: &str) -> Result<()> {
        if partial_text.trim().is_empty() {
            return Ok(());
        }
        send_chunks(&self.api, self.chat_id, partial_text, None).await
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::core::permission::PermissionAction;
    use serde_json::json;
    use std::time::Instant;

    #[test]
    fn telegram_messages_split_without_changing_model_output() {
        let text = format!("  {}\n\n{}  ", "front".repeat(700), "back".repeat(400));
        let chunks = split_logical_message(&text);

        assert_eq!(chunks.concat(), text);
        assert!(
            chunks
                .iter()
                .all(|chunk| chunk.chars().count() <= TELEGRAM_TEXT_CHUNK_CHARS)
        );
    }

    #[test]
    fn telegram_runtime_has_one_selected_session() {
        let state: ChannelState = ChannelState {
            selected_session_id: Some("session-test".to_string()),
            ..Default::default()
        };
        assert_eq!(state.selected_session_id.as_deref(), Some("session-test"));
    }

    #[test]
    fn rich_message_body_carries_markdown() {
        let body = rich_message_body(7, "| a | b |\n| --- | --- |", None).unwrap();
        assert_eq!(body["chat_id"].as_i64(), Some(7));
        assert_eq!(
            body["rich_message"]["markdown"].as_str(),
            Some("| a | b |\n| --- | --- |")
        );
        assert!(body.get("reply_markup").is_none());
    }

    #[test]
    fn telegram_binding_accepts_only_the_exact_private_command() {
        let update: TgUpdate = serde_json::from_value(json!({
            "update_id": 7,
            "message": {
                "message_id": 9,
                "date": 1569518342,
                "chat": {
                    "id": 12345,
                    "type": "private",
                    "first_name": "User",
                    "username": "test_user"
                },
                "from": {
                    "id": 12345,
                    "is_bot": false,
                    "first_name": "User",
                    "username": "test_user",
                    "language_code": "en"
                },
                "text": "/bind@dwo_bot A1B2C3D4",
                "link_preview_options": {"is_disabled": true}
            }
        }))
        .unwrap();
        assert_eq!(
            update.message.as_ref().and_then(|m| m.text.as_deref()),
            Some("/bind@dwo_bot A1B2C3D4")
        );

        assert_eq!(
            telegram_bind_identity(&update, "A1B2C3D4"),
            Some((12345, 12345))
        );
        assert_eq!(telegram_bind_identity(&update, "WRONG"), None);
    }

    #[tokio::test]
    async fn consuming_telegram_permission_action_removes_its_sibling() {
        let approvals = Mutex::new(std::collections::HashMap::from([
            (
                "allow".to_string(),
                PermissionAction {
                    group_id: "group".to_string(),
                    session_id: SessionId::parse("session-test").unwrap(),
                    request_id: "request-test".to_string(),
                    allowed: true,
                    expires_at: Instant::now() + Duration::from_secs(60),
                },
            ),
            (
                "deny".to_string(),
                PermissionAction {
                    group_id: "group".to_string(),
                    session_id: SessionId::parse("session-test").unwrap(),
                    request_id: "request-test".to_string(),
                    allowed: false,
                    expires_at: Instant::now() + Duration::from_secs(60),
                },
            ),
        ]));

        let action = take_action(&approvals, "allow").await.unwrap();
        assert!(action.allowed);
        assert!(approvals.lock().await.is_empty());
    }
}
