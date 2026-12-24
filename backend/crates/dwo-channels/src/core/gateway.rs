use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use anyhow::{Context, Result};
use async_trait::async_trait;
use futures::future::join_all;
use serde_json::Value;
use tokio::sync::{Mutex, watch};
use tokio_util::sync::CancellationToken;

use super::bridge::{ChannelIngress, ConversationId, ConversationTransport, SessionBridge};
use super::command::{channel_connected_message, render_command_help_for};
use crate::adapters::feishu::FeishuAdapter;
use crate::adapters::qq::QqAdapter;
use crate::adapters::socket::SocketAdapter;
use crate::adapters::telegram::TelegramAdapter;
use crate::adapters::weixin::WeixinAdapter;
use crate::{
    ChannelBindingProgress, ChannelHost, ChannelKind, ChannelManager, ChannelPollParams, OutputMode,
};

#[async_trait]
pub trait ChannelRuntime: Send + Sync {
    async fn stop(self: Box<Self>);
    async fn send_message(&self, text: &str) -> Result<()>;
    async fn send_file(&self, path: &Path) -> Result<()>;
}

#[async_trait]
pub trait ChannelStarter: Send {
    async fn start(
        self: Box<Self>,
        ingress: Arc<dyn ChannelIngress>,
    ) -> Result<Box<dyn ChannelRuntime>>;
}

#[async_trait]
pub trait ChannelAdapter: ChannelBinder + Send + Sync {
    async fn prepare(
        &self,
        host: Arc<dyn ChannelHost>,
        channels: Arc<ChannelManager>,
        account_id: &str,
    ) -> Result<PreparedChannel>;
}

#[async_trait]
pub trait ChannelBinder: Send + Sync {
    async fn begin_bind(
        &self,
        host: Arc<dyn ChannelHost>,
        channels: Arc<ChannelManager>,
    ) -> Result<Value>;
    async fn poll_bind(
        &self,
        host: Arc<dyn ChannelHost>,
        channels: Arc<ChannelManager>,
        params: ChannelPollParams,
    ) -> Result<ChannelBindingProgress>;
    async fn cancel_bind(&self, _binding_id: &str) {}
    async fn clear_pending_binds(&self) {}
}

pub struct PreparedChannel {
    pub conversation: ConversationId,
    pub replay_turns: usize,
    pub output_mode: OutputMode,
    pub selected_session_id: Option<String>,
    pub transport: Arc<dyn ConversationTransport>,
    pub starter: Box<dyn ChannelStarter>,
}

struct ActiveChannel {
    runtime: Box<dyn ChannelRuntime>,
    bridge: Option<Arc<SessionBridge>>,
}

struct ChannelLifecycle {
    updates: watch::Sender<()>,
    cancellation: CancellationToken,
    task: tokio::task::JoinHandle<()>,
}

type AccountKey = (ChannelKind, String);

pub struct ChannelGateway {
    channels: Arc<ChannelManager>,
    adapters: HashMap<ChannelKind, Arc<dyn ChannelAdapter>>,
    active: Mutex<HashMap<AccountKey, Arc<Mutex<Option<ActiveChannel>>>>>,
    operations: Mutex<HashMap<AccountKey, Arc<Mutex<()>>>>,
    bindings: Mutex<HashMap<ChannelKind, Arc<Mutex<()>>>>,
    lifecycles: Mutex<HashMap<AccountKey, ChannelLifecycle>>,
    pending_intros: Mutex<HashSet<AccountKey>>,
    stopping: AtomicBool,
}

impl ChannelGateway {
    pub fn new(channels: Arc<ChannelManager>) -> Self {
        let adapters: HashMap<ChannelKind, Arc<dyn ChannelAdapter>> = HashMap::from([
            (
                ChannelKind::Discord,
                Arc::new(SocketAdapter::new(ChannelKind::Discord)) as Arc<dyn ChannelAdapter>,
            ),
            (
                ChannelKind::Wecom,
                Arc::new(SocketAdapter::new(ChannelKind::Wecom)) as Arc<dyn ChannelAdapter>,
            ),
            (
                ChannelKind::Weixin,
                Arc::new(WeixinAdapter::new()) as Arc<dyn ChannelAdapter>,
            ),
            (
                ChannelKind::Telegram,
                Arc::new(TelegramAdapter::new()) as Arc<dyn ChannelAdapter>,
            ),
            (
                ChannelKind::Feishu,
                Arc::new(FeishuAdapter::new()) as Arc<dyn ChannelAdapter>,
            ),
            (
                ChannelKind::Qq,
                Arc::new(QqAdapter::new()) as Arc<dyn ChannelAdapter>,
            ),
        ]);
        Self {
            channels,
            adapters,
            active: Mutex::new(HashMap::new()),
            operations: Mutex::new(HashMap::new()),
            bindings: Mutex::new(HashMap::new()),
            lifecycles: Mutex::new(HashMap::new()),
            pending_intros: Mutex::new(HashSet::new()),
            stopping: AtomicBool::new(false),
        }
    }

    pub async fn begin_bind(
        &self,
        channel: ChannelKind,
        host: Arc<dyn ChannelHost>,
    ) -> Result<Value> {
        let operation = self.binding_operation(channel).await;
        let _guard = operation.lock().await;
        let adapter =
            self.adapters.get(&channel).cloned().with_context(|| {
                format!("{} channel adapter is not registered", channel.as_str())
            })?;
        adapter.begin_bind(host, self.channels.clone()).await
    }

