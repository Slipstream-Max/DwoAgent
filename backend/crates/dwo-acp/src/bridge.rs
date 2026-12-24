use super::*;

pub(crate) async fn run_v2_with_client_io<R, W>(
    client: DwoClient,
    stdin: R,
    stdout: W,
) -> Result<()>
where
    R: AsyncRead + Send + Unpin + 'static,
    W: AsyncWrite + Send + Unpin + 'static,
{
    let eof = CancellationToken::new();
    let stdin = EofReader::new(stdin, eof.clone()).compat();
    let stdout = stdout.compat_write();
    let transport = ByteStreams::new(stdout, stdin);
    let runtime = AcpRuntime::new(client);
    let new_runtime = runtime.clone();
    let list_runtime = runtime.clone();
    let fork_runtime = runtime.clone();
    let resume_runtime = runtime.clone();
    let prompt_runtime = runtime.clone();
    let close_runtime = runtime.clone();
    let delete_runtime = runtime.clone();
    let set_runtime = runtime.clone();
    let cancel_runtime = runtime;

    let agent = Agent
        .v2()
        .on_receive_request(
            async move |request: InitializeRequest,
                        responder: Responder<InitializeResponse>,
                        _cx: ConnectionTo<Client>| {
                responder.respond(
                    InitializeResponse::new(
                        request.protocol_version,
                        Implementation::new("dwo", env!("CARGO_PKG_VERSION")),
                    )
                    .capabilities(
                        AgentCapabilities::new().session(
                            SessionCapabilities::new()
                                .prompt(
                                    PromptCapabilities::new()
                                        .image(PromptImageCapabilities::new())
                                        .embedded_context(PromptEmbeddedContextCapabilities::new()),
                                )
                                .fork(SessionForkCapabilities::new())
                                .delete(SessionDeleteCapabilities::new()),
                        ),
                    ),
                )
            },
            on_receive_request!(),
        )
        .on_receive_request(
            async move |request: NewSessionRequest,
                        responder: Responder<NewSessionResponse>,
                        cx: ConnectionTo<Client>| {
                if let Err(error) = validate_new_session(&request) {
                    return responder.respond_with_error(invalid_params(error));
                }
                match new_runtime
                    .request(
                        "session.add",
                        json!({"cwd": request.cwd.into_inner(), "title": Value::Null}),
                    )
                    .await
                {
                    Ok(value) => {
                        let id = value["sessionId"].as_str().unwrap_or_default();
                        match session_config_options(&new_runtime, id).await {
                            Ok(options) => {
                                let commands = load_available_commands(&new_runtime, id).await;
                                let connection = AcpConnection::from_runtime(
                                    &new_runtime,
                                    AcpProtocol::V2,
                                    cx.into_raw(),
                                );
                                let result = responder.respond(
                                    NewSessionResponse::new(SessionId::new(id))
                                        .config_options(options)
                                        .available_commands(commands.clone()),
                                );
                                if let Some((used, size, last_request)) = snapshot_usage(&value) {
                                    send_usage_update(&connection, id, used, size, last_request);
                                }
                                send_update(
                                    &connection,
                                    id,
                                    SessionUpdate::AvailableCommandsUpdate(
                                        AvailableCommandsUpdate::new(commands),
                                    ),
                                );
                                result
                            }
                            Err(error) => responder.respond_with_error(internal_error(error)),
                        }
                    }
                    Err(error) => responder.respond_with_error(internal_error(error)),
                }
            },
            on_receive_request!(),
        )
        .on_receive_request(
            async move |request: ForkSessionRequest,
                        responder: Responder<ForkSessionResponse>,
                        _cx: ConnectionTo<Client>| {
                if let Err(error) = validate_fork(&fork_runtime, &request).await {
                    return responder.respond_with_error(invalid_params(error));
                }
                match fork_acp_session(&fork_runtime, &request.session_id.to_string()).await {
                    Ok(response) => responder.respond(response),
                    Err(error) => responder.respond_with_error(internal_error(error)),
                }
            },
            on_receive_request!(),
        )
        .on_receive_request(
            async move |request: ListSessionsRequest,
                        responder: Responder<ListSessionsResponse>,
                        _cx: ConnectionTo<Client>| {
                let cursor = match request
                    .cursor
                    .as_ref()
                    .map(|cursor| cursor.0.parse::<usize>())
                    .transpose()
                {
                    Ok(cursor) => cursor,
                    Err(_) => {
                        return responder.respond_with_error(invalid_params(
                            "cursor must be a non-negative integer",
                        ));
                    }
                };
                let cwd = request
                    .cwd
                    .as_ref()
                    .map(|cwd| AsRef::<Path>::as_ref(cwd).to_path_buf());
                match list_runtime
                    .request(
                        "session.list",
                        json!({"all": true, "cursor": cursor, "cwd": cwd}),
                    )
                    .await
                {
                    Ok(value) => {
                        let page: SessionListPage =
                            serde_json::from_value(value).unwrap_or_default();
                        let sessions = page.sessions.into_iter().map(session_list_info).collect();
                        let response = ListSessionsResponse::new(sessions);
                        let response = page.next_cursor.map_or(response.clone(), |cursor| {
                            response.next_cursor(cursor.to_string())
                        });
                        responder.respond(response)
                    }
                    Err(error) => responder.respond_with_error(internal_error(error)),
                }
            },
            on_receive_request!(),
        )
        .on_receive_request(
            async move |request: ResumeSessionRequest,
                        responder: Responder<ResumeSessionResponse>,
                        cx: ConnectionTo<Client>| {
                let runtime = resume_runtime.clone();
                let raw_cx = cx.into_raw();
                let connection =
                    AcpConnection::from_runtime(&runtime, AcpProtocol::V2, raw_cx.clone());
                raw_cx.spawn(async move {
                    let session_id = request.session_id.to_string();
                    match validate_resume(&runtime, &request).await {
                        Ok(()) => {}
                        Err(error) => {
                            responder.respond_with_error(invalid_params(error))?;
                            return Ok(());
                        }
                    }
                    let since_cursor = request
                        .meta
                        .as_ref()
                        .and_then(|meta| meta.get("dwo"))
                        .and_then(Value::as_object)
                        .and_then(|dwo| {
                            let seq = dwo.get("sinceSeq")?.as_u64()?;
                            let anchor = dwo
                                .get("anchorTurnId")
                                .and_then(Value::as_str)
                                .filter(|id| !id.is_empty())
                                .map(str::to_string);
                            Some((seq, anchor))
                        });
                    let replay = request.replay_from.is_some();
                    let replace = replay || since_cursor.is_some();
                    match prepare_observer(&runtime, &session_id, replace).await {
                        Ok(mut prepared) => {
                            prepared.replay = replay;
                            prepared.since_cursor = since_cursor;
                            let snapshot_seq = prepared
                                .snapshot
                                .as_ref()
                                .and_then(|value| value.get("snapshot"))
                                .and_then(|snap| snap.get("seq"))
                                .and_then(Value::as_u64);
                            match session_config_options(&runtime, &session_id).await {
                                Ok(options) => {
                                    let commands =
                                        load_available_commands(&runtime, &session_id).await;
                                    // ACP v2 requires all replay updates, `replay_complete`, and the
                                    // current `state_update` to be sent BEFORE `ResumeSessionResponse`.
                                    if let Err(error) = activate_observer(
                                        &runtime,
                                        &session_id,
                                        &connection,
                                        prepared,
                                    )
                                    .await
                                    {
                                        responder.respond_with_error(internal_error(error))?;
                                        return Ok(());
                                    }
                                    let mut response = ResumeSessionResponse::new()
                                        .config_options(options)
                                        .available_commands(commands.clone());
                                    if let Some(seq) = snapshot_seq {
                                        response = response.meta(serde_json::Map::from_iter([(
                                            "dwo".to_string(),
                                            json!({ "seq": seq }),
                                        )]));
                                    }
                                    let result = responder.respond(response);
                                    if result.is_ok() {
                                        send_update(
                                            &connection,
                                            &session_id,
                                            SessionUpdate::AvailableCommandsUpdate(
                                                AvailableCommandsUpdate::new(commands),
                                            ),
                                        );
                                    }
                                    result
                                }
                                Err(error) => responder.respond_with_error(internal_error(error)),
                            }
                        }
                        Err(error) => responder.respond_with_error(internal_error(error)),
                    }?;
                    Ok(())
                })?;
                Ok(())
            },
            on_receive_request!(),
        )
        .on_receive_request(
            async move |request: CloseSessionRequest,
                        responder: Responder<CloseSessionResponse>,
                        _cx: ConnectionTo<Client>| {
                let runtime = close_runtime.clone();
                detach_session(&runtime, &request.session_id.to_string()).await;
                responder.respond(CloseSessionResponse::new())
            },
            on_receive_request!(),
        )
        .on_receive_request(
            async move |request: DeleteSessionRequest,
                        responder: Responder<DeleteSessionResponse>,
                        _cx: ConnectionTo<Client>| {
                let runtime = delete_runtime.clone();
                let session_id = request.session_id.to_string();
                match runtime
                    .request("session.del", json!({"sessionId": session_id}))
                    .await
                {
                    Ok(_) => {
                        detach_session(&runtime, &session_id).await;
                        runtime.clear_session_idempotency(&session_id);
                        responder.respond(DeleteSessionResponse::new())
                    }
                    Err(error) => responder.respond_with_error(internal_error(error)),
                }
            },
            on_receive_request!(),
        )
        .on_receive_request(
            async move |request: PromptRequest,
                        responder: Responder<PromptResponse>,
                        cx: ConnectionTo<Client>| {
                let runtime = prompt_runtime.clone();
                let raw_cx = cx.into_raw();
                let connection =
                    AcpConnection::from_runtime(&runtime, AcpProtocol::V2, raw_cx.clone());
                raw_cx.spawn(async move {
                    run_prompt(runtime, request, responder, connection).await;
                    Ok(())
                })?;
                Ok(())
            },
            on_receive_request!(),
        )
        .on_receive_request(
            async move |request: SetSessionConfigOptionRequest,
                        responder: Responder<SetSessionConfigOptionResponse>,
                        cx: ConnectionTo<Client>| {
                let connection =
                    AcpConnection::from_runtime(&set_runtime, AcpProtocol::V2, cx.into_raw());
                let session_id = request.session_id.to_string();
                let config_id = request.config_id.to_string();
                let Some(value) = request.value.as_id().map(ToString::to_string) else {
                    return responder
                        .respond_with_error(invalid_params("session config value must be an id"));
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
                match set_runtime.request("session.set", set_params).await {
                    Ok(value) => match session_config_options(&set_runtime, &session_id).await {
                        Ok(options) => {
                            let result =
                                responder.respond(SetSessionConfigOptionResponse::new(options));
                            let observed =
                                set_runtime.observers.lock().await.contains_key(&session_id);
                            if config_id == "model"
                                && !observed
                                && let Some((used, size, last_request)) = snapshot_usage(&value)
                            {
                                send_usage_update(
                                    &connection,
                                    &session_id,
                                    used,
                                    size,
                                    last_request,
                                );
                            }
                            result
                        }
                        Err(error) => responder.respond_with_error(internal_error(error)),
                    },
                    Err(error) => responder.respond_with_error(internal_error(error)),
                }
            },
            on_receive_request!(),
        )
        .on_receive_notification(
            async move |notification: CancelSessionNotification, _cx: ConnectionTo<Client>| {
                cancel_session_now(&cancel_runtime, &notification.session_id.to_string()).await;
                Ok(())
            },
            on_receive_notification!(),
        );
    connect_until_eof(agent, transport, eof)
        .await
        .map_err(|error| anyhow::anyhow!("ACP connection failed: {error}"))
}

pub(crate) async fn connect_until_eof<H, Run, Close, P, Transport>(
    agent: agent_client_protocol::Builder<Agent, H, Run, Close, P>,
    transport: Transport,
    eof: CancellationToken,
) -> agent_client_protocol::Result<()>
where
    P: agent_client_protocol::Protocol,
    H: agent_client_protocol::HandleDispatchFrom<Client> + 'static,
    Run: agent_client_protocol::RunWithConnectionTo<Client> + 'static,
    Close: agent_client_protocol::HandleConnectionClose<Client> + 'static,
    Transport: agent_client_protocol::ConnectTo<Agent> + 'static,
{
    agent
        .connect_with(transport, async move |_cx| {
            eof.cancelled().await;
            Ok(())
        })
        .await
}

pub(crate) async fn run_prompt(
    runtime: AcpRuntime,
    request: PromptRequest,
    responder: Responder<PromptResponse>,
    cx: AcpConnection,
) {
    let session_id = request.session_id.to_string();
    let idempotency_key = request.idempotency_key.as_ref().map(ToString::to_string);
    if request.prompt.is_empty() {
        let _ = responder.respond_with_error(invalid_params("prompt must not be empty"));
        return;
    }
    let prompt_blocks = request.prompt.clone();
    let content = match prompt_content(&request.prompt) {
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
    if let Some(key) = idempotency_key.as_deref() {
        match runtime.begin_idempotent_prompt(&session_id, key) {
            PromptIdempotencyAdmission::Fresh => {}
            PromptIdempotencyAdmission::RetryCompleted(message_id) => {
                let _ = responder.respond(PromptResponse::new(message_id));
                return;
            }
            PromptIdempotencyAdmission::RetryPending(mut rx) => {
                match rx.wait_for(Option::is_some).await {
                    Ok(outcome) => match outcome.clone() {
                        Some(Ok(message_id)) => {
                            let _ = responder.respond(PromptResponse::new(message_id));
                        }
                        Some(Err(error)) => {
                            let _ = responder.respond_with_error(internal_error(error));
                        }
                        None => {
                            let _ = responder
                                .respond_with_error(internal_error("idempotent prompt dropped"));
                        }
                    },
                    Err(_) => {
                        let _ = responder
                            .respond_with_error(internal_error("idempotent prompt dropped"));
                    }
                }
                return;
            }
        }
    }

    let fail_prompt = |responder: Responder<PromptResponse>, error: String| {
        if let Some(key) = idempotency_key.as_deref() {
            runtime.fail_idempotent_prompt(&session_id, key, &error);
        }
        let _ = responder.respond_with_error(internal_error(error));
    };

    let observer = match prepare_observer(&runtime, &session_id, false).await {
        Ok(prepared) => match activate_observer(&runtime, &session_id, &cx, prepared).await {
            Ok(observer) => observer,
            Err(error) => {
                fail_prompt(responder, error.to_string());
                return;
            }
        },
        Err(error) => {
            fail_prompt(responder, error.to_string());
            return;
        }
    };
    if command == Some(SlashCommand::Status) {
        let result = async {
            let snapshot = load_status_snapshot(&runtime, &session_id).await?;
            let text = render_status_summary(&snapshot);
            runtime
                .notify_status(&session_id, &observer.endpoint_id, text, json!({}), &cx)
                .await?;
            anyhow::Ok(())
        }
        .await;
        match result {
            Ok(()) => {
                let message_id = format!("cmd-{}", Uuid::new_v4());
                if let Some(key) = idempotency_key.as_deref() {
                    runtime.complete_idempotent_prompt(&session_id, key, &message_id);
                }
                let _ = responder.respond(PromptResponse::new(message_id));
            }
            Err(error) => fail_prompt(responder, error.to_string()),
        }
        return;
    }
    let response = match command {
        Some(SlashCommand::Compact) => {
            runtime
                .request(
                    "session.compact",
                    json!({
                        "sessionId": session_id,
                        "endpointId": observer.endpoint_id,
                    }),
                )
                .await
        }
        Some(SlashCommand::Cancel) => {
            runtime
                .request("session.cancel", json!({"sessionId": session_id}))
                .await
        }
        Some(SlashCommand::Resume) => {
            runtime
                .request(
                    "session.resume",
                    json!({
                        "sessionId": session_id,
                        "endpointId": observer.endpoint_id,
                    }),
                )
                .await
        }
        Some(SlashCommand::Fork) => {
            runtime
                .request("session.add", json!({"fromSessionId": session_id}))
                .await
        }
        Some(SlashCommand::Status) => unreachable!("status is handled before submitting a prompt"),
        None => {
            runtime
                .request(
                    "session.prompt",
                    json!({
                        "sessionId": session_id,
                        "endpointId": observer.endpoint_id,
                        "message": content,
                    }),
                )
                .await
        }
    };
    match response {
        Ok(value) => {
            let echoed_id = value
                .get("messageId")
                .and_then(Value::as_str)
                .map(str::to_string);
            let response_id = echoed_id
                .clone()
                .unwrap_or_else(|| format!("cmd-{}", Uuid::new_v4()));
            if let Some(key) = idempotency_key.as_deref() {
                runtime.complete_idempotent_prompt(&session_id, key, &response_id);
            }
            if let Some(message_id) = echoed_id.as_deref() {
                let prompt = serde_json::to_value(prompt_blocks)
                    .unwrap_or_else(|_| Value::Array(Vec::new()));
                send_user_message(
                    &cx,
                    &session_id,
                    message_id,
                    &prompt,
                    None,
                    None,
                    value.get("turnId").and_then(Value::as_str),
                    value.get("beforeStep").and_then(Value::as_u64),
                );
            }
            let _ = responder.respond(PromptResponse::new(response_id));
        }
        Err(error) => fail_prompt(responder, error.to_string()),
    }
}

pub(crate) fn validate_new_session(request: &NewSessionRequest) -> Result<()> {
    anyhow::ensure!(
        request.additional_directories.is_empty(),
        "additionalDirectories are not supported"
    );
    anyhow::ensure!(
        request.mcp_servers.is_empty(),
        "MCP session setup is not supported"
    );
    Ok(())
}

pub(crate) async fn validate_resume(
    runtime: &AcpRuntime,
    request: &ResumeSessionRequest,
) -> Result<()> {
    anyhow::ensure!(
        request.additional_directories.is_empty(),
        "additionalDirectories are not supported"
    );
    anyhow::ensure!(
        request.mcp_servers.is_empty(),
        "MCP session setup is not supported"
    );
    if let Some(replay_from) = &request.replay_from {
        anyhow::ensure!(
            matches!(replay_from, ReplayFrom::Start(_)),
            "unsupported replay cursor"
        );
    }
    let value = runtime
        .request("session.get", json!({"sessionId": request.session_id}))
        .await?;
    let requested = normalize_path(AsRef::<Path>::as_ref(&request.cwd));
    let stored = normalize_path(Path::new(
        value
            .pointer("/record/info/cwd")
            .and_then(Value::as_str)
            .context("session.get omitted cwd")?,
    ));
    anyhow::ensure!(
        requested == stored,
        "resume cwd does not match the session cwd"
    );
    Ok(())
}

pub(crate) async fn validate_fork(
    runtime: &AcpRuntime,
    request: &ForkSessionRequest,
) -> Result<()> {
    anyhow::ensure!(
        request.additional_directories.is_empty(),
        "additionalDirectories are not supported"
    );
    anyhow::ensure!(
        request.mcp_servers.is_empty(),
        "MCP session setup is not supported"
    );
    let value = runtime
        .request("session.get", json!({"sessionId": request.session_id}))
        .await?;
    anyhow::ensure!(
        normalize_path(AsRef::<Path>::as_ref(&request.cwd))
            == normalize_path(Path::new(
                value
                    .pointer("/record/info/cwd")
                    .and_then(Value::as_str)
                    .context("session.get omitted cwd")?,
            )),
        "fork cwd does not match the session cwd"
    );
    Ok(())
}

pub(crate) async fn fork_acp_session(
    runtime: &AcpRuntime,
    source_id: &str,
) -> Result<ForkSessionResponse> {
    let value = runtime
        .request("session.add", json!({"fromSessionId": source_id}))
        .await?;
    let id = value
        .get("sessionId")
        .and_then(Value::as_str)
        .context("session.add fork response omitted sessionId")?;
    let options = session_config_options(runtime, id).await?;
    let commands = load_available_commands(runtime, id).await;
    Ok(ForkSessionResponse::new(SessionId::new(id))
        .config_options(options)
        .available_commands(commands))
}

pub(crate) fn normalize_path(path: &Path) -> PathBuf {
    std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf())
}

pub(crate) async fn prepare_observer(
    runtime: &AcpRuntime,
    session_id: &str,
    replay: bool,
) -> Result<PreparedObserver> {
    prepare_observer_with(runtime, session_id, replay, |endpoint_id| async move {
        runtime.subscribe(session_id, &endpoint_id).await
    })
    .await
}

pub(crate) async fn prepare_observer_with<F, Fut>(
    runtime: &AcpRuntime,
    session_id: &str,
    replay: bool,
    subscribe: F,
) -> Result<PreparedObserver>
where
    F: FnOnce(String) -> Fut,
    Fut: std::future::Future<Output = Result<(Value, tokio::sync::mpsc::Receiver<Value>)>>,
{
    // Serialize reload/close for this session only. A slow subscription must
    // never hold the observer registry or delay another chat on the connection.
    let lock = runtime.observer_lock(session_id);
    let _session = lock.lock().await;
    {
        let mut observers = runtime.observers.lock().await;
        if let Some(observer) = observers.get(session_id).cloned() {
            if !replay && !observer.closed.load(Ordering::Acquire) {
                return Ok(PreparedObserver {
                    observer,
                    snapshot: None,
                    replay,
                    since_cursor: None,
                    events: None,
                });
            }
            observers.remove(session_id);
            observer.shutdown.cancel();
        }
    }

    let endpoint_id = format!("acp-{}", Uuid::new_v4());
    let (snapshot, events) = subscribe(endpoint_id.clone()).await?;
    let observer = Arc::new(SessionObserver {
        endpoint_id: endpoint_id.clone(),
        shutdown: CancellationToken::new(),
        closed: Arc::new(AtomicBool::new(false)),
    });
    runtime
        .observers
        .lock()
        .await
        .insert(session_id.to_string(), observer.clone());

    Ok(PreparedObserver {
        observer,
        snapshot: Some(snapshot),
        replay,
        since_cursor: None,
        events: Some(events),
    })
}

pub(crate) async fn defer_cancel_v1(
    runtime: &AcpRuntime,
    session_id: String,
    cx: &RawConnectionTo<Client>,
) {
    let Some(cancellation) = runtime.pending_cancels.schedule(session_id.clone()) else {
        complete_prompt(runtime, &session_id, Ok(StopReason::Cancelled)).await;
        return;
    };
    // v1 clients wait for the active prompt response before sending Send Now's
    // replacement prompt, so complete that response before the grace window.
    complete_prompt(runtime, &session_id, Ok(StopReason::Cancelled)).await;
    spawn_deferred_cancel(runtime.clone(), session_id, cancellation, cx);
}

/// The deferred cancel pairs with a possible Send-now replacement prompt on the
/// same connection. Spawning it on the connection means a client that goes away
/// during the grace window (closing a window or the whole client) takes the
/// pending cancel with it instead of stopping a daemon turn it no longer owns.
pub(crate) fn spawn_deferred_cancel(
    runtime: AcpRuntime,
    session_id: String,
    cancellation: Arc<CancellationToken>,
    cx: &RawConnectionTo<Client>,
) {
    let task_runtime = runtime.clone();
    let task_session_id = session_id.clone();
    let task_cancellation = cancellation.clone();
    let spawned = cx.spawn(async move {
        tokio::select! {
            _ = tokio::time::sleep(SEND_NOW_GRACE_PERIOD) => {
                if task_runtime
                    .pending_cancels
                    .finish(&task_session_id, &task_cancellation)
                {
                    cancel_session_now(&task_runtime, &task_session_id).await;
                }
            }
            _ = task_cancellation.cancelled() => {}
        }
        Ok::<(), AcpError>(())
    });
    if spawned.is_err() {
        runtime.pending_cancels.finish(&session_id, &cancellation);
    }
}

pub(crate) fn spawn_cancel_now(runtime: AcpRuntime, session_id: String) {
    tokio::spawn(async move {
        cancel_session_now(&runtime, &session_id).await;
    });
}

pub(crate) async fn cancel_session_now(runtime: &AcpRuntime, session_id: &str) {
    let _ = runtime
        .request("session.cancel", json!({"sessionId": session_id}))
        .await;
}

/// Detach a session view from this ACP connection without touching the daemon.
///
/// Clients deliver `session/close` when a chat, a window, or the whole client
/// shuts down. Sessions belong to the daemon, so closing a view must never
/// cancel running work or unload a session: only the event forwarding for this
/// connection stops, and the client can pick the session back up later with
/// `session/load`. Stop work with `session/cancel`; remove sessions with
/// `session/delete`.
pub(crate) async fn detach_session(runtime: &AcpRuntime, session_id: &str) {
    let lock = runtime.observer_lock(session_id);
    let _session = lock.lock().await;
    if let Some(observer) = runtime.observers.lock().await.remove(session_id) {
        observer.shutdown.cancel();
        let _ = runtime.client.unwatch_session(session_id).await;
    }
}

pub(crate) async fn activate_observer(
    runtime: &AcpRuntime,
    session_id: &str,
    cx: &AcpConnection,
    mut prepared: PreparedObserver,
) -> Result<Arc<SessionObserver>> {
    anyhow::ensure!(
        !prepared.observer.shutdown.is_cancelled(),
        "session view was detached"
    );
    if let Some((since_seq, anchor_turn_id)) = prepared.since_cursor.clone() {
        if let Some(snapshot) = prepared
            .snapshot
            .as_ref()
            .and_then(|value| value.get("snapshot"))
        {
            replay_since_cursor(
                runtime,
                cx,
                session_id,
                snapshot,
                since_seq,
                anchor_turn_id.as_deref(),
            )
            .await;
        } else {
            replay_snapshot_state(cx, session_id, &json!({}));
        }
    } else if prepared.replay {
        if let Some(snapshot) = prepared.snapshot.as_ref() {
            replay_snapshot(cx, session_id, snapshot);
        } else {
            if cx.protocol == AcpProtocol::V2 {
                send_update(
                    cx,
                    session_id,
                    SessionUpdate::ReplayComplete(ReplayComplete::new()),
                );
            }
            replay_snapshot_state(cx, session_id, &json!({}));
        }
    } else if let Some(snapshot) = prepared
        .snapshot
        .as_ref()
        .and_then(|value| value.get("snapshot"))
    {
        replay_snapshot_state(cx, session_id, snapshot);
    }
    if let Some(value) = prepared.snapshot.as_ref() {
        let state = value.get("snapshot").unwrap_or(value);
        if let Some(pending) = state
            .get("record")
            .and_then(|record| record.get("pending_questionnaire"))
            .filter(|pending| !pending.is_null())
            && let Some(questionnaire_id) = pending.get("id").and_then(Value::as_str)
        {
            spawn_questionnaire_delivery(
                runtime,
                cx,
                session_id,
                &prepared.observer.endpoint_id,
                questionnaire_id.to_string(),
                pending
                    .get("questions")
                    .cloned()
                    .unwrap_or_else(|| Value::Array(Vec::new())),
            );
        }
    }
    let Some(mut events) = prepared.events.take() else {
        return Ok(prepared.observer);
    };

    let observer_runtime = runtime.clone();
    let observer_session_id = session_id.to_string();
    let observer_endpoint_id = prepared.observer.endpoint_id.clone();
    let observer_shutdown = prepared.observer.shutdown.clone();
    let observer_closed = prepared.observer.closed.clone();
    let observer_cx = cx.clone();
    if let Err(error) = cx.inner.spawn(async move {
        {
            let forwarding = async {
                while let Some(frame) = events.recv().await {
                    if observer_shutdown.is_cancelled() {
                        break;
                    }
                    handle_session_event(
                        &observer_runtime,
                        &observer_cx,
                        &observer_session_id,
                        &observer_endpoint_id,
                        frame,
                    )
                    .await;
                }
            };
            tokio::select! {
                _ = observer_shutdown.cancelled() => {}
                _ = forwarding => {}
            }
        }
        observer_closed.store(true, Ordering::Release);
        let mut observers = observer_runtime.observers.lock().await;
        if observers
            .get(&observer_session_id)
            .is_some_and(|current| current.endpoint_id == observer_endpoint_id)
        {
            observers.remove(&observer_session_id);
        }
        Ok(())
    }) {
        prepared.observer.closed.store(true, Ordering::Release);
        let mut observers = runtime.observers.lock().await;
        if observers
            .get(session_id)
            .is_some_and(|current| Arc::ptr_eq(current, &prepared.observer))
        {
            observers.remove(session_id);
        }
        return Err(error.into());
    }
    Ok(prepared.observer)
}
