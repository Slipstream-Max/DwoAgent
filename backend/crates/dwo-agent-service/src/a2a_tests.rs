use super::*;
use crate::a2a::*;
use std::sync::Arc;

fn record(parent: Option<SessionId>) -> SessionRecord {
    let mut record = SessionRecord::new(
        SessionId::new(),
        "contact".into(),
        SessionWorkspace::External {
            pwd: std::env::temp_dir(),
        },
        std::env::temp_dir(),
        dwo_tools::SessionMode::FullAccess,
        SessionLlmSettings::default(),
    );
    record.info.parent_session_id = parent;
    record
}

fn send(a: &SessionRecord, b: &SessionRecord, turn: &TurnId) -> ContactSend {
    ContactSend {
        explicit_resume: false,
        send_id: uuid::Uuid::new_v4().to_string(),
        request_fingerprint: None,
        sender: a.info.id.clone(),
        target: b.info.id.clone(),
        origin: EndpointId::new(),
        content: MessageContent::text("hello"),
        turn_id: turn.clone(),
        cancelling: false,
    }
}

async fn repositories() -> (tempfile::TempDir, Vec<Arc<SqliteSessionRepository>>) {
    let root = tempfile::tempdir().unwrap();
    let sqlite = SqliteSessionRepository::new(root.path()).await.unwrap();
    (root, vec![Arc::new(sqlite)])
}

#[tokio::test]
async fn a2a_permission_matrix_and_rejection_has_no_side_effects() {
    let (_root, repos) = repositories().await;
    for repo in repos {
        let a = record(None);
        let b = record(None);
        let c = record(Some(a.info.id.clone()));
        let d = record(Some(b.info.id.clone()));
        for r in [&a, &b, &c, &d] {
            repo.save(r).await.unwrap();
        }
        // Any A2A involving a subagent (as sender or target) is denied with zero side effects.
        for (from, to) in [(&c, &b), (&c, &a), (&c, &d), (&a, &c), (&a, &d), (&b, &c)] {
            assert!(
                repo.accept_contact(send(from, to, &TurnId::new()))
                    .await
                    .is_err(),
                "expected subagent A2A {:?} -> {:?} to be denied",
                from.info.id,
                to.info.id
            );
        }
        assert!(repo.contact_state().await.unwrap().inbox.is_empty());
        assert!(repo.contact_state().await.unwrap().rounds.is_empty());
        assert_eq!(
            repo.load(&b.info.id).await.unwrap().unwrap().llm.model,
            b.llm.model
        );
        // Root <-> root A2A succeeds and settles open rounds on reply.
        repo.accept_contact(send(&a, &b, &TurnId::new()))
            .await
            .unwrap();
        let reply = send(&b, &a, &TurnId::new());
        let receipt = repo.accept_contact(reply.clone()).await.unwrap();
        assert_eq!(repo.accept_contact(reply.clone()).await.unwrap(), receipt);
        let state = repo.contact_state().await.unwrap();
        assert_eq!(
            state
                .inbox
                .iter()
                .filter(|m| m.send_id == reply.send_id)
                .count(),
            1
        );
        assert_eq!(state.rounds.len(), 1);
        assert_eq!(state.rounds[0].outcome.as_deref(), Some("replied"));
        repo.delete(&a.info.id).await.unwrap();
        assert_eq!(
            repo.accept_contact(reply).await.unwrap(),
            receipt,
            "accepted retry survives deletion"
        );
    }
}

