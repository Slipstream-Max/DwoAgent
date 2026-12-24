//! Minimal Feishu WebSocket `pbbp2` protobuf frame codec (proto2) and multi-part reassembly.

use std::collections::HashMap;
use std::time::{Duration, Instant};

use anyhow::{Result, bail, ensure};

use super::client::PAYLOAD_BYTES;

pub(super) const FRAME_METHOD_CONTROL: i32 = 0;
pub(super) const FRAME_METHOD_DATA: i32 = 1;

const MAX_FRAME_PARTS: usize = 64;
const MAX_PENDING_FRAMES: usize = 64;
const FRAGMENT_TTL: Duration = Duration::from_secs(30);

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct Header {
    pub key: String,
    pub value: String,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(super) struct Frame {
    pub seq_id: u64,
    pub log_id: u64,
    pub service: i32,
    pub method: i32,
    pub headers: Vec<Header>,
    pub payload_encoding: Option<String>,
    pub payload_type: Option<String>,
    pub payload: Option<Vec<u8>>,
    pub log_id_new: Option<String>,
}

impl Frame {
    pub(super) fn header(&self, key: &str) -> Option<&str> {
        self.headers
            .iter()
            .find(|h| h.key == key)
            .map(|h| h.value.as_str())
    }

    pub(super) fn header_usize(&self, key: &str) -> Option<usize> {
        self.header(key).and_then(|v| v.parse().ok())
    }
}

fn write_varint(out: &mut Vec<u8>, mut value: u64) {
    while value >= 0x80 {
        out.push(((value as u8) & 0x7f) | 0x80);
        value >>= 7;
    }
    out.push(value as u8);
}

fn write_tag(out: &mut Vec<u8>, field: u32, wire_type: u32) {
    write_varint(out, u64::from((field << 3) | wire_type));
}

fn write_bytes_field(out: &mut Vec<u8>, field: u32, bytes: &[u8]) {
    write_tag(out, field, 2);
    write_varint(out, bytes.len() as u64);
    out.extend_from_slice(bytes);
}

fn read_varint(input: &mut &[u8]) -> Result<u64> {
    let mut result: u64 = 0;
    let mut shift = 0u32;
    loop {
        let Some((&byte, rest)) = input.split_first() else {
            bail!("truncated protobuf varint");
        };
        *input = rest;
        ensure!(shift < 64, "protobuf varint overflow");
        result |= u64::from(byte & 0x7f) << shift;
        if byte & 0x80 == 0 {
            return Ok(result);
        }
        shift += 7;
    }
}

fn read_bytes<'a>(input: &mut &'a [u8]) -> Result<&'a [u8]> {
    let len = usize::try_from(read_varint(input)?)?;
    ensure!(
        input.len() >= len,
        "truncated protobuf length-delimited field"
    );
    let (slice, rest) = input.split_at(len);
    *input = rest;
    Ok(slice)
}

fn skip_field(wire_type: u64, input: &mut &[u8]) -> Result<()> {
    match wire_type {
        0 => {
            let _ = read_varint(input)?;
        }
        1 => {
            ensure!(input.len() >= 8, "truncated protobuf fixed64");
            *input = &input[8..];
        }
        2 => {
            let _ = read_bytes(input)?;
        }
        5 => {
            ensure!(input.len() >= 4, "truncated protobuf fixed32");
            *input = &input[4..];
        }
        other => bail!("unsupported protobuf wire type {other}"),
    }
    Ok(())
}

fn decode_header(mut bytes: &[u8]) -> Result<Header> {
    let mut key = String::new();
    let mut value = String::new();
    while !bytes.is_empty() {
        let tag = read_varint(&mut bytes)?;
        let field = tag >> 3;
        let wire = tag & 0x07;
        match (field, wire) {
            (1, 2) => key = std::str::from_utf8(read_bytes(&mut bytes)?)?.to_string(),
            (2, 2) => value = std::str::from_utf8(read_bytes(&mut bytes)?)?.to_string(),
            _ => skip_field(wire, &mut bytes)?,
        }
    }
    Ok(Header { key, value })
}

