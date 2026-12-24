use anyhow::Result;
use dwo_agent_service::{
    CompactionAccepted, ConfirmationDecision, EndpointId, PromptAccepted, RuntimePhase,
    SessionConfigUpdate, SessionHeader, SessionId, SessionListItem, SessionListQuery, SessionWatch,
    TurnId,
};
use dwo_channel_api::{ChannelHost, ChannelSessionItem, SessionCreateRequest};
use dwo_context::MessageContent;
use std::path::Path;

use super::{Host, HostSessionOptions};

#[async_trait::async_trait]
impl ChannelHost for Host {
    fn profile_root_path(&self) -> &Path {
        &self.profile_root
    }

    async fn channel_language(&self) -> dwo_channel_api::ChannelLanguage {
        dwo_channel_api::ChannelLanguage::from_code(&self.channel_language_code().await)
    }

    async fn channel_state_changed(&self, channel: dwo_channel_api::ChannelKind) {
        if let Err(error) = self.publish_channel_changed(channel).await {
            tracing::warn!(%error, channel = channel.as_str(), "publish channel session change failed");
        }
    }

    async fn rename_channel_account(
        &self,
        channel: dwo_channel_api::ChannelKind,
        account_id: &str,
        name: &str,
    ) -> Result<()> {
        self.channels()
            .rename_account(channel, account_id, name)
            .await?;
        self.publish_channel_changed(channel).await?;
        Ok(())
    }

    async fn record_session_origin(&self, id: &SessionId, account_id: &str) -> Result<()> {
        let trimmed = account_id.trim();
        if trimmed.is_empty() {
            return Ok(());
        }
        self.service
            .set_origin_account(id, Some(trimmed.to_string()))
            .await?;
        Ok(())
    }

    async fn list_sessions(
        &self,
        all: bool,
        caller: Option<&SessionId>,
    ) -> Result<Vec<SessionListItem>> {
        let mut query = SessionListQuery::new(None, Some(500));
        if !all {
            query.parent_session_id = caller.cloned();
            query.roots_only = caller.is_none();
        }
        let mut sessions = Vec::new();
        loop {
            let page = self.service.list(query.clone()).await?;
            sessions.extend(page.sessions);
            if let Some(next) = page.next_cursor {
                query.cursor = Some(next);
            } else {
                return Ok(sessions);
            }
        }
    }

    async fn session_options(&self, id: &SessionId) -> Result<dwo_protocol::SessionOptions> {
        Host::session_options(self, id).await
    }

    async fn list_channel_sessions(
        &self,
        project: Option<&str>,
    ) -> Result<Vec<ChannelSessionItem>> {
        let project = project
            .map(|name| resolve_project(self, name))
            .transpose()?;
        // 频道 `/list` 跟桌面 Inbox 保持一致：所有会话都列，包括 agent 跑出来的
        // 子会话和 fork；归档的除外（`list_sessions` 默认只看活跃的）。
        // 以前这里传 false，`roots_only` 把子会话全滤掉了 —— 手机上正聊着的
        // 那个子会话自己都列不出来。
        let sessions = <Self as ChannelHost>::list_sessions(self, true, None).await?;
        let mut rows = Vec::new();
        for session in sessions {
            let section = if let Some(project) = &project {
                let Some(assignment) = project
                    .session_assignments
                    .iter()
                    .find(|a| a.session_id == session.session_id.as_str())
                else {
                    continue;
                };
                let section = project
                    .sections
                    .iter()
                    .find(|s| s.id == assignment.section_id);
                section.map(|s| (s.order, s.name.clone()))
            } else {
                None
            };
            let working = !matches!(session.status, RuntimePhase::Idle | RuntimePhase::Closing);
            rows.push((section, working, session));
        }
        rows.sort_by(|a, b| {
            a.0.cmp(&b.0)
                .then_with(|| b.1.cmp(&a.1))
                .then_with(|| b.2.updated_at.cmp(&a.2.updated_at))
                .then_with(|| a.2.session_id.as_str().cmp(b.2.session_id.as_str()))
        });
        Ok(rows
            .into_iter()
            .map(|(section, working, session)| ChannelSessionItem {
                session,
                section: section.map(|(_, name)| name),
                working,
            })
            .collect())
    }

