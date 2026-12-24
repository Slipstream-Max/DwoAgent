use super::*;

pub(crate) async fn handle_session_event(
    runtime: &AcpRuntime,
    cx: &AcpConnection,
    session_id: &str,
    endpoint_id: &str,
    frame: Value,
) {
    let Some(payload) = frame.get("params").and_then(|event| event.get("payload")) else {
        return;
    };
    let kind = payload.get("kind").and_then(Value::as_str).unwrap_or("");
    if kind == "plan_updated" {
        if let Some(plan) = payload.get("plan") {
            send_plan_update(
                cx,
                session_id,
                plan,
                payload
                    .get("cleared")
                    .and_then(Value::as_bool)
                    .unwrap_or(false),
            );
        }
        return;
    }
    match kind {
        "step_snapshot" => send_step_snapshot(cx, session_id, &payload["step"]),
        "assistant_delta" => {
            if let (Some(message_id), Some(delta)) = (
                payload.get("message_id").and_then(Value::as_str),
                payload.get("delta").and_then(Value::as_str),
            ) {
                send_agent_chunk(cx, session_id, message_id, payload, delta);
            }
        }
        "assistant_reasoning_delta" => {
            if let (Some(message_id), Some(delta)) = (
                payload.get("message_id").and_then(Value::as_str),
                payload.get("delta").and_then(Value::as_str),
            ) {
                send_thought_chunk(cx, session_id, message_id, payload, delta);
            }
        }
        "user_prompt_submitted" => {
            let source = payload.get("source");
            if source.is_none()
                && payload.get("origin").and_then(Value::as_str) == Some(endpoint_id)
            {
                return;
            }
            if let (Some(message_id), Some(content)) = (
                payload.get("message_id").and_then(Value::as_str),
                payload.get("content"),
            ) {
                send_user_message(
                    cx,
                    session_id,
                    message_id,
                    content,
                    source,
                    payload.get("relay"),
                    payload.get("turn_id").and_then(Value::as_str),
                    payload.get("before_step").and_then(Value::as_u64),
                );
            }
        }
        "assistant_completed" => {
            let step = cx.step(session_id, payload);
            send_assistant_completed(cx, session_id, payload, step);
        }
        "assistant_interrupted" => {
            let step = cx.step(session_id, payload);
            send_assistant_interrupted(cx, session_id, payload, step);
        }
        "notification" => {
            send_notification(cx, session_id, payload);
            if let Some(completion) = compaction_prompt_completion(payload) {
                complete_prompt(runtime, session_id, completion).await;
            }
        }
        "turn_started" => send_state(
            cx,
            session_id,
            StateUpdate::Running(RunningStateUpdate::new().meta(user_message_meta(
                None,
                None,
                payload["turn_id"].as_str(),
                None,
            ))),
        ),
        "tool_started" => {
            let step = cx.tool_step(session_id, payload);
            send_tool_started(cx, session_id, payload, step);
        }
        "tool_updated" => {
            let step = cx.tool_step(session_id, payload);
            send_tool_updated(cx, session_id, payload, step);
        }
        "tool_completed" => {
            let step = cx.tool_step(session_id, payload);
            send_tool_completed(cx, session_id, payload, step);
        }
        "terminal_opened" => send_terminal_opened(cx, session_id, payload),
        "terminal_output" => send_terminal_output(cx, session_id, payload),
        "terminal_exited" => send_terminal_exited(cx, session_id, payload),
        "file_read" => send_file_read(cx, session_id, payload),
        "file_changed" => send_file_changed(cx, session_id, payload),
        "permission_requested" => {
            send_state(
                cx,
                session_id,
                StateUpdate::RequiresAction(RequiresActionStateUpdate::new()),
            );
            let permission_runtime = runtime.clone();
            let cx = cx.clone();
            let session_id = session_id.to_string();
            let endpoint_id = endpoint_id.to_string();
            let payload = payload.clone();
            let _ = cx.inner.clone().spawn(async move {
                if let Err(error) = resolve_permission(
                    &permission_runtime,
                    &cx,
                    &session_id,
                    &endpoint_id,
                    &payload,
                )
                .await
                {
                    tracing::error!(
                        event = "acp.permission_failed",
                        error = %format!("{error:#}"),
                        "ACP permission resolution failed"
                    );
                }
                Ok(())
            });
        }
        "questionnaire_requested" => {
            if let Some(questionnaire_id) = payload.get("questionnaire_id").and_then(Value::as_str)
            {
                spawn_questionnaire_delivery(
                    runtime,
                    cx,
                    session_id,
                    endpoint_id,
                    questionnaire_id.to_string(),
                    payload
                        .get("questions")
                        .cloned()
                        .unwrap_or_else(|| Value::Array(Vec::new())),
                );
            }
        }
        "questionnaire_resolved" => {
            if let Some(questionnaire_id) = payload.get("questionnaire_id").and_then(Value::as_str)
            {
                send_elicitation_complete(cx, questionnaire_id);
            }
        }
        "permission_resolved" => send_state(
            cx,
            session_id,
            StateUpdate::Running(RunningStateUpdate::new()),
        ),
        "turn_completed" => {
            send_idle(cx, session_id, StopReason::EndTurn);
            complete_prompt(runtime, session_id, Ok(StopReason::EndTurn)).await;
        }
        "turn_cancelled" => {
            send_system_notification(
                cx,
                session_id,
                &format!(
                    "turn-cancelled:{}",
                    payload
                        .get("turn_id")
                        .and_then(Value::as_str)
                        .unwrap_or("unknown")
                ),
                payload.get("turn_id").and_then(Value::as_str),
                "turn_cancelled",
                "info",
                "Turn cancelled.",
                json!({}),
            );
            send_idle(cx, session_id, StopReason::Cancelled);
            complete_prompt(runtime, session_id, Ok(StopReason::Cancelled)).await;
        }
        "turn_failed" => {
            let error = payload
                .get("error")
                .and_then(Value::as_str)
                .unwrap_or("turn failed")
                .to_string();
            send_system_notification(
                cx,
                session_id,
                &format!(
                    "turn-failed:{}",
                    payload
                        .get("turn_id")
                        .and_then(Value::as_str)
                        .unwrap_or("unknown")
                ),
                payload.get("turn_id").and_then(Value::as_str),
                "turn_failed",
                "error",
                &error,
                json!({"error": &error, "errorKind": "turn_failed"}),
            );
            send_idle(cx, session_id, error_stop_reason(Some(&error)));
            complete_prompt(runtime, session_id, Err(error)).await;
        }
        "config_changed" => {
            let config_runtime = runtime.clone();
            let cx = cx.clone();
            let session_id = session_id.to_string();
            let _ = cx.inner.clone().spawn(async move {
                match session_config_options(&config_runtime, &session_id).await {
                    Ok(options) => {
                        send_update(
                            &cx,
                            &session_id,
                            SessionUpdate::ConfigOptionUpdate(ConfigOptionUpdate::new(options)),
                        );
                    }
                    Err(error) => tracing::warn!(
                        event = "acp.config_refresh_failed",
                        error = %format!("{error:#}"),
                        "refresh ACP config options failed"
                    ),
                }
                Ok(())
            });
        }
        "usage_changed" => {
            if let (Some(used), Some(size)) = (
                payload.get("used").and_then(Value::as_u64),
                payload.get("size").and_then(Value::as_u64),
            ) {
                send_usage_update(
                    cx,
                    session_id,
                    used,
                    size,
                    payload.get("last_request").filter(|v| v.is_object()),
                );
            }
        }
        "title_changed" => {
            if let Some(title) = payload.get("title").and_then(Value::as_str) {
                send_session_info_update(
                    cx,
                    session_id,
                    title,
                    payload.get("updated_at_ms").and_then(Value::as_u64),
                );
            }
        }
        _ => {}
    }
}

