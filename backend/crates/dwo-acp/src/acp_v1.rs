use std::path::Path;

use agent_client_protocol::schema::{MaybeUndefined, ProtocolVersion};
use agent_client_protocol::v1::{ConnectionTo, Responder, schema as v1};
use agent_client_protocol::v2::schema as v2;
use agent_client_protocol::{
    Agent, ByteStreams, Client, ConnectionTo as RawConnectionTo, on_receive_notification,
    on_receive_request,
};
use anyhow::Result;
use serde_json::{Value, json};
use tokio::io::{AsyncRead, AsyncWrite};
use tokio::sync::oneshot;
use tokio_util::compat::{TokioAsyncReadCompatExt, TokioAsyncWriteCompatExt};
use tokio_util::sync::CancellationToken;

use super::*;

pub(super) async fn run_with_client_io<R, W>(client: DwoClient, stdin: R, stdout: W) -> Result<()>
where
    R: AsyncRead + Send + Unpin + 'static,
    W: AsyncWrite + Send + Unpin + 'static,
{
    let eof = CancellationToken::new();
    let transport = ByteStreams::new(
        stdout.compat_write(),
        EofReader::new(stdin, eof.clone()).compat(),
    );
    let runtime = AcpRuntime::new(client);
    let new_runtime = runtime.clone();
    let list_runtime = runtime.clone();
    let fork_runtime = runtime.clone();
    let load_runtime = runtime.clone();
    let resume_runtime = runtime.clone();
    let prompt_runtime = runtime.clone();
    let close_runtime = runtime.clone();
    let delete_runtime = runtime.clone();
    let set_runtime = runtime.clone();
    let cancel_runtime = runtime;

    let agent = Agent
        .v1()
        .on_receive_request(
            async move |_request: v1::InitializeRequest,
                        responder: Responder<v1::InitializeResponse>,
                        _cx: ConnectionTo<Client>| {
                responder.respond(
                    v1::InitializeResponse::new(ProtocolVersion::V1)
                        .agent_info(v1::Implementation::new("dwo", env!("CARGO_PKG_VERSION")))
                        .agent_capabilities(agent_capabilities_v1()),
                )
            },
            on_receive_request!(),
        )
        .on_receive_request(
            async move |request: v1::NewSessionRequest,
                        responder: Responder<v1::NewSessionResponse>,
                        cx: ConnectionTo<Client>| {
                if !request.additional_directories.is_empty() {
                    return responder.respond_with_error(invalid_params(
                        "additionalDirectories are not supported",
                    ));
                }
                if !request.mcp_servers.is_empty() {
                    return responder
                        .respond_with_error(invalid_params("MCP session setup is not supported"));
                }
                let value = match new_runtime
                    .request(
                        "session.add",
                        json!({"cwd": request.cwd, "title": Value::Null}),
                    )
                    .await
                {
                    Ok(value) => value,
                    Err(error) => return responder.respond_with_error(internal_error(error)),
                };
                let id = value["sessionId"].as_str().unwrap_or_default();
                let options = match session_config_options(&new_runtime, id).await {
                    Ok(options) => v2_to_v1_config_options(options),
                    Err(error) => return responder.respond_with_error(internal_error(error)),
                };
                let response =
                    v1::NewSessionResponse::new(v1::SessionId::new(id)).config_options(options);
                let connection =
                    AcpConnection::from_runtime(&new_runtime, AcpProtocol::V1, cx.into_raw());
                let result = responder.respond(response);
                if result.is_ok() {
                    if let Some((used, size, last_request)) = snapshot_usage(&value) {
                        send_usage_update(&connection, id, used, size, last_request);
                    }
                    send_available_commands(&new_runtime, &connection, id).await;
                }
                result
            },
            on_receive_request!(),
        )
        .on_receive_request(
            async move |request: v1::ForkSessionRequest,
                        responder: Responder<v1::ForkSessionResponse>,
                        _cx: ConnectionTo<Client>| {
                let source_id = request.session_id.to_string();
                if let Err(error) = validate_v1_cwd(
                    &fork_runtime,
                    &source_id,
                    Some(request.cwd.as_path()),
                    !request.additional_directories.is_empty(),
                    !request.mcp_servers.is_empty(),
                    "fork",
                )
                .await
                {
                    return responder.respond_with_error(invalid_params(error));
                }
                match fork_acp_session(&fork_runtime, &source_id).await {
                    Ok(response) => responder.respond(
                        v1::ForkSessionResponse::new(v1::SessionId::new(
                            response.session_id.to_string(),
                        ))
                        .config_options(v2_to_v1_config_options(response.config_options)),
                    ),
                    Err(error) => responder.respond_with_error(internal_error(error)),
                }
            },
            on_receive_request!(),
        )
        .on_receive_request(
            async move |request: v1::ListSessionsRequest,
                        responder: Responder<v1::ListSessionsResponse>,
                        _cx: ConnectionTo<Client>| {
                let cursor = match request
                    .cursor
                    .as_deref()
                    .map(str::parse::<usize>)
                    .transpose()
                {
                    Ok(cursor) => cursor,
                    Err(_) => {
                        return responder.respond_with_error(invalid_params(
                            "cursor must be a non-negative integer",
                        ));
                    }
                };
                let value = match list_runtime
                    .request(
                        "session.list",
                        json!({
                            "all": true,
                            "cursor": cursor,
                            "cwd": request.cwd.as_ref(),
                        }),
                    )
                    .await
                {
                    Ok(value) => value,
                    Err(error) => return responder.respond_with_error(internal_error(error)),
                };
                let page: SessionListPage = serde_json::from_value(value).unwrap_or_default();
                let sessions = page
                    .sessions
                    .into_iter()
                    .map(|session| {
                        v1::SessionInfo::new(
                            v1::SessionId::new(session.session_id.as_str()),
                            session.cwd,
                        )
                        .title(session.title)
                        .updated_at(timestamp_rfc3339(session.updated_at))
                    })
                    .collect();
                let mut response = v1::ListSessionsResponse::new(sessions);
                if let Some(cursor) = page.next_cursor {
                    response = response.next_cursor(cursor.to_string());
                }
                responder.respond(response)
            },
            on_receive_request!(),
        )
        .on_receive_request(
            async move |request: v1::LoadSessionRequest,
                        responder: Responder<v1::LoadSessionResponse>,
                        cx: ConnectionTo<Client>| {
                let runtime = load_runtime.clone();
                let raw_cx = cx.into_raw();
                raw_cx.clone().spawn(async move {
                    run_load(runtime, request, responder, raw_cx).await;
                    Ok(())
                })?;
                Ok(())
            },
            on_receive_request!(),
        )
        .on_receive_request(
            async move |request: v1::ResumeSessionRequest,
                        responder: Responder<v1::ResumeSessionResponse>,
                        cx: ConnectionTo<Client>| {
                let runtime = resume_runtime.clone();
                let raw_cx = cx.into_raw();
                raw_cx.clone().spawn(async move {
                    run_resume(runtime, request, responder, raw_cx).await;
                    Ok(())
                })?;
                Ok(())
            },
            on_receive_request!(),
        )
        .on_receive_request(
            async move |request: v1::CloseSessionRequest,
                        responder: Responder<v1::CloseSessionResponse>,
                        _cx: ConnectionTo<Client>| {
                let runtime = close_runtime.clone();
                detach_session(&runtime, &request.session_id.to_string()).await;
                responder.respond(v1::CloseSessionResponse::new())
            },
            on_receive_request!(),
        )
        .on_receive_request(
            async move |request: v1::DeleteSessionRequest,
                        responder: Responder<v1::DeleteSessionResponse>,
                        _cx: ConnectionTo<Client>| {
                match delete_session(&delete_runtime, request.session_id.to_string()).await {
                    Ok(()) => responder.respond(v1::DeleteSessionResponse::new()),
                    Err(error) => responder.respond_with_error(internal_error(error)),
                }
            },
            on_receive_request!(),
        )
        .on_receive_request(
            async move |request: v1::PromptRequest,
                        responder: Responder<v1::PromptResponse>,
                        cx: ConnectionTo<Client>| {
                let runtime = prompt_runtime.clone();
                let raw_cx = cx.into_raw();
                raw_cx.clone().spawn(async move {
                    run_prompt(runtime, request, responder, raw_cx).await;
                    Ok(())
                })?;
                Ok(())
            },
            on_receive_request!(),
        )
        .on_receive_request(
            async move |request: v1::SetSessionConfigOptionRequest,
                        responder: Responder<v1::SetSessionConfigOptionResponse>,
                        cx: ConnectionTo<Client>| {
                set_config_option(&set_runtime, request, responder, cx.into_raw()).await
            },
            on_receive_request!(),
        )
        .on_receive_notification(
            async move |notification: v1::CancelNotification, cx: ConnectionTo<Client>| {
                let raw_cx = cx.into_raw();
                defer_cancel_v1(
                    &cancel_runtime,
                    notification.session_id.to_string(),
                    &raw_cx,
                )
                .await;
                Ok(())
            },
            on_receive_notification!(),
        );

    connect_until_eof(agent, transport, eof)
        .await
        .map_err(|error| anyhow::anyhow!("ACP v1 connection failed: {error}"))
}

