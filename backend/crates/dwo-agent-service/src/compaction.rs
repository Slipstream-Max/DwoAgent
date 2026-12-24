use std::sync::Arc;
use std::time::Instant;

use anyhow::Result;
use dwo_context::compaction::strip_tool_call_text;
use dwo_context::{
    COMPACT_CHUNK_INSTRUCTION, COMPACT_MERGE_INSTRUCTION, CompactionPlanner, CompactionView,
    ContextManager, ContextMessage, ContextMessages, ItemBudget, MessageEntry, MessageKind,
    PlannedCompaction, SessionContext, SystemPromptBuilder, render_messages_for_chunked_summary,
    slim_summary_messages, split_utf8_chunks,
};
use dwo_hooks::HookEventName;
use dwo_model_client::{ModelClient, ModelClientError, ModelSelection, request_with_max_attempts};
use serde_json::{Map, Value, json};
use tokio_util::sync::CancellationToken;

use crate::MessageId;
use crate::events::{CompactionTrigger, NotificationLevel};
use crate::turn::{ModelStep, TurnError, TurnExecution, TurnUpdate};

/// How long to wait before starting another background pass after one could
/// not be used.
const BACKGROUND_COMPACTION_RETRY: std::time::Duration = std::time::Duration::from_secs(60);

/// Total request attempts per compaction stage (full -> slimmed -> chunked).
const COMPACTION_STAGE_ATTEMPTS: u32 = 2;
const PREVIOUS_HANDOFF_LABEL: &str = "Previous handoff summary to update (keep relevant facts; remove resolved or superseded items):";
/// Default maximum UTF-8 bytes per segment in chunked fallback compaction.
const DEFAULT_CHUNK_MAX_BYTES: usize = 64 * 1024;
/// Minimum UTF-8 bytes per segment so chunking cannot degenerate into tiny slices.
const MIN_CHUNK_MAX_BYTES: usize = 4 * 1024;
/// Upper cap on UTF-8 bytes per segment so each fallback call stays lightweight.
const MAX_CHUNK_MAX_BYTES: usize = 128 * 1024;

/// A compaction running against a snapshot of the context while the turn keeps
/// streaming. Its result is folded in only if nothing but appends happened.
pub(crate) struct BackgroundCompaction {
    snapshot: Vec<MessageEntry>,
    provider: Option<String>,
    cancellation: CancellationToken,
    task: tokio::task::JoinHandle<Result<CompactionResult>>,
}

impl BackgroundCompaction {
    pub(crate) fn is_finished(&self) -> bool {
        self.task.is_finished()
    }

    /// Stop detached work when the turn ends without adopting it.
    pub(crate) fn cancel(self) {
        self.cancellation.cancel();
        self.task.abort();
    }
}

pub(crate) struct CompactionRequest {
    pub selection: ModelSelection,
    /// `model.summary`: overrides the model that writes the summary. `None`
    /// keeps the normal session-model behavior.
    pub summary: Option<ModelSelection>,
    pub trigger: CompactionTrigger,
    /// Present only for item-limit recovery. The planner then reserves an
    /// item-count-aware tail instead of using the byte budget alone.
    pub budget: Option<ItemBudget>,
}

pub(crate) struct CompactionUsageContext {
    pub session_id: crate::SessionId,
    pub session_title: String,
    pub tracker: crate::usage_tracker::UsageTracker,
}

pub(crate) struct CompactionResult {
    pub context: ContextManager,
    pub summary: Option<String>,
    pub compacted: bool,
}

impl CompactionResult {
    /// A mode change can arrive while the summary is being generated.
    /// Resolve it before publishing the new context, while its prefix is mutable.
    pub(crate) fn with_current_mode(
        mut self,
        base: &SystemPromptBuilder,
        enabled: bool,
        tools: &[Value],
    ) -> Result<Self> {
        if self.compacted && self.context.context().persistent_prefix() != enabled {
            let prompt = crate::persistent::builder(base, enabled).rebuild()?;
            self.context.replace_system_prompt(prompt);
            self.context.refresh_usage(tools);
        }
        Ok(self)
    }
}

pub(crate) fn selection_for_context(
    context: &SessionContext,
    requested: ModelSelection,
) -> ModelSelection {
    match &context.usage.last_model {
        Some(model) => ModelSelection {
            model: model.clone(),
            reasoning: context.usage.last_reasoning.clone(),
        },
        None => requested,
    }
}

/// Decide which model performs compaction:
/// - If the current context fits within the target model's acceptable compaction
///   budget (`compact_trigger_tokens = (window - max_output) * trigger_ratio`),
///   use `requested` directly so switching away from a broken or previous model
///   actually hands compaction to the newly selected model.
/// - Otherwise (e.g. switching from a larger-window model to a smaller one whose
///   compaction budget is already exceeded), keep using `last_model` +
///   `last_reasoning` to summarize first.
pub(crate) fn selection_for_compaction(
    context: &SessionContext,
    requested: ModelSelection,
    model: &dyn ModelClient,
) -> ModelSelection {
    if context.usage.last_model.is_none() {
        return requested;
    }
    if context
        .usage
        .last_model
        .as_deref()
        .is_some_and(|last| last == requested.model)
    {
        return requested;
    }
    let current_tokens = context.usage.current_tokens;
    if let Ok(limits) = model.model_limits(&requested.model)
        && current_tokens <= limits.compact_trigger_tokens
    {
        return requested;
    }
    selection_for_context(context, requested)
}

/// Pick the selection that writes the compaction summary.
///
/// `model.summary` wins when it is a valid selection for this client and either
/// it is the model that already owns the history or its compaction budget still
/// covers the full history. Otherwise the normal switch-safety rules apply (see
/// [`selection_for_compaction`]), so an unavailable or too-small summary model
/// can never break compaction.
pub(crate) fn selection_for_summary(
    context: &SessionContext,
    requested: ModelSelection,
    summary: Option<ModelSelection>,
    model: &dyn ModelClient,
) -> ModelSelection {
    let fallback = selection_for_compaction(context, requested, model);
    let Some(summary) = summary else {
        return fallback;
    };
    if let Err(error) = model.validate_selection(&summary) {
        tracing::warn!(
            event = "context.compaction_summary_unavailable",
            model = %summary.model,
            error = %error,
            "configured summary model is not usable; falling back to the session model"
        );
        return fallback;
    }
    // Only a different model needs the switch-safety budget check: the model
    // that already owns the history can always summarize it again, and this
    // keeps a `reasoning`-only override working at the hard trigger.
    if summary.model == fallback.model {
        return summary;
    }
    match model.model_limits(&summary.model) {
        Ok(limits) if context.usage.current_tokens <= limits.compact_trigger_tokens => summary,
        Ok(limits) => {
            tracing::warn!(
                event = "context.compaction_summary_too_large",
                model = %summary.model,
                used_tokens = context.usage.current_tokens,
                compact_trigger_tokens = limits.compact_trigger_tokens,
                "configured summary model cannot take the current history; falling back to the session model"
            );
            fallback
        }
        Err(error) => {
            tracing::warn!(
                event = "context.compaction_summary_unavailable",
                model = %summary.model,
                error = %error,
                "configured summary model is not usable; falling back to the session model"
            );
            fallback
        }
    }
}

