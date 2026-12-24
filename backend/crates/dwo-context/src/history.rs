use std::collections::{BTreeMap, HashMap, HashSet};
use std::fmt;
use std::io;
use std::ops::Range;
use std::sync::{Arc, RwLock};

use serde::{Deserialize, Deserializer, Serialize, Serializer, ser::SerializeSeq};
use serde_json::Value;

use crate::{
    ContextMessage, MessageKind, MessageRole, ToolResultRecord, estimate_content_tokens,
    estimate_message_tokens,
};

fn tool_calls(message: &ContextMessage) -> Vec<(String, String)> {
    let mut calls = Vec::new();
    let mut seen = HashSet::new();
    for call in &message.tool_calls {
        let Some(id) = call
            .get("id")
            .or_else(|| call.get("call_id"))
            .or_else(|| call.get("tool_call_id"))
            .and_then(Value::as_str)
        else {
            continue;
        };
        let name = call
            .get("function")
            .and_then(Value::as_object)
            .and_then(|function| function.get("name"))
            .or_else(|| call.get("name"))
            .or_else(|| call.get("tool_name"))
            .and_then(Value::as_str)
            .unwrap_or("tool");
        if seen.insert(id.to_string()) {
            calls.push((id.to_string(), name.to_string()));
        }
    }
    if let Some(item) = message.response_item_value()
        && item.get("type").and_then(Value::as_str) == Some("function_call")
        && let Some(id) = item
            .get("call_id")
            .or_else(|| item.get("id"))
            .and_then(Value::as_str)
        && seen.insert(id.to_string())
    {
        let name = item.get("name").and_then(Value::as_str).unwrap_or("tool");
        calls.push((id.to_string(), name.to_string()));
    }
    calls
}

/// Content-independent information used to plan and account for model input.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct MessageDescriptor {
    pub role: MessageRole,
    pub kind: MessageKind,
    pub tokens: u64,
    pub content_tokens: u64,
    pub contains_images: bool,
    pub provider: Option<String>,
    pub provider_owned: bool,
    pub tool_call_id: Option<String>,
    pub calls: Vec<String>,
}

impl MessageDescriptor {
    pub fn new(message: &ContextMessage) -> Self {
        let mut calls = message
            .tool_calls
            .iter()
            .filter_map(|call| {
                call.get("call_id")
                    .or_else(|| call.get("id"))
                    .or_else(|| call.get("tool_call_id"))
                    .and_then(serde_json::Value::as_str)
                    .map(str::to_owned)
            })
            .collect::<Vec<_>>();
        if let Some(item) = message.response_item_value()
            && item.get("type").and_then(serde_json::Value::as_str) == Some("function_call")
            && let Some(id) = item
                .get("call_id")
                .or_else(|| item.get("id"))
                .and_then(serde_json::Value::as_str)
        {
            calls.push(id.to_owned());
        }
        Self {
            role: message.role,
            kind: message.kind,
            tokens: estimate_message_tokens(message),
            content_tokens: estimate_content_tokens(&message.content),
            contains_images: message.content.contains_images(),
            provider: message.provider.clone(),
            provider_owned: message.is_provider_owned()
                || message
                    .response_item_value()
                    .is_some_and(ContextMessage::response_item_requires_provider),
            tool_call_id: message.tool_call_id.clone(),
            calls,
        }
    }

    pub fn is_real_user(&self) -> bool {
        self.role == MessageRole::User && self.kind == MessageKind::Conversation
    }
}

/// Implemented by the persistence layer. Readers return owned, short-lived
/// bodies; neither context planning nor model transport depends on a database.
pub trait MessageStore: fmt::Debug + Send + Sync {
    fn identity(&self) -> &str;
    fn read(&self, id: i64) -> io::Result<ContextMessage>;
}

#[derive(Clone)]
enum MessageBody {
    Resident(ContextMessage),
    Stored {
        store: Arc<dyn MessageStore>,
        id: i64,
    },
}

#[derive(Clone)]
pub struct MessageEntry {
    pub descriptor: Arc<MessageDescriptor>,
    body: Arc<RwLock<MessageBody>>,
    encodings: Arc<RwLock<BTreeMap<String, (u64, u64)>>>,
}

impl MessageEntry {
    pub fn resident(message: ContextMessage) -> Self {
        Self {
            descriptor: Arc::new(MessageDescriptor::new(&message)),
            body: Arc::new(RwLock::new(MessageBody::Resident(message))),
            encodings: Default::default(),
        }
    }

    pub fn stored(store: Arc<dyn MessageStore>, id: i64, descriptor: MessageDescriptor) -> Self {
        Self {
            descriptor: Arc::new(descriptor),
            body: Arc::new(RwLock::new(MessageBody::Stored { store, id })),
            encodings: Default::default(),
        }
    }

