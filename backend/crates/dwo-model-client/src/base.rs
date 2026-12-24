use std::collections::{HashMap, HashSet, VecDeque};
use std::io::{BufWriter, Write};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};

use base64::{Engine as _, engine::general_purpose::STANDARD as BASE64};
use dwo_context::{ContentBlock, ContextMessages, MessageContent};
use eventsource_stream::Eventsource;
use futures::StreamExt;
use reqwest::header::{
    AUTHORIZATION, CONTENT_LENGTH, CONTENT_TYPE, HeaderMap, HeaderName, HeaderValue, RETRY_AFTER,
};
use reqwest::{Body, Client, Response, StatusCode, Url};
use serde_json::{Map, Value, json};
use sha2::{Digest, Sha256};
use tokio::sync::{mpsc, oneshot};
use tokio_util::io::ReaderStream;
use tokio_util::sync::CancellationToken;

use crate::config::{ModelConfig, ProviderConfig, ReasoningEffort};
use crate::message::{
    ProviderInput, StreamAccumulator, provider_tool_event_state, provider_tools, stream_tool_call,
};
use crate::{ModelClientError, ModelNotice, ModelReply, ModelStreamEvent};

const MAX_IMAGE_FILE_IDS: usize = 512;

#[derive(Default)]
struct BoundedImageFileCache {
    entries: HashMap<String, String>,
    order: VecDeque<String>,
}

impl BoundedImageFileCache {
    fn get(&self, key: &str) -> Option<&String> {
        self.entries.get(key)
    }

    fn insert(&mut self, key: String, value: String) {
        if let Some(existing) = self.entries.get_mut(&key) {
            *existing = value;
            return;
        }
        while self.entries.len() >= MAX_IMAGE_FILE_IDS {
            let Some(oldest) = self.order.pop_front() else {
                self.entries.clear();
                break;
            };
            self.entries.remove(&oldest);
        }
        self.order.push_back(key.clone());
        self.entries.insert(key, value);
    }
}

pub struct BaseClient {
    provider: ProviderConfig,
    endpoint: Url,
    headers: HeaderMap,
    image_file_ids: Mutex<BoundedImageFileCache>,
}

fn shared_http_client() -> Result<&'static Client, ModelClientError> {
    static CLIENT: OnceLock<Result<Client, String>> = OnceLock::new();
    match CLIENT.get_or_init(|| {
        crate::ensure_tls_provider();
        Client::builder()
            .pool_idle_timeout(Duration::from_secs(15))
            .pool_max_idle_per_host(1)
            .build()
            .map_err(|e| e.to_string())
    }) {
        Ok(client) => Ok(client),
        Err(error) => Err(ModelClientError::config(format!(
            "initialize shared HTTP client: {error}"
        ))),
    }
}

pub(crate) fn authorization_header(api_key: &str) -> Result<HeaderValue, ModelClientError> {
    let mut value = HeaderValue::from_str(&format!("Bearer {api_key}"))
        .map_err(|error| ModelClientError::config(error.to_string()))?;
    value.set_sensitive(true);
    Ok(value)
}

#[cfg(all(test, windows))]
mod credential_tests {
    use super::*;
    use std::collections::BTreeMap;
    use winreg::RegKey;
    use winreg::enums::HKEY_CURRENT_USER;

    #[tokio::test]
    async fn existing_client_reads_updated_windows_api_key_value() {
        struct TemporaryVariable {
            key: RegKey,
            name: String,
        }

        impl Drop for TemporaryVariable {
            fn drop(&mut self) {
                let _ = self.key.delete_value(&self.name);
            }
        }

        let (key, _) = RegKey::predef(HKEY_CURRENT_USER)
            .create_subkey("Environment")
            .unwrap();
        let mut random = [0_u8; 8];
        getrandom::fill(&mut random).unwrap();
        let name = format!("DWO_TEST_API_KEY_{:016X}", u64::from_le_bytes(random));
        let var = TemporaryVariable { key, name };
        var.key.set_value(&var.name, &"first-test-key").unwrap();
        let client = BaseClient::new(ProviderConfig {
            base_url: "http://127.0.0.1:9".into(),
            api_key_env: Some(var.name.clone()),
            api_key_ref: None,
            api_key: None,
            headers: BTreeMap::new(),
            request: Default::default(),
            extra_body: Map::new(),
        })
        .unwrap();
        assert_eq!(
            client.request_headers().unwrap()[AUTHORIZATION],
            "Bearer first-test-key"
        );
        var.key.set_value(&var.name, &"second-test-key").unwrap();
        assert_eq!(
            client.request_headers().unwrap()[AUTHORIZATION],
            "Bearer second-test-key"
        );
        var.key.delete_value(&var.name).unwrap();
        assert!(matches!(
            client.request_headers(),
            Err(ModelClientError::MissingApiKey(_))
        ));
    }
}

