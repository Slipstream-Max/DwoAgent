use std::sync::Arc;
use std::time::Instant;

use dwo_context::{
    ContextManager, PendingContextMessage, PendingMessageBatch, SystemPromptBuilder, TurnId,
};
use dwo_hooks::{AsyncHookFeedbackFn, HookEngine, HookEventName, HookExecutionContext};
use dwo_model_client::{ModelClient, ModelReply, ModelSelection};
use dwo_tools::{ToolEvent, ToolManager, ToolResult};
use serde_json::{Map, Value, json};
use tokio::sync::{mpsc, oneshot, watch};
use tokio_util::sync::CancellationToken;

use crate::MessageId;
use crate::compaction::BackgroundCompaction;
use crate::events::{
    ActiveToolCall, ClientTranscriptEvent, CompactionTrigger, NotificationLevel,
    SessionEventPayload,
};
use crate::permission::PermissionRequester;
use crate::session::ActorEvent;
use crate::session_record::{SessionConfig, SessionId};
use crate::tool_calls::ParsedToolCalls;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct BackgroundTerminalExit {
    pub terminal_id: String,
    pub summary: String,
    pub command: String,
    pub exit_code: Option<i32>,
    pub status: String,
    pub timed_out: bool,
    pub output: String,
}

impl BackgroundTerminalExit {
    pub(crate) fn model_text(&self) -> String {
        let exit_code = self
            .exit_code
            .map_or_else(|| "none".to_string(), |code| code.to_string());
        let command = compact_command(&self.command, 200);
        let summary = self.summary.trim();
        let mut text = format!("<background_task_exited>\ntask_id: {}\n", self.terminal_id);
        if !summary.is_empty() {
            text.push_str(&format!("summary: {summary}\n"));
        }
        text.push_str(&format!(
            "cmd: {}\nstatus: {}\nexit_code: {}\n",
            command, self.status, exit_code
        ));
        if self.timed_out {
            text.push_str(
                "note: The background task reached its 10-minute runtime limit and was terminated. Set long_task=true on run_task for tasks that need to run longer.\n",
            );
        }
        text.push_str("output:\n");
        if self.output.is_empty() {
            text.push_str("(no unread output)\n");
        } else {
            text.push_str(&self.output);
            if !self.output.ends_with('\n') {
                text.push('\n');
            }
        }
        text.push_str("</background_task_exited>");
        text
    }

    pub(crate) fn notification_event(&self, turn_id: TurnId) -> ClientTranscriptEvent {
        let command_preview = compact_command(&self.command, 80);
        let summary_trimmed = self.summary.trim();
        let label_preview = if summary_trimmed.is_empty() {
            command_preview.as_str()
        } else {
            summary_trimmed
        };
        let level = if self.timed_out || self.status != "completed" {
            NotificationLevel::Warning
        } else {
            NotificationLevel::Info
        };
        let text = match (self.timed_out, self.status.as_str(), self.exit_code) {
            (true, _, _) => format!(
                "Background task timed out ({}): {}",
                self.terminal_id, label_preview
            ),
            (false, "completed", Some(code)) => format!(
                "Background task completed ({}, exit {}): {}",
                self.terminal_id, code, label_preview
            ),
            (false, "completed", None) => format!(
                "Background task completed ({}): {}",
                self.terminal_id, label_preview
            ),
            (false, _, Some(code)) => format!(
                "Background task failed ({}, exit {}): {}",
                self.terminal_id, code, label_preview
            ),
            (false, _, None) => format!(
                "Background task failed ({}): {}",
                self.terminal_id, label_preview
            ),
        };
        ClientTranscriptEvent::new(SessionEventPayload::Notification {
            message_id: MessageId::parse(format!(
                "notification:background_task:{}",
                self.terminal_id
            ))
            .unwrap_or_default(),
            turn_id: Some(turn_id),
            origin: None,
            category: "background_task_exited".to_string(),
            level,
            text,
            data: serde_json::json!({
                "taskId": self.terminal_id,
                "terminalId": self.terminal_id,
                "summary": summary_trimmed,
                "command": command_preview,
                "status": self.status,
                "exitCode": self.exit_code,
                "timedOut": self.timed_out,
                "modelContext": self.model_text(),
            }),
        })
    }
}

