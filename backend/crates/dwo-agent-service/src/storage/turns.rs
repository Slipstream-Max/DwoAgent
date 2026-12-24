use anyhow::Result;
use dwo_context::{ContentBlock, MessageContent};
use rusqlite::{Connection, OptionalExtension, Transaction, params};

use crate::{
    ClientTranscriptEvent, MessageId, SessionHeader, SessionId, SessionRecord, SessionTurnSummary,
    TerminalTurnStatus, TurnId,
};

use super::cas::{load_document, own_document, release_documents, store_document};
use super::sessions::sequence;
use super::{
    IndexedTurn, MessageLocation, RepositoryView, SqliteSessionRepository, UserPromptLocation,
};

pub(super) fn apply_turn_index_event(turns: &mut Vec<IndexedTurn>, event: &ClientTranscriptEvent) {
    use crate::SessionEventPayload;

    match &event.payload {
        SessionEventPayload::TurnStarted { turn_id }
            if !turns.iter().any(|entry| entry.summary.turn_id == *turn_id) =>
        {
            turns.push(IndexedTurn {
                summary: SessionTurnSummary {
                    turn_id: turn_id.clone(),
                    started_at_ms: event.recorded_at_ms,
                    user_preview: None,
                    answer_preview: None,
                    terminal_status: None,
                },
            });
        }
        SessionEventPayload::UserPromptSubmitted {
            turn_id, content, ..
        } => {
            if let Some(existing) = turns
                .iter_mut()
                .find(|entry| entry.summary.turn_id == *turn_id)
            {
                if existing.summary.user_preview.is_none() {
                    existing.summary.user_preview = preview_content(content);
                }
            } else {
                turns.push(IndexedTurn {
                    summary: SessionTurnSummary {
                        turn_id: turn_id.clone(),
                        started_at_ms: event.recorded_at_ms,
                        user_preview: preview_content(content),
                        answer_preview: None,
                        terminal_status: None,
                    },
                });
            }
        }
        SessionEventPayload::AssistantCompleted {
            turn_id, content, ..
        }
        | SessionEventPayload::AssistantInterrupted {
            turn_id, content, ..
        } => {
            if let Some(existing) = turns
                .iter_mut()
                .find(|entry| entry.summary.turn_id == *turn_id)
            {
                existing.summary.answer_preview = preview_text(content);
            }
        }
        SessionEventPayload::TurnCompleted { turn_id } => {
            set_terminal_status(turns, turn_id, TerminalTurnStatus::Completed);
        }
        SessionEventPayload::TurnCancelled { turn_id } => {
            set_terminal_status(turns, turn_id, TerminalTurnStatus::Cancelled);
        }
        SessionEventPayload::TurnFailed { turn_id, .. } => {
            set_terminal_status(turns, turn_id, TerminalTurnStatus::Failed);
        }
        _ => {}
    }
}

fn set_terminal_status(turns: &mut [IndexedTurn], turn_id: &TurnId, status: TerminalTurnStatus) {
    if let Some(turn) = turns
        .iter_mut()
        .find(|turn| &turn.summary.turn_id == turn_id)
    {
        turn.summary.terminal_status = Some(status);
    }
}

fn preview_text(text: &str) -> Option<String> {
    let mut chars = text
        .split_whitespace()
        .flat_map(|word| word.chars().chain(std::iter::once(' ')))
        .peekable();
    let preview: String = chars.by_ref().take(100).collect();
    let preview = preview.trim_end();
    if preview.is_empty() {
        return None;
    }
    if chars.peek().is_some() {
        Some(preview.chars().take(97).chain("...".chars()).collect())
    } else {
        Some(preview.to_string())
    }
}

fn preview_content(content: &MessageContent) -> Option<String> {
    content.as_blocks().iter().find_map(|block| match block {
        ContentBlock::Text { text, .. } => preview_text(text),
        _ => None,
    })
}

impl SqliteSessionRepository {
    fn encode_spine_line(event: &ClientTranscriptEvent) -> Result<Option<Vec<u8>>> {
        let Some(slim) = crate::events::slim_event_for_spine(event) else {
            return Ok(None);
        };
        let mut bytes = serde_json::to_vec(&slim)?;
        bytes.push(b'\n');
        Ok(Some(bytes))
    }

