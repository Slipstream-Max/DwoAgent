use super::*;
use crate::{
    EndpointId, MessageId, SessionEventPayload, SessionLlmSettings, SessionRelay, SessionRelayKind,
    SessionWorkspace, UserMessageSource,
};
use dwo_context::{ContentBlock, ContextManager, ContextMessage, MessageContent, MessageKind};
use std::sync::atomic::Ordering;

fn record(root: &Path) -> SessionRecord {
    SessionRecord::new(
        SessionId::new(),
        "test".into(),
        SessionWorkspace::External { pwd: root.into() },
        root.into(),
        dwo_tools::SessionMode::Confirm,
        SessionLlmSettings::default(),
    )
}

#[tokio::test]
async fn a2a_transaction_failure_rolls_back_terminal_and_consumption() {
    let root = tempfile::tempdir().unwrap();
    let repo = SqliteSessionRepository::new(root.path()).await.unwrap();
    let a = record(root.path());
    let b = record(root.path());
    for r in [&a, &b] {
        repo.save(r).await.unwrap();
    }
    let turn = TurnId::new();
    repo.accept_contact(crate::a2a::ContactSend {
        explicit_resume: false,
        send_id: "rollback".into(),
        request_fingerprint: None,
        sender: a.info.id.clone(),
        target: b.info.id.clone(),
        origin: EndpointId::new(),
        content: "work".into(),
        turn_id: turn.clone(),
        cancelling: false,
    })
    .await
    .unwrap();
    repo.write(|conn, _| {
        conn.execute_batch("CREATE TRIGGER fail_a2a_event BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT, 'injected crash boundary'); END;")?;
        Ok(())
    }).await.unwrap();
    let done = ClientTranscriptEvent::new(SessionEventPayload::TurnCompleted { turn_id: turn });
    use futures::FutureExt;
    assert!(repo.contact_signal.notified().now_or_never().is_some());
    assert!(
        repo.commit_inbox(&b, &[done.clone()], &["rollback".into()])
            .await
            .is_err()
    );
    assert!(
        repo.contact_signal.notified().now_or_never().is_none(),
        "rollback must not wake delivery"
    );
    let state = repo.contact_state().await.unwrap();
    assert!(state.rounds[0].outcome.is_none());
    assert_eq!(state.inbox.len(), 1);
    assert!(!state.inbox[0].consumed);
    assert!(repo.load_transcript(&b.info.id).await.unwrap().is_empty());
    repo.write(|conn, _| {
        conn.execute_batch("DROP TRIGGER fail_a2a_event")?;
        Ok(())
    })
    .await
    .unwrap();
    repo.commit_inbox(&b, &[done], &["rollback".into()])
        .await
        .unwrap();
    assert!(repo.contact_signal.notified().now_or_never().is_some());
    let state = repo.contact_state().await.unwrap();
    assert_eq!(state.rounds[0].outcome.as_deref(), Some("no_reply"));
    assert!(state.inbox[0].consumed);
    assert_eq!(state.inbox.len(), 2);
}

fn prompt(turn: &TurnId, text: &str) -> ClientTranscriptEvent {
    ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
        message_id: MessageId::new(),
        turn_id: turn.clone(),
        origin: EndpointId::new(),
        content: text.into(),
        source: None,
        relay: None,
        before_step: Some(0),
    })
}

#[tokio::test]
async fn prompt_lookup_keeps_searching_past_ambiguous_steers_and_forks_at_the_last_answer() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let record = record(dir.path());
    repository.save(&record).await.unwrap();
    let id = &record.info.id;
    let turn = TurnId::new();
    let events = [
        prompt(&turn, "first"),
        prompt(&turn, "second"),
        prompt(&turn, "last"),
        completed(&turn, "done"),
        delta(&turn),
    ];
    repository.append_events(id, &events).await.unwrap();
    let SessionEventPayload::UserPromptSubmitted { message_id, .. } = &events[2].payload else {
        unreachable!()
    };
    let located = repository
        .locate_prompt(id, Some(message_id), Some(&turn))
        .await
        .unwrap()
        .unwrap();
    assert_eq!(located.seq, 3);
    assert!(
        repository
            .locate_prompt(id, Some(&MessageId::new()), Some(&turn))
            .await
            .unwrap()
            .is_none()
    );
    let (last, at) = repository.fork_message(id, None).await.unwrap().unwrap();
    assert_eq!(at.seq, 4);
    assert_eq!(at.turn_id, turn);
    assert_eq!(
        repository
            .find_message(id, &last)
            .await
            .unwrap()
            .unwrap()
            .seq,
        at.seq
    );
}

#[tokio::test]
async fn read_event_reports_actual_sequence_after_a_gap() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let record = record(dir.path());
    repository.save(&record).await.unwrap();
    let id = record.info.id.clone();
    let turn = TurnId::new();
    repository
        .append_events(&id, &[prompt(&turn, "first"), prompt(&turn, "second")])
        .await
        .unwrap();
    let deleted = id.clone();
    repository
        .write(move |conn, _| {
            conn.execute(
                "DELETE FROM events WHERE session=?1 AND seq=1",
                [deleted.as_str()],
            )?;
            Ok(())
        })
        .await
        .unwrap();

    let event = repository.read_event(&id, 1).await.unwrap().unwrap();
    assert_eq!(event.seq, 2);
    assert!(
        matches!(event.payload, SessionEventPayload::UserPromptSubmitted { content, .. }
        if content.as_text() == Some("second"))
    );
}

fn delta(turn: &TurnId) -> ClientTranscriptEvent {
    ClientTranscriptEvent::new(SessionEventPayload::AssistantDelta {
        message_id: MessageId::new(),
        turn_id: turn.clone(),
        step_id: 1,
        revision: 1,
        delta: "partial".into(),
    })
}

fn completed(turn: &TurnId, text: &str) -> ClientTranscriptEvent {
    ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
        message_id: MessageId::new(),
        thought_message_id: MessageId::new(),
        turn_id: turn.clone(),
        content: text.into(),
        reasoning: None,
        tool_calls: Vec::new(),
        step_id: Some(0),
    })
}

