use async_trait::async_trait;
use dwo_context::ContextMessages;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::sync::mpsc;
use tokio_util::sync::CancellationToken;

use crate::ModelClientError;

#[derive(Debug, Clone)]
pub struct ModelSelection {
    pub model: String,
    pub reasoning: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ModelLimits {
    pub context_window_tokens: u64,
    pub max_output_tokens: u32,
    pub max_input_tokens: u64,
    pub compact_trigger_tokens: u64,
    /// Token line where a background compaction may start, or `None` when the
    /// feature is off or the window leaves no room to run ahead of the hard
    /// trigger.
    pub compact_soft_trigger_tokens: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ModelStreamEvent {
    TextDelta(String),
    ReasoningDelta(String),
    ToolCall(StreamToolCall),
    Notice(ModelNotice),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ModelNotice {
    pub category: String,
    pub text: String,
    pub data: Value,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct StreamToolCall {
    pub tool_call_id: String,
    pub tool_name: String,
    pub raw_input: Value,
    pub status: String,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct ModelUsage {
    pub input_tokens: u64,
    /// Input tokens served from the provider's prompt cache, when reported.
    /// DeepSeek calls this `prompt_cache_hit_tokens`; OpenAI reports it under
    /// `input_tokens_details.cached_tokens`.
    #[serde(default)]
    pub cached_tokens: u64,
    pub output_tokens: u64,
    pub total_tokens: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FinishReason {
    Stop,
    ToolCalls,
    Length,
    Other(String),
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ModelReply {
    pub content: String,
    /// Provider-authored summary for models whose underlying reasoning is hidden or encrypted.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reasoning: Option<String>,
    /// Plaintext reasoning content explicitly exposed by the model.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reasoning_content: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub tool_calls: Vec<Value>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub remote_tool_calls: Vec<Value>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub output_items: Vec<Value>,
    pub finish_reason: FinishReason,
    pub usage: ModelUsage,
    /// Active token-streaming duration in milliseconds (first streamed token
    /// delta to stream completion, excluding prefill/TTFT and provider-hosted
    /// tool execution pauses).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stream_duration_ms: Option<u64>,
}

impl ModelReply {
    pub fn transcript_reasoning(&self) -> Option<String> {
        self.reasoning_content
            .as_ref()
            .filter(|text| !text.is_empty())
            .or_else(|| self.reasoning.as_ref().filter(|text| !text.is_empty()))
            .cloned()
    }

    /// Return item-first Responses output. The fallback keeps lightweight test
    /// clients and custom implementations on the same context contract.
    pub fn context_output_items(&self) -> Vec<Value> {
        if !self.output_items.is_empty() {
            return self.output_items.clone();
        }
        let mut items = Vec::new();
        if let Some(reasoning) = self.reasoning.as_ref().filter(|text| !text.is_empty()) {
            items.push(json!({
                "type": "reasoning",
                "summary": [{"type": "summary_text", "text": reasoning}],
            }));
        }
        if !self.content.is_empty() {
            items.push(json!({
                "type": "message",
                "role": "assistant",
                "status": "completed",
                "content": [{"type": "output_text", "text": self.content}],
            }));
        }
        items.extend(self.tool_calls.iter().map(|call| {
            let arguments = call.get("arguments").cloned().unwrap_or_else(|| json!({}));
            json!({
                "type": "function_call",
                "call_id": call.get("id").and_then(Value::as_str).unwrap_or_default(),
                "name": call.get("name").and_then(Value::as_str).unwrap_or_default(),
                "arguments": match arguments {
                    Value::String(value) => value,
                    value => value.to_string(),
                },
            })
        }));
        items
    }
}

#[async_trait]
pub trait ModelClient: Send + Sync {
    fn model_limits(&self, model: &str) -> Result<ModelLimits, ModelClientError>;

    /// Stable configured provider-instance identity for context ownership.
    fn provider_id(&self, _model: &str) -> Result<String, ModelClientError> {
        Ok("default".to_string())
    }

    /// Stable response-compatibility identity for provider-native context items.
    fn context_owner_id(&self, model: &str) -> Result<String, ModelClientError> {
        self.provider_id(model)
    }

    fn supports_image_input(&self, _model: &str) -> Result<bool, ModelClientError> {
        Ok(false)
    }

    /// Return the reasoning modes configured for a model, in configuration order.
    ///
    /// Clients that do not expose a model catalog may return an empty list;
    /// callers should then use the provider's implicit default.
    fn reasoning_modes(&self, _model: &str) -> Result<Vec<String>, ModelClientError> {
        Ok(Vec::new())
    }

    fn validate_selection(&self, _selection: &ModelSelection) -> Result<(), ModelClientError> {
        Ok(())
    }

    /// Run a streaming model request.
    ///
    /// Pass `tools` for a tool-ful turn request, or `None` for a tool-less
    /// request (compaction summaries and session titles). Deltas are forwarded
    /// to `events` when a client is watching.
    async fn request(
        &self,
        selection: ModelSelection,
        messages: &ContextMessages,
        tools: Option<&[Value]>,
        events: Option<mpsc::Sender<ModelStreamEvent>>,
        cancellation: CancellationToken,
    ) -> Result<ModelReply, ModelClientError>;

    /// Run a streaming model request with a stable prompt-cache routing key.
    ///
    /// OpenAI-compatible providers use `prompt_cache_key` to keep requests
    /// with the same conversation prefix on the same cache shard. Providers
    /// that do not support the field simply ignore the hint; the default
    /// implementation delegates to [`ModelClient::request`].
    async fn request_with_cache_key(
        &self,
        selection: ModelSelection,
        messages: &ContextMessages,
        tools: Option<&[Value]>,
        events: Option<mpsc::Sender<ModelStreamEvent>>,
        cancellation: CancellationToken,
        cache_key: Option<&str>,
    ) -> Result<ModelReply, ModelClientError> {
        let _ = cache_key;
        self.request(selection, messages, tools, events, cancellation)
            .await
    }
}
