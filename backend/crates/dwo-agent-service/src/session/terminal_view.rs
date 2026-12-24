use std::collections::VecDeque;

use crate::events::TerminalView;

const TERMINAL_VIEW_BYTES: usize = 64 * 1024;
const TERMINAL_VIEWS_TOTAL_BYTES: usize = 256 * 1024;
const TERMINAL_VIEW_COUNT: usize = 16;
const TERMINAL_VIEW_METADATA_BYTES: usize = 16 * 1024;
const TERMINAL_VIEWS_METADATA_BYTES: usize = 64 * 1024;

/// Owned exclusively by the actor, so retention and subscription use the same
/// ordering. Reading TerminalManager here would race queued telemetry and could
/// include bytes newer than snapshot.seq (and its accessor renders lossy text).
#[derive(Default)]
pub(super) struct TerminalViewCache {
    // Least recently updated first. Keep metadata even when its bytes are trimmed.
    views: VecDeque<CachedTerminalView>,
}

struct CachedTerminalView {
    terminal_id: String,
    tool_call_id: String,
    summary: Option<String>,
    command: String,
    cwd: std::path::PathBuf,
    output: VecDeque<u8>,
    dropped_bytes: u64,
    status: String,
    exit_code: Option<i32>,
}

impl TerminalViewCache {
    pub(super) fn observe(&mut self, event: &dwo_tools::ToolEvent) {
        use dwo_tools::ToolEvent;
        match event {
            ToolEvent::TerminalOpened {
                tool_call_id,
                terminal_id,
                summary,
                command,
                cwd,
            } => {
                if self
                    .views
                    .iter()
                    .any(|view| view.terminal_id == *terminal_id)
                {
                    return;
                }
                let summary_opt = (!summary.trim().is_empty()).then(|| summary.clone());
                // Bound metadata too; opaque IDs and paths must not be truncated.
                // Oversized entries remain available through transcript fallback.
                let metadata_bytes = terminal_id
                    .len()
                    .saturating_add(tool_call_id.len())
                    .saturating_add(summary_opt.as_ref().map_or(0, String::len))
                    .saturating_add(command.len())
                    .saturating_add(cwd.as_os_str().len());
                if metadata_bytes > TERMINAL_VIEW_METADATA_BYTES {
                    return;
                }
                while self.views.len() >= TERMINAL_VIEW_COUNT
                    || self
                        .views
                        .iter()
                        .map(|view| {
                            view.terminal_id.len()
                                + view.tool_call_id.len()
                                + view.summary.as_ref().map_or(0, String::len)
                                + view.command.len()
                                + view.cwd.as_os_str().len()
                        })
                        .sum::<usize>()
                        + metadata_bytes
                        > TERMINAL_VIEWS_METADATA_BYTES
                {
                    let index = self
                        .views
                        .iter()
                        .position(|view| view.status != "running")
                        .unwrap_or(0);
                    self.views.remove(index);
                }
                self.views.push_back(CachedTerminalView {
                    terminal_id: terminal_id.clone(),
                    tool_call_id: tool_call_id.clone(),
                    summary: summary_opt,
                    command: command.clone(),
                    cwd: cwd.clone(),
                    output: VecDeque::new(),
                    dropped_bytes: 0,
                    status: "running".into(),
                    exit_code: None,
                });
            }
            ToolEvent::TerminalOutput { terminal_id, data } => {
                let Some(index) = self
                    .views
                    .iter()
                    .position(|view| view.terminal_id == *terminal_id)
                else {
                    return;
                };
                let mut view = self.views.remove(index).expect("located terminal view");
                // Trim before extending: a single oversized chunk must not allocate
                // beyond the per-terminal budget. Do not align or decode UTF-8/ANSI.
                let incoming = data.len().min(TERMINAL_VIEW_BYTES);
                let remove = (view.output.len() + incoming).saturating_sub(TERMINAL_VIEW_BYTES);
                Self::trim(&mut view, remove);
                view.dropped_bytes = view
                    .dropped_bytes
                    .saturating_add((data.len() - incoming) as u64);
                view.output.extend(&data[data.len() - incoming..]);
                self.views.push_back(view);
                let mut excess = self
                    .views
                    .iter()
                    .map(|view| view.output.len())
                    .sum::<usize>()
                    .saturating_sub(TERMINAL_VIEWS_TOTAL_BYTES);
                for view in &mut self.views {
                    if excess == 0 {
                        break;
                    }
                    let remove = excess.min(view.output.len());
                    Self::trim(view, remove);
                    view.output.shrink_to_fit();
                    excess -= remove;
                }
            }
            ToolEvent::TerminalExited {
                terminal_id,
                exit_code,
                status,
            } => {
                if let Some(index) = self
                    .views
                    .iter()
                    .position(|view| view.terminal_id == *terminal_id)
                {
                    let mut view = self.views.remove(index).expect("located terminal view");
                    view.exit_code = *exit_code;
                    view.status = status.chars().take(64).collect();
                    view.output.shrink_to_fit();
                    self.views.push_back(view);
                }
            }
            _ => {}
        }
    }

