mod parts;
mod queries;
mod rows;

pub(crate) use queries::Delivery;

use anyhow::{Result, ensure};
use rusqlite::{Connection, OptionalExtension, Transaction, params};
use tokio::sync::Notify;

use super::SqliteSessionRepository;
use crate::a2a::{self, ContactSend, ContactState, ContactUpdate};
use crate::{ClientTranscriptEvent, PromptAccepted, SessionHeader, SessionId, TurnId};
pub(super) use rows::migrate;
use rows::{insert_message, insert_round, select};

/// Signal directly on the writer thread, even if the async submitter was cancelled.
/// The permit survives a write racing the scheduler's last SELECT before sleep.
pub(super) fn commit(tx: Transaction<'_>, changed: &Notify, wake: bool) -> Result<()> {
    tx.commit()?;
    if wake {
        changed.notify_one();
    }
    Ok(())
}

fn flags(db: &Connection, id: &SessionId) -> Result<ContactState> {
    let mut state = ContactState::default();
    select(
        db,
        "SELECT * FROM a2a_session_state WHERE session_id=?",
        [id.as_str()],
        |r| rows::session_flags(&mut state, r),
    )?;
    Ok(state)
}

fn receipt(db: &Connection, send: &ContactSend) -> Result<Option<PromptAccepted>> {
    ContactState {
        inbox: select(
            db,
            "SELECT * FROM a2a_inbox WHERE send_id=?",
            [&send.send_id],
            |r| rows::message(db, r),
        )?,
        ..Default::default()
    }
    .receipt(send)
}

// The domain rules only need matching open rounds and their latest answers.
// The inbox starts empty, so only newly generated status messages are appended.
fn settle(
    db: &Connection,
    mut state: ContactState,
    apply: impl FnOnce(&mut ContactState),
) -> Result<bool> {
    if state.rounds.is_empty() {
        return Ok(false);
    }
    for r in &state.rounds {
        if state.last_answers.contains_key(&r.responder) {
            continue;
        }
        if let Some(text) = db
            .query_row(
                "SELECT answer FROM a2a_last_answers WHERE session_id=? AND turn_id=?",
                params![r.responder.as_str(), r.turn_id.as_str()],
                |row| row.get(0),
            )
            .optional()?
        {
            state.last_answers.insert(
                r.responder.clone(),
                a2a::LastAnswer {
                    turn_id: r.turn_id.clone(),
                    text,
                },
            );
        }
    }
    apply(&mut state);
    for r in &state.rounds {
        ensure!(r.outcome.is_some(), "A2A round was not settled");
        db.execute(
            "UPDATE a2a_rounds SET outcome=? WHERE round_id=? AND outcome IS NULL",
            params![r.outcome, r.id],
        )?;
    }
    for message in &state.inbox {
        insert_message(db, message)?;
    }
    Ok(!state.inbox.is_empty())
}

fn expire(db: &Connection, now: u64, update: ContactUpdate) -> Result<bool> {
    let rounds = select(
        db,
        "SELECT * FROM a2a_rounds INDEXED BY a2a_deadline
         WHERE outcome IS NULL AND deadline_ms<=? ORDER BY seq",
        [now.min(i64::MAX as u64)],
        rows::round,
    )?;
    settle(
        db,
        ContactState {
            rounds,
            ..Default::default()
        },
        |s| s.update(update),
    )
}

pub(super) fn finish(
    db: &Connection,
    id: &SessionId,
    turn: &TurnId,
    outcome: &str,
    detail: &str,
) -> Result<bool> {
    let rounds = select(
        db,
        "SELECT * FROM a2a_rounds WHERE responder=? AND turn_id=? AND outcome IS NULL ORDER BY seq",
        params![id.as_str(), turn.as_str()],
        rows::round,
    )?;
    let wake = settle(
        db,
        ContactState {
            rounds,
            ..Default::default()
        },
        |s| s.finish(id, turn, outcome, detail),
    )?;
    db.execute("UPDATE a2a_inbox SET blocked=?,next_attempt_ms=NULL WHERE target=? AND delivery_turn=? AND consumed=0",
        params![format!("held_after_turn: {outcome}"),id.as_str(),turn.as_str()])?;
    Ok(wake)
}

