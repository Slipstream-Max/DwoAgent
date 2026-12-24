use std::path::{Path, PathBuf};
use std::sync::{Arc, RwLock};

use anyhow::{Context, Result};
use dwo_agent_service::project::{Project, ProjectService};
use dwo_agent_service::{
    NewSession, SessionId, SessionLlmSettings, SessionService, SessionWorkspace,
};
use dwo_tools::SessionMode;
use tokio::sync::RwLock as AsyncRwLock;

use super::{HostSessionOptions, managed_workspace_path};

/// Host-owned coordination shared by interactive sessions and schedule triggers.
pub(crate) struct SessionManager {
    pub(crate) lifecycle: AsyncRwLock<()>,
    service: Arc<SessionService>,
    projects: Arc<ProjectService>,
    root: PathBuf,
    defaults: RwLock<(SessionLlmSettings, SessionMode)>,
    /// Resolved `model.subagent` defaults for new child sessions.
    subagent: RwLock<Option<SessionLlmSettings>>,
}

impl SessionManager {
    pub(crate) fn new(
        service: Arc<SessionService>,
        projects: Arc<ProjectService>,
        root: PathBuf,
        llm: SessionLlmSettings,
        mode: SessionMode,
        subagent: Option<SessionLlmSettings>,
    ) -> Self {
        Self {
            lifecycle: AsyncRwLock::new(()),
            service,
            projects,
            root,
            defaults: RwLock::new((llm, mode)),
            subagent: RwLock::new(subagent),
        }
    }

    pub(crate) fn defaults(&self) -> (SessionLlmSettings, SessionMode) {
        self.defaults
            .read()
            .expect("session defaults lock poisoned")
            .clone()
    }

    pub(crate) fn subagent(&self) -> Option<SessionLlmSettings> {
        self.subagent
            .read()
            .expect("session subagent lock poisoned")
            .clone()
    }

    pub(crate) fn apply_defaults(
        &self,
        llm: SessionLlmSettings,
        mode: SessionMode,
        subagent: Option<SessionLlmSettings>,
    ) {
        *self
            .defaults
            .write()
            .expect("session defaults lock poisoned") = (llm, mode);
        *self
            .subagent
            .write()
            .expect("session subagent lock poisoned") = subagent;
    }

    pub(crate) async fn assign(
        &self,
        project_id: &str,
        section_id: Option<&str>,
        id: &SessionId,
    ) -> Result<dwo_agent_service::project::SessionAssignment> {
        let _lifecycle = self.lifecycle.write().await;
        self.service.ensure_active(id).await?;
        let snapshot = self.service.status(id).await?;
        let previous = self.projects.locate_session(id.as_str());
        anyhow::ensure!(
            previous.as_ref().is_none_or(|(p, _)| p.id == project_id),
            "unassign the session before assigning a different project"
        );
        let project = self.projects.get(project_id)?;
        let pwd = project_directory(&project, section_id)?;
        let changed = snapshot.record.info.cwd != pwd;
        if changed {
            self.service
                .rebind_workspace(id, SessionWorkspace::External { pwd: pwd.clone() }, pwd)
                .await?;
        }
        match self
            .projects
            .assign_session(project_id, section_id, id.to_string())
        {
            Ok(assignment) => Ok(assignment),
            Err(error) => {
                if changed {
                    self.service
                        .rebind_workspace(
                            id,
                            snapshot.record.info.workspace,
                            snapshot.record.info.cwd,
                        )
                        .await
                        .context("restore session workspace after assignment failed")?;
                }
                Err(error.into())
            }
        }
    }

