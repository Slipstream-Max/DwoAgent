use std::borrow::Cow;
use std::collections::HashMap;
use std::fmt::Write as _;
use std::path::{Path, PathBuf};
use std::sync::Mutex as StdMutex;
use std::time::Duration;

use anyhow::{Context, Result, bail};
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64_STANDARD;
use md5::{Digest as _, Md5};
use serde::{Deserialize, Serialize};
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use super::crypto::{
    aes_ecb_decrypt, aes_ecb_encrypt, aes_ecb_padded_size, bytes_to_hex, hex_to_bytes, now_ms,
    parse_aes_key, percent_encode, random_bytes, random_u64, random_wechat_uin, redact_url,
};
use crate::shared::attachments::media_mime_type;
use crate::shared::transport;

pub(super) const DEFAULT_BASE_URL: &str = "https://ilinkai.weixin.qq.com/";
const DEFAULT_CDN_BASE_URL: &str = "https://novac2c.cdn.weixin.qq.com/c2c";
const ILINK_APP_ID: &str = "bot";
const CHANNEL_VERSION: &str = "2.4.6";
const CLIENT_VERSION: u32 = (2 << 16) | (4 << 8) | 6;
const DEFAULT_BOT_AGENT: &str = "weixin-agent-rs";
const DEFAULT_ILINK_BOT_TYPE: &str = "3";
pub(super) const STALE_TOKEN_ERRCODE: i32 = -14;

pub(super) const DEFAULT_LONG_POLL_TIMEOUT: Duration = Duration::from_secs(35);
const DEFAULT_CONNECT_TIMEOUT: Duration = Duration::from_secs(10);
const DEFAULT_API_TIMEOUT: Duration = Duration::from_secs(15);
const DEFAULT_CONFIG_TIMEOUT: Duration = Duration::from_secs(10);
const DEFAULT_QR_POLL_TIMEOUT: Duration = Duration::from_secs(35);
const CDN_TRANSFER_TIMEOUT: Duration = Duration::from_secs(120);
const MAX_CDN_DOWNLOAD_BYTES: usize = 50 * 1024 * 1024;
pub(super) const STALE_TOKEN_PAUSE: Duration = Duration::from_secs(3_600);
pub(super) const MAX_CONSECUTIVE_FAILURES: u32 = 3;
pub(super) const RETRY_DELAY: Duration = Duration::from_secs(2);
pub(super) const BACKOFF_DELAY: Duration = Duration::from_secs(30);
const UPLOAD_MAX_RETRIES: u32 = 3;
const CONFIG_CACHE_TTL_MS: u64 = 86_400_000;
const TYPING_INITIAL_RETRY_MS: u64 = 2_000;
const TYPING_MAX_RETRY_MS: u64 = 3_600_000;

pub(super) const WEIXIN_TEXT_CHUNK_CHARS: usize = crate::shared::render::CHANNEL_TEXT_CHUNK_CHARS;
/// WeChat iLink caps outbound `sendMessage` calls per `context_token` at ~10
/// and silently drops messages past the limit until the user sends a new message.
pub(super) const CONTEXT_TOKEN_REPLY_LIMIT: u32 = 10;
/// Warn on the 8th outbound message so an inline text hint leaves 2 slots and a
/// follow-up hint (after media or a full 4000-char chunk) still lands at #9.
pub(super) const CONTEXT_TOKEN_WARN_AT: u32 = 8;
pub(super) const CONTEXT_TOKEN_RENEWAL_HINT: &str =
    "[提示：当前微信回复额度即将用完，发任意消息或 /status 即可刷新额度，避免后续消息收不到]";

const MSG_TYPE_USER: i32 = 1;
const MSG_TYPE_BOT: i32 = 2;
const MSG_STATE_GENERATING: i32 = 1;
const MSG_STATE_FINISH: i32 = 2;

const ITEM_TYPE_TEXT: i32 = 1;
const ITEM_TYPE_IMAGE: i32 = 2;
const ITEM_TYPE_VOICE: i32 = 3;
const ITEM_TYPE_FILE: i32 = 4;
const ITEM_TYPE_VIDEO: i32 = 5;

const UPLOAD_MEDIA_IMAGE: u8 = 1;
const UPLOAD_MEDIA_VIDEO: u8 = 2;
const UPLOAD_MEDIA_FILE: u8 = 3;

const TYPING_START: u8 = 1;
const TYPING_CANCEL: u8 = 2;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum MediaType {
    Image,
    Video,
    Voice,
    File,
}

#[derive(Debug, Clone)]
pub(super) struct MediaInfo {
    pub(super) media_type: MediaType,
    cdn_media: Option<CdnMedia>,
    pub(super) file_name: Option<String>,
    pub(super) aes_key_base64: Option<String>,
}

#[derive(Debug, Clone)]
pub(super) struct InboundMessage {
    pub(super) from: String,
    pub(super) context_token: Option<String>,
    pub(super) body: Option<String>,
    pub(super) media: Option<MediaInfo>,
}

#[derive(Debug, Clone)]
pub(super) struct QrLoginSession {
    pub(super) qrcode: String,
    pub(super) qrcode_img_content: String,
}