    fn decode_spine_blob(blob: &[u8], out: &mut Vec<ClientTranscriptEvent>) -> Result<()> {
        for line in blob.split(|&byte| byte == b'\n') {
            if line.is_empty() {
                continue;
            }
            out.push(serde_json::from_slice(line)?);
        }
        Ok(())
    }

    pub(super) fn append_event_only(
        tx: &Transaction<'_>,
        id: &SessionId,
        event: &ClientTranscriptEvent,
    ) -> Result<()> {
        let seq: i64 = tx.query_row(
            "SELECT COALESCE(MAX(seq),0)+1 FROM events WHERE session=?1",
            [id.as_str()],
            |row| row.get(0),
        )?;
        let document = store_document(tx, serde_json::to_value(event)?)?;
        tx.execute(
            "INSERT INTO events VALUES(?1,?2,?3,?4)",
            params![id.as_str(), seq, document, event.is_history()],
        )?;
        own_document(tx, id, document)?;
        super::openui::index_message(tx, id, seq, event)?;
        let slim_line = Self::encode_spine_line(event)?;
        use crate::SessionEventPayload as E;
        let summary_turn = match &event.payload {
            E::TurnStarted { turn_id }
            | E::UserPromptSubmitted { turn_id, .. }
            | E::AssistantCompleted { turn_id, .. }
            | E::AssistantInterrupted { turn_id, .. }
            | E::TurnCompleted { turn_id }
            | E::TurnCancelled { turn_id }
            | E::TurnFailed { turn_id, .. } => Some(turn_id),
            _ => None,
        };
        if let Some(turn) = summary_turn {
            let existing = tx
                .query_row(
                    "SELECT ordinal,first_seq,summary FROM turns WHERE session=?1 AND id=?2",
                    params![id.as_str(), turn.as_str()],
                    |row| {
                        Ok((
                            row.get::<_, i64>(0)?,
                            row.get::<_, i64>(1)?,
                            row.get::<_, Vec<u8>>(2)?,
                        ))
                    },
                )
                .optional()?;
            let (ordinal, first, mut summaries) = if let Some((ordinal, first, summary)) = existing
            {
                (
                    ordinal,
                    first,
                    vec![IndexedTurn {
                        summary: serde_json::from_slice(&summary)?,
                    }],
                )
            } else {
                let ordinal = tx.query_row(
                    "SELECT COALESCE(MAX(ordinal),0)+1 FROM turns WHERE session=?1",
                    [id.as_str()],
                    |row| row.get::<_, i64>(0),
                )?;
                (ordinal, seq, Vec::new())
            };
            apply_turn_index_event(&mut summaries, event);
            if let Some(summary) = summaries.first() {
                tx.execute(
                    "INSERT INTO turns(session,ordinal,id,first_seq,summary,spine)
                     VALUES(?1,?2,?3,?4,?5,?6)
                     ON CONFLICT(session,ordinal) DO UPDATE SET
                       summary=excluded.summary,
                       spine=CASE
                         WHEN turns.spine IS NULL THEN NULL
                         WHEN excluded.spine IS NULL THEN turns.spine
                         ELSE CAST(turns.spine || excluded.spine AS BLOB)
                       END",
                    params![
                        id.as_str(),
                        ordinal,
                        turn.as_str(),
                        first,
                        serde_json::to_vec(&summary.summary)?,
                        slim_line,
                    ],
                )?;
            }
        } else if let (Some(turn), Some(line)) = (event.payload.turn_id(), slim_line) {
            tx.execute(
                "UPDATE turns
                 SET spine=CASE WHEN spine IS NULL THEN NULL ELSE CAST(spine || ?3 AS BLOB) END
                 WHERE session=?1 AND id=?2",
                params![id.as_str(), turn.as_str(), line],
            )?;
        }
        Ok(())
    }

