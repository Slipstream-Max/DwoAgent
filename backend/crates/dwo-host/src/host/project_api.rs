use std::path::PathBuf;
use std::sync::Arc;

use anyhow::{Context, Result};
use dwo_agent_service::SessionId;
use dwo_agent_service::project::CreateProject;
use serde::Deserialize;
use serde_json::{Value, json};

use super::Host;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ProjectIdParam {
    project_id: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct AddProjectParam {
    name: Option<String>,
    pwd: PathBuf,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SetProjectParam {
    project_id: String,
    name: Option<String>,
    pwd: Option<PathBuf>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ProjectRuleParam {
    project_id: String,
    content: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SectionParam {
    project_id: String,
    section_id: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct AddSectionParam {
    project_id: String,
    name: String,
    color: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SetSectionParam {
    project_id: String,
    section_id: String,
    name: Option<String>,
    color: Option<String>,
    position: Option<usize>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SetProjectSessionParam {
    project_id: Option<String>,
    section_id: Option<String>,
    session_id: String,
}

impl Host {
    pub(crate) async fn dispatch_project(
        self: &Arc<Self>,
        method: &str,
        params: Value,
    ) -> Result<Value> {
        match method {
            "project.list" => Ok(serde_json::to_value(self.projects.list())?),
            "project.get" => {
                let p: ProjectIdParam = serde_json::from_value(params)?;
                Ok(serde_json::to_value(self.projects.get(&p.project_id)?)?)
            }
            "project.add" => {
                let p: AddProjectParam = serde_json::from_value(params)?;
                anyhow::ensure!(p.pwd.is_absolute(), "project pwd must be absolute");
                let project = self.projects.create(CreateProject {
                    name: p.name,
                    pwd: p.pwd,
                })?;
                if let Err(error) = self.adopt_sessions_for_project(&project.id).await {
                    tracing::warn!(
                        event = "project.session_adoption_failed",
                        project_id = %project.id,
                        error = %format!("{error:#}"),
                        "adopt cwd sessions for new project failed"
                    );
                }
                self.project_changed(&project.id, "add").await;
                Ok(serde_json::to_value(project)?)
            }
            "project.set" => {
                let p: SetProjectParam = serde_json::from_value(params)?;
                anyhow::ensure!(
                    p.name.is_some() || p.pwd.is_some(),
                    "project.set requires name or pwd"
                );
                let previous = self.projects.get(&p.project_id)?;
                let project = self.projects.update_project(&p.project_id, p.name, p.pwd)?;
                if project.pwd != previous.pwd {
                    super::rehang_project_sessions(
                        &self.projects,
                        &self.service,
                        &project.id,
                        None,
                    )
                    .await?;
                }
                if let Err(error) = self.adopt_sessions_for_project(&project.id).await {
                    tracing::warn!(
                        event = "project.session_adoption_failed",
                        project_id = %project.id,
                        error = %format!("{error:#}"),
                        "adopt cwd sessions for updated project failed"
                    );
                }
                self.project_changed(&p.project_id, "set").await;
                Ok(serde_json::to_value(project)?)
            }
            "project.del" => {
                let p: ProjectIdParam = serde_json::from_value(params)?;
                self.schedule.remove_project_config(&p.project_id).await?;
                let _lifecycle = self.sessions.lifecycle.write().await;
                self.projects.delete(&p.project_id)?;
                self.project_changed(&p.project_id, "del").await;
                Ok(json!({"deleted": true}))
            }
            "project.rule.get" => {
                let p: ProjectRuleParam = serde_json::from_value(params)?;
                Ok(json!({"content": self.projects.project_rule(&p.project_id)?}))
            }
            "project.rule.set" => {
                let p: ProjectRuleParam = serde_json::from_value(params)?;
                self.projects.set_project_rule(
                    &p.project_id,
                    p.content.as_deref().context("content is required")?,
                )?;
                self.project_changed(&p.project_id, "rule.set").await;
                Ok(json!({"updated": true}))
            }
            "project.section.add" => {
                let p: AddSectionParam = serde_json::from_value(params)?;
                let section = self
                    .projects
                    .create_section(&p.project_id, p.name, p.color)?;
                self.project_changed(&p.project_id, "section.add").await;
                Ok(serde_json::to_value(section)?)
            }
            "project.section.set" => {
                let p: SetSectionParam = serde_json::from_value(params)?;
                anyhow::ensure!(
                    p.name.is_some() || p.color.is_some() || p.position.is_some(),
                    "project.section.set requires name, color, or position"
                );
                if p.name.is_some() || p.color.is_some() {
                    let current_name = match p.name {
                        Some(name) => name,
                        None => {
                            self.projects
                                .get(&p.project_id)?
                                .sections
                                .into_iter()
                                .find(|s| s.id == p.section_id)
                                .context("section not found")?
                                .name
                        }
                    };
                    self.projects.update_section(
                        &p.project_id,
                        &p.section_id,
                        current_name,
                        p.color,
                    )?;
                }
                if let Some(position) = p.position {
                    let sections =
                        self.projects
                            .reorder_section(&p.project_id, &p.section_id, position)?;
                    self.project_changed(&p.project_id, "section.set").await;
                    return Ok(serde_json::to_value(sections)?);
                }
                let section = self
                    .projects
                    .get(&p.project_id)?
                    .sections
                    .into_iter()
                    .find(|s| s.id == p.section_id)
                    .context("section not found")?;
                self.project_changed(&p.project_id, "section.set").await;
                Ok(serde_json::to_value(section)?)
            }
            "project.section.del" => {
                let p: SectionParam = serde_json::from_value(params)?;
                let _lifecycle = self.sessions.lifecycle.write().await;
                anyhow::ensure!(
                    !self
                        .schedule
                        .list(&Some(p.project_id.clone()))
                        .await
                        .iter()
                        .any(|job| job.entry.section_id.as_deref() == Some(p.section_id.as_str())),
                    "section still owns schedule entries"
                );
                let project = self.projects.delete_section(&p.project_id, &p.section_id)?;
                self.project_changed(&p.project_id, "section.del").await;
                Ok(serde_json::to_value(project)?)
            }
            "project.session.set" => {
                let p: SetProjectSessionParam = serde_json::from_value(params)?;
                if let Some(project_id) = p.project_id.as_deref() {
                    let id = SessionId::parse(p.session_id).map_err(anyhow::Error::msg)?;
                    let assignment = self
                        .sessions
                        .assign(project_id, p.section_id.as_deref(), &id)
                        .await?;
                    self.project_changed(project_id, "session.set").await;
                    Ok(serde_json::to_value(assignment)?)
                } else {
                    let _lifecycle = self.sessions.lifecycle.write().await;
                    let (owner, _) = self
                        .projects
                        .locate_session(&p.session_id)
                        .context("session has no project")?;
                    self.projects.unassign_session(&p.session_id)?;
                    self.project_changed(&owner.id, "session.unset").await;
                    Ok(json!({"unassigned": true}))
                }
            }
            _ => anyhow::bail!("unknown project method: {method}"),
        }
    }

    async fn project_changed(&self, project_id: &str, action: &str) {
        self.events
            .publish(
                "project.changed",
                json!({"projectId": project_id, "action": action}),
            )
            .await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::host::tests::write_test_profile;

    #[tokio::test]
    async fn project_add_does_not_require_git() {
        let root = tempfile::tempdir().unwrap();
        let project_dir = root.path().join("plain-directory");
        std::fs::create_dir_all(&project_dir).unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();

        let project = host
            .handle_method("project.add", json!({"pwd": project_dir}))
            .await
            .unwrap();
        assert!(project.get("repository").is_none());
        host.shutdown().await;
    }
}
