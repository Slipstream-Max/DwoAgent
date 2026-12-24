fn write_test_deepseek_catalog(
    root: &std::path::Path,
    base_url: Option<&str>,
    api_key: Option<&str>,
) {
    let models_dir = root.join("config/models");
    let providers_dir = root.join("config/providers");
    std::fs::create_dir_all(&models_dir).unwrap();
    std::fs::create_dir_all(&providers_dir).unwrap();
    std::fs::write(
        models_dir.join("model-extra.yaml"),
        "families:\n  deepseek:\n    displayName: DeepSeek\n    models:\n      deepseek-v4-pro:\n        modelName: DeepSeek V4 Pro\n        contextWindowTokens: 1000000\n        maxOutputTokens: 384000\n        reasoning:\n          efforts: [low, high]\n          default: high\n",
    )
    .unwrap();
    let url = base_url.unwrap_or("https://api.deepseek.com");
    let key_line = api_key
        .map(|k| format!("    apiKey: {k}\n"))
        .unwrap_or_default();
    std::fs::write(
        providers_dir.join("provider-extra.yaml"),
        format!(
            "providers:\n  deepseek:\n    displayName: DeepSeek\n    baseUrl: {url}\n{key_line}    enabled: true\n    models:\n      DeepSeek V4 Pro:\n        modelId: deepseek-v4-pro\n        profile: deepseek/deepseek-v4-pro\n"
        ),
    )
    .unwrap();
}

#[cfg(windows)]
#[tokio::test]
async fn a2a_embedded_acp_keeps_the_trusted_peer_identity() {
    let root = tempfile::tempdir().unwrap();
    std::fs::create_dir_all(root.path().join(".agents")).unwrap();
    std::fs::write(root.path().join(".agents/SYSTEM.md"), "Test agent").unwrap();
    write_test_deepseek_catalog(root.path(), None, None);
    let profile = root.path().join("profile.yaml");
    std::fs::write(
        &profile,
        "policyMode: full_access\nmodel:\n  default:\n    model: deepseek/deepseek-v4-pro\n",
    )
    .unwrap();
    let host = dwo_host::Host::build(&profile, dwo_channel_api::noop_factory())
        .await
        .unwrap();
    let parent = host.create_session(Default::default()).await.unwrap();
    let child = host
        .create_session(dwo_host::HostSessionOptions {
            parent_session_id: Some(parent.clone()),
            ..Default::default()
        })
        .await
        .unwrap();
    let other = host.create_session(Default::default()).await.unwrap();
    let mut process = std::process::Command::new("ping.exe")
        .args(["-n", "30", "127.0.0.1"])
        .stdout(std::process::Stdio::null())
        .spawn()
        .unwrap();
    let job = Arc::new(dwo_pty::ProcessJob::assign(process.id()).unwrap());
    dwo_pty::identity::register_session_job(child.as_str(), None, job);
    let client = connect_host(host.clone(), Some(process.id()));
    let prompt = client
        .request(
            "session.prompt",
            json!({"sessionId":other,
        "endpointId":"test", "message":"cannot contact another main agent"}),
        )
        .await;
    let cancel = client
        .request("session.cancel", json!({"sessionId":parent}))
        .await;
    let _ = process.kill();
    let _ = process.wait();
    assert!(
        prompt.is_err(),
        "ACP must apply the child's communication permissions"
    );
    assert!(
        cancel.is_err(),
        "ACP must apply the child's control permissions"
    );
    host.shutdown().await;
}

use super::*;
use agent_client_protocol::v2::schema::{
    BlobResourceContents, EmbeddedResource, ImageContent, TextResourceContents,
};
use dwo_host::Host;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};

fn connect_host(host: Arc<Host>, peer: Option<u32>) -> DwoClient {
    let (client_io, server_io) = tokio::io::duplex(256 * 1024);
    tokio::spawn(dwo_server::serve_with_peer(server_io, host, peer));
    DwoClient::from_io(client_io)
}

fn dummy_client() -> DwoClient {
    let (client_io, _closed_server) = tokio::io::duplex(64);
    DwoClient::from_io(client_io)
}

#[tokio::test]
async fn slow_resume_does_not_block_other_sessions_and_close_stays_ordered() {
    let runtime = AcpRuntime::new(dummy_client());
    let (entered, started) = oneshot::channel();
    let (release, waiting) = oneshot::channel();
    let slow_runtime = runtime.clone();
    let slow = tokio::spawn(async move {
        prepare_observer_with(&slow_runtime, "slow", true, |_| async move {
            entered.send(()).unwrap();
            waiting.await.unwrap();
            Ok((json!({"snapshot":{}}), tokio::sync::mpsc::channel(1).1))
        })
        .await
        .unwrap()
    });
    started.await.unwrap();
    let fast = tokio::time::timeout(
        Duration::from_secs(1),
        prepare_observer_with(&runtime, "fast", true, |_| async {
            Ok((json!({"snapshot":{}}), tokio::sync::mpsc::channel(1).1))
        }),
    )
    .await
    .expect("another session must not wait for slow resume")
    .unwrap();
    let reused = prepare_observer_with(&runtime, "fast", false, |_| async {
        anyhow::bail!("existing observer should be reused")
    })
    .await
    .unwrap();
    assert!(Arc::ptr_eq(&fast.observer, &reused.observer));
    tokio::time::timeout(Duration::from_secs(1), detach_session(&runtime, "fast"))
        .await
        .unwrap();
    assert!(fast.observer.shutdown.is_cancelled());
    let close_runtime = runtime.clone();
    let close = tokio::spawn(async move { detach_session(&close_runtime, "slow").await });
    tokio::task::yield_now().await;
    assert!(
        !close.is_finished(),
        "same-session close waits for pending subscription"
    );
    release.send(()).unwrap();
    let slow = slow.await.unwrap();
    close.await.unwrap();
    assert!(slow.observer.shutdown.is_cancelled());
    assert!(runtime.observers.lock().await.is_empty());
}

/// Exercise real SDK serialization over JSON-RPC, then deserialize with the
/// same standard schema a GUI uses. No daemon or model is contacted.
async fn capture_v2_updates(emit: impl Fn(&AcpConnection) + Send + Sync + 'static) -> Vec<Value> {
    let (mut input, agent_input) = tokio::io::duplex(65536);
    let (agent_output, output) = tokio::io::duplex(65536);
    let eof = CancellationToken::new();
    let transport = ByteStreams::new(
        agent_output.compat_write(),
        EofReader::new(agent_input, eof.clone()).compat(),
    );
    let agent = Agent.v2().on_receive_request(
        async move |request: InitializeRequest,
                    responder: Responder<InitializeResponse>,
                    cx: ConnectionTo<Client>| {
            responder.respond(InitializeResponse::new(
                request.protocol_version,
                Implementation::new("test", "1"),
            ))?;
            let cx = AcpConnection::new(AcpProtocol::V2, cx);
            emit(&cx);
            send_update(
                &cx,
                "test",
                SessionUpdate::AgentMessage(AgentMessage::new("test-done")),
            );
            Ok(())
        },
        on_receive_request!(),
    );
    let task = tokio::spawn(connect_until_eof(agent, transport, eof));
    input.write_all(b"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":2,\"info\":{\"name\":\"test\",\"version\":\"1\"},\"capabilities\":{}}}\n").await.unwrap();
    let mut output = BufReader::new(output);
    let updates = tokio::time::timeout(Duration::from_secs(5), async {
        let mut updates = Vec::new();
        loop {
            let mut line = String::new();
            assert_ne!(output.read_line(&mut line).await.unwrap(), 0);
            let value: Value = serde_json::from_str(&line).unwrap();
            assert!(value.get("error").is_none(), "{value}");
            if value["method"] != "session/update" {
                continue;
            }
            let notification: UpdateSessionNotification =
                serde_json::from_value(value["params"].clone()).unwrap();
            assert_eq!(serde_json::to_value(notification).unwrap(), value["params"]);
            let update = value["params"]["update"].clone();
            if update["messageId"] == "test-done" {
                break updates;
            }
            updates.push(update);
        }
    })
    .await
    .unwrap();
    drop(input);
    tokio::time::timeout(Duration::from_secs(5), task)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    updates
}

fn project_tool(updates: &[Value], id: &str) -> Value {
    let mut stored = ToolCallUpdate::new(id);
    for value in updates {
        match serde_json::from_value::<SessionUpdate>(value.clone()).unwrap() {
            SessionUpdate::ToolCallUpdate(update) if update.tool_call_id.to_string() == id => {
                stored.apply_update(update)
            }
            SessionUpdate::ToolCallContentChunk(chunk) if chunk.tool_call_id.to_string() == id => {
                let mut content = std::mem::take(&mut stored.content)
                    .take()
                    .unwrap_or_default();
                content.push(chunk.content);
                stored = stored.content(content);
            }
            _ => {}
        }
    }
    serde_json::to_value(stored).unwrap()
}

fn project_terminal(updates: &[Value], id: &str) -> Vec<u8> {
    let mut output = Vec::new();
    for value in updates.iter().filter(|value| value["terminalId"] == id) {
        match value["sessionUpdate"].as_str() {
            Some("terminal_update") => {
                if let Some(data) = value["output"]["data"].as_str() {
                    output = base64::engine::general_purpose::STANDARD
                        .decode(data)
                        .unwrap();
                }
            }
            Some("terminal_output_chunk") => output.extend(
                base64::engine::general_purpose::STANDARD
                    .decode(value["data"].as_str().unwrap())
                    .unwrap(),
            ),
            _ => {}
        }
    }
    output
}

fn edit_events() -> Vec<Value> {
    let cwd = std::env::current_dir().unwrap();
    vec![
        json!({"kind":"tool_started", "call":{"tool_call_id":"edit", "tool_name":"file_edit", "raw_input":{"patch":"patch input"}}}),
        json!({"kind":"file_changed", "tool_call_id":"edit", "patch":"diff --git a/a b/a\n", "changes":[
            {"kind":"add", "path":cwd.join("a")},
            {"kind":"update", "path":cwd.join("b")},
            {"kind":"delete", "path":cwd.join("c")},
            {"kind":"move", "path":cwd.join("d"), "movedTo":cwd.join("e")}
        ]}),
        json!({"kind":"tool_updated", "call":{"tool_call_id":"edit", "tool_name":"file_edit", "status":"completed", "raw_input":{"patch":"refreshed input"}}}),
        json!({"kind":"file_changed", "tool_call_id":"edit", "changes":[{"kind":"update", "path":cwd.join("f")}]}),
        json!({"kind":"tool_completed", "result":{"tool_call_id":"edit", "tool_name":"file_edit", "output":{"status":"partial", "summary":"one operation failed"}}}),
    ]
}

#[tokio::test]
async fn v2_live_and_replayed_multi_file_diffs_survive_completion_and_refresh() {
    let live = capture_v2_updates(|cx| {
        for payload in edit_events() {
            match payload["kind"].as_str().unwrap() {
                "tool_started" => send_tool_started(cx, "test", &payload, 0),
                "tool_updated" => send_tool_updated(cx, "test", &payload, 0),
                "file_changed" => send_file_changed(cx, "test", &payload),
                "tool_completed" => send_tool_completed(cx, "test", &payload, 0),
                _ => unreachable!(),
            }
        }
    })
    .await;
    let replay = capture_v2_updates(|cx| replay_snapshot(cx, "test", &json!({"snapshot":{
        "record":{}, "phase":"idle", "transcript":edit_events().into_iter().map(|payload| json!({"payload":payload})).collect::<Vec<_>>()
    }}))).await;
    let tool = project_tool(&live, "edit");
    assert_eq!(tool, project_tool(&replay, "edit"));
    assert_eq!(tool["kind"], "edit");
    assert_eq!(tool["rawOutput"]["status"], "partial");
    let diffs: Vec<_> = tool["content"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|item| item["type"] == "diff")
        .collect();
    assert_eq!(diffs.len(), 2);
    assert_eq!(diffs[0]["changes"].as_array().unwrap().len(), 4);
    assert_eq!(diffs[0]["changes"][3]["operation"], "move");
    assert!(
        diffs[0]["changes"][3]["oldPath"]
            .as_str()
            .unwrap()
            .ends_with('d')
    );
    assert!(
        diffs[0]["changes"][3]["path"]
            .as_str()
            .unwrap()
            .ends_with('e')
    );
    assert_eq!(diffs[0]["patch"]["format"], "git_patch");
    assert_eq!(diffs[0]["patch"]["text"], "diff --git a/a b/a\n");
    let completion = live
        .iter()
        .rev()
        .find(|u| u["sessionUpdate"] == "tool_call_update")
        .unwrap();
    assert!(completion.get("content").is_none());
    assert!(
        tool["content"].as_array().unwrap().last().unwrap()["content"]["text"]
            .as_str()
            .unwrap()
            .contains("one operation failed")
    );
}

