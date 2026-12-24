//! Saved pages have a stable ID unrelated to the current transcript position.
//! A saved chat block is copied once. Later edits never rewrite the message.
use super::{
    SqliteSessionRepository,
    cas::load_document,
    openui::{FieldPatch, OpenUiState},
};
use crate::{ClientTranscriptEvent, SessionEventPayload, SessionId};
use anyhow::{Context, Result, ensure};
use dwo_tools::genui::{GenUiAction, GenUiRequest};
use rusqlite::{Connection, OptionalExtension, Row, Transaction, params};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use uuid::Uuid;

const PAGE_SIZE: usize = 12;

pub(super) fn migrate(tx: &Transaction<'_>) -> Result<()> {
    tx.execute_batch(
        "CREATE TABLE IF NOT EXISTS genui_pages(
            serial INTEGER PRIMARY KEY AUTOINCREMENT,
            session TEXT NOT NULL REFERENCES sessions(id) ON DELETE CASCADE,
            page TEXT NOT NULL, title TEXT NOT NULL, source TEXT NOT NULL,
            updated INTEGER NOT NULL, revision INTEGER NOT NULL,
            state TEXT NOT NULL, state_rev INTEGER NOT NULL,
            origin_message TEXT, origin_block INTEGER,
            UNIQUE(session,page), UNIQUE(session,origin_message,origin_block)
        );
        CREATE INDEX IF NOT EXISTS genui_pages_by_session ON genui_pages(session,serial);",
    )?;
    Ok(())
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct GenUiPage {
    pub page_id: String,
    pub title: String,
    pub source: String,
    pub revision: u64,
    pub state_revision: u64,
    pub updated_at_ms: u64,
    pub origin_message_id: Option<String>,
    pub origin_block_index: Option<i64>,
    #[serde(flatten)]
    pub state: OpenUiState,
}

#[derive(Debug, Serialize)]
pub struct GenUiList {
    pub pages: Vec<GenUiPage>,
    pub next: Option<i64>,
}

