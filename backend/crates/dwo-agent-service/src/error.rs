use crate::{SessionId, TurnId};

#[derive(Debug, thiserror::Error)]
pub enum SessionServiceError {
    #[error("session not found: {0}")]
    SessionNotFound(SessionId),
    #[error("queued prompt was cancelled: {0}")]
    PromptCancelled(SessionId),
    #[error(
        "invalid session configuration: A2A automatic wake budget exhausted; message remains in inbox"
    )]
    WakeBudgetExhausted(Option<u64>),
    #[error("session is busy: {0}")]
    SessionBusy(SessionId),
    #[error("turn is not active: {0}")]
    TurnNotActive(TurnId),
    #[error("permission request not found: {0}")]
    PermissionNotFound(String),
    #[error("no questionnaire is waiting for answers")]
    QuestionnaireNotPending,
    #[error("invalid questionnaire answers: {0}")]
    QuestionnaireRejected(String),
    #[error("session is closed: {0}")]
    SessionClosed(SessionId),
    #[error("terminal not found in session: {0}")]
    TerminalNotFound(String),
    #[error("archived session is read-only: {0}")]
    SessionArchived(SessionId),
    #[error("session is being deleted: {0}")]
    SessionDeleting(SessionId),
    #[error("invalid session configuration: {0}")]
    InvalidConfig(String),
    #[error("editing this prompt rewinds {0} turn(s); confirmation required")]
    EditConfirmationRequired(u64),
    #[error(transparent)]
    Other(#[from] anyhow::Error),
}
