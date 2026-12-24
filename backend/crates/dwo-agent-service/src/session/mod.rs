mod actor;
mod compaction_ops;
mod handle;
mod helpers;
mod terminal_view;

use std::fmt;
use std::sync::Arc;

use dwo_context::{MessageContent, SessionContext, SystemPromptBuilder};
use dwo_model_client::{ModelClient, ModelClientError, ModelReply, ModelSelection};
use dwo_tools::{ConfirmationDecision, TerminalId, TodoRequest, TodoResponse, ToolManager};
use serde::{Deserialize, Serialize};
use tokio::sync::{mpsc, oneshot};
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use crate::TurnId;
use crate::compaction::CompactionResult;
use crate::error::SessionServiceError;
use crate::events::{
    ActiveToolCall, ClientTranscriptEvent, CompactionTrigger, SessionNotification, SessionSnapshot,
    SessionView,
};
use crate::permission::PermissionRequestEnvelope;
use crate::session_record::{SessionUpdate, SessionWorkspace};
use crate::turn::{BackgroundTerminalExit, SteerMessage, TurnUpdate};

pub(crate) use actor::{SessionActor, SessionActorDependencies};
pub use handle::SessionHandle;
pub(crate) use helpers::normalize_context_for_model;

pub(super) const MAX_CONSECUTIVE_BACKGROUND_TERMINAL_WAKES: u32 = 16;

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(transparent)]
pub struct EndpointId(String);

impl EndpointId {
    pub fn new() -> Self {
        Self(format!("endpoint-{}", Uuid::new_v4()))
    }

    pub fn parse(value: impl Into<String>) -> Result<Self, String> {
        let value = value.into();
        if value.trim().is_empty() {
            return Err("endpoint id must not be empty".to_string());
        }
        Ok(Self(value))
    }
}

impl Default for EndpointId {
    fn default() -> Self {
        Self::new()
    }
}

impl fmt::Display for EndpointId {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.0)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(transparent)]
pub struct MessageId(String);

impl MessageId {
    pub fn new() -> Self {
        Self(format!("message-{}", Uuid::new_v4()))
    }

    pub fn parse(value: impl Into<String>) -> Result<Self, String> {
        let value = value.into();
        if value.trim().is_empty() {
            return Err("message id must not be empty".to_string());
        }
        Ok(Self(value))
    }
}

impl Default for MessageId {
    fn default() -> Self {
        Self::new()
    }
}

impl fmt::Display for MessageId {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.0)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PromptAccepted {
    pub message_id: MessageId,
    pub turn_id: TurnId,
    /// Step this prompt steers into. The client that submitted it renders the
    /// bubble from this receipt (the broadcast skips the origin), so it must
    /// carry the same placement the other endpoints receive.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub before_step: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CompactionAccepted {
    pub compaction_id: String,
}

pub(super) enum PromptInput {
    Inbox(crate::a2a::InboxMessage),
    User {
        origin: EndpointId,
        content: MessageContent,
        relay: Option<crate::events::SessionRelay>,
    },
    Internal {
        content: MessageContent,
    },
    QuestionnaireReply {
        origin: EndpointId,
        content: MessageContent,
    },
}

