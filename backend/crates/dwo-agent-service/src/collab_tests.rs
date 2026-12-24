use std::time::Duration;

use dwo_context::{ContextMessages, MessageContent};
use dwo_model_client::ModelReply;
use dwo_tools::SessionMode;
use serde_json::{Value, json};
use tokio::sync::mpsc;

use crate::test_support::{
    RecordedRequest, next_request as next_req, test_service_with_channel_model, wait_turn_completed,
};
use crate::{
    EndpointId, NewSession, QuestionnaireReply, SessionId, SessionLlmSettings, SessionService,
    SessionWorkspace,
};

fn reply_text(text: &str) -> ModelReply {
    serde_json::from_value(json!({
        "content": text,
        "finish_reason": "stop",
        "tool_calls": [],
        "usage": {"input_tokens": 1, "output_tokens": 1, "total_tokens": 2}
    }))
    .unwrap()
}

fn reply_tools(calls: Vec<Value>) -> ModelReply {
    serde_json::from_value(json!({
        "content": "",
        "finish_reason": "tool_calls",
        "tool_calls": calls,
        "usage": {"input_tokens": 1, "output_tokens": 1, "total_tokens": 2}
    }))
    .unwrap()
}

fn messages_text(messages: &ContextMessages) -> String {
    (0..messages.len())
        .filter_map(|i| messages.read(i).ok())
        .map(|m| m.content.to_string())
        .collect::<Vec<_>>()
        .join("\n---\n")
}

async fn setup_service() -> (
    tempfile::TempDir,
    SessionService,
    mpsc::UnboundedReceiver<RecordedRequest>,
) {
    let (root, _repo, service, rx) = test_service_with_channel_model().await;
    (root, service, rx)
}

async fn create_root(service: &SessionService, cwd: std::path::PathBuf, title: &str) -> SessionId {
    service
        .create(NewSession {
            title: Some(title.to_string()),
            workspace: Some(SessionWorkspace::External { pwd: cwd.clone() }),
            cwd: Some(cwd),
            mode: Some(SessionMode::FullAccess),
            llm: Some(SessionLlmSettings::new("test", None)),
            ..Default::default()
        })
        .await
        .unwrap()
}

#[tokio::test]
async fn btw_uses_context_without_creating_turns_and_cancels_independently() {
    let (root, service, mut requests) = setup_service().await;
    let id = create_root(&service, root.path().to_owned(), "parent").await;
    let ask = |request: &str, selection, events| {
        let svc = service.clone();
        let owner = id.clone();
        let request = request.to_string();
        tokio::spawn(async move {
            svc.ask_btw(
                &owner,
                crate::BtwQuestion {
                    request,
                    context: "parent excerpt".into(),
                    history: vec![("earlier".into(), "side answer".into())],
                    question: "explain".into(),
                    selection,
                },
                events,
            )
            .await
        })
    };
    let (tx, mut rx) = mpsc::channel(2);
    let first = ask("one", None, Some(tx));
    let a = next_req(&mut requests).await;
    assert_eq!(a.selection.model, "test");
    assert!(a.tool_names.is_empty());
    let text = messages_text(&a.messages);
    assert!(text.contains("parent excerpt") && text.contains("side answer"));
    let delta = crate::ModelStreamEvent::TextDelta("半句".into());
    a.events
        .as_ref()
        .unwrap()
        .upgrade()
        .unwrap()
        .send(delta.clone())
        .await
        .unwrap();
    assert_eq!(rx.recv().await, Some(delta));
    assert!(!first.is_finished());
    let second = ask(
        "two",
        Some(crate::ModelSelection {
            model: "side".into(),
            reasoning: Some("high".into()),
        }),
        None,
    );
    let b = next_req(&mut requests).await;
    assert!(b.events.is_none());
    assert_eq!(b.selection.model, "side");
    assert_eq!(b.selection.reasoning.as_deref(), Some("high"));
    assert!(b.tool_names.is_empty());
    service.cancel_btw(&id, "one".into());
    assert!(first.await.unwrap().is_err());
    assert!(a.respond.is_closed());
    assert!(rx.recv().await.is_none());
    b.respond.send(reply_text("temporary")).unwrap();
    assert_eq!(second.await.unwrap().unwrap(), "temporary");
    let status = service.status(&id).await.unwrap();
    assert_eq!(status.record.llm.model, "test");
    assert_eq!(status.record.llm.reasoning, None);
    assert!(status.active_turn_id.is_none());
    assert!(status.last_turn_status.is_none());
    assert!(status.last_answer.is_none());
}