pub(crate) fn error_stop_reason(message: Option<&str>) -> StopReason {
    let reason = match message.filter(|m| !m.is_empty()) {
        Some(message) => ErrorStopReason::new().error(
            agent_client_protocol::v2::schema::Error::internal_error().data(message.to_string()),
        ),
        None => ErrorStopReason::new(),
    };
    StopReason::Error(reason)
}

pub(crate) async fn complete_prompt(
    runtime: &AcpRuntime,
    session_id: &str,
    completion: PromptCompletion,
) {
    if let Some(waiter) = runtime.prompt_waiters.lock().await.remove(session_id) {
        let _ = waiter.send(completion);
    }
}

/// Complete the ACP prompt waiting on a manual compaction when the session
/// reports a terminal compaction state (completed, cancelled, or failed).
///
/// Automatic compactions run inside a turn and their notifications carry the
/// turn's id; those must never resolve that turn's in-flight prompt request
/// (the client would otherwise render the turn as finished while it is still
/// running). Only session-level (manual `/compact`) notifications may complete
/// a prompt.
pub(crate) fn compaction_prompt_completion(payload: &Value) -> Option<PromptCompletion> {
    if payload
        .get("turn_id")
        .is_some_and(|turn_id| !turn_id.is_null())
    {
        return None;
    }
    match payload.get("category").and_then(Value::as_str) {
        Some("compaction_completed") => Some(Ok(StopReason::EndTurn)),
        Some("compaction_cancelled") => Some(Ok(StopReason::Cancelled)),
        Some("compaction_failed") => Some(Err(payload
            .get("data")
            .and_then(|data| data.get("error"))
            .and_then(Value::as_str)
            .unwrap_or("context compaction failed")
            .to_string())),
        _ => None,
    }
}