    fn read_events(
        conn: &Connection,
        id: &SessionId,
        start: i64,
        end: i64,
        history_only: bool,
    ) -> Result<Vec<ClientTranscriptEvent>> {
        let sql = if history_only {
            "SELECT document FROM events WHERE session=?1 AND history=1 AND seq>=?2 AND seq<?3 ORDER BY seq"
        } else {
            "SELECT document FROM events WHERE session=?1 AND seq>=?2 AND seq<?3 ORDER BY seq"
        };
        let mut stmt = conn.prepare_cached(sql)?;
        let ids = stmt
            .query_map(params![id.as_str(), start, end], |row| row.get::<_, i64>(0))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        ids.into_iter()
            .map(|document| load_document(conn, document))
            .collect()
    }

    /// Draft uploads predate the session ID. Match a structured link from a
    /// retained user prompt, never a path mentioned in prose or tool output.
    pub(crate) async fn has_prompt_resource_link(
        &self,
        id: &SessionId,
        uri: String,
    ) -> Result<bool> {
        let id = id.clone();
        self.read(move |conn, _| {
            // The host supplies a percent-encoded file URI with no JSON escapes.
            let mut stmt = conn.prepare_cached(
                "SELECT spine FROM turns WHERE session=?1 AND instr(spine, ?2)>0 ORDER BY ordinal DESC",
            )?;
            let mut rows = stmt.query(params![id.as_str(), uri.as_bytes()])?;
            while let Some(row) = rows.next()? {
                let spine = row.get_ref(0)?.as_bytes()?;
                for line in spine.split(|b| *b == b'\n').filter(|line| !line.is_empty()) {
                    let event: ClientTranscriptEvent = serde_json::from_slice(line)?;
                    if let crate::SessionEventPayload::UserPromptSubmitted { content, .. } = event.payload
                        && content.as_blocks().iter().any(|block| {
                            matches!(block, ContentBlock::ResourceLink { uri: stored, .. } if stored == &uri)
                        })
                    {
                        return Ok(true);
                    }
                }
            }
            Ok(false)
        })
        .await
    }

    /// Find a durable user prompt by its message id.
    pub async fn find_user_prompt(
        &self,
        id: &SessionId,
        message_id: &MessageId,
    ) -> Result<Option<UserPromptLocation>> {
        self.locate_prompt(id, Some(message_id), None).await
    }

    /// Steering makes a turn with multiple prompts ambiguous.
    pub async fn find_turn_user_prompt(
        &self,
        id: &SessionId,
        turn_id: &TurnId,
    ) -> Result<Option<UserPromptLocation>> {
        self.locate_prompt(id, None, Some(turn_id)).await
    }

    /// A durable ID wins even when the client supplied a different turn.
    /// Remember the unique turn fallback while scanning for the exact ID.
    pub(crate) async fn locate_prompt(
        &self,
        id: &SessionId,
        message: Option<&MessageId>,
        fallback_turn: Option<&TurnId>,
    ) -> Result<Option<UserPromptLocation>> {
        let id = id.clone();
        let message = message.cloned();
        let mut fallback_turn = fallback_turn.cloned();
        self.read(move |conn, _| {
            let mut stmt = conn
                .prepare_cached("SELECT seq,document FROM events WHERE session=?1 ORDER BY seq")?;
            let mut rows = stmt.query([id.as_str()])?;
            let mut fallback = None;
            while let Some(row) = rows.next()? {
                let event: ClientTranscriptEvent = load_document(conn, row.get(1)?)?;
                let crate::SessionEventPayload::UserPromptSubmitted {
                    message_id,
                    turn_id,
                    before_step,
                    ..
                } = event.payload
                else {
                    continue;
                };
                let location = UserPromptLocation {
                    seq: row.get::<_, i64>(0)?.max(0) as u64,
                    turn_id,
                    before_step,
                };
                if message.as_ref() == Some(&message_id) {
                    return Ok(Some(location));
                }
                if fallback_turn.as_ref() == Some(&location.turn_id) {
                    if fallback.is_some() {
                        if message.is_none() {
                            return Ok(None);
                        }
                        fallback_turn = None;
                        fallback = None;
                    } else {
                        fallback = Some(location);
                    }
                }
            }
            Ok(fallback)
        })
        .await
    }