pub(super) fn encode_frame(frame: &Frame) -> Vec<u8> {
    let mut out = Vec::new();
    // Proto2 required fields (tags 1..4) are always emitted, even when 0.
    write_tag(&mut out, 1, 0);
    write_varint(&mut out, frame.seq_id);
    write_tag(&mut out, 2, 0);
    write_varint(&mut out, frame.log_id);
    write_tag(&mut out, 3, 0);
    write_varint(&mut out, i64::from(frame.service) as u64);
    write_tag(&mut out, 4, 0);
    write_varint(&mut out, i64::from(frame.method) as u64);

    for header in &frame.headers {
        let mut sub = Vec::new();
        write_bytes_field(&mut sub, 1, header.key.as_bytes());
        write_bytes_field(&mut sub, 2, header.value.as_bytes());
        write_bytes_field(&mut out, 5, &sub);
    }
    if let Some(encoding) = &frame.payload_encoding {
        write_bytes_field(&mut out, 6, encoding.as_bytes());
    }
    if let Some(payload_type) = &frame.payload_type {
        write_bytes_field(&mut out, 7, payload_type.as_bytes());
    }
    if let Some(payload) = &frame.payload {
        write_bytes_field(&mut out, 8, payload);
    }
    if let Some(log_id_new) = &frame.log_id_new {
        write_bytes_field(&mut out, 9, log_id_new.as_bytes());
    }
    out
}

pub(super) fn decode_frame(mut bytes: &[u8]) -> Result<Frame> {
    let mut frame = Frame::default();
    while !bytes.is_empty() {
        let tag = read_varint(&mut bytes)?;
        let field = tag >> 3;
        let wire = tag & 0x07;
        match (field, wire) {
            (1, 0) => frame.seq_id = read_varint(&mut bytes)?,
            (2, 0) => frame.log_id = read_varint(&mut bytes)?,
            (3, 0) => frame.service = read_varint(&mut bytes)? as i32,
            (4, 0) => frame.method = read_varint(&mut bytes)? as i32,
            (5, 2) => frame.headers.push(decode_header(read_bytes(&mut bytes)?)?),
            (6, 2) => {
                frame.payload_encoding =
                    Some(std::str::from_utf8(read_bytes(&mut bytes)?)?.to_string());
            }
            (7, 2) => {
                frame.payload_type =
                    Some(std::str::from_utf8(read_bytes(&mut bytes)?)?.to_string());
            }
            (8, 2) => frame.payload = Some(read_bytes(&mut bytes)?.to_vec()),
            (9, 2) => {
                frame.log_id_new = Some(std::str::from_utf8(read_bytes(&mut bytes)?)?.to_string());
            }
            _ => skip_field(wire, &mut bytes)?,
        }
    }
    Ok(frame)
}

pub(super) struct FramePackageBuffer {
    sum: usize,
    parts: Vec<Option<Vec<u8>>>,
    received: usize,
    bytes: usize,
    created_at: Instant,
}

impl FramePackageBuffer {
    fn new(sum: usize, now: Instant) -> Self {
        Self {
            sum,
            parts: vec![None; sum],
            received: 0,
            bytes: 0,
            created_at: now,
        }
    }

    fn insert_part(&mut self, seq: usize, payload: Vec<u8>) -> bool {
        if seq >= self.sum {
            return false;
        }
        let replaced_len = self.parts[seq].as_ref().map_or(0, Vec::len);
        let next_bytes = self
            .bytes
            .saturating_sub(replaced_len)
            .saturating_add(payload.len());
        if next_bytes > PAYLOAD_BYTES {
            return false;
        }
        if self.parts[seq].is_none() {
            self.received = self.received.saturating_add(1);
        }
        self.bytes = next_bytes;
        self.parts[seq] = Some(payload);
        true
    }

    fn is_complete(&self) -> bool {
        self.sum > 0 && self.received == self.sum && self.parts.iter().all(Option::is_some)
    }

    fn combine(self) -> Vec<u8> {
        let mut out = Vec::with_capacity(self.bytes);
        for part in self.parts.into_iter().flatten() {
            out.extend_from_slice(&part);
        }
        out
    }
}

pub(super) fn assemble_frame(
    buffers: &mut HashMap<String, FramePackageBuffer>,
    frame: Frame,
) -> Option<Frame> {
    assemble_frame_at(buffers, frame, Instant::now())
}

