use std::collections::BTreeMap;
use std::ops::Range;

use dwo_context::{
    ContentBlock, ContextMessage, EmbeddedResourceContents, MessageContent, MessageRole,
};
use serde::{
    Serialize, Serializer,
    ser::{Error as _, SerializeMap, SerializeSeq},
};
use serde_json::{Map, Value, json};

use crate::{FinishReason, ModelClientError, ModelReply, ModelUsage, StreamToolCall};

#[derive(Debug, Default)]
struct StreamReasoning {
    done: bool,
    // Byte ranges in the existing transcript buffers. Keep part boundaries
    // without copying long deltas or replaying display-only separators.
    content: Vec<Range<usize>>,
    summary: Vec<Range<usize>>,
}

#[derive(Debug, Default)]
pub(crate) struct StreamAccumulator {
    pub content: String,
    pub completed_text_parts: BTreeMap<(u64, u64), String>,
    pub reasoning_summary: String,
    pub reasoning_content: String,
    reasoning_items: BTreeMap<u64, StreamReasoning>,
    pub output_items: BTreeMap<u64, Value>,
    /// `(reasoning_content_utf16, reasoning_summary_utf16)` captured when each
    /// hosted tool item first appeared in the stream, keyed by tool call id.
    pub stream_tool_reasoning_offsets: BTreeMap<String, (usize, usize)>,
    pub response: Option<Value>,
}

impl StreamAccumulator {
    pub fn add_output_item(&mut self, index: u64, item: Value, done: bool) {
        if done && item["type"] == "reasoning" {
            self.reasoning_items.entry(index).or_default().done = true;
        }
        self.output_items.insert(index, item);
    }

    pub fn push_reasoning_delta(&mut self, index: u64, summary: bool, new_part: bool, delta: &str) {
        let text = if summary {
            &mut self.reasoning_summary
        } else {
            &mut self.reasoning_content
        };
        if new_part {
            text.push_str("\n\n");
        }
        if delta.is_empty() {
            return;
        }
        let start = text.len();
        text.push_str(delta);
        let item = self.reasoning_items.entry(index).or_default();
        let parts = if summary {
            &mut item.summary
        } else {
            &mut item.content
        };
        if let Some(last) = parts.last_mut()
            && last.end == start
        {
            last.end = text.len();
        } else {
            parts.push(start..text.len());
        }
    }

    /// Only response.completed commits streamed reasoning. Some gateways omit
    /// it from the final list; others merge several items into one. In the
    /// latter case the final list is authoritative, including opaque items.
    pub fn restore_missing_reasoning(&mut self, response: &mut Value) {
        if !matches!(response["status"].as_str(), None | Some("completed")) {
            return;
        }
        let Some(output) = response.get_mut("output").and_then(Value::as_array_mut) else {
            return;
        };
        if output.iter().any(|item| item["type"] == "reasoning") {
            return;
        }
        for (index, parts) in std::mem::take(&mut self.reasoning_items) {
            let mut item = if parts.done {
                let Some(item) = self.output_items.remove(&index) else {
                    continue;
                };
                if item["type"] != "reasoning"
                    || !matches!(item["status"].as_str(), None | Some("completed"))
                {
                    continue;
                }
                item
            } else {
                json!({"type":"reasoning", "summary":[]})
            };
            if item["encrypted_content"].is_null() {
                for (key, kind, text, ranges) in [
                    (
                        "content",
                        "reasoning_text",
                        &self.reasoning_content,
                        parts.content,
                    ),
                    (
                        "summary",
                        "summary_text",
                        &self.reasoning_summary,
                        parts.summary,
                    ),
                ] {
                    if !ranges.is_empty() && item[key].as_array().is_none_or(Vec::is_empty) {
                        item[key] = Value::Array(
                            ranges
                                .into_iter()
                                .map(|range| json!({"type":kind, "text":&text[range]}))
                                .collect(),
                        );
                    }
                }
            }
            output.insert((index as usize).min(output.len()), item);
        }
    }

    pub fn update_function_arguments(
        &mut self,
        index: u64,
        arguments: &str,
        append: bool,
    ) -> Option<&Value> {
        let item = self
            .output_items
            .entry(index)
            .or_insert_with(|| json!({"type":"function_call", "arguments":""}));
        let object = item.as_object_mut()?;
        match object.get_mut("arguments") {
            Some(Value::String(current)) if append => current.push_str(arguments),
            _ => {
                object.insert(
                    "arguments".to_string(),
                    Value::String(arguments.to_string()),
                );
            }
        }
        Some(item)
    }

    pub fn set_output_item_status(
        &mut self,
        index: Option<u64>,
        item_id: Option<&str>,
        status: &str,
    ) -> Option<&Value> {
        let item = match index {
            Some(index) => self.output_items.get_mut(&index),
            None => {
                let item_id = item_id?;
                self.output_items.values_mut().find(|item| {
                    item.get("id")
                        .or_else(|| item.get("call_id"))
                        .and_then(Value::as_str)
                        == Some(item_id)
                })
            }
        }?;
        item.as_object_mut()?
            .insert("status".to_string(), Value::String(status.to_string()));
        Some(item)
    }

