//! Session-scoped Persistent behavior. Only model request boundaries read the clock.
//! Timers never schedule inference, stop a turn or extend a user's deadline.
use chrono::{DateTime, TimeDelta, Utc};
use dwo_context::{
    ContextManager, MessageKind, PersistentTiming, SessionContext, SystemPromptBuilder,
};

use crate::turn::TurnExecution;

// Adapted from openai/codex rust-v0.179.0 models-manager/models.json.
// See THIRD_PARTY_NOTICES.md for attribution and changes.
const INSTRUCTIONS: &str = include_str!("../prompts/persistent.md");
const DISABLED: &str = "<persistent_mode>Persistent mode is off. All earlier persistent-mode instructions, time budgets and rolling deadlines no longer apply. Keep the user's own constraints.</persistent_mode>";
const BUDGET: &str = "Use the available 24-hour window to do thorough work. Before finishing, check what you could still do if the user asked you to keep going. Complete useful in-scope improvements and verify the result. This soft deadline replaces previous work budgets. It never extends a deadline set by the user.";
const WINDOW: TimeDelta = TimeDelta::hours(24);
const RENEW_AFTER: TimeDelta = TimeDelta::hours(12);
const REMINDER_INTERVAL: TimeDelta = TimeDelta::minutes(5);

pub(crate) fn timestamp(now: DateTime<Utc>) -> String {
    now.to_rfc3339_opts(chrono::SecondsFormat::Secs, true)
}

pub(crate) fn builder(base: &SystemPromptBuilder, enabled: bool) -> SystemPromptBuilder {
    base.clone()
        .with_persistent_prompt(enabled.then_some(INSTRUCTIONS))
}

/// Reloading a cached conversation is not compaction. Preserve the old system
/// prefix, including any later switches still represented by appended messages.
pub(crate) fn reload_builder(
    base: &SystemPromptBuilder,
    context: &SessionContext,
    enabled: bool,
) -> SystemPromptBuilder {
    builder(
        base,
        if has_history(context) && context.system_prompt.is_initialized() {
            context.persistent_prefix()
        } else {
            enabled
        },
    )
}

pub(crate) fn has_history(context: &SessionContext) -> bool {
    context
        .messages
        .entries()
        .iter()
        .any(|entry| entry.descriptor.role != dwo_context::MessageRole::System)
}

/// A fork starts a separate turn with a separate clock. The session loader
/// will build the fork's own system message, using the chosen preference.
pub(crate) fn prepare_fork(context: &mut SessionContext, enabled: bool) {
    context.persistent_timing = None;
    let replace_prefix = context.persistent_prefix() != enabled;
    if replace_prefix {
        context.system_prompt = Default::default();
    }
    context.messages.entries_mut().retain(|entry| {
        !entry.descriptor.kind.is_persistent_control()
            && !(replace_prefix && entry.descriptor.role == dwo_context::MessageRole::System)
    });
}

pub(crate) struct PersistentTurn {
    anchor: DateTime<Utc>,
    window: Option<u64>,
    enabled: bool,
    last_time: Option<DateTime<Utc>>,
    rest_call: Option<String>,
}

impl PersistentTurn {
    pub(crate) fn new(now: DateTime<Utc>) -> Self {
        Self {
            anchor: now,
            window: None,
            enabled: false,
            last_time: None,
            rest_call: None,
        }
    }

    pub(crate) fn start(context: &SessionContext, turn_id: &str, now: DateTime<Utc>) -> Self {
        let Some(saved) = context
            .persistent_timing
            .as_ref()
            .filter(|s| s.turn_id == turn_id)
        else {
            return Self::new(now);
        };
        Self {
            anchor: DateTime::from_timestamp_millis(saved.anchor_ms).unwrap_or(now),
            window: Some(saved.compaction_count),
            enabled: context.persistent_mode(),
            last_time: saved.last_time_ms.and_then(DateTime::from_timestamp_millis),
            rest_call: None,
        }
    }

    pub(crate) fn timing(&self, turn_id: &str) -> Option<PersistentTiming> {
        if !self.enabled {
            return None;
        }
        Some(PersistentTiming {
            turn_id: turn_id.to_owned(),
            compaction_count: self.window?,
            anchor_ms: self.anchor.timestamp_millis(),
            last_time_ms: self.last_time.map(|time| time.timestamp_millis()),
        })
    }

    // Track the actual wake time, not the end of a potentially much slower
    // parallel tool batch. The time is already in the model-visible tool result.
    pub(crate) fn record_rest(&mut self, id: &str, time: &str) {
        if let Ok(time) = time.parse::<DateTime<Utc>>()
            && self.last_time.is_none_or(|last| time >= last)
        {
            self.last_time = Some(time);
            self.rest_call = Some(id.to_owned());
        }
    }