#[tokio::test]
async fn subagent_fresh_fork_readonly_manage_and_background_completion() {
    let (root, service, mut reqs) = setup_service().await;
    let parent = create_root(&service, root.path().to_path_buf(), "Parent").await;
    let mut parent_events = service.watch(&parent).await.unwrap().events;

    service
        .prompt(&parent, EndpointId::new(), MessageContent::text("start"))
        .await
        .unwrap();

    // 1. Parent spawns a forked readonly subagent while parent turn is running.
    let p_req1 = next_req(&mut reqs).await;
    assert_eq!(p_req1.tool_names.len(), 10);
    assert!(!p_req1.tool_names.iter().any(|name| name == "questionnaire"));
    assert_eq!(p_req1.cache_key.as_deref(), Some(parent.as_str()));
    p_req1
        .respond
        .send(reply_tools(vec![json!({
            "id": "sub-1",
            "name": "run_subagent",
            "arguments": {
                "prompt": "inspect code",
                "title": "RO Fork",
                "fork": true,
                "readonly": true,
                "wait_sec": 10
            }
        })]))
        .unwrap();

    // Child receives request: verify 4 readonly schemas + inherited parent cache_key!
    let c_req1 = next_req(&mut reqs).await;
    assert_eq!(
        c_req1.tool_names,
        vec!["run_task", "manage_task", "read_file", "rest"]
    );
    assert_eq!(
        c_req1.cache_key.as_deref(),
        Some(parent.as_str()),
        "forked subagent must inherit parent's prompt cache key before compaction"
    );
    c_req1.respond.send(reply_text("found 3 issues")).unwrap();

    // Parent gets tool result with child's final answer directly!
    let p_req2 = next_req(&mut reqs).await;
    let text = messages_text(&p_req2.messages);
    assert!(
        text.contains("found 3 issues"),
        "parent missing answer: {text}"
    );
    assert!(text.contains("status=completed"), "{text}");

    // 2. Parent lists subagents, starts a background subagent (wait_sec=0), and finishes turn.
    p_req2
        .respond
        .send(reply_tools(vec![
            json!({
                "id": "list-1",
                "name": "manage_subagent",
                "arguments": {"action": "list"}
            }),
            json!({
                "id": "sub-bg",
                "name": "run_subagent",
                "arguments": {
                    "prompt": "bg job",
                    "title": "BG Worker",
                    "wait_sec": 0
                }
            }),
        ]))
        .unwrap();

    // Hold BG Worker's request until parent finishes its turn so completion pushes <subagent_completed>.
    let mut bg_req = None;
    let mut p_req3 = None;
    for _ in 0..2 {
        let req = next_req(&mut reqs).await;
        if req.tool_names.iter().any(|name| name == "run_subagent") {
            p_req3 = Some(req);
        } else {
            bg_req = Some(req);
        }
    }
    let p_req3 = p_req3.unwrap();
    let bg_req = bg_req.unwrap();
    let p3_text = messages_text(&p_req3.messages);
    assert!(
        p3_text.contains("RO Fork"),
        "list should include RO Fork: {p3_text}"
    );
    assert!(
        p3_text.contains("status=running"),
        "wait_sec=0 should return running immediately: {p3_text}"
    );
    p_req3.respond.send(reply_text("parent paused")).unwrap();
    wait_turn_completed(&mut parent_events).await;

    // Now BG Worker finishes in the background -> parent wakes with <subagent_completed>!
    bg_req.respond.send(reply_text("bg work done")).unwrap();
    let p_bg_wake = next_req(&mut reqs).await;
    let wake_text = messages_text(&p_bg_wake.messages);
    assert!(
        wake_text.contains("<subagent_completed>") && wake_text.contains("bg work done"),
        "parent should receive <subagent_completed>: {wake_text}"
    );

    // 3. Parent closes the BG Worker via manage_subagent(close).
    let children = service.list_direct_subagents(&parent).await.unwrap();
    assert_eq!(children.len(), 2);
    let bg_id = children
        .iter()
        .find(|c| c.title == "BG Worker")
        .unwrap()
        .id
        .clone();
    // 收到行：完成回传是带 relay 元数据的会话消息（kind=result + 子会话设置）。
    let view = service.view(&parent, 1).await.unwrap();
    let relayed = view
        .transcript
        .iter()
        .filter_map(|event| match &event.payload {
            crate::SessionEventPayload::UserPromptSubmitted {
                content,
                relay: Some(relay),
                ..
            } if content
                .as_text()
                .is_some_and(|text| text.contains("bg work done")) =>
            {
                Some(relay)
            }
            _ => None,
        })
        .last()
        .expect("bg completion should arrive as a relayed session message");
    assert_eq!(relayed.kind, crate::SessionRelayKind::Result);
    assert_eq!(relayed.session_id, bg_id);
    assert_eq!(relayed.title.as_deref(), Some("BG Worker"));
    assert!(
        relayed.model.is_some(),
        "relay should carry the child model"
    );
    p_bg_wake
        .respond
        .send(reply_tools(vec![json!({
            "id": "close-1",
            "name": "manage_subagent",
            "arguments": {"action": "close", "agent_id": bg_id.as_str()}
        })]))
        .unwrap();
    let p_after_close = next_req(&mut reqs).await;
    assert!(messages_text(&p_after_close.messages).contains("closed"));
    p_after_close.respond.send(reply_text("all done")).unwrap();
    wait_turn_completed(&mut parent_events).await;
    service.shutdown().await;
}

