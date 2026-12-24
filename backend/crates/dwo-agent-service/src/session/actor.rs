use std::collections::HashSet;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::time::Duration;

use dwo_context::{
    ContextManager, MessageContent, MessageKind, PendingContextMessage, SessionContext,
    SystemPromptBuilder,
};
use dwo_model_client::{ModelClient, ModelSelection};
use dwo_tools::{ConfirmationDecision, TerminalId, TerminalSnapshot, TodoAction, ToolManager};
use tokio::sync::{mpsc, oneshot, watch};
use tokio_util::sync::CancellationToken;

use crate::TurnId;
use crate::error::SessionServiceError;
use crate::events::{
    ClientTranscriptEvent, FileChange, RuntimePhase, SessionEventPayload, SessionNotification,
    UserMessageSource, project_tool_call,
};
use crate::permission::{PermissionRequestEnvelope, PermissionRequester, PermissionState};
use crate::session_record::{
    ExecutionPlan, SessionConfig, SessionHeader, SessionRecord, SessionUpdate, SessionWorkspace,
    title_from_user_content,
};
use crate::storage::SqliteSessionRepository;
use crate::turn::{
    self, BackgroundTerminalExit, SteerMessage, TurnExecution, TurnOutcome, TurnUpdate,
};

use super::handle::SessionHandle;
use super::helpers::{
    content_preview, current_time_ms, nonempty_preview, questionnaire_free_text,
    questionnaire_reply_text, spawn_title_generation, terminal_tool_status, title_source,
    todo_response,
};
use super::terminal_view::TerminalViewCache;
use super::{
    ActiveCompaction, ActiveTurnState, ActorControl, ActorEvent, AuxiliaryModels, EndpointId,
    MessageId, PromptAccepted, PromptInput, PromptReceipt, QuestionnaireReceipt,
    QuestionnaireReply, SessionRequest,
};

pub(crate) struct SessionActor {
    pub(super) inbox_in_flight: HashSet<String>,
    pub(super) record: SessionHeader,
    pub(super) context: Option<SessionContext>,
    pub(super) transcript: Vec<ClientTranscriptEvent>,
    pub(super) repository: Arc<SqliteSessionRepository>,
    pub(super) model: Arc<dyn ModelClient>,
    pub(super) auxiliary: Arc<std::sync::RwLock<AuxiliaryModels>>,
    pub(super) tools: Arc<ToolManager>,
    pub(super) prompt_builder: SystemPromptBuilder,
    pub(super) requests: mpsc::Receiver<SessionRequest>,
    pub(super) actor_tx: mpsc::UnboundedSender<ActorEvent>,
    pub(super) event_budget: Arc<tokio::sync::Semaphore>,
    pub(super) actor_events: mpsc::UnboundedReceiver<ActorEvent>,
    pub(super) config_tx: watch::Sender<SessionConfig>,
    pub(super) runtime_tx: watch::Sender<crate::SessionRuntimeSummary>,
    pub(super) events: Arc<crate::events::SessionEventHub>,
    pub(super) pending_finish: Option<(TurnId, TurnOutcome)>,
    pub(super) pending_terminal_exits: Vec<BackgroundTerminalExit>,
    pub(super) background_terminal_wake_count: u32,
    pub(super) terminal_views: TerminalViewCache,
    /// Terminal ids this daemon process can still reach. Fed by the same ordered
    /// telemetry stream as the view cache; empty until terminals open.
    pub(super) live_terminals: HashSet<String>,
    pub(super) phase: RuntimePhase,
    pub(super) active: Option<ActiveTurnState>,
    pub(super) active_compaction: Option<ActiveCompaction>,
    pub(super) permission: PermissionState,
    pub(super) closing_response: Option<oneshot::Sender<Result<(), SessionServiceError>>>,
    pub(super) title_cancellation: Option<CancellationToken>,
    pub(super) collab: Arc<crate::collab::CollabHub>,
    pub(super) service: Option<crate::service::ServiceRef>,
    pub(super) terminated: Arc<AtomicBool>,
    pub(super) last_activity_ms: Arc<AtomicU64>,
}

pub(crate) struct SessionActorDependencies {
    pub(crate) events: Arc<crate::events::SessionEventHub>,
    pub(crate) repository: Arc<SqliteSessionRepository>,
    pub(crate) model: Arc<dyn ModelClient>,
    pub(crate) auxiliary: Arc<std::sync::RwLock<AuxiliaryModels>>,
    pub(crate) tools: Arc<ToolManager>,
    pub(crate) prompt_builder: SystemPromptBuilder,
    pub(crate) collab: Arc<crate::collab::CollabHub>,
    pub(crate) service: Option<crate::service::ServiceRef>,
}

impl SessionActor {
    pub(crate) fn spawn(
        record: SessionRecord,
        transcript: Vec<ClientTranscriptEvent>,
        dependencies: SessionActorDependencies,
    ) -> Arc<SessionHandle> {
        let SessionActorDependencies {
            events,
            repository,
            model,
            auxiliary,
            tools,
            prompt_builder,
            collab,
            service,
        } = dependencies;
        let id = record.info.id.clone();
        let (request_tx, request_rx) = mpsc::channel(32);
        let (actor_tx, actor_rx) = mpsc::unbounded_channel();
        let (config_tx, _) = watch::channel(record.config());
        let (runtime_tx, runtime) = watch::channel(crate::SessionRuntimeSummary {
            phase: RuntimePhase::Idle,
            active_turn_id: None,
            pending_approval: None,
        });
        let terminated = Arc::new(AtomicBool::new(false));
        let last_activity_ms = Arc::new(AtomicU64::new(current_time_ms()));
        let actor = Self {
            inbox_in_flight: HashSet::new(),
            record: record.header(),
            context: Some(record.context),
            transcript,
            repository,
            model,
            auxiliary,
            tools,
            prompt_builder,
            collab,
            service,
            requests: request_rx,
            actor_tx,
            event_budget: Arc::new(tokio::sync::Semaphore::new(256 * 1024)),
            actor_events: actor_rx,
            config_tx,
            runtime_tx,
            events,
            pending_finish: None,
            pending_terminal_exits: Vec::new(),
            background_terminal_wake_count: 0,
            terminal_views: TerminalViewCache::default(),
            live_terminals: HashSet::new(),
            phase: RuntimePhase::Idle,
            active: None,
            active_compaction: None,
            permission: PermissionState::default(),
            closing_response: None,
            title_cancellation: None,
            terminated: terminated.clone(),
            last_activity_ms: last_activity_ms.clone(),
        };
        tokio::spawn(actor.run());
        Arc::new(SessionHandle {
            id,
            request: request_tx,
            runtime,
            terminated,
            last_activity_ms,
        })
    }

    pub(super) fn full_record(&self) -> SessionRecord {
        SessionRecord::from_header(
            self.record.clone(),
            self.context.as_ref().expect("active context").clone(),
        )
    }

    pub(super) fn set_phase(&mut self, phase: RuntimePhase) {
        self.phase = phase;
        if self.record.info.parent_session_id.is_none() {
            match phase {
                RuntimePhase::Running
                | RuntimePhase::WaitingPermission
                | RuntimePhase::Compacting => {
                    self.collab.set_root_active(
                        &self.record.info.id,
                        &self.record.info.cwd,
                        &self.record.info.title,
                    );
                }
                RuntimePhase::Idle | RuntimePhase::Closing => {
                    self.collab.set_root_idle(&self.record.info.id);
                }
                RuntimePhase::Cancelling => {}
            }
        }
        self.publish_runtime_summary();
    }

