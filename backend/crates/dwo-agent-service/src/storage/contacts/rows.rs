use anyhow::{Context, Result, bail, ensure};
use rusqlite::{Connection, Params, Row, params};

use super::parts;
use crate::a2a::{ContactRound, ContactState, InboxMessage, LastAnswer};
use crate::{
    EndpointId, MessageId, PromptAccepted, SessionId, SessionRelay, SessionRelayKind, TurnId,
};

pub(super) fn select<T>(
    db: &Connection,
    sql: &str,
    args: impl Params,
    mut decode: impl FnMut(&Row<'_>) -> Result<T>,
) -> Result<Vec<T>> {
    let mut stmt = db.prepare_cached(sql)?;
    let mut rows = stmt.query(args)?;
    let mut result = Vec::new();
    while let Some(row) = rows.next()? {
        result.push(decode(row)?);
    }
    Ok(result)
}

pub(super) fn session(row: &Row<'_>, key: &str) -> Result<SessionId> {
    SessionId::parse(row.get::<_, String>(key)?).map_err(anyhow::Error::msg)
}

fn optional_session(row: &Row<'_>, key: &str) -> Result<Option<SessionId>> {
    row.get::<_, Option<String>>(key)?
        .map(SessionId::parse)
        .transpose()
        .map_err(anyhow::Error::msg)
}

pub(super) fn turn(row: &Row<'_>, key: &str) -> Result<TurnId> {
    TurnId::parse(row.get::<_, String>(key)?).map_err(anyhow::Error::msg)
}

pub(super) fn round(row: &Row<'_>) -> Result<ContactRound> {
    Ok(ContactRound {
        id: row.get("round_id")?,
        requester: session(row, "requester")?,
        responder: session(row, "responder")?,
        turn_id: turn(row, "turn_id")?,
        deadline_ms: row.get("deadline_ms")?,
        outcome: row.get("outcome")?,
        stop_hook_reminded: row.get("stop_hook_reminded")?,
    })
}

pub(super) fn insert_round(db: &Connection, r: &ContactRound) -> Result<()> {
    db.execute("INSERT INTO a2a_rounds(round_id,requester,responder,turn_id,deadline_ms,outcome,stop_hook_reminded)
                VALUES(?,?,?,?,?,?,?)", params![r.id,r.requester.as_str(),r.responder.as_str(),r.turn_id.as_str(),
                r.deadline_ms,r.outcome,r.stop_hook_reminded])?;
    Ok(())
}

pub(super) fn insert_message(db: &Connection, m: &InboxMessage) -> Result<()> {
    let relay = &m.relay;
    let kind = match relay.kind {
        SessionRelayKind::Prompt => "prompt",
        SessionRelayKind::Result => "result",
        SessionRelayKind::SystemStatus => "system_status",
    };
    let held = m
        .blocked
        .as_deref()
        .is_some_and(|s| s.starts_with("undeliverable:") || s.starts_with("held_after_turn:"));
    let seq = db.prepare_cached(
        "INSERT INTO a2a_inbox(send_id,round_id,sender,target,target_parent_session_id,origin,request_fingerprint,
         receipt_message_id,receipt_turn_id,receipt_before_step,delivery_turn,explicit_resume,relay_kind,
         relay_session_id,relay_title,relay_status,relay_about_session_id,relay_model,relay_reasoning,
         consumed,blocked,last_notice,next_attempt_ms) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)")?
        .insert(params![m.send_id, m.round_id, m.sender.as_str(), m.target.as_str(),
            m.target_parent_session_id.as_ref().map(SessionId::as_str),m.origin.to_string(),m.request_fingerprint,
            m.receipt.message_id.to_string(),m.receipt.turn_id.as_str(),m.receipt.before_step,m.delivery_turn.as_str(),
            m.explicit_resume,kind,relay.session_id.as_str(),relay.title,relay.status,
            relay.about_session_id.as_ref().map(SessionId::as_str),relay.model,relay.reasoning,
            m.consumed,m.blocked,m.last_notice,(!m.consumed && !held).then_some(0)])?;
    parts::insert(db, seq, &m.content)
}

pub(super) fn receipt(row: &Row<'_>) -> Result<crate::a2a::ContactReceipt> {
    let kind = match row.get_ref("relay_kind")?.as_str()? {
        "prompt" => SessionRelayKind::Prompt,
        "result" => SessionRelayKind::Result,
        "system_status" => SessionRelayKind::SystemStatus,
        other => bail!("unknown A2A relay kind {other}"),
    };
    Ok(crate::a2a::ContactReceipt {
        round_id: row.get("round_id")?,
        relay_kind: kind,
        receipt: PromptAccepted {
            message_id: MessageId::parse(row.get::<_, String>("receipt_message_id")?)
                .map_err(anyhow::Error::msg)?,
            turn_id: turn(row, "receipt_turn_id")?,
            before_step: row.get("receipt_before_step")?,
        },
        request_fingerprint: row.get("request_fingerprint")?,
        sender: session(row, "sender")?,
        target: session(row, "target")?,
        target_parent_session_id: optional_session(row, "target_parent_session_id")?,
    })
}