    /// Find any durable user or assistant message by id.
    pub async fn find_message(
        &self,
        id: &SessionId,
        message_id: &MessageId,
    ) -> Result<Option<MessageLocation>> {
        Ok(self
            .fork_message(id, Some(message_id))
            .await?
            .map(|(_, at)| at))
    }

    pub async fn latest_fork_message(&self, id: &SessionId) -> Result<Option<MessageId>> {
        Ok(self
            .fork_message(id, None)
            .await?
            .map(|(message, _)| message))
    }

    /// A fork may end at a prompt or a finished answer without pending tools.
    pub(crate) async fn fork_message(
        &self,
        id: &SessionId,
        message: Option<&MessageId>,
    ) -> Result<Option<(MessageId, MessageLocation)>> {
        use crate::SessionEventPayload::{AssistantCompleted, UserPromptSubmitted};
        let id = id.clone();
        let message = message.cloned();
        self.read(move |conn, _| {
            let mut stmt = conn.prepare_cached(if message.is_some() {
                "SELECT seq,document FROM events WHERE session=?1 ORDER BY seq"
            } else {
                "SELECT seq,document FROM events WHERE session=?1 ORDER BY seq DESC"
            })?;
            let mut rows = stmt.query([id.as_str()])?;
            while let Some(row) = rows.next()? {
                let event: ClientTranscriptEvent = load_document(conn, row.get(1)?)?;
                let (message_id, turn_id) = match event.payload {
                    UserPromptSubmitted {
                        message_id,
                        turn_id,
                        ..
                    } => (message_id, turn_id),
                    AssistantCompleted {
                        message_id,
                        turn_id,
                        tool_calls,
                        ..
                    } if tool_calls.is_empty() => (message_id, turn_id),
                    _ => continue,
                };
                if message.as_ref().is_none_or(|target| target == &message_id) {
                    let seq = row.get::<_, i64>(0)?.max(0) as u64;
                    return Ok(Some((message_id, MessageLocation { seq, turn_id })));
                }
            }
            Ok(None)
        })
        .await
    }

    /// Truncate the append-only transcript immediately after `cut_seq`, save the
    /// rebuilt prefix record, and leave the target turn open for a resumed run.
    pub async fn rewind_to_prompt(
        &self,
        id: &SessionId,
        cut_seq: u64,
        record: &SessionRecord,
        turn_id: &TurnId,
    ) -> Result<()> {
        let id = id.clone();
        let record = record.clone();
        let turn_id = turn_id.clone();
        self.write(move |conn, store| {
            let tx = conn.transaction()?;
            let (bound, replaced) = Self::save_record(&tx, &record, store)?;
            let event_documents = {
                let mut statement =
                    tx.prepare_cached("SELECT document FROM events WHERE session=?1 AND seq>?2")?;
                statement
                    .query_map(params![id.as_str(), cut_seq as i64], |row| {
                        row.get::<_, i64>(0)
                    })?
                    .collect::<rusqlite::Result<Vec<_>>>()?
            };
            let target_turn = tx
                .query_row(
                    "SELECT ordinal,first_seq FROM turns WHERE session=?1 AND id=?2",
                    params![id.as_str(), turn_id.as_str()],
                    |row| Ok((row.get::<_, i64>(0)?, row.get::<_, i64>(1)?)),
                )
                .optional()?;

            tx.execute(
                "DELETE FROM events WHERE session=?1 AND seq>?2",
                params![id.as_str(), cut_seq as i64],
            )?;
            tx.execute(
                "DELETE FROM turns WHERE session=?1 AND first_seq>?2",
                params![id.as_str(), cut_seq as i64],
            )?;
            tx.execute(
                "DELETE FROM compactions
                 WHERE session=?1 AND (applied_at_seq>?2 OR through_seq>?2)",
                params![id.as_str(), cut_seq as i64],
            )?;

            if let Some((ordinal, first_seq)) = target_turn {
                let mut indexed = Vec::new();
                let mut spine_bytes = Vec::new();
                let mut statement = tx.prepare_cached(
                    "SELECT document FROM events
                     WHERE session=?1 AND seq>=?2 AND seq<=?3 ORDER BY seq",
                )?;
                let documents = statement
                    .query_map(params![id.as_str(), first_seq, cut_seq as i64], |row| {
                        row.get::<_, i64>(0)
                    })?
                    .collect::<rusqlite::Result<Vec<_>>>()?;
                for document in documents {
                    let event: ClientTranscriptEvent = load_document(&tx, document)?;
                    apply_turn_index_event(&mut indexed, &event);
                    if let Some(slim) = crate::events::slim_event_for_spine(&event) {
                        serde_json::to_writer(&mut spine_bytes, &slim)?;
                        spine_bytes.push(b'\n');
                    }
                }
                if let Some(summary) = indexed
                    .into_iter()
                    .find(|entry| entry.summary.turn_id == turn_id)
                    .map(|entry| entry.summary)
                {
                    tx.execute(
                        "UPDATE turns SET summary=?4, spine=?5
                         WHERE session=?1 AND ordinal=?2 AND id=?3",
                        params![
                            id.as_str(),
                            ordinal,
                            turn_id.as_str(),
                            serde_json::to_vec(&summary)?,
                            spine_bytes,
                        ],
                    )?;
                }
            }

            let mut documents = replaced;
            documents.extend(event_documents);
            release_documents(&tx, &id, &documents)?;
            tx.commit()?;
            for (entry, id) in bound {
                entry.bind(store.clone(), id);
            }
            Ok(())
        })
        .await
    }

