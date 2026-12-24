use super::*;
use crate::{MessageId, SessionEvent, TerminalTurnStatus};
use tokio::sync::Semaphore;

#[tokio::test]
async fn prompt_images_are_normalized_to_webp_q90_once() {
    const PNG: &str = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==";
    let content = MessageContent::blocks(vec![ContentBlock::image("image/png", PNG)]);
    let normalized = normalize_prompt_images(content).await;
    let ContentBlock::Image {
        mime_type, meta, ..
    } = &normalized.as_blocks()[0]
    else {
        panic!("expected an image block");
    };
    assert_eq!(mime_type, "image/webp");
    assert_eq!(
        meta.as_ref()
            .and_then(|meta| meta.get("dwo"))
            .and_then(|dwo| dwo.get("image"))
            .and_then(|value| value.as_str()),
        Some("webp-q90")
    );
    let again = normalize_prompt_images(normalized.clone()).await;
    assert_eq!(again, normalized, "normalization must be idempotent");
}

#[tokio::test]
async fn malformed_prompt_images_keep_their_original_block() {
    let content = MessageContent::blocks(vec![ContentBlock::image("image/png", "not base64!!")]);
    assert_eq!(normalize_prompt_images(content.clone()).await, content);
}

#[test]
fn next_input_context_uses_only_text_and_final_assistant_answers() {
    let turn_id = TurnId::new();
    let events = vec![
        ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
            message_id: crate::MessageId::new(),
            turn_id: turn_id.clone(),
            origin: crate::EndpointId::new(),
            content: MessageContent::blocks(vec![
                ContentBlock::text("Please inspect this"),
                ContentBlock::image("image/png", "private-image-data"),
            ]),
            source: None,
            relay: None,
            before_step: None,
        }),
        ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
            message_id: crate::MessageId::new(),
            thought_message_id: crate::MessageId::new(),
            turn_id: turn_id.clone(),
            content: "tool call details".to_string(),
            reasoning: Some("hidden reasoning".to_string()),
            tool_calls: vec![crate::ActiveToolCall {
                tool_call_id: "call-1".to_string(),
                tool_name: "terminal".to_string(),
                raw_input: serde_json::json!({"command": "secret"}),
                status: "completed".to_string(),
            }],
            step_id: Some(0),
        }),
        ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
            message_id: crate::MessageId::new(),
            thought_message_id: crate::MessageId::new(),
            turn_id: turn_id.clone(),
            content: "The requested change is complete.".to_string(),
            reasoning: Some("hidden reasoning".to_string()),
            tool_calls: Vec::new(),
            step_id: Some(1),
        }),
    ];

    let messages = next_input_context(&events, &turn_id).unwrap();
    assert_eq!(messages.len(), 3);
    assert_eq!(
        messages.read(1).unwrap().content.as_text(),
        Some("Please inspect this")
    );
    assert_eq!(
        messages.read(2).unwrap().content.as_text(),
        Some("The requested change is complete.")
    );
}

#[test]
fn next_input_context_keeps_the_entire_latest_question_and_answer() {
    let earlier = TurnId::new();
    let latest = TurnId::new();
    let user = |turn_id: &TurnId, text: &str| {
        ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
            message_id: crate::MessageId::new(),
            turn_id: turn_id.clone(),
            origin: crate::EndpointId::new(),
            content: MessageContent::text(text),
            source: None,
            relay: None,
            before_step: None,
        })
    };
    let assistant = |turn_id: &TurnId, text: &str| {
        ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
            message_id: crate::MessageId::new(),
            thought_message_id: crate::MessageId::new(),
            turn_id: turn_id.clone(),
            content: text.to_string(),
            reasoning: Some("do not include reasoning".to_string()),
            tool_calls: Vec::new(),
            step_id: None,
        })
    };
    let opening = format!("{}提问结尾", "问".repeat(2_000));
    let first_steer = format!("{}第一条追问结尾", "补".repeat(2_000));
    let final_answer = format!("{}答复结尾", "答".repeat(7_000));
    let mut events = vec![
        user(&earlier, "previous question"),
        assistant(&earlier, "previous answer"),
        user(&latest, &opening),
        assistant(&latest, "intermediate answer before a steer"),
        user(&latest, &first_steer),
        user(&latest, "第二条追问"),
    ];
    assert!(next_input_context(&events, &latest).is_none());
    events.push(assistant(&latest, &final_answer));

    let messages = next_input_context(&events, &latest).unwrap();
    assert_eq!(messages.len(), 3);
    let question = messages.read(1).unwrap();
    let answer = messages.read(2).unwrap();
    let expected_question = format!("{opening}\n\n{first_steer}\n\n第二条追问");
    assert_eq!(question.content.as_text(), Some(expected_question.as_str()));
    assert_eq!(answer.content.as_text(), Some(final_answer.as_str()));
    assert!(answer.reasoning.is_none());
    assert!(answer.tool_calls.is_empty());
}

#[test]
fn next_input_requires_the_latest_normally_completed_turn() {
    let earlier = TurnId::new();
    let latest = TurnId::new();
    let summary = |turn_id, terminal_status| SessionTurnSummary {
        turn_id,
        started_at_ms: 0,
        user_preview: None,
        answer_preview: None,
        terminal_status,
    };
    let completed = crate::TerminalTurnStatus::Completed;
    let turns = vec![summary(earlier.clone(), Some(completed))];
    assert!(is_latest_completed_turn(&turns, &earlier));
    assert!(!is_latest_completed_turn(&turns, &latest));

    let turns = vec![
        summary(earlier.clone(), Some(completed)),
        summary(latest.clone(), Some(crate::TerminalTurnStatus::Cancelled)),
    ];
    assert!(!is_latest_completed_turn(&turns, &latest));
    let turns = vec![
        summary(earlier.clone(), Some(completed)),
        summary(latest.clone(), Some(completed)),
    ];
    assert!(is_latest_completed_turn(&turns, &latest));
    assert!(!is_latest_completed_turn(&turns, &earlier));
}

#[tokio::test]
async fn hot_session_watch_keeps_the_full_turn_index_with_a_bounded_transcript() {
    let root = tempfile::tempdir().unwrap();
    let (repository, service) = crate::test_support::test_service_in(root.path()).await;
    let cwd = root.path().to_path_buf();
    service
        .model
        .replace(Arc::new(ControlledModel(Semaphore::new(0))));
    let id = service
        .create(NewSession {
            title: Some("hot history replay".into()),
            workspace: Some(SessionWorkspace::External { pwd: cwd.clone() }),
            cwd: Some(cwd),
            mode: Some(SessionMode::FullAccess),
            llm: Some(SessionLlmSettings::new("test", None)),
            ..Default::default()
        })
        .await
        .unwrap();
    let mut expected = Vec::new();
    let mut events = Vec::new();
    for index in 0..5 {
        let turn_id = TurnId::new();
        expected.push(turn_id.clone());
        events.extend([
            ClientTranscriptEvent::new(SessionEventPayload::TurnStarted {
                turn_id: turn_id.clone(),
            }),
            ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                message_id: MessageId::new(),
                turn_id: turn_id.clone(),
                origin: EndpointId::new(),
                content: format!("prompt {index}").into(),
                source: None,
                relay: None,
                before_step: Some(0),
            }),
            ClientTranscriptEvent::new(SessionEventPayload::TurnCompleted { turn_id }),
        ]);
    }
    repository.append_events(&id, &events).await.unwrap();

    // Activating the actor switches the next watch from the cold repository
    // path to the hot actor path, while the durable history remains unchanged.
    service.load(&id).await.unwrap();
    let watch = service.watch(&id).await.unwrap();
    assert!(watch.view.loaded);
    assert_eq!(
        watch
            .view
            .turns
            .iter()
            .map(|turn| turn.turn_id.clone())
            .collect::<Vec<_>>(),
        expected,
        "reopening a loaded session must retain every durable turn in the index"
    );
    let transcript_turns = watch
        .view
        .transcript
        .iter()
        .filter_map(|event| event.payload.turn_id())
        .collect::<std::collections::HashSet<_>>();
    assert_eq!(
        transcript_turns.len(),
        3,
        "the detailed transcript remains bounded to the latest three turns"
    );
    let spine_turns = watch
        .view
        .spine
        .iter()
        .filter_map(|event| event.payload.turn_id())
        .collect::<std::collections::HashSet<_>>();
    assert_eq!(spine_turns.len(), expected.len());
    service.shutdown().await;
}

