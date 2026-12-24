//! QQ streams are durable messages, not disposable previews. Split cumulative
//! text into independent streams; never fall back by reposting a visible prefix.
use anyhow::{Context as _, Result, ensure};
use async_trait::async_trait;
use serde_json::{Value, json};

use super::QQ_TEXT_CHUNK_CHARS;
use crate::core::bridge::LiveStream;

#[derive(Default)]
pub(crate) struct QqStreamSegment {
    pub id: Option<String>,
    pub reply: Option<(String, u32)>,
    index: i32,
    acknowledged: String,
}

impl QqStreamSegment {
    pub fn request_body(&mut self, text: &str, done: bool) -> Result<Value> {
        ensure!(
            !text.is_empty() && text.chars().count() <= QQ_TEXT_CHUNK_CHARS,
            "QQ stream frame is outside the segment limit"
        );
        let (msg, seq) = self
            .reply
            .as_ref()
            .context("QQ streaming needs an active C2C reply")?;
        let mut body = json!({
            "input_mode": "replace", "input_state": if done { 10 } else { 1 },
            "content_type": "markdown", "content_raw": text,
            "msg_id": msg, "event_id": msg, "msg_seq": seq, "index": self.index,
        });
        if let Some(id) = &self.id {
            body["stream_msg_id"] = json!(id);
        }
        // Even a timed-out attempt may have reached QQ; never reuse its index.
        self.index = self
            .index
            .checked_add(1)
            .context("QQ stream index overflow")?;
        Ok(body)
    }
}

#[async_trait]
pub(crate) trait QqStreamWriter: Send + Sync {
    async fn write_frame(
        &self,
        segment: &mut QqStreamSegment,
        text: &str,
        done: bool,
    ) -> Result<()>;
    async fn write_chunk(&self, text: &str) -> Result<()>;
}

#[derive(Default)]
pub(crate) struct QqStreamReply {
    // Sealed messages cannot be edited. Keep the exact prefix, not a character
    // count that could silently skip a changed snapshot or split a Unicode byte.
    committed: String,
    active: QqStreamSegment,
}

fn head(text: &str) -> (&str, &str) {
    let end = text
        .char_indices()
        .nth(QQ_TEXT_CHUNK_CHARS)
        .map_or(text.len(), |(offset, _)| offset);
    text.split_at(end)
}

impl QqStreamReply {
    pub fn is_started(&self) -> bool {
        !self.committed.is_empty()
            || !self.active.acknowledged.is_empty()
            || self.active.id.is_some()
    }

    pub fn can_accept(&self, text: &str) -> bool {
        text.starts_with(&self.committed)
    }

    pub async fn publish(
        &mut self,
        writer: &dyn QqStreamWriter,
        text: &str,
        done: bool,
    ) -> Result<()> {
        let mut remaining = text
            .strip_prefix(&self.committed)
            .context("QQ reply changed an already sealed prefix; refusing to resend it")?;
        while !remaining.is_empty() {
            let (part, tail) = head(remaining);
            let seal = done || !tail.is_empty();
            if !seal && part == self.active.acknowledged {
                return Ok(());
            }
            // A new segment uses a fresh reply sequence, index=0 and no stream
            // id, even when this one update crosses several segment boundaries.
            writer.write_frame(&mut self.active, part, seal).await?;
            if seal {
                self.committed.push_str(part);
                self.active = QqStreamSegment::default();
            } else {
                self.active.acknowledged = part.to_owned();
            }
            remaining = tail;
        }
        Ok(())
    }

    /// Only used after streaming fails, never merely because text is long.
    /// Preserve every acknowledged visible byte and send just the unsent suffix.
    pub async fn fallback(&mut self, writer: &dyn QqStreamWriter, text: &str) -> Result<()> {
        let mut remaining = text
            .strip_prefix(&self.committed)
            .context("QQ fallback cannot rewrite an already sealed prefix")?;
        if !self.active.acknowledged.is_empty() {
            let accepted = self.active.acknowledged.clone();
            let tail = remaining
                .strip_prefix(&accepted)
                .context("QQ fallback cannot replace a visible preview with different text")?;
            if let Err(error) = writer.write_frame(&mut self.active, &accepted, true).await {
                // The preview is already visible even if sealing it failed.
                tracing::warn!(error = %format!("{error:#}"), "could not seal the acknowledged QQ preview");
            }
            self.committed.push_str(&accepted);
            self.active = QqStreamSegment::default();
            remaining = tail;
        }
        while !remaining.is_empty() {
            let (part, tail) = head(remaining);
            writer.write_chunk(part).await?;
            self.committed.push_str(part);
            remaining = tail;
        }
        Ok(())
    }
}