    pub async fn poll_bind(
        self: &Arc<Self>,
        channel: ChannelKind,
        host: Arc<dyn ChannelHost>,
        params: ChannelPollParams,
    ) -> Result<ChannelBindingProgress> {
        let operation = self.binding_operation(channel).await;
        let _guard = operation.lock().await;
        let existing = self
            .channels
            .account_ids(channel)
            .await?
            .into_iter()
            .collect::<HashSet<_>>();
        let adapter =
            self.adapters.get(&channel).cloned().with_context(|| {
                format!("{} channel adapter is not registered", channel.as_str())
            })?;
        let progress = adapter
            .poll_bind(host.clone(), self.channels.clone(), params)
            .await?;
        if let ChannelBindingProgress::Confirmed { channel: summary } = &progress {
            for account in &summary.accounts {
                if !existing.contains(&account.id) {
                    self.pending_intros
                        .lock()
                        .await
                        .insert((channel, account.id.clone()));
                }
                if account.enabled {
                    self.schedule(channel, &account.id, host.clone(), false)
                        .await;
                }
            }
        }
        Ok(progress)
    }

    pub async fn unbind(&self, channel: ChannelKind, _host: Arc<dyn ChannelHost>) -> Result<bool> {
        let operation = self.binding_operation(channel).await;
        let _guard = operation.lock().await;
        anyhow::ensure!(
            self.channels.account_ids(channel).await?.len() <= 1,
            "multiple accounts: specify account_id to unbind"
        );
        if let Some(adapter) = self.adapters.get(&channel) {
            adapter.clear_pending_binds().await;
        }
        let removed = self.channels.remove(channel).await?;
        self.pause(channel).await;
        Ok(removed)
    }

    pub async fn unbind_account(&self, channel: ChannelKind, account_id: &str) -> Result<bool> {
        let operation = self.binding_operation(channel).await;
        let _guard = operation.lock().await;
        let account = self.channels.account_ids(channel).await?;
        anyhow::ensure!(
            account.iter().any(|id| id == account_id),
            "channel account not found"
        );
        // Remove first so a concurrent configuration update cannot restart this
        // account, and late state writes cannot recreate its encrypted file.
        let removed = self.channels.remove_account(channel, account_id).await?;
        self.pause_account(channel, account_id).await;
        Ok(removed)
    }

    pub async fn set_account_enabled(
        self: &Arc<Self>,
        channel: ChannelKind,
        account_id: &str,
        enabled: bool,
        host: Arc<dyn ChannelHost>,
    ) -> Result<()> {
        let operation = self.binding_operation(channel).await;
        let _guard = operation.lock().await;
        let resolved = self
            .channels
            .resolve_account(channel, Some(account_id))
            .await?;
        self.channels
            .set_enabled(channel, &resolved, enabled)
            .await?;
        self.schedule(channel, &resolved, host, true).await;
        Ok(())
    }

    pub async fn cancel_bind(&self, channel: ChannelKind, binding_id: &str) -> Result<()> {
        let operation = self.binding_operation(channel).await;
        let _guard = operation.lock().await;
        if let Some(adapter) = self.adapters.get(&channel) {
            adapter.cancel_bind(binding_id).await;
        }
        Ok(())
    }

    /// 向导暂存加密的 bot token，不覆盖任何已绑定账号。
    pub async fn save_token(&self, channel: ChannelKind, token: &str) -> Result<()> {
        if channel == ChannelKind::Discord {
            return self.channels.save_discord_token(token).await;
        }
        anyhow::ensure!(
            channel == ChannelKind::Telegram,
            "channel {} does not support token storage",
            channel.as_str()
        );
        self.channels.save_telegram_token(token).await
    }

    /// 绑定向导第 2 步：飞书的 App ID / Secret 存进渠道目录（凭据不进 profile）。
    pub async fn save_feishu_credentials(&self, app_id: &str, app_secret: &str) -> Result<()> {
        self.channels
            .save_feishu_credentials(app_id, app_secret)
            .await
    }

    pub async fn start_all(self: &Arc<Self>, host: Arc<dyn ChannelHost>) {
        for channel in ChannelKind::ALL {
            match self.channels.account_ids(channel).await {
                Ok(accounts) => {
                    for account in accounts {
                        if self.channels.account_enabled(channel, &account).await {
                            self.schedule(channel, &account, host.clone(), false).await;
                        }
                    }
                }
                Err(error) => {
                    tracing::error!(channel = channel.as_str(), %error, "load channel accounts failed")
                }
            }
        }
    }

    pub async fn apply_config(
        self: &Arc<Self>,
        host: Arc<dyn ChannelHost>,
        channels: &BTreeMap<String, serde_json::Value>,
    ) -> Result<()> {
        anyhow::ensure!(
            !self.stopping.load(Ordering::Acquire),
            "channel gateway is stopping"
        );
        for channel in self.channels.apply_config(channels).await? {
            for account in self.channels.account_ids(channel).await? {
                self.schedule(channel, &account, host.clone(), true).await;
            }
        }
        Ok(())
    }

