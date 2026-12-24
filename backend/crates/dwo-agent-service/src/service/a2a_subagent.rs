use std::collections::HashMap;

use dwo_context::MessageContent;
use dwo_model_client::{ModelClient, ModelSelection};

use crate::error::SessionServiceError;
use crate::events::{ClientTranscriptEvent, RuntimePhase, SessionEventPayload};
use crate::session::{EndpointId, PromptAccepted};
use crate::session_record::{SessionId, SessionInfo, SessionLlmSettings, title_from_user_content};
use crate::{MessageId, TurnId};

use super::SessionService;
use super::fork_edit::{NewSession, normalize_prompt_images};

impl SessionService {
    pub async fn contact(
        &self,
        id: &SessionId,
        sender: SessionId,
        origin: EndpointId,
        content: MessageContent,
        send_id: String,
    ) -> Result<PromptAccepted, SessionServiceError> {
        self.contact_request(id, sender, origin, content, send_id, None)
            .await
    }

    pub async fn contact_request(
        &self,
        id: &SessionId,
        sender: SessionId,
        origin: EndpointId,
        content: MessageContent,
        send_id: String,
        request_fingerprint: Option<String>,
    ) -> Result<PromptAccepted, SessionServiceError> {
        let send = crate::a2a::ContactSend {
            explicit_resume: false,
            send_id,
            request_fingerprint,
            sender,
            target: id.clone(),
            origin,
            content: normalize_prompt_images(content).await,
            turn_id: crate::TurnId::new(),
            cancelling: false,
        };
        // A retry must succeed even after the target is archived/deleted or reply rights consumed.
        if let Some(receipt) = self.repository.contact_receipt(&send).await? {
            return Ok(receipt);
        }
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        self.ensure_active(id).await?;
        self.load(id).await?.contact(send).await
    }

    pub async fn contact_state(&self) -> Result<crate::a2a::ContactState, SessionServiceError> {
        Ok(self.repository.contact_state().await?)
    }

    pub async fn session_contacts(
        &self,
        id: &SessionId,
    ) -> Result<crate::a2a::ContactState, SessionServiceError> {
        Ok(self.repository.session_contacts(id).await?)
    }

    pub(crate) async fn round_contacts(
        &self,
        ids: &[String],
        include_reply: bool,
    ) -> Result<crate::a2a::ContactState, SessionServiceError> {
        Ok(self.repository.round_contacts(ids, include_reply).await?)
    }

    pub async fn contact_metadata(
        &self,
        send_id: &str,
    ) -> Result<Option<crate::a2a::ContactReceipt>, SessionServiceError> {
        Ok(self.repository.contact_metadata(send_id).await?)
    }

    pub(crate) async fn is_stopped(&self, id: &SessionId) -> Result<bool, SessionServiceError> {
        Ok(self.repository.is_stopped(id).await?)
    }

    /// Run once for recovery, then sleep until a committed change or the next deadline.
    pub async fn run_contact_pump(&self) {
        use std::time::Duration;
        loop {
            let pass = async {
                self.pump_contacts().await?;
                Ok::<_, SessionServiceError>(self.repository.next_contact_deadline().await?)
            }
            .await;
            let changed = self.repository.contact_signal.notified();
            match pass {
                Ok(None) => changed.await,
                Ok(Some(deadline)) => {
                    let delay = deadline.saturating_sub(crate::a2a::now_ms());
                    tokio::select! {
                        _ = changed => {},
                        _ = tokio::time::sleep(Duration::from_millis(delay)) => {},
                    }
                }
                Err(error) => {
                    tracing::error!(event="a2a.pump_failed", %error);
                    tokio::time::sleep(Duration::from_secs(1)).await;
                }
            }
        }
    }