#[tokio::test]
async fn cancel_compaction_with_a_stale_turn_id_allows_model_switch_and_new_prompt() {
    let root = tempfile::tempdir().unwrap();
    let (repository, service) = crate::test_support::test_service_in(root.path()).await;
    let model = Arc::new(ControlledModel(Semaphore::new(0)));
    service.model.replace(model.clone());
    let id = SessionId::new();
    let mut record = SessionRecord::new(
        id.clone(),
        "Cancel compaction".into(),
        SessionWorkspace::External {
            pwd: root.path().into(),
        },
        root.path().into(),
        SessionMode::FullAccess,
        SessionLlmSettings::new("test", None),
    );
    for index in 0..8 {
        record
            .context
            .messages
            .push(dwo_context::ContextMessage::user(format!(
                "question {index}: {}",
                "history ".repeat(4_000)
            )));
    }
    repository.save(&record).await.unwrap();
    let mut events = service.watch(&id).await.unwrap().events;

    let accepted = service
        .compact(&id, EndpointId::new())
        .await
        .expect("manual compaction starts");
    assert_eq!(
        service.status(&id).await.unwrap().phase,
        RuntimePhase::Compacting
    );
    let reopened = service.watch(&id).await.unwrap().view;
    assert_eq!(reopened.phase, RuntimePhase::Compacting);
    assert!(matches!(
        &reopened.transcript.last().unwrap().payload,
        SessionEventPayload::Notification { category, data, turn_id: None, .. }
            if category == "compaction_started" && data["compactionId"] == accepted.compaction_id
    ));
    service
        .cancel(&id, Some(TurnId::new()))
        .await
        .expect("session-level compaction cancellation ignores a stale turn id");
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            if service.status(&id).await.unwrap().phase == RuntimePhase::Idle {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
    })
    .await
    .expect("cancelled compaction returns the session to idle");
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            if let SessionEventPayload::Notification { category, .. } =
                &events.recv().await.unwrap().payload
                && category == "compaction_cancelled"
            {
                break;
            }
        }
    })
    .await
    .expect("the UI receives the authoritative compaction cancellation");
    assert!(service.watch(&id).await.unwrap().view.transcript.is_empty());

    service
        .set_config(&id, SessionConfigUpdate::Model("test-next".into()))
        .await
        .expect("another model can be selected immediately after cancellation");
    model.0.add_permits(1);
    service
        .prompt(&id, EndpointId::new(), "after cancel".into())
        .await
        .expect("a new prompt is accepted after cancellation");
    terminal(&mut events).await;
    assert_eq!(
        service.status(&id).await.unwrap().record.llm.model,
        "test-next"
    );
    service.shutdown().await;
}

struct ControlledModel(Semaphore);

#[async_trait]
impl ModelClient for ControlledModel {
    fn model_limits(&self, _: &str) -> Result<ModelLimits, ModelClientError> {
        Ok(ModelLimits {
            context_window_tokens: 1_000_000,
            max_output_tokens: 1000,
            max_input_tokens: 999_000,
            compact_trigger_tokens: 900_000,
            compact_soft_trigger_tokens: None,
        })
    }

    async fn request(
        &self,
        _: ModelSelection,
        _: &dwo_context::ContextMessages,
        _: Option<&[serde_json::Value]>,
        _: Option<mpsc::Sender<ModelStreamEvent>>,
        cancellation: CancellationToken,
    ) -> Result<ModelReply, ModelClientError> {
        tokio::select! {
            permit = self.0.acquire() => { permit.unwrap().forget(); }
            _ = cancellation.cancelled() => return Err(ModelClientError::Cancelled),
        }
        Ok(serde_json::from_value(serde_json::json!({
            "content": "answer", "finish_reason": "stop",
            "usage": {"input_tokens": 0, "output_tokens": 0, "total_tokens": 0}
        }))
        .unwrap())
    }
}

async fn terminal(events: &mut mpsc::Receiver<Arc<SessionEvent>>) -> Arc<SessionEvent> {
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            let event = events
                .recv()
                .await
                .expect("passive watch remains connected");
            if matches!(
                event.payload,
                SessionEventPayload::TurnCompleted { .. }
                    | SessionEventPayload::TurnCancelled { .. }
                    | SessionEventPayload::TurnFailed { .. }
            ) {
                return event;
            }
        }
    })
    .await
    .unwrap()
}

#[tokio::test]
async fn todo_updates_replace_the_header_and_only_notify_live_readers() {
    use crate::test_support::{next_request, test_service_with_channel_model, wait_turn_completed};
    use serde_json::json;

    let (root, repository, service, mut requests) = test_service_with_channel_model().await;
    let id = SessionId::new();
    repository
        .save(&SessionRecord::new(
            id.clone(),
            "Todo test".into(),
            SessionWorkspace::External {
                pwd: root.path().into(),
            },
            root.path().into(),
            SessionMode::FullAccess,
            SessionLlmSettings::new("test", None),
        ))
        .await
        .unwrap();
    let mut events = service.watch(&id).await.unwrap().events;
    service
        .prompt(&id, EndpointId::new(), "update the plan".into())
        .await
        .unwrap();
    let usage = json!({"input_tokens":0, "output_tokens":0, "total_tokens":0});
    for task in ["first", "revised"] {
        next_request(&mut requests)
            .await
            .respond
            .send(
                serde_json::from_value(json!({
                    "content":"", "finish_reason":"tool_calls", "usage":usage,
                    "tool_calls":[{"id":task, "name":"todo", "arguments":{
                        "action":"update",
                        "entries":[{"content":task, "status":"in_progress", "priority":"high"}]
                    }}]
                }))
                .unwrap(),
            )
            .unwrap();
    }
    // Intentionally let the tool results overtake a slow UI. It must still
    // receive the current plan without needing to replay intermediate states.
    let reply = next_request(&mut requests).await.respond;
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            let event = events.recv().await.unwrap();
            if let SessionEventPayload::PlanUpdated { plan, .. } = &event.payload
                && plan.entries[0].content == "revised"
            {
                break;
            }
        }
    })
    .await
    .unwrap();
    reply
        .send(
            serde_json::from_value(json!({
                "content":"done", "finish_reason":"stop", "usage":usage
            }))
            .unwrap(),
        )
        .unwrap();
    wait_turn_completed(&mut events).await;
    let header = repository.load_header(&id).await.unwrap().unwrap();
    assert_eq!(header.current_plan.unwrap().entries[0].content, "revised");
    let history = repository.load_transcript(&id).await.unwrap();
    assert!(
        !history
            .iter()
            .any(|event| matches!(event.payload, SessionEventPayload::PlanUpdated { .. }))
    );
}

#[tokio::test]
async fn terminal_steer_resumes_same_turn_with_tool_result_and_user_prompt() {
    use crate::test_support::{next_request, test_service_with_channel_model};
    use serde_json::json;
    use std::time::Duration;

    let (root, repository, service, mut requests) = test_service_with_channel_model().await;
    let id = SessionId::new();
    repository
        .save(&SessionRecord::new(
            id.clone(),
            "Steer test".into(),
            SessionWorkspace::External {
                pwd: root.path().into(),
            },
            root.path().into(),
            SessionMode::FullAccess,
            SessionLlmSettings::new("test", None),
        ))
        .await
        .unwrap();
    std::fs::write(root.path().join("source.txt"), "source contents").unwrap();
    let mut events = service.watch(&id).await.unwrap().events;
    let origin = EndpointId::new();
    let first = service
        .prompt(&id, origin.clone(), "start the command".into())
        .await
        .unwrap();
    let respond = next_request(&mut requests).await.respond;
    let usage = json!({"input_tokens":0, "output_tokens":0, "total_tokens":0});
    respond.send(serde_json::from_value(json!({
        "content":"", "finish_reason":"tool_calls", "usage":usage,
        "tool_calls":[
            {"id":"terminal-1", "name":"run_task", "arguments":{
                "command":"sleep 30", "description":"Sleep", "wait_sec":25
            }},
            {"id":"read-1", "name":"read_file", "arguments":{"path":"source.txt"}},
            {"id":"edit-1", "name":"file_edit", "arguments":{
                "patch":"*** Begin Patch\n*** Add File: result.txt\n+edit completed\n*** End Patch"
            }}
        ]
    })).unwrap()).unwrap();
    let terminal_id = tokio::time::timeout(Duration::from_secs(8), async {
        loop {
            if let SessionEventPayload::TerminalOpened { terminal_id, .. } =
                &events.recv().await.unwrap().payload
            {
                break terminal_id.clone();
            }
        }
    })
    .await
    .unwrap();

    let sent_at = tokio::time::Instant::now();
    let steer = service
        .prompt(&id, origin, "answer the new question first".into())
        .await
        .unwrap();
    assert_eq!(first.turn_id, steer.turn_id);
    let req = next_request(&mut requests).await;
    let (messages, respond) = (req.messages, req.respond);
    assert!(
        sent_at.elapsed() < Duration::from_secs(3),
        "user_steer should background waiting run_task immediately, elapsed={:?}",
        sent_at.elapsed()
    );
    assert_eq!(
        messages.last().unwrap().unwrap().content.as_text(),
        Some("answer the new question first")
    );
    let results = tokio::time::timeout(Duration::from_secs(3), async {
        let mut results = std::collections::HashMap::new();
        while results.len() < 3 {
            if let SessionEventPayload::ToolCompleted {
                turn_id, result, ..
            } = &events.recv().await.unwrap().payload
            {
                assert_eq!(turn_id, &first.turn_id);
                results.insert(result.tool_call_id.clone(), result.clone());
            }
        }
        results
    })
    .await
    .unwrap();
    let result = &results["terminal-1"];
    assert_eq!(result.output["task_id"], terminal_id);
    assert_eq!(result.output["terminal_id"], terminal_id);
    assert_eq!(result.output["status"], "running");
    assert_eq!(result.output["wait_reason"], "user_steer");
    assert_eq!(result.output["note"], "因用户插话提前结束等待");
    assert_eq!(results["read-1"].output["content"], "source contents");
    assert_eq!(results["edit-1"].output["status"], "completed");
    assert!(
        std::fs::read_to_string(root.path().join("result.txt"))
            .unwrap()
            .contains("edit completed")
    );
    respond
        .send(
            serde_json::from_value(json!({
                "content":"answer", "finish_reason":"stop", "usage":usage
            }))
            .unwrap(),
        )
        .unwrap();
    assert!(matches!(
        terminal(&mut events).await.payload,
        SessionEventPayload::TurnCompleted { .. }
    ));
    service.shutdown().await;
}

