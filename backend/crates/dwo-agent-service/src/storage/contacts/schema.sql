-- Keep receipts and audit rows even when one of the sessions is deleted.
CREATE TABLE IF NOT EXISTS a2a_rounds (
    seq                 INTEGER PRIMARY KEY,
    round_id            TEXT NOT NULL UNIQUE,
    requester           TEXT NOT NULL,
    responder           TEXT NOT NULL,
    turn_id             TEXT NOT NULL,
    deadline_ms         INTEGER NOT NULL,
    outcome             TEXT,
    stop_hook_reminded  INTEGER NOT NULL DEFAULT 0 CHECK (stop_hook_reminded IN (0,1))
);
CREATE INDEX IF NOT EXISTS a2a_deadline ON a2a_rounds(deadline_ms, seq) WHERE outcome IS NULL;
CREATE INDEX IF NOT EXISTS a2a_outbound ON a2a_rounds(requester, seq) WHERE outcome IS NULL;
CREATE INDEX IF NOT EXISTS a2a_inbound ON a2a_rounds(responder, turn_id, seq) WHERE outcome IS NULL;
CREATE INDEX IF NOT EXISTS a2a_pair ON a2a_rounds(requester, responder, seq) WHERE outcome IS NULL;

-- Rebinding changes delivery_turn, never the receipt returned for a retry.
CREATE TABLE IF NOT EXISTS a2a_inbox (
    seq                      INTEGER PRIMARY KEY,
    send_id                  TEXT NOT NULL UNIQUE,
    round_id                 TEXT NOT NULL REFERENCES a2a_rounds(round_id),
    sender                   TEXT NOT NULL,
    target                   TEXT NOT NULL,
    target_parent_session_id TEXT,
    origin                   TEXT NOT NULL,
    request_fingerprint      TEXT,
    receipt_message_id       TEXT NOT NULL,
    receipt_turn_id          TEXT NOT NULL,
    receipt_before_step      INTEGER,
    delivery_turn            TEXT NOT NULL,
    explicit_resume          INTEGER NOT NULL DEFAULT 0 CHECK (explicit_resume IN (0,1)),
    relay_kind               TEXT NOT NULL CHECK (relay_kind IN ('prompt','result','system_status')),
    relay_session_id         TEXT NOT NULL,
    relay_title              TEXT,
    relay_status             TEXT,
    relay_about_session_id   TEXT,
    relay_model              TEXT,
    relay_reasoning          TEXT,
    consumed                 INTEGER NOT NULL DEFAULT 0 CHECK (consumed IN (0,1)),
    blocked                  TEXT,
    last_notice              TEXT,
    retry_delay_ms           INTEGER NOT NULL DEFAULT 0 CHECK (retry_delay_ms BETWEEN 0 AND 60000),
    -- NULL = unscheduled, 0 = ready, otherwise the next retry time in Unix ms.
    next_attempt_ms          INTEGER CHECK (next_attempt_ms IS NULL OR
                                            (next_attempt_ms >= 0 AND consumed = 0))
);
CREATE INDEX IF NOT EXISTS a2a_target_pending ON a2a_inbox(target, seq) WHERE consumed = 0;
CREATE INDEX IF NOT EXISTS a2a_ready ON a2a_inbox(next_attempt_ms, seq) WHERE next_attempt_ms IS NOT NULL;
CREATE INDEX IF NOT EXISTS a2a_round_messages ON a2a_inbox(round_id, seq);
CREATE INDEX IF NOT EXISTS a2a_prompt_binding ON a2a_inbox(receipt_message_id, target);

-- State updates never rewrite payloads. Preserve the original block order.
CREATE TABLE IF NOT EXISTS a2a_message_parts (
    inbox_seq       INTEGER NOT NULL REFERENCES a2a_inbox(seq),
    part_no         INTEGER NOT NULL CHECK (part_no >= 0),
    kind            TEXT NOT NULL CHECK (kind IN
                    ('text','image','audio','resource_text','resource_blob','resource_link')),
    text_value      TEXT,
    media_data      TEXT,
    mime_type       TEXT,
    uri             TEXT,
    link_name       TEXT,
    link_title      TEXT,
    link_description TEXT,
    link_size       INTEGER,
    -- Only the extensible, protocol-defined metadata uses serde.
    annotations     BLOB,
    block_meta      BLOB,
    resource_meta   BLOB,
    PRIMARY KEY (inbox_seq, part_no)
) WITHOUT ROWID;

-- Missing rows have neither a stop flag nor a wake budget window.
CREATE TABLE IF NOT EXISTS a2a_session_state (
    session_id            TEXT PRIMARY KEY NOT NULL,
    stopped               INTEGER NOT NULL DEFAULT 0 CHECK (stopped IN (0,1)),
    wake_window_start_ms  INTEGER,
    wake_count            INTEGER NOT NULL DEFAULT 0 CHECK (wake_count >= 0)
) WITHOUT ROWID;

CREATE TABLE IF NOT EXISTS a2a_last_answers (
    session_id TEXT PRIMARY KEY NOT NULL,
    turn_id    TEXT NOT NULL,
    answer     TEXT NOT NULL
);