pub(crate) async fn session_config_options(
    runtime: &AcpRuntime,
    session_id: &str,
) -> Result<Vec<SessionConfigOption>> {
    let snapshot = runtime.session_options(session_id).await?;
    build_session_config_options(snapshot)
}

pub(crate) fn build_session_config_options(
    mut snapshot: SessionOptions,
) -> Result<Vec<SessionConfigOption>> {
    // Keep a stale selection visible so a catalog reload cannot prevent the
    // client from displaying the new options and selecting a replacement.
    if !snapshot
        .models
        .iter()
        .any(|model| model.id == snapshot.config.model)
    {
        snapshot.models.push(ipc_schema::SessionModelOption {
            id: snapshot.config.model.clone(),
            name: format!("{} (unavailable)", snapshot.config.model),
            provider: snapshot
                .config
                .model
                .split_once('/')
                .map_or("", |(provider, _)| provider)
                .to_string(),
            reasoning: Vec::new(),
            default_reasoning: "auto".to_string(),
        });
    }
    let model = snapshot
        .models
        .iter()
        .find(|model| model.id == snapshot.config.model)
        .with_context(|| format!("session model disappeared: {}", snapshot.config.model))?;
    let reasoning = snapshot
        .config
        .reasoning
        .clone()
        .unwrap_or_else(|| model.default_reasoning.clone());
    let mut reasoning_options = model.reasoning.clone();
    if !reasoning_options
        .iter()
        .any(|option| option.id == reasoning)
    {
        reasoning_options.push(ipc_schema::ReasoningOption {
            id: reasoning.clone(),
            name: if snapshot.config.reasoning.is_some() {
                format!("{reasoning} (unavailable)")
            } else {
                reasoning.clone()
            },
        });
    }
    let policy = snapshot.config.mode.as_str();

    // Group models by provider, preserving the catalog order.
    let mut provider_order: Vec<String> = Vec::new();
    let mut provider_options: Vec<Vec<SessionConfigSelectOption>> = Vec::new();
    for option in &snapshot.models {
        let index = match provider_order.iter().position(|id| id == &option.provider) {
            Some(index) => index,
            None => {
                provider_order.push(option.provider.clone());
                provider_options.push(Vec::new());
                provider_options.len() - 1
            }
        };
        provider_options[index].push(SessionConfigSelectOption::new(
            option.id.clone(),
            option.name.clone(),
        ));
    }
    let model_options: SessionConfigSelectOptions = if provider_order.len() > 1 {
        provider_order
            .into_iter()
            .zip(provider_options)
            .map(|(provider, options)| {
                SessionConfigSelectGroup::new(provider.clone(), provider, options)
            })
            .collect::<Vec<_>>()
            .into()
    } else {
        provider_options
            .into_iter()
            .next()
            .unwrap_or_default()
            .into()
    };

    Ok(vec![
        SessionConfigOption::select(
            "model",
            "Model",
            snapshot.config.model.clone(),
            model_options,
        )
        .category(SessionConfigOptionCategory::Model),
        SessionConfigOption::select(
            "reasoning_mode",
            "Reasoning",
            reasoning,
            reasoning_options
                .into_iter()
                .map(|option| SessionConfigSelectOption::new(option.id, option.name))
                .collect::<Vec<_>>(),
        )
        .category(SessionConfigOptionCategory::ThoughtLevel),
        SessionConfigOption::select(
            "policy_mode",
            "Policy",
            policy,
            vec![
                SessionConfigSelectOption::new("full_access", "Full Access"),
                SessionConfigSelectOption::new("confirm", "Confirm"),
            ],
        )
        .category(SessionConfigOptionCategory::Mode),
    ])
}