fn compact_command(command: &str, max_chars: usize) -> String {
    let normalized = command.split_whitespace().collect::<Vec<_>>().join(" ");
    let mut chars = normalized.chars();
    let preview: String = chars.by_ref().take(max_chars).collect();
    if chars.next().is_some() {
        format!("{preview}…")
    } else {
        preview
    }
}

pub(crate) enum TurnUpdate {
    AssistantDelta {
        turn_id: TurnId,
        delta: String,
    },
    AssistantReasoningDelta {
        turn_id: TurnId,
        delta: String,
    },
    AssistantInterrupted {
        turn_id: TurnId,
        content: String,
        reasoning: String,
        error_kind: String,
    },
    Notification {
        turn_id: TurnId,
        message_id: Option<MessageId>,
        category: String,
        level: NotificationLevel,
        text: String,
        data: Value,
    },
    ToolChanged {
        turn_id: TurnId,
        call: ActiveToolCall,
        during_model_response: bool,
    },
    ToolCallsInterrupted {
        turn_id: TurnId,
        status: &'static str,
    },
    ToolCompleted {
        turn_id: TurnId,
        result: ToolResult,
    },
    ToolTelemetry {
        turn_id: TurnId,
        event: ToolEvent,
    },
    Finished {
        turn_id: TurnId,
        outcome: TurnOutcome,
        unconsumed_terminal_exits: Vec<BackgroundTerminalExit>,
    },
}

pub(crate) struct AssistantCompletion {
    pub turn_id: TurnId,
    pub content: String,
    pub reasoning: Option<String>,
    pub tool_calls: Vec<ActiveToolCall>,
}

#[derive(Clone)]
pub(crate) enum TurnOutcome {
    Completed,
    Cancelled,
    Failed(String),
}

pub(crate) enum TurnError {
    Cancelled,
    Failed(String),
}

pub(crate) struct SteerMessage {
    pub message: PendingContextMessage,
    pub inbox_id: Option<String>,
    pub inbox_round_id: Option<String>,
    /// Only direct user prompts immediately interrupt waiting tools, not agent relays.
    pub user_received_at: Option<tokio::time::Instant>,
    pub background_terminal: Option<BackgroundTerminalExit>,
}

pub(crate) struct TurnExecution {
    pub session_id: SessionId,
    pub session_title: String,
    pub cache_key_seed: Option<String>,
    pub is_root: bool,
    pub parent_session_id: Option<String>,
    pub service: Option<crate::service::ServiceRef>,
    pub turn_id: TurnId,
    pub context: ContextManager,
    pub prompt_builder: SystemPromptBuilder,
    pub persistent: crate::persistent::PersistentTurn,
    pub model: Arc<dyn ModelClient>,
    /// Service-wide auxiliary model preferences (`model.title` / `model.summary`).
    /// Read at use time so profile reloads reach running sessions.
    pub auxiliary: Arc<std::sync::RwLock<crate::session::AuxiliaryModels>>,
    pub usage_tracker: crate::usage_tracker::UsageTracker,
    pub tools: Arc<ToolManager>,
    pub config: watch::Receiver<SessionConfig>,
    pub permission: PermissionRequester,
    pub hooks: Arc<HookEngine>,
    pub hook_ctx: HookExecutionContext,
    pub stop_hook_continuations: u32,
    pub async_hook_tx: mpsc::UnboundedSender<(HookEventName, String)>,
    pub async_hook_rx: mpsc::UnboundedReceiver<(HookEventName, String)>,
    pub cancellation: CancellationToken,
    pub steer: mpsc::UnboundedReceiver<SteerMessage>,
    pub consumed_inbox: Vec<String>,
    pub consumed_terminal_exits: Vec<BackgroundTerminalExit>,
    pub actor: mpsc::UnboundedSender<ActorEvent>,
    pub event_budget: Arc<tokio::sync::Semaphore>,
    /// Compaction running against a snapshot while this turn keeps going.
    pub background_compaction: Option<BackgroundCompaction>,
    /// Set after a background pass could not be used, to avoid retrying it on
    /// every model step.
    pub background_compaction_backoff: Option<Instant>,
    /// Trigger of the compaction applied since the last checkpoint, if any.
    pub pending_compaction_trigger: Option<CompactionTrigger>,
}