    fn publish_runtime_summary(&self) {
        // The list can show compaction even without an open watch. Keep the
        // actor running so steering and cancellation still target this turn.
        let phase = if self.phase == RuntimePhase::Running
            && self
                .active
                .as_ref()
                .is_some_and(|a| a.compaction_started.is_some())
        {
            RuntimePhase::Compacting
        } else {
            self.phase
        };
        let pending_approval = self
            .permission
            .snapshot()
            .map(|p| crate::PendingApprovalSummary {
                id: p.request_id,
                tool_call_id: p.tool_call_id,
                title: p.tool_name.clone(),
                tool_name: p.tool_name,
            });
        let previous = self.runtime_tx.send_replace(crate::SessionRuntimeSummary {
            phase,
            active_turn_id: self.active.as_ref().map(|active| active.id.clone()),
            pending_approval,
        });
        if previous.phase != phase {
            self.events.progress.phase(phase, &self.record);
        }
        if previous.phase != phase
            && (phase == RuntimePhase::Compacting
                || phase == RuntimePhase::Cancelling
                || previous.phase == RuntimePhase::Compacting
                || phase == RuntimePhase::WaitingPermission
                || previous.phase == RuntimePhase::WaitingPermission
                || (previous.phase == RuntimePhase::Cancelling
                    && previous.active_turn_id.is_none()))
        {
            self.events.notify_changed(&self.record.info.id);
        }
    }

    fn observe_compaction(&mut self, notice: &SessionEventPayload) {
        let SessionEventPayload::Notification {
            turn_id: Some(turn_id),
            message_id,
            category,
            ..
        } = notice
        else {
            return;
        };
        let Some(active) = self.active.as_mut().filter(|a| a.id == *turn_id) else {
            return;
        };
        match category.as_str() {
            "compaction_started" => {
                active.compaction_started = Some(ClientTranscriptEvent::new(notice.clone()));
            }
            "compaction_completed" | "compaction_cancelled" | "compaction_failed" => {
                // A background pass has its own ID and only reports completion.
                if !matches!(active.compaction_started.as_ref().map(|e| &e.payload),
                    Some(SessionEventPayload::Notification { message_id: id, .. }) if id == message_id)
                {
                    return;
                }
                active.compaction_started = None;
            }
            _ => return,
        }
        self.publish_runtime_summary();
    }

    pub(super) fn adopt_record(&mut self, record: SessionRecord) {
        self.record = record.header();
        self.context = Some(record.context);
    }

    pub(super) async fn ensure_context(&mut self) -> Result<(), SessionServiceError> {
        if self.context.is_none() {
            let record = self
                .repository
                .load(&self.record.info.id)
                .await?
                .ok_or_else(|| SessionServiceError::SessionNotFound(self.record.info.id.clone()))?;
            // The actor owns metadata; a context reload must not replace changes
            // made while terminals and subscribers kept this actor alive.
            let mut context = ContextManager::new(record.context);
            let builder = crate::persistent::reload_builder(
                &self.prompt_builder,
                context.context(),
                self.record.info.persistent,
            );
            context.replace_system_prompt(builder.rebuild().map_err(anyhow::Error::from)?);
            let transcript = self
                .repository
                .load_transcript_tail(&self.record.info.id, 3)
                .await?;
            self.context = Some(context.into_context());
            self.transcript = transcript;
        }
        Ok(())
    }

    async fn run(mut self) {
        let mut flush = tokio::time::interval(Duration::from_millis(50));
        flush.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        loop {
            let control = tokio::select! {
                biased;
                request = self.requests.recv() => {
                    match request {
                        Some(request) => self.handle_request(request).await,
                        None => ActorControl::Stop,
                    }
                }
                _ = flush.tick(), if self.pending_finish.is_some() => {
                    if let Some((turn_id, outcome)) = self.pending_finish.take() {
                        if let Err(error) = self.finish_turn(&turn_id, &outcome).await {
                            self.event_write_failed(&error);
                            self.pending_finish = Some((turn_id, outcome));
                        } else if matches!(outcome, TurnOutcome::Completed) {
                            self.drain_pending_terminal_exits().await;
                        }
                    }
                    ActorControl::Continue
                }
                event = self.actor_events.recv() => {
                    match event {
                        Some(ActorEvent::Buffered(event, _permit)) => self.handle_event(ActorEvent::Turn(event)).await,
                        Some(event) => self.handle_event(event).await,
                        None => ActorControl::Stop,
                    }
                }
            };
            if control == ActorControl::Stop {
                break;
            }
        }
        if let Some(active) = self.active.take() {
            active.cancellation.cancel();
        }
        if let Some(active) = self.active_compaction.take() {
            active.cancellation.cancel();
        }
        self.set_phase(RuntimePhase::Closing);
        if let Some(cancellation) = self.title_cancellation.take() {
            cancellation.cancel();
        }
        self.permission.reject("session closed");
        self.tools.shutdown().await;
        self.terminated.store(true, Ordering::Release);
    }

    pub(super) async fn handle_request(&mut self, request: SessionRequest) -> ActorControl {
        match request {
            #[cfg(test)]
            SessionRequest::Pause { entered, waiting } => {
                let _ = entered.send(());
                let _ = waiting.await;
            }
            SessionRequest::UnloadIfIdle { cutoff, response } => {
                if self.phase != RuntimePhase::Idle
                    || self.last_activity_ms.load(Ordering::Acquire) > cutoff
                    || self.title_cancellation.is_some()
                    || !self.pending_terminal_exits.is_empty()
                {
                    let _ = response.send(Ok(false));
                } else if !self.live_terminals.is_empty() {
                    // Checkpoints already own the durable context. Keep only
                    // the control/terminal state; repeated sweeps perform no I/O.
                    self.context = None;
                    self.transcript = Vec::new();
                    let _ = response.send(Ok(false));
                } else {
                    let result = self
                        .repository
                        .save_header(&self.record)
                        .await
                        .map_err(Into::into);
                    if result.is_ok() {
                        self.tools.shutdown().await;
                        let _ = response.send(Ok(true));
                        return ActorControl::Stop;
                    }
                    let _ = response.send(result.map(|_| false));
                }
            }
            SessionRequest::Subscribe { response } => {
                // Live events share a durable seq. Subscribe in the same actor
                // request as the snapshot so a queued update cannot be in both.
                let watch = self.view(3).await.map(|view| {
                    crate::events::watch_events(
                        view,
                        self.events.subscribe(),
                        self.record.info.id.clone(),
                        self.events.clone(),
                    )
                });
                let _ = response.send(watch);
            }
            SessionRequest::Snapshot { response } => {
                let _ = response.send(self.snapshot().await);
            }
            SessionRequest::View { turns, response } => {
                let _ = response.send(self.view(turns).await);
            }
            SessionRequest::RuntimeSummary { response } => {
                let _ = response.send(self.runtime_tx.borrow().clone());
            }
            SessionRequest::Prompt { input, response } => {
                let _ = response.send(self.prompt(input).await);
            }
            SessionRequest::Contact { send, response } => {
                let _ = response.send(self.accept_contact(send).await);
            }
            SessionRequest::Inbox { message, response } => {
                let _ = response.send(self.deliver_inbox(message).await);
            }
            SessionRequest::EditPrompt {
                origin,
                turn_id,
                message_id,
                content,
                before_step,
                start_step,
                response,
            } => {
                let _ = response.send(
                    self.edit_prompt(
                        origin,
                        turn_id,
                        message_id,
                        content,
                        before_step,
                        start_step,
                    )
                    .await,
                );
            }
            SessionRequest::Compact { origin, response } => {
                let _ = response.send(self.compact(origin).await);
            }
            SessionRequest::Cancel {
                expected_turn_id,
                response,
            } => {
                let _ = response.send(self.cancel(expected_turn_id));
            }
            SessionRequest::KillTerminal {
                terminal_id,
                response,
            } => {
                let _ = response.send(self.kill_terminal(terminal_id).await);
            }
            SessionRequest::RefreshConfigOptions => {
                self.broadcast_event(SessionEventPayload::ConfigChanged {
                    config: self.record.config(),
                })
                .await;
            }
            SessionRequest::Set { update, response } => {
                let _ = response.send(self.set_session(update).await);
            }
            SessionRequest::SetOriginAccount {
                account_id,
                response,
            } => {
                let _ = response.send(self.set_origin_account(account_id).await);
            }
            SessionRequest::SetWorkspace {
                workspace,
                cwd,
                tools,
                prompt_builder,
                response,
            } => {
                let _ = response.send(
                    self.set_workspace(workspace, cwd, tools, *prompt_builder)
                        .await,
                );
            }
            SessionRequest::PublishNotification {
                notification,
                response,
            } => {
                let _ = response.send(self.publish_notification(notification).await);
            }
            SessionRequest::RespondPermission {
                origin: responder,
                request_id,
                decision,
                response,
            } => {
                let _ = response.send(
                    self.respond_permission(responder, request_id, decision)
                        .await,
                );
            }
            SessionRequest::AnswerQuestionnaire {
                origin,
                questionnaire_id,
                reply,
                response,
            } => {
                let _ = response.send(
                    self.answer_questionnaire(origin, questionnaire_id, reply)
                        .await,
                );
            }
            SessionRequest::Unload { response } => {
                return self.unload(response).await;
            }
        }
        ActorControl::Continue
    }

