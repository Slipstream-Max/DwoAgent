use super::*;

pub(crate) fn replay_snapshot(cx: &AcpConnection, session_id: &str, value: &Value) {
    cx.reset_session_replay_counters(session_id);
    let Some(snapshot) = value.get("snapshot") else {
        if cx.protocol == AcpProtocol::V2 {
            send_update(
                cx,
                session_id,
                SessionUpdate::ReplayComplete(ReplayComplete::new()),
            );
        }
        return;
    };
    if let Some((used, size, last_request)) = snapshot_usage(snapshot) {
        send_usage_update(cx, session_id, used, size, last_request);
    }
    if let Some(record) = snapshot.get("record") {
        if let Some(title) = record
            .get("info")
            .and_then(|info| info.get("title"))
            .and_then(Value::as_str)
        {
            let updated_at_ms = record
                .get("info")
                .and_then(|info| info.get("updated_at_ms"))
                .and_then(Value::as_u64);
            send_session_info_update(cx, session_id, title, updated_at_ms);
        }
        if let Some(transcript) = snapshot.get("transcript").and_then(Value::as_array) {
            replay_transcript_events(cx, session_id, transcript);
        }
        replay_terminal_outputs(cx, session_id, snapshot);
    }
    if cx.protocol == AcpProtocol::V2 {
        send_update(
            cx,
            session_id,
            SessionUpdate::ReplayComplete(ReplayComplete::new()),
        );
    }
    replay_snapshot_state(cx, session_id, snapshot);
}

pub(crate) fn replay_transcript_events(cx: &AcpConnection, session_id: &str, transcript: &[Value]) {
    for event in transcript {
        let Some(payload) = event.get("payload") else {
            continue;
        };
        let kind = payload.get("kind").and_then(Value::as_str);
        if kind == Some("plan_updated") {
            continue;
        }
        match kind {
            Some("turn_started") => send_state(
                cx,
                session_id,
                StateUpdate::Running(RunningStateUpdate::new().meta(user_message_meta(
                    None,
                    None,
                    payload["turn_id"].as_str(),
                    None,
                ))),
            ),
            Some("user_prompt_submitted") => {
                if let Some(message_id) = payload.get("message_id").and_then(Value::as_str) {
                    send_user_message(
                        cx,
                        session_id,
                        message_id,
                        &payload["content"],
                        payload.get("source"),
                        payload.get("relay"),
                        payload.get("turn_id").and_then(Value::as_str),
                        payload.get("before_step").and_then(Value::as_u64),
                    );
                }
            }
            Some("assistant_delta") => {
                if let (Some(message_id), Some(delta)) = (
                    payload.get("message_id").and_then(Value::as_str),
                    payload.get("delta").and_then(Value::as_str),
                ) {
                    send_agent_chunk(cx, session_id, message_id, payload, delta);
                }
            }
            Some("assistant_reasoning_delta") => {
                if let (Some(message_id), Some(delta)) = (
                    payload.get("message_id").and_then(Value::as_str),
                    payload.get("delta").and_then(Value::as_str),
                ) {
                    send_thought_chunk(cx, session_id, message_id, payload, delta);
                }
            }
            Some("assistant_completed") => {
                let step = cx.step(session_id, payload);
                send_assistant_completed(cx, session_id, payload, step);
                replay_assistant_tool_calls(cx, session_id, payload, step);
            }
            Some("assistant_interrupted") => {
                let step = cx.step(session_id, payload);
                send_assistant_interrupted(cx, session_id, payload, step)
            }
            Some("notification") => send_notification(cx, session_id, payload),
            Some("tool_started") => {
                let step = cx.tool_step(session_id, payload);
                send_tool_started(cx, session_id, payload, step);
            }
            Some("tool_updated") => {
                let step = cx.tool_step(session_id, payload);
                send_tool_updated(cx, session_id, payload, step);
            }
            Some("tool_completed") => {
                let step = cx.tool_step(session_id, payload);
                send_tool_completed(cx, session_id, payload, step);
            }
            Some("terminal_opened") => send_terminal_opened(cx, session_id, payload),
            Some("terminal_exited") => send_terminal_exited(cx, session_id, payload),
            Some("file_read") => send_file_read(cx, session_id, payload),
            Some("file_changed") => send_file_changed(cx, session_id, payload),
            _ => {}
        }
    }
}

