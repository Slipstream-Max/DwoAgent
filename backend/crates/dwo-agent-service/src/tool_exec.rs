use std::sync::{Arc, Mutex};
use std::time::Instant;

use dwo_hooks::{HookDecision, HookEventName};
use dwo_tools::{ExecutionContext, ToolEvent, ToolResult};
use serde_json::{Map, Value, json};
use tokio::sync::{mpsc, oneshot, watch};

use crate::collab::{SteerWake, SteerWakeKind};
use crate::session::ActorEvent;
use crate::tool_calls::{ParsedToolCalls, call_identity};
use crate::turn::{ModelStep, SteerMessage, TurnError, TurnExecution, TurnUpdate};

fn buffer_steer(
    buffered: &mut Vec<SteerMessage>,
    wait_interrupt: &watch::Sender<bool>,
    steer_wake: &watch::Sender<Option<SteerWake>>,
    wake_seq: &mut u64,
    message: SteerMessage,
) {
    if message.user_received_at.is_some() {
        wait_interrupt.send_if_modified(|current| {
            if *current {
                return false;
            }
            *current = true;
            true
        });
        *wake_seq = wake_seq.saturating_add(1);
        let _ = steer_wake.send(Some(SteerWake {
            seq: *wake_seq,
            kind: SteerWakeKind::UserSteer,
        }));
    } else if let Some(exit) = &message.background_terminal {
        *wake_seq = wake_seq.saturating_add(1);
        let _ = steer_wake.send(Some(SteerWake {
            seq: *wake_seq,
            kind: SteerWakeKind::BackgroundTaskExited {
                task_id: exit.terminal_id.clone(),
            },
        }));
    } else if message.inbox_id.is_some() {
        *wake_seq = wake_seq.saturating_add(1);
        let _ = steer_wake.send(Some(SteerWake {
            seq: *wake_seq,
            kind: SteerWakeKind::AgentInbox {
                round_id: message.inbox_round_id.clone(),
            },
        }));
    }
    buffered.push(message);
}

fn drain_queued_steer(
    steer: &mut mpsc::UnboundedReceiver<SteerMessage>,
    wait_interrupt: &watch::Sender<bool>,
    steer_wake: &watch::Sender<Option<SteerWake>>,
    wake_seq: &mut u64,
    buffered: &mut Vec<SteerMessage>,
) {
    // Only drain what is already queued; a continuing stream of prompts must
    // not starve the batch or its cancellation branch.
    for _ in 0..steer.len() {
        if let Ok(message) = steer.try_recv() {
            buffer_steer(buffered, wait_interrupt, steer_wake, wake_seq, message);
        } else {
            break;
        }
    }
}

impl TurnExecution {
    pub(crate) fn replay_remote_tool_calls(&self, parsed: &ParsedToolCalls) {
        for call in &parsed.remote_display {
            let mut started = call.clone();
            started.status = "in_progress".to_string();
            self.emit(TurnUpdate::ToolChanged {
                turn_id: self.turn_id.clone(),
                call: started,
                during_model_response: false,
            });
            let raw_output = parsed
                .remote
                .iter()
                .find(|raw| raw.get("id").and_then(Value::as_str) == Some(&call.tool_call_id))
                .and_then(|raw| raw.get("arguments"))
                .cloned()
                .unwrap_or(Value::Null);
            self.emit(TurnUpdate::ToolCompleted {
                turn_id: self.turn_id.clone(),
                result: ToolResult {
                    tool_call_id: call.tool_call_id.clone(),
                    tool_name: call.tool_name.clone(),
                    output: raw_output,
                    model: String::new(),
                    model_context: Vec::new(),
                },
            });
        }
    }