#[tokio::test]
async fn persistent_switch_survives_reload_and_moves_into_system_on_compaction() {
    use crate::{SessionConfigUpdate, SessionEventPayload};
    use dwo_context::MessageKind;

    let (root, service, mut requests) = setup_service().await;
    let id = create_root(&service, root.path().to_path_buf(), "Persistent").await;
    let mut events = service.watch(&id).await.unwrap().events;
    let send = |text| service.prompt(&id, EndpointId::new(), MessageContent::text(text));
    send("first").await.unwrap();
    let first = next_req(&mut requests).await;
    let prefix = first.messages.materialize().unwrap();
    assert!(!messages_text(&first.messages).contains("<persistent_mode>"));
    assert!(first.tool_names.iter().any(|name| name == "rest"));
    assert!(
        !first
            .tool_names
            .iter()
            .any(|name| name == "wait" || name == "clock")
    );
    service
        .set_config(&id, SessionConfigUpdate::Persistent(true))
        .await
        .unwrap();
    first
        .respond
        .send(reply_tools(vec![json!({
            "id":"rest-1", "name":"rest", "arguments":{"seconds":1}
        })]))
        .unwrap();
    let on = next_req(&mut requests).await;
    let messages = on.messages.materialize().unwrap();
    assert!(messages.starts_with(&prefix));
    assert_eq!(on.selection.model, first.selection.model);
    assert_eq!(on.selection.reasoning, first.selection.reasoning);
    assert_eq!(on.cache_key, first.cache_key);
    assert!(
        messages
            .iter()
            .any(|m| m.kind == MessageKind::PersistentMode(true))
    );
    let text = messages_text(&on.messages);
    assert!(text.contains("<persistent_budget>"));
    assert!(text.contains("current_time="));
    assert!(!text.contains("<current_time_reminder>"));
    on.respond.send(reply_text("done")).unwrap();
    wait_turn_completed(&mut events).await;
    drop(events);
    service.unload(&id).await.unwrap();

    let mut events = service.watch(&id).await.unwrap().events;
    send("second").await.unwrap();
    let reloaded = next_req(&mut requests).await;
    assert!(
        !reloaded
            .messages
            .read(0)
            .unwrap()
            .content
            .to_string()
            .contains("<persistent_mode>")
    );
    assert_eq!(
        messages_text(&reloaded.messages)
            .matches("<persistent_mode>")
            .count(),
        1
    );
    reloaded.respond.send(reply_text("verified")).unwrap();
    wait_turn_completed(&mut events).await;

    service.compact(&id, EndpointId::new()).await.unwrap();
    tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            if let SessionEventPayload::Notification { category, data, .. } =
                &events.recv().await.unwrap().payload
                && category == "compaction_completed"
            {
                assert_eq!(data["compacted"], true);
                break;
            }
        }
    })
    .await
    .unwrap();
    let snapshot = service.snapshot(&id).await.unwrap();
    let context = &snapshot.record.context;
    assert!(context.persistent_prefix());
    assert!(context.system_prompt.content.contains("<persistent_mode>"));
    assert!(
        context
            .messages
            .entries()
            .iter()
            .all(|e| !e.descriptor.kind.is_persistent_control())
    );
    assert!(snapshot.record.info.persistent);
    assert_eq!(snapshot.record.info.mode, SessionMode::FullAccess);

    // Disabling keeps the cached prefix and explicitly retires old guidance.
    service
        .set_config(&id, SessionConfigUpdate::Persistent(false))
        .await
        .unwrap();
    send("third").await.unwrap();
    let off = next_req(&mut requests).await;
    let messages = off.messages.materialize().unwrap();
    assert!(
        messages[0]
            .content
            .to_string()
            .contains("<persistent_mode>")
    );
    assert!(
        messages
            .iter()
            .any(|m| m.kind == MessageKind::PersistentMode(false))
    );
    assert!(
        messages
            .iter()
            .all(|m| m.kind != MessageKind::PersistentTime)
    );
    off.respond.send(reply_text("ordinary")).unwrap();
    wait_turn_completed(&mut events).await;
    service.shutdown().await;
}