#[tokio::test]
async fn v2_terminal_completion_never_replaces_or_duplicates_streamed_bytes() {
    let updates = capture_v2_updates(|cx| {
        send_tool_started(cx, "test", &json!({"call":{"tool_call_id":"run", "tool_name":"run_task", "raw_input":{"cmd":"example", "summary":"Example"}}}), 0);
        send_terminal_opened(cx, "test", &json!({"tool_call_id":"run", "terminal_id":"term", "command":"example", "cwd":std::env::current_dir().unwrap()}));
        // Include non-UTF8 and an ANSI escape sequence: live output is bytes.
        send_terminal_output(cx, "test", &json!({"terminal_id":"term", "data":[27,91,51,49,109,255,10]}));
        send_tool_completed(cx, "test", &json!({"result":{"tool_call_id":"run", "tool_name":"run_task", "output":{"task_id":"term", "terminal_id":"term", "status":"running", "output":"lossy first poll"}}}), 0);
        send_tool_started(cx, "test", &json!({"call":{"tool_call_id":"poll", "tool_name":"manage_task", "raw_input":{"action":"check", "task_id":"term"}}}), 0);
        send_terminal_output(cx, "test", &json!({"terminal_id":"term", "data":[116,97,105,108]}));
        send_tool_updated(cx, "test", &json!({"call":{"tool_call_id":"run", "tool_name":"run_task", "status":"completed"}}), 0);
        send_terminal_exited(cx, "test", &json!({"terminal_id":"term", "exit_code":7}));
        send_tool_completed(cx, "test", &json!({"result":{"tool_call_id":"poll", "tool_name":"manage_task", "output":{"task_id":"term", "terminal_id":"term", "status":"error", "output":"tail"}}}), 0);
    }).await;
    assert_eq!(
        project_terminal(&updates, "term"),
        [27, 91, 51, 49, 109, 255, 10, 116, 97, 105, 108]
    );
    assert!(
        updates
            .iter()
            .filter(|u| u["sessionUpdate"] == "terminal_update")
            .all(|u| u.get("output").is_none())
    );
    assert!(updates.iter().any(|u| u["exitStatus"]["exitCode"] == 7));
    for id in ["run", "poll"] {
        let tool = project_tool(&updates, id);
        assert_eq!(
            tool["content"]
                .as_array()
                .unwrap()
                .iter()
                .filter(|item| item["type"] == "terminal" && item["terminalId"] == "term")
                .count(),
            1
        );
    }
    assert_eq!(project_tool(&updates, "poll")["status"], "failed");
}

#[tokio::test]
async fn v2_replay_restores_retained_poll_output_before_new_live_chunks() {
    for with_byte_events in [false, true] {
        let updates = capture_v2_updates(move |cx| {
            let mut transcript = vec![
                json!({"payload":{"kind":"terminal_opened", "terminal_id":"term", "tool_call_id":"run", "command":"example"}}),
                json!({"payload":{"kind":"tool_completed", "result":{"tool_name":"run_task", "tool_call_id":"run", "output":{"task_id":"term", "terminal_id":"term", "output":"first\n"}}}}),
                json!({"payload":{"kind":"tool_completed", "result":{"tool_name":"manage_task", "tool_call_id":"poll", "output":{"task_id":"term", "terminal_id":"term", "output":"second\n"}}}}),
            ];
            if with_byte_events {
                transcript.push(json!({"payload":{"kind":"terminal_output", "terminal_id":"term", "data":[255,0,10]}}));
            }
            let snapshot = json!({"snapshot":{"record":{"current_plan":null}, "transcript":transcript, "phase":"running", "active_step":{
                "messageId":"partial", "thoughtMessageId":"thought", "response":"retained response", "reasoning":"retained reasoning"
            }}});
            // Replaying from start replaces retained output, not appends it twice.
            replay_snapshot(cx, "test", &snapshot);
            replay_snapshot(cx, "test", &snapshot);
            send_terminal_output(cx, "test", &json!({"terminal_id":"term", "data":[110,101,119]}));
            send_tool_completed(cx, "test", &json!({"result":{"tool_name":"manage_task", "tool_call_id":"last", "output":{"task_id":"term", "terminal_id":"term", "output":"new"}}}), 0);
        }).await;
        let expected = if with_byte_events {
            b"\xff\0\nnew".as_slice()
        } else {
            b"first\nsecond\nnew".as_slice()
        };
        assert_eq!(project_terminal(&updates, "term"), expected);
        assert!(
            updates
                .iter()
                .any(|u| u["sessionUpdate"] == "state_update" && u["state"] == "running")
        );
        assert!(
            updates
                .iter()
                .any(|u| u["sessionUpdate"] == "replay_complete")
        );
        assert!(updates.iter().any(|u| u["sessionUpdate"] == "agent_message"
            && u["messageId"] == "partial"
            && u["content"][0]["text"] == "retained response"));
    }
}

#[tokio::test]
async fn v2_replay_restores_assistant_tool_call_raw_input() {
    let updates = capture_v2_updates(|cx| {
        replay_snapshot(
            cx,
            "test",
            &json!({"snapshot":{
                "record":{"current_plan":null},
                "transcript":[
                    {"payload":{
                        "kind":"assistant_completed",
                        "message_id":"answer",
                        "content":"",
                        "tool_calls":[{
                            "tool_call_id":"poll",
                            "tool_name":"manage_task",
                            "status":"pending",
                            "raw_input":{"action":"check","task_id":"term","wait_sec":10}
                        }]
                    }},
                    {"payload":{
                        "kind":"tool_completed",
                        "result":{
                            "tool_call_id":"poll",
                            "tool_name":"manage_task",
                            "output":{
                                "task_id":"term",
                                "terminal_id":"term",
                                "command":"cargo build",
                                "status":"running"
                            }
                        }
                    }}
                ],
                "phase":"running"
            }}),
        );
    })
    .await;

    let tool = project_tool(&updates, "poll");
    assert_eq!(tool["rawInput"]["task_id"], "term");
    assert_eq!(tool["rawInput"]["wait_sec"], 10);
    assert!(tool["status"].is_string());
}

#[test]
fn v2_child_sessions_keep_lineage_in_standard_optional_metadata() {
    let item = serde_json::from_value::<SessionListItem>(json!({
        "sessionId":"session-child", "cwd":std::env::current_dir().unwrap(), "title":"Child", "updatedAt":0,
        "status":"running", "model":"test", "reasoning":null, "policy":"full_access",
        "parentSessionId":"session-parent", "forkedFrom":"session-source"
    })).unwrap();
    let value = serde_json::to_value(session_list_info(item)).unwrap();
    assert_eq!(value["sessionId"], "session-child");
    assert_eq!(value["_meta"]["dwo"]["parentSessionId"], "session-parent");
    assert_eq!(value["_meta"]["dwo"]["forkedFrom"], "session-source");
    assert!(value.get("parentSessionId").is_none());
    serde_json::from_value::<SessionInfo>(value).unwrap();
}

#[tokio::test]
async fn v2_replay_prefers_actor_bytes_then_appends_post_watermark_output() {
    let updates = capture_v2_updates(|cx| {
        let snapshot = json!({"snapshot": {
            "record": {}, "phase": "running", "seq": 42,
            "terminal_views": [
                {"terminal_id":"term", "tool_call_id":"run", "command":"example",
                 "cwd":std::env::current_dir().unwrap(), "output":"G1szMW3/AOS4",
                 "dropped_bytes":17, "status":"running", "exit_code":null},
                {"terminal_id":"empty", "command":"empty", "output":"", "dropped_bytes":12, "status":"running"},
                {"terminal_id":"exited", "command":"exit", "output":"Bw==", "status":"error", "exit_code":7},
                {"terminal_id":"killed", "output":"", "status":"killed", "exit_code":null}
            ],
            "transcript":[
                {"payload":{"kind":"terminal_opened", "tool_call_id":"run", "terminal_id":"term", "command":"example"}},
                {"payload":{"kind":"terminal_output", "terminal_id":"term", "data":[100,117,112]}},
                {"payload":{"kind":"tool_completed", "result":{"tool_name":"run_task", "tool_call_id":"run", "output":{"task_id":"term", "terminal_id":"term", "output":"lossy poll"}}}},
                {"payload":{"kind":"tool_completed", "result":{"tool_name":"manage_task", "tool_call_id":"poll", "output":{"task_id":"empty", "terminal_id":"empty", "output":"must not reappear"}}}},
                {"payload":{"kind":"tool_completed", "result":{"tool_name":"run_task", "tool_call_id":"old", "output":{"task_id":"evicted", "terminal_id":"evicted", "output":"fallback"}}}}
            ]
        }});
        // Full replay replaces previous bytes, including an authoritative empty suffix.
        replay_snapshot(cx, "test", &snapshot);
        replay_snapshot(cx, "test", &snapshot);
        send_terminal_output(cx, "test", &json!({"terminal_id":"term", "data":[173,27,91,48,109]}));
        send_tool_completed(cx, "test", &json!({"result":{"tool_name":"manage_task", "tool_call_id":"later", "output":{"task_id":"term", "terminal_id":"term", "output":"duplicate poll"}}}), 0);
    }).await;
    assert_eq!(
        project_terminal(&updates, "term"),
        b"\x1b[31m\xff\0\xe4\xb8\xad\x1b[0m"
    );
    assert_eq!(project_terminal(&updates, "empty"), b"");
    assert_eq!(project_terminal(&updates, "evicted"), b"fallback");
    assert_eq!(project_terminal(&updates, "exited"), [7]);
    let snapshots: Vec<_> = updates
        .iter()
        .filter(|update| update["terminalId"] == "term" && update.get("output").is_some())
        .collect();
    assert_eq!(snapshots.len(), 2);
    for snapshot in snapshots {
        assert_eq!(
            snapshot["output"]["_meta"]["dwo"],
            json!({"droppedBytes":17, "truncated":true, "snapshotSeq":42})
        );
        assert_eq!(snapshot["command"], "example");
        assert!(snapshot["cwd"].is_string());
        assert!(snapshot.get("exitStatus").unwrap().is_null());
    }
    assert!(updates.iter().any(
        |update| update["terminalId"] == "exited" && update["exitStatus"]["exitCode"] == 7
    ));
    assert!(
        updates
            .iter()
            .any(|update| update["terminalId"] == "killed" && update["exitStatus"] == json!({}))
    );
    assert!(
        project_tool(&updates, "run")["content"]
            .as_array()
            .unwrap()
            .iter()
            .any(|item| item["type"] == "terminal")
    );
}

#[tokio::test]
async fn v2_actor_terminal_views_replay_without_transcript() {
    let updates = capture_v2_updates(|cx| {
        replay_snapshot(
            cx,
            "test",
            &json!({"snapshot": {
                "record": {}, "seq": 1, "terminal_views": [{
                    "terminal_id":"term", "command":"example", "output":"/+S4",
                    "dropped_bytes":0, "status":"running", "exit_code":null
                }]
            }}),
        )
    })
    .await;
    assert_eq!(project_terminal(&updates, "term"), [255, 228, 184]);
    assert!(
        updates
            .iter()
            .any(|update| update["output"]["_meta"]["dwo"]["truncated"] == false)
    );
}