pub(super) fn message(db: &Connection, row: &Row<'_>) -> Result<InboxMessage> {
    let info = receipt(row)?;
    Ok(InboxMessage {
        send_id: row.get("send_id")?,
        sender: info.sender,
        target: info.target,
        target_parent_session_id: info.target_parent_session_id,
        request_fingerprint: info.request_fingerprint,
        origin: EndpointId::parse(row.get::<_, String>("origin")?).map_err(anyhow::Error::msg)?,
        content: parts::read(db, row.get("seq")?)?,
        relay: SessionRelay {
            session_id: session(row, "relay_session_id")?,
            title: row.get("relay_title")?,
            kind: info.relay_kind,
            status: row.get("relay_status")?,
            about_session_id: optional_session(row, "relay_about_session_id")?,
            model: row.get("relay_model")?,
            reasoning: row.get("relay_reasoning")?,
        },
        receipt: info.receipt,
        delivery_turn: turn(row, "delivery_turn")?,
        round_id: info.round_id,
        consumed: row.get("consumed")?,
        blocked: row.get("blocked")?,
        last_notice: row.get("last_notice")?,
        explicit_resume: row.get("explicit_resume")?,
    })
}

pub(super) fn session_flags(state: &mut ContactState, row: &Row<'_>) -> Result<()> {
    let id = session(row, "session_id")?;
    if row.get("stopped")? {
        state.stopped.insert(id.clone());
    }
    if let Some(start) = row.get("wake_window_start_ms")? {
        state.wakes.insert(id, (start, row.get("wake_count")?));
    }
    Ok(())
}

pub(super) fn answer(state: &mut ContactState, row: &Row<'_>) -> Result<()> {
    state.last_answers.insert(
        session(row, "session_id")?,
        LastAnswer {
            turn_id: turn(row, "turn_id")?,
            text: row.get("answer")?,
        },
    );
    Ok(())
}

fn metadata(db: &Connection) -> Result<ContactState> {
    let mut state = ContactState {
        rounds: select(db, "SELECT * FROM a2a_rounds ORDER BY seq", [], round)?,
        ..Default::default()
    };
    select(db, "SELECT * FROM a2a_session_state", [], |r| {
        session_flags(&mut state, r)
    })?;
    select(db, "SELECT * FROM a2a_last_answers", [], |r| {
        answer(&mut state, r)
    })?;
    Ok(state)
}

fn legacy(db: &Connection) -> Result<Option<ContactState>> {
    let mut statement = db.prepare("SELECT body FROM a2a_state WHERE id=1")?;
    let mut rows = statement.query([])?;
    let Some(row) = rows.next()? else {
        return Ok(None);
    };
    let body = row.get_ref(0)?.as_blob()?;
    Ok(Some(
        serde_json::from_slice(body).context("decode legacy A2A state")?,
    ))
}

// Compare messages one at a time so migration never builds a second full media snapshot.
fn verify(db: &Connection, mut source: ContactState) -> Result<()> {
    let mut statement = db.prepare("SELECT * FROM a2a_inbox ORDER BY seq")?;
    let mut rows = statement.query([])?;
    for expected in source.inbox.drain(..) {
        let row = rows.next()?.context("missing migrated A2A message")?;
        ensure!(
            message(db, row)? == expected,
            "migrated A2A message mismatch"
        );
    }
    ensure!(rows.next()?.is_none(), "unexpected migrated A2A message");
    ensure!(metadata(db)? == source, "A2A migration metadata mismatch");
    Ok(())
}

pub(crate) fn migrate(db: &rusqlite::Transaction<'_>) -> Result<()> {
    db.execute_batch(include_str!("schema.sql"))?;
    if !db.table_exists(None, "a2a_state")? {
        return Ok(());
    }
    if let Some(state) = legacy(db)? {
        for r in &state.rounds {
            insert_round(db, r)?;
        }
        for m in &state.inbox {
            insert_message(db, m)?;
        }
        for id in &state.stopped {
            db.execute(
                "INSERT INTO a2a_session_state(session_id,stopped) VALUES(?,1)",
                [id.as_str()],
            )?;
        }
        for (id, (start, count)) in &state.wakes {
            db.execute("INSERT INTO a2a_session_state(session_id,wake_window_start_ms,wake_count) VALUES(?,?,?)
                ON CONFLICT(session_id) DO UPDATE SET wake_window_start_ms=excluded.wake_window_start_ms,wake_count=excluded.wake_count",
                params![id.as_str(),start,count])?;
        }
        for (id, a) in &state.last_answers {
            db.execute(
                "INSERT INTO a2a_last_answers(session_id,turn_id,answer) VALUES(?,?,?)",
                params![id.as_str(), a.turn_id.as_str(), a.text],
            )?;
        }
        verify(db, state)?;
    }
    db.execute_batch("DROP TABLE a2a_state;")?;
    Ok(())
}

pub(super) fn inspect(db: &Connection) -> Result<ContactState> {
    if !db.table_exists(None, "a2a_inbox")? {
        return Ok(legacy(db)?.unwrap_or_default());
    }
    let mut state = metadata(db)?;
    state.inbox = select(db, "SELECT * FROM a2a_inbox ORDER BY seq", [], |r| {
        message(db, r)
    })?;
    Ok(state)
}