#[tokio::test]
async fn large_text_chunks_are_deflated_and_read_back_verbatim() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let mut record = record(dir.path());
    let text = "中文🙂x".repeat(20_000);
    record
        .context
        .messages
        .push(ContextMessage::user(text.clone()));
    repository.save(&record).await.unwrap();
    let (codec, stored): (i64, u64) = repository
        .write(|conn, _| {
            Ok(conn.query_row(
                "SELECT codec, length(body) FROM chunks ORDER BY length(body) DESC LIMIT 1",
                [],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )?)
        })
        .await
        .unwrap();
    assert_eq!(codec, CHUNK_CODEC_DEFLATE);
    assert!(
        stored < (text.len() / 2) as u64,
        "deflate must shrink the transcript"
    );
    let loaded = repository.load(&record.info.id).await.unwrap().unwrap();
    assert_eq!(
        loaded.context.messages.read(0).unwrap().content.as_text(),
        Some(text.as_str())
    );
}

#[tokio::test]
async fn header_updates_do_not_create_document_versions() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let mut record = record(dir.path());
    record.context.messages.push(ContextMessage::user("body"));
    repository.save(&record).await.unwrap();

    let documents_before = repository
        .write(|conn, _| {
            Ok(conn.query_row("SELECT COUNT(*) FROM documents", [], |row| {
                row.get::<_, u64>(0)
            })?)
        })
        .await
        .unwrap();
    record.info.title = "renamed".into();
    repository.save_header(&record.header()).await.unwrap();
    let id = record.info.id.clone();
    let (documents_after, retired) = repository
        .write(move |conn, _| {
            Ok((
                conn.query_row("SELECT COUNT(*) FROM documents", [], |row| {
                    row.get::<_, u64>(0)
                })?,
                conn.query_row(
                    "SELECT COUNT(*) FROM retired_documents WHERE session=?1",
                    [id.as_str()],
                    |row| row.get::<_, u64>(0),
                )?,
            ))
        })
        .await
        .unwrap();
    assert_eq!(documents_after, documents_before);
    assert_eq!(retired, 0, "header state must be a single mutable row");
    assert_eq!(
        repository
            .load_header(&record.info.id)
            .await
            .unwrap()
            .unwrap()
            .info
            .title,
        "renamed"
    );
}

#[tokio::test]
async fn deleting_session_reclaims_its_retired_content_and_preserves_shared_bodies() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let mut first = record(dir.path());
    let original = "共享正文🙂".repeat(20_000);
    first
        .context
        .messages
        .push(ContextMessage::user(original.clone()));
    let checkpoint = first.context.clone();
    repository.save(&first).await.unwrap();
    let mut second = first.clone();
    second.info.id = SessionId::new();
    repository.save(&second).await.unwrap();
    first.context.messages = vec![ContextMessage::user("replacement".repeat(20_000))].into();
    repository.save(&first).await.unwrap();
    first.info.title = "new title".into();
    repository.save_header(&first.header()).await.unwrap();
    assert_eq!(
        checkpoint.messages.read(0).unwrap().content.as_text(),
        Some(original.as_str())
    );

    assert!(repository.delete(&first.info.id).await.unwrap());
    let surviving = repository.load(&second.info.id).await.unwrap().unwrap();
    assert_eq!(
        surviving
            .context
            .messages
            .read(0)
            .unwrap()
            .content
            .as_text(),
        Some(original.as_str())
    );
    assert!(repository.delete(&second.info.id).await.unwrap());
    let counts = repository
        .write(|conn, _| {
            Ok((
                conn.query_row("SELECT COUNT(*) FROM documents", [], |row| {
                    row.get::<_, u64>(0)
                })?,
                conn.query_row("SELECT COUNT(*) FROM chunks", [], |row| {
                    row.get::<_, u64>(0)
                })?,
            ))
        })
        .await
        .unwrap();
    assert_eq!(
        counts,
        (0, 0),
        "deletion must reclaim current and retired content after the last owner leaves"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn passive_reads_see_a_committed_snapshot_while_the_writer_is_busy() {
    let dir = tempfile::tempdir().unwrap();
    let repository = Arc::new(SqliteSessionRepository::new(dir.path()).await.unwrap());
    let record = record(dir.path());
    repository.save(&record).await.unwrap();
    let mut header = record.header();
    header.info.title = "pending title".into();
    let (entered, started) = tokio::sync::oneshot::channel();
    let (release, released) = std::sync::mpsc::channel();
    let writer = {
        let repository = repository.clone();
        tokio::spawn(async move {
            repository
                .write(move |conn, _| {
                    let tx = conn.transaction()?;
                    let header_blob = serde_json::to_vec(&header)?;
                    tx.execute(
                        "UPDATE sessions SET header=?2 WHERE id=?1",
                        params![header.info.id.as_str(), header_blob],
                    )?;
                    let _ = entered.send(());
                    released.recv()?;
                    tx.commit()?;
                    Ok(())
                })
                .await
        })
    };
    started.await.unwrap();
    let reading = tokio::time::timeout(std::time::Duration::from_secs(2), async {
        assert_eq!(repository.count().await.unwrap(), 1);
        assert_eq!(
            repository
                .load_header(&record.info.id)
                .await
                .unwrap()
                .unwrap()
                .info
                .title,
            record.info.title
        );
        assert_eq!(
            repository
                .watch_view(&record.info.id, 3)
                .await
                .unwrap()
                .unwrap()
                .header
                .info
                .title,
            record.info.title
        );
    })
    .await;
    release.send(()).unwrap();
    writer.await.unwrap().unwrap();
    reading.expect("passive reads must not wait for the writer lock");
    assert_eq!(
        repository
            .load_header(&record.info.id)
            .await
            .unwrap()
            .unwrap()
            .info
            .title,
        "pending title"
    );
}

#[tokio::test]
async fn commit_releases_shared_bodies_and_reopens_as_metadata_and_references() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let mut record = record(dir.path());
    let message = ContextMessage::user("中文🙂x".repeat(20_000));
    let weak = match &message.content.as_blocks()[0] {
        ContentBlock::Text { text, .. } => Arc::downgrade(text),
        _ => unreachable!(),
    };
    record.context.messages.push(message);
    let checkpoint = record.context.clone();
    repository.save(&record).await.unwrap();
    assert!(
        weak.upgrade().is_none(),
        "committed handles must release their shared resident body"
    );
    assert!(
        checkpoint.messages.entries()[0]
            .persistent_id(repository.store.identity())
            .is_some()
    );
    drop(repository);
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let loaded = repository.load(&record.info.id).await.unwrap().unwrap();
    let mut context = ContextManager::new(loaded.context);
    context.refresh_usage(&[]);
    assert_eq!(
        repository.store.reads.load(Ordering::Relaxed),
        0,
        "loading and accounting must not read message bodies"
    );
    assert_eq!(
        context
            .model_messages()
            .read(0)
            .unwrap()
            .content
            .as_text()
            .unwrap(),
        "中文🙂x".repeat(20_000)
    );
    assert_eq!(repository.store.reads.load(Ordering::Relaxed), 1);
}