    fn trim(view: &mut CachedTerminalView, count: usize) {
        view.output.drain(..count);
        view.dropped_bytes = view.dropped_bytes.saturating_add(count as u64);
    }

    pub(super) fn snapshot(&self) -> Vec<TerminalView> {
        self.views
            .iter()
            .map(|view| TerminalView {
                terminal_id: view.terminal_id.clone(),
                tool_call_id: view.tool_call_id.clone(),
                summary: view.summary.clone(),
                command: view.command.clone(),
                cwd: view.cwd.clone(),
                output: encode_terminal_bytes(&view.output),
                dropped_bytes: view.dropped_bytes,
                status: view.status.clone(),
                exit_code: view.exit_code,
            })
            .collect()
    }

    pub(super) fn output(&self, terminal_id: &str) -> Option<(Vec<u8>, u64)> {
        self.views
            .iter()
            .find(|view| view.terminal_id == terminal_id)
            .map(|view| (view.output.iter().copied().collect(), view.dropped_bytes))
    }
}

fn encode_terminal_bytes(bytes: &VecDeque<u8>) -> String {
    use base64::Engine;
    let engine = base64::engine::general_purpose::STANDARD;
    let (head, tail) = bytes.as_slices();
    let boundary = head.len() / 3 * 3;
    let mut output = String::with_capacity(bytes.len().div_ceil(3) * 4);
    engine.encode_string(&head[..boundary], &mut output);
    let remainder = &head[boundary..];
    let carried = (3 - remainder.len()).min(tail.len());
    if !remainder.is_empty() {
        let mut group = [0u8; 3];
        group[..remainder.len()].copy_from_slice(remainder);
        group[remainder.len()..remainder.len() + carried].copy_from_slice(&tail[..carried]);
        engine.encode_string(&group[..remainder.len() + carried], &mut output);
        engine.encode_string(&tail[carried..], &mut output);
    } else {
        engine.encode_string(tail, &mut output);
    }
    output
}

#[cfg(test)]
mod terminal_view_tests {
    use std::collections::HashSet;
    use std::sync::Arc;
    use std::sync::atomic::AtomicU64;
    use std::time::Duration;

    use dwo_context::{ContentBlock, ContextMessage, SystemPromptBuilder};
    use dwo_model_client::{ModelClient, ModelClientError, ModelReply, ModelSelection};
    use dwo_tools::{ToolEvent, ToolManager};
    use tokio::sync::{broadcast, mpsc, oneshot, watch};
    use tokio_util::sync::CancellationToken;

    use crate::TurnId;
    use crate::error::SessionServiceError;
    use crate::events::{RuntimePhase, SessionEventPayload, TerminalTurnStatus};
    use crate::permission::PermissionState;
    use crate::session::actor::SessionActor;
    use crate::session::helpers::current_time_ms;
    use crate::session::{
        ActiveTurnState, ActorControl, ActorEvent, AuxiliaryModels, EndpointId,
        MAX_CONSECUTIVE_BACKGROUND_TERMINAL_WAKES, MessageId, PromptInput, SessionRequest,
    };
    use crate::session_record::{SessionRecord, SessionUpdate, SessionWorkspace};
    use crate::turn::{BackgroundTerminalExit, TurnOutcome, TurnUpdate};

    use super::*;

    #[tokio::test]
    async fn a2a_empty_resume_during_cancelling_never_accepts() {
        let (_root, mut actor) = actor().await;
        actor.phase = RuntimePhase::Cancelling;
        let (steer, _receiver) = mpsc::unbounded_channel();
        actor.active = Some(ActiveTurnState {
            id: TurnId::new(),
            cancellation: CancellationToken::new(),
            partial_message: String::new(),
            partial_reasoning: String::new(),
            last_turn_answer: String::new(),
            step_id: 0,
            step_revision: 0,
            message_id: MessageId::new(),
            thought_message_id: MessageId::new(),
            tools: vec![],
            compaction_started: None,
            steer,
        });
        assert!(matches!(
            actor
                .prompt(PromptInput::Internal { content: "".into() })
                .await,
            Err(SessionServiceError::PromptCancelled(_))
        ));
        assert_eq!(actor.record.info.turn_count, 0);
        assert!(
            actor
                .repository
                .contact_state()
                .await
                .unwrap()
                .rounds
                .is_empty()
        );
    }

    fn opened(id: &str) -> ToolEvent {
        ToolEvent::TerminalOpened {
            tool_call_id: format!("run-{id}"),
            terminal_id: id.into(),
            summary: String::new(),
            command: "example".into(),
            cwd: std::env::current_dir().unwrap(),
        }
    }