fn agent_capabilities_v1() -> v1::AgentCapabilities {
    v1::AgentCapabilities::new()
        .load_session(true)
        .prompt_capabilities(
            v1::PromptCapabilities::new()
                .image(true)
                .embedded_context(true),
        )
        .session_capabilities(
            v1::SessionCapabilities::new()
                .list(v1::SessionListCapabilities::new())
                .resume(v1::SessionResumeCapabilities::new())
                .close(v1::SessionCloseCapabilities::new())
                .fork(v1::SessionForkCapabilities::new())
                .delete(v1::SessionDeleteCapabilities::new()),
        )
}

async fn validate_v1_cwd(
    runtime: &AcpRuntime,
    session_id: &str,
    cwd: Option<&Path>,
    has_additional_directories: bool,
    has_mcp_servers: bool,
    verb: &str,
) -> Result<()> {
    anyhow::ensure!(
        !has_additional_directories,
        "additionalDirectories are not supported"
    );
    anyhow::ensure!(!has_mcp_servers, "MCP session setup is not supported");
    let value = runtime
        .request("session.get", json!({"sessionId": session_id}))
        .await?;
    if let Some(cwd) = cwd {
        let requested = normalize_path(cwd);
        let stored = normalize_path(Path::new(
            value
                .pointer("/record/info/cwd")
                .and_then(Value::as_str)
                .context("session.get omitted cwd")?,
        ));
        anyhow::ensure!(
            requested == stored,
            "{verb} cwd does not match the session cwd"
        );
    }
    Ok(())
}

