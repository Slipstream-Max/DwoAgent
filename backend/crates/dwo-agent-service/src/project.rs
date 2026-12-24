use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, RwLock};
use std::time::{SystemTime, UNIX_EPOCH};

use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use thiserror::Error;

pub const AGENTS_FILE: &str = "AGENTS.md";

#[derive(Debug, Error)]
pub enum ProjectError {
    #[error("project not found: {0}")]
    ProjectNotFound(String),
    #[error("section not found: {0}")]
    SectionNotFound(String),
    #[error("invalid project data: {0}")]
    Invalid(String),
    #[error("project storage error at {path}: {source}")]
    Io {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
    #[error("invalid project file {path}: {source}")]
    Json {
        path: PathBuf,
        #[source]
        source: serde_json::Error,
    },
    #[error("project database error: {0}")]
    Sqlite(#[from] rusqlite::Error),
}
pub type Result<T> = std::result::Result<T, ProjectError>;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Project {
    pub id: String,
    pub name: String,
    pub pwd: PathBuf,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub sections: Vec<Section>,
    pub default_section_id: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub session_assignments: Vec<SessionAssignment>,
    pub created_at_ms: u64,
    pub updated_at_ms: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Section {
    pub id: String,
    pub name: String,
    pub color: String,
    pub order: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct SessionAssignment {
    pub session_id: String,
    pub section_id: String,
}

#[derive(Debug, Clone)]
pub struct CreateProject {
    pub name: Option<String>,
    pub pwd: PathBuf,
}

#[derive(Debug)]
pub struct ProjectService {
    path: PathBuf,
    write_lock: Mutex<()>,
    projects: RwLock<Vec<Project>>,
}

impl ProjectService {
    /// Open projects from the profile state database. The session repository
    /// creates the database first, so this connection never owns the schema.
    pub fn open_sqlite(path: impl Into<PathBuf>) -> Result<Self> {
        let path = path.into();
        if let Some(parent) = path.parent() {
            fs::create_dir_all(parent).map_err(|source| ProjectError::Io {
                path: parent.to_path_buf(),
                source,
            })?;
        }
        let conn = Connection::open(&path)?;
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        conn.execute_batch("PRAGMA cache_size=-64; PRAGMA mmap_size=0; PRAGMA temp_store=FILE;")?;
        conn.set_prepared_statement_cache_capacity(4);
        conn.execute_batch(
            "PRAGMA foreign_keys=ON;
             CREATE TABLE IF NOT EXISTS projects(
               id TEXT PRIMARY KEY,
               name TEXT NOT NULL,
               pwd TEXT NOT NULL,
               default_section_id TEXT NOT NULL,
               created_at_ms INTEGER NOT NULL,
               updated_at_ms INTEGER NOT NULL
             );
             CREATE TABLE IF NOT EXISTS project_sections(
               id TEXT PRIMARY KEY,
               project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
               name TEXT NOT NULL,
               color TEXT NOT NULL,
               sort_order INTEGER NOT NULL
             );
             CREATE INDEX IF NOT EXISTS project_sections_project
               ON project_sections(project_id, sort_order);
             CREATE TABLE IF NOT EXISTS project_sessions(
               session_id TEXT PRIMARY KEY REFERENCES sessions(id) ON DELETE CASCADE,
               project_id TEXT NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
               section_id TEXT NOT NULL REFERENCES project_sections(id) ON DELETE RESTRICT,
               assigned_at_ms INTEGER NOT NULL
             );
             CREATE INDEX IF NOT EXISTS project_sessions_project
               ON project_sessions(project_id, section_id);",
        )?;
        let mut projects = Vec::new();
        {
            let mut statement = conn.prepare(
                "SELECT id,name,pwd,default_section_id,created_at_ms,updated_at_ms
                 FROM projects ORDER BY created_at_ms",
            )?;
            let rows = statement.query_map([], |row| {
                Ok(Project {
                    id: row.get(0)?,
                    name: row.get(1)?,
                    pwd: PathBuf::from(row.get::<_, String>(2)?),
                    sections: Vec::new(),
                    default_section_id: row.get(3)?,
                    session_assignments: Vec::new(),
                    created_at_ms: row.get(4)?,
                    updated_at_ms: row.get(5)?,
                })
            })?;
            for row in rows {
                projects.push(row?);
            }
        }
        for project in &mut projects {
            {
                let mut statement = conn.prepare(
                    "SELECT id,name,color,sort_order FROM project_sections
                     WHERE project_id=?1 ORDER BY sort_order",
                )?;
                project.sections = statement
                    .query_map([&project.id], |row| {
                        Ok(Section {
                            id: row.get(0)?,
                            name: row.get(1)?,
                            color: row.get(2)?,
                            order: row.get(3)?,
                        })
                    })?
                    .collect::<std::result::Result<Vec<_>, _>>()?;
            }
            {
                let mut statement = conn.prepare(
                    "SELECT session_id,section_id FROM project_sessions
                     WHERE project_id=?1 ORDER BY assigned_at_ms",
                )?;
                project.session_assignments = statement
                    .query_map([&project.id], |row| {
                        Ok(SessionAssignment {
                            session_id: row.get(0)?,
                            section_id: row.get(1)?,
                        })
                    })?
                    .collect::<std::result::Result<Vec<_>, _>>()?;
            }
            validate(project)?;
        }
        // Reads are served from the in-memory snapshot; close the startup
        // connection so idle memory does not pin a third SQLite schema cache.
        drop(conn);
        Ok(Self {
            path,
            write_lock: Mutex::new(()),
            projects: RwLock::new(projects),
        })
    }
    pub fn list(&self) -> Vec<Project> {
        self.projects.read().expect("project lock poisoned").clone()
    }

    pub fn get(&self, id: &str) -> Result<Project> {
        self.projects
            .read()
            .expect("project lock poisoned")
            .iter()
            .find(|project| project.id == id)
            .cloned()
            .ok_or_else(|| ProjectError::ProjectNotFound(id.into()))
    }
    pub fn create(&self, input: CreateProject) -> Result<Project> {
        let pwd = canonical_directory(&input.pwd)?;
        let name = input
            .name
            .filter(|name| !name.trim().is_empty())
            .unwrap_or_else(|| {
                pwd.file_name()
                    .map(|name| name.to_string_lossy().into_owned())
                    .unwrap_or_else(|| "Project".into())
            });
        let mut projects = self.projects.write().expect("project lock poisoned");
        if projects.iter().any(|project| project.pwd == pwd) {
            return Err(ProjectError::Invalid(format!(
                "a project already uses pwd: {}",
                pwd.display()
            )));
        }
        let section = Section {
            id: new_id("section"),
            name: "默认".into(),
            color: "#6b7280".into(),
            order: 0,
        };
        let now = now_ms();
        let project = Project {
            id: new_id("project"),
            name,
            pwd,
            sections: vec![section.clone()],
            default_section_id: section.id,
            session_assignments: Vec::new(),
            created_at_ms: now,
            updated_at_ms: now,
        };
        self.with_tx(|tx| {
            upsert_project_row(tx, &project)?;
            upsert_section_row(tx, &project.id, &project.sections[0])?;
            Ok(())
        })?;
        projects.push(project.clone());
        Ok(project)
    }
    pub fn update_project(
        &self,
        id: &str,
        name: Option<String>,
        pwd: Option<PathBuf>,
    ) -> Result<Project> {
        let name = name
            .map(|name| nonempty("project name", name))
            .transpose()?;
        let pwd = pwd.map(|pwd| canonical_directory(&pwd)).transpose()?;
        let mut projects = self.projects.write().expect("project lock poisoned");
        if let Some(pwd) = &pwd
            && projects
                .iter()
                .any(|project| project.id != id && &project.pwd == pwd)
        {
            return Err(ProjectError::Invalid(format!(
                "a project already uses pwd: {}",
                pwd.display()
            )));
        }
        let index = projects
            .iter()
            .position(|project| project.id == id)
            .ok_or_else(|| ProjectError::ProjectNotFound(id.into()))?;
        let mut project = projects[index].clone();
        if let Some(name) = name {
            project.name = name;
        }
        if let Some(pwd) = pwd {
            project.pwd = pwd;
        }
        project.updated_at_ms = now_ms();
        validate(&project)?;
        self.with_tx(|tx| upsert_project_row(tx, &project))?;
        projects[index] = project.clone();
        Ok(project)
    }
    pub fn delete(&self, id: &str) -> Result<()> {
        let mut projects = self.projects.write().expect("project lock poisoned");
        let index = projects
            .iter()
            .position(|project| project.id == id)
            .ok_or_else(|| ProjectError::ProjectNotFound(id.into()))?;
        let project_id = projects[index].id.clone();
        self.with_tx(|tx| {
            tx.execute(
                "DELETE FROM project_sessions WHERE project_id=?1",
                [&project_id],
            )?;
            tx.execute(
                "DELETE FROM project_sections WHERE project_id=?1",
                [&project_id],
            )?;
            tx.execute("DELETE FROM projects WHERE id=?1", [&project_id])?;
            Ok(())
        })?;
        projects.remove(index);
        Ok(())
    }
    pub fn create_section(
        &self,
        project_id: &str,
        name: String,
        color: Option<String>,
    ) -> Result<Section> {
        let mut section = Section {
            id: new_id("section"),
            name: nonempty("section name", name)?,
            color: color
                .filter(|color| !color.trim().is_empty())
                .unwrap_or_else(|| "#6b7280".into()),
            order: 0,
        };
        let mut projects = self.projects.write().expect("project lock poisoned");
        let index = projects
            .iter()
            .position(|project| project.id == project_id)
            .ok_or_else(|| ProjectError::ProjectNotFound(project_id.into()))?;
        let mut project = projects[index].clone();
        section.order = project.sections.len() as u32;
        project.sections.push(section.clone());
        project.updated_at_ms = now_ms();
        validate(&project)?;
        self.with_tx(|tx| {
            upsert_section_row(tx, &project.id, &section)?;
            touch_project_updated(tx, &project.id, project.updated_at_ms)?;
            Ok(())
        })?;
        projects[index] = project;
        Ok(section)
    }
    pub fn update_section(
        &self,
        project_id: &str,
        section_id: &str,
        name: String,
        color: Option<String>,
    ) -> Result<Section> {
        let name = nonempty("section name", name)?;
        let mut projects = self.projects.write().expect("project lock poisoned");
        let index = projects
            .iter()
            .position(|project| project.id == project_id)
            .ok_or_else(|| ProjectError::ProjectNotFound(project_id.into()))?;
        let mut project = projects[index].clone();
        let updated_section = {
            let section = project
                .sections
                .iter_mut()
                .find(|section| section.id == section_id)
                .ok_or_else(|| ProjectError::SectionNotFound(section_id.into()))?;
            section.name = name;
            if let Some(color) = color.filter(|color| !color.trim().is_empty()) {
                section.color = color;
            }
            section.clone()
        };
        project.updated_at_ms = now_ms();
        validate(&project)?;
        self.with_tx(|tx| {
            upsert_section_row(tx, &project.id, &updated_section)?;
            touch_project_updated(tx, &project.id, project.updated_at_ms)?;
            Ok(())
        })?;
        projects[index] = project;
        Ok(updated_section)
    }
    pub fn reorder_section(
        &self,
        project_id: &str,
        section_id: &str,
        position: usize,
    ) -> Result<Vec<Section>> {
        let mut projects = self.projects.write().expect("project lock poisoned");
        let index = projects
            .iter()
            .position(|project| project.id == project_id)
            .ok_or_else(|| ProjectError::ProjectNotFound(project_id.into()))?;
        let mut project = projects[index].clone();
        let section_index = project
            .sections
            .iter()
            .position(|section| section.id == section_id)
            .ok_or_else(|| ProjectError::SectionNotFound(section_id.into()))?;
        let section = project.sections.remove(section_index);
        project
            .sections
            .insert(position.min(project.sections.len()), section);
        for (order, section) in project.sections.iter_mut().enumerate() {
            section.order = order as u32;
        }
        project.updated_at_ms = now_ms();
        validate(&project)?;
        self.with_tx(|tx| {
            let mut stmt = tx.prepare_cached(
                "UPDATE project_sections SET sort_order=?3 WHERE id=?1 AND project_id=?2",
            )?;
            for section in &project.sections {
                stmt.execute(rusqlite::params![&section.id, &project.id, section.order])?;
            }
            touch_project_updated(tx, &project.id, project.updated_at_ms)?;
            Ok(())
        })?;
        let sections = project.sections.clone();
        projects[index] = project;
        Ok(sections)
    }
    pub fn delete_section(&self, project_id: &str, section_id: &str) -> Result<Project> {
        let mut projects = self.projects.write().expect("project lock poisoned");
        let index = projects
            .iter()
            .position(|project| project.id == project_id)
            .ok_or_else(|| ProjectError::ProjectNotFound(project_id.into()))?;
        let mut project = projects[index].clone();
        if project.default_section_id == section_id {
            return Err(ProjectError::Invalid(
                "default section cannot be deleted".into(),
            ));
        }
        let before = project.sections.len();
        project.sections.retain(|section| section.id != section_id);
        if before == project.sections.len() {
            return Err(ProjectError::SectionNotFound(section_id.into()));
        }
        if project
            .session_assignments
            .iter()
            .any(|assignment| assignment.section_id == section_id)
        {
            return Err(ProjectError::Invalid("section still owns sessions".into()));
        }
        project.updated_at_ms = now_ms();
        validate(&project)?;
        self.with_tx(|tx| {
            tx.execute(
                "DELETE FROM project_sections WHERE id=?1 AND project_id=?2",
                rusqlite::params![section_id, &project.id],
            )?;
            touch_project_updated(tx, &project.id, project.updated_at_ms)?;
            Ok(())
        })?;
        projects[index] = project.clone();
        Ok(project)
    }
    pub fn assign_session(
        &self,
        project_id: &str,
        section_id: Option<&str>,
        session_id: String,
    ) -> Result<SessionAssignment> {
        let session_id = nonempty("session id", session_id)?;
        let mut projects = self.projects.write().expect("project lock poisoned");
        if projects.iter().any(|p| {
            p.id != project_id
                && p.session_assignments
                    .iter()
                    .any(|a| a.session_id == session_id)
        }) {
            return Err(ProjectError::Invalid(
                "session already belongs to a different project".into(),
            ));
        }
        let index = projects
            .iter()
            .position(|p| p.id == project_id)
            .ok_or_else(|| ProjectError::ProjectNotFound(project_id.into()))?;
        let mut project = projects[index].clone();
        let existing = project
            .session_assignments
            .iter()
            .find(|a| a.session_id == session_id);
        let assignment = SessionAssignment {
            section_id: section_id
                .map(str::to_owned)
                .or_else(|| existing.map(|a| a.section_id.clone()))
                .unwrap_or_else(|| project.default_section_id.clone()),
            session_id,
        };
        project
            .session_assignments
            .retain(|a| a.session_id != assignment.session_id);
        project.session_assignments.push(assignment.clone());
        let now = now_ms();
        project.updated_at_ms = now;
        validate(&project)?;
        self.with_tx(|tx| {
            tx.execute(
                "INSERT INTO project_sessions(session_id,project_id,section_id,assigned_at_ms)
                 VALUES(?1,?2,?3,?4)
                 ON CONFLICT(session_id) DO UPDATE SET
                   project_id=excluded.project_id,
                   section_id=excluded.section_id,
                   assigned_at_ms=excluded.assigned_at_ms",
                rusqlite::params![
                    &assignment.session_id,
                    &project.id,
                    &assignment.section_id,
                    now,
                ],
            )?;
            touch_project_updated(tx, &project.id, project.updated_at_ms)?;
            Ok(())
        })?;
        projects[index] = project;
        Ok(assignment)
    }
    pub fn unassign_session(&self, session_id: &str) -> Result<()> {
        let mut projects = self.projects.write().expect("project lock poisoned");
        let Some(project) = projects.iter_mut().find(|p| {
            p.session_assignments
                .iter()
                .any(|a| a.session_id == session_id)
        }) else {
            return Ok(());
        };
        let mut updated = project.clone();
        updated
            .session_assignments
            .retain(|a| a.session_id != session_id);
        updated.updated_at_ms = now_ms();
        self.with_tx(|tx| {
            tx.execute(
                "DELETE FROM project_sessions WHERE session_id=?1",
                [session_id],
            )?;
            touch_project_updated(tx, &updated.id, updated.updated_at_ms)?;
            Ok(())
        })?;
        *project = updated;
        Ok(())
    }
    pub fn locate_session(&self, session_id: &str) -> Option<(Project, SessionAssignment)> {
        self.projects
            .read()
            .expect("project lock poisoned")
            .iter()
            .find_map(|project| {
                project
                    .session_assignments
                    .iter()
                    .find(|a| a.session_id == session_id)
                    .map(|a| (project.clone(), a.clone()))
            })
    }

    /// Resolve the project ID and display name for a batch of sessions without
    /// cloning the full project (including all its assignments) for each hit.
    pub fn session_project_labels(
        &self,
        session_ids: &HashSet<&str>,
    ) -> HashMap<String, (String, String)> {
        let mut labels = HashMap::new();
        if session_ids.is_empty() {
            return labels;
        }
        let projects = self.projects.read().expect("project lock poisoned");
        for project in projects.iter() {
            for assignment in &project.session_assignments {
                if session_ids.contains(assignment.session_id.as_str()) {
                    labels.insert(
                        assignment.session_id.clone(),
                        (project.id.clone(), project.name.clone()),
                    );
                }
            }
        }
        labels
    }

    pub fn project_rule_path(&self, project_id: &str) -> Result<PathBuf> {
        Ok(self.get(project_id)?.pwd.join(AGENTS_FILE))
    }
    pub fn set_project_rule(&self, project_id: &str, content: &str) -> Result<()> {
        let path = self.project_rule_path(project_id)?;
        dwo_platform::atomic_file::write_sync(&path, content.as_bytes()).map_err(|error| {
            ProjectError::Io {
                path,
                source: std::io::Error::other(error),
            }
        })
    }
    pub fn project_rule(&self, project_id: &str) -> Result<String> {
        let path = self.project_rule_path(project_id)?;
        match fs::read_to_string(&path) {
            Ok(content) => Ok(content),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(String::new()),
            Err(source) => Err(ProjectError::Io { path, source }),
        }
    }
    fn open_transient(&self) -> Result<Connection> {
        let conn = Connection::open(&self.path)?;
        conn.busy_timeout(std::time::Duration::from_secs(5))?;
        conn.execute_batch(
            "PRAGMA foreign_keys=ON; PRAGMA cache_size=-64; PRAGMA mmap_size=0; PRAGMA temp_store=FILE;",
        )?;
        conn.set_prepared_statement_cache_capacity(4);
        Ok(conn)
    }

    fn with_tx<T>(&self, f: impl FnOnce(&rusqlite::Transaction<'_>) -> Result<T>) -> Result<T> {
        let _guard = self
            .write_lock
            .lock()
            .expect("project database lock poisoned");
        let mut conn = self.open_transient()?;
        let tx = conn.transaction()?;
        let result = f(&tx)?;
        tx.commit()?;
        Ok(result)
    }
}

fn upsert_project_row(tx: &rusqlite::Transaction<'_>, project: &Project) -> Result<()> {
    tx.execute(
        "INSERT INTO projects(id,name,pwd,default_section_id,created_at_ms,updated_at_ms)
         VALUES(?1,?2,?3,?4,?5,?6)
         ON CONFLICT(id) DO UPDATE SET
           name=excluded.name,
           pwd=excluded.pwd,
           default_section_id=excluded.default_section_id,
           updated_at_ms=excluded.updated_at_ms",
        rusqlite::params![
            &project.id,
            &project.name,
            project.pwd.to_string_lossy(),
            &project.default_section_id,
            project.created_at_ms,
            project.updated_at_ms,
        ],
    )?;
    Ok(())
}

fn upsert_section_row(
    tx: &rusqlite::Transaction<'_>,
    project_id: &str,
    section: &Section,
) -> Result<()> {
    tx.execute(
        "INSERT INTO project_sections(id,project_id,name,color,sort_order)
         VALUES(?1,?2,?3,?4,?5)
         ON CONFLICT(id) DO UPDATE SET
           name=excluded.name,
           color=excluded.color,
           sort_order=excluded.sort_order",
        rusqlite::params![
            &section.id,
            project_id,
            &section.name,
            &section.color,
            section.order,
        ],
    )?;
    Ok(())
}

fn touch_project_updated(
    tx: &rusqlite::Transaction<'_>,
    project_id: &str,
    updated_at_ms: u64,
) -> Result<()> {
    tx.execute(
        "UPDATE projects SET updated_at_ms=?2 WHERE id=?1",
        rusqlite::params![project_id, updated_at_ms],
    )?;
    Ok(())
}

fn validate(project: &Project) -> Result<()> {
    if project.id.trim().is_empty() || project.name.trim().is_empty() || !project.pwd.is_absolute()
    {
        return Err(ProjectError::Invalid(
            "project id, name and absolute pwd are required".into(),
        ));
    }
    let section_ids = project
        .sections
        .iter()
        .map(|section| section.id.as_str())
        .collect::<HashSet<_>>();
    if section_ids.len() != project.sections.len()
        || !section_ids.contains(project.default_section_id.as_str())
        || project
            .sections
            .iter()
            .any(|section| section.name.trim().is_empty() || section.color.trim().is_empty())
    {
        return Err(ProjectError::Invalid("invalid project sections".into()));
    }
    if project
        .session_assignments
        .iter()
        .any(|assignment| !section_ids.contains(assignment.section_id.as_str()))
    {
        return Err(ProjectError::Invalid("invalid project assignments".into()));
    }
    let sessions = project
        .session_assignments
        .iter()
        .map(|assignment| assignment.session_id.as_str())
        .collect::<HashSet<_>>();
    if sessions.len() != project.session_assignments.len() {
        return Err(ProjectError::Invalid(
            "a session can have only one project assignment".into(),
        ));
    }
    Ok(())
}
fn canonical_directory(path: &Path) -> Result<PathBuf> {
    let path = fs::canonicalize(path).map_err(|source| ProjectError::Io {
        path: path.to_path_buf(),
        source,
    })?;
    if !path.is_dir() {
        return Err(ProjectError::Invalid(format!(
            "project pwd is not a directory: {}",
            path.display()
        )));
    }
    Ok(path)
}
fn nonempty(field: &str, value: String) -> Result<String> {
    if value.trim().is_empty() {
        Err(ProjectError::Invalid(format!("{field} cannot be empty")))
    } else {
        Ok(value)
    }
}
fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}
fn new_id(prefix: &str) -> String {
    format!("{prefix}-{}", uuid::Uuid::new_v4())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn open_test_store(db: &Path) -> ProjectService {
        let conn = Connection::open(db).unwrap();
        conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS sessions(id TEXT PRIMARY KEY);
             INSERT OR IGNORE INTO sessions(id) VALUES('session-test');",
        )
        .unwrap();
        drop(conn);
        ProjectService::open_sqlite(db).unwrap()
    }

    #[test]
    fn session_project_labels_only_include_requested_assignments() {
        let root = tempfile::tempdir().unwrap();
        let db = root.path().join("projects.sqlite3");
        let store = open_test_store(&db);
        Connection::open(&db)
            .unwrap()
            .execute("INSERT INTO sessions(id) VALUES('other')", [])
            .unwrap();
        let project = store
            .create(CreateProject {
                name: Some("Demo".into()),
                pwd: root.path().into(),
            })
            .unwrap();
        for id in ["session-test", "other"] {
            store.assign_session(&project.id, None, id.into()).unwrap();
        }
        let ids = HashSet::from(["session-test", "missing"]);
        assert_eq!(
            store.session_project_labels(&ids),
            HashMap::from([("session-test".into(), (project.id, project.name))])
        );
        assert!(store.session_project_labels(&HashSet::new()).is_empty());
    }

    #[test]
    fn assignments_move_sections_and_preserve_valid_state_on_failure() {
        let root = tempfile::tempdir().unwrap();
        let db = root.path().join("projects.sqlite3");
        let store = open_test_store(&db);
        let project = store
            .create(CreateProject {
                name: None,
                pwd: root.path().into(),
            })
            .unwrap();
        assert_eq!(project.sections.len(), 1);
        let first = store
            .assign_session(&project.id, None, "session-test".into())
            .unwrap();
        assert_eq!(first.section_id, project.default_section_id);
        let section = store
            .create_section(&project.id, "Next".into(), Some("red".into()))
            .unwrap();
        store
            .assign_session(&project.id, Some(&section.id), "session-test".into())
            .unwrap();
        assert!(
            store
                .assign_session(&project.id, Some("missing"), "session-test".into())
                .is_err()
        );
        let reopened = ProjectService::open_sqlite(&db).unwrap();
        assert_eq!(
            reopened
                .locate_session("session-test")
                .unwrap()
                .1
                .section_id,
            section.id
        );
        assert!(store.delete_section(&project.id, &section.id).is_err());
        assert!(
            store
                .delete_section(&project.id, &project.default_section_id)
                .is_err()
        );
    }

    #[test]
    fn update_project_repoints_pwd_and_validates() {
        let root = tempfile::tempdir().unwrap();
        let db = root.path().join("projects.sqlite3");
        let store = open_test_store(&db);
        let first = root.path().join("one");
        let second = root.path().join("two");
        std::fs::create_dir_all(&first).unwrap();
        std::fs::create_dir_all(&second).unwrap();
        let project = store
            .create(CreateProject {
                name: None,
                pwd: first.clone(),
            })
            .unwrap();
        let other = store
            .create(CreateProject {
                name: None,
                pwd: second.clone(),
            })
            .unwrap();
        // A pwd already used by another project is rejected.
        assert!(
            store
                .update_project(&project.id, None, Some(second.clone()))
                .is_err()
        );
        // A missing directory is rejected.
        assert!(
            store
                .update_project(&project.id, None, Some(root.path().join("missing")))
                .is_err()
        );
        // Name and pwd can be updated independently.
        store
            .update_project(&project.id, Some("Renamed".into()), None)
            .unwrap();
        let renamed = store.get(&project.id).unwrap();
        assert_eq!(renamed.name, "Renamed");
        assert_eq!(renamed.pwd, std::fs::canonicalize(&first).unwrap());
        let third = root.path().join("three");
        std::fs::create_dir_all(&third).unwrap();
        let updated = store
            .update_project(&project.id, None, Some(third.clone()))
            .unwrap();
        assert_eq!(updated.pwd, std::fs::canonicalize(&third).unwrap());
        assert_eq!(other.pwd, std::fs::canonicalize(&second).unwrap());
        let reopened = ProjectService::open_sqlite(&db).unwrap();
        assert_eq!(
            reopened.get(&project.id).unwrap().pwd,
            std::fs::canonicalize(&third).unwrap()
        );
    }

    #[test]
    fn delete_removes_project_and_keeps_project_directory() {
        let root = tempfile::tempdir().unwrap();
        let db = root.path().join("projects.sqlite3");
        let store = open_test_store(&db);
        let project = store
            .create(CreateProject {
                name: None,
                pwd: root.path().into(),
            })
            .unwrap();
        store.set_project_rule(&project.id, "rules").unwrap();
        store.delete(&project.id).unwrap();
        assert!(store.list().is_empty());
        assert_eq!(
            std::fs::read_to_string(root.path().join("AGENTS.md")).unwrap(),
            "rules"
        );
    }

    #[test]
    fn incremental_mutations_preserve_unrelated_rows_across_reopen() {
        let root = tempfile::tempdir().unwrap();
        let db = root.path().join("projects.sqlite3");
        let conn = Connection::open(&db).unwrap();
        conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS sessions(id TEXT PRIMARY KEY);
             INSERT OR IGNORE INTO sessions(id) VALUES('session-a');
             INSERT OR IGNORE INTO sessions(id) VALUES('session-b');",
        )
        .unwrap();
        drop(conn);

        let store = ProjectService::open_sqlite(&db).unwrap();
        let project = store
            .create(CreateProject {
                name: Some("Alpha".into()),
                pwd: root.path().into(),
            })
            .unwrap();
        let sec_b = store
            .create_section(&project.id, "Beta".into(), Some("#111111".into()))
            .unwrap();
        let sec_c = store
            .create_section(&project.id, "Gamma".into(), Some("#222222".into()))
            .unwrap();
        store
            .assign_session(&project.id, None, "session-a".into())
            .unwrap();

        // Set a distinctive assigned_at_ms on session-a to prove subsequent mutations don't wipe/re-insert it.
        {
            let conn = store.open_transient().unwrap();
            conn.execute(
                "UPDATE project_sessions SET assigned_at_ms=12345 WHERE session_id='session-a'",
                [],
            )
            .unwrap();
        }

        store
            .update_project(&project.id, Some("Alpha2".into()), None)
            .unwrap();
        store
            .update_section(
                &project.id,
                &sec_b.id,
                "Beta2".into(),
                Some("#333333".into()),
            )
            .unwrap();
        let reordered = store.reorder_section(&project.id, &sec_c.id, 0).unwrap();
        assert_eq!(reordered[0].id, sec_c.id);
        assert_eq!(reordered[0].order, 0);
        store
            .assign_session(&project.id, Some(&sec_b.id), "session-b".into())
            .unwrap();
        store.unassign_session("session-b").unwrap();
        store.delete_section(&project.id, &sec_b.id).unwrap();

        {
            let conn = store.open_transient().unwrap();
            let ts: i64 = conn
                .query_row(
                    "SELECT assigned_at_ms FROM project_sessions WHERE session_id='session-a'",
                    [],
                    |row| row.get(0),
                )
                .unwrap();
            assert_eq!(ts, 12345);
        }

        let reopened = ProjectService::open_sqlite(&db).unwrap();
        let loaded = reopened.get(&project.id).unwrap();
        assert_eq!(loaded.name, "Alpha2");
        assert_eq!(loaded.sections.len(), 2);
        assert_eq!(loaded.sections[0].id, sec_c.id);
        assert_eq!(loaded.session_assignments.len(), 1);
        assert_eq!(loaded.session_assignments[0].session_id, "session-a");
    }
}
