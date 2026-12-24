use super::*;

pub(crate) fn send_user_message(
    cx: &AcpConnection,
    session_id: &str,
    message_id: &str,
    content: &Value,
    source: Option<&Value>,
    relay: Option<&Value>,
    turn_id: Option<&str>,
    before_step: Option<u64>,
) {
    let blocks = acp_content_blocks(content);
    if cx.protocol == AcpProtocol::V2 && source.and_then(Value::as_str) == Some("session") {
        let mut message = SessionMessage::new(message_id.to_string())
            .recipient_session_id(SessionId::new(session_id))
            .content(blocks);
        if let Some(peer_id) = relay
            .and_then(|value| value.get("session_id"))
            .and_then(Value::as_str)
            .filter(|id| !id.is_empty())
        {
            message = message.sender_session_id(SessionId::new(peer_id));
        }
        message = message.meta(user_message_meta(source, relay, turn_id, before_step));
        send_update(cx, session_id, SessionUpdate::SessionMessage(message));
        return;
    }
    let mut update = UserMessage::new(message_id.to_string()).content(blocks);
    if source.is_some() || relay.is_some() || turn_id.is_some() || before_step.is_some() {
        update = update.meta(user_message_meta(source, relay, turn_id, before_step));
    }
    send_update(cx, session_id, SessionUpdate::UserMessage(update));
}

/// `_meta.dwo` of one assistant frame: the model call (step) it belongs to.
///
/// Reasoning, answer and tool calls of one step share the number, so the client
/// can order them without depending on which frame arrived first.
pub(crate) fn step_meta(step: u64, turn_id: Option<&str>) -> serde_json::Map<String, Value> {
    let mut dwo = serde_json::Map::from_iter([("stepId".to_string(), json!(step))]);
    if let Some(turn_id) = turn_id {
        dwo.insert("turnId".to_string(), json!(turn_id));
    }
    serde_json::Map::from_iter([("dwo".to_string(), Value::Object(dwo))])
}

/// Step stamped on a streamed delta. Deltas are live-only and always carry it.
pub(crate) fn payload_step(payload: &Value) -> u64 {
    payload
        .get("step_id")
        .and_then(Value::as_u64)
        .unwrap_or_default()
}

pub(crate) fn send_agent_chunk(
    cx: &AcpConnection,
    session_id: &str,
    message_id: &str,
    payload: &Value,
    text: &str,
) {
    cx.mark_streamed(message_id, false);
    send_update(
        cx,
        session_id,
        SessionUpdate::AgentMessageChunk(
            ContentChunk::new(
                ContentBlock::Text(TextContent::new(text.to_string())),
                message_id.to_string(),
            )
            .meta(step_meta(
                payload_step(payload),
                payload.get("turn_id").and_then(Value::as_str),
            )),
        ),
    );
}

pub(crate) fn send_thought_chunk(
    cx: &AcpConnection,
    session_id: &str,
    message_id: &str,
    payload: &Value,
    text: &str,
) {
    cx.mark_streamed(message_id, true);
    send_update(
        cx,
        session_id,
        SessionUpdate::AgentThoughtChunk(
            ContentChunk::new(
                ContentBlock::Text(TextContent::new(text.to_string())),
                message_id.to_string(),
            )
            .meta(step_meta(
                payload_step(payload),
                payload.get("turn_id").and_then(Value::as_str),
            )),
        ),
    );
}