struct RequestByteCount<'a> {
    bytes: u64,
    cancellation: &'a CancellationToken,
}

impl Write for RequestByteCount<'_> {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        if self.cancellation.is_cancelled() {
            return Err(std::io::Error::other("request encoding cancelled"));
        }
        self.bytes = self
            .bytes
            .checked_add(bytes.len() as u64)
            .ok_or_else(|| std::io::Error::other("request body is too large"))?;
        Ok(bytes.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

struct CancelableDuplexWriter<'a> {
    handle: tokio::runtime::Handle,
    writer: tokio::io::DuplexStream,
    cancellation: &'a CancellationToken,
}

impl Write for CancelableDuplexWriter<'_> {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        use tokio::io::AsyncWriteExt;
        self.handle.block_on(async {
            tokio::select! {
                biased;
                _ = self.cancellation.cancelled() => {
                    Err(std::io::Error::new(
                        std::io::ErrorKind::BrokenPipe,
                        "request upload cancelled",
                    ))
                }
                result = self.writer.write(buf) => result,
            }
        })
    }

    fn flush(&mut self) -> std::io::Result<()> {
        use tokio::io::AsyncWriteExt;
        self.handle.block_on(async {
            tokio::select! {
                biased;
                _ = self.cancellation.cancelled() => {
                    Err(std::io::Error::new(
                        std::io::ErrorKind::BrokenPipe,
                        "request upload cancelled",
                    ))
                }
                result = self.writer.flush() => result,
            }
        })
    }
}

impl BaseClient {
    pub fn new(provider: ProviderConfig) -> Result<Self, ModelClientError> {
        let endpoint = provider.responses_endpoint()?;
        let mut headers = HeaderMap::new();
        headers.insert(CONTENT_TYPE, HeaderValue::from_static("application/json"));
        for (name, value) in &provider.headers {
            let name = HeaderName::from_bytes(name.as_bytes()).map_err(|error| {
                ModelClientError::config(format!("invalid provider header {name}: {error}"))
            })?;
            let value = HeaderValue::from_str(value).map_err(|error| {
                ModelClientError::config(format!("invalid provider header value: {error}"))
            })?;
            headers.insert(name, value);
        }
        if provider.api_key.is_some()
            && let Some(api_key) = provider.resolve_api_key()?
        {
            headers.insert(AUTHORIZATION, authorization_header(&api_key)?);
        }
        #[cfg(windows)]
        if let Some(name) = provider.api_key_env.as_deref() {
            // Record persistent variables even before this client makes its first request.
            let _ = crate::credential_env::read(name);
        }
        crate::ensure_tls_provider();
        Ok(Self {
            provider,
            endpoint,
            headers,
            image_file_ids: Mutex::new(BoundedImageFileCache::default()),
        })
    }

    fn http_client(&self) -> Result<&Client, ModelClientError> {
        shared_http_client()
    }

    fn request_headers(&self) -> Result<HeaderMap, ModelClientError> {
        let mut headers = self.headers.clone();
        if self.provider.api_key.is_none()
            && let Some(api_key) = self.provider.resolve_api_key()?
        {
            headers.insert(AUTHORIZATION, authorization_header(&api_key)?);
        }
        Ok(headers)
    }

    /// Stream a model request. Pass `tools` for a tool-ful turn request or
    /// `None` for a tool-less internal request. Deltas are forwarded to
    /// `events` when a client is watching and discarded otherwise.
    pub async fn request(
        &self,
        model: &ModelConfig,
        messages: &dwo_context::ContextMessages,
        tools: Option<&[Value]>,
        reasoning: Option<&str>,
        events: Option<&mpsc::Sender<ModelStreamEvent>>,
        cancellation: &CancellationToken,
    ) -> Result<ModelReply, ModelClientError> {
        self.request_with_cache_key(
            model,
            messages,
            tools,
            reasoning,
            events,
            cancellation,
            None,
        )
        .await
    }