async fn run_load(
    runtime: AcpRuntime,
    request: v1::LoadSessionRequest,
    responder: Responder<v1::LoadSessionResponse>,
    cx: RawConnectionTo<Client>,
) {
    let session_id = request.session_id.to_string();
    if let Err(error) = validate_v1_cwd(
        &runtime,
        &session_id,
        Some(request.cwd.as_path()),
        !request.additional_directories.is_empty(),
        !request.mcp_servers.is_empty(),
        "resume",
    )
    .await
    {
        let _ = responder.respond_with_error(invalid_params(error));
        return;
    }
    let prepared = match prepare_observer(&runtime, &session_id, true).await {
        Ok(prepared) => prepared,
        Err(error) => {
            let _ = responder.respond_with_error(internal_error(error));
            return;
        }
    };
    let options = match session_config_options(&runtime, &session_id).await {
        Ok(options) => v2_to_v1_config_options(options),
        Err(error) => {
            let _ = responder.respond_with_error(internal_error(error));
            return;
        }
    };
    let connection = AcpConnection::from_runtime(&runtime, AcpProtocol::V1, cx);
    if responder
        .respond(v1::LoadSessionResponse::new().config_options(options))
        .is_ok()
    {
        if let Err(error) = activate_observer(&runtime, &session_id, &connection, prepared).await {
            tracing::warn!(error = %format!("{error:#}"), "activate ACP v1 load observer failed");
            return;
        }
        send_available_commands(&runtime, &connection, &session_id).await;
    }
}

async fn run_resume(
    runtime: AcpRuntime,
    request: v1::ResumeSessionRequest,
    responder: Responder<v1::ResumeSessionResponse>,
    cx: RawConnectionTo<Client>,
) {
    let session_id = request.session_id.to_string();
    if let Err(error) = validate_v1_cwd(
        &runtime,
        &session_id,
        Some(request.cwd.as_path()),
        !request.additional_directories.is_empty(),
        !request.mcp_servers.is_empty(),
        "resume",
    )
    .await
    {
        let _ = responder.respond_with_error(invalid_params(error));
        return;
    }
    let prepared = match prepare_observer(&runtime, &session_id, false).await {
        Ok(prepared) => prepared,
        Err(error) => {
            let _ = responder.respond_with_error(internal_error(error));
            return;
        }
    };
    let options = match session_config_options(&runtime, &session_id).await {
        Ok(options) => v2_to_v1_config_options(options),
        Err(error) => {
            let _ = responder.respond_with_error(internal_error(error));
            return;
        }
    };
    let response = v1::ResumeSessionResponse::new().config_options(options);
    let connection = AcpConnection::from_runtime(&runtime, AcpProtocol::V1, cx);
    if responder.respond(response).is_ok()
        && activate_observer(&runtime, &session_id, &connection, prepared)
            .await
            .is_ok()
    {
        send_available_commands(&runtime, &connection, &session_id).await;
    }
}