    async fn list_skills(&self, session: Option<&SessionId>) -> Result<Vec<(String, String)>> {
        let cwd = match session {
            Some(id) => self.service.status(id).await?.record.info.cwd,
            None => self.profile_root.clone(),
        };
        let skills = self
            .active_skill_snapshots(&cwd)?
            .into_iter()
            .filter(|skill| !skill.name.chars().any(char::is_whitespace))
            .map(|skill| (skill.name, skill.description))
            .collect();
        Ok(skills)
    }

    async fn create_session(&self, request: SessionCreateRequest) -> Result<SessionHeader> {
        let project = request
            .project
            .as_deref()
            .map(|name| resolve_project(self, name))
            .transpose()?;
        let section_id = match (&project, request.section.as_deref()) {
            (Some(project), Some(name)) => {
                let matches: Vec<_> = project.sections.iter().filter(|s| s.name == name).collect();
                anyhow::ensure!(
                    matches.len() == 1,
                    "Section '{name}' is missing or ambiguous"
                );
                Some(matches[0].id.clone())
            }
            (None, Some(_)) => anyhow::bail!("A section requires a project"),
            _ => None,
        };
        let id = self
            .create_session(HostSessionOptions {
                project_id: project.map(|p| p.id),
                section_id,
                title: request.title,
                cwd: request.cwd,
                adopt_project: true,
                from: request.from,
                fork_turn: request.fork_turn,
                fork_latest: request.fork_latest,
                ..HostSessionOptions::default()
            })
            .await?;
        Ok(self.service.status(&id).await?.record)
    }

    async fn watch_session(&self, id: &SessionId) -> Result<SessionWatch> {
        Ok(self.service.watch(id).await?)
    }

    async fn cancel_session(&self, id: &SessionId, expected_turn_id: Option<TurnId>) -> Result<()> {
        Ok(self.service.cancel(id, expected_turn_id).await?)
    }

    async fn compact_session(
        &self,
        id: &SessionId,
        endpoint: EndpointId,
    ) -> Result<CompactionAccepted> {
        Ok(self.service.compact(id, endpoint).await?)
    }

    async fn prompt_internal(&self, id: &SessionId, content: MessageContent) -> Result<TurnId> {
        Ok(self.service.prompt_internal(id, content).await?)
    }

    async fn set_session_config(&self, id: &SessionId, update: SessionConfigUpdate) -> Result<()> {
        Ok(self.service.set_config(id, update).await?)
    }

    async fn resolve_session_permission(
        &self,
        id: &SessionId,
        endpoint: EndpointId,
        request_id: String,
        decision: ConfirmationDecision,
    ) -> Result<()> {
        Ok(self
            .service
            .respond_permission(id, endpoint, request_id, decision)
            .await?)
    }

    async fn prompt_session(
        &self,
        id: &SessionId,
        endpoint: EndpointId,
        content: MessageContent,
    ) -> Result<PromptAccepted> {
        Host::prompt_session(self, id, endpoint, content).await
    }

    async fn answer_questionnaire(
        &self,
        id: &SessionId,
        endpoint: EndpointId,
        reply: dwo_agent_service::QuestionnaireReply,
    ) -> Result<dwo_agent_service::QuestionnaireReceipt> {
        let _lifecycle = self.sessions.lifecycle.read().await;
        Ok(self
            .service
            .answer_questionnaire(id, endpoint, None, reply)
            .await?)
    }
}