#[tokio::test]
async fn image_context_persists_without_requiring_a_text_only_encoding() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let mut record = record(dir.path());
    let content = dwo_context::MessageContent::blocks(vec![
        ContentBlock::text("图片与说明🙂"),
        ContentBlock::image("image/png", "aGVsbG8="),
    ]);
    let message = ContextMessage::user(content.clone());
    assert!(dwo_model_client::responses_input_entry_size(&message, false).is_err());
    let image_hint = dwo_model_client::responses_input_entry_size(&message, true).unwrap();
    record.context.messages.push(message);
    repository.save(&record).await.unwrap();
    drop(record);
    drop(repository);

    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let header = repository.list_headers().await.unwrap().remove(0);
    let loaded = repository.load(&header.info.id).await.unwrap().unwrap();
    let entry = &loaded.context.messages.entries()[0];
    assert_eq!(entry.encoding_hint("responses-input-text-v1"), None);
    assert_eq!(
        entry.encoding_hint("responses-input-image-v1"),
        Some(image_hint)
    );
    assert_eq!(repository.message_reads(), 0);
    assert_eq!(entry.read().unwrap().content, content);
}

#[tokio::test]
async fn native_output_and_transcript_share_chunks_and_preserve_arbitrary_json() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let mut record = record(dir.path());
    let text = "中文🙂x".repeat(20_000);
    let native = serde_json::json!({"type":"message","role":"assistant","content":[{"type":"output_text","text":text}],"unknown":{"Chunks":[7,8]}});
    record
        .context
        .messages
        .push(ContextMessage::response_item(native.clone(), None));
    let turn = TurnId::new();
    let events = vec![
        prompt(&turn, "hello"),
        delta(&turn),
        ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
            message_id: MessageId::new(),
            thought_message_id: MessageId::new(),
            turn_id: turn,
            content: text.clone(),
            reasoning: None,
            tool_calls: Vec::new(),
            step_id: Some(0),
        }),
    ];
    repository.commit(&record, &events).await.unwrap();
    let bytes = repository
        .write(|conn, _| {
            Ok(
                conn.query_row("SELECT SUM(length(body)) FROM chunks", [], |row| {
                    row.get::<_, u64>(0)
                })?,
            )
        })
        .await
        .unwrap();
    assert!(
        bytes <= text.len() as u64,
        "display and native text must share their content chunks"
    );
    assert_eq!(
        record
            .context
            .messages
            .read(0)
            .unwrap()
            .response_item
            .as_ref(),
        Some(&native)
    );
    let history = repository.load_transcript(&record.info.id).await.unwrap();
    assert_eq!(
        serde_json::to_value(history).unwrap(),
        serde_json::to_value(events).unwrap()
    );
    assert_eq!(
        repository
            .load_transcript_tail(&record.info.id, 1)
            .await
            .unwrap()
            .len(),
        2,
        "the UI history window excludes streaming deltas while the explicit full transcript preserves them"
    );
}

#[tokio::test]
async fn read_only_open_does_not_recover_unfinished_turns() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let record = record(dir.path());
    repository.save(&record).await.unwrap();
    let turn = TurnId::new();
    repository
        .append_events(&record.info.id, &[prompt(&turn, "open turn")])
        .await
        .unwrap();
    drop(repository);

    let read_only = SqliteSessionRepository::open_read_only(dir.path())
        .await
        .unwrap();
    assert_eq!(
        read_only
            .load_transcript(&record.info.id)
            .await
            .unwrap()
            .len(),
        1
    );
    assert_eq!(
        read_only.list_turns(&record.info.id).await.unwrap()[0].terminal_status,
        None
    );
    drop(read_only);

    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    assert_eq!(
        repository.list_turns(&record.info.id).await.unwrap()[0].terminal_status,
        Some(crate::TerminalTurnStatus::Failed)
    );
}

#[tokio::test]
async fn rebuilds_context_from_transcript_and_latest_compaction() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let record = record(dir.path());
    repository.save(&record).await.unwrap();
    let turn = TurnId::new();
    repository
        .append_events(
            &record.info.id,
            &[
                prompt(&turn, "one"),
                completed(&turn, "first"),
                prompt(&turn, "two"),
                completed(&turn, "second"),
            ],
        )
        .await
        .unwrap();
    repository
        .append_compaction(
            &record.info.id,
            &SessionCompaction {
                id: "cmp_test".into(),
                covered_from_seq: 1,
                through_seq: 2,
                applied_at_seq: 2,
                summary: Some("summary of one".into()),
                created_at_ms: 1,
                trigger: Some("test".into()),
            },
        )
        .await
        .unwrap();
    // Simulate a lost materialised context cache.
    repository
        .write(|conn, _| {
            conn.execute("DELETE FROM context_entries", [])?;
            Ok(())
        })
        .await
        .unwrap();

    let loaded = repository.load(&record.info.id).await.unwrap().unwrap();
    let texts: Vec<_> = loaded
        .context
        .messages
        .entries()
        .iter()
        .filter_map(|entry| entry.read().ok())
        .map(|message| {
            (
                message.kind,
                message.content.as_text().unwrap_or_default().to_string(),
            )
        })
        .collect();
    assert!(texts.iter().any(
        |(kind, text)| *kind == MessageKind::CompactionSummary && text == "summary of one"
    ));
    assert!(texts.iter().any(|(_, text)| text == "two"));
    assert!(texts.iter().any(|(_, text)| text == "second"));
    assert!(!texts.iter().any(|(_, text)| text == "one"));
    assert!(!texts.iter().any(|(_, text)| text == "first"));

    let earlier = repository
        .load_at(&record.info.id, 3)
        .await
        .unwrap()
        .unwrap();
    let earlier_texts: Vec<_> = earlier
        .context
        .messages
        .entries()
        .iter()
        .filter_map(|entry| entry.read().ok())
        .map(|message| {
            (
                message.kind,
                message.content.as_text().unwrap_or_default().to_string(),
            )
        })
        .collect();
    assert!(earlier_texts.iter().any(|(_, text)| text == "two"));
    assert!(!earlier_texts.iter().any(|(_, text)| text == "second"));
}