#[tokio::test]
async fn a2a_merges_contacts_and_old_terminal_cannot_clear_new_round() {
    let (_root, repos) = repositories().await;
    for repo in repos {
        let a = record(None);
        let b = record(None);
        let c = record(None);
        for r in [&a, &b, &c] {
            repo.save(r).await.unwrap();
        }
        let turn = TurnId::new();
        for _ in 0..10 {
            repo.accept_contact(send(&a, &b, &turn)).await.unwrap();
        }
        repo.accept_contact(send(&c, &b, &turn)).await.unwrap();
        let state = repo.contact_state().await.unwrap();
        assert_eq!(state.rounds.len(), 2);
        let deadline = state.rounds[0].deadline_ms;
        repo.accept_contact(send(&a, &b, &turn)).await.unwrap();
        assert_eq!(
            repo.contact_state().await.unwrap().rounds[0].deadline_ms,
            deadline
        );
        repo.accept_contact(send(&b, &a, &TurnId::new()))
            .await
            .unwrap();
        let done = ClientTranscriptEvent::new(SessionEventPayload::TurnCompleted {
            turn_id: turn.clone(),
        });
        repo.commit(&b, &[done.clone()]).await.unwrap();
        repo.commit(&b, &[done.clone()]).await.unwrap();
        let state = repo.contact_state().await.unwrap();
        assert_eq!(state.rounds[0].outcome.as_deref(), Some("replied"));
        assert_eq!(state.rounds[1].outcome.as_deref(), Some("no_reply"));
        assert_eq!(
            state
                .inbox
                .iter()
                .filter(|m| m.relay.kind == SessionRelayKind::SystemStatus)
                .count(),
            1
        );
        let new_turn = TurnId::new();
        repo.accept_contact(send(&a, &b, &new_turn)).await.unwrap();
        repo.commit(&b, &[done]).await.unwrap();
        assert!(
            repo.contact_state()
                .await
                .unwrap()
                .rounds
                .last()
                .unwrap()
                .outcome
                .is_none()
        );
    }
}

#[tokio::test]
async fn a2a_timeout_carries_observed_execution_state_without_cancelling() {
    let (_root, repos) = repositories().await;
    for repo in repos {
        let a = record(None);
        let b = record(None);
        for record in [&a, &b] {
            repo.save(record).await.unwrap();
        }
        repo.accept_contact(send(&a, &b, &TurnId::new()))
            .await
            .unwrap();
        repo.update_contacts(ContactUpdate::ExpireKnown(
            u64::MAX,
            [(b.info.id.clone(), "WaitingPermission".to_owned())].into(),
        ))
        .await
        .unwrap();
        let state = repo.contact_state().await.unwrap();
        let status = state
            .inbox
            .iter()
            .find(|m| m.relay.kind == SessionRelayKind::SystemStatus)
            .unwrap();
        assert_eq!(status.relay.status.as_deref(), Some("wait_expired"));
        assert!(
            status
                .content
                .as_text()
                .unwrap()
                .contains("WaitingPermission")
        );
        assert!(state.stopped.is_empty());
        assert_eq!(state.rounds.len(), 1);
    }
}

#[tokio::test]
async fn a2a_two_replies_race_for_one_qualification() {
    let (_root, repos) = repositories().await;
    for repo in repos {
        let a = record(None);
        let b = record(None);
        for r in [&a, &b] {
            repo.save(r).await.unwrap();
        }
        repo.accept_contact(send(&a, &b, &TurnId::new()))
            .await
            .unwrap();
        // Stopping `a` leaves `b` with only its single reply qualification.
        repo.update_contacts(ContactUpdate::Stop(a.info.id.clone(), true))
            .await
            .unwrap();
        let (one, two) = tokio::join!(
            repo.accept_contact(send(&b, &a, &TurnId::new())),
            repo.accept_contact(send(&b, &a, &TurnId::new()))
        );
        assert_eq!(usize::from(one.is_ok()) + usize::from(two.is_ok()), 1);
        let state = repo.contact_state().await.unwrap();
        assert_eq!(state.rounds.len(), 1);
        assert_eq!(state.inbox.len(), 2);
    }
}