#[derive(Debug, Clone)]
pub(super) enum LoginStatus {
    Wait,
    Scanned,
    Confirmed {
        bot_token: String,
        ilink_bot_id: String,
        base_url: String,
        ilink_user_id: String,
    },
    Expired,
    NeedVerifyCode,
    VerifyCodeBlocked,
    BindedRedirect,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct BaseInfo {
    channel_version: String,
    bot_agent: String,
}

impl BaseInfo {
    fn current() -> Self {
        Self {
            channel_version: CHANNEL_VERSION.to_string(),
            bot_agent: DEFAULT_BOT_AGENT.to_string(),
        }
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct CdnMedia {
    #[serde(skip_serializing_if = "Option::is_none")]
    encrypt_query_param: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    aes_key: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    encrypt_type: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    full_url: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct TextItem {
    #[serde(skip_serializing_if = "Option::is_none")]
    text: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct ImageItem {
    #[serde(skip_serializing_if = "Option::is_none")]
    media: Option<CdnMedia>,
    #[serde(skip_serializing_if = "Option::is_none")]
    aeskey: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    mid_size: Option<i64>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct VoiceItem {
    #[serde(skip_serializing_if = "Option::is_none")]
    media: Option<CdnMedia>,
    #[serde(skip_serializing_if = "Option::is_none")]
    text: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct FileItem {
    #[serde(skip_serializing_if = "Option::is_none")]
    media: Option<CdnMedia>,
    #[serde(skip_serializing_if = "Option::is_none")]
    file_name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    len: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct VideoItem {
    #[serde(skip_serializing_if = "Option::is_none")]
    media: Option<CdnMedia>,
    #[serde(skip_serializing_if = "Option::is_none")]
    video_size: Option<i64>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct RefMessage {
    #[serde(skip_serializing_if = "Option::is_none")]
    message_item: Option<Box<MessageItem>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    title: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct MessageItem {
    #[serde(rename = "type", skip_serializing_if = "Option::is_none")]
    item_type: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    ref_msg: Option<RefMessage>,
    #[serde(skip_serializing_if = "Option::is_none")]
    text_item: Option<TextItem>,
    #[serde(skip_serializing_if = "Option::is_none")]
    image_item: Option<ImageItem>,
    #[serde(skip_serializing_if = "Option::is_none")]
    voice_item: Option<VoiceItem>,
    #[serde(skip_serializing_if = "Option::is_none")]
    file_item: Option<FileItem>,
    #[serde(skip_serializing_if = "Option::is_none")]
    video_item: Option<VideoItem>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub(super) struct WeixinMessage {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) from_user_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) to_user_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) client_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) delete_time_ms: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) message_type: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) message_state: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    item_list: Option<Vec<MessageItem>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub(super) context_token: Option<String>,
}

#[derive(Debug, Serialize)]
struct GetUpdatesRequest {
    get_updates_buf: String,
    base_info: BaseInfo,
}

#[derive(Debug, Default, Deserialize)]
pub(super) struct GetUpdatesResponse {
    #[serde(default)]
    pub(super) ret: Option<i32>,
    #[serde(default)]
    pub(super) errcode: Option<i32>,
    #[serde(default)]
    pub(super) errmsg: Option<String>,
    #[serde(default)]
    pub(super) msgs: Option<Vec<WeixinMessage>>,
    #[serde(default)]
    pub(super) sync_buf: Option<String>,
    #[serde(default)]
    pub(super) get_updates_buf: Option<String>,
    #[serde(default)]
    pub(super) longpolling_timeout_ms: Option<u64>,
}

#[derive(Debug, Serialize)]
struct SendMessageRequest {
    msg: WeixinMessage,
    base_info: BaseInfo,
}

#[derive(Debug, Default, Deserialize)]
struct SendMessageResponse {
    #[serde(default)]
    ret: Option<i32>,
    #[serde(default)]
    errmsg: Option<String>,
}

#[derive(Debug, Serialize)]
struct GetUploadUrlRequest {
    filekey: String,
    media_type: u8,
    to_user_id: String,
    rawsize: u64,
    rawfilemd5: String,
    filesize: u64,
    no_need_thumb: bool,
    aeskey: String,
    base_info: BaseInfo,
}

#[derive(Debug, Default, Deserialize)]
struct GetUploadUrlResponse {
    #[serde(default)]
    upload_param: Option<String>,
    #[serde(default)]
    upload_full_url: Option<String>,
}

#[derive(Debug, Serialize)]
struct GetConfigRequest {
    ilink_user_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    context_token: Option<String>,
    base_info: BaseInfo,
}

#[derive(Debug, Default, Deserialize)]
struct GetConfigResponse {
    #[serde(default)]
    ret: Option<i32>,
    #[serde(default)]
    typing_ticket: Option<String>,
}

#[derive(Debug, Serialize)]
struct SendTypingRequest {
    ilink_user_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    typing_ticket: Option<String>,
    status: u8,
    base_info: BaseInfo,
}

#[derive(Debug, Deserialize)]
struct QrCodeResponse {
    qrcode: String,
    qrcode_img_content: String,
}

#[derive(Debug, Default, Deserialize)]
struct QrStatusResponse {
    #[serde(default)]
    status: String,
    #[serde(default)]
    bot_token: Option<String>,
    #[serde(default)]
    ilink_bot_id: Option<String>,
    #[serde(default)]
    baseurl: Option<String>,
    #[serde(default)]
    ilink_user_id: Option<String>,
}

struct TypingCacheEntry {
    typing_ticket: String,
    next_fetch_at_ms: u64,
    retry_delay_ms: u64,
}

struct CdnUploadResult {
    encrypt_query_param: String,
    aes_key_hex: String,
    file_size: u64,
    file_size_ciphertext: u64,
}

#[derive(Debug, Clone)]
struct ContextTokenUsage {
    token: String,
    sent: u32,
    warned: bool,
    in_flight: u32,
    warn_in_flight: bool,
}

impl ContextTokenUsage {
    fn new(token: String, sent: u32) -> Self {
        Self {
            token,
            sent,
            warned: sent >= CONTEXT_TOKEN_WARN_AT,
            in_flight: 0,
            warn_in_flight: false,
        }
    }
}

#[derive(Default)]
struct ContextTokenStore {
    active: HashMap<String, String>,
    usage: HashMap<String, ContextTokenUsage>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum RenewalAction {
    None,
    Inline,
    FollowUp,
}

struct OutboundQuotaGuard<'a> {
    api: &'a WeixinApi,
    user_id: String,
    token: String,
    in_flight_slot: bool,
    claimed_warn: bool,
}

impl OutboundQuotaGuard<'_> {
    fn finish_primary(mut self, succeeded: bool, warn_delivered: bool) {
        self.in_flight_slot = false;
        let release_warn = self.claimed_warn;
        self.claimed_warn = false;
        let mut store = self.api.lock_context_store();
        if let Some(usage) = store
            .usage
            .get_mut(&self.user_id)
            .filter(|usage| usage.token == self.token)
        {
            usage.in_flight = usage.in_flight.saturating_sub(1);
            if succeeded {
                usage.sent = usage.sent.saturating_add(1);
            }
            if release_warn {
                usage.warn_in_flight = false;
                if warn_delivered {
                    usage.warned = true;
                }
            }
        }
    }

    /// Record the primary send as delivered while keeping the in-flight slot
    /// and warning claim active for the follow-up renewal hint message.
    fn record_primary_for_followup(&mut self) {
        let mut store = self.api.lock_context_store();
        if let Some(usage) = store
            .usage
            .get_mut(&self.user_id)
            .filter(|usage| usage.token == self.token)
        {
            usage.sent = usage.sent.saturating_add(1);
        }
    }

    fn finish_followup(mut self, succeeded: bool) {
        self.in_flight_slot = false;
        let release_warn = self.claimed_warn;
        self.claimed_warn = false;
        let mut store = self.api.lock_context_store();
        if let Some(usage) = store
            .usage
            .get_mut(&self.user_id)
            .filter(|usage| usage.token == self.token)
        {
            usage.in_flight = usage.in_flight.saturating_sub(1);
            if succeeded {
                usage.sent = usage.sent.saturating_add(1);
                usage.warned = true;
            }
            if release_warn {
                usage.warn_in_flight = false;
            }
        }
    }
}

impl Drop for OutboundQuotaGuard<'_> {
    fn drop(&mut self) {
        if !self.in_flight_slot && !self.claimed_warn {
            return;
        }
        let mut store = self.api.lock_context_store();
        if let Some(usage) = store
            .usage
            .get_mut(&self.user_id)
            .filter(|usage| usage.token == self.token)
        {
            if self.in_flight_slot {
                usage.in_flight = usage.in_flight.saturating_sub(1);
            }
            if self.claimed_warn {
                usage.warn_in_flight = false;
            }
        }
    }
}

pub(super) struct WeixinApi {
    base_url: String,
    cdn_base_url: String,
    token: String,
    http: reqwest::Client,
    context_tokens: StdMutex<ContextTokenStore>,
    typing_cache: StdMutex<HashMap<String, TypingCacheEntry>>,
}

impl WeixinApi {
    pub(super) fn new(base_url: &str, token: String) -> Self {
        let trimmed = base_url.trim();
        let base_url = if trimmed.is_empty() {
            DEFAULT_BASE_URL.to_string()
        } else if trimmed.ends_with('/') {
            trimmed.to_string()
        } else {
            format!("{trimmed}/")
        };
        transport::ensure_tls_provider();
        let http = reqwest::Client::builder()
            .connect_timeout(DEFAULT_CONNECT_TIMEOUT)
            .build()
            .unwrap_or_else(|_| reqwest::Client::new());
        Self {
            base_url,
            cdn_base_url: DEFAULT_CDN_BASE_URL.to_string(),
            token,
            http,
            context_tokens: StdMutex::new(ContextTokenStore::default()),
            typing_cache: StdMutex::new(HashMap::new()),
        }
    }

    #[cfg(test)]
    pub(super) fn with_endpoints(base_url: &str, cdn_base_url: &str, token: String) -> Self {
        transport::ensure_tls_provider();
        let trimmed = base_url.trim();
        let base_url = if trimmed.ends_with('/') {
            trimmed.to_string()
        } else {
            format!("{trimmed}/")
        };
        let http = reqwest::Client::builder()
            .no_proxy()
            .timeout(Duration::from_secs(10))
            .build()
            .expect("build test Weixin HTTP client");
        Self {
            base_url,
            cdn_base_url: cdn_base_url.trim_end_matches('/').to_string(),
            token,
            http,
            context_tokens: StdMutex::new(ContextTokenStore::default()),
            typing_cache: StdMutex::new(HashMap::new()),
        }
    }

    fn lock_context_store(&self) -> std::sync::MutexGuard<'_, ContextTokenStore> {
        self.context_tokens
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    pub(super) fn import_context_tokens(
        &self,
        tokens: HashMap<String, String>,
        sends: HashMap<String, u32>,
    ) {
        let mut store = self.lock_context_store();
        for (user_id, token) in tokens {
            let sent = sends.get(&user_id).copied().unwrap_or(0);
            store.active.insert(user_id.clone(), token.clone());
            store
                .usage
                .insert(user_id, ContextTokenUsage::new(token, sent));
        }
    }

    pub(super) fn export_context_state(&self) -> (HashMap<String, String>, HashMap<String, u32>) {
        let store = self.lock_context_store();
        let tokens = store.active.clone();
        let sends = store
            .active
            .iter()
            .filter_map(|(user_id, token)| {
                store
                    .usage
                    .get(user_id)
                    .filter(|usage| usage.token == *token && usage.sent > 0)
                    .map(|usage| (user_id.clone(), usage.sent))
            })
            .collect();
        (tokens, sends)
    }

    pub(super) fn get_context_token(&self, user_id: &str) -> Option<String> {
        self.lock_context_store().active.get(user_id).cloned()
    }

    /// Drop a token the platform refused. Keeping it across a restart makes
    /// every later send fail the same way until the user happens to type.
    pub(super) fn invalidate_context_token(&self, user_id: &str, token: &str) {
        let mut store = self.lock_context_store();
        if store.active.get(user_id).map(String::as_str) == Some(token) {
            store.active.remove(user_id);
            store.usage.remove(user_id);
        }
    }

    /// Update the user's active `context_token` and reset the outbound reply
    /// counter whenever the token changes. Returns `true` if the active token
    /// was newly set or changed.
    pub(super) fn set_context_token(&self, user_id: &str, token: &str) -> bool {
        let mut store = self.lock_context_store();
        let changed = store.active.get(user_id).map(String::as_str) != Some(token);
        store.active.insert(user_id.to_string(), token.to_string());
        let reset_usage = store
            .usage
            .get(user_id)
            .is_none_or(|usage| usage.token != token);
        if reset_usage {
            store.usage.insert(
                user_id.to_string(),
                ContextTokenUsage::new(token.to_string(), 0),
            );
        }
        changed
    }

    fn begin_outbound_quota(
        &self,
        user_id: &str,
        context_token: Option<&str>,
        allow_inline_hint: bool,
    ) -> (Option<OutboundQuotaGuard<'_>>, RenewalAction) {
        let Some(token) = context_token
            .map(str::trim)
            .filter(|value| !value.is_empty())
        else {
            return (None, RenewalAction::None);
        };
        let mut store = self.lock_context_store();
        if store
            .active
            .get(user_id)
            .is_some_and(|active| active != token)
        {
            return (None, RenewalAction::None);
        }
        let needs_init = store
            .usage
            .get(user_id)
            .is_none_or(|usage| usage.token != token);
        if needs_init {
            store.usage.insert(
                user_id.to_string(),
                ContextTokenUsage::new(token.to_string(), 0),
            );
        }
        let usage = store
            .usage
            .get_mut(user_id)
            .expect("inserted context token usage");
        let projected = usage.sent.saturating_add(usage.in_flight).saturating_add(1);
        if projected > CONTEXT_TOKEN_REPLY_LIMIT {
            tracing::warn!(
                event = "channel.weixin_context_token_exhausted",
                user_id,
                sent = usage.sent,
                in_flight = usage.in_flight,
                limit = CONTEXT_TOKEN_REPLY_LIMIT,
                "Weixin context_token outbound quota likely exhausted; WeChat may drop replies until the user sends a new message"
            );
        }
        let should_warn =
            projected >= CONTEXT_TOKEN_WARN_AT && !usage.warned && !usage.warn_in_flight;
        usage.in_flight = usage.in_flight.saturating_add(1);
        if should_warn {
            usage.warn_in_flight = true;
        }
        let action = if !should_warn {
            RenewalAction::None
        } else if allow_inline_hint {
            RenewalAction::Inline
        } else {
            RenewalAction::FollowUp
        };
        (
            Some(OutboundQuotaGuard {
                api: self,
                user_id: user_id.to_string(),
                token: token.to_string(),
                in_flight_slot: true,
                claimed_warn: should_warn,
            }),
            action,
        )
    }

    async fn finish_outbound_quota(
        &self,
        guard: Option<OutboundQuotaGuard<'_>>,
        action: RenewalAction,
        to: &str,
        context_token: Option<&str>,
    ) {
        let Some(mut guard) = guard else {
            return;
        };
        match action {
            RenewalAction::None => guard.finish_primary(true, false),
            RenewalAction::Inline => guard.finish_primary(true, true),
            RenewalAction::FollowUp => {
                guard.record_primary_for_followup();
                let followup_ok = match self
                    .send_text_raw(to, CONTEXT_TOKEN_RENEWAL_HINT, context_token)
                    .await
                {
                    Ok(()) => true,
                    Err(error) => {
                        tracing::warn!(
                            event = "channel.weixin_renewal_hint_failed",
                            user_id = to,
                            error = %error,
                            "send Weixin context_token renewal hint failed"
                        );
                        false
                    }
                };
                guard.finish_followup(followup_ok);
            }
        }
    }

    fn can_append_renewal_hint(text: &str) -> bool {
        !text.is_empty()
            && text.chars().count() + 2 + CONTEXT_TOKEN_RENEWAL_HINT.chars().count()
                <= WEIXIN_TEXT_CHUNK_CHARS
    }

    fn apply_common_headers(builder: reqwest::RequestBuilder) -> reqwest::RequestBuilder {
        builder
            .header("iLink-App-Id", ILINK_APP_ID)
            .header("iLink-App-ClientVersion", CLIENT_VERSION.to_string())
    }

    fn apply_post_headers(
        &self,
        mut builder: reqwest::RequestBuilder,
        with_auth: bool,
    ) -> reqwest::RequestBuilder {
        builder = builder
            .header("Content-Type", "application/json")
            .header("AuthorizationType", "ilink_bot_token")
            .header("X-WECHAT-UIN", random_wechat_uin());
        if with_auth && !self.token.is_empty() {
            builder = builder.header("Authorization", format!("Bearer {}", self.token.trim()));
        }
        Self::apply_common_headers(builder)
    }

    async fn post_raw(
        &self,
        endpoint: &str,
        body: &impl Serialize,
        timeout: Option<Duration>,
        with_auth: bool,
    ) -> Result<String> {
        let url = format!("{}{endpoint}", self.base_url);
        let body_str = serde_json::to_string(body)?;
        let mut builder = self.http.post(&url).body(body_str);
        if let Some(timeout) = timeout {
            builder = builder.timeout(timeout);
        }
        builder = self.apply_post_headers(builder, with_auth);
        let response = builder
            .send()
            .await
            .map_err(|_| anyhow::anyhow!("Weixin POST {} transport failed", redact_url(&url)))?;
        let status = response.status();
        let raw = response.text().await.unwrap_or_default();
        if !status.is_success() {
            bail!(
                "Weixin API POST {} HTTP {}: {raw}",
                redact_url(&url),
                status
            );
        }
        Ok(raw)
    }

    async fn post_json<T: serde::de::DeserializeOwned>(
        &self,
        endpoint: &str,
        body: &impl Serialize,
        timeout: Option<Duration>,
    ) -> Result<T> {
        let raw = self.post_raw(endpoint, body, timeout, true).await?;
        serde_json::from_str(&raw)
            .with_context(|| format!("decode Weixin API response for {endpoint}"))
    }

    pub(super) async fn start_qr_login(&self, local_tokens: &[String]) -> Result<QrLoginSession> {
        let endpoint = format!(
            "ilink/bot/get_bot_qrcode?bot_type={}",
            percent_encode(DEFAULT_ILINK_BOT_TYPE)
        );
        let tokens: Vec<&str> = local_tokens.iter().take(10).map(String::as_str).collect();
        let body = serde_json::json!({ "local_token_list": tokens });
        let raw = self
            .post_raw(&endpoint, &body, Some(DEFAULT_API_TIMEOUT), false)
            .await?;
        let resp: QrCodeResponse =
            serde_json::from_str(&raw).context("decode Weixin QR start response")?;
        Ok(QrLoginSession {
            qrcode: resp.qrcode,
            qrcode_img_content: resp.qrcode_img_content,
        })
    }

    pub(super) async fn poll_qr_status(
        &self,
        qrcode: &str,
        verify_code: Option<&str>,
    ) -> Result<LoginStatus> {
        let mut endpoint = format!(
            "ilink/bot/get_qrcode_status?qrcode={}",
            percent_encode(qrcode)
        );
        if let Some(code) = verify_code {
            let _ = write!(endpoint, "&verify_code={}", percent_encode(code));
        }
        let url = format!("{}{endpoint}", self.base_url);
        let builder =
            Self::apply_common_headers(self.http.get(&url).timeout(DEFAULT_QR_POLL_TIMEOUT));
        let response = match builder.send().await {
            Ok(resp) => resp,
            Err(error) if error.is_timeout() => return Ok(LoginStatus::Wait),
            Err(_) => bail!("Weixin QR poll transport failed"),
        };
        let status = response.status();
        let raw = response.text().await.unwrap_or_default();
        if !status.is_success() {
            bail!("Weixin QR poll HTTP {status}: {raw}");
        }
        let resp: QrStatusResponse =
            serde_json::from_str(&raw).context("decode Weixin QR status response")?;
        Ok(match resp.status.as_str() {
            "scaned" => LoginStatus::Scanned,
            "confirmed" => LoginStatus::Confirmed {
                bot_token: resp.bot_token.unwrap_or_default(),
                ilink_bot_id: resp.ilink_bot_id.unwrap_or_default(),
                base_url: resp.baseurl.unwrap_or_default(),
                ilink_user_id: resp.ilink_user_id.unwrap_or_default(),
            },
            "expired" => LoginStatus::Expired,
            "need_verifycode" => LoginStatus::NeedVerifyCode,
            "verify_code_blocked" => LoginStatus::VerifyCodeBlocked,
            "binded_redirect" => LoginStatus::BindedRedirect,
            _ => LoginStatus::Wait,
        })
    }

    pub(super) async fn get_updates(
        &self,
        get_updates_buf: &str,
        timeout: Duration,
    ) -> Result<GetUpdatesResponse> {
        let url = format!("{}ilink/bot/getupdates", self.base_url);
        let request = GetUpdatesRequest {
            get_updates_buf: get_updates_buf.to_string(),
            base_info: BaseInfo::current(),
        };
        let body_str = serde_json::to_string(&request)?;
        let builder =
            self.apply_post_headers(self.http.post(&url).timeout(timeout).body(body_str), true);
        match builder.send().await {
            Ok(response) => {
                let status = response.status();
                let raw = response.text().await.unwrap_or_default();
                if !status.is_success() {
                    bail!("Weixin getUpdates HTTP {status}: {raw}");
                }
                serde_json::from_str(&raw).context("decode Weixin getUpdates response")
            }
            Err(error) if error.is_timeout() => Ok(GetUpdatesResponse {
                ret: Some(0),
                msgs: Some(Vec::new()),
                get_updates_buf: Some(get_updates_buf.to_string()),
                ..Default::default()
            }),
            Err(_) => bail!("Weixin getUpdates transport failed"),
        }
    }

    async fn send_message(&self, request: &SendMessageRequest) -> Result<()> {
        let raw = self
            .post_raw(
                "ilink/bot/sendmessage",
                request,
                Some(DEFAULT_API_TIMEOUT),
                true,
            )
            .await?;
        validate_send_message_response(&raw)
    }

    async fn send_text_raw(&self, to: &str, text: &str, context_token: Option<&str>) -> Result<()> {
        let item_list = if text.is_empty() {
            None
        } else {
            Some(vec![MessageItem {
                item_type: Some(ITEM_TYPE_TEXT),
                text_item: Some(TextItem {
                    text: Some(text.to_string()),
                }),
                ..Default::default()
            }])
        };
        let request = build_outbound_request(to, item_list, context_token);
        self.send_message(&request).await
    }

    pub(super) async fn send_text(
        &self,
        to: &str,
        text: &str,
        context_token: Option<&str>,
    ) -> Result<()> {
        let allow_inline = Self::can_append_renewal_hint(text);
        let (guard, action) = self.begin_outbound_quota(to, context_token, allow_inline);
        let body = match action {
            RenewalAction::Inline => Cow::Owned(format!("{text}\n\n{CONTEXT_TOKEN_RENEWAL_HINT}")),
            RenewalAction::None | RenewalAction::FollowUp => Cow::Borrowed(text),
        };
        self.send_text_raw(to, body.as_ref(), context_token).await?;
        self.finish_outbound_quota(guard, action, to, context_token)
            .await;
        Ok(())
    }

    pub(super) async fn send_media(
        &self,
        to: &str,
        path: &Path,
        context_token: Option<&str>,
    ) -> Result<()> {
        let filename = path
            .file_name()
            .and_then(|value| value.to_str())
            .unwrap_or("file.bin");
        let mime = media_mime_type(path, "application/octet-stream");
        let upload_type = if mime.starts_with("video/") {
            UPLOAD_MEDIA_VIDEO
        } else if mime.starts_with("image/") {
            UPLOAD_MEDIA_IMAGE
        } else {
            UPLOAD_MEDIA_FILE
        };
        let uploaded = self.upload_file(path, upload_type, to).await?;
        let item = match upload_type {
            UPLOAD_MEDIA_IMAGE => build_image_item(&uploaded),
            UPLOAD_MEDIA_VIDEO => build_video_item(&uploaded),
            _ => build_file_item(filename, &uploaded),
        };
        let request = build_outbound_request(to, Some(vec![item]), context_token);
        let (guard, action) = self.begin_outbound_quota(to, context_token, false);
        self.send_message(&request).await?;
        self.finish_outbound_quota(guard, action, to, context_token)
            .await;
        Ok(())
    }

    async fn upload_file(
        &self,
        file_path: &Path,
        media_type: u8,
        to_user_id: &str,
    ) -> Result<CdnUploadResult> {
        let plaintext = tokio::fs::read(file_path)
            .await
            .with_context(|| format!("read {}", file_path.display()))?;
        let rawsize = plaintext.len() as u64;
        let rawfilemd5 = format!("{:x}", Md5::digest(&plaintext));
        let filesize = aes_ecb_padded_size(plaintext.len()) as u64;
        let filekey = bytes_to_hex(&random_bytes::<16>()?);
        let aes_key = random_bytes::<16>()?;
        let aes_key_hex = bytes_to_hex(&aes_key);

        let upload_resp: GetUploadUrlResponse = self
            .post_json(
                "ilink/bot/getuploadurl",
                &GetUploadUrlRequest {
                    filekey: filekey.clone(),
                    media_type,
                    to_user_id: to_user_id.to_string(),
                    rawsize,
                    rawfilemd5,
                    filesize,
                    no_need_thumb: true,
                    aeskey: aes_key_hex.clone(),
                    base_info: BaseInfo::current(),
                },
                Some(DEFAULT_API_TIMEOUT),
            )
            .await?;

        let cdn_url = if let Some(full) = upload_resp
            .upload_full_url
            .as_deref()
            .map(str::trim)
            .filter(|value| !value.is_empty())
        {
            full.to_string()
        } else if let Some(param) = upload_resp
            .upload_param
            .as_deref()
            .filter(|value| !value.is_empty())
        {
            build_cdn_upload_url(&self.cdn_base_url, param, &filekey)
        } else {
            bail!("Weixin getUploadUrl returned no upload URL");
        };

        let ciphertext = aes_ecb_encrypt(&plaintext, &aes_key);
        let mut last_error: Option<anyhow::Error> = None;
        for attempt in 1..=UPLOAD_MAX_RETRIES {
            match self
                .http
                .post(&cdn_url)
                .timeout(CDN_TRANSFER_TIMEOUT)
                .header("Content-Type", "application/octet-stream")
                .body(ciphertext.clone())
                .send()
                .await
            {
                Ok(response) => {
                    let status = response.status().as_u16();
                    if (400..500).contains(&status) {
                        let body = response.text().await.unwrap_or_default();
                        bail!("Weixin CDN upload client error {status}: {body}");
                    }
                    if status != 200 {
                        tracing::warn!(attempt, status, "Weixin CDN upload server error");
                        last_error = Some(anyhow::anyhow!("Weixin CDN server error {status}"));
                        continue;
                    }
                    if let Some(param) = response
                        .headers()
                        .get("x-encrypted-param")
                        .and_then(|value| value.to_str().ok())
                        .map(str::to_string)
                    {
                        return Ok(CdnUploadResult {
                            encrypt_query_param: param,
                            aes_key_hex,
                            file_size: rawsize,
                            file_size_ciphertext: filesize,
                        });
                    }
                    last_error = Some(anyhow::anyhow!(
                        "Weixin CDN upload missing x-encrypted-param header"
                    ));
                }
                Err(_) => {
                    tracing::warn!(
                        attempt,
                        url = redact_url(&cdn_url),
                        "Weixin CDN upload transport failure"
                    );
                    last_error = Some(anyhow::anyhow!("Weixin CDN upload transport failure"));
                }
            }
        }
        Err(last_error.unwrap_or_else(|| anyhow::anyhow!("Weixin CDN upload failed")))
    }

    pub(super) async fn download_media(&self, media: &MediaInfo, dest: &Path) -> Result<PathBuf> {
        self.download_media_with_limit(media, dest, MAX_CDN_DOWNLOAD_BYTES)
            .await
    }

    async fn download_media_with_limit(
        &self,
        media: &MediaInfo,
        dest: &Path,
        max_bytes: usize,
    ) -> Result<PathBuf> {
        let cdn_media = media
            .cdn_media
            .as_ref()
            .context("Weixin media has no CDN reference")?;
        let url = resolve_cdn_download_url(&self.cdn_base_url, cdn_media)
            .context("Weixin media has no download URL")?;
        let mut response = self
            .http
            .get(&url)
            .timeout(CDN_TRANSFER_TIMEOUT)
            .send()
            .await
            .map_err(|_| anyhow::anyhow!("Weixin CDN download transport failed"))?;
        if !response.status().is_success() {
            let status = response.status();
            let body = response.text().await.unwrap_or_default();
            bail!("Weixin CDN download HTTP {status}: {body}");
        }
        if let Some(len) = response.content_length()
            && len > max_bytes as u64
        {
            bail!("Weixin CDN download exceeds {max_bytes} byte limit ({len} bytes)");
        }
        let mut raw = Vec::new();
        while let Some(chunk) = response
            .chunk()
            .await
            .map_err(|_| anyhow::anyhow!("Weixin CDN download body transfer failed"))?
        {
            if raw.len().saturating_add(chunk.len()) > max_bytes {
                bail!("Weixin CDN download exceeds {max_bytes} byte limit");
            }
            raw.extend_from_slice(&chunk);
        }
        let data = if let Some(aes_key_base64) = &media.aes_key_base64 {
            let key = parse_aes_key(aes_key_base64)?;
            aes_ecb_decrypt(&raw, &key)?
        } else {
            raw
        };
        tokio::fs::write(dest, &data)
            .await
            .with_context(|| format!("write downloaded Weixin media {}", dest.display()))?;
        Ok(dest.to_path_buf())
    }

    async fn typing_ticket(&self, user_id: &str, context_token: Option<&str>) -> Option<String> {
        let now = now_ms();
        let should_fetch = {
            let guard = self
                .typing_cache
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            guard
                .get(user_id)
                .is_none_or(|entry| now >= entry.next_fetch_at_ms)
        };
        if should_fetch {
            let req = GetConfigRequest {
                ilink_user_id: user_id.to_string(),
                context_token: context_token.map(str::to_string),
                base_info: BaseInfo::current(),
            };
            let result: Result<GetConfigResponse> = self
                .post_json("ilink/bot/getconfig", &req, Some(DEFAULT_CONFIG_TIMEOUT))
                .await;
            let mut guard = self
                .typing_cache
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            match result {
                Ok(resp) if resp.ret.unwrap_or(-1) == 0 => {
                    let jitter = random_u64() % CONFIG_CACHE_TTL_MS.max(1);
                    guard.insert(
                        user_id.to_string(),
                        TypingCacheEntry {
                            typing_ticket: resp.typing_ticket.unwrap_or_default(),
                            next_fetch_at_ms: now.saturating_add(jitter),
                            retry_delay_ms: TYPING_INITIAL_RETRY_MS,
                        },
                    );
                }
                _ => {
                    let entry =
                        guard
                            .entry(user_id.to_string())
                            .or_insert_with(|| TypingCacheEntry {
                                typing_ticket: String::new(),
                                next_fetch_at_ms: now.saturating_add(TYPING_INITIAL_RETRY_MS),
                                retry_delay_ms: TYPING_INITIAL_RETRY_MS,
                            });
                    let next_delay =
                        (entry.retry_delay_ms.saturating_mul(2)).min(TYPING_MAX_RETRY_MS);
                    entry.next_fetch_at_ms = now.saturating_add(next_delay);
                    entry.retry_delay_ms = next_delay;
                }
            }
        }
        self.typing_cache
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .get(user_id)
            .map(|entry| entry.typing_ticket.clone())
    }

    pub(super) async fn send_typing(
        &self,
        user_id: &str,
        context_token: Option<&str>,
        typing: bool,
    ) -> Result<()> {
        let ticket = self.typing_ticket(user_id, context_token).await;
        let req = SendTypingRequest {
            ilink_user_id: user_id.to_string(),
            typing_ticket: ticket,
            status: if typing { TYPING_START } else { TYPING_CANCEL },
            base_info: BaseInfo::current(),
        };
        let _: serde_json::Value = self
            .post_json("ilink/bot/sendtyping", &req, Some(DEFAULT_CONFIG_TIMEOUT))
            .await?;
        Ok(())
    }

    pub(super) async fn notify_start(&self) {
        let body = serde_json::json!({ "base_info": BaseInfo::current() });
        if let Err(error) = self
            .post_json::<serde_json::Value>(
                "ilink/bot/msg/notifystart",
                &body,
                Some(Duration::from_secs(10)),
            )
            .await
        {
            tracing::warn!(error = %error, "Weixin notify_start failed");
        }
    }

    pub(super) async fn notify_stop(&self) {
        let body = serde_json::json!({ "base_info": BaseInfo::current() });
        if let Err(error) = self
            .post_json::<serde_json::Value>(
                "ilink/bot/msg/notifystop",
                &body,
                Some(Duration::from_secs(10)),
            )
            .await
        {
            tracing::warn!(error = %error, "Weixin notify_stop failed");
        }
    }
}

pub(super) fn validate_send_message_response(raw: &str) -> Result<()> {
    if raw.trim().is_empty() {
        return Ok(());
    }
    let resp: SendMessageResponse =
        serde_json::from_str(raw).context("decode Weixin sendMessage response")?;
    match resp.ret {
        Some(ret) if ret != 0 => bail!(
            "Weixin sendMessage failed (ret={ret}): {}",
            resp.errmsg.unwrap_or_default()
        ),
        _ => Ok(()),
    }
}

fn build_outbound_request(
    to: &str,
    item_list: Option<Vec<MessageItem>>,
    context_token: Option<&str>,
) -> SendMessageRequest {
    SendMessageRequest {
        msg: WeixinMessage {
            from_user_id: Some(String::new()),
            to_user_id: Some(to.to_string()),
            client_id: Some(format!("weixin-agent:{}", Uuid::new_v4())),
            message_type: Some(MSG_TYPE_BOT),
            message_state: Some(MSG_STATE_FINISH),
            item_list,
            context_token: context_token.map(str::to_string),
            ..Default::default()
        },
        base_info: BaseInfo::current(),
    }
}

fn build_image_item(uploaded: &CdnUploadResult) -> MessageItem {
    MessageItem {
        item_type: Some(ITEM_TYPE_IMAGE),
        image_item: Some(ImageItem {
            media: Some(CdnMedia {
                encrypt_query_param: Some(uploaded.encrypt_query_param.clone()),
                aes_key: Some(BASE64_STANDARD.encode(uploaded.aes_key_hex.as_bytes())),
                encrypt_type: Some(1),
                full_url: None,
            }),
            aeskey: None,
            mid_size: i64::try_from(uploaded.file_size_ciphertext).ok(),
        }),
        ..Default::default()
    }
}

fn build_video_item(uploaded: &CdnUploadResult) -> MessageItem {
    MessageItem {
        item_type: Some(ITEM_TYPE_VIDEO),
        video_item: Some(VideoItem {
            media: Some(CdnMedia {
                encrypt_query_param: Some(uploaded.encrypt_query_param.clone()),
                aes_key: Some(BASE64_STANDARD.encode(uploaded.aes_key_hex.as_bytes())),
                encrypt_type: Some(1),
                full_url: None,
            }),
            video_size: i64::try_from(uploaded.file_size_ciphertext).ok(),
        }),
        ..Default::default()
    }
}

fn build_file_item(filename: &str, uploaded: &CdnUploadResult) -> MessageItem {
    MessageItem {
        item_type: Some(ITEM_TYPE_FILE),
        file_item: Some(FileItem {
            media: Some(CdnMedia {
                encrypt_query_param: Some(uploaded.encrypt_query_param.clone()),
                aes_key: Some(BASE64_STANDARD.encode(uploaded.aes_key_hex.as_bytes())),
                encrypt_type: Some(1),
                full_url: None,
            }),
            file_name: Some(filename.to_string()),
            len: Some(uploaded.file_size.to_string()),
        }),
        ..Default::default()
    }
}

fn build_cdn_upload_url(cdn_base_url: &str, upload_param: &str, filekey: &str) -> String {
    format!(
        "{cdn_base_url}/upload?encrypted_query_param={}&filekey={}",
        percent_encode(upload_param),
        percent_encode(filekey),
    )
}

fn resolve_cdn_download_url(cdn_base_url: &str, media: &CdnMedia) -> Option<String> {
    if let Some(full) = media
        .full_url
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty())
    {
        return Some(full.to_string());
    }
    media
        .encrypt_query_param
        .as_deref()
        .filter(|value| !value.is_empty())
        .map(|param| {
            format!(
                "{cdn_base_url}/download?encrypted_query_param={}",
                percent_encode(param)
            )
        })
}

pub(super) fn should_process(msg: &WeixinMessage) -> bool {
    if msg.message_type != Some(MSG_TYPE_USER) {
        return false;
    }
    if msg.delete_time_ms.unwrap_or(0) > 0 {
        return false;
    }
    if msg.message_state == Some(MSG_STATE_GENERATING) {
        return false;
    }
    true
}

fn is_media_item(item: &MessageItem) -> bool {
    matches!(
        item.item_type,
        Some(ITEM_TYPE_IMAGE | ITEM_TYPE_VIDEO | ITEM_TYPE_FILE | ITEM_TYPE_VOICE)
    )
}

fn body_from_item_list(items: &[MessageItem]) -> String {
    for item in items {
        if item.item_type == Some(ITEM_TYPE_TEXT)
            && let Some(text) = item.text_item.as_ref().and_then(|t| t.text.as_deref())
        {
            let text = text.to_string();
            if let Some(ref_msg) = &item.ref_msg {
                if let Some(ref_item) = &ref_msg.message_item
                    && is_media_item(ref_item)
                {
                    return text;
                }
                let mut parts = Vec::new();
                if let Some(title) = &ref_msg.title {
                    parts.push(title.clone());
                }
                if let Some(ref_item) = &ref_msg.message_item {
                    let ref_body = body_from_item_list(std::slice::from_ref(ref_item.as_ref()));
                    if !ref_body.is_empty() {
                        parts.push(ref_body);
                    }
                }
                if parts.is_empty() {
                    return text;
                }
                return format!("[引用: {}]\n{text}", parts.join(" | "));
            }
            return text;
        }
        if item.item_type == Some(ITEM_TYPE_VOICE)
            && let Some(voice_text) = item.voice_item.as_ref().and_then(|v| v.text.as_deref())
        {
            return voice_text.to_string();
        }
    }
    String::new()
}

fn extract_media(items: &[MessageItem]) -> Option<MediaInfo> {
    for item in items {
        if let Some(info) = extract_media_from_item(item) {
            return Some(info);
        }
    }
    for item in items {
        if let Some(ref_item) = item
            .ref_msg
            .as_ref()
            .and_then(|ref_msg| ref_msg.message_item.as_deref())
            && let Some(info) = extract_media_from_item(ref_item)
        {
            return Some(info);
        }
    }
    None
}

fn extract_media_from_item(item: &MessageItem) -> Option<MediaInfo> {
    match item.item_type? {
        ITEM_TYPE_IMAGE => {
            let img = item.image_item.as_ref()?;
            let aes_key = if let Some(hex_key) = &img.aeskey {
                let bytes = hex_to_bytes(hex_key).ok()?;
                (bytes.len() == 16).then(|| BASE64_STANDARD.encode(&bytes))
            } else {
                img.media.as_ref().and_then(|media| media.aes_key.clone())
            };
            Some(MediaInfo {
                media_type: MediaType::Image,
                cdn_media: img.media.clone(),
                file_name: None,
                aes_key_base64: aes_key,
            })
        }
        ITEM_TYPE_VIDEO => {
            let vid = item.video_item.as_ref()?;
            Some(MediaInfo {
                media_type: MediaType::Video,
                cdn_media: vid.media.clone(),
                file_name: None,
                aes_key_base64: vid.media.as_ref().and_then(|media| media.aes_key.clone()),
            })
        }
        ITEM_TYPE_FILE => {
            let file = item.file_item.as_ref()?;
            Some(MediaInfo {
                media_type: MediaType::File,
                cdn_media: file.media.clone(),
                file_name: file.file_name.clone(),
                aes_key_base64: file.media.as_ref().and_then(|media| media.aes_key.clone()),
            })
        }
        ITEM_TYPE_VOICE => {
            let voice = item.voice_item.as_ref()?;
            if voice.text.is_some() {
                return None;
            }
            Some(MediaInfo {
                media_type: MediaType::Voice,
                cdn_media: voice.media.clone(),
                file_name: None,
                aes_key_base64: voice.media.as_ref().and_then(|media| media.aes_key.clone()),
            })
        }
        _ => None,
    }
}

pub(super) fn parse_inbound_message(msg: &WeixinMessage) -> InboundMessage {
    let items = msg.item_list.as_deref().unwrap_or(&[]);
    let body = body_from_item_list(items);
    InboundMessage {
        from: msg.from_user_id.clone().unwrap_or_default(),
        context_token: msg.context_token.clone(),
        body: (!body.is_empty()).then_some(body),
        media: extract_media(items),
    }
}

pub(super) async fn sleep_or_cancel(duration: Duration, cancel: &CancellationToken) {
    tokio::select! {
        () = cancel.cancelled() => {},
        () = tokio::time::sleep(duration) => {},
    }
}

#[cfg(test)]
mod contract_tests {
    use std::sync::Arc;
    use std::sync::atomic::{AtomicUsize, Ordering};

