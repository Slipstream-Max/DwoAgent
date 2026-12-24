//! Session-scoped user state. The program belongs to the original assistant
//! message. Only its byte range and the user's overrides are indexed here.
use super::{SqliteSessionRepository, cas::load_document};
use crate::{ClientTranscriptEvent, SessionEventPayload, SessionId};
use anyhow::{Context, Result, ensure};
use rusqlite::{OptionalExtension, Transaction, params};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

const PAGE: usize = 16;
const MAX_STATE: usize = 64 * 1024;

pub(super) fn migrate(tx: &Transaction<'_>) -> Result<()> {
    let existing = tx.table_exists(None, "openui_views")?;
    tx.execute_batch(
        "CREATE TABLE IF NOT EXISTS openui_views(
            session TEXT NOT NULL, seq INTEGER NOT NULL,
            message TEXT NOT NULL, block INTEGER NOT NULL,
            start INTEGER NOT NULL, end INTEGER NOT NULL,
            recorded INTEGER NOT NULL, revision INTEGER NOT NULL DEFAULT 0,
            state TEXT NOT NULL DEFAULT '{}',
            PRIMARY KEY(session,seq,block), UNIQUE(session,message,block),
            FOREIGN KEY(session,seq) REFERENCES events(session,seq) ON DELETE CASCADE);
        CREATE TABLE IF NOT EXISTS openui_pending(
            session TEXT PRIMARY KEY REFERENCES sessions(id) ON DELETE CASCADE, through_seq INTEGER NOT NULL);"
    )?;
    // Don't inflate every saved transcript on daemon startup. Read an old
    // session once, when a client actually opens it.
    if !existing {
        tx.execute(
            "INSERT INTO openui_pending SELECT session,max(seq) FROM events GROUP BY session",
            [],
        )?;
    }
    Ok(())
}

pub(super) fn fork_prefix(tx: &Transaction<'_>, from: &SessionId, to: &SessionId) -> Result<()> {
    let ids = params![from.as_str(), to.as_str()];
    tx.execute(
        "INSERT INTO openui_views(session,seq,message,block,start,end,recorded,revision,state)
        SELECT ?2,v.seq,v.message,v.block,v.start,v.end,v.recorded,v.revision,v.state
        FROM openui_views v JOIN events e ON e.session=?2 AND e.seq=v.seq WHERE v.session=?1",
        ids,
    )?;
    tx.execute(
        "INSERT INTO openui_pending SELECT ?2,through_seq FROM openui_pending WHERE session=?1",
        ids,
    )?;
    Ok(())
}

// Match the client's splitOpenUi rules, including nested examples, Windows
// newlines and raw programs. No Genui code is evaluated on the server.
fn blocks(text: &str) -> Vec<(usize, usize)> {
    if text
        .trim_start()
        .strip_prefix("root")
        .and_then(|s| s.trim_start().strip_prefix('='))
        .and_then(|s| {
            let tail = s.trim_start();
            ["Stack", "Dashboard", "Col"]
                .iter()
                .find_map(|name| tail.strip_prefix(name))
        })
        .is_some_and(|s| s.trim_start().starts_with('('))
    {
        return vec![(text.len() - text.trim_start().len(), text.trim_end().len())];
    }
    let mut spans = vec![];
    let mut open: Option<(&str, Option<usize>)> = None;
    let mut at = 0;
    for line in text.split_inclusive('\n') {
        let body = line.trim_start_matches(' ');
        let end = at + line.len();
        if line.len() - body.len() <= 3
            && let Some(mark @ (b'`' | b'~')) = body.as_bytes().first().copied()
        {
            let n = body.bytes().take_while(|b| *b == mark).count();
            if n >= 3 {
                let info = body[n..].trim();
                match open {
                    Some((f, start)) if body[..n].starts_with(f) && info.is_empty() => {
                        if let Some(start) = start {
                            spans.push((start, at));
                        }
                        open = None;
                    }
                    None => {
                        let ui = ["openui", "openui-lang"]
                            .iter()
                            .any(|name| info.eq_ignore_ascii_case(name));
                        open = Some((&body[..n], ui.then_some(end)));
                    }
                    _ => {}
                }
            }
        }
        at = end;
    }
    spans
}

fn positions(event: &ClientTranscriptEvent) -> Option<(String, Vec<(usize, usize)>)> {
    let SessionEventPayload::AssistantCompleted {
        message_id,
        content,
        ..
    } = &event.payload
    else {
        return None;
    };
    let spans = blocks(content);
    (!spans.is_empty()).then(|| (message_id.to_string(), spans))
}

