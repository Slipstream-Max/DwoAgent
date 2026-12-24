use std::collections::BTreeMap;
use std::sync::Arc;

use anyhow::{Result, bail};
use dwo_context::{
    ContextManager, ContextMessage, ContextMessages, MessageDescriptor, MessageEntry,
    SessionContext,
};
use rusqlite::{Connection, OptionalExtension, Transaction, params};
use serde::{Deserialize, Serialize};

use crate::{ClientTranscriptEvent, SessionCompaction, SessionHeader, SessionId, SessionRecord};

use super::SqliteSessionRepository;
use super::cas::{
    SqliteMessageStore, load_document, own_document, release_documents, store_document,
};

pub(super) type RecordChanges = (Vec<(MessageEntry, i64)>, Vec<i64>);

#[derive(Serialize, Deserialize)]
struct StoredMessageMetadata {
    descriptor: MessageDescriptor,
    encodings: BTreeMap<String, (u64, u64)>,
}

pub(super) fn sequence(conn: &Connection, id: &SessionId) -> Result<u64> {
    Ok(conn.query_row(
        "SELECT COALESCE(MAX(seq),0) FROM events WHERE session=?1",
        [id.as_str()],
        |row| row.get(0),
    )?)
}

fn read_compactions(conn: &Connection, id: &SessionId) -> Result<Vec<SessionCompaction>> {
    let mut statement = conn.prepare_cached(
        "SELECT id,covered_from_seq,through_seq,applied_at_seq,summary,created_at_ms,trigger
         FROM compactions WHERE session=?1 ORDER BY through_seq,created_at_ms,id",
    )?;
    let rows = statement.query_map([id.as_str()], |row| {
        Ok(SessionCompaction {
            id: row.get(0)?,
            covered_from_seq: row.get(1)?,
            through_seq: row.get(2)?,
            applied_at_seq: row.get(3)?,
            summary: row.get(4)?,
            created_at_ms: row.get(5)?,
            trigger: row.get(6)?,
        })
    })?;
    rows.collect::<rusqlite::Result<Vec<_>>>()
        .map_err(Into::into)
}

/// Rebuild the model-facing messages from the append-only transcript.
///
/// This is the fallback when the materialised context cache is missing. The
/// newest compaction whose `applied_at_seq` is at or before `target_seq` wins;
/// its summary replaces everything through `through_seq`, then the remaining
/// events are replayed in order.
fn rebuild_context(
    conn: &Connection,
    id: &SessionId,
    mut context: SessionContext,
    target_seq: u64,
) -> Result<SessionContext> {
    context.messages = ContextMessages::default();
    // Rewinding the transcript also removes the associated budget messages.
    context.persistent_timing = None;
    let compactions = read_compactions(conn, id)?;
    let latest = compactions
        .iter()
        .filter(|compaction| {
            compaction.applied_at_seq <= target_seq && compaction.through_seq <= target_seq
        })
        .max_by_key(|compaction| {
            (
                compaction.through_seq,
                compaction.applied_at_seq,
                compaction.created_at_ms,
            )
        });
    context.compaction.count = compactions
        .iter()
        .filter(|compaction| compaction.applied_at_seq <= target_seq)
        .count() as u64;
    context.compaction.summary = latest.and_then(|compaction| compaction.summary.clone());
    let mut manager = ContextManager::new(context);
    let start_seq = if let Some(compaction) = latest {
        if let Some(summary) = &compaction.summary {
            manager.append_summary(summary.clone());
        }
        compaction.through_seq.saturating_add(1)
    } else {
        0
    };
    let mut statement = conn.prepare_cached(
        "SELECT document FROM events WHERE session=?1 AND seq>=?2 AND seq<=?3 ORDER BY seq",
    )?;
    let documents = statement
        .query_map(params![id.as_str(), start_seq, target_seq], |row| {
            row.get::<_, i64>(0)
        })?
        .collect::<rusqlite::Result<Vec<_>>>()?;
    for document in documents {
        let event: ClientTranscriptEvent = load_document(conn, document)?;
        match event.payload {
            crate::SessionEventPayload::UserPromptSubmitted { content, relay, .. } => {
                let content = relay
                    .as_ref()
                    .map_or_else(|| content.clone(), |relay| relay.model_content(&content));
                manager.append_user(content);
            }
            crate::SessionEventPayload::AssistantCompleted {
                content,
                reasoning,
                tool_calls,
                ..
            } => {
                let tool_calls = tool_calls
                    .into_iter()
                    .map(|call| {
                        serde_json::json!({
                            "type": "function_call",
                            "call_id": call.tool_call_id,
                            "name": call.tool_name,
                            "arguments": call.raw_input.to_string(),
                        })
                    })
                    .collect();
                manager.append_assistant_with_reasoning(content, reasoning, tool_calls);
            }
            crate::SessionEventPayload::AssistantInterrupted {
                content, reasoning, ..
            } => {
                manager.append_assistant_with_reasoning(content, Some(reasoning), Vec::new());
            }
            crate::SessionEventPayload::ToolCompleted { result, .. } => {
                manager.append_tool(result.context_record());
            }
            crate::SessionEventPayload::Notification { category, data, .. }
                if matches!(
                    category.as_str(),
                    "background_task_exited" | "background_terminal_exited"
                ) =>
            {
                if let Some(model_context) =
                    data.get("modelContext").and_then(serde_json::Value::as_str)
                    && !model_context.is_empty()
                {
                    manager.append_internal(dwo_context::MessageKind::Runtime, model_context);
                }
            }
            _ => {}
        }
    }
    Ok(manager.into_context())
}