    async fn accept_contact(
        &mut self,
        mut send: crate::a2a::ContactSend,
    ) -> Result<PromptAccepted, SessionServiceError> {
        send.turn_id = self
            .active
            .as_ref()
            .map(|a| a.id.clone())
            .unwrap_or(send.turn_id);
        send.cancelling = matches!(self.phase, RuntimePhase::Cancelling | RuntimePhase::Closing);
        let send_id = send.send_id.clone();
        let explicit_resume = send.explicit_resume;
        let (receipt, message) = self.repository.accept_for_delivery(send).await?;
        if let Some(message) = message
            && let Err(error) = self.deliver_inbox(message).await
        {
            self.repository
                .update_contacts(crate::a2a::ContactUpdate::Block(send_id, error.to_string()))
                .await?;
            if explicit_resume {
                return Err(error);
            }
        }
        Ok(receipt)
    }

    async fn deliver_inbox(
        &mut self,
        message: crate::a2a::InboxMessage,
    ) -> Result<(), SessionServiceError> {
        if self.inbox_in_flight.contains(&message.send_id) {
            return Ok(());
        }
        let Some(state) = self
            .repository
            .delivery_state(&self.record.info.id, &message.send_id)
            .await?
        else {
            return Ok(());
        };
        let id = message.send_id.clone();
        if self.active.is_none() && !message.explicit_resume {
            let now = crate::a2a::now_ms();
            state
                .check_wake(&self.record.info.id, now)
                .map_err(SessionServiceError::WakeBudgetExhausted)?;
            self.repository
                .update_contacts(crate::a2a::ContactUpdate::Wake(
                    self.record.info.id.clone(),
                    now,
                ))
                .await?;
        }
        self.prompt(PromptInput::Inbox(message)).await?;
        self.inbox_in_flight.insert(id);
        Ok(())
    }