#[tokio::test]
async fn a2a_reply_terminal_and_expiry_races_choose_one_outcome() {
    let (_root, repos) = repositories().await;
    for repo in repos {
        for expire in [false, true] {
            let a = record(None);
            let b = record(None);
            for r in [&a, &b] {
                repo.save(r).await.unwrap();
            }
            let turn = TurnId::new();
            repo.accept_contact(send(&a, &b, &turn)).await.unwrap();
            // Stopping `a` ensures `b`'s reply is accepted only if it beats terminal/expiry.
            repo.update_contacts(ContactUpdate::Stop(a.info.id.clone(), true))
                .await
                .unwrap();
            let request = send(&b, &a, &TurnId::new());
            let terminal = async {
                if expire {
                    repo.update_contacts(ContactUpdate::Expire(u64::MAX)).await
                } else {
                    repo.commit(
                        &b,
                        &[ClientTranscriptEvent::new(
                            SessionEventPayload::TurnCancelled { turn_id: turn },
                        )],
                    )
                    .await
                    .map(|_| ())
                }
            };
            let (reply, ended) = tokio::join!(repo.accept_contact(request.clone()), terminal);
            ended.unwrap();
            let state = repo.contact_state().await.unwrap();
            let round = state
                .rounds
                .iter()
                .find(|r| r.requester == a.info.id)
                .unwrap();
            let returns: Vec<_> = state
                .inbox
                .iter()
                .filter(|m| m.target == a.info.id)
                .collect();
            assert_eq!(returns.len(), 1);
            if reply.is_ok() {
                assert_eq!(round.outcome.as_deref(), Some("replied"));
                assert_eq!(repo.accept_contact(request).await.unwrap(), reply.unwrap());
            } else {
                assert!(matches!(
                    round.outcome.as_deref(),
                    Some("cancelled" | "wait_expired")
                ));
                assert_eq!(returns[0].relay.kind, SessionRelayKind::SystemStatus);
            }
        }
    }
}

#[tokio::test]
async fn a2a_stop_holds_reply_and_resume_preserves_receipt_and_old_round() {
    let (_root, repos) = repositories().await;
    for repo in repos {
        let a = record(None);
        let b = record(None);
        for r in [&a, &b] {
            repo.save(r).await.unwrap();
        }
        repo.accept_contact(send(&a, &b, &TurnId::new()))
            .await
            .unwrap();
        repo.update_contacts(ContactUpdate::Stop(a.info.id.clone(), true))
            .await
            .unwrap();
        let request = send(&b, &a, &TurnId::new());
        let receipt = repo.accept_contact(request.clone()).await.unwrap();
        assert!(
            repo.accept_contact(send(&b, &a, &TurnId::new()))
                .await
                .is_err()
        );
        let state = repo.contact_state().await.unwrap();
        assert!(state.stopped.contains(&a.info.id));
        assert!(!state.inbox.last().unwrap().consumed);
        repo.update_contacts(ContactUpdate::Stop(a.info.id.clone(), false))
            .await
            .unwrap();
        assert_eq!(repo.accept_contact(request).await.unwrap(), receipt);
        assert_eq!(repo.contact_state().await.unwrap().rounds.len(), 1);
    }
}

#[tokio::test]
async fn a2a_sqlite_reopen_recovers_interrupted_and_checkpoint_exactly_once() {
    let root = tempfile::tempdir().unwrap();
    let a = record(None);
    let b = record(None);
    let turn = TurnId::new();
    let request = send(&a, &b, &turn);
    {
        let repo = SqliteSessionRepository::new(root.path()).await.unwrap();
        for r in [&a, &b] {
            repo.save(r).await.unwrap();
        }
        repo.accept_contact(request.clone()).await.unwrap();
        // Crash after durable acceptance, before actor startup.
    }
    {
        let repo = SqliteSessionRepository::new(root.path()).await.unwrap();
        let state = repo.contact_state().await.unwrap();
        assert!(state.rounds[0].outcome.is_none());
        assert!(!state.inbox[0].consumed);
        let events = [ClientTranscriptEvent::new(
            SessionEventPayload::TurnStarted {
                turn_id: turn.clone(),
            },
        )];
        repo.commit_inbox(&b, &events, &[request.send_id.clone()])
            .await
            .unwrap();
        // Crash after startup/context checkpoint but before terminal commit.
    }
    {
        let repo = SqliteSessionRepository::new(root.path()).await.unwrap();
        let state = repo.contact_state().await.unwrap();
        assert_eq!(state.rounds[0].outcome.as_deref(), Some("interrupted"));
        assert!(state.inbox[0].consumed);
        assert_eq!(state.inbox.len(), 2);
        assert!(!state.inbox[1].consumed);
        let status_id = state.inbox[1].send_id.clone();
        repo.commit_inbox(&a, &[], &[status_id]).await.unwrap();
    }
    let repo = SqliteSessionRepository::new(root.path()).await.unwrap();
    let state = repo.contact_state().await.unwrap();
    assert_eq!(state.inbox.len(), 2);
    assert!(state.inbox.iter().all(|m| m.consumed));
    assert_eq!(
        repo.accept_contact(request).await.unwrap(),
        state.inbox[0].receipt
    );
}

