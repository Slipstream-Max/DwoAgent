use std::collections::BTreeMap;
use std::path::Path;
use std::sync::Arc;

use anyhow::Result;
use async_trait::async_trait;
use serde_json::Value;

use dwo_agent_service::{
    CompactionAccepted, ConfirmationDecision, EndpointId, MessageContent, PromptAccepted,
    SessionConfigUpdate, SessionHeader, SessionId, SessionListItem, SessionWatch, TurnId,
};

use crate::types::{
    ChannelAccount, ChannelBindingProgress, ChannelKind, ChannelLanguage, ChannelPollParams,
    ChannelSessionItem, ChannelSummary, SessionCreateRequest,
};

/// Session-facing surface provided by the host to channel adapters.
#[async_trait]
pub trait ChannelHost: Send + Sync {
    fn profile_root_path(&self) -> &Path;

    /// User-selected UI language, shared with channel help and notifications.
    async fn channel_language(&self) -> ChannelLanguage {
        ChannelLanguage::Zh
    }

    /// Publish a fresh account summary after a chat command changes its session.
    async fn channel_state_changed(&self, _channel: ChannelKind) {}

    /// Rename only the authenticated channel account, without changing its session.
    async fn rename_channel_account(
        &self,
        channel: ChannelKind,
        account_id: &str,
        name: &str,
    ) -> Result<()>;

    /// Record the originating bound channel account on a session so later
    /// `dwo channel send` calls and derived scheduled sessions route back automatically.
    async fn record_session_origin(&self, _id: &SessionId, _account_id: &str) -> Result<()> {
        Ok(())
    }

    async fn list_sessions(
        &self,
        all: bool,
        caller: Option<&SessionId>,
    ) -> Result<Vec<SessionListItem>>;
    async fn list_channel_sessions(&self, project: Option<&str>)
    -> Result<Vec<ChannelSessionItem>>;
    /// 可用技能快照（`name, description`），按扫描顺序。
    async fn list_skills(&self, session: Option<&SessionId>) -> Result<Vec<(String, String)>>;
    async fn session_options(&self, id: &SessionId) -> Result<dwo_protocol::SessionOptions>;
    async fn create_session(&self, request: SessionCreateRequest) -> Result<SessionHeader>;
    async fn watch_session(&self, id: &SessionId) -> Result<SessionWatch>;
    async fn cancel_session(&self, id: &SessionId, expected_turn_id: Option<TurnId>) -> Result<()>;
    async fn compact_session(
        &self,
        id: &SessionId,
        endpoint: EndpointId,
    ) -> Result<CompactionAccepted>;
    async fn prompt_internal(&self, id: &SessionId, content: MessageContent) -> Result<TurnId>;
    async fn set_session_config(&self, id: &SessionId, update: SessionConfigUpdate) -> Result<()>;
    async fn resolve_session_permission(
        &self,
        id: &SessionId,
        endpoint: EndpointId,
        request_id: String,
        decision: ConfirmationDecision,
    ) -> Result<()>;
    async fn prompt_session(
        &self,
        id: &SessionId,
        endpoint: EndpointId,
        content: MessageContent,
    ) -> Result<PromptAccepted>;
    /// Resolve the selected session's current questionnaire atomically. No
    /// questionnaire identifier is required from an IM user.
    async fn answer_questionnaire(
        &self,
        id: &SessionId,
        endpoint: EndpointId,
        reply: dwo_agent_service::QuestionnaireReply,
    ) -> Result<dwo_agent_service::QuestionnaireReceipt>;
}

/// Channel account management used by the host RPC surface.
#[async_trait]
pub trait ChannelControl: Send + Sync {
    async fn list(&self) -> Result<Vec<ChannelSummary>>;
    async fn summary(&self, channel: ChannelKind) -> Result<ChannelSummary>;
    /// Cross-channel lookup by exact account UUID or unique short prefix.
    async fn find_account(&self, account_ref: &str) -> Result<(ChannelKind, ChannelAccount)>;
    async fn rename_account(
        &self,
        channel: ChannelKind,
        account_id: &str,
        name: &str,
    ) -> Result<()>;
    /// 开启 / 关闭某个账号的跨会话主动推送。
    async fn set_notify(&self, channel: ChannelKind, account_id: &str, notify: bool) -> Result<()>;
    /// 单独启停某个已绑定账号。
    async fn set_enabled(
        &self,
        channel: ChannelKind,
        account_id: &str,
        enabled: bool,
    ) -> Result<()>;
    /// Resolve once to a stable account ID and its platform recipient.
    async fn bound_target(
        &self,
        channel: ChannelKind,
        account_id: Option<&str>,
    ) -> Result<(String, String)>;
}

/// Runtime channel control used by the host: binding flows, lifecycle, and
/// outbound messages.
#[async_trait]
pub trait ChannelGatewayApi: Send + Sync {
    async fn begin_bind(&self, channel: ChannelKind, host: Arc<dyn ChannelHost>) -> Result<Value>;
    async fn poll_bind(
        self: Arc<Self>,
        channel: ChannelKind,
        host: Arc<dyn ChannelHost>,
        params: ChannelPollParams,
    ) -> Result<ChannelBindingProgress>;
    async fn cancel_bind(&self, channel: ChannelKind, binding_id: &str) -> Result<()>;
    async fn unbind(&self, channel: ChannelKind, host: Arc<dyn ChannelHost>) -> Result<bool>;
    async fn unbind_account(&self, channel: ChannelKind, account_id: &str) -> Result<bool>;
    /// Toggle a single bound account on or off and immediately start/stop its runtime.
    async fn set_account_enabled(
        self: Arc<Self>,
        channel: ChannelKind,
        account_id: &str,
        enabled: bool,
        host: Arc<dyn ChannelHost>,
    ) -> Result<()>;
    /// 向导把渠道凭据（telegram 的 bot token）存进渠道自己的目录；不进 profile。
    async fn save_token(&self, channel: ChannelKind, token: &str) -> Result<()>;
    /// 绑定向导把飞书的 App ID / Secret 存进加密的临时凭据文件。
    async fn save_feishu_credentials(&self, app_id: &str, app_secret: &str) -> Result<()>;
    async fn start_all(self: Arc<Self>, host: Arc<dyn ChannelHost>);
    fn validate_config(&self, channels: &BTreeMap<String, serde_json::Value>) -> Result<()>;
    /// Commit local configuration and schedule only affected channel lifecycles.
    /// Network connection and shutdown do not delay the management acknowledgement.
    async fn apply_config(
        self: Arc<Self>,
        host: Arc<dyn ChannelHost>,
        channels: &BTreeMap<String, serde_json::Value>,
    ) -> Result<()>;
    async fn stop_all(&self);
    async fn send_message(
        &self,
        channel: ChannelKind,
        account_id: Option<&str>,
        text: &str,
    ) -> Result<()>;
    async fn send_file(
        &self,
        channel: ChannelKind,
        account_id: Option<&str>,
        path: &Path,
    ) -> Result<()>;
}

/// A stable manager/gateway pair shared for the host lifetime.
pub struct ChannelBundle {
    pub control: Arc<dyn ChannelControl>,
    pub gateway: Arc<dyn ChannelGatewayApi>,
}

/// Creates channel managers and gateways so that the host never needs to know
/// the concrete implementations.
#[async_trait]
pub trait ChannelFactory: Send + Sync {
    async fn create(
        &self,
        profile_root: &Path,
        channels: &BTreeMap<String, serde_json::Value>,
    ) -> Result<ChannelBundle>;
}