    use serde_json::json;

    use super::*;
    use crate::adapters::mock_http::{MockResponse, MockServer};

    #[tokio::test]
    async fn weixin_qr_login_get_updates_send_text_and_typing_cache_contract() {
        let getconfig_calls = Arc::new(AtomicUsize::new(0));
        let getconfig_calls_ref = getconfig_calls.clone();

        let server = MockServer::start(move |req| {
            // Every iLink endpoint must include iLink-App-Id & iLink-App-ClientVersion.
            assert_eq!(req.header("ilink-app-id"), Some(ILINK_APP_ID));
            assert_eq!(
                req.header("ilink-app-clientversion"),
                Some(CLIENT_VERSION.to_string()).as_deref()
            );

            match (req.method.as_str(), req.path.as_str()) {
                ("POST", "/ilink/bot/get_bot_qrcode") => {
                    assert_eq!(req.query.as_deref(), Some("bot_type=3"));
                    assert!(
                        req.header("authorization").is_none(),
                        "QR start must be unauthenticated"
                    );
                    let uin_raw = BASE64_STANDARD
                        .decode(req.header("x-wechat-uin").expect("X-WECHAT-UIN header"))
                        .unwrap();
                    assert!(
                        std::str::from_utf8(&uin_raw)
                            .unwrap()
                            .parse::<u32>()
                            .is_ok()
                    );
                    let body = req.json_body();
                    assert_eq!(
                        body["local_token_list"].as_array().unwrap().len(),
                        10,
                        "local_token_list must cap at 10"
                    );
                    MockResponse::json(
                        200,
                        json!({
                            "qrcode": "qr-tok-1",
                            "qrcode_img_content": "https://weixin.qq.com/qr/1"
                        }),
                    )
                }
                ("GET", "/ilink/bot/get_qrcode_status") => {
                    let q = req.query.as_deref().unwrap_or_default();
                    assert!(q.contains("qrcode=qr-tok-1"), "q={q}");
                    if q.contains("verify_code=8899") {
                        MockResponse::json(
                            200,
                            json!({
                                "status": "confirmed",
                                "bot_token": "bt-live",
                                "ilink_bot_id": "bot-42",
                                "baseurl": "https://ilinkai.weixin.qq.com/",
                                "ilink_user_id": "user-7"
                            }),
                        )
                    } else {
                        MockResponse::json(200, json!({ "status": "need_verifycode" }))
                    }
                }
                ("POST", "/ilink/bot/getupdates") => {
                    assert_eq!(req.header("authorization"), Some("Bearer bt-live"));
                    assert_eq!(req.header("authorizationtype"), Some("ilink_bot_token"));
                    let body = req.json_body();
                    assert_eq!(body["get_updates_buf"], "buf-0");
                    assert_eq!(body["base_info"]["channel_version"], CHANNEL_VERSION);
                    MockResponse::json(
                        200,
                        json!({
                            "ret": 0,
                            "get_updates_buf": "buf-1",
                            "longpolling_timeout_ms": 25000,
                            "msgs": [{
                                "message_type": 1,
                                "from_user_id": "user-7",
                                "context_token": "ctx-99",
                                "item_list": [{ "type": 1, "text_item": { "text": "你好" } }]
                            }]
                        }),
                    )
                }
                ("POST", "/ilink/bot/sendmessage") => {
                    assert_eq!(req.header("authorization"), Some("Bearer bt-live"));
                    let body = req.json_body();
                    let text = body["msg"]["item_list"][0]["text_item"]["text"]
                        .as_str()
                        .unwrap_or_default();
                    if text == "fail-stale" {
                        MockResponse::json(200, json!({ "ret": -14, "errmsg": "stale token" }))
                    } else if text == "empty-body-ok" {
                        MockResponse::empty(200)
                    } else {
                        MockResponse::json(200, json!({ "message_id": 1001 }))
                    }
                }
                ("POST", "/ilink/bot/getconfig") => {
                    getconfig_calls_ref.fetch_add(1, Ordering::SeqCst);
                    assert_eq!(req.json_body()["ilink_user_id"], "user-7");
                    MockResponse::json(200, json!({ "ret": 0, "typing_ticket": "tkt-1" }))
                }
                ("POST", "/ilink/bot/sendtyping") => {
                    let body = req.json_body();
                    assert_eq!(body["ilink_user_id"], "user-7");
                    assert_eq!(body["typing_ticket"], "tkt-1");
                    assert!(matches!(body["status"].as_u64(), Some(1 | 2)));
                    MockResponse::json(200, json!({ "ret": 0 }))
                }
                other => panic!("unexpected Weixin mock request: {other:?}"),
            }
        })
        .await;

        let qr_api = WeixinApi::with_endpoints(&server.base_url, &server.base_url, String::new());
        let existing: Vec<String> = (0..15).map(|i| format!("old-{i}")).collect();
        let session = qr_api.start_qr_login(&existing).await.unwrap();
        assert_eq!(session.qrcode, "qr-tok-1");
        assert!(matches!(
            qr_api.poll_qr_status(&session.qrcode, None).await.unwrap(),
            LoginStatus::NeedVerifyCode
        ));
        match qr_api
            .poll_qr_status(&session.qrcode, Some("8899"))
            .await
            .unwrap()
        {
            LoginStatus::Confirmed {
                bot_token,
                ilink_bot_id,
                ilink_user_id,
                ..
            } => {
                assert_eq!(bot_token, "bt-live");
                assert_eq!(ilink_bot_id, "bot-42");
                assert_eq!(ilink_user_id, "user-7");
            }
            other => panic!("expected Confirmed, got {other:?}"),
        }

        let api =
            WeixinApi::with_endpoints(&server.base_url, &server.base_url, "bt-live".to_string());
        let updates = api
            .get_updates("buf-0", Duration::from_secs(5))
            .await
            .unwrap();
        assert_eq!(updates.get_updates_buf.as_deref(), Some("buf-1"));
        assert_eq!(updates.longpolling_timeout_ms, Some(25_000));
        let msg = &updates.msgs.as_ref().unwrap()[0];
        let parsed = parse_inbound_message(msg);
        assert_eq!(parsed.body.as_deref(), Some("你好"));
        assert_eq!(parsed.context_token.as_deref(), Some("ctx-99"));

        // sendMessage accepts absent ret (`{"message_id": 1001}`), empty body, and rejects non-zero ret.
        api.send_text("user-7", "ok-msg", Some("ctx-99"))
            .await
            .unwrap();
        api.send_text("user-7", "empty-body-ok", Some("ctx-99"))
            .await
            .unwrap();
        assert!(
            api.send_text("user-7", "fail-stale", Some("ctx-99"))
                .await
                .is_err()
        );

        // Typing ticket fetched once and cached for subsequent cancel call.
        api.send_typing("user-7", Some("ctx-99"), true)
            .await
            .unwrap();
        api.send_typing("user-7", Some("ctx-99"), false)
            .await
            .unwrap();
        assert_eq!(getconfig_calls.load(Ordering::SeqCst), 1);
    }