pub(crate) fn send_assistant_completed(
    cx: &AcpConnection,
    session_id: &str,
    payload: &Value,
    step: u64,
) {
    let (reasoning, content) = assistant_completed_text(payload);
    let mut meta = step_meta(step, payload.get("turn_id").and_then(Value::as_str));
    if let Some(dwo) = meta.get_mut("dwo").and_then(Value::as_object_mut) {
        dwo.insert(
            "forkable".to_string(),
            json!(
                payload
                    .get("tool_calls")
                    .and_then(Value::as_array)
                    .is_some_and(Vec::is_empty)
            ),
        );
    }
    if let (Some(message_id), Some(reasoning)) = (
        payload.get("thought_message_id").and_then(Value::as_str),
        reasoning,
    ) {
        // Always send the final thought snapshot. A streamed thought has no
        // other explicit end marker: clients clear their "thinking" preview
        // when this snapshot arrives. Suppressing it after streamed chunks
        // leaves the preview open until an unrelated answer/tool event (or a
        // full reconnect) happens, which is especially visible when the turn
        // is still running. The reasoning summary is small enough to resend.
        send_update(
            cx,
            session_id,
            SessionUpdate::AgentThought(
                AgentThought::new(message_id.to_string())
                    .content(vec![ContentBlock::Text(TextContent::new(
                        reasoning.to_string(),
                    ))])
                    .meta(meta.clone()),
            ),
        );
    }
    if let (Some(message_id), Some(content)) =
        (payload.get("message_id").and_then(Value::as_str), content)
        && cx.should_send_completed(message_id, false)
    {
        send_update(
            cx,
            session_id,
            SessionUpdate::AgentMessage(
                AgentMessage::new(message_id.to_string())
                    .content(vec![ContentBlock::Text(TextContent::new(
                        content.to_string(),
                    ))])
                    .meta(meta),
            ),
        );
    }
}

pub(crate) fn send_assistant_interrupted(
    cx: &AcpConnection,
    session_id: &str,
    payload: &Value,
    step: u64,
) {
    let meta = notification_meta(
        "interrupted_attempt",
        "warning",
        json!({
            "errorKind": payload.get("error_kind").cloned().unwrap_or(Value::Null),
        }),
    );
    let mut meta = meta;
    if let Some(dwo) = meta.get_mut("dwo").and_then(Value::as_object_mut) {
        dwo.insert("stepId".to_string(), json!(step));
    }
    if let (Some(message_id), Some(reasoning)) = (
        payload.get("thought_message_id").and_then(Value::as_str),
        payload
            .get("reasoning")
            .and_then(Value::as_str)
            .filter(|text| !text.is_empty()),
    ) {
        // Same boundary rule as completion: an interrupted/retried thought
        // must still tell clients that this preview stopped streaming.
        send_update(
            cx,
            session_id,
            SessionUpdate::AgentThought(
                AgentThought::new(message_id.to_string())
                    .content(vec![ContentBlock::Text(TextContent::new(reasoning))])
                    .meta(meta.clone()),
            ),
        );
    }
    if let (Some(message_id), Some(content)) = (
        payload.get("message_id").and_then(Value::as_str),
        payload
            .get("content")
            .and_then(Value::as_str)
            .filter(|text| !text.is_empty()),
    ) {
        let send_content = cx.should_send_completed(message_id, false);
        if send_content || cx.protocol == AcpProtocol::V1 {
            let content = if send_content {
                vec![ContentBlock::Text(TextContent::new(content))]
            } else {
                vec![ContentBlock::Text(TextContent::new("\u{200b}"))]
            };
            send_update(
                cx,
                session_id,
                SessionUpdate::AgentMessage(
                    AgentMessage::new(message_id.to_string())
                        .content(content)
                        .meta(meta),
                ),
            );
        }
    }
}

pub(crate) fn notification_wire_data(payload: &Value) -> Value {
    let mut data = payload.get("data").cloned().unwrap_or_else(|| json!({}));
    if let Some(object) = data.as_object_mut() {
        // Internal prompt reconstruction text stays in SQLite, not ACP wire payloads.
        object.remove("modelContext");
    }
    data
}

pub(crate) fn send_notification(cx: &AcpConnection, session_id: &str, payload: &Value) {
    let Some(message_id) = payload.get("message_id").and_then(Value::as_str) else {
        return;
    };
    let Some(text) = payload.get("text").and_then(Value::as_str) else {
        return;
    };
    let category = payload
        .get("category")
        .and_then(Value::as_str)
        .unwrap_or("notification");
    let level = payload
        .get("level")
        .and_then(Value::as_str)
        .unwrap_or("info");
    let data = notification_wire_data(payload);
    send_system_notification(
        cx,
        session_id,
        message_id,
        payload.get("turn_id").and_then(Value::as_str),
        category,
        level,
        text,
        data,
    );
}