    async fn schedule(
        self: &Arc<Self>,
        channel: ChannelKind,
        account_id: &str,
        host: Arc<dyn ChannelHost>,
        restart: bool,
    ) {
        let mut lifecycles = self.lifecycles.lock().await;
        if self.stopping.load(Ordering::Acquire) {
            return;
        }
        if self
            .channels
            .resolve_account(channel, Some(account_id))
            .await
            .is_err()
        {
            return;
        }
        let key = (channel, account_id.to_string());
        if let Some(lifecycle) = lifecycles.get(&key) {
            if restart {
                lifecycle.updates.send_replace(());
            }
            return;
        }
        let (updates, mut changes) = watch::channel(());
        let cancellation = CancellationToken::new();
        let shutdown = cancellation.clone();
        let gateway = self.clone();
        let account_id = account_id.to_string();
        let task = tokio::spawn(async move {
            loop {
                // Cleanup must finish even when a newer setting arrives.
                gateway.stop_account(channel, &account_id).await;
                changes.borrow_and_update();
                if shutdown.is_cancelled() {
                    break;
                }
                if gateway.channels.account_enabled(channel, &account_id).await {
                    let preparation = CancellationToken::new();
                    let start =
                        gateway.start(channel, &account_id, host.clone(), preparation.clone());
                    tokio::pin!(start);
                    let result = tokio::select! {
                        _ = shutdown.cancelled() => {
                            preparation.cancel();
                            let _ = start.await;
                            break;
                        }
                        _ = changes.changed() => {
                            preparation.cancel();
                            let _ = start.await;
                            continue;
                        }
                        result = &mut start => result,
                    };
                    match result {
                        Ok(()) => {
                            let key = (channel, account_id.clone());
                            if gateway.pending_intros.lock().await.remove(&key) {
                                let language = host.channel_language().await;
                                for message in [
                                    channel_connected_message(channel, language),
                                    render_command_help_for(language),
                                ] {
                                    if let Err(error) = gateway
                                        .send_message(channel, Some(&account_id), &message)
                                        .await
                                    {
                                        tracing::warn!(
                                            event = "channel.intro_send_failed",
                                            channel = channel.as_str(),
                                            error = %format!("{error:#}"),
                                            "send channel binding introduction failed"
                                        );
                                    }
                                }
                            }
                        }
                        Err(error) => {
                            tracing::error!(
                                event = "channel.start_failed",
                                channel = channel.as_str(),
                                error = %format!("{error:#}"),
                                "start channel failed"
                            );
                        }
                    }
                }
                tokio::select! {
                    _ = shutdown.cancelled() => break,
                    result = changes.changed() => if result.is_err() { break; },
                }
            }
            gateway.stop_account(channel, &account_id).await;
        });
        lifecycles.insert(
            key,
            ChannelLifecycle {
                updates,
                cancellation,
                task,
            },
        );
    }

    pub async fn start(
        &self,
        channel: ChannelKind,
        account_id: &str,
        host: Arc<dyn ChannelHost>,
        cancellation: CancellationToken,
    ) -> Result<()> {
        let operation = self.operation(channel, account_id).await;
        let _operation = operation.lock().await;
        if cancellation.is_cancelled() || self.stopping.load(Ordering::Acquire) {
            return Ok(());
        }
        self.channels
            .resolve_account(channel, Some(account_id))
            .await?;
        let key = (channel, account_id.to_string());
        if self.active.lock().await.contains_key(&key) {
            return Ok(());
        }
        let adapter =
            self.adapters.get(&channel).cloned().with_context(|| {
                format!("{} channel adapter is not registered", channel.as_str())
            })?;
        let prepared = tokio::select! {
            _ = cancellation.cancelled() => return Ok(()),
            prepared = adapter.prepare(host.clone(), self.channels.clone(), account_id) => prepared?,
        };
        let bridge = Arc::new(SessionBridge::new(
            host,
            prepared.conversation,
            prepared.replay_turns,
            prepared.output_mode,
            prepared.selected_session_id,
            prepared.transport,
        ));
        let ingress: Arc<dyn ChannelIngress> = bridge.clone();
        let runtime = prepared.starter.start(ingress).await?;
        if cancellation.is_cancelled() || self.stopping.load(Ordering::Acquire) {
            runtime.stop().await;
            bridge.stop().await;
            return Ok(());
        }
        self.active.lock().await.insert(
            key,
            Arc::new(Mutex::new(Some(ActiveChannel {
                runtime,
                bridge: Some(bridge.clone()),
            }))),
        );
        if let Err(error) = bridge.resume_observer().await {
            tracing::warn!(
                event = "channel.observer_restore_failed",
                channel = channel.as_str(),
                error = %format!("{error:#}"),
                "restore channel session observer failed"
            );
        }
        tracing::info!(
            event = "channel.started",
            channel = channel.as_str(),
            "channel started"
        );
        Ok(())
    }

    pub async fn stop(&self, channel: ChannelKind) {
        let ids = self
            .active
            .lock()
            .await
            .keys()
            .filter(|(kind, _)| *kind == channel)
            .map(|(_, id)| id.clone())
            .collect::<Vec<_>>();
        for id in ids {
            self.stop_account(channel, &id).await;
        }
    }

    async fn stop_account(&self, channel: ChannelKind, account_id: &str) {
        let operation = self.operation(channel, account_id).await;
        let _operation = operation.lock().await;
        let slot = self
            .active
            .lock()
            .await
            .remove(&(channel, account_id.to_string()));
        if let Some(slot) = slot
            && let Some(active) = slot.lock().await.take()
        {
            active.runtime.stop().await;
            if let Some(bridge) = active.bridge {
                bridge.stop().await;
            }
            tracing::info!(
                event = "channel.stopped",
                channel = channel.as_str(),
                "channel stopped"
            );
        }
    }