    pub async fn pump_contacts(&self) -> Result<(), SessionServiceError> {
        use crate::a2a::ContactUpdate;
        use crate::storage::Delivery;
        let now = crate::a2a::now_ms();
        let mut phases = HashMap::new();
        for responder in self.repository.expired_responders(now).await? {
            let phase = match self.status(&responder).await {
                Ok(status) => format!("{:?}", status.phase),
                Err(error) => format!("unavailable ({error})"),
            };
            phases.insert(responder, phase);
        }
        if !phases.is_empty() {
            self.repository
                .update_contacts(ContactUpdate::ExpireKnown(now, phases))
                .await?;
            self.collab.notify_all();
        }
        for (send_id, target) in self.repository.due_contacts(now).await? {
            let lock = self.mutation_lock(&target).await;
            let _mutation = lock.lock().await;
            match self.repository.due_delivery(&send_id, now).await? {
                None => continue,
                Some(Delivery::Missing) => {
                    self.repository
                        .update_contacts(ContactUpdate::Unavailable(
                            target,
                            "session deleted".into(),
                        ))
                        .await?;
                    self.collab.notify_all();
                    continue;
                }
                Some(Delivery::Archived) => {}
                Some(Delivery::Stopped) => {
                    self.notify_inbox_blocked(
                        &target,
                        &send_id,
                        "Session was explicitly stopped; resume to receive saved messages.",
                    )
                    .await?;
                }
                Some(Delivery::Ready(message)) => {
                    let result = match self.load(&target).await {
                        Ok(handle) => handle.deliver_inbox(*message).await,
                        Err(error) => Err(error),
                    };
                    if let Err(error) = result {
                        let reason = error.to_string();
                        self.notify_inbox_blocked(&target, &send_id, &reason)
                            .await?;
                        if let SessionServiceError::WakeBudgetExhausted(retry) = error {
                            self.repository
                                .defer_delivery(&send_id, now, retry, Some(reason))
                                .await?;
                        } else {
                            self.repository
                                .update_contacts(ContactUpdate::Block(send_id.clone(), reason))
                                .await?;
                        }
                        continue;
                    }
                }
            }
            self.repository
                .defer_delivery(&send_id, now, None, None)
                .await?;
        }
        Ok(())
    }

    async fn notify_inbox_blocked(
        &self,
        target: &SessionId,
        send_id: &str,
        reason: &str,
    ) -> Result<(), SessionServiceError> {
        if !self.repository.needs_notice(send_id, reason).await? {
            return Ok(());
        }
        let event = ClientTranscriptEvent::new(SessionEventPayload::Notification {
            message_id: MessageId::new(),
            turn_id: None,
            origin: None,
            category: "a2a_inbox".into(),
            level: crate::NotificationLevel::Warning,
            text: format!("A2A message saved but waiting for delivery: {reason}"),
            data: serde_json::json!({"blocked": true, "send_id": send_id, "reason": reason}),
        });
        let seq = self.repository.append_events(target, &[event]).await?;
        self.event_hub(target).await?.committed(target, seq, false);
        Ok(())
    }