#[tokio::test]
async fn persistent_resume_after_unload_keeps_the_turn_budget_and_reminder_interval() {
    use crate::{SessionConfigUpdate, SessionEventPayload};

    let (root, service, mut requests) = setup_service().await;
    let id = create_root(&service, root.path().to_path_buf(), "Resume").await;
    service
        .set_config(&id, SessionConfigUpdate::Persistent(true))
        .await
        .unwrap();
    let mut events = service.watch(&id).await.unwrap().events;
    let accepted = service
        .prompt(&id, EndpointId::new(), MessageContent::text("verify"))
        .await
        .unwrap();
    let first = next_req(&mut requests).await;
    let timing = service
        .snapshot(&id)
        .await
        .unwrap()
        .record
        .context
        .persistent_timing
        .unwrap();
    service
        .cancel(&id, Some(accepted.turn_id.clone()))
        .await
        .unwrap();
    tokio::time::timeout(Duration::from_secs(10), async {
        while !matches!(
            &events.recv().await.unwrap().payload,
            SessionEventPayload::TurnCancelled { .. }
        ) {}
    })
    .await
    .unwrap();
    drop(events);
    service.unload(&id).await.unwrap();

    let mut events = service.watch(&id).await.unwrap().events;
    let (status, resumed_id) = service.resume_contact(&id, None).await.unwrap();
    assert_eq!(status, "resumed");
    assert_eq!(resumed_id, Some(accepted.turn_id));
    let resumed = next_req(&mut requests).await;
    let live = service.snapshot(&id).await.unwrap().record;
    assert_eq!(live.info.turn_count, 1);
    assert_eq!(live.context.persistent_timing.as_ref(), Some(&timing));
    for marker in ["<persistent_budget>", "<current_time_reminder>"] {
        assert_eq!(messages_text(&first.messages).matches(marker).count(), 1);
        assert_eq!(messages_text(&resumed.messages).matches(marker).count(), 1);
    }
    resumed.respond.send(reply_text("verified")).unwrap();
    wait_turn_completed(&mut events).await;
    service.shutdown().await;
}