pub(crate) async fn resolve_permission(
    runtime: &AcpRuntime,
    cx: &AcpConnection,
    session_id: &str,
    endpoint_id: &str,
    payload: &Value,
) -> Result<()> {
    let permission = payload.get("permission").context("missing permission")?;
    let request_id = permission["request_id"]
        .as_str()
        .context("missing permission id")?;
    let tool_call_id_str = permission["tool_call_id"].as_str().unwrap_or("unknown");
    let tool_name = permission["tool_name"].as_str().unwrap_or("tool");
    let allowed = match cx.protocol {
        AcpProtocol::V1 => {
            frontend_v1::request_permission_v1(&cx.inner, session_id, tool_call_id_str, tool_name)
                .await?
        }
        AcpProtocol::V2 => {
            let tool_call_id: ToolCallId = tool_call_id_str.to_string().into();
            let tool = ToolCallUpdate::new(tool_call_id)
                .name(tool_name.to_string())
                .title(tool_name.to_string())
                .kind(tool_kind_for_name(tool_name))
                .status(ToolCallStatus::Pending);
            let request = RequestPermissionRequest::new(
                SessionId::new(session_id),
                format!("Allow {tool_name}?"),
                vec![
                    PermissionOption::new(
                        "allow_once",
                        "Allow Once",
                        PermissionOptionKind::AllowOnce,
                    ),
                    PermissionOption::new(
                        "reject_once",
                        "Reject Once",
                        PermissionOptionKind::RejectOnce,
                    ),
                ],
            )
            .subject(Some(tool.into()));
            let response = cx
                .inner
                .send_request_to(Client, request)
                .block_task()
                .await?;
            matches!(
                response.outcome,
                RequestPermissionOutcome::Selected(ref selected)
                    if selected.option_id.to_string() == "allow_once"
            )
        }
    };
    runtime.request(
        "session.respond",
        json!({
            "kind": "permission",
            "sessionId": session_id,
            "endpointId": endpoint_id,
            "requestId": request_id,
            "allowed": allowed,
            "reason": if allowed { Value::Null } else { Value::String("denied by ACP client".to_string()) },
        }),
    )
    .await?;
    Ok(())
}

pub(crate) fn spawn_questionnaire_delivery(
    runtime: &AcpRuntime,
    cx: &AcpConnection,
    session_id: &str,
    endpoint_id: &str,
    questionnaire_id: String,
    questions: Value,
) {
    let task_runtime = runtime.clone();
    let task_cx = cx.clone();
    let task_session_id = session_id.to_string();
    let task_endpoint_id = endpoint_id.to_string();
    let _ = cx.inner.clone().spawn(async move {
        if let Err(error) = deliver_questionnaire(
            &task_runtime,
            &task_cx,
            &task_session_id,
            &task_endpoint_id,
            &questionnaire_id,
            questions,
        )
        .await
        {
            tracing::warn!(
                event = "acp.questionnaire_failed",
                error = %format!("{error:#}"),
                "ACP questionnaire delivery failed"
            );
        }
        Ok(())
    });
}

