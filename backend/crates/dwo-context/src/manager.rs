use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::sync::Arc;

use crate::compaction::CompactionPlan;
use crate::env_watcher::{DynamicEnvironmentSnapshot, EnvWatcherState};
use crate::prompt::{PromptBuildError, SystemPromptBlock, SystemPromptBuilder};
use crate::{
    ContextMessage, ContextMessages, MessageContent, MessageEntry, MessageKind, ToolResultRecord,
    estimate_message_tokens, estimate_tool_tokens,
};

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct LastRequestUsage {
    pub input_tokens: u64,
    #[serde(default, skip_serializing_if = "is_zero")]
    pub cached_tokens: u64,
    pub output_tokens: u64,
    /// Active token-streaming duration in milliseconds (first streamed token
    /// delta to stream completion, excluding TTFT/prefill and hosted-tool wait).
    #[serde(default, skip_serializing_if = "is_zero")]
    pub duration_ms: u64,
}

impl LastRequestUsage {
    pub fn is_empty(&self) -> bool {
        self.input_tokens == 0 && self.output_tokens == 0
    }
}

fn is_zero(value: &u64) -> bool {
    *value == 0
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct SessionUsage {
    /// Provider-reported context tokens plus estimated changes since the response.
    #[serde(default)]
    pub current_tokens: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub total_tokens: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub estimated_tokens_at_last_response: Option<u64>,
    /// Raw provider-reported token counts for the most recent completed request.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_request: Option<LastRequestUsage>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_model: Option<String>,
    /// Reasoning mode paired with the last successful model request.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last_reasoning: Option<String>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct CompactionState {
    pub count: u64,
    pub summary: Option<String>,
}

/// Last model-visible budget for resuming an interrupted turn. This metadata
/// is checkpointed with the messages and is never part of model input.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PersistentTiming {
    pub turn_id: String,
    pub compaction_count: u64,
    pub anchor_ms: i64,
    pub last_time_ms: Option<i64>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct SessionContext {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub persistent_timing: Option<PersistentTiming>,
    #[serde(default)]
    pub system_prompt: Arc<SystemPromptBlock>,
    #[serde(default)]
    pub messages: ContextMessages,
    /// Provider instance for which the mutable model context is normalized.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub provider: Option<String>,
    #[serde(default)]
    pub usage: SessionUsage,
    #[serde(default)]
    pub compaction: CompactionState,
    #[serde(default)]
    pub env_watcher: Arc<EnvWatcherState>,
}

impl SessionContext {
    /// A cold load must keep the prefix that was actually sent. A mode delta
    /// can be newer than the system prompt until the next compaction.
    pub fn persistent_prefix(&self) -> bool {
        self.system_prompt
            .snapshot
            .as_ref()
            .is_some_and(|s| s.persistent)
    }

    pub fn persistent_mode(&self) -> bool {
        self.messages
            .entries()
            .iter()
            .rev()
            .find_map(|entry| match entry.descriptor.kind {
                MessageKind::PersistentMode(enabled) => Some(enabled),
                _ => None,
            })
            .unwrap_or_else(|| self.persistent_prefix())
    }

    pub fn with_system_prompt(system_prompt: SystemPromptBlock) -> Self {
        let baseline = system_prompt
            .snapshot
            .as_ref()
            .map(|snapshot| snapshot.dynamic());
        Self {
            messages: vec![ContextMessage::system(system_prompt.content.clone())].into(),
            env_watcher: Arc::new(EnvWatcherState { baseline }),
            system_prompt: Arc::new(system_prompt),
            ..Self::default()
        }
    }
}

#[derive(Debug, Clone)]
pub struct ContextManager {
    context: SessionContext,
    message_tokens: u64,
    normalized: Option<(String, bool, usize)>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum PendingContextMessage {
    User(MessageContent),
    Internal(MessageContent),
}

#[derive(Debug, Clone, PartialEq)]
pub struct PendingMessageBatch {
    pub messages: Vec<PendingContextMessage>,
    pub should_continue: bool,
}

impl ContextManager {
    pub fn new(context: SessionContext) -> Self {
        let mut context = context;
        if context.system_prompt.is_initialized()
            && context
                .messages
                .descriptor(0)
                .is_none_or(|message| message.role != crate::MessageRole::System)
        {
            context.messages.insert(
                0,
                ContextMessage::system(context.system_prompt.content.clone()),
            );
        }
        let message_tokens = context.messages.tokens();
        Self {
            context,
            message_tokens,
            normalized: None,
        }
    }

    pub fn initialize(builder: &SystemPromptBuilder) -> Result<Self, PromptBuildError> {
        Ok(Self::new(SessionContext::with_system_prompt(
            builder.build_initial()?,
        )))
    }

    pub fn context(&self) -> &SessionContext {
        &self.context
    }

    pub fn into_context(self) -> SessionContext {
        self.context
    }

    pub fn system_prompt(&self) -> &str {
        &self.context.system_prompt.content
    }

    pub fn model_messages(&self) -> &ContextMessages {
        &self.context.messages
    }

    /// Copy-on-write references to every message, cheap enough to keep as a
    /// snapshot while a compaction runs in the background.
    pub fn snapshot_entries(&self) -> Vec<MessageEntry> {
        self.context.messages.entries().to_vec()
    }

    /// True when `snapshot` is still an untouched prefix of this context.
    ///
    /// Descriptors are created once per message and never replaced, so pointer
    /// identity is enough: it survives appends, commit rebinding, and
    /// copy-on-write clones, and it fails as soon as a repair, a provider
    /// normalization, or a system-prompt replacement rewrites history.
    pub fn keeps_prefix(&self, snapshot: &[MessageEntry]) -> bool {
        snapshot.len() <= self.context.messages.len()
            && snapshot
                .iter()
                .zip(self.context.messages.entries())
                .all(|(left, right)| Arc::ptr_eq(&left.descriptor, &right.descriptor))
    }

    /// Append references produced while a background compaction was running,
    /// keeping their shared bodies and descriptor token counts intact.
    pub fn extend_entries(&mut self, entries: impl IntoIterator<Item = MessageEntry>) {
        for entry in entries {
            self.message_tokens = self.message_tokens.saturating_add(entry.descriptor.tokens);
            self.context.messages.entries_mut().push(entry);
        }
    }

    /// Close tool calls that have no matching result, so a session interrupted
    /// mid-tool can be sent to the provider again.
    pub fn close_orphan_tool_calls(&mut self, reason: &str) -> std::io::Result<Vec<String>> {
        let (messages, repaired) = self.context.messages.close_orphan_tool_calls(reason)?;
        let changed = !repaired.is_empty()
            || messages.len() != self.context.messages.len()
            || !messages
                .entries()
                .iter()
                .zip(self.context.messages.entries())
                .all(|(left, right)| Arc::ptr_eq(&left.descriptor, &right.descriptor));
        if changed {
            // Even when there was no missing result, the repair can move an
            // existing result back next to its call. Keep that normalized order.
            self.context.messages = messages;
            self.normalized = None;
            self.recalculate_message_tokens();
        }
        Ok(repaired)
    }

    pub fn replace_system_prompt(&mut self, prompt: SystemPromptBlock) {
        let unchanged = self.context.system_prompt.is_initialized()
            && self.context.system_prompt.content == prompt.content
            && self.context.messages.entries().first().is_some_and(|e| {
                e.descriptor.role == crate::MessageRole::System
                    && e.read()
                        .ok()
                        .is_some_and(|m| m.content.as_text() == Some(prompt.content.as_str()))
            });
        self.context.env_watcher = Arc::new(EnvWatcherState {
            baseline: prompt.snapshot.as_ref().map(|snapshot| snapshot.dynamic()),
        });
        self.context.system_prompt = Arc::new(prompt);
        if unchanged {
            return;
        }
        self.normalized = None;
        if let Some(index) = self
            .context
            .messages
            .entries()
            .iter()
            .position(|entry| entry.descriptor.role == crate::MessageRole::System)
        {
            self.context.messages.entries_mut()[index] = MessageEntry::resident(
                ContextMessage::system(self.context.system_prompt.content.clone()),
            );
        } else {
            self.context.messages.insert(
                0,
                ContextMessage::system(self.context.system_prompt.content.clone()),
            );
        }
        self.recalculate_message_tokens();
    }

    pub fn contains_images(&self) -> bool {
        self.context
            .messages
            .entries()
            .iter()
            .any(|entry| entry.descriptor.contains_images)
    }

    pub fn append_user(&mut self, content: impl Into<MessageContent>) {
        self.extend_messages([ContextMessage::user(content)]);
    }

    pub fn append_internal(&mut self, kind: MessageKind, content: impl Into<MessageContent>) {
        self.extend_messages([ContextMessage::internal(kind, content)]);
    }

    pub fn append_assistant(&mut self, content: impl Into<String>, tool_calls: Vec<Value>) {
        self.append_assistant_with_reasoning(content, None, tool_calls);
    }

    pub fn append_assistant_with_reasoning(
        &mut self,
        content: impl Into<String>,
        reasoning: Option<String>,
        tool_calls: Vec<Value>,
    ) {
        let content = content.into();
        self.extend_messages([ContextMessage::assistant_with_reasoning(
            content, reasoning, tool_calls,
        )]);
    }

    pub fn append_response_items(
        &mut self,
        provider: impl Into<String>,
        response_items: Vec<Value>,
    ) {
        let provider = provider.into();
        self.extend_messages(response_items.into_iter().map(|item| {
            let owner =
                ContextMessage::response_item_requires_provider(&item).then(|| provider.clone());
            ContextMessage::response_item(item, owner)
        }));
    }

    pub fn append_tool(&mut self, result: ToolResultRecord) {
        let messages = std::iter::once(ContextMessage::tool(&result))
            .chain(result.model_context.into_iter().map(ContextMessage::user));
        self.extend_messages(messages);
    }

    pub fn append_summary(&mut self, summary: impl Into<MessageContent>) {
        self.extend_messages([ContextMessage::summary(summary)]);
    }

    pub fn append_tool_batch(&mut self, results: impl IntoIterator<Item = ToolResultRecord>) {
        let results = results.into_iter().collect::<Vec<_>>();
        let mut messages = Vec::with_capacity(results.len());
        messages.extend(results.iter().map(ContextMessage::tool));
        messages.extend(
            results
                .into_iter()
                .flat_map(|result| result.model_context)
                .map(ContextMessage::user),
        );
        self.extend_messages(messages);
    }

    pub fn append_pending(&mut self, batch: PendingMessageBatch) -> bool {
        for message in batch.messages {
            match message {
                PendingContextMessage::User(content) => {
                    self.append_user(content);
                }
                PendingContextMessage::Internal(content) => {
                    self.append_internal(MessageKind::Runtime, content);
                }
            }
        }
        batch.should_continue
    }

    pub fn record_model_success(&mut self, model: impl Into<String>, reasoning: Option<String>) {
        self.context.usage.last_model = Some(model.into());
        self.context.usage.last_reasoning = reasoning;
    }

    pub fn record_model_usage(&mut self, total_tokens: u64, tools: &[Value]) {
        self.context.usage.total_tokens = (total_tokens > 0).then_some(total_tokens);
        self.context.usage.estimated_tokens_at_last_response = (total_tokens > 0).then(|| {
            self.message_tokens
                .saturating_add(estimate_tool_tokens(tools))
        });
        self.refresh_usage(tools);
    }

    /// Record provider-reported usage for the latest model request.
    ///
    /// Single-step requests calibrate persistent context occupancy. Requests
    /// with provider-hosted tool calls return the billed sum across internal
    /// inference steps, so keep the previous calibration baseline plus local
    /// message deltas instead of letting cumulative billing inflate context
    /// occupancy or trigger false compaction.
    pub fn record_last_request_usage(
        &mut self,
        request: LastRequestUsage,
        total_tokens: u64,
        has_hosted_tools: bool,
        tools: &[Value],
    ) {
        self.context.usage.last_request = (!request.is_empty()).then_some(request);
        if has_hosted_tools {
            self.refresh_usage(tools);
        } else {
            self.record_model_usage(total_tokens, tools);
        }
    }

    /// Permanently normalize stored model context for the selected provider and
    /// input capabilities. Returns whether any persisted item changed.
    pub fn normalize_for_selection(
        &mut self,
        provider: &str,
        assumed_source_provider: Option<&str>,
        allow_image_input: bool,
    ) -> std::io::Result<bool> {
        let previous_provider = self.context.provider.clone();
        let source_provider = self
            .context
            .provider
            .as_deref()
            .or(assumed_source_provider)
            .unwrap_or(provider)
            .to_string();
        let provider_changed = source_provider != provider;
        let mut changed = previous_provider.as_deref() != Some(provider);
        let start = self
            .normalized
            .as_ref()
            .filter(|(owner, images, _)| owner == provider && *images == allow_image_input)
            .map(|(_, _, count)| *count)
            .unwrap_or(0);
        let mut entries = Vec::with_capacity(self.context.messages.len());
        for (index, original) in self.context.messages.entries().iter().enumerate() {
            let mut entry = original.clone();
            if index >= start {
                if entry.descriptor.provider.is_none() && entry.descriptor.provider_owned {
                    Arc::make_mut(&mut entry.descriptor).provider = Some(source_provider.clone());
                    changed = true;
                }
                if provider_changed && entry.descriptor.provider_owned {
                    changed = true;
                    continue;
                }
                if !allow_image_input && entry.descriptor.contains_images {
                    changed = true;
                    let Some(projected) = entry.read()?.project_for_image_input(false) else {
                        continue;
                    };
                    entry = MessageEntry::resident(projected);
                }
            }
            entries.push(entry);
        }
        self.context.messages = ContextMessages::from_entries(entries);
        self.context.provider = Some(provider.to_string());
        self.normalized = Some((
            provider.to_string(),
            allow_image_input,
            self.context.messages.len(),
        ));
        if changed {
            self.recalculate_message_tokens();
        }
        Ok(changed)
    }

    pub fn refresh_usage(&mut self, tools: &[Value]) -> u64 {
        let estimate = self
            .message_tokens
            .saturating_add(estimate_tool_tokens(tools));
        let tokens = match (
            self.context.usage.total_tokens,
            self.context.usage.estimated_tokens_at_last_response,
        ) {
            (Some(total), Some(baseline)) if estimate >= baseline => {
                total.saturating_add(estimate - baseline)
            }
            (Some(total), Some(baseline)) => total.saturating_sub(baseline - estimate),
            _ => estimate,
        };
        self.context.usage.current_tokens = tokens;
        tokens
    }

    /// Refresh derived usage and return a persistence-ready context snapshot.
    pub fn checkpoint(&mut self, tools: &[Value]) -> SessionContext {
        self.refresh_usage(tools);
        self.context.clone()
    }

    fn should_compact(&self, trigger_tokens: u64) -> bool {
        trigger_tokens > 0 && self.context.usage.current_tokens >= trigger_tokens
    }

    /// Refresh the complete request estimate and report whether compaction is due.
    pub fn compaction_due(&mut self, trigger_tokens: u64, tools: &[Value]) -> bool {
        self.refresh_usage(tools);
        self.should_compact(trigger_tokens)
    }

    /// Scan mutable profile/environment state at a model-step boundary.
    pub fn refresh_environment(
        &mut self,
        builder: &SystemPromptBuilder,
    ) -> Result<usize, PromptBuildError> {
        let current = builder.scan_dynamic()?;
        Ok(self.refresh_environment_snapshot(current))
    }

    pub fn refresh_environment_snapshot(&mut self, current: DynamicEnvironmentSnapshot) -> usize {
        let changes = Arc::make_mut(&mut self.context.env_watcher).update(current);
        let count = changes.len();
        self.extend_messages(
            changes
                .into_iter()
                .map(|change| ContextMessage::internal(MessageKind::EnvWatcher, change.render())),
        );
        count
    }

    /// Replace model context and estimate the complete rebuilt request.
    pub fn apply_compaction(
        &mut self,
        plan: CompactionPlan,
        summary: impl Into<String>,
        prompt_builder: &SystemPromptBuilder,
        tools: &[Value],
    ) -> Result<(), PromptBuildError> {
        let summary = summary.into();
        let rebuilt_prompt = prompt_builder.rebuild()?;
        let baseline = rebuilt_prompt
            .snapshot
            .as_ref()
            .map(|snapshot| snapshot.dynamic());
        let replacement = plan.into_replacement(&rebuilt_prompt, summary.clone());
        self.context.system_prompt = Arc::new(rebuilt_prompt);
        self.context.messages = replacement.into();
        self.recalculate_message_tokens();
        self.context.usage.last_request = None;
        self.context.env_watcher = Arc::new(EnvWatcherState { baseline });
        self.normalized = None;
        self.context.compaction.count = self.context.compaction.count.saturating_add(1);
        if !summary.is_empty() {
            self.context.compaction.summary = Some(summary);
        }
        self.refresh_usage(tools);
        Ok(())
    }

    /// Adopt a compaction computed from `snapshot` while the turn kept going.
    ///
    /// Append the live suffix except for transient mode/time instructions.
    /// A snapshot that no longer matches the live prefix
    /// means history was rewritten meanwhile, so the result is dropped.
    pub fn adopt_compaction(
        &mut self,
        compacted: ContextManager,
        snapshot: &[MessageEntry],
        tools: &[Value],
    ) -> bool {
        if !self.keeps_prefix(snapshot) {
            return false;
        }
        let mut compacted = compacted;
        // Mode and time are rebuilt for the new window, including when a
        // background pass raced a toggle in the live suffix.
        compacted.extend_entries(
            self.context.messages.entries()[snapshot.len()..]
                .iter()
                .filter(|entry| !entry.descriptor.kind.is_persistent_control())
                .cloned(),
        );
        compacted.refresh_usage(tools);
        *self = compacted;
        true
    }

    fn extend_messages(&mut self, messages: impl IntoIterator<Item = ContextMessage>) {
        for message in messages {
            self.message_tokens = self
                .message_tokens
                .saturating_add(estimate_message_tokens(&message));
            self.context.messages.push(message);
        }
    }

    fn recalculate_message_tokens(&mut self) {
        self.context.usage.total_tokens = None;
        self.context.usage.estimated_tokens_at_last_response = None;
        self.message_tokens = self.context.messages.tokens();
    }
}