    pub async fn stop_all(&self) {
        self.stopping.store(true, Ordering::Release);
        let lifecycles = std::mem::take(&mut *self.lifecycles.lock().await);
        for lifecycle in lifecycles.values() {
            lifecycle.cancellation.cancel();
        }
        join_all(lifecycles.into_values().map(|lifecycle| lifecycle.task)).await;
        join_all(
            ChannelKind::ALL
                .into_iter()
                .map(|channel| self.stop(channel)),
        )
        .await;
    }

    async fn pause(&self, channel: ChannelKind) {
        let accounts = self
            .lifecycles
            .lock()
            .await
            .keys()
            .filter(|(kind, _)| *kind == channel)
            .map(|(_, id)| id.clone())
            .collect::<Vec<_>>();
        for id in accounts {
            self.pause_account(channel, &id).await;
        }
        self.stop(channel).await;
    }

    async fn pause_account(&self, channel: ChannelKind, account_id: &str) {
        let lifecycle = self
            .lifecycles
            .lock()
            .await
            .remove(&(channel, account_id.to_string()));
        if let Some(lifecycle) = lifecycle {
            lifecycle.cancellation.cancel();
            let _ = lifecycle.task.await;
        }
        self.stop_account(channel, account_id).await;
        self.prune_idle_operations().await;
    }

    pub async fn send_message(
        &self,
        channel: ChannelKind,
        account_id: Option<&str>,
        text: &str,
    ) -> Result<()> {
        let slot = self.active_account(channel, account_id).await?;
        let running = slot.lock().await;
        running
            .as_ref()
            .context("channel stopped before message delivery")?
            .runtime
            .send_message(text)
            .await
    }

    pub async fn send_file(
        &self,
        channel: ChannelKind,
        account_id: Option<&str>,
        path: &Path,
    ) -> Result<()> {
        let slot = self.active_account(channel, account_id).await?;
        let running = slot.lock().await;
        running
            .as_ref()
            .context("channel stopped before file delivery")?
            .runtime
            .send_file(path)
            .await
    }

    async fn operation(&self, channel: ChannelKind, account_id: &str) -> Arc<Mutex<()>> {
        let mut operations = self.operations.lock().await;
        if operations.len() >= 64 {
            operations.retain(|_, lock| Arc::strong_count(lock) > 1);
        }
        operations
            .entry((channel, account_id.to_string()))
            .or_insert_with(|| Arc::new(Mutex::new(())))
            .clone()
    }

    async fn prune_idle_operations(&self) {
        self.operations
            .lock()
            .await
            .retain(|_, lock| Arc::strong_count(lock) > 1);
    }

    async fn binding_operation(&self, channel: ChannelKind) -> Arc<Mutex<()>> {
        self.bindings
            .lock()
            .await
            .entry(channel)
            .or_insert_with(|| Arc::new(Mutex::new(())))
            .clone()
    }

    async fn active_account(
        &self,
        channel: ChannelKind,
        account_id: Option<&str>,
    ) -> Result<Arc<Mutex<Option<ActiveChannel>>>> {
        let account_id = self.channels.resolve_account(channel, account_id).await?;
        let active = self.active.lock().await;
        active
            .get(&(channel, account_id))
            .cloned()
            .context("channel account is not running")
    }
}

#[async_trait]
impl dwo_channel_api::ChannelGatewayApi for ChannelGateway {
    fn validate_config(&self, channels: &BTreeMap<String, serde_json::Value>) -> Result<()> {
        self.channels.validate_config(channels)
    }
    async fn begin_bind(&self, channel: ChannelKind, host: Arc<dyn ChannelHost>) -> Result<Value> {
        ChannelGateway::begin_bind(self, channel, host).await
    }

    async fn poll_bind(
        self: Arc<Self>,
        channel: ChannelKind,
        host: Arc<dyn ChannelHost>,
        params: ChannelPollParams,
    ) -> Result<ChannelBindingProgress> {
        ChannelGateway::poll_bind(&self, channel, host, params).await
    }

    async fn cancel_bind(&self, channel: ChannelKind, binding_id: &str) -> Result<()> {
        ChannelGateway::cancel_bind(self, channel, binding_id).await
    }

    async fn unbind(&self, channel: ChannelKind, host: Arc<dyn ChannelHost>) -> Result<bool> {
        ChannelGateway::unbind(self, channel, host).await
    }

    async fn unbind_account(&self, channel: ChannelKind, account_id: &str) -> Result<bool> {
        ChannelGateway::unbind_account(self, channel, account_id).await
    }

    async fn set_account_enabled(
        self: Arc<Self>,
        channel: ChannelKind,
        account_id: &str,
        enabled: bool,
        host: Arc<dyn ChannelHost>,
    ) -> Result<()> {
        ChannelGateway::set_account_enabled(&self, channel, account_id, enabled, host).await
    }

    async fn save_token(&self, channel: ChannelKind, token: &str) -> Result<()> {
        ChannelGateway::save_token(self, channel, token).await
    }

    async fn save_feishu_credentials(&self, app_id: &str, app_secret: &str) -> Result<()> {
        ChannelGateway::save_feishu_credentials(self, app_id, app_secret).await
    }