pub(super) fn unavailable(db: &Connection, id: &SessionId, reason: &str) -> Result<bool> {
    let rounds = select(
        db,
        "SELECT * FROM a2a_rounds WHERE responder=? AND outcome IS NULL ORDER BY seq",
        [id.as_str()],
        rows::round,
    )?;
    let wake = settle(
        db,
        ContactState {
            rounds,
            ..Default::default()
        },
        |s| s.unavailable(id, reason),
    )?;
    db.execute(
        "UPDATE a2a_inbox SET blocked=?, next_attempt_ms=NULL WHERE target=? AND consumed=0",
        params![format!("undeliverable: {reason}"), id.as_str()],
    )?;
    Ok(wake)
}

fn bind(db: &Connection, send_id: &str, turn: &TurnId) -> Result<()> {
    db.execute(
        "UPDATE a2a_rounds SET turn_id=? WHERE outcome IS NULL AND round_id=(
        SELECT round_id FROM a2a_inbox WHERE send_id=? AND consumed=0 AND relay_kind='prompt')",
        params![turn.as_str(), send_id],
    )?;
    db.execute(
        "UPDATE a2a_inbox SET delivery_turn=?,next_attempt_ms=NULL WHERE send_id=? AND consumed=0",
        params![turn.as_str(), send_id],
    )?;
    Ok(())
}

fn stop(db: &Connection, id: &SessionId, stopped: bool) -> Result<bool> {
    if stopped {
        db.execute(
            "INSERT INTO a2a_session_state(session_id,stopped) VALUES(?,1)
            ON CONFLICT(session_id) DO UPDATE SET stopped=1 WHERE stopped=0",
            [id.as_str()],
        )?;
        return Ok(db.execute(
            "UPDATE a2a_inbox SET next_attempt_ms=0 WHERE target=? AND consumed=0
            AND next_attempt_ms IS NOT NULL",
            [id.as_str()],
        )? > 0);
    }
    db.execute(
        "UPDATE a2a_session_state SET stopped=0 WHERE session_id=? AND stopped=1",
        [id.as_str()],
    )?;
    let pending = select(
        db,
        "SELECT seq FROM a2a_inbox WHERE target=? AND consumed=0 ORDER BY seq",
        [id.as_str()],
        |r| Ok(r.get::<_, i64>(0)?),
    )?;
    for seq in &pending {
        db.execute("UPDATE a2a_inbox SET blocked=NULL,last_notice=NULL,delivery_turn=?,retry_delay_ms=0,next_attempt_ms=0 WHERE seq=?",
            params![TurnId::new().as_str(),seq])?;
    }
    Ok(!pending.is_empty())
}

fn update(db: &Connection, change: ContactUpdate) -> Result<bool> {
    match change {
        ContactUpdate::Stop(id, stopped) => return stop(db, &id, stopped),
        ContactUpdate::Block(send_id, reason) => {
            // Back off repeated delivery errors. Explicit resume clears the delay.
            return Ok(db.execute(
                "UPDATE a2a_inbox SET blocked=?1,
                 retry_delay_ms=min(60000,max(1000,retry_delay_ms*2)),
                 next_attempt_ms=?2 + min(60000,max(1000,retry_delay_ms*2))
                 WHERE send_id=?3 AND consumed=0
                 AND COALESCE(blocked,'') NOT GLOB 'held_after_turn:*'
                 AND COALESCE(blocked,'') NOT GLOB 'undeliverable:*'",
                params![reason, a2a::now_ms(), send_id],
            )? > 0);
        }
        ContactUpdate::Expire(now) | ContactUpdate::ExpireKnown(now, _) => {
            return expire(db, now, change);
        }
        ContactUpdate::Unavailable(id, reason) => return unavailable(db, &id, &reason),
        ContactUpdate::Wake(id, now) => {
            let mut state = flags(db, &id)?;
            state.update(ContactUpdate::Wake(id.clone(), now));
            let (start, count) = state.wakes[&id];
            db.execute("INSERT INTO a2a_session_state(session_id,wake_window_start_ms,wake_count) VALUES(?,?,?)
                ON CONFLICT(session_id) DO UPDATE SET wake_window_start_ms=excluded.wake_window_start_ms,wake_count=excluded.wake_count",
                params![id.as_str(),start,count])?;
        }
        ContactUpdate::Bind(send_id, turn) => bind(db, &send_id, &turn)?,
        ContactUpdate::MarkStopHookReminded(ids) => {
            for id in ids {
                db.execute(
                    "UPDATE a2a_rounds SET stop_hook_reminded=1 WHERE round_id=?",
                    [id],
                )?;
            }
        }
    }
    Ok(false)
}

