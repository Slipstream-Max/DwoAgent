use std::collections::BTreeMap;
use std::fmt;
use std::path::PathBuf;
use std::time::{SystemTime, UNIX_EPOCH};

use crate::SessionServiceError;
use dwo_context::{ContentBlock, MessageContent, SessionContext};
use dwo_model_client::{ModelClient, ModelSelection};
use dwo_tools::{QuestionnaireQuestion, SessionMode, TodoEntry, TodoEntryStatus};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::events::TerminalTurnStatus;

macro_rules! string_id {
    ($name:ident, $prefix:literal) => {
        #[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
        #[serde(transparent)]
        pub struct $name(String);

        impl $name {
            pub fn new() -> Self {
                Self(format!(concat!($prefix, "{}"), Uuid::new_v4()))
            }

            pub fn parse(value: impl Into<String>) -> Result<Self, String> {
                let value = value.into();
                if value.is_empty()
                    || !value.chars().all(|character| {
                        character.is_ascii_alphanumeric() || matches!(character, '-' | '_')
                    })
                {
                    return Err(format!("invalid {}", stringify!($name)));
                }
                Ok(Self(value))
            }

            pub fn as_str(&self) -> &str {
                &self.0
            }
        }

        impl Default for $name {
            fn default() -> Self {
                Self::new()
            }
        }

        impl fmt::Display for $name {
            fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
                formatter.write_str(&self.0)
            }
        }
    };
}

string_id!(SessionId, "session-");