pub(crate) struct ModelStep {
    pub(crate) selection: ModelSelection,
    pub(crate) provider: String,
    pub(crate) allow_image_input: bool,
}

impl TurnExecution {
    pub(crate) fn emit(&self, event: TurnUpdate) {
        let _ = self.actor.send(ActorEvent::Turn(event));
    }

    pub(crate) async fn checkpoint(&mut self) -> anyhow::Result<()> {
        self.checkpoint_completion(None).await
    }

    async fn checkpoint_completion(
        &mut self,
        completion: Option<AssistantCompletion>,
    ) -> anyhow::Result<()> {
        let mut context = self.context.checkpoint(self.tools.schemas());
        context.persistent_timing = self.persistent.timing(self.turn_id.as_str());
        let (completed, wait) = oneshot::channel();
        self.actor
            .send(ActorEvent::PersistContext {
                context: Box::new(context),
                consumed_inbox: self.consumed_inbox.clone(),
                consumed_terminal_exits: self.consumed_terminal_exits.clone(),
                completion,
                compaction_trigger: self.pending_compaction_trigger,
                completed,
            })
            .map_err(|_| anyhow::anyhow!("session actor stopped"))?;
        wait.await
            .map_err(|_| anyhow::anyhow!("session actor dropped checkpoint"))??;
        self.consumed_inbox.clear();
        self.consumed_terminal_exits.clear();
        self.pending_compaction_trigger = None;
        Ok(())
    }

    fn current_selection(&self) -> ModelSelection {
        let config = self.config.borrow();
        ModelSelection {
            model: config.model.clone(),
            reasoning: config.reasoning.clone(),
        }
    }

    pub(crate) fn fail(&self, context: &str, error: impl std::fmt::Display) -> TurnError {
        if self.cancellation.is_cancelled() {
            TurnError::Cancelled
        } else {
            TurnError::Failed(format!("{context}: {error}"))
        }
    }

    pub(crate) fn fail_bare(&self, error: impl std::fmt::Display) -> TurnError {
        if self.cancellation.is_cancelled() {
            TurnError::Cancelled
        } else {
            TurnError::Failed(format!("{error}"))
        }
    }

    pub(crate) fn async_hook_callback(&self) -> AsyncHookFeedbackFn {
        let tx = self.async_hook_tx.clone();
        Arc::new(move |event, text| {
            let _ = tx.send((event, text));
        })
    }

    pub(crate) fn drain_async_hook_feedback(&mut self) -> bool {
        let mut added = false;
        while let Ok((event, text)) = self.async_hook_rx.try_recv() {
            let trimmed = text.trim();
            if trimmed.is_empty() {
                continue;
            }
            self.context.append_internal(
                dwo_context::MessageKind::Runtime,
                format!(
                    "<hook_context event=\"{}\">\n{trimmed}\n</hook_context>",
                    event.as_str()
                ),
            );
            added = true;
        }
        added
    }

    pub(crate) fn log_hook_warnings(&self, event: HookEventName, warnings: &[String]) {
        for warning in warnings {
            tracing::warn!(
                event = "hook.warning",
                session_id = %self.session_id,
                turn_id = %self.turn_id,
                hook_event = event.as_str(),
                warning = %warning,
                "lifecycle hook warning"
            );
        }
    }

    pub(crate) async fn settle(&mut self) -> anyhow::Result<bool> {
        self.settle_with_steer(Vec::new()).await
    }