    /// Same as [`BaseClient::request`], with an optional stable prompt-cache
    /// routing key for OpenAI-compatible providers.
    pub async fn request_with_cache_key(
        &self,
        model: &ModelConfig,
        messages: &dwo_context::ContextMessages,
        tools: Option<&[Value]>,
        reasoning: Option<&str>,
        events: Option<&mpsc::Sender<ModelStreamEvent>>,
        cancellation: &CancellationToken,
        cache_key: Option<&str>,
    ) -> Result<ModelReply, ModelClientError> {
        let headers = self.request_headers()?;
        let tools = match tools {
            Some(tools) => provider_tools(tools, &model.hosted_tools)?,
            None => Vec::new(),
        };
        let parameters = self.request_parameters(model, &tools, reasoning, cache_key)?;
        drop(tools);
        // Project remote image references before both the Content-Length
        // calculation and the body encoding so the two always agree.
        let messages = self
            .prepare_image_file_refs(model, messages, &headers, events, cancellation)
            .await?;
        let allow_image_input = model.capabilities.supports_image_input();
        #[derive(serde::Serialize)]
        struct RequestBody<'a> {
            #[serde(flatten)]
            parameters: &'a Map<String, Value>,
            input: ProviderInput<'a>,
        }
        let has_images = messages
            .entries()
            .iter()
            .any(|entry| entry.descriptor.contains_images);
        let (body, content_length) = if !has_images && messages.tokens() < 64_000 {
            if cancellation.is_cancelled() {
                return Err(ModelClientError::Cancelled);
            }
            let payload = RequestBody {
                parameters: &parameters,
                input: ProviderInput {
                    messages: &messages,
                    allow_image_input,
                },
            };
            let encoded = serde_json::to_vec(&payload)
                .map_err(|error| ModelClientError::protocol(error.to_string()))?;
            let len = encoded.len() as u64;
            (Body::from(encoded), len)
        } else {
            let encoding_cancellation = cancellation.clone();
            let handle = tokio::runtime::Handle::current();
            let (writer, reader) = tokio::io::duplex(64 * 1024);
            let (length_tx, length_rx) = oneshot::channel();
            tokio::task::spawn_blocking(move || {
                let body = RequestBody {
                    parameters: &parameters,
                    input: ProviderInput {
                        messages: &messages,
                        allow_image_input,
                    },
                };
                let mut count = RequestByteCount {
                    bytes: 0,
                    cancellation: &encoding_cancellation,
                };
                let length = (|| -> std::io::Result<u64> {
                    serde_json::to_writer(&mut count, &parameters)?;
                    let input = body.input.encoded_len(&encoding_cancellation)?;
                    // Parameters already include the outer braces; insert the
                    // final input member before their closing brace.
                    Ok(count.bytes + u64::from(!parameters.is_empty()) + 8 + input)
                })();
                let length = match length {
                    Ok(length) => length,
                    Err(error) => {
                        let error = if encoding_cancellation.is_cancelled() {
                            ModelClientError::Cancelled
                        } else {
                            ModelClientError::protocol(error.to_string())
                        };
                        let _ = length_tx.send(Err(error));
                        return;
                    }
                };
                if length_tx.send(Ok(length)).is_err() {
                    return;
                }
                // Stream each body once. Previously encoded history contributes
                // only its persisted byte counts to the Content-Length calculation.
                let mut writer = BufWriter::with_capacity(
                    16 * 1024,
                    CancelableDuplexWriter {
                        handle,
                        writer,
                        cancellation: &encoding_cancellation,
                    },
                );
                if serde_json::to_writer(&mut writer, &body).is_ok() {
                    let _ = writer.flush();
                }
            });
            let content_length = tokio::select! {
                _ = cancellation.cancelled() => return Err(ModelClientError::Cancelled),
                length = length_rx => length.map_err(|_| ModelClientError::protocol("request encoder stopped before measuring the body"))??,
            };
            let stream_cancellation = cancellation.clone();
            let body = Body::wrap_stream(futures::stream::unfold(
                (
                    ReaderStream::with_capacity(reader, 16 * 1024),
                    stream_cancellation,
                    false,
                ),
                |(mut stream, cancellation, done)| async move {
                    if done {
                        return None;
                    }
                    tokio::select! {
                        biased;
                        _ = cancellation.cancelled() => Some((
                            Err(std::io::Error::new(
                                std::io::ErrorKind::BrokenPipe,
                                "request upload cancelled",
                            )),
                            (stream, cancellation, true),
                        )),
                        next = stream.next() => next.map(|item| (item, (stream, cancellation, false))),
                    }
                },
            ));
            (body, content_length)
        };
        let response = self
            .send(body, content_length, headers, cancellation)
            .await?;
        self.read_stream(response, &model.hosted_tools, events, cancellation)
            .await
    }

    async fn prepare_image_file_refs(
        &self,
        model: &ModelConfig,
        messages: &ContextMessages,
        headers: &HeaderMap,
        events: Option<&mpsc::Sender<ModelStreamEvent>>,
        cancellation: &CancellationToken,
    ) -> Result<ContextMessages, ModelClientError> {
        if !model.capabilities.image {
            return Ok(messages.clone());
        }
        let Some(url) = model.image_file_url.as_deref() else {
            return Ok(messages.clone());
        };
        if !messages
            .entries()
            .iter()
            .any(|entry| entry.descriptor.contains_images)
        {
            return Ok(messages.clone());
        }

        let mut projected = Vec::with_capacity(messages.len());
        let mut failed_count = 0usize;
        let mut first_error = None;
        let mut uploads_enabled = true;

        for entry in messages.entries() {
            let message = entry
                .read()
                .map_err(|error| ModelClientError::Protocol(error.to_string()))?;
            if !message.content.contains_images() {
                projected.push(message);
                continue;
            }

            let mut next = message.clone();
            let mut blocks = Vec::with_capacity(message.content.as_blocks().len());
            for block in message.content.as_blocks() {
                let ContentBlock::Image {
                    mime_type,
                    data,
                    uri,
                    annotations,
                    meta,
                } = block
                else {
                    blocks.push(block.clone());
                    continue;
                };
                if !uploads_enabled {
                    failed_count += 1;
                    blocks.push(block.clone());
                    continue;
                }
                match self
                    .upload_image_file(url, model, mime_type, data, headers, cancellation)
                    .await
                {
                    Ok(file_id) => {
                        let mut meta = meta.clone().unwrap_or_default();
                        let mut dwo = meta
                            .remove("dwo")
                            .and_then(|value| value.as_object().cloned())
                            .unwrap_or_default();
                        dwo.insert("fileId".to_string(), Value::String(file_id));
                        meta.insert("dwo".to_string(), Value::Object(dwo));
                        blocks.push(ContentBlock::Image {
                            mime_type: mime_type.clone(),
                            data: data.clone(),
                            uri: uri.clone(),
                            annotations: annotations.clone(),
                            meta: Some(meta),
                        });
                    }
                    Err(ModelClientError::Cancelled) => {
                        return Err(ModelClientError::Cancelled);
                    }
                    Err(error) => {
                        failed_count += 1;
                        if first_error.is_none() {
                            first_error = Some(format!("{error}"));
                        }
                        // A bad endpoint should not make one upload attempt
                        // per image in the same request.
                        uploads_enabled = false;
                        blocks.push(block.clone());
                    }
                }
            }
            next.content = MessageContent::blocks(blocks);
            projected.push(next);
        }

        if failed_count > 0 {
            emit_stream(
                events,
                ModelStreamEvent::Notice(ModelNotice {
                    category: "image_file_ref_fallback".to_string(),
                    text: "Image file reference failed; using inline images instead.".to_string(),
                    data: json!({
                        "url": url,
                        "count": failed_count,
                        "error": first_error.unwrap_or_default(),
                    }),
                }),
                cancellation,
            )
            .await?;
        }

        Ok(ContextMessages::from(projected))
    }

    async fn upload_image_file(
        &self,
        url: &str,
        model: &ModelConfig,
        mime_type: &str,
        data: &str,
        headers: &HeaderMap,
        cancellation: &CancellationToken,
    ) -> Result<String, ModelClientError> {
        let digest = Sha256::digest(data.as_bytes());
        let hash = format!("{digest:x}");
        let account = headers
            .get(AUTHORIZATION)
            .map_or(&[][..], HeaderValue::as_bytes);
        let account_hash = Sha256::digest(account);
        let cache_key = format!("{url}\u{0}{account_hash:x}\u{0}{hash}");
        {
            let file_ids = self
                .image_file_ids
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            if let Some(file_id) = file_ids.get(&cache_key).cloned() {
                return Ok(file_id);
            }
        }

        let bytes = BASE64
            .decode(data)
            .map_err(|error| ModelClientError::Protocol(format!("decode image: {error}")))?;
        let purpose = match model.family.as_str() {
            "openai" => "vision",
            _ => "user_data",
        };
        let filename = format!("{}.{}", &hash[..16], image_extension(mime_type));
        let part = reqwest::multipart::Part::bytes(bytes)
            .file_name(filename)
            .mime_str(mime_type)
            .map_err(|error| ModelClientError::Protocol(format!("image mime type: {error}")))?;
        let form = reqwest::multipart::Form::new()
            .part("file", part)
            .text("purpose", purpose.to_string());
        let mut headers = headers.clone();
        headers.remove(CONTENT_TYPE);
        let response = tokio::select! {
            _ = cancellation.cancelled() => return Err(ModelClientError::Cancelled),
            response = self.http_client()?.post(url).timeout(self.provider.request.request_timeout()).headers(headers).multipart(form).send() => response?,
        };
        let status = response.status();
        if !status.is_success() {
            let body = cap_error_body(&response.text().await.unwrap_or_default());
            return Err(ModelClientError::ProviderStatus {
                status: status.as_u16(),
                body,
                retry_after_ms: None,
            });
        }
        let payload: Value = response.json().await.map_err(|error| {
            ModelClientError::Protocol(format!("image upload response: {error}"))
        })?;
        let file_id = payload
            .get("id")
            .and_then(Value::as_str)
            .filter(|id| !id.is_empty())
            .ok_or_else(|| {
                ModelClientError::Protocol("image upload response is missing id".to_string())
            })?
            .to_string();
        self.image_file_ids
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .insert(cache_key, file_id.clone());
        Ok(file_id)
    }

    fn request_parameters(
        &self,
        model: &ModelConfig,
        tools: &[Value],
        reasoning: Option<&str>,
        cache_key: Option<&str>,
    ) -> Result<Map<String, Value>, ModelClientError> {
        let mut body = self.provider.extra_body.clone();
        merge_map(&mut body, &model.extra_body);
        if let Some(temperature) = model.temperature {
            body.insert("temperature".to_string(), json!(temperature));
        }
        if let Some(top_p) = model.top_p {
            body.insert("top_p".to_string(), json!(top_p));
        }
        body.insert(
            "max_output_tokens".to_string(),
            json!(model.max_output_tokens),
        );
        let effort = match reasoning {
            Some(value) => ReasoningEffort::parse(value).ok_or_else(|| {
                ModelClientError::config(format!("unknown reasoning effort {value}"))
            })?,
            None => model.reasoning.default,
        };
        if !model.reasoning.efforts.contains(&effort)
            && (reasoning.is_some() || effort != ReasoningEffort::Auto)
        {
            return Err(ModelClientError::config(format!(
                "model {} does not support reasoning effort {}",
                model.model_id,
                effort.as_str()
            )));
        }
        let mut reasoning_body = Map::new();
        if let Some(effort) = effort.wire_value() {
            reasoning_body.insert("effort".to_string(), json!(effort));
        }
        if let Some(summary) = model.reasoning.summary {
            reasoning_body.insert("summary".to_string(), json!(summary.as_str()));
        }
        if !reasoning_body.is_empty() {
            body.insert("reasoning".to_string(), Value::Object(reasoning_body));
        }
        body.insert("model".to_string(), Value::String(model.model_id.clone()));
        if !tools.is_empty() {
            body.insert("tools".to_string(), Value::Array(tools.to_vec()));
        }
        if let Some(configured) = model
            .prompt_cache_key
            .as_deref()
            .map(str::trim)
            .filter(|key| !key.is_empty())
        {
            if configured != "off" {
                let key = if configured == "session" {
                    cache_key.map(str::trim).filter(|key| !key.is_empty())
                } else {
                    Some(configured)
                };
                if let Some(key) = key {
                    body.insert(
                        "prompt_cache_key".to_string(),
                        Value::String(key.to_string()),
                    );
                }
            }
        }
        body.insert("stream".to_string(), Value::Bool(true));
        Ok(body)
    }

    async fn send(
        &self,
        body: Body,
        content_length: u64,
        headers: HeaderMap,
        cancellation: &CancellationToken,
    ) -> Result<Response, ModelClientError> {
        let request = self
            .http_client()?
            .post(self.endpoint.clone())
            .timeout(self.provider.request.request_timeout())
            .headers(headers)
            .header(CONTENT_LENGTH, content_length)
            .body(body)
            .send();
        let response = tokio::select! {
            _ = cancellation.cancelled() => return Err(ModelClientError::Cancelled),
            response = request => response?,
        };
        if response.status().is_success() {
            return Ok(response);
        }
        let status = response.status();
        let retry_after_ms = response
            .headers()
            .get(RETRY_AFTER)
            .and_then(|value| value.to_str().ok())
            .and_then(|value| value.trim().parse::<u64>().ok())
            .map(|seconds| seconds.saturating_mul(1_000));
        let body = response.text().await.unwrap_or_default();
        Err(classify_http_error(status, &body, retry_after_ms))
    }

    async fn read_stream(
        &self,
        response: Response,
        hosted_tools: &[Value],
        events: Option<&mpsc::Sender<ModelStreamEvent>>,
        cancellation: &CancellationToken,
    ) -> Result<ModelReply, ModelClientError> {
        let mut stream = response.bytes_stream().eventsource();
        let mut accumulated = StreamAccumulator::default();
        let mut stream_timer = StreamTimer::default();
        let mut emitted_tool_calls = HashSet::new();
        let mut tool_text_offsets = HashMap::new();
        let mut tool_reasoning_offsets = HashMap::new();
        let mut reasoning_summary_part = None;
        let mut reasoning_content_part = None;
        loop {
            let next = tokio::select! {
                _ = cancellation.cancelled() => return Err(ModelClientError::Cancelled),
                next = tokio::time::timeout(self.provider.request.stream_idle_timeout(), stream.next()) => {
                    next.map_err(|_| ModelClientError::StreamInterrupted {
                        text_chars: accumulated.content.chars().count(),
                        has_tool_calls: !accumulated.output_items.is_empty(),
                    })?
                }
            };
            let Some(event) = next else {
                if accumulated.response.is_some() {
                    break;
                }
                return Err(ModelClientError::StreamInterrupted {
                    text_chars: accumulated.content.chars().count(),
                    has_tool_calls: !accumulated.output_items.is_empty(),
                });
            };
            let event = event.map_err(|_| ModelClientError::StreamInterrupted {
                text_chars: accumulated.content.chars().count(),
                has_tool_calls: !accumulated.output_items.is_empty(),
            })?;
            if event.data == "[DONE]" {
                break;
            }
            let mut payload: Value = serde_json::from_str(&event.data).map_err(|error| {
                ModelClientError::invalid_response(format!("invalid SSE JSON: {error}"))
            })?;
            match payload.get("type").and_then(Value::as_str) {
                Some("response.output_text.delta") => {
                    if let Some(delta) = payload.get("delta").and_then(Value::as_str) {
                        if !delta.is_empty() {
                            stream_timer.on_token(Instant::now());
                        }
                        accumulated.content.push_str(delta);
                        emit_stream(
                            events,
                            ModelStreamEvent::TextDelta(delta.to_string()),
                            cancellation,
                        )
                        .await?;
                    }
                }
                Some("response.output_text.done") => {
                    if let (Some(output_index), Some(content_index), Some(text)) = (
                        payload["output_index"].as_u64(),
                        payload["content_index"].as_u64(),
                        payload["text"].as_str(),
                    ) {
                        accumulated
                            .completed_text_parts
                            .insert((output_index, content_index), text.to_owned());
                    }
                }
                Some(
                    event_type @ ("response.reasoning_summary_text.delta"
                    | "response.reasoning_text.delta"),
                ) => {
                    if let Some(delta) = payload.get("delta").and_then(Value::as_str) {
                        if !delta.is_empty() {
                            stream_timer.on_token(Instant::now());
                        }
                        let part = reasoning_part_key(&payload, event_type);
                        let summary = event_type == "response.reasoning_summary_text.delta";
                        let reasoning_part = if summary {
                            &mut reasoning_summary_part
                        } else {
                            &mut reasoning_content_part
                        };
                        let starts_new_part =
                            reasoning_part.is_some() && part.is_some() && *reasoning_part != part;
                        if starts_new_part {
                            emit_stream(
                                events,
                                ModelStreamEvent::ReasoningDelta("\n\n".to_string()),
                                cancellation,
                            )
                            .await?;
                        }
                        if part.is_some() {
                            *reasoning_part = part;
                        }
                        accumulated.push_reasoning_delta(
                            payload["output_index"].as_u64().unwrap_or(0),
                            summary,
                            starts_new_part,
                            delta,
                        );
                        emit_stream(
                            events,
                            ModelStreamEvent::ReasoningDelta(delta.to_string()),
                            cancellation,
                        )
                        .await?;
                    }
                }
                Some(event_type @ ("response.output_item.added" | "response.output_item.done")) => {
                    if let (Some(index), Some(item)) = (
                        payload.get("output_index").and_then(Value::as_u64),
                        payload.get("item"),
                    ) {
                        let is_hosted_call = item
                            .get("type")
                            .and_then(Value::as_str)
                            .is_some_and(|kind| kind != "function_call" && kind.ends_with("_call"));
                        if event_type == "response.output_item.added"
                            && is_hosted_call
                            && !matches!(
                                item.get("status").and_then(Value::as_str),
                                Some("completed" | "failed" | "cancelled" | "canceled")
                            )
                        {
                            stream_timer.pause(Instant::now());
                        }
                        accumulated.add_output_item(
                            index,
                            item.clone(),
                            event_type == "response.output_item.done",
                        );
                        let text_offset = *tool_text_offsets
                            .entry(index)
                            .or_insert_with(|| accumulated.content.encode_utf16().count());
                        let reasoning_offsets =
                            *tool_reasoning_offsets.entry(index).or_insert_with(|| {
                                (
                                    accumulated.reasoning_content.encode_utf16().count(),
                                    accumulated.reasoning_summary.encode_utf16().count(),
                                )
                            });
                        if is_hosted_call
                            && let Some(id) = item
                                .get("call_id")
                                .or_else(|| item.get("id"))
                                .and_then(Value::as_str)
                                .filter(|id| !id.is_empty())
                        {
                            accumulated
                                .stream_tool_reasoning_offsets
                                .entry(id.to_string())
                                .or_insert(reasoning_offsets);
                        }
                        if event_type == "response.output_item.done"
                            && !emitted_tool_calls.contains(&index)
                            && let Some(mut call) = stream_tool_call(item, hosted_tools)
                        {
                            if item.get("type").and_then(Value::as_str) != Some("function_call") {
                                let reasoning_offset = if reasoning_offsets.0 > 0 {
                                    reasoning_offsets.0
                                } else {
                                    reasoning_offsets.1
                                };
                                call.raw_input["_dwo_text_offset"] = json!(text_offset);
                                call.raw_input["_dwo_reasoning_offset"] = json!(reasoning_offset);
                            }
                            emitted_tool_calls.insert(index);
                            emit_stream(events, ModelStreamEvent::ToolCall(call), cancellation)
                                .await?;
                        }
                    }
                }
                Some("response.function_call_arguments.delta") => {
                    if let (Some(index), Some(delta)) = (
                        payload.get("output_index").and_then(Value::as_u64),
                        payload.get("delta").and_then(Value::as_str),
                    ) {
                        if !delta.is_empty() {
                            stream_timer.on_token(Instant::now());
                        }
                        let _ = accumulated.update_function_arguments(index, delta, true);
                    }
                }
                Some("response.function_call_arguments.done") => {
                    if let (Some(index), Some(arguments)) = (
                        payload.get("output_index").and_then(Value::as_u64),
                        payload.get("arguments").and_then(Value::as_str),
                    ) {
                        let call = accumulated
                            .update_function_arguments(index, arguments, false)
                            .and_then(|item| stream_tool_call(item, hosted_tools));
                        if !emitted_tool_calls.contains(&index)
                            && let Some(call) = call
                        {
                            emitted_tool_calls.insert(index);
                            emit_stream(events, ModelStreamEvent::ToolCall(call), cancellation)
                                .await?;
                        }
                    }
                }
                Some(event_type @ ("response.completed" | "response.incomplete")) => {
                    let completed = event_type == "response.completed";
                    if let Some(response) = payload.get_mut("response") {
                        if completed {
                            accumulated.restore_missing_reasoning(response);
                        }
                        accumulated.response = Some(response.take());
                    }
                    break;
                }
                Some("response.failed") => {
                    return Err(ModelClientError::invalid_response(format!(
                        "response failed: {}",
                        payload.get("response").unwrap_or(&payload)
                    )));
                }
                Some(event_type) => {
                    let Some(status) = provider_tool_event_state(event_type) else {
                        continue;
                    };
                    if status == "in_progress" {
                        stream_timer.pause(Instant::now());
                    }
                    let _ = accumulated.set_output_item_status(
                        payload.get("output_index").and_then(Value::as_u64),
                        payload.get("item_id").and_then(Value::as_str),
                        status,
                    );
                }
                None => {}
            }
        }
        let stream_duration_ms = stream_timer.finish(Instant::now());
        let mut reply = accumulated.finish()?;
        reply.stream_duration_ms = stream_duration_ms;
        Ok(reply)
    }
}