    pub(crate) async fn run_tool_batch(
        &mut self,
        model_step: &ModelStep,
        parsed: ParsedToolCalls,
    ) -> Result<(), TurnError> {
        for mut call in parsed
            .local_display
            .into_iter()
            .filter(|call| call.tool_name != "todo")
        {
            call.status = "in_progress".to_string();
            self.emit(TurnUpdate::ToolChanged {
                turn_id: self.turn_id.clone(),
                call,
                during_model_response: false,
            });
        }

        let mut execution = ExecutionContext::new(self.config.borrow().mode);
        execution.confirmation = Some(self.permission.confirmation_handler());
        execution.allow_image_input = model_step.allow_image_input;
        execution.session_id = Some(self.session_id.to_string());
        execution.session_title = Some(self.session_title.clone());
        let page_actor = self.actor.clone();
        let page_turn = self.turn_id.clone();
        execution.genui_page = Some(Arc::new(move |request| {
            let actor = page_actor.clone();
            let turn_id = page_turn.clone();
            Box::pin(async move {
                let (completed, wait) = oneshot::channel();
                actor
                    .send(ActorEvent::GenUiPage {
                        turn_id,
                        request,
                        completed,
                    })
                    .map_err(|_| "session actor stopped".to_string())?;
                wait.await
                    .map_err(|_| "session actor dropped Genui request".to_string())?
            })
        }));
        let todo_actor = self.actor.clone();
        let todo_turn_id = self.turn_id.clone();
        execution.todo = Some(Arc::new(move |request| {
            let actor = todo_actor.clone();
            let turn_id = todo_turn_id.clone();
            Box::pin(async move {
                let (completed, wait) = oneshot::channel();
                actor
                    .send(ActorEvent::Todo {
                        turn_id,
                        request,
                        completed,
                    })
                    .map_err(|_| "session actor stopped".to_string())?;
                wait.await
                    .map_err(|_| "session actor dropped todo request".to_string())?
            })
        }));
        let actor = self.actor.clone();
        let telemetry_turn_id = self.turn_id.clone();
        let started_terminals: Arc<Mutex<Vec<(String, String)>>> = Arc::new(Mutex::new(Vec::new()));
        let telemetry_terminals = started_terminals.clone();
        let budget = self.event_budget.clone();
        execution.events = Some(Arc::new(move |event| {
            let actor = actor.clone();
            let budget = budget.clone();
            let telemetry_turn_id = telemetry_turn_id.clone();
            let telemetry_terminals = telemetry_terminals.clone();
            Box::pin(async move {
                if let ToolEvent::TerminalOpened {
                    tool_call_id,
                    terminal_id,
                    ..
                } = &event
                    && let Ok(mut started) = telemetry_terminals.lock()
                {
                    started.push((tool_call_id.clone(), terminal_id.to_string()));
                }
                crate::session::send_buffered(
                    &actor,
                    &budget,
                    TurnUpdate::ToolTelemetry {
                        turn_id: telemetry_turn_id,
                        event,
                    },
                )
                .await;
            })
        }));

        let total_calls = parsed.local.len();
        let mut results_by_index: Vec<Option<ToolResult>> = vec![None; total_calls];
        let mut pre_hook_contexts: Vec<Option<String>> = vec![None; total_calls];
        let mut runnable_entries: Vec<(usize, Value, Value)> = Vec::with_capacity(total_calls);
        let mut hard_stop_error: Option<String> = None;

        for (idx, mut call) in parsed.local.into_iter().enumerate() {
            let (tool_call_id, tool_name) = call_identity(&call);
            let tool_input = crate::hooks::tool_arguments_value(&call);
            let mut extra = Map::new();
            extra.insert("tool_call_id".to_string(), json!(tool_call_id));
            let cb = self.async_hook_callback();
            let outcome = self
                .hooks
                .dispatch(
                    HookEventName::PreToolUse,
                    &self.hook_ctx,
                    self.parent_session_id.as_deref(),
                    Some(&tool_name),
                    Some(&tool_name),
                    Some(&tool_input),
                    extra,
                    Some(&cb),
                )
                .await;
            self.log_hook_warnings(HookEventName::PreToolUse, &outcome.warnings);
            if let Some(ctx_text) = outcome.additional_context {
                pre_hook_contexts[idx] = Some(ctx_text);
            }
            match outcome.decision {
                HookDecision::Deny => {
                    let reason = outcome
                        .reason
                        .unwrap_or_else(|| "Blocked by PreToolUse hook".to_string());
                    if !outcome.continue_on_block && hard_stop_error.is_none() {
                        hard_stop_error = Some(reason.clone());
                    }
                    let mut model_text = format!("Tool call blocked by PreToolUse hook: {reason}");
                    if let Some(ctx_text) = pre_hook_contexts[idx].take() {
                        model_text.push_str(&format!(
                            "\n\n<hook_context event=\"PreToolUse\">\n{ctx_text}\n</hook_context>"
                        ));
                    }
                    results_by_index[idx] = Some(ToolResult {
                        tool_call_id,
                        tool_name: tool_name.clone(),
                        output: json!({
                            "tool": tool_name,
                            "status": "blocked",
                            "error": reason,
                            "blockedByHook": true,
                        }),
                        model: model_text,
                        model_context: Vec::new(),
                    });
                }
                HookDecision::Allow => {
                    self.permission.preapprove(&tool_call_id);
                    if let Some(updated) = &outcome.updated_input {
                        crate::hooks::merge_updated_tool_input(&mut call, updated);
                    }
                    let effective_input = crate::hooks::tool_arguments_value(&call);
                    runnable_entries.push((idx, call, effective_input));
                }
                HookDecision::Ask | HookDecision::None => {
                    if let Some(updated) = &outcome.updated_input {
                        crate::hooks::merge_updated_tool_input(&mut call, updated);
                    }
                    let effective_input = crate::hooks::tool_arguments_value(&call);
                    runnable_entries.push((idx, call, effective_input));
                }
            }
        }

        let tool_count = total_calls;
        let tools_started = Instant::now();
        tracing::info!(
            event = "tool.batch_started",
            session_id = %self.session_id,
            turn_id = %self.turn_id,
            tool_count,
            "tool batch started"
        );
        let mut buffered_steer = Vec::new();
        let runnable_raw_calls: Vec<Value> = runnable_entries
            .iter()
            .map(|(_, call, _)| call.clone())
            .collect();
        let executed_results = if runnable_raw_calls.is_empty() {
            Vec::new()
        } else {
            let (wait_interrupt_tx, wait_interrupt_rx) = watch::channel(false);
            let (steer_wake_tx, steer_wake_rx) = watch::channel(None);
            let mut wake_seq = 0u64;
            execution.wait_interrupt = Some(wait_interrupt_rx.clone());
            if let Some(service) = &self.service {
                execution.wait = Some(crate::collab::build_wait_handler(
                    service.clone(),
                    self.session_id.clone(),
                    self.tools.terminals().clone(),
                    wait_interrupt_rx.clone(),
                    steer_wake_rx,
                    self.cancellation.clone(),
                ));
                if self.is_root {
                    execution.subagent = Some(crate::collab::build_subagent_handler(
                        service.clone(),
                        self.session_id.clone(),
                        wait_interrupt_rx.clone(),
                        self.cancellation.clone(),
                    ));
                    execution.a2a = Some(crate::collab::build_a2a_handler(
                        service.clone(),
                        self.session_id.clone(),
                    ));
                }
            }
            drain_queued_steer(
                &mut self.steer,
                &wait_interrupt_tx,
                &steer_wake_tx,
                &mut wake_seq,
                &mut buffered_steer,
            );
            let batch = self
                .tools
                .execute_batch(runnable_raw_calls.clone(), &execution);
            tokio::pin!(batch);
            let mut steer_open = true;
            loop {
                tokio::select! {
                    _ = self.cancellation.cancelled() => {
                        let started = started_terminals
                            .lock()
                            .map(|started| started.clone())
                            .unwrap_or_default();
                        break unrecorded_results(&runnable_raw_calls, &started);
                    }
                    results = &mut batch => break results,
                    message = self.steer.recv(), if steer_open => {
                        if let Some(message) = message {
                            buffer_steer(
                                &mut buffered_steer,
                                &wait_interrupt_tx,
                                &steer_wake_tx,
                                &mut wake_seq,
                                message,
                            );
                        } else {
                            steer_open = false;
                        }
                    }
                }
            }
        };

        let run_post_hooks = !self.cancellation.is_cancelled();
        for ((idx, _call, effective_input), mut result) in
            runnable_entries.into_iter().zip(executed_results)
        {
            if let Some(ctx_text) = pre_hook_contexts[idx].take() {
                if result.model.is_empty() {
                    result.model = result.output.to_string();
                }
                result.model.push_str(&format!(
                    "\n\n<hook_context event=\"PreToolUse\">\n{ctx_text}\n</hook_context>"
                ));
            }
            if run_post_hooks {
                let is_error = matches!(
                    result.output.get("status").and_then(Value::as_str),
                    Some("error" | "failed" | "blocked" | "denied")
                ) || result.output.get("error").is_some_and(|v| !v.is_null());
                let mut extra = Map::new();
                extra.insert("tool_call_id".to_string(), json!(result.tool_call_id));
                extra.insert("tool_response".to_string(), result.output.clone());
                extra.insert("tool_result_text".to_string(), json!(result.model));
                extra.insert("is_error".to_string(), json!(is_error));
                let cb = self.async_hook_callback();
                let outcome = self
                    .hooks
                    .dispatch(
                        HookEventName::PostToolUse,
                        &self.hook_ctx,
                        self.parent_session_id.as_deref(),
                        Some(&result.tool_name),
                        Some(&result.tool_name),
                        Some(&effective_input),
                        extra,
                        Some(&cb),
                    )
                    .await;
                self.log_hook_warnings(HookEventName::PostToolUse, &outcome.warnings);
                if let Some(overwrite) = outcome.overwrite_result.clone() {
                    result.model = overwrite;
                }
                if let Some(ctx_text) = outcome.additional_context.clone() {
                    if result.model.is_empty() {
                        result.model = result.output.to_string();
                    }
                    result.model.push_str(&format!(
                        "\n\n<hook_context event=\"PostToolUse\">\n{ctx_text}\n</hook_context>"
                    ));
                }
                if outcome.is_blocked() {
                    let reason = outcome
                        .reason
                        .unwrap_or_else(|| "PostToolUse hook reported an issue".to_string());
                    if result.model.is_empty() {
                        result.model = result.output.to_string();
                    }
                    result.model.push_str(&format!(
                        "\n\n<hook_post_tool_feedback>\n{reason}\n</hook_post_tool_feedback>"
                    ));
                    if !outcome.continue_on_block && hard_stop_error.is_none() {
                        hard_stop_error = Some(reason);
                    }
                }
            }
            results_by_index[idx] = Some(result);
        }

        let tool_results: Vec<ToolResult> = results_by_index.into_iter().flatten().collect();

        let context_results = tool_results
            .iter()
            .map(ToolResult::context_record)
            .collect::<Vec<_>>();
        for result in &tool_results {
            tracing::info!(
                event = "tool.call_completed",
                session_id = %self.session_id,
                turn_id = %self.turn_id,
                tool_call_id = %result.tool_call_id,
                tool = %result.tool_name,
                status = result.output.get("status").and_then(|value| value.as_str()),
                "tool call completed"
            );
            if result.tool_name == "rest"
                && let Some(wake) = result.output.get("current_time").and_then(Value::as_str)
            {
                self.persistent.record_rest(&result.tool_call_id, wake);
            }
            if result.tool_name != "todo" {
                self.emit(TurnUpdate::ToolCompleted {
                    turn_id: self.turn_id.clone(),
                    result: result.clone(),
                });
            }
        }
        tracing::info!(
            event = "tool.batch_completed",
            session_id = %self.session_id,
            turn_id = %self.turn_id,
            tool_count = tool_results.len(),
            duration_ms = tools_started.elapsed().as_millis() as u64,
            "tool batch completed"
        );
        self.context.append_tool_batch(context_results);

        if self.cancellation.is_cancelled() {
            buffered_steer.retain(|steer| steer.background_terminal.is_none());
        }
        let settled = self.settle_with_steer(buffered_steer).await;
        settled.map_err(|error| self.fail("persist checkpoint", format!("{error:#}")))?;

        if self.cancellation.is_cancelled() {
            return Err(TurnError::Cancelled);
        }
        if let Some(error) = hard_stop_error {
            return Err(TurnError::Failed(error));
        }
        Ok(())
    }
}

