use std::path::PathBuf;

use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

use crate::SessionMode;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ScheduleEntry {
    pub name: String,
    pub prompt: String,
    pub when: ScheduleWhen,
    pub target: ScheduleTarget,
    #[serde(default)]
    pub status: ScheduleStatus,
    #[serde(default)]
    pub ended_reason: Option<ScheduleEndedReason>,
    #[serde(default)]
    pub creator: ScheduleCreator,
    #[serde(default)]
    pub source_session_id: Option<String>,
    /// 创建该定时任务时来源会话绑定的渠道账号 ID（用于新开会话继承回源目标）。
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub origin_account_id: Option<String>,
    #[serde(default)]
    pub target_session_id: Option<String>,
    #[serde(default)]
    pub bound_session_id: Option<String>,
    #[serde(default)]
    pub run_count: u64,
    #[serde(default)]
    pub last_fired_at: Option<String>,
    #[serde(default)]
    pub cwd: Option<PathBuf>,
    #[serde(default)]
    pub section_id: Option<String>,
    #[serde(default)]
    pub model: Option<String>,
    #[serde(default)]
    pub reasoning: Option<String>,
    #[serde(default)]
    pub policy: Option<SessionMode>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub enum ScheduleWhen {
    Once { at: DateTime<Utc> },
    Repeat { cron: String, timezone: String },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(
    tag = "type",
    rename_all = "snake_case",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub enum ScheduleTarget {
    Session {
        session_id: String,
    },
    New {
        reuse: bool,
        #[serde(default)]
        title: Option<String>,
    },
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ScheduleStatus {
    #[default]
    Active,
    Paused,
    Blocked,
    Ended,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ScheduleEndedReason {
    Fired,
    Missed,
    Expired,
    Deleted,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ScheduleCreator {
    #[default]
    User,
    Agent,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ScheduleRunStatus {
    Queued,
    Running,
    Completed,
    Failed,
    Cancelled,
    Skipped,
    Missed,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ScheduleRun {
    pub run_id: String,
    pub project_id: Option<String>,
    pub name: String,
    pub session_id: Option<String>,
    pub turn_id: Option<String>,
    pub status: ScheduleRunStatus,
    pub scheduled: bool,
    pub due_at: Option<String>,
    pub fired_at: Option<String>,
    pub late: bool,
    pub started_at: String,
    pub finished_at: Option<String>,
    pub response: String,
    pub error: Option<String>,
    pub finish_reason: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ScheduleEntryStatus {
    pub project_id: Option<String>,
    pub entry: ScheduleEntry,
    pub scheduler_enabled: bool,
    pub next_run_at: Option<String>,
    pub active_runs: Vec<ScheduleRun>,
    pub recent_runs: Vec<ScheduleRun>,
    pub effective_model: String,
    pub bound_session_id: Option<String>,
    /// Expanded trigger timestamps (epoch ms) within the requested `[fromMs, toMs]` window.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub occurrences: Vec<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ScheduleConfig {
    pub enabled: bool,
    pub timeout_seconds: u64,
    pub entries: Vec<ScheduleEntry>,
}

impl Default for ScheduleConfig {
    fn default() -> Self {
        Self {
            enabled: false,
            timeout_seconds: 900,
            entries: Vec::new(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wire_models_use_when_target_and_safe_creator_default() {
        let entry: ScheduleEntry = serde_json::from_value(serde_json::json!({
            "name": "回看", "prompt": "看看进展",
            "when": {"type": "once", "at": "2026-11-20T01:00:00Z"},
            "target": {"type": "session", "sessionId": "session-demo"}
        }))
        .unwrap();
        assert_eq!(entry.creator, ScheduleCreator::User);
        assert_eq!(entry.status, ScheduleStatus::Active);
        assert!(matches!(entry.when, ScheduleWhen::Once { .. }));
        assert_eq!(
            serde_json::to_value(entry).unwrap()["target"]["sessionId"],
            "session-demo"
        );
    }
}
