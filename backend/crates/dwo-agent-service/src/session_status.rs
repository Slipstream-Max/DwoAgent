pub use dwo_platform::attachment::display_path;

use crate::{SessionId, SessionMode, SessionStatusSnapshot, SessionView};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionIdDisplay {
    Full,
    Short,
}

pub fn render_status(snapshot: &SessionView, id_display: SessionIdDisplay) -> String {
    let mut lines = vec![status_header(&snapshot.record, &snapshot.phase, id_display)];
    if let Some(step) = &snapshot.active_step
        && !step.response.is_empty()
    {
        lines.push(format!("Current: {}", step.response));
    }
    if let Some(permission) = &snapshot.pending_permission {
        lines.push(format!("Pending permission: {}", permission.request_id));
    }
    lines.join("\n")
}

pub fn render_status_summary(
    snapshot: &SessionStatusSnapshot,
    id_display: SessionIdDisplay,
) -> String {
    status_header(&snapshot.record, &snapshot.phase, id_display)
}

fn status_header(
    record: &crate::SessionHeader,
    phase: &crate::RuntimePhase,
    id_display: SessionIdDisplay,
) -> String {
    let id = match id_display {
        SessionIdDisplay::Full => record.info.id.to_string(),
        SessionIdDisplay::Short => short_session_id(&record.info.id),
    };
    format!(
        "Session: {}\nID: {}\nCwd: {}\nPolicy: {}\nModel: {}\nReasoning: {}\nState: {:?}",
        record.info.title,
        id,
        display_path(&record.info.cwd),
        policy_name(record.info.mode),
        record.llm.model,
        record.llm.reasoning.as_deref().unwrap_or("default"),
        phase,
    )
}

pub fn policy_name(mode: SessionMode) -> &'static str {
    match mode {
        SessionMode::FullAccess => "full_access",
        SessionMode::Confirm => "confirm",
    }
}

pub fn short_session_id(id: &SessionId) -> String {
    short_session_id_str(id.as_str())
}

pub fn short_session_id_str(id: &str) -> String {
    id.strip_prefix("session-")
        .unwrap_or(id)
        .chars()
        .take(8)
        .collect()
}
