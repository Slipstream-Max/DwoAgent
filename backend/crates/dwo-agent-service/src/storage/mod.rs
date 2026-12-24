mod artifacts;
mod cas;
mod contacts;
pub mod genui;
mod genui_source;
pub mod openui;
pub(crate) use contacts::Delivery;
mod sessions;
mod stats;
mod turns;

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

use anyhow::{Context, Result, bail};
use rusqlite::{Connection, OpenFlags, OptionalExtension, params};

use crate::{ClientTranscriptEvent, SessionHeader, SessionId, SessionTurnSummary, TurnId};
use cas::{SqliteMessageStore, configure};

#[cfg(test)]
use crate::{SessionCompaction, SessionRecord};
#[cfg(test)]
use cas::CHUNK_CODEC_DEFLATE;
#[cfg(test)]
use dwo_context::MessageStore;

#[derive(Debug, Clone)]
pub struct IndexedTurn {
    pub summary: SessionTurnSummary,
}

/// A durable user prompt location. `seq` is the append-only transcript
/// watermark; the edit path truncates immediately before it.
#[derive(Debug, Clone)]
pub struct UserPromptLocation {
    pub(crate) seq: u64,
    pub(crate) turn_id: TurnId,
    pub(crate) before_step: Option<u64>,
}

/// A durable transcript message (user prompt or assistant answer) that can be
/// used as a fork boundary.
#[derive(Debug, Clone)]
pub struct MessageLocation {
    pub(crate) seq: u64,
    pub(crate) turn_id: TurnId,
}

#[derive(Debug, Clone)]
pub struct RepositoryView {
    pub header: SessionHeader,
    pub turns: Vec<SessionTurnSummary>,
    pub transcript: Vec<ClientTranscriptEvent>,
    pub seq: u64,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SessionStorageStat {
    pub session_id: SessionId,
    pub title: String,
    pub archived: bool,
    pub updated_at_ms: u64,
    pub db_bytes: u64,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DatabaseStorageStats {
    pub bytes: u64,
    pub page_size: u64,
    pub page_count: u64,
    pub freelist_count: u64,
    pub freelist_bytes: u64,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DatabaseVacuumResult {
    pub before_bytes: u64,
    pub after_bytes: u64,
    pub reclaimed_bytes: u64,
}

/// One completed LLM call's token accounting, rolled up into daily buckets.
#[derive(Debug, Clone, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelUsageDelta {
    /// Local date `YYYY-MM-DD`.
    pub date: String,
    pub session_id: SessionId,
    pub session_title: String,
    pub provider: String,
    pub model: String,
    pub input_tokens: u64,
    pub cached_tokens: u64,
    pub output_tokens: u64,
    pub total_tokens: u64,
    pub request_count: u64,
    pub timestamp_ms: u64,
}

/// One persisted `(date, session_id, model)` rollup row from `model_usage_daily`.
#[derive(Debug, Clone, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelUsageDailyRow {
    pub date: String,
    pub session_id: String,
    pub session_title: String,
    pub provider: String,
    pub model: String,
    pub input_tokens: u64,
    pub cached_tokens: u64,
    pub output_tokens: u64,
    pub total_tokens: u64,
    pub request_count: u64,
    pub first_at_ms: u64,
    pub last_at_ms: u64,
}

/// One profile-wide writer and reader. SQLite is private to this repository;
/// callers hold content references, never connections or long read transactions.
pub struct SqliteSessionRepository {
    path: PathBuf,
    read_only: bool,
    writer: Arc<Mutex<Connection>>,
    store: Arc<SqliteMessageStore>,
    #[cfg(test)]
    pub(crate) read_tasks: std::sync::atomic::AtomicU64,
    pub(crate) contact_signal: Arc<tokio::sync::Notify>,
}

#[derive(Clone, Copy)]
enum OpenMode {
    ReadWrite,
    ReadOnly,
}

impl SqliteSessionRepository {
    pub async fn new(root: impl Into<PathBuf>) -> Result<Self> {
        Self::new_at(root.into().join("sessions.sqlite3")).await
    }

    pub async fn new_at(path: impl Into<PathBuf>) -> Result<Self> {
        let path = path.into();
        tokio::task::spawn_blocking(move || Self::open_at(&path, OpenMode::ReadWrite))
            .await
            .context("open session database task failed")?
    }