#[async_trait]
impl<T: QqStreamWriter + ?Sized> QqStreamWriter for std::sync::Arc<T> {
    async fn write_frame(
        &self,
        segment: &mut QqStreamSegment,
        text: &str,
        done: bool,
    ) -> Result<()> {
        (**self).write_frame(segment, text, done).await
    }

    async fn write_chunk(&self, text: &str) -> Result<()> {
        (**self).write_chunk(text).await
    }
}

pub(crate) struct QqLiveStream<W> {
    writer: W,
    reply: QqStreamReply,
    last_streamed: String,
}

impl<W> QqLiveStream<W> {
    pub(crate) fn new(writer: W) -> Self {
        Self {
            writer,
            reply: QqStreamReply::default(),
            last_streamed: String::new(),
        }
    }
}

#[async_trait]
impl<W: QqStreamWriter + Send + Sync> LiveStream for QqLiveStream<W> {
    async fn update(&mut self, accumulated: &str) -> Result<()> {
        if accumulated.trim().is_empty() {
            return Ok(());
        }
        self.reply.publish(&self.writer, accumulated, false).await?;
        self.last_streamed.clear();
        self.last_streamed.push_str(accumulated);
        Ok(())
    }

    async fn finish(mut self: Box<Self>, final_text: &str) -> Result<()> {
        let target = if self.reply.can_accept(final_text) {
            final_text
        } else {
            &self.last_streamed
        };
        if target.is_empty() {
            return Ok(());
        }
        if let Err(error) = self.reply.publish(&self.writer, target, true).await {
            tracing::warn!(
                error = %format!("{error:#}"),
                "QQ live stream finish failed; reconciling via fallback"
            );
            if let Err(fallback_error) = self.reply.fallback(&self.writer, target).await {
                tracing::warn!(
                    error = %format!("{fallback_error:#}"),
                    "QQ live stream fallback failed"
                );
            }
        }
        Ok(())
    }