    #[tokio::test]
    async fn weixin_encrypted_cdn_upload_retry_send_and_download_decrypt_roundtrip() {
        let cdn_blobs: Arc<StdMutex<HashMap<String, Vec<u8>>>> =
            Arc::new(StdMutex::new(HashMap::new()));
        let sent_messages: Arc<StdMutex<Vec<serde_json::Value>>> =
            Arc::new(StdMutex::new(Vec::new()));
        let upload_attempts = Arc::new(AtomicUsize::new(0));

        let blobs_ref = cdn_blobs.clone();
        let sent_ref = sent_messages.clone();
        let attempts_ref = upload_attempts.clone();

        let server = MockServer::start(move |req| match (req.method.as_str(), req.path.as_str()) {
            ("POST", "/ilink/bot/getuploadurl") => {
                let body = req.json_body();
                assert_eq!(body["no_need_thumb"], true);
                assert_eq!(body["aeskey"].as_str().unwrap().len(), 32);
                let filekey = body["filekey"].as_str().unwrap();
                MockResponse::json(200, json!({ "upload_param": format!("up-{filekey}") }))
            }
            ("POST", "/c2c/upload") => {
                let attempt = attempts_ref.fetch_add(1, Ordering::SeqCst) + 1;
                if attempt == 1 {
                    // Inject one transient 500 to verify retry logic.
                    return MockResponse::empty(500);
                }
                let q = req.query.as_deref().unwrap_or_default();
                assert!(q.contains("encrypted_query_param=up-"), "q={q}");
                assert!(q.contains("filekey="), "q={q}");
                assert_eq!(req.header("content-type"), Some("application/octet-stream"));
                let param = format!("dl-param-{attempt}");
                blobs_ref
                    .lock()
                    .unwrap()
                    .insert(param.clone(), req.body.clone());
                MockResponse::empty(200).with_header("x-encrypted-param", param)
            }
            ("POST", "/ilink/bot/sendmessage") => {
                sent_ref.lock().unwrap().push(req.json_body());
                MockResponse::json(200, json!({ "message_id": 2002 }))
            }
            ("GET", "/c2c/download") => {
                let q = req.query.as_deref().unwrap_or_default();
                let param = q.strip_prefix("encrypted_query_param=").unwrap();
                let bytes = blobs_ref.lock().unwrap().get(param).cloned().unwrap();
                MockResponse::bytes(200, bytes)
            }
            other => panic!("unexpected Weixin CDN mock request: {other:?}"),
        })
        .await;

        let api = WeixinApi::with_endpoints(
            &server.base_url,
            &format!("{}/c2c", server.base_url),
            "bt-cdn".to_string(),
        );
        let dir = tempfile::tempdir().unwrap();

        // Test both image (media_type=1) and generic file (media_type=3) round-trips.
        let cases = [
            (
                "photo.png",
                b"\x89PNG\r\n\x1a\nfake-image-payload-1234567890".as_slice(),
                MediaType::Image,
            ),
            (
                "report.pdf",
                b"%PDF-1.7\nhello weixin encrypted file!".as_slice(),
                MediaType::File,
            ),
        ];

        for (name, plaintext, expected_type) in cases {
            let src_path = dir.path().join(name);
            tokio::fs::write(&src_path, plaintext).await.unwrap();
            api.send_media("user-7", &src_path, Some("ctx-cdn"))
                .await
                .unwrap();

            let sent = sent_messages.lock().unwrap().pop().unwrap();
            // Verify ciphertext stored on CDN is NOT plaintext and has exact PKCS7 padded size.
            let item = &sent["msg"]["item_list"][0];
            let cdn_media = if expected_type == MediaType::Image {
                &item["image_item"]["media"]
            } else {
                &item["file_item"]["media"]
            };
            let dl_param = cdn_media["encrypt_query_param"].as_str().unwrap();
            let stored_cipher = cdn_blobs.lock().unwrap().get(dl_param).cloned().unwrap();
            assert_ne!(stored_cipher, plaintext);
            assert_eq!(stored_cipher.len(), aes_ecb_padded_size(plaintext.len()));
            assert_eq!(cdn_media["encrypt_type"], 1);

            // Replay outbound message as an inbound message and download + decrypt through CDN.
            let mut inbound_wire: WeixinMessage =
                serde_json::from_value(sent["msg"].clone()).unwrap();
            inbound_wire.message_type = Some(MSG_TYPE_USER);
            let parsed = parse_inbound_message(&inbound_wire);
            let media = parsed.media.expect("parsed media info");
            assert_eq!(media.media_type, expected_type);

            let dst_path = dir.path().join(format!("dec-{name}"));
            api.download_media(&media, &dst_path).await.unwrap();
            assert_eq!(tokio::fs::read(&dst_path).await.unwrap(), plaintext);
        }

        // First upload retried once after HTTP 500 + second upload succeeded on first try = 3 attempts.
        assert_eq!(upload_attempts.load(Ordering::SeqCst), 3);
    }