fn assemble_frame_at(
    buffers: &mut HashMap<String, FramePackageBuffer>,
    mut frame: Frame,
    now: Instant,
) -> Option<Frame> {
    buffers.retain(|_, buffer| now.saturating_duration_since(buffer.created_at) <= FRAGMENT_TTL);

    let sum = frame.header_usize("sum").unwrap_or(1).max(1);
    let seq = frame.header_usize("seq").unwrap_or(0);
    let msg_id = frame.header("message_id").unwrap_or_default().to_string();
    let payload = frame.payload.take()?;
    if sum == 1 {
        frame.payload = Some(payload);
        return Some(frame);
    }
    if msg_id.is_empty() || sum > MAX_FRAME_PARTS || seq >= sum || payload.len() > PAYLOAD_BYTES {
        return None;
    }
    if !buffers.contains_key(&msg_id)
        && buffers.len() >= MAX_PENDING_FRAMES
        && let Some(oldest_key) = buffers
            .iter()
            .min_by_key(|(_, buffer)| buffer.created_at)
            .map(|(key, _)| key.clone())
    {
        buffers.remove(&oldest_key);
    }
    let buffer = buffers
        .entry(msg_id.clone())
        .or_insert_with(|| FramePackageBuffer::new(sum, now));
    if buffer.sum != sum {
        *buffer = FramePackageBuffer::new(sum, now);
    }
    if !buffer.insert_part(seq, payload) {
        buffers.remove(&msg_id);
        return None;
    }
    if !buffer.is_complete() {
        return None;
    }
    let buffer = buffers.remove(&msg_id)?;
    frame.payload = Some(buffer.combine());
    Some(frame)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fragment(msg_id: &str, sum: usize, seq: usize, payload: Vec<u8>) -> Frame {
        Frame {
            method: FRAME_METHOD_DATA,
            headers: vec![
                Header {
                    key: "message_id".to_string(),
                    value: msg_id.to_string(),
                },
                Header {
                    key: "sum".to_string(),
                    value: sum.to_string(),
                },
                Header {
                    key: "seq".to_string(),
                    value: seq.to_string(),
                },
            ],
            payload: Some(payload),
            ..Default::default()
        }
    }

    #[test]
    fn assemble_frame_rejects_excessive_sum_and_payload_bytes() {
        let mut buffers = HashMap::new();
        let now = Instant::now();

        // Huge `sum` must be rejected without allocating.
        assert!(
            assemble_frame_at(
                &mut buffers,
                fragment("oom", usize::MAX / 2, 0, b"hi".to_vec()),
                now,
            )
            .is_none()
        );
        assert!(buffers.is_empty());

        // Combined size exceeding PAYLOAD_BYTES is rejected and evicted.
        assert!(
            assemble_frame_at(
                &mut buffers,
                fragment("big", 2, 0, vec![b'a'; PAYLOAD_BYTES / 2 + 1]),
                now,
            )
            .is_none()
        );
        assert_eq!(buffers.len(), 1);
        assert!(
            assemble_frame_at(
                &mut buffers,
                fragment("big", 2, 1, vec![b'b'; PAYLOAD_BYTES / 2 + 1]),
                now,
            )
            .is_none()
        );
        assert!(buffers.is_empty());
    }

    #[test]
    fn assemble_frame_evicts_expired_and_bounds_pending_entries() {
        let mut buffers = HashMap::new();
        let start = Instant::now();

        for i in 0..(MAX_PENDING_FRAMES + 10) {
            let t = start + Duration::from_millis(i as u64);
            assert!(
                assemble_frame_at(
                    &mut buffers,
                    fragment(&format!("msg-{i}"), 2, 0, b"part0".to_vec()),
                    t,
                )
                .is_none()
            );
            assert!(buffers.len() <= MAX_PENDING_FRAMES);
        }
        assert!(!buffers.contains_key("msg-0"));

        // After TTL expires, stale incomplete fragments are dropped.
        let expired = start + FRAGMENT_TTL + Duration::from_secs(5);
        let complete = assemble_frame_at(
            &mut buffers,
            fragment("fresh", 1, 0, b"ok".to_vec()),
            expired,
        );
        assert!(complete.is_some());
        assert!(buffers.is_empty());
    }
}