impl SqliteSessionRepository {
    pub(super) fn save_record(
        tx: &Transaction<'_>,
        record: &SessionRecord,
        store: &Arc<SqliteMessageStore>,
    ) -> Result<RecordChanges> {
        // Snapshot what this write is about to replace, so the GC below can look
        // at a handful of documents instead of the whole history.
        let previous_entries = {
            let mut stmt = tx
                .prepare_cached("SELECT position,document FROM context_entries WHERE session=?1")?;
            let rows = stmt.query_map([record.info.id.as_str()], |row| {
                Ok((row.get::<_, i64>(0)?, row.get::<_, i64>(1)?))
            })?;
            rows.collect::<rusqlite::Result<Vec<_>>>()?
        };
        let header = serde_json::to_vec(&record.header())?;
        let mut metadata = record.context.clone();
        metadata.messages = ContextMessages::default();
        let context = serde_json::to_vec(&metadata)?;
        tx.execute(
            "INSERT INTO sessions(id,header,context,expires,updated) VALUES(?1,?2,?3,NULL,?4)
           ON CONFLICT(id) DO UPDATE SET header=excluded.header,context=excluded.context,expires=NULL,updated=excluded.updated",
            params![
                record.info.id.as_str(),
                header,
                context,
                record.info.updated_at_ms
            ],
        )?;
        tx.execute(
            "DELETE FROM context_entries WHERE session=?1 AND position>=?2",
            params![record.info.id.as_str(), record.context.messages.len()],
        )?;
        let mut bound = Vec::new();
        let mut written = Vec::with_capacity(record.context.messages.len());
        for (position, entry) in record.context.messages.entries().iter().enumerate() {
            let mut encodings = entry.encoding_hints();
            let id = match entry.persistent_id(&store.identity) {
                Some(id) => id,
                None => {
                    let value = entry.read()?;
                    Self::remember_encoding_hints(entry, &mut encodings, &value)?;
                    store_document(tx, serde_json::to_value(value)?)?
                }
            };
            own_document(tx, &record.info.id, id)?;
            tx.execute(
                "INSERT INTO context_entries VALUES(?1,?2,?3,?4) ON CONFLICT(session,position) DO UPDATE SET document=excluded.document,descriptor=excluded.descriptor WHERE document!=excluded.document OR descriptor!=excluded.descriptor",
                params![
                    record.info.id.as_str(),
                    position,
                    id,
                    serde_json::to_vec(&StoredMessageMetadata {
                        descriptor: (*entry.descriptor).clone(),
                        encodings,
                    })?
                ],
            )?;
            bound.push((entry.clone(), id));
            written.push(id);
        }
        let mut replaced = Vec::new();
        for (position, document) in previous_entries {
            let current = usize::try_from(position)
                .ok()
                .and_then(|position| written.get(position))
                .copied();
            if current != Some(document) {
                replaced.push(document);
            }
        }
        replaced.sort_unstable();
        replaced.dedup();
        Ok((bound, replaced))
    }

