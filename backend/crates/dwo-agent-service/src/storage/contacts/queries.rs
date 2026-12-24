use anyhow::Result;
use rusqlite::params;

use super::{SqliteSessionRepository, flags, rows, select};
use crate::SessionId;
use crate::a2a::{ContactState, InboxMessage};

pub(crate) enum Delivery {
    Missing,
    Archived,
    Stopped,
    Ready(Box<InboxMessage>),
}

impl SqliteSessionRepository {
    pub(crate) async fn contact_metadata(
        &self,
        send_id: &str,
    ) -> Result<Option<crate::a2a::ContactReceipt>> {
        let send_id = send_id.to_owned();
        self.read(move |db, _| {
            Ok(select(
                db,
                "SELECT sender,target,target_parent_session_id,request_fingerprint,
                        receipt_message_id,receipt_turn_id,receipt_before_step,round_id,relay_kind
                 FROM a2a_inbox WHERE send_id=?",
                [send_id],
                rows::receipt,
            )?
            .pop())
        })
        .await
    }

    /// Pending inbox plus the prompts needed to render this session's open rounds.
    /// A consumed prompt still supplies the text of a pending reply.
    pub(crate) async fn session_contacts(&self, id: &SessionId) -> Result<ContactState> {
        let id = id.clone();
        self.read(move |db, _| {
            let mut state = flags(db, &id)?;
            // Split both directions so SQLite seeks into the two partial indexes
            // even on databases without planner statistics.
            state.rounds = select(
                db,
                "SELECT * FROM a2a_rounds WHERE requester=?1 AND outcome IS NULL
                 UNION ALL
                 SELECT * FROM a2a_rounds WHERE responder=?1 AND outcome IS NULL
                 ORDER BY seq",
                [id.as_str()],
                rows::round,
            )?;
            state.inbox = select(
                db,
                "SELECT * FROM a2a_inbox WHERE seq IN (
                    SELECT seq FROM a2a_inbox WHERE target=?1 AND consumed=0
                    UNION
                    SELECT seq FROM a2a_inbox WHERE relay_kind='prompt' AND round_id IN (
                        SELECT round_id FROM a2a_rounds WHERE requester=?1 AND outcome IS NULL
                        UNION ALL
                        SELECT round_id FROM a2a_rounds WHERE responder=?1 AND outcome IS NULL
                    )
                ) ORDER BY seq",
                [id.as_str()],
                |r| rows::message(db, r),
            )?;
            state.stopped.extend(select(
                db,
                "SELECT s.session_id FROM a2a_rounds r
                 JOIN a2a_session_state s ON s.session_id=r.responder
                 WHERE r.requester=? AND r.outcome IS NULL AND s.stopped=1",
                [id.as_str()],
                |r| rows::session(r, "session_id"),
            )?);
            Ok(state)
        })
        .await
    }

    pub(crate) async fn round_contacts(
        &self,
        ids: &[String],
        include_reply: bool,
    ) -> Result<ContactState> {
        if ids.is_empty() {
            return Ok(ContactState::default());
        }
        let ids = ids.to_vec();
        self.read(move |db, _| {
            let mut state = ContactState::default();
            for id in ids {
                state.rounds.extend(select(
                    db,
                    "SELECT * FROM a2a_rounds WHERE round_id=?",
                    [&id],
                    rows::round,
                )?);
                if include_reply {
                    state.inbox.extend(select(
                        db,
                        "SELECT * FROM a2a_inbox WHERE round_id=?
                        AND relay_kind IN ('result','system_status') ORDER BY seq DESC LIMIT 1",
                        [&id],
                        |r| rows::message(db, r),
                    )?);
                }
            }
            Ok(state)
        })
        .await
    }

    pub(crate) async fn is_stopped(&self, id: &SessionId) -> Result<bool> {
        let id = id.clone();
        self.read(move |db, _| {
            Ok(db.query_row(
                "SELECT EXISTS(SELECT 1 FROM a2a_session_state WHERE session_id=? AND stopped=1)",
                [id.as_str()],
                |r| r.get(0),
            )?)
        })
        .await
    }

    pub(crate) async fn delivery_state(
        &self,
        id: &SessionId,
        send_id: &str,
    ) -> Result<Option<ContactState>> {
        let id = id.clone();
        let send_id = send_id.to_owned();
        self.read(move |db, _| {
            let pending: bool = db.query_row(
                "SELECT EXISTS(SELECT 1 FROM a2a_inbox WHERE target=? AND send_id=?
                AND consumed=0 AND next_attempt_ms IS NOT NULL)",
                params![id.as_str(), send_id],
                |r| r.get(0),
            )?;
            if !pending {
                return Ok(None);
            }
            let state = flags(db, &id)?;
            Ok((!state.stopped.contains(&id)).then_some(state))
        })
        .await
    }

    pub(crate) async fn unreminded_contacts(
        &self,
        id: &SessionId,
    ) -> Result<Vec<(String, SessionId)>> {
        let id = id.clone();
        self.read(move |db, _| {
            select(
                db,
                "SELECT r.round_id,r.requester FROM a2a_rounds r WHERE r.responder=?1
            AND r.outcome IS NULL AND r.stop_hook_reminded=0 AND EXISTS(
                SELECT 1 FROM a2a_inbox m WHERE m.round_id=r.round_id AND m.target=?1
                AND m.relay_kind='prompt' AND m.consumed=1) ORDER BY r.seq",
                [id.as_str()],
                |r| Ok((r.get("round_id")?, rows::session(r, "requester")?)),
            )
        })
        .await
    }

    pub(crate) async fn expired_responders(&self, now: u64) -> Result<Vec<SessionId>> {
        self.read(move |db, _| {
            select(
                db,
                "SELECT DISTINCT responder FROM a2a_rounds INDEXED BY a2a_deadline
                 WHERE outcome IS NULL AND deadline_ms<=?",
                [now],
                |r| rows::session(r, "responder"),
            )
        })
        .await
    }

    pub(crate) async fn due_contacts(&self, now: u64) -> Result<Vec<(String, SessionId)>> {
        self.read(move |db, _| {
            select(
                db,
                "SELECT send_id,target FROM a2a_inbox
            WHERE next_attempt_ms<=? ORDER BY next_attempt_ms,seq LIMIT 32",
                [now],
                |r| Ok((r.get("send_id")?, rows::session(r, "target")?)),
            )
        })
        .await
    }

    /// Recheck after taking the target lock. A synchronous send or another pump
    /// may already have consumed or bound the message since the batch query.
    pub(crate) async fn due_delivery(&self, send_id: &str, now: u64) -> Result<Option<Delivery>> {
        let send_id = send_id.to_owned();
        self.read(move |db, _| {
            Ok(select(
                db,
                "SELECT m.*,s.archived,COALESCE(f.stopped,0) AS stopped
            FROM a2a_inbox m LEFT JOIN sessions s ON s.id=m.target
            LEFT JOIN a2a_session_state f ON f.session_id=m.target
            WHERE m.send_id=? AND m.next_attempt_ms<=?",
                params![send_id, now],
                |r| {
                    Ok(match r.get::<_, Option<bool>>("archived")? {
                        None => Delivery::Missing,
                        Some(true) => Delivery::Archived,
                        Some(false) if r.get("stopped")? => Delivery::Stopped,
                        Some(false) => Delivery::Ready(Box::new(rows::message(db, r)?)),
                    })
                },
            )?
            .pop())
        })
        .await
    }

    // Only the scheduler calls this, before computing its next sleep.
    pub(crate) async fn defer_delivery(
        &self,
        send_id: &str,
        now: u64,
        retry: Option<u64>,
        reason: Option<String>,
    ) -> Result<()> {
        let send_id = send_id.to_owned();
        self.write(move |db, _| {
            db.execute(
                "UPDATE a2a_inbox SET next_attempt_ms=?,blocked=COALESCE(?,blocked)
                 WHERE send_id=? AND next_attempt_ms<=?",
                params![retry, reason, send_id, now],
            )?;
            Ok(())
        })
        .await
    }

    pub(crate) async fn needs_notice(&self, send_id: &str, reason: &str) -> Result<bool> {
        let send_id = send_id.to_owned();
        let reason = reason.to_owned();
        self.read(move |db, _| {
            Ok(db.query_row(
                "SELECT EXISTS(SELECT 1 FROM a2a_inbox
            WHERE send_id=? AND consumed=0 AND last_notice IS NOT ?)",
                params![send_id, reason],
                |r| r.get(0),
            )?)
        })
        .await
    }

    pub(crate) async fn next_contact_deadline(&self) -> Result<Option<u64>> {
        self.read(|db, _| {
            Ok(db.query_row(
                "SELECT MIN(due) FROM (
            SELECT MIN(deadline_ms) AS due FROM a2a_rounds WHERE outcome IS NULL
            UNION ALL
            SELECT MIN(next_attempt_ms) FROM a2a_inbox WHERE next_attempt_ms IS NOT NULL
        )",
                [],
                |r| r.get(0),
            )?)
        })
        .await
    }
}