/// Measures active token-streaming duration from the first streamed token delta
/// to stream completion, pausing across provider-hosted tool executions and
/// post-tool re-prefill.
#[derive(Default)]
struct StreamTimer {
    segment_start: Option<Instant>,
    accumulated: Duration,
    delta_count: usize,
}

impl StreamTimer {
    fn on_token(&mut self, now: Instant) {
        self.delta_count += 1;
        self.segment_start.get_or_insert(now);
    }

    fn pause(&mut self, now: Instant) {
        if let Some(start) = self.segment_start.take() {
            self.accumulated += now.saturating_duration_since(start);
        }
    }

    fn finish(mut self, now: Instant) -> Option<u64> {
        self.pause(now);
        let ms = self.accumulated.as_millis() as u64;
        if self.delta_count == 0 || (self.delta_count < 2 && ms < 50) {
            return None;
        }
        (ms > 0).then_some(ms)
    }
}

fn reasoning_part_key(payload: &Value, event_type: &str) -> Option<(String, u64, &'static str)> {
    let item_id = payload
        .get("item_id")
        .and_then(Value::as_str)
        .map(str::to_string)
        .or_else(|| {
            payload
                .get("output_index")
                .and_then(Value::as_u64)
                .map(|index| index.to_string())
        })?;
    if event_type == "response.reasoning_summary_text.delta" {
        payload
            .get("summary_index")
            .and_then(Value::as_u64)
            .map(|index| (item_id, index, "summary"))
    } else {
        payload
            .get("content_index")
            .and_then(Value::as_u64)
            .map(|index| (item_id, index, "content"))
    }
}