pub(crate) async fn replay_since_cursor(
    runtime: &AcpRuntime,
    cx: &AcpConnection,
    session_id: &str,
    snapshot: &Value,
    since_seq: u64,
    anchor_turn_id: Option<&str>,
) {
    let through_seq = snapshot.get("seq").and_then(Value::as_u64).unwrap_or(0);
    let missed = runtime
        .events_since(session_id, since_seq, through_seq, anchor_turn_id, 128)
        .await;

    if let Some(missed) = missed {
        if let Some((used, size, last_request)) = snapshot_usage(snapshot) {
            send_usage_update(cx, session_id, used, size, last_request);
        }
        if let Some(record) = snapshot.get("record")
            && let Some(title) = record
                .get("info")
                .and_then(|info| info.get("title"))
                .and_then(Value::as_str)
        {
            let updated_at_ms = record
                .get("info")
                .and_then(|info| info.get("updated_at_ms"))
                .and_then(Value::as_u64);
            send_session_info_update(cx, session_id, title, updated_at_ms);
        }
        if !missed.is_empty() {
            replay_transcript_events(cx, session_id, &missed);
        }
        replay_live_terminal_views(cx, session_id, snapshot);
        replay_snapshot_state(cx, session_id, snapshot);
        return;
    }

    // Fallback when rewound or >128 durable events behind: tell the client to
    // reset its seeded reducer and replay ONLY the latest 1 turn (not 3 turns),
    // since completed history is already delivered via Spine.
    send_update(
        cx,
        session_id,
        SessionUpdate::SessionInfoUpdate(SessionInfoUpdate::new().meta(
            serde_json::Map::from_iter([("dwo".to_string(), json!({ "resetSession": true }))]),
        )),
    );
    let mut single_turn = snapshot.clone();
    if let Some(transcript) = single_turn
        .get_mut("transcript")
        .and_then(Value::as_array_mut)
    {
        retain_last_turn_events(transcript);
    }
    replay_snapshot(cx, session_id, &json!({ "snapshot": single_turn }));
}

pub(crate) fn retain_last_turn_events(transcript: &mut Vec<Value>) {
    let last_turn = transcript
        .iter()
        .rev()
        .find_map(|event| event.pointer("/payload/turn_id").and_then(Value::as_str))
        .map(str::to_string);
    let Some(last_turn) = last_turn else {
        return;
    };
    if let Some(start) = transcript.iter().position(|event| {
        event
            .pointer("/payload/turn_id")
            .and_then(Value::as_str)
            .is_some_and(|id| id == last_turn)
    }) {
        transcript.drain(..start);
    }
}

pub(crate) fn replay_live_terminal_views(cx: &AcpConnection, session_id: &str, snapshot: &Value) {
    if cx.protocol != AcpProtocol::V2 {
        return;
    }
    let live: HashSet<&str> = snapshot
        .get("live_terminal_ids")
        .and_then(Value::as_array)
        .map(|ids| ids.iter().filter_map(Value::as_str).collect())
        .unwrap_or_default();
    if live.is_empty() {
        return;
    }
    let Some(views) = snapshot.get("terminal_views").and_then(Value::as_array) else {
        return;
    };
    for view in views {
        let (Some(id), Some(data)) = (view["terminal_id"].as_str(), view["output"].as_str()) else {
            continue;
        };
        if !live.contains(id) {
            continue;
        }
        let Ok(bytes) = base64::engine::general_purpose::STANDARD.decode(data) else {
            continue;
        };
        let dropped = view["dropped_bytes"].as_u64().unwrap_or(0);
        let output = TerminalOutput::new(base64::engine::general_purpose::STANDARD.encode(bytes))
            .meta(serde_json::Map::from_iter([(
                "dwo".into(),
                json!({
                    "droppedBytes": dropped,
                    "truncated": dropped != 0,
                    "snapshotSeq": snapshot["seq"],
                }),
            )]));
        let mut terminal = TerminalUpdate::new(id).output(output).exit_status(None);
        if let Some(command) = view["command"].as_str() {
            terminal = terminal.command(command.to_string());
        }
        if let Some(cwd) = view["cwd"].as_str() {
            terminal = terminal.cwd(PathBuf::from(cwd));
        }
        if let Some(summary) = view["summary"]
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
    }
}