#[tokio::test]
async fn a2a_delete_archive_and_failure_preserve_audit() {
    let (_root, repos) = repositories().await;
    for repo in repos {
        let a = record(None);
        let b = record(None);
        for r in [&a, &b] {
            repo.save(r).await.unwrap();
        }
        repo.accept_contact(send(&a, &b, &TurnId::new()))
            .await
            .unwrap();
        repo.archive(&b.info.id).await.unwrap();
        let state = repo.contact_state().await.unwrap();
        assert_eq!(state.rounds[0].outcome.as_deref(), Some("unavailable"));
        assert!(
            state.inbox[0]
                .blocked
                .as_deref()
                .unwrap()
                .contains("archived")
        );
        repo.delete(&a.info.id).await.unwrap();
        let state = repo.contact_state().await.unwrap();
        assert_eq!(state.inbox.len(), 2);
        assert!(
            state.inbox[1]
                .blocked
                .as_deref()
                .unwrap()
                .contains("deleted")
        );
        let c = record(None);
        let d = record(None);
        for r in [&c, &d] {
            repo.save(r).await.unwrap();
        }
        let turn = TurnId::new();
        repo.accept_contact(send(&c, &d, &turn)).await.unwrap();
        repo.append_events(
            &d.info.id,
            &[ClientTranscriptEvent::new(
                SessionEventPayload::TurnFailed {
                    turn_id: turn,
                    error: "model unavailable".into(),
                    error_code: None,
                },
            )],
        )
        .await
        .unwrap();
        let state = repo.contact_state().await.unwrap();
        assert_eq!(
            state.rounds.last().unwrap().outcome.as_deref(),
            Some("failed")
        );
        assert!(
            state
                .inbox
                .last()
                .unwrap()
                .content
                .as_text()
                .unwrap()
                .contains("model unavailable")
        );
    }
}

#[test]
fn a2a_automatic_wake_budget_is_durable_and_bounded() {
    let id = SessionId::new();
    let mut state = ContactState::default();
    state.wakes.insert(id.clone(), (1000, u32::MAX));
    let restored: ContactState =
        serde_json::from_slice(&serde_json::to_vec(&state).unwrap()).unwrap();
    assert!(!restored.wake_allowed(&id, 1001));
    assert!(restored.wake_allowed(&id, 3_601_000));
}

#[tokio::test]
async fn a2a_no_reply_status_quotes_the_turn_answer() {
    let (_root, repos) = repositories().await;
    for repo in repos {
        let a = record(None);
        let b = record(None);
        for r in [&a, &b] {
            repo.save(r).await.unwrap();
        }
        let turn = TurnId::new();
        repo.accept_contact(send(&a, &b, &turn)).await.unwrap();
        repo.commit(
            &b,
            &[ClientTranscriptEvent::new(
                SessionEventPayload::AssistantCompleted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: turn.clone(),
                    content: "the answer the contact never received".into(),
                    reasoning: None,
                    tool_calls: Vec::new(),
                    step_id: Some(0),
                },
            )],
        )
        .await
        .unwrap();
        repo.commit(
            &b,
            &[ClientTranscriptEvent::new(
                SessionEventPayload::TurnCompleted {
                    turn_id: turn.clone(),
                },
            )],
        )
        .await
        .unwrap();

        let state = repo.contact_state().await.unwrap();
        let status = state
            .inbox
            .iter()
            .find(|m| m.relay.kind == SessionRelayKind::SystemStatus)
            .expect("no_reply status");
        let text = status.content.as_text().expect("status text");
        assert!(text.contains("no_reply"), "{text}");
        assert!(
            text.contains("the answer the contact never received"),
            "{text}"
        );
        assert!(text.contains("was not sent as a reply"), "{text}");
    }
}