#[tokio::test]
async fn kill_terminal_is_scoped_to_its_owning_session_and_does_not_cancel_the_turn() {
    use crate::test_support::{next_request, test_service_with_channel_model};
    use serde_json::json;
    use std::time::Duration;

    let (root, repository, service, mut requests) = test_service_with_channel_model().await;
    let save = |id: SessionId, title: &'static str| {
        let root = root.path().to_path_buf();
        let repository = repository.clone();
        async move {
            repository
                .save(&SessionRecord::new(
                    id,
                    title.into(),
                    SessionWorkspace::External { pwd: root.clone() },
                    root,
                    SessionMode::FullAccess,
                    SessionLlmSettings::new("test", None),
                ))
                .await
                .unwrap();
        }
    };
    let id = SessionId::new();
    save(id.clone(), "Terminal owner").await;
    let other = SessionId::new();
    save(other.clone(), "Unrelated session").await;
    service.load(&other).await.unwrap();

    let mut events = service.watch(&id).await.unwrap().events;
    let turn = service
        .prompt(&id, EndpointId::new(), "start a background terminal".into())
        .await
        .unwrap();
    let respond = next_request(&mut requests).await.respond;
    let usage = json!({"input_tokens": 0, "output_tokens": 0, "total_tokens": 0});
    respond
        .send(
            serde_json::from_value(json!({
                "content": "", "finish_reason": "tool_calls", "usage": usage,
                "tool_calls": [{
                    "id": "terminal-1",
                    "name": "run_task",
                    "arguments": {"command": "sleep 30", "description": "Sleep", "wait_sec": 0}
                }]
            }))
            .unwrap(),
        )
        .unwrap();
    let terminal_id = tokio::time::timeout(Duration::from_secs(8), async {
        loop {
            if let SessionEventPayload::TerminalOpened { terminal_id, .. } =
                &events.recv().await.unwrap().payload
            {
                break terminal_id.clone();
            }
        }
    })
    .await
    .unwrap();

    let snapshot = service.snapshot(&id).await.unwrap();
    assert!(snapshot.live_terminal_ids.contains(&terminal_id));

    let error = service
        .kill_terminal(&other, &terminal_id)
        .await
        .unwrap_err();
    assert!(
        matches!(error, SessionServiceError::TerminalNotFound(ref id) if id == &terminal_id),
        "{error}"
    );
    let still_live = service.snapshot(&id).await.unwrap();
    assert!(
        still_live.live_terminal_ids.contains(&terminal_id),
        "another session must not be able to stop this terminal"
    );

    let killed = service.kill_terminal(&id, &terminal_id).await.unwrap();
    assert_eq!(killed.terminal_id.as_str(), terminal_id);
    assert_eq!(killed.status, "cancelled");
    assert_eq!(
        service.status(&id).await.unwrap().phase,
        RuntimePhase::Running,
        "killing one terminal must not cancel the session turn"
    );
    assert_eq!(turn.turn_id, snapshot.active_turn_id.unwrap());

    service.shutdown().await;
}

#[tokio::test]
async fn a2a_actor_stop_recovery_resume_and_no_final_cascade() {
    let root = tempfile::tempdir().unwrap();
    let (repository, service) = crate::test_support::test_service_in(root.path()).await;
    let model = Arc::new(ControlledModel(Semaphore::new(0)));
    service.replace_model_for_test(model.clone());
    let make = |parent| {
        let mut record = SessionRecord::new(
            SessionId::new(),
            "A2A test".into(),
            SessionWorkspace::External {
                pwd: root.path().into(),
            },
            root.path().into(),
            SessionMode::FullAccess,
            SessionLlmSettings::new("test", None),
        );
        record.info.parent_session_id = parent;
        record
    };
    let a = make(None);
    let b = make(None);
    let child = make(Some(a.info.id.clone()));
    for record in [&a, &b, &child] {
        repository.save(record).await.unwrap();
    }
    // No work exists yet. Neither local nor cross-session resume may invent it.
    for caller in [None, Some(a.info.id.clone())] {
        let error = service
            .resume_contact(&b.info.id, caller)
            .await
            .unwrap_err();
        assert!(error.to_string().contains("no previous turn"));
    }
    assert!(repository.list_turns(&b.info.id).await.unwrap().is_empty());
    assert!(service.contact_state().await.unwrap().rounds.is_empty());
    // Subagents cannot participate in A2A (either as sender or as target).
    assert!(
        service
            .contact(
                &child.info.id,
                a.info.id.clone(),
                EndpointId::new(),
                "must use manage_subagent".into(),
                "send-denied-target".into(),
            )
            .await
            .is_err()
    );
    assert!(
        service
            .contact(
                &a.info.id,
                child.info.id.clone(),
                EndpointId::new(),
                "subagent cannot use a2a".into(),
                "send-denied-sender".into(),
            )
            .await
            .is_err()
    );
    service.cancel(&a.info.id, None).await.unwrap();
    let mut b_events = service.watch(&b.info.id).await.unwrap().events;
    let mut child_events = service.watch(&child.info.id).await.unwrap().events;
    let first = service
        .contact(
            &b.info.id,
            a.info.id.clone(),
            EndpointId::new(),
            "work".into(),
            "send-1".into(),
        )
        .await
        .unwrap();
    let second = service
        .contact(
            &b.info.id,
            a.info.id.clone(),
            EndpointId::new(),
            "more work".into(),
            "send-2".into(),
        )
        .await
        .unwrap();
    assert_eq!(first.turn_id, second.turn_id);
    assert_eq!(
        service
            .resume_contact(&b.info.id, Some(a.info.id.clone()))
            .await
            .unwrap()
            .0,
        "already_running"
    );
    assert_eq!(service.contact_state().await.unwrap().rounds.len(), 1);
    model.0.add_permits(3);
    terminal(&mut b_events).await;
    model.0.forget_permits(model.0.available_permits());
    service.pump_contacts().await.unwrap();
    assert_eq!(
        service.status(&a.info.id).await.unwrap().phase,
        RuntimePhase::Idle
    );
    assert_eq!(
        service.status(&b.info.id).await.unwrap().phase,
        RuntimePhase::Idle
    );
    let state = service.contact_state().await.unwrap();
    assert_eq!(state.rounds[0].outcome.as_deref(), Some("no_reply"));
    let status = state
        .inbox
        .iter()
        .find(|m| m.relay.kind == crate::SessionRelayKind::SystemStatus)
        .unwrap();
    assert!(!status.consumed);
    assert!(
        status.last_notice.is_some(),
        "stopped inbox is visible without starting a model turn"
    );
    let notice_seq = repository.event_sequence(&a.info.id).await.unwrap();
    service.pump_contacts().await.unwrap();
    assert_eq!(
        repository.event_sequence(&a.info.id).await.unwrap(),
        notice_seq,
        "blocked notification is durable and emitted once"
    );
    // A silent turn still hands its answer back as a quoted fallback, and
    // says plainly that the answer never became a reply.
    let status_text = status.content.as_text().unwrap();
    assert!(status_text.contains("no_reply"), "{status_text}");
    assert!(
        status_text.contains("was not sent as a reply"),
        "{status_text}"
    );
    let mut a_events = service.watch(&a.info.id).await.unwrap().events;
    assert_eq!(
        service.resume_contact(&a.info.id, None).await.unwrap().0,
        "resumed"
    );
    service.pump_contacts().await.unwrap();
    model.0.add_permits(3);
    terminal(&mut a_events).await;
    // Releasing the queued message starts only the message's own turn.
    assert_eq!(repository.list_turns(&a.info.id).await.unwrap().len(), 1);
    let state = service.contact_state().await.unwrap();
    assert!(state.inbox.iter().all(|m| m.consumed));
    assert_eq!(
        state.rounds.len(),
        1,
        "system returns and local final create no reverse obligations"
    );
    // A human chatting directly in a child never subscribes its parent.
    service
        .prompt(&child.info.id, EndpointId::new(), "human follow-up".into())
        .await
        .unwrap();
    model.0.add_permits(2);
    terminal(&mut child_events).await;
    assert_eq!(service.contact_state().await.unwrap().rounds.len(), 1);
    model.0.forget_permits(model.0.available_permits());
    service.cancel(&b.info.id, None).await.unwrap();
    for _ in 0..32 {
        repository
            .update_contacts(crate::a2a::ContactUpdate::Wake(
                b.info.id.clone(),
                crate::a2a::now_ms(),
            ))
            .await
            .unwrap();
    }
    let wakes = service.contact_state().await.unwrap().wakes[&b.info.id];
    let (status, resumed_turn) = service
        .resume_contact(&b.info.id, Some(a.info.id.clone()))
        .await
        .unwrap();
    assert_eq!(status, "resumed");
    assert_eq!(resumed_turn.as_ref(), Some(&first.turn_id));
    assert_eq!(repository.list_turns(&b.info.id).await.unwrap().len(), 1);
    assert_eq!(
        service
            .status(&b.info.id)
            .await
            .unwrap()
            .record
            .info
            .turn_count,
        1
    );
    assert_eq!(
        service.status(&b.info.id).await.unwrap().phase,
        RuntimePhase::Running
    );
    let state = service.contact_state().await.unwrap();
    assert_eq!(
        state.rounds.len(),
        2,
        "explicit agent resume creates a new contact, not the cancelled old one"
    );
    assert_eq!(state.rounds[1].turn_id, first.turn_id);
    assert_eq!(
        state.wakes[&b.info.id], wakes,
        "explicit resume does not spend automatic wake budget"
    );
    service.cancel(&b.info.id, None).await.unwrap();
    terminal(&mut b_events).await;
    let state = service.contact_state().await.unwrap();
    assert_eq!(state.rounds[0].outcome.as_deref(), Some("no_reply"));
    assert_eq!(state.rounds[1].outcome.as_deref(), Some("cancelled"));
    service.shutdown().await;
}