/// Replay the assistant's tool calls as normal `tool_started` updates.
///
/// `assistant_completed` is the only history event that still carries each
/// call's `raw_input`; `tool_completed` alone has no terminal_id / kill /
/// command, so without this the client cannot tell poll / input / kill apart.
pub(crate) fn replay_assistant_tool_calls(
    cx: &AcpConnection,
    session_id: &str,
    payload: &Value,
    step: u64,
) {
    let Some(calls) = payload.get("tool_calls").and_then(Value::as_array) else {
        return;
    };
    for call in calls {
        if call
            .get("tool_call_id")
            .and_then(Value::as_str)
            .is_some_and(|id| !id.is_empty())
        {
            send_tool_started(
                cx,
                session_id,
                &json!({ "call": call, "step_id": step }),
                step,
            );
        }
    }
}

pub(crate) const REPLAY_TERMINAL_TAIL_BYTES: usize = 8 * 1024;

/// Keep only the newest bytes when rebuilding a finished terminal from history.
/// Live terminal views stay complete so an attached client can still inspect
/// them; completed history only needs enough tail for the compact tool card.
pub(crate) fn append_replay_terminal_tail(target: &mut Vec<u8>, bytes: &[u8]) {
    target.extend_from_slice(bytes);
    if target.len() > REPLAY_TERMINAL_TAIL_BYTES {
        target.drain(..target.len() - REPLAY_TERMINAL_TAIL_BYTES);
    }
}

