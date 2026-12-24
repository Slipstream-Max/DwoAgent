use anyhow::{Context, Result};
use dwo_protocol::schedule::*;
use rusqlite::{Connection, OptionalExtension, Transaction, params};
use std::path::{Path, PathBuf};

pub(crate) const CREATE_SCHEMA_SQL: &str = "CREATE TABLE IF NOT EXISTS schedule_scopes(
   scope TEXT PRIMARY KEY, enabled INTEGER NOT NULL, timeout_seconds INTEGER NOT NULL
 );
 CREATE TABLE IF NOT EXISTS schedule_entries(
   scope TEXT NOT NULL REFERENCES schedule_scopes(scope) ON DELETE CASCADE,
   name TEXT NOT NULL, status TEXT NOT NULL, ended_reason TEXT,
   when_type TEXT NOT NULL, at TEXT, cron TEXT, timezone TEXT,
   target_type TEXT NOT NULL, target_session_id TEXT, reuse_session INTEGER,
   session_title TEXT, bound_session_id TEXT, prompt TEXT NOT NULL,
   cwd TEXT, section_id TEXT, model TEXT, reasoning TEXT, policy TEXT,
   creator TEXT NOT NULL DEFAULT 'user', source_session_id TEXT,
   run_count INTEGER NOT NULL DEFAULT 0, last_fired_at TEXT,
   origin_account_id TEXT,
   PRIMARY KEY(scope,name)
 );
 CREATE TABLE IF NOT EXISTS schedule_runs(
   run_id TEXT PRIMARY KEY,
   scope TEXT NOT NULL REFERENCES schedule_scopes(scope) ON DELETE CASCADE,
   project_id TEXT, name TEXT NOT NULL, session_id TEXT, turn_id TEXT,
   status TEXT NOT NULL, scheduled INTEGER NOT NULL, due_at TEXT,
   fired_at TEXT, late INTEGER NOT NULL DEFAULT 0, started_at TEXT NOT NULL,
   finished_at TEXT, response TEXT NOT NULL, error TEXT, finish_reason TEXT
 );
 CREATE INDEX IF NOT EXISTS schedule_runs_scope ON schedule_runs(scope);";

pub(crate) fn open(path: &Path) -> Result<Connection> {
    let conn = Connection::open(path)?;
    conn.busy_timeout(std::time::Duration::from_secs(5))?;
    conn.execute_batch(
        "PRAGMA foreign_keys=ON; PRAGMA cache_size=-64; PRAGMA mmap_size=0; PRAGMA temp_store=FILE;",
    )?;
    conn.set_prepared_statement_cache_capacity(4);
    Ok(conn)
}

pub(super) fn ensure_schema(path: &Path) -> Result<()> {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent)?;
    }
    let conn = open(path)?;
    conn.execute_batch(CREATE_SCHEMA_SQL)?;
    let has_origin: bool = conn
        .prepare("PRAGMA table_info(schedule_entries)")?
        .query_map([], |row| row.get::<_, String>(1))?
        .filter_map(Result::ok)
        .any(|name| name == "origin_account_id");
    if !has_origin {
        conn.execute(
            "ALTER TABLE schedule_entries ADD COLUMN origin_account_id TEXT",
            [],
        )?;
    }
    Ok(())
}

pub(super) fn key(project: &Option<String>) -> &str {
    project.as_deref().unwrap_or("global")
}

fn text<T: serde::Serialize>(value: &T) -> Result<String> {
    Ok(serde_json::to_value(value)?
        .as_str()
        .context("enum must serialize as string")?
        .to_owned())
}

fn decode<T: serde::de::DeserializeOwned>(value: String) -> Result<T> {
    Ok(serde_json::from_value(serde_json::Value::String(value))?)
}

