use crate::*;

pub(crate) async fn run_session(command: SessionCommand) -> Result<()> {
    let endpoint_id = format!("cli-{}", Uuid::new_v4());
    match command {
        SessionCommand::List {
            all,
            archived,
            num,
            page,
            sub,
            forked,
            json,
        } => {
            let page = page.max(1);
            let num = num.max(1);
            let value = ipc::request(
                "session.list",
                json!({
                    "all": all,
                    "archived": archived,
                    // `--all` = 活跃 + 归档一起；服务端的 `archived` 是「只看归档」，
                    // 语义不同，所以另开一个 includeArchived。
                    "includeArchived": all,
                    "forked": forked,
                    "limit": num,
                    // 服务端的 cursor 就是个 offset，页码在 CLI 侧换算。
                    "cursor": (page - 1) * num,
                }),
            )
            .await?;
            if json {
                output::line(format_args!("{}", serde_json::to_string_pretty(&value)?))?;
            } else {
                render::write_session_list(&value, page, num, sub)?;
            }
        }
        SessionCommand::Archive { id } => {
            let value =
                ipc::request("session.set", json!({"sessionId": id, "archived": true})).await?;
            render::write_value(&value)?;
        }
        SessionCommand::Unarchive { id } => {
            let value =
                ipc::request("session.set", json!({"sessionId": id, "archived": false})).await?;
            render::write_value(&value)?;
        }
        SessionCommand::Delete { id } => {
            ipc::request("session.del", json!({"sessionId": id})).await?;
            output::line(format_args!("Deleted session {}", id))?;
        }
        SessionCommand::Set {
            id,
            title,
            policy,
            model,
            reasoning,
            persistent,
            regenerate_title,
        } => {
            let id = resolve_session_id(id)?;
            anyhow::ensure!(
                title.is_some()
                    || policy.is_some()
                    || model.is_some()
                    || reasoning.is_some()
                    || persistent.is_some()
                    || regenerate_title,
                "session set requires at least one field"
            );
            let policy = policy
                .map(|value| SessionMode::parse(&value).map_err(anyhow::Error::msg))
                .transpose()?;
            let mut params = json!({
                "sessionId": &id,
                "title": title,
                "policyMode": policy,
                "model": model,
                "reasoning": reasoning,
                "regenerateTitle": regenerate_title.then_some(true),
            });
            if let Some(enabled) = persistent {
                params["persistent"] = json!(enabled);
            }
            let value = ipc::request("session.set", params).await?;
            render::write_value(&value)?;
            if regenerate_title {
                // 生成是后台任务：等新标题落回再退出，最多 15 秒。
                let previous = value
                    .pointer("/session/info/title")
                    .and_then(Value::as_str)
                    .map(str::to_string);
                let deadline = tokio::time::Instant::now() + Duration::from_secs(15);
                loop {
                    if tokio::time::Instant::now() >= deadline {
                        output::line(format_args!(
                            "标题生成中，稍后用 `dwo session status {id}` 查看"
                        ))?;
                        break;
                    }
                    tokio::time::sleep(Duration::from_millis(500)).await;
                    let status = ipc::request("session.get", json!({"sessionId": &id})).await?;
                    let current = status
                        .pointer("/record/info/title")
                        .and_then(Value::as_str)
                        .map(str::to_string);
                    if current != previous {
                        if let Some(title) = &current {
                            output::line(format_args!("title: {title}"))?;
                        }
                        break;
                    }
                }
            }
        }
        SessionCommand::Status { id, json } => {
            let id = resolve_session_id(id)?;
            let value = ipc::request("session.get", json!({"sessionId": id})).await?;
            if json {
                render::write_value(&value)?;
            } else {
                render::write_session_status(&value)?;
            }
        }
        SessionCommand::Fork { id, turn, turn_id } => {
            let id = resolve_session_id(id)?;
            let value = ipc::request(
                "session.add",
                json!({"fromSessionId": id, "turn": turn, "turnId": turn_id}),
            )
            .await?;
            render::write_value(&value)?;
        }
        SessionCommand::Prompt {
            message,
            prompt_file,
            title,
            cwd,
            project,
            section,
            policy,
            model,
            reasoning,
            persistent,
            to,
            from,
            once,
        } => {
            let message = read_prompt_text(message, prompt_file.as_deref())?;
            let policy = policy
                .map(|value| SessionMode::parse(&value).map_err(anyhow::Error::msg))
                .transpose()?;
            let mut params = json!({
                "sessionId": to,
                "fromSessionId": from,
                "endpointId": endpoint_id,
                "message": message,
                "title": title,
                "cwd": cwd,
                "projectId": project,
                "sectionId": section,
                "policyMode": policy,
                "model": model,
                "reasoning": reasoning,
            });
            if let Some(enabled) = persistent {
                params["persistent"] = json!(enabled);
            }
            let value = ipc::request("session.prompt", params).await?;
            render::write_value(&value)?;
            if once {
                let id = value["sessionId"]
                    .as_str()
                    .context("daemon omitted sessionId")?
                    .to_string();
                wait_until_idle(&id).await?;
                ipc::request("session.set", json!({"sessionId": &id, "archived": true})).await?;
                ipc::request("session.del", json!({"sessionId": id})).await?;
                output::line(format_args!("Ran once and deleted session {id}"))?;
            }
        }
        SessionCommand::Cancel { id } => {
            let id = resolve_session_id(id)?;
            ipc::request("session.cancel", json!({"sessionId": id})).await?;
            output::line(format_args!("Cancellation requested"))?;
        }
        SessionCommand::Resume { id } => {
            let value = ipc::request(
                "session.resume",
                json!({"sessionId": id, "endpointId": endpoint_id}),
            )
            .await?;
            render::write_value(&value)?;
        }
        SessionCommand::Approve {
            id,
            permission: requested,
            reason,
        } => {
            let id = resolve_session_id(id)?;
            let request_id = resolve_permission(&id, requested).await?;
            permission(id, endpoint_id, request_id, true, reason).await?;
        }
        SessionCommand::Deny {
            id,
            permission: requested,
            reason,
        } => {
            let id = resolve_session_id(id)?;
            let request_id = resolve_permission(&id, requested).await?;
            permission(id, endpoint_id, request_id, false, reason).await?;
        }
        SessionCommand::Watch {
            id,
            start,
            end,
            last,
            json,
        } => {
            let id = resolve_session_id(id)?;
            let view =
                ipc::request("session.turn.list", json!({"sessionId": id, "turns": 50})).await?;
            let entries = watch_entries(&view);
            let total = entries.len();
            let from = start.unwrap_or(0).min(total);
            let to = end.unwrap_or(total).min(total);
            let mut slice = entries[from..to].to_vec();
            if let Some(last) = last {
                let skip = slice.len().saturating_sub(last);
                slice = slice.split_off(skip);
            }
            if json {
                render::write_value(&Value::Array(slice))?;
            } else {
                for entry in &slice {
                    output::line(format_args!("{}", render_watch_entry(entry)))?;
                }
            }
        }
    }
    Ok(())
}