#[tokio::test]
async fn rebuilds_relayed_user_prompts_with_the_sender_id() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let record = record(dir.path());
    repository.save(&record).await.unwrap();
    let turn = TurnId::new();
    let relay = SessionRelay {
        session_id: SessionId::parse("session-child").unwrap(),
        title: None,
        kind: SessionRelayKind::Result,
        status: None,
        about_session_id: None,
        model: None,
        reasoning: None,
    };
    repository
        .append_events(
            &record.info.id,
            &[
                ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                    message_id: MessageId::new(),
                    turn_id: turn.clone(),
                    origin: EndpointId::new(),
                    content: "final answer".into(),
                    source: Some(UserMessageSource::Session),
                    relay: Some(relay),
                    before_step: Some(0),
                }),
                completed(&turn, "done"),
            ],
        )
        .await
        .unwrap();
    // Simulate a lost materialised context cache.
    repository
        .write(|conn, _| {
            conn.execute("DELETE FROM context_entries", [])?;
            Ok(())
        })
        .await
        .unwrap();

    let loaded = repository.load(&record.info.id).await.unwrap().unwrap();
    let texts = loaded
        .context
        .messages
        .iter()
        .filter_map(|message| message.ok())
        .filter_map(|message| message.content.as_text().map(str::to_string))
        .collect::<Vec<_>>();
    assert!(
        texts
            .iter()
            .any(|text| text == "session-child：\nfinal answer")
    );
    assert!(
        !texts.iter().any(|text| text == "final answer"),
        "the durable content stays bare; only the model context gets the id"
    );
}

#[tokio::test]
async fn restart_closes_unfinished_turn_once_and_updates_header() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let record = record(dir.path());
    repository.save(&record).await.unwrap();
    let older = TurnId::new();
    repository
        .append_events(
            &record.info.id,
            &[prompt(&older, "older turn without a terminal event")],
        )
        .await
        .unwrap();
    let turn = TurnId::new();
    repository
        .append_events(
            &record.info.id,
            &[prompt(&turn, "interrupted prompt"), delta(&turn)],
        )
        .await
        .unwrap();
    drop(repository);

    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let summary = repository.list_turns(&record.info.id).await.unwrap();
    assert_eq!(summary.len(), 2);
    assert_eq!(
        summary[0].terminal_status, None,
        "recovery must not append old turns to the current history window"
    );
    assert_eq!(
        summary[1].terminal_status,
        Some(crate::TerminalTurnStatus::Failed)
    );
    let header = repository
        .load_header(&record.info.id)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        header.info.last_turn_status,
        Some(crate::TerminalTurnStatus::Failed)
    );
    assert!(header.info.last_turn_finished_at_ms.is_some());
    let transcript = repository.load_transcript(&record.info.id).await.unwrap();
    assert_eq!(transcript.len(), 4);
    assert!(
        matches!(transcript.last().unwrap().payload,SessionEventPayload::TurnFailed {ref turn_id,..} if turn_id==&turn)
    );
    assert_eq!(
        repository
            .load_transcript_tail(&record.info.id, 1)
            .await
            .unwrap()
            .len(),
        2,
        "recovery closes the view turn while keeping streaming deltas exclusive to full transcript"
    );
    drop(repository);

    let reopened = SqliteSessionRepository::new(dir.path()).await.unwrap();
    assert_eq!(
        reopened.event_sequence(&record.info.id).await.unwrap(),
        4,
        "a recovered turn must not produce another failure event on subsequent opens"
    );
    assert_eq!(
        reopened.list_turns(&record.info.id).await.unwrap()[1].terminal_status,
        Some(crate::TerminalTurnStatus::Failed)
    );
}

#[tokio::test]
async fn failed_step_rolls_back_context_events_and_handle_rebinding() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let mut record = record(dir.path());
    repository.save(&record).await.unwrap();
    repository.write(|conn,_| {
        conn.execute_batch("CREATE TEMP TRIGGER reject_test_event BEFORE INSERT ON events BEGIN SELECT RAISE(ABORT,'injected failure'); END;")?;
        Ok(())
    }).await.unwrap();
    record.info.title = "uncommitted".into();
    record
        .context
        .messages
        .push(ContextMessage::user("uncommitted body"));
    assert!(
        repository
            .commit(&record, &[prompt(&TurnId::new(), "uncommitted body")])
            .await
            .is_err()
    );
    assert!(
        record.context.messages.entries()[0]
            .persistent_id(repository.store.identity())
            .is_none()
    );
    let restored = repository.load(&record.info.id).await.unwrap().unwrap();
    assert_eq!(restored.info.title, "test");
    assert!(restored.context.messages.is_empty());
    assert!(
        repository
            .load_transcript(&record.info.id)
            .await
            .unwrap()
            .is_empty()
    );
}

#[tokio::test]
async fn steering_keeps_turn_boundaries_and_windows_and_fork_survives_source_deletion() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let mut record = record(dir.path());
    record
        .context
        .messages
        .push(ContextMessage::user("shared history"));
    repository.save(&record).await.unwrap();
    let mut turns = Vec::new();
    for index in 0..7 {
        let turn = TurnId::new();
        repository
            .append_transcript_event(&record.info.id, &prompt(&turn, &format!("turn {index}")))
            .await
            .unwrap();
        repository
            .append_transcript_event(&record.info.id, &prompt(&turn, "steer"))
            .await
            .unwrap();
        repository
            .append_transcript_event(
                &record.info.id,
                &ClientTranscriptEvent::new(SessionEventPayload::TurnCompleted {
                    turn_id: turn.clone(),
                }),
            )
            .await
            .unwrap();
        turns.push(turn);
    }
    assert_eq!(
        repository.list_turns(&record.info.id).await.unwrap().len(),
        7
    );
    assert_eq!(
        repository
            .load_transcript_tail(&record.info.id, 3)
            .await
            .unwrap()
            .len(),
        9
    );
    assert_eq!(
        repository
            .load_turn_window(&record.info.id, &turns[3], 2)
            .await
            .unwrap()
            .len(),
        15
    );
    let mut fork = record.clone();
    fork.info.id = SessionId::new();
    repository.save(&fork).await.unwrap();
    repository.archive(&record.info.id).await.unwrap();
    assert!(repository.is_archived(&record.info.id).await.unwrap());
    repository.delete(&record.info.id).await.unwrap();
    assert_eq!(
        repository
            .load(&fork.info.id)
            .await
            .unwrap()
            .unwrap()
            .context
            .messages
            .read(0)
            .unwrap()
            .content
            .as_text(),
        Some("shared history")
    );
}