#[tokio::test]
async fn persistent_is_inherited_only_by_user_forks_and_never_copies_the_old_budget() {
    use crate::SessionConfigUpdate;

    let (root, service, mut requests) = setup_service().await;
    let id = create_root(&service, root.path().to_path_buf(), "Original").await;
    let mut events = service.watch(&id).await.unwrap().events;
    service
        .set_config(&id, SessionConfigUpdate::Persistent(true))
        .await
        .unwrap();
    service
        .prompt(&id, EndpointId::new(), MessageContent::text("original"))
        .await
        .unwrap();
    let original = next_req(&mut requests).await;
    assert!(
        original
            .messages
            .read(0)
            .unwrap()
            .content
            .to_string()
            .contains("<persistent_mode>")
    );
    assert_eq!(
        messages_text(&original.messages)
            .matches("<current_time_reminder>")
            .count(),
        1
    );
    original.respond.send(reply_text("done")).unwrap();
    wait_turn_completed(&mut events).await;

    for child in [true, false] {
        let fork = service
            .create(NewSession {
                from: Some(id.clone()),
                parent_session_id: child.then(|| id.clone()),
                title: Some("Fork".into()),
                ..Default::default()
            })
            .await
            .unwrap();
        let mut events = service.watch(&fork).await.unwrap().events;
        assert_eq!(
            service.status(&fork).await.unwrap().record.info.persistent,
            !child
        );
        service
            .prompt(&fork, EndpointId::new(), MessageContent::text("follow up"))
            .await
            .unwrap();
        let req = next_req(&mut requests).await;
        let text = messages_text(&req.messages);
        assert_eq!(
            text.matches("<persistent_mode>").count(),
            usize::from(!child)
        );
        assert_eq!(
            text.matches("<persistent_budget>").count(),
            usize::from(!child)
        );
        req.respond.send(reply_text("complete")).unwrap();
        wait_turn_completed(&mut events).await;
    }
    service.shutdown().await;
}

#[tokio::test]
async fn rest_multiplexing_and_immediate_user_steer() {
    let (root, service, mut reqs) = setup_service().await;
    let parent = create_root(&service, root.path().to_path_buf(), "Waiter").await;
    let mut parent_events = service.watch(&parent).await.unwrap().events;

    service
        .prompt(
            &parent,
            EndpointId::new(),
            MessageContent::text("run waits"),
        )
        .await
        .unwrap();

    // 1. Pure timer rest(seconds=1) -> timeout
    let req1 = next_req(&mut reqs).await;
    req1.respond
        .send(reply_tools(vec![json!({
            "id": "w-timer",
            "name": "rest",
            "arguments": {"seconds": 1}
        })]))
        .unwrap();
    let req2 = next_req(&mut reqs).await;
    let t2 = messages_text(&req2.messages);
    assert!(t2.contains("wake_reason=timeout"), "{t2}");
    assert!(t2.contains("current_time="), "{t2}");

    // 2. Long rest(seconds=43200) interrupted immediately by user_steer
    req2.respond
        .send(reply_tools(vec![json!({
            "id": "w-steer",
            "name": "rest",
            "arguments": {"seconds": 43200}
        })]))
        .unwrap();
    tokio::time::sleep(Duration::from_millis(80)).await;
    let sent_at = tokio::time::Instant::now();
    service
        .prompt(
            &parent,
            EndpointId::new(),
            MessageContent::text("interrupt now"),
        )
        .await
        .unwrap();
    let req3 = next_req(&mut reqs).await;
    assert!(
        sent_at.elapsed() < Duration::from_secs(2),
        "wait should wake immediately on user_steer, elapsed={:?}",
        sent_at.elapsed()
    );
    let t3 = messages_text(&req3.messages);
    assert!(t3.contains("wake_reason=user_steer"), "{t3}");
    assert!(t3.contains("interrupt now"), "{t3}");

    req3.respond.send(reply_text("handled steer")).unwrap();
    wait_turn_completed(&mut parent_events).await;
    service.shutdown().await;
}