#[tokio::test]
async fn v2_completed_terminal_view_replays_only_a_tail() {
    let bytes = vec![b'x'; REPLAY_TERMINAL_TAIL_BYTES + 4096];
    let expected = bytes[bytes.len() - REPLAY_TERMINAL_TAIL_BYTES..].to_vec();
    let encoded = base64::engine::general_purpose::STANDARD.encode(&bytes);
    let updates = capture_v2_updates(move |cx| {
        replay_snapshot(
            cx,
            "test",
            &json!({"snapshot": {
                "record": {}, "seq": 1,
                "terminal_views": [{
                    "terminal_id":"term", "command":"cat big", "output": encoded,
                    "dropped_bytes":0, "status":"completed", "exit_code":0
                }]
            }}),
        )
    })
    .await;
    assert_eq!(project_terminal(&updates, "term"), expected);
    let output = updates
        .iter()
        .find(|update| update["terminalId"] == "term" && update["output"].is_object())
        .unwrap();
    assert_eq!(
        output["output"]["_meta"]["dwo"]["droppedBytes"],
        json!(4096)
    );
    assert_eq!(output["output"]["_meta"]["dwo"]["truncated"], json!(true));
}

#[test]
fn replay_terminal_tail_keeps_the_newest_bytes() {
    let mut tail = Vec::new();
    append_replay_terminal_tail(&mut tail, b"old");
    let newest = vec![b'n'; REPLAY_TERMINAL_TAIL_BYTES + 2];
    append_replay_terminal_tail(&mut tail, &newest);
    assert_eq!(tail.len(), REPLAY_TERMINAL_TAIL_BYTES);
    assert_eq!(tail.as_slice(), &newest[2..]);
}

#[tokio::test]
async fn v2_transcript_fallback_keeps_terminal_command() {
    let updates = capture_v2_updates(|cx| {
        replay_snapshot(
            cx,
            "test",
            &json!({"snapshot": {
                "record": {}, "phase": "idle", "seq": 1,
                "transcript": [
                    {"payload":{"kind":"terminal_opened", "tool_call_id":"run", "terminal_id":"lost", "command":"grep -n TODO"}},
                    {"payload":{"kind":"terminal_output", "terminal_id":"lost", "data":[104,105]}}
                ]
            }}),
        )
    })
    .await;
    assert!(
        updates
            .iter()
            .any(|update| update["terminalId"] == "lost" && update["command"] == "grep -n TODO")
    );
}

#[tokio::test]
async fn v2_replay_closes_terminals_the_running_daemon_cannot_reach() {
    let updates = capture_v2_updates(|cx| {
        replay_snapshot(
            cx,
            "test",
            &json!({"snapshot": {
                "record": {}, "seq": 1, "phase": "idle",
                "live_terminal_ids": ["alive"],
                "transcript": [
                    {"payload":{"kind":"terminal_opened", "tool_call_id":"lost", "terminal_id":"lost", "command":"grep"}},
                    {"payload":{"kind":"terminal_output", "terminal_id":"lost", "data":[104,105]}},
                    {"payload":{"kind":"terminal_opened", "tool_call_id":"alive", "terminal_id":"alive", "command":"serve"}},
                    {"payload":{"kind":"terminal_output", "terminal_id":"alive", "data":[111,107]}},
                    {"payload":{"kind":"terminal_opened", "tool_call_id":"done", "terminal_id":"done", "command":"run"}},
                    {"payload":{"kind":"terminal_output", "terminal_id":"done", "data":[121,101]}},
                    {"payload":{"kind":"terminal_exited", "terminal_id":"done", "exit_code":0, "status":"completed"}}
                ]
            }}),
        )
    })
    .await;
    for value in &updates {
        serde_json::from_value::<SessionUpdate>(value.clone()).unwrap();
    }
    assert_eq!(project_terminal(&updates, "lost"), b"hi");
    assert_eq!(project_terminal(&updates, "alive"), b"ok");
    // Lost: no transcript exit and nobody can reach it, so it is closed.
    assert!(
        updates
            .iter()
            .any(|update| update["terminalId"] == "lost" && update["exitStatus"] == json!({}))
    );
    // Alive: the daemon still owns it; replay must leave it running.
    assert!(
        !updates
            .iter()
            .any(|update| update["terminalId"] == "alive" && update.get("exitStatus").is_some())
    );
    // Already exited: its own exit code replays exactly once.
    assert_eq!(
        updates
            .iter()
            .filter(|update| update["terminalId"] == "done" && update.get("exitStatus").is_some())
            .count(),
        1
    );
    assert!(
        updates
            .iter()
            .any(|update| update["terminalId"] == "done" && update["exitStatus"]["exitCode"] == 0)
    );
}

#[tokio::test]
async fn v2_plan_replay_uses_current_plan_instead_of_historical_updates() {
    let updates = capture_v2_updates(|cx| {
        replay_snapshot(cx, "test", &json!({"snapshot":{
            "record":{"current_plan":{"id":"current", "entries":[{"content":"Current task", "status":"in_progress", "priority":"high"}]}},
            "transcript":[{"payload":{"kind":"plan_updated", "plan":{"id":"old", "entries":[]}}}],
            "phase":"running"
        }}));
        send_plan_update(cx, "test", &json!({"id":"current", "entries":[{"content":"Current task", "status":"completed", "priority":"high"}]}), true);
    }).await;
    let plan_events: Vec<_> = updates
        .iter()
        .filter(|u| {
            matches!(
                u["sessionUpdate"].as_str(),
                Some("plan_update" | "plan_removed")
            )
        })
        .collect();
    assert_eq!(plan_events.len(), 3);
    assert_eq!(plan_events[0]["sessionUpdate"], "plan_removed");
    assert_eq!(plan_events[0]["planId"], "old");
    assert_eq!(plan_events[1]["sessionUpdate"], "plan_update");
    assert_eq!(plan_events[1]["plan"]["planId"], "current");
    assert_eq!(
        plan_events[1]["plan"]["entries"][0]["status"],
        "in_progress"
    );
    assert_eq!(plan_events[2]["sessionUpdate"], "plan_removed");
    assert_eq!(plan_events[2]["planId"], "current");

    let cleared = capture_v2_updates(|cx| replay_snapshot(cx, "test", &json!({"snapshot":{
        "record":{"current_plan":null}, "phase":"idle",
        "transcript":[{"payload":{"kind":"plan_updated", "plan":{"id":"current", "entries":[{"content":"stale task", "status":"in_progress", "priority":"high"}]}}}]
    }}))).await;
    assert!(
        cleared
            .iter()
            .any(|u| u["sessionUpdate"] == "plan_removed" && u["planId"] == "current")
    );
}

