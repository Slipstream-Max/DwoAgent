use std::time::Instant;

use dwo_context::TurnId;
use dwo_hooks::HookEventName;
use dwo_model_client::{
    ModelClientError, ModelReply, ModelSelection, ModelStreamEvent, error_kind, retry_info,
    wait_before_retry,
};
use serde_json::{Map, json};
use tokio::sync::mpsc;

use crate::MessageId;
use crate::compaction::compact;
use crate::events::{ActiveToolCall, CompactionTrigger, NotificationLevel};
use crate::session::ActorEvent;
use crate::turn::{ModelStep, TurnError, TurnExecution, TurnUpdate};

impl TurnExecution {
    pub(crate) async fn request(
        &mut self,
        model_step: &ModelStep,
    ) -> Result<ModelReply, TurnError> {
        let first = request_model(self, &model_step.selection).await;
        let original_error = match first {
            Ok(reply) => return Ok(reply),
            Err(error) => error,
        };

        if !is_context_length_exceeded(&original_error) {
            return Err(self.fail_bare(format!("{original_error:#}")));
        }

        let budget = item_budget_for(self, &model_step.selection, &original_error);
        let recovery = compact(
            self,
            model_step.selection.clone(),
            CompactionTrigger::Recovery,
            budget,
        )
        .await;
        match recovery {
            Err(error) => Err(self.fail_bare(format!("{error:#}"))),
            Ok(false) => Err(self.fail_bare(format!("{original_error:#}"))),
            Ok(true) => {
                let retry = request_model(self, &model_step.selection).await;
                retry.map_err(|error| self.fail_bare(format!("{error:#}")))
            }
        }
    }
}