#[tokio::test]
async fn a2a_send_list_questionnaire_exemption_stop_hook_and_reply_wakes_wait() {
    let (root, repository, service, mut reqs) = test_service_with_channel_model().await;
    let sess_a = create_root(&service, root.path().to_path_buf(), "Session A").await;
    let sess_b = create_root(&service, root.path().to_path_buf(), "Session B").await;
    let mut header = repository.load_header(&sess_b).await.unwrap().unwrap();
    header.pending_questionnaire = Some(crate::PendingQuestionnaire {
        id: crate::QuestionnaireId::new(),
        questions: serde_json::from_value(json!([
            {"question":"Approve breaking change?", "options":["Yes", "No"]}
        ]))
        .unwrap(),
    });
    repository.save_header(&header).await.unwrap();
    let mut a_events = service.watch(&sess_a).await.unwrap().events;
    let mut b_events = service.watch(&sess_b).await.unwrap().events;

    // A starts and sends A2A request to B.
    service
        .prompt(&sess_a, EndpointId::new(), MessageContent::text("ask B"))
        .await
        .unwrap();
    let a_req1 = next_req(&mut reqs).await;
    a_req1
        .respond
        .send(reply_tools(vec![json!({
            "id": "a2a-send-1",
            "name": "a2a",
            "arguments": {"action": "send", "to": sess_b.as_str(), "message": "check api schema"}
        })]))
        .unwrap();

    // Both A (continuing after send) and B (woken by send) issue model requests.
    let mut a_req2 = None;
    let mut b_req1 = None;
    for _ in 0..2 {
        let req = next_req(&mut reqs).await;
        if req.cache_key.as_deref() == Some(sess_a.as_str()) {
            a_req2 = Some(req);
        } else {
            b_req1 = Some(req);
        }
    }
    let a_req2 = a_req2.unwrap();
    let b_req1 = b_req1.unwrap();

    let state = service.contact_state().await.unwrap();
    assert_eq!(state.rounds.len(), 1);
    let round_id = state.rounds[0].id.clone();

    // A starts waiting on round_id.
    a_req2
        .respond
        .send(reply_tools(vec![json!({
            "id": "a-wait-1",
            "name": "rest",
            "arguments": {"rounds": [round_id.clone()], "seconds": 30}
        })]))
        .unwrap();

    // The pending question came from an older host. B only calls a2a.
    b_req1
        .respond
        .send(reply_tools(vec![
            json!({"id": "b-list", "name": "a2a", "arguments": {"action": "list"}}),
        ]))
        .unwrap();

    let b_req2 = next_req(&mut reqs).await;
    let b2_text = messages_text(&b_req2.messages);
    assert!(
        b2_text.contains("check api schema") && b2_text.contains(&round_id),
        "a2a(list) must include full original message and round_id: {b2_text}"
    );
    // B ends Turn 1 while questionnaire is pending.
    b_req2.respond.send(reply_text("Waiting on human")).unwrap();
    wait_turn_completed(&mut b_events).await;

    // Verify pending_questionnaire exemption: round MUST still be open (NOT no_reply)!
    let mid_state = service.contact_state().await.unwrap();
    assert_eq!(
        mid_state.rounds[0].outcome, None,
        "TurnCompleted with pending_questionnaire must NOT close inbound A2A round as no_reply"
    );

    // Human answers B's questionnaire -> starts Turn 2 on B.
    service
        .answer_questionnaire(
            &sess_b,
            EndpointId::new(),
            None,
            QuestionnaireReply::Answers {
                answers: vec!["Yes".into()],
            },
        )
        .await
        .unwrap();

    // On Turn 2, B tries to stop without sending back to A -> 1-shot Stop-Hook triggers!
    let b_turn2_req1 = next_req(&mut reqs).await;
    b_turn2_req1
        .respond
        .send(reply_text("Forgot to call a2a send"))
        .unwrap();

    let b_turn2_hook = next_req(&mut reqs).await;
    let hook_text = messages_text(&b_turn2_hook.messages);
    assert!(
        hook_text.contains("<a2a_reply_required>")
            && hook_text.contains(sess_a.as_str())
            && hook_text.contains(&round_id),
        "1-shot Stop-Hook must remind B to send back to A: {hook_text}"
    );

    // B now calls a2a(action="send", to=A) -> automatically settles inbound round and wakes A's wait!
    b_turn2_hook
        .respond
        .send(reply_tools(vec![json!({
            "id": "b-reply",
            "name": "a2a",
            "arguments": {
                "action": "send",
                "to": sess_a.as_str(),
                "message": "api schema approved"
            }
        })]))
        .unwrap();

    let mut a_after_wait = None;
    let mut b_after_reply = None;
    for _ in 0..2 {
        let req = next_req(&mut reqs).await;
        if req.cache_key.as_deref() == Some(sess_a.as_str()) {
            a_after_wait = Some(req);
        } else {
            b_after_reply = Some(req);
        }
    }
    let a_after_wait = a_after_wait.unwrap();
    let b_after_reply = b_after_reply.unwrap();

    let a_wait_text = messages_text(&a_after_wait.messages);
    assert!(
        a_wait_text.contains("wake_reason=settled") && a_wait_text.contains("api schema approved"),
        "A's wait should settle with B's reply: {a_wait_text}"
    );

    b_after_reply.respond.send(reply_text("B done")).unwrap();
    a_after_wait.respond.send(reply_text("A done")).unwrap();
    wait_turn_completed(&mut b_events).await;
    wait_turn_completed(&mut a_events).await;

    let final_state = service.contact_state().await.unwrap();
    assert_eq!(final_state.rounds[0].outcome.as_deref(), Some("replied"));
    assert!(final_state.todo_replies(&sess_b).is_empty());
    service.shutdown().await;
}

