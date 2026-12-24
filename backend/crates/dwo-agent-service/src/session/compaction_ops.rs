use std::sync::Arc;
use std::sync::atomic::Ordering;

use dwo_context::{
    ContextManager, MessageContent, MessageKind, PendingContextMessage, SessionContext,
};
use dwo_model_client::{ModelClientError, ModelReply, ModelSelection};
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

use crate::TurnId;
use crate::compaction::{self, CompactionRequest, CompactionResult};
use crate::error::SessionServiceError;
use crate::events::{
    ActiveStepSnapshot, ClientTranscriptEvent, CompactionTrigger, NotificationLevel, RuntimePhase,
    SessionCompaction, SessionEventPayload, SessionSnapshot, SessionUsageSnapshot, SessionView,
    TerminalTurnStatus,
};
use crate::session_record::SessionRecord;
use crate::turn::{BackgroundTerminalExit, SteerMessage, TurnOutcome};

use super::actor::SessionActor;
use super::helpers::{
    clean_generated_session_title, current_time_ms, normalize_context_for_model,
    retain_recent_turns, spawn_title_generation, text_preview, title_source,
};
use super::{
    ActiveCompaction, ActorControl, ActorEvent, CompactionAccepted, EndpointId,
    MAX_CONSECUTIVE_BACKGROUND_TERMINAL_WAKES, MessageId,
};