#[tokio::test]
async fn passive_views_and_settings_skip_context_and_watch_survives_runtime_eviction() {
    let root = tempfile::tempdir().unwrap();
    let (repository, service) = crate::test_support::test_service_in(root.path()).await;
    let cwd = root.path().to_path_buf();
    let model = Arc::new(ControlledModel(Semaphore::new(0)));
    service.model.replace(model.clone());
    let id = service
        .create(NewSession {
            title: Some("lifecycle".into()),
            workspace: Some(SessionWorkspace::External { pwd: cwd.clone() }),
            cwd: Some(cwd),
            mode: Some(SessionMode::FullAccess),
            llm: Some(SessionLlmSettings::new("test", None)),
            ..Default::default()
        })
        .await
        .unwrap();

    let reads = repository.message_reads();
    let watch = service.watch(&id).await.unwrap();
    assert!(!watch.view.loaded);
    assert!(!service.view(&id, 3).await.unwrap().loaded);
    assert_eq!(
        service
            .list(SessionListQuery::default())
            .await
            .unwrap()
            .sessions
            .len(),
        1
    );
    service
        .set_config(&id, SessionConfigUpdate::Mode(SessionMode::Confirm))
        .await
        .unwrap();
    assert!(service.loaded_handle(&id).await.is_none());
    assert_eq!(
        service.status(&id).await.unwrap().record.info.mode,
        SessionMode::Confirm
    );
    assert_eq!(
        repository.message_reads(),
        reads,
        "passive reads must not load context bodies"
    );

    let mut events = watch.events;
    let first = service
        .prompt(&id, EndpointId::new(), "start".into())
        .await
        .unwrap();
    assert!(matches!(
        service
            .prompt_when_idle(
                &id,
                EndpointId::new(),
                "scheduled".into(),
                SessionUpdate {
                    mode: Some(SessionMode::FullAccess),
                    title: None,
                    model: None,
                    reasoning: None,
                    persistent: None,
                    regenerate_title: None,
                }
            )
            .await,
        Err(SessionServiceError::SessionBusy(_))
    ));
    assert_eq!(
        service.status(&id).await.unwrap().record.info.mode,
        SessionMode::Confirm
    );
    let steer = service
        .prompt(&id, EndpointId::new(), "steer".into())
        .await
        .unwrap();
    assert_eq!(first.turn_id, steer.turn_id);
    // A stalled actor must not stall the entire sidebar or passive status.
    // This simulates a slow persistence operation without timing disk I/O.
    let handle = service.loaded_handle(&id).await.unwrap();
    let (paused, release) = handle.pause_for_test().await;
    paused.await.unwrap();
    let page = tokio::time::timeout(
        std::time::Duration::from_secs(1),
        service.list(SessionListQuery::default()),
    )
    .await
    .expect("list must bypass the busy actor")
    .unwrap();
    assert_eq!(page.sessions[0].status, RuntimePhase::Running);
    assert_eq!(
        page.sessions[0].active_turn_id.as_ref(),
        Some(&first.turn_id)
    );
    let status = tokio::time::timeout(std::time::Duration::from_secs(1), service.status(&id))
        .await
        .expect("status must bypass the busy actor")
        .unwrap();
    assert_eq!(status.phase, RuntimePhase::Running);
    assert_eq!(status.active_turn_id.as_ref(), Some(&first.turn_id));
    release.send(()).unwrap();
    let reads = repository.message_reads();
    service
        .set(
            &id,
            SessionUpdate {
                title: Some("updated while running".into()),
                mode: None,
                model: None,
                reasoning: None,
                persistent: None,
                regenerate_title: None,
            },
        )
        .await
        .unwrap();
    assert_eq!(
        repository.message_reads(),
        reads,
        "metadata updates must not read context bodies"
    );
    service.unload_idle(std::time::Duration::ZERO).await;
    assert_eq!(
        service.status(&id).await.unwrap().phase,
        RuntimePhase::Running
    );
    model.0.add_permits(2); // A queued steer may require a further model step.
    let completed = terminal(&mut events).await;
    assert!(matches!(
        completed.payload,
        SessionEventPayload::TurnCompleted { .. }
    ));
    let index = service.view(&id, 0).await.unwrap().turns;
    assert_eq!(index.len(), 1);
    assert_eq!(
        index[0].terminal_status,
        Some(TerminalTurnStatus::Completed)
    );
    service.unload_idle(std::time::Duration::ZERO).await;
    assert!(service.loaded_handle(&id).await.is_none());
    assert!(!service.view(&id, 3).await.unwrap().loaded);

    model.0.forget_permits(model.0.available_permits());
    let scheduled_prompt = "原样提示词\n不要追加迟到说明";
    let second = service
        .prompt_when_idle(
            &id,
            EndpointId::new(),
            scheduled_prompt.into(),
            SessionUpdate {
                mode: Some(SessionMode::FullAccess),
                title: None,
                model: None,
                reasoning: None,
                persistent: None,
                regenerate_title: None,
            },
        )
        .await
        .unwrap();
    assert_ne!(first.turn_id, second.turn_id);
    let record = repository.load(&id).await.unwrap().unwrap();
    let messages = record
        .context
        .messages
        .iter()
        .collect::<std::io::Result<Vec<_>>>()
        .unwrap();
    assert_eq!(
        messages
            .iter()
            .filter(|m| m.is_real_user())
            .last()
            .unwrap()
            .content
            .as_text(),
        Some(scheduled_prompt)
    );
    service.cancel(&id, Some(second.turn_id)).await.unwrap();
    let cancelled = terminal(&mut events).await;
    assert!(cancelled.seq > completed.seq);
    service.unload_idle(std::time::Duration::ZERO).await;
    drop(events);
    assert!(service.session_locks.lock().await.is_empty());
    assert!(service.mutation_locks.lock().await.is_empty());
    tokio::task::yield_now().await;
    service.shutdown().await;
}

#[tokio::test]
async fn branch_titles_include_the_turn_and_disambiguate_repeated_forks() {
    let root = tempfile::tempdir().unwrap();
    let (repository, service) = crate::test_support::test_service_in(root.path()).await;
    let cwd = root.path().to_path_buf();
    let source = service
        .create(NewSession {
            title: Some("原标题".into()),
            workspace: Some(SessionWorkspace::External { pwd: cwd.clone() }),
            cwd: Some(cwd.clone()),
            mode: Some(SessionMode::FullAccess),
            llm: Some(SessionLlmSettings::new("deepseek/deepseek-v4-pro", None)),
            ..Default::default()
        })
        .await
        .unwrap();
    let source_record = repository.load(&source).await.unwrap().unwrap();
    assert_eq!(
        service.branch_title(&source_record, 1).await.unwrap(),
        "第1轮 原标题"
    );
    service
        .create(NewSession {
            title: Some("第1轮 原标题".into()),
            workspace: Some(SessionWorkspace::External { pwd: cwd.clone() }),
            cwd: Some(cwd),
            mode: Some(SessionMode::FullAccess),
            llm: Some(SessionLlmSettings::new("deepseek/deepseek-v4-pro", None)),
            ..Default::default()
        })
        .await
        .unwrap();
    assert_eq!(
        service.branch_title(&source_record, 1).await.unwrap(),
        "第1轮 原标题 （1）"
    );
    service.shutdown().await;
}

#[tokio::test]
async fn edit_prompt_falls_back_to_the_turns_only_prompt() {
    let root = tempfile::tempdir().unwrap();
    let (repository, service) = crate::test_support::test_service_in(root.path()).await;
    let cwd = root.path().to_path_buf();
    let model = Arc::new(ControlledModel(Semaphore::new(1)));
    service.model.replace(model);
    let id = service
        .create(NewSession {
            title: Some("edit fallback".into()),
            workspace: Some(SessionWorkspace::External { pwd: cwd.clone() }),
            cwd: Some(cwd),
            mode: Some(SessionMode::FullAccess),
            llm: Some(SessionLlmSettings::new("test", None)),
            ..Default::default()
        })
        .await
        .unwrap();
    let turn = TurnId::new();
    repository
        .append_events(
            &id,
            &[
                ClientTranscriptEvent::new(SessionEventPayload::TurnStarted {
                    turn_id: turn.clone(),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                    message_id: MessageId::new(),
                    turn_id: turn.clone(),
                    origin: EndpointId::new(),
                    content: "only prompt".into(),
                    source: None,
                    relay: None,
                    before_step: Some(0),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::TurnCompleted {
                    turn_id: turn.clone(),
                }),
            ],
        )
        .await
        .unwrap();

    // Clients can render a prompt whose id never reached storage (spine
    // summary, optimistic bubble). The turn still identifies one prompt.
    let accepted = service
        .edit_prompt(
            &id,
            EndpointId::new(),
            EditPrompt {
                turn_id: turn.clone(),
                message_id: MessageId::new(),
                content: MessageContent::text("edited prompt"),
                confirm_rewind: false,
            },
        )
        .await
        .expect("a single-prompt turn is an unambiguous edit target");
    assert_eq!(accepted.turn_id, turn);
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            if service.status(&id).await.unwrap().phase == RuntimePhase::Idle {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
    })
    .await
    .unwrap();
    service.shutdown().await;
}