    /// Format-versioned byte/element counts are small reusable metadata. They
    /// never cache encoded bodies and are persisted by repositories separately
    /// from semantic descriptors.
    pub fn encoding_hint(&self, format: &str) -> Option<(u64, u64)> {
        self.encodings
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .get(format)
            .copied()
    }
    pub fn remember_encoding(&self, format: &str, hint: (u64, u64)) {
        self.encodings
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .insert(format.into(), hint);
    }
    pub fn encoding_hints(&self) -> BTreeMap<String, (u64, u64)> {
        self.encodings
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone()
    }
    pub fn with_encoding_hints(self, hints: BTreeMap<String, (u64, u64)>) -> Self {
        *self
            .encodings
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = hints;
        self
    }

    pub fn persistent_id(&self, identity: &str) -> Option<i64> {
        match &*self
            .body
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
        {
            MessageBody::Stored { store, id } if store.identity() == identity => Some(*id),
            _ => None,
        }
    }

    pub fn read(&self) -> io::Result<ContextMessage> {
        let body = self
            .body
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let mut message = match body {
            MessageBody::Resident(message) => message,
            MessageBody::Stored { store, id } => store.read(id)?,
        };
        if message.provider != self.descriptor.provider {
            message.provider = self.descriptor.provider.clone();
        }
        Ok(message)
    }

    /// A successful commit may replace resident storage without changing the
    /// immutable value. All checkpoint/request handles then release that body.
    pub fn bind(&self, store: Arc<dyn MessageStore>, id: i64) {
        *self
            .body
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = MessageBody::Stored { store, id };
    }
}

/// An immutable-snapshot-friendly sequence of lightweight references. Appending
/// copies references on write; stored message bodies are read only by consumers.
#[derive(Clone, Default)]
pub struct ContextMessages {
    entries: Arc<Vec<MessageEntry>>,
}

impl ContextMessages {
    pub fn len(&self) -> usize {
        self.entries.len()
    }
    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }
    pub fn entries(&self) -> &[MessageEntry] {
        &self.entries
    }
    pub fn entries_mut(&mut self) -> &mut Vec<MessageEntry> {
        Arc::make_mut(&mut self.entries)
    }
    pub fn descriptor(&self, index: usize) -> Option<&MessageDescriptor> {
        self.entries
            .get(index)
            .map(|entry| entry.descriptor.as_ref())
    }
    pub fn read(&self, index: usize) -> io::Result<ContextMessage> {
        self.entries
            .get(index)
            .ok_or_else(|| io::Error::other("context item index is out of range"))?
            .read()
    }
    pub fn last(&self) -> Option<io::Result<ContextMessage>> {
        self.entries.last().map(MessageEntry::read)
    }
    pub fn push(&mut self, message: ContextMessage) {
        self.entries_mut().push(MessageEntry::resident(message));
    }
    pub fn insert(&mut self, index: usize, message: ContextMessage) {
        self.entries_mut()
            .insert(index, MessageEntry::resident(message));
    }
    pub fn from_entries(entries: Vec<MessageEntry>) -> Self {
        Self {
            entries: Arc::new(entries),
        }
    }
    pub fn slice(&self, range: Range<usize>) -> Self {
        Self::from_entries(self.entries[range].to_vec())
    }
    pub fn extend(&mut self, other: Self) {
        self.entries_mut().extend(other.entries.iter().cloned());
    }
    pub fn tokens(&self) -> u64 {
        self.entries
            .iter()
            .map(|entry| entry.descriptor.tokens)
            .fold(0, u64::saturating_add)
    }
    pub fn iter(
        &self,
    ) -> impl DoubleEndedIterator<Item = io::Result<ContextMessage>> + ExactSizeIterator + '_ {
        self.entries.iter().map(MessageEntry::read)
    }
    pub fn materialize(&self) -> io::Result<Vec<ContextMessage>> {
        self.iter().collect()
    }

    /// Keep each assistant batch together, followed by its results in their
    /// original arrival order, before any interleaved user messages. Calls left
    /// without a result receive a synthetic failed result after existing ones.
    pub fn close_orphan_tool_calls(&self, reason: &str) -> io::Result<(Self, Vec<String>)> {
        let mut results = HashMap::<String, (usize, MessageEntry)>::new();
        for (index, entry) in self.entries.iter().enumerate() {
            if entry.descriptor.role == MessageRole::Tool
                && let Some(id) = entry.descriptor.tool_call_id.clone()
            {
                results.entry(id).or_insert_with(|| (index, entry.clone()));
            }
        }
        let paired = self
            .entries
            .iter()
            .filter(|entry| entry.descriptor.role == MessageRole::Assistant)
            .flat_map(|entry| entry.descriptor.calls.iter().cloned())
            .collect::<HashSet<_>>();
        let mut entries = Vec::with_capacity(self.entries.len());
        let mut repaired = Vec::new();
        let mut repaired_ids = HashSet::new();
        let is_paired_result = |entry: &MessageEntry| {
            entry.descriptor.role == MessageRole::Tool
                && entry
                    .descriptor
                    .tool_call_id
                    .as_ref()
                    .is_some_and(|id| paired.contains(id))
        };
        let mut index = 0;

        while index < self.entries.len() {
            let entry = &self.entries[index];
            if is_paired_result(entry) {
                // Matching outputs are emitted once, after their entire batch.
                index += 1;
                continue;
            }
            if entry.descriptor.role != MessageRole::Assistant {
                entries.push(entry.clone());
                index += 1;
                continue;
            }

            let mut calls = Vec::new();
            // A tool result can be the only boundary between Responses replies.
            // Never pull the next reply's calls across an existing result.
            while index < self.entries.len()
                && self.entries[index].descriptor.role == MessageRole::Assistant
            {
                let entry = &self.entries[index];
                entries.push(entry.clone());
                if !entry.descriptor.calls.is_empty() {
                    calls.extend(tool_calls(&entry.read()?));
                }
                index += 1;
            }

            let mut batch_results = Vec::new();
            let mut missing = Vec::new();
            for (tool_call_id, tool_name) in calls {
                if !repaired_ids.insert(tool_call_id.clone()) {
                    continue;
                }
                if let Some(result) = results.remove(&tool_call_id) {
                    batch_results.push(result);
                } else {
                    missing.push((tool_call_id, tool_name));
                }
            }
            batch_results.sort_unstable_by_key(|(position, _)| *position);
            entries.extend(batch_results.into_iter().map(|(_, entry)| entry));
            for (tool_call_id, tool_name) in missing {
                entries.push(MessageEntry::resident(ContextMessage::tool(
                    &ToolResultRecord {
                        tool_call_id: tool_call_id.clone(),
                        tool_name,
                        output: serde_json::json!({
                            "status": "failed",
                            "error": reason,
                        }),
                        model: format!("Tool call failed before completion: {reason}"),
                        model_context: Vec::new(),
                    },
                )));
                repaired.push(tool_call_id);
            }
        }

        Ok((Self::from_entries(entries), repaired))
    }
    pub fn project_for_image_input(&self, allow: bool) -> io::Result<(Self, bool)> {
        if allow {
            return Ok((self.clone(), false));
        }
        let mut changed = false;
        let mut entries = Vec::with_capacity(self.len());
        for entry in self.entries() {
            if entry.descriptor.contains_images {
                changed = true;
                if let Some(message) = entry.read()?.project_for_image_input(false) {
                    entries.push(MessageEntry::resident(message));
                }
            } else {
                entries.push(entry.clone());
            }
        }
        Ok((Self::from_entries(entries), changed))
    }
}

