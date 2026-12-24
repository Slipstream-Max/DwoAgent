use std::path::PathBuf;

use dwo_agent_service::{SessionId, SessionListItem};
pub use dwo_protocol::{
    BIND_POLL_INTERVAL, ChannelAccount, ChannelBindingProgress, ChannelKind, ChannelSummary,
};
use serde::{Deserialize, Serialize};

/// Language used for human-facing channel messages. Commands themselves stay
/// stable across languages.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ChannelLanguage {
    #[default]
    Zh,
    En,
}

impl ChannelLanguage {
    pub fn from_code(code: &str) -> Self {
        if code.eq_ignore_ascii_case("en") {
            Self::En
        } else {
            Self::Zh
        }
    }
}

/// When a channel posts assistant text during one turn.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum OutputMode {
    /// Post only the final answer, when the turn completes.
    #[default]
    Last,
    /// Post every completed assistant answer as soon as it arrives.
    Immediate,
}

impl OutputMode {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Last => "last",
            Self::Immediate => "immediate",
        }
    }
}

#[derive(Debug, Default)]
pub struct SessionCreateRequest {
    pub title: Option<String>,
    pub cwd: Option<PathBuf>,
    pub from: Option<SessionId>,
    /// Channel `/fork 2`: branch after the 2nd completed turn. None with `fork_latest`
    /// means branch after the newest turn.
    pub fork_turn: Option<u32>,
    pub fork_latest: bool,
    pub project: Option<String>,
    pub section: Option<String>,
}

#[derive(Clone)]
pub struct ChannelSessionItem {
    pub session: SessionListItem,
    pub section: Option<String>,
    /// 会话当前有活跃回合；Inbox 视图用它分组「进行中 / 已完成」。
    pub working: bool,
}

#[derive(Debug, Deserialize)]
pub struct ChannelPollParams {
    pub binding_id: String,
    pub verify_code: Option<String>,
}

/// 未配置渠道的默认配置：首次改设置时
/// 由 host 把这份默认值写回 profile 的 `channels.<name>` 段。
///
/// 启停已下沉到单个账号；这里只存渠道级共享配置（回放轮数、输出模式、流式、代理）。
pub fn default_channel_config(name: &str) -> serde_json::Value {
    match ChannelKind::parse(name) {
        Some(ChannelKind::Telegram) => serde_json::json!({
            "replayTurns": 5,
            "outputMode": "last",
            "streaming": false,
            "tgProxy": null,
        }),
        Some(ChannelKind::Discord) => serde_json::json!({
            "replayTurns": 5,
            "outputMode": "last",
            "streaming": false,
            "discordProxy": null,
        }),
        Some(ChannelKind::Feishu | ChannelKind::Qq | ChannelKind::Wecom) => serde_json::json!({
            "replayTurns": 5,
            "outputMode": "last",
            "streaming": false,
        }),
        _ => serde_json::json!({
            "replayTurns": 5,
            "outputMode": "last",
        }),
    }
}
