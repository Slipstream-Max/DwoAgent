//! v3: Migrate legacy `automation_*` SQLite tables into `schedule_*` tables,
//! creating a single pre-migration `dwo.sqlite3.pre-schedule.bak` backup.

use std::path::Path;

use anyhow::{Context, Result};
use rusqlite::{Connection, OptionalExtension};

use crate::schedule::db::{CREATE_SCHEMA_SQL, open};

pub fn run(profile_root: &Path) -> Result<()> {
    let db_path = profile_root.join(dwo_agent_service::STATE_DB_FILE);
    if !db_path.is_file() {
        return Ok(());
    }
    migrate_db(&db_path)
}

fn table_exists(conn: &Connection, name: &str) -> Result<bool> {
    Ok(conn
        .query_row(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?1",
            [name],
            |_| Ok(()),
        )
        .optional()?
        .is_some())
}

pub fn migrate_db(path: &Path) -> Result<()> {
    let mut conn = open(path)?;
    let legacy = table_exists(&conn, "automation_scopes")?;
    if !legacy {
        return Ok(());
    }
    let populated = table_exists(&conn, "schedule_scopes")?
        && conn.query_row("SELECT EXISTS(SELECT 1 FROM schedule_scopes)", [], |r| {
            r.get::<_, bool>(0)
        })?;
    if populated {
        return Ok(());
    }
    let backup = path.with_file_name(format!(
        "{}.pre-schedule.bak",
        path.file_name().unwrap_or_default().to_string_lossy()
    ));
    if !backup.exists() {
        // VACUUM INTO includes committed WAL contents in the backup.
        conn.execute("VACUUM INTO ?1", [backup.to_string_lossy().as_ref()])
            .context("backup database before Schedule migration")?;
    }
    let tx = conn.transaction()?;
    tx.execute_batch(CREATE_SCHEMA_SQL)?;
    tx.execute_batch("INSERT INTO schedule_scopes SELECT * FROM automation_scopes;")?;
    if table_exists(&tx, "automation_jobs")? {
        tx.execute_batch(
            "INSERT INTO schedule_entries(
               scope,name,status,when_type,cron,timezone,target_type,target_session_id,
               reuse_session,session_title,prompt,cwd,section_id,model,reasoning,policy,creator)
             SELECT scope,name,CASE enabled WHEN 1 THEN 'active' ELSE 'paused' END,
               'repeat',cron,timezone,CASE session_mode WHEN 'fixed' THEN 'session' ELSE 'new' END,
               CASE session_mode WHEN 'fixed' THEN bound_session_id ELSE NULL END,
               CASE WHEN session_mode='new' THEN new_behavior='once' ELSE NULL END,
               title,prompt,
               CASE WHEN session_mode='fixed' THEN NULL ELSE cwd END,
               CASE WHEN session_mode='fixed' THEN NULL ELSE section_id END,
               model,reasoning,policy,'user'
             FROM automation_jobs;",
        )?;
    }
    if table_exists(&tx, "automation_state")? {
        tx.execute_batch(
            "UPDATE schedule_entries SET
               run_count=COALESCE((SELECT run_count FROM automation_state s WHERE s.scope=schedule_entries.scope AND s.job_name=schedule_entries.name),0),
               bound_session_id=CASE WHEN target_type='new' THEN (SELECT once_session_id FROM automation_state s WHERE s.scope=schedule_entries.scope AND s.job_name=schedule_entries.name) ELSE NULL END;",
        )?;
    }
    if table_exists(&tx, "automation_runs")? {
        tx.execute_batch(
            "INSERT INTO schedule_runs(run_id,scope,project_id,name,session_id,turn_id,status,scheduled,started_at,finished_at,response,error,finish_reason)
             SELECT run_id,scope,project_id,job_name,session_id,turn_id,status,scheduled,started_at,finished_at,response,error,finish_reason FROM automation_runs;",
        )?;
    }
    tx.execute_batch(
        "DROP TABLE IF EXISTS automation_runs; \
         DROP TABLE IF EXISTS automation_state; \
         DROP TABLE IF EXISTS automation_jobs; \
         DROP TABLE automation_scopes;",
    )?;
    tx.commit()?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::schedule::db::{read_config, read_runs};
    use dwo_protocol::schedule::{ScheduleCreator, ScheduleStatus, ScheduleTarget};

    #[test]
    fn migrates_legacy_database_and_backups_once() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("dwo.sqlite3");
        let conn = open(&path).unwrap();
        conn.execute_batch(
            "CREATE TABLE automation_scopes(scope TEXT PRIMARY KEY,enabled INTEGER,timeout_seconds INTEGER);
            CREATE TABLE automation_jobs(scope TEXT,name TEXT,enabled INTEGER,cron TEXT,timezone TEXT,session_mode TEXT,new_behavior TEXT,title TEXT,bound_session_id TEXT,prompt TEXT,cwd TEXT,section_id TEXT,model TEXT,reasoning TEXT,policy TEXT);
            CREATE TABLE automation_state(scope TEXT,job_name TEXT,run_count INTEGER,once_session_id TEXT);
            CREATE TABLE automation_runs(run_id TEXT,scope TEXT,project_id TEXT,job_name TEXT,session_id TEXT,turn_id TEXT,status TEXT,scheduled INTEGER,started_at TEXT,finished_at TEXT,response TEXT,error TEXT,finish_reason TEXT);
            INSERT INTO automation_scopes VALUES('global',1,900);
            INSERT INTO automation_jobs VALUES('global','reuse',1,'0 9 * * *','local','new','once','title',NULL,'prompt',NULL,NULL,NULL,NULL,NULL);
            INSERT INTO automation_jobs VALUES('global','fixed',0,'0 9 * * *','local','fixed',NULL,NULL,'session-fixed','prompt','old-cwd','old-section',NULL,NULL,NULL);
            INSERT INTO automation_jobs VALUES('global','each',1,'0 9 * * *','local','new','every_time',NULL,NULL,'prompt',NULL,NULL,NULL,NULL,NULL);
            INSERT INTO automation_state VALUES('global','reuse',7,'session-bound');
            INSERT INTO automation_runs VALUES('run-old','global',NULL,'reuse','session-bound','turn-old','completed',1,'2026-11-01T00:00:00Z',NULL,'answer',NULL,NULL);",
        )
        .unwrap();
        drop(conn);

        migrate_db(&path).unwrap();
        let config = read_config(&path, &None).unwrap().unwrap();
        let reuse = config.entries.iter().find(|e| e.name == "reuse").unwrap();
        assert_eq!(reuse.creator, ScheduleCreator::User);
        assert_eq!(reuse.bound_session_id.as_deref(), Some("session-bound"));
        assert_eq!(reuse.run_count, 7);
        assert!(matches!(
            reuse.target,
            ScheduleTarget::New { reuse: true, .. }
        ));
        let fixed = config.entries.iter().find(|e| e.name == "fixed").unwrap();
        assert_eq!(fixed.status, ScheduleStatus::Paused);
        assert!(fixed.cwd.is_none() && fixed.section_id.is_none());
        assert!(
            matches!(&fixed.target, ScheduleTarget::Session { session_id } if session_id == "session-fixed")
        );
        assert!(matches!(
            config
                .entries
                .iter()
                .find(|e| e.name == "each")
                .unwrap()
                .target,
            ScheduleTarget::New { reuse: false, .. }
        ));
        let runs = read_runs(&path, &None).unwrap();
        assert_eq!(runs.len(), 1);
        assert!(runs[0].scheduled && !runs[0].late);
        assert!(runs[0].due_at.is_none() && runs[0].fired_at.is_none());
        let backup = path.with_file_name("dwo.sqlite3.pre-schedule.bak");
        assert!(table_exists(&open(&backup).unwrap(), "automation_jobs").unwrap());
        assert!(!table_exists(&open(&path).unwrap(), "automation_jobs").unwrap());
        let before = std::fs::read(&backup).unwrap();
        migrate_db(&path).unwrap();
        assert_eq!(std::fs::read(&backup).unwrap(), before);
        assert_eq!(read_config(&path, &None).unwrap().unwrap().entries.len(), 3);
    }

    #[test]
    fn failed_migration_rolls_back() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("dwo.sqlite3");
        open(&path)
            .unwrap()
            .execute_batch(
                "CREATE TABLE automation_scopes(scope TEXT PRIMARY KEY,enabled INTEGER,timeout_seconds INTEGER); \
                 INSERT INTO automation_scopes VALUES('global',1,900); \
                 CREATE TABLE automation_jobs(bad TEXT);",
            )
            .unwrap();
        assert!(migrate_db(&path).is_err());
        let conn = open(&path).unwrap();
        assert!(table_exists(&conn, "automation_scopes").unwrap());
        assert!(!table_exists(&conn, "schedule_scopes").unwrap());
    }
}
