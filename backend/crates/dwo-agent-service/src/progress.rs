//! The tracked-session feed holds a single small projection, never event bodies.
use std::sync::Arc;

use dwo_tools::TodoEntryStatus;
use serde::Serialize;
use tokio::sync::watch;

use crate::events::SessionEventHub;
use crate::{
    ExecutionPlan, RuntimePhase, SessionEventPayload, SessionHeader, SessionId, TerminalTurnStatus,
};

#[derive(Clone, Copy, PartialEq, Eq, Serialize)]
struct Todo {
    done: usize,
    total: usize,
    current: Option<usize>,
    label: Option<&'static str>,
}

fn todo(plan: &ExecutionPlan) -> Option<Todo> {
    let entries = &plan.entries;
    if entries.is_empty() {
        return None;
    }
    let index = entries
        .iter()
        .position(|e| e.status == TodoEntryStatus::InProgress)
        .or_else(|| {
            entries
                .iter()
                .position(|e| e.status == TodoEntryStatus::Pending)
        });
    Some(Todo {
        done: entries
            .iter()
            .filter(|e| e.status == TodoEntryStatus::Completed)
            .count(),
        total: entries.len(),
        current: index.map(|i| i + 1),
        label: index.map(|i| safe_label(&entries[i].content)),
    })
}

// A plan can contain credentials, commands or filenames. Only literals in this
// allowlist may reach the lock screen, even when the original text looks safe.
fn safe_label(content: &str) -> &'static str {
    let text = content
        .chars()
        .take(128)
        .collect::<String>()
        .to_ascii_lowercase();
    for (keywords, label) in [
        (["测试", "test", "验证"], "运行测试"),
        (["构建", "build", "编译"], "构建项目"),
        (["文档", "docs", "说明"], "整理文档"),
        (["修复", "fix", "修改"], "修改代码"),
        (["检查", "review", "分析"], "检查问题"),
        (["实现", "implement", "开发"], "实现功能"),
        (["搜索", "search", "查找"], "查找资料"),
    ] {
        if keywords.iter().any(|key| text.contains(*key)) {
            return label;
        }
    }
    "处理任务"
}

fn percent(used: u64, size: u64) -> Option<u8> {
    (size > 0).then(|| {
        ((u128::from(used) * 100 + u128::from(size / 2)) / u128::from(size)).min(100) as u8
    })
}

fn resting(header: &SessionHeader) -> &'static str {
    if header.pending_questionnaire.is_some() {
        return "question";
    }
    match header.info.last_turn_status {
        Some(TerminalTurnStatus::Completed) => "completed",
        Some(TerminalTurnStatus::Failed) => "failed",
        Some(TerminalTurnStatus::Cancelled) => "cancelled",
        None => "idle",
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Default)]
struct State {
    // An archive invalidates existing watches, even when an immediate
    // unarchive overwrites the latest value before the 300 ms send window.
    generation: u64,
    action: Option<&'static str>,
    context_percent: Option<u8>,
    // Unset until an update arrives. Some(None) means an explicitly cleared list.
    todo: Option<Option<Todo>>,
}

pub(crate) struct ProgressChannel(watch::Sender<State>);

impl Default for ProgressChannel {
    fn default() -> Self {
        Self(watch::channel(State::default()).0)
    }
}

impl ProgressChannel {
    pub(crate) fn generation(&self) -> u64 {
        self.0.borrow().generation
    }

    pub(crate) fn restore(&self) {
        self.0.send_modify(|s| {
            *s = State {
                generation: s.generation,
                ..State::default()
            };
        });
    }

    pub(crate) fn reset(&self) {
        self.0.send_modify(|s| {
            *s = State {
                generation: s.generation,
                action: Some("idle"),
                todo: Some(None),
                ..State::default()
            }
        });
    }

    pub(crate) fn removed(&self) {
        self.0.send_modify(|s| {
            *s = State {
                generation: s.generation.wrapping_add(1),
                action: Some("removed"),
                todo: Some(None),
                ..State::default()
            }
        });
    }