impl SessionActor {
    pub(super) async fn compact(
        &mut self,
        origin: EndpointId,
    ) -> Result<CompactionAccepted, SessionServiceError> {
        if self.phase != RuntimePhase::Idle {
            return Err(SessionServiceError::SessionBusy(
                self.record.info.id.clone(),
            ));
        }
        self.ensure_context().await?;
        let previous_usage = self.usage_snapshot();
        let requested = ModelSelection {
            model: self.record.llm.model.clone(),
            reasoning: self.record.llm.reasoning.clone(),
        };
        let selection = compaction::selection_for_compaction(
            self.context.as_ref().expect("active context"),
            requested.clone(),
            self.model.as_ref(),
        );
        let mut updated = self.full_record();
        normalize_context_for_model(
            self.model.as_ref(),
            self.tools.as_ref(),
            &mut updated,
            &selection.model,
        )?;
        updated.touch();
        self.repository.save(&updated).await?;
        self.adopt_record(updated);
        if self.usage_snapshot() != previous_usage {
            self.emit_usage_changed().await;
        }

        let compaction_id = format!("cmp_{}", uuid::Uuid::new_v4().simple());
        let cancellation = CancellationToken::new();
        let started = SessionEventPayload::Notification {
            message_id: MessageId::parse(format!("notification:compaction:{compaction_id}"))
                .unwrap_or_default(),
            turn_id: None,
            origin: Some(origin.clone()),
            category: "compaction_started".to_string(),
            level: NotificationLevel::Info,
            text: "Compacting context...".to_string(),
            data: serde_json::json!({
                "compactionId": compaction_id,
                "trigger": "manual",
            }),
        };
        self.active_compaction = Some(ActiveCompaction {
            id: compaction_id.clone(),
            started: ClientTranscriptEvent::new(started.clone()),
            cancellation: cancellation.clone(),
            origin,
        });
        self.set_phase(RuntimePhase::Compacting);
        self.broadcast_event(started).await;

        let context = ContextManager::new(self.context.as_ref().expect("active context").clone());
        let prompt_builder =
            crate::persistent::builder(&self.prompt_builder, self.record.info.persistent);
        let model = self.model.clone();
        let tools = self.tools.schemas().to_vec();
        let actor = self.actor_tx.clone();
        let id = compaction_id.clone();
        let usage_ctx = crate::compaction::CompactionUsageContext {
            session_id: self.record.info.id.clone(),
            session_title: self.record.info.title.clone(),
            tracker: crate::usage_tracker::UsageTracker::new(Arc::clone(&self.repository)),
        };
        let summary = self
            .auxiliary
            .read()
            .expect("auxiliary models lock poisoned")
            .summary_selection();
        let profile_root = self.prompt_builder.profile_root().to_path_buf();
        let hook_ctx = dwo_hooks::HookExecutionContext {
            profile_root: profile_root.clone(),
            cwd: self.record.info.cwd.clone(),
            session_id: self.record.info.id.to_string(),
        };
        let parent_session_id = self
            .record
            .info
            .parent_session_id
            .as_ref()
            .map(ToString::to_string);
        let hooks = crate::hooks::build_turn_hook_engine(
            profile_root,
            self.model.clone(),
            requested.clone(),
            Arc::clone(self.tools.policy()),
            Arc::clone(self.tools.file_edit()),
            cancellation.clone(),
        );
        tokio::spawn(async move {
            let mut pre_extra = serde_json::Map::new();
            pre_extra.insert("trigger".to_string(), serde_json::json!("manual"));
            pre_extra.insert("model".to_string(), serde_json::json!(requested.model));
            let pre_outcome = hooks
                .dispatch(
                    dwo_hooks::HookEventName::PreCompact,
                    &hook_ctx,
                    parent_session_id.as_deref(),
                    Some("manual"),
                    None,
                    None,
                    pre_extra,
                    None,
                )
                .await;
            let result = if pre_outcome.is_blocked() {
                Err(pre_outcome
                    .reason
                    .unwrap_or_else(|| "Compaction blocked by PreCompact hook".to_string()))
            } else {
                match compaction::execute(
                    context,
                    &prompt_builder,
                    &model,
                    &tools,
                    &cancellation,
                    CompactionRequest {
                        selection: requested.clone(),
                        summary,
                        trigger: CompactionTrigger::Manual,
                        budget: None,
                    },
                    Some(&usage_ctx),
                )
                .await
                {
                    Ok(mut compacted_res) => {
                        if compacted_res.compacted {
                            let mut post_extra = serde_json::Map::new();
                            post_extra.insert("trigger".to_string(), serde_json::json!("manual"));
                            post_extra.insert(
                                "compact_summary".to_string(),
                                serde_json::json!(
                                    compacted_res.summary.clone().unwrap_or_default()
                                ),
                            );
                            post_extra
                                .insert("model".to_string(), serde_json::json!(requested.model));
                            let post_outcome = hooks
                                .dispatch(
                                    dwo_hooks::HookEventName::PostCompact,
                                    &hook_ctx,
                                    parent_session_id.as_deref(),
                                    Some("manual"),
                                    None,
                                    None,
                                    post_extra,
                                    None,
                                )
                                .await;
                            if let Some(ctx_text) = post_outcome.additional_context {
                                compacted_res.context.append_internal(
                                    MessageKind::Runtime,
                                    format!(
                                        "<hook_context event=\"PostCompact\">\n{ctx_text}\n</hook_context>"
                                    ),
                                );
                            }
                        }
                        Ok(compacted_res)
                    }
                    Err(error) => Err(format!("{error:#}")),
                }
            };
            let _ = actor.send(ActorEvent::CompactionFinished {
                compaction_id: id,
                result: Box::new(result),
            });
        });
        Ok(CompactionAccepted { compaction_id })
    }