#[tokio::test]
async fn fork_at_a_turn_copies_only_the_context_through_that_turn() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let record = record(dir.path());
    repository.save(&record).await.unwrap();
    let mut turns = Vec::new();
    for index in 0..4 {
        let turn = TurnId::new();
        repository
            .append_transcript_event(&record.info.id, &prompt(&turn, &format!("turn {index}")))
            .await
            .unwrap();
        repository
            .append_transcript_event(
                &record.info.id,
                &ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: turn.clone(),
                    content: format!("answer {index}"),
                    reasoning: None,
                    tool_calls: Vec::new(),
                    step_id: None,
                }),
            )
            .await
            .unwrap();
        repository
            .append_transcript_event(
                &record.info.id,
                &ClientTranscriptEvent::new(SessionEventPayload::TurnCompleted {
                    turn_id: turn.clone(),
                }),
            )
            .await
            .unwrap();
        turns.push(turn);
    }
    let through = repository
        .turn_through_seq(&record.info.id, &turns[1])
        .await
        .unwrap()
        .unwrap();
    let mut fork = record.clone();
    fork.info.id = SessionId::new();
    fork.info.title = "第2轮 test （1）".into();
    repository
        .fork_at(&record.info.id, &fork, through)
        .await
        .unwrap();

    let loaded = repository.load(&fork.info.id).await.unwrap().unwrap();
    let texts = loaded
        .context
        .messages
        .entries()
        .iter()
        .enumerate()
        .filter_map(|(index, _)| {
            loaded
                .context
                .messages
                .read(index)
                .unwrap()
                .content
                .as_text()
                .map(str::to_string)
        })
        .collect::<Vec<_>>();
    assert_eq!(texts, ["turn 0", "answer 0", "turn 1", "answer 1"]);
    assert_eq!(loaded.info.title, "第2轮 test （1）");
    assert_eq!(repository.list_turns(&fork.info.id).await.unwrap().len(), 2);
}

#[tokio::test]
async fn artifacts_follow_retained_turns_even_beyond_the_spine_preview() {
    let dir = tempfile::tempdir().unwrap();
    let repo = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let session = record(dir.path());
    repo.save(&session).await.unwrap();
    let id = &session.info.id;
    let first = TurnId::new();
    let second = TurnId::new();
    let start = |turn: &TurnId| {
        ClientTranscriptEvent::new(SessionEventPayload::TurnStarted {
            turn_id: turn.clone(),
        })
    };
    let change = |path: &str, kind: &str, moved_to: Option<&str>| crate::FileChange {
        path: path.into(),
        kind: kind.into(),
        moved_to: moved_to.map(PathBuf::from),
        added_lines: None,
        removed_lines: None,
    };
    let answer = format!(
        "{}\n[installer](build.apk) ![chart](chart%201.png)\n~~~\n[x](ignored)\n~~~",
        "x".repeat(crate::SPINE_PROSE_MAX_CHARS)
    );
    repo.append_events(
        id,
        &[
            start(&first),
            completed(&first, &answer),
            ClientTranscriptEvent::new(SessionEventPayload::TurnCompleted { turn_id: first }),
            start(&second),
        ],
    )
    .await
    .unwrap();
    let cut = repo.event_sequence(id).await.unwrap();
    repo.append_events(
        id,
        &[
            ClientTranscriptEvent::new(SessionEventPayload::FileChanged {
                turn_id: second.clone(),
                tool_call_id: "edit".into(),
                changes: vec![
                    change("./build.apk", "move", Some("release.apk")),
                    change("chart 1.png", "delete", None),
                    change("README", "add", None),
                ],
                patch: String::new(),
            }),
            completed(
                &second,
                "[again](./README) [outside](https://example.com/doc.pdf)",
            ),
        ],
    )
    .await
    .unwrap();
    assert_eq!(
        repo.session_artifacts(id, dir.path().into()).await.unwrap(),
        ["./README", "release.apk"]
    );
    repo.rewind_to_prompt(id, cut, &session, &second)
        .await
        .unwrap();
    assert_eq!(
        repo.session_artifacts(id, dir.path().into()).await.unwrap(),
        ["chart 1.png", "build.apk"]
    );
}

#[tokio::test]
async fn rewind_to_prompt_keeps_earlier_steps_and_reopens_the_turn() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let record = record(dir.path());
    repository.save(&record).await.unwrap();
    let turn = TurnId::new();
    let first = MessageId::new();
    let second = MessageId::new();
    repository
        .append_events(
            &record.info.id,
            &[
                ClientTranscriptEvent::new(SessionEventPayload::TurnStarted {
                    turn_id: turn.clone(),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                    message_id: first.clone(),
                    turn_id: turn.clone(),
                    origin: EndpointId::new(),
                    content: "first prompt".into(),
                    source: None,
                    relay: None,
                    before_step: Some(0),
                }),
                completed(&turn, "first answer"),
                ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                    message_id: second.clone(),
                    turn_id: turn.clone(),
                    origin: EndpointId::new(),
                    content: "steer prompt".into(),
                    source: None,
                    relay: None,
                    before_step: Some(1),
                }),
                completed(&turn, "steer answer"),
                ClientTranscriptEvent::new(SessionEventPayload::TurnCompleted {
                    turn_id: turn.clone(),
                }),
            ],
        )
        .await
        .unwrap();

    let location = repository
        .find_user_prompt(&record.info.id, &second)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(location.turn_id, turn);
    assert_eq!(location.before_step, Some(1));
    let cut = location.seq.saturating_sub(1);
    let mut prefix = repository
        .load_at(&record.info.id, cut)
        .await
        .unwrap()
        .unwrap();
    prefix.info.turn_count = 1;
    prefix.info.last_turn_status = None;
    prefix.info.last_turn_finished_at_ms = None;
    repository
        .rewind_to_prompt(&record.info.id, cut, &prefix, &turn)
        .await
        .unwrap();

    let transcript = repository.load_transcript(&record.info.id).await.unwrap();
    assert_eq!(transcript.len(), 3);
    assert!(matches!(
        &transcript.last().unwrap().payload,
        SessionEventPayload::AssistantCompleted { content, .. } if content == "first answer"
    ));
    assert!(
        repository
            .find_user_prompt(&record.info.id, &first)
            .await
            .unwrap()
            .is_some()
    );
    assert!(
        repository
            .find_user_prompt(&record.info.id, &second)
            .await
            .unwrap()
            .is_none()
    );
    let summary = repository
        .list_turns(&record.info.id)
        .await
        .unwrap()
        .remove(0);
    assert_eq!(summary.user_preview.as_deref(), Some("first prompt"));
    assert_eq!(summary.answer_preview.as_deref(), Some("first answer"));
    assert_eq!(summary.terminal_status, None);
    let record = repository.load(&record.info.id).await.unwrap().unwrap();
    let texts = record
        .context
        .messages
        .entries()
        .iter()
        .enumerate()
        .filter_map(|(index, _)| {
            record
                .context
                .messages
                .read(index)
                .unwrap()
                .content
                .as_text()
                .map(str::to_string)
        })
        .collect::<Vec<_>>();
    assert_eq!(texts, ["first prompt", "first answer"]);
}