/// Prefer actor-retained raw bytes at snapshot.seq. Transcript reconstruction is
/// only a fallback for old hosts, reloaded actors, or evicted terminal views.
/// Poll results are never mixed with a retained byte suffix or live chunks.
pub(crate) fn replay_terminal_outputs(cx: &AcpConnection, session_id: &str, snapshot: &Value) {
    if cx.protocol != AcpProtocol::V2 {
        return;
    }
    let mut retained = HashSet::new();
    let live: HashSet<&str> = snapshot
        .get("live_terminal_ids")
        .and_then(Value::as_array)
        .map(|ids| ids.iter().filter_map(Value::as_str).collect())
        .unwrap_or_default();
    if let Some(views) = snapshot.get("terminal_views").and_then(Value::as_array) {
        for view in views {
            let (Some(id), Some(data)) = (view["terminal_id"].as_str(), view["output"].as_str())
            else {
                continue;
            };
            let Ok(mut bytes) = base64::engine::general_purpose::STANDARD.decode(data) else {
                continue;
            };
            retained.insert(id);
            let completed = view["status"]
                .as_str()
                .is_some_and(|status| status != "running");
            let mut dropped = view["dropped_bytes"].as_u64().unwrap_or(0);
            if completed && bytes.len() > REPLAY_TERMINAL_TAIL_BYTES {
                dropped += (bytes.len() - REPLAY_TERMINAL_TAIL_BYTES) as u64;
                bytes.drain(..bytes.len() - REPLAY_TERMINAL_TAIL_BYTES);
            }
            let output = TerminalOutput::new(
                base64::engine::general_purpose::STANDARD.encode(bytes),
            )
            .meta(serde_json::Map::from_iter([(
                "dwo".into(),
                json!({
                    "droppedBytes": dropped,
                    "truncated": dropped != 0,
                    "snapshotSeq": snapshot["seq"],
                }),
            )]));
            let mut terminal = TerminalUpdate::new(id).output(output);
            if let Some(command) = view["command"].as_str() {
                terminal = terminal.command(command.to_string());
            }
            if let Some(cwd) = view["cwd"].as_str() {
                terminal = terminal.cwd(PathBuf::from(cwd));
            }
            if let Some(summary) = view["summary"]
                .as_str()
                .map(str::trim)
                .filter(|summary| !summary.is_empty())
            {
                terminal = terminal.meta(serde_json::Map::from_iter([(
                    "dwo".into(),
                    json!({"summary": summary}),
                )]));
            }
            if view["status"]
                .as_str()
                .is_some_and(|status| status != "running")
            {
                let mut exit = TerminalExitStatus::new();
                if let Some(code) = view["exit_code"].as_i64() {
                    exit = exit.exit_code(code);
                }
                terminal = terminal.exit_status(exit);
            } else {
                // Explicitly clear any stale exit patch on repeated replay.
                terminal = terminal.exit_status(None);
            }
            send_update(cx, session_id, SessionUpdate::TerminalUpdate(terminal));
        }
    }
    let Some(transcript) = snapshot.get("transcript").and_then(Value::as_array) else {
        return;
    };
    let mut outputs: HashMap<&str, (Vec<u8>, Vec<u8>, bool)> = HashMap::new();
    let mut commands: HashMap<&str, &str> = HashMap::new();
    let mut summaries: HashMap<&str, &str> = HashMap::new();
    let mut exited = HashSet::new();
    for event in transcript {
        let payload = &event["payload"];
        let terminal_id = payload["terminal_id"].as_str().or_else(|| {
            payload
                .pointer("/result/output/task_id")
                .or_else(|| payload.pointer("/result/output/terminal_id"))
                .and_then(Value::as_str)
        });
        if terminal_id.is_some_and(|id| retained.contains(id)) {
            continue;
        }
        match payload["kind"].as_str() {
            Some("terminal_opened") => {
                if let Some(id) = payload["terminal_id"].as_str() {
                    outputs.entry(id).or_default();
                    if let Some(command) = payload["command"].as_str() {
                        commands.insert(id, command);
                    }
                    if let Some(summary) = payload["summary"]
                        .as_str()
                        .map(str::trim)
                        .filter(|summary| !summary.is_empty())
                    {
                        summaries.insert(id, summary);
                    }
                }
            }
            Some("terminal_output") => {
                if let (Some(id), Some(chunk)) = (
                    payload["terminal_id"].as_str(),
                    decode_bytes(&payload["data"]),
                ) {
                    let (bytes, _, streamed) = outputs.entry(id).or_default();
                    *streamed = true;
                    append_replay_terminal_tail(bytes, &chunk);
                }
            }
            Some("tool_completed") => {
                let result = &payload["result"];
                if matches!(
                    result["tool_name"].as_str(),
                    Some("run_task" | "manage_task")
                ) && let Some(id) = result["output"]["task_id"]
                    .as_str()
                    .or_else(|| result["output"]["terminal_id"].as_str())
                    && let Some(text) = result["output"]["output"].as_str()
                {
                    append_replay_terminal_tail(
                        &mut outputs.entry(id).or_default().1,
                        text.as_bytes(),
                    );
                }
            }
            Some("terminal_exited") => {
                if let Some(id) = payload["terminal_id"].as_str() {
                    exited.insert(id);
                }
            }
            _ => {}
        }
    }
    for (id, (bytes, text, streamed)) in outputs {
        if retained.contains(id) {
            continue;
        }
        let output = TerminalOutput::new(
            base64::engine::general_purpose::STANDARD.encode(if streamed { bytes } else { text }),
        );
        let mut terminal = TerminalUpdate::new(id).output(output);
        if let Some(command) = commands.get(id) {
            terminal = terminal.command((*command).to_string());
        }
        if let Some(summary) = summaries.get(id) {
            terminal = terminal.meta(serde_json::Map::from_iter([(
                "dwo".into(),
                json!({"summary": *summary}),
            )]));
        }
        send_update(cx, session_id, SessionUpdate::TerminalUpdate(terminal));
        // Nobody can reach this terminal and the transcript never saw it exit
        // (daemon restart, killed owner): close it so replay cannot keep it
        // running forever. Live terminals and replayed exits are left alone.
        if !exited.contains(id) && !live.contains(id) {
            send_update(
                cx,
                session_id,
                SessionUpdate::TerminalUpdate(
                    TerminalUpdate::new(id).exit_status(TerminalExitStatus::new()),
                ),
            );
        }
    }
}

pub(crate) fn session_list_info(session: SessionListItem) -> SessionInfo {
    let mut info = SessionInfo::new(SessionId::new(session.session_id.as_str()), session.cwd)
        .title(session.title)
        .updated_at(timestamp_rfc3339(session.updated_at));
    // Keep child and forked sessions discoverable in `session/list`, with
    // optional lineage in the standard metadata slot.
    if session.parent_session_id.is_some() || session.forked_from.is_some() {
        info = info.meta(serde_json::Map::from_iter([(
            "dwo".to_string(),
            json!({
                "parentSessionId": session.parent_session_id,
                "forkedFrom": session.forked_from,
            }),
        )]));
    }
    info
}