fn unrecorded_results(calls: &[Value], started_terminals: &[(String, String)]) -> Vec<ToolResult> {
    calls
        .iter()
        .map(|call| {
            let (tool_call_id, tool_name) = call_identity(call);
            let task_id = task_id_for(call, &tool_call_id, started_terminals);
            let mut output = json!({
                "tool": tool_name,
                "kind": "other",
                "status": "cancelled",
                "error": "turn cancelled",
                "note": "the operation may have executed; its result was not recorded",
            });
            if let Some(task_id) = &task_id {
                output["task_id"] = json!(task_id);
                output["terminal_id"] = json!(task_id);
            }
            ToolResult {
                tool_call_id,
                tool_name: tool_name.clone(),
                output,
                model: unrecorded_model_note(&tool_name, task_id.as_deref()),
                model_context: Vec::new(),
            }
        })
        .collect()
}

fn task_id_for(
    call: &Value,
    tool_call_id: &str,
    started_terminals: &[(String, String)],
) -> Option<String> {
    if let Some((_, terminal_id)) = started_terminals
        .iter()
        .rev()
        .find(|(call_id, _)| call_id == tool_call_id)
    {
        return Some(terminal_id.clone());
    }
    let arguments = call.get("arguments")?;
    let extract = |object: &serde_json::Map<String, Value>| {
        object
            .get("task_id")
            .and_then(Value::as_str)
            .filter(|id| !id.trim().is_empty())
            .map(str::to_string)
    };
    match arguments {
        Value::Object(object) => extract(object),
        Value::String(text) => serde_json::from_str::<Value>(text)
            .ok()?
            .as_object()
            .and_then(extract),
        _ => None,
    }
}

