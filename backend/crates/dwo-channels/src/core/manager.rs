use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};
use std::sync::{Arc, RwLock};
use std::time::Duration;

use anyhow::{Context, Result, bail};
use serde::{Deserialize, Serialize};
use tokio::sync::Mutex;
use tokio::time::Instant;
use uuid::Uuid;

use crate::{ChannelAccount, ChannelKind, ChannelSummary, OutputMode};

const DEFAULT_REPLAY_TURNS: usize = 5;
const MAX_REPLAY_TURNS: usize = 10;

/// 飞书开发者后台（国内版）—— 长连接和 OpenAPI 都走这个域名。
pub const FEISHU_BASE_URL: &str = "https://open.feishu.cn";

fn default_replay_turns() -> usize {
    DEFAULT_REPLAY_TURNS
}

fn validate_replay_turns(replay_turns: usize, channel: &str) -> Result<()> {
    if replay_turns > MAX_REPLAY_TURNS {
        bail!("channels.{channel}.replayTurns must be at most {MAX_REPLAY_TURNS}");
    }
    Ok(())
}

/// Shared configuration parsed from `profile.yaml` for every channel kind.
#[derive(Debug, Clone)]
pub struct ChannelCommonConfig {
    /// Legacy `profile.yaml` channel-level `enabled` flag, kept read-only solely
    /// as fallback for pre-existing `.secret` envelopes that predate per-account
    /// `enabled`.
    pub(crate) legacy_enabled: Option<bool>,
    pub replay_turns: usize,
    pub output_mode: OutputMode,
    pub streaming: bool,
    pub proxy: Option<String>,
}

impl PartialEq for ChannelCommonConfig {
    fn eq(&self, other: &Self) -> bool {
        self.replay_turns == other.replay_turns
            && self.output_mode == other.output_mode
            && self.streaming == other.streaming
            && self.proxy == other.proxy
    }
}

impl Eq for ChannelCommonConfig {}