async fn run_prompt(
    runtime: AcpRuntime,
    request: v1::PromptRequest,
    responder: Responder<v1::PromptResponse>,
    cx: RawConnectionTo<Client>,
) {
    let session_id = request.session_id.to_string();
    let v2_blocks: Vec<v2::ContentBlock> =
        match serde_json::to_value(&request.prompt).and_then(serde_json::from_value) {
            Ok(blocks) => blocks,
            Err(error) => {
                let _ = responder.respond_with_error(invalid_params(error));
                return;
            }
        };
    let content = match prompt_content(&v2_blocks) {
        Ok(content) => content,
        Err(error) => {
            let _ = responder.respond_with_error(invalid_params(error));
            return;
        }
    };
    let command = match parse_slash_command(&content) {
        Ok(command) => command,
        Err(error) => {
            let _ = responder.respond_with_error(invalid_params(error));
            return;
        }
    };
    // Local commands must not turn Send now's preliminary cancel into
    // a real cancellation. Only ordinary replacement prompts use that fallback.
    let replaces_pending_cancel = runtime.pending_cancels.consume(&session_id) && command.is_none();
    let prepared = match prepare_observer(&runtime, &session_id, false).await {
        Ok(prepared) => prepared,
        Err(error) => {
            forward_rejected_replacement(&runtime, &session_id, replaces_pending_cancel);
            let _ = responder.respond_with_error(internal_error(error));
            return;
        }
    };
    let connection = AcpConnection::from_runtime(&runtime, AcpProtocol::V1, cx);
    let observer = match activate_observer(&runtime, &session_id, &connection, prepared).await {
        Ok(observer) => observer,
        Err(error) => {
            forward_rejected_replacement(&runtime, &session_id, replaces_pending_cancel);
            let _ = responder.respond_with_error(internal_error(error));
            return;
        }
    };
    if command == Some(SlashCommand::Status) {
        let result = async {
            let snapshot = load_status_snapshot(&runtime, &session_id).await?;
            let text = render_status_summary(&snapshot);
            let data = serde_json::to_value(&snapshot)?;
            runtime
                .notify_status(&session_id, &observer.endpoint_id, text, data, &connection)
                .await?;
            anyhow::Ok(())
        }
        .await;
        match result {
            Ok(()) => {
                let _ = responder.respond(v1::PromptResponse::new(v1::StopReason::EndTurn));
            }
            Err(error) => {
                let _ = responder.respond_with_error(internal_error(error));
            }
        }
        return;
    }
    if command == Some(SlashCommand::Cancel) {
        match runtime
            .request("session.cancel", json!({"sessionId": session_id}))
            .await
        {
            Ok(_) => {
                let _ = responder.respond(v1::PromptResponse::new(v1::StopReason::Cancelled));
            }
            Err(error) => {
                let _ = responder.respond_with_error(internal_error(error));
            }
        }
        return;
    }
    if command == Some(SlashCommand::Resume) {
        match load_status_snapshot(&runtime, &session_id).await {
            Ok(snapshot) if snapshot.active_turn_id.is_some() => {
                let _ = responder.respond(v1::PromptResponse::new(v1::StopReason::EndTurn));
                return;
            }
            Err(error) => {
                let _ = responder.respond_with_error(internal_error(error));
                return;
            }
            _ => {}
        }
    }
    let (sender, completion) = oneshot::channel();
    {
        let mut waiters = runtime.prompt_waiters.lock().await;
        if waiters.contains_key(&session_id) {
            forward_rejected_replacement(&runtime, &session_id, replaces_pending_cancel);
            let _ = responder.respond_with_error(invalid_params(
                "session already has an active ACP v1 prompt",
            ));
            return;
        }
        waiters.insert(session_id.clone(), sender);
    }
    let result = submit_prompt(&runtime, &session_id, &observer, command, content).await;
    let value = match result {
        Ok(value) => value,
        Err(error) => {
            runtime.prompt_waiters.lock().await.remove(&session_id);
            forward_rejected_replacement(&runtime, &session_id, replaces_pending_cancel);
            let _ = responder.respond_with_error(internal_error(error));
            return;
        }
    };
    if command == Some(SlashCommand::Fork)
        || value.get("accepted").and_then(Value::as_bool) == Some(false)
    {
        runtime.prompt_waiters.lock().await.remove(&session_id);
        forward_rejected_replacement(&runtime, &session_id, replaces_pending_cancel);
        let _ = responder.respond(v1::PromptResponse::new(v1::StopReason::EndTurn));
        return;
    }
    match completion.await {
        Ok(completion) => match v1_stop_reason(completion) {
            Ok(reason) => {
                let _ = responder.respond(v1::PromptResponse::new(reason));
            }
            Err(error) => {
                let _ = responder.respond_with_error(internal_error(error));
            }
        },
        Err(_) => {
            let _ = responder.respond_with_error(internal_error("prompt completion was dropped"));
        }
    }
}