    pub(crate) async fn settle_with_steer(
        &mut self,
        mut buffered: Vec<SteerMessage>,
    ) -> anyhow::Result<bool> {
        while let Ok(steer) = self.steer.try_recv() {
            buffered.push(steer);
        }
        let pending = PendingMessageBatch {
            should_continue: !buffered.is_empty(),
            messages: buffered
                .into_iter()
                .map(|steer| {
                    if let Some(id) = steer.inbox_id {
                        self.consumed_inbox.push(id);
                    }
                    if let Some(exit) = steer.background_terminal {
                        self.consumed_terminal_exits.push(exit);
                    }
                    steer.message
                })
                .collect(),
        };
        let mut should_continue = self.context.append_pending(pending);
        if self.drain_async_hook_feedback() {
            should_continue = true;
        }
        self.checkpoint().await?;
        Ok(should_continue)
    }
}

pub(crate) async fn run(mut turn: TurnExecution) {
    let started = Instant::now();
    let selection = turn.current_selection();
    tracing::info!(
        event = "turn.started",
        session_id = %turn.session_id,
        turn_id = %turn.turn_id,
        model = %selection.model,
        reasoning = selection.reasoning.as_deref(),
        "turn started"
    );
    let outcome = run_loop(&mut turn).await;
    if let Some(background) = turn.background_compaction.take() {
        background.cancel();
    }
    match &outcome {
        TurnOutcome::Completed => tracing::info!(
            event = "turn.completed",
            session_id = %turn.session_id,
            turn_id = %turn.turn_id,
            duration_ms = started.elapsed().as_millis() as u64,
            "turn completed"
        ),
        TurnOutcome::Cancelled => tracing::info!(
            event = "turn.cancelled",
            session_id = %turn.session_id,
            turn_id = %turn.turn_id,
            duration_ms = started.elapsed().as_millis() as u64,
            "turn cancelled"
        ),
        TurnOutcome::Failed(error) => tracing::error!(
            event = "turn.failed",
            session_id = %turn.session_id,
            turn_id = %turn.turn_id,
            duration_ms = started.elapsed().as_millis() as u64,
            error = %error,
            "turn failed"
        ),
    }
    turn.steer.close();
    let mut unconsumed_terminal_exits = Vec::new();
    while let Ok(steer) = turn.steer.try_recv() {
        if let Some(exit) = steer.background_terminal {
            unconsumed_terminal_exits.push(exit);
        }
    }
    turn.emit(TurnUpdate::Finished {
        turn_id: turn.turn_id.clone(),
        outcome,
        unconsumed_terminal_exits,
    });
}

async fn run_loop(turn: &mut TurnExecution) -> TurnOutcome {
    let result: Result<(), TurnError> = async {
        if let Some((prompt_text, turn_number)) = crate::hooks::trailing_user_prompt(&turn.context)
        {
            let selection = turn.current_selection();
            let mut extra = Map::new();
            extra.insert("prompt".to_string(), json!(prompt_text));
            extra.insert("turn_number".to_string(), json!(turn_number));
            extra.insert("model".to_string(), json!(selection.model));
            let cb = turn.async_hook_callback();
            let outcome = turn
                .hooks
                .dispatch(
                    HookEventName::UserPromptSubmit,
                    &turn.hook_ctx,
                    turn.parent_session_id.as_deref(),
                    None,
                    None,
                    None,
                    extra,
                    Some(&cb),
                )
                .await;
            turn.log_hook_warnings(HookEventName::UserPromptSubmit, &outcome.warnings);
            if outcome.is_blocked() {
                return Err(TurnError::Failed(outcome.reason.unwrap_or_else(|| {
                    "Prompt blocked by UserPromptSubmit hook".to_string()
                })));
            }
            if let Some(ctx_text) = outcome.additional_context {
                turn.context.append_internal(
                    dwo_context::MessageKind::Runtime,
                    format!(
                        "<hook_context event=\"UserPromptSubmit\">\n{ctx_text}\n</hook_context>"
                    ),
                );
                turn.checkpoint()
                    .await
                    .map_err(|error| turn.fail("persist hook context", error))?;
            }
        }

        loop {
            if turn.cancellation.is_cancelled() {
                return Err(TurnError::Cancelled);
            }

            let model_step = turn.begin_step().await?;
            turn.maybe_compact(&model_step).await?;
            let reply = turn.request(&model_step).await?;
            if !turn.apply_reply(&model_step, reply).await? {
                return Ok(());
            }
        }
    }
    .await;
    match result {
        Ok(()) => TurnOutcome::Completed,
        Err(TurnError::Cancelled) => TurnOutcome::Cancelled,
        Err(TurnError::Failed(message)) => TurnOutcome::Failed(message),
    }
}

