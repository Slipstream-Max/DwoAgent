use std::collections::BTreeMap;
use std::fmt;
use std::io::{self, Read, Write};
use std::sync::Mutex;

use anyhow::{Context, Result};
use dwo_context::{ContextMessage, MessageStore};
use rusqlite::{Connection, Transaction, params};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};

use crate::SessionId;

const CHUNK_BYTES: usize = 64 * 1024;
const CHUNK_CODEC_RAW: i64 = 0;
pub(super) const CHUNK_CODEC_DEFLATE: i64 = 1;
const TREE_CODEC_DEFLATE: i64 = 1;
const TREE_CODEC_CHECKED_RAW: i64 = 2;
/// Below this size the zlib header and trailer outweigh any saving.
const CHUNK_COMPRESS_MIN_BYTES: usize = 512;
const TREE_COMPRESS_MIN_BYTES: usize = 512;

/// zlib compresses the stored text to roughly a third on real transcripts.
/// A chunk hash is always taken over the uncompressed bytes, so deduplication
/// keeps working across rows written before and after this codec existed.
fn encode_chunk(bytes: &[u8]) -> (Vec<u8>, i64) {
    if bytes.len() < CHUNK_COMPRESS_MIN_BYTES {
        return (bytes.to_vec(), CHUNK_CODEC_RAW);
    }
    let mut encoder = flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::new(6));
    if encoder.write_all(bytes).is_err() {
        return (bytes.to_vec(), CHUNK_CODEC_RAW);
    }
    match encoder.finish() {
        Ok(compressed) if compressed.len() + 16 < bytes.len() => (compressed, CHUNK_CODEC_DEFLATE),
        _ => (bytes.to_vec(), CHUNK_CODEC_RAW),
    }
}

fn store_chunk(tx: &Transaction<'_>, bytes: &[u8]) -> Result<i64> {
    let hash = Sha256::digest(bytes);
    let (body, codec) = encode_chunk(bytes);
    tx.execute(
        "INSERT OR IGNORE INTO chunks(hash,body,codec) VALUES(?1,?2,?3)",
        params![&hash[..], body, codec],
    )?;
    Ok(
        tx.query_row("SELECT id FROM chunks WHERE hash=?1", [&hash[..]], |row| {
            row.get(0)
        })?,
    )
}

fn read_chunk(row: &rusqlite::Row<'_>) -> Result<Vec<u8>> {
    let codec: i64 = row.get(1)?;
    if codec == CHUNK_CODEC_DEFLATE {
        let mut bytes = Vec::new();
        flate2::read::ZlibDecoder::new(row.get_ref(0)?.as_blob()?).read_to_end(&mut bytes)?;
        Ok(bytes)
    } else {
        Ok(row.get_ref(0)?.as_blob()?.to_vec())
    }
}

fn encode_tree(tree: Vec<u8>) -> (Vec<u8>, i64) {
    if tree.len() < TREE_COMPRESS_MIN_BYTES {
        return (tree, TREE_CODEC_CHECKED_RAW);
    }
    let mut encoder = flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::new(6));
    if encoder.write_all(&tree).is_err() {
        return (tree, TREE_CODEC_CHECKED_RAW);
    }
    match encoder.finish() {
        Ok(compressed) if compressed.len() + 16 < tree.len() => (compressed, TREE_CODEC_DEFLATE),
        _ => (tree, TREE_CODEC_CHECKED_RAW),
    }
}

fn decode_tree(tree: &[u8], codec: i64) -> Result<Vec<u8>> {
    if codec != TREE_CODEC_DEFLATE {
        return Ok(tree.to_vec());
    }
    let mut decoded = Vec::new();
    flate2::read::ZlibDecoder::new(tree).read_to_end(&mut decoded)?;
    Ok(decoded)
}

// A tagged tree makes content references unambiguous even when user JSON has
// arbitrary keys. Large strings share chunks across history, native items,
// prompts and summaries; small metadata remains local to its document.
#[derive(Serialize, Deserialize)]
enum Node {
    Null,
    Bool(bool),
    Number(serde_json::Number),
    Text(String),
    Chunks(Vec<i64>),
    Bytes(Vec<i64>),
    Array(Vec<Node>),
    Object(BTreeMap<String, Node>),
}