/// Resolve an omitted session id from the agent terminal environment.
pub(crate) fn resolve_session_id(id: Option<String>) -> Result<String> {
    resolve_session_id_with(id, std::env::var("DWO_SESSION_ID").ok())
}

pub(crate) fn resolve_session_id_with(
    id: Option<String>,
    environment: Option<String>,
) -> Result<String> {
    id.or_else(|| {
        environment
            .map(|value| value.trim().to_string())
            .filter(|value| !value.is_empty())
    })
    .context("session id is required; pass <ID> or run inside an agent terminal (DWO_SESSION_ID)")
}

/// 省略 permission id 时取该会话当前的 pending 请求。
pub(crate) async fn resolve_permission(
    session_id: &str,
    permission: Option<String>,
) -> Result<String> {
    if let Some(permission) = permission {
        return Ok(permission);
    }
    let view = ipc::request(
        "session.turn.list",
        json!({"sessionId": session_id, "turns": 0}),
    )
    .await?;
    view.pointer("/pending_permission/request_id")
        .and_then(Value::as_str)
        .map(str::to_string)
        .context("session has no pending permission request")
}

/// 等回合跑完（用于 `session prompt --once`）。
pub(crate) async fn wait_until_idle(session_id: &str) -> Result<()> {
    loop {
        tokio::time::sleep(Duration::from_millis(500)).await;
        let view = ipc::request(
            "session.turn.list",
            json!({"sessionId": session_id, "turns": 0}),
        )
        .await?;
        let active = view
            .get("active_turn_id")
            .is_some_and(|value| !value.is_null());
        let phase = view.get("phase").and_then(Value::as_str).unwrap_or("idle");
        if !active && phase == "idle" {
            return Ok(());
        }
    }
}

