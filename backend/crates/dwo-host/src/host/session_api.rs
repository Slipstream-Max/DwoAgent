use std::path::{Path, PathBuf};
use std::sync::Arc;

use anyhow::{Context, Result};
use dwo_agent_service::{
    DEFAULT_SPINE_PAGE_TURNS, EditPrompt, EndpointId, MessageId, PromptAccepted, SessionId,
    SessionListQuery, SessionNotification, SessionSearchQuery, SessionService, SessionServiceError,
    SessionUpdate, SessionViewOptions,
};
use dwo_context::MessageContent;
use dwo_tools::{ConfirmationDecision, SessionMode};
use serde::Deserialize;
use serde_json::{Value, json};

use super::{Host, HostSessionOptions, session_manager::ensure_policy_ceiling};
use dwo_context::prompt_directives::{
    AvailableSession, AvailableSkill, DirectiveKinds, directive_kinds,
    expand as expand_prompt_directives, session_directive_ids,
};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SessionIdParam {
    session_id: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct AddSessionParam {
    title: Option<String>,
    cwd: Option<PathBuf>,
    project_id: Option<String>,
    section_id: Option<String>,
    policy_mode: Option<SessionMode>,
    model: Option<String>,
    reasoning: Option<String>,
    persistent: Option<bool>,
    from_session_id: Option<String>,
    turn: Option<u32>,
    turn_id: Option<String>,
    message_id: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct EditPromptParam {
    session_id: String,
    turn_id: String,
    message_id: String,
    endpoint_id: Option<String>,
    message: PromptMessage,
    #[serde(default)]
    confirm_rewind: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ListSessionParam {
    #[serde(default)]
    all: bool,
    caller_session_id: Option<String>,
    cursor: Option<usize>,
    limit: Option<usize>,
    cwd: Option<PathBuf>,
    #[serde(default)]
    archived: bool,
    #[serde(default)]
    forked: bool,
    #[serde(default)]
    include_archived: bool,
}

#[derive(Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct PromptParam {
    pub(super) session_id: Option<String>,
    pub(super) from_session_id: Option<String>,
    pub(super) caller_session_id: Option<String>,
    pub(super) endpoint_id: String,
    pub(super) message: PromptMessage,
    pub(super) title: Option<String>,
    pub(super) cwd: Option<PathBuf>,
    pub(super) project_id: Option<String>,
    pub(super) section_id: Option<String>,
    pub(super) policy_mode: Option<SessionMode>,
    pub(super) model: Option<String>,
    pub(super) reasoning: Option<String>,
    pub(super) persistent: Option<bool>,
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase", deny_unknown_fields)]
enum SessionRespondParam {
    #[serde(rename_all = "camelCase")]
    Permission {
        session_id: String,
        endpoint_id: String,
        request_id: String,
        allowed: bool,
        reason: Option<String>,
    },
    #[serde(rename_all = "camelCase")]
    Questionnaire {
        session_id: String,
        endpoint_id: String,
        #[serde(default)]
        questionnaire_id: Option<String>,
        #[serde(default)]
        answers: Option<Vec<String>>,
        #[serde(default)]
        skip: bool,
    },
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SessionCommandParam {
    session_id: String,
    endpoint_id: String,
    caller_session_id: Option<String>,
}

#[derive(Clone, Deserialize)]
#[serde(untagged)]
pub(super) enum PromptMessage {
    Text(String),
    Content(MessageContent),
}

impl PromptMessage {
    pub(super) fn into_content(self) -> MessageContent {
        match self {
            Self::Text(text) => MessageContent::text(text),
            Self::Content(content) => content,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SessionTurnListParam {
    session_id: String,
    #[serde(default)]
    mode: Option<String>,
    #[serde(default)]
    query: Option<String>,
    #[serde(default)]
    match_case: bool,
    #[serde(default)]
    whole_word: bool,
    #[serde(default)]
    use_regex: bool,
    #[serde(default)]
    around_turn_id: Option<String>,
    #[serde(default)]
    radius: Option<usize>,
    #[serde(default)]
    before_turn_id: Option<String>,
    #[serde(default)]
    limit: Option<usize>,
    #[serde(default)]
    turns: Option<usize>,
    #[serde(default)]
    spine_limit: Option<usize>,
    #[serde(default)]
    after_turn_id: Option<String>,
    #[serde(default)]
    since_seq: Option<u64>,
    #[serde(default)]
    through_seq: Option<u64>,
    #[serde(default)]
    anchor_turn_id: Option<String>,
    #[serde(default)]
    max_events: Option<usize>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SessionSuggestionParam {
    session_id: String,
    expected_turn_id: String,
    model: Option<String>,
    reasoning: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct CancelParam {
    session_id: String,
    turn_id: Option<String>,
    caller_session_id: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct KillTerminalParam {
    session_id: String,
    terminal_id: String,
    caller_session_id: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SessionSetParam {
    #[serde(alias = "id")]
    session_id: Option<String>,
    ids: Option<Vec<String>>,
    caller_session_id: Option<String>,
    title: Option<String>,
    policy_mode: Option<SessionMode>,
    model: Option<String>,
    reasoning: Option<String>,
    persistent: Option<bool>,
    regenerate_title: Option<bool>,
    archived: Option<bool>,
}

impl Host {
    pub async fn create_session(&self, options: HostSessionOptions) -> Result<SessionId> {
        self.sessions.create(options).await
    }

    pub async fn delete_session(&self, id: &SessionId) -> Result<()> {
        let _lifecycle = self.sessions.lifecycle.write().await;
        if self.service.is_archived(id).await? {
            match self.service.delete(id).await {
                Ok(()) | Err(SessionServiceError::SessionNotFound(_)) => {}
                Err(error) => return Err(error.into()),
            }
        } else {
            match self.service.status(id).await {
                Err(SessionServiceError::SessionNotFound(_)) => {}
                Err(error) => return Err(error.into()),
                Ok(_) => anyhow::bail!("archive the session before deleting it"),
            }
        }
        cleanup_deleted_session_resources(&self.profile_root, id).await?;
        Ok(())
    }

    pub async fn archive_session(&self, id: &SessionId) -> Result<()> {
        let _lifecycle = self.sessions.lifecycle.write().await;
        self.service.archive(id).await?;
        self.projects.unassign_session(id.as_str())?;
        Ok(())
    }

    pub async fn unarchive_session(&self, id: &SessionId) -> Result<()> {
        let _lifecycle = self.sessions.lifecycle.write().await;
        self.service.unarchive(id).await?;
        Ok(())
    }

    pub(crate) async fn session_count(&self) -> Result<usize> {
        Ok(self.service.count().await?)
    }

    pub async fn session_options(&self, id: &SessionId) -> Result<dwo_protocol::SessionOptions> {
        let config = self.service.status(id).await?.record.config();
        Ok(dwo_protocol::SessionOptions {
            config: dwo_protocol::SessionConfig {
                mode: config.mode,
                model: config.model,
                reasoning: config.reasoning,
                persistent: config.persistent,
            },
            models: self.profile.read().model_options.clone(),
        })
    }

    /// Direct Rust helper for tests (replaces `session.snapshot` RPC).
    pub async fn session_snapshot(&self, id: &SessionId) -> Result<Value> {
        Ok(serde_json::to_value(self.service.snapshot(id).await?)?)
    }

    pub(crate) async fn dispatch_session(
        self: &Arc<Self>,
        method: &str,
        params: Value,
        btw_events: Option<tokio::sync::mpsc::Sender<dwo_agent_service::ModelStreamEvent>>,
    ) -> Result<Value> {
        match method {
            "session.list" | "session.list.compact" => {
                let compact = method == "session.list.compact";
                let mut params = params;
                // Keep session.list's strict parameter validation unchanged.
                let ids = if compact {
                    params
                        .as_object_mut()
                        .and_then(|object| object.remove("sessionIds"))
                        .map(|value| -> Result<Vec<SessionId>> {
                            let values = value.as_array().context("sessionIds must be an array")?;
                            anyhow::ensure!(
                                (1..=64).contains(&values.len()),
                                "sessionIds must contain 1 to 64 IDs"
                            );
                            values
                                .iter()
                                .map(|id| {
                                    SessionId::parse(id.as_str().context("invalid session ID")?)
                                        .map_err(anyhow::Error::msg)
                                })
                                .collect()
                        })
                        .transpose()?
                } else {
                    None
                };
                let params: ListSessionParam = serde_json::from_value(params)?;
                let mut query = SessionListQuery::new(params.cursor, params.limit);
                query.cwd = params.cwd;
                query.archived = params.archived;
                query.forked_only = params.forked;
                query.include_archived = params.include_archived;
                if !params.all {
                    query.parent_session_id =
                        parse_optional_session(params.caller_session_id.clone())?;
                    query.roots_only = query.parent_session_id.is_none();
                }
                let page = if compact {
                    self.service.list_compact(query, ids).await?
                } else {
                    self.service.list(query).await?
                };
                Ok(serde_json::to_value(page)?)
            }
            "session.genui.list" => {
                #[derive(Deserialize)]
                #[serde(rename_all = "camelCase", deny_unknown_fields)]
                struct Pages {
                    session_id: String,
                    before: Option<i64>,
                    page_id: Option<String>,
                }
                let p: Pages = serde_json::from_value(params)?;
                let id = SessionId::parse(p.session_id).map_err(anyhow::Error::msg)?;
                Ok(serde_json::to_value(
                    self.service.genui_list(&id, p.before, p.page_id).await?,
                )?)
            }
            "session.genui.manage" => {
                #[derive(Deserialize)]
                #[serde(rename_all = "camelCase", deny_unknown_fields)]
                struct Manage {
                    session_id: String,
                    command: dwo_agent_service::GenUiCommand,
                }
                let p: Manage = serde_json::from_value(params)?;
                let id = SessionId::parse(p.session_id).map_err(anyhow::Error::msg)?;
                let result = self.service.genui_manage(&id, p.command).await?;
                if result.changed {
                    self.events.publish("session.genui.changed",json!({
                        "sessionId":id,"pageId":result.page.page_id,"revision":result.page.revision,
                        "stateRevision":result.page.state_revision,"deleted":result.deleted
                    })).await;
                }
                Ok(serde_json::to_value(result)?)
            }
            "session.openui.list" => {
                #[derive(Deserialize)]
                #[serde(rename_all = "camelCase", deny_unknown_fields)]
                struct ListViews {
                    session_id: String,
                    before: Option<(i64, i64)>,
                    message_id: Option<String>,
                }
                let p: ListViews = serde_json::from_value(params)?;
                let id = SessionId::parse(p.session_id).map_err(anyhow::Error::msg)?;
                Ok(serde_json::to_value(
                    self.service
                        .openui_views(&id, p.before, p.message_id)
                        .await?,
                )?)
            }
            "session.openui.update" => {
                #[derive(Deserialize)]
                #[serde(rename_all = "camelCase", deny_unknown_fields)]
                struct Update {
                    session_id: String,
                    patch: dwo_agent_service::OpenUiPatch,
                }
                let p: Update = serde_json::from_value(params)?;
                let id = SessionId::parse(p.session_id).map_err(anyhow::Error::msg)?;
                let message = p.patch.message_id.clone();
                let block = p.patch.block_index;
                let result = self.service.update_openui(&id, p.patch).await?;
                if result.changed {
                    // The notification stream is shared with inventory clients.
                    // Only authenticated view readers should see form values.
                    self.events.publish("session.openui.changed",json!({
                        "sessionId":id,"messageId":message,"blockIndex":block,"revision":result.revision
                    })).await;
                }
                Ok(serde_json::to_value(result)?)
            }
            "session.artifacts" => {
                let paths = self.session_artifact_paths(&parse_session(params)?).await?;
                Ok(json!({ "paths": paths }))
            }
            "session.get" => {
                let id = parse_session(params)?;
                let mut value = serde_json::to_value(self.service.status(&id).await?)?;
                let contacts = self.service.session_contacts(&id).await?;
                value["a2a"] = json!({
                    "autoWakeSuppressed": contacts.stopped.contains(&id),
                    "pendingMessages": contacts.inbox.iter().filter(|m| m.target == id && !m.consumed).collect::<Vec<_>>(),
                    "waitingContacts": contacts.rounds.iter().filter(|r| r.requester == id && r.outcome.is_none()).collect::<Vec<_>>(),
                    "outboundWaiting": contacts.outbound_waiting(&id),
                    "todoReplies": contacts.todo_replies(&id),
                });
                Ok(value)
            }
            "session.turn.list" => {
                let params: SessionTurnListParam = serde_json::from_value(params)?;
                let id = SessionId::parse(params.session_id).map_err(anyhow::Error::msg)?;
                let mode = params.mode.as_deref();
                if mode == Some("search") || params.query.is_some() {
                    let query = SessionSearchQuery {
                        query: params
                            .query
                            .context("session.turn.list search mode requires query")?,
                        match_case: params.match_case,
                        whole_word: params.whole_word,
                        use_regex: params.use_regex,
                    };
                    Ok(serde_json::to_value(
                        self.service.search(&id, &query).await?,
                    )?)
                } else if mode == Some("history") || params.around_turn_id.is_some() {
                    let around = params
                        .around_turn_id
                        .context("session.turn.list history mode requires aroundTurnId")?;
                    let turn_id = dwo_context::TurnId::parse(around).map_err(anyhow::Error::msg)?;
                    Ok(serde_json::to_value(
                        self.service
                            .history(&id, &turn_id, params.radius.unwrap_or(2))
                            .await?,
                    )?)
                } else if mode == Some("spine") || params.before_turn_id.is_some() {
                    let before_turn_id = params
                        .before_turn_id
                        .filter(|value| !value.trim().is_empty())
                        .map(dwo_context::TurnId::parse)
                        .transpose()
                        .map_err(anyhow::Error::msg)?;
                    Ok(serde_json::to_value(
                        self.service
                            .spine_page(
                                &id,
                                before_turn_id.as_ref(),
                                params.limit.unwrap_or(DEFAULT_SPINE_PAGE_TURNS),
                            )
                            .await?,
                    )?)
                } else if mode == Some("since") {
                    let after_seq = params
                        .since_seq
                        .context("session.turn.list since mode requires sinceSeq")?;
                    let through_seq = params
                        .through_seq
                        .context("session.turn.list since mode requires throughSeq")?;
                    let anchor_turn_id = params
                        .anchor_turn_id
                        .filter(|value| !value.trim().is_empty())
                        .map(dwo_context::TurnId::parse)
                        .transpose()
                        .map_err(anyhow::Error::msg)?;
                    let events = self
                        .service
                        .events_since(
                            &id,
                            after_seq,
                            through_seq,
                            anchor_turn_id.as_ref(),
                            params.max_events.unwrap_or(512).clamp(1, 2048),
                        )
                        .await?;
                    Ok(json!({ "events": events }))
                } else {
                    anyhow::ensure!(
                        mode.is_none() || mode == Some("view"),
                        "unknown session.turn.list mode: {}",
                        mode.unwrap_or_default()
                    );
                    let after_turn_id = params
                        .after_turn_id
                        .filter(|value| !value.trim().is_empty())
                        .map(dwo_context::TurnId::parse)
                        .transpose()
                        .map_err(anyhow::Error::msg)?;
                    Ok(serde_json::to_value(
                        self.service
                            .view_with_options(
                                &id,
                                SessionViewOptions {
                                    turns: params.turns.unwrap_or(3),
                                    spine_limit: params
                                        .spine_limit
                                        .unwrap_or(DEFAULT_SPINE_PAGE_TURNS),
                                    after_turn_id,
                                    since_seq: params.since_seq,
                                },
                            )
                            .await?,
                    )?)
                }
            }
            "session.btw" => {
                #[derive(Deserialize)]
                #[serde(rename_all = "camelCase", deny_unknown_fields)]
                struct Ask {
                    session_id: String,
                    request_id: String,
                    #[serde(default)]
                    stream: bool,
                    context: String,
                    history: Vec<(String, String)>,
                    question: String,
                    model: Option<String>,
                    reasoning: Option<String>,
                }
                let p: Ask = serde_json::from_value(params)?;
                let id = SessionId::parse(p.session_id).map_err(anyhow::Error::msg)?;
                anyhow::ensure!(
                    p.model.is_some() || p.reasoning.is_none(),
                    "a side question reasoning override requires a model"
                );
                let selection = p.model.map(|model| dwo_agent_service::ModelSelection {
                    model,
                    reasoning: p.reasoning,
                });
                let answer = self
                    .service
                    .ask_btw(
                        &id,
                        dwo_agent_service::BtwQuestion {
                            request: p.request_id,
                            context: p.context,
                            history: p.history,
                            question: p.question,
                            selection,
                        },
                        if p.stream { btw_events } else { None },
                    )
                    .await?;
                Ok(json!({"answer":answer}))
            }
            "session.btw.cancel" => {
                #[derive(Deserialize)]
                #[serde(rename_all = "camelCase", deny_unknown_fields)]
                struct Cancel {
                    session_id: String,
                    request_id: String,
                }
                let p: Cancel = serde_json::from_value(params)?;
                let id = SessionId::parse(p.session_id).map_err(anyhow::Error::msg)?;
                self.service.cancel_btw(&id, p.request_id);
                Ok(json!({}))
            }
            "session.prompt.suggest" => {
                let params: SessionSuggestionParam = serde_json::from_value(params)?;
                let id = SessionId::parse(params.session_id).map_err(anyhow::Error::msg)?;
                let turn_id = dwo_context::TurnId::parse(params.expected_turn_id)
                    .map_err(anyhow::Error::msg)?;
                let suggestion = self
                    .service
                    .suggest_next_input(
                        &id,
                        &turn_id,
                        params.model.as_deref(),
                        params.reasoning.as_deref(),
                    )
                    .await?;
                Ok(json!({"turnId": turn_id, "suggestion": suggestion}))
            }
            "session.add" => {
                let params: AddSessionParam = serde_json::from_value(params)?;
                if let Some(source) = params.from_session_id {
                    anyhow::ensure!(
                        params.model.is_none()
                            && params.reasoning.is_none()
                            && params.persistent.is_none()
                            && params.policy_mode.is_none(),
                        "a fork inherits the source session configuration"
                    );
                    anyhow::ensure!(
                        params.cwd.is_none()
                            && params.project_id.is_none()
                            && params.section_id.is_none(),
                        "cwd, projectId and sectionId cannot be used when forking a session"
                    );
                    let source_id = SessionId::parse(source).map_err(anyhow::Error::msg)?;
                    let turn_id = params
                        .turn_id
                        .map(dwo_context::TurnId::parse)
                        .transpose()
                        .map_err(anyhow::Error::msg)?;
                    let message_id = params
                        .message_id
                        .map(MessageId::parse)
                        .transpose()
                        .map_err(anyhow::Error::msg)?;
                    anyhow::ensure!(
                        params.turn.is_none() as u8
                            + turn_id.is_none() as u8
                            + message_id.is_none() as u8
                            >= 2,
                        "session.add fork accepts only one of turn, turnId, or messageId"
                    );
                    let fork_latest =
                        params.turn.is_none() && turn_id.is_none() && message_id.is_none();
                    let id = self
                        .create_session(HostSessionOptions {
                            from: Some(source_id.clone()),
                            title: params.title,
                            fork_turn: params.turn,
                            fork_turn_id: turn_id,
                            fork_message_id: message_id,
                            fork_latest,
                            ..HostSessionOptions::default()
                        })
                        .await?;
                    let status = self.service.status(&id).await?;
                    let usage = status.usage;
                    let message_id = self
                        .service
                        .publish_notification(
                            &source_id,
                            SessionNotification {
                                origin: None,
                                category: "fork_completed".to_string(),
                                level: dwo_agent_service::NotificationLevel::Success,
                                text: format!("Forked session {id}."),
                                data: json!({"forkedSessionId": id}),
                            },
                        )
                        .await?;
                    Ok(json!({
                        "sessionId": id,
                        "title": status.record.info.title,
                        "messageId": message_id,
                        "usage": usage,
                    }))
                } else {
                    anyhow::ensure!(
                        params.turn.is_none()
                            && params.turn_id.is_none()
                            && params.message_id.is_none(),
                        "turn, turnId and messageId require fromSessionId"
                    );
                    let id = self
                        .create_session(HostSessionOptions {
                            title: params.title,
                            cwd: params.cwd,
                            adopt_project: true,
                            project_id: params.project_id,
                            section_id: params.section_id,
                            mode: params.policy_mode,
                            model: params.model,
                            reasoning: params.reasoning,
                            persistent: params.persistent,
                            ..HostSessionOptions::default()
                        })
                        .await?;
                    let status = self.service.status(&id).await?;
                    Ok(json!({
                        "sessionId": id,
                        "title": status.record.info.title,
                        "session": status.record,
                        "usage": status.usage,
                    }))
                }
            }
            "session.prompt.edit" => {
                let params: EditPromptParam = serde_json::from_value(params)?;
                let session_id = SessionId::parse(params.session_id).map_err(anyhow::Error::msg)?;
                let turn_id =
                    dwo_context::TurnId::parse(params.turn_id).map_err(anyhow::Error::msg)?;
                let message_id = MessageId::parse(params.message_id).map_err(anyhow::Error::msg)?;
                let endpoint = params
                    .endpoint_id
                    .map(EndpointId::parse)
                    .transpose()
                    .map_err(anyhow::Error::msg)?
                    .unwrap_or_else(EndpointId::new);
                let _lifecycle = self.sessions.lifecycle.read().await;
                let cwd = self.service.status(&session_id).await?.record.info.cwd;
                let content = self
                    .resolve_staged_prompt_images(params.message.into_content())
                    .await?;
                let content = self.expand_prompt_directives(&cwd, content).await?;
                let accepted = match self
                    .service
                    .edit_prompt(
                        &session_id,
                        endpoint,
                        EditPrompt {
                            turn_id,
                            message_id,
                            content,
                            confirm_rewind: params.confirm_rewind,
                        },
                    )
                    .await
                {
                    Ok(accepted) => accepted,
                    Err(error @ SessionServiceError::EditConfirmationRequired(removed_turns)) => {
                        return Err(dwo_protocol::TypedRpcError::with_data(
                            "confirmation_required",
                            error.to_string(),
                            json!({ "removedTurns": removed_turns }),
                        )
                        .into());
                    }
                    Err(error) => return Err(error.into()),
                };
                self.events
                    .publish(
                        "session.openui.changed",
                        json!({"sessionId":session_id,"rewind":true}),
                    )
                    .await;
                Ok(json!({
                    "sessionId": session_id,
                    "turnId": accepted.turn_id,
                    "messageId": accepted.message_id,
                    "beforeStep": accepted.before_step,
                }))
            }
            "session.del" => {
                let id = parse_session(params)?;
                self.delete_session(&id).await?;
                Ok(json!({"deleted": true}))
            }
            "session.prompt" => {
                let request_fingerprint = serde_json::to_string(&params)?;
                let send_id = params
                    .get("_a2a_send_id")
                    .and_then(Value::as_str)
                    .map(str::to_owned)
                    .unwrap_or_else(|| uuid::Uuid::new_v4().to_string());
                // Serialize the same send before target creation/configuration too.
                let send_lock = {
                    let mut locks = self.a2a_send_locks.lock().await;
                    locks.retain(|_, lock| lock.strong_count() > 0);
                    if let Some(lock) = locks.get(&send_id).and_then(std::sync::Weak::upgrade) {
                        lock
                    } else {
                        let lock = std::sync::Arc::new(tokio::sync::Mutex::new(()));
                        locks.insert(send_id.clone(), std::sync::Arc::downgrade(&lock));
                        lock
                    }
                };
                let _send = send_lock.lock().await;
                let params: PromptParam = serde_json::from_value(params)?;
                let caller = parse_optional_session(params.caller_session_id.clone())?;
                if let Some(message) = self.service.contact_metadata(&send_id).await? {
                    anyhow::ensure!(
                        caller.as_ref() == Some(&message.sender)
                            && params
                                .session_id
                                .as_deref()
                                .is_none_or(|id| id == message.target.as_str())
                            && message.request_fingerprint.as_deref()
                                == Some(request_fingerprint.as_str()),
                        "A2A retry identity, target or content mismatch"
                    );
                    return Ok(json!({
                        "sessionId": message.target,
                        "messageId": message.receipt.message_id,
                        "turnId": message.receipt.turn_id,
                        "relation": session_prompt_relation(&params),
                        "parentSessionId": message.target_parent_session_id,
                    }));
                }
                let notice_caller = caller.clone();
                let relation = session_prompt_relation(&params);
                let (session_id, _) = self.resolve_prompt_session(&params, caller).await?;
                let _lifecycle = self.sessions.lifecycle.read().await;
                let endpoint = EndpointId::parse(params.endpoint_id).map_err(anyhow::Error::msg)?;
                let record = self.service.status(&session_id).await?.record.info;
                let cwd = record.cwd;
                let parent_session_id = record.parent_session_id;
                let content = self
                    .resolve_staged_prompt_images(params.message.into_content())
                    .await?;
                let content = self.expand_prompt_directives(&cwd, content).await?;
                let accepted = if let Some(caller) = notice_caller
                    .as_ref()
                    .filter(|caller| *caller != &session_id)
                {
                    self.service
                        .contact_request(
                            &session_id,
                            caller.clone(),
                            endpoint,
                            content,
                            send_id,
                            Some(request_fingerprint),
                        )
                        .await?
                } else {
                    self.service.prompt(&session_id, endpoint, content).await?
                };
                Ok(json!({
                    "sessionId": session_id,
                    "messageId": accepted.message_id,
                    "turnId": accepted.turn_id,
                    "relation": relation,
                    "parentSessionId": parent_session_id,
                }))
            }
            "session.respond" => {
                let params: SessionRespondParam = serde_json::from_value(params)?;
                match params {
                    SessionRespondParam::Permission {
                        session_id,
                        endpoint_id,
                        request_id,
                        allowed,
                        reason,
                    } => {
                        let id = SessionId::parse(session_id).map_err(anyhow::Error::msg)?;
                        let endpoint =
                            EndpointId::parse(endpoint_id).map_err(anyhow::Error::msg)?;
                        self.service
                            .respond_permission(
                                &id,
                                endpoint,
                                request_id,
                                ConfirmationDecision { allowed, reason },
                            )
                            .await?;
                        Ok(json!({"resolved": true}))
                    }
                    SessionRespondParam::Questionnaire {
                        session_id,
                        endpoint_id,
                        questionnaire_id,
                        answers,
                        skip,
                    } => {
                        let id = SessionId::parse(session_id).map_err(anyhow::Error::msg)?;
                        let endpoint =
                            EndpointId::parse(endpoint_id).map_err(anyhow::Error::msg)?;
                        let reply = match (answers, skip) {
                            (Some(answers), false) => {
                                dwo_agent_service::QuestionnaireReply::Answers { answers }
                            }
                            (None, true) => dwo_agent_service::QuestionnaireReply::Skip,
                            _ => anyhow::bail!("provide either answers or skip"),
                        };
                        let receipt = self
                            .service
                            .answer_questionnaire(&id, endpoint, questionnaire_id, reply)
                            .await?;
                        Ok(json!({
                            "sessionId": id,
                            "questionnaireId": receipt.questionnaire_id,
                            "turnId": receipt.turn_id,
                            "messageId": receipt.message_id,
                        }))
                    }
                }
            }
            "session.compact" => {
                let params: SessionCommandParam = serde_json::from_value(params)?;
                let id = SessionId::parse(params.session_id).map_err(anyhow::Error::msg)?;
                let endpoint = EndpointId::parse(params.endpoint_id).map_err(anyhow::Error::msg)?;
                let accepted = self.service.compact(&id, endpoint).await?;
                Ok(json!({
                    "sessionId": id,
                    "compactionId": accepted.compaction_id,
                }))
            }
            "session.resume" => {
                let params: SessionCommandParam = serde_json::from_value(params)?;
                let id = SessionId::parse(params.session_id).map_err(anyhow::Error::msg)?;
                EndpointId::parse(params.endpoint_id).map_err(anyhow::Error::msg)?;
                let caller = parse_optional_session(params.caller_session_id)?;
                self.ensure_control_caller(&id, caller.as_ref()).await?;
                let (status, turn_id) = self.service.resume_contact(&id, caller).await?;
                Ok(json!({
                    "accepted": status == "resumed",
                    "status": status,
                    "sessionId": id,
                    "turnId": turn_id,
                }))
            }
            "session.cancel" => {
                let params: CancelParam = serde_json::from_value(params)?;
                let id = SessionId::parse(params.session_id).map_err(anyhow::Error::msg)?;
                let caller = parse_optional_session(params.caller_session_id)?;
                self.ensure_control_caller(&id, caller.as_ref()).await?;
                let turn = params
                    .turn_id
                    .map(dwo_context::TurnId::parse)
                    .transpose()
                    .map_err(anyhow::Error::msg)?;
                self.service.cancel(&id, turn).await?;
                Ok(json!({"cancelled": true}))
            }
            "session.killTerminal" => {
                let params: KillTerminalParam = serde_json::from_value(params)?;
                let id = SessionId::parse(params.session_id).map_err(anyhow::Error::msg)?;
                let caller = parse_optional_session(params.caller_session_id)?;
                self.ensure_control_caller(&id, caller.as_ref()).await?;
                let snapshot = self.service.kill_terminal(&id, &params.terminal_id).await?;
                Ok(json!({
                    "killed": true,
                    "sessionId": id,
                    "terminalId": snapshot.terminal_id,
                    "status": snapshot.status,
                    "exitCode": snapshot.exit_code,
                }))
            }
            "session.set" => {
                let params: SessionSetParam = serde_json::from_value(params)?;
                let caller = parse_optional_session(params.caller_session_id)?;
                if let Some(ids) = params.ids {
                    anyhow::ensure!(
                        caller.is_none(),
                        "an agent session cannot batch-update sessions"
                    );
                    anyhow::ensure!(
                        params.archived == Some(true)
                            && params.title.is_none()
                            && params.policy_mode.is_none()
                            && params.model.is_none()
                            && params.reasoning.is_none()
                            && params.persistent.is_none()
                            && params.regenerate_title.is_none(),
                        "batch session.set currently supports archived: true"
                    );
                    let mut archived = Vec::new();
                    let mut skipped = Vec::new();
                    for raw in ids {
                        let id = match SessionId::parse(raw.clone()) {
                            Ok(id) => id,
                            Err(error) => {
                                skipped.push(json!({"sessionId": raw, "reason": error}));
                                continue;
                            }
                        };
                        match self.archive_session(&id).await {
                            Ok(()) => archived.push(id.to_string()),
                            Err(error) => {
                                skipped.push(json!({
                                    "sessionId": id.to_string(),
                                    "reason": error.to_string(),
                                }));
                            }
                        }
                    }
                    return Ok(json!({
                        "archivedCount": archived.len(),
                        "archivedIds": archived,
                        "skipped": skipped,
                    }));
                }
                anyhow::ensure!(
                    params.title.is_some()
                        || params.policy_mode.is_some()
                        || params.model.is_some()
                        || params.reasoning.is_some()
                        || params.persistent.is_some()
                        || params.regenerate_title == Some(true)
                        || params.archived.is_some(),
                    "session.set requires at least one field"
                );
                let session_id = params
                    .session_id
                    .context("session.set requires sessionId or ids")?;
                let id = SessionId::parse(session_id).map_err(anyhow::Error::msg)?;
                if let Some(caller) = &caller {
                    // Agents may retitle or retune themselves, never anyone else
                    // and never their own permission ceiling or archive state.
                    anyhow::ensure!(
                        caller == &id,
                        "a session can only modify its own configuration"
                    );
                    anyhow::ensure!(
                        params.policy_mode.is_none(),
                        "a session cannot change its own policy"
                    );
                    anyhow::ensure!(
                        params.archived.is_none(),
                        "a session cannot change its own archive state"
                    );
                }
                if params.archived == Some(false) {
                    self.unarchive_session(&id).await?;
                }
                if params.title.is_some()
                    || params.policy_mode.is_some()
                    || params.model.is_some()
                    || params.reasoning.is_some()
                    || params.persistent.is_some()
                    || params.regenerate_title == Some(true)
                {
                    self.service
                        .set(
                            &id,
                            SessionUpdate {
                                title: params.title,
                                mode: params.policy_mode,
                                model: params.model,
                                reasoning: params.reasoning.map(Some),
                                persistent: params.persistent,
                                regenerate_title: params.regenerate_title,
                            },
                        )
                        .await?;
                }
                if params.archived == Some(true) {
                    self.archive_session(&id).await?;
                    return Ok(json!({"updated": true, "archived": true}));
                }
                let status = self.service.status(&id).await?;
                Ok(json!({
                    "updated": true,
                    "session": status.record,
                    "usage": status.usage,
                }))
            }
            other => anyhow::bail!("unknown session method: {other}"),
        }
    }

    pub(super) async fn resolve_prompt_session(
        &self,
        params: &PromptParam,
        caller: Option<SessionId>,
    ) -> Result<(SessionId, Option<SessionId>)> {
        anyhow::ensure!(
            params.session_id.is_none() || params.from_session_id.is_none(),
            "--from cannot be used with --to"
        );
        anyhow::ensure!(
            params.project_id.is_none() || params.cwd.is_none(),
            "--project cannot be used with --cwd"
        );
        anyhow::ensure!(
            params.section_id.is_none() || params.project_id.is_some(),
            "--section requires --project"
        );
        if let Some(target) = &params.session_id {
            anyhow::ensure!(
                params.title.is_none()
                    && params.cwd.is_none()
                    && params.project_id.is_none()
                    && params.section_id.is_none(),
                "--title, --cwd, --project and --section can only be used when creating a session"
            );
            let id = SessionId::parse(target.clone()).map_err(anyhow::Error::msg)?;
            let target_record = self.service.status(&id).await?.record;
            if let Some(caller) = caller.as_ref() {
                let sender = self.service.status(caller).await?.record;
                if caller != &id {
                    anyhow::ensure!(
                        sender.info.parent_session_id.is_none(),
                        "A2A communication denied: only root sessions may use a2a"
                    );
                    anyhow::ensure!(
                        target_record.info.parent_session_id.is_none(),
                        "A2A communication denied: a2a targets must be root sessions; use manage_subagent for subagents"
                    );
                }
                anyhow::ensure!(params.policy_mode.is_none(), "agents cannot change policy");
                anyhow::ensure!(
                    caller == &id
                        || (params.model.is_none()
                            && params.reasoning.is_none()
                            && params.persistent.is_none()),
                    "communication does not authorize changing another session's configuration"
                );
            }
            if let (Some(parent_id), Some(mode)) =
                (&target_record.info.parent_session_id, params.policy_mode)
            {
                let parent_mode = self.service.status(parent_id).await?.record.info.mode;
                ensure_policy_ceiling(mode, parent_mode)?;
            }
            apply_prompt_config(&self.service, &id, params).await?;
            return Ok((id, caller));
        }

        anyhow::ensure!(
            caller.is_none(),
            "agent sessions must use the built-in run_subagent tool to create or fork subagents"
        );

        if let Some(source) = &params.from_session_id {
            anyhow::ensure!(
                params.cwd.is_none() && params.project_id.is_none() && params.section_id.is_none(),
                "--cwd, --project and --section cannot be used when forking a session"
            );
            let source_id = SessionId::parse(source.clone()).map_err(anyhow::Error::msg)?;
            let source_record = self.service.status(&source_id).await?.record;
            let parent_id = source_record.info.parent_session_id.clone();
            let id = self
                .create_session(HostSessionOptions {
                    from: Some(source_id),
                    title: params.title.clone(),
                    mode: params.policy_mode,
                    model: params.model.clone(),
                    reasoning: params.reasoning.clone(),
                    persistent: params.persistent,
                    ..HostSessionOptions::default()
                })
                .await?;
            return Ok((id, parent_id));
        }

        let id = self
            .create_session(HostSessionOptions {
                title: params.title.clone(),
                cwd: params.cwd.clone(),
                adopt_project: true,
                project_id: params.project_id.clone(),
                section_id: params.section_id.clone(),
                mode: params.policy_mode,
                model: params.model.clone(),
                reasoning: params.reasoning.clone(),
                persistent: params.persistent,
                ..HostSessionOptions::default()
            })
            .await?;
        Ok((id, None))
    }

    pub async fn watch_session(&self, id: &SessionId) -> Result<dwo_agent_service::SessionWatch> {
        Ok(self.service.watch(id).await?)
    }

    pub async fn watch_session_progress(
        &self,
        peer: Option<u32>,
        params: Value,
    ) -> Result<dwo_agent_service::SessionProgressWatch> {
        Self::authorize_subscription(peer, &params)?;
        let id = parse_session(params)?;
        anyhow::ensure!(id.as_str().len() <= 128, "invalid session id");
        Ok(self.service.watch_progress(&id).await?)
    }

    pub async fn watch_session_with_options(
        &self,
        id: &SessionId,
        options: SessionViewOptions,
    ) -> Result<dwo_agent_service::SessionWatch> {
        Ok(self.service.watch_with_options(id, options).await?)
    }

    async fn ensure_control_caller(
        &self,
        target: &SessionId,
        caller: Option<&SessionId>,
    ) -> Result<()> {
        if let Some(caller) = caller {
            let info = self.service.status(target).await?.record.info;
            anyhow::ensure!(
                caller == target || info.parent_session_id.as_ref() == Some(caller),
                "session control denied: only self or direct child may be controlled"
            );
        }
        Ok(())
    }

    pub async fn prompt_session(
        &self,
        id: &SessionId,
        endpoint: EndpointId,
        content: MessageContent,
    ) -> Result<PromptAccepted> {
        let _lifecycle = self.sessions.lifecycle.read().await;
        let status = self.service.status(id).await?;
        let content = self
            .expand_prompt_directives(&status.record.info.cwd, content)
            .await?;
        Ok(self.service.prompt(id, endpoint, content).await?)
    }

    pub(crate) async fn expand_prompt_directives(
        &self,
        cwd: &Path,
        content: MessageContent,
    ) -> Result<MessageContent> {
        let kinds: DirectiveKinds = directive_kinds(&content);
        if kinds.is_empty() {
            return Ok(content);
        }
        let skills = if kinds.skill {
            self.active_skill_snapshots(cwd)?
                .into_iter()
                .map(|skill| AvailableSkill {
                    name: skill.name,
                    path: skill.path,
                })
                .collect()
        } else {
            Vec::new()
        };
        let sessions = if kinds.session {
            let mut resolved = Vec::new();
            for raw_id in session_directive_ids(&content) {
                let Ok(id) = SessionId::parse(raw_id) else {
                    continue;
                };
                let Ok(status) = self.service.status(&id).await else {
                    continue;
                };
                resolved.push(AvailableSession {
                    id: id.as_str().to_string(),
                    title: status.record.info.title,
                });
            }
            resolved
        } else {
            Vec::new()
        };
        Ok(expand_prompt_directives(content, &skills, &sessions))
    }

    #[cfg(test)]
    pub(crate) async fn prompt_directive_options(&self, id: &SessionId) -> Result<Value> {
        let status = self.service.status(id).await?;
        let skills = self
            .active_skill_snapshots(&status.record.info.cwd)?
            .into_iter()
            .filter(|skill| !skill.name.chars().any(char::is_whitespace))
            .map(|skill| {
                json!({
                    "name": skill.name,
                    "description": skill.description,
                })
            })
            .collect::<Vec<_>>();
        Ok(json!({
            "skills": skills,
        }))
    }
}

pub(super) fn parse_session(params: Value) -> Result<SessionId> {
    let params: SessionIdParam = serde_json::from_value(params)?;
    SessionId::parse(params.session_id).map_err(anyhow::Error::msg)
}

pub(super) fn parse_optional_session(value: Option<String>) -> Result<Option<SessionId>> {
    value
        .map(SessionId::parse)
        .transpose()
        .map_err(anyhow::Error::msg)
}

async fn apply_prompt_config(
    service: &SessionService,
    id: &SessionId,
    params: &PromptParam,
) -> std::result::Result<(), dwo_agent_service::SessionServiceError> {
    if params.policy_mode.is_some()
        || params.model.is_some()
        || params.reasoning.is_some()
        || params.persistent.is_some()
    {
        // Publish one coherent selection before delivering a prompt or steer.
        service
            .set(
                id,
                SessionUpdate {
                    mode: params.policy_mode,
                    model: params.model.clone(),
                    reasoning: params.reasoning.clone().map(Some),
                    persistent: params.persistent,
                    ..Default::default()
                },
            )
            .await?;
    }
    Ok(())
}

async fn cleanup_deleted_session_resources(profile_root: &Path, id: &SessionId) -> Result<()> {
    for channel in ["weixin", "telegram", "feishu", "qq", "discord", "wecom"] {
        remove_session_attachment_dirs(
            &profile_root.join("runtime/attachments").join(channel),
            id.as_str(),
        )
        .await?;
    }
    let desktop = profile_root
        .join("runtime/attachments/desktop")
        .join(format!("session-{}", id.as_str()));
    if desktop.is_dir() {
        dwo_platform::file_guard::release_tree(&desktop);
        tokio::fs::remove_dir_all(&desktop).await?;
    }
    Ok(())
}

async fn remove_session_attachment_dirs(root: &Path, session_id: &str) -> Result<()> {
    if !root.is_dir() {
        return Ok(());
    }
    let mut directories = vec![root.to_path_buf()];
    while let Some(directory) = directories.pop() {
        let mut entries = tokio::fs::read_dir(&directory).await?;
        while let Some(entry) = entries.next_entry().await? {
            let file_type = entry.file_type().await?;
            if !file_type.is_dir() {
                continue;
            }
            if entry.file_name() == std::ffi::OsStr::new(session_id) {
                dwo_platform::file_guard::release_tree(&entry.path());
                tokio::fs::remove_dir_all(entry.path()).await?;
            } else {
                directories.push(entry.path());
            }
        }
    }
    Ok(())
}

fn session_prompt_relation(params: &PromptParam) -> &'static str {
    if params.session_id.is_some() {
        "messaged"
    } else if params.from_session_id.is_some() {
        "forked"
    } else {
        "created"
    }
}

#[cfg(test)]
mod tests {
    use dwo_agent_service::{SessionEventPayload, SessionRelayKind, UserMessageSource};

    #[test]
    fn cancel_parameters_are_closed_to_endpoint_id() {
        let params: super::CancelParam = serde_json::from_value(json!({
            "sessionId": "session-1",
            "turnId": "turn-1",
            "callerSessionId": "caller-1"
        }))
        .unwrap();
        assert_eq!(params.session_id, "session-1");
        assert_eq!(params.turn_id.as_deref(), Some("turn-1"));
        assert_eq!(params.caller_session_id.as_deref(), Some("caller-1"));

        let error = match serde_json::from_value::<super::CancelParam>(json!({
            "sessionId": "session-1",
            "endpointId": "desktop-test"
        })) {
            Ok(_) => panic!("endpointId must be rejected"),
            Err(error) => error,
        };
        assert!(error.to_string().contains("unknown field `endpointId`"));
    }

    #[test]
    fn kill_terminal_parameters_only_accept_session_and_terminal_ids() {
        let params: super::KillTerminalParam = serde_json::from_value(json!({
            "sessionId": "session-1",
            "terminalId": "task-1",
            "callerSessionId": "caller-1"
        }))
        .unwrap();
        assert_eq!(params.session_id, "session-1");
        assert_eq!(params.terminal_id, "task-1");
        assert_eq!(params.caller_session_id.as_deref(), Some("caller-1"));

        let error = match serde_json::from_value::<super::KillTerminalParam>(json!({
            "sessionId": "session-1",
            "terminalId": "task-1",
            "endpointId": "desktop-test"
        })) {
            Ok(_) => panic!("endpointId must be rejected"),
            Err(error) => error,
        };
        assert!(error.to_string().contains("unknown field `endpointId`"));
    }

    #[tokio::test]
    async fn kill_terminal_requires_a_control_caller_and_an_owned_terminal() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        let parent = host.create_session(Default::default()).await.unwrap();
        let child = host
            .create_session(HostSessionOptions {
                parent_session_id: Some(parent.clone()),
                ..Default::default()
            })
            .await
            .unwrap();

        // A child may not control its parent's terminals.
        let denied = host
            .handle_method(
                "session.killTerminal",
                json!({
                    "sessionId": parent,
                    "terminalId": "task-missing",
                    "callerSessionId": child,
                }),
            )
            .await
            .unwrap_err();
        assert!(
            denied.to_string().contains("session control denied"),
            "{denied}"
        );

        // The owning session still rejects ids it never created instead of
        // looking them up globally.
        let missing = host
            .handle_method(
                "session.killTerminal",
                json!({"sessionId": parent, "terminalId": "task-missing"}),
            )
            .await
            .unwrap_err();
        assert!(
            missing
                .to_string()
                .contains("terminal not found in session"),
            "{missing}"
        );

        host.shutdown().await;
    }

    #[test]
    fn dart_session_requests_match_the_real_parameter_types() {
        let contracts: Value = serde_json::from_str(include_str!(
            "../../../../../desktop/packages/dwo_rpc/test/session_request_contract.json"
        ))
        .unwrap();
        let contracts = contracts.as_array().unwrap();
        assert_eq!(contracts.len(), 5);
        for contract in contracts {
            let method = contract["method"].as_str().unwrap();
            let params = contract["params"].clone();
            match method {
                "session.cancel" => {
                    serde_json::from_value::<super::CancelParam>(params).unwrap();
                }
                "session.respond" => {
                    serde_json::from_value::<super::SessionRespondParam>(params).unwrap();
                }
                _ => panic!("unexpected request contract method: {method}"),
            }
        }
    }

    #[tokio::test]
    async fn a2a_transport_claims_control_and_durable_retry() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        let a = host.create_session(Default::default()).await.unwrap();
        let other = host.create_session(Default::default()).await.unwrap();
        let b = host
            .create_session(HostSessionOptions {
                parent_session_id: Some(a.clone()),
                ..Default::default()
            })
            .await
            .unwrap();
        for method in ["session.prompt", "session.cancel", "session.resume"] {
            assert!(
                host.handle_request_from(
                    None,
                    "untrusted",
                    method,
                    method,
                    json!({"callerSessionId": b, "sessionId": other})
                )
                .await
                .is_err()
            );
            assert!(
                host.handle_request_from(
                    None,
                    "untrusted",
                    method,
                    method,
                    json!({"agentOriginClaim": b, "sessionId": other})
                )
                .await
                .is_err()
            );
        }
        assert!(host.ensure_control_caller(&other, Some(&a)).await.is_err());
        assert!(host.ensure_control_caller(&a, Some(&b)).await.is_err());
        assert!(host.ensure_control_caller(&b, Some(&a)).await.is_ok());
        assert!(host.ensure_control_caller(&b, Some(&b)).await.is_ok());
        // Subagents cannot initiate A2A or be targeted by A2A via session.prompt.
        for (sender, target) in [(&b, &other), (&b, &a), (&a, &b), (&other, &b)] {
            let denied = json!({"sessionId": target, "callerSessionId": sender,
                "endpointId":"test", "message":"not allowed", "model":"changed"});
            let before = host.service.status(target).await.unwrap().record.llm.model;
            assert!(
                host.handle_method("session.prompt", denied).await.is_err(),
                "expected subagent session.prompt {sender} -> {target} to be denied"
            );
            assert_eq!(
                host.service.status(target).await.unwrap().record.llm.model,
                before
            );
        }
        assert!(host.service.contact_state().await.unwrap().inbox.is_empty());
        let request = json!({"sessionId": other, "callerSessionId": a,
            "endpointId":"test", "message":"hello", "_a2a_send_id":"stable-send"});
        let first = host
            .handle_method("session.prompt", request.clone())
            .await
            .unwrap();
        host.service.delete(&other).await.unwrap();
        let retry = host
            .handle_method("session.prompt", request.clone())
            .await
            .unwrap();
        assert_eq!(
            retry, first,
            "the complete receipt survives target deletion"
        );
        let mut changed = request;
        changed["message"] = json!("different request");
        assert!(host.handle_method("session.prompt", changed).await.is_err());
        let create = json!({"callerSessionId": a, "endpointId":"test",
            "message":"must use run_subagent", "_a2a_send_id":"create-denied"});
        assert!(host.handle_method("session.prompt", create).await.is_err());
        host.shutdown().await;
    }

    #[test]
    fn prediction_parameters_accept_explicit_model_and_reasoning() {
        let params: super::SessionSuggestionParam = serde_json::from_value(serde_json::json!({
            "sessionId": "session-1",
            "expectedTurnId": "turn-1",
            "model": "deepseek/deepseek-flash",
            "reasoning": "max"
        }))
        .unwrap();
        assert_eq!(params.model.as_deref(), Some("deepseek/deepseek-flash"));
        assert_eq!(params.reasoning.as_deref(), Some("max"));
    }
    use super::*;
    use crate::host::tests::write_test_profile;
    use dwo_agent_service::SessionWorkspace;

    #[tokio::test]
    async fn skipped_onboarding_and_new_session_use_the_same_model_unless_overridden() {
        let root = tempfile::tempdir().unwrap();
        let path = write_test_profile(root.path());
        // Environment discovery can populate provider-extra.yaml alone.
        std::fs::write(&path, "policyMode: confirm\n").unwrap();
        let host = Host::build(&path, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let result = host
            .handle_method("onboarding.set", json!({"done":true,"skipped":true}))
            .await
            .unwrap();
        assert_eq!(result["required"], false);
        let default = "deepseek/deepseek-v4-pro";
        assert_eq!(host.config_get()["models"]["default"]["model"], default);
        assert_eq!(
            host.model_list_available().unwrap()["default"]["model"],
            default
        );
        assert_eq!(host.sessions.defaults().0.model, default);

        let selected = host.handle_method("session.add", json!({
            "model": "deepseek/deepseek-flash", "reasoning": "high", "policyMode": "full_access"
        })).await.unwrap();
        assert_eq!(
            selected["session"]["llm"]["model"],
            "deepseek/deepseek-flash"
        );
        assert_eq!(selected["session"]["llm"]["reasoning"], "high");
        assert_eq!(selected["session"]["info"]["mode"], "full_access");
        let next = host.handle_method("session.add", json!({})).await.unwrap();
        assert_eq!(next["session"]["llm"]["model"], default);
        assert_eq!(next["session"]["info"]["mode"], "confirm");
        assert!(
            host.handle_method("session.add", json!({"model":"missing/unknown"}))
                .await
                .is_err()
        );
        assert_eq!(host.session_count().await.unwrap(), 2);

        std::fs::write(
            &path,
            "policyMode: confirm\nmodel:\n  default:\n    model: deepseek/deepseek-flash\n    reasoning: low\n",
        )
        .unwrap();
        host.reload_profile_if_changed().await.unwrap();
        assert_eq!(host.sessions.defaults().0.model, "deepseek/deepseek-flash");
        assert_eq!(host.sessions.defaults().0.reasoning.as_deref(), Some("low"));
        std::fs::write(
            &path,
            "policyMode: confirm\nmodel:\n  default:\n    model: ''\n    reasoning: low\n",
        )
        .unwrap();
        host.reload_profile_if_changed().await.unwrap();
        assert_eq!(host.sessions.defaults().0.model, default);
        assert_eq!(host.sessions.defaults().0.reasoning, None);
        host.shutdown().await;
    }

    #[test]
    fn prompt_message_accepts_text_and_structured_content() {
        let text: PromptMessage = serde_json::from_value(json!("hello")).unwrap();
        assert_eq!(text.into_content(), MessageContent::text("hello"));

        let content: PromptMessage = serde_json::from_value(json!([
            {"type": "text", "text": "inspect"},
            {"type": "image", "mimeType": "image/png", "data": "aGVsbG8="}
        ]))
        .unwrap();
        let content = content.into_content();
        assert_eq!(content.as_blocks().len(), 2);
        assert!(content.contains_images());
    }

    #[test]
    fn session_prompt_relation_tracks_target_kind() {
        let params = |session_id: Option<&str>, from: Option<&str>| PromptParam {
            session_id: session_id.map(str::to_string),
            from_session_id: from.map(str::to_string),
            caller_session_id: None,
            endpoint_id: "test".to_string(),
            message: PromptMessage::Text("unused".to_string()),
            title: None,
            cwd: None,
            project_id: None,
            section_id: None,
            policy_mode: None,
            model: None,
            reasoning: None,
            persistent: None,
        };
        assert_eq!(session_prompt_relation(&params(None, None)), "created");
        assert_eq!(
            session_prompt_relation(&params(Some("session-a"), None)),
            "messaged"
        );
        assert_eq!(
            session_prompt_relation(&params(None, Some("session-a"))),
            "forked"
        );
    }

    #[test]
    fn subsession_policy_cannot_exceed_parent() {
        assert!(ensure_policy_ceiling(SessionMode::Confirm, SessionMode::Confirm).is_ok());
        assert!(ensure_policy_ceiling(SessionMode::Confirm, SessionMode::FullAccess).is_ok());
        assert!(ensure_policy_ceiling(SessionMode::FullAccess, SessionMode::FullAccess).is_ok());
        assert!(ensure_policy_ceiling(SessionMode::FullAccess, SessionMode::Confirm).is_err());
    }

    #[tokio::test]
    async fn prompts_from_another_session_carry_the_sender_id() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        let sender_id = host
            .create_session(HostSessionOptions::default())
            .await
            .unwrap();
        let target_id = host
            .create_session(HostSessionOptions::default())
            .await
            .unwrap();

        host.handle_method(
            "session.prompt",
            json!({
                "sessionId": target_id,
                "callerSessionId": sender_id,
                "endpointId": "test-endpoint",
                "message": "do the work",
            }),
        )
        .await
        .unwrap();

        let snapshot = host.service.snapshot(&target_id).await.unwrap();
        let (content, source, relay) = snapshot
            .transcript
            .iter()
            .find_map(|event| match &event.payload {
                SessionEventPayload::UserPromptSubmitted {
                    content,
                    source,
                    relay,
                    ..
                } => Some((content, source, relay)),
                _ => None,
            })
            .expect("target transcript has a user prompt");
        assert_eq!(content.as_text(), Some("do the work"));
        assert_eq!(source, &Some(UserMessageSource::Session));
        let relay = relay.as_ref().expect("relay source");
        assert_eq!(relay.session_id, sender_id);
        assert_eq!(relay.kind, SessionRelayKind::Prompt);
        assert!(
            relay
                .title
                .as_deref()
                .is_some_and(|title| !title.trim().is_empty())
        );
        let expected = format!("{sender_id}：\ndo the work");
        let messages = snapshot
            .record
            .context
            .messages
            .materialize()
            .expect("target context reads");
        assert!(
            messages
                .iter()
                .any(|message| message.content.as_text() == Some(expected.as_str()))
        );
        host.shutdown().await;
    }

    #[tokio::test]
    async fn prompt_directives_use_the_effective_session_skill_catalog() {
        let root = tempfile::tempdir().unwrap();
        let config = write_test_profile(root.path());
        let profile_skill = root.path().join(".agents/skills/shared");
        std::fs::create_dir_all(&profile_skill).unwrap();
        std::fs::write(
            profile_skill.join("SKILL.md"),
            "---\nname: shared\ndescription: profile version\n---\nProfile instructions",
        )
        .unwrap();
        let project = root.path().join("project");
        let project_skill = project.join(".agents/skills/shared");
        std::fs::create_dir_all(&project_skill).unwrap();
        std::fs::write(
            project_skill.join("SKILL.md"),
            "---\nname: shared\ndescription: project version\n---\nProject instructions",
        )
        .unwrap();

        let host = Host::build(&config, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let expanded = host
            .expand_prompt_directives(
                &project,
                MessageContent::text(
                    "use /skill shared now; keep /skill missing and bare /skill unchanged",
                ),
            )
            .await
            .unwrap();
        let text = expanded.as_text().unwrap();
        let expected_path = std::fs::canonicalize(project_skill.join("SKILL.md")).unwrap();
        assert!(text.contains(&expected_path.display().to_string()));
        assert!(!text.contains(&profile_skill.display().to_string()));
        assert!(text.contains("/skill missing"));
        assert!(text.contains("bare /skill unchanged"));

        let session_id = host
            .create_session(HostSessionOptions {
                title: Some("Refactor API".to_string()),
                cwd: Some(project.clone()),
                ..HostSessionOptions::default()
            })
            .await
            .unwrap();
        let options = host.prompt_directive_options(&session_id).await.unwrap();
        assert_eq!(options["skills"][0]["name"], "shared");
        assert_eq!(options["skills"][0]["description"], "project version");

        let with_session = host
            .expand_prompt_directives(
                &project,
                MessageContent::text(format!(
                    "ask /session {} and keep /session session-missing",
                    session_id.as_str()
                )),
            )
            .await
            .unwrap();
        let session_text = with_session.as_text().unwrap();
        assert!(session_text.contains(&format!(
            "<session_reference id=\"{}\" title=\"Refactor API\" />",
            session_id.as_str()
        )));
        assert!(session_text.contains("/session session-missing"));
        host.shutdown().await;
    }

    #[tokio::test]
    async fn session_fork_and_prompt_to_enforce_target_rules() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        let parent_id = host
            .create_session(HostSessionOptions {
                title: Some("parent".to_string()),
                ..HostSessionOptions::default()
            })
            .await
            .unwrap();
        let base = PromptParam {
            session_id: None,
            from_session_id: None,
            caller_session_id: None,
            endpoint_id: "test".to_string(),
            message: PromptMessage::Text("unused".to_string()),
            title: Some("root".to_string()),
            cwd: None,
            project_id: None,
            section_id: None,
            policy_mode: None,
            model: None,
            reasoning: None,
            persistent: None,
        };
        let (source_id, _) = host.resolve_prompt_session(&base, None).await.unwrap();
        let source_snapshot = host.service.snapshot(&source_id).await.unwrap();
        let fork = PromptParam {
            from_session_id: Some(source_id.to_string()),
            title: Some("forked".to_string()),
            ..base.clone()
        };
        let (forked_id, _) = host.resolve_prompt_session(&fork, None).await.unwrap();
        let forked_snapshot = host.service.snapshot(&forked_id).await.unwrap();
        assert_ne!(forked_id, source_id);
        assert_eq!(forked_snapshot.record.info.title, "forked");
        assert_eq!(
            forked_snapshot.record.context,
            source_snapshot.record.context
        );

        // Agent callers cannot create or fork sessions via RPC (`session.add` or `session.prompt`).
        assert!(
            host.resolve_prompt_session(&base, Some(parent_id.clone()))
                .await
                .is_err()
        );
        assert!(
            host.resolve_prompt_session(&fork, Some(parent_id.clone()))
                .await
                .is_err()
        );
        assert!(!dwo_protocol::is_agent_allowed("session.add"));

        // Agent callers CAN send `--to` messages to permitted targets, without changing policy.
        let existing_root = host
            .create_session(HostSessionOptions {
                title: Some("existing root".to_string()),
                ..HostSessionOptions::default()
            })
            .await
            .unwrap();
        let target = PromptParam {
            session_id: Some(existing_root.to_string()),
            title: None,
            policy_mode: Some(SessionMode::FullAccess),
            ..base.clone()
        };
        assert!(
            host.resolve_prompt_session(&target, Some(parent_id.clone()))
                .await
                .is_err()
        );
        let permitted = PromptParam {
            policy_mode: None,
            ..target
        };
        let (target_id, reply_to) = host
            .resolve_prompt_session(&permitted, Some(parent_id.clone()))
            .await
            .unwrap();
        assert_eq!(target_id, existing_root);
        assert_eq!(reply_to, Some(parent_id.clone()));

        let existing_child = host
            .create_session(HostSessionOptions {
                parent_session_id: Some(parent_id.clone()),
                ..HostSessionOptions::default()
            })
            .await
            .unwrap();
        let overprivileged_target = PromptParam {
            session_id: Some(existing_child.to_string()),
            title: None,
            policy_mode: Some(SessionMode::FullAccess),
            ..base
        };
        let error = host
            .resolve_prompt_session(&overprivileged_target, None)
            .await
            .unwrap_err();
        assert!(error.to_string().contains("exceeds parent policy"));

        let slash_fork = host
            .handle_method(
                "session.add",
                json!({"fromSessionId": source_id.to_string()}),
            )
            .await
            .unwrap();
        assert!(slash_fork.get("accepted").is_none());
        assert_ne!(slash_fork["sessionId"], source_id.as_str());
        let invalid_fork = host
            .handle_method(
                "session.add",
                json!({
                    "fromSessionId": source_id.to_string(),
                    "turn": 1,
                    "turnId": "turn-1",
                }),
            )
            .await
            .unwrap_err();
        assert!(
            invalid_fork
                .to_string()
                .contains("accepts only one of turn, turnId, or messageId")
        );

        let invalid = PromptParam {
            session_id: Some(source_id.to_string()),
            from_session_id: Some(source_id.to_string()),
            ..fork
        };
        let error = host
            .resolve_prompt_session(&invalid, None)
            .await
            .unwrap_err();
        assert_eq!(error.to_string(), "--from cannot be used with --to");
        host.shutdown().await;
    }

    #[tokio::test]
    async fn prompt_can_create_a_session_directly_in_a_project_section() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        let project = host
            .handle_method("project.add", json!({"name": "Target", "pwd": root.path()}))
            .await
            .unwrap();
        let project_id = project["id"].as_str().unwrap().to_string();
        let section_id = project["defaultSectionId"].as_str().unwrap().to_string();
        let params = PromptParam {
            session_id: None,
            from_session_id: None,
            caller_session_id: None,
            endpoint_id: "test".to_string(),
            message: PromptMessage::Text("unused".to_string()),
            title: Some("target child".to_string()),
            cwd: None,
            project_id: Some(project_id.clone()),
            section_id: Some(section_id.clone()),
            policy_mode: None,
            model: None,
            reasoning: None,
            persistent: None,
        };

        let (session_id, _) = host.resolve_prompt_session(&params, None).await.unwrap();
        let (assigned_project, assignment) =
            host.projects.locate_session(session_id.as_str()).unwrap();
        assert_eq!(assigned_project.id, project_id);
        assert_eq!(assignment.section_id, section_id);
        assert_eq!(
            host.service
                .snapshot(&session_id)
                .await
                .unwrap()
                .record
                .info
                .workspace,
            SessionWorkspace::External {
                pwd: std::fs::canonicalize(root.path()).unwrap()
            }
        );
        host.shutdown().await;
    }

    #[tokio::test]
    async fn persistent_rpc_round_trips_without_changing_model_or_policy() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        let created = host
            .handle_method("session.add", json!({"persistent":true}))
            .await
            .unwrap();
        let id = SessionId::parse(created["sessionId"].as_str().unwrap().to_owned()).unwrap();
        assert_eq!(created["session"]["info"]["persistent"], true);
        let before = host.session_options(&id).await.unwrap().config;
        assert!(before.persistent);
        for method in ["session.list", "session.list.compact"] {
            let list = host.handle_method(method, json!({})).await.unwrap();
            assert_eq!(list["sessions"][0]["persistent"], true);
        }
        let result = host
            .handle_method("session.set", json!({"sessionId":id, "persistent":false}))
            .await
            .unwrap();
        assert_eq!(result["session"]["info"]["persistent"], false);
        let after = host.session_options(&id).await.unwrap().config;
        assert!(!after.persistent);
        assert_eq!(before.mode, after.mode);
        assert_eq!(before.model, after.model);
        assert_eq!(before.reasoning, after.reasoning);
        let other = host.handle_method("session.add", json!({})).await.unwrap();
        assert_eq!(other["session"]["info"]["persistent"], false);
        let target = PromptParam {
            session_id: Some(other["sessionId"].as_str().unwrap().to_owned()),
            persistent: Some(true),
            ..serde_json::from_value(json!({"endpointId":"client", "message":"test"})).unwrap()
        };
        assert!(
            host.resolve_prompt_session(&target, Some(id.clone()))
                .await
                .is_err()
        );
        let (other_id, _) = host.resolve_prompt_session(&target, None).await.unwrap();
        assert!(
            host.session_options(&other_id)
                .await
                .unwrap()
                .config
                .persistent
        );
        assert!(!host.session_options(&id).await.unwrap().config.persistent);
        host.shutdown().await;
    }

    #[tokio::test]
    async fn set_regenerate_title_without_messages_reports_a_clear_error() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();
        let id = host
            .create_session(HostSessionOptions::default())
            .await
            .unwrap();
        let error = host
            .handle_method(
                "session.set",
                json!({"sessionId": id.to_string(), "regenerateTitle": true}),
            )
            .await
            .unwrap_err();
        assert!(
            error.to_string().contains("no user message"),
            "unexpected error: {error}"
        );
        host.shutdown().await;
    }

    #[tokio::test]
    async fn unassigned_sessions_have_independent_workspaces_and_cleanup_owned_resources() {
        let profile = tempfile::tempdir().unwrap();
        let config = write_test_profile(profile.path());
        let host = Host::build(&config, dwo_channel_api::noop_factory())
            .await
            .unwrap();

        let generated_id = host
            .create_session(HostSessionOptions::default())
            .await
            .unwrap();
        let generated_snapshot = host.service.snapshot(&generated_id).await.unwrap();
        let generated_cwd = generated_snapshot.record.info.cwd.clone();
        let second_generated_id = host
            .create_session(HostSessionOptions::default())
            .await
            .unwrap();
        let second_generated_cwd = host
            .service
            .snapshot(&second_generated_id)
            .await
            .unwrap()
            .record
            .info
            .cwd;
        assert!(
            host.projects
                .locate_session(generated_id.as_str())
                .is_none()
        );
        assert!(host.projects.list().is_empty());
        assert_ne!(generated_cwd, second_generated_cwd);
        assert_eq!(
            generated_snapshot.record.info.workspace,
            SessionWorkspace::Managed
        );
        assert!(generated_cwd.is_dir());

        let explicit = profile.path().join("projects/demo");
        std::fs::create_dir_all(&explicit).unwrap();
        let custom_id = host
            .create_session(HostSessionOptions {
                cwd: Some(PathBuf::from("projects/demo")),
                ..HostSessionOptions::default()
            })
            .await
            .unwrap();
        let second_custom_id = host
            .create_session(HostSessionOptions {
                title: Some("second".to_string()),
                cwd: Some(PathBuf::from("projects/demo")),
                ..HostSessionOptions::default()
            })
            .await
            .unwrap();
        assert!(host.projects.locate_session(custom_id.as_str()).is_none());
        assert!(
            host.projects
                .locate_session(second_custom_id.as_str())
                .is_none()
        );
        assert!(host.projects.list().is_empty());

        for date in ["2026/07/15", "2026/07/16"] {
            let attachment = profile
                .path()
                .join("runtime/attachments/weixin")
                .join(date)
                .join(generated_id.as_str())
                .join("image.jpg");
            std::fs::create_dir_all(attachment.parent().unwrap()).unwrap();
            std::fs::write(attachment, b"image").unwrap();
        }

        for id in [
            &generated_id,
            &custom_id,
            &second_custom_id,
            &second_generated_id,
        ] {
            host.handle_method("session.set", json!({"sessionId": id, "archived": true}))
                .await
                .unwrap();
        }
        host.delete_session(&generated_id).await.unwrap();
        assert!(
            !generated_cwd.exists(),
            "Session owns its managed workspace"
        );
        assert!(second_generated_cwd.exists());
        assert!(
            host.projects
                .locate_session(generated_id.as_str())
                .is_none()
        );
        assert!(
            !profile
                .path()
                .join("runtime/attachments/weixin/2026/07/15")
                .join(generated_id.as_str())
                .exists()
        );
        host.delete_session(&custom_id).await.unwrap();
        host.delete_session(&second_custom_id).await.unwrap();
        host.delete_session(&second_generated_id).await.unwrap();
        assert!(explicit.is_dir(), "an explicit cwd must never be deleted");

        host.shutdown().await;
    }

    #[tokio::test]
    async fn reload_resolves_session_cwd_from_its_workspace_binding() {
        let profile = tempfile::tempdir().unwrap();
        let config = write_test_profile(profile.path());
        let project_pwd = profile.path().join("shared-project");
        std::fs::create_dir_all(&project_pwd).unwrap();
        let host = Host::build(&config, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let project = host
            .handle_method("project.add", json!({"name": "Shared", "pwd": project_pwd}))
            .await
            .unwrap();
        let session_id = host
            .create_session(HostSessionOptions {
                project_id: Some(project["id"].as_str().unwrap().to_string()),
                ..HostSessionOptions::default()
            })
            .await
            .unwrap();
        host.shutdown().await;
        drop(host);

        assert!(profile.path().join("database/dwo.sqlite3").is_file());

        let reloaded = Host::build(&config, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let snapshot = reloaded.service.snapshot(&session_id).await.unwrap();
        assert_eq!(
            snapshot.record.info.cwd,
            std::fs::canonicalize(project_pwd).unwrap()
        );
        reloaded.shutdown().await;
    }

    #[tokio::test]
    async fn archive_survives_reload_and_blocks_service_mutations() {
        let root = tempfile::tempdir().unwrap();
        let config = write_test_profile(root.path());
        let host = Host::build(&config, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        let id = host.create_session(Default::default()).await.unwrap();
        let cwd = host.service.snapshot(&id).await.unwrap().record.info.cwd;
        assert!(host.delete_session(&id).await.is_err());
        host.archive_session(&id).await.unwrap();
        assert!(
            host.service
                .list(SessionListQuery::default())
                .await
                .unwrap()
                .sessions
                .is_empty()
        );
        let query = SessionListQuery {
            archived: true,
            ..Default::default()
        };
        assert_eq!(
            host.service
                .list(query.clone())
                .await
                .unwrap()
                .sessions
                .len(),
            1
        );
        assert!(
            host.service
                .prompt(&id, EndpointId::new(), MessageContent::text("no"))
                .await
                .is_err()
        );
        assert!(
            host.service
                .prompt_internal(&id, MessageContent::text("no"))
                .await
                .is_err()
        );
        assert!(host.service.compact(&id, EndpointId::new()).await.is_err());
        assert!(
            host.service
                .set_config(
                    &id,
                    dwo_agent_service::SessionConfigUpdate::Mode(SessionMode::Confirm)
                )
                .await
                .is_err()
        );
        assert!(root.path().join("database/dwo.sqlite3").is_file());
        host.shutdown().await;
        drop(host);
        let host = Host::build(&config, dwo_channel_api::noop_factory())
            .await
            .unwrap();
        assert!(host.service.is_archived(&id).await.unwrap());
        assert_eq!(host.service.list(query).await.unwrap().sessions.len(), 1);
        host.delete_session(&id).await.unwrap();
        let repeated = host
            .handle_method("session.del", json!({"sessionId": id}))
            .await
            .unwrap();
        assert_eq!(
            repeated,
            json!({"deleted": true}),
            "a retry after a lost response must succeed"
        );
        assert!(!cwd.exists());
        assert!(host.service.snapshot(&id).await.is_err());
        assert!(root.path().join("database/dwo.sqlite3").is_file());
        host.shutdown().await;
    }
    #[tokio::test]
    async fn prompt_creation_resolves_defaults_and_explicit_overrides() {
        let root = tempfile::tempdir().unwrap();
        let host = Host::build(
            &write_test_profile(root.path()),
            dwo_channel_api::noop_factory(),
        )
        .await
        .unwrap();

        let cases = [
            (
                json!({}),
                "deepseek/deepseek-v4-pro",
                None,
                SessionMode::Confirm,
            ),
            (
                json!({"cwd": root.path()}),
                "deepseek/deepseek-v4-pro",
                None,
                SessionMode::Confirm,
            ),
            (
                json!({"model": "deepseek/deepseek-v4-pro", "reasoning": "low", "policyMode": "full_access"}),
                "deepseek/deepseek-v4-pro",
                Some("low"),
                SessionMode::FullAccess,
            ),
        ];
        for (extra, model, reasoning, mode) in cases {
            let mut input = json!({"endpointId": "test", "message": "unused"});
            input
                .as_object_mut()
                .unwrap()
                .extend(extra.as_object().unwrap().clone());
            let params = serde_json::from_value(input).unwrap();
            let (id, _) = host.resolve_prompt_session(&params, None).await.unwrap();
            let record = host.service.snapshot(&id).await.unwrap().record;
            assert_eq!(record.llm.model, model);
            assert_eq!(record.llm.reasoning.as_deref(), reasoning);
            assert_eq!(record.info.mode, mode);
        }
        host.shutdown().await;
    }
}