    pub fn finish(self) -> Result<ModelReply, ModelClientError> {
        if let Some(response) = self.response {
            drop(self.output_items);
            let response_id = response["id"].as_str().map(str::to_owned);
            let mut reply = parse_response(response)?;
            if self.content != reply.content {
                let completed_parts = self.completed_text_parts.values();
                let has_done = !self.completed_text_parts.is_empty();
                let done_bytes =
                    has_done.then(|| completed_parts.clone().map(String::len).sum::<usize>());
                let done_matches_delta = has_done.then(|| {
                    completed_parts
                        .clone()
                        .flat_map(|text| text.bytes())
                        .eq(self.content.bytes())
                });
                let done_matches_final = has_done.then(|| {
                    completed_parts
                        .clone()
                        .flat_map(|text| text.bytes())
                        .eq(reply.content.bytes())
                });
                tracing::warn!(
                    event = "model.stream_text_mismatch",
                    response_id = response_id.as_deref().unwrap_or_default(),
                    delta_bytes = self.content.len(),
                    ?done_bytes,
                    final_bytes = reply.content.len(),
                    ?done_matches_delta,
                    ?done_matches_final,
                    delta_has_cite_marker = self.content.contains('\u{e202}'),
                    final_has_cite_marker = reply.content.contains('\u{e202}'),
                    "streamed model text differs from the final response"
                );
            }
            let had_output_reasoning = reply.transcript_reasoning().is_some();
            if reply.reasoning.is_none() && !self.reasoning_summary.is_empty() {
                reply.reasoning = Some(self.reasoning_summary);
            }
            if reply.reasoning_content.is_none() && !self.reasoning_content.is_empty() {
                reply.reasoning_content = Some(self.reasoning_content);
            }
            apply_stream_reasoning_offset_fallback(
                &mut reply,
                &self.stream_tool_reasoning_offsets,
                had_output_reasoning,
            );
            return Ok(reply);
        }
        let output = self.output_items.into_values().collect::<Vec<_>>();
        let mut reply = reply_from_output(
            self.content,
            (!self.reasoning_summary.is_empty()).then_some(self.reasoning_summary),
            (!self.reasoning_content.is_empty()).then_some(self.reasoning_content),
            output,
            FinishReason::Stop,
            ModelUsage::default(),
        )?;
        apply_stream_reasoning_offset_fallback(
            &mut reply,
            &self.stream_tool_reasoning_offsets,
            false,
        );
        Ok(reply)
    }
}

pub(crate) struct ProviderInput<'a> {
    pub messages: &'a dwo_context::ContextMessages,
    pub allow_image_input: bool,
}

impl ProviderInput<'_> {
    pub(crate) fn encoded_len(
        &self,
        cancellation: &tokio_util::sync::CancellationToken,
    ) -> std::io::Result<u64> {
        Ok(self.encoded_size(cancellation)?.0)
    }

    /// Exact request size and Responses `input` element count. The element
    /// count is the value gateways compare against their per-request item cap.
    pub(crate) fn encoded_size(
        &self,
        cancellation: &tokio_util::sync::CancellationToken,
    ) -> std::io::Result<(u64, u64)> {
        let format = if self.allow_image_input {
            "responses-input-image-v1"
        } else {
            "responses-input-text-v1"
        };
        let mut bytes = 2u64;
        let mut elements = 0u64;
        for entry in self.messages.entries() {
            if cancellation.is_cancelled() {
                return Err(std::io::Error::other("request encoding cancelled"));
            }
            let (length, count) = if let Some(hint) = entry.encoding_hint(format) {
                hint
            } else {
                let message = entry.read()?;
                let hint = responses_input_entry_size(&message, self.allow_image_input)?;
                entry.remember_encoding(format, hint);
                hint
            };
            bytes = bytes
                .checked_add(length)
                .ok_or_else(|| std::io::Error::other("request too large"))?;
            elements += count;
        }
        let bytes = bytes
            .checked_add(elements.saturating_sub(1))
            .ok_or_else(|| std::io::Error::other("request too large"))?;
        Ok((bytes, elements))
    }
}

/// Count the Responses `input` items the given context will encode into.
///
/// This reuses the same persisted per-message encoding hints as the real
/// request, so it is cheap after the first request and never serializes the
/// whole body again.
pub fn input_item_count(
    messages: &dwo_context::ContextMessages,
    allow_image_input: bool,
) -> std::io::Result<u64> {
    ProviderInput {
        messages,
        allow_image_input,
    }
    .encoded_size(&tokio_util::sync::CancellationToken::new())
    .map(|(_, items)| items)
}

/// Versioned per-message input sizes let repositories persist exact request
/// framing metadata without retaining or rereading encoded message bodies.
pub fn responses_input_entry_size(
    message: &ContextMessage,
    allow_image_input: bool,
) -> std::io::Result<(u64, u64)> {
    let count = if message.response_item.is_some() || message.role == MessageRole::Tool {
        1
    } else {
        u64::from(!message.content.is_empty())
            + if message.role == MessageRole::Assistant {
                message.tool_calls.len() as u64
            } else {
                0
            }
    };
    let mut counter = EncodedBytes(0);
    serde_json::to_writer(&mut counter, &InputGroup(message, allow_image_input))?;
    Ok((counter.0 - 2 - count.saturating_sub(1), count))
}