    fn remember_encoding_hints(
        entry: &MessageEntry,
        encodings: &mut BTreeMap<String, (u64, u64)>,
        message: &ContextMessage,
    ) -> Result<()> {
        for (format, images) in [
            ("responses-input-text-v1", false),
            ("responses-input-image-v1", true),
        ] {
            // Image bodies have no text-only input encoding. Preserve their
            // content here; model capability checks belong to execution.
            if !images && entry.descriptor.contains_images {
                continue;
            }
            if !encodings.contains_key(format) {
                let hint = dwo_model_client::responses_input_entry_size(message, images)?;
                entry.remember_encoding(format, hint);
                encodings.insert(format.into(), hint);
            }
        }
        Ok(())
    }

    fn load_record(
        conn: &Connection,
        store: &Arc<SqliteMessageStore>,
        id: &SessionId,
    ) -> Result<Option<SessionRecord>> {
        Self::load_record_at(conn, store, id, None)
    }

    fn load_record_at(
        conn: &Connection,
        store: &Arc<SqliteMessageStore>,
        id: &SessionId,
        through_seq: Option<u64>,
    ) -> Result<Option<SessionRecord>> {
        let ids = conn
            .query_row(
                "SELECT header,context FROM sessions WHERE id=?1",
                [id.as_str()],
                |row| Ok((row.get::<_, Vec<u8>>(0)?, row.get::<_, Vec<u8>>(1)?)),
            )
            .optional()?;
        let Some((header, context)) = ids else {
            return Ok(None);
        };
        let header: SessionHeader = serde_json::from_slice(&header)?;
        let mut context: SessionContext = serde_json::from_slice(&context)?;
        let mut stmt = conn.prepare_cached(
            "SELECT document,descriptor FROM context_entries WHERE session=?1 ORDER BY position",
        )?;
        let mut rows = stmt.query([id.as_str()])?;
        let mut entries = Vec::new();
        while let Some(row) = rows.next()? {
            let metadata: StoredMessageMetadata =
                serde_json::from_slice(row.get_ref(1)?.as_blob()?)?;
            entries.push(
                MessageEntry::stored(store.clone(), row.get(0)?, metadata.descriptor)
                    .with_encoding_hints(metadata.encodings),
            );
        }
        if let Some(target_seq) = through_seq {
            context = rebuild_context(conn, id, context, target_seq)?;
        } else if entries.is_empty() {
            let target_seq = sequence(conn, id)?;
            if target_seq > 0 {
                context = rebuild_context(conn, id, context, target_seq)?;
            } else {
                context.messages = ContextMessages::default();
            }
        } else {
            context.messages = ContextMessages::from_entries(entries);
        }
        Ok(Some(SessionRecord::from_header(header, context)))
    }

    async fn headers(&self, archived: bool) -> Result<Vec<SessionHeader>> {
        self.read(move |conn, _| {
            let mut stmt = conn.prepare_cached(
                "SELECT header FROM sessions WHERE archived=?1 ORDER BY updated DESC",
            )?;
            let blobs = stmt
                .query_map([archived], |row| row.get::<_, Vec<u8>>(0))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            blobs
                .into_iter()
                .map(|blob| serde_json::from_slice(&blob).map_err(Into::into))
                .collect()
        })
        .await
    }