fn resolve_project(host: &Host, name: &str) -> Result<dwo_agent_service::project::Project> {
    let matches: Vec<_> = host
        .projects
        .list()
        .into_iter()
        .filter(|p| p.name == name)
        .collect();
    anyhow::ensure!(
        matches.len() == 1,
        "Project '{name}' is missing or ambiguous"
    );
    Ok(matches.into_iter().next().unwrap())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn channel_answer_without_a_pending_questionnaire_does_not_submit_a_prompt() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            super::super::tests::write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        let session = <Host as ChannelHost>::create_session(&host, SessionCreateRequest::default())
            .await
            .unwrap();
        let _shared = host.sessions.lifecycle.read().await;
        let error = tokio::time::timeout(
            std::time::Duration::from_secs(2),
            <Host as ChannelHost>::answer_questionnaire(
                &host,
                &session.info.id,
                EndpointId::new(),
                dwo_agent_service::QuestionnaireReply::Text {
                    text: "随便一句话".into(),
                },
            ),
        )
        .await
        .unwrap()
        .unwrap_err();
        assert!(matches!(
            error.downcast_ref::<dwo_agent_service::SessionServiceError>(),
            Some(dwo_agent_service::SessionServiceError::QuestionnaireNotPending)
        ));
        let view = host.service.watch(&session.info.id).await.unwrap().view;
        assert!(view.active_turn_id.is_none());
        assert!(view.transcript.is_empty());
        drop(_shared);
        host.shutdown().await;
    }

    #[tokio::test]
    async fn channel_creation_scopes_and_archive_preserve_sessions() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            super::super::tests::write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        let project = host
            .projects
            .create(dwo_agent_service::project::CreateProject {
                name: Some("My project".into()),
                pwd: root.path().to_path_buf(),
            })
            .unwrap();
        let section = host
            .projects
            .create_section(&project.id, "Development".into(), Some("#ffffff".into()))
            .unwrap();
        let plain = <Host as ChannelHost>::create_session(&host, SessionCreateRequest::default())
            .await
            .unwrap();
        assert!(matches!(
            plain.info.workspace,
            dwo_agent_service::SessionWorkspace::Managed
        ));
        assert!(
            host.projects
                .locate_session(plain.info.id.as_str())
                .is_none()
        );
        let default = <Host as ChannelHost>::create_session(
            &host,
            SessionCreateRequest {
                project: Some("My project".into()),
                ..Default::default()
            },
        )
        .await
        .unwrap();
        assert_eq!(
            host.projects
                .locate_session(default.info.id.as_str())
                .unwrap()
                .1
                .section_id,
            project.default_section_id
        );
        let scoped = <Host as ChannelHost>::create_session(
            &host,
            SessionCreateRequest {
                project: Some("My project".into()),
                section: Some("Development".into()),
                ..Default::default()
            },
        )
        .await
        .unwrap();
        assert_eq!(
            host.projects
                .locate_session(scoped.info.id.as_str())
                .unwrap()
                .1
                .section_id,
            section.id
        );
        assert_eq!(
            host.list_channel_sessions(Some("My project"))
                .await
                .unwrap()
                .len(),
            2
        );
        let inbox = host.list_channel_sessions(None).await.unwrap();
        assert_eq!(inbox.len(), 3);
        assert!(inbox.iter().all(|item| !item.working));
        // 子会话也要进 Inbox（跟桌面一样），不然频道里正聊着的子会话列不出来。
        let child = host
            .sessions
            .create(HostSessionOptions {
                parent_session_id: Some(plain.info.id.clone()),
                ..Default::default()
            })
            .await
            .unwrap();
        let inbox = host.list_channel_sessions(None).await.unwrap();
        assert_eq!(inbox.len(), 4);
        assert!(inbox.iter().any(|item| item.session.session_id == child
            && item.session.parent_session_id.as_ref() == Some(&plain.info.id)));
        assert!(host.list_skills(None).await.is_ok());
        assert!(
            <Host as ChannelHost>::create_session(
                &host,
                SessionCreateRequest {
                    project: Some("Missing".into()),
                    ..Default::default()
                }
            )
            .await
            .is_err()
        );
        assert!(
            <Host as ChannelHost>::create_session(
                &host,
                SessionCreateRequest {
                    project: Some("My project".into()),
                    section: Some("Missing".into()),
                    ..Default::default()
                }
            )
            .await
            .is_err()
        );
        host.archive_session(&scoped.info.id).await.unwrap();
        assert!(host.service.is_archived(&scoped.info.id).await.unwrap());
        assert_eq!(
            host.list_channel_sessions(Some("My project"))
                .await
                .unwrap()
                .len(),
            1
        );
        // 归档的不进 Inbox：4 条里少掉刚归档的那条。
        assert_eq!(host.list_channel_sessions(None).await.unwrap().len(), 3);
        host.shutdown().await;
    }
}