    /// Last durable event belonging to `turn_id`; used as a branch watermark.
    pub async fn turn_through_seq(&self, id: &SessionId, turn_id: &TurnId) -> Result<Option<u64>> {
        let id = id.clone();
        let turn_id = turn_id.clone();
        self.read(move |conn, _| {
            let ordinal = conn
                .query_row(
                    "SELECT ordinal FROM turns WHERE session=?1 AND id=?2",
                    params![id.as_str(), turn_id.as_str()],
                    |row| row.get::<_, i64>(0),
                )
                .optional()?;
            let Some(ordinal) = ordinal else {
                return Ok(None);
            };
            let next = conn
                .query_row(
                    "SELECT first_seq FROM turns WHERE session=?1 AND ordinal>?2 ORDER BY ordinal LIMIT 1",
                    params![id.as_str(), ordinal],
                    |row| row.get::<_, i64>(0),
                )
                .optional()?;
            let through = next
                .map(|next| next.saturating_sub(1))
                .unwrap_or_else(|| sequence(conn, &id).unwrap_or(0) as i64);
            Ok(Some(through.max(0) as u64))
        })
        .await
    }

    pub async fn watch_view(&self, id: &SessionId, turns: usize) -> Result<Option<RepositoryView>> {
        let id = id.clone();
        self.read(move |conn, _| {
            let header = conn
                .query_row(
                    "SELECT header FROM sessions WHERE id=?1",
                    [id.as_str()],
                    |row| row.get::<_, Vec<u8>>(0),
                )
                .optional()?;
            let Some(header) = header else {
                return Ok(None);
            };
            let header: SessionHeader = serde_json::from_slice(&header)?;
            let mut stmt = conn
                .prepare_cached("SELECT summary FROM turns WHERE session=?1 ORDER BY ordinal")?;
            let summaries = stmt
                .query_map([id.as_str()], |row| row.get::<_, Vec<u8>>(0))?
                .map(|value| Ok(serde_json::from_slice(&value?)?))
                .collect::<Result<Vec<_>>>()?;
            let transcript = if turns == 0 {
                Vec::new()
            } else {
                let start = conn
                    .query_row(
                        "SELECT first_seq FROM turns WHERE session=?1 ORDER BY ordinal DESC LIMIT 1 OFFSET ?2",
                        params![id.as_str(), turns - 1],
                        |row| row.get::<_, i64>(0),
                    )
                    .optional()?
                    .unwrap_or(0);
                Self::read_events(conn, &id, start, i64::MAX, true)?
            };
            let seq = sequence(conn, &id)?;
            Ok(Some(RepositoryView {
                header,
                turns: summaries,
                transcript,
                seq,
            }))
        })
        .await
    }