    pub(super) async fn prompt(
        &mut self,
        input: PromptInput,
    ) -> Result<PromptReceipt, SessionServiceError> {
        let received_at = tokio::time::Instant::now();
        if self.phase == RuntimePhase::Closing {
            return Err(SessionServiceError::SessionClosed(
                self.record.info.id.clone(),
            ));
        }
        if self.phase == RuntimePhase::Cancelling {
            return Err(SessionServiceError::PromptCancelled(
                self.record.info.id.clone(),
            ));
        }
        // Resume is an empty internal prompt. Check atomically inside the actor,
        // before any context, expiry, or steering changes (including cancellation).
        if matches!(&input, PromptInput::Internal { content } if content.is_empty())
            && let Some(active) = &self.active
        {
            return Ok(PromptReceipt {
                turn_id: active.id.clone(),
                message_id: None,
                before_step: None,
            });
        }
        // Both local resume and an explicit request from another agent
        // continue the existing turn, including its step counter and budget.
        let local_resume =
            matches!(&input, PromptInput::Internal { content } if content.is_empty());
        let resuming = local_resume || matches!(&input, PromptInput::Inbox(m) if m.explicit_resume);
        let user_steer = matches!(&input, PromptInput::User { relay: None, .. });
        let inbox = match &input {
            PromptInput::Inbox(message) => Some(message.clone()),
            _ => None,
        };
        let (content, is_user, origin, source, relay) = match input {
            PromptInput::Inbox(message) => (
                message.content,
                true,
                Some(message.origin),
                Some(UserMessageSource::Session),
                Some(message.relay),
            ),
            PromptInput::User {
                origin,
                content,
                relay,
            } => (
                content,
                true,
                Some(origin),
                relay.as_ref().map(|_| UserMessageSource::Session),
                relay,
            ),
            PromptInput::Internal { content } => (content, false, None, None, None),
            PromptInput::QuestionnaireReply { origin, content } => (
                content,
                true,
                Some(origin),
                Some(UserMessageSource::Questionnaire),
                None,
            ),
        };
        // The event and every preview keep the bare text; only the model
        // context gets the sender id in front of a relayed message.
        let model_content = relay
            .as_ref()
            .filter(|_| is_user)
            .map(|relay| relay.model_content(&content));
        if content.contains_images() {
            let supported = self
                .model
                .supports_image_input(&self.record.llm.model)
                .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))?;
            if !supported {
                return Err(SessionServiceError::InvalidConfig(format!(
                    "model {} does not support image input",
                    self.record.llm.model
                )));
            }
        }
        if self.active_compaction.is_some() {
            return Err(SessionServiceError::SessionBusy(
                self.record.info.id.clone(),
            ));
        }
        if is_user {
            self.background_terminal_wake_count = 0;
        }

        let previous_usage = self.usage_snapshot();
        let turn_id = self.active.as_ref().map(|active| active.id.clone());
        if let Some(turn_id) = turn_id {
            if let Some(message) = &inbox {
                self.repository
                    .update_contacts(crate::a2a::ContactUpdate::Bind(
                        message.send_id.clone(),
                        turn_id.clone(),
                    ))
                    .await?;
            }
            let message_id = inbox
                .as_ref()
                .map(|m| m.receipt.message_id.clone())
                .or_else(|| is_user.then(MessageId::new));
            // A prompt submitted before the running step produced anything
            // belongs in front of it; after it started answering, the prompt
            // steers into the next step instead.
            let before_step = self.active.as_ref().map(|active| {
                let produced =
                    !active.partial_message.is_empty() || !active.partial_reasoning.is_empty();
                active.step_id + u64::from(produced)
            });
            let pending_content = model_content.unwrap_or_else(|| content.clone());
            let already_recorded = if let Some(message) = &inbox {
                self.repository
                    .find_user_prompt(&self.record.info.id, &message.receipt.message_id)
                    .await?
                    .is_some()
            } else {
                false
            };
            if !already_recorded
                && let (Some(origin), Some(message_id)) = (origin, message_id.clone())
            {
                self.record_event(SessionEventPayload::UserPromptSubmitted {
                    message_id: message_id.clone(),
                    turn_id: turn_id.clone(),
                    origin,
                    content: content.clone(),
                    source,
                    relay: relay.clone(),
                    before_step,
                })
                .await?;
            }
            if is_user {
                self.record.info.last_user_preview = nonempty_preview(&content_preview(&content));
                self.record.touch();
                self.repository.save_header(&self.record).await?;
            }
            let pending = if is_user {
                PendingContextMessage::User(pending_content)
            } else {
                PendingContextMessage::Internal(content)
            };
            self.active
                .as_ref()
                .expect("active prompt has a turn")
                .steer
                .send(SteerMessage {
                    message: pending,
                    inbox_id: inbox.as_ref().map(|m| m.send_id.clone()),
                    inbox_round_id: inbox.as_ref().map(|m| m.round_id.clone()),
                    user_received_at: user_steer.then_some(received_at),
                    background_terminal: None,
                })
                .map_err(|_| SessionServiceError::SessionClosed(self.record.info.id.clone()))?;
            return Ok(PromptReceipt {
                turn_id,
                message_id,
                before_step,
            });
        }

        self.ensure_context().await?;
        let resume_target = resuming.then(|| self.resume_target()).flatten();
        if local_resume && resume_target.is_none() {
            return Err(SessionServiceError::InvalidConfig(
                "no previous turn to resume".into(),
            ));
        }
        let (turn_id, start_step) = match &resume_target {
            Some((turn, step)) => (turn.clone(), *step),
            None => (
                inbox
                    .as_ref()
                    .map(|m| m.delivery_turn.clone())
                    .unwrap_or_else(TurnId::new),
                1,
            ),
        };
        if resume_target.is_none() {
            self.record.info.turn_count = self.record.info.turn_count.saturating_add(1);
        }
        if is_user {
            self.record.info.last_user_preview = nonempty_preview(&content_preview(&content));
        }
        self.record.info.last_answer_preview = None;
        let message_id = inbox
            .as_ref()
            .map(|m| m.receipt.message_id.clone())
            .or_else(|| is_user.then(MessageId::new));
        let repaired_title = is_user
            .then(|| {
                self.record
                    .info
                    .title
                    .trim()
                    .is_empty()
                    .then(|| title_from_user_content(&content))
                    .flatten()
            })
            .flatten();
        if let Some(title) = &repaired_title {
            self.record.set_automatic_title(title.clone());
            if self.record.info.parent_session_id.is_none() {
                self.collab.update_root_title(&self.record.info.id, title);
            }
        }
        let title_generation = if is_user
            && repaired_title.is_none()
            && self.record.auto_title_pending
            && self.title_cancellation.is_none()
        {
            title_source(&content).map(|source| (source, self.record.info.title.clone()))
        } else {
            None
        };
        let mut context =
            ContextManager::new(self.context.as_ref().expect("active context").clone());
        // A loaded, empty session can be configured before its first prompt.
        if context.context().persistent_prefix() != self.record.info.persistent
            && !crate::persistent::has_history(context.context())
        {
            let builder =
                crate::persistent::builder(&self.prompt_builder, self.record.info.persistent);
            context.replace_system_prompt(builder.rebuild().map_err(anyhow::Error::from)?);
        }
        if is_user {
            context.append_user(model_content.unwrap_or_else(|| content.clone()));
        } else if !content.is_empty() {
            context.append_internal(MessageKind::Runtime, content.clone());
        }
        context.refresh_usage(self.tools.schemas());
        let mut updated = SessionRecord::from_header(self.record.clone(), context.into_context());
        updated.touch();
        let mut initial_events = Vec::new();
        let before_step = Some(if resume_target.is_some() {
            start_step
        } else {
            0
        });
        let already_recorded = if let Some(message) = &inbox {
            self.repository
                .find_user_prompt(&self.record.info.id, &message.receipt.message_id)
                .await?
                .is_some()
        } else {
            false
        };
        if !already_recorded && let (Some(origin), Some(message_id)) = (origin, message_id.clone())
        {
            initial_events.push(ClientTranscriptEvent::new(
                SessionEventPayload::UserPromptSubmitted {
                    message_id,
                    turn_id: turn_id.clone(),
                    origin,
                    content: content.clone(),
                    source,
                    relay,
                    before_step,
                },
            ));
        }
        if let Some(title) = &repaired_title {
            initial_events.push(ClientTranscriptEvent::new(
                SessionEventPayload::TitleChanged {
                    title: title.clone(),
                    updated_at_ms: updated.info.updated_at_ms,
                },
            ));
        }
        if resume_target.is_none() {
            initial_events.push(ClientTranscriptEvent::new(
                SessionEventPayload::TurnStarted {
                    turn_id: turn_id.clone(),
                },
            ));
        }
        let consumed: Vec<String> = inbox
            .as_ref()
            .map(|m| m.send_id.clone())
            .into_iter()
            .collect();
        let seq = self
            .repository
            .commit_inbox(&updated, &initial_events, &consumed)
            .await?;
        self.adopt_record(updated);
        // Publish the transcript now. launch_turn announces the list change
        // only once the new active turn is visible in the runtime summary.
        self.events.committed(&self.record.info.id, seq, false);
        for event in initial_events {
            self.retain_event(event);
        }
        if let Some((source, original_title)) = title_generation {
            let auxiliary = self
                .auxiliary
                .read()
                .expect("auxiliary models lock poisoned");
            if auxiliary.title_generation_enabled {
                let selection = auxiliary.title_selection(
                    ModelSelection {
                        model: self.record.llm.model.clone(),
                        reasoning: self.record.llm.reasoning.clone(),
                    },
                    self.model.as_ref(),
                );
                self.title_cancellation = Some(spawn_title_generation(
                    self.model.clone(),
                    selection,
                    self.actor_tx.clone(),
                    source,
                    original_title,
                ));
            }
        }
        if self.usage_snapshot() != previous_usage {
            self.emit_usage_changed().await;
        }
        self.launch_turn(turn_id.clone(), start_step);
        Ok(PromptReceipt {
            turn_id,
            message_id,
            before_step,
        })
    }

    pub(super) fn launch_turn(&mut self, turn_id: TurnId, start_step: u64) {
        let cancellation = CancellationToken::new();
        let (steer_tx, steer_rx) = mpsc::unbounded_channel();
        self.active = Some(ActiveTurnState {
            id: turn_id.clone(),
            cancellation: cancellation.clone(),
            partial_message: String::new(),
            partial_reasoning: String::new(),
            last_turn_answer: String::new(),
            step_id: start_step.max(1),
            step_revision: 0,
            message_id: MessageId::new(),
            thought_message_id: MessageId::new(),
            tools: Vec::new(),
            compaction_started: None,
            steer: steer_tx,
        });
        self.set_phase(RuntimePhase::Running);
        self.events.notify_changed(&self.record.info.id);
        let selection = ModelSelection {
            model: self.record.llm.model.clone(),
            reasoning: self.record.llm.reasoning.clone(),
        };
        let profile_root = self.prompt_builder.profile_root().to_path_buf();
        let hook_ctx = dwo_hooks::HookExecutionContext {
            profile_root: profile_root.clone(),
            cwd: self.record.info.cwd.clone(),
            session_id: self.record.info.id.to_string(),
        };
        let hooks = crate::hooks::build_turn_hook_engine(
            profile_root,
            self.model.clone(),
            selection,
            Arc::clone(self.tools.policy()),
            Arc::clone(self.tools.file_edit()),
            cancellation.clone(),
        );
        let parent_session_id = self
            .record
            .info
            .parent_session_id
            .as_ref()
            .map(ToString::to_string);
        let permission =
            PermissionRequester::new(turn_id.clone(), cancellation.clone(), self.actor_tx.clone())
                .with_hooks(
                    Arc::clone(&hooks),
                    hook_ctx.clone(),
                    parent_session_id.clone(),
                );
        let (async_hook_tx, async_hook_rx) = mpsc::unbounded_channel();
        let context = self.context.as_ref().expect("active context");
        let persistent =
            crate::persistent::PersistentTurn::start(context, turn_id.as_str(), chrono::Utc::now());
        let turn = TurnExecution {
            session_id: self.record.info.id.clone(),
            session_title: self.record.info.title.clone(),
            cache_key_seed: self.record.info.cache_key_seed.clone(),
            is_root: self.record.info.parent_session_id.is_none(),
            parent_session_id,
            service: self.service.clone(),
            turn_id,
            context: ContextManager::new(context.clone()),
            prompt_builder: self.prompt_builder.clone(),
            persistent,
            model: self.model.clone(),
            auxiliary: Arc::clone(&self.auxiliary),
            usage_tracker: crate::usage_tracker::UsageTracker::new(Arc::clone(&self.repository)),
            tools: self.tools.clone(),
            config: self.config_tx.subscribe(),
            permission,
            hooks,
            hook_ctx,
            stop_hook_continuations: 0,
            async_hook_tx,
            async_hook_rx,
            cancellation,
            steer: steer_rx,
            consumed_inbox: Vec::new(),
            consumed_terminal_exits: Vec::new(),
            actor: self.actor_tx.clone(),
            event_budget: self.event_budget.clone(),
            background_compaction: None,
            background_compaction_backoff: None,
            pending_compaction_trigger: None,
        };
        tokio::spawn(turn::run(turn));
    }

    /// Most recent turn and the step that follows its last answer.
    fn resume_target(&self) -> Option<(TurnId, u64)> {
        let turn = self
            .transcript
            .iter()
            .rev()
            .find_map(|event| event.payload.turn_id().cloned())?;
        let step = self
            .transcript
            .iter()
            .filter(|event| event.payload.turn_id() == Some(&turn))
            .filter_map(|event| match &event.payload {
                SessionEventPayload::AssistantCompleted { step_id, .. }
                | SessionEventPayload::AssistantInterrupted { step_id, .. } => *step_id,
                _ => None,
            })
            .max()
            .map_or(0, |step| step + 1);
        Some((turn, step.max(1)))
    }

    async fn edit_prompt(
        &mut self,
        origin: EndpointId,
        turn_id: TurnId,
        message_id: MessageId,
        content: MessageContent,
        before_step: Option<u64>,
        start_step: u64,
    ) -> Result<PromptReceipt, SessionServiceError> {
        if self.phase == RuntimePhase::Closing {
            return Err(SessionServiceError::SessionClosed(
                self.record.info.id.clone(),
            ));
        }
        if self.active.is_some() || self.active_compaction.is_some() {
            return Err(SessionServiceError::SessionBusy(
                self.record.info.id.clone(),
            ));
        }
        if content.contains_images() {
            let supported = self
                .model
                .supports_image_input(&self.record.llm.model)
                .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))?;
            if !supported {
                return Err(SessionServiceError::InvalidConfig(format!(
                    "model {} does not support image input",
                    self.record.llm.model
                )));
            }
        }

        self.ensure_context().await?;
        self.background_terminal_wake_count = 0;
        let mut context =
            ContextManager::new(self.context.as_ref().expect("active context").clone());
        context.append_user(content.clone());
        context.refresh_usage(self.tools.schemas());
        let mut updated = SessionRecord::from_header(self.record.clone(), context.into_context());
        updated.info.last_user_preview = nonempty_preview(&content_preview(&content));
        updated.info.last_answer_preview = None;
        updated.info.last_turn_status = None;
        updated.info.last_turn_finished_at_ms = None;
        updated.touch();
        let event = ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
            message_id: message_id.clone(),
            turn_id: turn_id.clone(),
            origin,
            content,
            source: None,
            relay: None,
            before_step,
        });
        let seq = self
            .repository
            .commit(&updated, std::slice::from_ref(&event))
            .await?;
        self.adopt_record(updated);
        self.events.committed(&self.record.info.id, seq, false);
        self.retain_event(event);
        self.launch_turn(turn_id.clone(), start_step);
        Ok(PromptReceipt {
            turn_id,
            message_id: Some(message_id),
            before_step,
        })
    }

    async fn answer_questionnaire(
        &mut self,
        origin: EndpointId,
        questionnaire_id: Option<String>,
        reply: QuestionnaireReply,
    ) -> Result<QuestionnaireReceipt, SessionServiceError> {
        let Some(pending) = self.record.pending_questionnaire.clone() else {
            return Err(SessionServiceError::QuestionnaireNotPending);
        };
        if let Some(expected) = questionnaire_id
            && expected != pending.id.as_str()
        {
            return Err(SessionServiceError::QuestionnaireNotPending);
        }
        let content = match reply {
            QuestionnaireReply::Answers { answers } => {
                questionnaire_reply_text(&pending.questions, &answers)
                    .map_err(SessionServiceError::QuestionnaireRejected)?
            }
            QuestionnaireReply::Text { text } => questionnaire_free_text(&pending.questions, &text)
                .map_err(SessionServiceError::QuestionnaireRejected)?,
            QuestionnaireReply::Skip => "用户跳过了问卷。".to_string(),
        };
        self.record.pending_questionnaire = None;
        let receipt = match self
            .prompt(PromptInput::QuestionnaireReply {
                origin,
                content: MessageContent::text(content),
            })
            .await
        {
            Ok(receipt) => receipt,
            Err(error) => {
                self.record.pending_questionnaire = Some(pending);
                return Err(error);
            }
        };
        let mut updated = self.record.clone();
        updated.touch();
        if let Err(error) = self.repository.save_header(&updated).await {
            self.record.pending_questionnaire = Some(pending);
            return Err(error.into());
        }
        self.record = updated;
        let _ = self
            .record_event(SessionEventPayload::QuestionnaireResolved {
                questionnaire_id: pending.id.to_string(),
            })
            .await;
        Ok(QuestionnaireReceipt {
            questionnaire_id: pending.id.to_string(),
            turn_id: receipt.turn_id,
            message_id: receipt.message_id,
        })
    }

    fn cancel(&mut self, expected_turn_id: Option<TurnId>) -> Result<(), SessionServiceError> {
        if let Some(active) = &self.active {
            if let Some(expected) = expected_turn_id
                && expected != active.id
            {
                return Err(SessionServiceError::TurnNotActive(expected));
            }
            active.cancellation.cancel();
            let tools = self.tools.clone();
            tokio::spawn(async move { tools.shutdown().await });
        } else if let Some(active) = &self.active_compaction {
            // A compaction is session-level work and has no turn id. A stale
            // turn-scoped cancel from the UI must still stop this compaction.
            active.cancellation.cancel();
        } else {
            return Err(SessionServiceError::TurnNotActive(
                expected_turn_id.unwrap_or_default(),
            ));
        }
        self.pending_terminal_exits.clear();
        self.permission.reject("turn cancelled");
        self.set_phase(RuntimePhase::Cancelling);
        Ok(())
    }

    /// Stop one terminal owned by this actor without touching the session
    /// turn. The `TerminalManager` is per session, so an id from any other
    /// session is rejected before the process is signalled.
    async fn kill_terminal(
        &mut self,
        terminal_id: TerminalId,
    ) -> Result<TerminalSnapshot, SessionServiceError> {
        let terminals = self.tools.terminals();
        if !terminals.contains(&terminal_id).await {
            return Err(SessionServiceError::TerminalNotFound(
                terminal_id.to_string(),
            ));
        }
        terminals
            .kill(&terminal_id)
            .await
            .map_err(SessionServiceError::Other)
    }

    pub(super) async fn set_session(
        &mut self,
        update: SessionUpdate,
    ) -> Result<(), SessionServiceError> {
        if self.phase == RuntimePhase::Closing {
            return Err(SessionServiceError::SessionClosed(
                self.record.info.id.clone(),
            ));
        }
        let title_changed = update
            .title
            .as_deref()
            .is_some_and(|title| title.trim() != self.record.info.title);
        let config_changed = update.mode.is_some()
            || update.model.is_some()
            || update.reasoning.is_some()
            || update.persistent.is_some();
        let model_changed = update.model.is_some();
        let mut updated = self.record.clone();
        updated.apply_update(&update, self.model.as_ref())?;
        // 配置变更只写 header，不动上下文：按模型归一化在
        // `TurnExecution::begin_step`（以及会话重新加载）时本来就会做。
        // 在这里做等于每换一次模型就把整段历史重写一遍 —— 长会话要几百
        // 毫秒到几秒，而配置本身只是一行元数据。
        self.repository.save_header(&updated).await?;
        self.record = updated;
        if config_changed {
            let config = self.record.config();
            self.config_tx.send_replace(config.clone());
            self.broadcast_event(SessionEventPayload::ConfigChanged { config })
                .await;
        }
        if title_changed {
            if self.record.info.parent_session_id.is_none() {
                self.collab
                    .update_root_title(&self.record.info.id, &self.record.info.title);
            }
            self.broadcast_event(SessionEventPayload::TitleChanged {
                title: self.record.info.title.clone(),
                updated_at_ms: self.record.info.updated_at_ms,
            })
            .await;
        }
        if model_changed {
            self.emit_usage_changed().await;
        }
        if update.regenerate_title == Some(true) {
            self.spawn_title_regeneration().await?;
        }
        Ok(())
    }

    async fn set_origin_account(
        &mut self,
        account_id: Option<String>,
    ) -> Result<(), SessionServiceError> {
        if self.phase == RuntimePhase::Closing {
            return Err(SessionServiceError::SessionClosed(
                self.record.info.id.clone(),
            ));
        }
        if self.record.info.origin_account_id == account_id {
            return Ok(());
        }
        let mut updated = self.record.clone();
        updated.info.origin_account_id = account_id;
        self.repository.save_header(&updated).await?;
        self.record = updated;
        Ok(())
    }

    async fn set_workspace(
        &mut self,
        workspace: SessionWorkspace,
        cwd: std::path::PathBuf,
        tools: Arc<ToolManager>,
        prompt_builder: SystemPromptBuilder,
    ) -> Result<(), SessionServiceError> {
        if self.phase != RuntimePhase::Idle {
            tools.shutdown().await;
            return Err(SessionServiceError::SessionBusy(
                self.record.info.id.clone(),
            ));
        }
        self.ensure_context().await?;
        let old_cwd = self.record.info.cwd.clone();
        let mut context =
            ContextManager::new(self.context.as_ref().expect("active context").clone());
        let prompt = crate::persistent::reload_builder(
            &prompt_builder,
            context.context(),
            self.record.info.persistent,
        )
        .rebuild()
        .map_err(anyhow::Error::from)?;
        context.replace_system_prompt(prompt);
        context.append_internal(
            MessageKind::Runtime,
            format!(
                "Workspace changed from {} to {}.",
                old_cwd.display(),
                cwd.display()
            ),
        );
        context.refresh_usage(tools.schemas());
        let mut updated = self.full_record();
        updated.info.cwd = cwd.clone();
        updated.info.workspace = workspace.clone();
        updated.context = context.into_context();
        updated.touch();
        self.repository.save(&updated).await?;
        self.pending_terminal_exits.clear();
        self.tools.shutdown().await;
        self.adopt_record(updated);
        self.tools = tools;
        self.prompt_builder = prompt_builder;
        self.emit_usage_changed().await;
        self.broadcast_event(SessionEventPayload::WorkspaceChanged { old_cwd, cwd })
            .await;
        Ok(())
    }

    async fn publish_notification(
        &mut self,
        notification: SessionNotification,
    ) -> Result<MessageId, SessionServiceError> {
        if self.phase == RuntimePhase::Closing {
            return Err(SessionServiceError::SessionClosed(
                self.record.info.id.clone(),
            ));
        }
        let message_id = MessageId::new();
        self.broadcast_event(SessionEventPayload::Notification {
            message_id: message_id.clone(),
            turn_id: self.active.as_ref().map(|active| active.id.clone()),
            origin: notification.origin,
            category: notification.category,
            level: notification.level,
            text: notification.text,
            data: notification.data,
        })
        .await;
        Ok(message_id)
    }

    async fn respond_permission(
        &mut self,
        responder: EndpointId,
        request_id: String,
        decision: ConfirmationDecision,
    ) -> Result<(), SessionServiceError> {
        let allowed = decision.allowed;
        let reason = decision.reason.clone();
        let resolved = self.permission.respond(&request_id, decision)?;
        self.set_phase(RuntimePhase::Running);
        self.broadcast_event(SessionEventPayload::PermissionResolved {
            turn_id: resolved.turn_id,
            request_id: resolved.request_id,
            responder,
            allowed,
            reason,
        })
        .await;
        Ok(())
    }

    async fn unload(
        &mut self,
        response: oneshot::Sender<Result<(), SessionServiceError>>,
    ) -> ActorControl {
        if self.phase == RuntimePhase::Closing {
            let _ = response.send(Err(SessionServiceError::SessionClosed(
                self.record.info.id.clone(),
            )));
            return ActorControl::Continue;
        }
        self.pending_terminal_exits.clear();
        self.set_phase(RuntimePhase::Closing);
        if let Some(cancellation) = self.title_cancellation.take() {
            cancellation.cancel();
        }
        self.broadcast_event(SessionEventPayload::Closing).await;
        if self.active.is_some() || self.active_compaction.is_some() {
            if let Some(active) = &self.active {
                active.cancellation.cancel();
                self.permission.reject("session closed");
                let tools = self.tools.clone();
                tokio::spawn(async move { tools.shutdown().await });
            }
            if let Some(active) = &self.active_compaction {
                active.cancellation.cancel();
            }
            self.closing_response = Some(response);
            return ActorControl::Continue;
        }
        self.permission.reject("session closed");
        self.tools.shutdown().await;
        let result = self
            .repository
            .save_header(&self.record)
            .await
            .map_err(Into::into);
        let _ = response.send(result);
        ActorControl::Stop
    }

    pub(super) async fn handle_event(&mut self, event: ActorEvent) -> ActorControl {
        match event {
            ActorEvent::Buffered(_, _) => {
                unreachable!("buffered events are unpacked by the actor loop")
            }
            ActorEvent::Turn(event) => {
                match event {
                    TurnUpdate::AssistantDelta { turn_id, delta } => {
                        let step = if let Some(active) =
                            self.active.as_mut().filter(|active| active.id == turn_id)
                        {
                            active.partial_message.push_str(&delta);
                            active.step_revision = active.step_revision.saturating_add(1);
                            Some((
                                active.step_id,
                                active.step_revision,
                                active.message_id.clone(),
                            ))
                        } else {
                            None
                        };
                        if let Some((step_id, revision, message_id)) = step {
                            self.broadcast_event(SessionEventPayload::AssistantDelta {
                                message_id,
                                turn_id,
                                step_id,
                                revision,
                                delta,
                            })
                            .await;
                        }
                    }
                    TurnUpdate::AssistantReasoningDelta { turn_id, delta } => {
                        let step = if let Some(active) =
                            self.active.as_mut().filter(|active| active.id == turn_id)
                        {
                            active.partial_reasoning.push_str(&delta);
                            active.step_revision = active.step_revision.saturating_add(1);
                            Some((
                                active.step_id,
                                active.step_revision,
                                active.thought_message_id.clone(),
                            ))
                        } else {
                            None
                        };
                        if let Some((step_id, revision, message_id)) = step {
                            self.broadcast_event(SessionEventPayload::AssistantReasoningDelta {
                                message_id,
                                turn_id,
                                step_id,
                                revision,
                                delta,
                            })
                            .await;
                        }
                    }
                    TurnUpdate::AssistantInterrupted {
                        turn_id,
                        content,
                        reasoning,
                        error_kind,
                    } => {
                        let accepted = if let Some(active) =
                            self.active.as_mut().filter(|active| active.id == turn_id)
                        {
                            let message_id = active.message_id.clone();
                            let thought_message_id = active.thought_message_id.clone();
                            let step_id = active.step_id;
                            active.partial_message = String::new();
                            active.partial_reasoning = String::new();
                            active.step_id = active.step_id.saturating_add(1);
                            active.step_revision = 0;
                            active.message_id = MessageId::new();
                            active.thought_message_id = MessageId::new();
                            Some((message_id, thought_message_id, step_id))
                        } else {
                            None
                        };
                        if let Some((message_id, thought_message_id, step_id)) = accepted {
                            let _ = self
                                .record_event(SessionEventPayload::AssistantInterrupted {
                                    message_id,
                                    thought_message_id,
                                    turn_id,
                                    content,
                                    reasoning,
                                    error_kind,
                                    step_id: Some(step_id),
                                })
                                .await;
                        }
                    }
                    TurnUpdate::Notification {
                        turn_id,
                        message_id,
                        category,
                        level,
                        text,
                        data,
                    } => {
                        let notice = SessionEventPayload::Notification {
                            message_id: message_id.unwrap_or_default(),
                            turn_id: Some(turn_id),
                            origin: None,
                            category,
                            level,
                            text,
                            data,
                        };
                        self.observe_compaction(&notice);
                        self.broadcast_event(notice).await;
                    }
                    TurnUpdate::ToolChanged {
                        turn_id,
                        call,
                        during_model_response,
                    } => {
                        let payload = self
                            .active
                            .as_mut()
                            .filter(|active| active.id == turn_id)
                            .and_then(|active| {
                                // A streamed call belongs to the active step.
                                // Execution updates and hosted replays follow
                                // the checkpoint, which advances the step ID.
                                let step = if during_model_response {
                                    active.step_id
                                } else {
                                    active.step_id.saturating_sub(1)
                                };
                                project_tool_call(&mut active.tools, &turn_id, step, call)
                            });
                        if let Some(payload) = payload {
                            self.broadcast_event(payload).await;
                        }
                    }
                    TurnUpdate::ToolCallsInterrupted { turn_id, status } => {
                        let calls = self
                            .active
                            .as_mut()
                            .filter(|active| active.id == turn_id)
                            .map(|active| std::mem::take(&mut active.tools))
                            .unwrap_or_default();
                        for (step, mut call) in calls {
                            if terminal_tool_status(&call.status) {
                                continue;
                            }
                            call.status = status.to_string();
                            let _ = self
                                .record_event(SessionEventPayload::ToolUpdated {
                                    turn_id: turn_id.clone(),
                                    call,
                                    step_id: Some(step),
                                })
                                .await;
                        }
                    }
                    TurnUpdate::ToolCompleted { turn_id, result } => {
                        let accepted = if let Some(active) =
                            self.active.as_mut().filter(|active| active.id == turn_id)
                        {
                            active
                                .tools
                                .retain(|(_, call)| call.tool_call_id != result.tool_call_id);
                            Some(active.step_id.saturating_sub(1))
                        } else {
                            None
                        };
                        if let Some(step) = accepted {
                            let _ = self
                                .record_event(SessionEventPayload::ToolCompleted {
                                    turn_id,
                                    result,
                                    step_id: Some(step),
                                })
                                .await;
                        }
                    }
                    TurnUpdate::ToolTelemetry { turn_id, event } => {
                        // A terminal is reachable from its open until its exit
                        // is observed; replay uses this set to separate live
                        // terminals from ones lost with a previous process.
                        match &event {
                            dwo_tools::ToolEvent::TerminalOpened { terminal_id, .. } => {
                                self.live_terminals.insert(terminal_id.clone());
                            }
                            dwo_tools::ToolEvent::TerminalExited { terminal_id, .. } => {
                                self.live_terminals.remove(terminal_id);
                            }
                            _ => {}
                        }
                        // Retain even without subscribers or an active model turn.
                        // This also survives a transcript persistence failure.
                        self.terminal_views.observe(&event);
                        match event {
                            dwo_tools::ToolEvent::TerminalOpened {
                                tool_call_id,
                                terminal_id,
                                summary,
                                command,
                                cwd,
                            } => {
                                let _ = self
                                    .record_event(SessionEventPayload::TerminalOpened {
                                        turn_id,
                                        tool_call_id,
                                        terminal_id,
                                        summary: (!summary.trim().is_empty()).then_some(summary),
                                        command,
                                        cwd,
                                    })
                                    .await;
                            }
                            dwo_tools::ToolEvent::TerminalOutput { terminal_id, data } => {
                                self.broadcast_event(SessionEventPayload::TerminalOutput {
                                    turn_id,
                                    terminal_id,
                                    data,
                                })
                                .await;
                            }
                            dwo_tools::ToolEvent::TerminalExited {
                                terminal_id,
                                exit_code,
                                status,
                            } => {
                                self.last_activity_ms
                                    .store(current_time_ms(), Ordering::Release);
                                let (output, dropped_bytes) =
                                    self.terminal_views.output(&terminal_id).unwrap_or_default();
                                let _ = self
                                    .record_event(SessionEventPayload::TerminalExited {
                                        turn_id,
                                        terminal_id,
                                        exit_code,
                                        status,
                                        output,
                                        dropped_bytes,
                                    })
                                    .await;
                            }
                            dwo_tools::ToolEvent::BackgroundTerminalExited {
                                terminal_id,
                                summary,
                                command,
                                exit_code,
                                status,
                                timed_out,
                                output,
                                ..
                            } => {
                                self.handle_background_terminal_exited(BackgroundTerminalExit {
                                    terminal_id,
                                    summary,
                                    command,
                                    exit_code,
                                    status,
                                    timed_out,
                                    output,
                                })
                                .await;
                            }
                            dwo_tools::ToolEvent::FileRead { tool_call_id, path } => {
                                let _ = self
                                    .record_event(SessionEventPayload::FileRead {
                                        turn_id,
                                        tool_call_id,
                                        path,
                                    })
                                    .await;
                            }
                            dwo_tools::ToolEvent::FileChanged {
                                tool_call_id,
                                changes,
                                patch,
                            } => {
                                let _ = self
                                    .record_event(SessionEventPayload::FileChanged {
                                        turn_id,
                                        tool_call_id,
                                        changes: changes
                                            .into_iter()
                                            .map(|change| FileChange {
                                                path: change.path,
                                                kind: change.kind.to_string(),
                                                moved_to: change.moved_to,
                                                added_lines: change.added_lines,
                                                removed_lines: change.removed_lines,
                                            })
                                            .collect(),
                                        patch,
                                    })
                                    .await;
                            }
                        }
                    }
                    TurnUpdate::Finished {
                        turn_id,
                        outcome,
                        unconsumed_terminal_exits,
                    } => {
                        if self
                            .active
                            .as_ref()
                            .is_none_or(|active| active.id != turn_id)
                        {
                            return ActorControl::Continue;
                        }
                        if matches!(outcome, TurnOutcome::Completed) {
                            self.pending_terminal_exits
                                .extend(unconsumed_terminal_exits);
                        } else {
                            self.pending_terminal_exits.clear();
                        }
                        let finished = match self.finish_turn(&turn_id, &outcome).await {
                            Ok(()) => true,
                            Err(error) => {
                                self.event_write_failed(&error);
                                self.pending_finish = Some((turn_id, outcome.clone()));
                                false
                            }
                        };
                        if let Some(response) = self.closing_response.take() {
                            self.pending_terminal_exits.clear();
                            self.set_phase(RuntimePhase::Closing);
                            self.tools.shutdown().await;
                            let result = self
                                .repository
                                .save_header(&self.record)
                                .await
                                .map_err(Into::into);
                            let _ = response.send(result);
                            return ActorControl::Stop;
                        }
                        if finished && matches!(outcome, TurnOutcome::Completed) {
                            self.drain_pending_terminal_exits().await;
                        }
                    }
                }
                return ActorControl::Continue;
            }
            ActorEvent::TitleGenerated {
                original_title,
                model,
                result,
            } => {
                self.apply_generated_title(&original_title, &model, result)
                    .await;
            }
            ActorEvent::PersistContext {
                context,
                consumed_inbox,
                consumed_terminal_exits,
                completion,
                compaction_trigger,
                completed,
            } => {
                if consumed_inbox.is_empty()
                    && consumed_terminal_exits.is_empty()
                    && completion.is_none()
                    && self.context.as_ref() == Some(context.as_ref())
                {
                    let _ = completed.send(Ok(()));
                    return ActorControl::Continue;
                }
                let result = self
                    .persist_context(
                        *context,
                        completion,
                        &consumed_inbox,
                        consumed_terminal_exits,
                        compaction_trigger,
                    )
                    .await;
                let _ = completed.send(result);
            }
            ActorEvent::GenUiPage {
                turn_id,
                request,
                completed,
            } => {
                let result = if self
                    .active
                    .as_ref()
                    .is_none_or(|active| active.id != turn_id)
                    || self.record.info.parent_session_id.is_some()
                {
                    Err("Genui requires an active root turn".to_string())
                } else {
                    self.repository
                        .genui_tool(&self.record.info.id, request)
                        .await
                        .map_err(|error| error.to_string())
                };
                let _ = completed.send(result);
            }
            ActorEvent::Todo {
                turn_id,
                request,
                completed,
            } => {
                let result = if self
                    .active
                    .as_ref()
                    .is_none_or(|active| active.id != turn_id)
                {
                    Err("turn is no longer active".to_string())
                } else if request.action == TodoAction::Get {
                    Ok(todo_response(
                        false,
                        false,
                        self.record
                            .current_plan
                            .as_ref()
                            .map(|plan| plan.entries.clone())
                            .unwrap_or_default(),
                    ))
                } else {
                    let (plan, cleared) = if request.entries.is_empty() {
                        (
                            self.record
                                .current_plan
                                .as_ref()
                                .map(ExecutionPlan::terminalized)
                                .unwrap_or_else(|| ExecutionPlan::new(Vec::new())),
                            true,
                        )
                    } else if self
                        .record
                        .current_plan
                        .as_ref()
                        .is_some_and(|plan| plan.entries == request.entries)
                    {
                        let _ = completed.send(Ok(todo_response(false, false, request.entries)));
                        return ActorControl::Continue;
                    } else {
                        let mut plan = self
                            .record
                            .current_plan
                            .clone()
                            .unwrap_or_else(|| ExecutionPlan::new(request.entries.clone()));
                        plan.entries = request.entries;
                        let cleared = plan.is_finished();
                        (plan, cleared)
                    };
                    let mut updated = self.record.clone();
                    updated.current_plan = (!cleared).then_some(plan.clone());
                    updated.touch();
                    match self.repository.save_header(&updated).await {
                        Ok(()) => {
                            self.record = updated;
                            // The header owns the current plan. Notify live readers without
                            // appending another copy of the list to the transcript.
                            self.broadcast_event(SessionEventPayload::PlanUpdated {
                                turn_id,
                                plan: plan.clone(),
                                cleared,
                            })
                            .await;
                            Ok(todo_response(true, cleared, plan.entries))
                        }
                        Err(error) => Err(format!("persist plan: {error:#}")),
                    }
                };
                let _ = completed.send(result);
            }
            ActorEvent::CheckUnsettledA2a { turn_id, completed } => {
                let ids = if self
                    .active
                    .as_ref()
                    .is_some_and(|active| active.id == turn_id)
                    && self.record.info.parent_session_id.is_none()
                    && self.record.pending_questionnaire.is_none()
                {
                    match self
                        .repository
                        .unreminded_contacts(&self.record.info.id)
                        .await
                    {
                        Ok(pairs) => {
                            if !pairs.is_empty() {
                                let round_ids =
                                    pairs.iter().map(|(round_id, _)| round_id.clone()).collect();
                                let _ = self
                                    .repository
                                    .update_contacts(
                                        crate::a2a::ContactUpdate::MarkStopHookReminded(round_ids),
                                    )
                                    .await;
                            }
                            pairs
                        }
                        Err(_) => Vec::new(),
                    }
                } else {
                    Vec::new()
                };
                let _ = completed.send(ids);
            }
            ActorEvent::CompactionFinished {
                compaction_id,
                result,
            } => return self.apply_compaction_result(compaction_id, *result).await,
            ActorEvent::PermissionRequested(request) => {
                self.handle_permission_request(request).await;
            }
        }
        ActorControl::Continue
    }

    async fn handle_permission_request(&mut self, request: PermissionRequestEnvelope) {
        if self
            .active
            .as_ref()
            .is_none_or(|active| active.id != request.turn_id)
        {
            request.reject("turn is no longer active");
            return;
        }
        let turn_id = request.turn_id.clone();
        let permission = request.permission.clone();
        self.permission.register(request);
        self.set_phase(RuntimePhase::WaitingPermission);
        self.broadcast_event(SessionEventPayload::PermissionRequested {
            turn_id,
            permission,
        })
        .await;
    }
}