fn store_node(tx: &Transaction<'_>, value: Value, chunks: &mut Vec<i64>) -> Result<Node> {
    Ok(match value {
        Value::Null => Node::Null,
        Value::Bool(value) => Node::Bool(value),
        Value::Number(value) => Node::Number(value),
        Value::String(value) if value.len() < 256 => Node::Text(value),
        Value::String(value) => {
            let mut ids = Vec::new();
            for bytes in value.as_bytes().chunks(CHUNK_BYTES) {
                let id = store_chunk(tx, bytes)?;
                ids.push(id);
                chunks.push(id);
            }
            Node::Chunks(ids)
        }
        Value::Array(values)
            if values.len() >= 256
                && values
                    .iter()
                    .all(|value| value.as_u64().is_some_and(|n| n <= 255)) =>
        {
            let bytes: Vec<u8> = values
                .into_iter()
                .map(|value| value.as_u64().unwrap() as u8)
                .collect();
            let mut ids = Vec::new();
            for bytes in bytes.chunks(CHUNK_BYTES) {
                let id = store_chunk(tx, bytes)?;
                ids.push(id);
                chunks.push(id);
            }
            Node::Bytes(ids)
        }
        Value::Array(values) => Node::Array(
            values
                .into_iter()
                .map(|value| store_node(tx, value, chunks))
                .collect::<Result<_>>()?,
        ),
        Value::Object(values) => Node::Object(
            values
                .into_iter()
                .map(|(key, value)| Ok((key, store_node(tx, value, chunks)?)))
                .collect::<Result<_>>()?,
        ),
    })
}

fn load_node(conn: &Connection, node: Node) -> Result<Value> {
    Ok(match node {
        Node::Null => Value::Null,
        Node::Bool(value) => Value::Bool(value),
        Node::Number(value) => Value::Number(value),
        Node::Text(value) => Value::String(value),
        Node::Chunks(ids) => {
            let mut bytes = Vec::new();
            let mut stmt = conn.prepare_cached("SELECT body,codec FROM chunks WHERE id=?1")?;
            for id in ids {
                let mut rows = stmt.query([id])?;
                let row = rows.next()?.context("missing content chunk")?;
                bytes.extend_from_slice(&read_chunk(row)?);
            }
            Value::String(String::from_utf8(bytes).context("invalid stored UTF-8")?)
        }
        Node::Bytes(ids) => {
            let mut values = Vec::new();
            let mut stmt = conn.prepare_cached("SELECT body,codec FROM chunks WHERE id=?1")?;
            for id in ids {
                let mut rows = stmt.query([id])?;
                let row = rows.next()?.context("missing binary chunk")?;
                values.extend(read_chunk(row)?.into_iter().map(Value::from));
            }
            Value::Array(values)
        }
        Node::Array(values) => Value::Array(
            values
                .into_iter()
                .map(|value| load_node(conn, value))
                .collect::<Result<_>>()?,
        ),
        Node::Object(values) => Value::Object(
            values
                .into_iter()
                .map(|(key, value)| Ok((key, load_node(conn, value)?)))
                .collect::<Result<_>>()?,
        ),
    })
}

pub(super) fn store_document(tx: &Transaction<'_>, value: Value) -> Result<i64> {
    let mut chunks = Vec::new();
    let tree = serde_json::to_vec(&store_node(tx, value, &mut chunks)?)?;
    let hash = Sha256::digest(&tree);
    let (stored_tree, codec) = encode_tree(tree);
    tx.execute(
        "INSERT OR IGNORE INTO documents(hash,tree,tree_codec) VALUES(?1,?2,?3)",
        params![&hash[..], stored_tree, codec],
    )?;
    let id = tx.query_row(
        "SELECT id FROM documents WHERE hash=?1",
        [&hash[..]],
        |row| row.get(0),
    )?;
    for chunk in chunks {
        tx.execute(
            "INSERT OR IGNORE INTO document_chunks(document,chunk) VALUES(?1,?2)",
            params![id, chunk],
        )?;
    }
    Ok(id)
}

pub(super) fn load_document<T: serde::de::DeserializeOwned>(
    conn: &Connection,
    id: i64,
) -> Result<T> {
    Ok(serde_json::from_value(load_document_value(conn, id)?)?)
}