pub(crate) fn send_system_notification(
    cx: &AcpConnection,
    session_id: &str,
    message_id: &str,
    turn_id: Option<&str>,
    category: &str,
    level: &str,
    text: &str,
    data: Value,
) {
    match cx.protocol {
        // ACP v1 has no `compaction_update` or `notice` support for legacy v1
        // clients without explicit client capability negotiation; keep the
        // human-readable `agent_message` fallback there.
        AcpProtocol::V1 => send_update(
            cx,
            session_id,
            SessionUpdate::AgentMessage(
                AgentMessage::new(message_id.to_string())
                    .content(vec![ContentBlock::Text(TextContent::new(text))])
                    .meta(notification_meta_for(category, level, data, turn_id)),
            ),
        ),
        AcpProtocol::V2 => {
            send_update(
                cx,
                session_id,
                v2_system_event_update(message_id, turn_id, category, level, text, data),
            );
        }
    }
}

pub(crate) fn v2_system_event_update(
    message_id: &str,
    turn_id: Option<&str>,
    category: &str,
    level: &str,
    text: &str,
    data: Value,
) -> SessionUpdate {
    let meta = v2_notification_meta(message_id, turn_id, category, level, text, data.clone());
    if let Some(status) = match category {
        "compaction_started" => Some(CompactionStatus::InProgress),
        "compaction_completed" => Some(CompactionStatus::Completed),
        "compaction_failed" => Some(CompactionStatus::Failed),
        "compaction_cancelled" => Some(CompactionStatus::Cancelled),
        _ => None,
    } {
        let compaction_id = data
            .get("compactionId")
            .or_else(|| data.get("compaction_id"))
            .and_then(Value::as_str)
            .filter(|id| !id.is_empty())
            .unwrap_or(message_id);
        let mut update = CompactionUpdate::new(compaction_id)
            .status(status)
            .meta(meta);
        if category == "compaction_completed"
            && let Some(summary) = data
                .get("summary")
                .and_then(Value::as_str)
                .filter(|summary| !summary.is_empty())
        {
            update = update.summary(vec![ContentBlock::Text(TextContent::new(summary))]);
        }
        if category == "compaction_failed" {
            let error = data
                .get("error")
                .and_then(Value::as_str)
                .filter(|error| !error.is_empty())
                .unwrap_or(text);
            if !error.is_empty() {
                update = update.error(error.to_string());
            }
        }
        return SessionUpdate::CompactionUpdate(update);
    }

    let severity = match level {
        "error" => NoticeSeverity::Error,
        "warning" => NoticeSeverity::Warning,
        _ => NoticeSeverity::Info,
    };
    let title = notice_title(category, text);
    let mut notice = Notice::new(severity, title).meta(meta);
    if !text.is_empty() {
        notice = notice.description(text.to_string());
    }
    SessionUpdate::Notice(notice)
}

pub(crate) fn notice_title(category: &str, text: &str) -> String {
    match category {
        "status" => "Session status".to_string(),
        "model_retrying" => "Retrying model request".to_string(),
        "turn_cancelled" => "Turn cancelled".to_string(),
        "turn_failed" => "Turn failed".to_string(),
        "background_terminal_exited" => "Background terminal exited".to_string(),
        "background_terminal_wake_limit" => "Background terminal wake limit reached".to_string(),
        _ => text
            .lines()
            .map(str::trim)
            .find(|line| !line.is_empty())
            .unwrap_or(if category.is_empty() {
                "Notice"
            } else {
                category
            })
            .to_string(),
    }
}

pub(crate) fn v2_notification_meta(
    message_id: &str,
    turn_id: Option<&str>,
    category: &str,
    level: &str,
    text: &str,
    data: Value,
) -> serde_json::Map<String, Value> {
    let mut dwo = serde_json::Map::from_iter([
        ("kind".to_string(), json!("system_notification")),
        ("messageId".to_string(), json!(message_id)),
        ("category".to_string(), json!(category)),
        ("level".to_string(), json!(level)),
        ("text".to_string(), json!(text)),
        ("data".to_string(), data),
    ]);
    if let Some(turn_id) = turn_id {
        dwo.insert("turnId".to_string(), json!(turn_id));
    }
    serde_json::Map::from_iter([("dwo".to_string(), Value::Object(dwo))])
}

