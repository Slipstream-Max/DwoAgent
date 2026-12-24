//! v2: Move legacy SQLite state databases (`data/dwo.sqlite3` or
//! `runtime/sessions/sessions.sqlite3`) into `database/dwo.sqlite3` and import
//! legacy `runtime/projects/*/project.json` files once before retiring the old
//! directory.

use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use anyhow::{Context, Result};
use dwo_agent_service::project::Project;
use rusqlite::{Connection, OptionalExtension, params};

pub fn run(profile_root: &Path) -> Result<()> {
    let state_db = migrate_state_db(profile_root)?;
    let imported = import_legacy_projects(profile_root, &state_db)?;
    if imported > 0 {
        tracing::info!(
            projects = imported,
            "imported legacy project files into the state database"
        );
    }
    retire_legacy_dir(profile_root, "projects");
    Ok(())
}

/// Move legacy SQLite state databases (`data/dwo.sqlite3` or the even older
/// `runtime/sessions/sessions.sqlite3`) into `database/dwo.sqlite3`.
pub fn migrate_state_db(profile_root: &Path) -> Result<PathBuf> {
    let target = profile_root.join(dwo_agent_service::STATE_DB_FILE);
    if target.exists() {
        return Ok(target);
    }
    let candidates = [
        (profile_root.join("data"), "dwo.sqlite3"),
        (profile_root.join("runtime/sessions"), "sessions.sqlite3"),
    ];
    for (legacy_dir, base_name) in candidates {
        let legacy = legacy_dir.join(base_name);
        if !legacy.exists() {
            continue;
        }
        if let Some(parent) = target.parent() {
            std::fs::create_dir_all(parent)
                .with_context(|| format!("create database directory {}", parent.display()))?;
        }
        dwo_platform::file_guard::release_tree(&legacy_dir);
        for suffix in ["", "-wal", "-shm"] {
            let from = legacy_dir.join(format!("{base_name}{suffix}"));
            let to = target.with_file_name(format!("dwo.sqlite3{suffix}"));
            if from.exists() {
                std::fs::rename(&from, &to).with_context(|| {
                    format!(
                        "move legacy state database {} to {}",
                        from.display(),
                        to.display()
                    )
                })?;
            }
        }
        if let Ok(mut iter) = std::fs::read_dir(&legacy_dir)
            && iter.next().is_none()
        {
            let _ = std::fs::remove_dir(&legacy_dir);
        }
        tracing::info!(
            from = %legacy.display(),
            to = %target.display(),
            "moved state database into database/"
        );
        return Ok(target);
    }
    Ok(target)
}

/// Import legacy `runtime/projects/*/project.json` files into `database/dwo.sqlite3`.
/// Missing sessions are dropped from assignments so the state database never
/// accumulates dangling ids.
pub fn import_legacy_projects(profile_root: &Path, db_path: &Path) -> Result<usize> {
    let legacy_root = profile_root.join("runtime/projects");
    if !legacy_root.is_dir() {
        return Ok(0);
    }
    // Ensure the project tables exist before inserting legacy rows.
    let existing = dwo_agent_service::project::ProjectService::open_sqlite(db_path)?.list();
    let mut known_ids: std::collections::HashSet<String> =
        existing.iter().map(|p| p.id.clone()).collect();
    let mut known_pwds: std::collections::HashSet<PathBuf> =
        existing.iter().map(|p| p.pwd.clone()).collect();

    let mut conn = Connection::open(db_path)?;
    conn.busy_timeout(std::time::Duration::from_secs(5))?;
    conn.execute_batch("PRAGMA foreign_keys=ON;")?;
    let has_sessions_table = conn
        .query_row(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='sessions'",
            [],
            |_| Ok(()),
        )
        .optional()?
        .is_some();

    let mut imported = 0usize;
    let now_ms = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64;

    for entry in std::fs::read_dir(&legacy_root)
        .with_context(|| format!("read legacy projects directory {}", legacy_root.display()))?
    {
        let entry = entry?;
        let path = entry.path().join("project.json");
        if !path.is_file() {
            continue;
        }
        let bytes = std::fs::read(&path)
            .with_context(|| format!("read legacy project {}", path.display()))?;
        let mut project: Project = serde_json::from_slice(&bytes)
            .with_context(|| format!("parse legacy project {}", path.display()))?;
        if project.id.trim().is_empty()
            || project.name.trim().is_empty()
            || !project.pwd.is_absolute()
            || project.sections.is_empty()
        {
            continue;
        }
        if known_ids.contains(&project.id) || known_pwds.contains(&project.pwd) {
            continue;
        }
        if has_sessions_table {
            project.session_assignments.retain(|assignment| {
                conn.query_row(
                    "SELECT 1 FROM sessions WHERE id=?1",
                    [&assignment.session_id],
                    |_| Ok(()),
                )
                .optional()
                .ok()
                .flatten()
                .is_some()
            });
        } else {
            project.session_assignments.clear();
        }
        let tx = conn.transaction()?;
        tx.execute(
            "INSERT INTO projects(id,name,pwd,default_section_id,created_at_ms,updated_at_ms)
             VALUES(?1,?2,?3,?4,?5,?6)",
            params![
                &project.id,
                &project.name,
                project.pwd.to_string_lossy(),
                &project.default_section_id,
                project.created_at_ms,
                project.updated_at_ms,
            ],
        )?;
        for section in &project.sections {
            tx.execute(
                "INSERT INTO project_sections(id,project_id,name,color,sort_order)
                 VALUES(?1,?2,?3,?4,?5)",
                params![
                    &section.id,
                    &project.id,
                    &section.name,
                    &section.color,
                    section.order,
                ],
            )?;
        }
        for assignment in &project.session_assignments {
            tx.execute(
                "INSERT INTO project_sessions(session_id,project_id,section_id,assigned_at_ms)
                 VALUES(?1,?2,?3,?4)",
                params![
                    &assignment.session_id,
                    &project.id,
                    &assignment.section_id,
                    now_ms,
                ],
            )?;
        }
        tx.commit()?;
        known_ids.insert(project.id);
        known_pwds.insert(project.pwd);
        imported += 1;
    }
    Ok(imported)
}

/// Move a legacy directory out of the way after its one-time import. Keeping
/// the old files as a sibling backup prevents a later startup from re-importing
/// projects the user has already deleted.
fn retire_legacy_dir(profile_root: &Path, name: &str) {
    let from = profile_root.join("runtime").join(name);
    if !from.is_dir() {
        return;
    }
    dwo_platform::file_guard::release_tree(&from);
    let mut target = profile_root.join("runtime").join(format!("{name}.legacy"));
    if target.exists() {
        let stamp = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs();
        target = profile_root
            .join("runtime")
            .join(format!("{name}.legacy-{stamp}"));
    }
    if let Err(error) = std::fs::rename(&from, &target) {
        tracing::warn!(
            from = %from.display(),
            to = %target.display(),
            error = %error,
            "retire legacy profile directory failed"
        );
    } else {
        tracing::info!(
            from = %from.display(),
            to = %target.display(),
            "retired legacy profile directory"
        );
    }
}