#[tokio::test]
async fn storage_stats_and_vacuum_report_sizes_and_reclaim_freelist() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let mut first = record(dir.path());
    first.info.title = "Large session".to_string();
    let payload = "x".repeat(48_000);
    first
        .context
        .messages
        .push(dwo_context::ContextMessage::user(payload));
    let mut second = record(dir.path());
    second.info.title = "Small session".to_string();
    repository.save(&first).await.unwrap();
    repository.save(&second).await.unwrap();
    let turn = TurnId::new();
    repository
        .append_events(&first.info.id, &[prompt(&turn, &"y".repeat(32_000))])
        .await
        .unwrap();
    repository.archive(&second.info.id).await.unwrap();

    let stats = repository.session_storage_stats().await.unwrap();
    assert_eq!(stats.len(), 2);
    let large = stats
        .iter()
        .find(|s| s.session_id == first.info.id)
        .unwrap();
    let small = stats
        .iter()
        .find(|s| s.session_id == second.info.id)
        .unwrap();
    assert_eq!(large.title, "Large session");
    assert!(!large.archived);
    assert!(large.db_bytes > small.db_bytes);
    assert!(small.archived);

    let db_before = repository.database_storage_stats().await.unwrap();
    assert!(db_before.bytes > 0);
    assert!(db_before.page_size > 0);
    assert!(db_before.page_count > 0);

    repository.delete(&first.info.id).await.unwrap();
    let vacuum = repository.vacuum_database().await.unwrap();
    assert!(vacuum.before_bytes >= vacuum.after_bytes);
    let db_after = repository.database_storage_stats().await.unwrap();
    assert_eq!(db_after.freelist_count, 0);
    assert_eq!(db_after.freelist_bytes, 0);
}