/// Extract plain text from a serialized `MessageContent` (array of `ContentBlock`),
/// with fallbacks for plain strings or legacy `{"text": "..."}` objects.
pub(crate) fn extract_content_text(content: Option<&Value>) -> String {
    match content {
        Some(Value::Array(blocks)) => blocks
            .iter()
            .filter_map(|block| {
                let kind = block.get("type").and_then(Value::as_str);
                if kind.is_none() || kind == Some("text") {
                    block.get("text").and_then(Value::as_str)
                } else {
                    None
                }
            })
            .collect::<Vec<_>>()
            .join("\n"),
        Some(Value::String(text)) => text.clone(),
        Some(Value::Object(map)) => map
            .get("text")
            .and_then(Value::as_str)
            .unwrap_or_default()
            .to_string(),
        _ => String::new(),
    }
}

pub(crate) fn render_watch_entry(entry: &Value) -> String {
    let at = match entry.get("at") {
        Some(Value::Number(value)) => value
            .as_u64()
            .map(|ms| {
                if ms == 0 {
                    "-".to_string()
                } else {
                    render::timestamp(ms)
                }
            })
            .unwrap_or_else(|| value.to_string()),
        Some(Value::String(text)) if !text.is_empty() => text.clone(),
        _ => "-".to_string(),
    };
    let kind = entry["kind"].as_str().unwrap_or("event");
    let reasoning = entry["reasoning"].as_str().unwrap_or_default();
    let text = entry["text"].as_str().unwrap_or_default();
    let error = entry["error"].as_str().unwrap_or_default();

    let mut rendered = format!("[{kind}] {at}\n");
    if !reasoning.is_empty() {
        rendered.push_str("[reasoning]\n");
        rendered.push_str(reasoning);
        rendered.push('\n');
    }
    if !text.is_empty() {
        rendered.push_str(text);
        rendered.push('\n');
    }
    if !error.is_empty() {
        rendered.push_str("[error] ");
        rendered.push_str(error);
        rendered.push('\n');
    }
    rendered
}

/// 只取 reasoning / 正文这些"内容事件"，工具调用一律略过。
pub(crate) fn watch_entries(view: &Value) -> Vec<Value> {
    let Some(transcript) = view.get("transcript").and_then(Value::as_array) else {
        return Vec::new();
    };
    transcript
        .iter()
        .filter_map(|event| {
            let payload = event.get("payload")?;
            let kind = payload.get("kind").and_then(Value::as_str)?;
            let at = event
                .get("recorded_at_ms")
                .and_then(Value::as_u64)
                .unwrap_or_default();
            match kind {
                "user_prompt_submitted" => {
                    let text = extract_content_text(payload.get("content"));
                    Some(json!({"kind": "user", "at": at, "text": text}))
                }
                "assistant_completed" => {
                    let text = payload
                        .get("content")
                        .and_then(Value::as_str)
                        .unwrap_or_default();
                    let reasoning = payload
                        .get("reasoning")
                        .and_then(Value::as_str)
                        .unwrap_or_default();
                    Some(json!({
                        "kind": "assistant",
                        "at": at,
                        "text": text,
                        "reasoning": reasoning,
                    }))
                }
                "assistant_interrupted" => {
                    let text = payload
                        .get("content")
                        .and_then(Value::as_str)
                        .unwrap_or_default();
                    let reasoning = payload
                        .get("reasoning")
                        .and_then(Value::as_str)
                        .unwrap_or_default();
                    let error = payload
                        .get("error_kind")
                        .and_then(Value::as_str)
                        .unwrap_or_default();
                    Some(json!({
                        "kind": "interrupted",
                        "at": at,
                        "text": text,
                        "reasoning": reasoning,
                        "error": error,
                    }))
                }
                _ => None,
            }
        })
        .collect()
}