/// Side effects must commit atomically with the session's transcript and checkpoint.
pub(super) fn events(
    db: &Transaction<'_>,
    id: &SessionId,
    events: &[ClientTranscriptEvent],
    pending_questionnaire: bool,
    consumed: &[String],
) -> Result<bool> {
    use crate::SessionEventPayload::*;
    let mut wake = false;
    for event in events {
        match &event.payload {
            Notification { category, data, .. } if category == "a2a_inbox" => {
                if let (Some(send), Some(reason)) =
                    (data["send_id"].as_str(), data["reason"].as_str())
                {
                    db.execute(
                        "UPDATE a2a_inbox SET last_notice=? WHERE target=? AND send_id=?",
                        params![reason, id.as_str(), send],
                    )?;
                }
            }
            UserPromptSubmitted {
                message_id,
                turn_id,
                ..
            } => {
                if let Some(send_id) = db
                    .query_row(
                        "SELECT send_id FROM a2a_inbox WHERE target=? AND receipt_message_id=?",
                        params![id.as_str(), message_id.to_string()],
                        |r| r.get::<_, String>(0),
                    )
                    .optional()?
                {
                    bind(db, &send_id, turn_id)?;
                }
                // A resumed questionnaire owns the already-consumed, still open prompts.
                db.execute("UPDATE a2a_rounds SET turn_id=?1 WHERE responder=?2 AND outcome IS NULL AND turn_id<>?1
                    AND EXISTS(SELECT 1 FROM a2a_inbox m WHERE m.round_id=a2a_rounds.round_id
                        AND m.target=?2 AND m.relay_kind='prompt' AND m.consumed=1)",
                    params![turn_id.as_str(),id.as_str()])?;
            }
            AssistantCompleted {
                turn_id, content, ..
            } if !content.trim().is_empty() => {
                // The rowid tracks write order. Keep the last 512 sessions without
                // reading all answers or invalidating every other session at capacity.
                db.execute(
                    "INSERT OR REPLACE INTO a2a_last_answers(session_id,turn_id,answer) VALUES(?,?,?)",
                    params![id.as_str(),turn_id.as_str(),content],
                )?;
                db.execute(
                    "DELETE FROM a2a_last_answers WHERE rowid=(SELECT MIN(rowid) FROM a2a_last_answers)
                     AND (SELECT COUNT(*) FROM a2a_last_answers)>?",
                    [a2a::LAST_ANSWER_CAPACITY],
                )?;
            }
            TurnCompleted { turn_id } if !pending_questionnaire => {
                wake |= finish(
                    db,
                    id,
                    turn_id,
                    "no_reply",
                    "Turn ended without a message to the contact.",
                )?;
            }
            TurnCancelled { turn_id } => {
                wake |= finish(db, id, turn_id, "cancelled", "Turn cancelled.")?
            }
            TurnFailed { turn_id, error, .. } => wake |= finish(db, id, turn_id, "failed", error)?,
            _ => {}
        }
    }
    for send_id in consumed {
        db.execute("UPDATE a2a_inbox SET consumed=1,blocked=NULL,next_attempt_ms=NULL WHERE target=? AND send_id=?",
            params![id.as_str(),send_id])?;
    }
    Ok(wake)
}

