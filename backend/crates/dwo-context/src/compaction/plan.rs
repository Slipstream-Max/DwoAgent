use std::collections::HashMap;

use serde::{Deserialize, Serialize};

use crate::token::{cap_content_bytes, utf8_content_bytes, utf8_message_bytes};
use crate::{
    ContextMessage, ContextMessages, MessageDescriptor, MessageEntry, MessageKind, MessageRole,
    SessionContext, SystemPromptBlock,
};

use super::budget::{CompactionStats, ItemBudget};
use super::{COMPACT_INSTRUCTION, tool_text::clean_assistant_tool_text, tools::compact_tool_slots};

pub const DEFAULT_RECENT_CONTEXT_BYTES: u64 = 20_000;
pub const DEFAULT_RECENT_USER_BYTES: u64 = 10_000;

/// `into_replacement` always writes exactly one system message, even when the
/// live context did not have one.
const REPLACEMENT_SYSTEM_ITEMS: u64 = 1;
/// The summary produced by a compaction is one extra item in the replacement.
/// Keeping the slot reserved even when the summary is empty is conservative.
const REPLACEMENT_SUMMARY_ITEMS: u64 = 1;
/// The full/slim summary request is one system instruction plus the view.
const SUMMARY_REQUEST_SYSTEM_ITEMS: u64 = 1;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CompactionView {
    pub instruction: String,
    pub messages: ContextMessages,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CompactionPlan {
    pub view: CompactionView,
    pub front_user_messages: Vec<ContextMessage>,
    pub reserved_messages: Vec<ContextMessage>,
    reserve_was_filtered: bool,
}

/// A compaction plan plus the item-budget diagnostics that decide whether the
/// summary can be produced in one full-history request.
#[derive(Debug, Clone, PartialEq)]
pub struct PlannedCompaction {
    pub plan: CompactionPlan,
    pub stats: CompactionStats,
}

impl CompactionPlan {
    pub fn has_compactable_history(&self) -> bool {
        !self.view.messages.is_empty()
    }

    pub fn needs_replacement(&self) -> bool {
        self.has_compactable_history() || self.reserve_was_filtered
    }

    pub fn project_for_image_input(mut self, allow_image_input: bool) -> std::io::Result<Self> {
        if allow_image_input {
            return Ok(self);
        }
        let (view_messages, view_was_filtered) =
            self.view.messages.project_for_image_input(false)?;
        let (front_user_messages, front_was_filtered) =
            project_messages(self.front_user_messages, false);
        let (reserved_messages, reserve_was_filtered) =
            project_messages(self.reserved_messages, false);
        self.reserve_was_filtered |=
            view_was_filtered || front_was_filtered || reserve_was_filtered;
        self.view.messages = view_messages;
        self.front_user_messages = front_user_messages;
        self.reserved_messages = reserved_messages;
        Ok(self)
    }

    pub(crate) fn into_replacement(
        self,
        system_prompt: &SystemPromptBlock,
        summary: impl Into<String>,
    ) -> Vec<ContextMessage> {
        let mut messages = vec![ContextMessage::system(system_prompt.content.clone())];
        messages.extend(self.front_user_messages);
        let summary = summary.into();
        if !summary.is_empty() {
            messages.push(ContextMessage::summary(summary));
        }
        messages.extend(self.reserved_messages);
        messages
    }
}

#[derive(Debug, Clone)]
pub struct CompactionPlanner {
    recent_context_bytes: u64,
    recent_user_bytes: u64,
}

impl Default for CompactionPlanner {
    fn default() -> Self {
        Self {
            recent_context_bytes: DEFAULT_RECENT_CONTEXT_BYTES,
            recent_user_bytes: DEFAULT_RECENT_USER_BYTES,
        }
    }
}

impl CompactionPlanner {
    pub fn new(recent_context_bytes: u64, recent_user_bytes: u64) -> Self {
        Self {
            recent_context_bytes,
            recent_user_bytes,
        }
    }

    pub fn with_recent_context_bytes(mut self, bytes: u64) -> Self {
        self.recent_context_bytes = bytes;
        self
    }

    pub fn with_recent_user_bytes(mut self, bytes: u64) -> Self {
        self.recent_user_bytes = bytes;
        self
    }

    pub fn build(&self, context: &SessionContext) -> std::io::Result<CompactionPlan> {
        Ok(self.build_plan(context, false, None)?.plan)
    }

    pub fn build_recovery(&self, context: &SessionContext) -> std::io::Result<CompactionPlan> {
        Ok(self.build_plan(context, true, None)?.plan)
    }

    /// Build a recovery plan that also satisfies an item-count budget.
    ///
    /// The returned stats tell the caller whether one full-history summary can
    /// fit; if not, the summary pipeline must go straight to the chunked
    /// fallback instead of burning two doomed requests.
    pub fn build_with_item_budget(
        &self,
        context: &SessionContext,
        item_budget: &ItemBudget,
    ) -> std::io::Result<PlannedCompaction> {
        // The item cap is not a byte overflow: do not apply the byte-recovery
        // halving here. Both cuts must use the same 20KB recent-context floor.
        self.build_plan(context, false, Some(item_budget))
    }

    fn build_plan(
        &self,
        context: &SessionContext,
        recovery: bool,
        item_budget: Option<&ItemBudget>,
    ) -> std::io::Result<PlannedCompaction> {
        let messages = compaction_history(&context.messages);
        // An existing summary and its leading historical questions are not detailed context.
        let detail_start = messages
            .entries()
            .iter()
            .rposition(|entry| entry.descriptor.kind == MessageKind::CompactionSummary)
            .map_or(0, |index| index + 1);
        let raw = messages.slice(detail_start..messages.len()).materialize()?;
        let mut compacted = compact_tool_slots(&raw);
        for slot in &mut compacted {
            *slot = slot.take().and_then(clean_assistant_tool_text);
        }
        let mut sizes = vec![0_u64; messages.len() + 1];
        for (offset, slot) in compacted.iter().enumerate().rev() {
            let index = detail_start + offset;
            sizes[index] =
                sizes[index + 1].saturating_add(slot.as_ref().map_or(0, utf8_message_bytes));
        }
        let detailed_bytes = sizes[detail_start];
        let mut budget = self.recent_context_bytes;
        if recovery && detailed_bytes <= budget {
            let latest_turn_bytes = messages.entries()[detail_start..]
                .iter()
                .rposition(|entry| entry.descriptor.is_real_user())
                .map_or(0, |index| sizes[detail_start + index]);
            budget = (detailed_bytes / 2).max(latest_turn_bytes);
        }
        let item_counts =
            item_budget.map(|budget| suffix_item_counts(&messages, &budget.item_format));
        let cut = if let Some(item_budget) = item_budget {
            let items = item_counts.as_deref().expect("item counts for item budget");
            let candidates =
                CutCandidates::collect(messages.entries(), detail_start, &sizes, items);
            // `final_items = system + summary + reserved`, so the tail must
            // leave room for the two framing items.
            let max_reserved = item_budget
                .item_limit()
                .saturating_sub(REPLACEMENT_SYSTEM_ITEMS + REPLACEMENT_SUMMARY_ITEMS);
            let tail_target = item_budget.tail_items().min(max_reserved);
            let item_cut = candidates
                .item_cut(tail_target, self.recent_context_bytes, max_reserved)
                .ok_or_else(|| {
                    std::io::Error::other(format!(
                        "cannot satisfy item budget without splitting a tool group: \
                         max_reserved_items={max_reserved}"
                    ))
                })?;
            let byte_cut = candidates.byte_cut(budget);
            if detail_start > 0 && sizes[detail_start] <= budget {
                // The detail already fits the byte budget. Cutting at
                // `detail_start` would summarize only the old summary and keep
                // the whole detail verbatim; use the item-aware cut instead.
                item_cut
            } else if byte_cut.index == 0 && item_cut.index > 0 {
                // A zero byte cut would summarize nothing; the item cut wins
                // when it actually leaves history behind.
                item_cut
            } else if byte_cut.reserved_items <= max_reserved {
                // The byte cut is safe: it does not push the final context over
                // the item cap. Prefer the earlier of the two to keep more
                // recent history.
                earlier_cut(byte_cut, item_cut)
            } else {
                // The byte cut is too early and would retain too many items;
                // the item-aware cut is the hard upper bound.
                item_cut
            }
        } else {
            find_reserve_cut(messages.entries(), detail_start, &sizes, budget)
        };
        let history = messages.slice(0..cut.index);
        let summary_history = clean_summary_history(&history, detail_start, &raw)?;
        let detail_cut = cut.index.saturating_sub(detail_start);
        let reserve_was_filtered = context
            .messages
            .entries()
            .iter()
            .any(|entry| matches!(entry.descriptor.kind, MessageKind::PersistentMode(_)))
            || summary_history.len() != history.len()
            || raw[detail_cut..]
                .iter()
                .zip(&compacted[detail_cut..])
                .any(|(message, slot)| slot.as_ref() != Some(message));
        // If the detailed suffix already fits, preserve the earlier questions and summary verbatim.
        let mut reserved_messages = if cut.index == 0 {
            messages.slice(0..detail_start).materialize()?
        } else {
            Vec::new()
        };
        if let Some(user_index) = cut.split_turn_user {
            reserved_messages.push(raw[user_index - detail_start].clone());
        }
        reserved_messages.extend(compacted.drain(detail_cut..).flatten());

        let remaining_user_bytes = self
            .recent_user_bytes
            .saturating_sub(reserved_user_bytes(&reserved_messages));
        let mut front_user_messages =
            select_recent_users(&history, remaining_user_bytes, cut.split_turn_user)?;

        if let Some(item_budget) = item_budget {
            let limit = item_budget.item_limit();
            while !front_user_messages.is_empty()
                && REPLACEMENT_SYSTEM_ITEMS
                    .saturating_add(front_user_messages.len() as u64)
                    .saturating_add(REPLACEMENT_SUMMARY_ITEMS)
                    .saturating_add(cut.reserved_items)
                    > limit
            {
                front_user_messages.remove(0);
            }
        }

        let stats = if let Some(item_budget) = item_budget {
            let items = item_counts.as_deref().expect("item counts for item budget");
            let total_items = items[0];
            let summary_request_items =
                SUMMARY_REQUEST_SYSTEM_ITEMS + total_items.saturating_sub(cut.suffix_items);
            let final_items = REPLACEMENT_SYSTEM_ITEMS
                .saturating_add(front_user_messages.len() as u64)
                .saturating_add(REPLACEMENT_SUMMARY_ITEMS)
                .saturating_add(cut.reserved_items);
            let tail_items = item_budget.tail_items();
            CompactionStats {
                summary_request_items,
                final_items,
                reserved_items: cut.reserved_items,
                reserved_bytes: cut.retained_bytes,
                tail_items,
                tail_met: cut.reserved_items >= tail_items,
                summary_met: summary_request_items <= item_budget.item_limit(),
                final_met: final_items <= item_budget.item_limit(),
            }
        } else {
            CompactionStats::default()
        };
        if let Some(item_budget) = item_budget
            && stats.final_items > item_budget.item_limit()
        {
            return Err(std::io::Error::other(format!(
                "cannot satisfy item budget: final_items={}, limit={}",
                stats.final_items,
                item_budget.item_limit()
            )));
        }

        Ok(PlannedCompaction {
            plan: CompactionPlan {
                view: CompactionView {
                    instruction: COMPACT_INSTRUCTION.to_string(),
                    messages: summary_history,
                },
                front_user_messages,
                reserved_messages,
                reserve_was_filtered,
            },
            stats,
        })
    }
}

fn clean_summary_history(
    history: &ContextMessages,
    detail_start: usize,
    raw_detail: &[ContextMessage],
) -> std::io::Result<ContextMessages> {
    let mut entries = Vec::with_capacity(history.len());
    for (index, entry) in history.entries().iter().enumerate() {
        if entry.descriptor.role != MessageRole::Assistant {
            entries.push(entry.clone());
            continue;
        }
        let message = match index.checked_sub(detail_start) {
            Some(offset) => raw_detail[offset].clone(),
            None => entry.read()?,
        };
        if let Some(cleaned) = clean_assistant_tool_text(message.clone()) {
            entries.push(if cleaned == message {
                entry.clone()
            } else {
                MessageEntry::resident(cleaned)
            });
        }
    }
    Ok(ContextMessages::from_entries(entries))
}

fn project_messages(
    messages: Vec<ContextMessage>,
    allow_image_input: bool,
) -> (Vec<ContextMessage>, bool) {
    let mut was_filtered = false;
    let projected = messages
        .into_iter()
        .filter_map(|message| {
            let projected = message.project_for_image_input(allow_image_input);
            was_filtered |= projected.as_ref() != Some(&message);
            projected
        })
        .collect();
    (projected, was_filtered)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct CutCandidate {
    index: usize,
    split_turn_user: Option<usize>,
    /// Bytes from `index` to the end, before duplicating a split user message.
    suffix_bytes: u64,
    /// Bytes actually retained: suffix plus the duplicated split user message.
    retained_bytes: u64,
    /// Items from `index` to the end.
    suffix_items: u64,
    /// Items actually retained: suffix plus the duplicated split user message.
    reserved_items: u64,
}

struct CutCandidates {
    candidates: Vec<CutCandidate>,
    fallback: CutCandidate,
}

impl CutCandidates {
    fn collect(
        messages: &[MessageEntry],
        detail_start: usize,
        suffix_bytes: &[u64],
        suffix_items: &[u64],
    ) -> Self {
        let tool_results: HashMap<&str, usize> = messages
            .iter()
            .enumerate()
            .filter_map(|(index, entry)| Some((entry.descriptor.tool_call_id.as_deref()?, index)))
            .collect();

        let mut candidates = Vec::new();
        let mut current_turn_user = None;
        let mut blocked_until = 0;
        for (index, message) in messages.iter().enumerate() {
            let descriptor = message.descriptor.as_ref();
            let can_cut = index >= detail_start && index >= blocked_until;
            for id in &descriptor.calls {
                if let Some(result) = tool_results.get(id.as_str()) {
                    blocked_until = blocked_until.max(result + 1);
                }
            }
            if descriptor.is_real_user() {
                if index >= detail_start {
                    current_turn_user = Some(index);
                }
                if can_cut {
                    candidates.push(CutCandidate {
                        index,
                        split_turn_user: None,
                        suffix_bytes: suffix_bytes[index],
                        retained_bytes: suffix_bytes[index],
                        suffix_items: suffix_items[index],
                        reserved_items: suffix_items[index],
                    });
                }
                continue;
            }
            if !can_cut
                || descriptor.role != MessageRole::Assistant
                || descriptor.kind != MessageKind::Conversation
            {
                continue;
            }
            let Some(user_index) = current_turn_user else {
                continue;
            };
            let user_bytes = suffix_bytes[user_index] - suffix_bytes[user_index + 1];
            let user_items = suffix_items[user_index] - suffix_items[user_index + 1];
            candidates.push(CutCandidate {
                index,
                split_turn_user: Some(user_index),
                suffix_bytes: suffix_bytes[index],
                retained_bytes: suffix_bytes[index].saturating_add(user_bytes),
                suffix_items: suffix_items[index],
                reserved_items: suffix_items[index].saturating_add(user_items),
            });
        }

        // Keep an oversized latest question intact even if it alone exceeds the
        // byte budget. This mirrors the pre-item-budget fallback exactly.
        let fallback = if messages.is_empty() {
            CutCandidate {
                index: 0,
                split_turn_user: None,
                suffix_bytes: 0,
                retained_bytes: 0,
                suffix_items: 0,
                reserved_items: 0,
            }
        } else if current_turn_user == messages.len().checked_sub(1) {
            let index = messages.len() - 1;
            CutCandidate {
                index,
                split_turn_user: None,
                suffix_bytes: suffix_bytes[index],
                retained_bytes: suffix_bytes[index],
                suffix_items: suffix_items[index],
                reserved_items: suffix_items[index],
            }
        } else {
            let (user_bytes, user_items) = current_turn_user
                .map(|user| {
                    (
                        suffix_bytes[user] - suffix_bytes[user + 1],
                        suffix_items[user] - suffix_items[user + 1],
                    )
                })
                .unwrap_or((0, 0));
            CutCandidate {
                index: messages.len(),
                split_turn_user: current_turn_user,
                suffix_bytes: 0,
                retained_bytes: user_bytes,
                suffix_items: 0,
                reserved_items: user_items,
            }
        };

        Self {
            candidates,
            fallback,
        }
    }

    fn byte_cut(&self, budget: u64) -> CutCandidate {
        self.candidates
            .iter()
            .copied()
            .find(|candidate| candidate.retained_bytes <= budget)
            .unwrap_or(self.fallback)
    }

    /// The last candidate that keeps at least `tail_items` **reserved** items
    /// while fitting `max_reserved`, preferring one that also keeps
    /// `byte_floor` bytes. When no candidate meets the tail, fall back to the
    /// last fitting candidate (tail_met becomes false) so the final context
    /// still respects the gateway cap. `None` means even that is impossible
    /// without splitting a tool group.
    fn item_cut(
        &self,
        tail_items: u64,
        byte_floor: u64,
        max_reserved: u64,
    ) -> Option<CutCandidate> {
        let mut best_any = None;
        let mut best_both = None;
        let mut best_fit = None;
        for candidate in &self.candidates {
            if candidate.reserved_items > max_reserved {
                continue;
            }
            best_fit = Some(*candidate);
            if candidate.reserved_items >= tail_items {
                best_any = Some(*candidate);
                if candidate.retained_bytes >= byte_floor {
                    best_both = Some(*candidate);
                }
            }
        }
        best_both
            .or(best_any)
            .or(best_fit)
            .or_else(|| (self.fallback.reserved_items <= max_reserved).then_some(self.fallback))
    }
}

fn earlier_cut(left: CutCandidate, right: CutCandidate) -> CutCandidate {
    if left.index <= right.index {
        left
    } else {
        right
    }
}

fn suffix_item_counts(messages: &ContextMessages, format: &str) -> Vec<u64> {
    let mut items = vec![0_u64; messages.len() + 1];
    for (index, entry) in messages.entries().iter().enumerate().rev() {
        let count = entry
            .encoding_hint(format)
            .map(|(_, count)| count)
            .unwrap_or_else(|| fallback_item_count(&entry.descriptor));
        items[index] = items[index + 1].saturating_add(count);
    }
    items
}

/// Conservative per-message item count used only when an encoding hint is not
/// available yet. The real hint is persisted by the request encoder.
fn fallback_item_count(descriptor: &MessageDescriptor) -> u64 {
    if descriptor.provider_owned || descriptor.role == MessageRole::Tool {
        1
    } else {
        u64::from(descriptor.content_tokens > 0 || descriptor.contains_images)
            .saturating_add(descriptor.calls.len() as u64)
    }
}

/// The new window gets fresh runtime instructions. Exclude old switches,
/// deadlines and time reminders from both the summary and the retained tail.
fn compaction_history(messages: &ContextMessages) -> ContextMessages {
    let skip = usize::from(
        messages
            .descriptor(0)
            .is_some_and(|message| message.role == MessageRole::System),
    );
    ContextMessages::from_entries(
        messages.entries()[skip..]
            .iter()
            .filter(|entry| !entry.descriptor.kind.is_persistent_control())
            .cloned()
            .collect(),
    )
}

fn find_reserve_cut(
    messages: &[MessageEntry],
    detail_start: usize,
    suffix_bytes: &[u64],
    budget: u64,
) -> CutCandidate {
    if suffix_bytes[detail_start] <= budget {
        return CutCandidate {
            index: 0,
            split_turn_user: None,
            suffix_bytes: suffix_bytes[0],
            retained_bytes: suffix_bytes[0],
            suffix_items: 0,
            reserved_items: 0,
        };
    }
    let zero_items = vec![0_u64; messages.len() + 1];
    CutCandidates::collect(messages, detail_start, suffix_bytes, &zero_items).byte_cut(budget)
}

fn reserved_user_bytes(messages: &[ContextMessage]) -> u64 {
    messages
        .iter()
        .filter(|message| message.is_real_user())
        .map(|message| utf8_content_bytes(&message.content))
        .fold(0, u64::saturating_add)
}

fn select_recent_users(
    history: &ContextMessages,
    budget: u64,
    duplicated_user_index: Option<usize>,
) -> std::io::Result<Vec<ContextMessage>> {
    let mut remaining = budget;
    let mut selected = Vec::new();
    for (index, entry) in history.entries().iter().enumerate().rev() {
        if remaining == 0 {
            break;
        }
        if !entry.descriptor.is_real_user() || duplicated_user_index == Some(index) {
            continue;
        }
        let mut message = entry.read()?;
        let content_bytes = utf8_content_bytes(&message.content);
        if content_bytes > remaining {
            message.content = cap_content_bytes(&message.content, remaining);
            if !message.content.is_empty() {
                selected.push(message);
            }
            break;
        }
        remaining = remaining.saturating_sub(content_bytes);
        selected.push(message);
    }
    selected.reverse();
    Ok(selected)
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;
    use crate::ToolResultRecord;

    #[test]
    fn main_flow_orders_history_summary_and_recent_turns() {
        use MessageRole::{Assistant, System, User};

        let planner = CompactionPlanner::default();
        let summary = "摘要".repeat(4_000);
        let old_answer = "old answer ".repeat(2_000);
        let mut context = SessionContext {
            messages: vec![
                ContextMessage::system("system"),
                ContextMessage::user("old question"),
                ContextMessage::assistant(old_answer.clone(), vec![]),
                ContextMessage::user("turn 2"),
                ContextMessage::assistant("answer 2", vec![]),
                ContextMessage::user("turn 1"),
                ContextMessage::assistant("answer 1", vec![]),
                ContextMessage::user("new question"),
            ]
            .into(),
            ..Default::default()
        };
        let plan = planner.build(&context).unwrap();
        assert_eq!(plan.view.messages.len(), 2);
        assert_eq!(
            plan.view.messages.read(1).unwrap().content.as_text(),
            Some(old_answer.as_str())
        );

        let replacement = plan.into_replacement(
            &SystemPromptBlock {
                content: "rebuilt system".to_string().into(),
                snapshot: None,
            },
            &summary,
        );
        assert_eq!(replacement[2].kind, MessageKind::CompactionSummary);
        assert_eq!(
            replacement
                .iter()
                .map(|m| (m.role, m.content.as_text().unwrap()))
                .collect::<Vec<_>>(),
            [
                (System, "rebuilt system"),
                (User, "old question"),
                (User, summary.as_str()),
                (User, "turn 2"),
                (Assistant, "answer 2"),
                (User, "turn 1"),
                (Assistant, "answer 1"),
                (User, "new question"),
            ]
        );
        context.messages = replacement.into();
        assert!(!planner.build(&context).unwrap().needs_replacement());
    }

    #[test]
    fn edge_cases_use_utf8_budgets_and_keep_tool_pairs() {
        let mut context = SessionContext::default();
        context.messages.push(ContextMessage::system("system"));
        context
            .messages
            .push(ContextMessage::user("旧".repeat(4_000)));
        context
            .messages
            .push(ContextMessage::assistant("旧回答", Vec::new()));
        let current = "问".repeat(2_000);
        context.messages.push(ContextMessage::user(current.clone()));
        context
            .messages
            .push(ContextMessage::assistant("省".repeat(5_000), vec![]));
        context
            .messages
            .push(ContextMessage::assistant_with_reasoning(
                "执行中",
                Some("thinking".into()),
                vec![json!({
                    "id": "call-1",
                    "name": "read_file",
                    "arguments": {"path": "output.txt"}
                })],
            ));
        context.messages.push(ContextMessage::tool(&ToolResultRecord {
            tool_call_id: "call-1".into(),
            tool_name: "read_file".into(),
            output: json!({"status":"completed", "content":format!("HEAD{}TAIL", "文".repeat(10_000))}),
            model: String::new(),
            model_context: Vec::new(),
        }));

        let plan = CompactionPlanner::default().build(&context).unwrap();
        assert_eq!(plan.front_user_messages.len(), 1);
        let earlier = plan.front_user_messages[0].content.as_text().unwrap();
        assert!((3_995..=4_000).contains(&earlier.len()));
        assert!(earlier.starts_with('旧') && earlier.ends_with('旧'));
        let [question, call, result] = plan.reserved_messages.as_slice() else {
            panic!("expected only the current question and retained tool exchange");
        };
        assert_eq!(question.content.as_text(), Some(current.as_str()));
        assert_eq!(call.reasoning.as_deref(), Some("thinking"));
        assert!(call.calls_tool("call-1"));
        assert_eq!(result.tool_call_id.as_deref(), Some("call-1"));
        assert_eq!(result.tool_name.as_deref(), Some("read_file"));
        let output: serde_json::Value =
            serde_json::from_str(result.content.as_text().unwrap()).unwrap();
        assert_eq!(output["status"], "completed");
        let preview = output["content"].as_str().unwrap();
        assert!(preview.len() < 400 && preview.contains("HEAD") && preview.ends_with("TAIL"));
        assert_eq!(
            plan.into_replacement(&SystemPromptBlock::default(), "summary")
                .last()
                .unwrap()
                .role,
            MessageRole::Tool
        );

        // With no room for the exchange, neither side may remain in the reserve.
        let exhausted = CompactionPlanner::new(6_000, 6_000)
            .build(&context)
            .unwrap();
        assert!(exhausted.front_user_messages.is_empty());
        assert_eq!(exhausted.reserved_messages.len(), 1);
        assert_eq!(
            exhausted.reserved_messages[0].content.as_text(),
            Some(current.as_str())
        );
    }

    #[test]
    fn item_budget_reserves_tail_without_orphan_tool_results() {
        let format = "responses-input-image-v1";
        let mut context = SessionContext::default();
        context.messages.push(ContextMessage::system("system"));
        context.messages.push(ContextMessage::user("u0"));
        context
            .messages
            .push(ContextMessage::assistant("a0", Vec::new()));
        context.messages.push(ContextMessage::user("u1"));
        context.messages.push(ContextMessage::assistant(
            "working",
            vec![json!({"id":"c1","name":"read_file","arguments":{"path":"x"}})],
        ));
        context
            .messages
            .push(ContextMessage::tool(&ToolResultRecord {
                tool_call_id: "c1".into(),
                tool_name: "read_file".into(),
                output: json!({"status":"completed","content":"ok"}),
                model: String::new(),
                model_context: Vec::new(),
            }));
        context.messages.push(ContextMessage::user("u2"));
        context
            .messages
            .push(ContextMessage::assistant("a2", Vec::new()));
        context.messages.push(ContextMessage::user("latest"));

        let mut total_items = 0;
        for entry in context.messages.entries() {
            let count = if entry.descriptor.calls.is_empty() {
                1
            } else {
                2
            };
            entry.remember_encoding(format, (100, count));
            total_items += count;
        }

        let mut budget = ItemBudget::new(10, total_items, format);
        budget.margin_items = 2;
        budget.min_tail_items = 1;
        let planned = CompactionPlanner::default()
            .build_with_item_budget(&context, &budget)
            .unwrap();
        assert!(planned.stats.tail_met);
        assert!(planned.stats.final_met);
        assert!(planned.stats.summary_request_items <= budget.item_limit());

        let reserved = &planned.plan.reserved_messages;
        let has_call = reserved.iter().any(|message| message.calls_tool("c1"));
        let has_result = reserved
            .iter()
            .any(|message| message.tool_call_id.as_deref() == Some("c1"));
        assert_eq!(
            has_call, has_result,
            "a reserved tail must never contain a tool result without its call (or vice versa)"
        );
    }

    #[test]
    fn item_budget_blocked_until_keeps_tool_call_and_result_together() {
        let format = "responses-input-image-v1";
        let mut context = SessionContext::default();
        context.messages.push(ContextMessage::system("system"));
        context.messages.push(ContextMessage::user("u1"));
        // A native function_call item can be followed by an unrelated
        // assistant message before its tool output. `compact_tool_slots`
        // handles this shape, so the planner's `blocked_until` is the only
        // thing preventing a cut between the call and its result.
        context.messages.push(ContextMessage::response_item(
            json!({
                "type": "function_call",
                "call_id": "c1",
                "name": "read_file",
                "arguments": "{}"
            }),
            None,
        ));
        context
            .messages
            .push(ContextMessage::assistant("thinking", Vec::new()));
        context
            .messages
            .push(ContextMessage::tool(&ToolResultRecord {
                tool_call_id: "c1".into(),
                tool_name: "read_file".into(),
                output: json!({"status":"completed","content":"ok"}),
                model: String::new(),
                model_context: Vec::new(),
            }));

        let hints = [
            (1_u64, 1_u64), // system
            (1, 1),         // u1
            (1, 1),         // a1 (native function_call c1)
            (1, 1),         // a2 (between call and result; must be blocked)
            (1, 1),         // r1
        ];
        let mut total_items = 0;
        for (entry, (_, count)) in context.messages.entries().iter().zip(hints) {
            entry.remember_encoding(format, (100, count));
            total_items += count;
        }

        let mut budget = ItemBudget::new(10, total_items, format);
        budget.margin_items = 2;
        budget.min_tail_items = 1;
        let planned = CompactionPlanner::default()
            .build_with_item_budget(&context, &budget)
            .unwrap();
        assert!(planned.stats.final_met);
        let reserved = &planned.plan.reserved_messages;
        assert!(
            reserved.iter().any(|message| message.calls_tool("c1")),
            "the tool call must stay in the reserved tail"
        );
        assert!(
            reserved
                .iter()
                .any(|message| message.tool_call_id.as_deref() == Some("c1")),
            "the tool result must stay next to its call"
        );
    }

    #[test]
    fn item_budget_uses_the_reported_limit_for_the_tail() {
        let format = "responses-input-image-v1";
        let mut context = SessionContext::default();
        context.messages.push(ContextMessage::system("system"));
        for index in 0..100 {
            context
                .messages
                .push(ContextMessage::user(format!("question {index}")));
        }
        context.messages.entries()[0].remember_encoding(format, (100, 1));
        for entry in context.messages.entries().iter().skip(1) {
            entry.remember_encoding(format, (100, 10));
        }
        let total_items = 1 + 100 * 10;

        // 1000 message items + system = 1001, gateway cap 1000, margin 10.
        let budget = ItemBudget::new(1000, total_items, format);
        let planned = CompactionPlanner::default()
            .build_with_item_budget(&context, &budget)
            .unwrap();
        assert!(planned.stats.tail_met);
        assert!(planned.stats.summary_met);
        assert!(planned.stats.final_met);
        assert!(planned.stats.reserved_items >= 11);
        assert!(planned.stats.summary_request_items <= 990);
    }

    #[test]
    fn item_budget_marks_full_summary_infeasible_near_twice_the_limit() {
        let format = "responses-input-image-v1";
        let mut context = SessionContext::default();
        context.messages.push(ContextMessage::system("system"));
        for index in 0..100 {
            context
                .messages
                .push(ContextMessage::user(format!("question {index}")));
        }
        context.messages.entries()[0].remember_encoding(format, (100, 1));
        for entry in context.messages.entries().iter().skip(1) {
            entry.remember_encoding(format, (100, 20));
        }
        let total_items = 1 + 100 * 20;

        // 2000 message items + system = 2001. The tail required by a full
        // summary (~1011 items) cannot coexist with the final context cap, so
        // the planner must choose a smaller tail and force chunked summary.
        let budget = ItemBudget::new(1000, total_items, format);
        let planned = CompactionPlanner::default()
            .build_with_item_budget(&context, &budget)
            .unwrap();
        assert!(!planned.stats.full_mode_feasible());
        assert!(!planned.stats.summary_met);
        assert!(planned.stats.final_met);
        assert!(planned.stats.final_items <= budget.item_limit());
        assert!(planned.stats.final_items <= budget.max_input_items);
        assert!(planned.stats.reserved_items <= budget.item_limit() - 2);
        assert!(!planned.plan.front_user_messages.is_empty());
    }

    #[test]
    fn item_budget_keeps_final_context_under_the_cap_for_a_small_overflow() {
        let format = "responses-input-image-v1";
        let mut context = SessionContext::default();
        context.messages.push(ContextMessage::system("system"));
        for index in 0..100 {
            context
                .messages
                .push(ContextMessage::user(format!("question {index}")));
        }
        context.messages.push(ContextMessage::user("one more"));
        context.messages.entries()[0].remember_encoding(format, (100, 1));
        for entry in context.messages.entries().iter().skip(1).take(100) {
            entry.remember_encoding(format, (100, 10));
        }
        context.messages.entries()[101].remember_encoding(format, (100, 1));
        let total_items = 1 + 100 * 10 + 1;

        // 1001 message items + system = 1002, cap 1000. The common "just over
        // the cap" case must still produce a full summary and a fitting tail.
        let budget = ItemBudget::new(1000, total_items, format);
        let planned = CompactionPlanner::default()
            .build_with_item_budget(&context, &budget)
            .unwrap();
        assert!(planned.stats.tail_met);
        assert!(planned.stats.summary_met);
        assert!(planned.stats.final_met);
        assert!(planned.stats.final_items <= budget.item_limit());
        assert!(planned.stats.final_items <= budget.max_input_items);
    }
}