    #[tokio::test]
    async fn weixin_context_token_renewal_hint_inline_and_reset_on_new_token() {
        let sent_texts: Arc<StdMutex<Vec<(String, String)>>> = Arc::new(StdMutex::new(Vec::new()));
        let sent_ref = sent_texts.clone();

        let server = MockServer::start(move |req| match (req.method.as_str(), req.path.as_str()) {
            ("POST", "/ilink/bot/sendmessage") => {
                let body = req.json_body();
                let ctx = body["msg"]["context_token"]
                    .as_str()
                    .unwrap_or_default()
                    .to_string();
                let text = body["msg"]["item_list"][0]["text_item"]["text"]
                    .as_str()
                    .unwrap_or_default()
                    .to_string();
                if text.starts_with("fail-once") {
                    return MockResponse::json(200, json!({ "ret": -1, "errmsg": "transient" }));
                }
                sent_ref.lock().unwrap().push((ctx, text));
                MockResponse::json(200, json!({ "message_id": 3001 }))
            }
            other => panic!("unexpected Weixin quota mock request: {other:?}"),
        })
        .await;

        let api =
            WeixinApi::with_endpoints(&server.base_url, &server.base_url, "bt-quota".to_string());
        assert!(api.set_context_token("user-7", "ctx-1"));

        // Messages 1..=7 carry no renewal hint.
        for idx in 1..CONTEXT_TOKEN_WARN_AT {
            api.send_text("user-7", &format!("msg-{idx}"), Some("ctx-1"))
                .await
                .unwrap();
        }
        // Setting the same token again must NOT reset the send counter.
        assert!(!api.set_context_token("user-7", "ctx-1"));
        assert_eq!(sent_texts.lock().unwrap().len(), 7);
        assert!(
            sent_texts
                .lock()
                .unwrap()
                .iter()
                .all(|(_, text)| !text.contains(CONTEXT_TOKEN_RENEWAL_HINT))
        );

        // A failed send on #8 must NOT consume quota or suppress the warning.
        assert!(
            api.send_text("user-7", "fail-once", Some("ctx-1"))
                .await
                .is_err()
        );
        let (_, sends_after_fail) = api.export_context_state();
        assert_eq!(sends_after_fail.get("user-7"), Some(&7));

        // Message #8 appends the renewal hint inline with zero extra HTTP calls.
        api.send_text("user-7", "msg-8", Some("ctx-1"))
            .await
            .unwrap();
        {
            let sent = sent_texts.lock().unwrap();
            assert_eq!(sent.len(), 8);
            assert_eq!(sent[7].1, format!("msg-8\n\n{CONTEXT_TOKEN_RENEWAL_HINT}"));
        }

        // Messages #9, #10, and #11 (past limit) are still sent without repeating the hint.
        for idx in 9..=11 {
            api.send_text("user-7", &format!("msg-{idx}"), Some("ctx-1"))
                .await
                .unwrap();
        }
        {
            let sent = sent_texts.lock().unwrap();
            assert_eq!(sent.len(), 11);
            for item in &sent[8..11] {
                assert!(!item.1.contains(CONTEXT_TOKEN_RENEWAL_HINT));
            }
        }
        let (tokens, sends) = api.export_context_state();
        assert_eq!(tokens.get("user-7").map(String::as_str), Some("ctx-1"));
        assert_eq!(sends.get("user-7"), Some(&11));

        // A new inbound context_token resets the counter and warning flag.
        assert!(api.set_context_token("user-7", "ctx-2"));
        let (tokens, sends) = api.export_context_state();
        assert_eq!(tokens.get("user-7").map(String::as_str), Some("ctx-2"));
        assert!(!sends.contains_key("user-7"));

        // A stale lagging reply carrying the old ctx-1 must not pollute ctx-2's quota.
        api.send_text("user-7", "stale-reply", Some("ctx-1"))
            .await
            .unwrap();
        let (_, sends_after_stale) = api.export_context_state();
        assert!(!sends_after_stale.contains_key("user-7"));

        // Seven fresh messages under ctx-2 are clean; the 8th attaches the hint again.
        sent_texts.lock().unwrap().clear();
        for idx in 1..=CONTEXT_TOKEN_WARN_AT {
            api.send_text("user-7", &format!("new-{idx}"), Some("ctx-2"))
                .await
                .unwrap();
        }
        let sent = sent_texts.lock().unwrap();
        assert_eq!(sent.len(), CONTEXT_TOKEN_WARN_AT as usize);
        for item in &sent[..7] {
            assert!(!item.1.contains(CONTEXT_TOKEN_RENEWAL_HINT));
        }
        assert_eq!(sent[7].1, format!("new-8\n\n{CONTEXT_TOKEN_RENEWAL_HINT}"));
    }