#[tokio::test]
async fn active_siblings_rising_and_falling_edges_in_same_workspace() {
    let (root, service, mut reqs) = setup_service().await;
    let sess_a = create_root(&service, root.path().to_path_buf(), "Worker A").await;
    let sess_b = create_root(&service, root.path().to_path_buf(), "Worker B").await;
    let mut a_events = service.watch(&sess_a).await.unwrap().events;
    let mut b_events = service.watch(&sess_b).await.unwrap().events;

    // Start B first while A is idle -> no siblings yet.
    service
        .prompt(&sess_b, EndpointId::new(), MessageContent::text("step 1"))
        .await
        .unwrap();
    let b_req1 = next_req(&mut reqs).await;
    assert!(!messages_text(&b_req1.messages).contains("Worker A"));

    // Start A in the same workspace (A becomes active).
    service
        .prompt(
            &sess_a,
            EndpointId::new(),
            MessageContent::text("edit auth"),
        )
        .await
        .unwrap();
    let a_req1 = next_req(&mut reqs).await;
    // A sees B active (rising edge)!
    assert!(
        messages_text(&a_req1.messages).contains("Worker B"),
        "A should observe active sibling B on rising edge"
    );

    // B triggers a next step via a no-op tool while A is still running -> B sees A rising edge!
    b_req1
        .respond
        .send(reply_tools(vec![json!({
            "id": "b-list",
            "name": "a2a",
            "arguments": {"action": "list"}
        })]))
        .unwrap();
    let b_req2 = next_req(&mut reqs).await;
    assert!(
        messages_text(&b_req2.messages).contains("Worker A"),
        "B should observe active sibling A on rising edge"
    );

    // A finishes -> becomes idle.
    a_req1.respond.send(reply_text("A finished")).unwrap();
    wait_turn_completed(&mut a_events).await;

    // B runs one more step -> sees falling edge (A finished).
    b_req2
        .respond
        .send(reply_tools(vec![json!({
            "id": "b-list-2",
            "name": "a2a",
            "arguments": {"action": "list"}
        })]))
        .unwrap();
    let b_req3 = next_req(&mut reqs).await;
    let b3_text = messages_text(&b_req3.messages);
    assert!(
        b3_text.contains("no longer running") || b3_text.contains("finished"),
        "B should observe falling edge when sibling A finishes: {b3_text}"
    );
    b_req3.respond.send(reply_text("B finished")).unwrap();
    wait_turn_completed(&mut b_events).await;
    service.shutdown().await;
}