impl SqliteSessionRepository {
    pub(super) fn event_affects_contacts(event: &ClientTranscriptEvent) -> bool {
        matches!(
            &event.payload,
            crate::SessionEventPayload::TurnCompleted { .. }
                | crate::SessionEventPayload::TurnCancelled { .. }
                | crate::SessionEventPayload::TurnFailed { .. }
                | crate::SessionEventPayload::UserPromptSubmitted { .. }
        ) || matches!(
            &event.payload,
            crate::SessionEventPayload::AssistantCompleted { content, .. }
                if !content.trim().is_empty()
        ) || matches!(
            &event.payload,
            crate::SessionEventPayload::Notification { category, .. } if category == "a2a_inbox"
        )
    }

    /// Explicit inspection only. Runtime callers must use indexed, scoped queries.
    pub async fn contact_state(&self) -> Result<ContactState> {
        self.read(|conn, _| rows::inspect(conn)).await
    }

    pub(crate) async fn contact_receipt(
        &self,
        send: &ContactSend,
    ) -> Result<Option<PromptAccepted>> {
        let send = send.clone();
        self.read(move |db, _| receipt(db, &send)).await
    }

    pub async fn accept_contact(&self, send: ContactSend) -> Result<PromptAccepted> {
        Ok(self.accept_for_delivery(send).await?.0)
    }

    pub(crate) async fn accept_for_delivery(
        &self,
        send: ContactSend,
    ) -> Result<(PromptAccepted, Option<a2a::InboxMessage>)> {
        let changed = self.contact_signal.clone();
        self.write(move |conn, _| {
            let tx = conn.transaction()?;
            if let Some(accepted) = receipt(&tx, &send)? {
                return Ok((accepted, None));
            }
            let read = |id: &SessionId| -> Result<(SessionHeader, bool)> {
                let (body, archived): (Vec<u8>, bool) = tx.query_row(
                    "SELECT header,archived FROM sessions WHERE id=?1",
                    [id.as_str()],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )?;
                Ok((serde_json::from_slice(&body)?, archived))
            };
            let (sender, sender_archived) = read(&send.sender)?;
            ensure!(!sender_archived, "A2A sender is archived");
            let (target, archived) = read(&send.target)?;
            let now = a2a::now_ms();
            let pending = tx.query_row(
                "SELECT COUNT(*) FROM a2a_inbox WHERE target=? AND consumed=0",
                [send.target.as_str()],
                |r| r.get::<_, usize>(0),
            )?;
            expire(&tx, now, ContactUpdate::Expire(now))?;
            let mut state = flags(&tx, &send.target)?;
            state.rounds = select(
                &tx,
                "SELECT * FROM a2a_rounds INDEXED BY a2a_pair WHERE outcome IS NULL AND requester=?1 AND responder=?2
                 UNION ALL
                 SELECT * FROM a2a_rounds INDEXED BY a2a_pair WHERE outcome IS NULL AND requester=?2 AND responder=?1
                 ORDER BY seq",
                params![send.sender.as_str(), send.target.as_str()],
                rows::round,
            )?;
            let existing = state.rounds.len();
            let accepted = state.accept_new(send, &sender, &target, archived, pending, now)?;
            for (i, r) in state.rounds.iter().enumerate() {
                if i >= existing {
                    insert_round(&tx, r)?;
                } else if r.outcome.is_some() {
                    tx.execute(
                        "UPDATE a2a_rounds SET outcome=? WHERE round_id=?",
                        params![r.outcome, r.id],
                    )?;
                }
            }
            // Expired rounds were already settled before loading the pair.
            let [message]: [a2a::InboxMessage; 1] = state.inbox.try_into()
                .map_err(|_| anyhow::anyhow!("expected a single new A2A delivery"))?;
            insert_message(&tx, &message)?;
            commit(tx, &changed, true)?;
            Ok((accepted, Some(message)))
        })
        .await
    }

    pub async fn update_contacts(&self, change: ContactUpdate) -> Result<()> {
        let changed = self.contact_signal.clone();
        self.write(move |conn, _| {
            let tx = conn.transaction()?;
            let wake = update(&tx, change)?;
            commit(tx, &changed, wake)
        })
        .await
    }
}