    pub async fn resume_contact(
        &self,
        id: &SessionId,
        caller: Option<SessionId>,
    ) -> Result<(&'static str, Option<crate::TurnId>), SessionServiceError> {
        let lock = self.mutation_lock(id).await;
        let _mutation = lock.lock().await;
        self.ensure_active(id).await?;
        let status = self.status(id).await?;
        if status.phase == RuntimePhase::Cancelling {
            return Ok(("cancelling", status.active_turn_id));
        }
        if status.active_turn_id.is_some() {
            return Ok(("already_running", status.active_turn_id));
        }
        let contact_caller = caller.filter(|caller| caller != id);
        if let Some(sender_id) = &contact_caller {
            let sender = self
                .repository
                .load_header(sender_id)
                .await?
                .ok_or_else(|| SessionServiceError::SessionNotFound(sender_id.clone()))?;
            if sender.info.parent_session_id.is_some() {
                return Err(SessionServiceError::InvalidConfig(
                    "A2A communication denied: only root sessions may use a2a".to_string(),
                ));
            }
            if status.record.info.parent_session_id.is_some() {
                return Err(SessionServiceError::InvalidConfig(
                    "A2A communication denied: a2a targets must be root sessions; use manage_subagent for subagents"
                        .to_string(),
                ));
            }
        }
        // An A2A resume creates a new contact, but the receipt must refer to
        // the turn that will actually run. Never allocate a prompt-less turn.
        let previous = self.repository.latest_turn_id(id).await?;
        let no_turn = || SessionServiceError::InvalidConfig("no previous turn to resume".into());
        let pending = if previous.is_none() {
            if contact_caller.is_some() {
                return Err(no_turn());
            }
            let message = self
                .repository
                .session_contacts(id)
                .await?
                .inbox
                .into_iter()
                .find(|m| m.target == *id && !m.consumed)
                .ok_or_else(no_turn)?;
            Some(message.send_id)
        } else {
            None
        };
        self.repository
            .update_contacts(crate::a2a::ContactUpdate::Stop(id.clone(), false))
            .await?;
        let handle = self.load(id).await?;
        let turn = if let Some(send_id) = pending {
            // A stopped session can have real queued input before its first
            // turn. Resume releases that input without an empty turn before it.
            let Some(crate::storage::Delivery::Ready(mut message)) = self
                .repository
                .due_delivery(&send_id, crate::a2a::now_ms())
                .await?
            else {
                return Err(SessionServiceError::InvalidConfig(
                    "no pending message to resume".into(),
                ));
            };
            message.explicit_resume = true;
            let turn = message.delivery_turn.clone();
            handle.deliver_inbox(*message).await?;
            turn
        } else if let Some(caller) = contact_caller {
            handle
                .contact(crate::a2a::ContactSend {
                    explicit_resume: true,
                    send_id: uuid::Uuid::new_v4().to_string(),
                    request_fingerprint: None,
                    sender: caller,
                    target: id.clone(),
                    origin: EndpointId::new(),
                    content: MessageContent::text("Resume the saved work."),
                    turn_id: previous.ok_or_else(no_turn)?,
                    cancelling: false,
                })
                .await?
                .turn_id
        } else {
            handle.prompt_internal(MessageContent::text("")).await?
        };
        Ok(("resumed", Some(turn)))
    }