fn merge_map(target: &mut Map<String, Value>, source: &Map<String, Value>) {
    for (key, value) in source {
        match (target.get_mut(key), value) {
            (Some(Value::Object(target)), Value::Object(source)) => merge_map(target, source),
            _ => {
                target.insert(key.clone(), value.clone());
            }
        }
    }
}

fn cap_error_body(body: &str) -> String {
    const LIMIT: usize = 8_000;
    if body.len() <= LIMIT {
        return body.to_string();
    }
    let mut end = LIMIT;
    while !body.is_char_boundary(end) {
        end -= 1;
    }
    format!("{}...", &body[..end])
}

fn image_extension(mime_type: &str) -> &'static str {
    match mime_type {
        "image/jpeg" | "image/jpg" => "jpg",
        "image/png" => "png",
        "image/gif" => "gif",
        "image/webp" => "webp",
        _ => "bin",
    }
}

pub(crate) fn classify_http_error(
    status: StatusCode,
    body: &str,
    retry_after_ms: Option<u64>,
) -> ModelClientError {
    let body = cap_error_body(body);
    if matches!(status, StatusCode::UNAUTHORIZED | StatusCode::FORBIDDEN) {
        return ModelClientError::Authentication {
            status: status.as_u16(),
            body,
        };
    }
    if status == StatusCode::TOO_MANY_REQUESTS {
        return ModelClientError::RateLimited {
            body,
            retry_after_ms,
        };
    }
    if is_context_length_error(&body) {
        return ModelClientError::ContextLengthExceeded {
            status: status.as_u16(),
            body,
        };
    }
    if status.is_client_error() && !matches!(status.as_u16(), 408 | 409 | 425) {
        return ModelClientError::InvalidRequest {
            status: status.as_u16(),
            body,
        };
    }
    ModelClientError::ProviderStatus {
        status: status.as_u16(),
        body,
        retry_after_ms,
    }
}