fn forward_rejected_replacement(
    runtime: &AcpRuntime,
    session_id: &str,
    replaces_pending_cancel: bool,
) {
    if replaces_pending_cancel {
        spawn_cancel_now(runtime.clone(), session_id.to_string());
    }
}

pub(super) fn v1_stop_reason(completion: PromptCompletion) -> Result<v1::StopReason> {
    let reason = completion.map_err(anyhow::Error::msg)?;
    match reason {
        v2::StopReason::EndTurn => Ok(v1::StopReason::EndTurn),
        v2::StopReason::MaxTokens => Ok(v1::StopReason::MaxTokens),
        v2::StopReason::MaxTurnRequests => Ok(v1::StopReason::MaxTurnRequests),
        v2::StopReason::Refusal => Ok(v1::StopReason::Refusal),
        v2::StopReason::Cancelled => Ok(v1::StopReason::Cancelled),
        v2::StopReason::Error(err) => {
            let message = err
                .error
                .as_ref()
                .and_then(|e| e.data.as_ref())
                .and_then(Value::as_str)
                .map(str::to_string)
                .or_else(|| err.error.as_ref().map(|e| e.message.clone()))
                .unwrap_or_else(|| "turn failed".to_string());
            anyhow::bail!("{message}")
        }
        _ => Ok(v1::StopReason::EndTurn),
    }
}

async fn submit_prompt(
    runtime: &AcpRuntime,
    session_id: &str,
    observer: &SessionObserver,
    command: Option<SlashCommand>,
    content: MessageContent,
) -> Result<Value> {
    let (method, params) = match command {
        Some(SlashCommand::Compact) => (
            "session.compact",
            json!({"sessionId": session_id, "endpointId": observer.endpoint_id}),
        ),
        Some(SlashCommand::Cancel) => ("session.cancel", json!({"sessionId": session_id})),
        Some(SlashCommand::Resume) => (
            "session.resume",
            json!({"sessionId": session_id, "endpointId": observer.endpoint_id}),
        ),
        Some(SlashCommand::Fork) => ("session.add", json!({"fromSessionId": session_id})),
        Some(SlashCommand::Status) => unreachable!("status is handled before submitting a prompt"),
        None => (
            "session.prompt",
            json!({
                "sessionId": session_id,
                "endpointId": observer.endpoint_id,
                "message": content,
            }),
        ),
    };
    runtime.request(method, params).await
}