#[derive(Debug, Deserialize)]
#[serde(
    tag = "action",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub enum GenUiCommand {
    Save {
        message_id: String,
        block_index: i64,
        title: String,
    },
    Rename {
        page_id: String,
        expected_revision: u64,
        title: String,
    },
    Delete {
        page_id: String,
        expected_revision: u64,
    },
    Edit {
        page_id: String,
        expected_revision: u64,
        patch: FieldPatch,
    },
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct GenUiResult {
    pub applied: bool,
    pub changed: bool,
    pub deleted: bool,
    pub page: GenUiPage,
}

impl GenUiResult {
    fn new(page: GenUiPage, changed: bool) -> Self {
        Self {
            applied: true,
            changed,
            deleted: false,
            page,
        }
    }
    fn conflict(page: GenUiPage) -> Self {
        Self {
            applied: false,
            changed: false,
            deleted: false,
            page,
        }
    }
}

const SELECT: &str = "SELECT page,title,source,revision,state_rev,updated,origin_message,origin_block,state,serial FROM genui_pages WHERE session=?1";
fn decode(row: &Row<'_>) -> rusqlite::Result<GenUiPage> {
    let text: String = row.get(8)?;
    Ok(GenUiPage {
        page_id: row.get(0)?,
        title: row.get(1)?,
        source: row.get(2)?,
        revision: row.get(3)?,
        state_revision: row.get(4)?,
        updated_at_ms: row.get(5)?,
        origin_message_id: row.get(6)?,
        origin_block_index: row.get(7)?,
        state: serde_json::from_str(&text).map_err(|e| {
            rusqlite::Error::FromSqlConversionFailure(8, rusqlite::types::Type::Text, Box::new(e))
        })?,
    })
}
fn fetch(conn: &Connection, session: &str, id: &str) -> Result<GenUiPage> {
    conn.query_row(
        &format!("{SELECT} AND page=?2"),
        params![session, id],
        decode,
    )
    .optional()?
    .context("Genui page not found in this session")
}
fn title(input: String) -> Result<String> {
    let name = input.split_whitespace().collect::<Vec<_>>().join(" ");
    ensure!(
        !name.is_empty() && name.chars().count() <= 120 && !name.contains('\0'),
        "Genui title must contain 1–120 characters"
    );
    Ok(name)
}

fn insert(
    tx: &Transaction<'_>,
    session: &str,
    name: String,
    source: String,
    origin: Option<(&str, i64)>,
    state: OpenUiState,
) -> Result<GenUiResult> {
    let id = format!("pg_{}", Uuid::new_v4().simple());
    tx.execute(
        "INSERT INTO genui_pages(session,page,title,source,revision,updated,origin_message,origin_block,state,state_rev)
         VALUES(?1,?2,?3,?4,1,?5,?6,?7,?8,0)",
        params![session, id, title(name)?, source, crate::a2a::now_ms(),
            origin.map(|o| o.0), origin.map(|o| o.1), state.encode()?],
    )?;
    Ok(GenUiResult::new(fetch(tx, session, &id)?, true))
}

fn save(
    tx: &Transaction<'_>,
    session: &str,
    message: &str,
    block: i64,
    name: String,
) -> Result<GenUiResult> {
    if let Some(existing) = tx
        .query_row(
            &format!("{SELECT} AND origin_message=?2 AND origin_block=?3"),
            params![session, message, block],
            decode,
        )
        .optional()?
    {
        return Ok(GenUiResult::new(existing, false));
    }
    let (doc, start, end, state): (i64, usize, usize, String) = tx
        .query_row(
            "SELECT e.document,v.start,v.end,v.state FROM openui_views v
         JOIN events e ON e.session=v.session AND e.seq=v.seq
         WHERE v.session=?1 AND v.message=?2 AND v.block=?3",
            params![session, message, block],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )
        .optional()?
        .context("Genui message no longer exists")?;
    let event: ClientTranscriptEvent = load_document(tx, doc)?;
    let SessionEventPayload::AssistantCompleted { content, .. } = event.payload else {
        anyhow::bail!("Genui expected an assistant message")
    };
    let source = content
        .get(start..end)
        .context("Invalid Genui span")?
        .to_string();
    let state: OpenUiState = serde_json::from_str(&state)?;
    // The new page starts at the current user values, without re-sending a
    // draft or a previous form receipt to the model.
    let state = OpenUiState {
        baseline: state.overrides.clone(),
        overrides: state.overrides,
        ..Default::default()
    };
    insert(tx, session, name, source, Some((message, block)), state)
}

fn remove(tx: &Transaction<'_>, session: &str, id: &str, expected: u64) -> Result<GenUiResult> {
    let page = fetch(tx, session, id)?;
    if page.revision != expected {
        return Ok(GenUiResult::conflict(page));
    }
    tx.execute(
        "DELETE FROM genui_pages WHERE session=?1 AND page=?2",
        params![session, id],
    )?;
    Ok(GenUiResult {
        deleted: true,
        ..GenUiResult::new(page, true)
    })
}

fn revise(
    tx: &Transaction<'_>,
    session: &str,
    id: &str,
    expected: u64,
    name: Option<String>,
    source: Option<String>,
) -> Result<GenUiResult> {
    let mut page = fetch(tx, session, id)?;
    if page.revision != expected {
        return Ok(GenUiResult::conflict(page));
    }
    let name = name
        .map(title)
        .transpose()?
        .unwrap_or_else(|| page.title.clone());
    let source = source.unwrap_or_else(|| page.source.clone());
    if name == page.title && source == page.source {
        return Ok(GenUiResult::new(page, false));
    }
    if source != page.source {
        super::genui_source::validate(&source)?;
        let before = page.state.clone();
        super::genui_source::retain_fields(&page.source, &source, &mut page.state);
        if page.state != before {
            page.state_revision += 1;
        }
    }
    tx.execute("UPDATE genui_pages SET title=?3,source=?4,revision=revision+1,updated=?5,state=?6,state_rev=?7 WHERE session=?1 AND page=?2",
        params![session,id,name,source,crate::a2a::now_ms(),page.state.encode()?,page.state_revision])?;
    Ok(GenUiResult::new(fetch(tx, session, id)?, true))
}

fn edit(
    tx: &Transaction<'_>,
    session: &str,
    id: &str,
    revision: u64,
    patch: FieldPatch,
) -> Result<GenUiResult> {
    patch.validate()?;
    let mut page = fetch(tx, session, id)?;
    if revision != page.revision || patch.expected_revision != page.state_revision {
        return Ok(GenUiResult::conflict(page));
    }
    let changed = page.state.apply(patch);
    if changed {
        page.state_revision += 1;
        tx.execute(
            "UPDATE genui_pages SET state=?3,state_rev=?4 WHERE session=?1 AND page=?2",
            params![session, id, page.state.encode()?, page.state_revision],
        )?;
    }
    Ok(GenUiResult::new(page, changed))
}

impl SqliteSessionRepository {
    pub async fn genui_list(
        &self,
        id: &SessionId,
        before: Option<i64>,
        page_id: Option<String>,
    ) -> Result<GenUiList> {
        let session = id.to_string();
        self.read(move |conn, _| {
            let mut statement = conn.prepare(&format!(
                "{SELECT} AND serial<?2 AND (?3 IS NULL OR page=?3) ORDER BY serial DESC LIMIT ?4"
            ))?;
            let mut rows = statement.query(params![
                session,
                before.unwrap_or(i64::MAX),
                page_id,
                PAGE_SIZE + 1
            ])?;
            let mut pages = vec![];
            let mut last = None;
            while let Some(row) = rows.next()? {
                if pages.len() == PAGE_SIZE {
                    return Ok(GenUiList { pages, next: last });
                }
                pages.push(decode(row)?);
                last = Some(row.get(9)?);
            }
            Ok(GenUiList { pages, next: None })
        })
        .await
    }

    pub async fn genui_manage(&self, id: &SessionId, cmd: GenUiCommand) -> Result<GenUiResult> {
        if matches!(cmd, GenUiCommand::Save { .. }) {
            self.index_legacy_views(id).await?;
        }
        let session = id.to_string();
        self.write(move |conn, _| {
            let tx = conn.transaction()?;
            let result = match cmd {
                GenUiCommand::Save {
                    message_id,
                    block_index,
                    title,
                } => save(&tx, &session, &message_id, block_index, title)?,
                GenUiCommand::Rename {
                    page_id,
                    expected_revision,
                    title,
                } => revise(
                    &tx,
                    &session,
                    &page_id,
                    expected_revision,
                    Some(title),
                    None,
                )?,
                GenUiCommand::Delete {
                    page_id,
                    expected_revision,
                } => remove(&tx, &session, &page_id, expected_revision)?,
                GenUiCommand::Edit {
                    page_id,
                    expected_revision,
                    patch,
                } => edit(&tx, &session, &page_id, expected_revision, patch)?,
            };
            tx.commit()?;
            Ok(result)
        })
        .await
    }

    // The model may read the definition, never another session or unsubmitted
    // answers. Return only a reference for writes, so the chat does not get a
    // new copy of the program on each update.
    pub(crate) async fn genui_tool(&self, id: &SessionId, req: GenUiRequest) -> Result<Value> {
        let session = id.to_string();
        match req.action {
            GenUiAction::List => {
                self.read(move |conn, _| {
                    let mut stmt = conn.prepare(
                        "SELECT page, title, revision FROM genui_pages
                     WHERE session=?1 ORDER BY updated DESC, serial DESC",
                    )?;
                    let pages = stmt
                        .query_map([session], |row| {
                            Ok(json!({
                                "pageId": row.get::<_, String>(0)?,
                                "title": row.get::<_, String>(1)?,
                                "revision": row.get::<_, u64>(2)?
                            }))
                        })?
                        .collect::<rusqlite::Result<Vec<_>>>()?;
                    Ok(json!({"pages": pages}))
                })
                .await
            }
            GenUiAction::Read => {
                self.read(move |conn, _| {
                    let id = req.page_id.as_deref().context("missing page_id")?;
                    let page = fetch(conn, &session, id)?;
                    Ok(json!({
                        "pageId": page.page_id, "title": page.title,
                        "revision": page.revision, "source": page.source
                    }))
                })
                .await
            }
            _ => {
                self.write(move |conn, _| {
                    let tx = conn.transaction()?;
                    let result = match req.action {
                        GenUiAction::Create => {
                            let source = req.source.context("missing source")?;
                            super::genui_source::validate(&source)?;
                            let name = req.title.context("missing title")?;
                            insert(&tx, &session, name, source, None, OpenUiState::default())?
                        }
                        GenUiAction::Update | GenUiAction::Delete => {
                            let id = req.page_id.as_deref().context("missing page_id")?;
                            let rev = req.expected_revision.context("missing expected_revision")?;
                            if req.action == GenUiAction::Delete {
                                remove(&tx, &session, id, rev)?
                            } else {
                                revise(&tx, &session, id, rev, req.title, req.source)?
                            }
                        }
                        GenUiAction::Read | GenUiAction::List => unreachable!(),
                    };
                    ensure!(
                        result.applied,
                        "Genui page changed to revision {}. Read it again before editing.",
                        result.page.revision
                    );
                    tx.commit()?;
                    Ok(json!({
                        "pageId": result.page.page_id, "title": result.page.title,
                        "revision": result.page.revision, "changed": result.changed,
                        "deleted": result.deleted
                    }))
                })
                .await
            }
        }
    }
}