fn is_context_length_error(body: &str) -> bool {
    let body = body.to_ascii_lowercase();
    body.contains("context_length_exceeded")
        || body.contains("maximum context length")
        || (body.contains("context length") && body.contains("exceed"))
        || (body.contains("context window") && body.contains("token"))
        || (body.contains("input token")
            && (body.contains("too long") || body.contains("maximum") || body.contains("exceed")))
        // Some Responses gateways cap the number of `input` items (for example
        // "Maximum of 1000 items allowed in input"). Use the same strict
        // parser as the budget builder so a token-limit body that merely
        // mentions "items" cannot be misclassified.
        || crate::parse_input_item_limit(&body).is_some()
}

async fn emit_stream(
    events: Option<&mpsc::Sender<ModelStreamEvent>>,
    event: ModelStreamEvent,
    cancellation: &CancellationToken,
) -> Result<(), ModelClientError> {
    let Some(events) = events else {
        return Ok(());
    };
    let reasoning = matches!(&event, ModelStreamEvent::ReasoningDelta(_));
    match event {
        ModelStreamEvent::TextDelta(text) | ModelStreamEvent::ReasoningDelta(text) => {
            let mut remaining = text.as_str();
            while !remaining.is_empty() {
                let mut end = remaining.len().min(16 * 1024);
                while !remaining.is_char_boundary(end) {
                    end -= 1;
                }
                let chunk = remaining[..end].to_string();
                let chunk = if reasoning {
                    ModelStreamEvent::ReasoningDelta(chunk)
                } else {
                    ModelStreamEvent::TextDelta(chunk)
                };
                tokio::select! {
                    _=cancellation.cancelled()=>return Err(ModelClientError::Cancelled),
                    _=events.send(chunk)=>{}
                }
                remaining = &remaining[end..];
            }
        }
        call => {
            tokio::select! {
                _=cancellation.cancelled()=>return Err(ModelClientError::Cancelled),
                _=events.send(call)=>{}
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod http_error_tests {
    use super::*;

    #[test]
    fn classifies_only_explicit_context_errors_for_compaction_recovery() {
        assert!(matches!(
            classify_http_error(
                StatusCode::BAD_REQUEST,
                r#"{"error":{"code":"context_length_exceeded"}}"#,
                None,
            ),
            ModelClientError::ContextLengthExceeded { .. }
        ));
        assert!(matches!(
            classify_http_error(
                StatusCode::BAD_REQUEST,
                r#"{"error":{"type":"api_error","message":"The parameter `input` specified in the request are not valid: Invalid input: Maximum of 1000 items allowed in input."}}"#,
                None,
            ),
            ModelClientError::ContextLengthExceeded { .. }
        ));
        assert!(matches!(
            classify_http_error(
                StatusCode::BAD_REQUEST,
                "unsupported thinking parameter",
                None,
            ),
            ModelClientError::InvalidRequest { .. }
        ));
        assert!(matches!(
            classify_http_error(StatusCode::UNAUTHORIZED, "bad key", None),
            ModelClientError::Authentication { .. }
        ));
    }
}