    pub(super) async fn apply_compaction_result(
        &mut self,
        compaction_id: String,
        result: Result<CompactionResult, String>,
    ) -> ActorControl {
        let Some(active) = self.active_compaction.take() else {
            return ActorControl::Continue;
        };
        if active.id != compaction_id {
            self.active_compaction = Some(active);
            return ActorControl::Continue;
        }

        let previous_usage = self.usage_snapshot();
        let cancelled = active.cancellation.is_cancelled();
        let result = if cancelled {
            Err(None)
        } else {
            let result = result.and_then(|compaction| {
                compaction
                    .with_current_mode(
                        &self.prompt_builder,
                        self.record.info.persistent,
                        self.tools.schemas(),
                    )
                    .map_err(|error| format!("{error:#}"))
            });
            match result {
                Ok(compaction) => {
                    let summary = compaction.summary.clone();
                    let compacted = compaction.compacted;
                    let mut updated = SessionRecord::from_header(
                        self.record.clone(),
                        compaction.context.into_context(),
                    );
                    updated.touch();
                    match self.repository.save(&updated).await {
                        Ok(()) => {
                            if compacted {
                                let seq = self
                                    .repository
                                    .event_sequence(&updated.info.id)
                                    .await
                                    .unwrap_or(0);
                                if let Err(error) = self
                                    .record_compaction_version(
                                        compaction_id.clone(),
                                        summary.clone(),
                                        CompactionTrigger::Manual.as_str(),
                                        seq,
                                        seq,
                                    )
                                    .await
                                {
                                    tracing::error!(
                                        event = "session.compaction_record_failed",
                                        session_id = %updated.info.id,
                                        %error,
                                        "failed to record manual compaction version"
                                    );
                                }
                            }
                            self.adopt_record(updated);
                            Ok((summary, compacted))
                        }
                        Err(error) => Err(Some(format!("persist compacted context: {error:#}"))),
                    }
                }
                Err(error) => Err(Some(error)),
            }
        };

        match result {
            Ok((summary, compacted)) => {
                self.broadcast_event(SessionEventPayload::Notification {
                    message_id: MessageId::parse(format!(
                        "notification:compaction:{compaction_id}"
                    ))
                    .unwrap_or_default(),
                    turn_id: None,
                    origin: Some(active.origin),
                    category: "compaction_completed".to_string(),
                    level: NotificationLevel::Success,
                    text: if compacted {
                        "Context compacted.".to_string()
                    } else {
                        "Nothing to compact.".to_string()
                    },
                    data: serde_json::json!({
                        "compactionId": compaction_id,
                        "summary": summary,
                        "compacted": compacted,
                    }),
                })
                .await;
            }
            Err(None) => {
                self.broadcast_event(SessionEventPayload::Notification {
                    message_id: MessageId::parse(format!(
                        "notification:compaction:{compaction_id}"
                    ))
                    .unwrap_or_default(),
                    turn_id: None,
                    origin: Some(active.origin),
                    category: "compaction_cancelled".to_string(),
                    level: NotificationLevel::Warning,
                    text: "Context compaction cancelled.".to_string(),
                    data: serde_json::json!({"compactionId": compaction_id}),
                })
                .await;
            }
            Err(Some(error)) => {
                self.broadcast_event(SessionEventPayload::Notification {
                    message_id: MessageId::parse(format!(
                        "notification:compaction:{compaction_id}"
                    ))
                    .unwrap_or_default(),
                    turn_id: None,
                    origin: Some(active.origin),
                    category: "compaction_failed".to_string(),
                    level: NotificationLevel::Error,
                    text: "Context compaction failed.".to_string(),
                    data: serde_json::json!({
                        "compactionId": compaction_id,
                        "error": error,
                    }),
                })
                .await;
            }
        }
        if self.usage_snapshot() != previous_usage {
            self.emit_usage_changed().await;
        }

        if let Some(response) = self.closing_response.take() {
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
        self.set_phase(RuntimePhase::Idle);
        self.last_activity_ms
            .store(current_time_ms(), Ordering::Release);
        self.drain_pending_terminal_exits().await;
        ActorControl::Continue
    }

    pub(super) async fn apply_generated_title(
        &mut self,
        original_title: &str,
        model: &str,
        result: Result<ModelReply, ModelClientError>,
    ) {
        self.title_cancellation = None;
        let Ok(reply) = result else {
            return;
        };
        crate::usage_tracker::UsageTracker::new(Arc::clone(&self.repository)).record(
            self.record.info.id.clone(),
            self.record.info.title.clone(),
            self.model.as_ref(),
            model,
            reply.usage,
        );
        let Some(title) = clean_generated_session_title(&reply.content) else {
            return;
        };
        if self.record.info.title != original_title {
            return;
        }

        let mut updated = self.record.clone();
        updated.set_automatic_title(title.clone());
        updated.touch();
        if self.repository.save_header(&updated).await.is_err() {
            return;
        }
        let updated_at_ms = updated.info.updated_at_ms;
        self.record = updated;
        if self.record.info.parent_session_id.is_none() {
            self.collab.update_root_title(&self.record.info.id, &title);
        }
        self.broadcast_event(SessionEventPayload::TitleChanged {
            title,
            updated_at_ms,
        })
        .await;
    }

    /// 按需重新生成标题（`session.set` 的 `regenerate_title`）：拿 transcript
    /// 里第一条用户消息当素材，走创建时自动标题同一套生成任务与落地保护
    /// （生成期间标题被改过就丢弃结果）。
    pub(super) async fn spawn_title_regeneration(&mut self) -> Result<(), SessionServiceError> {
        if self.context.is_none() {
            self.transcript = self
                .repository
                .load_transcript_tail(&self.record.info.id, 3)
                .await?;
        }
        let source = self
            .transcript
            .iter()
            .find_map(|event| match &event.payload {
                SessionEventPayload::UserPromptSubmitted { content, .. } => title_source(content),
                _ => None,
            })
            .ok_or_else(|| {
                SessionServiceError::InvalidConfig(format!(
                    "session {} has no user message to generate a title from",
                    self.record.info.id
                ))
            })?;
        if let Some(in_flight) = self.title_cancellation.take() {
            in_flight.cancel();
        }
        let auxiliary = self
            .auxiliary
            .read()
            .expect("auxiliary models lock poisoned");
        if !auxiliary.title_generation_enabled {
            return Err(SessionServiceError::InvalidConfig(
                "title generation is disabled".into(),
            ));
        }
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
            self.record.info.title.clone(),
        ));
        Ok(())
    }

    pub(super) async fn snapshot(&mut self) -> Result<SessionSnapshot, SessionServiceError> {
        let record = if self.context.is_some() {
            self.full_record()
        } else {
            let persisted = self
                .repository
                .load(&self.record.info.id)
                .await?
                .ok_or_else(|| SessionServiceError::SessionNotFound(self.record.info.id.clone()))?;
            SessionRecord::from_header(self.record.clone(), persisted.context)
        };
        Ok(SessionSnapshot {
            record,
            transcript: self.transcript.clone(),
            usage: self.usage_snapshot(),
            phase: self.phase,
            active_turn_id: self.active.as_ref().map(|active| active.id.clone()),
            active_step: self.active.as_ref().map(|active| ActiveStepSnapshot {
                turn_id: active.id.clone(),
                step_id: active.step_id,
                revision: active.step_revision,
                message_id: active.message_id.clone(),
                thought_message_id: active.thought_message_id.clone(),
                reasoning: active.partial_reasoning.clone(),
                response: active.partial_message.clone(),
            }),
            pending_permission: self.permission.snapshot(),
            terminal_views: self.terminal_views.snapshot(),
            live_terminal_ids: {
                let mut ids: Vec<String> = self.live_terminals.iter().cloned().collect();
                ids.sort();
                ids
            },
            seq: self.events.sequence(),
        })
    }

    pub(super) async fn view(&mut self, turns: usize) -> Result<SessionView, SessionServiceError> {
        let mut ids: Vec<String> = self.live_terminals.iter().cloned().collect();
        ids.sort();
        let active_step = self.active.as_ref().map(|active| ActiveStepSnapshot {
            turn_id: active.id.clone(),
            step_id: active.step_id,
            revision: active.step_revision,
            message_id: active.message_id.clone(),
            thought_message_id: active.thought_message_id.clone(),
            reasoning: active.partial_reasoning.clone(),
            response: active.partial_message.clone(),
        });
        Ok(SessionView {
            record: self.record.clone(),
            turns: Vec::new(),
            spine: Vec::new(),
            has_more_spine: false,
            spine_reset: false,
            transcript: if turns == 0 {
                Vec::new()
            } else if self.context.is_none() {
                self.repository
                    .load_transcript_tail(&self.record.info.id, turns.min(3))
                    .await?
            } else {
                let mut transcript = self.transcript.clone();
                retain_recent_turns(&mut transcript, turns.min(3));
                // Complete the watch snapshot with the latest live-only state.
                // Never append these projections to history or advance seq.
                if let Some(active) = &self.active {
                    for (step, call) in &active.tools {
                        transcript.push(ClientTranscriptEvent::new(
                            SessionEventPayload::ToolStarted {
                                turn_id: active.id.clone(),
                                call: call.clone(),
                                step_id: Some(*step),
                            },
                        ));
                    }
                    transcript.extend(active.compaction_started.iter().cloned());
                }
                if let Some(manual) = &self.active_compaction {
                    transcript.push(manual.started.clone());
                }
                transcript
            },
            usage: self.usage_snapshot(),
            phase: self.phase,
            active_turn_id: self.active.as_ref().map(|active| active.id.clone()),
            loaded: true,
            active_step,
            pending_permission: self.permission.snapshot(),
            terminal_views: self.terminal_views.snapshot(),
            live_terminal_ids: ids,
            seq: self.events.sequence(),
        })
    }

    pub(super) fn usage_snapshot(&self) -> SessionUsageSnapshot {
        let used = self.record.current_tokens;
        let limits = self.model.model_limits(&self.record.llm.model).ok();
        let size = limits
            .as_ref()
            .map(|limits| limits.context_window_tokens)
            .unwrap_or(used);
        let compact_soft_tokens = limits.as_ref().and_then(|limits| {
            limits
                .compact_soft_trigger_tokens
                .or(Some(limits.compact_trigger_tokens))
        });
        SessionUsageSnapshot {
            used,
            size,
            compact_soft_tokens,
            last_request: self.record.last_request_usage,
        }
    }

    pub(super) async fn emit_usage_changed(&mut self) {
        let usage = self.usage_snapshot();
        self.broadcast_event(SessionEventPayload::UsageChanged {
            used: usage.used,
            size: usage.size,
            last_request: usage.last_request,
        })
        .await;
    }

    pub(super) async fn record_event(
        &mut self,
        payload: SessionEventPayload,
    ) -> Result<(), SessionServiceError> {
        match &payload {
            SessionEventPayload::AssistantCompleted { content, .. }
            | SessionEventPayload::AssistantInterrupted { content, .. } => {
                self.record.info.last_answer_preview = Some(text_preview(content));
            }
            _ => {}
        }
        let event = ClientTranscriptEvent::new(payload);
        if let Err(error) = self
            .events
            .append(&self.record.info.id, std::slice::from_ref(&event))
            .await
        {
            self.event_write_failed(&error);
            return Err(error.into());
        }
        self.retain_event(event);
        Ok(())
    }

    pub(super) fn retain_event(&mut self, event: ClientTranscriptEvent) {
        let starts_turn = matches!(
            event.payload,
            SessionEventPayload::UserPromptSubmitted { .. }
                | SessionEventPayload::TurnStarted { .. }
        );
        if self.context.is_some() && event.is_history() {
            self.transcript.push(event);
        }
        if starts_turn {
            retain_recent_turns(&mut self.transcript, 3);
            if self.transcript.capacity() > self.transcript.len() * 2 + 16 {
                self.transcript.shrink_to_fit();
            }
        }
    }

    pub(super) fn event_write_failed(&self, error: &dyn std::fmt::Display) {
        tracing::error!(event="session.event_persist_failed", session_id=%self.record.info.id, %error);
        if let Some(active) = &self.active {
            active.cancellation.cancel();
        }
    }

    pub(super) async fn broadcast_event(&mut self, payload: SessionEventPayload) {
        if payload.is_durable() {
            if let Err(error) = self.record_event(payload).await {
                self.event_write_failed(&error);
            }
        } else {
            self.events
                .publish_live(self.record.info.id.clone(), payload);
        }
    }

    pub(super) async fn finish_turn(
        &mut self,
        turn_id: &TurnId,
        outcome: &TurnOutcome,
    ) -> anyhow::Result<()> {
        let active = self
            .active
            .as_ref()
            .filter(|active| active.id == *turn_id)
            .ok_or_else(|| anyhow::anyhow!("turn is no longer active"))?;
        let now = current_time_ms();
        let mut updated = self.full_record();
        updated.info.last_turn_finished_at_ms = Some(now);
        updated.info.last_turn_status = Some(match &outcome {
            TurnOutcome::Completed => TerminalTurnStatus::Completed,
            TurnOutcome::Cancelled => TerminalTurnStatus::Cancelled,
            TurnOutcome::Failed(_) => TerminalTurnStatus::Failed,
        });
        updated.touch();
        let mut events = Vec::new();
        if !active.partial_message.is_empty() || !active.partial_reasoning.is_empty() {
            if !active.partial_message.is_empty() {
                let mut context = ContextManager::new(updated.context);
                context.append_assistant(active.partial_message.clone(), Vec::new());
                updated.context = context.checkpoint(self.tools.schemas());
                updated.info.last_answer_preview = Some(text_preview(&active.partial_message));
            }
            events.push(ClientTranscriptEvent::new(
                SessionEventPayload::AssistantInterrupted {
                    message_id: active.message_id.clone(),
                    thought_message_id: active.thought_message_id.clone(),
                    turn_id: turn_id.clone(),
                    content: active.partial_message.clone(),
                    reasoning: active.partial_reasoning.clone(),
                    error_kind: if matches!(outcome, TurnOutcome::Cancelled) {
                        "cancelled"
                    } else {
                        "turn_failed"
                    }
                    .into(),
                    step_id: Some(active.step_id),
                },
            ));
        }
        events.push(ClientTranscriptEvent::new(match outcome {
            TurnOutcome::Completed => SessionEventPayload::TurnCompleted {
                turn_id: turn_id.clone(),
            },
            TurnOutcome::Cancelled => SessionEventPayload::TurnCancelled {
                turn_id: turn_id.clone(),
            },
            TurnOutcome::Failed(error) => SessionEventPayload::TurnFailed {
                turn_id: turn_id.clone(),
                error_code: Some(crate::classify_turn_error(error).to_string()),
                error: error.clone(),
            },
        }));
        let last_answer = if !active.last_turn_answer.is_empty() {
            active.last_turn_answer.clone()
        } else {
            active.partial_message.clone()
        };
        let seq = self.repository.commit(&updated, &events).await?;
        self.active.take();
        self.inbox_in_flight.clear();
        if !matches!(outcome, TurnOutcome::Completed) {
            self.pending_terminal_exits.clear();
        }
        self.permission.reject("turn finished");
        self.last_activity_ms.store(now, Ordering::Release);
        self.adopt_record(updated);
        self.set_phase(RuntimePhase::Idle);
        self.events.committed(&self.record.info.id, seq, true);
        // Turn end commits the header and the transcript event atomically, so
        // it bypasses `SessionEventHub::append`; announce the outcome here for
        // daemon-wide notification listeners.
        if let Some(event) = events.last() {
            self.events.announce(&self.record.info.id, &event.payload);
        }
        for event in events {
            self.retain_event(event);
        }
        self.collab.notify_all();
        if self.record.info.parent_session_id.is_some()
            && let Some((parent_id, body)) = self.collab.record_subagent_finished(
                &self.record.info.id,
                &self.record.info.title,
                turn_id,
                outcome,
                last_answer,
            )
            && let Some(service_ref) = self.service.clone()
        {
            // 带 relay 元数据回传：客户端把它画成「Agent 收到 <子会话> 的消息」，
            // 和 A2A 的收到行同一套样式。
            let relay = crate::SessionRelay {
                session_id: self.record.info.id.clone(),
                title: Some(self.record.info.title.clone()),
                kind: crate::SessionRelayKind::Result,
                status: None,
                about_session_id: None,
                model: Some(self.record.llm.model.clone()),
                reasoning: self.record.llm.reasoning.clone(),
            };
            tokio::spawn(async move {
                if let Some(service) = service_ref.upgrade() {
                    if service.is_stopped(&parent_id).await.unwrap_or(false) {
                        return;
                    }
                    let _ = service
                        .prompt_session_message(
                            &parent_id,
                            EndpointId::parse("subagent").expect("valid endpoint"),
                            MessageContent::text(body),
                            relay,
                        )
                        .await;
                }
            });
        }
        self.repository.shrink_memory().await;
        crate::reclaim_os_heaps();
        Ok(())
    }

    async fn record_compaction_version(
        &self,
        id: String,
        summary: Option<String>,
        trigger: &str,
        through_seq: u64,
        applied_at_seq: u64,
    ) -> anyhow::Result<()> {
        let previous = self
            .repository
            .load_compactions(&self.record.info.id)
            .await?;
        let covered_from_seq = previous
            .last()
            .map(|compaction| compaction.through_seq.saturating_add(1))
            .unwrap_or(0);
        self.repository
            .append_compaction(
                &self.record.info.id,
                &SessionCompaction {
                    id,
                    covered_from_seq,
                    through_seq,
                    applied_at_seq,
                    summary,
                    created_at_ms: current_time_ms(),
                    trigger: Some(trigger.to_string()),
                },
            )
            .await
    }

    pub(super) async fn handle_background_terminal_exited(&mut self, exit: BackgroundTerminalExit) {
        if matches!(self.phase, RuntimePhase::Cancelling | RuntimePhase::Closing) {
            return;
        }
        self.last_activity_ms
            .store(current_time_ms(), Ordering::Release);

        if self.pending_finish.is_some() || self.active_compaction.is_some() {
            self.pending_terminal_exits.push(exit);
            return;
        }

        if let Some(active) = &self.active {
            let steer = SteerMessage {
                message: PendingContextMessage::Internal(MessageContent::text(exit.model_text())),
                inbox_id: None,
                inbox_round_id: None,
                user_received_at: None,
                background_terminal: Some(exit),
            };
            if let Err(tokio::sync::mpsc::error::SendError(steer)) = active.steer.send(steer)
                && let Some(exit) = steer.background_terminal
            {
                self.pending_terminal_exits.push(exit);
            }
            return;
        }

        self.pending_terminal_exits.push(exit);
        self.drain_pending_terminal_exits().await;
    }

    pub(super) async fn drain_pending_terminal_exits(&mut self) {
        if self.pending_terminal_exits.is_empty() {
            return;
        }
        if self.phase != RuntimePhase::Idle
            || self.active.is_some()
            || self.active_compaction.is_some()
            || self.pending_finish.is_some()
        {
            return;
        }
        match self.repository.is_stopped(&self.record.info.id).await {
            Ok(true) => {
                self.pending_terminal_exits.clear();
                return;
            }
            Ok(_) => {}
            Err(error) => {
                tracing::warn!(
                    event = "session.background_terminal_contact_check_failed",
                    session_id = %self.record.info.id,
                    %error,
                    "failed to check stopped state before background terminal wakeup"
                );
                return;
            }
        }
        if self.background_terminal_wake_count >= MAX_CONSECUTIVE_BACKGROUND_TERMINAL_WAKES {
            let exits = std::mem::take(&mut self.pending_terminal_exits);
            let terminal_ids: Vec<String> =
                exits.iter().map(|exit| exit.terminal_id.clone()).collect();
            tracing::warn!(
                event = "session.background_terminal_wake_limit_reached",
                session_id = %self.record.info.id,
                limit = MAX_CONSECUTIVE_BACKGROUND_TERMINAL_WAKES,
                ?terminal_ids,
                "skipping automatic turn after consecutive background terminal wake limit"
            );
            let _ = self
                .record_event(SessionEventPayload::Notification {
                    message_id: MessageId::new(),
                    turn_id: None,
                    origin: None,
                    category: "background_terminal_wake_limit".to_string(),
                    level: NotificationLevel::Warning,
                    text: format!(
                        "Background terminal exited, but automatic continuation paused after {} consecutive wakeups. Send a message to continue.",
                        MAX_CONSECUTIVE_BACKGROUND_TERMINAL_WAKES
                    ),
                    data: serde_json::json!({
                        "limit": MAX_CONSECUTIVE_BACKGROUND_TERMINAL_WAKES,
                        "terminalIds": terminal_ids,
                    }),
                })
                .await;
            return;
        }
        let exits = std::mem::take(&mut self.pending_terminal_exits);
        if let Err(error) = self.start_background_terminal_turn(exits).await {
            tracing::error!(
                event = "session.background_terminal_wake_failed",
                session_id = %self.record.info.id,
                %error,
                "failed to start turn for completed background terminal"
            );
        }
    }

    async fn start_background_terminal_turn(
        &mut self,
        exits: Vec<BackgroundTerminalExit>,
    ) -> Result<(), SessionServiceError> {
        if exits.is_empty() {
            return Ok(());
        }
        let previous_usage = self.usage_snapshot();
        self.ensure_context().await?;
        let turn_id = TurnId::new();
        self.record.info.turn_count = self.record.info.turn_count.saturating_add(1);
        self.record.info.last_answer_preview = None;
        let mut context =
            ContextManager::new(self.context.as_ref().expect("active context").clone());
        let mut initial_events = Vec::with_capacity(exits.len() + 1);
        initial_events.push(ClientTranscriptEvent::new(
            SessionEventPayload::TurnStarted {
                turn_id: turn_id.clone(),
            },
        ));
        for exit in &exits {
            context.append_internal(MessageKind::Runtime, exit.model_text());
            initial_events.push(exit.notification_event(turn_id.clone()));
        }
        context.refresh_usage(self.tools.schemas());
        let mut updated = SessionRecord::from_header(self.record.clone(), context.into_context());
        updated.touch();
        let seq = self
            .repository
            .commit_inbox(&updated, &initial_events, &[])
            .await?;
        self.adopt_record(updated);
        self.events.committed(&self.record.info.id, seq, false);
        for event in initial_events {
            self.retain_event(event);
        }
        self.background_terminal_wake_count = self.background_terminal_wake_count.saturating_add(1);
        if self.usage_snapshot() != previous_usage {
            self.emit_usage_changed().await;
        }
        self.launch_turn(turn_id, 1);
        Ok(())
    }

    pub(super) async fn persist_context(
        &mut self,
        context: SessionContext,
        completion: Option<crate::turn::AssistantCompletion>,
        consumed_inbox: &[String],
        consumed_terminal_exits: Vec<BackgroundTerminalExit>,
        compaction_trigger: Option<CompactionTrigger>,
    ) -> anyhow::Result<()> {
        let previous_usage = self.usage_snapshot();
        let previous_compaction_count = self
            .context
            .as_ref()
            .map(|context| context.compaction.count)
            .unwrap_or(0);
        let mut updated = SessionRecord::from_header(self.record.clone(), context);
        updated.touch();
        let mut events =
            Vec::with_capacity(usize::from(completion.is_some()) + consumed_terminal_exits.len());
        let completed_answer = if let Some(completion) = completion {
            let active = self
                .active
                .as_ref()
                .filter(|active| active.id == completion.turn_id)
                .ok_or_else(|| anyhow::anyhow!("turn no longer active"))?;
            let answer_text = completion.content.clone();
            updated.info.last_answer_preview = Some(text_preview(&completion.content));
            events.push(ClientTranscriptEvent::new(
                SessionEventPayload::AssistantCompleted {
                    message_id: active.message_id.clone(),
                    thought_message_id: active.thought_message_id.clone(),
                    turn_id: completion.turn_id,
                    content: completion.content,
                    reasoning: completion.reasoning,
                    tool_calls: completion.tool_calls,
                    step_id: Some(active.step_id),
                },
            ));
            Some(answer_text)
        } else {
            None
        };
        if !consumed_terminal_exits.is_empty()
            && let Some(active) = &self.active
        {
            for exit in consumed_terminal_exits {
                events.push(exit.notification_event(active.id.clone()));
            }
        }
        let appended_count = events.len() as u64;
        let seq = self
            .repository
            .commit_inbox(&updated, &events, consumed_inbox)
            .await?;
        let compaction_count = updated.context.compaction.count;
        let compaction_summary = updated.context.compaction.summary.clone();
        self.adopt_record(updated);
        if let Some(answer_text) = completed_answer
            && let Some(active) = self.active.as_mut()
        {
            if !answer_text.trim().is_empty() {
                active.last_turn_answer = answer_text;
            }
            active.partial_message = String::new();
            active.partial_reasoning = String::new();
            active.step_id = active.step_id.saturating_add(1);
            active.step_revision = 0;
            active.message_id = MessageId::new();
            active.thought_message_id = MessageId::new();
        }
        if !events.is_empty() {
            let changes_header = events.iter().any(|event| event.payload.changes_header());
            self.events
                .committed(&self.record.info.id, seq, changes_header);
            for event in events {
                self.retain_event(event);
            }
        }
        if self.usage_snapshot() != previous_usage {
            self.emit_usage_changed().await;
        }
        if compaction_count > previous_compaction_count {
            let through_seq = seq.saturating_sub(appended_count);
            let trigger = compaction_trigger
                .unwrap_or(CompactionTrigger::Automatic)
                .as_str();
            if let Err(error) = self
                .record_compaction_version(
                    format!("cmp_{}", Uuid::new_v4().simple()),
                    compaction_summary,
                    trigger,
                    through_seq,
                    seq,
                )
                .await
            {
                tracing::error!(
                    event = "session.compaction_record_failed",
                    session_id = %self.record.info.id,
                    %error,
                    "failed to record compaction version"
                );
            }
        }
        Ok(())
    }
}
