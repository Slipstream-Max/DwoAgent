use std::time::Duration;

use serde::{Deserialize, Serialize};

/// Interval used by CLI bind flows while polling channel binding progress.
pub const BIND_POLL_INTERVAL: Duration = Duration::from_secs(2);

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub enum ChannelKind {
    Weixin,
    Telegram,
    Feishu,
    Qq,
    Discord,
    Wecom,
}

impl ChannelKind {
    pub const ALL: [Self; 6] = [
        Self::Weixin,
        Self::Telegram,
        Self::Feishu,
        Self::Qq,
        Self::Discord,
        Self::Wecom,
    ];

    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Weixin => "weixin",
            Self::Telegram => "telegram",
            Self::Feishu => "feishu",
            Self::Qq => "qq",
            Self::Discord => "discord",
            Self::Wecom => "wecom",
        }
    }

    pub const fn display_name(self) -> &'static str {
        match self {
            Self::Weixin => "Weixin",
            Self::Telegram => "Telegram",
            Self::Feishu => "Feishu",
            Self::Qq => "QQ",
            Self::Discord => "Discord",
            Self::Wecom => "WeCom",
        }
    }

    pub fn parse(value: &str) -> Option<Self> {
        Self::ALL
            .into_iter()
            .find(|channel| channel.as_str() == value)
    }
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ChannelAccount {
    pub id: String,
    pub user_id: String,
    #[serde(default)]
    pub display_name: Option<String>,
    pub selected_session_id: Option<String>,
    /// 该账号是否独立启用；只要渠道下有任意账号启用，该渠道即处于激活状态。
    #[serde(default = "default_true")]
    pub enabled: bool,
    /// 跨会话主动推送：其他会话完成 / 需要批准 / 提问时，主动发消息到本账号。
    /// 账号当前关联的会话不重复推送（那条会话的回复本来就会发到聊天里）。
    #[serde(default)]
    pub notify: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ChannelSummary {
    pub name: String,
    pub enabled: bool,
    pub connected: bool,
    #[serde(default, rename = "credentialsConfigured")]
    pub credentials_configured: bool,
    #[serde(default)]
    pub accounts: Vec<ChannelAccount>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum ChannelBindingProgress {
    Waiting,
    Scanned,
    Confirmed { channel: ChannelSummary },
    Expired,
    NeedVerifyCode,
    Failed { message: String },
}