struct EncodedBytes(u64);
impl std::io::Write for EncodedBytes {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        self.0 += bytes.len() as u64;
        Ok(bytes.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

impl Serialize for ProviderInput<'_> {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let mut seq = serializer.serialize_seq(None)?;
        for message in self.messages.iter() {
            serialize_input_message(
                &mut seq,
                &message.map_err(S::Error::custom)?,
                self.allow_image_input,
            )?;
        }
        seq.end()
    }
}

struct InputGroup<'a>(&'a ContextMessage, bool);
impl Serialize for InputGroup<'_> {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let mut seq = serializer.serialize_seq(None)?;
        serialize_input_message(&mut seq, self.0, self.1)?;
        seq.end()
    }
}

fn serialize_input_message<S: SerializeSeq>(
    seq: &mut S,
    message: &ContextMessage,
    allow_image_input: bool,
) -> Result<(), S::Error> {
    if let Some(item) = message.response_item.as_ref() {
        seq.serialize_element(&NativeItem(item))?;
    } else if message.role == MessageRole::Tool {
        seq.serialize_element(&ToolOutput(message))?;
    } else {
        if !message.content.is_empty() {
            seq.serialize_element(&InputMessage(message, allow_image_input))?;
        }
        if message.role == MessageRole::Assistant {
            for call in &message.tool_calls {
                seq.serialize_element(&FunctionCall(call))?;
            }
        }
    }
    Ok(())
}

struct NativeItem<'a>(&'a Value);
impl Serialize for NativeItem<'_> {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let Some(object) = self.0.as_object() else {
            return self.0.serialize(serializer);
        };
        let mut map = serializer.serialize_map(None)?;
        for (key, value) in object {
            if key != "id" {
                map.serialize_entry(key, value)?;
            }
        }
        map.end()
    }
}
struct InputMessage<'a>(&'a ContextMessage, bool);
impl Serialize for InputMessage<'_> {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let mut map = serializer.serialize_map(Some(3))?;
        map.serialize_entry("type", "message")?;
        map.serialize_entry("role", role_name(self.0.role))?;
        map.serialize_entry(
            "content",
            &InputContent(&self.0.content, self.0.role, self.1),
        )?;
        map.end()
    }
}
struct ToolOutput<'a>(&'a ContextMessage);
impl Serialize for ToolOutput<'_> {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let mut map = serializer.serialize_map(Some(3))?;
        map.serialize_entry("type", "function_call_output")?;
        map.serialize_entry(
            "call_id",
            self.0.tool_call_id.as_deref().unwrap_or_default(),
        )?;
        match self.0.content.as_text() {
            Some(text) => map.serialize_entry("output", text)?,
            None => map.serialize_entry("output", &JsonString(&self.0.content))?,
        }
        map.end()
    }
}
struct FunctionCall<'a>(&'a Value);
impl Serialize for FunctionCall<'_> {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let object = self
            .0
            .as_object()
            .ok_or_else(|| S::Error::custom("stored tool call must be an object"))?;
        let mut map = serializer.serialize_map(Some(4))?;
        map.serialize_entry("type", "function_call")?;
        map.serialize_entry(
            "call_id",
            object
                .get("call_id")
                .or_else(|| object.get("id"))
                .and_then(Value::as_str)
                .unwrap_or_default(),
        )?;
        map.serialize_entry(
            "name",
            object
                .get("name")
                .and_then(Value::as_str)
                .unwrap_or_default(),
        )?;
        match object.get("arguments") {
            Some(Value::String(text)) => map.serialize_entry("arguments", text)?,
            Some(value) => map.serialize_entry("arguments", &JsonString(value))?,
            None => map.serialize_entry("arguments", "{}")?,
        }
        map.end()
    }
}
struct InputContent<'a>(&'a MessageContent, MessageRole, bool);
impl Serialize for InputContent<'_> {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let mut seq = serializer.serialize_seq(Some(self.0.as_blocks().len()))?;
        for block in self.0.as_blocks() {
            seq.serialize_element(&InputBlock(block, self.1, self.2))?;
        }
        seq.end()
    }
}
struct InputBlock<'a>(&'a ContentBlock, MessageRole, bool);
struct DisplayString<T>(T);
impl<T: std::fmt::Display> Serialize for DisplayString<T> {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.collect_str(&self.0)
    }
}
struct JsonString<'a, T: ?Sized>(&'a T);
impl<T: Serialize + ?Sized> Serialize for JsonString<'_, T> {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.collect_str(self)
    }
}
impl<T: Serialize + ?Sized> std::fmt::Display for JsonString<'_, T> {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        struct Writer<'a, 'b>(&'a mut std::fmt::Formatter<'b>);
        impl std::io::Write for Writer<'_, '_> {
            fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
                self.0
                    .write_str(std::str::from_utf8(bytes).map_err(std::io::Error::other)?)
                    .map_err(std::io::Error::other)?;
                Ok(bytes.len())
            }
            fn flush(&mut self) -> std::io::Result<()> {
                Ok(())
            }
        }
        serde_json::to_writer(Writer(formatter), self.0).map_err(|_| std::fmt::Error)
    }
}
impl Serialize for InputBlock<'_> {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let text_type = if self.1 == MessageRole::Assistant {
            "output_text"
        } else {
            "input_text"
        };
        let mut map = serializer.serialize_map(Some(2))?;
        match self.0 {
            ContentBlock::Text { text, .. } => {
                map.serialize_entry("type", text_type)?;
                map.serialize_entry("text", text)?;
            }
            ContentBlock::Image {
                mime_type,
                data,
                meta,
                ..
            } if self.1 == MessageRole::User && self.2 => {
                let file_id = meta
                    .as_ref()
                    .and_then(|meta| meta.get("dwo"))
                    .and_then(Value::as_object)
                    .and_then(|dwo| dwo.get("fileId"))
                    .and_then(Value::as_str)
                    .filter(|file_id| !file_id.is_empty());
                map.serialize_entry("type", "input_image")?;
                if let Some(file_id) = file_id {
                    map.serialize_entry("file_id", file_id)?;
                } else {
                    map.serialize_entry(
                        "image_url",
                        &DisplayString(format_args!("data:{mime_type};base64,{data}")),
                    )?;
                }
            }
            ContentBlock::Image { .. } => {
                return Err(S::Error::custom(if self.1 != MessageRole::User {
                    "images are only valid in user messages"
                } else {
                    "selected model does not support image input"
                }));
            }
            ContentBlock::Resource {
                resource:
                    EmbeddedResourceContents::Text {
                        uri,
                        mime_type,
                        text,
                        ..
                    },
                ..
            } => {
                let mime = mime_type.as_deref().unwrap_or("text/plain");
                map.serialize_entry("type", text_type)?;
                map.serialize_entry("text",&DisplayString(format_args!("<embedded_resource uri=\"{uri}\" mime_type=\"{mime}\">\n{text}\n</embedded_resource>")))?;
            }
            ContentBlock::Resource {
                resource: EmbeddedResourceContents::Blob { .. },
                ..
            } => {
                return Err(S::Error::custom(
                    "Responses API blob resource input is not implemented",
                ));
            }
            ContentBlock::ResourceLink {
                uri,
                name,
                mime_type,
                title,
                description,
                size,
                ..
            } => {
                let mut text = format!("Resource: {} ({uri})", title.as_deref().unwrap_or(name));
                if let Some(mime) = mime_type {
                    text.push_str(&format!("\nMIME type: {mime}"));
                }
                if let Some(size) = size {
                    text.push_str(&format!("\nSize: {size} bytes"));
                }
                if let Some(description) = description {
                    text.push_str(&format!("\n{description}"));
                }
                map.serialize_entry("type", text_type)?;
                map.serialize_entry("text", &text)?;
            }
            ContentBlock::Audio { .. } => {
                return Err(S::Error::custom(
                    "Responses API audio input is not implemented",
                ));
            }
        }
        map.end()
    }
}