pub(crate) fn read_config(path: &Path, project: &Option<String>) -> Result<Option<ScheduleConfig>> {
    let conn = open(path)?;
    let Some((enabled, timeout_seconds)) = conn
        .query_row(
            "SELECT enabled,timeout_seconds FROM schedule_scopes WHERE scope=?1",
            [key(project)],
            |r| Ok((r.get::<_, bool>(0)?, r.get::<_, u64>(1)?)),
        )
        .optional()?
    else {
        return Ok(None);
    };
    let mut stmt = conn.prepare("SELECT name,prompt,status,ended_reason,when_type,at,cron,timezone,target_type,target_session_id,reuse_session,session_title,bound_session_id,cwd,section_id,model,reasoning,policy,creator,source_session_id,run_count,last_fired_at,origin_account_id FROM schedule_entries WHERE scope=?1 ORDER BY name")?;
    let mut rows = stmt.query([key(project)])?;
    let mut entries = Vec::new();
    while let Some(r) = rows.next()? {
        let target_session_id: Option<String> = r.get(9)?;
        entries.push(ScheduleEntry {
            name: r.get(0)?,
            prompt: r.get(1)?,
            status: decode(r.get(2)?)?,
            ended_reason: r.get::<_, Option<String>>(3)?.map(decode).transpose()?,
            when: match r.get::<_, String>(4)?.as_str() {
                "once" => ScheduleWhen::Once {
                    at: r.get::<_, String>(5)?.parse()?,
                },
                _ => ScheduleWhen::Repeat {
                    cron: r.get(6)?,
                    timezone: r.get(7)?,
                },
            },
            target: match r.get::<_, String>(8)?.as_str() {
                "session" => ScheduleTarget::Session {
                    session_id: target_session_id
                        .clone()
                        .context("missing target session")?,
                },
                _ => ScheduleTarget::New {
                    reuse: r.get::<_, Option<bool>>(10)?.unwrap_or(false),
                    title: r.get(11)?,
                },
            },
            target_session_id,
            bound_session_id: r.get(12)?,
            cwd: r.get::<_, Option<String>>(13)?.map(PathBuf::from),
            section_id: r.get(14)?,
            model: r.get(15)?,
            reasoning: r.get(16)?,
            policy: r.get::<_, Option<String>>(17)?.map(decode).transpose()?,
            creator: decode(r.get(18)?)?,
            source_session_id: r.get(19)?,
            origin_account_id: r.get(22)?,
            run_count: r.get(20)?,
            last_fired_at: r.get(21)?,
        });
    }
    Ok(Some(ScheduleConfig {
        enabled,
        timeout_seconds,
        entries,
    }))
}

fn write_config_tx(
    tx: &Transaction<'_>,
    project: &Option<String>,
    config: &ScheduleConfig,
) -> Result<()> {
    let scope = key(project);
    tx.execute("INSERT INTO schedule_scopes VALUES(?1,?2,?3) ON CONFLICT(scope) DO UPDATE SET enabled=excluded.enabled,timeout_seconds=excluded.timeout_seconds", params![scope,config.enabled,config.timeout_seconds])?;
    tx.execute("DELETE FROM schedule_entries WHERE scope=?1", [scope])?;
    for e in &config.entries {
        let (when_type, at, cron, timezone) = match &e.when {
            ScheduleWhen::Once { at } => ("once", Some(at.to_rfc3339()), None, None),
            ScheduleWhen::Repeat { cron, timezone } => {
                ("repeat", None, Some(cron.as_str()), Some(timezone.as_str()))
            }
        };
        let (target_type, session, reuse, title) = match &e.target {
            ScheduleTarget::Session { session_id } => {
                ("session", Some(session_id.as_str()), None, None)
            }
            ScheduleTarget::New { reuse, title } => ("new", None, Some(*reuse), title.as_deref()),
        };
        tx.execute("INSERT INTO schedule_entries VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16,?17,?18,?19,?20,?21,?22,?23,?24)",
            params![scope,e.name,text(&e.status)?,e.ended_reason.as_ref().map(text).transpose()?,when_type,at,cron,timezone,target_type,session,reuse,title,e.bound_session_id,e.prompt,e.cwd.as_ref().map(|p|p.to_string_lossy().into_owned()),e.section_id,e.model,e.reasoning,e.policy.as_ref().map(text).transpose()?,text(&e.creator)?,e.source_session_id,e.run_count,e.last_fired_at,e.origin_account_id])?;
    }
    Ok(())
}

pub(crate) fn read_runs(path: &Path, project: &Option<String>) -> Result<Vec<ScheduleRun>> {
    let conn = open(path)?;
    let mut stmt = conn.prepare("SELECT run_id,project_id,name,session_id,turn_id,status,scheduled,due_at,fired_at,late,started_at,finished_at,response,error,finish_reason FROM schedule_runs WHERE scope=?1 ORDER BY rowid")?;
    let mut rows = stmt.query([key(project)])?;
    let mut runs = Vec::new();
    while let Some(r) = rows.next()? {
        runs.push(ScheduleRun {
            run_id: r.get(0)?,
            project_id: r.get(1)?,
            name: r.get(2)?,
            session_id: r.get(3)?,
            turn_id: r.get(4)?,
            status: decode(r.get(5)?)?,
            scheduled: r.get(6)?,
            due_at: r.get(7)?,
            fired_at: r.get(8)?,
            late: r.get(9)?,
            started_at: r.get(10)?,
            finished_at: r.get(11)?,
            response: r.get(12)?,
            error: r.get(13)?,
            finish_reason: r.get(14)?,
        });
    }
    Ok(runs)
}