    async fn fork_prefix(
        &self,
        source: &SessionId,
        record: &SessionRecord,
        through_seq: Option<u64>,
    ) -> Result<()> {
        let source = source.clone();
        let record = record.clone();
        self.write(move |conn, store| {
            let tx = conn.transaction()?;
            let (bound, _) = Self::save_record(&tx, &record, store)?;
            if let Some(through) = through_seq {
                let through = through as i64;
                tx.execute(
                    "INSERT INTO events
                     SELECT ?1,seq,document,history FROM events
                     WHERE session=?2 AND seq<=?3",
                    params![record.info.id.as_str(), source.as_str(), through],
                )?;
                tx.execute(
                    "INSERT INTO turns(session,ordinal,id,first_seq,summary,spine)
                     SELECT ?1,ordinal,id,first_seq,summary,
                       CASE WHEN EXISTS(
                         SELECT 1 FROM turns AS next_t
                         WHERE next_t.session=turns.session
                           AND next_t.ordinal=turns.ordinal+1
                           AND next_t.first_seq<=?3+1
                       ) THEN spine ELSE NULL END
                     FROM turns
                     WHERE session=?2 AND first_seq<=?3",
                    params![record.info.id.as_str(), source.as_str(), through],
                )?;
                tx.execute(
                    "INSERT INTO compactions(session,id,covered_from_seq,through_seq,applied_at_seq,summary,created_at_ms,trigger)
                     SELECT ?1,id,covered_from_seq,through_seq,applied_at_seq,summary,created_at_ms,trigger
                     FROM compactions WHERE session=?2 AND applied_at_seq<=?3",
                    params![record.info.id.as_str(), source.as_str(), through],
                )?;
            } else {
                tx.execute(
                    "INSERT INTO events SELECT ?1,seq,document,history FROM events WHERE session=?2",
                    params![record.info.id.as_str(), source.as_str()],
                )?;
                tx.execute(
                    "INSERT INTO turns(session,ordinal,id,first_seq,summary,spine)
                     SELECT ?1,ordinal,id,first_seq,summary,spine FROM turns WHERE session=?2",
                    params![record.info.id.as_str(), source.as_str()],
                )?;
                tx.execute(
                    "INSERT INTO compactions(session,id,covered_from_seq,through_seq,applied_at_seq,summary,created_at_ms,trigger)
                     SELECT ?1,id,covered_from_seq,through_seq,applied_at_seq,summary,created_at_ms,trigger
                     FROM compactions WHERE session=?2",
                    params![record.info.id.as_str(), source.as_str()],
                )?;
            }
            super::openui::fork_prefix(&tx,&source,&record.info.id)?;
            tx.execute(
                "INSERT OR IGNORE INTO session_documents SELECT ?1,document FROM events WHERE session=?1",
                [record.info.id.as_str()],
            )?;
            tx.commit()?;
            for (entry, id) in bound {
                entry.bind(store.clone(), id);
            }
            Ok(())
        })
        .await
    }

    pub async fn save(&self, record: &SessionRecord) -> Result<()> {
        self.commit(record, &[]).await.map(|_| ())
    }

    /// Atomically commit context, settings and events; return the durable watermark.
    pub async fn commit(
        &self,
        record: &SessionRecord,
        events: &[ClientTranscriptEvent],
    ) -> Result<u64> {
        self.commit_inbox(record, events, &[]).await
    }

    pub async fn commit_inbox(
        &self,
        record: &SessionRecord,
        events: &[ClientTranscriptEvent],
        consumed: &[String],
    ) -> Result<u64> {
        let record = record.clone();
        let events = events.to_vec();
        let consumed = consumed.to_vec();
        let signal = self.contact_signal.clone();
        self.write(move |conn, store| {
            let tx = conn.transaction()?;
            let wake = super::contacts::events(
                &tx,
                &record.info.id,
                &events,
                record.pending_questionnaire.is_some(),
                &consumed,
            )?;
            let (bound, replaced) = Self::save_record(&tx, &record, store)?;
            for event in &events {
                Self::append_event_only(&tx, &record.info.id, event)?;
            }
            release_documents(&tx, &record.info.id, &replaced)?;
            let seq = sequence(&tx, &record.info.id)?;
            super::contacts::commit(tx, &signal, wake)?;
            for (entry, id) in bound {
                entry.bind(store.clone(), id);
            }
            Ok(seq)
        })
        .await
    }

    pub async fn fork(&self, source: &SessionId, record: &SessionRecord) -> Result<()> {
        self.fork_prefix(source, record, None).await
    }