    pub(crate) async fn spawn_subagent(
        &self,
        caller_id: &SessionId,
        request: &dwo_tools::RunSubagentSpec,
    ) -> Result<(SessionId, String, SessionLlmSettings, TurnId), SessionServiceError> {
        let caller = self
            .repository
            .load_header(caller_id)
            .await?
            .ok_or_else(|| SessionServiceError::SessionNotFound(caller_id.clone()))?;
        if caller.info.parent_session_id.is_some() {
            return Err(SessionServiceError::InvalidConfig(
                "subagents cannot spawn nested subagents".to_string(),
            ));
        }
        let caller_cwd = self.resolve_workspace(caller_id, &caller.info.workspace)?;
        let subagent_default = self
            .auxiliary
            .read()
            .expect("auxiliary models lock poisoned")
            .subagent
            .clone();
        let llm = if let Some(model) = &request.model {
            SessionLlmSettings::new(model.clone(), request.reasoning.clone())
        } else if let Some(subagent) = subagent_default {
            SessionLlmSettings::new(
                subagent.model,
                request.reasoning.clone().or(subagent.reasoning),
            )
        } else {
            SessionLlmSettings::new(
                caller.llm.model.clone(),
                request
                    .reasoning
                    .clone()
                    .or_else(|| caller.llm.reasoning.clone()),
            )
        };
        self.model
            .validate_selection(&ModelSelection {
                model: llm.model.clone(),
                reasoning: llm.reasoning.clone(),
            })
            .map_err(|error| SessionServiceError::InvalidConfig(error.to_string()))?;

        let explicit_title = request
            .title
            .as_deref()
            .map(str::trim)
            .filter(|title| !title.is_empty())
            .map(str::to_string)
            .or_else(|| title_from_user_content(&MessageContent::text(&request.prompt)));

        let agent_id = if request.fork {
            let id = self
                .create(NewSession {
                    from: Some(caller_id.clone()),
                    fork_latest: true,
                    parent_session_id: Some(caller_id.clone()),
                    title: explicit_title,
                    workspace: Some(caller.info.workspace.clone()),
                    cwd: Some(caller_cwd.clone()),
                    mode: Some(caller.info.mode),
                    llm: Some(llm),
                    ..Default::default()
                })
                .await?;
            let mut header = self.load_header_for_update(&id).await?;
            header.info.readonly = request.readonly;
            header.info.cache_key_seed = Some(
                caller
                    .info
                    .cache_key_seed
                    .clone()
                    .unwrap_or_else(|| caller_id.to_string()),
            );
            header.touch();
            self.repository.save_header(&header).await?;
            id
        } else {
            let id = self
                .create(NewSession {
                    parent_session_id: Some(caller_id.clone()),
                    title: explicit_title,
                    workspace: Some(caller.info.workspace.clone()),
                    cwd: Some(caller_cwd.clone()),
                    mode: Some(caller.info.mode),
                    llm: Some(llm),
                    ..Default::default()
                })
                .await?;
            if request.readonly {
                let mut header = self.load_header_for_update(&id).await?;
                header.info.readonly = true;
                header.touch();
                self.repository.save_header(&header).await?;
            }
            id
        };

        let header = self.load_header_for_update(&agent_id).await?;
        let title = header.info.title.clone();
        let llm = header.llm.clone();
        let accepted = self
            .prompt(
                &agent_id,
                EndpointId::parse("subagent").expect("valid endpoint"),
                MessageContent::text(&request.prompt),
            )
            .await?;
        Ok((agent_id, title, llm, accepted.turn_id))
    }

    pub(crate) async fn list_direct_subagents(
        &self,
        caller_id: &SessionId,
    ) -> Result<Vec<SessionInfo>, SessionServiceError> {
        let deleting = self.loaded.lock().await.deleting.clone();
        let headers = self.repository.list_headers().await?;
        Ok(headers
            .into_iter()
            .filter(|header| {
                !deleting.contains(&header.info.id)
                    && header.info.parent_session_id.as_ref() == Some(caller_id)
            })
            .map(|header| header.info)
            .collect())
    }

    pub(crate) async fn inspect_subagent(
        &self,
        caller_id: &SessionId,
        target_id: &SessionId,
        mark_delivered: bool,
    ) -> Result<crate::collab::SubagentSnapshot, SessionServiceError> {
        let status = self.status(target_id).await?;
        if status.record.info.parent_session_id.as_ref() != Some(caller_id) {
            return Err(SessionServiceError::InvalidConfig(format!(
                "session {target_id} is not a direct subagent of {caller_id}"
            )));
        }
        if let Some(snapshot) = self.collab.snapshot(target_id, mark_delivered) {
            return Ok(snapshot);
        }
        let run_status = if status.phase != RuntimePhase::Idle {
            crate::collab::SubagentRunStatus::Running
        } else {
            match status.last_turn_status {
                Some(crate::TerminalTurnStatus::Completed) => {
                    crate::collab::SubagentRunStatus::Completed
                }
                Some(crate::TerminalTurnStatus::Cancelled) => {
                    crate::collab::SubagentRunStatus::Cancelled
                }
                Some(crate::TerminalTurnStatus::Failed) => crate::collab::SubagentRunStatus::Failed,
                None => crate::collab::SubagentRunStatus::Completed,
            }
        };
        Ok(crate::collab::SubagentSnapshot {
            agent_id: target_id.clone(),
            title: status.record.info.title,
            readonly: status.record.info.readonly,
            status: run_status,
            answer: status.last_answer.unwrap_or_default(),
            error: None,
            model: Some(status.record.llm.model.clone()),
            reasoning: status.record.llm.reasoning.clone(),
        })
    }