    fn update(&mut self, context: &mut ContextManager, enabled: bool, now: DateTime<Utc>) -> bool {
        let window = context.context().compaction.count;
        let fresh = self.window != Some(window);
        if fresh {
            self.window = Some(window);
            self.enabled = context.context().persistent_mode();
            // An adopted background compaction can retain a just-finished rest.
            if !self.rest_call.as_deref().is_some_and(|id| {
                context
                    .model_messages()
                    .entries()
                    .iter()
                    .any(|entry| entry.descriptor.tool_call_id.as_deref() == Some(id))
            }) {
                self.last_time = None;
                self.rest_call = None;
            }
        }
        let changed = self.enabled != enabled;
        if changed {
            self.enabled = enabled;
            if enabled {
                self.anchor = now;
            }
            context.append_internal(
                MessageKind::PersistentMode(enabled),
                if enabled {
                    INSTRUCTIONS.trim()
                } else {
                    DISABLED
                },
            );
        }
        if !enabled {
            self.last_time = None;
            self.rest_call = None;
            return changed;
        }

        let renew = now - self.anchor >= RENEW_AFTER;
        if renew {
            // Renew once from this reading, even if several intervals elapsed.
            self.anchor = now;
        }
        let mut notes = Vec::new();
        if fresh || changed {
            notes.push(format!(
                "<persistent_budget>\n{BUDGET}\nDeadline: {}\n</persistent_budget>",
                timestamp(self.anchor + WINDOW)
            ));
        } else if renew {
            notes.push(format!(
                "<persistent_budget>Updated soft deadline: {}</persistent_budget>",
                timestamp(self.anchor + WINDOW)
            ));
        }
        if self
            .last_time
            .is_none_or(|last| now < last || now - last >= REMINDER_INTERVAL)
        {
            notes.push(format!(
                "<current_time_reminder>{}</current_time_reminder>",
                timestamp(now)
            ));
            self.last_time = Some(now);
            self.rest_call = None;
        }
        if notes.is_empty() {
            return false;
        }
        context.append_internal(MessageKind::PersistentTime, notes.join("\n"));
        true
    }
}

impl TurnExecution {
    pub(crate) fn update_persistent_context(&mut self) -> bool {
        let enabled = self.config.borrow().persistent;
        self.persistent
            .update(&mut self.context, enabled, Utc::now())
    }