pub(crate) fn provider_tools(
    local_tools: &[Value],
    hosted_tools: &[Value],
) -> Result<Vec<Value>, ModelClientError> {
    let mut tools = hosted_tools.to_vec();
    for tool in local_tools {
        let object = tool
            .as_object()
            .ok_or_else(|| ModelClientError::protocol("tool definition must be an object"))?;
        if object.get("type").and_then(Value::as_str) != Some("function") {
            tools.push(tool.clone());
            continue;
        }
        let function = object
            .get("function")
            .and_then(Value::as_object)
            .unwrap_or(object);
        let mut flattened = function.clone();
        flattened.insert("type".to_string(), Value::String("function".to_string()));
        tools.push(Value::Object(flattened));
    }
    Ok(tools)
}

fn role_name(role: MessageRole) -> &'static str {
    match role {
        MessageRole::System => "system",
        MessageRole::User => "user",
        MessageRole::Assistant => "assistant",
        MessageRole::Tool => "user",
    }
}

pub(crate) fn parse_response(mut payload: Value) -> Result<ModelReply, ModelClientError> {
    let output = payload.get_mut("output").map(Value::take);
    let Some(Value::Array(output)) = output else {
        return Err(ModelClientError::invalid_response(
            "missing response.output",
        ));
    };
    let status = payload.get("status").and_then(Value::as_str);
    let finish_reason = match status {
        Some("incomplete") => FinishReason::Length,
        Some("completed") | None => FinishReason::Stop,
        Some(other) => FinishReason::Other(other.to_string()),
    };
    reply_from_output(
        response_text(&output),
        response_reasoning_summary(&output),
        response_reasoning_content(&output),
        output,
        finish_reason,
        usage(payload.get("usage")),
    )
}

fn reply_from_output(
    content: String,
    reasoning: Option<String>,
    reasoning_content: Option<String>,
    output_items: Vec<Value>,
    mut finish_reason: FinishReason,
    usage: ModelUsage,
) -> Result<ModelReply, ModelClientError> {
    let tool_calls = normalize_function_calls(&output_items);
    if !tool_calls.is_empty() {
        finish_reason = FinishReason::ToolCalls;
    }
    let remote_tool_calls = normalize_remote_tool_calls(&output_items);
    Ok(ModelReply {
        content,
        reasoning,
        reasoning_content,
        tool_calls,
        remote_tool_calls,
        output_items,
        finish_reason,
        usage,
        stream_duration_ms: None,
    })
}