    pub async fn append_transcript_event(
        &self,
        id: &SessionId,
        event: &ClientTranscriptEvent,
    ) -> Result<()> {
        self.append_events(id, std::slice::from_ref(event))
            .await
            .map(|_| ())
    }

    pub async fn append_events(
        &self,
        id: &SessionId,
        events: &[ClientTranscriptEvent],
    ) -> Result<u64> {
        let id = id.clone();
        let events = events.to_vec();
        let signal = self.contact_signal.clone();
        self.write(move |conn, _| {
            let tx = conn.transaction()?;
            let mut wake = false;
            if events.iter().any(Self::event_affects_contacts) {
                let pending_q = tx
                    .query_row(
                        "SELECT header FROM sessions WHERE id=?1",
                        [id.as_str()],
                        |row| row.get::<_, Vec<u8>>(0),
                    )
                    .optional()?
                    .and_then(|blob| serde_json::from_slice::<SessionHeader>(&blob).ok())
                    .is_some_and(|header| header.pending_questionnaire.is_some());
                wake = super::contacts::events(&tx, &id, &events, pending_q, &[])?;
            }
            for event in &events {
                Self::append_event_only(&tx, &id, event)?;
            }
            let seq = sequence(&tx, &id)?;
            super::contacts::commit(tx, &signal, wake)?;
            Ok(seq)
        })
        .await
    }

    pub async fn event_sequence(&self, id: &SessionId) -> Result<u64> {
        let id = id.clone();
        self.read(move |conn, _| sequence(conn, &id)).await
    }

    pub async fn read_event(
        &self,
        id: &SessionId,
        seq: u64,
    ) -> Result<Option<crate::SessionEvent>> {
        let id = id.clone();
        self.read(move |conn, _| {
            let document = conn
                .query_row(
                    "SELECT seq,document FROM events WHERE session=?1 AND seq>=?2 ORDER BY seq LIMIT 1",
                    params![id.as_str(), seq],
                    |row| Ok((row.get::<_, u64>(0)?, row.get::<_, i64>(1)?)),
                )
                .optional()?;
            document
                .map(|(actual_seq, document)| {
                    let event: ClientTranscriptEvent = load_document(conn, document)?;
                    Ok(crate::SessionEvent {
                        seq: actual_seq,
                        session_id: id,
                        payload: event.payload,
                    })
                })
                .transpose()
        })
        .await
    }

    pub async fn load_transcript(&self, id: &SessionId) -> Result<Vec<ClientTranscriptEvent>> {
        let id = id.clone();
        self.read(move |conn, _| Self::read_events(conn, &id, 0, i64::MAX, false))
            .await
    }

    pub async fn load_transcript_history(
        &self,
        id: &SessionId,
    ) -> Result<Vec<ClientTranscriptEvent>> {
        let id = id.clone();
        self.read(move |conn, _| Self::read_events(conn, &id, 0, i64::MAX, true))
            .await
    }

    pub async fn load_transcript_tail(
        &self,
        id: &SessionId,
        turns: usize,
    ) -> Result<Vec<ClientTranscriptEvent>> {
        if turns == 0 {
            return Ok(Vec::new());
        }
        let id = id.clone();
        self.read(move |conn, _| {
            let start = conn
                .query_row(
                    "SELECT first_seq FROM turns WHERE session=?1 ORDER BY ordinal DESC LIMIT 1 OFFSET ?2",
                    params![id.as_str(), turns - 1],
                    |row| row.get::<_, i64>(0),
                )
                .optional()?
                .unwrap_or(0);
            Self::read_events(conn, &id, start, i64::MAX, true)
        })
        .await
    }

    pub(crate) async fn latest_turn_id(&self, id: &SessionId) -> Result<Option<TurnId>> {
        let id = id.clone();
        self.read(move |conn, _| {
            conn.query_row(
                "SELECT id FROM turns WHERE session=?1 ORDER BY ordinal DESC LIMIT 1",
                [id.as_str()],
                |row| row.get::<_, String>(0),
            )
            .optional()?
            .map(|id| TurnId::parse(id).map_err(anyhow::Error::msg))
            .transpose()
        })
        .await
    }