impl TurnExecution {
    async fn begin_step(&mut self) -> Result<ModelStep, TurnError> {
        let repaired = self
            .context
            .close_orphan_tool_calls("tool call interrupted before completion")
            .map_err(|error| self.fail("repair interrupted tool call", error))?;
        if !repaired.is_empty() {
            tracing::warn!(
                event = "context.orphan_tool_calls_closed",
                session_id = %self.session_id,
                turn_id = %self.turn_id,
                tool_call_ids = ?repaired,
                "closed tool calls that had no result"
            );
            self.checkpoint()
                .await
                .map_err(|error| self.fail("persist repaired tool result", error))?;
        }

        let builder = self.prompt_builder.clone();
        let current = tokio::task::spawn_blocking(move || builder.scan_dynamic())
            .await
            .map_err(|error| self.fail("refresh environment task", format!("{error:#}")))?
            .map_err(|error| self.fail("refresh environment", format!("{error:#}")))?;
        self.context.refresh_environment_snapshot(current);

        let selection = self.current_selection();
        let provider = self
            .model
            .context_owner_id(&selection.model)
            .map_err(|error| self.fail("resolve model", format!("{error:#}")))?;
        let allow_image_input = self
            .model
            .supports_image_input(&selection.model)
            .map_err(|error| self.fail("resolve model", format!("{error:#}")))?;

        let previous_provider = if self.context.context().provider.is_none() {
            self.context
                .context()
                .usage
                .last_model
                .as_deref()
                .map(|model| self.model.context_owner_id(model))
                .transpose()
                .map_err(|error| self.fail("normalize model context", format!("{error:#}")))?
        } else {
            None
        };
        if self
            .context
            .normalize_for_selection(&provider, previous_provider.as_deref(), allow_image_input)
            .map_err(|error| self.fail("normalize model context", error))?
        {
            let checkpoint = self.checkpoint().await;
            if let Err(error) = checkpoint {
                return Err(self.fail("normalize model context", format!("{error:#}")));
            }
        }

        if self.drain_async_hook_feedback() {
            self.checkpoint()
                .await
                .map_err(|error| self.fail("persist async hook feedback", format!("{error:#}")))?;
        }

        Ok(ModelStep {
            selection,
            provider,
            allow_image_input,
        })
    }