pub(crate) fn notification_meta(
    category: &str,
    level: &str,
    data: Value,
) -> serde_json::Map<String, Value> {
    notification_meta_for(category, level, data, None)
}

pub(crate) fn notification_meta_for(
    category: &str,
    level: &str,
    data: Value,
    turn_id: Option<&str>,
) -> serde_json::Map<String, Value> {
    let mut dwo = serde_json::Map::from_iter([
        ("kind".to_string(), json!("system_notification")),
        ("category".to_string(), json!(category)),
        ("level".to_string(), json!(level)),
        ("data".to_string(), data),
    ]);
    if let Some(turn_id) = turn_id {
        dwo.insert("turnId".to_string(), json!(turn_id));
    }
    serde_json::Map::from_iter([("dwo".to_string(), Value::Object(dwo))])
}

pub(crate) fn user_message_meta(
    source: Option<&Value>,
    relay: Option<&Value>,
    turn_id: Option<&str>,
    before_step: Option<u64>,
) -> serde_json::Map<String, Value> {
    let mut dwo = serde_json::Map::from_iter([("kind".to_string(), json!("user_message"))]);
    if let Some(source) = source {
        dwo.insert("source".to_string(), source.clone());
    }
    if let Some(relay) = relay {
        dwo.insert("relay".to_string(), relay.clone());
    }
    if let Some(turn_id) = turn_id {
        dwo.insert("turnId".to_string(), json!(turn_id));
    }
    if let Some(before_step) = before_step {
        dwo.insert("beforeStep".to_string(), json!(before_step));
    }
    serde_json::Map::from_iter([("dwo".to_string(), Value::Object(dwo))])
}

pub(crate) fn send_state(cx: &AcpConnection, session_id: &str, state: StateUpdate) {
    send_update(cx, session_id, SessionUpdate::StateUpdate(state));
}

pub(crate) fn send_idle(cx: &AcpConnection, session_id: &str, reason: StopReason) {
    send_state(
        cx,
        session_id,
        StateUpdate::Idle(IdleStateUpdate::new().stop_reason(reason)),
    );
}

pub(crate) fn send_session_info_update(
    cx: &AcpConnection,
    session_id: &str,
    title: &str,
    updated_at_ms: Option<u64>,
) {
    let update = session_info_update(title, updated_at_ms);
    send_update(cx, session_id, update);
}

pub(crate) fn session_info_update(title: &str, updated_at_ms: Option<u64>) -> SessionUpdate {
    let mut update = SessionInfoUpdate::new().title(title.to_string());
    if let Some(updated_at_ms) = updated_at_ms {
        update = update.updated_at(timestamp_rfc3339(updated_at_ms));
    }
    SessionUpdate::SessionInfoUpdate(update)
}

pub(crate) fn send_usage_update(
    cx: &AcpConnection,
    session_id: &str,
    used: u64,
    size: u64,
    last_request: Option<&Value>,
) {
    send_update(cx, session_id, usage_update(used, size, last_request));
}