    async fn abort(mut self: Box<Self>, partial_text: &str) -> Result<()> {
        let target = if !partial_text.trim().is_empty() && self.reply.can_accept(partial_text) {
            partial_text
        } else if self.reply.is_started() {
            &self.last_streamed
        } else {
            return Ok(());
        };
        if target.is_empty() {
            return Ok(());
        }
        if let Err(error) = self.reply.publish(&self.writer, target, true).await {
            tracing::warn!(
                error = %format!("{error:#}"),
                "QQ live stream abort failed; reconciling via fallback"
            );
            if let Err(fallback_error) = self.reply.fallback(&self.writer, target).await {
                tracing::warn!(
                    error = %format!("{fallback_error:#}"),
                    "QQ live stream abort fallback failed"
                );
            }
        }
        Ok(())
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::collections::BTreeMap;
    use tokio::sync::Mutex;

    #[derive(Default)]
    struct State {
        requests: Vec<Value>,
        streams: BTreeMap<u32, (String, bool)>,
        plain: Vec<String>,
        next_seq: u32,
        fail_next: bool,
        fail_at_request: Option<usize>,
        fail_all_streams: bool,
        fail_plain_at: Option<usize>,
    }

    #[derive(Default)]
    pub(crate) struct Writer(Mutex<State>);

    impl Writer {
        pub(crate) async fn visible(&self) -> String {
            let state = self.0.lock().await;
            state
                .streams
                .values()
                .map(|(text, _)| text.as_str())
                .chain(state.plain.iter().map(String::as_str))
                .collect()
        }

        pub(crate) async fn assert_streams(&self, count: usize, done: bool) {
            let state = self.0.lock().await;
            assert_eq!(state.streams.len(), count);
            assert!(
                state.plain.is_empty(),
                "length splitting must not send normal messages"
            );
            assert_eq!(state.streams.values().last().unwrap().1, done);
            assert!(
                state
                    .streams
                    .values()
                    .take(count - 1)
                    .all(|(_, sealed)| *sealed)
            );
            assert!(
                state.requests.iter().all(|req| req["content_raw"]
                    .as_str()
                    .unwrap()
                    .chars()
                    .count()
                    <= QQ_TEXT_CHUNK_CHARS)
            );
        }

        /// Asserts the whole answer reached the chat, split across as many
        /// sealed streams as the text needs, with no ordinary messages.
        pub(crate) async fn assert_streamed(&self, expected: &str) {
            let state = self.0.lock().await;
            let visible: String = state
                .streams
                .values()
                .map(|(text, _)| text.as_str())
                .chain(state.plain.iter().map(String::as_str))
                .collect();
            assert_eq!(visible, expected);
            assert!(state.plain.is_empty(), "answer must stream, not spam");
            assert!(
                state.streams.values().all(|(_, sealed)| *sealed),
                "every chunk must be sealed"
            );
            assert!(
                state.requests.iter().all(|req| req["content_raw"]
                    .as_str()
                    .unwrap()
                    .chars()
                    .count()
                    <= QQ_TEXT_CHUNK_CHARS)
            );
        }
    }

    #[async_trait]
    impl QqStreamWriter for Writer {
        async fn write_frame(
            &self,
            segment: &mut QqStreamSegment,
            text: &str,
            done: bool,
        ) -> Result<()> {
            let mut state = self.0.lock().await;
            if segment.reply.is_none() {
                state.next_seq += 1;
                segment.reply = Some(("incoming".into(), state.next_seq));
            }
            let req = segment.request_body(text, done)?;
            state.requests.push(req);
            let fail = std::mem::take(&mut state.fail_next)
                || state.fail_all_streams
                || state.fail_at_request == Some(state.requests.len());
            ensure!(!fail, "simulated stream failure");
            let seq = segment.reply.as_ref().unwrap().1;
            if let Some(id) = &segment.id {
                assert_eq!(id, &format!("stream-{seq}"));
                assert!(
                    !state.streams[&seq].1,
                    "must not update an already sealed stream"
                );
            } else {
                assert!(!state.streams.contains_key(&seq));
                segment.id = Some(format!("stream-{seq}"));
            }
            state.streams.insert(seq, (text.to_owned(), done));
            Ok(())
        }

        async fn write_chunk(&self, text: &str) -> Result<()> {
            let mut state = self.0.lock().await;
            ensure!(
                state.fail_plain_at != Some(state.plain.len()),
                "simulated ordinary send failure"
            );
            state.plain.push(text.to_owned());
            Ok(())
        }
    }

    #[tokio::test]
    async fn rollover_seals_old_message_and_continues_streaming_in_a_new_one() {
        let writer = Writer::default();
        let mut reply = QqStreamReply::default();
        let text = format!(
            "{}{}{}",
            "甲".repeat(1800),
            "𝄞".repeat(1800),
            "尾".repeat(300)
        );
        for len in [1700, 1800, 1801, 2400, 3700, 3900] {
            let partial: String = text.chars().take(len).collect();
            reply.publish(&writer, &partial, false).await.unwrap();
            assert_eq!(writer.visible().await, partial);
            writer.assert_streams(len.div_ceil(1800), false).await;
        }
        reply.publish(&writer, &text, true).await.unwrap();
        writer.assert_streams(3, true).await;
        assert_eq!(writer.visible().await, text);
        let count = writer.0.lock().await.requests.len();
        reply.publish(&writer, &text, true).await.unwrap();
        assert_eq!(
            writer.0.lock().await.requests.len(),
            count,
            "sealing twice is idempotent"
        );
        let state = writer.0.lock().await;
        for seq in 1..=3 {
            let requests: Vec<_> = state
                .requests
                .iter()
                .filter(|req| req["msg_seq"] == seq)
                .collect();
            assert_eq!(requests[0]["index"], 0);
            assert!(requests[0].get("stream_msg_id").is_none());
            for (i, req) in requests.iter().enumerate().skip(1) {
                assert_eq!(req["index"], i);
                assert_eq!(req["stream_msg_id"], format!("stream-{seq}"));
            }
            assert_eq!(requests.last().unwrap()["input_state"], 10);
        }
    }

    #[tokio::test]
    async fn final_only_large_frames_and_no_preview_still_use_independent_streams() {
        for previews in [false, true] {
            let writer = Writer::default();
            let mut reply = QqStreamReply::default();
            let text = crate::shared::render::render_completed_response("completed");
            let text = format!("{text}\n{}", "中𠮷x".repeat(2000));
            if previews {
                for len in [2000, 4000] {
                    let partial: String = text.chars().take(len).collect();
                    reply.publish(&writer, &partial, false).await.unwrap();
                    assert_eq!(writer.visible().await, partial);
                }
            }
            reply.publish(&writer, &text, true).await.unwrap();
            writer.assert_streams(4, true).await;
            assert_eq!(writer.visible().await, text);
        }
    }

    #[tokio::test]
    async fn exact_limit_repeated_preview_and_shorter_active_snapshot_do_not_duplicate() {
        let writer = Writer::default();
        let mut reply = QqStreamReply::default();
        let text = "字".repeat(1800);
        reply.publish(&writer, &text, false).await.unwrap();
        reply.publish(&writer, &text, false).await.unwrap();
        assert_eq!(writer.0.lock().await.requests.len(), 1);
        reply.publish(&writer, "修订", false).await.unwrap();
        assert_eq!(writer.visible().await, "修订");
        reply.publish(&writer, &text, true).await.unwrap();
        writer.assert_streams(1, true).await;
        assert_eq!(writer.visible().await, text);
    }

    #[tokio::test]
    async fn failed_rollover_retries_same_segment_without_reposting_committed_prefix() {
        let writer = Writer::default();
        let mut reply = QqStreamReply::default();
        let text = "续".repeat(4000);
        reply
            .publish(&writer, &text[..1801 * 3], false)
            .await
            .unwrap();
        writer.0.lock().await.fail_next = true;
        assert!(reply.publish(&writer, &text, false).await.is_err());
        reply.publish(&writer, &text, true).await.unwrap();
        writer.assert_streams(3, true).await;
        assert_eq!(writer.visible().await, text);
        assert_eq!(
            writer
                .0
                .lock()
                .await
                .requests
                .iter()
                .filter(|req| req["msg_seq"] == 1)
                .count(),
            1
        );
    }

    #[tokio::test]
    async fn failed_new_segment_retries_its_own_sequence_without_replaying_sealed_messages() {
        let writer = Writer::default();
        let mut reply = QqStreamReply::default();
        let text = "续".repeat(4000);
        writer.0.lock().await.fail_at_request = Some(2);
        assert!(reply.publish(&writer, &text, false).await.is_err());
        assert_eq!(writer.visible().await, "续".repeat(1800));
        reply.publish(&writer, &text, true).await.unwrap();
        writer.assert_streams(3, true).await;
        assert_eq!(writer.visible().await, text);
        let state = writer.0.lock().await;
        let sequences: Vec<_> = state
            .requests
            .iter()
            .map(|r| r["msg_seq"].as_u64().unwrap())
            .collect();
        assert_eq!(sequences, [1, 2, 2, 3]);
        assert_eq!(state.requests[2]["index"], 1);
        assert!(state.requests[2].get("stream_msg_id").is_none());
    }

    #[tokio::test]
    async fn unavailable_stream_fallback_sends_only_suffix_after_visible_preview() {
        let writer = Writer::default();
        let mut reply = QqStreamReply::default();
        let text = "文".repeat(4500);
        reply
            .publish(&writer, &text[..2100 * 3], false)
            .await
            .unwrap();
        writer.0.lock().await.fail_all_streams = true;
        assert!(reply.publish(&writer, &text, true).await.is_err());
        reply.fallback(&writer, &text).await.unwrap();
        assert_eq!(writer.visible().await, text);
        let state = writer.0.lock().await;
        assert_eq!(state.plain.concat(), "文".repeat(2400));
        assert_eq!(state.streams.len(), 2);
    }

    #[tokio::test]
    async fn failed_continuation_does_not_resend_successful_normal_fallback_chunks() {
        let writer = Writer::default();
        let mut reply = QqStreamReply::default();
        let text = "x".repeat(5000);
        reply.publish(&writer, "xxx", false).await.unwrap();
        writer.0.lock().await.fail_plain_at = Some(1);
        assert!(reply.fallback(&writer, &text).await.is_err());
        assert_eq!(writer.visible().await.len(), 1803);
        writer.0.lock().await.fail_plain_at = None;
        reply.fallback(&writer, &text).await.unwrap();
        assert_eq!(writer.visible().await, text);
    }

    #[tokio::test]
    async fn changed_sealed_prefix_is_not_blindly_reposted_by_fallback() {
        let writer = Writer::default();
        let mut reply = QqStreamReply::default();
        let text = "甲".repeat(2000);
        reply.publish(&writer, &text, false).await.unwrap();
        let changed = "乙".repeat(2000);
        assert!(reply.publish(&writer, &changed, true).await.is_err());
        assert!(reply.fallback(&writer, &changed).await.is_err());
        assert_eq!(writer.visible().await, text);
        assert!(writer.0.lock().await.plain.is_empty());
    }
}