async fn request_model(
    turn: &mut TurnExecution,
    selection: &ModelSelection,
) -> anyhow::Result<ModelReply> {
    {
        let mut extra = Map::new();
        extra.insert("model".to_string(), json!(selection.model));
        extra.insert("reasoning".to_string(), json!(selection.reasoning));
        extra.insert(
            "message_count".to_string(),
            json!(turn.context.model_messages().len()),
        );
        extra.insert("tool_count".to_string(), json!(turn.tools.schemas().len()));
        let cb = turn.async_hook_callback();
        let outcome = turn
            .hooks
            .dispatch(
                HookEventName::PreModelRequest,
                &turn.hook_ctx,
                turn.parent_session_id.as_deref(),
                Some(&selection.model),
                None,
                None,
                extra,
                Some(&cb),
            )
            .await;
        turn.log_hook_warnings(HookEventName::PreModelRequest, &outcome.warnings);
        if outcome.is_blocked() {
            anyhow::bail!(
                "{}",
                outcome
                    .reason
                    .unwrap_or_else(|| "Model request blocked by PreModelRequest hook".to_string())
            );
        }
        if let Some(ctx_text) = outcome.additional_context {
            turn.context.append_internal(
                dwo_context::MessageKind::Runtime,
                format!("<hook_context event=\"PreModelRequest\">\n{ctx_text}\n</hook_context>"),
            );
            turn.checkpoint().await?;
        }
    }

    let mut retry = 0;
    let retry_message_id =
        MessageId::parse(format!("notification:model-retry:{}", turn.turn_id)).unwrap_or_default();
    loop {
        // Also handles the first request after recovery or background compaction.
        if turn.update_persistent_context() {
            turn.checkpoint().await?;
        }
        let started = Instant::now();
        let messages = turn.context.model_messages();
        let message_count = messages.len();
        let tool_count = turn.tools.schemas().len();
        tracing::debug!(
            event = "model.request_started",
            session_id = %turn.session_id,
            turn_id = %turn.turn_id,
            model = %selection.model,
            reasoning = selection.reasoning.as_deref(),
            message_count,
            tool_count,
            attempt = retry + 1,
            "model request started"
        );
        let (response, partial_content, partial_reasoning, progressed) = {
            let (chunk_tx, mut chunk_rx) = mpsc::channel(1);
            let actor = turn.actor.clone();
            let event_budget = turn.event_budget.clone();
            let turn_id = turn.turn_id.clone();
            let model_call = turn.model.request_with_cache_key(
                selection.clone(),
                messages,
                Some(turn.tools.schemas()),
                Some(chunk_tx),
                turn.cancellation.clone(),
                Some(if turn.context.context().compaction.count == 0 {
                    turn.cache_key_seed
                        .as_deref()
                        .unwrap_or(turn.session_id.as_str())
                } else {
                    turn.session_id.as_str()
                }),
            );
            tokio::pin!(model_call);
            let mut partial_content = String::new();
            let mut partial_reasoning = String::new();
            let mut progressed = false;
            let response = loop {
                tokio::select! {
                    biased;
                    response = &mut model_call => {
                        while let Ok(event) = chunk_rx.try_recv() {
                            emit_model_event(
                                &actor,
                                &event_budget,
                                &turn_id,
                                event,
                                &mut partial_content,
                                &mut partial_reasoning,
                                &mut progressed,
                            ).await;
                        }
                        break response;
                    }
                    Some(event) = chunk_rx.recv() => {
                        emit_model_event(
                            &actor,
                            &event_budget,
                            &turn_id,
                            event,
                            &mut partial_content,
                            &mut partial_reasoning,
                            &mut progressed,
                        ).await;
                    }
                }
            };
            (response, partial_content, partial_reasoning, progressed)
        };
        match response {
            Ok(reply) => {
                let duration_ms = started.elapsed().as_millis() as u64;
                tracing::info!(
                    event = "model.request_completed",
                    session_id = %turn.session_id,
                    turn_id = %turn.turn_id,
                    model = %selection.model,
                    duration_ms,
                    stream_duration_ms = reply.stream_duration_ms,
                    input_tokens = reply.usage.input_tokens,
                    cached_tokens = reply.usage.cached_tokens,
                    output_tokens = reply.usage.output_tokens,
                    total_tokens = reply.usage.total_tokens,
                    tool_call_count = reply.tool_calls.len(),
                    finish_reason = ?reply.finish_reason,
                    attempt = retry + 1,
                    "model request completed"
                );
                turn.usage_tracker.record(
                    turn.session_id.clone(),
                    turn.session_title.clone(),
                    turn.model.as_ref(),
                    &selection.model,
                    reply.usage,
                );
                {
                    let mut extra = Map::new();
                    extra.insert("model".to_string(), json!(selection.model));
                    extra.insert("reasoning".to_string(), json!(selection.reasoning));
                    extra.insert("status".to_string(), json!("ok"));
                    extra.insert("duration_ms".to_string(), json!(duration_ms));
                    extra.insert("input_tokens".to_string(), json!(reply.usage.input_tokens));
                    extra.insert(
                        "cached_tokens".to_string(),
                        json!(reply.usage.cached_tokens),
                    );
                    extra.insert(
                        "output_tokens".to_string(),
                        json!(reply.usage.output_tokens),
                    );
                    extra.insert("total_tokens".to_string(), json!(reply.usage.total_tokens));
                    extra.insert("tool_call_count".to_string(), json!(reply.tool_calls.len()));
                    extra.insert(
                        "finish_reason".to_string(),
                        json!(format!("{:?}", reply.finish_reason)),
                    );
                    let cb = turn.async_hook_callback();
                    let outcome = turn
                        .hooks
                        .dispatch(
                            HookEventName::PostModelRequest,
                            &turn.hook_ctx,
                            turn.parent_session_id.as_deref(),
                            Some(&selection.model),
                            None,
                            None,
                            extra,
                            Some(&cb),
                        )
                        .await;
                    turn.log_hook_warnings(HookEventName::PostModelRequest, &outcome.warnings);
                    if let Some(ctx_text) = outcome.additional_context.clone() {
                        let _ = turn
                            .async_hook_tx
                            .send((HookEventName::PostModelRequest, ctx_text));
                    }
                    if outcome.is_blocked() {
                        anyhow::bail!(
                            "{}",
                            outcome.reason.unwrap_or_else(|| {
                                "Model response blocked by PostModelRequest hook".to_string()
                            })
                        );
                    }
                }
                return Ok(reply);
            }
            Err(error) => {
                let duration_ms = started.elapsed().as_millis() as u64;
                tracing::warn!(
                    event = "model.request_failed",
                    session_id = %turn.session_id,
                    turn_id = %turn.turn_id,
                    model = %selection.model,
                    duration_ms,
                    attempt = retry + 1,
                    error = %error,
                    "model request failed"
                );
                let status = if matches!(error, ModelClientError::Cancelled) {
                    "cancelled"
                } else {
                    "failed"
                };
                turn.emit(TurnUpdate::ToolCallsInterrupted {
                    turn_id: turn.turn_id.clone(),
                    status,
                });
                retry = next_retry_attempt(retry, progressed);
                let Some(info) = retry_info(&error, retry) else {
                    if retry > 1 {
                        turn.emit(TurnUpdate::Notification {
                            turn_id: turn.turn_id.clone(),
                            message_id: Some(retry_message_id.clone()),
                            category: "model_retry_exhausted".to_string(),
                            level: NotificationLevel::Error,
                            text: format!(
                                "Model request failed after {} attempts: {}.",
                                retry,
                                human_error_kind(&error)
                            ),
                            data: json!({
                                "attempts": retry,
                                "maxRetries": dwo_model_client::MAX_MODEL_RETRIES,
                                "errorKind": error_kind(&error),
                                "error": format!("{error:#}"),
                            }),
                        });
                    }
                    {
                        let mut extra = Map::new();
                        extra.insert("model".to_string(), json!(selection.model));
                        extra.insert("reasoning".to_string(), json!(selection.reasoning));
                        extra.insert("status".to_string(), json!(status));
                        extra.insert("duration_ms".to_string(), json!(duration_ms));
                        extra.insert("error".to_string(), json!(format!("{error:#}")));
                        let cb = turn.async_hook_callback();
                        let outcome = turn
                            .hooks
                            .dispatch(
                                HookEventName::PostModelRequest,
                                &turn.hook_ctx,
                                turn.parent_session_id.as_deref(),
                                Some(&selection.model),
                                None,
                                None,
                                extra,
                                Some(&cb),
                            )
                            .await;
                        turn.log_hook_warnings(HookEventName::PostModelRequest, &outcome.warnings);
                    }
                    return Err(error.into());
                };
                turn.emit(TurnUpdate::AssistantInterrupted {
                    turn_id: turn.turn_id.clone(),
                    content: partial_content.clone(),
                    reasoning: partial_reasoning,
                    error_kind: info.error_kind.to_string(),
                });
                if !partial_content.is_empty() {
                    turn.context.append_assistant(partial_content, Vec::new());
                }
                turn.settle().await?;
                turn.emit(TurnUpdate::Notification {
                    turn_id: turn.turn_id.clone(),
                    message_id: Some(retry_message_id.clone()),
                    category: "model_retrying".to_string(),
                    level: NotificationLevel::Warning,
                    text: format!(
                        "Model request interrupted. Retrying in {:.1}s ({}/{}).",
                        info.delay.as_secs_f64(),
                        info.retry,
                        info.max_retries
                    ),
                    data: json!({
                        "retry": info.retry,
                        "maxRetries": info.max_retries,
                        "delayMs": info.delay.as_millis() as u64,
                        "errorKind": info.error_kind,
                    }),
                });
                wait_before_retry(&info, &turn.cancellation).await?;
                if !turn.steer.is_empty() {
                    turn.settle().await?;
                }
            }
        }
    }
}