pub(crate) fn usage_update(used: u64, size: u64, last_request: Option<&Value>) -> SessionUpdate {
    let mut update = UsageUpdate::new(used, size);
    if let Some(last_request) = last_request.and_then(last_request_usage_meta) {
        update = update.meta(serde_json::Map::from_iter([(
            "dwo".to_string(),
            json!({ "lastRequest": last_request }),
        )]));
    }
    SessionUpdate::UsageUpdate(update)
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct AcpLastRequestUsage {
    #[serde(default, alias = "input_tokens")]
    input_tokens: u64,
    #[serde(default, alias = "cached_tokens")]
    cached_tokens: u64,
    #[serde(default, alias = "output_tokens")]
    output_tokens: u64,
    #[serde(default, alias = "duration_ms")]
    duration_ms: u64,
}

pub(crate) fn last_request_usage_meta(value: &Value) -> Option<Value> {
    let usage: AcpLastRequestUsage = serde_json::from_value(value.clone()).ok()?;
    (usage.input_tokens > 0 || usage.output_tokens > 0)
        .then(|| serde_json::to_value(usage).ok())
        .flatten()
}

pub(crate) fn ensure_subagent_announced(
    cx: &AcpConnection,
    parent_session_id: &str,
    child_session_id: &str,
) {
    if cx.protocol != AcpProtocol::V2 || child_session_id.is_empty() {
        return;
    }
    if cx.record_subagent(parent_session_id, child_session_id) {
        send_update(
            cx,
            parent_session_id,
            SessionUpdate::SubagentUpdate(SubagentUpdate::new(child_session_id.to_string())),
        );
    }
}

pub(crate) fn send_subagent_update(
    cx: &AcpConnection,
    parent_session_id: &str,
    child_session_id: &str,
    title: Option<&str>,
    status: Option<&str>,
    error: Option<&str>,
) {
    if cx.protocol != AcpProtocol::V2 || child_session_id.is_empty() {
        return;
    }
    cx.record_subagent(parent_session_id, child_session_id);
    let mut update = SubagentUpdate::new(child_session_id.to_string());
    if let Some(title) = title.filter(|title| !title.is_empty()) {
        update = update.title(title.to_string());
    }
    match status {
        Some("running") => {
            update = update.state(StateUpdate::Running(RunningStateUpdate::new()));
        }
        Some("completed" | "idle") => {
            update = update.state(StateUpdate::Idle(
                IdleStateUpdate::new().stop_reason(StopReason::EndTurn),
            ));
        }
        Some("cancelled" | "canceled") => {
            update = update.state(StateUpdate::Idle(
                IdleStateUpdate::new().stop_reason(StopReason::Cancelled),
            ));
        }
        Some("failed" | "error") => {
            update = update.state(StateUpdate::Idle(
                IdleStateUpdate::new().stop_reason(error_stop_reason(error)),
            ));
        }
        Some("closed") => {
            update = update.state(None);
        }
        _ => {}
    }
    send_update(cx, parent_session_id, SessionUpdate::SubagentUpdate(update));
}

pub(crate) fn send_tool_started(cx: &AcpConnection, session_id: &str, payload: &Value, step: u64) {
    if cx.protocol == AcpProtocol::V2
        && payload["call"]["tool_name"].as_str() == Some("manage_subagent")
        && let Some(agent_id) = payload["call"]["raw_input"]["agent_id"]
            .as_str()
            .map(str::trim)
            .filter(|id| !id.is_empty())
    {
        ensure_subagent_announced(cx, session_id, agent_id);
    }
    let tool = tool_started(payload, step);
    match cx.protocol {
        AcpProtocol::V1 => {
            let Ok(update) = frontend_v1::v2_to_v1_tool_call_update(tool) else {
                return;
            };
            let Ok(tool) = v1::ToolCall::try_from(update) else {
                return;
            };
            let _ = cx.inner.send_notification_to(
                Client,
                v1::SessionNotification::new(
                    v1::SessionId::new(session_id),
                    v1::SessionUpdate::ToolCall(tool),
                ),
            );
        }
        AcpProtocol::V2 => {
            send_update(cx, session_id, SessionUpdate::ToolCallUpdate(tool));
        }
    }
}

pub(crate) fn send_tool_updated(cx: &AcpConnection, session_id: &str, payload: &Value, step: u64) {
    let mut update = tool_started(payload, step);
    if cx.protocol == AcpProtocol::V2 {
        // A lifecycle/input refresh must not replace previously appended diffs
        // or terminal references, nor reset a more specific kind to `other`.
        update.content = Default::default();
        update.kind = Default::default();
    }
    send_update(cx, session_id, SessionUpdate::ToolCallUpdate(update));
}

pub(crate) fn send_tool_completed(
    cx: &AcpConnection,
    session_id: &str,
    payload: &Value,
    step: u64,
) {
    if cx.protocol == AcpProtocol::V2 {
        let result = &payload["result"];
        let output = &result["output"];
        let tool_name = result["tool_name"]
            .as_str()
            .or_else(|| output["tool"].as_str());
        match tool_name {
            Some("run_subagent" | "manage_subagent") => {
                if let Some(agent_id) = output["agent_id"]
                    .as_str()
                    .map(str::trim)
                    .filter(|id| !id.is_empty())
                {
                    send_subagent_update(
                        cx,
                        session_id,
                        agent_id,
                        output["title"].as_str(),
                        output["status"].as_str(),
                        output["error"].as_str(),
                    );
                }
                if let Some(agents) = output["agents"].as_array() {
                    for item in agents {
                        if let Some(agent_id) = item["agent_id"]
                            .as_str()
                            .map(str::trim)
                            .filter(|id| !id.is_empty())
                        {
                            send_subagent_update(
                                cx,
                                session_id,
                                agent_id,
                                item["title"].as_str(),
                                item["status"].as_str(),
                                item["error"].as_str(),
                            );
                        }
                    }
                }
            }
            _ => {}
        }
    }
    // Terminal tool output is only the unread (possibly truncated/lossy) poll
    // result. It is neither an authoritative snapshot nor a new stream chunk.
    // The terminal's byte stream and exit event are delivered independently.
    send_tool_patch(cx, session_id, tool_completed(payload, step));
}

pub(crate) fn send_tool_patch(cx: &AcpConnection, session_id: &str, mut update: ToolCallUpdate) {
    if cx.protocol == AcpProtocol::V2 {
        let content = std::mem::take(&mut update.content);
        if let MaybeUndefined::Value(content) = content {
            for item in content {
                send_update(
                    cx,
                    session_id,
                    SessionUpdate::ToolCallContentChunk(ToolCallContentChunk::new(
                        update.tool_call_id.clone(),
                        item,
                    )),
                );
            }
        }
    }
    send_update(cx, session_id, SessionUpdate::ToolCallUpdate(update));
}

pub(crate) fn send_terminal_opened(cx: &AcpConnection, session_id: &str, payload: &Value) {
    let terminal_id = payload["terminal_id"].as_str().unwrap_or("terminal");
    let mut terminal = TerminalUpdate::new(terminal_id.to_string())
        .command(payload["command"].as_str().unwrap_or_default().to_string());
    if let Some(cwd) = payload["cwd"].as_str() {
        terminal = terminal.cwd(PathBuf::from(cwd));
    }
    if let Some(summary) = payload["summary"]
        .as_str()
        .map(str::trim)
        .filter(|summary| !summary.is_empty())
    {
        terminal = terminal.meta(serde_json::Map::from_iter([(
            "dwo".into(),
            json!({"summary": summary}),
        )]));
    }
    send_update(cx, session_id, SessionUpdate::TerminalUpdate(terminal));
    if let Some(tool_call_id) = payload["tool_call_id"].as_str() {
        send_tool_patch(
            cx,
            session_id,
            ToolCallUpdate::new(tool_call_id.to_string()).content(vec![ToolCallContent::Terminal(
                Terminal::new(terminal_id.to_string()),
            )]),
        );
    }
}

pub(crate) fn send_terminal_output(cx: &AcpConnection, session_id: &str, payload: &Value) {
    let Some(terminal_id) = payload["terminal_id"].as_str() else {
        return;
    };
    let Some(bytes) = decode_bytes(&payload["data"]) else {
        return;
    };
    let encoded = base64::engine::general_purpose::STANDARD.encode(bytes);
    send_update(
        cx,
        session_id,
        SessionUpdate::TerminalOutputChunk(TerminalOutputChunk::new(
            terminal_id.to_string(),
            encoded,
        )),
    );
}

pub(crate) fn send_terminal_exited(cx: &AcpConnection, session_id: &str, payload: &Value) {
    let Some(terminal_id) = payload["terminal_id"].as_str() else {
        return;
    };
    if let Some(bytes) = decode_bytes(&payload["output"]) {
        if !bytes.is_empty() {
            let encoded = base64::engine::general_purpose::STANDARD.encode(bytes);
            let dropped = payload["dropped_bytes"].as_u64().unwrap_or(0);
            send_update(
                cx,
                session_id,
                SessionUpdate::TerminalUpdate(TerminalUpdate::new(terminal_id.to_string()).output(
                    TerminalOutput::new(encoded).meta(serde_json::Map::from_iter([(
                        "dwo".into(),
                        json!({"droppedBytes": dropped, "truncated": dropped != 0}),
                    )])),
                )),
            );
        }
    }
    let mut status = TerminalExitStatus::new();
    if let Some(code) = payload["exit_code"].as_i64() {
        status = status.exit_code(code);
    }
    send_update(
        cx,
        session_id,
        SessionUpdate::TerminalUpdate(
            TerminalUpdate::new(terminal_id.to_string()).exit_status(status),
        ),
    );
}

pub(crate) fn send_file_read(cx: &AcpConnection, session_id: &str, payload: &Value) {
    let Some(tool_call_id) = payload["tool_call_id"].as_str() else {
        return;
    };
    send_update(
        cx,
        session_id,
        SessionUpdate::ToolCallUpdate(
            ToolCallUpdate::new(tool_call_id.to_string())
                .kind(ToolKind::Read)
                .status(ToolCallStatus::Completed),
        ),
    );
}

pub(crate) fn send_file_changed(cx: &AcpConnection, session_id: &str, payload: &Value) {
    let (Some(tool_call_id), Some(changes)) = (
        payload["tool_call_id"].as_str(),
        payload["changes"].as_array(),
    ) else {
        return;
    };
    let changes = changes
        .iter()
        .filter_map(|change| {
            let path = PathBuf::from(change["path"].as_str()?);
            let kind = change["kind"].as_str().unwrap_or("update");
            Some(match kind {
                "add" => DiffChange::add(path),
                "delete" => DiffChange::delete(path),
                "move" => {
                    let moved_to = PathBuf::from(
                        change["movedTo"]
                            .as_str()
                            .or_else(|| change["moved_to"].as_str())?,
                    );
                    DiffChange::move_file(path, moved_to)
                }
                _ => DiffChange::modify(path),
            })
        })
        .collect::<Vec<_>>();
    let patch = payload["patch"].as_str().filter(|patch| !patch.is_empty());
    let diff = match patch {
        Some(patch) => Diff::patch(patch, changes),
        None => Diff::new(changes),
    };
    let update = ToolCallUpdate::new(tool_call_id.to_string())
        .kind(ToolKind::Edit)
        .status(ToolCallStatus::Completed)
        .content(vec![ToolCallContent::Diff(Box::new(diff))]);
    send_tool_patch(cx, session_id, update);
}

pub(crate) fn tool_started(payload: &Value, step: u64) -> ToolCallUpdate {
    let call = &payload["call"];
    let id: ToolCallId = call["tool_call_id"]
        .as_str()
        .unwrap_or("unknown")
        .to_string()
        .into();
    let name = call["tool_name"].as_str().unwrap_or("tool");
    let raw_input = call.get("raw_input").cloned().unwrap_or(Value::Null);
    let mut tool = ToolCallUpdate::new(id)
        .name(name.to_string())
        .title(name.to_string())
        .kind(tool_kind_for_name(name))
        .status(acp_tool_status(call.get("status").and_then(Value::as_str)))
        .raw_input(raw_input.clone())
        .meta(step_meta(
            step,
            payload.get("turn_id").and_then(Value::as_str),
        ));
    let mut content = render_tool_input(name, &raw_input)
        .map(text_content)
        .unwrap_or_default();
    // Check/input/kill calls reuse an existing task/terminal and have no new
    // terminal_opened event of their own.
    let existing_terminal_id = match name {
        "manage_task" => raw_input.get("task_id").and_then(Value::as_str),
        _ => None,
    };
    if let Some(id) = existing_terminal_id
        && !id.trim().is_empty()
    {
        content.push(ToolCallContent::Terminal(Terminal::new(id.trim())));
    }
    if name == "manage_subagent"
        && let Some(agent_id) = raw_input
            .get("agent_id")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|id| !id.is_empty())
    {
        content.push(ToolCallContent::Session(SessionReference::new(agent_id)));
    }
    if !content.is_empty() {
        tool = tool.content(content);
    }
    tool
}