    fn output(id: &str, data: &[u8]) -> ToolEvent {
        ToolEvent::TerminalOutput {
            terminal_id: id.into(),
            data: data.into(),
        }
    }

    async fn actor() -> (tempfile::TempDir, SessionActor) {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join(".agents")).unwrap();
        std::fs::write(root.path().join(".agents/SYSTEM.md"), "Test agent").unwrap();
        let cwd = root.path().to_path_buf();
        let record = SessionRecord::new(
            crate::SessionId::new(),
            "terminal cache test".into(),
            SessionWorkspace::External { pwd: cwd.clone() },
            cwd.clone(),
            dwo_tools::SessionMode::FullAccess,
            crate::SessionLlmSettings::default(),
        );
        let (_, requests) = mpsc::channel(8);
        let (actor_tx, actor_events) = mpsc::unbounded_channel();
        let (config_tx, _) = watch::channel(record.config());
        let repository = Arc::new(
            crate::SqliteSessionRepository::new(root.path().join("sessions"))
                .await
                .unwrap(),
        );
        repository.save(&record).await.unwrap();
        let events = Arc::new(crate::events::SessionEventHub::new(
            broadcast::channel(16).0,
            None,
            repository.clone(),
            0,
        ));
        // No providers exist in this client, so these tests cannot call a model.
        let model = crate::ConfiguredModelClient::from_resolved(crate::ModelClientConfig {
            default_model: Some("test".into()),
            default_reasoning: None,
            subagent: None,
            providers: Default::default(),
            models: Default::default(),
        })
        .unwrap();
        let actor = SessionActor {
            inbox_in_flight: HashSet::new(),
            record: record.header(),
            context: Some(record.context),
            transcript: Vec::new(),
            repository,
            model,
            auxiliary: Arc::new(std::sync::RwLock::new(AuxiliaryModels {
                title_generation_enabled: true,
                title: None,
                summary: None,
                subagent: None,
            })),
            tools: Arc::new(
                ToolManager::new(
                    cwd.clone(),
                    Arc::new(dwo_tools::ToolPolicyEngine::new()),
                    Arc::new(dwo_tools::FileEditManager::new()),
                )
                .unwrap(),
            ),
            prompt_builder: SystemPromptBuilder::new(cwd.clone(), cwd),
            requests,
            actor_tx,
            event_budget: Arc::new(tokio::sync::Semaphore::new(256 * 1024)),
            actor_events,
            config_tx,
            runtime_tx: watch::channel(crate::SessionRuntimeSummary {
                phase: RuntimePhase::Idle,
                active_turn_id: None,
                pending_approval: None,
            })
            .0,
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
            collab: Arc::new(crate::collab::CollabHub::default()),
            service: None,
            terminated: Arc::new(std::sync::atomic::AtomicBool::new(false)),
            last_activity_ms: Arc::new(AtomicU64::new(current_time_ms())),
        };
        (root, actor)
    }

    struct ResumedModel;

    #[async_trait::async_trait]
    impl ModelClient for ResumedModel {
        fn model_limits(&self, _: &str) -> Result<dwo_model_client::ModelLimits, ModelClientError> {
            Ok(dwo_model_client::ModelLimits {
                context_window_tokens: 1_000_000,
                max_output_tokens: 100,
                max_input_tokens: 999_900,
                compact_trigger_tokens: 999_900,
                compact_soft_trigger_tokens: None,
            })
        }
        async fn request(
            &self,
            selection: ModelSelection,
            messages: &dwo_context::ContextMessages,
            _: Option<&[serde_json::Value]>,
            _: Option<mpsc::Sender<dwo_model_client::ModelStreamEvent>>,
            _: CancellationToken,
        ) -> Result<ModelReply, ModelClientError> {
            assert_eq!(selection.model, "resumed-model");
            assert!(messages.iter().map(Result::unwrap).any(|message| message.content.as_blocks().iter().any(|block|
                matches!(block, ContentBlock::Text {text, ..} if text.starts_with("retained history")))));
            Ok(serde_json::from_value(
                serde_json::json!({"content":"restored", "finish_reason":"stop",
                "usage":{"input_tokens":10,"output_tokens":1,"total_tokens":11}}),
            )
            .unwrap())
        }
    }

    struct RegeneratingTitleModel;

    #[async_trait::async_trait]
    impl ModelClient for RegeneratingTitleModel {
        fn model_limits(&self, _: &str) -> Result<dwo_model_client::ModelLimits, ModelClientError> {
            Ok(dwo_model_client::ModelLimits {
                context_window_tokens: 1_000_000,
                max_output_tokens: 100,
                max_input_tokens: 999_900,
                compact_trigger_tokens: 999_900,
                compact_soft_trigger_tokens: None,
            })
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
            selection: ModelSelection,
            _: &dwo_context::ContextMessages,
            _: Option<&[serde_json::Value]>,
            _: Option<mpsc::Sender<dwo_model_client::ModelStreamEvent>>,
            _: CancellationToken,
        ) -> Result<ModelReply, ModelClientError> {
            assert_eq!(selection.model, "working/current-model");
            Ok(serde_json::from_value(serde_json::json!({
                "content": "regenerated title",
                "finish_reason": "stop",
                "usage": {"input_tokens": 1, "output_tokens": 1, "total_tokens": 2}
            }))
            .unwrap())
        }
    }

    #[tokio::test]
    async fn regenerate_title_after_model_switch_ignores_invalid_old_title_model() {
        let (_root, mut actor) = actor().await;
        actor.model = Arc::new(RegeneratingTitleModel);
        actor.auxiliary.write().unwrap().title = Some(crate::DefaultModelConfig {
            model: "removed/old-model".into(),
            reasoning: Some("old-effort".into()),
        });
        actor
            .record_event(SessionEventPayload::UserPromptSubmitted {
                message_id: MessageId::new(),
                turn_id: TurnId::new(),
                origin: EndpointId::new(),
                content: "generate a title from this prompt".into(),
                source: None,
                relay: None,
                before_step: None,
            })
            .await
            .unwrap();
        actor
            .set_session(SessionUpdate {
                title: None,
                mode: None,
                model: Some("working/current-model".into()),
                reasoning: None,
                persistent: None,
                regenerate_title: None,
            })
            .await
            .unwrap();
        actor
            .set_session(SessionUpdate {
                title: None,
                mode: None,
                model: None,
                reasoning: None,
                persistent: None,
                regenerate_title: Some(true),
            })
            .await
            .unwrap();

        let event = tokio::time::timeout(Duration::from_secs(5), actor.actor_events.recv())
            .await
            .unwrap()
            .unwrap();
        actor.handle_event(event).await;
        assert_eq!(actor.record.info.title, "regenerated title");
        assert_eq!(actor.record.llm.model, "working/current-model");
    }

    #[tokio::test]
    async fn terminal_actor_reclaims_context_and_resumes_without_loading_for_passive_reads() {
        let (_root, mut actor) = actor().await;
        actor.model = Arc::new(ResumedModel);
        let history = Arc::new("retained history".repeat(8192));
        let weak = Arc::downgrade(&history);
        actor
            .context
            .as_mut()
            .unwrap()
            .messages
            .push(ContextMessage::user(history));
        actor.context.as_mut().unwrap().usage.current_tokens = 1234;
        actor.record.current_tokens = 1234;
        actor.record.info.turn_count = 1;
        actor.record.has_conversation = true;
        actor.repository.save(&actor.full_record()).await.unwrap();
        actor
            .record_event(SessionEventPayload::UserPromptSubmitted {
                message_id: MessageId::new(),
                turn_id: TurnId::parse("old-turn").unwrap(),
                origin: EndpointId::new(),
                content: "old prompt".into(),
                source: None,
                relay: None,
                before_step: None,
            })
            .await
            .unwrap();
        telemetry(&mut actor, opened("term")).await;
        let (response, wait) = oneshot::channel();
        assert_eq!(
            actor
                .handle_request(SessionRequest::UnloadIfIdle {
                    cutoff: u64::MAX,
                    response
                })
                .await,
            ActorControl::Continue
        );
        assert!(!wait.await.unwrap().unwrap());
        assert!(actor.context.is_none());
        assert!(
            weak.upgrade().is_none(),
            "context text has no remaining owner"
        );
        assert!(actor.transcript.is_empty());
        actor
            .set_session(SessionUpdate {
                title: Some("cold title".into()),
                mode: None,
                model: Some("resumed-model".into()),
                reasoning: None,
                persistent: None,
                regenerate_title: None,
            })
            .await
            .unwrap();
        let view = actor.view(3).await.unwrap();
        assert_eq!(view.usage.used, 1234);
        assert!(view.transcript.iter().any(|event| matches!(
            event.payload,
            SessionEventPayload::UserPromptSubmitted { .. }
        )));
        assert!(actor.context.is_none());
        let count = actor.record.info.turn_count;
        assert!(actor.active.is_none());
        let snapshot = actor.snapshot().await.unwrap();
        assert!(!snapshot.record.context.messages.is_empty());
        assert!(
            actor.context.is_none(),
            "snapshot must not activate context"
        );
        drop(snapshot);
        let before = actor.events.sequence();
        telemetry(&mut actor, output("term", b"continued")).await;
        let view = actor.view(0).await.unwrap();
        assert_eq!(view.seq, before);
        assert_eq!(view.live_terminal_ids, ["term"]);
        assert_eq!(view.terminal_views[0].output, "Y29udGludWVk");
        assert!(actor.context.is_none());
        actor
            .prompt(PromptInput::User {
                origin: EndpointId::new(),
                content: "next".into(),
                relay: None,
            })
            .await
            .unwrap();
        tokio::time::timeout(Duration::from_secs(5), async {
            while actor.active.is_some() {
                let event = actor.actor_events.recv().await.unwrap();
                match event {
                    ActorEvent::Buffered(update, _permit) => {
                        actor.handle_event(ActorEvent::Turn(update)).await;
                    }
                    event => {
                        actor.handle_event(event).await;
                    }
                }
            }
        })
        .await
        .unwrap();
        assert_eq!(actor.record.info.title, "cold title");
        assert_eq!(actor.record.llm.model, "resumed-model");
        assert_eq!(
            actor.record.info.last_turn_status,
            Some(TerminalTurnStatus::Completed)
        );
        assert_eq!(actor.record.info.turn_count, count + 1);
        assert!(actor.view(3).await.unwrap().transcript.iter().any(|event|
            matches!(&event.payload, SessionEventPayload::UserPromptSubmitted{turn_id,..} if turn_id.as_str()=="old-turn")));
        let (response, wait) = oneshot::channel();
        actor
            .handle_request(SessionRequest::UnloadIfIdle {
                cutoff: u64::MAX,
                response,
            })
            .await;
        assert!(!wait.await.unwrap().unwrap());
        assert!(actor.context.is_none());
        telemetry(
            &mut actor,
            ToolEvent::TerminalExited {
                terminal_id: "term".into(),
                exit_code: Some(0),
                status: "completed".into(),
            },
        )
        .await;
        let (response, wait) = oneshot::channel();
        assert_eq!(
            actor
                .handle_request(SessionRequest::UnloadIfIdle {
                    cutoff: u64::MAX,
                    response
                })
                .await,
            ActorControl::Stop
        );
        assert!(wait.await.unwrap().unwrap());
    }

    #[tokio::test]
    async fn background_terminal_exit_reloads_reclaimed_context_and_respects_guards() {
        let (root, mut actor) = actor().await;
        actor.model = Arc::new(ResumedModel);
        actor.record.llm.model = "resumed-model".into();
        actor.config_tx.send_replace(actor.record.config());
        actor
            .context
            .as_mut()
            .unwrap()
            .messages
            .push(ContextMessage::user("retained history"));
        actor.record.info.turn_count = 1;
        actor.record.has_conversation = true;
        actor.repository.save(&actor.full_record()).await.unwrap();

        // Reclaim context while terminal is alive, then deliver a background exit.
        telemetry(&mut actor, opened("term-bg")).await;
        let (response, wait) = oneshot::channel();
        actor
            .handle_request(SessionRequest::UnloadIfIdle {
                cutoff: u64::MAX,
                response,
            })
            .await;
        assert!(!wait.await.unwrap().unwrap());
        assert!(actor.context.is_none());

        telemetry(
            &mut actor,
            ToolEvent::TerminalExited {
                terminal_id: "term-bg".into(),
                exit_code: Some(0),
                status: "completed".into(),
            },
        )
        .await;
        telemetry(
            &mut actor,
            ToolEvent::BackgroundTerminalExited {
                terminal_id: "term-bg".into(),
                summary: String::new(),
                command: "cargo test".into(),
                cwd: root.path().to_path_buf(),
                exit_code: Some(0),
                status: "completed".into(),
                timed_out: false,
                output: "all tests passed".into(),
            },
        )
        .await;
        assert!(actor.active.is_some());
        assert_eq!(actor.background_terminal_wake_count, 1);

        tokio::time::timeout(Duration::from_secs(5), async {
            while actor.active.is_some() {
                let event = actor.actor_events.recv().await.unwrap();
                match event {
                    ActorEvent::Buffered(update, _permit) => {
                        actor.handle_event(ActorEvent::Turn(update)).await;
                    }
                    event => {
                        actor.handle_event(event).await;
                    }
                }
            }
        })
        .await
        .unwrap();
        assert_eq!(actor.record.info.turn_count, 2);

        // Verify A2A stopped sessions do not auto-wake.
        actor
            .repository
            .update_contacts(crate::a2a::ContactUpdate::Stop(
                actor.record.info.id.clone(),
                true,
            ))
            .await
            .unwrap();
        telemetry(
            &mut actor,
            ToolEvent::BackgroundTerminalExited {
                terminal_id: "term-stopped".into(),
                summary: String::new(),
                command: "echo hi".into(),
                cwd: root.path().to_path_buf(),
                exit_code: Some(0),
                status: "completed".into(),
                timed_out: false,
                output: "hi".into(),
            },
        )
        .await;
        assert!(actor.active.is_none());
        assert_eq!(actor.record.info.turn_count, 2);

        // Resume A2A stopped state, then test consecutive wake limit guard.
        actor
            .repository
            .update_contacts(crate::a2a::ContactUpdate::Stop(
                actor.record.info.id.clone(),
                false,
            ))
            .await
            .unwrap();
        actor.background_terminal_wake_count = MAX_CONSECUTIVE_BACKGROUND_TERMINAL_WAKES;
        telemetry(
            &mut actor,
            ToolEvent::BackgroundTerminalExited {
                terminal_id: "term-limit".into(),
                summary: String::new(),
                command: "echo limit".into(),
                cwd: root.path().to_path_buf(),
                exit_code: Some(0),
                status: "completed".into(),
                timed_out: false,
                output: "limit".into(),
            },
        )
        .await;
        assert!(actor.active.is_none());
        assert_eq!(actor.record.info.turn_count, 2);
        assert!(actor.transcript.iter().any(|event| matches!(
            &event.payload,
            SessionEventPayload::Notification { category, .. }
                if category == "background_terminal_wake_limit"
        )));

        // A user prompt resets the wake counter; an exit queued during the turn-finish
        // race (closed steer channel or unconsumed_terminal_exits) launches the next turn.
        actor
            .prompt(PromptInput::User {
                origin: EndpointId::new(),
                content: "reset budget".into(),
                relay: None,
            })
            .await
            .unwrap();
        assert_eq!(actor.background_terminal_wake_count, 0);
        let active_turn = actor.active.as_ref().unwrap().id.clone();
        actor
            .handle_event(ActorEvent::Turn(TurnUpdate::Finished {
                turn_id: active_turn,
                outcome: TurnOutcome::Completed,
                unconsumed_terminal_exits: vec![BackgroundTerminalExit {
                    terminal_id: "term-race".into(),
                    summary: String::new(),
                    command: "cargo check".into(),
                    exit_code: Some(0),
                    status: "completed".into(),
                    timed_out: false,
                    output: "finished right at turn end".into(),
                }],
            }))
            .await;
        assert!(actor.active.is_some());
        assert_eq!(actor.background_terminal_wake_count, 1);
        tokio::time::timeout(Duration::from_secs(5), async {
            while actor.active.is_some() {
                let event = actor.actor_events.recv().await.unwrap();
                match event {
                    ActorEvent::Buffered(update, _permit) => {
                        actor.handle_event(ActorEvent::Turn(update)).await;
                    }
                    event => {
                        actor.handle_event(event).await;
                    }
                }
            }
        })
        .await
        .unwrap();
        assert!(actor.transcript.iter().any(|event| matches!(
            &event.payload,
            SessionEventPayload::Notification { category, data, .. }
                if category == "background_task_exited" && data["taskId"] == "term-race"
        )));
    }

    async fn telemetry(actor: &mut SessionActor, event: ToolEvent) {
        actor
            .handle_event(ActorEvent::Turn(TurnUpdate::ToolTelemetry {
                turn_id: TurnId::parse("turn-terminal-test").unwrap(),
                event,
            }))
            .await;
    }

    #[tokio::test]
    async fn reopening_a_running_turn_restores_live_tools_and_automatic_compaction() {
        let (_root, mut actor) = actor().await;
        let turn_id = TurnId::new();
        actor.launch_turn(turn_id.clone(), 2);
        let seq = actor.events.sequence();
        for status in ["pending", "in_progress"] {
            actor
                .handle_event(ActorEvent::Turn(TurnUpdate::ToolChanged {
                    turn_id: turn_id.clone(),
                    call: crate::events::ActiveToolCall {
                        tool_call_id: "call".into(),
                        tool_name: "run_task".into(),
                        raw_input: serde_json::json!({"summary": "test"}),
                        status: status.into(),
                    },
                    during_model_response: false,
                }))
                .await;
        }
        let view = actor.view(3).await.unwrap();
        assert_eq!(view.seq, seq);
        assert_eq!(view.transcript.len(), 1);
        assert!(matches!(
            &view.transcript[0].payload,
            SessionEventPayload::ToolStarted { call, step_id: Some(1), .. }
                if call.status == "in_progress" && call.raw_input["summary"] == "test"
        ));
        assert!(actor.transcript.is_empty());
        assert!(actor.view(0).await.unwrap().transcript.is_empty());
        actor
            .handle_event(ActorEvent::Turn(TurnUpdate::ToolCompleted {
                turn_id: turn_id.clone(),
                result: dwo_tools::ToolResult {
                    tool_call_id: "call".into(),
                    tool_name: "run_task".into(),
                    output: serde_json::json!({"status": "completed"}),
                    model: String::new(),
                    model_context: Vec::new(),
                },
            }))
            .await;
        let message_id = MessageId::new();
        let notice = |category: &str| {
            ActorEvent::Turn(TurnUpdate::Notification {
                turn_id: turn_id.clone(),
                message_id: Some(message_id.clone()),
                category: category.into(),
                level: crate::events::NotificationLevel::Info,
                text: String::new(),
                data: serde_json::json!({"compactionId": "cmp"}),
            })
        };
        for end in [
            "compaction_completed",
            "compaction_cancelled",
            "compaction_failed",
        ] {
            actor.handle_event(notice("compaction_started")).await;
            assert_eq!(actor.runtime_tx.borrow().phase, RuntimePhase::Compacting);
            assert_eq!(
                actor.runtime_tx.borrow().active_turn_id.as_ref(),
                Some(&turn_id)
            );
            let view = actor.view(3).await.unwrap();
            assert_eq!(view.phase, RuntimePhase::Running);
            assert_eq!(view.transcript.len(), 2);
            assert!(matches!(
                &view.transcript[1].payload,
                SessionEventPayload::Notification { message_id: id, category, turn_id: Some(turn), .. }
                    if category == "compaction_started" && id == &message_id && turn == &turn_id
            ));
            actor.handle_event(notice(end)).await;
            assert_eq!(actor.runtime_tx.borrow().phase, RuntimePhase::Running);
            let after = actor.view(3).await.unwrap();
            assert_eq!(after.seq, view.seq);
            assert_eq!(after.transcript.len(), 1);
            assert!(matches!(
                after.transcript[0].payload,
                SessionEventPayload::ToolCompleted { .. }
            ));
        }
    }

    #[tokio::test]
    async fn closed_gui_bytes_and_post_watermark_chunks_are_retained_once() {
        let (_root, mut actor) = actor().await;
        // No GUI or model turn is active. The background terminal still emits.
        telemetry(&mut actor, opened("term")).await;
        assert_eq!(actor.snapshot().await.unwrap().live_terminal_ids, ["term"]);
        let prefix = b"\x1b[31m\xff\0\xe4\xb8";
        telemetry(&mut actor, output("term", prefix)).await;
        assert!(
            !actor
                .transcript
                .iter()
                .any(|event| matches!(event.payload, SessionEventPayload::TerminalOutput { .. }))
        );
        let (response, wait) = oneshot::channel();
        actor
            .handle_request(SessionRequest::Subscribe { response })
            .await;
        let subscription = wait.await.unwrap().unwrap();
        let view = subscription.view;
        assert!(
            !view
                .transcript
                .iter()
                .any(|event| matches!(event.payload, SessionEventPayload::TerminalOutput { .. }))
        );
        assert_eq!(view.terminal_views[0].output, "G1szMW3/AOS4");
        assert_eq!(view.terminal_views[0].status, "running");
        let watermark = view.seq;
        assert_eq!(watermark, 1);
        let mut events = subscription.events;
        // Output queued immediately after subscription must not leak into the snapshot.
        let suffix = b"\xad\x1b[0mtail";
        telemetry(&mut actor, output("term", suffix)).await;
        let event = tokio::time::timeout(Duration::from_secs(1), events.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(event.seq, watermark);
        let SessionEventPayload::TerminalOutput { data, .. } = &event.payload else {
            panic!("expected live output")
        };
        assert_eq!(data, suffix);
        telemetry(
            &mut actor,
            ToolEvent::TerminalExited {
                terminal_id: "term".into(),
                exit_code: None,
                status: "killed".into(),
            },
        )
        .await;
        assert!(actor.snapshot().await.unwrap().live_terminal_ids.is_empty());
        let exit = tokio::time::timeout(Duration::from_secs(1), events.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(exit.seq, watermark + 1);
        let SessionEventPayload::TerminalExited { output, .. } = &exit.payload else {
            panic!("expected terminal exit")
        };
        let restored = [prefix.as_slice(), suffix.as_slice()].concat();
        assert_eq!(output, &restored);
        assert!(events.try_recv().is_err());
        let first = actor.snapshot().await.unwrap();
        let second = actor.snapshot().await.unwrap();
        assert_eq!(
            first.terminal_views[0].output,
            encode_terminal_bytes(&restored.into())
        );
        assert_eq!(
            first.terminal_views[0].output,
            second.terminal_views[0].output
        );
        assert_eq!(first.terminal_views[0].status, "killed");
        assert_eq!(first.terminal_views[0].exit_code, None);
    }

    #[test]
    fn cache_bounds_bytes_without_decoding_or_losing_drop_counts() {
        let mut cache = TerminalViewCache::default();
        cache.observe(&opened("term"));
        cache.observe(&output("term", b"old"));
        let mut large = vec![b'x'; TERMINAL_VIEW_BYTES + 2];
        large[2..6].copy_from_slice(&[0xb8, 0xad, 0xff, 0x1b]);
        cache.observe(&output("term", &large));
        let view = &cache.views[0];
        assert_eq!(view.output, &large[2..]);
        assert_eq!(view.dropped_bytes, 5);
        assert!(view.output.capacity() <= TERMINAL_VIEW_BYTES);
        // Snapshots are independent replacements; reading one consumes nothing.
        let snapshot = cache.snapshot();
        cache.observe(&output("term", b"tail"));
        assert_eq!(
            snapshot[0].output,
            encode_terminal_bytes(&VecDeque::from(large[2..].to_vec()))
        );
        assert_eq!(cache.views[0].dropped_bytes, 9);
    }

    #[test]
    fn cache_bounds_total_output_and_keeps_trimmed_terminal_metadata() {
        let mut cache = TerminalViewCache::default();
        let count = TERMINAL_VIEWS_TOTAL_BYTES / TERMINAL_VIEW_BYTES + 1;
        for index in 0..count {
            let id = index.to_string();
            cache.observe(&opened(&id));
            cache.observe(&output(&id, &vec![index as u8; TERMINAL_VIEW_BYTES]));
        }
        assert_eq!(cache.views.len(), count);
        assert_eq!(
            cache
                .views
                .iter()
                .map(|view| view.output.len())
                .sum::<usize>(),
            TERMINAL_VIEWS_TOTAL_BYTES
        );
        assert_eq!(
            cache
                .views
                .iter()
                .map(|view| view.output.capacity())
                .sum::<usize>(),
            TERMINAL_VIEWS_TOTAL_BYTES
        );
        assert!(cache.views[0].output.is_empty());
        assert_eq!(cache.views[0].dropped_bytes, TERMINAL_VIEW_BYTES as u64);
        cache.observe(&output("0", b"new"));
        assert_eq!(cache.views.back().unwrap().output, b"new".as_slice());
        assert_eq!(cache.views[0].terminal_id, "1");
        assert_eq!(cache.views[0].dropped_bytes, 3);
    }

    #[test]
    fn cache_evicts_exited_views_first_and_bounds_metadata() {
        let mut cache = TerminalViewCache::default();
        for index in 0..TERMINAL_VIEW_COUNT {
            cache.observe(&opened(&index.to_string()));
        }
        cache.observe(&ToolEvent::TerminalExited {
            terminal_id: "1".into(),
            exit_code: Some(7),
            status: "error".into(),
        });
        assert_eq!(cache.views.back().unwrap().exit_code, Some(7));
        cache.observe(&opened("new"));
        assert_eq!(cache.views.len(), TERMINAL_VIEW_COUNT);
        assert!(cache.views.iter().any(|view| view.terminal_id == "0"));
        assert!(!cache.views.iter().any(|view| view.terminal_id == "1"));
        cache.observe(&opened("newer"));
        assert!(!cache.views.iter().any(|view| view.terminal_id == "0"));
        // Late telemetry cannot resurrect an evicted view with a false byte offset.
        cache.observe(&output("0", b"late"));
        assert!(!cache.views.iter().any(|view| view.terminal_id == "0"));
        let mut oversized = opened("oversized");
        if let ToolEvent::TerminalOpened { command, .. } = &mut oversized {
            *command = "x".repeat(TERMINAL_VIEW_METADATA_BYTES + 1);
        }
        cache.observe(&oversized);
        assert!(
            !cache
                .views
                .iter()
                .any(|view| view.terminal_id == "oversized")
        );
    }

    #[test]
    fn base64_encodes_padding_binary_and_wrapped_deques() {
        for (bytes, encoded) in [
            (b"".as_slice(), ""),
            (b"f", "Zg=="),
            (b"fo", "Zm8="),
            (b"foo", "Zm9v"),
            (b"foob", "Zm9vYg=="),
            (b"fooba", "Zm9vYmE="),
            (b"foobar", "Zm9vYmFy"),
            (&[0xff, 0, 0xe4, 0xb8], "/wDkuA=="),
        ] {
            assert_eq!(
                encode_terminal_bytes(&VecDeque::from(bytes.to_vec())),
                encoded
            );
        }
        let mut wrapped = VecDeque::with_capacity(6);
        wrapped.extend(b"xxxfoo");
        wrapped.drain(..3);
        wrapped.extend(b"bar");
        assert!(!wrapped.as_slices().1.is_empty());
        assert_eq!(encode_terminal_bytes(&wrapped), "Zm9vYmFy");
    }

    #[test]
    fn terminal_snapshot_wire_budget_leaves_room_below_four_mib() {
        let mut cache = TerminalViewCache::default();
        for index in 0..TERMINAL_VIEW_COUNT {
            let id = index.to_string();
            let mut event = opened(&id);
            if let ToolEvent::TerminalOpened { command, .. } = &mut event {
                // Control characters require six bytes each in JSON strings.
                *command = "\0".repeat(8 * 1024);
            }
            cache.observe(&event);
            cache.observe(&output(&id, &vec![0xff; TERMINAL_VIEW_BYTES]));
        }
        assert!(cache.views.len() < TERMINAL_VIEW_COUNT);
        assert_eq!(
            cache
                .views
                .iter()
                .map(|view| view.output.len())
                .sum::<usize>(),
            TERMINAL_VIEWS_TOTAL_BYTES
        );
        let wire = serde_json::to_vec(&cache.snapshot()).unwrap();
        assert!(
            wire.len() < 2 * 1024 * 1024,
            "terminal views used {} bytes",
            wire.len()
        );
    }
}