    /// Open an existing database without creating schema or recovering turns.
    ///
    /// Migration and compaction tools must use this instead of [`Self::new`]:
    /// recovery edits the source database and would close a turn that the live
    /// daemon is still running.
    pub async fn open_read_only(root: impl Into<PathBuf>) -> Result<Self> {
        let root = root.into();
        tokio::task::spawn_blocking(move || {
            Self::open_at(&root.join("sessions.sqlite3"), OpenMode::ReadOnly)
        })
        .await
        .context("open read-only session database task failed")?
    }

    #[cfg(test)]
    pub(crate) fn message_reads(&self) -> u64 {
        self.store.reads.load(std::sync::atomic::Ordering::Relaxed)
    }

    fn open_at(path: &Path, mode: OpenMode) -> Result<Self> {
        let path = path.to_path_buf();
        let read_only = matches!(mode, OpenMode::ReadOnly);
        if read_only {
            if !path.is_file() {
                bail!("missing {}", path.display());
            }
        } else if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)?;
        }
        let mut writer = if read_only {
            Connection::open_with_flags(&path, OpenFlags::SQLITE_OPEN_READ_ONLY)?
        } else {
            Connection::open(&path)?
        };
        configure(&writer)?;
        if !read_only {
            Self::initialize_schema(&mut writer)?;
        }
        let identity = writer
            .query_row("SELECT identity FROM database_info LIMIT 1", [], |row| {
                row.get::<_, String>(0)
            })
            .optional()?;
        let identity = match identity {
            Some(identity) => identity,
            None if read_only => bail!("session database has no database_info row"),
            None => {
                let identity = uuid::Uuid::new_v4().to_string();
                writer.execute("INSERT INTO database_info VALUES(?1)", [&identity])?;
                identity
            }
        };
        let identity = format!("{identity}:{}", path.canonicalize()?.display());
        let reader = Connection::open_with_flags(&path, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
        configure(&reader)?;
        let store = Arc::new(SqliteMessageStore {
            identity,
            reader: Mutex::new(reader),
            #[cfg(test)]
            reads: std::sync::atomic::AtomicU64::new(0),
        });
        if !read_only {
            Self::recover_interrupted_turns(&mut writer)?;
        }
        let _ = writer.execute_batch(
            "DROP TABLE IF EXISTS temp.gc_documents;
             DROP TABLE IF EXISTS temp.gc_chunks;
             PRAGMA shrink_memory;",
        );
        if let Ok(reader) = store.reader.lock() {
            let _ = reader.execute_batch("PRAGMA shrink_memory;");
        }
        unsafe { sqlite3_release_memory(i32::MAX) };
        Ok(Self {
            path,
            read_only,
            writer: Arc::new(Mutex::new(writer)),
            #[cfg(test)]
            read_tasks: std::sync::atomic::AtomicU64::new(0),
            contact_signal: Arc::new(tokio::sync::Notify::new()),
            store,
        })
    }

    pub async fn shrink_memory(&self) {
        let writer = self.writer.clone();
        let store = self.store.clone();
        let _ = tokio::task::spawn_blocking(move || {
            if let Ok(conn) = writer.lock() {
                let _ = conn.execute_batch("PRAGMA shrink_memory;");
            }
            if let Ok(conn) = store.reader.lock() {
                let _ = conn.execute_batch("PRAGMA shrink_memory;");
            }
            unsafe { sqlite3_release_memory(i32::MAX) };
        })
        .await;
    }