    pub(crate) fn phase(&self, phase: RuntimePhase, header: &SessionHeader) {
        let next = match phase {
            RuntimePhase::Idle => resting(header),
            RuntimePhase::WaitingPermission => "approval",
            RuntimePhase::Compacting => "compacting",
            RuntimePhase::Running => "thinking",
            RuntimePhase::Cancelling => "running",
            RuntimePhase::Closing => return,
        };
        self.0.send_if_modified(|state| {
            state.action != Some("removed") && state.action.replace(next) != Some(next)
        });
    }

    pub(crate) fn observe(&self, event: &SessionEventPayload) {
        use SessionEventPayload::*;
        let action = match event {
            UsageChanged { used, size, .. } => {
                let value = percent(*used, *size);
                self.0.send_if_modified(|s| {
                    std::mem::replace(&mut s.context_percent, value) != value
                });
                return;
            }
            PlanUpdated { plan, cleared, .. } => {
                let value = if *cleared { None } else { todo(plan) };
                self.0
                    .send_if_modified(|s| s.todo.replace(value) != Some(value));
                return;
            }
            AssistantDelta { .. } => "answering",
            AssistantReasoningDelta { .. } | ToolCompleted { .. } => "thinking",
            ToolStarted { call, .. } | ToolUpdated { call, .. } => match call.tool_name.as_str() {
                "read_file" => "reading",
                "file_edit" => "editing",
                "todo" => "planning",
                "run_subagent" | "manage_subagent" | "a2a" => "delegating",
                _ => "running",
            },
            // File and terminal telemetry may outlive the turn. ToolStarted
            // and ToolUpdated above already passed the actor's turn-ID check.
            QuestionnaireRequested { .. } => "question",
            QuestionnaireResolved { .. } => "thinking",
            _ => return,
        };
        // Avoid waking receivers for each token. Runtime states take priority
        // over any trailing telemetry from tools still winding down.
        if self.0.borrow().action == Some(action) {
            return;
        }
        self.0.send_if_modified(|s| {
            if matches!(
                s.action,
                None | Some("idle" | "completed" | "cancelled" | "failed" | "removed")
            ) {
                return false;
            }
            if matches!(s.action, Some("approval" | "question" | "compacting"))
                && !matches!(event, QuestionnaireResolved { .. })
            {
                return false;
            }
            s.action.replace(action) != Some(action)
        });
    }
}

#[derive(Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionProgress {
    session_id: SessionId,
    pub action: &'static str,
    context_percent: Option<u8>,
    todo: Option<Todo>,
}

pub struct SessionProgressWatch {
    // Keep the hub registered while a cold session has only a passive viewer.
    _hub: Arc<SessionEventHub>,
    generation: u64,
    updates: watch::Receiver<State>,
    initial: SessionProgress,
}

impl SessionProgressWatch {
    pub(crate) fn new(
        hub: Arc<SessionEventHub>,
        generation: u64,
        header: &SessionHeader,
        size: u64,
    ) -> Self {
        Self {
            updates: hub.progress.0.subscribe(),
            _hub: hub,
            generation,
            initial: SessionProgress {
                session_id: header.info.id.clone(),
                action: resting(header),
                context_percent: percent(header.current_tokens, size),
                todo: header.current_plan.as_ref().and_then(todo),
            },
        }
    }

    pub fn latest(&mut self) -> SessionProgress {
        let state = *self.updates.borrow_and_update();
        if state.generation != self.generation || state.action == Some("removed") {
            return SessionProgress {
                session_id: self.initial.session_id.clone(),
                action: "removed",
                context_percent: None,
                todo: None,
            };
        }
        SessionProgress {
            session_id: self.initial.session_id.clone(),
            action: state.action.unwrap_or(self.initial.action),
            context_percent: state.context_percent.or(self.initial.context_percent),
            todo: state.todo.unwrap_or(self.initial.todo),
        }
    }

    pub async fn changed(&mut self) -> bool {
        self.updates.changed().await.is_ok()
    }
}