pub(crate) async fn deliver_questionnaire(
    runtime: &AcpRuntime,
    cx: &AcpConnection,
    session_id: &str,
    endpoint_id: &str,
    questionnaire_id: &str,
    questions: Value,
) -> Result<()> {
    if cx.protocol != AcpProtocol::V2 {
        tracing::debug!(
            event = "acp.questionnaire_skipped",
            "questionnaires require ACP v2"
        );
        return Ok(());
    }
    let question_count = questions.as_array().map(Vec::len).unwrap_or(0);
    let mut fields = IndexMap::new();
    fields.insert("questionnaireId".to_string(), json!(questionnaire_id));
    fields.insert("questions".to_string(), questions);
    let mode = OtherElicitationMode::new(
        "_dwo_questionnaire",
        ElicitationSessionScope::new(session_id),
        fields,
    );
    let request = CreateElicitationRequest::new(mode, format!("请回答 {question_count} 个问题"));
    let response = match cx.inner.send_request_to(Client, request).block_task().await {
        Ok(response) => response,
        Err(error) => {
            tracing::debug!(
                event = "acp.questionnaire_unsupported",
                error = %format!("{error:#}"),
                "client did not answer the questionnaire elicitation"
            );
            return Ok(());
        }
    };
    let answers = match response.action {
        ElicitationAction::Accept(accept) => accept
            .content
            .and_then(|content| content.get("answers").cloned())
            .and_then(|value| match value {
                ElicitationContentValue::StringArray(answers) => Some(answers),
                _ => None,
            }),
        _ => None,
    };
    let params = match answers {
        Some(answers) if answers.len() == question_count => json!({
            "kind": "questionnaire",
            "sessionId": session_id,
            "endpointId": endpoint_id,
            "questionnaireId": questionnaire_id,
            "answers": answers,
        }),
        _ => json!({
            "kind": "questionnaire",
            "sessionId": session_id,
            "endpointId": endpoint_id,
            "questionnaireId": questionnaire_id,
            "skip": true,
        }),
    };
    if let Err(error) = runtime.request("session.respond", params).await {
        tracing::warn!(
            event = "acp.questionnaire_answer_failed",
            error = %format!("{error:#}"),
            "submit questionnaire answer failed"
        );
    }
    Ok(())
}

pub(crate) fn send_elicitation_complete(cx: &AcpConnection, questionnaire_id: &str) {
    if cx.protocol != AcpProtocol::V2 {
        return;
    }
    let notification = CompleteElicitationNotification::new(questionnaire_id.to_string());
    let _ = cx.inner.send_notification_to(Client, notification);
}

pub(crate) fn send_update(cx: &AcpConnection, session_id: &str, update: SessionUpdate) {
    match cx.protocol {
        AcpProtocol::V1 => {
            for update in frontend_v1::v2_to_v1_updates(update) {
                let _ = cx.inner.send_notification_to(
                    Client,
                    v1::SessionNotification::new(v1::SessionId::new(session_id), update),
                );
            }
        }
        AcpProtocol::V2 => {
            let _ = cx.inner.send_notification_to(
                Client,
                UpdateSessionNotification::new(SessionId::new(session_id), update),
            );
        }
    }
}

pub(crate) fn send_plan_update(cx: &AcpConnection, session_id: &str, plan: &Value, cleared: bool) {
    let Ok(mut plan) = serde_json::from_value::<ExecutionPlan>(plan.clone()) else {
        return;
    };
    if cleared {
        plan.entries.clear();
    }
    match cx.protocol {
        AcpProtocol::V1 => {
            let _ = cx.inner.send_notification_to(
                Client,
                RawSessionNotification {
                    session_id: session_id.to_string(),
                    update: v1_plan_update_value(&plan),
                },
            );
        }
        AcpProtocol::V2 => {
            if cleared {
                send_update(
                    cx,
                    session_id,
                    SessionUpdate::PlanRemoved(PlanRemoved::new(plan.id.as_str())),
                );
            } else {
                send_update(cx, session_id, v2_plan_update_value(&plan));
            }
        }
    }
}

pub(crate) fn v1_plan_update_value(plan: &ExecutionPlan) -> Value {
    json!({
        "sessionUpdate":"plan",
        "entries":plan.entries.iter().map(v1_plan_entry).collect::<Vec<_>>(),
    })
}