pub(super) struct PromptReceipt {
    pub(super) turn_id: TurnId,
    pub(super) message_id: Option<MessageId>,
    pub(super) before_step: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum QuestionnaireReply {
    Answers { answers: Vec<String> },
    Text { text: String },
    Skip,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct QuestionnaireReceipt {
    pub questionnaire_id: String,
    pub turn_id: TurnId,
    pub message_id: Option<MessageId>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum ActorControl {
    Continue,
    Stop,
}

pub(crate) enum ActorEvent {
    Turn(TurnUpdate),
    Buffered(TurnUpdate, tokio::sync::OwnedSemaphorePermit),
    PersistContext {
        context: Box<SessionContext>,
        consumed_inbox: Vec<String>,
        consumed_terminal_exits: Vec<BackgroundTerminalExit>,
        completion: Option<crate::turn::AssistantCompletion>,
        compaction_trigger: Option<CompactionTrigger>,
        completed: oneshot::Sender<anyhow::Result<()>>,
    },
    GenUiPage {
        turn_id: TurnId,
        request: dwo_tools::genui::GenUiRequest,
        completed: oneshot::Sender<Result<serde_json::Value, String>>,
    },
    Todo {
        turn_id: TurnId,
        request: TodoRequest,
        completed: oneshot::Sender<Result<TodoResponse, String>>,
    },
    CheckUnsettledA2a {
        turn_id: TurnId,
        completed: oneshot::Sender<Vec<(String, crate::SessionId)>>,
    },
    CompactionFinished {
        compaction_id: String,
        result: Box<Result<CompactionResult, String>>,
    },
    PermissionRequested(PermissionRequestEnvelope),
    TitleGenerated {
        original_title: String,
        model: String,
        result: Result<ModelReply, ModelClientError>,
    },
}

/// Only streaming payloads consume this budget. Control messages remain runnable
/// while a producer waits for room, including checkpoint acknowledgements.
pub(crate) async fn send_buffered(
    actor: &mpsc::UnboundedSender<ActorEvent>,
    budget: &Arc<tokio::sync::Semaphore>,
    update: TurnUpdate,
) {
    struct Count(usize);
    impl std::io::Write for Count {
        fn write(&mut self, data: &[u8]) -> std::io::Result<usize> {
            self.0 = self.0.saturating_add(data.len());
            Ok(data.len())
        }
        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }
    let bytes = match &update {
        TurnUpdate::AssistantDelta { delta, .. }
        | TurnUpdate::AssistantReasoningDelta { delta, .. } => delta.len(),
        TurnUpdate::ToolTelemetry {
            event: dwo_tools::ToolEvent::TerminalOutput { data, .. },
            ..
        } => data.len(),
        TurnUpdate::ToolTelemetry {
            event: dwo_tools::ToolEvent::BackgroundTerminalExited { output, .. },
            ..
        } => output.len(),
        TurnUpdate::ToolTelemetry {
            event: dwo_tools::ToolEvent::FileChanged { patch, .. },
            ..
        } => patch.len(),
        TurnUpdate::ToolChanged { call, .. } => {
            let mut count = Count(0);
            let _ = serde_json::to_writer(&mut count, &call.raw_input);
            count.0
        }
        _ => 1024,
    };
    // One intrinsically large event may exceed the budget; it exclusively owns
    // all permits rather than accumulating other large events behind it.
    let Ok(permit) = budget
        .clone()
        .acquire_many_owned(bytes.saturating_add(512).min(256 * 1024) as u32)
        .await
    else {
        return;
    };
    let _ = actor.send(ActorEvent::Buffered(update, permit));
}

pub(super) enum SessionRequest {
    Contact {
        send: crate::a2a::ContactSend,
        response: oneshot::Sender<Result<PromptAccepted, SessionServiceError>>,
    },
    Inbox {
        message: crate::a2a::InboxMessage,
        response: oneshot::Sender<Result<(), SessionServiceError>>,
    },
    #[cfg(test)]
    Pause {
        entered: oneshot::Sender<()>,
        waiting: oneshot::Receiver<()>,
    },
    UnloadIfIdle {
        cutoff: u64,
        response: oneshot::Sender<Result<bool, SessionServiceError>>,
    },
    RefreshConfigOptions,
    Subscribe {
        response: oneshot::Sender<Result<crate::SessionWatch, SessionServiceError>>,
    },
    Snapshot {
        response: oneshot::Sender<Result<SessionSnapshot, SessionServiceError>>,
    },
    View {
        turns: usize,
        response: oneshot::Sender<Result<SessionView, SessionServiceError>>,
    },
    RuntimeSummary {
        response: oneshot::Sender<crate::SessionRuntimeSummary>,
    },
    Prompt {
        input: PromptInput,
        response: oneshot::Sender<Result<PromptReceipt, SessionServiceError>>,
    },
    EditPrompt {
        origin: EndpointId,
        turn_id: TurnId,
        message_id: MessageId,
        content: MessageContent,
        before_step: Option<u64>,
        start_step: u64,
        response: oneshot::Sender<Result<PromptReceipt, SessionServiceError>>,
    },
    Compact {
        origin: EndpointId,
        response: oneshot::Sender<Result<CompactionAccepted, SessionServiceError>>,
    },
    Cancel {
        expected_turn_id: Option<TurnId>,
        response: oneshot::Sender<Result<(), SessionServiceError>>,
    },
    KillTerminal {
        terminal_id: TerminalId,
        response: oneshot::Sender<Result<dwo_tools::TerminalSnapshot, SessionServiceError>>,
    },
    Set {
        update: SessionUpdate,
        response: oneshot::Sender<Result<(), SessionServiceError>>,
    },
    SetOriginAccount {
        account_id: Option<String>,
        response: oneshot::Sender<Result<(), SessionServiceError>>,
    },
    SetWorkspace {
        workspace: SessionWorkspace,
        cwd: std::path::PathBuf,
        tools: Arc<ToolManager>,
        prompt_builder: Box<SystemPromptBuilder>,
        response: oneshot::Sender<Result<(), SessionServiceError>>,
    },
    PublishNotification {
        notification: SessionNotification,
        response: oneshot::Sender<Result<MessageId, SessionServiceError>>,
    },
    RespondPermission {
        origin: EndpointId,
        request_id: String,
        decision: ConfirmationDecision,
        response: oneshot::Sender<Result<(), SessionServiceError>>,
    },
    AnswerQuestionnaire {
        origin: EndpointId,
        questionnaire_id: Option<String>,
        reply: QuestionnaireReply,
        response: oneshot::Sender<Result<QuestionnaireReceipt, SessionServiceError>>,
    },
    Unload {
        response: oneshot::Sender<Result<(), SessionServiceError>>,
    },
}

pub(super) struct ActiveTurnState {
    pub(super) id: TurnId,
    pub(super) cancellation: CancellationToken,
    pub(super) partial_message: String,
    pub(super) partial_reasoning: String,
    pub(super) last_turn_answer: String,
    pub(super) step_id: u64,
    pub(super) step_revision: u64,
    pub(super) message_id: MessageId,
    pub(super) thought_message_id: MessageId,
    // A checkpoint advances step_id before local tools finish executing.
    pub(super) tools: Vec<(u64, ActiveToolCall)>,
    pub(super) compaction_started: Option<ClientTranscriptEvent>,
    pub(super) steer: mpsc::UnboundedSender<SteerMessage>,
}

pub(super) struct ActiveCompaction {
    pub(super) id: String,
    pub(super) started: ClientTranscriptEvent,
    pub(super) cancellation: CancellationToken,
    pub(super) origin: EndpointId,
}

pub(crate) struct AuxiliaryModels {
    pub(crate) title_generation_enabled: bool,
    pub(crate) title: Option<crate::DefaultModelConfig>,
    /// `model.summary`: the model that writes compaction summaries.
    pub(crate) summary: Option<crate::DefaultModelConfig>,
    pub(crate) subagent: Option<crate::DefaultModelConfig>,
}

impl AuxiliaryModels {
    pub(crate) fn from_config(config: &crate::AgentModelConfig) -> Self {
        Self {
            title_generation_enabled: config.title_generation_enabled,
            title: config.title.clone(),
            summary: config.summary.clone(),
            subagent: config.subagent.clone(),
        }
    }

    /// The configured compaction-summary selection, or `None` to follow the
    /// session model. Read through the shared lock so profile reloads apply to
    /// the next compaction of sessions that are already running.
    pub(crate) fn summary_selection(&self) -> Option<ModelSelection> {
        self.summary.as_ref().map(|summary| ModelSelection {
            model: summary.model.clone(),
            reasoning: summary.reasoning.clone(),
        })
    }

    /// Resolve the title model at request time. A removed or otherwise invalid
    /// dedicated title selection must not pin an existing session to an old
    /// configuration after the user has switched that session to a valid model.
    pub(crate) fn title_selection(
        &self,
        session: ModelSelection,
        model: &dyn ModelClient,
    ) -> ModelSelection {
        let Some(title) = self.title.as_ref() else {
            return session;
        };
        let configured = ModelSelection {
            model: title.model.clone(),
            reasoning: title.reasoning.clone(),
        };
        match model.validate_selection(&configured) {
            Ok(()) => configured,
            Err(error) => {
                tracing::warn!(
                    model = %configured.model,
                    %error,
                    "configured title model is invalid; using the current session model"
                );
                session
            }
        }
    }
}

#[cfg(test)]
mod auxiliary_model_tests {
    use super::*;

    struct TitleModelValidator;

    #[async_trait::async_trait]
    impl ModelClient for TitleModelValidator {
        fn model_limits(&self, _: &str) -> Result<dwo_model_client::ModelLimits, ModelClientError> {
            unreachable!("selection test does not run a request")
        }

        fn validate_selection(&self, selection: &ModelSelection) -> Result<(), ModelClientError> {
            if selection.model == "removed/old-model" {
                Err(ModelClientError::UnknownModel(selection.model.clone()))
            } else {
                Ok(())
            }
        }

        async fn request(
            &self,
            _: ModelSelection,
            _: &dwo_context::ContextMessages,
            _: Option<&[serde_json::Value]>,
            _: Option<mpsc::Sender<dwo_model_client::ModelStreamEvent>>,
            _: CancellationToken,
        ) -> Result<ModelReply, ModelClientError> {
            unreachable!("selection test does not run a request")
        }
    }

    #[test]
    fn invalid_title_override_falls_back_to_the_current_session_model() {
        let auxiliary = AuxiliaryModels::from_config(&crate::AgentModelConfig {
            title: Some(crate::DefaultModelConfig {
                model: "removed/old-model".into(),
                reasoning: Some("old-effort".into()),
            }),
            ..Default::default()
        });
        let session = ModelSelection {
            model: "deepseek/deepseek-v4-pro".into(),
            reasoning: Some("high".into()),
        };
        let selected = auxiliary.title_selection(session.clone(), &TitleModelValidator);
        assert_eq!(selected.model, session.model);
        assert_eq!(selected.reasoning, session.reasoning);
    }

    #[test]
    fn model_summary_config_drives_the_shared_summary_selection() {
        let config = crate::AgentModelConfig {
            summary: Some(crate::DefaultModelConfig {
                model: "deepseek/deepseek-flash".into(),
                reasoning: Some("low".into()),
            }),
            ..Default::default()
        };
        let auxiliary = AuxiliaryModels::from_config(&config);
        let selection = auxiliary.summary_selection().expect("summary override");
        assert_eq!(selection.model, "deepseek/deepseek-flash");
        assert_eq!(selection.reasoning.as_deref(), Some("low"));

        // A profile reload swaps the shared value in place, so an existing
        // session sees the new override on its next compaction without being
        // recreated.
        let auxiliary = std::sync::RwLock::new(auxiliary);
        *auxiliary.write().expect("auxiliary lock") =
            AuxiliaryModels::from_config(&crate::AgentModelConfig::default());
        assert!(
            auxiliary
                .read()
                .expect("auxiliary lock")
                .summary_selection()
                .is_none()
        );
    }
}