pub(crate) fn acp_tool_status(status: Option<&str>) -> ToolCallStatus {
    match status {
        Some("pending") => ToolCallStatus::Pending,
        Some("completed") => ToolCallStatus::Completed,
        Some("failed" | "cancelled" | "canceled") => ToolCallStatus::Failed,
        _ => ToolCallStatus::InProgress,
    }
}

pub(crate) fn tool_completed(payload: &Value, step: u64) -> ToolCallUpdate {
    let result = &payload["result"];
    let id: ToolCallId = result["tool_call_id"]
        .as_str()
        .unwrap_or("unknown")
        .to_string()
        .into();
    let failed = result["output"]["status"].as_str().is_some_and(|status| {
        matches!(
            status,
            "error" | "failed" | "cancelled" | "canceled" | "blocked_by_policy"
        )
    });
    let output = result.get("output").cloned().unwrap_or(Value::Null);
    let mut update = ToolCallUpdate::new(id)
        .status(if failed {
            ToolCallStatus::Failed
        } else {
            ToolCallStatus::Completed
        })
        .meta(step_meta(
            step,
            payload.get("turn_id").and_then(Value::as_str),
        ))
        .raw_output(output.clone());
    if let Some(name) = result["tool_name"].as_str().filter(|name| !name.is_empty()) {
        update = update.name(name.to_string());
    }
    let mut content = render_tool_output(&output)
        .map(text_content)
        .unwrap_or_default();
    let tool_name = result["tool_name"]
        .as_str()
        .or_else(|| output["tool"].as_str());
    match tool_name {
        Some("run_subagent") => {
            if let Some(agent_id) = output["agent_id"]
                .as_str()
                .map(str::trim)
                .filter(|id| !id.is_empty())
            {
                content.push(ToolCallContent::Session(SessionReference::new(agent_id)));
            }
            if let Some(agents) = output["agents"].as_array() {
                for item in agents {
                    if let Some(agent_id) = item["agent_id"]
                        .as_str()
                        .map(str::trim)
                        .filter(|id| !id.is_empty())
                    {
                        content.push(ToolCallContent::Session(SessionReference::new(agent_id)));
                    }
                }
            }
        }
        Some("manage_subagent") => {
            if let Some(agents) = output["agents"].as_array() {
                for item in agents {
                    if let Some(agent_id) = item["agent_id"]
                        .as_str()
                        .map(str::trim)
                        .filter(|id| !id.is_empty())
                    {
                        content.push(ToolCallContent::Session(SessionReference::new(agent_id)));
                    }
                }
            }
        }
        _ => {}
    }
    if !content.is_empty() {
        update = update.content(content);
    }
    update
}