fn chunk_byte_limit(model: &dyn ModelClient, model_id: &str) -> usize {
    let Ok(limits) = model.model_limits(model_id) else {
        return DEFAULT_CHUNK_MAX_BYTES;
    };
    // Budget each UTF-8 chunk to at most ~1/4 of the model's compaction trigger
    // (assuming ~2 UTF-8 bytes/token conservatively for mixed CJK/ASCII text),
    // clamped to a safe range so each request remains small and reliable.
    let target_tokens = (limits.compact_trigger_tokens / 4).max(1);
    let bytes = target_tokens.saturating_mul(2);
    usize::try_from(bytes)
        .unwrap_or(MAX_CHUNK_MAX_BYTES)
        .clamp(MIN_CHUNK_MAX_BYTES, MAX_CHUNK_MAX_BYTES)
}

fn is_fatal_compaction_error(error: &ModelClientError) -> bool {
    matches!(
        error,
        ModelClientError::Cancelled
            | ModelClientError::Authentication { .. }
            | ModelClientError::Config(_)
            | ModelClientError::UnknownModel(_)
            | ModelClientError::MissingApiKey(_)
    )
}

async fn request_summary_attempts(
    model: &Arc<dyn ModelClient>,
    selection: &ModelSelection,
    messages: &ContextMessages,
    cancellation: &CancellationToken,
    max_attempts: u32,
    usage_ctx: Option<&CompactionUsageContext>,
) -> std::result::Result<String, ModelClientError> {
    request_with_max_attempts(cancellation, max_attempts, || {
        let model = Arc::clone(model);
        let selection = selection.clone();
        let cancellation = cancellation.clone();
        async move {
            let reply = model
                .request(selection.clone(), messages, None, None, cancellation)
                .await?;
            if let Some(ctx) = usage_ctx {
                ctx.tracker.record(
                    ctx.session_id.clone(),
                    ctx.session_title.clone(),
                    model.as_ref(),
                    &selection.model,
                    reply.usage,
                );
            }
            let summary = strip_tool_call_text(&reply.content);
            if summary.trim().is_empty() {
                return Err(ModelClientError::invalid_response(
                    "summary response must contain usable text",
                ));
            }
            Ok(match summary {
                std::borrow::Cow::Borrowed(_) => reply.content,
                std::borrow::Cow::Owned(summary) => summary,
            })
        }
    })
    .await
}

async fn summarize_chunked(
    model: &Arc<dyn ModelClient>,
    selection: &ModelSelection,
    slimmed: &[ContextMessage],
    cancellation: &CancellationToken,
    max_bytes: usize,
    usage_ctx: Option<&CompactionUsageContext>,
    previous_handoff: Option<&str>,
) -> std::result::Result<String, ModelClientError> {
    let rendered = render_messages_for_chunked_summary(slimmed);
    let chunks = split_utf8_chunks(&rendered, max_bytes);
    if chunks.is_empty() {
        return Err(ModelClientError::invalid_response(
            "chunked summary input is empty",
        ));
    }
    let total = chunks.len();
    let mut partials = Vec::with_capacity(total);
    for (index, chunk) in chunks.into_iter().enumerate() {
        let header = format!(
            "Segment {}/{total} of conversation history:\n\n{chunk}",
            index + 1
        );
        let messages = ContextMessages::from(vec![
            ContextMessage::system(COMPACT_CHUNK_INSTRUCTION),
            ContextMessage::user(header),
        ]);
        let partial = request_summary_attempts(
            model,
            selection,
            &messages,
            cancellation,
            COMPACTION_STAGE_ATTEMPTS,
            usage_ctx,
        )
        .await?;
        partials.push(format!("## Segment {}/{total}\n{partial}", index + 1));
    }
    if partials.len() == 1 && previous_handoff.is_none() {
        return Ok(partials.pop().unwrap_or_default());
    }
    let combined = partials.join("\n\n");
    let mut merge_messages = ContextMessages::from(vec![
        ContextMessage::system(COMPACT_MERGE_INSTRUCTION),
        ContextMessage::user(combined),
    ]);
    if let Some(previous_handoff) = previous_handoff {
        merge_messages.push(ContextMessage::user(format!(
            "{PREVIOUS_HANDOFF_LABEL}\n\n{previous_handoff}"
        )));
    }
    request_summary_attempts(
        model,
        selection,
        &merge_messages,
        cancellation,
        COMPACTION_STAGE_ATTEMPTS,
        usage_ctx,
    )
    .await
}

fn prepare_summary_history(
    messages: &ContextMessages,
) -> Result<(ContextMessages, Option<String>)> {
    let Some(index) = messages
        .entries()
        .iter()
        .rposition(|entry| entry.descriptor.kind == MessageKind::CompactionSummary)
    else {
        return Ok((messages.clone(), None));
    };
    let mut summary = messages.read(index)?;
    let Some(previous_handoff) = summary.content.as_text().map(str::to_owned) else {
        return Ok((messages.clone(), None));
    };
    summary.content = format!("{PREVIOUS_HANDOFF_LABEL}\n\n{previous_handoff}").into();
    let mut entries = messages.entries().to_vec();
    entries[index] = MessageEntry::resident(summary);
    Ok((
        ContextMessages::from_entries(entries),
        Some(previous_handoff),
    ))
}

pub(crate) async fn execute(
    mut context: ContextManager,
    prompt_builder: &SystemPromptBuilder,
    model: &Arc<dyn ModelClient>,
    tools: &[Value],
    cancellation: &CancellationToken,
    request: CompactionRequest,
    usage_ctx: Option<&CompactionUsageContext>,
) -> Result<CompactionResult> {
    let CompactionRequest {
        selection: requested,
        summary: summary_override,
        trigger,
        budget,
    } = request;
    context.refresh_usage(tools);
    let planner = CompactionPlanner::default();
    let planned = if let Some(budget) = budget.as_ref() {
        planner.build_with_item_budget(context.context(), budget)?
    } else {
        PlannedCompaction {
            plan: match trigger {
                CompactionTrigger::Recovery => planner.build_recovery(context.context())?,
                _ => planner.build(context.context())?,
            },
            stats: Default::default(),
        }
    };
    let stats = planned.stats;
    if let Some(budget) = budget.as_ref()
        && !stats.final_met
    {
        anyhow::bail!(
            "compaction item budget cannot fit the final context: final_items={}, limit={}",
            stats.final_items,
            budget.item_limit()
        );
    }
    // Chunking changes how the summary is produced, not how many items the
    // reserved tail keeps. `final_met` is guaranteed by the planner now, so
    // only a summary-request overflow justifies skipping full/slim.
    let force_chunked = budget.is_some() && !stats.summary_met;
    let plan = planned.plan;
    if budget.is_some() {
        tracing::info!(
            event = "context.compaction_item_budget",
            summary_request_items = stats.summary_request_items,
            final_items = stats.final_items,
            reserved_items = stats.reserved_items,
            tail_items = stats.tail_items,
            tail_met = stats.tail_met,
            summary_met = stats.summary_met,
            final_met = stats.final_met,
            force_chunked,
            "compaction item budget evaluated"
        );
    }
    let should_apply = plan.needs_replacement()
        || context.context().persistent_prefix() != prompt_builder.has_persistent_prompt();
    if !should_apply {
        return Ok(CompactionResult {
            context,
            summary: None,
            compacted: false,
        });
    }

    let summary = if plan.has_compactable_history() {
        let selection = selection_for_summary(
            context.context(),
            requested,
            summary_override,
            model.as_ref(),
        );
        summarize(
            model,
            &selection,
            &plan.view,
            cancellation,
            usage_ctx,
            force_chunked,
        )
        .await?
    } else {
        String::new()
    };
    let display_summary = (!summary.is_empty()).then_some(summary.clone());
    context.apply_compaction(plan, summary, prompt_builder, tools)?;
    Ok(CompactionResult {
        context,
        summary: display_summary,
        compacted: true,
    })
}