#[test]
fn a2a_answer_quote_is_bounded_and_ignores_other_turns() {
    let session = SessionId::new();
    let turn = TurnId::new();
    let other = TurnId::new();
    let mut state = ContactState::default();
    state.last_answers.insert(
        session.clone(),
        LastAnswer {
            turn_id: turn.clone(),
            text: "x".repeat(ANSWER_PREVIEW_CHARS * 2),
        },
    );
    let quoted = state.turn_answer(&session, &turn).unwrap();
    assert!(quoted.ends_with('…'), "{quoted}");
    assert_eq!(quoted.chars().count(), ANSWER_PREVIEW_CHARS + 1);
    assert!(state.turn_answer(&session, &other).is_none());
    assert!(state.turn_answer(&SessionId::new(), &turn).is_none());
}

fn legacy_db(path: &std::path::Path, state: &ContactState) {
    let db = rusqlite::Connection::open(path).unwrap();
    db.execute_batch(
        "PRAGMA user_version=7;
        CREATE TABLE a2a_state(id INTEGER PRIMARY KEY CHECK(id=1),body BLOB NOT NULL);",
    )
    .unwrap();
    db.execute(
        "INSERT INTO a2a_state VALUES(1,?)",
        [serde_json::to_vec(state).unwrap()],
    )
    .unwrap();
}

#[tokio::test]
async fn a2a_v7_migration_preserves_blocks_receipts_and_delivery_state() {
    let root = tempfile::tempdir().unwrap();
    let path = root.path().join("dwo.sqlite3");
    let a = record(None);
    let b = record(None);
    let turn = TurnId::new();
    let mut state = ContactState::default();
    let mut first = send(&a, &b, &turn);
    first.request_fingerprint = Some("fingerprint".into());
    first.explicit_resume = true;
    first.content=serde_json::from_value(serde_json::json!([
        {"type":"text","text":"first","annotations":{"priority":0.3},"_meta":{"a":true}},
        {"type":"image","mimeType":"image/jpeg","data":"aQ==","uri":"img:test"},
        {"type":"audio","mimeType":"audio/wav","data":"YQ=="},
        {"type":"resource","resource":{"uri":"file:///text","text":"body","_meta":{"k":"v"}}},
        {"type":"resource","resource":{"uri":"blob:abc","mimeType":"application/octet-stream","blob":"Yg=="}},
        {"type":"resource_link","uri":"file:///file","name":"data","description":"test","title":"file","size":33}
    ])).unwrap();
    let original = state
        .accept(first.clone(), &a.header(), &b.header(), false)
        .unwrap();
    state.update(ContactUpdate::Bind(first.send_id.clone(), TurnId::new()));
    state.consume(&b.info.id, std::slice::from_ref(&first.send_id));
    state.rounds[0].stop_hook_reminded = true;
    state
        .accept(send(&a, &b, &turn), &a.header(), &b.header(), false)
        .unwrap();
    state.inbox[1].last_notice = Some("previous notification".into());
    state.inbox[1].blocked = Some("held_after_turn: cancelled".into());
    state.update(ContactUpdate::Stop(b.info.id.clone(), true));
    state.update(ContactUpdate::Wake(b.info.id.clone(), now_ms()));
    state.last_answers.insert(
        b.info.id.clone(),
        LastAnswer {
            turn_id: turn,
            text: "answer".into(),
        },
    );
    legacy_db(&path, &state);

    for _ in 0..2 {
        let repo = SqliteSessionRepository::new_at(&path).await.unwrap();
        assert_eq!(repo.contact_state().await.unwrap(), state);
        assert_eq!(repo.accept_contact(first.clone()).await.unwrap(), original);
        assert!(repo.due_contacts(now_ms()).await.unwrap().is_empty());
        assert_eq!(
            repo.next_contact_deadline().await.unwrap(),
            Some(state.rounds[0].deadline_ms)
        );
        let db = rusqlite::Connection::open(&path).unwrap();
        assert_eq!(
            db.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))
                .unwrap(),
            8
        );
        assert!(!db.table_exists(None, "a2a_state").unwrap());
        assert_eq!(
            db.query_row("SELECT COUNT(*) FROM a2a_message_parts", [], |r| r
                .get::<_, i64>(0))
                .unwrap(),
            7
        );
    }
}