    /// Copy only the durable prefix through `through_seq` into the new session.
    /// The record's context is rebuilt by the caller at the same watermark.
    pub async fn fork_at(
        &self,
        source: &SessionId,
        record: &SessionRecord,
        through_seq: u64,
    ) -> Result<()> {
        self.fork_prefix(source, record, Some(through_seq)).await
    }

    pub async fn save_header(&self, header: &SessionHeader) -> Result<()> {
        self.commit_header_events(header, &[]).await.map(|_| ())
    }

    pub async fn commit_header_events(
        &self,
        header: &SessionHeader,
        events: &[ClientTranscriptEvent],
    ) -> Result<u64> {
        let header = header.clone();
        let events = events.to_vec();
        let signal = self.contact_signal.clone();
        self.write(move |conn, _| {
            let tx = conn.transaction()?;
            let header_blob = serde_json::to_vec(&header)?;
            if tx.execute(
                "UPDATE sessions SET header=?2,expires=NULL,updated=?3 WHERE id=?1",
                params![
                    header.info.id.as_str(),
                    header_blob,
                    header.info.updated_at_ms
                ],
            )? == 0
            {
                bail!("session {} does not exist", header.info.id);
            }
            let wake = super::contacts::events(
                &tx,
                &header.info.id,
                &events,
                header.pending_questionnaire.is_some(),
                &[],
            )?;
            for event in &events {
                Self::append_event_only(&tx, &header.info.id, event)?;
            }
            let seq = sequence(&tx, &header.info.id)?;
            super::contacts::commit(tx, &signal, wake)?;
            Ok(seq)
        })
        .await
    }

    pub async fn load(&self, id: &SessionId) -> Result<Option<SessionRecord>> {
        let id = id.clone();
        self.read(move |conn, store| Self::load_record(conn, store, &id))
            .await
    }

    /// Rebuild the context as it stood after `through_seq`, without using the
    /// materialised context cache. Used by forks at an arbitrary transcript
    /// position.
    pub async fn load_at(&self, id: &SessionId, through_seq: u64) -> Result<Option<SessionRecord>> {
        let id = id.clone();
        self.read(move |conn, store| Self::load_record_at(conn, store, &id, Some(through_seq)))
            .await
    }

    pub async fn load_header(&self, id: &SessionId) -> Result<Option<SessionHeader>> {
        let id = id.clone();
        self.read(move |conn, _| {
            let blob = conn
                .query_row(
                    "SELECT header FROM sessions WHERE id=?1",
                    [id.as_str()],
                    |row| row.get::<_, Vec<u8>>(0),
                )
                .optional()?;
            blob.map(|blob| serde_json::from_slice(&blob))
                .transpose()
                .map_err(Into::into)
        })
        .await
    }

    pub async fn count(&self) -> Result<usize> {
        self.read(|conn, _| {
            Ok(conn.query_row(
                "SELECT COUNT(*) FROM sessions WHERE archived=0",
                [],
                |row| row.get(0),
            )?)
        })
        .await
    }

    pub async fn list_headers(&self) -> Result<Vec<SessionHeader>> {
        self.headers(false).await
    }

    /// Resolve one bounded inventory change set in a single read transaction.
    /// An archived or deleted ID must disappear from the active inventory.
    pub(crate) async fn active_headers_by_id(
        &self,
        ids: Vec<SessionId>,
    ) -> Result<Vec<SessionHeader>> {
        self.read(move |conn, _| {
            let slots = std::iter::repeat_n("?", ids.len()).collect::<Vec<_>>().join(",");
            let mut stmt = conn.prepare_cached(&format!(
                "SELECT header FROM sessions WHERE archived=0 AND id IN ({slots}) ORDER BY updated DESC"
            ))?;
            let params = rusqlite::params_from_iter(ids.iter().map(SessionId::as_str));
            stmt.query_map(params, |row| row.get::<_, Vec<u8>>(0))?
                .map(|blob| Ok(serde_json::from_slice(&blob?)?))
                .collect()
        })
        .await
    }

    pub async fn list_archived_headers(&self) -> Result<Vec<SessionHeader>> {
        self.headers(true).await
    }