impl From<Vec<ContextMessage>> for ContextMessages {
    fn from(messages: Vec<ContextMessage>) -> Self {
        messages.into_iter().collect()
    }
}

impl<const N: usize> From<[ContextMessage; N]> for ContextMessages {
    fn from(messages: [ContextMessage; N]) -> Self {
        messages.into_iter().collect()
    }
}

impl FromIterator<ContextMessage> for ContextMessages {
    fn from_iter<T: IntoIterator<Item = ContextMessage>>(messages: T) -> Self {
        Self::from_entries(messages.into_iter().map(MessageEntry::resident).collect())
    }
}

impl fmt::Debug for ContextMessages {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ContextMessages")
            .field("len", &self.len())
            .finish()
    }
}

impl PartialEq for ContextMessages {
    fn eq(&self, other: &Self) -> bool {
        Arc::ptr_eq(&self.entries, &other.entries)
            || (self.len() == other.len()
                && self.entries().iter().zip(other.entries()).all(|(a, b)| {
                    if a.descriptor != b.descriptor {
                        return false;
                    }
                    if Arc::ptr_eq(&a.body, &b.body) {
                        return true;
                    }
                    let body = a
                        .body
                        .read()
                        .unwrap_or_else(std::sync::PoisonError::into_inner)
                        .clone();
                    if let MessageBody::Stored { store, id } = body
                        && b.persistent_id(store.identity()) == Some(id)
                    {
                        return true;
                    }
                    matches!((a.read(),b.read()),(Ok(a),Ok(b)) if a==b)
                }))
    }
}

impl Serialize for ContextMessages {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        let mut seq = serializer.serialize_seq(Some(self.len()))?;
        for message in self.iter() {
            seq.serialize_element(&message.map_err(serde::ser::Error::custom)?)?;
        }
        seq.end()
    }
}

impl<'de> Deserialize<'de> for ContextMessages {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        Vec::<ContextMessage>::deserialize(deserializer).map(Self::from)
    }
}