    async fn apply_reply(
        &mut self,
        model_step: &ModelStep,
        response: ModelReply,
    ) -> Result<bool, TurnError> {
        let parsed = ParsedToolCalls::from_reply(&response);
        let stream_duration_ms = response.stream_duration_ms.unwrap_or(0);
        self.context
            .append_response_items(model_step.provider.clone(), response.context_output_items());
        self.context.record_model_success(
            model_step.selection.model.clone(),
            model_step.selection.reasoning.clone(),
        );
        self.context.record_last_request_usage(
            dwo_context::LastRequestUsage {
                input_tokens: response.usage.input_tokens,
                cached_tokens: response.usage.cached_tokens,
                output_tokens: response.usage.output_tokens,
                duration_ms: stream_duration_ms,
            },
            response.usage.total_tokens,
            !parsed.remote.is_empty(),
            self.tools.schemas(),
        );
        let last_assistant_message = response.content.clone();
        let reasoning = response.transcript_reasoning();
        self.checkpoint_completion(Some(AssistantCompletion {
            turn_id: self.turn_id.clone(),
            content: response.content,
            reasoning,
            tool_calls: parsed.assistant_visible(),
        }))
        .await
        .map_err(|error| self.fail("persist response", error))?;
        self.replay_remote_tool_calls(&parsed);

        if parsed.local.is_empty() {
            let settled = self
                .settle()
                .await
                .map_err(|error| self.fail("persist checkpoint", format!("{error:#}")))?;
            if settled {
                return Ok(true);
            }
            if self.is_root {
                let (completed, wait) = oneshot::channel();
                if self
                    .actor
                    .send(ActorEvent::CheckUnsettledA2a {
                        turn_id: self.turn_id.clone(),
                        completed,
                    })
                    .is_ok()
                    && let Ok(unsettled) = wait.await
                    && !unsettled.is_empty()
                {
                    let summary = unsettled
                        .iter()
                        .map(|(round_id, requester)| {
                            format!("from={} (round_id={})", requester.as_str(), round_id)
                        })
                        .collect::<Vec<_>>()
                        .join(", ");
                    self.context.append_internal(
                        dwo_context::MessageKind::Runtime,
                        format!(
                            "<a2a_reply_required>\nYou have unsettled inbound A2A request(s) ({summary}). Call `a2a` with action=\"send\" and `to` set to the requesting session ID (or `a2a` with action=\"list\" to review them) before ending your turn.\n</a2a_reply_required>",
                        ),
                    );
                    self.checkpoint().await.map_err(|error| {
                        self.fail("persist a2a stop-hook", format!("{error:#}"))
                    })?;
                    return Ok(true);
                }
            }
            if self.stop_hook_continuations < dwo_hooks::MAX_STOP_HOOK_CONTINUATIONS {
                let mut extra = Map::new();
                extra.insert(
                    "stop_hook_active".to_string(),
                    json!(self.stop_hook_continuations > 0),
                );
                extra.insert(
                    "last_assistant_message".to_string(),
                    json!(last_assistant_message),
                );
                extra.insert("model".to_string(), json!(model_step.selection.model));
                let cb = self.async_hook_callback();
                let outcome = self
                    .hooks
                    .dispatch(
                        HookEventName::Stop,
                        &self.hook_ctx,
                        self.parent_session_id.as_deref(),
                        None,
                        None,
                        None,
                        extra,
                        Some(&cb),
                    )
                    .await;
                self.log_hook_warnings(HookEventName::Stop, &outcome.warnings);
                if outcome.is_blocked() && outcome.continue_on_block {
                    self.stop_hook_continuations = self.stop_hook_continuations.saturating_add(1);
                    let mut reason = outcome.reason.unwrap_or_else(|| {
                        "A Stop hook prevented finishing; address the issue and continue."
                            .to_string()
                    });
                    if let Some(ctx_text) = outcome.additional_context {
                        reason.push_str("\n\n");
                        reason.push_str(&ctx_text);
                    }
                    self.context.append_internal(
                        dwo_context::MessageKind::Runtime,
                        format!("<hook_stop_blocked>\n{reason}\n</hook_stop_blocked>"),
                    );
                    self.checkpoint()
                        .await
                        .map_err(|error| self.fail("persist stop hook", format!("{error:#}")))?;
                    return Ok(true);
                } else if let Some(ctx_text) = outcome.additional_context {
                    self.context.append_internal(
                        dwo_context::MessageKind::Runtime,
                        format!("<hook_context event=\"Stop\">\n{ctx_text}\n</hook_context>"),
                    );
                    self.checkpoint().await.map_err(|error| {
                        self.fail("persist stop hook context", format!("{error:#}"))
                    })?;
                }
            }
            return Ok(false);
        }

        self.run_tool_batch(model_step, parsed).await?;
        Ok(true)
    }
}