/// Run the full -> slim -> chunked summary pipeline.
///
/// `force_chunked` skips the first two stages when the item budget already
/// proves that a single full-history request cannot fit.
async fn summarize(
    model: &Arc<dyn ModelClient>,
    selection: &ModelSelection,
    view: &CompactionView,
    cancellation: &CancellationToken,
    usage_ctx: Option<&CompactionUsageContext>,
    force_chunked: bool,
) -> Result<String> {
    let (view_messages, previous_handoff) = prepare_summary_history(&view.messages)?;

    if force_chunked {
        let materialized = view_messages.materialize()?;
        let slimmed = slim_summary_messages(&materialized);
        let max_bytes = chunk_byte_limit(model.as_ref(), &selection.model);
        let chunks = chunked_messages(&slimmed);
        if chunks.is_empty() {
            // The view only contains a previous compaction summary (or other
            // filtered entries). That summary is already a usable handoff, and
            // the full request would be two items; do not fail the turn.
            if let Some(handoff) = previous_handoff.as_deref() {
                tracing::info!(
                    event = "context.compaction_chunked_empty",
                    model = %selection.model,
                    "chunked summary has no non-summary input; reusing previous handoff"
                );
                return Ok(handoff.to_string());
            }
            return Err(
                ModelClientError::invalid_response("chunked summary input is empty").into(),
            );
        }
        tracing::info!(
            event = "context.compaction_chunked_first",
            model = %selection.model,
            max_bytes,
            "item budget cannot fit a full summary; starting with chunked history"
        );
        return Ok(summarize_chunked(
            model,
            selection,
            &chunks,
            cancellation,
            max_bytes,
            usage_ctx,
            previous_handoff.as_deref(),
        )
        .await?);
    }

    let mut full_messages =
        ContextMessages::from(vec![ContextMessage::system(view.instruction.clone())]);
    full_messages.extend(view_messages.clone());

    // Stage 1: full-history summary (up to 2 attempts).
    match request_summary_attempts(
        model,
        selection,
        &full_messages,
        cancellation,
        COMPACTION_STAGE_ATTEMPTS,
        usage_ctx,
    )
    .await
    {
        Ok(summary) => return Ok(summary),
        Err(error) if is_fatal_compaction_error(&error) => return Err(error.into()),
        Err(first_error) => {
            tracing::warn!(
                event = "context.compaction_fallback_slim",
                model = %selection.model,
                error = %first_error,
                "full compaction summary failed; retrying with slimmed history"
            );
        }
    }

    let materialized = view_messages.materialize()?;
    let slimmed = slim_summary_messages(&materialized);
    let mut slim_messages =
        ContextMessages::from(vec![ContextMessage::system(view.instruction.clone())]);
    slim_messages.extend(ContextMessages::from(slimmed.clone()));

    // Stage 2: slimmed-history summary (up to 2 attempts).
    match request_summary_attempts(
        model,
        selection,
        &slim_messages,
        cancellation,
        COMPACTION_STAGE_ATTEMPTS,
        usage_ctx,
    )
    .await
    {
        Ok(summary) => Ok(summary),
        Err(error) if is_fatal_compaction_error(&error) => Err(error.into()),
        Err(slim_error) => {
            let max_bytes = chunk_byte_limit(model.as_ref(), &selection.model);
            tracing::warn!(
                event = "context.compaction_fallback_chunked",
                model = %selection.model,
                max_bytes,
                error = %slim_error,
                "slimmed compaction summary failed; retrying with UTF-8 chunked summary"
            );
            // Stage 3: UTF-8 chunked summarization + merge (2 attempts each).
            // If this also fails, return the error and leave the live context untouched.
            Ok(summarize_chunked(
                model,
                selection,
                &chunked_messages(&slimmed),
                cancellation,
                max_bytes,
                usage_ctx,
                previous_handoff.as_deref(),
            )
            .await?)
        }
    }
}

fn chunked_messages(slimmed: &[ContextMessage]) -> Vec<ContextMessage> {
    slimmed
        .iter()
        .filter(|message| message.kind != MessageKind::CompactionSummary)
        .cloned()
        .collect()
}

fn compaction_trigger_str(trigger: CompactionTrigger) -> &'static str {
    match trigger {
        CompactionTrigger::Manual => "manual",
        CompactionTrigger::Automatic
        | CompactionTrigger::Background
        | CompactionTrigger::Recovery => "auto",
    }
}