#[tokio::test]
async fn v2_resumed_running_session_accepts_steering_slashes_and_cancel() {
    async fn send(input: &mut tokio::io::DuplexStream, value: Value) {
        input
            .write_all(format!("{value}\n").as_bytes())
            .await
            .unwrap();
    }
    async fn until(
        output: &mut BufReader<tokio::io::DuplexStream>,
        predicate: impl Fn(&Value) -> bool,
    ) -> Value {
        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                let mut line = String::new();
                assert_ne!(output.read_line(&mut line).await.unwrap(), 0);
                let value: Value = serde_json::from_str(&line).unwrap();
                if predicate(&value) {
                    return value;
                }
            }
        })
        .await
        .unwrap()
    }
    let root = tempfile::tempdir().unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    // Local stub holds responses open so the turn stays running. No real
    // provider, installed daemon, or user configuration is used.
    let requests = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let received = requests.clone();
    let model_task = tokio::spawn(async move {
        let mut streams = Vec::new();
        loop {
            streams.push(listener.accept().await.unwrap().0);
            received.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        }
    });
    std::fs::create_dir_all(root.path().join(".agents")).unwrap();
    std::fs::write(root.path().join(".agents/SYSTEM.md"), "Test agent").unwrap();
    write_test_deepseek_catalog(
        root.path(),
        Some(&format!("http://{address}/v1")),
        Some("test"),
    );
    let config = root.path().join("profile.yaml");
    std::fs::write(
        &config,
        "policyMode: full_access\nmodel:\n  default:\n    model: deepseek/deepseek-v4-pro\n",
    )
    .unwrap();
    let host = Host::build(&config, dwo_channel_api::noop_factory())
        .await
        .unwrap();
    let id = host
        .create_session(dwo_host::HostSessionOptions {
            title: Some("ACP v2 controls".into()),
            ..Default::default()
        })
        .await
        .unwrap();
    let client = connect_host(host.clone(), None);
    client
        .request(
            "session.prompt",
            json!({"sessionId":id, "endpointId":"other-client", "message":"Wait"}),
        )
        .await
        .unwrap();
    tokio::time::timeout(Duration::from_secs(5), async {
        while requests.load(std::sync::atomic::Ordering::SeqCst) == 0 {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
    let before = host.session_snapshot(&id).await.unwrap();
    let turn = before["active_turn_id"].clone();
    assert_eq!(before["phase"], "running");
    let request_count = requests.load(std::sync::atomic::Ordering::SeqCst);
    let (mut input, agent_input) = tokio::io::duplex(65536);
    let (agent_output, output) = tokio::io::duplex(65536);
    let mut output = BufReader::new(output);
    let acp_task = tokio::spawn(run_v2_with_client_io(
        client.clone(),
        agent_input,
        agent_output,
    ));
    send(&mut input, json!({"jsonrpc":"2.0", "id":1, "method":"initialize", "params":{"protocolVersion":2, "info":{"name":"test", "version":"1"}, "capabilities":{}}})).await;
    assert!(
        until(&mut output, |v| v["id"] == 1)
            .await
            .get("error")
            .is_none()
    );
    send(
        &mut input,
        json!({"jsonrpc":"2.0", "id":2, "method":"session/resume", "params":{
            "sessionId":id, "cwd":before["record"]["info"]["cwd"], "replayFrom":{"type":"start"}
        }}),
    )
    .await;
    // ACP v2 ordering: replay updates -> replay_complete -> current state_update -> ResumeSessionResponse.
    until(&mut output, |v| {
        v["params"]["update"]["sessionUpdate"] == "replay_complete"
    })
    .await;
    until(&mut output, |v| v["params"]["update"]["state"] == "running").await;
    let resume_response = until(&mut output, |v| v["id"] == 2).await;
    assert!(resume_response.get("error").is_none(), "{resume_response}");
    for name in ["cancel", "compact", "resume", "fork", "status"] {
        assert!(
            resume_response["result"]["availableCommands"]
                .as_array()
                .unwrap()
                .iter()
                .any(|command| command["type"] == "command" && command["name"] == name)
        );
    }
    let commands = until(&mut output, |v| {
        v["params"]["update"]["sessionUpdate"] == "available_commands_update"
    })
    .await;
    for name in ["cancel", "compact", "resume", "fork", "status"] {
        assert!(
            commands["params"]["update"]["availableCommands"]
                .as_array()
                .unwrap()
                .iter()
                .any(|command| command["type"] == "command" && command["name"] == name)
        );
    }
    assert_eq!(
        requests.load(std::sync::atomic::Ordering::SeqCst),
        request_count
    );
    let mut steer_message_id = String::new();
    for (request_id, text, key, fails) in [
        (3, "/status", None, false),
        (4, "/resume", None, false),
        (5, "/compact", None, true),
        (6, "/fork", None, false),
        (7, "Steer the running turn", Some("idem-steer-1"), false),
    ] {
        let mut params = json!({"sessionId":id, "prompt":[{"type":"text", "text":text}]});
        if let Some(key) = key {
            params["idempotencyKey"] = json!(key);
        }
        send(
            &mut input,
            json!({"jsonrpc":"2.0", "id":request_id, "method":"session/prompt", "params":params}),
        )
        .await;
        let response = until(&mut output, |v| v["id"] == request_id).await;
        assert_eq!(response.get("error").is_some(), fails, "{text}: {response}");
        if !fails {
            let msg_id = response["result"]["messageId"].as_str().unwrap();
            assert!(!msg_id.is_empty());
            if key.is_some() {
                steer_message_id = msg_id.to_string();
            }
        }
    }
    // Retrying with the same idempotencyKey returns the original messageId without inserting a duplicate message.
    send(
        &mut input,
        json!({"jsonrpc":"2.0", "id":70, "method":"session/prompt", "params":{
            "sessionId":id,
            "idempotencyKey":"idem-steer-1",
            "prompt":[{"type":"text", "text":"Steer the running turn"}]
        }}),
    )
    .await;
    let retry_response = until(&mut output, |v| v["id"] == 70).await;
    assert_eq!(
        retry_response["result"]["messageId"],
        json!(steer_message_id)
    );
    let after = host.session_snapshot(&id).await.unwrap();
    assert_eq!(after["active_turn_id"], turn);
    assert_eq!(after["phase"], "running");
    let sessions = client
        .request("session.list", json!({"all": true}))
        .await
        .unwrap();
    assert_eq!(sessions["sessions"].as_array().unwrap().len(), 2);
    assert_eq!(
        requests.load(std::sync::atomic::Ordering::SeqCst),
        request_count
    );
    assert_eq!(
        after["transcript"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|event| event["payload"]["kind"] == "user_prompt_submitted"
                && content_text(&event["payload"]["content"]).contains("Steer the running turn"))
            .count(),
        1
    );
    send(
        &mut input,
        json!({"jsonrpc":"2.0", "method":"session/cancel", "params":{"sessionId":id}}),
    )
    .await;
    let cancelled = until(&mut output, |v| v["params"]["update"]["state"] == "idle").await;
    assert_eq!(cancelled["params"]["update"]["stopReason"], "cancelled");
    let idle = host.session_snapshot(&id).await.unwrap();
    assert_eq!(idle["phase"], "idle");
    assert!(idle["active_turn_id"].is_null());
    send(&mut input, json!({"jsonrpc":"2.0", "id":8, "method":"session/prompt", "params":{"sessionId":id, "prompt":[{"type":"text", "text":"/resume"}]}})).await;
    assert!(
        until(&mut output, |v| v["id"] == 8)
            .await
            .get("error")
            .is_none()
    );
    let resumed = host.session_snapshot(&id).await.unwrap();
    assert_eq!(resumed["phase"], "running");
    assert_eq!(
        resumed["active_turn_id"], turn,
        "resume continues the cancelled turn"
    );
    send(&mut input, json!({"jsonrpc":"2.0", "id":9, "method":"session/prompt", "params":{"sessionId":id, "prompt":[{"type":"text", "text":"/cancel"}]}})).await;
    assert!(
        until(&mut output, |v| v["id"] == 9)
            .await
            .get("error")
            .is_none()
    );
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            if host.session_snapshot(&id).await.unwrap()["phase"] == "idle" {
                break;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
    // 重放（重开客户端 / 重启桌面端）时那帧 idle 也得带停因：这一轮是
    // 「被我停的」，不是跑完了 —— 桌面端那颗「继续」就是靠它。
    send(
        &mut input,
        json!({"jsonrpc":"2.0", "id":10, "method":"session/resume", "params":{
            "sessionId":id, "cwd":before["record"]["info"]["cwd"], "replayFrom":{"type":"start"}
        }}),
    )
    .await;
    until(&mut output, |v| {
        v["params"]["update"]["sessionUpdate"] == "replay_complete"
    })
    .await;
    let replayed = until(&mut output, |v| {
        v["params"]["update"]["state"] == "idle"
            && v["params"]["update"]["stopReason"] == "cancelled"
    })
    .await;
    assert_eq!(replayed["params"]["update"]["stopReason"], "cancelled");
    assert!(
        until(&mut output, |v| v["id"] == 10)
            .await
            .get("error")
            .is_none()
    );
    drop(input);
    tokio::time::timeout(Duration::from_secs(5), acp_task)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    host.shutdown().await;
    model_task.abort();
}

#[test]
fn replayed_idle_reports_how_the_last_turn_ended() {
    let stopped = json!({"record": {"info": {"last_turn_status": "cancelled"}}});
    assert!(matches!(
        last_turn_stop_reason(&stopped),
        Some(StopReason::Cancelled)
    ));
    let done = json!({"record": {"info": {"last_turn_status": "completed"}}});
    assert!(matches!(
        last_turn_stop_reason(&done),
        Some(StopReason::EndTurn)
    ));
    let failed = json!({"record": {"info": {"last_turn_status": "failed"}}});
    assert!(matches!(
        last_turn_stop_reason(&failed),
        Some(StopReason::Error(_))
    ));
    // 新会话 / 旧记录（没这个字段）：就是裸的 idle。
    assert!(last_turn_stop_reason(&json!({})).is_none());
    assert!(last_turn_stop_reason(&json!({"record": {"info": {}}})).is_none());
}

#[test]
fn pending_cancel_is_consumed_only_by_the_same_session() {
    let pending = PendingCancels::default();
    let first = pending.schedule("session-a".to_string()).unwrap();

    assert!(!pending.consume("session-b"));
    assert!(!first.is_cancelled());
    assert!(pending.consume("session-a"));
    assert!(first.is_cancelled());
}

#[test]
fn completed_cancel_cannot_remove_a_newer_cancel() {
    let pending = PendingCancels::default();
    let first = pending.schedule("session-a".to_string()).unwrap();
    assert!(pending.consume("session-a"));
    let second = pending.schedule("session-a".to_string()).unwrap();

    assert!(!pending.finish("session-a", &first));
    assert!(pending.finish("session-a", &second));
}

#[test]
fn v1_prompt_failure_preserves_the_host_error() {
    let error =
        frontend_v1::v1_stop_reason(Err("provider request failed".to_string())).unwrap_err();

    assert_eq!(error.to_string(), "provider request failed");
}

#[tokio::test]
async fn stdio_initializes_with_explicit_v1_and_v2_agents() {
    for (protocol, params, expected) in [
        (
            AcpProtocol::V1,
            json!({"protocolVersion":1, "clientCapabilities":{}}),
            1,
        ),
        (
            AcpProtocol::V2,
            json!({
                "protocolVersion":2,
                "info":{"name":"test-client", "version":"1"},
                "capabilities":{}
            }),
            2,
        ),
    ] {
        let (mut client_input, agent_input) = tokio::io::duplex(16 * 1024);
        let (agent_output, client_output) = tokio::io::duplex(16 * 1024);
        let task = tokio::spawn(run_with_client_io(
            protocol,
            dummy_client(),
            agent_input,
            agent_output,
        ));
        let request = json!({
            "jsonrpc":"2.0",
            "id":7,
            "method":"initialize",
            "params":params,
        });
        client_input
            .write_all(format!("{request}\n").as_bytes())
            .await
            .unwrap();
        client_input.flush().await.unwrap();

        let mut response = String::new();
        BufReader::new(client_output)
            .read_line(&mut response)
            .await
            .unwrap();
        let response: Value = serde_json::from_str(&response).unwrap();
        assert_eq!(response["id"], 7);
        assert_eq!(response["result"]["protocolVersion"], expected);
        let info = match protocol {
            AcpProtocol::V1 => &response["result"]["agentInfo"],
            AcpProtocol::V2 => &response["result"]["info"],
        };
        assert_eq!(info["name"], "dwo");
        let fork = match protocol {
            AcpProtocol::V1 => {
                &response["result"]["agentCapabilities"]["sessionCapabilities"]["fork"]
            }
            AcpProtocol::V2 => &response["result"]["capabilities"]["session"]["fork"],
        };
        assert!(fork.is_object());

        drop(client_input);
        tokio::time::timeout(Duration::from_secs(1), task)
            .await
            .unwrap()
            .unwrap()
            .unwrap();
    }
}

#[tokio::test]
async fn session_close_only_detaches_the_client_view() {
    for (protocol, params) in [
        (
            AcpProtocol::V1,
            json!({"protocolVersion":1, "clientCapabilities":{}}),
        ),
        (
            AcpProtocol::V2,
            json!({
                "protocolVersion":2,
                "info":{"name":"test-client", "version":"1"},
                "capabilities":{}
            }),
        ),
    ] {
        let (mut client_input, agent_input) = tokio::io::duplex(16 * 1024);
        let (agent_output, client_output) = tokio::io::duplex(16 * 1024);
        let task = tokio::spawn(run_with_client_io(
            protocol,
            dummy_client(),
            agent_input,
            agent_output,
        ));
        let mut client_output = BufReader::new(client_output);

        for request in [
            json!({"jsonrpc":"2.0","id":1,"method":"initialize","params":params}),
            json!({
                "jsonrpc":"2.0",
                "id":2,
                "method":"session/close",
                "params":{"sessionId":"session-00000000-0000-0000-0000-000000000000"},
            }),
        ] {
            client_input
                .write_all(format!("{request}\n").as_bytes())
                .await
                .unwrap();
            client_input.flush().await.unwrap();
            let mut response = String::new();
            client_output.read_line(&mut response).await.unwrap();
            let response: Value = serde_json::from_str(&response).unwrap();
            assert!(
                response.get("error").is_none(),
                "session/close must not reach the daemon: {response}"
            );
        }

        drop(client_input);
        tokio::time::timeout(Duration::from_secs(1), task)
            .await
            .expect("ACP runner should stop after stdin EOF")
            .unwrap()
            .unwrap();
    }
}

#[tokio::test]
async fn v1_status_resume_and_reloaded_cancel_control_the_daemon_turn() {
    let root = tempfile::tempdir().unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    // Hold local model requests open, without contacting any real provider.
    let model_task = tokio::spawn(async move {
        let mut streams = Vec::new();
        loop {
            streams.push(listener.accept().await.unwrap().0);
        }
    });
    std::fs::create_dir_all(root.path().join(".agents")).unwrap();
    std::fs::write(root.path().join(".agents/SYSTEM.md"), "Test agent").unwrap();
    write_test_deepseek_catalog(
        root.path(),
        Some(&format!("http://{address}/v1")),
        Some("test"),
    );
    let config = root.path().join("profile.yaml");
    std::fs::write(
        &config,
        "policyMode: full_access\nmodel:\n  default:\n    model: deepseek/deepseek-v4-pro\n",
    )
    .unwrap();
    let host = Host::build(&config, dwo_channel_api::noop_factory())
        .await
        .unwrap();
    let id = host
        .create_session(dwo_host::HostSessionOptions {
            title: Some("Test".into()),
            ..Default::default()
        })
        .await
        .unwrap();
    let (mut input, agent_input) = tokio::io::duplex(65536);
    let (agent_output, output) = tokio::io::duplex(65536);
    let mut output = BufReader::new(output);
    let client = connect_host(host.clone(), None);
    let acp_task = tokio::spawn(frontend_v1::run_with_client_io(
        client.clone(),
        agent_input,
        agent_output,
    ));
    async fn send(input: &mut tokio::io::DuplexStream, value: Value) {
        input
            .write_all(format!("{value}\n").as_bytes())
            .await
            .unwrap();
    }
    async fn response(output: &mut BufReader<tokio::io::DuplexStream>, id: u64) -> Value {
        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                let mut line = String::new();
                assert_ne!(output.read_line(&mut line).await.unwrap(), 0);
                let value: Value = serde_json::from_str(&line).unwrap();
                if value["id"] == id {
                    assert!(value.get("error").is_none(), "{value}");
                    return value;
                }
            }
        })
        .await
        .unwrap()
    }
    send(&mut input, json!({"jsonrpc":"2.0", "id":1, "method":"initialize", "params":{"protocolVersion":1,"clientCapabilities":{}}})).await;
    response(&mut output, 1).await;
    send(&mut input, json!({"jsonrpc":"2.0", "id":2, "method":"session/prompt", "params":{"sessionId":id,"prompt":[{"type":"text","text":"Wait for my instructions"}]}})).await;
    let snapshot = tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let s = host.session_snapshot(&id).await.unwrap();
            if s["phase"] == "running" {
                break s;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
    let turn = snapshot["active_turn_id"].clone();
    // Zed Send now: cancel, wait for old prompt response, then /status.
    send(
        &mut input,
        json!({"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":id}}),
    )
    .await;
    assert_eq!(
        response(&mut output, 2).await["result"]["stopReason"],
        "cancelled"
    );
    send(&mut input, json!({"jsonrpc":"2.0","id":3,"method":"session/prompt","params":{"sessionId":id,"prompt":[{"type":"text","text":"/status"}]}})).await;
    response(&mut output, 3).await;
    tokio::time::sleep(SEND_NOW_GRACE_PERIOD + Duration::from_millis(100)).await;
    let before = host.session_snapshot(&id).await.unwrap();
    assert_eq!(before["active_turn_id"], turn);
    // Manual compaction cannot race the running turn's context updates.
    assert!(
        client
            .request(
                "session.compact",
                json!({"sessionId":id,"endpointId":"test"})
            )
            .await
            .is_err()
    );
    send(&mut input, json!({"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{"sessionId":id,"prompt":[{"type":"text","text":"/resume"}]}})).await;
    response(&mut output, 4).await;
    // Exercise the actor's own running-resume guard too.
    client
        .request(
            "session.resume",
            json!({"sessionId":id,"endpointId":"test"}),
        )
        .await
        .unwrap();
    let after = host.session_snapshot(&id).await.unwrap();
    assert_eq!(after["active_turn_id"], turn);
    assert_eq!(
        after["record"]["context"]["messages"],
        before["record"]["context"]["messages"]
    );
    send(
        &mut input,
        json!({"jsonrpc":"2.0","id":5,"method":"session/close","params":{"sessionId":id}}),
    )
    .await;
    response(&mut output, 5).await;
    drop(input);
    tokio::time::timeout(Duration::from_secs(5), acp_task)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    let (mut input, agent_input) = tokio::io::duplex(65536);
    let (agent_output, output) = tokio::io::duplex(65536);
    let mut output = BufReader::new(output);
    let acp_task = tokio::spawn(frontend_v1::run_with_client_io(
        client.clone(),
        agent_input,
        agent_output,
    ));
    send(&mut input, json!({"jsonrpc":"2.0", "id":1, "method":"initialize", "params":{"protocolVersion":1,"clientCapabilities":{}}})).await;
    response(&mut output, 1).await;
    send(&mut input, json!({"jsonrpc":"2.0","id":6,"method":"session/load","params":{"sessionId":id,"cwd":before["record"]["info"]["cwd"],"mcpServers":[]}})).await;
    response(&mut output, 6).await;
    send(&mut input, json!({"jsonrpc":"2.0","id":7,"method":"session/prompt","params":{"sessionId":id,"prompt":[{"type":"text","text":"/cancel"}]}})).await;
    response(&mut output, 7).await;
    let idle = tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let s = host.session_snapshot(&id).await.unwrap();
            if s["phase"] == "idle" {
                break s;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
    client
        .request(
            "session.resume",
            json!({"sessionId":id,"endpointId":"test"}),
        )
        .await
        .unwrap();
    let resumed = host.session_snapshot(&id).await.unwrap();
    assert_eq!(resumed["phase"], "running");
    assert_eq!(
        resumed["active_turn_id"], turn,
        "resume continues the cancelled turn"
    );
    // Environment refresh may update the system message; no extra message is appended.
    let messages = resumed["record"]["context"]["messages"].as_array().unwrap();
    assert_eq!(
        messages.len(),
        idle["record"]["context"]["messages"]
            .as_array()
            .unwrap()
            .len()
    );
    assert!(
        !serde_json::to_string(messages)
            .unwrap()
            .contains("<resume>")
    );
    client
        .request("session.cancel", json!({"sessionId":id}))
        .await
        .unwrap();
    drop(input);
    tokio::time::timeout(Duration::from_secs(5), acp_task)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    host.shutdown().await;
    model_task.abort();
}

#[tokio::test]
async fn acp_exits_when_the_client_closes_stdin() {
    let (client_stdin, agent_stdin) = tokio::io::duplex(1024);
    let (agent_stdout, _client_stdout) = tokio::io::duplex(1024);
    let eof = CancellationToken::new();
    let transport = ByteStreams::new(
        agent_stdout.compat_write(),
        EofReader::new(agent_stdin, eof.clone()).compat(),
    );
    let agent = Agent.v2().with_spawned(|cx| async move {
        let _connection_held_by_observer = cx;
        std::future::pending().await
    });
    let task = tokio::spawn(connect_until_eof(agent, transport, eof));

    drop(client_stdin);

    tokio::time::timeout(std::time::Duration::from_secs(1), task)
        .await
        .expect("ACP runner should stop after stdin EOF")
        .expect("ACP runner task should not panic")
        .expect("stdin EOF should be a clean ACP shutdown");
}

#[test]
fn acp_prompt_projects_text_embedded_text_and_resource_links_in_order() {
    let prompt = vec![
        ContentBlock::Text(TextContent::new("explain")),
        ContentBlock::ResourceLink(
            ResourceLink::new("README.md", "file:///C:/workspace/README.md")
                .mime_type("text/markdown")
                .description("Project documentation"),
        ),
        ContentBlock::Resource(EmbeddedResource::new(
            EmbeddedResourceResource::TextResourceContents(TextResourceContents::new(
                "fn main() {}",
                "file:///C:/workspace/main.rs",
            )),
        )),
    ];

    let content = prompt_content(&prompt).unwrap();
    assert_eq!(content.as_blocks().len(), 3);
    assert_eq!(content.as_blocks()[0], DwoContentBlock::text("explain"));
    assert!(matches!(
        &content.as_blocks()[1],
        DwoContentBlock::Text { text, .. } if text.contains("README.md")
    ));
    assert!(matches!(
        &content.as_blocks()[2],
        DwoContentBlock::Text { text, .. } if text.contains("fn main() {}")
    ));
}

#[test]
fn acp_prompt_accepts_images_and_rejects_binary_embedded_resources() {
    let image = [ContentBlock::Image(ImageContent::new(
        "aGVsbG8=",
        "image/png",
    ))];
    let content = prompt_content(&image).unwrap();
    assert!(matches!(
        &content.as_blocks()[0],
        DwoContentBlock::Image {
            mime_type,
            data,
            ..
        } if mime_type == "image/png" && data == "aGVsbG8="
    ));

    let blob = [ContentBlock::Resource(EmbeddedResource::new(
        EmbeddedResourceResource::BlobResourceContents(BlobResourceContents::new(
            "JVBERi0=",
            "attachment://report.pdf",
        )),
    ))];
    assert_eq!(
        prompt_content(&blob).unwrap_err().to_string(),
        "binary embedded resources are not supported"
    );
}

#[test]
fn acp_recognizes_session_commands_without_claiming_other_slash_prompts() {
    assert!(matches!(
        parse_slash_command(&MessageContent::text(" /compact ")).unwrap(),
        Some(SlashCommand::Compact)
    ));
    assert!(matches!(
        parse_slash_command(&MessageContent::text("/resume")).unwrap(),
        Some(SlashCommand::Resume)
    ));
    assert!(matches!(
        parse_slash_command(&MessageContent::text("/fork")).unwrap(),
        Some(SlashCommand::Fork)
    ));
    assert!(matches!(
        parse_slash_command(&MessageContent::text(" /status ")).unwrap(),
        Some(SlashCommand::Status)
    ));
    assert!(
        parse_slash_command(&MessageContent::text("/custom value"))
            .unwrap()
            .is_none()
    );
    assert_eq!(
        parse_slash_command(&MessageContent::text("/compact now"))
            .unwrap_err()
            .to_string(),
        "/compact does not accept input"
    );
    assert_eq!(
        parse_slash_command(&MessageContent::text("/resume now"))
            .unwrap_err()
            .to_string(),
        "/resume does not accept input"
    );
    assert_eq!(
        parse_slash_command(&MessageContent::text("/fork now"))
            .unwrap_err()
            .to_string(),
        "/fork does not accept input"
    );
    assert_eq!(
        parse_slash_command(&MessageContent::text("/status now"))
            .unwrap_err()
            .to_string(),
        "/status does not accept input"
    );
}

#[test]
fn acp_advertises_session_and_prompt_directive_completions() {
    let update = SessionUpdate::AvailableCommandsUpdate(AvailableCommandsUpdate::new(
        available_commands(ipc_schema::PromptDirectiveOptions {
            skills: vec![ipc_schema::PromptDirectiveOption {
                name: "review".to_string(),
                description: Some("Review changes".to_string()),
            }],
        }),
    ));
    let json = serde_json::to_value(update).unwrap();
    assert_eq!(json["sessionUpdate"], "available_commands_update");
    assert_eq!(json["availableCommands"][0]["type"], "command");
    assert_eq!(json["availableCommands"][0]["name"], "compact");
    assert_eq!(
        json["availableCommands"][0]["description"],
        "Compact the current session context"
    );
    assert_eq!(json["availableCommands"][1]["name"], "resume");
    assert_eq!(json["availableCommands"][2]["name"], "fork");
    assert_eq!(json["availableCommands"][3]["name"], "status");
    assert_eq!(json["availableCommands"][4]["name"], "cancel");
    assert!(
        json["availableCommands"]
            .as_array()
            .unwrap()
            .iter()
            .all(|c| c["name"] != "plan")
    );
    assert_eq!(json["availableCommands"][5]["name"], "skill review");
    assert_eq!(
        json["availableCommands"][5]["input"]["hint"],
        "optional prompt"
    );
    assert_eq!(json["availableCommands"].as_array().unwrap().len(), 6);
}

#[test]
fn acp_keeps_options_accessible_after_model_or_reasoning_removal() {
    for selected in ["deepseek/old", "deepseek/new"] {
        let options = build_session_config_options(SessionOptions {
            config: ipc_schema::SessionConfig {
                persistent: false,
                mode: ipc_schema::SessionMode::FullAccess,
                model: selected.to_string(),
                reasoning: Some("max".to_string()),
            },
            models: vec![ipc_schema::SessionModelOption {
                id: "deepseek/new".to_string(),
                name: "Updated model".to_string(),
                provider: "deepseek".to_string(),
                reasoning: vec![ipc_schema::ReasoningOption {
                    id: "high".to_string(),
                    name: "High".to_string(),
                }],
                default_reasoning: "high".to_string(),
            }],
        })
        .unwrap();
        let value = serde_json::to_value(options).unwrap();
        assert_eq!(value[0]["currentValue"], selected);
        assert_eq!(value[0]["options"][0]["value"], "deepseek/new");
        assert_eq!(value[1]["currentValue"], "max");
        assert_eq!(
            value[1]["options"].as_array().unwrap().last().unwrap()["name"],
            "max (unavailable)"
        );
        if selected.ends_with("old") {
            assert_eq!(value[0]["options"][1]["name"], "deepseek/old (unavailable)");
        } else {
            assert_eq!(value[1]["options"][0]["value"], "high");
        }
    }
}

#[test]
fn acp_exposes_model_reasoning_and_policy_options() {
    let options = build_session_config_options(SessionOptions {
        config: ipc_schema::SessionConfig {
            persistent: false,
            mode: ipc_schema::SessionMode::FullAccess,
            model: "deepseek-v4-flash".to_string(),
            reasoning: Some("max".to_string()),
        },
        models: vec![ipc_schema::SessionModelOption {
            id: "deepseek-v4-flash".to_string(),
            name: "DeepSeek V4 Flash".to_string(),
            provider: "deepseek".to_string(),
            reasoning: vec![
                ipc_schema::ReasoningOption {
                    id: "low".to_string(),
                    name: "Low".to_string(),
                },
                ipc_schema::ReasoningOption {
                    id: "high".to_string(),
                    name: "High".to_string(),
                },
                ipc_schema::ReasoningOption {
                    id: "max".to_string(),
                    name: "Max".to_string(),
                },
            ],
            default_reasoning: "high".to_string(),
        }],
    })
    .unwrap();
    let json = serde_json::to_value(options).unwrap();
    assert_eq!(json[0]["configId"], "model");
    assert_eq!(json[0]["type"], "select");
    assert_eq!(json[0]["currentValue"], "deepseek-v4-flash");
    assert_eq!(json[1]["configId"], "reasoning_mode");
    assert_eq!(json[1]["type"], "select");
    assert_eq!(json[1]["currentValue"], "max");
    assert_eq!(json[1]["options"][0]["value"], "low");
    assert_eq!(json[1]["options"][0]["name"], "Low");
    assert_eq!(json[1]["options"][1]["value"], "high");
    assert_eq!(json[1]["options"][2]["value"], "max");
    assert_eq!(json[2]["configId"], "policy_mode");
    assert_eq!(json[2]["type"], "select");
    assert_eq!(json[2]["currentValue"], "full_access");
    assert_eq!(json[0]["options"][0]["value"], "deepseek-v4-flash");
}

#[test]
fn acp_groups_models_by_provider() {
    let options = build_session_config_options(SessionOptions {
        config: ipc_schema::SessionConfig {
            persistent: false,
            mode: ipc_schema::SessionMode::FullAccess,
            model: "qwen3.8-max".to_string(),
            reasoning: Some("high".to_string()),
        },
        models: vec![
            ipc_schema::SessionModelOption {
                id: "deepseek-v4-flash".to_string(),
                name: "DeepSeek V4 Flash".to_string(),
                provider: "deepseek".to_string(),
                reasoning: vec![
                    ipc_schema::ReasoningOption {
                        id: "high".to_string(),
                        name: "High".to_string(),
                    },
                    ipc_schema::ReasoningOption {
                        id: "max".to_string(),
                        name: "Max".to_string(),
                    },
                ],
                default_reasoning: "high".to_string(),
            },
            ipc_schema::SessionModelOption {
                id: "qwen3.8-max".to_string(),
                name: "Qwen 3.8 Max".to_string(),
                provider: "tokenrhythm".to_string(),
                reasoning: vec![ipc_schema::ReasoningOption {
                    id: "high".to_string(),
                    name: "High".to_string(),
                }],
                default_reasoning: "high".to_string(),
            },
        ],
    })
    .unwrap();
    let json = serde_json::to_value(options).unwrap();
    assert_eq!(json[0]["configId"], "model");
    assert_eq!(json[0]["currentValue"], "qwen3.8-max");
    let groups = &json[0]["options"];
    assert_eq!(groups[0]["groupId"], "deepseek");
    assert_eq!(groups[0]["name"], "deepseek");
    assert_eq!(groups[0]["options"][0]["value"], "deepseek-v4-flash");
    assert_eq!(groups[1]["groupId"], "tokenrhythm");
    assert_eq!(groups[1]["name"], "tokenrhythm");
    assert_eq!(groups[1]["options"][0]["value"], "qwen3.8-max");
}

#[test]
fn title_change_maps_to_acp_session_info_update() {
    let update = serde_json::to_value(session_info_update("Generated title", Some(42))).unwrap();
    assert_eq!(update["sessionUpdate"], "session_info_update");
    assert_eq!(update["title"], "Generated title");
    assert_eq!(update["updatedAt"], "1970-01-01T00:00:00.042Z");
}

#[test]
fn usage_change_maps_to_acp_usage_update() {
    let update = serde_json::to_value(usage_update(15, 200_000, None)).unwrap();
    assert_eq!(update["sessionUpdate"], "usage_update");
    assert_eq!(update["used"], 15);
    assert_eq!(update["size"], 200_000);
    assert!(update.get("_meta").is_none());

    let last = json!({
        "input_tokens": 981_001,
        "cached_tokens": 971_264,
        "output_tokens": 6_913,
        "duration_ms": 120_000
    });
    let with_last = serde_json::to_value(usage_update(161_291, 1_000_000, Some(&last))).unwrap();
    assert_eq!(with_last["used"], 161_291);
    assert_eq!(with_last["size"], 1_000_000);
    assert_eq!(
        with_last["_meta"]["dwo"]["lastRequest"],
        json!({
            "inputTokens": 981_001,
            "cachedTokens": 971_264,
            "outputTokens": 6_913,
            "durationMs": 120_000
        })
    );
}

#[test]
fn plan_updates_serialize_for_acp_v1_and_v2() {
    let mut plan = serde_json::from_value(json!({
        "id":"plan-1",
        "entries":[
            {"content":"done", "priority":"high", "status":"completed"},
            {"content":"old direction", "priority":"medium", "status":"cancelled"}
        ]
    }))
    .unwrap();

    let v1 = v1_plan_update_value(&plan);
    assert_eq!(v1["sessionUpdate"], "plan");
    assert_eq!(v1["entries"][1]["status"], "completed");
    assert_eq!(v1["entries"][1]["content"], "[cancelled] old direction");

    let v2 = serde_json::to_value(v2_plan_update_value(&plan)).unwrap();
    assert_eq!(v2["sessionUpdate"], "plan_update");
    assert_eq!(v2["plan"]["planId"], "plan-1");
    assert_eq!(v2["plan"]["entries"][1]["status"], "cancelled");

    plan.entries.clear();
    let cleared_v1 = v1_plan_update_value(&plan);
    let cleared_v2 = serde_json::to_value(v2_plan_update_value(&plan)).unwrap();
    assert_eq!(cleared_v1["entries"], json!([]));
    assert_eq!(cleared_v2["plan"]["entries"], json!([]));
}

#[test]
fn v1_notifications_use_agent_message_metadata() {
    let update = SessionUpdate::AgentMessage(
        AgentMessage::new("notification-1")
            .content(vec![ContentBlock::Text(TextContent::new(
                "Context compacted.",
            ))])
            .meta(notification_meta(
                "compaction_completed",
                "success",
                json!({"compactionId": "cmp_001"}),
            )),
    );
    let value = serde_json::to_value(update).unwrap();
    assert_eq!(value["sessionUpdate"], "agent_message");
    assert_eq!(value["messageId"], "notification-1");
    assert_eq!(value["content"][0]["text"], "Context compacted.");
    assert_eq!(value["_meta"]["dwo"]["kind"], "system_notification");
    assert_eq!(value["_meta"]["dwo"]["category"], "compaction_completed");
    assert_eq!(value["_meta"]["dwo"]["level"], "success");
    assert_eq!(value["_meta"]["dwo"]["data"]["compactionId"], "cmp_001");
}

#[test]
fn v2_system_notifications_use_native_notice_and_compaction_updates() {
    let notice = serde_json::to_value(v2_system_event_update(
        "notification-1",
        Some("turn-42"),
        "model_retrying",
        "warning",
        "Retrying.",
        json!({"retry": 1, "maxRetries": 3}),
    ))
    .unwrap();

    assert_eq!(notice["sessionUpdate"], "notice");
    assert_eq!(notice["severity"], "warning");
    assert_eq!(notice["title"], "Retrying model request");
    assert_eq!(notice["description"], "Retrying.");
    assert_eq!(notice["_meta"]["dwo"]["messageId"], "notification-1");
    assert_eq!(notice["_meta"]["dwo"]["turnId"], "turn-42");
    assert_eq!(notice["_meta"]["dwo"]["category"], "model_retrying");
    assert_eq!(notice["_meta"]["dwo"]["level"], "warning");
    assert_eq!(notice["_meta"]["dwo"]["data"]["retry"], 1);

    let compaction = serde_json::to_value(v2_system_event_update(
        "notification-2",
        Some("turn-42"),
        "compaction_failed",
        "error",
        "Context compaction failed.",
        json!({"compactionId": "cmp-42", "error": "provider timeout"}),
    ))
    .unwrap();

    assert_eq!(compaction["sessionUpdate"], "compaction_update");
    assert_eq!(compaction["compactionId"], "cmp-42");
    assert_eq!(compaction["status"], "failed");
    assert_eq!(compaction["error"], "provider timeout");
    assert_eq!(compaction["_meta"]["dwo"]["category"], "compaction_failed");
    assert_eq!(compaction["_meta"]["dwo"]["turnId"], "turn-42");
}

#[test]
fn v1_system_notifications_keep_the_turn_id_in_metadata() {
    let meta = notification_meta_for(
        "compaction_completed",
        "success",
        json!({"compacted": true}),
        Some("turn-42"),
    );
    assert_eq!(meta["dwo"]["turnId"], "turn-42");
    assert_eq!(meta["dwo"]["kind"], "system_notification");
}

#[test]
fn send_notification_strips_internal_model_context() {
    let payload = json!({
        "data": {
            "terminalId": "term-1",
            "command": "cargo test",
            "status": "completed",
            "exitCode": 0,
            "timedOut": false,
            "modelContext": "<background_terminal_exited>\nsecret\n</background_terminal_exited>"
        }
    });
    let data = notification_wire_data(&payload);
    let update = v2_system_event_update(
        "notification:background_terminal:term-1",
        Some("turn-2"),
        "background_terminal_exited",
        "info",
        "Background terminal completed (term-1, exit 0): cargo test",
        data,
    );
    let value = serde_json::to_value(update).unwrap();
    assert_eq!(value["sessionUpdate"], "notice");
    assert_eq!(
        value["_meta"]["dwo"]["category"],
        "background_terminal_exited"
    );
    assert_eq!(value["_meta"]["dwo"]["turnId"], "turn-2");
    assert_eq!(value["_meta"]["dwo"]["data"]["terminalId"], "term-1");
    assert!(value["_meta"]["dwo"]["data"].get("modelContext").is_none());
}

#[test]
fn terminal_compaction_notifications_complete_a_waiting_prompt() {
    let completed = json!({"kind": "notification", "category": "compaction_completed"});
    assert!(matches!(
        compaction_prompt_completion(&completed),
        Some(Ok(StopReason::EndTurn))
    ));
    let cancelled = json!({"kind": "notification", "category": "compaction_cancelled"});
    assert!(matches!(
        compaction_prompt_completion(&cancelled),
        Some(Ok(StopReason::Cancelled))
    ));
    let failed = json!({
        "kind": "notification",
        "category": "compaction_failed",
        "data": {"error": "provider exploded"},
    });
    match compaction_prompt_completion(&failed) {
        Some(Err(error)) => assert_eq!(error, "provider exploded"),
        _ => panic!("compaction failure must complete the prompt with an error"),
    }
    let started = json!({"kind": "notification", "category": "compaction_started"});
    assert!(compaction_prompt_completion(&started).is_none());
}

#[test]
fn turn_scoped_compaction_notifications_do_not_complete_a_prompt() {
    // Automatic compactions run inside a turn; their notifications carry the
    // turn's id and must never resolve the running turn's prompt request.
    for category in [
        "compaction_completed",
        "compaction_cancelled",
        "compaction_failed",
    ] {
        let automatic = json!({
            "kind": "notification",
            "turn_id": "turn-auto-compaction",
            "category": category,
        });
        assert!(
            compaction_prompt_completion(&automatic).is_none(),
            "automatic {category} must not complete the turn's prompt"
        );
    }
    // Manual /compact notifications are session-level and may serialize a
    // null turn id; they still complete the waiting prompt.
    let manual = json!({
        "kind": "notification",
        "turn_id": null,
        "category": "compaction_completed",
    });
    assert!(matches!(
        compaction_prompt_completion(&manual),
        Some(Ok(StopReason::EndTurn))
    ));
}

#[test]
fn notification_metadata_survives_v1_conversion() {
    let update = SessionUpdate::AgentMessage(
        AgentMessage::new("notification-1")
            .content(vec![ContentBlock::Text(TextContent::new("Retrying."))])
            .meta(notification_meta(
                "model_retrying",
                "warning",
                json!({"retry": 1}),
            )),
    );
    let converted = frontend_v1::v2_to_v1_updates(update);
    let value = serde_json::to_value(&converted[0]).unwrap();
    assert_eq!(value["sessionUpdate"], "agent_message_chunk");
    assert_eq!(value["_meta"]["dwo"]["category"], "model_retrying");
    assert_eq!(value["_meta"]["dwo"]["data"]["retry"], 1);
}

#[test]
fn interrupted_metadata_survives_an_empty_v1_terminal_chunk() {
    let update = SessionUpdate::AgentMessage(
        AgentMessage::new("partial-1")
            .content(vec![ContentBlock::Text(TextContent::new("\u{200b}"))])
            .meta(notification_meta(
                "interrupted_attempt",
                "warning",
                json!({"errorKind": "stream_interrupted"}),
            )),
    );
    let converted = frontend_v1::v2_to_v1_updates(update);
    let value = serde_json::to_value(&converted[0]).unwrap();
    assert_eq!(value["sessionUpdate"], "agent_message_chunk");
    assert_eq!(value["content"]["text"], "\u{200b}");
    assert_eq!(value["_meta"]["dwo"]["category"], "interrupted_attempt");
}

#[test]
fn loaded_snapshot_exposes_persisted_usage() {
    let snapshot = json!({
        "usage": {
            "used": 15,
            "size": 200_000
        }
    });
    assert_eq!(snapshot_usage(&snapshot), Some((15, 200_000, None)));
}

#[test]
fn assistant_completed_replays_reasoning_and_answer() {
    let payload = json!({
        "kind": "assistant_completed",
        "content": "final answer",
        "reasoning": "reasoning summary"
    });
    assert_eq!(
        assistant_completed_text(&payload),
        (Some("reasoning summary"), Some("final answer"))
    );

    let empty = json!({"content": "", "reasoning": null});
    assert_eq!(assistant_completed_text(&empty), (None, None));
}

#[tokio::test]
async fn streamed_thought_still_receives_a_completion_snapshot() {
    let updates = capture_v2_updates(|cx| {
        send_thought_chunk(
            cx,
            "test",
            "thought-1",
            &json!({"step_id": 0, "turn_id": "turn-test"}),
            "streamed",
        );
        send_assistant_completed(
            cx,
            "test",
            &json!({
                "message_id": "answer-1",
                "thought_message_id": "thought-1",
                "content": "answer",
                "reasoning": "full reasoning",
                "tool_calls": [],
            }),
            0,
        );
    })
    .await;

    let thought = updates
        .iter()
        .find(|update| {
            update["sessionUpdate"] == "agent_thought" && update["messageId"] == "thought-1"
        })
        .expect("completion must explicitly end a streamed thought");
    assert_eq!(thought["content"][0]["text"], "full reasoning");
    assert_eq!(
        thought["_meta"]["dwo"]["stepId"], 0,
        "a completion snapshot must carry the step it closes"
    );
    let answer = updates
        .iter()
        .find(|update| update["messageId"] == "answer-1")
        .unwrap();
    assert_eq!(answer["_meta"]["dwo"]["forkable"], true);
}

#[tokio::test]
async fn step_snapshot_orders_thought_before_answer() {
    let updates = capture_v2_updates(|cx| {
        send_step_snapshot(
            cx,
            "test",
            &json!({
                "turnId": "turn-1",
                "stepId": 3,
                "messageId": "answer-1",
                "thoughtMessageId": "thought-1",
                "response": "partial answer",
                "reasoning": "still thinking",
            }),
        );
    })
    .await;

    let order: Vec<_> = updates
        .iter()
        .filter_map(|update| update["sessionUpdate"].as_str())
        .filter(|kind| matches!(*kind, "agent_thought" | "agent_message"))
        .collect();
    assert_eq!(
        order,
        ["agent_thought", "agent_message"],
        "an attached client must never receive the answer slot before the thought"
    );
    for update in &updates {
        assert_eq!(update["_meta"]["dwo"]["stepId"], 3);
        assert_eq!(update["_meta"]["dwo"]["turnId"], "turn-1");
    }
}

#[test]
fn run_task_tool_start_exposes_command_details() {
    let tool = tool_started(
        &json!({
            "call": {
                "tool_call_id": "call-1",
                "tool_name": "run_task",
                "raw_input": { "cmd": "cargo test --workspace", "summary": "Test workspace" }
            }
        }),
        0,
    );

    let json = serde_json::to_value(tool).unwrap();
    assert_eq!(json["name"], "run_task");
    assert_eq!(json["kind"], "execute");
    assert_eq!(json["rawInput"]["cmd"], "cargo test --workspace");
    assert_eq!(
        json["content"][0]["content"]["text"],
        "cargo test --workspace"
    );
}

#[test]
fn v1_tool_start_is_a_tool_call_creation_event() {
    let update = frontend_v1::v2_to_v1_tool_call_update(tool_started(
        &json!({
            "call": {
                "tool_call_id": "call-1",
                "tool_name": "run_task",
                "raw_input": { "cmd": "pwd", "summary": "Print cwd" }
            }
        }),
        0,
    ))
    .unwrap();
    let tool = v1::ToolCall::try_from(update).unwrap();
    let json = serde_json::to_value(v1::SessionUpdate::ToolCall(tool)).unwrap();
    assert_eq!(json["sessionUpdate"], "tool_call");
    assert_eq!(json["toolCallId"], "call-1");
    assert_eq!(json["name"], "run_task");
    assert_eq!(json["status"], "in_progress");
}

#[test]
fn v1_tool_update_remains_an_update_event() {
    let update = SessionUpdate::ToolCallUpdate(tool_started(
        &json!({
            "call": {
                "tool_call_id": "call-1",
                "tool_name": "run_task",
                "raw_input": { "cmd": "pwd", "summary": "Print cwd" },
                "status": "in_progress"
            }
        }),
        0,
    ));
    let updates = frontend_v1::v2_to_v1_updates(update);
    let json = serde_json::to_value(&updates[0]).unwrap();
    assert_eq!(json["sessionUpdate"], "tool_call_update");
    assert_eq!(json["toolCallId"], "call-1");
    assert_eq!(json["status"], "in_progress");
}

#[test]
fn run_task_tool_completion_exposes_output_details() {
    let update = tool_completed(
        &json!({
            "result": {
                "tool_call_id": "call-1",
                "tool_name": "run_task",
                "output": {
                    "status": "success",
                    "output": "test result: ok"
                }
            }
        }),
        0,
    );

    let json = serde_json::to_value(update).unwrap();
    assert_eq!(json["name"], "run_task");
    assert_eq!(json["status"], "completed");
    assert_eq!(json["rawOutput"]["output"], "test result: ok");
    assert_eq!(json["content"][0]["content"]["text"], "test result: ok");
}

#[test]
fn file_edit_uses_generic_tool_card_with_raw_input() {
    let tool = tool_started(
        &json!({
            "call": {
                "tool_call_id": "call-2",
                "tool_name": "file_edit",
                "raw_input": { "patch": "*** Begin Patch\n*** End Patch" }
            }
        }),
        0,
    );

    let json = serde_json::to_value(tool).unwrap();
    assert_eq!(json["name"], "file_edit");
    assert_eq!(json["kind"], "edit");
    assert_eq!(json["rawInput"]["patch"], "*** Begin Patch\n*** End Patch");
}

#[test]
fn user_message_meta_keeps_a_session_relay_flat() {
    let source = json!("session");
    let relay = json!({"session_id": "session-child", "kind": "result"});
    let meta = user_message_meta(Some(&source), Some(&relay), Some("turn-1"), Some(2));

    assert_eq!(meta["dwo"]["source"], "session");
    assert_eq!(meta["dwo"]["relay"], relay);
    assert_eq!(meta["dwo"]["turnId"], "turn-1");
    assert_eq!(meta["dwo"]["beforeStep"], 2);
}

#[tokio::test]
async fn v2_relayed_messages_use_native_session_message_and_subagents_announce_before_reference() {
    let updates = capture_v2_updates(|cx| {
        send_tool_started(
            cx,
            "session-parent",
            &json!({
                "turn_id": "turn-1",
                "call": {
                    "tool_call_id": "sub-1",
                    "tool_name": "run_subagent",
                    "raw_input": {"title": "Researcher", "prompt": "inspect code"}
                }
            }),
            0,
        );
        send_tool_completed(
            cx,
            "session-parent",
            &json!({
                "turn_id": "turn-1",
                "result": {
                    "tool_call_id": "sub-1",
                    "tool_name": "run_subagent",
                    "output": {
                        "tool": "run_subagent",
                        "agent_id": "session-child",
                        "title": "Researcher",
                        "status": "completed",
                        "answer": "all good"
                    }
                }
            }),
            0,
        );
        send_user_message(
            cx,
            "session-parent",
            "relay-msg-1",
            &json!("Here is my report"),
            Some(&json!("session")),
            Some(&json!({"session_id": "session-child", "title": "Researcher", "kind": "result"})),
            Some("turn-1"),
            Some(1),
        );
        send_notification(
            cx,
            "session-parent",
            &json!({
                "message_id": "cmp-msg-1",
                "turn_id": "turn-1",
                "category": "compaction_started",
                "level": "info",
                "text": "Compacting context...",
                "data": {"compactionId": "cmp-1"}
            }),
        );
        send_notification(
            cx,
            "session-parent",
            &json!({
                "message_id": "cmp-msg-2",
                "turn_id": "turn-1",
                "category": "compaction_completed",
                "level": "success",
                "text": "Context compacted.",
                "data": {"compactionId": "cmp-1", "summary": "Retained summary"}
            }),
        );
    })
    .await;

    let subagent_idx = updates
        .iter()
        .position(|u| u["sessionUpdate"] == "subagent_update" && u["sessionId"] == "session-child")
        .expect("subagent_update must announce child session");
    let ref_idx = updates
        .iter()
        .position(|u| {
            u["sessionUpdate"] == "tool_call_content_chunk"
                && u["content"]["type"] == "session"
                && u["content"]["sessionId"] == "session-child"
        })
        .expect("run_subagent must attach session reference");
    assert!(
        subagent_idx < ref_idx,
        "subagent_update must precede ToolCallContent::Session reference"
    );
    assert_eq!(updates[subagent_idx]["title"], "Researcher");
    assert_eq!(updates[subagent_idx]["state"]["state"], "idle");
    assert_eq!(updates[subagent_idx]["state"]["stopReason"], "end_turn");

    let session_msg = updates
        .iter()
        .find(|u| u["sessionUpdate"] == "session_message")
        .expect("session relay must emit native session_message");
    assert_eq!(session_msg["messageId"], "relay-msg-1");
    assert_eq!(session_msg["senderSessionId"], "session-child");
    assert_eq!(session_msg["recipientSessionId"], "session-parent");
    assert_eq!(session_msg["content"][0]["text"], "Here is my report");
    assert_eq!(session_msg["_meta"]["dwo"]["beforeStep"], 1);

    let compactions: Vec<_> = updates
        .iter()
        .filter(|u| u["sessionUpdate"] == "compaction_update")
        .collect();
    assert_eq!(compactions.len(), 2);
    assert_eq!(compactions[0]["compactionId"], "cmp-1");
    assert_eq!(compactions[0]["status"], "in_progress");
    assert_eq!(compactions[1]["compactionId"], "cmp-1");
    assert_eq!(compactions[1]["status"], "completed");
    assert_eq!(compactions[1]["summary"][0]["text"], "Retained summary");
    assert!(
        !updates.iter().any(|u| u["sessionUpdate"] == "agent_message"
            && u["messageId"]
                .as_str()
                .is_some_and(|id| id.starts_with("cmp-msg"))),
        "v2 compactions and notices must not double-emit fallback agent_message"
    );
}

#[tokio::test]
async fn v2_terminal_opened_and_snapshot_replay_preserve_summary_meta() {
    let live = capture_v2_updates(|cx| {
        send_terminal_opened(
            cx,
            "session-1",
            &json!({
                "tool_call_id": "call-1",
                "terminal_id": "term-1",
                "summary": "Run cargo test",
                "command": "cargo test --workspace",
                "cwd": "/tmp",
            }),
        );
    })
    .await;
    let opened = live
        .iter()
        .find(|u| u["sessionUpdate"] == "terminal_update" && u["terminalId"] == "term-1")
        .expect("terminal_update must be emitted");
    assert_eq!(opened["_meta"]["dwo"]["summary"], "Run cargo test");

    let replayed = capture_v2_updates(|cx| {
        replay_snapshot(
            cx,
            "session-1",
            &json!({
                "snapshot": {
                    "seq": 2,
                    "phase": "idle",
                    "record": {},
                    "live_terminal_ids": ["term-live"],
                    "terminal_views": [
                        {
                            "terminal_id": "term-live",
                            "tool_call_id": "call-live",
                            "summary": "Watch backend server",
                            "command": "cargo run",
                            "cwd": "/tmp",
                            "output": "",
                            "dropped_bytes": 0,
                            "status": "running",
                            "exit_code": null
                        }
                    ],
                    "transcript": [
                        {
                            "seq": 1,
                            "payload": {
                                "kind": "terminal_opened",
                                "turn_id": "turn-1",
                                "tool_call_id": "call-old",
                                "terminal_id": "term-old",
                                "summary": "Inspect workspace files",
                                "command": "ls -la",
                                "cwd": "/tmp"
                            }
                        }
                    ]
                }
            }),
        );
    })
    .await;

    let live_view = replayed
        .iter()
        .find(|u| u["sessionUpdate"] == "terminal_update" && u["terminalId"] == "term-live")
        .expect("retained terminal view must replay");
    assert_eq!(live_view["_meta"]["dwo"]["summary"], "Watch backend server");

    let transcript_view = replayed
        .iter()
        .find(|u| {
            u["sessionUpdate"] == "terminal_update"
                && u["terminalId"] == "term-old"
                && u.get("command").is_some()
        })
        .expect("transcript fallback terminal must replay");
    assert_eq!(
        transcript_view["_meta"]["dwo"]["summary"],
        "Inspect workspace files"
    );
}

async fn capture_v2_updates_async<F, Fut>(emit: F) -> Vec<Value>
where
    F: FnOnce(AcpConnection) -> Fut + Send + Sync + 'static,
    Fut: std::future::Future<Output = ()> + Send + 'static,
{
    let (mut input, agent_input) = tokio::io::duplex(65536);
    let (agent_output, output) = tokio::io::duplex(65536);
    let eof = CancellationToken::new();
    let transport = ByteStreams::new(
        agent_output.compat_write(),
        EofReader::new(agent_input, eof.clone()).compat(),
    );
    let emit = Arc::new(tokio::sync::Mutex::new(Some(emit)));
    let agent = Agent.v2().on_receive_request(
        async move |request: InitializeRequest,
                    responder: Responder<InitializeResponse>,
                    cx: ConnectionTo<Client>| {
            responder.respond(InitializeResponse::new(
                request.protocol_version,
                Implementation::new("test", "1"),
            ))?;
            let raw = cx.into_raw();
            let acp_cx = AcpConnection {
                protocol: AcpProtocol::V2,
                inner: raw.clone(),
                state: Default::default(),
            };
            let emit = emit.clone();
            raw.spawn(async move {
                if let Some(f) = emit.lock().await.take() {
                    f(acp_cx.clone()).await;
                }
                send_update(
                    &acp_cx,
                    "test",
                    SessionUpdate::AgentMessage(AgentMessage::new("test-done")),
                );
                Ok(())
            })?;
            Ok(())
        },
        on_receive_request!(),
    );
    let task = tokio::spawn(connect_until_eof(agent, transport, eof));
    input.write_all(b"{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":2,\"info\":{\"name\":\"test\",\"version\":\"1\"},\"capabilities\":{}}}\n").await.unwrap();
    let mut output = BufReader::new(output);
    let updates = tokio::time::timeout(Duration::from_secs(5), async {
        let mut updates = Vec::new();
        loop {
            let mut line = String::new();
            assert_ne!(output.read_line(&mut line).await.unwrap(), 0);
            let value: Value = serde_json::from_str(&line).unwrap();
            assert!(value.get("error").is_none(), "{value}");
            if value["method"] != "session/update" {
                continue;
            }
            let update = value["params"]["update"].clone();
            if update["messageId"] == "test-done" {
                break updates;
            }
            updates.push(update);
        }
    })
    .await
    .unwrap();
    drop(input);
    tokio::time::timeout(Duration::from_secs(5), task)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    updates
}

#[tokio::test]
async fn replay_since_cursor_delivers_only_missed_events_and_resets_single_turn_on_rewind() {
    let root = tempfile::tempdir().unwrap();
    std::fs::create_dir_all(root.path().join(".agents")).unwrap();
    std::fs::write(root.path().join(".agents/SYSTEM.md"), "Test agent").unwrap();
    write_test_deepseek_catalog(root.path(), None, None);
    let profile = root.path().join("profile.yaml");
    std::fs::write(
        &profile,
        "policyMode: full_access\nmodel:\n  default:\n    model: deepseek/deepseek-v4-pro\n",
    )
    .unwrap();

    let session_id = dwo_agent_service::SessionId::new();
    let sid = session_id.as_str().to_string();
    let t1 = dwo_agent_service::TurnId::new();
    let t2 = dwo_agent_service::TurnId::new();

    let (seq_after_t1, seq_after_t2) = {
        std::fs::create_dir_all(root.path().join("data")).unwrap();
        let repo = dwo_agent_service::SqliteSessionRepository::new_at(
            &root.path().join("data/dwo.sqlite3"),
        )
        .await
        .unwrap();
        let record = dwo_agent_service::SessionRecord::new(
            session_id.clone(),
            "Incremental test".into(),
            dwo_agent_service::SessionWorkspace::External {
                pwd: root.path().into(),
            },
            root.path().into(),
            dwo_tools::SessionMode::FullAccess,
            dwo_agent_service::SessionLlmSettings::default(),
        );
        repo.save(&record).await.unwrap();
        let s1 = repo
            .append_events(
                &session_id,
                &[
                    dwo_agent_service::ClientTranscriptEvent::new(
                        dwo_agent_service::SessionEventPayload::UserPromptSubmitted {
                            message_id: dwo_agent_service::MessageId::parse("u-1").unwrap(),
                            turn_id: t1.clone(),
                            origin: dwo_agent_service::EndpointId::new(),
                            content: dwo_agent_service::MessageContent::text("turn 1 prompt"),
                            source: None,
                            relay: None,
                            before_step: Some(0),
                        },
                    ),
                    dwo_agent_service::ClientTranscriptEvent::new(
                        dwo_agent_service::SessionEventPayload::AssistantCompleted {
                            message_id: dwo_agent_service::MessageId::parse("a-1").unwrap(),
                            thought_message_id: dwo_agent_service::MessageId::parse("th-1")
                                .unwrap(),
                            turn_id: t1.clone(),
                            content: "turn 1 answer".to_string(),
                            reasoning: None,
                            tool_calls: Vec::new(),
                            step_id: Some(0),
                        },
                    ),
                    dwo_agent_service::ClientTranscriptEvent::new(
                        dwo_agent_service::SessionEventPayload::TurnCompleted {
                            turn_id: t1.clone(),
                        },
                    ),
                ],
            )
            .await
            .unwrap();
        let s2 = repo
            .append_events(
                &session_id,
                &[
                    dwo_agent_service::ClientTranscriptEvent::new(
                        dwo_agent_service::SessionEventPayload::UserPromptSubmitted {
                            message_id: dwo_agent_service::MessageId::parse("u-2").unwrap(),
                            turn_id: t2.clone(),
                            origin: dwo_agent_service::EndpointId::new(),
                            content: dwo_agent_service::MessageContent::text("turn 2 prompt"),
                            source: None,
                            relay: None,
                            before_step: Some(0),
                        },
                    ),
                    dwo_agent_service::ClientTranscriptEvent::new(
                        dwo_agent_service::SessionEventPayload::AssistantCompleted {
                            message_id: dwo_agent_service::MessageId::parse("a-2").unwrap(),
                            thought_message_id: dwo_agent_service::MessageId::parse("th-2")
                                .unwrap(),
                            turn_id: t2.clone(),
                            content: "turn 2 answer".to_string(),
                            reasoning: None,
                            tool_calls: Vec::new(),
                            step_id: Some(0),
                        },
                    ),
                    dwo_agent_service::ClientTranscriptEvent::new(
                        dwo_agent_service::SessionEventPayload::TurnCompleted {
                            turn_id: t2.clone(),
                        },
                    ),
                ],
            )
            .await
            .unwrap();
        (s1, s2)
    };

    let host = Host::build(&profile, dwo_channel_api::noop_factory())
        .await
        .unwrap();
    let runtime = AcpRuntime::new(connect_host(host.clone(), None));
    let snapshot_val = runtime
        .request(
            "session.turn.list",
            json!({ "sessionId": &sid, "turns": 3 }),
        )
        .await
        .unwrap();
    assert_eq!(snapshot_val["seq"].as_u64(), Some(seq_after_t2));

    // 1. Idle catch-up (`since_seq == seq_after_t2`): 0 message frames re-sent!
    let r1 = runtime.clone();
    let s1 = snapshot_val.clone();
    let sid1 = sid.clone();
    let t2_str = t2.as_str().to_string();
    let idle_updates = capture_v2_updates_async(move |cx| async move {
        replay_since_cursor(&r1, &cx, &sid1, &s1, seq_after_t2, Some(&t2_str)).await;
    })
    .await;
    assert!(
        !idle_updates
            .iter()
            .any(|u| u["sessionUpdate"] == "user_message" || u["sessionUpdate"] == "agent_message"),
        "caught-up reconnect must send zero transcript message frames"
    );

    // 2. Missed t2 (`since_seq == seq_after_t1`): sends ONLY t2, never t1!
    let r2 = runtime.clone();
    let s2 = snapshot_val.clone();
    let sid2 = sid.clone();
    let t1_str = t1.as_str().to_string();
    let delta_updates = capture_v2_updates_async(move |cx| async move {
        replay_since_cursor(&r2, &cx, &sid2, &s2, seq_after_t1, Some(&t1_str)).await;
    })
    .await;
    assert!(delta_updates.iter().any(|u| u["messageId"] == "u-2"));
    assert!(delta_updates.iter().any(|u| u["messageId"] == "a-2"));
    assert!(!delta_updates.iter().any(|u| u["messageId"] == "u-1"));
    assert!(!delta_updates.iter().any(|u| u["messageId"] == "a-1"));
    assert!(
        !delta_updates
            .iter()
            .any(|u| u["_meta"]["dwo"]["resetSession"] == true)
    );

    // 3. Rewound/missing anchor: emits `resetSession: true` and replays ONLY the latest 1 turn (`t2`).
    let r3 = runtime.clone();
    let s3 = snapshot_val.clone();
    let sid3 = sid.clone();
    let reset_updates = capture_v2_updates_async(move |cx| async move {
        replay_since_cursor(&r3, &cx, &sid3, &s3, seq_after_t1, Some("turn-rewound")).await;
    })
    .await;
    assert!(
        reset_updates
            .iter()
            .any(|u| u["sessionUpdate"] == "session_info_update"
                && u["_meta"]["dwo"]["resetSession"] == true)
    );
    assert!(reset_updates.iter().any(|u| u["messageId"] == "a-2"));
    assert!(
        !reset_updates.iter().any(|u| u["messageId"] == "a-1"),
        "fallback reset must replay only the latest 1 turn"
    );

    host.shutdown().await;
}