async fn set_config_option(
    runtime: &AcpRuntime,
    request: v1::SetSessionConfigOptionRequest,
    responder: Responder<v1::SetSessionConfigOptionResponse>,
    cx: RawConnectionTo<Client>,
) -> agent_client_protocol::Result<()> {
    let session_id = request.session_id.to_string();
    let config_id = request.config_id.to_string();
    let value = match request.value {
        v1::SessionConfigOptionValue::ValueId { value } => value.to_string(),
        _ => {
            return responder
                .respond_with_error(invalid_params("session config value must be an id"));
        }
    };
    let set_params = match config_id.as_str() {
        "model" => json!({"sessionId": session_id, "model": value}),
        "reasoning_mode" => json!({"sessionId": session_id, "reasoning": value}),
        "policy_mode" => json!({"sessionId": session_id, "policyMode": value}),
        other => {
            return responder.respond_with_error(invalid_params(format!(
                "unknown session config option: {other}"
            )));
        }
    };
    let changed = match runtime.request("session.set", set_params).await {
        Ok(changed) => changed,
        Err(error) => return responder.respond_with_error(internal_error(error)),
    };
    let options = match session_config_options(runtime, &session_id).await {
        Ok(options) => v2_to_v1_config_options(options),
        Err(error) => return responder.respond_with_error(internal_error(error)),
    };
    let response = v1::SetSessionConfigOptionResponse::new(options);
    let result = responder.respond(response);
    if result.is_ok()
        && config_id == "model"
        && !runtime.observers.lock().await.contains_key(&session_id)
        && let Some((used, size, last_request)) = snapshot_usage(&changed)
    {
        send_usage_update(
            &AcpConnection::from_runtime(runtime, AcpProtocol::V1, cx),
            &session_id,
            used,
            size,
            last_request,
        );
    }
    result
}

async fn delete_session(runtime: &AcpRuntime, session_id: String) -> Result<()> {
    runtime
        .request("session.del", json!({"sessionId": session_id}))
        .await?;
    detach_session(runtime, &session_id).await;
    runtime.clear_session_idempotency(&session_id);
    Ok(())
}

pub(super) async fn request_permission_v1(
    cx: &RawConnectionTo<Client>,
    session_id: &str,
    tool_call_id: &str,
    tool_name: &str,
) -> Result<bool> {
    let tool = v1::ToolCallUpdate::new(
        tool_call_id.to_string(),
        v1::ToolCallUpdateFields::new()
            .title(tool_name.to_string())
            .name(tool_name.to_string())
            .kind(v2_to_v1_tool_kind(tool_kind_for_name(tool_name)))
            .status(v1::ToolCallStatus::Pending),
    );
    let request = v1::RequestPermissionRequest::new(
        v1::SessionId::new(session_id),
        tool,
        vec![
            v1::PermissionOption::new(
                "allow_once",
                "Allow Once",
                v1::PermissionOptionKind::AllowOnce,
            ),
            v1::PermissionOption::new(
                "reject_once",
                "Reject Once",
                v1::PermissionOptionKind::RejectOnce,
            ),
        ],
    );
    let response = cx.send_request_to(Client, request).block_task().await?;
    Ok(matches!(
        response.outcome,
        v1::RequestPermissionOutcome::Selected(ref selected)
            if selected.option_id.to_string() == "allow_once"
    ))
}

pub(super) fn v2_to_v1_config_options(
    options: Vec<v2::SessionConfigOption>,
) -> Vec<v1::SessionConfigOption> {
    options
        .into_iter()
        .filter_map(v2_to_v1_config_option)
        .collect()
}

fn v2_to_v1_config_option(option: v2::SessionConfigOption) -> Option<v1::SessionConfigOption> {
    let kind = match option.kind {
        v2::SessionConfigKind::Select(select) => {
            let choices = match select.options {
                v2::SessionConfigSelectOptions::Ungrouped(items) => {
                    v1::SessionConfigSelectOptions::Ungrouped(
                        items
                            .into_iter()
                            .map(|item| {
                                v1::SessionConfigSelectOption::new(
                                    item.value.to_string(),
                                    item.name,
                                )
                                .description(item.description)
                                .meta(item.meta)
                            })
                            .collect(),
                    )
                }
                v2::SessionConfigSelectOptions::Grouped(groups) => {
                    v1::SessionConfigSelectOptions::Grouped(
                        groups
                            .into_iter()
                            .map(|group| {
                                v1::SessionConfigSelectGroup::new(
                                    group.group_id.to_string(),
                                    group.name,
                                    group
                                        .options
                                        .into_iter()
                                        .map(|item| {
                                            v1::SessionConfigSelectOption::new(
                                                item.value.to_string(),
                                                item.name,
                                            )
                                            .description(item.description)
                                            .meta(item.meta)
                                        })
                                        .collect(),
                                )
                                .meta(group.meta)
                            })
                            .collect(),
                    )
                }
                _ => return None,
            };
            v1::SessionConfigKind::Select(v1::SessionConfigSelect::new(
                select.current_value.to_string(),
                choices,
            ))
        }
        v2::SessionConfigKind::Boolean(boolean) => {
            v1::SessionConfigKind::Boolean(v1::SessionConfigBoolean::new(boolean.current_value))
        }
        _ => return None,
    };
    let category = option.category.and_then(|cat| {
        serde_json::to_value(cat)
            .ok()
            .and_then(|v| serde_json::from_value(v).ok())
    });
    Some(
        v1::SessionConfigOption::new(option.config_id.to_string(), option.name, kind)
            .description(option.description)
            .category(category)
            .meta(option.meta),
    )
}