pub(crate) async fn compact(
    turn: &mut TurnExecution,
    selection: ModelSelection,
    trigger: CompactionTrigger,
    budget: Option<ItemBudget>,
) -> anyhow::Result<bool> {
    let trigger_str = compaction_trigger_str(trigger);
    {
        let mut extra = Map::new();
        extra.insert("trigger".to_string(), json!(trigger_str));
        extra.insert("model".to_string(), json!(selection.model));
        let cb = turn.async_hook_callback();
        let outcome = turn
            .hooks
            .dispatch(
                HookEventName::PreCompact,
                &turn.hook_ctx,
                turn.parent_session_id.as_deref(),
                Some(trigger_str),
                None,
                None,
                extra,
                Some(&cb),
            )
            .await;
        turn.log_hook_warnings(HookEventName::PreCompact, &outcome.warnings);
        if outcome.is_blocked() {
            tracing::info!(
                event = "context.compaction_blocked_by_hook",
                session_id = %turn.session_id,
                turn_id = %turn.turn_id,
                reason = outcome.reason.as_deref(),
                "context compaction skipped by PreCompact hook"
            );
            return Ok(false);
        }
    }

    let compaction_id = format!("cmp_{}", uuid::Uuid::new_v4().simple());
    let message_id =
        MessageId::parse(format!("notification:compaction:{compaction_id}")).unwrap_or_default();
    turn.emit(TurnUpdate::Notification {
        turn_id: turn.turn_id.clone(),
        message_id: Some(message_id.clone()),
        category: "compaction_started".to_string(),
        level: NotificationLevel::Info,
        text: "Compacting context...".to_string(),
        data: json!({
            "compactionId": compaction_id,
            "trigger": trigger,
        }),
    });
    let started = Instant::now();
    tracing::info!(
        event = "context.compaction_started",
        session_id = %turn.session_id,
        turn_id = %turn.turn_id,
        model = %selection.model,
        "context compaction started"
    );
    let result = async {
        let summary = turn.compaction_summary_selection();
        let context = turn.context.clone();
        let usage_ctx = CompactionUsageContext {
            session_id: turn.session_id.clone(),
            session_title: turn.session_title.clone(),
            tracker: turn.usage_tracker.clone(),
        };
        let result = execute(
            context,
            &turn.compaction_builder(),
            &turn.model,
            turn.tools.schemas(),
            &turn.cancellation,
            CompactionRequest {
                selection: selection.clone(),
                summary,
                trigger,
                budget,
            },
            Some(&usage_ctx),
        )
        .await?
        .with_current_mode(
            &turn.prompt_builder,
            turn.config.borrow().persistent,
            turn.tools.schemas(),
        )?;
        let compacted = result.compacted;
        turn.context = result.context;
        if compacted {
            turn.pending_compaction_trigger = Some(trigger);
            let mut extra = Map::new();
            extra.insert("trigger".to_string(), json!(trigger_str));
            extra.insert(
                "compact_summary".to_string(),
                json!(result.summary.clone().unwrap_or_default()),
            );
            extra.insert("model".to_string(), json!(selection.model));
            let cb = turn.async_hook_callback();
            let outcome = turn
                .hooks
                .dispatch(
                    HookEventName::PostCompact,
                    &turn.hook_ctx,
                    turn.parent_session_id.as_deref(),
                    Some(trigger_str),
                    None,
                    None,
                    extra,
                    Some(&cb),
                )
                .await;
            turn.log_hook_warnings(HookEventName::PostCompact, &outcome.warnings);
            if let Some(ctx_text) = outcome.additional_context {
                turn.context.append_internal(
                    MessageKind::Runtime,
                    format!("<hook_context event=\"PostCompact\">\n{ctx_text}\n</hook_context>"),
                );
            }
        }
        turn.checkpoint().await?;
        anyhow::Ok((compacted, result.summary))
    }
    .await;
    let (compacted, summary) = match result {
        Ok(result) => result,
        Err(error) => {
            if turn.cancellation.is_cancelled() {
                turn.emit(TurnUpdate::Notification {
                    turn_id: turn.turn_id.clone(),
                    message_id: Some(message_id.clone()),
                    category: "compaction_cancelled".to_string(),
                    level: NotificationLevel::Warning,
                    text: "Context compaction cancelled.".to_string(),
                    data: json!({"compactionId": compaction_id}),
                });
            } else {
                turn.emit(TurnUpdate::Notification {
                    turn_id: turn.turn_id.clone(),
                    message_id: Some(message_id.clone()),
                    category: "compaction_failed".to_string(),
                    level: NotificationLevel::Error,
                    text: "Context compaction failed.".to_string(),
                    data: json!({
                        "compactionId": compaction_id,
                        "error": format!("{error:#}"),
                    }),
                });
            }
            return Err(error);
        }
    };
    turn.emit(TurnUpdate::Notification {
        turn_id: turn.turn_id.clone(),
        message_id: Some(message_id),
        category: "compaction_completed".to_string(),
        level: NotificationLevel::Success,
        text: "Context compacted.".to_string(),
        data: json!({
            "compactionId": compaction_id,
            "summary": summary,
            "compacted": compacted,
        }),
    });
    tracing::info!(
        event = "context.compaction_completed",
        session_id = %turn.session_id,
        turn_id = %turn.turn_id,
        model = %selection.model,
        duration_ms = started.elapsed().as_millis() as u64,
        "context compaction completed"
    );
    Ok(compacted)
}

impl TurnExecution {
    /// `model.summary` resolved from the shared auxiliary models at the moment
    /// the compaction starts, so a profile reload applies to the next
    /// compaction even for a session that is already running.
    fn compaction_summary_selection(&self) -> Option<ModelSelection> {
        self.auxiliary
            .read()
            .expect("auxiliary models lock poisoned")
            .summary_selection()
    }

    pub(crate) async fn maybe_compact(&mut self, model_step: &ModelStep) -> Result<(), TurnError> {
        let limits = self
            .model
            .model_limits(&model_step.selection.model)
            .map_err(|error| self.fail("compact context", format!("{error:#}")))?;
        let tools = self.tools.schemas().to_vec();

        // Adopt a background pass that finished while the turn was streaming,
        // so this request already sees the compacted history.
        if self
            .background_compaction
            .as_ref()
            .is_some_and(BackgroundCompaction::is_finished)
        {
            self.settle_background().await;
        }

        let mut used = self.context.refresh_usage(&tools);
        if used >= limits.compact_trigger_tokens && self.background_compaction.is_some() {
            // The hard line wins: join the pass that is already running rather
            // than throwing away the summary it has almost finished.
            self.settle_background().await;
            used = self.context.refresh_usage(&tools);
        }

        if used >= limits.compact_trigger_tokens {
            let compacted = compact(
                self,
                model_step.selection.clone(),
                CompactionTrigger::Automatic,
                None,
            )
            .await;
            if let Err(error) = compacted {
                return Err(self.fail("compact context", format!("{error:#}")));
            }
            return Ok(());
        }

        let ready = self
            .background_compaction_backoff
            .is_none_or(|backoff| Instant::now() >= backoff);
        if let Some(soft) = limits.compact_soft_trigger_tokens
            && self.background_compaction.is_none()
            && ready
            && used >= soft
        {
            let background = start_background(self, model_step.selection.clone());
            self.background_compaction = Some(background);
            tracing::debug!(
                event = "context.compaction_scheduled",
                session_id = %self.session_id,
                turn_id = %self.turn_id,
                used_tokens = used,
                soft_trigger_tokens = soft,
                hard_trigger_tokens = limits.compact_trigger_tokens,
                "background compaction started"
            );
        }
        Ok(())
    }

    /// Join the running background pass, adopt it when it is still valid for
    /// the live history, and back off for a while when it cannot be used.
    async fn settle_background(&mut self) {
        let Some(background) = self.background_compaction.take() else {
            return;
        };
        match apply_background(self, background).await {
            Ok(true) => self.background_compaction_backoff = None,
            Ok(false) => {
                self.background_compaction_backoff =
                    Some(Instant::now() + BACKGROUND_COMPACTION_RETRY);
            }
            Err(error) => {
                tracing::warn!(
                    event = "context.compaction_background_failed",
                    session_id = %self.session_id,
                    turn_id = %self.turn_id,
                    error = %format!("{error:#}"),
                    "background compaction failed"
                );
                self.background_compaction_backoff =
                    Some(Instant::now() + BACKGROUND_COMPACTION_RETRY);
            }
        }
    }
}

fn start_background(turn: &TurnExecution, selection: ModelSelection) -> BackgroundCompaction {
    let snapshot = turn.context.snapshot_entries();
    let provider = turn.context.context().provider.clone();
    let summary = turn.compaction_summary_selection();
    let cancellation = turn.cancellation.child_token();
    let context = turn.context.clone();
    let prompt_builder = turn.compaction_builder();
    let model = Arc::clone(&turn.model);
    let tools = turn.tools.schemas().to_vec();
    let task_cancellation = cancellation.clone();
    let usage_ctx = CompactionUsageContext {
        session_id: turn.session_id.clone(),
        session_title: turn.session_title.clone(),
        tracker: turn.usage_tracker.clone(),
    };
    let task = tokio::spawn(async move {
        execute(
            context,
            &prompt_builder,
            &model,
            &tools,
            &task_cancellation,
            CompactionRequest {
                selection,
                summary,
                trigger: CompactionTrigger::Background,
                budget: None,
            },
            Some(&usage_ctx),
        )
        .await
    });
    BackgroundCompaction {
        snapshot,
        provider,
        cancellation,
        task,
    }
}