    pub(crate) async fn prompt_subagent(
        &self,
        caller_id: &SessionId,
        target_id: &SessionId,
        content: MessageContent,
    ) -> Result<(String, bool, SessionLlmSettings, TurnId), SessionServiceError> {
        let header = self
            .repository
            .load_header(target_id)
            .await?
            .ok_or_else(|| SessionServiceError::SessionNotFound(target_id.clone()))?;
        if header.info.parent_session_id.as_ref() != Some(caller_id) {
            return Err(SessionServiceError::InvalidConfig(format!(
                "session {target_id} is not a direct subagent of {caller_id}"
            )));
        }
        let accepted = self
            .prompt(
                target_id,
                EndpointId::parse("subagent").expect("valid endpoint"),
                content,
            )
            .await?;
        Ok((
            header.info.title,
            header.info.readonly,
            header.llm.clone(),
            accepted.turn_id,
        ))
    }

    pub(crate) async fn close_subagent(
        &self,
        caller_id: &SessionId,
        target_id: &SessionId,
    ) -> Result<String, SessionServiceError> {
        let header = self
            .repository
            .load_header(target_id)
            .await?
            .ok_or_else(|| SessionServiceError::SessionNotFound(target_id.clone()))?;
        if header.info.parent_session_id.as_ref() != Some(caller_id) {
            return Err(SessionServiceError::InvalidConfig(format!(
                "session {target_id} is not a direct subagent of {caller_id}"
            )));
        }
        self.collab.mark_subagent_closed(target_id);
        let _ = self.cancel(target_id, None).await;
        self.unload(target_id).await?;
        let _ = self.archive(target_id).await;
        Ok(header.info.title)
    }

    pub(crate) async fn contact_with_round(
        &self,
        target_id: &SessionId,
        sender_id: SessionId,
        origin: EndpointId,
        content: MessageContent,
    ) -> Result<
        (
            PromptAccepted,
            String,
            crate::SessionRelayKind,
            String,
            Option<String>,
            Option<String>,
        ),
        SessionServiceError,
    > {
        let sender_header = self
            .repository
            .load_header(&sender_id)
            .await?
            .ok_or_else(|| SessionServiceError::SessionNotFound(sender_id.clone()))?;
        if sender_header.info.parent_session_id.is_some() {
            return Err(SessionServiceError::InvalidConfig(
                "only root sessions may use a2a".to_string(),
            ));
        }
        let target_header = self
            .repository
            .load_header(target_id)
            .await?
            .ok_or_else(|| SessionServiceError::SessionNotFound(target_id.clone()))?;
        if target_header.info.parent_session_id.is_some() {
            return Err(SessionServiceError::InvalidConfig(
                "a2a targets must be root sessions; use manage_subagent for subagents".to_string(),
            ));
        }
        let target_title = target_header.info.title;
        let target_model = Some(target_header.llm.model.clone());
        let target_reasoning = target_header.llm.reasoning.clone();
        let send_id = uuid::Uuid::new_v4().to_string();
        let receipt = self
            .contact_request(target_id, sender_id, origin, content, send_id.clone(), None)
            .await?;
        let (round_id, relay_kind) = self
            .repository
            .contact_metadata(&send_id)
            .await?
            .map(|m| (m.round_id, m.relay_kind))
            .ok_or_else(|| {
                SessionServiceError::InvalidConfig("failed to locate created A2A round".to_string())
            })?;
        self.collab.notify_all();
        Ok((
            receipt,
            round_id,
            relay_kind,
            target_title,
            target_model,
            target_reasoning,
        ))
    }
}