pub(crate) fn replay_snapshot_state(cx: &AcpConnection, session_id: &str, snapshot: &Value) {
    if let Some(step) = snapshot.get("active_step") {
        send_step_snapshot(cx, session_id, step);
    }
    let current_plan = snapshot
        .pointer("/record/current_plan")
        .filter(|plan| !plan.is_null());
    if cx.protocol == AcpProtocol::V2 {
        // Plans are keyed by planId; send native `plan_removed` for historical
        // plan IDs that are no longer active.
        let current_id = current_plan.and_then(|plan| plan["id"].as_str());
        let mut cleared = HashSet::new();
        if let Some(transcript) = snapshot.get("transcript").and_then(Value::as_array) {
            for event in transcript {
                let payload = &event["payload"];
                if payload["kind"].as_str() == Some("plan_updated")
                    && let Some(id) = payload["plan"]["id"].as_str()
                    && Some(id) != current_id
                    && cleared.insert(id)
                {
                    send_plan_update(cx, session_id, &json!({"id":id, "entries":[]}), true);
                }
            }
        }
    }
    if let Some(plan) = current_plan {
        send_plan_update(cx, session_id, plan, false);
    } else if cx.protocol == AcpProtocol::V1 {
        send_plan_update(
            cx,
            session_id,
            &json!({"id":"plan-cleared", "entries":[]}),
            true,
        );
    }
    match snapshot.get("phase").and_then(Value::as_str) {
        Some("running" | "compacting" | "cancelling") => send_state(
            cx,
            session_id,
            StateUpdate::Running(RunningStateUpdate::new()),
        ),
        Some("waiting_permission") => send_state(
            cx,
            session_id,
            StateUpdate::RequiresAction(RequiresActionStateUpdate::new()),
        ),
        _ => {
            // 重放的这帧 idle 也要带上「最后一轮是怎么结束的」—— 跟现场推的
            // 那帧一个样（`record.info.last_turn_status`，落盘在会话记录里：
            // cancelled / completed / failed）。客户端（桌面端）靠它把「跑完」
            // 和「被我停掉」分开：停掉的会话重连 / 重启桌面端之后，那颗
            // 「继续」还该在。
            let idle = match last_turn_stop_reason(snapshot) {
                Some(reason) => IdleStateUpdate::new().stop_reason(reason),
                None => IdleStateUpdate::new(),
            };
            send_state(cx, session_id, StateUpdate::Idle(idle))
        }
    }
}

/// 会话记录里最后一轮是怎么结束的 —— 重放的那帧 idle 要带上它。
///
/// 读 `record.info.last_turn_status`（跟 `last_turn_finished_at_ms` 一个口径，
/// 落盘在会话记录里）。客户端（桌面端）靠它把「跑完」和「被我停掉」分开：
/// 停掉的会话重连 / 重启桌面端之后，那颗「继续」还该在。
pub(crate) fn last_turn_stop_reason(snapshot: &Value) -> Option<StopReason> {
    match snapshot
        .pointer("/record/info/last_turn_status")
        .and_then(Value::as_str)
    {
        Some("cancelled") => Some(StopReason::Cancelled),
        Some("completed") => Some(StopReason::EndTurn),
        Some("failed") => Some(error_stop_reason(None)),
        _ => None,
    }
}

pub(crate) fn send_step_snapshot(cx: &AcpConnection, session_id: &str, step: &Value) {
    if cx.protocol != AcpProtocol::V2 {
        return;
    }
    // The daemon coalesces live deltas and retains a camelCase step snapshot.
    // v2 message snapshots replace earlier chunks with the same message ID.
    //
    // Thinking goes first, exactly like the live stream and like every
    // completed step: the client lays a step out as thought, answer, tools and
    // must never receive the answer's slot before the thought's.
    let turn_id = step["turnId"].as_str();
    let ordinal = step["stepId"].as_u64().unwrap_or_default();
    if let (Some(id), Some(text)) = (
        step["thoughtMessageId"].as_str(),
        step["reasoning"].as_str(),
    ) {
        send_update(
            cx,
            session_id,
            SessionUpdate::AgentThought(
                AgentThought::new(id)
                    .content(vec![ContentBlock::Text(TextContent::new(text))])
                    .meta(step_meta(ordinal, turn_id)),
            ),
        );
    }
    if let (Some(id), Some(text)) = (step["messageId"].as_str(), step["response"].as_str()) {
        send_update(
            cx,
            session_id,
            SessionUpdate::AgentMessage(
                AgentMessage::new(id)
                    .content(vec![ContentBlock::Text(TextContent::new(text))])
                    .meta(step_meta(ordinal, turn_id)),
            ),
        );
    }
}

pub(crate) fn assistant_completed_text(payload: &Value) -> (Option<&str>, Option<&str>) {
    let non_empty_text = |field| {
        payload
            .get(field)
            .and_then(Value::as_str)
            .filter(|text| !text.is_empty())
    };
    (non_empty_text("reasoning"), non_empty_text("content"))
}