    pub(crate) async fn create(&self, options: HostSessionOptions) -> Result<SessionId> {
        let _lifecycle = self.lifecycle.write().await;
        anyhow::ensure!(
            options.project_id.is_none() || options.cwd.is_none(),
            "cwd cannot be supplied with project_id"
        );
        anyhow::ensure!(
            options.section_id.is_none() || options.project_id.is_some(),
            "section_id requires project_id"
        );
        anyhow::ensure!(
            options.from.is_none() || (options.project_id.is_none() && options.cwd.is_none()),
            "forks inherit their source workspace"
        );
        anyhow::ensure!(
            options.from.is_some()
                || (options.fork_turn.is_none()
                    && options.fork_turn_id.is_none()
                    && !options.fork_latest),
            "a fork target requires a source session"
        );
        anyhow::ensure!(
            options.fork_turn.is_none() || options.fork_turn_id.is_none(),
            "fork accepts either turn or turn_id, not both"
        );
        let id = SessionId::new();
        let is_fork = options.from.is_some();
        let source_id = options.from.as_ref().or(options.parent_session_id.as_ref());
        let source = match source_id {
            Some(id) => Some(self.service.status(id).await?),
            None => None,
        };
        let mut assignment = None;
        let workspace = if let Some(project_id) = &options.project_id {
            let project = self.projects.get(project_id)?;
            let section_id = options
                .section_id
                .clone()
                .unwrap_or_else(|| project.default_section_id.clone());
            let pwd = project_directory(&project, Some(&section_id))?;
            assignment = Some((project.id, section_id));
            SessionWorkspace::External { pwd }
        } else if let Some(source) = source.as_ref().filter(|_| options.cwd.is_none()) {
            assignment = self
                .projects
                .locate_session(source.record.info.id.as_str())
                .map(|(project, assignment)| (project.id, assignment.section_id));
            if is_fork {
                source.record.info.workspace.clone()
            } else {
                // A child uses its parent's working directory; it does not own that directory.
                SessionWorkspace::External {
                    pwd: source.record.info.cwd.clone(),
                }
            }
        } else if let Some(cwd) = &options.cwd {
            let pwd = if cwd.is_absolute() {
                cwd.clone()
            } else {
                self.root.join(cwd)
            };
            let pwd = std::fs::canonicalize(pwd)?;
            if options.adopt_project
                && let Some(project) = self.projects.list().into_iter().find(|p| p.pwd == pwd)
            {
                assignment = Some((project.id, project.default_section_id));
            }
            SessionWorkspace::External { pwd }
        } else {
            SessionWorkspace::Managed
        };
        let cwd = match &workspace {
            SessionWorkspace::Managed => managed_workspace_path(&self.root, &id),
            SessionWorkspace::External { pwd } => pwd.clone(),
        };
        let (inherited_llm, inherited_mode) = source
            .as_ref()
            .map(|s| (s.record.llm.clone(), s.record.info.mode))
            .unwrap_or_else(|| self.defaults());
        let mode = options.mode.unwrap_or(inherited_mode);
        if let Some(parent_id) = &options.parent_session_id {
            let parent_mode = if source_id == Some(parent_id) {
                source
                    .as_ref()
                    .expect("parent snapshot loaded")
                    .record
                    .info
                    .mode
            } else {
                self.service.status(parent_id).await?.record.info.mode
            };
            ensure_policy_ceiling(mode, parent_mode)?
        }
        let llm = match options.model {
            Some(model) => SessionLlmSettings::new(model, options.reasoning),
            None => {
                // New child sessions start from the configured subagent model; without
                // one they keep inheriting the parent.
                let subagent = if options.parent_session_id.is_some() {
                    self.subagent()
                } else {
                    None
                };
                match subagent {
                    Some(subagent) => SessionLlmSettings::new(
                        subagent.model,
                        options.reasoning.or(subagent.reasoning),
                    ),
                    None => SessionLlmSettings::new(
                        inherited_llm.model,
                        options.reasoning.or(inherited_llm.reasoning),
                    ),
                }
            }
        };
        let result = async {
            if workspace == SessionWorkspace::Managed {
                if let Some(source) = &source {
                    copy_workspace(&source.record.info.cwd, &cwd)?;
                } else {
                    std::fs::create_dir_all(&cwd)?;
                }
            }
            self.service
                .create(NewSession {
                    from: options.from,
                    fork_turn: options.fork_turn,
                    fork_turn_id: options.fork_turn_id,
                    fork_message_id: options.fork_message_id,
                    fork_latest: options.fork_latest,
                    id: Some(id.clone()),
                    parent_session_id: options.parent_session_id,
                    title: options.title,
                    workspace: Some(workspace.clone()),
                    cwd: Some(cwd.clone()),
                    mode: Some(mode),
                    persistent: options.persistent,
                    llm: Some(llm),
                })
                .await?;
            let inherited_origin = options.origin_account_id.or_else(|| {
                source
                    .as_ref()
                    .and_then(|s| s.record.info.origin_account_id.clone())
            });
            if let Some(origin) = inherited_origin {
                self.service.set_origin_account(&id, Some(origin)).await?;
            }
            if let Some((project_id, section_id)) = assignment {
                self.projects
                    .assign_session(&project_id, Some(&section_id), id.to_string())?;
            }
            anyhow::Ok(())
        }
        .await;
        if let Err(error) = result {
            let _ = self.service.delete(&id).await;
            if workspace == SessionWorkspace::Managed && cwd.is_dir() {
                let _ = std::fs::remove_dir_all(&cwd);
            }
            return Err(error);
        }
        self.service.notify_changed(&id);
        Ok(id)
    }
}

pub(super) fn ensure_policy_ceiling(requested: SessionMode, parent: SessionMode) -> Result<()> {
    let rank = |mode| match mode {
        SessionMode::Confirm => 1,
        SessionMode::FullAccess => 2,
    };
    anyhow::ensure!(
        rank(requested) <= rank(parent),
        "subsession policy {requested:?} exceeds parent policy {parent:?}"
    );
    Ok(())
}

pub(crate) fn project_directory(project: &Project, section_id: Option<&str>) -> Result<PathBuf> {
    if let Some(section_id) = section_id {
        anyhow::ensure!(
            project.sections.iter().any(|s| s.id == section_id),
            "section not found in project: {section_id}"
        );
    }
    Ok(project.pwd.clone())
}

fn copy_workspace(source: &Path, target: &Path) -> Result<()> {
    std::fs::create_dir_all(target)?;
    for entry in std::fs::read_dir(source)? {
        let entry = entry?;
        let source_path = entry.path();
        let target_path = target.join(entry.file_name());
        if entry.file_type()?.is_dir() {
            copy_workspace(&source_path, &target_path)?;
        } else {
            std::fs::copy(&source_path, &target_path)?;
        }
    }
    Ok(())
}