fn load_document_value(conn: &Connection, id: i64) -> Result<Value> {
    let (tree, codec): (Vec<u8>, i64) = conn.query_row(
        "SELECT tree,tree_codec FROM documents WHERE id=?1",
        [id],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )?;
    let tree = decode_tree(&tree, codec)?;
    load_node(conn, serde_json::from_slice(&tree)?)
}

/// Project a durable event without resolving unrelated chunk references (large
/// attachments, command output, reasoning, diffs). Used for unindexed turns
/// and those whose short transcript cut off the end of an assistant message.
pub(super) fn load_artifact_fields(
    conn: &Connection,
    tree: &[u8],
    codec: i64,
) -> Result<Option<Value>> {
    let Node::Object(mut event) = serde_json::from_slice(&decode_tree(tree, codec)?)? else {
        return Ok(None);
    };
    let Some(Node::Object(mut payload)) = event.remove("payload") else {
        return Ok(None);
    };
    let Some(Node::Text(kind)) = payload.get("kind") else {
        return Ok(None);
    };
    let field = match kind.as_str() {
        "file_changed" => "changes",
        "assistant_completed" | "assistant_interrupted" => "content",
        _ => return Ok(None),
    };
    payload.retain(|key, _| key == "kind" || key == field);
    Ok(Some(load_node(conn, Node::Object(payload))?))
}

pub(super) fn own_document(tx: &Transaction<'_>, session: &SessionId, document: i64) -> Result<()> {
    tx.execute(
        "INSERT OR IGNORE INTO session_documents(session,document) VALUES(?1,?2)",
        params![session.as_str(), document],
    )?;
    Ok(())
}

/// Retire only the documents this write actually displaced.
///
/// The previous version rescanned the whole session history on every commit
/// (`document NOT IN (SELECT ... FROM events WHERE session=?)`), which costs
/// hundreds of milliseconds to seconds on long conversations — and it ran on
/// every header write, including a plain reasoning/title change.
///
/// Bodies are only deleted when the session itself is deleted, so this is
/// pure bookkeeping: a missed candidate merely stays owned a little longer.
pub(super) fn release_documents(
    tx: &Transaction<'_>,
    id: &SessionId,
    documents: &[i64],
) -> Result<()> {
    for document in documents {
        // Still referenced by this session (header, context, a message slot or
        // an event)? Then it must keep its ownership link.
        let referenced: bool = tx.query_row(
            "SELECT EXISTS(
                SELECT 1 FROM context_entries WHERE session=?1 AND document=?2
                UNION ALL SELECT 1 FROM events WHERE session=?1 AND document=?2)",
            params![id.as_str(), document],
            |row| row.get(0),
        )?;
        if referenced {
            continue;
        }
        // Keep retired bodies reachable until their session is deleted: an older
        // immutable checkpoint may still hold lazy message references to them.
        tx.execute(
            "INSERT OR IGNORE INTO retired_documents(session,document) VALUES(?1,?2)",
            params![id.as_str(), document],
        )?;
        tx.execute(
            "DELETE FROM session_documents WHERE session=?1 AND document=?2",
            params![id.as_str(), document],
        )?;
    }
    Ok(())
}

pub(super) fn configure(conn: &Connection) -> Result<()> {
    conn.busy_timeout(std::time::Duration::from_secs(5))?;
    conn.execute_batch("PRAGMA foreign_keys=ON; PRAGMA cache_size=-128; PRAGMA mmap_size=0; PRAGMA temp_store=FILE;")?;
    conn.set_prepared_statement_cache_capacity(8);
    Ok(())
}

pub(super) struct SqliteMessageStore {
    pub(super) identity: String,
    pub(super) reader: Mutex<Connection>,
    #[cfg(test)]
    pub(super) reads: std::sync::atomic::AtomicU64,
}

impl fmt::Debug for SqliteMessageStore {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("SqliteMessageStore")
            .field("identity", &self.identity)
            .finish()
    }
}

impl MessageStore for SqliteMessageStore {
    fn identity(&self) -> &str {
        &self.identity
    }

    fn read(&self, id: i64) -> io::Result<ContextMessage> {
        #[cfg(test)]
        self.reads
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let mut reader = self
            .reader
            .lock()
            .map_err(|_| io::Error::other("database reader poisoned"))?;
        let transaction = reader.transaction().map_err(io::Error::other)?;
        load_document(&transaction, id).map_err(io::Error::other)
    }
}