    #[tokio::test]
    async fn weixin_context_token_renewal_hint_overflow_media_import_and_followup_retry() {
        let sent_messages: Arc<StdMutex<Vec<serde_json::Value>>> =
            Arc::new(StdMutex::new(Vec::new()));
        let fail_first_hint = Arc::new(AtomicUsize::new(0));
        let sent_ref = sent_messages.clone();
        let fail_hint_ref = fail_first_hint.clone();

        let server = MockServer::start(move |req| match (req.method.as_str(), req.path.as_str()) {
            ("POST", "/ilink/bot/getuploadurl") => {
                let filekey = req.json_body()["filekey"].as_str().unwrap().to_string();
                MockResponse::json(200, json!({ "upload_param": format!("up-{filekey}") }))
            }
            ("POST", "/c2c/upload") => {
                MockResponse::empty(200).with_header("x-encrypted-param", "dl-media-1")
            }
            ("POST", "/ilink/bot/sendmessage") => {
                let body = req.json_body();
                let to = body["msg"]["to_user_id"].as_str().unwrap_or_default();
                let text = body["msg"]["item_list"][0]["text_item"]["text"]
                    .as_str()
                    .unwrap_or_default();
                if to == "user-retry"
                    && text == CONTEXT_TOKEN_RENEWAL_HINT
                    && fail_hint_ref.fetch_add(1, Ordering::SeqCst) == 0
                {
                    return MockResponse::empty(500);
                }
                sent_ref.lock().unwrap().push(body);
                MockResponse::json(200, json!({ "message_id": 4001 }))
            }
            other => panic!("unexpected Weixin follow-up mock request: {other:?}"),
        })
        .await;

        let api = WeixinApi::with_endpoints(
            &server.base_url,
            &format!("{}/c2c", server.base_url),
            "bt-followup".to_string(),
        );
        api.import_context_tokens(
            HashMap::from([
                ("user-long".to_string(), "ctx-long".to_string()),
                ("user-resumed".to_string(), "ctx-resumed".to_string()),
                ("user-media".to_string(), "ctx-media".to_string()),
                ("user-retry".to_string(), "ctx-retry".to_string()),
            ]),
            HashMap::from([
                ("user-long".to_string(), 7),
                ("user-resumed".to_string(), 8),
                ("user-media".to_string(), 7),
                ("user-retry".to_string(), 7),
            ]),
        );

        // 1. A near-4000-char 8th text must NOT overflow 4000 chars; hint goes in a follow-up.
        let long_text = "字".repeat(WEIXIN_TEXT_CHUNK_CHARS - 10);
        api.send_text("user-long", &long_text, Some("ctx-long"))
            .await
            .unwrap();
        api.send_text("user-long", "after-long", Some("ctx-long"))
            .await
            .unwrap();
        {
            let sent = sent_messages.lock().unwrap();
            assert_eq!(sent.len(), 3);
            assert_eq!(
                sent[0]["msg"]["item_list"][0]["text_item"]["text"].as_str(),
                Some(long_text.as_str())
            );
            assert_eq!(
                sent[1]["msg"]["item_list"][0]["text_item"]["text"].as_str(),
                Some(CONTEXT_TOKEN_RENEWAL_HINT)
            );
            assert_eq!(
                sent[2]["msg"]["item_list"][0]["text_item"]["text"].as_str(),
                Some("after-long")
            );
        }
        assert_eq!(api.export_context_state().1.get("user-long"), Some(&10));

        // 2. Restored user already at count=8 must NOT receive a duplicate hint on #9.
        sent_messages.lock().unwrap().clear();
        api.send_text("user-resumed", "post-restart", Some("ctx-resumed"))
            .await
            .unwrap();
        {
            let sent = sent_messages.lock().unwrap();
            assert_eq!(sent.len(), 1);
            assert_eq!(
                sent[0]["msg"]["item_list"][0]["text_item"]["text"].as_str(),
                Some("post-restart")
            );
        }

        // 3. Hitting #8 via send_media delivers media then one standalone follow-up hint.
        sent_messages.lock().unwrap().clear();
        let dir = tempfile::tempdir().unwrap();
        let img = dir.path().join("shot.png");
        tokio::fs::write(&img, b"\x89PNG\r\n\x1a\npayload")
            .await
            .unwrap();
        api.send_media("user-media", &img, Some("ctx-media"))
            .await
            .unwrap();
        api.send_text("user-media", "after-media", Some("ctx-media"))
            .await
            .unwrap();
        {
            let sent = sent_messages.lock().unwrap();
            assert_eq!(sent.len(), 3);
            assert_eq!(sent[0]["msg"]["item_list"][0]["type"], ITEM_TYPE_IMAGE);
            assert_eq!(
                sent[1]["msg"]["item_list"][0]["text_item"]["text"].as_str(),
                Some(CONTEXT_TOKEN_RENEWAL_HINT)
            );
            assert_eq!(
                sent[2]["msg"]["item_list"][0]["text_item"]["text"].as_str(),
                Some("after-media")
            );
        }
        assert_eq!(api.export_context_state().1.get("user-media"), Some(&10));

        // 4. If follow-up hint delivery fails, primary still succeeds and next send retries hint.
        sent_messages.lock().unwrap().clear();
        api.send_text("user-retry", &long_text, Some("ctx-retry"))
            .await
            .unwrap();
        assert_eq!(api.export_context_state().1.get("user-retry"), Some(&8));
        api.send_text("user-retry", "next-short", Some("ctx-retry"))
            .await
            .unwrap();
        {
            let sent = sent_messages.lock().unwrap();
            assert_eq!(sent.len(), 2);
            assert_eq!(
                sent[0]["msg"]["item_list"][0]["text_item"]["text"].as_str(),
                Some(long_text.as_str())
            );
            assert_eq!(
                sent[1]["msg"]["item_list"][0]["text_item"]["text"].as_str(),
                Some(format!("next-short\n\n{CONTEXT_TOKEN_RENEWAL_HINT}").as_str())
            );
        }
        assert_eq!(api.export_context_state().1.get("user-retry"), Some(&9));
    }

    #[tokio::test]
    async fn weixin_cdn_download_enforces_size_limit() {
        let server = MockServer::start(move |req| match (req.method.as_str(), req.path.as_str()) {
            ("GET", "/c2c/download") => MockResponse::bytes(200, vec![0x42u8; 128]),
            other => panic!("unexpected Weixin limit mock request: {other:?}"),
        })
        .await;

        let api = WeixinApi::with_endpoints(
            &server.base_url,
            &format!("{}/c2c", server.base_url),
            "bt-limit".to_string(),
        );
        let dir = tempfile::tempdir().unwrap();
        let dest = dir.path().join("oversize.bin");
        let media = MediaInfo {
            media_type: MediaType::File,
            cdn_media: Some(CdnMedia {
                encrypt_query_param: Some("oversize".into()),
                aes_key: None,
                encrypt_type: None,
                full_url: None,
            }),
            file_name: Some("oversize.bin".into()),
            aes_key_base64: None,
        };
        let err = api
            .download_media_with_limit(&media, &dest, 64)
            .await
            .unwrap_err();
        assert!(
            err.to_string().contains("exceeds 64 byte limit"),
            "unexpected error: {err:#}"
        );
        assert!(!dest.exists());
    }
}