#[tokio::test]
async fn a2a_invalid_migration_rolls_back_schema_version_and_source() {
    let root = tempfile::tempdir().unwrap();
    let path = root.path().join("dwo.sqlite3");
    let a = record(None);
    let b = record(None);
    let mut state = ContactState::default();
    state
        .accept(
            send(&a, &b, &TurnId::new()),
            &a.header(),
            &b.header(),
            false,
        )
        .unwrap();
    // The second insert fails after both the round and its first message were written.
    state.inbox.push(state.inbox[0].clone());
    legacy_db(&path, &state);
    assert!(SqliteSessionRepository::new_at(&path).await.is_err());
    let db = rusqlite::Connection::open(&path).unwrap();
    let source: Vec<u8> = db
        .query_row("SELECT body FROM a2a_state WHERE id=1", [], |r| r.get(0))
        .unwrap();
    assert_eq!(
        serde_json::from_slice::<ContactState>(&source).unwrap(),
        state
    );
    assert_eq!(
        db.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))
            .unwrap(),
        7
    );
    assert!(!db.table_exists(None, "a2a_inbox").unwrap());
    assert!(!db.table_exists(None, "a2a_rounds").unwrap());
}

#[tokio::test]
async fn a2a_idle_pump_does_no_reads_and_commit_wakes_it() {
    use std::sync::atomic::Ordering;
    use std::time::Duration;
    let (_root, repo, service, mut rx) =
        crate::test_support::test_service_with_channel_model().await;
    let a = record(None);
    let b = record(None);
    repo.save(&a).await.unwrap();
    repo.save(&b).await.unwrap();
    let pump = service.clone();
    let start = repo.read_tasks.load(Ordering::Relaxed);
    let handle = tokio::spawn(async move {
        pump.run_contact_pump().await;
    });
    tokio::time::timeout(Duration::from_secs(5), async {
        while repo.read_tasks.load(Ordering::Relaxed) < start + 3 {
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    })
    .await
    .unwrap();
    let idle = repo.read_tasks.load(Ordering::Relaxed);
    tokio::time::sleep(Duration::from_millis(1250)).await;
    assert_eq!(repo.read_tasks.load(Ordering::Relaxed), idle);
    // No direct actor call. Only the commit notification can start this turn.
    repo.accept_contact(send(&a, &b, &TurnId::new()))
        .await
        .unwrap();
    let _request = crate::test_support::next_request(&mut rx).await;
    assert!(repo.due_contacts(now_ms()).await.unwrap().is_empty());
    handle.abort();
    service.shutdown().await;
}

#[tokio::test]
async fn a2a_pump_recovers_deadline_without_a_new_commit_and_parks_stopped_inbox() {
    use std::time::Duration;
    let root = tempfile::tempdir().unwrap();
    let a = record(None);
    let b = record(None);
    let mut state = ContactState::default();
    let prompt = send(&a, &b, &TurnId::new());
    state
        .accept(prompt.clone(), &a.header(), &b.header(), false)
        .unwrap();
    state.consume(&b.info.id, &[prompt.send_id]);
    state.update(ContactUpdate::Stop(a.info.id.clone(), true));
    state.rounds[0].deadline_ms = now_ms() + 400;
    std::fs::create_dir(root.path().join("sessions")).unwrap();
    legacy_db(&root.path().join("sessions/sessions.sqlite3"), &state);
    let (repo, service) = crate::test_support::test_service_in(root.path()).await;
    repo.save(&a).await.unwrap();
    repo.save(&b).await.unwrap();
    assert_eq!(
        repo.next_contact_deadline().await.unwrap(),
        Some(state.rounds[0].deadline_ms)
    );
    let pump = service.clone();
    let handle = tokio::spawn(async move {
        pump.run_contact_pump().await;
    });
    tokio::time::timeout(Duration::from_secs(5), async {
        while repo.next_contact_deadline().await.unwrap().is_some() {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
    let result = repo.contact_state().await.unwrap();
    assert!(now_ms() >= state.rounds[0].deadline_ms);
    assert_eq!(result.rounds[0].outcome.as_deref(), Some("wait_expired"));
    assert_eq!(result.inbox.len(), 2);
    assert!(result.inbox[1].last_notice.is_some());
    assert!(!result.inbox[1].consumed);
    handle.abort();
    service.shutdown().await;
}

#[tokio::test]
async fn a2a_scoped_queries_and_status_changes_skip_unrelated_bodies() {
    let root = tempfile::tempdir().unwrap();
    let path = root.path().join("dwo.sqlite3");
    let repo = SqliteSessionRepository::new_at(&path).await.unwrap();
    let (a, b, c, d) = (record(None), record(None), record(None), record(None));
    for r in [&a, &b, &c, &d] {
        repo.save(r).await.unwrap();
    }
    let first = send(&a, &b, &TurnId::new());
    let receipt = repo.accept_contact(first.clone()).await.unwrap();
    // Force a decode error if another session or a metadata lookup reads this payload.
    {
        let db = rusqlite::Connection::open(&path).unwrap();
        db.execute_batch(
            "UPDATE a2a_message_parts SET annotations=x'ff';
            CREATE TRIGGER immutable_parts BEFORE UPDATE ON a2a_message_parts BEGIN
            SELECT RAISE(ABORT,'payload was rewritten'); END;",
        )
        .unwrap();
    }
    let meta = repo
        .contact_metadata(&first.send_id)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(meta.receipt, receipt);
    let other = send(&c, &d, &TurnId::new());
    repo.accept_contact(other.clone()).await.unwrap();
    let view = repo.session_contacts(&c.info.id).await.unwrap();
    assert_eq!(view.inbox.len(), 1);
    assert_eq!(view.inbox[0].send_id, other.send_id);
    repo.commit_inbox(
        &b,
        &[ClientTranscriptEvent::new(
            SessionEventPayload::TurnCompleted {
                turn_id: first.turn_id,
            },
        )],
        &[first.send_id],
    )
    .await
    .unwrap();
    let result = repo.round_contacts(&[meta.round_id], true).await.unwrap();
    assert_eq!(result.rounds[0].outcome.as_deref(), Some("no_reply"));
    assert_eq!(result.inbox.len(), 1);
    assert_eq!(result.inbox[0].relay.kind, SessionRelayKind::SystemStatus);
}

#[tokio::test]
async fn a2a_exhausted_wake_budget_defers_until_reset_or_manual_resume() {
    let (_root, repo, service, _rx) = crate::test_support::test_service_with_channel_model().await;
    let (a, b) = (record(None), record(None));
    for r in [&a, &b] {
        repo.save(r).await.unwrap();
    }
    let now = now_ms();
    for _ in 0..32 {
        repo.update_contacts(ContactUpdate::Wake(b.info.id.clone(), now))
            .await
            .unwrap();
    }
    repo.accept_contact(send(&a, &b, &TurnId::new()))
        .await
        .unwrap();
    service.pump_contacts().await.unwrap();
    assert!(repo.due_contacts(now + 3_599_999).await.unwrap().is_empty());
    assert_eq!(repo.due_contacts(now + 3_600_000).await.unwrap().len(), 1);
    repo.update_contacts(ContactUpdate::Stop(b.info.id.clone(), false))
        .await
        .unwrap();
    assert_eq!(repo.due_contacts(now_ms()).await.unwrap().len(), 1);
    service.shutdown().await;
}