async fn emit_model_event(
    actor: &mpsc::UnboundedSender<ActorEvent>,
    budget: &std::sync::Arc<tokio::sync::Semaphore>,
    turn_id: &TurnId,
    event: ModelStreamEvent,
    partial_content: &mut String,
    partial_reasoning: &mut String,
    progressed: &mut bool,
) {
    let emit = |event| crate::session::send_buffered(actor, budget, event);
    // Any streamed event proves this attempt actually connected and produced
    // output, which counts as progress for the retry schedule.
    *progressed = true;
    match event {
        ModelStreamEvent::Notice(notice) => {
            let message_id =
                MessageId::parse(format!("notification:{}:{turn_id}", notice.category))
                    .unwrap_or_default();
            emit(TurnUpdate::Notification {
                turn_id: turn_id.clone(),
                message_id: Some(message_id),
                category: notice.category,
                level: NotificationLevel::Warning,
                text: notice.text,
                data: notice.data,
            })
            .await;
        }
        event => match event {
            ModelStreamEvent::TextDelta(delta) => {
                partial_content.push_str(&delta);
                emit(TurnUpdate::AssistantDelta {
                    turn_id: turn_id.clone(),
                    delta,
                })
                .await;
            }
            ModelStreamEvent::ReasoningDelta(delta) => {
                partial_reasoning.push_str(&delta);
                emit(TurnUpdate::AssistantReasoningDelta {
                    turn_id: turn_id.clone(),
                    delta,
                })
                .await;
            }
            ModelStreamEvent::ToolCall(call) => {
                let call = ActiveToolCall {
                    tool_call_id: call.tool_call_id,
                    tool_name: call.tool_name,
                    raw_input: call.raw_input,
                    status: call.status,
                };
                emit(TurnUpdate::ToolChanged {
                    turn_id: turn_id.clone(),
                    call,
                    during_model_response: true,
                })
                .await;
            }
            ModelStreamEvent::Notice(_) => unreachable!(),
        },
    }
}

