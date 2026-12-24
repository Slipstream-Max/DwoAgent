use std::path::{Path, PathBuf};

use anyhow::{Context, Result};
use rusqlite::{Connection, OpenFlags, params};

use crate::{
    DatabaseStorageStats, DatabaseVacuumResult, ModelUsageDailyRow, ModelUsageDelta, SessionHeader,
    SessionId, SessionStorageStat,
};

use super::SqliteSessionRepository;
use super::cas::configure;

fn sqlite_file_bytes(path: &Path) -> u64 {
    let mut total = std::fs::metadata(path).map_or(0, |m| m.len());
    let os = path.as_os_str();
    for suffix in ["-wal", "-shm"] {
        let mut sidecar = os.to_os_string();
        sidecar.push(suffix);
        total =
            total.saturating_add(std::fs::metadata(PathBuf::from(sidecar)).map_or(0, |m| m.len()));
    }
    total
}

impl SqliteSessionRepository {
    pub async fn session_storage_stats(&self) -> Result<Vec<SessionStorageStat>> {
        let path = self.path.clone();
        tokio::task::spawn_blocking(move || -> Result<Vec<SessionStorageStat>> {
            // Open a dedicated read-only connection so a full table scan never
            // blocks the shared reader mutex used by live session reads.
            let conn = Connection::open_with_flags(&path, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
            configure(&conn)?;

            // Sequential scans avoid the O(N) random B-tree lookups caused by
            // correlated subqueries over hundreds of thousands of documents/chunks.
            let max_chunk_id: i64 = conn.query_row(
                "SELECT COALESCE(MAX(id), 0) FROM chunks",
                [],
                |row| row.get(0),
            )?;
            let mut chunk_sizes = vec![0u64; usize::try_from(max_chunk_id).unwrap_or(0) + 1];
            {
                let mut stmt = conn.prepare("SELECT id, LENGTH(body) FROM chunks")?;
                let mut rows = stmt.query([])?;
                while let Some(row) = rows.next()? {
                    let id: i64 = row.get(0)?;
                    let len: i64 = row.get(1)?;
                    if let (Ok(idx), Ok(bytes)) = (usize::try_from(id), u64::try_from(len))
                        && let Some(slot) = chunk_sizes.get_mut(idx)
                    {
                        *slot = bytes;
                    }
                }
            }

            let max_doc_id: i64 = conn.query_row(
                "SELECT COALESCE(MAX(id), 0) FROM documents",
                [],
                |row| row.get(0),
            )?;
            let mut doc_sizes = vec![0u64; usize::try_from(max_doc_id).unwrap_or(0) + 1];
            {
                let mut stmt = conn.prepare("SELECT id, LENGTH(tree) FROM documents")?;
                let mut rows = stmt.query([])?;
                while let Some(row) = rows.next()? {
                    let id: i64 = row.get(0)?;
                    let len: i64 = row.get(1)?;
                    if let (Ok(idx), Ok(bytes)) = (usize::try_from(id), u64::try_from(len))
                        && let Some(slot) = doc_sizes.get_mut(idx)
                    {
                        *slot = bytes;
                    }
                }
            }

            {
                let mut stmt = conn.prepare("SELECT document, chunk FROM document_chunks")?;
                let mut rows = stmt.query([])?;
                while let Some(row) = rows.next()? {
                    let doc_id: i64 = row.get(0)?;
                    let chunk_id: i64 = row.get(1)?;
                    if let (Ok(d_idx), Ok(c_idx)) =
                        (usize::try_from(doc_id), usize::try_from(chunk_id))
                        && let Some(&c_bytes) = chunk_sizes.get(c_idx)
                        && let Some(slot) = doc_sizes.get_mut(d_idx)
                    {
                        *slot = slot.saturating_add(c_bytes);
                    }
                }
            }

            let mut session_doc_bytes: std::collections::HashMap<String, u64> =
                std::collections::HashMap::new();
            {
                let mut stmt = conn.prepare("SELECT session, document FROM session_documents")?;
                let mut rows = stmt.query([])?;
                while let Some(row) = rows.next()? {
                    let sess = row.get_ref(0)?.as_str()?;
                    let doc_id: i64 = row.get(1)?;
                    if let Ok(d_idx) = usize::try_from(doc_id)
                        && let Some(&d_bytes) = doc_sizes.get(d_idx)
                        && d_bytes > 0
                    {
                        if let Some(total) = session_doc_bytes.get_mut(sess) {
                            *total = total.saturating_add(d_bytes);
                        } else {
                            session_doc_bytes.insert(sess.to_string(), d_bytes);
                        }
                    }
                }
            }

            let mut out = Vec::new();
            {
                let mut stmt = conn.prepare(
                    "SELECT id, header, archived, updated, LENGTH(header) + LENGTH(context) FROM sessions",
                )?;
                let mut rows = stmt.query([])?;
                while let Some(row) = rows.next()? {
                    let id_str: String = row.get(0)?;
                    let header_bytes: Vec<u8> = row.get(1)?;
                    let archived: bool = row.get(2)?;
                    let updated: i64 = row.get(3)?;
                    let base_bytes: i64 = row.get(4)?;
                    let Ok(session_id) = SessionId::parse(id_str) else {
                        continue;
                    };
                    let title = serde_json::from_slice::<SessionHeader>(&header_bytes)
                        .map(|header| header.info.title)
                        .unwrap_or_default();
                    let doc_bytes = session_doc_bytes
                        .get(session_id.as_str())
                        .copied()
                        .unwrap_or(0);
                    let db_bytes = u64::try_from(base_bytes)
                        .unwrap_or(0)
                        .saturating_add(doc_bytes);
                    out.push(SessionStorageStat {
                        session_id,
                        title,
                        archived,
                        updated_at_ms: u64::try_from(updated).unwrap_or(0),
                        db_bytes,
                    });
                }
            }
            out.sort_by(|a, b| {
                b.db_bytes
                    .cmp(&a.db_bytes)
                    .then_with(|| b.updated_at_ms.cmp(&a.updated_at_ms))
            });
            Ok(out)
        })
        .await
        .context("session storage stats task failed")?
    }

    /// Session headers only (no document/chunk size scan).
    pub async fn session_storage_headers(&self) -> Result<Vec<SessionStorageStat>> {
        let path = self.path.clone();
        tokio::task::spawn_blocking(move || -> Result<Vec<SessionStorageStat>> {
            // Same dedicated read-only connection as the full stats scan: no
            // shared reader lock, no document/chunk tables touched.
            let conn = Connection::open_with_flags(&path, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
            configure(&conn)?;
            let mut out = Vec::new();
            let mut stmt = conn.prepare("SELECT id, header, archived, updated FROM sessions")?;
            let mut rows = stmt.query([])?;
            while let Some(row) = rows.next()? {
                let id_str: String = row.get(0)?;
                let header_bytes: Vec<u8> = row.get(1)?;
                let archived: bool = row.get(2)?;
                let updated: i64 = row.get(3)?;
                let Ok(session_id) = SessionId::parse(id_str) else {
                    continue;
                };
                let title = serde_json::from_slice::<SessionHeader>(&header_bytes)
                    .map(|header| header.info.title)
                    .unwrap_or_default();
                out.push(SessionStorageStat {
                    session_id,
                    title,
                    archived,
                    updated_at_ms: u64::try_from(updated).unwrap_or(0),
                    db_bytes: 0,
                });
            }
            Ok(out)
        })
        .await
        .context("session storage headers task failed")?
    }

    pub async fn database_storage_stats(&self) -> Result<DatabaseStorageStats> {
        let path = self.path.clone();
        self.read(move |conn, _| {
            let bytes = sqlite_file_bytes(&path);
            let page_size: i64 = conn.query_row("PRAGMA page_size", [], |row| row.get(0))?;
            let page_count: i64 = conn.query_row("PRAGMA page_count", [], |row| row.get(0))?;
            let freelist_count: i64 =
                conn.query_row("PRAGMA freelist_count", [], |row| row.get(0))?;
            let page_size = u64::try_from(page_size).unwrap_or(0);
            let page_count = u64::try_from(page_count).unwrap_or(0);
            let freelist_count = u64::try_from(freelist_count).unwrap_or(0);
            Ok(DatabaseStorageStats {
                bytes,
                page_size,
                page_count,
                freelist_count,
                freelist_bytes: freelist_count.saturating_mul(page_size),
            })
        })
        .await
    }

    pub async fn vacuum_database(&self) -> Result<DatabaseVacuumResult> {
        let path = self.path.clone();
        self.write(move |conn, _| {
            let before_bytes = sqlite_file_bytes(&path);
            let _ = conn.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);");
            conn.execute_batch("VACUUM;")?;
            let _ = conn.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);");
            let after_bytes = sqlite_file_bytes(&path);
            Ok(DatabaseVacuumResult {
                before_bytes,
                after_bytes,
                reclaimed_bytes: before_bytes.saturating_sub(after_bytes),
            })
        })
        .await
    }