    pub async fn archive(&self, id: &SessionId) -> Result<bool> {
        let id = id.clone();
        let signal = self.contact_signal.clone();
        self.write(move |conn, _| {
            let tx = conn.transaction()?;
            let changed = tx.execute(
                "UPDATE sessions SET archived=1 WHERE id=?1 AND archived=0",
                [id.as_str()],
            )? != 0;
            let wake = changed && super::contacts::unavailable(&tx, &id, "session archived")?;
            super::contacts::commit(tx, &signal, wake)?;
            Ok(changed)
        })
        .await
    }

    pub async fn unarchive(&self, id: &SessionId) -> Result<bool> {
        let id = id.clone();
        self.write(move |conn, _| {
            Ok(conn.execute("UPDATE sessions SET archived=0 WHERE id=?1", [id.as_str()])? != 0)
        })
        .await
    }

    pub async fn is_archived(&self, id: &SessionId) -> Result<bool> {
        let id = id.clone();
        self.read(move |conn, _| {
            Ok(conn
                .query_row(
                    "SELECT archived FROM sessions WHERE id=?1",
                    [id.as_str()],
                    |row| row.get(0),
                )
                .optional()?
                .unwrap_or(false))
        })
        .await
    }

    pub async fn delete(&self, id: &SessionId) -> Result<bool> {
        let id = id.clone();
        let signal = self.contact_signal.clone();
        self.write(move |conn, _| {
            let tx = conn.transaction()?;
            let wake=super::contacts::unavailable(&tx,&id,"session deleted")?;
            tx.execute_batch(
                "CREATE TEMP TABLE IF NOT EXISTS gc_documents(id INTEGER PRIMARY KEY);
                 CREATE TEMP TABLE IF NOT EXISTS gc_chunks(id INTEGER PRIMARY KEY);",
            )?;
            tx.execute(
                "INSERT OR IGNORE INTO gc_documents SELECT document FROM session_documents WHERE session=?1
                UNION SELECT document FROM retired_documents WHERE session=?1",
                [id.as_str()],
            )?;
            let deleted = tx.execute("DELETE FROM sessions WHERE id=?1", [id.as_str()])? != 0;
            tx.execute_batch(
                "DELETE FROM gc_documents WHERE EXISTS(SELECT 1 FROM session_documents WHERE document=gc_documents.id)
                    OR EXISTS(SELECT 1 FROM retired_documents WHERE document=gc_documents.id);
                INSERT OR IGNORE INTO gc_chunks SELECT chunk FROM document_chunks WHERE document IN(SELECT id FROM gc_documents);
                DELETE FROM documents WHERE id IN(SELECT id FROM gc_documents);
                DELETE FROM chunks WHERE id IN(SELECT id FROM gc_chunks) AND NOT EXISTS(SELECT 1 FROM document_chunks WHERE chunk=chunks.id);
                DELETE FROM gc_documents; DELETE FROM gc_chunks;",
            )?;
            super::contacts::commit(tx,&signal,wake)?;
            let _ = conn.execute_batch(
                "DROP TABLE IF EXISTS temp.gc_documents;
                 DROP TABLE IF EXISTS temp.gc_chunks;
                 PRAGMA shrink_memory;",
            );
            Ok(deleted)
        })
        .await
    }

    pub async fn append_compaction(
        &self,
        id: &SessionId,
        compaction: &SessionCompaction,
    ) -> Result<()> {
        let id = id.clone();
        let compaction = compaction.clone();
        self.write(move |conn, _| {
            conn.execute(
                "INSERT OR IGNORE INTO compactions(session,id,covered_from_seq,through_seq,
                 applied_at_seq,summary,created_at_ms,trigger) VALUES(?1,?2,?3,?4,?5,?6,?7,?8)",
                params![
                    id.as_str(),
                    compaction.id.as_str(),
                    compaction.covered_from_seq,
                    compaction.through_seq,
                    compaction.applied_at_seq,
                    compaction.summary,
                    compaction.created_at_ms,
                    compaction.trigger
                ],
            )?;
            Ok(())
        })
        .await
    }

    pub async fn load_compactions(&self, id: &SessionId) -> Result<Vec<SessionCompaction>> {
        let id = id.clone();
        self.read(move |conn, _| read_compactions(conn, &id)).await
    }
}