string_id!(QuestionnaireId, "questionnaire-");

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PendingQuestionnaire {
    pub id: QuestionnaireId,
    pub questions: Vec<QuestionnaireQuestion>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ExecutionPlan {
    pub id: String,
    pub entries: Vec<TodoEntry>,
}

impl ExecutionPlan {
    pub fn new(entries: Vec<TodoEntry>) -> Self {
        Self {
            id: format!("plan-{}", Uuid::new_v4()),
            entries,
        }
    }

    pub fn is_finished(&self) -> bool {
        self.entries.iter().all(|entry| entry.status.is_terminal())
    }

    pub fn terminalized(&self) -> Self {
        let mut plan = self.clone();
        for entry in &mut plan.entries {
            if !entry.status.is_terminal() {
                entry.status = TodoEntryStatus::Cancelled;
            }
        }
        plan
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SessionRecord {
    pub info: SessionInfo,
    pub llm: SessionLlmSettings,
    pub context: SessionContext,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub current_plan: Option<ExecutionPlan>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pending_questionnaire: Option<PendingQuestionnaire>,
    #[serde(default, skip_serializing_if = "is_false")]
    auto_title_pending: bool,
}

/// Small, disk-backed projection used by inventories and passive viewers.
/// Loading a header must never deserialize the model context or transcript.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SessionHeader {
    pub info: SessionInfo,
    pub llm: SessionLlmSettings,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub current_plan: Option<ExecutionPlan>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pending_questionnaire: Option<PendingQuestionnaire>,
    #[serde(default)]
    pub has_conversation: bool,
    #[serde(default)]
    pub current_tokens: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_request_usage: Option<dwo_context::LastRequestUsage>,
    #[serde(default)]
    pub auto_title_pending: bool,
}

impl SessionHeader {
    pub fn config(&self) -> SessionConfig {
        SessionConfig {
            mode: self.info.mode,
            persistent: self.info.persistent,
            model: self.llm.model.clone(),
            reasoning: self.llm.reasoning.clone(),
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SessionInfo {
    pub id: SessionId,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub parent_session_id: Option<SessionId>,
    /// fork 的来源会话（`session prompt --from X` / fork 出来的会话）；
    /// 跟 `parent_session_id`（agent 跑出来的子会话）是两回事。
    #[serde(default)]
    pub forked_from: Option<SessionId>,
    pub title: String,
    pub cwd: PathBuf,
    pub workspace: SessionWorkspace,
    pub mode: SessionMode,
    #[serde(default)]
    pub persistent: bool,
    pub created_at_ms: u64,
    pub updated_at_ms: u64,
    /// Number of idle-origin prompts that started a durable turn.
    #[serde(default)]
    pub turn_count: u64,
    /// Small renderable previews cached for passive inventories.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_user_preview: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_answer_preview: Option<String>,
    /// 最后一个终态回合（完成 / 取消 / 失败）结束的毫秒时间戳。
    /// 清单接口（`SessionListItem`）直接读它，GUI 的时间档 / 分组不用翻 transcript。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_turn_finished_at_ms: Option<u64>,
    /// 最后一个终态回合是怎么结束的（`completed` / `cancelled` / `failed`）。
    /// 跟时间戳一个口径落盘：会话重放时客户端直接读它，就能把「跑完」和
    /// 「被停掉」分开 —— 不用翻 transcript。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_turn_status: Option<TerminalTurnStatus>,
    #[serde(default, skip_serializing_if = "is_false")]
    pub readonly: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cache_key_seed: Option<String>,
    /// 最近向本会话发消息（或派生本定时/子会话）的渠道绑定账号 ID。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub origin_account_id: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionLlmSettings {
    pub model: String,
    pub reasoning: Option<String>,
    /// The last reasoning selection for each model in this session.
    ///
    /// `None` means that the model's configured default should be used. The
    /// map is persisted with the session so switching away and back restores
    /// the previous selection.
    pub reasoning_by_model: BTreeMap<String, Option<String>>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionConfig {
    pub mode: SessionMode,
    #[serde(default)]
    pub persistent: bool,
    pub model: String,
    pub reasoning: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(
    tag = "kind",
    rename_all = "snake_case",
    rename_all_fields = "camelCase"
)]
pub enum SessionWorkspace {
    Managed,
    External { pwd: PathBuf },
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct SessionUpdate {
    pub title: Option<String>,
    pub mode: Option<SessionMode>,
    pub persistent: Option<bool>,
    pub model: Option<String>,
    pub reasoning: Option<Option<String>>,
    /// `Some(true)`：让模型按会话的第一条用户消息重新生成标题
    /// （`session.set` 的 `regenerate_title`）。
    pub regenerate_title: Option<bool>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "key", content = "value", rename_all = "snake_case")]
pub enum SessionConfigUpdate {
    Mode(SessionMode),
    Persistent(bool),
    Model(String),
    Reasoning(Option<String>),
}

impl Default for SessionLlmSettings {
    fn default() -> Self {
        Self::new("scripted-test-model", None)
    }
}

impl SessionLlmSettings {
    pub fn new(model: impl Into<String>, reasoning: Option<String>) -> Self {
        Self {
            model: model.into(),
            reasoning,
            reasoning_by_model: BTreeMap::new(),
        }
    }

    pub(crate) fn remember_current_reasoning(&mut self) {
        self.reasoning_by_model
            .insert(self.model.clone(), self.reasoning.clone());
    }
}

impl SessionRecord {
    pub(crate) fn header(&self) -> SessionHeader {
        SessionHeader {
            info: self.info.clone(),
            llm: self.llm.clone(),
            current_plan: self.current_plan.clone(),
            pending_questionnaire: self.pending_questionnaire.clone(),
            has_conversation: self.info.turn_count > 0,
            current_tokens: self.context.usage.current_tokens,
            last_request_usage: self.context.usage.last_request,
            auto_title_pending: self.auto_title_pending,
        }
    }
    /// Rebuild a record from the durable header projection and its context.
    /// Migration tools use this constructor to import the old file format
    /// without making the daemon depend on that format at runtime.
    pub fn from_header(header: SessionHeader, context: SessionContext) -> Self {
        Self {
            info: header.info,
            llm: header.llm,
            context,
            current_plan: header.current_plan,
            pending_questionnaire: header.pending_questionnaire,
            auto_title_pending: header.auto_title_pending,
        }
    }

    pub fn new(
        id: SessionId,
        title: String,
        workspace: SessionWorkspace,
        cwd: PathBuf,
        mode: SessionMode,
        mut llm: SessionLlmSettings,
    ) -> Self {
        let now = unix_time_ms();
        llm.remember_current_reasoning();
        Self {
            info: SessionInfo {
                id,
                parent_session_id: None,
                forked_from: None,
                title,
                cwd,
                workspace,
                mode,
                persistent: false,
                created_at_ms: now,
                updated_at_ms: now,
                turn_count: 0,
                last_user_preview: None,
                last_answer_preview: None,
                last_turn_finished_at_ms: None,
                last_turn_status: None,
                readonly: false,
                cache_key_seed: None,
                origin_account_id: None,
            },
            llm,
            context: SessionContext::default(),
            current_plan: None,
            pending_questionnaire: None,
            auto_title_pending: false,
        }
    }

    pub(crate) fn set_parent_session_id(&mut self, parent_session_id: Option<SessionId>) {
        self.info.parent_session_id = parent_session_id;
    }

    pub(crate) fn enable_auto_title(&mut self) {
        self.auto_title_pending = true;
    }

    pub(crate) fn set_automatic_title(&mut self, title: String) {
        self.info.title = title;
        self.auto_title_pending = false;
        self.touch();
    }

    pub(crate) fn touch(&mut self) {
        self.info.updated_at_ms = unix_time_ms();
    }

    pub fn config(&self) -> SessionConfig {
        SessionConfig {
            mode: self.info.mode,
            persistent: self.info.persistent,
            model: self.llm.model.clone(),
            reasoning: self.llm.reasoning.clone(),
        }
    }
}

impl SessionHeader {
    pub(crate) fn set_automatic_title(&mut self, title: String) {
        self.info.title = title;
        self.auto_title_pending = false;
        self.touch();
    }

    pub(crate) fn touch(&mut self) {
        self.info.updated_at_ms = unix_time_ms();
    }

    pub(crate) fn apply_update(
        &mut self,
        update: &SessionUpdate,
        model: &dyn ModelClient,
    ) -> Result<(), SessionServiceError> {
        let model_changed = update.model.is_some();
        let default_reasoning = update.model.as_deref().and_then(|name| {
            model
                .reasoning_modes(name)
                .ok()
                .and_then(|modes| middle_reasoning_mode(&modes))
        });
        if let Some(mode) = update.mode {
            self.apply_config(SessionConfigUpdate::Mode(mode), None)
                .map_err(SessionServiceError::InvalidConfig)?;
        }
        if let Some(enabled) = update.persistent {
            self.apply_config(SessionConfigUpdate::Persistent(enabled), None)
                .map_err(SessionServiceError::InvalidConfig)?;
        }
        if let Some(name) = &update.model {
            self.apply_config(SessionConfigUpdate::Model(name.clone()), default_reasoning)
                .map_err(SessionServiceError::InvalidConfig)?;
        }
        if let Some(reasoning) = &update.reasoning {
            self.apply_config(SessionConfigUpdate::Reasoning(reasoning.clone()), None)
                .map_err(SessionServiceError::InvalidConfig)?;
        }
        if let Some(title) = &update.title {
            self.apply_title(title.clone())
                .map_err(SessionServiceError::InvalidConfig)?;
        }
        // Renaming and regenerating a title do not change the session's model
        // selection. In particular, do not let a stale/removed historical model
        // reject an otherwise valid metadata-only operation.
        if update.mode.is_none() && update.model.is_none() && update.reasoning.is_none() {
            self.touch();
            return Ok(());
        }
        let mut selection = ModelSelection {
            model: self.llm.model.clone(),
            reasoning: self.llm.reasoning.clone(),
        };
        let mut remember_reasoning = true;
        if let Err(error) = model.validate_selection(&selection) {
            if !model_changed || update.reasoning.is_some() || self.llm.reasoning.is_none() {
                return Err(SessionServiceError::InvalidConfig(error.to_string()));
            }
            remember_reasoning = !self.llm.reasoning_by_model.contains_key(&self.llm.model);
            self.llm.reasoning = None;
            selection.reasoning = None;
            model
                .validate_selection(&selection)
                .map_err(|_| SessionServiceError::InvalidConfig(error.to_string()))?;
        }
        if remember_reasoning {
            self.llm.remember_current_reasoning();
        }
        self.touch();
        Ok(())
    }

    pub(crate) fn apply_config(
        &mut self,
        update: SessionConfigUpdate,
        new_model_reasoning: Option<String>,
    ) -> Result<(), String> {
        match update {
            SessionConfigUpdate::Mode(mode) => self.info.mode = mode,
            SessionConfigUpdate::Persistent(enabled) => self.info.persistent = enabled,
            SessionConfigUpdate::Model(model) => {
                let model = model.trim();
                if model.is_empty() {
                    return Err("model must not be empty".to_string());
                }
                let previous_model = self.llm.model.clone();
                let previous_reasoning = self.llm.reasoning.clone();
                self.llm
                    .reasoning_by_model
                    .insert(previous_model, previous_reasoning);
                self.llm.model = model.to_string();
                self.llm.reasoning = self
                    .llm
                    .reasoning_by_model
                    .get(&self.llm.model)
                    .cloned()
                    .unwrap_or(new_model_reasoning);
            }
            SessionConfigUpdate::Reasoning(reasoning) => {
                self.llm.reasoning = reasoning
                    .map(|reasoning| {
                        let reasoning = reasoning.trim();
                        if reasoning.is_empty() {
                            Err("reasoning must not be empty; use null to disable it".to_string())
                        } else {
                            Ok(reasoning.to_string())
                        }
                    })
                    .transpose()?;
                self.llm
                    .reasoning_by_model
                    .insert(self.llm.model.clone(), self.llm.reasoning.clone());
            }
        }
        Ok(())
    }

    pub(crate) fn apply_title(&mut self, title: String) -> Result<(), String> {
        let title = title.trim();
        if title.is_empty() {
            return Err("title must not be empty".to_string());
        }
        self.info.title = title.to_string();
        self.auto_title_pending = false;
        Ok(())
    }
}

pub(crate) fn title_from_user_content(content: &MessageContent) -> Option<String> {
    content.as_blocks().iter().find_map(|block| {
        let ContentBlock::Text { text, .. } = block else {
            return None;
        };
        let normalized = text.split_whitespace().collect::<Vec<_>>().join(" ");
        (!normalized.is_empty()).then(|| normalized.chars().take(10).collect())
    })
}

#[cfg(test)]
mod session_update_tests {
    use super::*;
    use dwo_model_client::ConfiguredModelClient;

    #[test]
    fn metadata_only_update_does_not_validate_the_historical_model() {
        let model = ConfiguredModelClient::from_resolved(dwo_model_client::ModelClientConfig {
            default_model: None,
            default_reasoning: None,
            subagent: None,
            providers: Default::default(),
            models: Default::default(),
        })
        .unwrap();
        let mut header = SessionRecord::new(
            SessionId::new(),
            "old title".into(),
            SessionWorkspace::Managed,
            PathBuf::from("."),
            dwo_tools::SessionMode::Confirm,
            SessionLlmSettings::new("removed/provider-model", Some("old-effort".into())),
        )
        .header();

        header
            .apply_update(
                &SessionUpdate {
                    title: Some("new title".into()),
                    mode: None,
                    model: None,
                    reasoning: None,
                    persistent: None,
                    regenerate_title: Some(true),
                },
                model.as_ref(),
            )
            .expect("title operations must not revalidate an unrelated old model");
        assert_eq!(header.info.title, "new title");
        assert_eq!(header.llm.model, "removed/provider-model");
    }
}

fn is_false(value: &bool) -> bool {
    !*value
}

fn unix_time_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis()
        .try_into()
        .unwrap_or(u64::MAX)
}

fn middle_reasoning_mode(modes: &[String]) -> Option<String> {
    let mut modes = modes.to_vec();
    modes.sort_by_key(|mode| reasoning_mode_rank(mode));
    modes.get(modes.len() / 2).cloned()
}

fn reasoning_mode_rank(mode: &str) -> u8 {
    match mode.trim().to_ascii_lowercase().as_str() {
        "off" | "none" | "nonthink" => 0,
        "auto" => 1,
        "minimal" => 2,
        "low" => 3,
        "medium" => 4,
        "high" => 5,
        "xhigh" => 6,
        "max" => 7,
        _ => 8,
    }
}

#[cfg(test)]
mod reasoning_mode_tests {
    use super::middle_reasoning_mode;

    fn modes(values: &[&str]) -> Vec<String> {
        values.iter().map(|value| (*value).to_string()).collect()
    }

    #[test]
    fn middle_mode_uses_the_center_or_upper_center() {
        assert_eq!(
            middle_reasoning_mode(&modes(&["low", "medium", "high", "xhigh", "max"])),
            Some("high".to_string())
        );
        assert_eq!(
            middle_reasoning_mode(&modes(&["low", "medium", "high", "xhigh"])),
            Some("high".to_string())
        );
        assert_eq!(
            middle_reasoning_mode(&modes(&["nonthink", "auto", "high", "max"])),
            Some("high".to_string())
        );
    }
}