fn response_text(output: &[Value]) -> String {
    output
        .iter()
        .filter(|item| item.get("type").and_then(Value::as_str) == Some("message"))
        .filter_map(|item| item.get("content").and_then(Value::as_array))
        .flatten()
        .filter(|part| part.get("type").and_then(Value::as_str) == Some("output_text"))
        .filter_map(|part| part.get("text").and_then(Value::as_str))
        .collect::<String>()
}

fn response_reasoning_summary(output: &[Value]) -> Option<String> {
    let text = output
        .iter()
        .filter(|item| item.get("type").and_then(Value::as_str) == Some("reasoning"))
        .filter_map(|item| item.get("summary").and_then(Value::as_array))
        .flatten()
        .filter_map(|part| part.get("text").and_then(Value::as_str))
        .filter(|text| !text.is_empty())
        .collect::<Vec<_>>()
        .join("\n\n");
    (!text.is_empty()).then_some(text)
}

fn response_reasoning_content(output: &[Value]) -> Option<String> {
    let text = output
        .iter()
        .filter(|item| item.get("type").and_then(Value::as_str) == Some("reasoning"))
        .filter_map(|item| item.get("content").and_then(Value::as_array))
        .flatten()
        .filter(|part| part.get("type").and_then(Value::as_str) == Some("reasoning_text"))
        .filter_map(|part| part.get("text").and_then(Value::as_str))
        .filter(|text| !text.is_empty())
        .collect::<Vec<_>>()
        .join("\n\n");
    (!text.is_empty()).then_some(text)
}

fn normalize_function_calls(output: &[Value]) -> Vec<Value> {
    output
        .iter()
        .filter(|item| item.get("type").and_then(Value::as_str) == Some("function_call"))
        .map(|item| {
            json!({
                "id":item.get("call_id").or_else(|| item.get("id")).and_then(Value::as_str).unwrap_or_default(),
                "name":item.get("name").and_then(Value::as_str).unwrap_or_default(),
                "arguments":normalize_arguments(item.get("arguments").and_then(Value::as_str).unwrap_or_default()),
            })
        })
        .collect()
}

fn apply_stream_reasoning_offset_fallback(
    reply: &mut ModelReply,
    stream_offsets: &BTreeMap<String, (usize, usize)>,
    had_output_reasoning: bool,
) {
    let Some(total_reasoning) = reply.transcript_reasoning() else {
        return;
    };
    let total_utf16 = total_reasoning.encode_utf16().count();
    if total_utf16 == 0 || stream_offsets.is_empty() {
        return;
    }
    let use_content = reply
        .reasoning_content
        .as_ref()
        .is_some_and(|text| !text.is_empty());
    for call in &mut reply.remote_tool_calls {
        let Some(id) = call.get("id").and_then(Value::as_str) else {
            continue;
        };
        let Some(&(content_off, summary_off)) = stream_offsets.get(id) else {
            continue;
        };
        let stream_off = if use_content {
            content_off
        } else {
            summary_off
        };
        let output_off = call
            .pointer("/arguments/_dwo_reasoning_offset")
            .and_then(Value::as_u64)
            .map(|value| value as usize);
        if (!had_output_reasoning && stream_off <= total_utf16)
            || (output_off == Some(total_utf16) && stream_off < total_utf16)
        {
            call["arguments"]["_dwo_reasoning_offset"] = json!(stream_off);
        }
    }
}

fn response_reasoning_offset(output: &[Value], use_content: bool) -> usize {
    let text = if use_content {
        response_reasoning_content(output)
    } else {
        response_reasoning_summary(output)
    };
    text.as_deref()
        .map(|text| text.encode_utf16().count())
        .unwrap_or(0)
}

fn normalize_remote_tool_calls(output: &[Value]) -> Vec<Value> {
    let use_content = response_reasoning_content(output).is_some();
    output
        .iter()
        .enumerate()
        .filter(|(_, item)| {
            item.get("type")
                .and_then(Value::as_str)
                .is_some_and(|kind| kind.ends_with("_call") && kind != "function_call")
        })
        .map(|(index, item)| {
            let kind = item.get("type").and_then(Value::as_str).unwrap_or("remote_tool_call");
            // UI-only metadata; leave the provider's output items untouched.
            // Dart strings use UTF-16 offsets, including for non-BMP text.
            let mut arguments = item.clone();
            arguments["_dwo_text_offset"] = json!(response_text(&output[..index]).encode_utf16().count());
            arguments["_dwo_reasoning_offset"] = json!(response_reasoning_offset(&output[..index], use_content));
            json!({
                "id":item.get("call_id").or_else(|| item.get("id")).and_then(Value::as_str).unwrap_or_default(),
                "name":hosted_item_name(item, kind),
                "arguments":arguments,
                "status":item.get("status").cloned().unwrap_or(Value::Null),
                "remote":true,
            })
        })
        .collect()
}

/// DeepSeek's online tools reuse `web_search_call` items and separate search
/// from link reading with a `kind` field, so prefer that over the generic
/// `web_search` name when the provider reports one.
fn hosted_item_name<'a>(item: &'a Value, kind: &'a str) -> &'a str {
    match (kind, item.get("kind").and_then(Value::as_str)) {
        ("web_search_call", Some("read_link")) => "deepseek_read_url",
        (
            "web_search_call",
            Some("search" | "deep_search" | "image_search" | "deep_image_search"),
        ) => "deepseek_web_search",
        _ => kind.strip_suffix("_call").unwrap_or(kind),
    }
}