    pub async fn list_turns(&self, id: &SessionId) -> Result<Vec<SessionTurnSummary>> {
        let id = id.clone();
        self.read(move |conn, _| {
            let mut stmt =
                conn.prepare_cached("SELECT summary FROM turns WHERE session=?1 ORDER BY ordinal")?;
            stmt.query_map([id.as_str()], |row| row.get::<_, Vec<u8>>(0))?
                .map(|value| Ok(serde_json::from_slice(&value?)?))
                .collect()
        })
        .await
    }

    pub async fn list_turn_spines(&self, id: &SessionId) -> Result<Vec<ClientTranscriptEvent>> {
        let (events, _, _) = self
            .query_turn_spines(id, None, None, usize::MAX, None)
            .await?;
        Ok(events)
    }

    pub async fn query_turn_spines(
        &self,
        id: &SessionId,
        after_turn_id: Option<&TurnId>,
        before_turn_id: Option<&TurnId>,
        limit: usize,
        since_seq: Option<u64>,
    ) -> Result<(Vec<ClientTranscriptEvent>, bool, bool)> {
        let read_id = id.clone();
        let after = after_turn_id.cloned();
        let before = before_turn_id.cloned();
        let limit = limit.max(1);
        let ((events, has_more, reset), backfill) = self
            .read(move |conn, _| {
                let current_seq: i64 = conn.query_row(
                    "SELECT COALESCE(MAX(seq),0) FROM events WHERE session=?1",
                    [read_id.as_str()],
                    |row| row.get(0),
                )?;
                let mut stmt = conn.prepare_cached(
                    "SELECT ordinal,id,first_seq,summary,spine FROM turns WHERE session=?1 ORDER BY ordinal",
                )?;
                let rows = stmt
                    .query_map([read_id.as_str()], |row| {
                        let spine = match row.get_ref(4)? {
                            rusqlite::types::ValueRef::Null => None,
                            rusqlite::types::ValueRef::Blob(bytes)
                            | rusqlite::types::ValueRef::Text(bytes) => Some(bytes.to_vec()),
                            other => {
                                return Err(rusqlite::Error::InvalidColumnType(
                                    4,
                                    "spine".to_string(),
                                    other.data_type(),
                                ));
                            }
                        };
                        Ok((
                            row.get::<_, i64>(0)?,
                            row.get::<_, String>(1)?,
                            row.get::<_, i64>(2)?,
                            row.get::<_, Vec<u8>>(3)?,
                            spine,
                        ))
                    })?
                    .collect::<rusqlite::Result<Vec<_>>>()?;

                let (range_start, range_end, has_more, reset) = if let Some(cursor) = &after {
                    let seq_rewound =
                        since_seq.is_some_and(|known| (current_seq.max(0) as u64) < known);
                    let found = rows
                        .iter()
                        .position(|(_, row_id, _, _, _)| row_id == cursor.as_str());
                    let cursor_terminal = match found {
                        Some(pos) => {
                            let summary: SessionTurnSummary =
                                serde_json::from_slice(&rows[pos].3)?;
                            summary.terminal_status.is_some()
                        }
                        None => false,
                    };
                    if seq_rewound || !cursor_terminal {
                        let start = rows.len().saturating_sub(limit);
                        (start, rows.len(), start > 0, true)
                    } else {
                        let pos = found.expect("checked Some above");
                        (pos + 1, rows.len(), false, false)
                    }
                } else if let Some(anchor) = &before {
                    let end = rows
                        .iter()
                        .position(|(_, row_id, _, _, _)| row_id == anchor.as_str())
                        .unwrap_or(0);
                    let start = end.saturating_sub(limit);
                    (start, end, start > 0, false)
                } else {
                    let start = rows.len().saturating_sub(limit);
                    (start, rows.len(), start > 0, false)
                };

                let mut events = Vec::new();
                let mut backfill = Vec::new();
                for index in range_start..range_end {
                    let (ordinal, _, first_seq, _, spine) = &rows[index];
                    if let Some(blob) = spine {
                        Self::decode_spine_blob(blob, &mut events)?;
                        continue;
                    }
                    let end = rows
                        .get(index + 1)
                        .map(|(_, _, next_first, _, _)| *next_first)
                        .unwrap_or(i64::MAX);
                    let turn_events = Self::read_events(conn, &read_id, *first_seq, end, true)?;
                    let mut blob = Vec::new();
                    for event in &turn_events {
                        if let Some(slim) = crate::events::slim_event_for_spine(event) {
                            serde_json::to_writer(&mut blob, &slim)?;
                            blob.push(b'\n');
                            events.push(slim);
                        }
                    }
                    backfill.push((*ordinal, blob));
                }
                Ok(((events, has_more, reset), backfill))
            })
            .await?;
        if !backfill.is_empty() && !self.read_only {
            let write_id = id.clone();
            let _ = self
                .write(move |conn, _| {
                    let tx = conn.transaction()?;
                    {
                        let mut stmt = tx.prepare_cached(
                            "UPDATE turns SET spine=?3
                             WHERE session=?1 AND ordinal=?2 AND spine IS NULL",
                        )?;
                        for (ordinal, blob) in backfill {
                            stmt.execute(params![write_id.as_str(), ordinal, blob])?;
                        }
                    }
                    tx.commit()?;
                    Ok(())
                })
                .await;
        }
        Ok((events, has_more, reset))
    }