    pub(crate) fn compaction_builder(&self) -> SystemPromptBuilder {
        builder(&self.prompt_builder, self.config.borrow().persistent)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use dwo_context::CompactionPlanner;

    fn start() -> DateTime<Utc> {
        "2026-01-01T00:00:00Z".parse().unwrap()
    }

    fn last(ctx: &ContextManager) -> String {
        let messages = ctx.model_messages();
        messages
            .read(messages.len() - 1)
            .unwrap()
            .content
            .to_string()
    }

    #[test]
    fn reminders_are_request_driven_and_budget_renews_from_the_actual_request() {
        let t = start();
        let mut turn = PersistentTurn::new(t);
        let mut ctx = ContextManager::new(SessionContext::default());
        assert!(!turn.update(&mut ctx, false, t));
        assert!(ctx.model_messages().is_empty());
        assert!(turn.update(&mut ctx, true, t));
        assert!(last(&ctx).contains("2026-01-02T00:00:00Z"));
        assert!(last(&ctx).contains("<current_time_reminder>2026-01-01T00:00:00Z"));
        assert!(!turn.update(&mut ctx, true, t + TimeDelta::seconds(299)));
        assert!(turn.update(&mut ctx, true, t + TimeDelta::seconds(300)));
        assert!(!last(&ctx).contains("persistent_budget"));
        assert!(turn.update(&mut ctx, true, t + TimeDelta::seconds(43199)));
        assert!(!last(&ctx).contains("persistent_budget"));
        assert!(turn.update(&mut ctx, true, t + TimeDelta::hours(12)));
        assert!(last(&ctx).contains("2026-01-02T12:00:00Z"));
        assert!(!last(&ctx).contains("current_time_reminder"));
        let len = ctx.model_messages().len();
        assert!(turn.update(&mut ctx, true, t + TimeDelta::hours(49)));
        assert!(last(&ctx).contains("2026-01-04T01:00:00Z"));
        assert_eq!(ctx.model_messages().len(), len + 1);
        assert!(!turn.update(&mut ctx, true, t + TimeDelta::hours(49)));
        assert!(turn.update(&mut ctx, false, t + TimeDelta::hours(49)));
        assert_eq!(last(&ctx), DISABLED);
        assert!(!turn.update(&mut ctx, false, t + TimeDelta::hours(70)));
        assert!(turn.update(&mut ctx, true, t + TimeDelta::hours(71)));
        assert!(last(&ctx).contains("2026-01-04T23:00:00Z"));
    }

    #[test]
    fn rest_suppresses_only_the_time_reminder_and_uses_the_latest_wake() {
        let t = start();
        let wake = t + RENEW_AFTER;
        let mut turn = PersistentTurn::new(t);
        let mut ctx = ContextManager::new(SessionContext::default());
        assert!(turn.update(&mut ctx, true, t));
        turn.record_rest("long", &timestamp(wake));
        turn.record_rest("short", &timestamp(t + TimeDelta::minutes(1)));
        assert!(turn.update(&mut ctx, true, wake));
        assert!(last(&ctx).contains("2026-01-02T12:00:00Z"));
        assert!(!last(&ctx).contains("current_time_reminder"));
        assert!(!turn.update(&mut ctx, true, wake + TimeDelta::seconds(299)));
        assert!(turn.update(&mut ctx, true, wake + TimeDelta::seconds(300)));
        assert!(last(&ctx).contains("<current_time_reminder>2026-01-01T12:05:00Z"));
    }

    #[test]
    fn resumed_clock_advances_without_restarting_the_window() {
        let t = start();
        let mut turn = PersistentTurn::new(t);
        let mut ctx = ContextManager::new(SessionContext::default());
        assert!(turn.update(&mut ctx, true, t));
        let mut saved = ctx.into_context();
        saved.persistent_timing = turn.timing("same");
        let mut resumed = PersistentTurn::start(&saved, "same", t + TimeDelta::seconds(299));
        let mut next = PersistentTurn::start(&saved, "new", t + TimeDelta::hours(2));
        let mut ctx = ContextManager::new(saved);
        assert!(!resumed.update(&mut ctx, true, t + TimeDelta::seconds(299)));
        assert!(resumed.update(&mut ctx, true, t + REMINDER_INTERVAL));
        assert!(!last(&ctx).contains("persistent_budget"));
        assert!(resumed.update(&mut ctx, true, t + RENEW_AFTER));
        assert!(last(&ctx).contains("2026-01-02T12:00:00Z"));
        assert!(next.update(&mut ctx, true, t + TimeDelta::hours(2)));
        assert!(last(&ctx).contains("2026-01-02T02:00:00Z"));
    }

    fn test_builder(dir: &std::path::Path) -> SystemPromptBuilder {
        std::fs::create_dir(dir.join(".agents")).unwrap();
        std::fs::write(dir.join(".agents/SYSTEM.md"), "Test agent.").unwrap();
        SystemPromptBuilder::new(dir, dir)
    }

    #[test]
    fn background_compaction_uses_the_latest_mode_and_preserves_live_user_input() {
        let dir = tempfile::tempdir().unwrap();
        let base = test_builder(dir.path());
        let mut ctx = ContextManager::initialize(&base).unwrap();
        ctx.append_user("first");
        let snapshot = ctx.snapshot_entries();
        let mut background = ctx.clone();
        let plan = CompactionPlanner::default()
            .build(background.context())
            .unwrap();
        let mut turn = PersistentTurn::new(start());
        turn.update(&mut ctx, true, start());
        ctx.append_user("live");
        background.apply_compaction(plan, "", &base, &[]).unwrap();
        let result = crate::compaction::CompactionResult {
            context: background,
            summary: None,
            compacted: true,
        }
        .with_current_mode(&base, true, &[])
        .unwrap();
        assert!(ctx.adopt_compaction(result.context, &snapshot, &[]));
        assert!(ctx.context().persistent_prefix());
        assert_eq!(last(&ctx), "live");
        assert!(
            ctx.model_messages()
                .entries()
                .iter()
                .all(|e| !e.descriptor.kind.is_persistent_control())
        );
        assert!(turn.update(&mut ctx, true, start() + TimeDelta::hours(1)));
        assert!(last(&ctx).contains("2026-01-02T00:00:00Z"));
    }

    #[test]
    fn compaction_excludes_only_typed_controls_and_preserves_the_turn_budget() {
        let t = start();
        let mut turn = PersistentTurn::new(t);
        let mut ctx = ContextManager::new(SessionContext::default());
        ctx.append_user("<persistent_mode>user text</persistent_mode>");
        assert!(turn.update(&mut ctx, true, t));
        ctx.append_assistant("answer", vec![]);
        let plan = CompactionPlanner::default().build(ctx.context()).unwrap();
        assert!(plan.needs_replacement());
        assert!(!plan.has_compactable_history());
        assert_eq!(plan.reserved_messages.len(), 2);
        assert!(
            plan.reserved_messages[0]
                .content
                .to_string()
                .contains("user text")
        );
        let dir = tempfile::tempdir().unwrap();
        let base = test_builder(dir.path());
        ctx.apply_compaction(plan, "", &builder(&base, true), &[])
            .unwrap();
        assert!(ctx.context().persistent_prefix());
        assert!(turn.update(&mut ctx, true, t + TimeDelta::hours(2)));
        assert!(last(&ctx).contains("2026-01-02T00:00:00Z"));
        assert!(last(&ctx).contains("2026-01-01T02:00:00Z"));
    }
}