fn normalize_arguments(arguments: &str) -> Value {
    let arguments = arguments.trim();
    if arguments.is_empty() {
        return Value::Object(Map::new());
    }
    match serde_json::from_str::<Value>(arguments) {
        Ok(value) => value,
        Err(_) => Value::String(arguments.to_string()),
    }
}

pub(crate) fn stream_tool_call(item: &Value, hosted_tools: &[Value]) -> Option<StreamToolCall> {
    let kind = item.get("type").and_then(Value::as_str)?;
    let provider_hosted = kind != "function_call";
    if provider_hosted && !kind.ends_with("_call") {
        return None;
    }
    let tool_call_id = item
        .get("call_id")
        .or_else(|| item.get("id"))
        .and_then(Value::as_str)?
        .to_string();
    if tool_call_id.is_empty() {
        return None;
    }
    let kind_name = canonical_tool_kind(kind);
    let tool_name = item
        .get("name")
        .and_then(Value::as_str)
        .filter(|name| !name.is_empty())
        .or_else(|| {
            hosted_tools.iter().find_map(|tool| {
                let configured = tool.get("type").and_then(Value::as_str)?;
                (canonical_tool_kind(configured) == kind_name)
                    .then(|| tool.get("name").and_then(Value::as_str))
                    .flatten()
                    .filter(|name| !name.is_empty())
            })
        })
        .unwrap_or_else(|| hosted_item_name(item, kind))
        .to_string();
    let raw_input = if provider_hosted {
        item.clone()
    } else {
        match item.get("arguments") {
            Some(Value::String(arguments)) => normalize_arguments(arguments),
            Some(arguments) => arguments.clone(),
            None => Value::Object(Map::new()),
        }
    };
    let status = if provider_hosted {
        match item.get("status").and_then(Value::as_str) {
            Some("searching" | "running" | "interpreting" | "generating") => "in_progress",
            Some("canceled") => "cancelled",
            Some(status) => status,
            None => "in_progress",
        }
    } else {
        "pending"
    }
    .to_string();
    Some(StreamToolCall {
        tool_call_id,
        tool_name,
        raw_input,
        status,
    })
}

pub(crate) fn provider_tool_event_state(event_type: &str) -> Option<&'static str> {
    let (kind, phase) = event_type.strip_prefix("response.")?.rsplit_once('.')?;
    if kind == "function_call" || !kind.ends_with("_call") {
        return None;
    }
    match phase {
        "in_progress" | "searching" | "running" | "interpreting" | "generating" => {
            Some("in_progress")
        }
        "completed" => Some("completed"),
        "failed" => Some("failed"),
        "cancelled" | "canceled" => Some("cancelled"),
        _ => None,
    }
}

fn canonical_tool_kind(kind: &str) -> &str {
    kind.strip_suffix("_call")
        .or_else(|| kind.strip_suffix("_preview"))
        .unwrap_or(kind)
}