    pub async fn read_events_since(
        &self,
        id: &SessionId,
        after_seq: u64,
        through_seq: u64,
        anchor_turn_id: Option<&TurnId>,
        max_events: usize,
    ) -> Result<Option<Vec<ClientTranscriptEvent>>> {
        if through_seq < after_seq {
            return Ok(None);
        }
        let expected_len = match usize::try_from(through_seq - after_seq) {
            Ok(len) if len <= max_events => len,
            _ => return Ok(None),
        };
        let read_id = id.clone();
        let anchor = anchor_turn_id.cloned();
        self.read(move |conn, _| {
            if let Some(anchor) = &anchor {
                let first_seq = conn
                    .query_row(
                        "SELECT first_seq FROM turns WHERE session=?1 AND id=?2",
                        params![read_id.as_str(), anchor.as_str()],
                        |row| row.get::<_, i64>(0),
                    )
                    .optional()?;
                let Some(first_seq) = first_seq else {
                    return Ok(None);
                };
                if first_seq.max(0) as u64 > after_seq {
                    return Ok(None);
                }
            }
            if expected_len == 0 {
                return Ok(Some(Vec::new()));
            }
            let start = i64::try_from(after_seq.saturating_add(1)).unwrap_or(i64::MAX);
            let end = i64::try_from(through_seq.saturating_add(1)).unwrap_or(i64::MAX);
            let events = Self::read_events(conn, &read_id, start, end, false)?;
            if events.len() != expected_len {
                return Ok(None);
            }
            Ok(Some(events))
        })
        .await
    }

    pub async fn load_turn_window(
        &self,
        id: &SessionId,
        turn_id: &TurnId,
        radius: usize,
    ) -> Result<Vec<ClientTranscriptEvent>> {
        let id = id.clone();
        let turn = turn_id.clone();
        self.read(move |conn, _| {
            let ordinal = conn
                .query_row(
                    "SELECT ordinal FROM turns WHERE session=?1 AND id=?2",
                    params![id.as_str(), turn.as_str()],
                    |row| row.get::<_, i64>(0),
                )
                .optional()?;
            let Some(ordinal) = ordinal else {
                return Ok(Vec::new());
            };
            let radius = i64::try_from(radius).unwrap_or(i64::MAX);
            let start = conn.query_row(
                "SELECT first_seq FROM turns WHERE session=?1 AND ordinal>=?2 ORDER BY ordinal LIMIT 1",
                params![id.as_str(), ordinal.saturating_sub(radius)],
                |row| row.get::<_, i64>(0),
            )?;
            let end = conn
                .query_row(
                    "SELECT first_seq FROM turns WHERE session=?1 AND ordinal>?2 ORDER BY ordinal LIMIT 1",
                    params![id.as_str(), ordinal.saturating_add(radius)],
                    |row| row.get::<_, i64>(0),
                )
                .optional()?
                .unwrap_or(i64::MAX);
            Self::read_events(conn, &id, start, end, true)
        })
        .await
    }
}