fn human_error_kind(error: &ModelClientError) -> &'static str {
    match error_kind(error) {
        "stream_interrupted" => "connection interrupted",
        "rate_limited" => "rate limited",
        "provider_status" => "provider unavailable",
        "http" => "network request failed",
        "protocol" => "provider response was invalid",
        "invalid_response" => "provider response was invalid",
        _ => "request failed",
    }
}

fn is_context_length_exceeded(error: &anyhow::Error) -> bool {
    error
        .downcast_ref::<ModelClientError>()
        .is_some_and(ModelClientError::is_context_length_exceeded)
}

/// Build the item-count budget from an item-limit rejection. Returns `None` for
/// ordinary context-length errors, which keep using the byte-based recovery.
fn item_budget_for(
    turn: &TurnExecution,
    selection: &ModelSelection,
    error: &anyhow::Error,
) -> Option<dwo_context::ItemBudget> {
    let error = error.downcast_ref::<ModelClientError>()?;
    let ModelClientError::ContextLengthExceeded { body, .. } = error else {
        return None;
    };
    let Some(max_input_items) = dwo_model_client::parse_input_item_limit(body) else {
        tracing::debug!(
            event = "context.compaction_item_limit_parse_failed",
            body_len = body.len(),
            "context-length error did not contain a parseable item limit"
        );
        return None;
    };
    let allow_images = turn
        .model
        .supports_image_input(&selection.model)
        .unwrap_or(false);
    let Ok(current_items) =
        dwo_model_client::input_item_count(turn.context.model_messages(), allow_images)
    else {
        tracing::warn!(
            event = "context.compaction_item_count_failed",
            "failed to count input items for item-budget recovery"
        );
        return None;
    };
    if current_items <= max_input_items {
        // The reported cap is not binding; this was an ordinary context-length
        // error and the byte planner should handle it.
        return None;
    }
    Some(dwo_context::ItemBudget::new(
        max_input_items,
        current_items,
        if allow_images {
            "responses-input-image-v1"
        } else {
            "responses-input-text-v1"
        },
    ))
}

/// The retry counter tracks consecutive failures. A failed attempt that still
/// streamed output resolved its disconnect — the retry continues from the
/// partial content — so the next interruption is a new incident and starts a
/// fresh retry schedule; only attempts that fail without producing anything
/// keep escalating.
fn next_retry_attempt(retry: u32, progressed: bool) -> u32 {
    if progressed { 1 } else { retry + 1 }
}

#[cfg(test)]
mod tests {
    use super::next_retry_attempt;

    #[test]
    fn progress_restarts_the_retry_schedule() {
        assert_eq!(next_retry_attempt(0, false), 1);
        assert_eq!(next_retry_attempt(3, false), 4);
        assert_eq!(next_retry_attempt(3, true), 1);
        assert_eq!(next_retry_attempt(0, true), 1);
    }
}