impl Default for ChannelCommonConfig {
    fn default() -> Self {
        Self {
            legacy_enabled: None,
            replay_turns: DEFAULT_REPLAY_TURNS,
            output_mode: OutputMode::Last,
            streaming: false,
            proxy: None,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ChannelConfigWire {
    #[serde(default)]
    enabled: Option<bool>,
    #[serde(default = "default_replay_turns")]
    replay_turns: usize,
    #[serde(default)]
    output_mode: OutputMode,
    #[serde(default)]
    streaming: Option<bool>,
    #[serde(default)]
    tg_proxy: Option<String>,
    #[serde(default)]
    discord_proxy: Option<String>,
}

pub(crate) fn parse_channel_config(
    kind: ChannelKind,
    value: serde_json::Value,
) -> Result<ChannelCommonConfig> {
    let channel = kind.as_str();
    let wire: ChannelConfigWire =
        serde_json::from_value(value).with_context(|| format!("parse channels.{channel}"))?;
    validate_replay_turns(wire.replay_turns, channel)?;
    if kind == ChannelKind::Weixin && wire.streaming.is_some() {
        bail!("channels.weixin does not support streaming");
    }
    if let Some(proxy) = wire.tg_proxy.as_deref() {
        anyhow::ensure!(
            kind == ChannelKind::Telegram,
            "tgProxy is only supported for Telegram"
        );
        if proxy.trim().is_empty() {
            bail!("channels.telegram.tgProxy must be null or a non-empty HTTP proxy URL");
        }
        if !proxy.starts_with("http://") && !proxy.starts_with("https://") {
            bail!("channels.telegram.tgProxy must use an http:// or https:// URL");
        }
    }
    if let Some(proxy) = wire.discord_proxy.as_deref() {
        anyhow::ensure!(
            kind == ChannelKind::Discord,
            "discordProxy is only supported for Discord"
        );
        crate::shared::transport::proxy_url(proxy)?;
    }
    let proxy = match kind {
        ChannelKind::Telegram => wire.tg_proxy,
        ChannelKind::Discord => wire.discord_proxy,
        _ => None,
    };
    Ok(ChannelCommonConfig {
        legacy_enabled: wire.enabled,
        replay_turns: wire.replay_turns,
        output_mode: wire.output_mode,
        streaming: kind != ChannelKind::Weixin && wire.streaming.unwrap_or(false),
        proxy,
    })
}

/// Generic TTL store for in-progress channel bind flows owned by each adapter.
pub(crate) struct PendingBindStore<T> {
    entries: Mutex<HashMap<String, PendingEntry<T>>>,
}

struct PendingEntry<T> {
    value: T,
    expires_at: Instant,
}

pub(crate) enum PendingLookup<T> {
    Found(T),
    Expired,
    Missing,
}

impl<T> Default for PendingBindStore<T> {
    fn default() -> Self {
        Self::new()
    }
}

impl<T> PendingBindStore<T> {
    pub(crate) fn new() -> Self {
        Self {
            entries: Mutex::new(HashMap::new()),
        }
    }

    pub(crate) async fn insert(&self, id: String, value: T, ttl: Duration, exclusive: bool) {
        let now = Instant::now();
        let mut entries = self.entries.lock().await;
        entries.retain(|_, entry| now < entry.expires_at);
        if exclusive {
            entries.clear();
        }
        entries.insert(
            id,
            PendingEntry {
                value,
                expires_at: now + ttl,
            },
        );
    }

    pub(crate) async fn insert_with_timeout(
        self: &Arc<Self>,
        id: String,
        value: T,
        expires_at: Instant,
        exclusive: bool,
    ) where
        T: Send + 'static,
    {
        let now = Instant::now();
        {
            let mut entries = self.entries.lock().await;
            entries.retain(|_, entry| now < entry.expires_at);
            if exclusive {
                entries.clear();
            }
            entries.insert(id.clone(), PendingEntry { value, expires_at });
        }
        let weak = Arc::downgrade(self);
        tokio::spawn(async move {
            tokio::time::sleep_until(expires_at).await;
            if let Some(store) = weak.upgrade() {
                store.remove_if_expired(&id, expires_at).await;
            }
        });
    }

    pub(crate) async fn remove_if_expired(&self, id: &str, expected_deadline: Instant) {
        let mut entries = self.entries.lock().await;
        if entries
            .get(id)
            .is_some_and(|entry| entry.expires_at == expected_deadline)
        {
            entries.remove(id);
        }
    }

    pub(crate) async fn with_entry_mut<R>(
        &self,
        id: &str,
        f: impl FnOnce(&mut T) -> R,
    ) -> PendingLookup<R> {
        let now = Instant::now();
        let mut entries = self.entries.lock().await;
        if entries.get(id).is_some_and(|entry| now >= entry.expires_at) {
            entries.retain(|_, entry| now < entry.expires_at);
            return PendingLookup::Expired;
        }
        entries.retain(|_, entry| now < entry.expires_at);
        match entries.get_mut(id) {
            Some(entry) => PendingLookup::Found(f(&mut entry.value)),
            None => PendingLookup::Missing,
        }
    }

    pub(crate) async fn get_cloned(&self, id: &str) -> PendingLookup<T>
    where
        T: Clone,
    {
        self.with_entry_mut(id, |value| value.clone()).await
    }

    pub(crate) async fn take(&self, id: &str) -> Option<T> {
        self.entries
            .lock()
            .await
            .remove(id)
            .map(|entry| entry.value)
    }

    pub(crate) async fn remove(&self, id: &str) {
        let now = Instant::now();
        let mut entries = self.entries.lock().await;
        entries.retain(|_, entry| now < entry.expires_at);
        entries.remove(id);
    }

    pub(crate) async fn remove_if(&self, id: &str, predicate: impl FnOnce(&T) -> bool) {
        let mut entries = self.entries.lock().await;
        if entries.get(id).is_some_and(|entry| predicate(&entry.value)) {
            entries.remove(id);
        }
    }

    pub(crate) async fn clear(&self) {
        self.entries.lock().await.clear();
    }

    pub(crate) async fn retain_fresh(&self, mut keep_on_expire: impl FnMut(&T) -> bool) {
        let now = Instant::now();
        self.entries
            .lock()
            .await
            .retain(|_, entry| now < entry.expires_at || keep_on_expire(&entry.value));
    }

    #[cfg(test)]
    pub(crate) async fn is_empty(&self) -> bool {
        self.entries.lock().await.is_empty()
    }
}

#[derive(Clone, Deserialize, Serialize)]
pub(crate) struct SocketSecret {
    pub bot_id: String,
    pub credential: String,
    pub user_id: String,
    pub chat_id: String,
}

impl SocketSecret {
    pub(crate) fn validate(&self) -> Result<()> {
        anyhow::ensure!(
            [&self.bot_id, &self.credential, &self.user_id, &self.chat_id]
                .into_iter()
                .all(|value| !value.trim().is_empty() && !value.chars().any(char::is_control)),
            "incomplete channel credentials or private chat identity"
        );
        Ok(())
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChannelState<T = EmptyChannelState> {
    pub selected_session_id: Option<String>,
    /// Text the platform refused to deliver. Persisted with the account so a
    /// restart or reconnect can replay it; oldest entries are dropped first.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub deferred: Vec<String>,
    #[serde(flatten)]
    pub adapter: T,
}

pub(crate) const MAX_DEFERRED_MESSAGES: usize = 10;
pub(crate) const MAX_DEFERRED_CHARS: usize = 18_000;

/// Drops the oldest entries until the outbox fits the shared budget. A single
/// oversized message is kept: dropping it would lose the only copy.
pub(crate) fn trim_deferred(queue: &mut Vec<String>) {
    let mut total: usize = queue.iter().map(|item| item.chars().count()).sum();
    while queue.len() > MAX_DEFERRED_MESSAGES || (queue.len() > 1 && total > MAX_DEFERRED_CHARS) {
        let dropped = queue.remove(0);
        total = total.saturating_sub(dropped.chars().count());
    }
}

pub(crate) fn enqueue_deferred(queue: &mut Vec<String>, text: &str) {
    queue.push(text.to_string());
    trim_deferred(queue);
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct EmptyChannelState {}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct WeixinTransportState {
    pub sync_buf: Option<String>,
    pub context_tokens: HashMap<String, String>,
    #[serde(default, skip_serializing_if = "HashMap::is_empty")]
    pub context_token_sends: HashMap<String, u32>,
}

pub type WeixinChannelState = ChannelState<WeixinTransportState>;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct TelegramSecret {
    #[serde(default)]
    pub bot_token: Option<String>,
    #[serde(default)]
    pub bot_id: u64,
    #[serde(default)]
    pub bot_username: String,
    #[serde(default)]
    pub bound_user_id: u64,
    #[serde(default)]
    pub bound_chat_id: i64,
}

impl TelegramSecret {
    pub(crate) fn token(&self) -> Option<&str> {
        self.bot_token
            .as_deref()
            .map(str::trim)
            .filter(|token| !token.is_empty())
    }

    pub(crate) fn is_bound(&self) -> bool {
        self.bot_id != 0
            && !self.bot_username.trim().is_empty()
            && self.bound_user_id != 0
            && self.bound_chat_id > 0
    }

    pub(crate) fn validate(&self) -> Result<()> {
        if self.bot_token.is_some() && self.token().is_none() {
            bail!("channels.telegram secret field botToken must not be empty");
        }
        let untouched = self.bot_id == 0
            && self.bot_username.trim().is_empty()
            && self.bound_user_id == 0
            && self.bound_chat_id == 0;
        if !self.is_bound() && !untouched {
            bail!(
                "channels.telegram secret must either be a complete binding \
                 or hold only the bot token"
            );
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct FeishuSecret {
    #[serde(default)]
    pub app_id: Option<String>,
    #[serde(default)]
    pub app_secret: Option<String>,
    #[serde(default)]
    pub bound_open_id: String,
    #[serde(default)]
    pub bound_chat_id: String,
}

impl FeishuSecret {
    pub(crate) fn credentials(&self) -> Option<(String, String)> {
        let app_id = self
            .app_id
            .as_deref()
            .map(str::trim)
            .filter(|value| !value.is_empty())?;
        let app_secret = self
            .app_secret
            .as_deref()
            .map(str::trim)
            .filter(|value| !value.is_empty())?;
        Some((app_id.to_string(), app_secret.to_string()))
    }

    pub(crate) fn is_bound(&self) -> bool {
        !self.bound_open_id.trim().is_empty() && !self.bound_chat_id.trim().is_empty()
    }

    pub(crate) fn validate(&self) -> Result<()> {
        if self
            .app_id
            .as_deref()
            .is_some_and(|value| value.trim().is_empty())
        {
            bail!("channels.feishu secret field appId must not be empty");
        }
        if self
            .app_secret
            .as_deref()
            .is_some_and(|value| value.trim().is_empty())
        {
            bail!("channels.feishu secret field appSecret must not be empty");
        }
        if self.app_id.is_some() != self.app_secret.is_some() {
            bail!("channels.feishu secret must provide both appId and appSecret");
        }
        if self.is_bound() {
            return Ok(());
        }
        let untouched =
            self.bound_open_id.trim().is_empty() && self.bound_chat_id.trim().is_empty();
        if !untouched {
            bail!("channels.feishu secret must have both boundOpenId and boundChatId, or neither");
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct QqSecret {
    pub app_id: String,
    pub app_secret: String,
    pub bound_user_openid: String,
}

impl QqSecret {
    pub(crate) fn validate(&self) -> Result<()> {
        if self.app_id.trim().is_empty() {
            bail!("channels.qq secret field appId must not be empty");
        }
        if self.app_secret.trim().is_empty() {
            bail!("channels.qq secret field appSecret must not be empty");
        }
        if self.bound_user_openid.trim().is_empty() {
            bail!("channels.qq secret field boundUserOpenid must not be empty");
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct WeixinSecret {
    pub bot_token: String,
    pub base_url: String,
    pub ilink_bot_id: String,
    pub bound_user_id: String,
}

impl WeixinSecret {
    pub(crate) fn validate(&self) -> Result<()> {
        for (field, value) in [
            ("botToken", self.bot_token.as_str()),
            ("baseUrl", self.base_url.as_str()),
            ("ilinkBotId", self.ilink_bot_id.as_str()),
            ("boundUserId", self.bound_user_id.as_str()),
        ] {
            if value.trim().is_empty() {
                bail!("channels.weixin secret field {field} must not be empty");
            }
        }
        Ok(())
    }
}

struct AccountIdentity {
    instance_id: String,
    user_id: String,
    target_id: String,
}

fn parse_bound_identity(channel: ChannelKind, secret_yaml: &str) -> Result<AccountIdentity> {
    match channel {
        ChannelKind::Weixin => {
            let secret: WeixinSecret =
                serde_saphyr::from_str(secret_yaml).context("parse channel secret")?;
            secret.validate()?;
            Ok(AccountIdentity {
                instance_id: secret.ilink_bot_id,
                user_id: secret.bound_user_id.clone(),
                target_id: secret.bound_user_id,
            })
        }
        ChannelKind::Telegram => {
            let secret: TelegramSecret =
                serde_saphyr::from_str(secret_yaml).context("parse channel secret")?;
            secret.validate()?;
            anyhow::ensure!(
                secret.is_bound() && secret.token().is_some(),
                "channels.telegram: enabled=true without a bound account and a saved bot \
                 token (bind it first, or set enabled=false)"
            );
            Ok(AccountIdentity {
                instance_id: secret.bot_id.to_string(),
                user_id: secret.bound_user_id.to_string(),
                target_id: secret.bound_chat_id.to_string(),
            })
        }
        ChannelKind::Feishu => {
            let secret: FeishuSecret =
                serde_saphyr::from_str(secret_yaml).context("parse channel secret")?;
            secret.validate()?;
            anyhow::ensure!(
                secret.is_bound() && secret.credentials().is_some(),
                "channels.feishu: enabled=true without a bound account and saved credentials \
                 (finish the bind wizard first, or set enabled=false)"
            );
            Ok(AccountIdentity {
                instance_id: secret.app_id.unwrap_or_default(),
                user_id: secret.bound_open_id,
                target_id: secret.bound_chat_id,
            })
        }
        ChannelKind::Qq => {
            let secret: QqSecret =
                serde_saphyr::from_str(secret_yaml).context("parse channel secret")?;
            secret.validate()?;
            Ok(AccountIdentity {
                instance_id: secret.app_id,
                user_id: secret.bound_user_openid.clone(),
                target_id: secret.bound_user_openid,
            })
        }
        ChannelKind::Discord | ChannelKind::Wecom => {
            let secret: SocketSecret = serde_saphyr::from_str(secret_yaml)
                .map_err(|_| anyhow::anyhow!("invalid stored channel credentials"))?;
            secret.validate()?;
            Ok(AccountIdentity {
                instance_id: secret.bot_id,
                user_id: secret.user_id,
                target_id: secret.chat_id,
            })
        }
    }
}

#[derive(Clone)]
pub(crate) struct ChannelStore {
    root: PathBuf,
    channel: ChannelKind,
    account_id: Option<String>,
    write_lock: Arc<Mutex<()>>,
}

impl ChannelStore {
    fn new(root: &Path, channel: ChannelKind, write_lock: Arc<Mutex<()>>) -> Self {
        Self {
            root: root.to_path_buf(),
            channel,
            account_id: None,
            write_lock,
        }
    }

    fn account(mut self, account_id: &str) -> Result<Self> {
        anyhow::ensure!(
            Uuid::parse_str(account_id).is_ok(),
            "invalid channel account id"
        );
        self.account_id = Some(account_id.to_string());
        Ok(self)
    }

    pub(crate) fn path(&self) -> PathBuf {
        match &self.account_id {
            Some(id) => self
                .root
                .join(self.channel.as_str())
                .join(format!("{id}.secret")),
            None => self
                .root
                .join("pending")
                .join(format!("{}.secret", self.channel.as_str())),
        }
    }

    async fn load_envelope_locked(&self) -> Result<ChannelEnvelope> {
        let _guard = self.write_lock.lock().await;
        self.load_envelope().await
    }

    /// Decrypt the envelope once and return `(secret, runtime_state)`.
    async fn load_account<S, R>(&self) -> Result<(S, R)>
    where
        S: serde::de::DeserializeOwned,
        R: serde::de::DeserializeOwned + Default,
    {
        let envelope = self.load_envelope_locked().await?;
        let secret_yaml = envelope
            .secret_yaml
            .as_deref()
            .context("channel secret is not set")?;
        let secret = serde_saphyr::from_str(secret_yaml).context("parse channel secret")?;
        let runtime = match envelope.runtime_yaml.as_deref() {
            Some(source) => {
                serde_saphyr::from_str(source).context("parse channel runtime state")?
            }
            None => R::default(),
        };
        Ok((secret, runtime))
    }

    #[cfg(test)]
    pub(crate) async fn load_runtime<T: serde::de::DeserializeOwned + Default>(&self) -> Result<T> {
        let envelope = self.load_envelope_locked().await?;
        let Some(source) = envelope.runtime_yaml else {
            return Ok(T::default());
        };
        serde_saphyr::from_str(&source).context("parse channel runtime state")
    }

    pub(crate) async fn load_secret<T: serde::de::DeserializeOwned>(&self) -> Result<T> {
        let envelope = self.load_envelope_locked().await?;
        let source = envelope.secret_yaml.context("channel secret is not set")?;
        serde_saphyr::from_str(&source).context("parse channel secret")
    }

    async fn load_secret_or_default<T: serde::de::DeserializeOwned + Default>(&self) -> Result<T> {
        let envelope = self.load_envelope_locked().await?;
        let Some(source) = envelope.secret_yaml else {
            return Ok(T::default());
        };
        serde_saphyr::from_str(&source).context("parse channel secret")
    }

    async fn save_runtime(&self, state: &impl Serialize) -> Result<()> {
        let _guard = self.write_lock.lock().await;
        let mut envelope = self.load_envelope().await?;
        anyhow::ensure!(
            envelope.secret_yaml.is_some(),
            "channel account no longer exists"
        );
        envelope.runtime_yaml = Some(serde_saphyr::to_string(state)?);
        self.save_envelope(&envelope).await
    }

    async fn save_display_name(&self, name: Option<String>) -> Result<()> {
        let _guard = self.write_lock.lock().await;
        let mut envelope = self.load_envelope().await?;
        anyhow::ensure!(
            envelope.secret_yaml.is_some(),
            "channel account no longer exists"
        );
        envelope.display_name = name;
        self.save_envelope(&envelope).await
    }

    async fn save_notify(&self, notify: bool) -> Result<()> {
        let _guard = self.write_lock.lock().await;
        let mut envelope = self.load_envelope().await?;
        anyhow::ensure!(
            envelope.secret_yaml.is_some(),
            "channel account no longer exists"
        );
        envelope.notify = notify;
        self.save_envelope(&envelope).await
    }

    async fn save_enabled(&self, enabled: bool) -> Result<()> {
        let _guard = self.write_lock.lock().await;
        let mut envelope = self.load_envelope().await?;
        anyhow::ensure!(
            envelope.secret_yaml.is_some(),
            "channel account no longer exists"
        );
        envelope.enabled = Some(enabled);
        self.save_envelope(&envelope).await
    }

    async fn save_secret(&self, secret: &impl Serialize) -> Result<()> {
        let _guard = self.write_lock.lock().await;
        let mut envelope = self.load_envelope().await?;
        envelope.secret_yaml = Some(serde_saphyr::to_string(secret)?);
        self.save_envelope(&envelope).await
    }

    async fn save_binding(&self, state: &impl Serialize, secret: &impl Serialize) -> Result<()> {
        let _guard = self.write_lock.lock().await;
        let mut envelope = self.load_envelope().await?;
        if envelope.runtime_yaml.is_none() {
            envelope.runtime_yaml = Some(serde_saphyr::to_string(state)?);
        }
        if envelope.enabled.is_none() {
            envelope.enabled = Some(true);
        }
        envelope.secret_yaml = Some(serde_saphyr::to_string(secret)?);
        self.save_envelope(&envelope).await
    }

    pub(crate) async fn load_envelope(&self) -> Result<ChannelEnvelope> {
        let path = self.path();
        if !path.is_file() {
            return Ok(ChannelEnvelope::default());
        }
        let bytes = tokio::fs::read(&path).await?;
        let plaintext = dwo_platform::secret::unprotect(&bytes)
            .with_context(|| format!("decrypt {}", path.display()))?;
        let envelope: ChannelEnvelope = serde_saphyr::from_slice(&plaintext)
            .with_context(|| format!("parse {}", path.display()))?;
        anyhow::ensure!(
            envelope.version == 1,
            "unsupported channel envelope version"
        );
        Ok(envelope)
    }

    async fn save_envelope(&self, envelope: &ChannelEnvelope) -> Result<()> {
        let path = self.path();
        let parent = path.parent().expect("channel file has a parent");
        tokio::fs::create_dir_all(parent).await?;
        dwo_platform::atomic_file::restrict_private_dir(parent)?;
        let plaintext = serde_saphyr::to_string(envelope)?.into_bytes();
        let protected = dwo_platform::secret::protect(&plaintext)?;
        dwo_platform::atomic_file::write_private(&path, protected).await
    }

    pub(crate) async fn remove(&self) -> Result<bool> {
        let _guard = self.write_lock.lock().await;
        let path = self.path();
        let existed = path.is_file();
        if existed {
            let _permit = dwo_platform::file_guard::permit_file(&path);
            tokio::fs::remove_file(path).await?;
        }
        Ok(existed)
    }

    pub(crate) async fn remove_if_secret(&self, secret: &impl Serialize) -> Result<()> {
        let _guard = self.write_lock.lock().await;
        if self.load_envelope().await?.secret_yaml.as_deref()
            == Some(&serde_saphyr::to_string(secret)?)
        {
            let path = self.path();
            let _permit = dwo_platform::file_guard::permit_file(&path);
            tokio::fs::remove_file(path).await?;
        }
        Ok(())
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct ChannelEnvelope {
    #[serde(default = "channel_envelope_version")]
    pub(crate) version: u8,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) secret_yaml: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) runtime_yaml: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) display_name: Option<String>,
    /// 单账号独立启停开关；`None` 表示旧格式文件，回退继承旧渠道开关或默认开启。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) enabled: Option<bool>,
    /// 跨会话主动推送开关。旧文件没有这一项，按「关」读。
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub(crate) notify: bool,
}

fn channel_envelope_version() -> u8 {
    1
}

impl Default for ChannelEnvelope {
    fn default() -> Self {
        Self {
            version: 1,
            secret_yaml: None,
            runtime_yaml: None,
            display_name: None,
            enabled: None,
            notify: false,
        }
    }
}

#[derive(Clone, PartialEq, Eq)]
struct ChannelSettings {
    configs: BTreeMap<ChannelKind, ChannelCommonConfig>,
}

impl ChannelSettings {
    fn parse(channels: &BTreeMap<String, serde_json::Value>) -> Result<Self> {
        let mut configs = BTreeMap::new();
        for (name, value) in channels {
            let Some(kind) = ChannelKind::parse(name) else {
                bail!("unsupported channel configuration: channels.{name}");
            };
            configs.insert(kind, parse_channel_config(kind, value.clone())?);
        }
        Ok(Self { configs })
    }

    fn get(&self, kind: ChannelKind) -> ChannelCommonConfig {
        self.configs.get(&kind).cloned().unwrap_or_default()
    }
}

pub struct ChannelManager {
    root: PathBuf,
    config: RwLock<ChannelSettings>,
    channel_storage_lock: Arc<Mutex<()>>,
    account_writes: Mutex<()>,
}

impl ChannelManager {
    pub async fn new(
        profile_root: &Path,
        channels: &BTreeMap<String, serde_json::Value>,
    ) -> Result<Self> {
        let config = ChannelSettings::parse(channels)?;
        let root = profile_root.join("secrets/channels");
        tokio::fs::create_dir_all(&root).await?;
        Ok(Self {
            root,
            config: RwLock::new(config),
            channel_storage_lock: Arc::new(Mutex::new(())),
            account_writes: Mutex::new(()),
        })
    }

    pub(crate) fn config(&self, channel: ChannelKind) -> ChannelCommonConfig {
        self.config
            .read()
            .expect("channel config lock poisoned")
            .get(channel)
    }

    fn effective_account_enabled(&self, channel: ChannelKind, envelope: &ChannelEnvelope) -> bool {
        envelope
            .enabled
            .unwrap_or_else(|| self.config(channel).legacy_enabled.unwrap_or(true))
    }

    pub async fn account_enabled(&self, channel: ChannelKind, id: &str) -> bool {
        let Ok(store) = self.account_store(channel, id) else {
            return false;
        };
        let Ok(envelope) = store.load_envelope_locked().await else {
            return false;
        };
        envelope.secret_yaml.is_some() && self.effective_account_enabled(channel, &envelope)
    }

    pub(crate) fn validate_config(
        &self,
        channels: &BTreeMap<String, serde_json::Value>,
    ) -> Result<()> {
        ChannelSettings::parse(channels)?;
        Ok(())
    }

    pub(crate) async fn apply_config(
        &self,
        channels: &BTreeMap<String, serde_json::Value>,
    ) -> Result<Vec<ChannelKind>> {
        let next = ChannelSettings::parse(channels)?;
        let mut current = self.config.write().expect("channel config lock poisoned");
        let changed = ChannelKind::ALL
            .into_iter()
            .filter(|&channel| current.get(channel) != next.get(channel))
            .collect::<Vec<_>>();
        *current = next;
        Ok(changed)
    }

    pub(crate) fn store(&self, channel: ChannelKind) -> ChannelStore {
        ChannelStore::new(&self.root, channel, self.channel_storage_lock.clone())
    }

    pub(crate) fn account_store(&self, channel: ChannelKind, id: &str) -> Result<ChannelStore> {
        self.store(channel).account(id)
    }

    pub async fn account_ids(&self, channel: ChannelKind) -> Result<Vec<String>> {
        let path = self.root.join(channel.as_str());
        let mut entries = match tokio::fs::read_dir(&path).await {
            Ok(entries) => entries,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
            Err(error) => return Err(error).with_context(|| format!("read {}", path.display())),
        };
        let mut ids = Vec::new();
        while let Some(entry) = entries.next_entry().await? {
            if !entry.file_type().await?.is_file() {
                continue;
            }
            let name = entry.file_name();
            let Some(id) = name.to_str().and_then(|name| name.strip_suffix(".secret")) else {
                continue;
            };
            if self.account_store(channel, id).is_ok() {
                ids.push(id.to_string());
            }
        }
        ids.sort();
        Ok(ids)
    }

    pub(crate) async fn resolve_account(
        &self,
        channel: ChannelKind,
        account_id: Option<&str>,
    ) -> Result<String> {
        let ids = self.account_ids(channel).await?;
        if let Some(id) = account_id {
            let needle = id.trim().to_ascii_lowercase();
            anyhow::ensure!(!needle.is_empty(), "channel account id must not be empty");
            if let Some(exact) = ids
                .iter()
                .find(|existing| existing.eq_ignore_ascii_case(&needle))
            {
                return Ok(exact.clone());
            }
            let matches: Vec<&String> = ids
                .iter()
                .filter(|existing| existing.to_ascii_lowercase().starts_with(&needle))
                .collect();
            anyhow::ensure!(!matches.is_empty(), "channel account not found");
            anyhow::ensure!(
                matches.len() == 1,
                "ambiguous channel account id prefix '{id}'"
            );
            return Ok(matches[0].clone());
        }
        anyhow::ensure!(
            ids.len() == 1,
            "specify an account: channel has {} bound accounts",
            ids.len()
        );
        Ok(ids[0].clone())
    }

    pub async fn find_account(&self, account_ref: &str) -> Result<(ChannelKind, ChannelAccount)> {
        let needle = account_ref.trim().to_ascii_lowercase();
        anyhow::ensure!(!needle.is_empty(), "channel account id must not be empty");
        let mut prefix_matches = Vec::new();
        for channel in ChannelKind::ALL {
            let summary = self.summary(channel).await?;
            for account in summary.accounts {
                if account.id.eq_ignore_ascii_case(&needle) {
                    return Ok((channel, account));
                }
                if account.id.to_ascii_lowercase().starts_with(&needle) {
                    prefix_matches.push((channel, account));
                }
            }
        }
        match prefix_matches.len() {
            0 => bail!("channel account not found: {account_ref}"),
            1 => Ok(prefix_matches.into_iter().next().unwrap()),
            n => {
                bail!("ambiguous channel account id prefix '{account_ref}' (matched {n} accounts)")
            }
        }
    }

    pub async fn list(&self) -> Result<Vec<ChannelSummary>> {
        let mut summaries = Vec::with_capacity(ChannelKind::ALL.len());
        for channel in ChannelKind::ALL {
            summaries.push(self.summary(channel).await?);
        }
        Ok(summaries)
    }

    pub async fn summary(&self, channel: ChannelKind) -> Result<ChannelSummary> {
        let mut accounts = Vec::new();
        for id in self.account_ids(channel).await? {
            let envelope = self
                .account_store(channel, &id)?
                .load_envelope_locked()
                .await?;
            let secret_yaml = envelope
                .secret_yaml
                .as_deref()
                .context("channel secret is not set")?;
            let identity = parse_bound_identity(channel, secret_yaml)?;
            let selected_session_id = match (channel, envelope.runtime_yaml.as_deref()) {
                (_, None) => None,
                (ChannelKind::Weixin, Some(source)) => {
                    serde_saphyr::from_str::<WeixinChannelState>(source)
                        .context("parse channel runtime state")?
                        .selected_session_id
                }
                (_, Some(source)) => {
                    serde_saphyr::from_str::<ChannelState>(source)
                        .context("parse channel runtime state")?
                        .selected_session_id
                }
            };
            let enabled = self.effective_account_enabled(channel, &envelope);
            accounts.push(ChannelAccount {
                id,
                user_id: identity.user_id,
                display_name: envelope.display_name,
                selected_session_id,
                enabled,
                notify: envelope.notify,
            });
        }
        let credentials_configured = self.has_credentials(channel).await;
        let any_enabled = accounts.iter().any(|account| account.enabled);
        Ok(ChannelSummary {
            name: channel.as_str().to_string(),
            enabled: any_enabled,
            connected: !accounts.is_empty(),
            credentials_configured,
            accounts,
        })
    }

    async fn has_credentials(&self, channel: ChannelKind) -> bool {
        match channel {
            ChannelKind::Discord => self.load_discord_token().await.is_ok(),
            ChannelKind::Telegram => self.load_telegram_token().await.is_ok(),
            ChannelKind::Feishu => self.load_feishu_credentials().await.is_ok(),
            ChannelKind::Weixin | ChannelKind::Qq | ChannelKind::Wecom => true,
        }
    }

    pub async fn bound_target(
        &self,
        channel: ChannelKind,
        account_id: Option<&str>,
    ) -> Result<(String, String)> {
        let account_id = self.resolve_account(channel, account_id).await?;
        let envelope = self
            .account_store(channel, &account_id)?
            .load_envelope_locked()
            .await?;
        let secret_yaml = envelope
            .secret_yaml
            .as_deref()
            .context("channel secret is not set")?;
        let identity = parse_bound_identity(channel, secret_yaml)?;
        Ok((account_id, identity.target_id))
    }

    pub(crate) async fn ensure_new_account(
        &self,
        channel: ChannelKind,
        instance: &str,
        user_id: &str,
    ) -> Result<()> {
        for id in self.account_ids(channel).await? {
            let envelope = self
                .account_store(channel, &id)?
                .load_envelope_locked()
                .await?;
            let secret_yaml = envelope
                .secret_yaml
                .as_deref()
                .context("channel secret is not set")?;
            let existing = parse_bound_identity(channel, secret_yaml)?;
            let same = existing.instance_id == instance
                || (channel == ChannelKind::Weixin && existing.user_id == user_id);
            anyhow::ensure!(!same, "channel account or bot is already bound");
        }
        Ok(())
    }

    pub(crate) async fn save_account(
        &self,
        channel: ChannelKind,
        instance: &str,
        user_id: &str,
        state: &impl Serialize,
        secret: &impl Serialize,
    ) -> Result<String> {
        let _guard = self.account_writes.lock().await;
        self.ensure_new_account(channel, instance, user_id).await?;
        let id = Uuid::new_v4().to_string();
        let store = self.account_store(channel, &id)?;
        anyhow::ensure!(!store.path().exists(), "channel account is already bound");
        store.save_binding(state, secret).await?;
        Ok(id)
    }

    /// Decrypt an account file once and return `(config, runtime_state, secret)`.
    pub(crate) async fn load_account<S, R>(
        &self,
        channel: ChannelKind,
        id: &str,
    ) -> Result<(ChannelCommonConfig, R, S)>
    where
        S: serde::de::DeserializeOwned,
        R: serde::de::DeserializeOwned + Default,
    {
        let config = self.config(channel);
        let (secret, state) = self
            .account_store(channel, id)?
            .load_account::<S, R>()
            .await?;
        Ok((config, state, secret))
    }

    pub async fn save_state(
        &self,
        channel: ChannelKind,
        id: &str,
        state: &impl Serialize,
    ) -> Result<()> {
        self.account_store(channel, id)?.save_runtime(state).await
    }

    pub async fn remove_account(&self, channel: ChannelKind, id: &str) -> Result<bool> {
        let _guard = self.account_writes.lock().await;
        self.account_store(channel, id)?.remove().await
    }

    pub async fn remove(&self, channel: ChannelKind) -> Result<bool> {
        let mut removed = self.store(channel).remove().await?;
        for id in self.account_ids(channel).await? {
            removed |= self.remove_account(channel, &id).await?;
        }
        Ok(removed)
    }

    pub async fn rename_account(&self, channel: ChannelKind, id: &str, name: &str) -> Result<()> {
        let name = name.trim();
        anyhow::ensure!(
            name.chars().count() <= 64,
            "account name must be at most 64 characters"
        );
        anyhow::ensure!(
            !name.chars().any(char::is_control),
            "account name must be a single line without control characters"
        );
        self.account_store(channel, id)?
            .save_display_name((!name.is_empty()).then(|| name.to_string()))
            .await
    }

    pub async fn set_notify(&self, channel: ChannelKind, id: &str, notify: bool) -> Result<()> {
        self.account_store(channel, id)?.save_notify(notify).await
    }

    pub async fn set_enabled(&self, channel: ChannelKind, id: &str, enabled: bool) -> Result<()> {
        self.account_store(channel, id)?.save_enabled(enabled).await
    }

    pub(crate) async fn save_discord_token(&self, token: &str) -> Result<()> {
        let token = token.trim();
        anyhow::ensure!(
            !token.is_empty()
                && token.len() <= 256
                && token
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b)),
            "invalid Discord Bot Token"
        );
        self.store(ChannelKind::Discord).save_secret(&token).await
    }

    pub(crate) async fn load_discord_token(&self) -> Result<String> {
        self.store(ChannelKind::Discord)
            .load_secret()
            .await
            .map_err(|_| {
                anyhow::Error::new(dwo_protocol::TypedRpcError::new(
                    "CREDENTIALS_MISSING",
                    "Discord bot token is not set",
                ))
            })
    }

    pub(crate) async fn clear_draft_if_secret(
        &self,
        channel: ChannelKind,
        secret: &impl Serialize,
    ) -> Result<()> {
        self.store(channel).remove_if_secret(secret).await
    }

    pub async fn load_telegram_token(&self) -> Result<String> {
        let secret: TelegramSecret = self
            .store(ChannelKind::Telegram)
            .load_secret_or_default()
            .await?;
        secret.token().map(str::to_string).ok_or_else(|| {
            anyhow::Error::new(dwo_protocol::TypedRpcError::new(
                "CREDENTIALS_MISSING",
                "telegram bot token is not set",
            ))
        })
    }

    pub async fn save_telegram_token(&self, token: &str) -> Result<()> {
        anyhow::ensure!(!token.trim().is_empty(), "bot token must not be empty");
        let secret = TelegramSecret {
            bot_token: Some(token.trim().to_string()),
            ..Default::default()
        };
        secret.validate()?;
        self.store(ChannelKind::Telegram).save_secret(&secret).await
    }

    pub async fn save_feishu_credentials(&self, app_id: &str, app_secret: &str) -> Result<()> {
        anyhow::ensure!(
            !app_id.trim().is_empty() && !app_secret.trim().is_empty(),
            "app id / secret must not be empty"
        );
        let secret = FeishuSecret {
            app_id: Some(app_id.trim().to_string()),
            app_secret: Some(app_secret.trim().to_string()),
            ..Default::default()
        };
        secret.validate()?;
        self.store(ChannelKind::Feishu).save_secret(&secret).await
    }

    pub(crate) async fn load_feishu_credentials(&self) -> Result<(String, String)> {
        let secret: FeishuSecret = self
            .store(ChannelKind::Feishu)
            .load_secret_or_default()
            .await?;
        secret.credentials().ok_or_else(|| {
            anyhow::Error::new(dwo_protocol::TypedRpcError::new(
                "CREDENTIALS_MISSING",
                "feishu App ID / Secret are not set — 在飞书绑定向导第 2 步填入后再试",
            ))
        })
    }

    pub(crate) async fn save_socket(
        &self,
        kind: ChannelKind,
        secret: &SocketSecret,
    ) -> Result<String> {
        secret.validate()?;
        self.save_account(
            kind,
            &secret.bot_id,
            &secret.user_id,
            &ChannelState::<EmptyChannelState>::default(),
            secret,
        )
        .await
    }

    pub(crate) async fn save_weixin(&self, secret: WeixinSecret) -> Result<String> {
        secret.validate()?;
        self.save_account(
            ChannelKind::Weixin,
            &secret.ilink_bot_id,
            &secret.bound_user_id,
            &WeixinChannelState::default(),
            &secret,
        )
        .await
    }

    pub(crate) async fn save_telegram(&self, secret: TelegramSecret) -> Result<String> {
        secret.validate()?;
        anyhow::ensure!(
            secret.is_bound() && secret.token().is_some(),
            "incomplete Telegram account"
        );
        self.save_account(
            ChannelKind::Telegram,
            &secret.bot_id.to_string(),
            &secret.bound_user_id.to_string(),
            &ChannelState::<EmptyChannelState>::default(),
            &secret,
        )
        .await
    }

    pub(crate) async fn save_feishu(&self, secret: FeishuSecret) -> Result<String> {
        secret.validate()?;
        anyhow::ensure!(
            secret.is_bound() && secret.credentials().is_some(),
            "incomplete Feishu account"
        );
        self.save_account(
            ChannelKind::Feishu,
            secret.app_id.as_deref().unwrap_or_default(),
            &secret.bound_open_id,
            &ChannelState::<EmptyChannelState>::default(),
            &secret,
        )
        .await
    }

    pub(crate) async fn save_qq(&self, secret: QqSecret) -> Result<String> {
        secret.validate()?;
        self.save_account(
            ChannelKind::Qq,
            &secret.app_id,
            &secret.bound_user_openid,
            &ChannelState::<EmptyChannelState>::default(),
            &secret,
        )
        .await
    }

    pub(crate) async fn existing_weixin_tokens(&self) -> Result<Vec<String>> {
        let mut tokens = Vec::new();
        for id in self.account_ids(ChannelKind::Weixin).await? {
            let secret: WeixinSecret = self
                .account_store(ChannelKind::Weixin, &id)?
                .load_secret()
                .await?;
            secret.validate()?;
            tokens.push(secret.bot_token);
        }
        Ok(tokens)
    }
}

#[async_trait::async_trait]
impl dwo_channel_api::ChannelControl for ChannelManager {
    async fn list(&self) -> Result<Vec<ChannelSummary>> {
        ChannelManager::list(self).await
    }

    async fn summary(&self, channel: ChannelKind) -> Result<ChannelSummary> {
        ChannelManager::summary(self, channel).await
    }

    async fn find_account(&self, account_ref: &str) -> Result<(ChannelKind, ChannelAccount)> {
        ChannelManager::find_account(self, account_ref).await
    }

    async fn rename_account(
        &self,
        channel: ChannelKind,
        account_id: &str,
        name: &str,
    ) -> Result<()> {
        ChannelManager::rename_account(self, channel, account_id, name).await
    }

    async fn set_notify(&self, channel: ChannelKind, account_id: &str, notify: bool) -> Result<()> {
        ChannelManager::set_notify(self, channel, account_id, notify).await
    }

    async fn set_enabled(
        &self,
        channel: ChannelKind,
        account_id: &str,
        enabled: bool,
    ) -> Result<()> {
        ChannelManager::set_enabled(self, channel, account_id, enabled).await
    }

    async fn bound_target(
        &self,
        channel: ChannelKind,
        account_id: Option<&str>,
    ) -> Result<(String, String)> {
        ChannelManager::bound_target(self, channel, account_id).await
    }
}

#[cfg(test)]
#[path = "manager_tests.rs"]
mod tests;