pub(crate) fn usage(value: Option<&Value>) -> ModelUsage {
    let Some(value) = value else {
        return ModelUsage::default();
    };
    let input_tokens = value
        .get("input_tokens")
        .and_then(Value::as_u64)
        .unwrap_or_default();
    let output_tokens = value
        .get("output_tokens")
        .and_then(Value::as_u64)
        .unwrap_or_default();
    let total_tokens = value
        .get("total_tokens")
        .and_then(Value::as_u64)
        .unwrap_or_else(|| input_tokens.saturating_add(output_tokens));
    let cached_tokens = value
        .pointer("/input_tokens_details/cached_tokens")
        .or_else(|| value.pointer("/prompt_tokens_details/cached_tokens"))
        .or_else(|| value.get("prompt_cache_hit_tokens"))
        .or_else(|| value.get("cache_read_input_tokens"))
        .and_then(Value::as_u64)
        .unwrap_or_default();
    ModelUsage {
        input_tokens,
        cached_tokens,
        output_tokens,
        total_tokens,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn responses_input_sends_compaction_summary_as_user_input() {
        let input = serde_json::to_value(ProviderInput {
            messages: &[
                ContextMessage::system("system"),
                ContextMessage::summary("compaction summary"),
                ContextMessage::user("question"),
                ContextMessage::assistant("answer", Vec::new()),
            ]
            .into(),
            allow_image_input: false,
        })
        .unwrap();

        assert_eq!(input[0]["content"][0]["type"], "input_text");
        assert_eq!(input[1]["role"], "user");
        assert_eq!(input[1]["content"][0]["type"], "input_text");
        assert_eq!(input[1]["content"][0]["text"], "compaction summary");
        assert_eq!(input[2]["content"][0]["type"], "input_text");
        assert_eq!(input[3]["content"][0]["type"], "output_text");
    }

    #[test]
    fn responses_input_prefers_uploaded_image_file_id() {
        let message = ContextMessage::user(MessageContent::blocks(vec![
            ContentBlock::text("see image"),
            ContentBlock::Image {
                mime_type: "image/webp".to_string(),
                data: "UklGRg==".to_string(),
                uri: None,
                annotations: None,
                meta: Some(
                    [("dwo".to_string(), json!({"fileId": "file-api-123"}))]
                        .into_iter()
                        .collect(),
                ),
            },
        ]));
        let input = serde_json::to_value(ProviderInput {
            messages: &[message].into(),
            allow_image_input: true,
        })
        .unwrap();
        assert_eq!(input[0]["content"][1]["type"], "input_image");
        assert_eq!(input[0]["content"][1]["file_id"], "file-api-123");
        assert!(input[0]["content"][1].get("image_url").is_none());
    }

    #[test]
    fn responses_input_replays_native_items_and_function_outputs() {
        let reasoning = ContextMessage::response_item(
            json!({"type":"reasoning", "id":"reason-1", "summary":[], "encrypted_content":"opaque"}),
            Some("provider-a".to_string()),
        );
        let hosted = ContextMessage::response_item(
            json!({"type":"web_search_call", "id":"ws-1", "status":"completed"}),
            Some("provider-a".to_string()),
        );
        let message = ContextMessage::response_item(
            json!({"type":"message", "id":"message-1", "role":"assistant", "content":[{"type":"output_text", "text":"done"}]}),
            None,
        );
        let result = dwo_context::ToolResultRecord {
            tool_call_id: "call-1".to_string(),
            tool_name: "terminal".to_string(),
            output: json!({"status":"ok"}),
            model: String::new(),
            model_context: Vec::new(),
        };
        let input = serde_json::to_value(ProviderInput {
            messages: &[reasoning, hosted, message, ContextMessage::tool(&result)].into(),
            allow_image_input: false,
        })
        .unwrap();
        assert_eq!(input[0]["type"], "reasoning");
        assert!(input[0].get("id").is_none());
        assert_eq!(input[1]["type"], "web_search_call");
        assert!(input[1].get("id").is_none());
        assert_eq!(input[2]["type"], "message");
        assert!(input[2].get("id").is_none());
        assert_eq!(input[3]["type"], "function_call_output");
        assert_eq!(input[3]["call_id"], "call-1");
    }

    #[test]
    fn response_item_replay_drops_item_id_but_preserves_call_id() {
        let call = ContextMessage::response_item(
            json!({
                "type":"function_call",
                "id":"fc-1",
                "call_id":"call-1",
                "name":"terminal",
                "arguments":"{\"command\":\"pwd\"}"
            }),
            None,
        );
        let input = serde_json::to_value(ProviderInput {
            messages: &[call].into(),
            allow_image_input: false,
        })
        .unwrap();
        assert_eq!(input[0]["type"], "function_call");
        assert!(input[0].get("id").is_none());
        assert_eq!(input[0]["call_id"], "call-1");
    }

    #[test]
    fn canonical_tool_calls_preserve_call_id_when_compacted() {
        let call = ContextMessage::assistant(
            MessageContent::default(),
            vec![json!({
                "type": "function_call",
                "call_id": "call-1",
                "name": "terminal",
                "arguments": "{\"command\":\"pwd\"}"
            })],
        );
        let input = serde_json::to_value(ProviderInput {
            messages: &[call].into(),
            allow_image_input: false,
        })
        .unwrap();
        assert_eq!(input[0]["type"], "function_call");
        assert_eq!(input[0]["call_id"], "call-1");
    }

    #[test]
    fn response_parser_separates_reasoning_summary_parts() {
        let reply = parse_response(json!({
            "status":"completed",
            "output":[{
                "type":"reasoning",
                "summary":[
                    {"type":"summary_text", "text":"**Inspecting details**"},
                    {"type":"summary_text", "text":"**Planning replacement**"}
                ]
            }]
        }))
        .unwrap();

        assert_eq!(
            reply.reasoning.as_deref(),
            Some("**Inspecting details**\n\n**Planning replacement**")
        );
    }

    #[test]
    fn response_parser_separates_local_and_hosted_tools() {
        let reply = parse_response(json!({
            "status":"completed",
            "output":[
                {"type":"web_search_call", "id":"ws-1", "status":"completed"},
                {"type":"function_call", "call_id":"call-1", "name":"terminal", "arguments":"{\"command\":\"pwd\"}"},
                {"type":"message", "role":"assistant", "content":[{"type":"output_text", "text":"ok"}]}
            ],
            "usage":{"input_tokens":2,"output_tokens":3,"total_tokens":5}
        })).unwrap();
        assert_eq!(reply.content, "ok");
        assert_eq!(reply.tool_calls[0]["name"], "terminal");
        assert_eq!(reply.remote_tool_calls[0]["name"], "web_search");
        assert_eq!(reply.usage.total_tokens, 5);
    }

    #[test]
    fn deepseek_online_tools_are_named_by_their_kind() {
        let reply = parse_response(json!({
            "status":"completed",
            "output":[
                {"type":"web_search_call", "id":"ws-1", "status":"completed",
                 "kind":"deep_search", "action":{"type":"search", "queries":["dwo"]}},
                {"type":"web_search_call", "id":"ws-2", "status":"completed",
                 "kind":"read_link", "action":{"type":"read_link", "url":"https://example.com"}},
                {"type":"message", "role":"assistant", "content":[{"type":"output_text", "text":"ok"}]}
            ]
        })).unwrap();
        assert_eq!(reply.remote_tool_calls[0]["name"], "deepseek_web_search");
        assert_eq!(reply.remote_tool_calls[1]["name"], "deepseek_read_url");
        assert_eq!(
            reply.remote_tool_calls[0]["arguments"]["kind"],
            "deep_search"
        );
    }

    #[test]
    fn function_tools_are_flattened_for_responses() {
        let tools = provider_tools(
            &[json!({
                "type":"function",
                "function":{"name":"terminal","description":"run","parameters":{"type":"object"}}
            })],
            &[json!({"type":"web_search"})],
        )
        .unwrap();
        assert_eq!(tools[0]["type"], "web_search");
        assert_eq!(tools[1]["name"], "terminal");
        assert!(tools[1].get("function").is_none());
    }

    #[test]
    fn hosted_tools_keep_utf16_positions_without_changing_provider_items() {
        let output = json!([
            {"type":"message", "content":[{"type":"output_text", "text":"先查🔎"}]},
            {"type":"web_search_call", "id":"ws1", "status":"completed"},
            {"type":"message", "content":[{"type":"output_text", "text":"再查"}]},
            {"type":"web_search_call", "id":"ws2", "status":"completed"},
            {"type":"message", "content":[{"type":"output_text", "text":"结论"}]}
        ]);
        let reply = parse_response(json!({"output":output})).unwrap();
        assert_eq!(reply.content, "先查🔎再查结论");
        assert_eq!(
            reply.remote_tool_calls[0]["arguments"]["_dwo_text_offset"],
            4
        );
        assert_eq!(
            reply.remote_tool_calls[1]["arguments"]["_dwo_text_offset"],
            6
        );
        assert_eq!(serde_json::to_value(reply.output_items).unwrap(), output);
    }

    #[test]
    fn hosted_tools_keep_utf16_reasoning_positions_without_changing_provider_items() {
        let output = json!([
            {"type":"reasoning", "content":[{"type":"reasoning_text", "text":"先想🔎"}]},
            {"type":"web_search_call", "id":"ws1", "kind":"deep_search", "status":"completed"},
            {"type":"reasoning", "content":[{"type":"reasoning_text", "text":"再想"}]},
            {"type":"web_search_call", "id":"ws2", "kind":"deep_search", "status":"completed"},
            {"type":"reasoning", "content":[{"type":"reasoning_text", "text":"收尾"}]},
            {"type":"message", "content":[{"type":"output_text", "text":"结论"}]}
        ]);
        let reply = parse_response(json!({"output":output})).unwrap();
        assert_eq!(
            reply.reasoning_content.as_deref(),
            Some("先想🔎\n\n再想\n\n收尾")
        );
        assert_eq!(
            reply.remote_tool_calls[0]["arguments"]["_dwo_text_offset"],
            0
        );
        assert_eq!(
            reply.remote_tool_calls[0]["arguments"]["_dwo_reasoning_offset"],
            4
        );
        assert_eq!(
            reply.remote_tool_calls[1]["arguments"]["_dwo_text_offset"],
            0
        );
        assert_eq!(
            reply.remote_tool_calls[1]["arguments"]["_dwo_reasoning_offset"],
            8
        );
        assert_eq!(serde_json::to_value(reply.output_items).unwrap(), output);
    }

    #[test]
    fn streamed_tools_use_call_id_and_generic_hosted_names() {
        let local = stream_tool_call(
            &json!({
                "type":"function_call",
                "id":"fc-1",
                "call_id":"call-1",
                "name":"terminal",
                "arguments":""
            }),
            &[],
        )
        .unwrap();
        assert_eq!(local.tool_call_id, "call-1");
        assert_eq!(local.status, "pending");

        let hosted = stream_tool_call(
            &json!({
                "type":"file_search_call",
                "id":"fs-1",
                "status":"in_progress"
            }),
            &[json!({"type":"file_search", "name":"knowledge_search"})],
        )
        .unwrap();
        assert_eq!(hosted.tool_call_id, "fs-1");
        assert_eq!(hosted.tool_name, "knowledge_search");
    }

    #[test]
    fn provider_tool_event_states_are_type_agnostic() {
        assert_eq!(
            provider_tool_event_state("response.file_search_call.searching"),
            Some("in_progress")
        );
        assert_eq!(
            provider_tool_event_state("response.image_generation_call.completed"),
            Some("completed")
        );
        assert_eq!(
            provider_tool_event_state("response.output_text.delta"),
            None
        );
    }

    #[test]
    fn input_item_count_matches_entry_expansion() {
        let messages = dwo_context::ContextMessages::from(vec![
            dwo_context::ContextMessage::system("system"),
            dwo_context::ContextMessage::user("hi"),
            dwo_context::ContextMessage::assistant(
                "working",
                vec![json!({"id":"c1","name":"read_file","arguments":{}})],
            ),
            dwo_context::ContextMessage::tool(&dwo_context::ToolResultRecord {
                tool_call_id: "c1".into(),
                tool_name: "read_file".into(),
                output: json!({"status":"completed","content":"ok"}),
                model: String::new(),
                model_context: Vec::new(),
            }),
        ]);
        assert_eq!(input_item_count(&messages, true).unwrap(), 5);
    }
}