fn v2_to_v1_tool_kind(kind: v2::ToolKind) -> v1::ToolKind {
    match kind {
        v2::ToolKind::Read => v1::ToolKind::Read,
        v2::ToolKind::Edit => v1::ToolKind::Edit,
        v2::ToolKind::Delete => v1::ToolKind::Delete,
        v2::ToolKind::Move => v1::ToolKind::Move,
        v2::ToolKind::Search => v1::ToolKind::Search,
        v2::ToolKind::Execute => v1::ToolKind::Execute,
        v2::ToolKind::Think => v1::ToolKind::Think,
        v2::ToolKind::Fetch => v1::ToolKind::Fetch,
        v2::ToolKind::SwitchMode => v1::ToolKind::SwitchMode,
        _ => v1::ToolKind::Other,
    }
}

fn v2_to_v1_tool_status(status: v2::ToolCallStatus) -> v1::ToolCallStatus {
    match status {
        v2::ToolCallStatus::Pending => v1::ToolCallStatus::Pending,
        v2::ToolCallStatus::InProgress => v1::ToolCallStatus::InProgress,
        v2::ToolCallStatus::Completed => v1::ToolCallStatus::Completed,
        v2::ToolCallStatus::Failed => v1::ToolCallStatus::Failed,
        _ => v1::ToolCallStatus::InProgress,
    }
}

fn v2_to_v1_block(block: v2::ContentBlock) -> Option<v1::ContentBlock> {
    serde_json::to_value(block)
        .ok()
        .and_then(|value| serde_json::from_value(value).ok())
}

fn v2_to_v1_tool_content(content: v2::ToolCallContent) -> Option<v1::ToolCallContent> {
    match content {
        v2::ToolCallContent::Content(inner) => {
            v2_to_v1_block(inner.content).map(v1::ToolCallContent::from)
        }
        v2::ToolCallContent::Terminal(terminal) => Some(v1::ToolCallContent::Terminal(
            v1::Terminal::new(terminal.terminal_id.to_string()).meta(terminal.meta),
        )),
        v2::ToolCallContent::Diff(_) | v2::ToolCallContent::Session(_) | _ => None,
    }
}

pub(super) fn v2_to_v1_tool_call_update(update: v2::ToolCallUpdate) -> Result<v1::ToolCallUpdate> {
    let mut fields = v1::ToolCallUpdateFields::new();
    if let MaybeUndefined::Value(kind) = update.kind {
        fields = fields.kind(v2_to_v1_tool_kind(kind));
    }
    if let MaybeUndefined::Value(status) = update.status {
        fields = fields.status(v2_to_v1_tool_status(status));
    }
    if let MaybeUndefined::Value(title) = update.title {
        fields = fields.title(title);
    }
    if let MaybeUndefined::Value(name) = update.name {
        fields = fields.name(name);
    }
    if let MaybeUndefined::Value(content) = update.content {
        fields = fields.content(
            content
                .into_iter()
                .filter_map(v2_to_v1_tool_content)
                .collect::<Vec<_>>(),
        );
    }
    if let MaybeUndefined::Value(locations) = update.locations {
        let converted: Vec<v1::ToolCallLocation> = locations
            .into_iter()
            .filter_map(|loc| {
                serde_json::to_value(loc)
                    .ok()
                    .and_then(|v| serde_json::from_value(v).ok())
            })
            .collect();
        fields = fields.locations(converted);
    }
    if let MaybeUndefined::Value(raw_input) = update.raw_input {
        fields = fields.raw_input(raw_input);
    }
    if let MaybeUndefined::Value(raw_output) = update.raw_output {
        fields = fields.raw_output(raw_output);
    }
    let meta = match update.meta {
        MaybeUndefined::Value(meta) => Some(meta),
        _ => None,
    };
    Ok(v1::ToolCallUpdate::new(update.tool_call_id.to_string(), fields).meta(meta))
}