#[tokio::test]
async fn run_subagent_batch_spawns_in_parallel_and_supports_all_and_any_wait_modes() {
    let (root, service, mut reqs) = setup_service().await;
    let parent = create_root(&service, root.path().to_path_buf(), "Parent").await;
    let mut parent_events = service.watch(&parent).await.unwrap().events;

    service
        .prompt(&parent, EndpointId::new(), MessageContent::text("fan out"))
        .await
        .unwrap();

    // 1. Spawn 2 subagents in one batch with wait_mode="all".
    let p_req1 = next_req(&mut reqs).await;
    p_req1
        .respond
        .send(reply_tools(vec![json!({
            "id": "sub-batch-all",
            "name": "run_subagent",
            "arguments": {
                "agents": [
                    {"title": "Alpha", "prompt": "check alpha", "readonly": true},
                    {"title": "Beta", "prompt": "check beta", "readonly": true}
                ],
                "wait_sec": 10,
                "wait_mode": "all"
            }
        })]))
        .unwrap();

    // Both children must start concurrently before either replies.
    let child1 = next_req(&mut reqs).await;
    let child2 = next_req(&mut reqs).await;
    assert_eq!(child1.tool_names.len(), 4);
    assert_eq!(child2.tool_names.len(), 4);
    let c1_text = messages_text(&child1.messages);
    let (alpha_req, beta_req) = if c1_text.contains("check alpha") {
        (child1, child2)
    } else {
        (child2, child1)
    };
    alpha_req.respond.send(reply_text("alpha ok")).unwrap();
    beta_req.respond.send(reply_text("beta ok")).unwrap();

    let p_req2 = next_req(&mut reqs).await;
    let p2_text = messages_text(&p_req2.messages);
    assert!(
        p2_text.contains("Spawned 2 subagents (2 completed, 0 running, 0 failed)"),
        "{p2_text}"
    );
    assert!(p2_text.contains("alpha ok"), "{p2_text}");
    assert!(p2_text.contains("beta ok"), "{p2_text}");

    // 2. Spawn 2 subagents with wait_mode="any": fast one settles, slow one finishes in background.
    p_req2
        .respond
        .send(reply_tools(vec![json!({
            "id": "sub-batch-any",
            "name": "run_subagent",
            "arguments": {
                "agents": [
                    {"title": "Fast", "prompt": "fast task", "readonly": true},
                    {"title": "Slow", "prompt": "slow task", "readonly": true}
                ],
                "wait_sec": 10,
                "wait_mode": "any"
            }
        })]))
        .unwrap();

    let c3 = next_req(&mut reqs).await;
    let c4 = next_req(&mut reqs).await;
    let (fast_req, slow_req) = if messages_text(&c3.messages).contains("fast task") {
        (c3, c4)
    } else {
        (c4, c3)
    };
    fast_req.respond.send(reply_text("fast done")).unwrap();

    let p_req3 = next_req(&mut reqs).await;
    let p3_text = messages_text(&p_req3.messages);
    assert!(
        p3_text.contains("Spawned 2 subagents (1 completed, 1 running, 0 failed)"),
        "{p3_text}"
    );
    assert!(p3_text.contains("fast done"), "{p3_text}");
    assert!(p3_text.contains("status=running"), "{p3_text}");
    p_req3.respond.send(reply_text("waiting on slow")).unwrap();
    wait_turn_completed(&mut parent_events).await;

    // Slow finishes in background -> parent receives <subagent_completed> for Slow only.
    slow_req.respond.send(reply_text("slow done")).unwrap();
    let p_wake = next_req(&mut reqs).await;
    let wake_text = messages_text(&p_wake.messages);
    assert!(
        wake_text.contains("<subagent_completed>") && wake_text.contains("slow done"),
        "{wake_text}"
    );
    p_wake.respond.send(reply_text("all done")).unwrap();
    wait_turn_completed(&mut parent_events).await;
    service.shutdown().await;
}
