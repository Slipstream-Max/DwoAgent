use std::future::Future;
use std::pin::Pin;
use std::sync::Arc;

use serde::{Deserialize, Serialize};

pub const MAX_TODO_ENTRIES: usize = 50;
pub const MAX_TODO_CONTENT_CHARS: usize = 100;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TodoAction {
    Get,
    Update,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TodoEntryPriority {
    High,
    Medium,
    Low,
}

impl TodoEntryPriority {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::High => "high",
            Self::Medium => "medium",
            Self::Low => "low",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TodoEntryStatus {
    Pending,
    InProgress,
    Completed,
    Cancelled,
}

impl TodoEntryStatus {
    pub fn is_terminal(self) -> bool {
        matches!(self, Self::Completed | Self::Cancelled)
    }

    pub fn checkbox(self) -> &'static str {
        match self {
            Self::Pending => "[ ]",
            Self::InProgress => "[~]",
            Self::Completed => "[x]",
            Self::Cancelled => "[-]",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct TodoEntry {
    pub content: String,
    pub priority: TodoEntryPriority,
    pub status: TodoEntryStatus,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct TodoRequest {
    pub action: TodoAction,
    #[serde(default)]
    pub entries: Vec<TodoEntry>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TodoResponse {
    pub updated: bool,
    pub cleared: bool,
    pub entries: Vec<TodoEntry>,
}

impl TodoResponse {
    pub fn model_text(&self, action: TodoAction) -> String {
        if self.entries.is_empty() {
            return match action {
                TodoAction::Get => "Current todo plan is empty.".to_string(),
                TodoAction::Update => "Todo plan cleared (empty).".to_string(),
            };
        }

        let mut pending = 0usize;
        let mut in_progress = 0usize;
        let mut completed = 0usize;
        let mut cancelled = 0usize;
        for entry in &self.entries {
            match entry.status {
                TodoEntryStatus::Pending => pending += 1,
                TodoEntryStatus::InProgress => in_progress += 1,
                TodoEntryStatus::Completed => completed += 1,
                TodoEntryStatus::Cancelled => cancelled += 1,
            }
        }
        let total = self.entries.len();
        let summary = if cancelled > 0 {
            format!(
                "{completed}/{total} completed, {in_progress} in_progress, {pending} pending, {cancelled} cancelled"
            )
        } else {
            format!("{completed}/{total} completed, {in_progress} in_progress, {pending} pending")
        };
        let header = match action {
            TodoAction::Get => format!("Current todo plan ({summary}):"),
            TodoAction::Update if self.cleared => {
                format!("Todo plan finished and cleared ({summary}):")
            }
            TodoAction::Update if self.updated => {
                format!("Todo plan updated — current plan ({summary}):")
            }
            TodoAction::Update => {
                format!("Todo plan unchanged — current plan ({summary}):")
            }
        };

        let mut lines = Vec::with_capacity(total + 1);
        lines.push(header);
        for (index, entry) in self.entries.iter().enumerate() {
            lines.push(format!(
                "{}. {} ({}) {}",
                index + 1,
                entry.status.checkbox(),
                entry.priority.as_str(),
                entry.content
            ));
        }
        lines.join("\n")
    }
}

pub type TodoHandler = Arc<
    dyn Fn(TodoRequest) -> Pin<Box<dyn Future<Output = Result<TodoResponse, String>> + Send>>
        + Send
        + Sync,
>;

pub fn validate_entries(entries: &mut [TodoEntry]) -> Result<(), String> {
    if entries.len() > MAX_TODO_ENTRIES {
        return Err(format!("todo entries must not exceed {MAX_TODO_ENTRIES}"));
    }
    for entry in entries {
        entry.content = entry.content.trim().to_string();
        if entry.content.is_empty() {
            return Err("todo entry content must not be empty".to_string());
        }
        if entry.content.chars().count() > MAX_TODO_CONTENT_CHARS {
            return Err(format!(
                "todo entry content must not exceed {MAX_TODO_CONTENT_CHARS} characters"
            ));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn allows_multiple_in_progress_entries() {
        let mut entries = vec![
            TodoEntry {
                content: "implement backend".to_string(),
                priority: TodoEntryPriority::High,
                status: TodoEntryStatus::InProgress,
            },
            TodoEntry {
                content: "implement frontend".to_string(),
                priority: TodoEntryPriority::Medium,
                status: TodoEntryStatus::InProgress,
            },
        ];
        validate_entries(&mut entries).unwrap();
    }

    #[test]
    fn model_text_renders_current_plan_checklist_on_update_and_get() {
        let response = TodoResponse {
            updated: true,
            cleared: false,
            entries: vec![
                TodoEntry {
                    content: "inspect repository".to_string(),
                    priority: TodoEntryPriority::High,
                    status: TodoEntryStatus::Completed,
                },
                TodoEntry {
                    content: "implement sidebar tree".to_string(),
                    priority: TodoEntryPriority::High,
                    status: TodoEntryStatus::InProgress,
                },
                TodoEntry {
                    content: "run tests".to_string(),
                    priority: TodoEntryPriority::Medium,
                    status: TodoEntryStatus::Pending,
                },
            ],
        };
        assert_eq!(
            response.model_text(TodoAction::Update),
            "Todo plan updated — current plan (1/3 completed, 1 in_progress, 1 pending):\n\
             1. [x] (high) inspect repository\n\
             2. [~] (high) implement sidebar tree\n\
             3. [ ] (medium) run tests"
        );
        assert_eq!(
            response.model_text(TodoAction::Get),
            "Current todo plan (1/3 completed, 1 in_progress, 1 pending):\n\
             1. [x] (high) inspect repository\n\
             2. [~] (high) implement sidebar tree\n\
             3. [ ] (medium) run tests"
        );
    }
}