pub(crate) fn snapshot_usage(snapshot: &Value) -> Option<(u64, u64, Option<&Value>)> {
    let usage = snapshot.get("usage")?;
    Some((
        usage.get("used")?.as_u64()?,
        usage.get("size")?.as_u64()?,
        usage.get("last_request").filter(|v| v.is_object()),
    ))
}

pub(crate) fn timestamp_rfc3339(timestamp_ms: u64) -> String {
    i64::try_from(timestamp_ms)
        .ok()
        .and_then(DateTime::<Utc>::from_timestamp_millis)
        .unwrap_or(DateTime::<Utc>::UNIX_EPOCH)
        .to_rfc3339_opts(SecondsFormat::Millis, true)
}

pub(crate) fn acp_content_blocks(value: &Value) -> Vec<ContentBlock> {
    serde_json::from_value(value.clone()).unwrap_or_else(|_| {
        let text = content_text(value);
        (!text.is_empty())
            .then(|| ContentBlock::Text(TextContent::new(text)))
            .into_iter()
            .collect()
    })
}

pub(crate) fn prompt_content(prompt: &[ContentBlock]) -> Result<MessageContent> {
    let mut output = Vec::with_capacity(prompt.len());
    for block in prompt {
        let projected = match block {
            ContentBlock::Text(content) => DwoContentBlock::text(content.text.clone()),
            ContentBlock::ResourceLink(resource) => {
                DwoContentBlock::text(resource_link_text(resource))
            }
            ContentBlock::Resource(resource) => match &resource.resource {
                EmbeddedResourceResource::TextResourceContents(resource) => {
                    DwoContentBlock::text(embedded_resource_text(
                        &resource.uri,
                        resource.mime_type.as_ref().map(AsRef::as_ref),
                        &resource.text,
                    ))
                }
                EmbeddedResourceResource::BlobResourceContents(_) => {
                    anyhow::bail!("binary embedded resources are not supported")
                }
                _ => anyhow::bail!("unsupported embedded resource type"),
            },
            ContentBlock::Image(image) => DwoContentBlock::Image {
                mime_type: image.mime_type.to_string(),
                data: image.data.clone(),
                uri: image.uri.clone(),
                annotations: None,
                meta: None,
            },
            ContentBlock::Audio(_) => anyhow::bail!("audio input is not supported"),
            _ => anyhow::bail!("unsupported ACP content block"),
        };
        if !matches!(&projected, DwoContentBlock::Text { text, .. } if text.is_empty()) {
            output.push(projected);
        }
    }
    Ok(MessageContent::blocks(output))
}

pub(crate) fn resource_link_text(resource: &ResourceLink) -> String {
    let mut text = format!(
        "Referenced resource:\nName: {}\nURI: {}",
        resource.name, resource.uri
    );
    if let Some(title) = &resource.title {
        text.push_str(&format!("\nTitle: {title}"));
    }
    if let Some(mime_type) = &resource.mime_type {
        text.push_str(&format!("\nMIME type: {mime_type}"));
    }
    if let Some(size) = resource.size {
        text.push_str(&format!("\nSize: {size} bytes"));
    }
    if let Some(description) = &resource.description {
        text.push_str(&format!("\nDescription: {description}"));
    }
    text
}

pub(crate) fn embedded_resource_text(uri: &str, mime_type: Option<&str>, content: &str) -> String {
    let mime_type = mime_type.unwrap_or("text/plain");
    format!("Embedded resource:\nURI: {uri}\nMIME type: {mime_type}\nContent:\n{content}")
}

pub(crate) fn content_text(value: &Value) -> String {
    match value {
        Value::String(text) => text.clone(),
        Value::Array(values) => values
            .iter()
            .map(content_text)
            .filter(|text| !text.is_empty())
            .collect::<Vec<_>>()
            .join("\n"),
        Value::Object(values) => values
            .get("text")
            .or_else(|| values.get("content"))
            .map(content_text)
            .unwrap_or_default(),
        _ => String::new(),
    }
}

pub(crate) fn internal_error(error: impl std::fmt::Display) -> AcpError {
    AcpError::internal_error().data(error.to_string())
}

pub(crate) fn invalid_params(error: impl std::fmt::Display) -> AcpError {
    AcpError::invalid_params().data(error.to_string())
}