pub(super) const MAX_RETAINED_RUNS: usize = 200;

fn is_active_run(status: ScheduleRunStatus) -> bool {
    matches!(
        status,
        ScheduleRunStatus::Queued | ScheduleRunStatus::Running
    )
}

/// Retains all active runs plus the most recent terminal runs up to `MAX_RETAINED_RUNS`,
/// returning the `run_id`s that were evicted.
pub(super) fn prune_runs(runs: &mut Vec<ScheduleRun>) -> Vec<String> {
    if runs.len() <= MAX_RETAINED_RUNS {
        return Vec::new();
    }
    let mut excess = runs.len() - MAX_RETAINED_RUNS;
    let mut removed = Vec::with_capacity(excess);
    runs.retain(|run| {
        if excess > 0 && !is_active_run(run.status) {
            excess -= 1;
            removed.push(run.run_id.clone());
            false
        } else {
            true
        }
    });
    removed
}

fn upsert_run_tx(tx: &Transaction<'_>, scope: &str, r: &ScheduleRun) -> Result<()> {
    tx.execute(
        "INSERT INTO schedule_runs(
           run_id,scope,project_id,name,session_id,turn_id,status,scheduled,
           due_at,fired_at,late,started_at,finished_at,response,error,finish_reason
         ) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14,?15,?16)
         ON CONFLICT(run_id) DO UPDATE SET
           scope=excluded.scope,
           project_id=excluded.project_id,
           name=excluded.name,
           session_id=excluded.session_id,
           turn_id=excluded.turn_id,
           status=excluded.status,
           scheduled=excluded.scheduled,
           due_at=excluded.due_at,
           fired_at=excluded.fired_at,
           late=excluded.late,
           started_at=excluded.started_at,
           finished_at=excluded.finished_at,
           response=excluded.response,
           error=excluded.error,
           finish_reason=excluded.finish_reason",
        params![
            r.run_id,
            scope,
            r.project_id,
            r.name,
            r.session_id,
            r.turn_id,
            text(&r.status)?,
            r.scheduled,
            r.due_at,
            r.fired_at,
            r.late,
            r.started_at,
            r.finished_at,
            r.response,
            r.error,
            r.finish_reason
        ],
    )?;
    Ok(())
}

fn prune_scope_runs_tx(tx: &Transaction<'_>, scope: &str) -> Result<()> {
    let total: i64 = tx.query_row(
        "SELECT COUNT(*) FROM schedule_runs WHERE scope=?1",
        [scope],
        |row| row.get(0),
    )?;
    let excess = total.saturating_sub(MAX_RETAINED_RUNS as i64);
    if excess > 0 {
        tx.execute(
            "DELETE FROM schedule_runs
             WHERE rowid IN (
               SELECT rowid FROM schedule_runs
               WHERE scope=?1 AND status NOT IN ('queued','running')
               ORDER BY rowid ASC
               LIMIT ?2
             )",
            params![scope, excess],
        )?;
    }
    Ok(())
}

pub(super) fn write_scope_delta(
    path: &Path,
    project: &Option<String>,
    config: &ScheduleConfig,
    upserted_runs: &[ScheduleRun],
    deleted_run_ids: &[String],
) -> Result<()> {
    let mut conn = open(path)?;
    let tx = conn.transaction()?;
    let scope = key(project);
    write_config_tx(&tx, project, config)?;
    for run_id in deleted_run_ids {
        tx.execute(
            "DELETE FROM schedule_runs WHERE scope=?1 AND run_id=?2",
            params![scope, run_id],
        )?;
    }
    for r in upserted_runs {
        upsert_run_tx(&tx, scope, r)?;
    }
    prune_scope_runs_tx(&tx, scope)?;
    tx.commit()?;
    Ok(())
}

pub(super) fn upsert_run(path: &Path, project: &Option<String>, run: &ScheduleRun) -> Result<()> {
    let mut conn = open(path)?;
    let tx = conn.transaction()?;
    let scope = key(project);
    upsert_run_tx(&tx, scope, run)?;
    prune_scope_runs_tx(&tx, scope)?;
    tx.commit()?;
    Ok(())
}

pub(super) fn delete_scope(path: &Path, project: &Option<String>) -> Result<()> {
    open(path)?.execute("DELETE FROM schedule_scopes WHERE scope=?1", [key(project)])?;
    Ok(())
}

pub(super) fn load_scope(
    path: &Path,
    project: &Option<String>,
) -> Result<(ScheduleConfig, Vec<ScheduleRun>)> {
    Ok((
        read_config(path, project)?.unwrap_or_default(),
        read_runs(path, project)?,
    ))
}