pub(crate) fn tool_kind_for_name(name: &str) -> ToolKind {
    match name {
        "read_file" => ToolKind::Read,
        "file_edit" => ToolKind::Edit,
        "run_task" | "manage_task" => ToolKind::Execute,
        "todo" | "todo.update" | "todo.get" => ToolKind::Think,
        _ => ToolKind::Other,
    }
}

pub(crate) fn render_tool_input(name: &str, input: &Value) -> Option<String> {
    let preferred = match name {
        "run_task" => input.get("cmd").and_then(Value::as_str),
        "manage_task" => match input.get("action").and_then(Value::as_str) {
            Some("input") => input.get("input").and_then(Value::as_str),
            _ => None,
        },
        "file_edit" => input.get("patch").and_then(Value::as_str),
        _ => None,
    };
    preferred
        .map(str::to_string)
        .or_else(|| pretty_nonempty(input))
        .map(|text| truncate_tool_text(&text))
}

pub(crate) fn render_tool_output(output: &Value) -> Option<String> {
    output
        .get("output")
        .and_then(Value::as_str)
        .filter(|text| !text.is_empty())
        .map(str::to_string)
        .or_else(|| pretty_nonempty(output))
        .map(|text| truncate_tool_text(&text))
}

pub(crate) fn pretty_nonempty(value: &Value) -> Option<String> {
    if value.is_null() {
        return None;
    }
    Some(serde_json::to_string_pretty(value).unwrap_or_else(|_| value.to_string()))
}

pub(crate) fn truncate_tool_text(text: &str) -> String {
    const LIMIT: usize = 8_000;
    if text.chars().count() <= LIMIT {
        return text.to_string();
    }
    let mut truncated = text.chars().take(LIMIT).collect::<String>();
    truncated.push_str("\n[TRUNCATED]");
    truncated
}

pub(crate) fn text_content(text: String) -> Vec<ToolCallContent> {
    vec![ToolCallContent::Content(Box::new(ToolContent::new(
        ContentBlock::Text(TextContent::new(text)),
    )))]
}