fn unrecorded_model_note(tool_name: &str, task_id: Option<&str>) -> String {
    match (tool_name, task_id) {
        ("run_task" | "manage_task", Some(task_id)) => format!(
            "The turn was cancelled while this task operation was pending; it may have already run. Check task {task_id} with manage_task before repeating it."
        ),
        ("run_task" | "manage_task", None) => "The turn was cancelled while this task operation was pending; it may have already run. Check active tasks with manage_task before repeating it.".to_string(),
        ("file_edit", _) => "The turn was cancelled while this file_edit was pending; the patch may have already been applied but its result was not recorded. Check the affected files before sending another patch.".to_string(),
        ("read_file", _) => "The turn was cancelled before this read completed; no result was recorded.".to_string(),
        _ => "The turn was cancelled while this operation was pending; it may have already executed but its result was not recorded. Verify the current state before repeating it.".to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test(start_paused = true)]
    async fn user_steer_triggers_immediate_wait_interrupt() {
        use dwo_context::PendingContextMessage;
        use std::time::Duration;

        let (tx, mut steer) = mpsc::unbounded_channel();
        let (interrupt_tx, interrupt_rx) = watch::channel(false);
        let (wake_tx, wake_rx) = watch::channel(None);
        let mut wake_seq = 0;
        let mut buffered = Vec::new();
        let arrival = tokio::time::Instant::now();
        tx.send(SteerMessage {
            message: PendingContextMessage::Internal("internal".into()),
            inbox_id: Some("first".into()),
            inbox_round_id: Some("round-1".into()),
            user_received_at: None,
            background_terminal: None,
        })
        .unwrap();
        drain_queued_steer(
            &mut steer,
            &interrupt_tx,
            &wake_tx,
            &mut wake_seq,
            &mut buffered,
        );
        assert!(!*interrupt_rx.borrow());
        assert_eq!(
            wake_rx.borrow().as_ref().map(|w| &w.kind),
            Some(&SteerWakeKind::AgentInbox {
                round_id: Some("round-1".into())
            })
        );

        tx.send(SteerMessage {
            message: PendingContextMessage::User("please respond".into()),
            inbox_id: None,
            inbox_round_id: None,
            user_received_at: Some(arrival),
            background_terminal: None,
        })
        .unwrap();
        tokio::time::advance(Duration::from_secs(3)).await;
        tx.send(SteerMessage {
            message: PendingContextMessage::User("another question".into()),
            inbox_id: None,
            inbox_round_id: None,
            user_received_at: Some(tokio::time::Instant::now()),
            background_terminal: None,
        })
        .unwrap();
        drain_queued_steer(
            &mut steer,
            &interrupt_tx,
            &wake_tx,
            &mut wake_seq,
            &mut buffered,
        );

        assert!(*interrupt_rx.borrow());
        assert_eq!(
            wake_rx.borrow().as_ref().map(|w| &w.kind),
            Some(&SteerWakeKind::UserSteer)
        );
        assert_eq!(buffered.len(), 3);
        assert_eq!(buffered[0].inbox_id.as_deref(), Some("first"));
        assert_eq!(buffered[1].user_received_at, Some(arrival));
        assert_eq!(
            buffered[2].user_received_at,
            Some(arrival + Duration::from_secs(3))
        );
    }

    #[test]
    fn unrecorded_run_task_names_the_started_task() {
        let call = json!({"id":"call-1","name":"run_task","arguments":{"command":"echo hi","description":"Echo"}});
        let started = vec![("call-1".to_string(), "task-9".to_string())];
        let results = unrecorded_results(&[call], &started);
        assert_eq!(results[0].tool_name, "run_task");
        assert_eq!(results[0].output["status"], "cancelled");
        assert_eq!(results[0].output["task_id"], "task-9");
        assert!(results[0].model.contains("task-9"));
    }

    #[test]
    fn unrecorded_manage_task_reuses_the_target_task() {
        let call = json!({"id":"call-2","name":"manage_task","arguments":{"action":"input","task_id":"task-3","input":"y"}});
        let results = unrecorded_results(&[call], &[]);
        assert_eq!(results[0].output["task_id"], "task-3");
        assert!(results[0].model.contains("task-3"));
    }

    #[test]
    fn unrecorded_file_edit_asks_to_check_the_files() {
        let call = json!({"id":"call-3","name":"file_edit","arguments":{"patch":"*** Begin Patch\n*** End Patch"}});
        let results = unrecorded_results(&[call], &[]);
        assert_eq!(
            results[0].output["note"],
            "the operation may have executed; its result was not recorded"
        );
        assert!(results[0].model.contains("may have already been applied"));
    }

    #[test]
    fn unrecorded_read_file_is_harmless() {
        let call = json!({"id":"call-4","name":"read_file","arguments":{"path":"a.txt"}});
        let results = unrecorded_results(&[call], &[]);
        assert!(results[0].model.contains("no result was recorded"));
    }
}