    fn initialize_schema(conn: &mut Connection) -> Result<()> {
        conn.execute_batch(
            "PRAGMA journal_mode=WAL;
             PRAGMA synchronous=NORMAL;
             PRAGMA wal_autocheckpoint=1000;
             PRAGMA journal_size_limit=67108864;",
        )?;
        let version: i64 = conn.query_row("PRAGMA user_version", [], |row| row.get(0))?;
        if version > 0 && version < 5 {
            bail!("session database schema v{version} is no longer supported; expected >= 5");
        }
        if version > 8 {
            bail!("session database schema v{version} is newer than supported v8");
        }
        let tx = conn.transaction()?;
        Self::create_schema(&tx)?;
        contacts::migrate(&tx)?;
        openui::migrate(&tx)?;
        genui::migrate(&tx)?;
        if version != 8 {
            tx.pragma_update(None, "user_version", 8)?;
        }
        tx.commit()?;
        // Startup is the only point where no live session can still hold a
        // lazy `MessageEntry` pointing at a retired document.
        Self::gc_retired_documents(conn)?;
        let free_pages: i64 = conn.query_row("PRAGMA freelist_count", [], |row| row.get(0))?;
        let page_size: i64 = conn.query_row("PRAGMA page_size", [], |row| row.get(0))?;
        if free_pages.saturating_mul(page_size) >= 64 * 1024 * 1024 {
            let _ = conn.execute_batch("VACUUM");
        }
        let _ = conn.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);");
        Ok(())
    }

    fn create_schema(conn: &Connection) -> Result<()> {
        conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS database_info(identity TEXT NOT NULL);
          CREATE TABLE IF NOT EXISTS chunks(id INTEGER PRIMARY KEY, hash BLOB NOT NULL UNIQUE, body BLOB NOT NULL, codec INTEGER NOT NULL DEFAULT 0);
          CREATE TABLE IF NOT EXISTS documents(id INTEGER PRIMARY KEY, hash BLOB NOT NULL UNIQUE, tree BLOB NOT NULL,
            tree_codec INTEGER NOT NULL DEFAULT 0);
          CREATE TABLE IF NOT EXISTS document_chunks(document INTEGER NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
            chunk INTEGER NOT NULL REFERENCES chunks(id), PRIMARY KEY(document,chunk));
          CREATE TABLE IF NOT EXISTS sessions(id TEXT PRIMARY KEY, header BLOB NOT NULL,
            context BLOB NOT NULL, archived INTEGER NOT NULL DEFAULT 0,
            expires INTEGER, updated INTEGER NOT NULL);
          CREATE INDEX IF NOT EXISTS session_expiry ON sessions(expires) WHERE archived=0 AND expires IS NOT NULL;
          CREATE INDEX IF NOT EXISTS session_updated ON sessions(archived,updated DESC);
          CREATE TABLE IF NOT EXISTS session_documents(session TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            document INTEGER NOT NULL REFERENCES documents(id), PRIMARY KEY(session,document));
          CREATE TABLE IF NOT EXISTS retired_documents(session TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            document INTEGER NOT NULL REFERENCES documents(id) ON DELETE CASCADE, PRIMARY KEY(session,document));
          CREATE TABLE IF NOT EXISTS context_entries(session TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            position INTEGER NOT NULL, document INTEGER NOT NULL REFERENCES documents(id), descriptor BLOB NOT NULL,
            PRIMARY KEY(session,position));
          CREATE TABLE IF NOT EXISTS events(session TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            seq INTEGER NOT NULL, document INTEGER NOT NULL REFERENCES documents(id), history INTEGER NOT NULL, PRIMARY KEY(session,seq));
          CREATE TABLE IF NOT EXISTS turns(session TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            ordinal INTEGER NOT NULL, id TEXT NOT NULL, first_seq INTEGER NOT NULL, summary BLOB NOT NULL,
            spine BLOB, PRIMARY KEY(session,ordinal), UNIQUE(session,id));
          CREATE TABLE IF NOT EXISTS compactions(session TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            id TEXT NOT NULL, covered_from_seq INTEGER NOT NULL, through_seq INTEGER NOT NULL,
            applied_at_seq INTEGER NOT NULL, summary TEXT, created_at_ms INTEGER NOT NULL, trigger TEXT,
            PRIMARY KEY(session,id));
          CREATE TABLE IF NOT EXISTS model_usage_daily(
            date TEXT NOT NULL,
            session_id TEXT NOT NULL,
            model TEXT NOT NULL,
            provider TEXT NOT NULL DEFAULT '',
            session_title TEXT NOT NULL DEFAULT '',
            input_tokens INTEGER NOT NULL DEFAULT 0,
            cached_tokens INTEGER NOT NULL DEFAULT 0,
            output_tokens INTEGER NOT NULL DEFAULT 0,
            total_tokens INTEGER NOT NULL DEFAULT 0,
            request_count INTEGER NOT NULL DEFAULT 0,
            first_at_ms INTEGER NOT NULL DEFAULT 0,
            last_at_ms INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY(date, session_id, model)
          );
          CREATE INDEX IF NOT EXISTS model_usage_daily_date ON model_usage_daily(date);
          CREATE INDEX IF NOT EXISTS model_usage_daily_session ON model_usage_daily(session_id, date);
          CREATE INDEX IF NOT EXISTS document_owners ON session_documents(document);
          CREATE INDEX IF NOT EXISTS retired_document_owners ON retired_documents(document);
          CREATE INDEX IF NOT EXISTS chunk_owners ON document_chunks(chunk);
          CREATE INDEX IF NOT EXISTS context_documents ON context_entries(document);
          CREATE INDEX IF NOT EXISTS event_documents ON events(document);
          CREATE INDEX IF NOT EXISTS event_history ON events(session,history,seq);
          CREATE INDEX IF NOT EXISTS compaction_positions ON compactions(session,through_seq,applied_at_seq);
          DROP INDEX IF EXISTS session_headers;
          DROP INDEX IF EXISTS session_contexts;
          CREATE TEMP TABLE IF NOT EXISTS gc_documents(id INTEGER PRIMARY KEY);
          CREATE TEMP TABLE IF NOT EXISTS gc_chunks(id INTEGER PRIMARY KEY);",
        )?;
        if !Self::has_column(conn, "turns", "spine")? {
            conn.execute_batch("ALTER TABLE turns ADD COLUMN spine BLOB;")?;
        }
        Ok(())
    }

    fn has_column(conn: &Connection, table: &str, column: &str) -> Result<bool> {
        let mut stmt = conn.prepare(&format!("PRAGMA table_info({table})"))?;
        let mut rows = stmt.query([])?;
        while let Some(row) = rows.next()? {
            if row.get::<_, String>(1)? == column {
                return Ok(true);
            }
        }
        Ok(false)
    }

    fn gc_retired_documents(conn: &Connection) -> Result<()> {
        conn.execute_batch(
            "CREATE TEMP TABLE IF NOT EXISTS gc_documents(id INTEGER PRIMARY KEY);
             CREATE TEMP TABLE IF NOT EXISTS gc_chunks(id INTEGER PRIMARY KEY);
             INSERT OR IGNORE INTO gc_documents SELECT document FROM retired_documents;
             DELETE FROM retired_documents;
             DELETE FROM session_documents
               WHERE NOT EXISTS(SELECT 1 FROM events
                                WHERE session=session_documents.session AND document=session_documents.document)
                 AND NOT EXISTS(SELECT 1 FROM context_entries
                                WHERE session=session_documents.session AND document=session_documents.document);
             INSERT OR IGNORE INTO gc_documents
               SELECT id FROM documents
               WHERE id NOT IN(SELECT document FROM session_documents)
                 AND id NOT IN(SELECT document FROM events)
                 AND id NOT IN(SELECT document FROM context_entries);
             DELETE FROM gc_documents
               WHERE EXISTS(SELECT 1 FROM session_documents WHERE document=gc_documents.id)
                  OR EXISTS(SELECT 1 FROM events WHERE document=gc_documents.id)
                  OR EXISTS(SELECT 1 FROM context_entries WHERE document=gc_documents.id);
             INSERT OR IGNORE INTO gc_chunks
               SELECT chunk FROM document_chunks WHERE document IN(SELECT id FROM gc_documents);
             DELETE FROM documents WHERE id IN(SELECT id FROM gc_documents);
             DELETE FROM chunks
               WHERE id IN(SELECT id FROM gc_chunks)
                 AND NOT EXISTS(SELECT 1 FROM document_chunks WHERE chunk=chunks.id);
             DELETE FROM gc_documents;
             DELETE FROM gc_chunks;",
        )?;
        Ok(())
    }

    fn recover_interrupted_turns(conn: &mut Connection) -> Result<()> {
        let tx = conn.transaction()?;
        // An interrupted actor may have bound a queued steer but never checkpointed it.
        // Re-arm those deliveries before the first scheduler pass.
        tx.execute(
            "UPDATE a2a_inbox SET next_attempt_ms=0 WHERE consumed=0 AND next_attempt_ms IS NULL
            AND COALESCE(blocked,'') NOT GLOB 'held_after_turn:*'
            AND COALESCE(blocked,'') NOT GLOB 'undeliverable:*'",
            [],
        )?;
        let open_turns = {
            // Only the last turn can still be running. Older history may lack
            // lifecycle events; appending its failures now would pollute the tail.
            let mut stmt = tx.prepare(
                "SELECT session,id,summary FROM turns AS t WHERE ordinal=(SELECT MAX(ordinal) FROM turns WHERE session=t.session) ORDER BY session",
            )?;
            let mut rows = stmt.query([])?;
            let mut open_turns = Vec::new();
            while let Some(row) = rows.next()? {
                let session: String = row.get(0)?;
                let turn: String = row.get(1)?;
                let summary: SessionTurnSummary =
                    serde_json::from_slice(row.get_ref(2)?.as_blob()?)?;
                if summary.terminal_status.is_none() {
                    open_turns.push((session, turn));
                }
            }
            open_turns
        };
        if open_turns.is_empty() {
            tx.commit()?;
            return Ok(());
        }

        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis()
            .try_into()
            .unwrap_or(u64::MAX);
        for (session, turn) in open_turns {
            let session = SessionId::parse(session).map_err(anyhow::Error::msg)?;
            let turn = TurnId::parse(turn).map_err(anyhow::Error::msg)?;
            contacts::finish(
                &tx,
                &session,
                &turn,
                "interrupted",
                "Execution interrupted by daemon shutdown; tools are not replayed.",
            )?;
            let header_blob: Vec<u8> = tx.query_row(
                "SELECT header FROM sessions WHERE id=?1",
                [session.as_str()],
                |row| row.get(0),
            )?;
            let mut header: SessionHeader = serde_json::from_slice(&header_blob)?;
            header.info.last_turn_finished_at_ms = Some(now);
            header.info.last_turn_status = Some(crate::TerminalTurnStatus::Failed);
            header.has_conversation = true;
            header.touch();
            let header_blob = serde_json::to_vec(&header)?;
            tx.execute(
                "UPDATE sessions SET header=?2,updated=?3 WHERE id=?1",
                params![session.as_str(), header_blob, header.info.updated_at_ms],
            )?;
            Self::append_event_only(
                &tx,
                &session,
                &ClientTranscriptEvent::new(crate::SessionEventPayload::TurnFailed {
                    turn_id: turn,
                    error: "turn interrupted when the daemon stopped".into(),
                    error_code: Some("daemon_stopped".into()),
                }),
            )?;
        }
        tx.commit()?;
        Ok(())
    }

    async fn write<T: Send + 'static>(
        &self,
        f: impl FnOnce(&mut Connection, &Arc<SqliteMessageStore>) -> Result<T> + Send + 'static,
    ) -> Result<T> {
        let writer = self.writer.clone();
        let store = self.store.clone();
        tokio::task::spawn_blocking(move || {
            let mut conn = writer
                .lock()
                .map_err(|_| anyhow::anyhow!("database writer poisoned"))?;
            f(&mut conn, &store)
        })
        .await
        .context("session database task failed")?
    }

    async fn read<T: Send + 'static>(
        &self,
        f: impl FnOnce(&Connection, &Arc<SqliteMessageStore>) -> Result<T> + Send + 'static,
    ) -> Result<T> {
        #[cfg(test)]
        self.read_tasks
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let store = self.store.clone();
        tokio::task::spawn_blocking(move || {
            let mut reader = store
                .reader
                .lock()
                .map_err(|_| anyhow::anyhow!("database reader poisoned"))?;
            let transaction = reader.transaction()?;
            f(&transaction, &store)
        })
        .await
        .context("session database read failed")?
    }
}

#[cfg(test)]
#[path = "../sqlite_tests.rs"]
mod tests;

unsafe extern "C" {
    fn sqlite3_release_memory(bytes: i32) -> i32;
    #[cfg(windows)]
    fn _heapmin() -> i32;
    #[cfg(target_os = "linux")]
    fn malloc_trim(pad: usize) -> i32;
}

#[cfg(windows)]
unsafe extern "system" {
    fn GetProcessHeap() -> *mut core::ffi::c_void;
    fn HeapCompact(h_heap: *mut core::ffi::c_void, dw_flags: u32) -> usize;
}

/// Reclaim freed SQLite caches and allocator segments back to the OS.
pub fn reclaim_os_heaps() {
    unsafe {
        let _ = sqlite3_release_memory(i32::MAX);
    }
    #[cfg(windows)]
    unsafe {
        let heap = GetProcessHeap();
        if !heap.is_null() {
            let _ = HeapCompact(heap, 0);
        }
        let _ = _heapmin();
    }
    #[cfg(target_os = "linux")]
    unsafe {
        let _ = malloc_trim(0);
    }
}