fn v2_to_v1_command(command: v2::AvailableCommand) -> Option<v1::AvailableCommand> {
    match command {
        v2::AvailableCommand::Command(cmd) => {
            let input = cmd.input.and_then(|input| match input {
                v2::AvailableCommandInput::Text(text) => {
                    Some(v1::AvailableCommandInput::Unstructured(
                        v1::UnstructuredCommandInput::new(text.hint),
                    ))
                }
                _ => None,
            });
            Some(
                v1::AvailableCommand::new(cmd.name, cmd.description)
                    .input(input)
                    .meta(cmd.meta),
            )
        }
        _ => None,
    }
}

fn message_chunks(
    content: MaybeUndefined<Vec<v2::ContentBlock>>,
    meta: MaybeUndefined<v2::Meta>,
    wrap: fn(v1::ContentChunk) -> v1::SessionUpdate,
) -> Vec<v1::SessionUpdate> {
    let MaybeUndefined::Value(blocks) = content else {
        return Vec::new();
    };
    let meta = match meta {
        MaybeUndefined::Value(meta) => Some(meta),
        _ => None,
    };
    blocks
        .into_iter()
        .filter_map(v2_to_v1_block)
        .map(|block| wrap(v1::ContentChunk::new(block).meta(meta.clone())))
        .collect()
}

pub(super) fn v2_to_v1_updates(update: v2::SessionUpdate) -> Vec<v1::SessionUpdate> {
    match update {
        v2::SessionUpdate::UserMessage(msg) => {
            message_chunks(msg.content, msg.meta, v1::SessionUpdate::UserMessageChunk)
        }
        v2::SessionUpdate::UserMessageChunk(chunk) => v2_to_v1_block(chunk.content)
            .map(|block| {
                v1::SessionUpdate::UserMessageChunk(v1::ContentChunk::new(block).meta(chunk.meta))
            })
            .into_iter()
            .collect(),
        v2::SessionUpdate::AgentMessage(msg) => {
            message_chunks(msg.content, msg.meta, v1::SessionUpdate::AgentMessageChunk)
        }
        v2::SessionUpdate::AgentMessageChunk(chunk) => v2_to_v1_block(chunk.content)
            .map(|block| {
                v1::SessionUpdate::AgentMessageChunk(v1::ContentChunk::new(block).meta(chunk.meta))
            })
            .into_iter()
            .collect(),
        v2::SessionUpdate::AgentThought(msg) => {
            message_chunks(msg.content, msg.meta, v1::SessionUpdate::AgentThoughtChunk)
        }
        v2::SessionUpdate::AgentThoughtChunk(chunk) => v2_to_v1_block(chunk.content)
            .map(|block| {
                v1::SessionUpdate::AgentThoughtChunk(v1::ContentChunk::new(block).meta(chunk.meta))
            })
            .into_iter()
            .collect(),
        v2::SessionUpdate::ToolCallUpdate(update) => v2_to_v1_tool_call_update(update)
            .ok()
            .map(v1::SessionUpdate::ToolCallUpdate)
            .into_iter()
            .collect(),
        v2::SessionUpdate::AvailableCommandsUpdate(update) => {
            vec![v1::SessionUpdate::AvailableCommandsUpdate(
                v1::AvailableCommandsUpdate::new(
                    update
                        .available_commands
                        .into_iter()
                        .filter_map(v2_to_v1_command)
                        .collect(),
                )
                .meta(update.meta),
            )]
        }
        v2::SessionUpdate::ConfigOptionUpdate(update) => {
            vec![v1::SessionUpdate::ConfigOptionUpdate(
                v1::ConfigOptionUpdate::new(v2_to_v1_config_options(update.config_options))
                    .meta(update.meta),
            )]
        }
        v2::SessionUpdate::SessionInfoUpdate(update) => serde_json::to_value(update)
            .ok()
            .and_then(|value| serde_json::from_value(value).ok())
            .map(v1::SessionUpdate::SessionInfoUpdate)
            .into_iter()
            .collect(),
        v2::SessionUpdate::UsageUpdate(update) => serde_json::to_value(update)
            .ok()
            .and_then(|value| serde_json::from_value(value).ok())
            .map(v1::SessionUpdate::UsageUpdate)
            .into_iter()
            .collect(),
        _ => Vec::new(),
    }
}