/// Fold a finished background compaction into the live context, keeping every
/// message the turn appended meanwhile.
async fn apply_background(
    turn: &mut TurnExecution,
    background: BackgroundCompaction,
) -> Result<bool> {
    let BackgroundCompaction {
        snapshot,
        provider,
        task,
        ..
    } = background;
    let result = task.await??;
    if !result.compacted || turn.context.context().provider != provider {
        return Ok(false);
    }
    {
        let mut extra = Map::new();
        extra.insert("trigger".to_string(), json!("auto"));
        let cb = turn.async_hook_callback();
        let outcome = turn
            .hooks
            .dispatch(
                HookEventName::PreCompact,
                &turn.hook_ctx,
                turn.parent_session_id.as_deref(),
                Some("auto"),
                None,
                None,
                extra,
                Some(&cb),
            )
            .await;
        turn.log_hook_warnings(HookEventName::PreCompact, &outcome.warnings);
        if outcome.is_blocked() {
            return Ok(false);
        }
    }
    let result = result.with_current_mode(
        &turn.prompt_builder,
        turn.config.borrow().persistent,
        turn.tools.schemas(),
    )?;
    if !turn
        .context
        .adopt_compaction(result.context, &snapshot, turn.tools.schemas())
    {
        return Ok(false);
    }
    turn.pending_compaction_trigger = Some(CompactionTrigger::Background);
    {
        let mut extra = Map::new();
        extra.insert("trigger".to_string(), json!("auto"));
        extra.insert(
            "compact_summary".to_string(),
            json!(result.summary.clone().unwrap_or_default()),
        );
        let cb = turn.async_hook_callback();
        let outcome = turn
            .hooks
            .dispatch(
                HookEventName::PostCompact,
                &turn.hook_ctx,
                turn.parent_session_id.as_deref(),
                Some("auto"),
                None,
                None,
                extra,
                Some(&cb),
            )
            .await;
        turn.log_hook_warnings(HookEventName::PostCompact, &outcome.warnings);
        if let Some(ctx_text) = outcome.additional_context {
            turn.context.append_internal(
                MessageKind::Runtime,
                format!("<hook_context event=\"PostCompact\">\n{ctx_text}\n</hook_context>"),
            );
        }
    }
    turn.checkpoint().await?;
    let compaction_id = format!("cmp_{}", uuid::Uuid::new_v4().simple());
    turn.emit(TurnUpdate::Notification {
        turn_id: turn.turn_id.clone(),
        message_id: Some(
            MessageId::parse(format!("notification:compaction:{compaction_id}"))
                .unwrap_or_default(),
        ),
        category: "compaction_completed".to_string(),
        level: NotificationLevel::Success,
        text: "Context compacted.".to_string(),
        data: json!({
            "compactionId": compaction_id,
            "trigger": CompactionTrigger::Background,
            "summary": result.summary,
            "compacted": true,
        }),
    });
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;
    use async_trait::async_trait;
    use dwo_context::COMPACT_INSTRUCTION;
    use dwo_model_client::{ModelLimits, ModelReply, ModelStreamEvent};
    use tokio::sync::mpsc;

    fn target_selection() -> ModelSelection {
        ModelSelection {
            model: "astra".into(),
            reasoning: Some("medium".into()),
        }
    }

    #[test]
    fn new_context_uses_the_complete_requested_selection() {
        let selection = selection_for_context(&SessionContext::default(), target_selection());
        assert_eq!(selection.model, "astra");
        assert_eq!(selection.reasoning.as_deref(), Some("medium"));
    }

    #[test]
    fn legacy_context_does_not_borrow_target_reasoning() {
        let context: SessionContext = serde_json::from_value(json!({
            "usage": {"last_model": "deepseek-flash"}
        }))
        .unwrap();
        let selection = selection_for_context(&context, target_selection());
        assert_eq!(selection.model, "deepseek-flash");
        assert_eq!(selection.reasoning, None);
    }

    struct SummaryModel {
        expected: ModelSelection,
        target_trigger_tokens: u64,
        /// Compaction budget reported for [`SUMMARY_MODEL`]; `None` reuses
        /// `target_trigger_tokens`.
        summary_trigger_tokens: Option<u64>,
        calls: std::sync::atomic::AtomicUsize,
    }

    struct RecordingChunkModel {
        prompts: Arc<std::sync::Mutex<Vec<String>>>,
    }

    #[async_trait]
    impl ModelClient for RecordingChunkModel {
        fn model_limits(&self, _: &str) -> Result<ModelLimits, ModelClientError> {
            Ok(ModelLimits {
                context_window_tokens: 128_000,
                max_output_tokens: 8_000,
                max_input_tokens: 100_000,
                compact_trigger_tokens: 64_000,
                compact_soft_trigger_tokens: None,
            })
        }

        async fn request(
            &self,
            _: ModelSelection,
            messages: &dwo_context::ContextMessages,
            tools: Option<&[Value]>,
            _: Option<mpsc::Sender<ModelStreamEvent>>,
            _: CancellationToken,
        ) -> Result<ModelReply, ModelClientError> {
            assert!(tools.is_none());
            let prompt = messages
                .entries()
                .iter()
                .map(|entry| {
                    let message = entry.read().unwrap();
                    format!("{:?}: {}", message.role, message.content)
                })
                .collect::<Vec<_>>()
                .join("\n");
            let mut prompts = self.prompts.lock().unwrap();
            prompts.push(prompt);
            Ok(serde_json::from_value(json!({
                "content": format!("summary-{}", prompts.len()),
                "finish_reason": "stop",
                "usage": {"input_tokens": 0, "output_tokens": 0, "total_tokens": 0}
            }))
            .unwrap())
        }
    }

    #[tokio::test]
    async fn one_chunk_still_merges_the_previous_handoff_once() {
        let prompts = Arc::new(std::sync::Mutex::new(Vec::new()));
        let model: Arc<dyn ModelClient> = Arc::new(RecordingChunkModel {
            prompts: Arc::clone(&prompts),
        });
        let previous = "Keep the unresolved compatibility requirement.";
        let messages = [ContextMessage::user("one short chronological segment")];

        let summary = summarize_chunked(
            &model,
            &target_selection(),
            &messages,
            &CancellationToken::new(),
            4_096,
            None,
            Some(previous),
        )
        .await
        .unwrap();

        assert_eq!(summary, "summary-2");
        let prompts = prompts.lock().unwrap();
        assert_eq!(prompts.len(), 2);
        assert!(prompts[0].contains(COMPACT_CHUNK_INSTRUCTION));
        assert!(!prompts[0].contains(previous));
        assert!(prompts[1].contains(COMPACT_MERGE_INSTRUCTION));
        assert!(prompts[1].contains(PREVIOUS_HANDOFF_LABEL));
        assert!(prompts[1].contains(previous));
    }

    #[tokio::test]
    async fn chunked_summary_with_only_a_previous_handoff_reuses_it() {
        let prompts = Arc::new(std::sync::Mutex::new(Vec::new()));
        let model: Arc<dyn ModelClient> = Arc::new(RecordingChunkModel {
            prompts: Arc::clone(&prompts),
        });
        let view = CompactionView {
            instruction: COMPACT_INSTRUCTION.to_string(),
            messages: ContextMessages::from(vec![ContextMessage::summary("old handoff")]),
        };

        let summary = summarize(
            &model,
            &target_selection(),
            &view,
            &CancellationToken::new(),
            None,
            true,
        )
        .await
        .unwrap();

        assert_eq!(summary, "old handoff");
        assert!(prompts.lock().unwrap().is_empty());
    }

    #[async_trait]
    impl ModelClient for SummaryModel {
        fn model_limits(&self, model: &str) -> Result<ModelLimits, ModelClientError> {
            if model.starts_with("missing/") {
                return Err(ModelClientError::UnknownModel(model.to_string()));
            }
            let compact_trigger_tokens = if model == SUMMARY_MODEL {
                self.summary_trigger_tokens
                    .unwrap_or(self.target_trigger_tokens)
            } else {
                self.target_trigger_tokens
            };
            Ok(ModelLimits {
                context_window_tokens: compact_trigger_tokens.saturating_mul(2).max(128_000),
                max_output_tokens: 16_384,
                max_input_tokens: compact_trigger_tokens.saturating_mul(2).max(100_000),
                compact_trigger_tokens,
                compact_soft_trigger_tokens: None,
            })
        }

        async fn request(
            &self,
            selection: ModelSelection,
            _: &dwo_context::ContextMessages,
            tools: Option<&[Value]>,
            _: Option<mpsc::Sender<ModelStreamEvent>>,
            _: CancellationToken,
        ) -> Result<ModelReply, ModelClientError> {
            assert_eq!(selection.model, self.expected.model);
            assert_eq!(selection.reasoning, self.expected.reasoning);
            assert!(tools.is_none());
            self.calls.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            Ok(serde_json::from_value(json!({
                "content": "summary", "finish_reason": "stop",
                "usage": {"input_tokens": 0, "output_tokens": 0, "total_tokens": 0}
            }))
            .unwrap())
        }
    }

    #[tokio::test]
    async fn all_compaction_triggers_keep_the_source_model_and_reasoning_together() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join(".agents")).unwrap();
        std::fs::write(root.path().join(".agents/SYSTEM.md"), "Test agent").unwrap();
        let builder = SystemPromptBuilder::new(root.path(), root.path());

        for trigger in [
            CompactionTrigger::Manual,
            CompactionTrigger::Automatic,
            CompactionTrigger::Recovery,
        ] {
            for reasoning in [Some("high".to_string()), None] {
                let mut context = ContextManager::initialize(&builder).unwrap();
                context.append_user("old question");
                context.append_assistant("old answer ".repeat(30_000), Vec::new());
                context.append_user("latest question");
                context.record_model_success("deepseek-flash", reasoning.clone());
                let expected = ModelSelection {
                    model: "deepseek-flash".into(),
                    reasoning,
                };
                let summary_model = Arc::new(SummaryModel {
                    expected: expected.clone(),
                    // Target model's compaction budget is smaller than the current
                    // context (~82K tokens), so compaction must stay on the source model.
                    target_trigger_tokens: 10_000,
                    summary_trigger_tokens: None,
                    calls: std::sync::atomic::AtomicUsize::new(0),
                });
                let model: Arc<dyn ModelClient> = summary_model.clone();
                let result = execute(
                    context,
                    &builder,
                    &model,
                    &[],
                    &CancellationToken::new(),
                    CompactionRequest {
                        selection: target_selection(),
                        summary: None,
                        trigger,
                        budget: None,
                    },
                    None,
                )
                .await
                .unwrap();
                assert!(result.compacted);
                assert_eq!(result.summary.as_deref(), Some("summary"));
                assert_eq!(
                    summary_model
                        .calls
                        .load(std::sync::atomic::Ordering::SeqCst),
                    1
                );
                let retained = selection_for_context(result.context.context(), target_selection());
                assert_eq!(retained.model, expected.model);
                assert_eq!(retained.reasoning, expected.reasoning);
            }
        }
    }

    #[tokio::test]
    async fn switching_to_model_that_fits_context_compacts_with_target_model() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join(".agents")).unwrap();
        std::fs::write(root.path().join(".agents/SYSTEM.md"), "Test agent").unwrap();
        let builder = SystemPromptBuilder::new(root.path(), root.path());

        let mut context = ContextManager::initialize(&builder).unwrap();
        context.append_user("old question");
        context.append_assistant("old answer ".repeat(30_000), Vec::new());
        context.append_user("latest question");
        context.record_model_success("deepseek-flash", Some("high".into()));

        let summary_model = Arc::new(SummaryModel {
            expected: target_selection(),
            // Target model's (window - max_output) * trigger_ratio exceeds current tokens.
            target_trigger_tokens: 400_000,
            summary_trigger_tokens: None,
            calls: std::sync::atomic::AtomicUsize::new(0),
        });
        let model: Arc<dyn ModelClient> = summary_model.clone();
        let result = execute(
            context,
            &builder,
            &model,
            &[],
            &CancellationToken::new(),
            CompactionRequest {
                selection: target_selection(),
                summary: None,
                trigger: CompactionTrigger::Manual,
                budget: None,
            },
            None,
        )
        .await
        .unwrap();
        assert!(result.compacted);
        assert_eq!(result.summary.as_deref(), Some("summary"));
        assert_eq!(
            summary_model
                .calls
                .load(std::sync::atomic::Ordering::SeqCst),
            1
        );
    }

    const SUMMARY_MODEL: &str = "summary-flash";

    fn summary_override() -> ModelSelection {
        ModelSelection {
            model: SUMMARY_MODEL.into(),
            reasoning: Some("low".into()),
        }
    }

    fn recorded_context(builder: &SystemPromptBuilder) -> ContextManager {
        let mut context = ContextManager::initialize(builder).unwrap();
        context.append_user("old question");
        context.append_assistant("old answer ".repeat(30_000), Vec::new());
        context.append_user("latest question");
        context.record_model_success("deepseek-flash", Some("high".into()));
        context
    }

    /// `model.summary` must drive every compaction trigger, and it must only
    /// affect the summary: the session keeps its own model for the next turn.
    #[tokio::test]
    async fn configured_summary_model_writes_every_compaction_trigger() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join(".agents")).unwrap();
        std::fs::write(root.path().join(".agents/SYSTEM.md"), "Test agent").unwrap();
        let builder = SystemPromptBuilder::new(root.path(), root.path());

        for trigger in [
            CompactionTrigger::Manual,
            CompactionTrigger::Automatic,
            CompactionTrigger::Recovery,
            CompactionTrigger::Background,
        ] {
            let context = recorded_context(&builder);
            let summary_model = Arc::new(SummaryModel {
                expected: summary_override(),
                // The configured summary model fits the ~82K-token history even
                // though the switched-to target model does not.
                target_trigger_tokens: 10_000,
                summary_trigger_tokens: Some(400_000),
                calls: std::sync::atomic::AtomicUsize::new(0),
            });
            let model: Arc<dyn ModelClient> = summary_model.clone();
            let result = execute(
                context,
                &builder,
                &model,
                &[],
                &CancellationToken::new(),
                CompactionRequest {
                    selection: target_selection(),
                    summary: Some(summary_override()),
                    trigger,
                    budget: None,
                },
                None,
            )
            .await
            .unwrap();

            assert!(result.compacted, "{trigger:?} did not compact");
            assert_eq!(result.summary.as_deref(), Some("summary"));
            assert_eq!(
                summary_model
                    .calls
                    .load(std::sync::atomic::Ordering::SeqCst),
                1,
                "{trigger:?} did not use the configured summary model"
            );
            let retained = selection_for_context(result.context.context(), target_selection());
            assert_eq!(retained.model, "deepseek-flash");
            assert_eq!(retained.reasoning.as_deref(), Some("high"));
        }
    }

    /// A configured summary model that cannot take the current history (or is
    /// no longer available) falls back to the normal switch-safety selection
    /// instead of failing the compaction.
    #[tokio::test]
    async fn unusable_summary_model_falls_back_to_the_session_model() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join(".agents")).unwrap();
        std::fs::write(root.path().join(".agents/SYSTEM.md"), "Test agent").unwrap();
        let builder = SystemPromptBuilder::new(root.path(), root.path());

        for unavailable in [
            // Present in the client, but its compaction budget is too small.
            ModelSelection {
                model: SUMMARY_MODEL.into(),
                reasoning: Some("low".into()),
            },
            // Removed from the client since the profile was written.
            ModelSelection {
                model: "missing/summary".into(),
                reasoning: None,
            },
        ] {
            let context = recorded_context(&builder);
            let expected = ModelSelection {
                model: "deepseek-flash".into(),
                reasoning: Some("high".into()),
            };
            let summary_model = Arc::new(SummaryModel {
                expected: expected.clone(),
                target_trigger_tokens: 10_000,
                summary_trigger_tokens: Some(0),
                calls: std::sync::atomic::AtomicUsize::new(0),
            });
            let model: Arc<dyn ModelClient> = summary_model.clone();
            let result = execute(
                context,
                &builder,
                &model,
                &[],
                &CancellationToken::new(),
                CompactionRequest {
                    selection: target_selection(),
                    summary: Some(unavailable.clone()),
                    trigger: CompactionTrigger::Manual,
                    budget: None,
                },
                None,
            )
            .await
            .unwrap();

            assert!(result.compacted, "{} did not compact", unavailable.model);
            assert_eq!(result.summary.as_deref(), Some("summary"));
            assert_eq!(
                summary_model
                    .calls
                    .load(std::sync::atomic::Ordering::SeqCst),
                1
            );
        }
    }

    /// A `reasoning`-only override keeps the session model even when the
    /// history is already past that model's compaction trigger, which is the
    /// normal state when a hard-trigger compaction starts.
    #[tokio::test]
    async fn summary_reasoning_override_keeps_the_session_model_at_the_hard_trigger() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join(".agents")).unwrap();
        std::fs::write(root.path().join(".agents/SYSTEM.md"), "Test agent").unwrap();
        let builder = SystemPromptBuilder::new(root.path(), root.path());

        let context = recorded_context(&builder);
        let expected = ModelSelection {
            model: "deepseek-flash".into(),
            reasoning: Some("low".into()),
        };
        let summary_model = Arc::new(SummaryModel {
            expected: expected.clone(),
            // The current history (~82K tokens) is above this trigger already;
            // that is why the compaction is running.
            target_trigger_tokens: 10_000,
            summary_trigger_tokens: None,
            calls: std::sync::atomic::AtomicUsize::new(0),
        });
        let model: Arc<dyn ModelClient> = summary_model.clone();
        let result = execute(
            context,
            &builder,
            &model,
            &[],
            &CancellationToken::new(),
            CompactionRequest {
                selection: target_selection(),
                summary: Some(expected),
                trigger: CompactionTrigger::Manual,
                budget: None,
            },
            None,
        )
        .await
        .unwrap();

        assert!(result.compacted);
        assert_eq!(result.summary.as_deref(), Some("summary"));
        assert_eq!(
            summary_model
                .calls
                .load(std::sync::atomic::Ordering::SeqCst),
            1
        );
    }

    const RAW_DSML_INVOKE: &str = concat!(
        "<｜DSML｜invoke name=\"read_file\">\n",
        "<｜DSML｜parameter name=\"path\" string=\"true\">big.rs</｜DSML｜parameter>\n",
        "</｜DSML｜invoke>\n",
    );

    struct FallbackModel {
        fail_until_attempt: usize,
        recorded_prompts: std::sync::Mutex<Vec<String>>,
    }

    #[async_trait]
    impl ModelClient for FallbackModel {
        fn model_limits(&self, _: &str) -> Result<ModelLimits, ModelClientError> {
            Ok(ModelLimits {
                context_window_tokens: 64_000,
                max_output_tokens: 8_000,
                max_input_tokens: 56_000,
                // Yields a 4 KiB UTF-8 chunk limit so fallback splits into multiple segments.
                compact_trigger_tokens: 8_000,
                compact_soft_trigger_tokens: None,
            })
        }

        async fn request(
            &self,
            _: ModelSelection,
            messages: &dwo_context::ContextMessages,
            _: Option<&[Value]>,
            _: Option<mpsc::Sender<ModelStreamEvent>>,
            _: CancellationToken,
        ) -> Result<ModelReply, ModelClientError> {
            let system = messages
                .read(0)
                .unwrap()
                .content
                .as_text()
                .unwrap_or_default()
                .to_string();
            let body: String = messages
                .iter()
                .skip(1)
                .map(|m| m.unwrap().content.as_text().unwrap_or_default().to_string())
                .collect::<Vec<_>>()
                .join("\n");
            let attempt = {
                let mut log = self.recorded_prompts.lock().unwrap();
                log.push(format!("{system}||{body}"));
                log.len()
            };
            if attempt <= self.fail_until_attempt && attempt % 2 == 1 {
                return Err(ModelClientError::ProviderStatus {
                    status: 502,
                    body: "upstream_error".into(),
                    retry_after_ms: Some(0),
                });
            }
            let content = if attempt == 2 {
                concat!(
                    "```xml\n<｜｜DSML｜｜ calls>\n<｜｜DSML｜｜ invoke name=\"read_file\">",
                    "<｜｜DSML｜｜ parameter name=\"path\" string=\"true\">big.rs</｜｜DSML｜｜ parameter>",
                    "</｜｜DSML｜｜ invoke>\n</｜｜DSML｜｜ calls><｜end▁of▁sentence｜>\n```",
                )
                .to_owned()
            } else if attempt <= self.fail_until_attempt {
                r#"{"type":"function_call","name":"read_file","arguments":{"path":"big.rs"}}"#
                    .to_owned()
            } else if system == COMPACT_MERGE_INSTRUCTION {
                format!(
                    "ok-{attempt}: DSML was present.\n<｜DSML｜tool_calls>\n{RAW_DSML_INVOKE}</｜DSML｜tool_calls>Continue the <work>."
                )
            } else {
                format!(
                    "ok-{attempt}: DSML was present.\n{RAW_DSML_INVOKE}</｜DSML｜tool_calls>Continue the <work>."
                )
            };
            Ok(serde_json::from_value(json!({
                "content": content,
                "finish_reason": "stop",
                "usage": {"input_tokens": 0, "output_tokens": 0, "total_tokens": 0}
            }))
            .unwrap())
        }
    }

    #[tokio::test]
    async fn compaction_falls_back_full_2x_then_slim_2x_then_chunked_utf8() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join(".agents")).unwrap();
        std::fs::write(root.path().join(".agents/SYSTEM.md"), "Test agent").unwrap();
        let builder = SystemPromptBuilder::new(root.path(), root.path());

        let mut context = ContextManager::initialize(&builder).unwrap();
        context.append_user("initial goal");
        context.append_summary("Keep the unresolved compatibility requirement.");
        context.append_user("Continue the token accounting investigation.");
        context.append_assistant(
            "分析结果：".repeat(3_000),
            vec![json!({"id":"call-1","name":"read_file","arguments":{"path":"big.rs"}})],
        );
        context.append_tool(dwo_context::ToolResultRecord {
            tool_call_id: "call-1".into(),
            tool_name: "read_file".into(),
            output: json!({"content": "x".repeat(40_000), "total_lines": 1000}),
            model: String::new(),
            model_context: Vec::new(),
        });
        context.append_assistant("more work ".repeat(15_000), Vec::new());
        context.append_user("latest question");

        // Full and slim each get a provider error, then a transcript-only reply.
        let fallback = Arc::new(FallbackModel {
            fail_until_attempt: 4,
            recorded_prompts: std::sync::Mutex::new(Vec::new()),
        });
        let model: Arc<dyn ModelClient> = fallback.clone();
        let result = execute(
            context,
            &builder,
            &model,
            &[],
            &CancellationToken::new(),
            CompactionRequest {
                selection: target_selection(),
                summary: None,
                trigger: CompactionTrigger::Manual,
                budget: None,
            },
            None,
        )
        .await
        .unwrap();

        assert!(result.compacted);
        let log = fallback.recorded_prompts.lock().unwrap();
        // 2 full + 2 slim + N chunk summaries + 1 merge summary.
        assert!(
            log.len() >= 6,
            "expected chunked + merge calls, got {}",
            log.len()
        );
        // Stage 1 (attempts 1..=2) sent raw tool output.
        assert!(log[0].contains(&"x".repeat(1_000)));
        assert!(log[1].contains(&"x".repeat(1_000)));
        // Stage 2 (attempts 3..=4) slimmed the large read_file payload.
        assert!(log[2].contains("tool content omitted"));
        assert!(log[3].contains("tool content omitted"));
        for request in &log[..4] {
            assert!(request.contains(PREVIOUS_HANDOFF_LABEL));
            assert!(request.contains("Keep the unresolved compatibility requirement."));
        }
        // Stage 3 starts with chunk instruction and ends with merge instruction.
        assert!(log[4].starts_with(COMPACT_CHUNK_INSTRUCTION));
        let merge = log.last().unwrap();
        assert!(merge.starts_with(COMPACT_MERGE_INSTRUCTION));
        assert!(merge.contains(PREVIOUS_HANDOFF_LABEL));
        assert!(merge.contains("Keep the unresolved compatibility requirement."));
        assert!(
            log[4..log.len() - 1]
                .iter()
                .all(|request| !request.contains("Keep the unresolved compatibility requirement."))
        );
        assert!(merge.contains("ok-5: DSML was present.\nContinue the <work>."));
        assert!(!merge.contains("<｜DSML｜"));
        assert_eq!(
            result.summary.unwrap(),
            format!("ok-{}: DSML was present.\nContinue the <work>.", log.len())
        );
    }

    #[tokio::test]
    async fn compaction_returns_error_when_all_fallback_stages_fail() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join(".agents")).unwrap();
        std::fs::write(root.path().join(".agents/SYSTEM.md"), "Test agent").unwrap();
        let builder = SystemPromptBuilder::new(root.path(), root.path());

        let mut context = ContextManager::initialize(&builder).unwrap();
        context.append_user("initial goal");
        context.append_assistant("detail ".repeat(30_000), Vec::new());
        context.append_user("latest question");

        let fallback = Arc::new(FallbackModel {
            fail_until_attempt: usize::MAX,
            recorded_prompts: std::sync::Mutex::new(Vec::new()),
        });
        let model: Arc<dyn ModelClient> = fallback.clone();
        let err = execute(
            context,
            &builder,
            &model,
            &[],
            &CancellationToken::new(),
            CompactionRequest {
                selection: target_selection(),
                summary: None,
                trigger: CompactionTrigger::Manual,
                budget: None,
            },
            None,
        )
        .await
        .err()
        .expect("compaction must fail when all stages fail");

        assert!(matches!(
            err.downcast_ref::<ModelClientError>(),
            Some(ModelClientError::InvalidResponse(_))
        ));
        // 2 full + 2 slim + 2 on first chunk = 6 attempts total before failing.
        assert_eq!(fallback.recorded_prompts.lock().unwrap().len(), 6);
    }

    #[tokio::test]
    async fn item_budget_can_keep_a_single_full_summary() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join(".agents")).unwrap();
        std::fs::write(root.path().join(".agents/SYSTEM.md"), "Test agent").unwrap();
        let builder = SystemPromptBuilder::new(root.path(), root.path());

        let mut context = ContextManager::initialize(&builder).unwrap();
        for index in 0..100 {
            context.append_user(format!("question {index}"));
        }
        let format = "responses-input-image-v1";
        let entries = context.context().messages.entries();
        entries[0].remember_encoding(format, (100, 1));
        for entry in entries.iter().skip(1) {
            entry.remember_encoding(format, (100, 10));
        }

        // 1000 message items + system = 1001; the tail of 11 items leaves the
        // summary request at 990 items, so full mode is feasible.
        let budget = ItemBudget::new(1000, 1001, format);
        let prompts = Arc::new(std::sync::Mutex::new(Vec::new()));
        let model: Arc<dyn ModelClient> = Arc::new(RecordingChunkModel {
            prompts: prompts.clone(),
        });
        let result = execute(
            context,
            &builder,
            &model,
            &[],
            &CancellationToken::new(),
            CompactionRequest {
                selection: target_selection(),
                summary: None,
                trigger: CompactionTrigger::Recovery,
                budget: Some(budget),
            },
            None,
        )
        .await
        .unwrap();

        assert!(result.compacted);
        let prompts = prompts.lock().unwrap();
        assert_eq!(prompts.len(), 1);
        assert!(!prompts[0].contains("Segment "));
    }

    #[tokio::test]
    async fn item_budget_near_twice_the_limit_goes_straight_to_chunked() {
        let root = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(root.path().join(".agents")).unwrap();
        std::fs::write(root.path().join(".agents/SYSTEM.md"), "Test agent").unwrap();
        let builder = SystemPromptBuilder::new(root.path(), root.path());

        let mut context = ContextManager::initialize(&builder).unwrap();
        for index in 0..100 {
            context.append_user(format!("question {index}"));
        }
        let format = "responses-input-image-v1";
        let entries = context.context().messages.entries();
        entries[0].remember_encoding(format, (100, 1));
        for entry in entries.iter().skip(1) {
            entry.remember_encoding(format, (100, 20));
        }

        // 2000 message items + system = 2001. A full summary cannot satisfy both
        // the summary cap and the final-context cap, so the pipeline must skip
        // full/slim and start with chunks.
        let budget = ItemBudget::new(1000, 2001, format);
        let prompts = Arc::new(std::sync::Mutex::new(Vec::new()));
        let model: Arc<dyn ModelClient> = Arc::new(RecordingChunkModel {
            prompts: prompts.clone(),
        });
        let result = execute(
            context,
            &builder,
            &model,
            &[],
            &CancellationToken::new(),
            CompactionRequest {
                selection: target_selection(),
                summary: None,
                trigger: CompactionTrigger::Recovery,
                budget: Some(budget),
            },
            None,
        )
        .await
        .unwrap();

        assert!(result.compacted);
        let final_items =
            dwo_model_client::input_item_count(result.context.model_messages(), false).unwrap();
        assert!(
            final_items <= 1000,
            "final context must respect the gateway item cap, got {final_items}"
        );
        assert!(
            final_items <= 990,
            "final context must respect the configured item margin, got {final_items}"
        );
        let prompts = prompts.lock().unwrap();
        assert!(prompts.iter().any(|prompt| prompt.contains("Segment ")));
    }
}