#[tokio::test]
async fn turn_spine_strips_heavy_payloads_preserves_diff_counts_and_backfills_legacy_rows() {
    let dir = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(dir.path()).await.unwrap();
    let session = record(dir.path());
    repository.save(&session).await.unwrap();
    let id = session.info.id.clone();

    let t1 = TurnId::new();
    let t1_prompt_id = MessageId::new();
    let big_image = "A".repeat(16_384);
    let big_reasoning = "thinking step ".repeat(1_500);
    let multi_patch = concat!(
        "diff --git a/src/a.rs b/src/a.rs\n",
        "--- a/src/a.rs\n",
        "+++ b/src/a.rs\n",
        "@@ -1,2 +1,3 @@\n",
        " line1\n",
        "-old_a\n",
        "+new_a1\n",
        "+new_a2\n",
        "diff --git a/src/b.rs b/src/b.rs\n",
        "--- a/src/b.rs\n",
        "+++ b/src/b.rs\n",
        "@@ -10,3 +10,1 @@\n",
        "-old_b1\n",
        "-old_b2\n",
        " keep\n",
    );
    repository
        .append_events(
            &id,
            &[
                ClientTranscriptEvent::new(SessionEventPayload::TurnStarted {
                    turn_id: t1.clone(),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                    message_id: t1_prompt_id.clone(),
                    turn_id: t1.clone(),
                    origin: EndpointId::new(),
                    content: MessageContent::blocks(vec![
                        ContentBlock::text("请重构对话滚动加载"),
                        ContentBlock::image("image/png", big_image.clone()),
                    ]),
                    source: None,
                    relay: None,
                    before_step: Some(0),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::ToolStarted {
                    turn_id: t1.clone(),
                    call: crate::ActiveToolCall {
                        tool_call_id: "call-edit".to_string(),
                        tool_name: "file_edit".to_string(),
                        raw_input: serde_json::json!({
                            "path": "src/a.rs",
                            "patch": "HUGE_RAW_PATCH_PAYLOAD".repeat(400),
                        }),
                        status: "in_progress".to_string(),
                    },
                    step_id: Some(0),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::FileChanged {
                    turn_id: t1.clone(),
                    tool_call_id: "call-edit".to_string(),
                    changes: vec![
                        crate::FileChange {
                            path: PathBuf::from("src/a.rs"),
                            kind: "edit".to_string(),
                            moved_to: None,
                            added_lines: None,
                            removed_lines: None,
                        },
                        crate::FileChange {
                            path: PathBuf::from("src/b.rs"),
                            kind: "edit".to_string(),
                            moved_to: None,
                            added_lines: None,
                            removed_lines: None,
                        },
                    ],
                    patch: multi_patch.to_string(),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::TerminalOpened {
                    turn_id: t1.clone(),
                    tool_call_id: "call-run".to_string(),
                    terminal_id: "term-1".to_string(),
                    summary: Some("Run unit tests".to_string()),
                    command: "cargo test --workspace".to_string(),
                    cwd: dir.path().to_path_buf(),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::TerminalExited {
                    turn_id: t1.clone(),
                    terminal_id: "term-1".to_string(),
                    exit_code: Some(0),
                    status: "exited".to_string(),
                    output: vec![b'o'; 32_768],
                    dropped_bytes: 0,
                }),
                ClientTranscriptEvent::new(SessionEventPayload::ToolCompleted {
                    turn_id: t1.clone(),
                    result: dwo_tools::ToolResult {
                        tool_call_id: "call-run".to_string(),
                        tool_name: "run_task".to_string(),
                        output: serde_json::json!({
                            "status": "completed",
                            "exit_code": 0,
                            "terminal_id": "term-1",
                            "output": "stdout line\n".repeat(2_000),
                        }),
                        model: String::new(),
                        model_context: Vec::new(),
                    },
                    step_id: Some(0),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: t1.clone(),
                    content: "# 重构完成\n\n滚动现在零加载零跳变。".to_string(),
                    reasoning: Some(big_reasoning.clone()),
                    tool_calls: Vec::new(),
                    step_id: Some(1),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::TurnCompleted {
                    turn_id: t1.clone(),
                }),
            ],
        )
        .await
        .unwrap();

    let assert_slimmed = |spine: &[ClientTranscriptEvent]| {
        let prompt_evt = spine
            .iter()
            .find_map(|evt| match &evt.payload {
                SessionEventPayload::UserPromptSubmitted { content, .. } => Some(content),
                _ => None,
            })
            .expect("user prompt in spine");
        assert_eq!(prompt_evt.as_blocks().len(), 2);
        match &prompt_evt.as_blocks()[1] {
            ContentBlock::Image { data, .. } => assert!(data.is_empty()),
            other => panic!("expected image block, got {other:?}"),
        }

        let file_evt = spine
            .iter()
            .find_map(|evt| match &evt.payload {
                SessionEventPayload::FileChanged { changes, patch, .. } => Some((changes, patch)),
                _ => None,
            })
            .expect("file_changed in spine");
        assert!(file_evt.1.is_empty(), "patch must be stripped from spine");
        assert_eq!(file_evt.0[0].added_lines, Some(2));
        assert_eq!(file_evt.0[0].removed_lines, Some(1));
        assert_eq!(file_evt.0[1].added_lines, Some(0));
        assert_eq!(file_evt.0[1].removed_lines, Some(2));

        let exited_output = spine
            .iter()
            .find_map(|evt| match &evt.payload {
                SessionEventPayload::TerminalExited { output, .. } => Some(output),
                _ => None,
            })
            .expect("terminal_exited in spine");
        assert!(exited_output.is_empty());

        let (answer, reasoning) = spine
            .iter()
            .find_map(|evt| match &evt.payload {
                SessionEventPayload::AssistantCompleted {
                    content, reasoning, ..
                } => Some((content.as_str(), reasoning.as_deref())),
                _ => None,
            })
            .expect("assistant_completed in spine");
        assert_eq!(answer, "# 重构完成\n\n滚动现在零加载零跳变。");
        assert_eq!(reasoning, Some("…"));
    };

    let spine = repository.list_turn_spines(&id).await.unwrap();
    assert_slimmed(&spine);

    // Full radius=0 single-turn detail hydration must still return unstripped payloads.
    let full_turn = repository.load_turn_window(&id, &t1, 0).await.unwrap();
    let full_reasoning = full_turn
        .iter()
        .find_map(|evt| match &evt.payload {
            SessionEventPayload::AssistantCompleted { reasoning, .. } => reasoning.as_deref(),
            _ => None,
        })
        .unwrap();
    assert_eq!(full_reasoning, big_reasoning);

    // Simulate a legacy row (`spine IS NULL`) and verify lazy backfill restores it.
    let session_str = id.as_str().to_string();
    repository
        .write(move |conn, _| {
            conn.execute(
                "UPDATE turns SET spine=NULL WHERE session=?1",
                [session_str.as_str()],
            )?;
            Ok(())
        })
        .await
        .unwrap();

    let backfilled = repository.list_turn_spines(&id).await.unwrap();
    assert_slimmed(&backfilled);

    let session_str = id.as_str().to_string();
    let stored_non_null: bool = repository
        .read(move |conn, _| {
            Ok(conn.query_row(
                "SELECT spine IS NOT NULL FROM turns WHERE session=?1 AND ordinal=1",
                [session_str.as_str()],
                |row| row.get(0),
            )?)
        })
        .await
        .unwrap();
    assert!(stored_non_null, "lazy backfill should persist spine blob");
}

#[tokio::test]
async fn spine_truncates_16k_prose_and_supports_paging_and_incremental_events_since() {
    let root = tempfile::tempdir().unwrap();
    let repository = SqliteSessionRepository::new(root.path()).await.unwrap();
    let session = record(root.path());
    let id = session.info.id.clone();
    repository.save(&session).await.unwrap();

    let huge_prompt = "问".repeat(crate::events::SPINE_PROSE_MAX_CHARS + 3000);
    let huge_answer = "答".repeat(crate::events::SPINE_PROSE_MAX_CHARS + 4000);

    let mut turns = Vec::new();
    for idx in 0..4 {
        let turn_id = TurnId::new();
        let prompt_text = if idx == 0 {
            huge_prompt.clone()
        } else {
            format!("prompt-{idx}")
        };
        let answer_text = if idx == 0 {
            huge_answer.clone()
        } else {
            format!("answer-{idx}")
        };
        repository
            .append_events(
                &id,
                &[
                    ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                        message_id: MessageId::new(),
                        turn_id: turn_id.clone(),
                        origin: EndpointId::new(),
                        content: MessageContent::text(&prompt_text),
                        source: None,
                        relay: None,
                        before_step: Some(0),
                    }),
                    ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
                        message_id: MessageId::new(),
                        thought_message_id: MessageId::new(),
                        turn_id: turn_id.clone(),
                        content: answer_text,
                        reasoning: None,
                        tool_calls: Vec::new(),
                        step_id: Some(0),
                    }),
                    ClientTranscriptEvent::new(SessionEventPayload::TurnCompleted {
                        turn_id: turn_id.clone(),
                    }),
                ],
            )
            .await
            .unwrap();
        turns.push(turn_id);
    }

    let seq_after_t3 = repository.event_sequence(&id).await.unwrap();
    assert!(seq_after_t3 > 0);

    // 1. 16K prose cap sets `spine_truncated: true` in Spine while `radius = 0` keeps full text.
    let all_spine = repository.list_turn_spines(&id).await.unwrap();
    let t0_prompt = all_spine
        .iter()
        .find(|ev| {
            matches!(
                &ev.payload,
                SessionEventPayload::UserPromptSubmitted { turn_id, .. } if turn_id == &turns[0]
            )
        })
        .unwrap();
    assert!(t0_prompt.spine_truncated);
    assert_eq!(
        t0_prompt.payload.turn_id().map(TurnId::as_str),
        Some(turns[0].as_str())
    );
    let t0_answer = all_spine
        .iter()
        .find(|ev| {
            matches!(
                &ev.payload,
                SessionEventPayload::AssistantCompleted { turn_id, .. } if turn_id == &turns[0]
            )
        })
        .unwrap();
    assert!(t0_answer.spine_truncated);
    if let SessionEventPayload::AssistantCompleted { content, .. } = &t0_answer.payload {
        assert_eq!(
            content.chars().count(),
            crate::events::SPINE_PROSE_MAX_CHARS + 1
        );
    } else {
        panic!("expected AssistantCompleted");
    }

    let full_t0 = repository
        .load_turn_window(&id, &turns[0], 0)
        .await
        .unwrap();
    assert!(full_t0.iter().all(|ev| !ev.spine_truncated));
    let full_t0_answer = full_t0
        .iter()
        .find_map(|ev| match &ev.payload {
            SessionEventPayload::AssistantCompleted { content, .. } => Some(content.as_str()),
            _ => None,
        })
        .unwrap();
    assert_eq!(full_t0_answer.chars().count(), huge_answer.chars().count());

    // 2. Paging: latest 2 turns (`t2`, `t3`) with `has_more = true`, then older page before `t2`.
    let (latest_spine, latest_has_more, latest_reset) = repository
        .query_turn_spines(&id, None, None, 2, None)
        .await
        .unwrap();
    assert!(latest_has_more);
    assert!(!latest_reset);
    assert!(latest_spine.iter().all(|ev| {
        let tid = ev.payload.turn_id().unwrap();
        tid == &turns[2] || tid == &turns[3]
    }));

    let (older_spine, older_has_more, _) = repository
        .query_turn_spines(&id, None, Some(&turns[2]), 2, None)
        .await
        .unwrap();
    assert!(!older_has_more);
    assert!(older_spine.iter().all(|ev| {
        let tid = ev.payload.turn_id().unwrap();
        tid == &turns[0] || tid == &turns[1]
    }));

    // 3. Incremental `after_turn_id`: 0 events when idle; only `t4` after appending `t4`.
    let (idle_spine, _, idle_reset) = repository
        .query_turn_spines(&id, Some(&turns[3]), None, 100, Some(seq_after_t3))
        .await
        .unwrap();
    assert!(idle_spine.is_empty());
    assert!(!idle_reset);

    let t4 = TurnId::new();
    let seq_after_t4 = repository
        .append_events(
            &id,
            &[
                ClientTranscriptEvent::new(SessionEventPayload::UserPromptSubmitted {
                    message_id: MessageId::new(),
                    turn_id: t4.clone(),
                    origin: EndpointId::new(),
                    content: MessageContent::text("prompt-4"),
                    source: None,
                    relay: None,
                    before_step: Some(0),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
                    message_id: MessageId::new(),
                    thought_message_id: MessageId::new(),
                    turn_id: t4.clone(),
                    content: "answer-4".to_string(),
                    reasoning: None,
                    tool_calls: Vec::new(),
                    step_id: Some(0),
                }),
                ClientTranscriptEvent::new(SessionEventPayload::TurnCompleted {
                    turn_id: t4.clone(),
                }),
            ],
        )
        .await
        .unwrap();

    let (t4_spine, _, t4_reset) = repository
        .query_turn_spines(&id, Some(&turns[3]), None, 100, Some(seq_after_t3))
        .await
        .unwrap();
    assert!(!t4_reset);
    assert_eq!(t4_spine.len(), 3);
    assert!(t4_spine.iter().all(|ev| ev.payload.turn_id() == Some(&t4)));

    let since = repository
        .read_events_since(&id, seq_after_t3, seq_after_t4, Some(&turns[3]), 128)
        .await
        .unwrap()
        .expect("incremental events_since must succeed");
    assert_eq!(since.len(), 3);
    assert!(since.iter().all(|ev| ev.payload.turn_id() == Some(&t4)));

    // 4. Missing/rewound anchor triggers `reset = true` cleanly (`None` for events_since).
    let missing_anchor = TurnId::new();
    let (_, rewound_has_more, rewound_reset) = repository
        .query_turn_spines(&id, Some(&missing_anchor), None, 2, Some(seq_after_t4))
        .await
        .unwrap();
    assert!(rewound_reset);
    assert!(rewound_has_more);
    let since_rewound = repository
        .read_events_since(&id, seq_after_t3, seq_after_t4, Some(&missing_anchor), 128)
        .await
        .unwrap();
    assert!(since_rewound.is_none());
}

#[test]
fn a2a_answer_capacity_evicts_one_old_session_and_preserves_refreshed_answers() {
    let mut db = rusqlite::Connection::open_in_memory().unwrap();
    let tx = db.transaction().unwrap();
    contacts::migrate(&tx).unwrap();
    let ids: Vec<_> = (0..crate::a2a::LAST_ANSWER_CAPACITY)
        .map(|_| SessionId::new())
        .collect();
    let answer = |id: &SessionId, text: &str| {
        let event = ClientTranscriptEvent::new(SessionEventPayload::AssistantCompleted {
            message_id: MessageId::new(),
            thought_message_id: MessageId::new(),
            turn_id: TurnId::new(),
            content: text.into(),
            reasoning: None,
            tool_calls: vec![],
            step_id: Some(0),
        });
        assert!(!contacts::events(&tx, id, &[event], false, &[]).unwrap());
    };
    for id in &ids {
        answer(id, "original");
    }
    answer(&ids[0], "refreshed");
    answer(&SessionId::new(), "new");
    let count: usize = tx
        .query_row("SELECT COUNT(*) FROM a2a_last_answers", [], |r| r.get(0))
        .unwrap();
    assert_eq!(count, ids.len());
    let kept: String = tx
        .query_row(
            "SELECT answer FROM a2a_last_answers WHERE session_id=?",
            [ids[0].as_str()],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(kept, "refreshed");
    let evicted: bool = tx
        .query_row(
            "SELECT NOT EXISTS(SELECT 1 FROM a2a_last_answers WHERE session_id=?)",
            [ids[1].as_str()],
            |r| r.get(0),
        )
        .unwrap();
    assert!(evicted);
}

#[path = "openui_tests.rs"]
mod openui_tests;