    pub async fn record_model_usage(&self, delta: ModelUsageDelta) -> Result<()> {
        self.write(move |conn, _| {
            let session_id = delta.session_id.to_string();
            conn.execute(
                "INSERT INTO model_usage_daily (
                    date, session_id, model, provider, session_title,
                    input_tokens, cached_tokens, output_tokens, total_tokens,
                    request_count, first_at_ms, last_at_ms
                 ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?11)
                 ON CONFLICT(date, session_id, model) DO UPDATE SET
                    provider = CASE WHEN excluded.provider <> '' THEN excluded.provider ELSE model_usage_daily.provider END,
                    session_title = CASE WHEN excluded.session_title <> '' THEN excluded.session_title ELSE model_usage_daily.session_title END,
                    input_tokens = model_usage_daily.input_tokens + excluded.input_tokens,
                    cached_tokens = model_usage_daily.cached_tokens + excluded.cached_tokens,
                    output_tokens = model_usage_daily.output_tokens + excluded.output_tokens,
                    total_tokens = model_usage_daily.total_tokens + excluded.total_tokens,
                    request_count = model_usage_daily.request_count + excluded.request_count,
                    first_at_ms = CASE
                        WHEN model_usage_daily.first_at_ms = 0 THEN excluded.first_at_ms
                        WHEN excluded.first_at_ms > 0 AND excluded.first_at_ms < model_usage_daily.first_at_ms THEN excluded.first_at_ms
                        ELSE model_usage_daily.first_at_ms
                    END,
                    last_at_ms = MAX(model_usage_daily.last_at_ms, excluded.last_at_ms)",
                params![
                    delta.date,
                    session_id,
                    delta.model,
                    delta.provider,
                    delta.session_title,
                    i64::try_from(delta.input_tokens).unwrap_or(i64::MAX),
                    i64::try_from(delta.cached_tokens).unwrap_or(i64::MAX),
                    i64::try_from(delta.output_tokens).unwrap_or(i64::MAX),
                    i64::try_from(delta.total_tokens).unwrap_or(i64::MAX),
                    i64::try_from(delta.request_count).unwrap_or(i64::MAX),
                    i64::try_from(delta.timestamp_ms).unwrap_or(i64::MAX),
                ],
            )?;
            Ok(())
        })
        .await
    }

    pub async fn query_model_usage_daily(
        &self,
        from_date: &str,
        to_date: &str,
    ) -> Result<Vec<ModelUsageDailyRow>> {
        let from_date = from_date.to_string();
        let to_date = to_date.to_string();
        self.read(move |conn, _| {
            let mut stmt = conn.prepare(
                "SELECT date, session_id, session_title, provider, model,
                        input_tokens, cached_tokens, output_tokens, total_tokens,
                        request_count, first_at_ms, last_at_ms
                 FROM model_usage_daily
                 WHERE date >= ?1 AND date <= ?2
                 ORDER BY date ASC, total_tokens DESC",
            )?;
            let rows = stmt.query_map(params![from_date, to_date], |row| {
                Ok(ModelUsageDailyRow {
                    date: row.get(0)?,
                    session_id: row.get(1)?,
                    session_title: row.get(2)?,
                    provider: row.get(3)?,
                    model: row.get(4)?,
                    input_tokens: u64::try_from(row.get::<_, i64>(5)?).unwrap_or(0),
                    cached_tokens: u64::try_from(row.get::<_, i64>(6)?).unwrap_or(0),
                    output_tokens: u64::try_from(row.get::<_, i64>(7)?).unwrap_or(0),
                    total_tokens: u64::try_from(row.get::<_, i64>(8)?).unwrap_or(0),
                    request_count: u64::try_from(row.get::<_, i64>(9)?).unwrap_or(0),
                    first_at_ms: u64::try_from(row.get::<_, i64>(10)?).unwrap_or(0),
                    last_at_ms: u64::try_from(row.get::<_, i64>(11)?).unwrap_or(0),
                })
            })?;
            let mut out = Vec::new();
            for row in rows {
                out.push(row?);
            }
            Ok(out)
        })
        .await
    }
}