fn insert(
    tx: &Transaction<'_>,
    id: &SessionId,
    seq: i64,
    message: &str,
    recorded: u64,
    spans: &[(usize, usize)],
) -> Result<()> {
    for (block, &(start, end)) in spans.iter().enumerate() {
        if end <= start || end - start > 4 * 32768 {
            continue;
        }
        tx.execute(
            "INSERT OR IGNORE INTO openui_views(session,seq,message,block,start,end,recorded)
            VALUES(?1,?2,?3,?4,?5,?6,?7)",
            params![id.as_str(), seq, message, block, start, end, recorded],
        )?;
    }
    Ok(())
}

pub(super) fn index_message(
    tx: &Transaction<'_>,
    id: &SessionId,
    seq: i64,
    event: &ClientTranscriptEvent,
) -> Result<()> {
    if let Some((message, spans)) = positions(event) {
        insert(tx, id, seq, &message, event.recorded_at_ms, &spans)?;
    }
    Ok(())
}

type Fields = Map<String, Value>;

#[derive(Debug, Default, Serialize, Deserialize, Clone, PartialEq)]
#[serde(default, rename_all = "camelCase")]
pub struct OpenUiState {
    pub overrides: Fields,
    pub baseline: Fields,
    pub submitted: Option<String>,
    pub submitted_values: Option<Fields>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OpenUiEntry {
    pub message_id: String,
    pub block_index: i64,
    pub recorded_at_ms: u64,
    pub revision: u64,
    pub source: String,
    #[serde(flatten)]
    pub state: OpenUiState,
}

#[derive(Debug, Serialize)]
pub struct OpenUiPage {
    pub views: Vec<OpenUiEntry>,
    pub next: Option<(i64, i64)>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct OpenUiPatch {
    pub message_id: String,
    pub block_index: i64,
    #[serde(flatten)]
    pub changes: FieldPatch,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct FieldPatch {
    pub expected_revision: u64,
    #[serde(default)]
    pub set: Fields,
    #[serde(default)]
    pub remove: Vec<String>,
    // The snapshot of fields included in an accepted user message. Later
    // edits remain pending until their own message is accepted.
    pub baseline: Option<Fields>,
    pub submitted: Option<String>,
    pub submitted_values: Option<Fields>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OpenUiUpdate {
    pub applied: bool,
    pub changed: bool,
    pub revision: u64,
    #[serde(flatten)]
    pub state: OpenUiState,
}

impl FieldPatch {
    pub(super) fn validate(&self) -> Result<()> {
        let patch = self;
        ensure!(
            patch.set.len() + patch.remove.len() <= 512,
            "too many Genui fields"
        );
        ensure!(
            patch.submitted.is_some() == patch.submitted_values.is_some(),
            "invalid submission"
        );
        for name in patch
            .set
            .keys()
            .chain(patch.remove.iter())
            .chain(patch.baseline.iter().flat_map(|m| m.keys()))
        {
            ensure!(
                !name.starts_with("dwo") && !name.is_empty() && name.len() <= 256,
                "invalid Genui field"
            );
        }
        Ok(())
    }
}

impl OpenUiState {
    pub(super) fn apply(&mut self, patch: FieldPatch) -> bool {
        let state = self;
        let previous = state.clone();
        for key in patch.remove {
            state.overrides.remove(&key);
        }
        state.overrides.extend(patch.set);
        if previous.overrides != state.overrides {
            state.submitted = None;
            state.submitted_values = None;
        }
        if let Some(baseline) = patch.baseline {
            state.baseline = baseline;
        }
        if patch.submitted.is_some() {
            state.submitted = patch.submitted;
            state.submitted_values = patch.submitted_values;
        }
        *state != previous
    }

    pub(super) fn encode(&self) -> Result<String> {
        let encoded = serde_json::to_string(self)?;
        ensure!(
            encoded.len() <= MAX_STATE && self.overrides.len() <= 512,
            "Genui state too large"
        );
        Ok(encoded)
    }
}

impl SqliteSessionRepository {
    pub(super) async fn index_legacy_views(&self, id: &SessionId) -> Result<()> {
        let session = id.clone();
        let work = self
            .read(move |conn, _| {
                let until: Option<i64> = conn
                    .query_row(
                        "SELECT through_seq FROM openui_pending WHERE session=?1",
                        [session.as_str()],
                        |row| row.get(0),
                    )
                    .optional()?;
                let Some(until) = until else {
                    return Ok(None);
                };
                let mut q = conn.prepare(
                    "SELECT seq,document FROM events
                 WHERE session=?1 AND history=1 AND seq<=?2 ORDER BY seq",
                )?;
                let mut found = Vec::new();
                let rows = q.query_map(params![session.as_str(), until], |r| {
                    Ok((r.get::<_, i64>(0)?, r.get::<_, i64>(1)?))
                })?;
                for row in rows {
                    let (seq, doc) = row?;
                    let event: ClientTranscriptEvent = load_document(conn, doc)?;
                    if let Some((message, spans)) = positions(&event) {
                        found.push((seq, doc, event.recorded_at_ms, message, spans));
                    }
                }
                Ok(Some(found))
            })
            .await?;
        let Some(found) = work else {
            return Ok(());
        };
        let id = id.clone();
        self.write(move |conn, _| {
            let tx = conn.transaction()?;
            if tx.execute("DELETE FROM openui_pending WHERE session=?1", [id.as_str()])? == 1 {
                for (seq, doc, time, message, spans) in found {
                    // Ignore rows removed or replaced by an intervening rewind.
                    if tx.query_row(
                        "SELECT EXISTS(SELECT 1 FROM events WHERE session=?1 AND seq=?2 AND document=?3)",
                        params![id.as_str(), seq, doc], |row| row.get::<_,bool>(0)
                    )? {
                        insert(&tx, &id, seq, &message, time, &spans)?;
                    }
                }
            }
            tx.commit()?;
            Ok(())
        })
        .await
    }

    pub async fn openui_views(
        &self,
        id: &SessionId,
        before: Option<(i64, i64)>,
        message: Option<String>,
    ) -> Result<OpenUiPage> {
        self.index_legacy_views(id).await?;
        let id = id.clone();
        self.read(move |conn, _| {
            let (seq, block) = before.unwrap_or((i64::MAX, i64::MAX));
            let mut q = conn.prepare(
                "SELECT v.seq,v.block,v.message,v.recorded,v.revision,v.state,
                        v.start,v.end,e.document
                FROM openui_views v JOIN events e ON e.session=v.session AND e.seq=v.seq
                WHERE v.session=?1 AND (v.seq,v.block)<(?2,?3) AND (?4 IS NULL OR v.message=?4)
                ORDER BY v.seq DESC,v.block DESC LIMIT ?5",
            )?;
            let mut rows = q.query(params![id.as_str(), seq, block, message, PAGE + 1])?;
            let mut views = Vec::new();
            let mut last = None;
            let mut cached = None;
            let mut text = String::new();
            while let Some(row) = rows.next()? {
                if views.len() == PAGE {
                    return Ok(OpenUiPage { views, next: last });
                }
                let block_index = row.get(1)?;
                last = Some((row.get(0)?, block_index));
                let document = row.get::<_, i64>(8)?;
                if cached != Some(document) {
                    let event: ClientTranscriptEvent = load_document(conn, document)?;
                    let SessionEventPayload::AssistantCompleted { content, .. } = event.payload
                    else {
                        anyhow::bail!("invalid Genui message");
                    };
                    text = content;
                    cached = Some(document);
                }
                let range = row.get::<_, usize>(6)?..row.get::<_, usize>(7)?;
                let source = text.get(range).context("invalid Genui span")?.to_owned();
                views.push(OpenUiEntry {
                    message_id: row.get(2)?,
                    block_index,
                    recorded_at_ms: row.get(3)?,
                    revision: row.get(4)?,
                    source,
                    state: serde_json::from_str(&row.get::<_, String>(5)?)?,
                });
            }
            Ok(OpenUiPage { views, next: None })
        })
        .await
    }

    pub async fn update_openui(&self, id: &SessionId, patch: OpenUiPatch) -> Result<OpenUiUpdate> {
        ensure!(
            !patch.message_id.is_empty() && patch.message_id.len() <= 512 && patch.block_index >= 0,
            "invalid view id"
        );
        patch.changes.validate()?;
        let session = id.clone();
        self.write(move |conn, _| {
            let tx = conn.transaction()?;
            let (revision, data): (u64, String) = tx
                .query_row(
                    "SELECT revision,state FROM openui_views
                 WHERE session=?1 AND message=?2 AND block=?3",
                    params![session.as_str(), patch.message_id, patch.block_index],
                    |row| Ok((row.get(0)?, row.get(1)?)),
                )
                .optional()?
                .context("Genui view no longer exists")?;
            let mut state: OpenUiState = serde_json::from_str(&data)?;
            if patch.changes.expected_revision != revision {
                return Ok(OpenUiUpdate {
                    applied: false,
                    changed: false,
                    revision,
                    state,
                });
            }
            let changed = state.apply(patch.changes);
            if changed {
                let encoded = state.encode()?;
                tx.execute(
                    "UPDATE openui_views SET state=?4,revision=revision+1
                     WHERE session=?1 AND message=?2 AND block=?3",
                    params![
                        session.as_str(),
                        patch.message_id,
                        patch.block_index,
                        encoded
                    ],
                )?;
            }
            tx.commit()?;
            Ok(OpenUiUpdate {
                applied: true,
                changed,
                revision: revision + u64::from(changed),
                state,
            })
        })
        .await
    }
}