pub(crate) fn v2_plan_update_value(plan: &ExecutionPlan) -> SessionUpdate {
    SessionUpdate::PlanUpdate(PlanUpdate::new(PlanUpdateContent::items(
        plan.id.as_str(),
        plan.entries.iter().map(v2_plan_entry).collect(),
    )))
}

pub(crate) fn v1_plan_entry(entry: &TodoEntry) -> Value {
    if entry.status == TodoEntryStatus::Cancelled {
        json!({
            "content":format!("[cancelled] {}", entry.content),
            "priority":entry.priority,
            "status":"completed",
            "_meta":{"_dwo_original_status":"cancelled"},
        })
    } else {
        serde_json::to_value(entry).expect("plan entry serializes")
    }
}

pub(crate) fn v2_plan_entry(entry: &TodoEntry) -> AcpPlanEntry {
    let priority = match entry.priority {
        TodoEntryPriority::High => AcpPlanEntryPriority::High,
        TodoEntryPriority::Medium => AcpPlanEntryPriority::Medium,
        TodoEntryPriority::Low => AcpPlanEntryPriority::Low,
    };
    let status = match entry.status {
        TodoEntryStatus::Pending => AcpPlanEntryStatus::Pending,
        TodoEntryStatus::InProgress => AcpPlanEntryStatus::InProgress,
        TodoEntryStatus::Completed => AcpPlanEntryStatus::Completed,
        TodoEntryStatus::Cancelled => AcpPlanEntryStatus::Other("cancelled".to_string()),
    };
    AcpPlanEntry::new(&entry.content, priority, status)
}

pub(crate) async fn load_available_commands(
    runtime: &AcpRuntime,
    session_id: &str,
) -> Vec<AvailableCommand> {
    let options = match runtime.prompt_directives(session_id).await {
        Ok(options) => options,
        Err(error) => {
            tracing::warn!(
                event = "acp.prompt_directives_failed",
                session_id,
                error = %format!("{error:#}"),
                "load ACP prompt directive completions failed"
            );
            ipc_schema::PromptDirectiveOptions::default()
        }
    };
    available_commands(options)
}

pub(crate) async fn send_available_commands(
    runtime: &AcpRuntime,
    cx: &AcpConnection,
    session_id: &str,
) {
    let commands = load_available_commands(runtime, session_id).await;
    send_update(
        cx,
        session_id,
        SessionUpdate::AvailableCommandsUpdate(AvailableCommandsUpdate::new(commands)),
    );
}

pub(crate) fn available_commands(
    options: ipc_schema::PromptDirectiveOptions,
) -> Vec<AvailableCommand> {
    let mut commands = vec![
        AvailableCommand::Command(Command::new(
            "compact",
            "Compact the current session context",
        )),
        AvailableCommand::Command(Command::new(
            "resume",
            "Continue the current session when it is idle",
        )),
        AvailableCommand::Command(Command::new(
            "fork",
            "Copy the current session into a new session",
        )),
        AvailableCommand::Command(Command::new(
            "status",
            "Show the current session ID, model, and reasoning",
        )),
        AvailableCommand::Command(Command::new("cancel", "Cancel the active turn")),
    ];
    // ACP has free-text command input but no schema for completing individual arguments.
    // Publishing the directive and name together lets clients complete `/skill review `.
    commands.extend(options.skills.into_iter().map(|skill| {
        let description = skill
            .description
            .filter(|description| !description.trim().is_empty())
            .unwrap_or_else(|| format!("Use the {} skill", skill.name));
        AvailableCommand::Command(
            Command::new(format!("skill {}", skill.name), description).input(
                AvailableCommandInput::Text(TextCommandInput::new("optional prompt")),
            ),
        )
    }));
    commands
}

pub(crate) async fn load_status_snapshot(
    runtime: &AcpRuntime,
    session_id: &str,
) -> Result<StatusSnapshot> {
    let value = runtime
        .request("session.get", json!({"sessionId": session_id}))
        .await?;
    Ok(serde_json::from_value(value)?)
}