    async fn start_all(self: Arc<Self>, host: Arc<dyn ChannelHost>) {
        ChannelGateway::start_all(&self, host).await
    }

    async fn apply_config(
        self: Arc<Self>,
        host: Arc<dyn ChannelHost>,
        channels: &BTreeMap<String, serde_json::Value>,
    ) -> Result<()> {
        ChannelGateway::apply_config(&self, host, channels).await
    }

    async fn stop_all(&self) {
        ChannelGateway::stop_all(self).await
    }

    async fn send_message(
        &self,
        channel: ChannelKind,
        account_id: Option<&str>,
        text: &str,
    ) -> Result<()> {
        ChannelGateway::send_message(self, channel, account_id, text).await
    }

    async fn send_file(
        &self,
        channel: ChannelKind,
        account_id: Option<&str>,
        path: &Path,
    ) -> Result<()> {
        ChannelGateway::send_file(self, channel, account_id, path).await
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn message_adapters_are_registered_behind_one_gateway_interface() {
        let root = tempfile::tempdir().unwrap();
        let manager = ChannelManager::new(root.path(), &std::collections::BTreeMap::new())
            .await
            .unwrap();
        let gateway = ChannelGateway::new(Arc::new(manager));
        assert_eq!(gateway.adapters.len(), ChannelKind::ALL.len());
        for channel in ChannelKind::ALL {
            assert!(gateway.adapters.contains_key(&channel));
        }
    }
    use dwo_agent_service::*;
    use dwo_channel_api::{ChannelSessionItem, SessionCreateRequest};
    use std::sync::atomic::AtomicUsize;
    use tokio::sync::Semaphore;
    struct TestHost(std::path::PathBuf);
    #[async_trait]
    impl ChannelHost for TestHost {
        async fn rename_channel_account(&self, _: ChannelKind, _: &str, _: &str) -> Result<()> {
            unreachable!()
        }

        async fn answer_questionnaire(
            &self,
            _: &SessionId,
            _: EndpointId,
            _: QuestionnaireReply,
        ) -> Result<QuestionnaireReceipt> {
            unreachable!()
        }

        fn profile_root_path(&self) -> &Path {
            &self.0
        }

        async fn list_sessions(
            &self,
            _all: bool,
            _caller: Option<&SessionId>,
        ) -> Result<Vec<SessionListItem>> {
            unreachable!()
        }
        async fn list_channel_sessions(
            &self,
            _project: Option<&str>,
        ) -> Result<Vec<ChannelSessionItem>> {
            unreachable!()
        }
        /// 可用技能快照（`name, description`），按扫描顺序。
        async fn list_skills(&self, _session: Option<&SessionId>) -> Result<Vec<(String, String)>> {
            unreachable!()
        }
        async fn session_options(&self, _id: &SessionId) -> Result<dwo_protocol::SessionOptions> {
            unreachable!()
        }
        async fn create_session(&self, _request: SessionCreateRequest) -> Result<SessionHeader> {
            unreachable!()
        }
        async fn watch_session(&self, _id: &SessionId) -> Result<SessionWatch> {
            unreachable!()
        }
        async fn cancel_session(
            &self,
            _id: &SessionId,
            _expected_turn_id: Option<TurnId>,
        ) -> Result<()> {
            unreachable!()
        }
        async fn compact_session(
            &self,
            _id: &SessionId,
            _endpoint: EndpointId,
        ) -> Result<CompactionAccepted> {
            unreachable!()
        }
        async fn prompt_internal(
            &self,
            _id: &SessionId,
            _content: MessageContent,
        ) -> Result<TurnId> {
            unreachable!()
        }
        async fn set_session_config(
            &self,
            _id: &SessionId,
            _update: SessionConfigUpdate,
        ) -> Result<()> {
            unreachable!()
        }
        async fn resolve_session_permission(
            &self,
            _id: &SessionId,
            _endpoint: EndpointId,
            _request_id: String,
            _decision: ConfirmationDecision,
        ) -> Result<()> {
            unreachable!()
        }
        async fn prompt_session(
            &self,
            _id: &SessionId,
            _endpoint: EndpointId,
            _content: MessageContent,
        ) -> Result<PromptAccepted> {
            unreachable!()
        }
    }
    struct Probe {
        starts: AtomicUsize,
        stops: AtomicUsize,
        messages: AtomicUsize,
        texts: Mutex<Vec<String>>,
        preparing: AtomicUsize,
        prepare_gate: Semaphore,
        stop_gate: Semaphore,
    }
    impl Probe {
        fn new(stops: usize) -> Arc<Self> {
            Arc::new(Self {
                starts: AtomicUsize::new(0),
                stops: AtomicUsize::new(0),
                messages: AtomicUsize::new(0),
                texts: Mutex::new(Vec::new()),
                preparing: AtomicUsize::new(0),
                prepare_gate: Semaphore::new(64),
                stop_gate: Semaphore::new(stops),
            })
        }
    }
    struct Preparing(Arc<Probe>);
    impl Drop for Preparing {
        fn drop(&mut self) {
            self.0.preparing.fetch_sub(1, Ordering::SeqCst);
        }
    }
    struct ProbeAdapter(ChannelKind, Arc<Probe>);
    #[async_trait]
    impl ChannelBinder for ProbeAdapter {
        async fn begin_bind(
            &self,
            _: Arc<dyn ChannelHost>,
            _: Arc<ChannelManager>,
        ) -> Result<Value> {
            unreachable!()
        }
        async fn poll_bind(
            &self,
            _: Arc<dyn ChannelHost>,
            _: Arc<ChannelManager>,
            _: ChannelPollParams,
        ) -> Result<ChannelBindingProgress> {
            unreachable!()
        }
    }
    #[async_trait]
    impl ChannelAdapter for ProbeAdapter {
        async fn prepare(
            &self,
            _: Arc<dyn ChannelHost>,
            _: Arc<ChannelManager>,
            _: &str,
        ) -> Result<PreparedChannel> {
            self.1.preparing.fetch_add(1, Ordering::SeqCst);
            let _preparing = Preparing(self.1.clone());
            self.1.prepare_gate.acquire().await?.forget();
            Ok(PreparedChannel {
                conversation: ConversationId::new(self.0.as_str(), "test"),
                replay_turns: 3,
                output_mode: OutputMode::Last,
                selected_session_id: None,
                transport: Arc::new(TestTransport),
                starter: Box::new(ProbeStarter(self.1.clone())),
            })
        }
    }
    struct TestTransport;
    #[async_trait]
    impl ConversationTransport for TestTransport {
        async fn send_text(&self, _: &str) -> Result<()> {
            Ok(())
        }
        async fn save_selected_session(&self, _: Option<&str>) -> Result<()> {
            Ok(())
        }
    }
    struct ProbeStarter(Arc<Probe>);
    #[async_trait]
    impl ChannelStarter for ProbeStarter {
        async fn start(
            self: Box<Self>,
            _: Arc<dyn ChannelIngress>,
        ) -> Result<Box<dyn ChannelRuntime>> {
            self.0.starts.fetch_add(1, Ordering::SeqCst);
            Ok(Box::new(ProbeRuntime(self.0)))
        }
    }
    struct ProbeRuntime(Arc<Probe>);
    #[async_trait]
    impl ChannelRuntime for ProbeRuntime {
        async fn stop(self: Box<Self>) {
            self.0.stops.fetch_add(1, Ordering::SeqCst);
            self.0.stop_gate.acquire().await.unwrap().forget();
        }
        async fn send_message(&self, text: &str) -> Result<()> {
            self.0.messages.fetch_add(1, Ordering::SeqCst);
            self.0.texts.lock().await.push(text.to_string());
            Ok(())
        }
        async fn send_file(&self, _: &Path) -> Result<()> {
            Ok(())
        }
    }
    async fn eventually(check: impl Fn() -> bool) {
        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            while !check() {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
    }

    struct AccountProbes(HashMap<String, Arc<Probe>>);
    #[async_trait]
    impl ChannelBinder for AccountProbes {
        async fn begin_bind(
            &self,
            _: Arc<dyn ChannelHost>,
            _: Arc<ChannelManager>,
        ) -> Result<Value> {
            Ok(serde_json::json!({"binding_id": "test-binding"}))
        }
        async fn poll_bind(
            &self,
            _: Arc<dyn ChannelHost>,
            channels: Arc<ChannelManager>,
            _: ChannelPollParams,
        ) -> Result<ChannelBindingProgress> {
            Ok(ChannelBindingProgress::Confirmed {
                channel: channels.summary(ChannelKind::Qq).await?,
            })
        }
    }

    struct BindingProbe(Arc<Probe>);
    #[async_trait]
    impl ChannelBinder for BindingProbe {
        async fn begin_bind(
            &self,
            _: Arc<dyn ChannelHost>,
            _: Arc<ChannelManager>,
        ) -> Result<Value> {
            Ok(serde_json::json!({"binding_id": "test-binding"}))
        }
        async fn poll_bind(
            &self,
            _: Arc<dyn ChannelHost>,
            channels: Arc<ChannelManager>,
            _: ChannelPollParams,
        ) -> Result<ChannelBindingProgress> {
            channels
                .save_qq(crate::core::manager::QqSecret {
                    app_id: "new-app".into(),
                    app_secret: "fake".into(),
                    bound_user_openid: "new-user".into(),
                })
                .await?;
            Ok(ChannelBindingProgress::Confirmed {
                channel: channels.summary(ChannelKind::Qq).await?,
            })
        }
    }
    #[async_trait]
    impl ChannelAdapter for BindingProbe {
        async fn prepare(
            &self,
            host: Arc<dyn ChannelHost>,
            channels: Arc<ChannelManager>,
            account_id: &str,
        ) -> Result<PreparedChannel> {
            let _ = account_id;
            ProbeAdapter(ChannelKind::Qq, self.0.clone())
                .prepare(host, channels, "test")
                .await
        }
    }
    #[async_trait]
    impl ChannelAdapter for AccountProbes {
        async fn prepare(
            &self,
            host: Arc<dyn ChannelHost>,
            channels: Arc<ChannelManager>,
            account_id: &str,
        ) -> Result<PreparedChannel> {
            ProbeAdapter(ChannelKind::Qq, self.0.get(account_id).unwrap().clone())
                .prepare(host, channels, account_id)
                .await
        }
    }

    fn write_qq_account(root: &Path, id: &str, app: &str) {
        let envelope = serde_json::json!({
            "version": 1,
            "secretYaml": format!("appId: {app}\nappSecret: fake\nboundUserOpenid: user-{app}\n"),
        });
        let plaintext = serde_saphyr::to_string(&envelope).unwrap();
        let bytes = dwo_platform::secret::protect(plaintext.as_bytes()).unwrap();
        let directory = root.join("secrets/channels/qq");
        std::fs::create_dir_all(&directory).unwrap();
        std::fs::write(directory.join(format!("{id}.secret")), bytes).unwrap();
    }

    #[tokio::test]
    async fn new_binding_sends_success_and_standalone_help_exactly_once() {
        let root = tempfile::tempdir().unwrap();
        let config = serde_saphyr::from_str("qq: {enabled: true, replayTurns: 3}").unwrap();
        let manager = Arc::new(ChannelManager::new(root.path(), &config).await.unwrap());
        let probe = Probe::new(64);
        let mut gateway = ChannelGateway::new(manager.clone());
        gateway
            .adapters
            .insert(ChannelKind::Qq, Arc::new(BindingProbe(probe.clone())));
        let gateway = Arc::new(gateway);
        let host: Arc<dyn ChannelHost> = Arc::new(TestHost(root.path().into()));
        let progress = gateway
            .poll_bind(
                ChannelKind::Qq,
                host.clone(),
                ChannelPollParams {
                    binding_id: "test-binding".into(),
                    verify_code: None,
                },
            )
            .await
            .unwrap();
        let ChannelBindingProgress::Confirmed { channel } = progress else {
            panic!("binding should be confirmed");
        };
        let account_id = channel.accounts[0].id.clone();
        eventually(|| probe.messages.load(Ordering::SeqCst) == 2).await;
        let texts = probe.texts.lock().await.clone();
        assert_eq!(texts[0], "✅ QQ已成功接入 DwoAgent");
        assert!(texts[1].starts_with("DwoAgent 命令帮助\n\n"));
        assert!(!texts[1].contains("已成功接入"));

        gateway
            .schedule(ChannelKind::Qq, &account_id, host.clone(), true)
            .await;
        eventually(|| probe.starts.load(Ordering::SeqCst) == 2).await;
        assert_eq!(probe.messages.load(Ordering::SeqCst), 2);
        gateway.stop_all().await;
    }

    #[tokio::test]
    async fn adding_and_unbinding_a_stalled_account_does_not_interrupt_another_account() {
        let root = tempfile::tempdir().unwrap();
        let first = uuid::Uuid::new_v4().to_string();
        let second = uuid::Uuid::new_v4().to_string();
        write_qq_account(root.path(), &first, "first");
        let config = serde_saphyr::from_str("qq: {enabled: true, replayTurns: 3}").unwrap();
        let manager = Arc::new(ChannelManager::new(root.path(), &config).await.unwrap());
        let ready = Probe::new(64);
        let stalled = Probe::new(64);
        stalled
            .prepare_gate
            .acquire_many(64)
            .await
            .unwrap()
            .forget();
        let mut gateway = ChannelGateway::new(manager.clone());
        gateway.adapters.insert(
            ChannelKind::Qq,
            Arc::new(AccountProbes(HashMap::from([
                (first.clone(), ready.clone()),
                (second.clone(), stalled.clone()),
            ]))),
        );
        let gateway = Arc::new(gateway);
        let host: Arc<dyn ChannelHost> = Arc::new(TestHost(root.path().into()));
        gateway.start_all(host.clone()).await;
        eventually(|| ready.starts.load(Ordering::SeqCst) == 1).await;
        gateway
            .begin_bind(ChannelKind::Qq, host.clone())
            .await
            .unwrap();
        assert_eq!(ready.stops.load(Ordering::SeqCst), 0);
        write_qq_account(root.path(), &second, "second");
        let poll = ChannelPollParams {
            binding_id: "test-binding".into(),
            verify_code: None,
        };
        gateway
            .poll_bind(ChannelKind::Qq, host.clone(), poll)
            .await
            .unwrap();
        eventually(|| stalled.preparing.load(Ordering::SeqCst) == 1).await;
        assert_eq!(ready.starts.load(Ordering::SeqCst), 1);
        assert_eq!(ready.stops.load(Ordering::SeqCst), 0);
        gateway
            .send_message(ChannelKind::Qq, Some(&first), "still running")
            .await
            .unwrap();
        assert_eq!(ready.messages.load(Ordering::SeqCst), 1);
        assert!(
            gateway
                .send_message(ChannelKind::Qq, None, "ambiguous")
                .await
                .is_err()
        );
        assert!(gateway.unbind(ChannelKind::Qq, host.clone()).await.is_err());
        tokio::time::timeout(
            std::time::Duration::from_secs(1),
            gateway.unbind_account(ChannelKind::Qq, &second),
        )
        .await
        .unwrap()
        .unwrap();
        assert_eq!(stalled.preparing.load(Ordering::SeqCst), 0);
        assert_eq!(stalled.starts.load(Ordering::SeqCst), 0);
        // Even a configuration update holding a stale ID must not recreate a lifecycle.
        gateway
            .schedule(ChannelKind::Qq, &second, host.clone(), true)
            .await;
        assert!(
            !gateway
                .lifecycles
                .lock()
                .await
                .contains_key(&(ChannelKind::Qq, second.clone()))
        );
        assert_eq!(
            manager.account_ids(ChannelKind::Qq).await.unwrap(),
            std::slice::from_ref(&first)
        );
        assert_eq!(ready.stops.load(Ordering::SeqCst), 0);
        gateway
            .send_message(ChannelKind::Qq, None, "only remaining account")
            .await
            .unwrap();
        assert_eq!(ready.messages.load(Ordering::SeqCst), 2);
        gateway.stop_all().await;
        assert_eq!(ready.stops.load(Ordering::SeqCst), 1);
        assert!(gateway.active.lock().await.is_empty());
    }

    #[tokio::test]
    async fn toggles_are_local_coalesce_and_cancel_stalled_preparation() {
        let root = tempfile::tempdir().unwrap();
        let mut weixin_id = String::new();
        for (name, secret) in [
            (
                "weixin",
                "botToken: fake\nbaseUrl: https://example.invalid\nilinkBotId: fake\nboundUserId: fake\n",
            ),
            (
                "qq",
                "appId: fake\nappSecret: fake\nboundUserOpenid: fake\n",
            ),
        ] {
            let envelope = serde_json::json!({
                "version": 1,
                "secretYaml": secret,
            });
            let plaintext = serde_saphyr::to_string(&envelope).unwrap();
            let bytes = dwo_platform::secret::protect(plaintext.as_bytes()).unwrap();
            let channels = root.path().join("secrets/channels").join(name);
            std::fs::create_dir_all(&channels).unwrap();
            let id = uuid::Uuid::new_v4().to_string();
            if name == "weixin" {
                weixin_id = id.clone();
            }
            std::fs::write(channels.join(format!("{id}.secret")), bytes).unwrap();
        }
        let config: BTreeMap<String, serde_json::Value> =
            serde_saphyr::from_str("weixin: {replayTurns: 3}\nqq: {replayTurns: 3}\n").unwrap();
        let manager = Arc::new(ChannelManager::new(root.path(), &config).await.unwrap());
        let weixin = Probe::new(0);
        let qq = Probe::new(64);
        let mut gateway = ChannelGateway::new(manager.clone());
        gateway.adapters = HashMap::from([
            (
                ChannelKind::Weixin,
                Arc::new(ProbeAdapter(ChannelKind::Weixin, weixin.clone()))
                    as Arc<dyn ChannelAdapter>,
            ),
            (
                ChannelKind::Qq,
                Arc::new(ProbeAdapter(ChannelKind::Qq, qq.clone())) as Arc<dyn ChannelAdapter>,
            ),
        ]);
        let gateway = Arc::new(gateway);
        let host: Arc<dyn ChannelHost> = Arc::new(TestHost(root.path().to_path_buf()));
        gateway.start_all(host.clone()).await;
        eventually(|| {
            weixin.starts.load(Ordering::SeqCst) == 1 && qq.starts.load(Ordering::SeqCst) == 1
        })
        .await;
        for enabled in [false, true, false, true] {
            tokio::time::timeout(
                std::time::Duration::from_millis(500),
                gateway.set_account_enabled(ChannelKind::Weixin, &weixin_id, enabled, host.clone()),
            )
            .await
            .unwrap()
            .unwrap();
            if !enabled {
                eventually(|| weixin.stops.load(Ordering::SeqCst) == 1).await;
            }
        }
        assert_eq!(
            weixin.starts.load(Ordering::SeqCst),
            1,
            "cleanup is still blocked"
        );
        assert_eq!(qq.starts.load(Ordering::SeqCst), 1);
        assert_eq!(qq.stops.load(Ordering::SeqCst), 0);
        weixin.stop_gate.add_permits(64);
        eventually(|| weixin.starts.load(Ordering::SeqCst) == 2).await;
        gateway
            .set_account_enabled(ChannelKind::Weixin, &weixin_id, false, host.clone())
            .await
            .unwrap();
        eventually(|| weixin.stops.load(Ordering::SeqCst) == 2).await;
        weixin
            .prepare_gate
            .acquire_many(weixin.prepare_gate.available_permits() as u32)
            .await
            .unwrap()
            .forget();
        for _ in 0..2 {
            gateway
                .set_account_enabled(ChannelKind::Weixin, &weixin_id, true, host.clone())
                .await
                .unwrap();
            eventually(|| weixin.preparing.load(Ordering::SeqCst) == 1).await;
            gateway
                .set_account_enabled(ChannelKind::Weixin, &weixin_id, false, host.clone())
                .await
                .unwrap();
            eventually(|| weixin.preparing.load(Ordering::SeqCst) == 0).await;
        }
        gateway
            .set_account_enabled(ChannelKind::Weixin, &weixin_id, true, host.clone())
            .await
            .unwrap();
        eventually(|| weixin.preparing.load(Ordering::SeqCst) == 1).await;
        tokio::time::timeout(
            std::time::Duration::from_millis(500),
            gateway.unbind(ChannelKind::Weixin, host.clone()),
        )
        .await
        .unwrap()
        .unwrap();
        assert_eq!(weixin.preparing.load(Ordering::SeqCst), 0);
        assert_eq!(
            weixin.starts.load(Ordering::SeqCst),
            2,
            "cancelled starts must never become active"
        );
        assert_eq!(qq.starts.load(Ordering::SeqCst), 1);
        assert_eq!(qq.stops.load(Ordering::SeqCst), 0);
        gateway.stop_all().await;
        assert!(gateway.lifecycles.lock().await.is_empty());
        assert!(gateway.active.lock().await.is_empty());
        assert_eq!(qq.stops.load(Ordering::SeqCst), 1);
    }
}