#[tokio::test]
async fn edit_prompt_follows_the_prompt_turn_after_a_resume() {
    let root = tempfile::tempdir().unwrap();
    let (repository, service) = crate::test_support::test_service_in(root.path()).await;
    let cwd = root.path().to_path_buf();
    let model = Arc::new(ControlledModel(Semaphore::new(1)));
    service.model.replace(model);
    let id = service
        .create(NewSession {
            title: Some("resume edit".into()),
            workspace: Some(SessionWorkspace::External { pwd: cwd.clone() }),
            cwd: Some(cwd),
            mode: Some(SessionMode::FullAccess),
            llm: Some(SessionLlmSettings::new("test", None)),
            ..Default::default()
        })
        .await
        .unwrap();
    let prompt_turn = TurnId::new();
    let resumed_turn = TurnId::new();
    let prompt = MessageId::new();
    repository
        .append_events(
            &id,
            &[
                ClientTranscriptEvent::new(SessionEventPayload::TurnStarted {
                    turn_id: prompt_turn.clone(),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                    message_id: prompt.clone(),
                    turn_id: prompt_turn.clone(),
                    origin: EndpointId::new(),
                    content: "prompt before cancel".into(),
                    source: None,
                    relay: None,
                    before_step: Some(0),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::AssistantInterrupted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: prompt_turn.clone(),
                    content: String::new(),
                    reasoning: String::new(),
                    error_kind: "cancelled".into(),
                    step_id: Some(0),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::TurnCompleted {
                    turn_id: prompt_turn.clone(),
                }),
                // Resuming after a cancel starts a turn without a prompt event.
                ClientTranscriptEvent::new(SessionEventPayload::TurnStarted {
                    turn_id: resumed_turn.clone(),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::TurnCompleted {
                    turn_id: resumed_turn.clone(),
                }),
            ],
        )
        .await
        .unwrap();

    // The client pairs the visible bubble with the resumed (prompt-less) turn.
    let accepted = service
        .edit_prompt(
            &id,
            EndpointId::new(),
            EditPrompt {
                turn_id: resumed_turn,
                message_id: prompt.clone(),
                content: MessageContent::text("edited after resume"),
                confirm_rewind: true,
            },
        )
        .await
        .expect("the durable prompt identifies its own turn");
    assert_eq!(accepted.turn_id, prompt_turn);
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            if service.status(&id).await.unwrap().phase == RuntimePhase::Idle {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
    })
    .await
    .unwrap();
    assert!(
        repository
            .find_user_prompt(&id, &accepted.message_id)
            .await
            .unwrap()
            .is_some(),
        "the edited prompt remains the turn's durable prompt"
    );
    service.shutdown().await;
}

#[tokio::test]
async fn resume_continues_the_cancelled_turn_instead_of_opening_one() {
    let root = tempfile::tempdir().unwrap();
    let (repository, service) = crate::test_support::test_service_in(root.path()).await;
    let cwd = root.path().to_path_buf();
    let model = Arc::new(ControlledModel(Semaphore::new(1)));
    service.model.replace(model);
    let id = service
        .create(NewSession {
            title: Some("resume turn".into()),
            workspace: Some(SessionWorkspace::External { pwd: cwd.clone() }),
            cwd: Some(cwd),
            mode: Some(SessionMode::FullAccess),
            llm: Some(SessionLlmSettings::new("test", None)),
            ..Default::default()
        })
        .await
        .unwrap();
    let turn = TurnId::new();
    repository
        .append_events(
            &id,
            &[
                ClientTranscriptEvent::new(SessionEventPayload::TurnStarted {
                    turn_id: turn.clone(),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                    message_id: MessageId::new(),
                    turn_id: turn.clone(),
                    origin: EndpointId::new(),
                    content: "cancelled work".into(),
                    source: None,
                    relay: None,
                    before_step: Some(0),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::AssistantInterrupted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: turn.clone(),
                    content: String::new(),
                    reasoning: String::new(),
                    error_kind: "cancelled".into(),
                    step_id: Some(0),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::TurnCompleted {
                    turn_id: turn.clone(),
                }),
            ],
        )
        .await
        .unwrap();
    let before = repository.load_header(&id).await.unwrap().unwrap();
    assert_eq!(repository.list_turns(&id).await.unwrap().len(), 1);

    assert_eq!(
        service.resume_contact(&id, None).await.unwrap().0,
        "resumed"
    );
    let after = repository.load_header(&id).await.unwrap().unwrap();
    assert_eq!(
        after.info.turn_count, before.info.turn_count,
        "resume must continue the cancelled turn, not add an empty one"
    );
    assert_eq!(repository.list_turns(&id).await.unwrap().len(), 1);
    service.shutdown().await;
}

#[tokio::test]
async fn edit_prompt_resumes_the_same_turn_after_a_steer() {
    let root = tempfile::tempdir().unwrap();
    let (repository, service) = crate::test_support::test_service_in(root.path()).await;
    let cwd = root.path().to_path_buf();
    let model = Arc::new(ControlledModel(Semaphore::new(1)));
    service.model.replace(model);
    let id = service
        .create(NewSession {
            title: Some("edit test".into()),
            workspace: Some(SessionWorkspace::External { pwd: cwd.clone() }),
            cwd: Some(cwd),
            mode: Some(SessionMode::FullAccess),
            llm: Some(SessionLlmSettings::new("test", None)),
            ..Default::default()
        })
        .await
        .unwrap();
    let turn = TurnId::new();
    let first = MessageId::new();
    let first_answer = MessageId::new();
    let steer = MessageId::new();
    repository
        .append_events(
            &id,
            &[
                ClientTranscriptEvent::new(SessionEventPayload::TurnStarted {
                    turn_id: turn.clone(),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                    message_id: first,
                    turn_id: turn.clone(),
                    origin: EndpointId::new(),
                    content: "first prompt".into(),
                    source: None,
                    relay: None,
                    before_step: Some(0),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
                    message_id: first_answer.clone(),
                    thought_message_id: MessageId::new(),
                    turn_id: turn.clone(),
                    content: "first answer".into(),
                    reasoning: None,
                    tool_calls: Vec::new(),
                    step_id: Some(0),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                    message_id: steer.clone(),
                    turn_id: turn.clone(),
                    origin: EndpointId::new(),
                    content: "old steer".into(),
                    source: None,
                    relay: None,
                    before_step: Some(1),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: turn.clone(),
                    content: "old steer answer".into(),
                    reasoning: None,
                    tool_calls: Vec::new(),
                    step_id: Some(1),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::TurnCompleted {
                    turn_id: turn.clone(),
                }),
            ],
        )
        .await
        .unwrap();

    // Desktop and channel consumers keep their passive subscriptions while
    // editing unloads the actor and rewinds the persisted transcript.
    let mut desktop_events = service.watch(&id).await.unwrap().events;
    let mut channel_events = service.watch(&id).await.unwrap().events;
    assert_eq!(service.event_hub(&id).await.unwrap().sequence(), 6);
    let accepted = service
        .edit_prompt(
            &id,
            EndpointId::new(),
            EditPrompt {
                turn_id: turn.clone(),
                message_id: steer,
                content: MessageContent::text("edited steer"),
                confirm_rewind: true,
            },
        )
        .await
        .unwrap();
    assert_eq!(accepted.turn_id, turn);
    tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            if service.status(&id).await.unwrap().phase == RuntimePhase::Idle {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
    })
    .await
    .unwrap();
    let snapshot = service.snapshot(&id).await.unwrap();
    let history = snapshot.transcript;
    assert!(history.iter().any(|event| matches!(
        &event.payload,
        SessionEventPayload::UserPromptSubmitted { content, .. }
            if content.as_text() == Some("first prompt")
    )));
    assert!(history.iter().any(|event| matches!(
        &event.payload,
        SessionEventPayload::AssistantCompleted { content, .. }
            if content == "first answer"
    )));
    assert!(history.iter().any(|event| matches!(
        &event.payload,
        SessionEventPayload::UserPromptSubmitted { content, .. }
            if content.as_text() == Some("edited steer")
    )));
    assert!(!history.iter().any(|event| matches!(
        &event.payload,
        SessionEventPayload::UserPromptSubmitted { content, .. }
            if content.as_text() == Some("old steer")
    )));
    assert_eq!(accepted.before_step, Some(1));
    assert_eq!(snapshot.record.info.turn_count, 1);
    assert_eq!(service.event_hub(&id).await.unwrap().sequence(), 6);
    let resumed = service.watch(&id).await.unwrap();
    assert_eq!(resumed.view.seq, 6);
    for events in [&mut desktop_events, &mut channel_events] {
        tokio::time::timeout(std::time::Duration::from_secs(5), async {
            let mut saw_prompt = false;
            let mut saw_answer = false;
            loop {
                let event = events.recv().await.expect("subscription remains connected");
                match &event.payload {
                    SessionEventPayload::UserPromptSubmitted { content, .. }
                        if content.as_text() == Some("edited steer") =>
                    {
                        saw_prompt = true
                    }
                    SessionEventPayload::AssistantCompleted { content, .. }
                        if content == "answer" =>
                    {
                        saw_answer = true
                    }
                    SessionEventPayload::TurnCompleted { turn_id } if *turn_id == turn => {
                        assert!(saw_prompt, "the desktop must see the edited user message");
                        assert!(saw_answer, "the channel must see the final answer");
                        break;
                    }
                    _ => {}
                }
            }
        })
        .await
        .unwrap();
    }
    assert_eq!(
        repository.list_turns(&id).await.unwrap()[0].terminal_status,
        Some(TerminalTurnStatus::Completed)
    );
    let hub = service.event_hub(&id).await.unwrap();
    let mut retrying = service.watch(&id).await.unwrap().events;
    hub.committed(&id, 7, false);
    tokio::time::sleep(std::time::Duration::from_millis(350)).await;
    assert!(
        !retrying.is_closed(),
        "a missing event must not kill the subscription"
    );
    let seq = repository
        .append_events(
            &id,
            &[ClientTranscriptEvent::new(
                SessionEventPayload::TurnCompleted {
                    turn_id: turn.clone(),
                },
            )],
        )
        .await
        .unwrap();
    hub.committed(&id, seq, false);
    assert_eq!(terminal(&mut retrying).await.seq, seq);
    service.shutdown().await;
}

#[tokio::test]
async fn running_source_forks_from_durable_messages_without_stopping() {
    let root = tempfile::tempdir().unwrap();
    let (repository, service) = crate::test_support::test_service_in(root.path()).await;
    let cwd = root.path().to_path_buf();
    let model = Arc::new(ControlledModel(Semaphore::new(0)));
    service.model.replace(model.clone());
    let id = service
        .create(NewSession {
            title: Some("source".into()),
            workspace: Some(SessionWorkspace::External { pwd: cwd.clone() }),
            cwd: Some(cwd),
            mode: Some(SessionMode::FullAccess),
            llm: Some(SessionLlmSettings::new("test", None)),
            ..Default::default()
        })
        .await
        .unwrap();
    let mut events = service.watch(&id).await.unwrap().events;
    let first = service
        .prompt(&id, EndpointId::new(), "first prompt".into())
        .await
        .unwrap();
    let first_prompt = repository
        .load_transcript(&id)
        .await
        .unwrap()
        .iter()
        .find_map(|event| match &event.payload {
            SessionEventPayload::UserPromptSubmitted { message_id, .. } => Some(message_id.clone()),
            _ => None,
        })
        .unwrap();
    let branch =
        |message_id: Option<MessageId>, latest: bool, turn_id: Option<TurnId>| NewSession {
            from: Some(id.clone()),
            fork_turn_id: turn_id,
            fork_message_id: message_id,
            fork_latest: latest,
            ..Default::default()
        };
    let at_prompt = service
        .create(branch(Some(first_prompt.clone()), false, None))
        .await
        .unwrap();
    let default_running = service.create(branch(None, true, None)).await.unwrap();
    assert_eq!(
        service.status(&id).await.unwrap().phase,
        RuntimePhase::Running
    );
    for fork in [&at_prompt, &default_running] {
        let snapshot = service.snapshot(fork).await.unwrap();
        assert_eq!(snapshot.record.info.last_turn_status, None);
        assert_eq!(
            repository.list_turns(fork).await.unwrap()[0].terminal_status,
            None
        );
        assert!(snapshot.transcript.iter().any(|event| matches!(
            &event.payload,
            SessionEventPayload::UserPromptSubmitted { message_id, .. } if message_id == &first_prompt
        )));
        assert!(
            !snapshot
                .transcript
                .iter()
                .any(|event| matches!(event.payload, SessionEventPayload::TurnCompleted { .. }))
        );
    }
    assert!(
        service
            .create(branch(None, false, Some(first.turn_id.clone())))
            .await
            .is_err()
    );

    model.0.add_permits(1);
    terminal(&mut events).await;
    let answer = repository
        .load_transcript(&id)
        .await
        .unwrap()
        .iter()
        .find_map(|event| match &event.payload {
            SessionEventPayload::AssistantCompleted { message_id, .. } => Some(message_id.clone()),
            _ => None,
        })
        .unwrap();
    let second = service
        .prompt(&id, EndpointId::new(), "second prompt".into())
        .await
        .unwrap();
    assert_ne!(first.turn_id, second.turn_id);
    let latest = service.create(branch(None, true, None)).await.unwrap();
    let answer_branch = service
        .create(branch(Some(answer.clone()), false, None))
        .await
        .unwrap();
    let completed_turn = service
        .create(branch(None, false, Some(first.turn_id)))
        .await
        .unwrap();
    assert_eq!(
        service.status(&id).await.unwrap().phase,
        RuntimePhase::Running
    );
    assert_eq!(repository.list_turns(&latest).await.unwrap().len(), 2);
    let answer_snapshot = service.snapshot(&answer_branch).await.unwrap();
    assert_eq!(answer_snapshot.record.info.last_turn_status, None);
    assert_eq!(
        repository.list_turns(&answer_branch).await.unwrap()[0].terminal_status,
        None
    );
    assert!(answer_snapshot.transcript.iter().any(|event| matches!(
        &event.payload,
        SessionEventPayload::AssistantCompleted { message_id, .. } if message_id == &answer
    )));
    assert!(
        !answer_snapshot
            .transcript
            .iter()
            .any(|event| matches!(event.payload, SessionEventPayload::TurnCompleted { .. }))
    );
    assert_eq!(
        repository.list_turns(&completed_turn).await.unwrap()[0].terminal_status,
        Some(TerminalTurnStatus::Completed)
    );
    service
        .prompt(&id, EndpointId::new(), "steer while running".into())
        .await
        .unwrap();
    model.0.add_permits(1);
    let current_answer = tokio::time::timeout(std::time::Duration::from_secs(5), async {
        loop {
            let event = events.recv().await.unwrap();
            if let SessionEventPayload::AssistantCompleted {
                message_id,
                turn_id,
                ..
            } = &event.payload
                && turn_id == &second.turn_id
            {
                break message_id.clone();
            }
        }
    })
    .await
    .unwrap();
    assert_eq!(
        service.status(&id).await.unwrap().phase,
        RuntimePhase::Running
    );
    let latest_answer = service.create(branch(None, true, None)).await.unwrap();
    let answer_history = service.snapshot(&latest_answer).await.unwrap().transcript;
    assert!(matches!(
        &answer_history.last().unwrap().payload,
        SessionEventPayload::AssistantCompleted { message_id, .. }
            if message_id == &current_answer
    ));
    service.cancel(&id, Some(second.turn_id)).await.unwrap();
    terminal(&mut events).await;
    service.shutdown().await;
}

#[tokio::test]
async fn fork_at_prompt_keeps_only_the_transcript_through_that_prompt() {
    let root = tempfile::tempdir().unwrap();
    let (repository, service) = crate::test_support::test_service_in(root.path()).await;
    let cwd = root.path().to_path_buf();
    service
        .model
        .replace(Arc::new(ControlledModel(Semaphore::new(0))));
    let id = service
        .create(NewSession {
            title: Some("原标题".into()),
            workspace: Some(SessionWorkspace::External { pwd: cwd.clone() }),
            cwd: Some(cwd),
            mode: Some(SessionMode::FullAccess),
            llm: Some(SessionLlmSettings::new("test", None)),
            ..Default::default()
        })
        .await
        .unwrap();
    let turn = TurnId::new();
    let first = MessageId::new();
    let first_answer = MessageId::new();
    let steer = MessageId::new();
    repository
        .append_events(
            &id,
            &[
                ClientTranscriptEvent::new(SessionEventPayload::TurnStarted {
                    turn_id: turn.clone(),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                    message_id: first,
                    turn_id: turn.clone(),
                    origin: EndpointId::new(),
                    content: "first prompt".into(),
                    source: None,
                    relay: None,
                    before_step: Some(0),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
                    message_id: first_answer.clone(),
                    thought_message_id: MessageId::new(),
                    turn_id: turn.clone(),
                    content: "first answer".into(),
                    reasoning: None,
                    tool_calls: Vec::new(),
                    step_id: Some(0),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                    message_id: steer.clone(),
                    turn_id: turn.clone(),
                    origin: EndpointId::new(),
                    content: "second prompt".into(),
                    source: None,
                    relay: None,
                    before_step: Some(1),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: turn.clone(),
                    content: "second answer".into(),
                    reasoning: None,
                    tool_calls: Vec::new(),
                    step_id: Some(1),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::TurnCompleted {
                    turn_id: turn.clone(),
                }),
            ],
        )
        .await
        .unwrap();

    let forked = service
        .create(NewSession {
            from: Some(id.clone()),
            fork_message_id: Some(steer.clone()),
            ..Default::default()
        })
        .await
        .unwrap();
    let snapshot = service.snapshot(&forked).await.unwrap();
    assert_eq!(snapshot.record.info.title, "第1轮 原标题");
    assert_eq!(snapshot.record.info.turn_count, 1);
    assert_eq!(snapshot.record.current_plan, None);
    assert_eq!(snapshot.record.info.last_turn_status, None);
    let history = snapshot.transcript;
    assert!(history.iter().any(|event| matches!(
        &event.payload,
        SessionEventPayload::UserPromptSubmitted { content, .. }
            if content.as_text() == Some("first prompt")
    )));
    assert!(history.iter().any(|event| matches!(
        &event.payload,
        SessionEventPayload::UserPromptSubmitted { content, .. }
            if content.as_text() == Some("second prompt")
    )));
    assert!(history.iter().any(|event| matches!(
        &event.payload,
        SessionEventPayload::AssistantCompleted { content, .. }
            if content == "first answer"
    )));
    assert!(!history.iter().any(|event| matches!(
        &event.payload,
        SessionEventPayload::AssistantCompleted { content, .. }
            if content == "second answer"
    )));
    assert!(
        !history
            .iter()
            .any(|event| matches!(&event.payload, SessionEventPayload::TurnCompleted { .. }))
    );
    let answer_forked = service
        .create(NewSession {
            from: Some(id),
            fork_message_id: Some(first_answer),
            ..Default::default()
        })
        .await
        .unwrap();
    let answer_snapshot = service.snapshot(&answer_forked).await.unwrap();
    assert_eq!(answer_snapshot.record.info.turn_count, 1);
    assert_eq!(answer_snapshot.record.info.last_turn_status, None);
    let answer_history = answer_snapshot.transcript;
    assert!(answer_history.iter().any(|event| matches!(
        &event.payload,
        SessionEventPayload::AssistantCompleted { content, .. }
            if content == "first answer"
    )));
    assert!(!answer_history.iter().any(|event| matches!(
        &event.payload,
        SessionEventPayload::UserPromptSubmitted { content, .. }
            if content.as_text() == Some("second prompt")
    )));
    let edited = service
        .edit_prompt(
            &forked,
            EndpointId::new(),
            EditPrompt {
                turn_id: turn.clone(),
                message_id: steer,
                content: MessageContent::text("edited second prompt"),
                confirm_rewind: false,
            },
        )
        .await
        .unwrap();
    assert_eq!(edited.turn_id, turn);
    service.shutdown().await;
}

#[tokio::test]
async fn background_terminal_exiting_while_idle_triggers_new_turn_and_survives_fork_rebuild() {
    use crate::test_support::{next_request, test_service_with_channel_model};
    use serde_json::json;

    let (root, repository, service, mut requests) = test_service_with_channel_model().await;

    let id = SessionId::new();
    repository
        .save(&SessionRecord::new(
            id.clone(),
            "Background terminal idle wakeup".into(),
            SessionWorkspace::External {
                pwd: root.path().into(),
            },
            root.path().into(),
            SessionMode::FullAccess,
            SessionLlmSettings::new("test", None),
        ))
        .await
        .unwrap();
    let mut events = service.watch(&id).await.unwrap().events;
    let first = service
        .prompt(&id, EndpointId::new(), "start background job".into())
        .await
        .unwrap();

    #[cfg(windows)]
    let command = "echo BG_HEAD; while (-not (Test-Path -LiteralPath done.flag)) { Start-Sleep -Milliseconds 50 }; echo BG_TAIL";
    #[cfg(not(windows))]
    let command = "echo BG_HEAD; until test -f done.flag; do sleep 0.05; done; echo BG_TAIL";

    let usage = json!({"input_tokens": 0, "output_tokens": 0, "total_tokens": 0});
    let respond = next_request(&mut requests).await.respond;
    respond
        .send(
            serde_json::from_value(json!({
                "content": "", "finish_reason": "tool_calls", "usage": usage,
                "tool_calls": [{
                    "id": "call-bg-1",
                    "name": "run_task",
                    "arguments": {"command": command, "description": "Bg job", "wait_sec": 1}
                }]
            }))
            .unwrap(),
        )
        .unwrap();

    // Second model call in turn 1 sees the terminal still running and ends turn 1.
    let respond = next_request(&mut requests).await.respond;
    respond
        .send(
            serde_json::from_value(json!({
                "content": "started job, waiting for it to finish",
                "finish_reason": "stop",
                "usage": usage
            }))
            .unwrap(),
        )
        .unwrap();
    assert!(matches!(
        &terminal(&mut events).await.payload,
        SessionEventPayload::TurnCompleted { turn_id } if *turn_id == first.turn_id
    ));

    let idle_view = service.view(&id, 3).await.unwrap();
    assert_eq!(idle_view.phase, RuntimePhase::Idle);
    assert_eq!(idle_view.live_terminal_ids.len(), 1);
    let terminal_id = idle_view.live_terminal_ids[0].clone();

    // Let the background terminal exit while the session is idle.
    std::fs::write(root.path().join("done.flag"), "").unwrap();

    let req = next_request(&mut requests).await;
    let (messages, respond) = (req.messages, req.respond);
    let last_msg = messages.last().unwrap().unwrap();
    assert_eq!(last_msg.kind, dwo_context::MessageKind::Runtime);
    let text = last_msg.content.as_text().unwrap();
    assert!(text.contains("<background_task_exited>"), "{text}");
    assert!(text.contains("summary: Bg job"), "{text}");
    assert!(text.contains(&terminal_id), "{text}");
    assert!(text.contains("status: completed"), "{text}");
    assert!(text.contains("exit_code: 0"), "{text}");
    assert!(text.contains("BG_TAIL"), "{text}");

    respond
        .send(
            serde_json::from_value(json!({
                "content": "background job finished cleanly",
                "finish_reason": "stop",
                "usage": usage
            }))
            .unwrap(),
        )
        .unwrap();

    let second_turn = match &terminal(&mut events).await.payload {
        SessionEventPayload::TurnCompleted { turn_id } => turn_id.clone(),
        other => panic!("expected TurnCompleted, got {other:?}"),
    };
    assert_ne!(second_turn, first.turn_id);

    let snapshot = service.snapshot(&id).await.unwrap();
    assert_eq!(snapshot.record.info.turn_count, 2);
    assert!(snapshot.live_terminal_ids.is_empty());
    assert!(snapshot.transcript.iter().any(|event| matches!(
        &event.payload,
        SessionEventPayload::Notification {
            turn_id: Some(turn),
            category,
            data,
            ..
        } if *turn == second_turn
            && category == "background_task_exited"
            && data["taskId"] == terminal_id
    )));
    assert!(!snapshot.transcript.iter().any(|event| matches!(
        &event.payload,
        SessionEventPayload::UserPromptSubmitted { turn_id, .. } if *turn_id == second_turn
    )));

    // Fork at turn 2 rebuilds context from transcript and must retain the background exit.
    let forked = service
        .create(NewSession {
            from: Some(id.clone()),
            fork_turn: Some(2),
            ..Default::default()
        })
        .await
        .unwrap();
    let forked_snapshot = service.snapshot(&forked).await.unwrap();
    assert!(
        forked_snapshot
            .record
            .context
            .messages
            .iter()
            .map(Result::unwrap)
            .any(|msg| msg.kind == dwo_context::MessageKind::Runtime
                && msg
                    .content
                    .as_text()
                    .is_some_and(|body| body.contains("<background_task_exited>")
                        && body.contains("BG_TAIL")))
    );

    service.shutdown().await;
}

#[tokio::test]
async fn background_terminal_exiting_during_active_turn_steers_into_same_turn() {
    use crate::test_support::{next_request, test_service_with_channel_model};
    use serde_json::json;
    use std::time::Duration;

    let (root, repository, service, mut requests) = test_service_with_channel_model().await;

    let id = SessionId::new();
    repository
        .save(&SessionRecord::new(
            id.clone(),
            "Background terminal active steer".into(),
            SessionWorkspace::External {
                pwd: root.path().into(),
            },
            root.path().into(),
            SessionMode::FullAccess,
            SessionLlmSettings::new("test", None),
        ))
        .await
        .unwrap();
    let mut events = service.watch(&id).await.unwrap().events;
    let first = service
        .prompt(&id, EndpointId::new(), "start job and keep working".into())
        .await
        .unwrap();

    #[cfg(windows)]
    let command = "while (-not (Test-Path -LiteralPath steer.flag)) { Start-Sleep -Milliseconds 50 }; echo BG_STEER_OK";
    #[cfg(not(windows))]
    let command = "until test -f steer.flag; do sleep 0.05; done; echo BG_STEER_OK";

    let usage = json!({"input_tokens": 0, "output_tokens": 0, "total_tokens": 0});
    let respond = next_request(&mut requests).await.respond;
    respond
        .send(
            serde_json::from_value(json!({
                "content": "", "finish_reason": "tool_calls", "usage": usage,
                "tool_calls": [{
                    "id": "call-bg-steer",
                    "name": "run_task",
                    "arguments": {"command": command, "description": "Steer job", "wait_sec": 1}
                }]
            }))
            .unwrap(),
        )
        .unwrap();

    // Hold step 2 open while the background terminal exits.
    let respond_step2 = next_request(&mut requests).await.respond;
    std::fs::write(root.path().join("steer.flag"), "").unwrap();

    // Wait until TerminalExited is observed before completing step 2.
    tokio::time::timeout(Duration::from_secs(10), async {
        loop {
            if matches!(
                events.recv().await.unwrap().payload,
                SessionEventPayload::TerminalExited { .. }
            ) {
                break;
            }
        }
    })
    .await
    .unwrap();
    // Give the BackgroundTerminalExited event (ordered right after TerminalExited) a moment to enqueue into active.steer.
    tokio::time::sleep(Duration::from_millis(50)).await;

    respond_step2
        .send(
            serde_json::from_value(json!({
                "content": "interim note before noticing exit",
                "finish_reason": "stop",
                "usage": usage
            }))
            .unwrap(),
        )
        .unwrap();

    // Turn 1 must continue into step 3 with the background exit steered in.
    let req = next_request(&mut requests).await;
    let (messages, respond_step3) = (req.messages, req.respond);
    let last_msg = messages.last().unwrap().unwrap();
    assert_eq!(last_msg.kind, dwo_context::MessageKind::Runtime);
    assert!(
        last_msg
            .content
            .as_text()
            .is_some_and(|text| text.contains("BG_STEER_OK")),
        "{:?}",
        last_msg.content
    );
    respond_step3
        .send(
            serde_json::from_value(json!({
                "content": "all done in same turn",
                "finish_reason": "stop",
                "usage": usage
            }))
            .unwrap(),
        )
        .unwrap();

    assert!(matches!(
        &terminal(&mut events).await.payload,
        SessionEventPayload::TurnCompleted { turn_id } if *turn_id == first.turn_id
    ));
    let snapshot = service.snapshot(&id).await.unwrap();
    assert_eq!(snapshot.record.info.turn_count, 1);
    assert!(snapshot.transcript.iter().any(|event| matches!(
        &event.payload,
        SessionEventPayload::Notification {
            turn_id: Some(turn),
            category,
            ..
        } if *turn == first.turn_id && category == "background_task_exited"
    )));
    service.shutdown().await;
}

#[tokio::test]
async fn session_search_matches_full_persisted_history_across_all_turns() {
    use crate::test_support::test_service_with_channel_model;

    let (root, repository, service, _requests) = test_service_with_channel_model().await;
    let id = SessionId::new();
    repository
        .save(&SessionRecord::new(
            id.clone(),
            "Session search test".into(),
            SessionWorkspace::External {
                pwd: root.path().into(),
            },
            root.path().into(),
            SessionMode::FullAccess,
            SessionLlmSettings::new("test", None),
        ))
        .await
        .unwrap();

    let mut turn_ids = Vec::new();
    for idx in 0..3 {
        let turn_id = TurnId::new();
        turn_ids.push(turn_id.clone());
        for payload in [
            SessionEventPayload::UserPromptSubmitted {
                message_id: crate::MessageId::new(),
                turn_id: turn_id.clone(),
                origin: EndpointId::new(),
                content: MessageContent::blocks(vec![
                    ContentBlock::text(format!("needle question-{idx}")),
                    ContentBlock::image("image/png", "needle-secret-image"),
                ]),
                source: None,
                relay: None,
                before_step: None,
            },
            SessionEventPayload::TerminalOpened {
                turn_id: turn_id.clone(),
                tool_call_id: format!("call-{idx}"),
                terminal_id: format!("term-{idx}"),
                summary: Some(format!("needle summary-{idx}")),
                command: format!("needle-ignored-cmd-{idx}"),
                cwd: root.path().to_path_buf(),
            },
            SessionEventPayload::TerminalExited {
                turn_id: turn_id.clone(),
                terminal_id: format!("term-{idx}"),
                exit_code: Some(0),
                status: "exited".to_string(),
                output: format!("needle-stdout-{idx}").into_bytes(),
                dropped_bytes: 0,
            },
            SessionEventPayload::AssistantCompleted {
                message_id: crate::MessageId::new(),
                thought_message_id: crate::MessageId::new(),
                turn_id: turn_id.clone(),
                content: format!("**needle** answer-{idx}"),
                reasoning: Some(format!("needle-thought-{idx}")),
                tool_calls: Vec::new(),
                step_id: Some(0),
            },
            SessionEventPayload::TurnCompleted { turn_id },
        ] {
            repository
                .append_transcript_event(&id, &ClientTranscriptEvent::new(payload))
                .await
                .unwrap();
        }
    }

    let result = service
        .search(
            &id,
            &crate::SessionSearchQuery {
                query: "needle".to_string(),
                ..Default::default()
            },
        )
        .await
        .unwrap();
    assert!(!result.invalid_regex);
    assert!(!result.truncated);
    // Each of the 3 turns has 3 searchable hits: question + terminal summary + answer
    // (image, raw command, stdout, and reasoning are excluded).
    assert_eq!(result.total_matches, 9);
    assert_eq!(result.turns.len(), 3);
    for (idx, hit) in result.turns.iter().enumerate() {
        assert_eq!(hit.turn_id, turn_ids[idx]);
        assert_eq!(hit.match_count, 3);
    }

    let thought_only = service
        .search(
            &id,
            &crate::SessionSearchQuery {
                query: "needle-thought".to_string(),
                ..Default::default()
            },
        )
        .await
        .unwrap();
    assert_eq!(thought_only.total_matches, 0);

    service.shutdown().await;
}

#[tokio::test]
async fn hosted_tool_usage_keeps_context_calibration_and_exposes_last_request() {
    use crate::test_support::{next_request, test_service_with_channel_model};
    use serde_json::json;

    let (root, repository, service, mut requests) = test_service_with_channel_model().await;
    let id = SessionId::new();
    repository
        .save(&SessionRecord::new(
            id.clone(),
            "Hosted usage".into(),
            SessionWorkspace::External {
                pwd: root.path().into(),
            },
            root.path().into(),
            SessionMode::FullAccess,
            SessionLlmSettings::new("test", None),
        ))
        .await
        .unwrap();
    let mut events = service.watch(&id).await.unwrap().events;
    let origin = EndpointId::new();

    // Turn 1: ordinary single-step request calibrates persistent context at 141k.
    service
        .prompt(&id, origin.clone(), "turn one".into())
        .await
        .unwrap();
    let req1 = next_request(&mut requests).await;
    req1.respond
        .send(
            serde_json::from_value(json!({
                "content": "first reply",
                "finish_reason": "stop",
                "usage": {
                    "input_tokens": 140_000,
                    "cached_tokens": 100_000,
                    "output_tokens": 1_000,
                    "total_tokens": 141_000
                }
            }))
            .unwrap(),
        )
        .unwrap();
    assert!(matches!(
        terminal(&mut events).await.payload,
        SessionEventPayload::TurnCompleted { .. }
    ));

    // Turn 2: provider-hosted searches return cumulative multi-step billing (987k > 900k trigger).
    service
        .prompt(&id, origin.clone(), "search four things".into())
        .await
        .unwrap();
    let req2 = next_request(&mut requests).await;
    let remote_calls = (1..=4)
        .map(|i| {
            json!({
                "id": format!("ws-{i}"),
                "name": "deepseek_web_search",
                "status": "completed",
                "remote": true,
                "arguments": {
                    "type": "web_search_call",
                    "id": format!("ws-{i}"),
                    "kind": "deep_search",
                    "status": "completed",
                    "_dwo_text_offset": 0,
                    "_dwo_reasoning_offset": i * 10
                }
            })
        })
        .collect::<Vec<_>>();
    req2.respond
        .send(
            serde_json::from_value(json!({
                "content": "search summary",
                "remote_tool_calls": remote_calls,
                "finish_reason": "stop",
                "stream_duration_ms": 12_000,
                "usage": {
                    "input_tokens": 981_001,
                    "cached_tokens": 971_264,
                    "output_tokens": 6_913,
                    "total_tokens": 987_914
                }
            }))
            .unwrap(),
        )
        .unwrap();
    assert!(matches!(
        terminal(&mut events).await.payload,
        SessionEventPayload::TurnCompleted { .. }
    ));

    let status = service.status(&id).await.unwrap();
    assert!(
        status.usage.used >= 141_000 && status.usage.used < 200_000,
        "expected calibrated baseline + local delta, got {}",
        status.usage.used
    );
    let last_request = status.usage.last_request.expect("last_request recorded");
    assert_eq!(last_request.input_tokens, 981_001);
    assert_eq!(last_request.cached_tokens, 971_264);
    assert_eq!(last_request.output_tokens, 6_913);
    assert_eq!(last_request.duration_ms, 12_000);

    // Turn 3 must NOT falsely compact because persistent context is ~141k, not 987k.
    service
        .prompt(&id, origin, "follow up".into())
        .await
        .unwrap();
    let req3 = next_request(&mut requests).await;
    assert!(
        !req3.tool_names.is_empty(),
        "expected a normal turn request rather than a false compaction summary call"
    );
    req3.respond
        .send(
            serde_json::from_value(json!({
                "content": "all good",
                "finish_reason": "stop",
                "usage": {
                    "input_tokens": 142_783,
                    "cached_tokens": 140_000,
                    "output_tokens": 500,
                    "total_tokens": 143_283
                }
            }))
            .unwrap(),
        )
        .unwrap();
    assert!(matches!(
        terminal(&mut events).await.payload,
        SessionEventPayload::TurnCompleted { .. }
    ));
    let saved = repository.load(&id).await.unwrap().unwrap();
    assert_eq!(saved.context.compaction.count, 0);
    assert_eq!(saved.context.usage.current_tokens, 143_283);

    service.shutdown().await;
}

#[tokio::test]
async fn single_step_provider_usage_above_trigger_survives_begin_step_and_compacts() {
    use crate::test_support::{next_request, test_service_with_channel_model};
    use serde_json::json;

    let (root, repository, service, mut requests) = test_service_with_channel_model().await;
    let id = SessionId::new();
    repository
        .save(&SessionRecord::new(
            id.clone(),
            "Provider calibrated compaction".into(),
            SessionWorkspace::External {
                pwd: root.path().into(),
            },
            root.path().into(),
            SessionMode::FullAccess,
            SessionLlmSettings::new("test", None),
        ))
        .await
        .unwrap();
    let mut events = service.watch(&id).await.unwrap().events;
    let origin = EndpointId::new();

    // Seed enough conversation messages so the compaction planner has compactable history.
    for turn in 0..3 {
        service
            .prompt(
                &id,
                origin.clone(),
                format!("turn {turn} {}", "context ".repeat(600)).into(),
            )
            .await
            .unwrap();
        let req = next_request(&mut requests).await;
        let total = if turn == 2 { 915_000 } else { 100_000 };
        req.respond
            .send(
                serde_json::from_value(json!({
                    "content": format!("reply {turn} {}", "detail ".repeat(600)),
                    "finish_reason": "stop",
                    "usage": {
                        "input_tokens": total - 1_000,
                        "output_tokens": 1_000,
                        "total_tokens": total
                    }
                }))
                .unwrap(),
            )
            .unwrap();
        assert!(matches!(
            terminal(&mut events).await.payload,
            SessionEventPayload::TurnCompleted { .. }
        ));
    }

    // Next turn: local estimate is far below 900k, but provider-calibrated usage (915k)
    // must survive `begin_step` and trigger automatic compaction before the model call.
    service
        .prompt(&id, origin, "after heavy turn".into())
        .await
        .unwrap();
    let compaction_req = next_request(&mut requests).await;
    assert!(
        compaction_req.tool_names.is_empty(),
        "expected automatic compaction summary call (tool-less) before normal turn request"
    );
    compaction_req
        .respond
        .send(
            serde_json::from_value(json!({
                "content": "compacted handoff summary",
                "finish_reason": "stop",
                "usage": {"input_tokens": 1000, "output_tokens": 100, "total_tokens": 1100}
            }))
            .unwrap(),
        )
        .unwrap();

    let normal_req = next_request(&mut requests).await;
    assert!(!normal_req.tool_names.is_empty());
    normal_req
        .respond
        .send(
            serde_json::from_value(json!({
                "content": "continued after compaction",
                "finish_reason": "stop",
                "usage": {"input_tokens": 2000, "output_tokens": 200, "total_tokens": 2200}
            }))
            .unwrap(),
        )
        .unwrap();
    assert!(matches!(
        terminal(&mut events).await.payload,
        SessionEventPayload::TurnCompleted { .. }
    ));

    let saved = repository.load(&id).await.unwrap().unwrap();
    assert_eq!(saved.context.compaction.count, 1);

    service.shutdown().await;
}
