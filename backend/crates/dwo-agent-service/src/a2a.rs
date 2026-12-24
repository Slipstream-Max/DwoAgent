//! Durable contact rounds. This is system bookkeeping, never model protocol.
use crate::{
    ClientTranscriptEvent, EndpointId, MessageContent, MessageId, PromptAccepted, SessionHeader,
    SessionId, SessionRelay, SessionRelayKind, TurnId,
};
use anyhow::{Result, ensure};
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};

pub(crate) fn content_plain_text(content: &MessageContent) -> String {
    if let Some(text) = content.as_text() {
        return text.to_string();
    }
    content
        .as_blocks()
        .iter()
        .filter_map(|block| match block {
            dwo_context::ContentBlock::Text { text, .. } => Some(text.as_str()),
            _ => None,
        })
        .collect::<Vec<_>>()
        .join("\n")
}

pub fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis()
        .try_into()
        .unwrap_or(u64::MAX)
}

/// Bounded independently of execution: permission/tool waits also expire.
pub fn wait_limit_ms() -> u64 {
    std::env::var("DWO_A2A_WAIT_MS")
        .ok()
        .and_then(|s| s.parse::<u64>().ok())
        .filter(|n| *n > 0)
        .unwrap_or(60 * 60 * 1000)
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ContactRound {
    pub id: String,
    pub requester: SessionId,
    pub responder: SessionId,
    pub turn_id: TurnId,
    pub deadline_ms: u64,
    pub outcome: Option<String>,
    #[serde(default)]
    pub stop_hook_reminded: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct TodoReplyEntry {
    pub round_id: String,
    pub from: SessionId,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    pub state: &'static str,
    pub message: String,
    pub deadline_ms: u64,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct OutboundWaitingEntry {
    pub round_id: String,
    pub to: SessionId,
    pub message: String,
    pub deadline_ms: u64,
}

/// Preview of a turn's final answer embedded in a system status, so a contact
/// that never got a reply still learns what the turn said.
pub(crate) const ANSWER_PREVIEW_CHARS: usize = 500;

/// How many sessions keep an answer around for status quoting.
pub(crate) const LAST_ANSWER_CAPACITY: usize = 512;

/// Latest assistant answer a session produced, keyed by the turn it belongs to.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct LastAnswer {
    pub turn_id: TurnId,
    pub text: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct InboxMessage {
    pub send_id: String,
    #[serde(default)]
    pub request_fingerprint: Option<String>,
    pub sender: SessionId,
    pub target: SessionId,
    #[serde(default)]
    pub target_parent_session_id: Option<SessionId>,
    pub origin: EndpointId,
    pub content: MessageContent,
    pub relay: SessionRelay,
    pub receipt: PromptAccepted,
    pub delivery_turn: TurnId,
    pub round_id: String,
    pub consumed: bool,
    pub blocked: Option<String>,
    #[serde(default)]
    pub last_notice: Option<String>,
    #[serde(default)]
    pub explicit_resume: bool,
}

/// Metadata needed for transport retries and round tracking, without message bodies.
#[derive(Debug, Clone)]
pub struct ContactReceipt {
    pub request_fingerprint: Option<String>,
    pub sender: SessionId,
    pub target: SessionId,
    pub target_parent_session_id: Option<SessionId>,
    pub receipt: PromptAccepted,
    pub round_id: String,
    pub relay_kind: SessionRelayKind,
}

#[derive(Debug, Clone)]
pub struct ContactSend {
    pub explicit_resume: bool,
    pub send_id: String,
    pub request_fingerprint: Option<String>,
    pub sender: SessionId,
    pub target: SessionId,
    pub origin: EndpointId,
    pub content: MessageContent,
    pub turn_id: TurnId,
    pub cancelling: bool,
}

#[derive(Debug, Clone, PartialEq, Default, Serialize, Deserialize)]
pub struct ContactState {
    pub rounds: Vec<ContactRound>,
    pub inbox: Vec<InboxMessage>,
    pub stopped: HashSet<SessionId>,
    #[serde(default)]
    pub wakes: HashMap<SessionId, (u64, u32)>,
    /// Latest answer per session. Quoted by a `no_reply` status so a silent
    /// responder still hands back what its turn actually produced.
    #[serde(default)]
    pub last_answers: HashMap<SessionId, LastAnswer>,
}

impl ContactState {
    /// Preview of the answer `session` produced for `turn`, when it is the latest.
    pub(crate) fn turn_answer(&self, session: &SessionId, turn: &TurnId) -> Option<String> {
        let answer = self.last_answers.get(session)?;
        if answer.turn_id != *turn {
            return None;
        }
        let text = answer.text.trim();
        if text.is_empty() {
            return None;
        }
        let mut preview: String = text.chars().take(ANSWER_PREVIEW_CHARS).collect();
        if text.chars().count() > ANSWER_PREVIEW_CHARS {
            preview.push('…');
        }
        Some(preview)
    }

    pub fn receipt(&self, send: &ContactSend) -> Result<Option<PromptAccepted>> {
        if let Some(message) = self.inbox.iter().find(|m| m.send_id == send.send_id) {
            ensure!(
                message.sender == send.sender
                    && message.target == send.target
                    && message.content == send.content
                    && message.request_fingerprint == send.request_fingerprint,
                "A2A send id reused with different content or identity"
            );
            return Ok(Some(message.receipt.clone()));
        }
        Ok(None)
    }

    pub fn accept(
        &mut self,
        send: ContactSend,
        sender: &SessionHeader,
        target: &SessionHeader,
        archived: bool,
    ) -> Result<PromptAccepted> {
        if let Some(receipt) = self.receipt(&send)? {
            return Ok(receipt);
        }
        let pending = self
            .inbox
            .iter()
            .filter(|m| m.target == send.target && !m.consumed)
            .count();
        self.accept_new(send, sender, target, archived, pending, now_ms())
    }

    /// The SQL repository has already looked up send_id and counted the target's
    /// pending messages. Only this pair's open rounds are needed for admission.
    pub(crate) fn accept_new(
        &mut self,
        send: ContactSend,
        sender: &SessionHeader,
        target: &SessionHeader,
        archived: bool,
        pending: usize,
        now: u64,
    ) -> Result<PromptAccepted> {
        ensure!(
            sender.info.id == send.sender && target.info.id == send.target,
            "identity mismatch"
        );
        ensure!(send.sender != send.target, "A2A requires another session");
        ensure!(
            sender.info.parent_session_id.is_none(),
            "A2A communication denied: only root sessions may use a2a"
        );
        ensure!(
            target.info.parent_session_id.is_none(),
            "A2A communication denied: a2a targets must be root sessions; use manage_subagent for subagents"
        );
        let reply = self.rounds.iter().position(|r| {
            r.outcome.is_none()
                && r.responder == send.sender
                && r.requester == send.target
                && r.deadline_ms > now
        });
        ensure!(!archived, "A2A target is archived");
        ensure!(pending < 1024, "A2A inbox capacity exceeded");
        // A return can be safely stored while stopped/cancelling; a new contact cannot.
        ensure!(
            reply.is_some() || (!send.cancelling && !self.stopped.contains(&send.target)),
            "A2A target is stopped or cancelling"
        );
        self.expire(now);
        let (round_id, kind) = if let Some(index) = reply {
            self.rounds[index].outcome = Some("replied".into());
            (self.rounds[index].id.clone(), SessionRelayKind::Result)
        } else if let Some(round) = self.rounds.iter().find(|r| {
            r.outcome.is_none() && r.requester == send.sender && r.responder == send.target
        }) {
            (round.id.clone(), SessionRelayKind::Prompt)
        } else {
            let id = uuid::Uuid::new_v4().to_string();
            self.rounds.push(ContactRound {
                id: id.clone(),
                requester: send.sender.clone(),
                responder: send.target.clone(),
                turn_id: send.turn_id.clone(),
                deadline_ms: now.saturating_add(wait_limit_ms()).min(i64::MAX as u64),
                outcome: None,
                stop_hook_reminded: false,
            });
            (id, SessionRelayKind::Prompt)
        };
        let receipt = PromptAccepted {
            message_id: MessageId::new(),
            turn_id: send.turn_id,
            before_step: None,
        };
        self.inbox.push(InboxMessage {
            send_id: send.send_id,
            request_fingerprint: send.request_fingerprint,
            sender: send.sender.clone(),
            target: send.target,
            target_parent_session_id: target.info.parent_session_id.clone(),
            origin: send.origin,
            content: send.content,
            relay: SessionRelay {
                session_id: send.sender,
                title: Some(sender.info.title.clone()),
                kind,
                status: None,
                about_session_id: None,
                model: Some(target.llm.model.clone()),
                reasoning: target.llm.reasoning.clone(),
            },
            delivery_turn: receipt.turn_id.clone(),
            receipt: receipt.clone(),
            round_id,
            consumed: false,
            blocked: None,
            last_notice: None,
            explicit_resume: send.explicit_resume,
        });
        Ok(receipt)
    }

    fn close(&mut self, index: usize, outcome: &str, detail: &str) {
        let round = &mut self.rounds[index];
        if round.outcome.is_some() {
            return;
        }
        round.outcome = Some(outcome.into());
        let delivery_turn = TurnId::new();
        self.inbox.push(InboxMessage {
            send_id: format!("a2a-status:{}", round.id),
            sender: round.responder.clone(),
            request_fingerprint: None,
            target: round.requester.clone(),
            target_parent_session_id: None,
            origin: EndpointId::parse("a2a-system").expect("endpoint"),
            content: MessageContent::text(format!(
                "System A2A status: {outcome}. About session {}. {detail}",
                round.responder
            )),
            relay: SessionRelay {
                session_id: round.responder.clone(),
                title: None,
                kind: SessionRelayKind::SystemStatus,
                status: Some(outcome.into()),
                about_session_id: Some(round.responder.clone()),
                model: None,
                reasoning: None,
            },
            receipt: PromptAccepted {
                message_id: MessageId::new(),
                turn_id: delivery_turn.clone(),
                before_step: None,
            },
            delivery_turn,
            round_id: round.id.clone(),
            consumed: false,
            blocked: None,
            last_notice: None,
            explicit_resume: false,
        });
    }

    pub fn finish(&mut self, session: &SessionId, turn: &TurnId, outcome: &str, detail: &str) {
        let answer = self.turn_answer(session, turn);
        for index in 0..self.rounds.len() {
            if self.rounds[index].responder == *session && self.rounds[index].turn_id == *turn {
                // A silent turn is exactly when the requester cannot see the work
                // that happened, so quote the answer instead of only saying it
                // never replied.
                let detail = match (outcome, answer.as_deref()) {
                    ("no_reply", Some(text)) => format!(
                        "{detail} The turn's final answer was not sent as a reply; quote follows (use `dwo session watch {}` for the full text): {text}",
                        session.as_str()
                    ),
                    _ => detail.to_owned(),
                };
                self.close(index, outcome, &detail);
            }
        }
        // Never restart a terminated responder just to consume a late steer.
        // Its original message remains inspectable until explicit resume.
        for message in &mut self.inbox {
            if message.target == *session && message.delivery_turn == *turn && !message.consumed {
                message.blocked = Some(format!("held_after_turn: {outcome}"));
            }
        }
    }

    pub fn events(&mut self, session: &SessionId, events: &[ClientTranscriptEvent]) {
        self.events_with_state(session, events, false);
    }

    pub fn events_with_state(
        &mut self,
        session: &SessionId,
        events: &[ClientTranscriptEvent],
        pending_questionnaire: bool,
    ) {
        use crate::SessionEventPayload::*;
        for event in events {
            match &event.payload {
                Notification { category, data, .. } if category == "a2a_inbox" => {
                    if let (Some(id), Some(reason)) =
                        (data["send_id"].as_str(), data["reason"].as_str())
                    {
                        if let Some(message) = self
                            .inbox
                            .iter_mut()
                            .find(|m| m.target == *session && m.send_id == id)
                        {
                            message.last_notice = Some(reason.to_owned());
                        }
                    }
                }
                UserPromptSubmitted {
                    message_id,
                    turn_id,
                    ..
                } => {
                    if let Some(message) = self
                        .inbox
                        .iter()
                        .find(|m| m.target == *session && m.receipt.message_id == *message_id)
                    {
                        self.update(ContactUpdate::Bind(
                            message.send_id.clone(),
                            turn_id.clone(),
                        ));
                    }
                    // When a session paused (e.g. pending_questionnaire) and later resumes
                    // in a new turn, rebind any already-consumed unsettled inbound rounds
                    // so finishing the new turn still closes them cleanly.
                    for round in &mut self.rounds {
                        if round.responder == *session
                            && round.outcome.is_none()
                            && self.inbox.iter().any(|m| {
                                m.round_id == round.id
                                    && m.target == *session
                                    && m.relay.kind == SessionRelayKind::Prompt
                                    && m.consumed
                            })
                        {
                            round.turn_id = turn_id.clone();
                        }
                    }
                }
                AssistantCompleted {
                    turn_id, content, ..
                } => {
                    if !content.trim().is_empty() {
                        if self.last_answers.len() >= LAST_ANSWER_CAPACITY
                            && !self.last_answers.contains_key(session)
                        {
                            self.last_answers.clear();
                        }
                        self.last_answers.insert(
                            session.clone(),
                            LastAnswer {
                                turn_id: turn_id.clone(),
                                text: content.clone(),
                            },
                        );
                    }
                }
                TurnCompleted { turn_id } => {
                    if !pending_questionnaire {
                        self.finish(
                            session,
                            turn_id,
                            "no_reply",
                            "Turn ended without a message to the contact.",
                        );
                    }
                }
                TurnCancelled { turn_id } => {
                    self.finish(session, turn_id, "cancelled", "Turn cancelled.")
                }
                TurnFailed { turn_id, error, .. } => self.finish(session, turn_id, "failed", error),
                _ => {}
            }
        }
    }

    pub fn todo_replies(&self, session: &SessionId) -> Vec<TodoReplyEntry> {
        let mut entries = Vec::new();
        for round in &self.rounds {
            if round.responder != *session || round.outcome.is_some() {
                continue;
            }
            let messages: Vec<&InboxMessage> = self
                .inbox
                .iter()
                .filter(|m| {
                    m.round_id == round.id
                        && m.target == *session
                        && m.relay.kind == SessionRelayKind::Prompt
                })
                .collect();
            let title = messages.first().and_then(|m| m.relay.title.clone());
            let state = if messages.iter().any(|m| m.consumed) {
                "in_progress"
            } else {
                "queued"
            };
            let message = messages
                .iter()
                .map(|m| content_plain_text(&m.content))
                .filter(|text| !text.trim().is_empty())
                .collect::<Vec<_>>()
                .join("\n\n");
            entries.push(TodoReplyEntry {
                round_id: round.id.clone(),
                from: round.requester.clone(),
                title,
                state,
                message,
                deadline_ms: round.deadline_ms,
            });
        }
        entries
    }

    pub fn outbound_waiting(&self, session: &SessionId) -> Vec<OutboundWaitingEntry> {
        let mut entries = Vec::new();
        for round in &self.rounds {
            if round.requester != *session || round.outcome.is_some() {
                continue;
            }
            let message = self
                .inbox
                .iter()
                .filter(|m| {
                    m.round_id == round.id
                        && m.sender == *session
                        && m.relay.kind == SessionRelayKind::Prompt
                })
                .map(|m| content_plain_text(&m.content))
                .filter(|text| !text.trim().is_empty())
                .collect::<Vec<_>>()
                .join("\n\n");
            entries.push(OutboundWaitingEntry {
                round_id: round.id.clone(),
                to: round.responder.clone(),
                message,
                deadline_ms: round.deadline_ms,
            });
        }
        entries
    }

    pub fn unreminded_consumed_rounds(&self, session: &SessionId) -> Vec<(String, SessionId)> {
        self.rounds
            .iter()
            .filter(|round| {
                round.responder == *session
                    && round.outcome.is_none()
                    && !round.stop_hook_reminded
                    && self.inbox.iter().any(|m| {
                        m.round_id == round.id
                            && m.target == *session
                            && m.relay.kind == SessionRelayKind::Prompt
                            && m.consumed
                    })
            })
            .map(|round| (round.id.clone(), round.requester.clone()))
            .collect()
    }

    pub fn consume(&mut self, session: &SessionId, ids: &[String]) {
        for message in &mut self.inbox {
            if message.target == *session && ids.contains(&message.send_id) {
                message.consumed = true;
                message.blocked = None;
            }
        }
    }

    pub fn expire(&mut self, now: u64) {
        self.expire_known(now, &HashMap::new());
    }

    fn expire_known(&mut self, now: u64, states: &HashMap<SessionId, String>) {
        for index in 0..self.rounds.len() {
            if self.rounds[index].deadline_ms <= now {
                let responder = self.rounds[index].responder.clone();
                let turn = self.rounds[index].turn_id.clone();
                let phase = states
                    .get(&responder)
                    .map(String::as_str)
                    .unwrap_or("unknown");
                let mut detail = format!(
                    "Contact wait elapsed. Last observed execution state: {phase}. Execution may still be running; this does not cancel it."
                );
                if let Some(answer) = self.turn_answer(&responder, &turn) {
                    detail.push_str(&format!(" The turn's final answer was not sent as a reply; quote follows (use `dwo session watch {}` for the full text): {answer}", responder.as_str()));
                }
                self.close(index, "wait_expired", &detail);
            }
        }
    }

    pub fn unavailable(&mut self, session: &SessionId, reason: &str) {
        for index in 0..self.rounds.len() {
            if self.rounds[index].responder == *session {
                self.close(index, "unavailable", reason);
            }
        }
        for message in &mut self.inbox {
            if message.target == *session && !message.consumed {
                message.blocked = Some(format!("undeliverable: {reason}"));
            }
        }
    }
}

#[derive(Debug, Clone)]
pub enum ContactUpdate {
    Stop(SessionId, bool),
    Block(String, String),
    Expire(u64),
    ExpireKnown(u64, HashMap<SessionId, String>),
    Unavailable(SessionId, String),
    Wake(SessionId, u64),
    Bind(String, TurnId),
    MarkStopHookReminded(Vec<String>),
}

impl ContactState {
    pub fn wake_allowed(&self, id: &SessionId, now: u64) -> bool {
        self.check_wake(id, now).is_ok()
    }

    /// Denied wakes can be retried when the window resets. A zero budget
    /// disables automatic wakes until an explicit resume or configuration change.
    pub(crate) fn check_wake(&self, id: &SessionId, now: u64) -> Result<(), Option<u64>> {
        let budget = std::env::var("DWO_A2A_WAKE_BUDGET")
            .ok()
            .and_then(|s| s.parse::<u32>().ok())
            .unwrap_or(16);
        if budget == 0 {
            return Err(None);
        }
        if let Some(&(start, count)) = self.wakes.get(id)
            && now.saturating_sub(start) < 3_600_000
            && count >= budget
        {
            return Err(Some(start.saturating_add(3_600_000)));
        }
        Ok(())
    }

    pub fn update(&mut self, update: ContactUpdate) {
        match update {
            ContactUpdate::Stop(id, true) => {
                self.stopped.insert(id);
            }
            ContactUpdate::Stop(id, false) => {
                self.stopped.remove(&id);
                for message in &mut self.inbox {
                    if message.target == id && !message.consumed {
                        message.blocked = None;
                        message.last_notice = None;
                        message.delivery_turn = TurnId::new();
                    }
                }
            }
            ContactUpdate::Block(id, reason) => {
                if let Some(m) = self.inbox.iter_mut().find(|m| m.send_id == id) {
                    m.blocked = Some(reason);
                }
            }
            ContactUpdate::Expire(now) => self.expire(now),
            ContactUpdate::ExpireKnown(now, states) => self.expire_known(now, &states),
            ContactUpdate::Unavailable(id, reason) => self.unavailable(&id, &reason),
            ContactUpdate::Wake(id, now) => {
                let entry = self.wakes.entry(id).or_insert((now, 0));
                if now.saturating_sub(entry.0) >= 3_600_000 {
                    *entry = (now, 0);
                }
                entry.1 = entry.1.saturating_add(1);
            }
            ContactUpdate::Bind(id, turn) => {
                if let Some(message) = self
                    .inbox
                    .iter_mut()
                    .find(|m| m.send_id == id && !m.consumed)
                {
                    message.delivery_turn = turn.clone();
                    if message.relay.kind == SessionRelayKind::Prompt {
                        if let Some(round) = self
                            .rounds
                            .iter_mut()
                            .find(|r| r.id == message.round_id && r.outcome.is_none())
                        {
                            round.turn_id = turn;
                        }
                    }
                }
            }
            ContactUpdate::MarkStopHookReminded(round_ids) => {
                for round in &mut self.rounds {
                    if round_ids.iter().any(|id| id == &round.id) {
                        round.stop_hook_reminded = true;
                    }
                }
            }
        }
    }
}
