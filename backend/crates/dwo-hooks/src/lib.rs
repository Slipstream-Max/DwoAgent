//! Claude Code / Codex compatible lifecycle hooks engine for `dwo`.
//!
//! Supports 9 core lifecycle events (`UserPromptSubmit`, `Stop`, `PreModelRequest`,
//! `PostModelRequest`, `PreToolUse`, `PermissionRequest`, `PostToolUse`, `PreCompact`,
//! `PostCompact`) and 4 handler types (`command`, `http`, `prompt`, `agent`),
//! with global `<profile>/.agents/hooks.json` and SHA-256 trusted workspace
//! `<cwd>/.agents/hooks.json`.

pub mod matcher;
pub mod runner;
pub mod schema;
pub mod state;

#[cfg(test)]
mod tests;

use std::path::{Path, PathBuf};
use std::sync::Arc;

use futures::future::join_all;
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

pub use matcher::{enrich_tool_input, extract_patch_file_paths, hook_matches, tool_name_aliases};
pub use runner::{
    AgentHookRequest, AsyncHookFeedbackFn, HookDecision, HookExecutionContext, HookLlmRunner,
    HookLlmVerdict, PromptHookRequest, SingleHookOutcome, parse_llm_verdict_text,
};
pub use schema::{
    ConfiguredHook, HookEventName, HookHandlerKind, HookHandlerSpec, HookScope, HookTrustStatus,
    OnFailurePolicy, ParsedHooksFile, normalize_file_key, parse_hooks_file, sha256_prefixed,
};
pub use state::HooksState;

/// Empty template written when a user opens `hooks.json` before creating one.
pub const EMPTY_HOOKS_TEMPLATE: &str = "{\n  \"hooks\": {}\n}\n";

/// Maximum consecutive `Stop` hook forced continuations allowed within a single turn.
pub const MAX_STOP_HOOK_CONTINUATIONS: u32 = 5;

/// Merged outcome across all hooks that ran for a single lifecycle event.
#[derive(Debug, Clone, Default)]
pub struct HookBatchOutcome {
    pub decision: HookDecision,
    pub reason: Option<String>,
    pub additional_context: Option<String>,
    pub updated_input: Option<Value>,
    pub overwrite_result: Option<String>,
    pub continue_on_block: bool,
    pub warnings: Vec<String>,
}

impl HookBatchOutcome {
    pub fn is_blocked(&self) -> bool {
        self.decision == HookDecision::Deny
    }
}

/// Display-oriented inspection snapshot returned to UI / CLI (`hook.list`).
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HookListItem {
    pub id: String,
    pub event: HookEventName,
    pub scope: HookScope,
    pub source_path: PathBuf,
    pub matcher: Option<String>,
    pub if_rule: Option<String>,
    pub handler_type: HookHandlerKind,
    pub summary: String,
    pub timeout_secs: u64,
    pub r#async: bool,
    pub enabled: bool,
    pub trust_status: HookTrustStatus,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HookSourceStatus {
    pub scope: HookScope,
    pub path: PathBuf,
    pub exists: bool,
    pub content_hash: Option<String>,
    pub trust_status: HookTrustStatus,
    pub parse_error: Option<String>,
    pub warnings: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HookInventory {
    pub global_file: PathBuf,
    pub sources: Vec<HookSourceStatus>,
    pub hooks: Vec<HookListItem>,
}

/// Stateless-per-call hooks dispatcher reading `<profile>/.agents/hooks.json`,
/// optional `<cwd>/.agents/hooks.json`, and `<profile>/config/hooks-state.json`.
#[derive(Clone)]
pub struct HookEngine {
    profile_root: PathBuf,
    http: reqwest::Client,
    llm_runner: Option<Arc<dyn HookLlmRunner>>,
}

impl std::fmt::Debug for HookEngine {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("HookEngine")
            .field("profile_root", &self.profile_root)
            .field("has_llm_runner", &self.llm_runner.is_some())
            .finish()
    }
}

impl HookEngine {
    pub fn new(profile_root: impl Into<PathBuf>) -> Self {
        Self {
            profile_root: profile_root.into(),
            http: runner::build_http_client(),
            llm_runner: None,
        }
    }

    pub fn with_llm_runner(mut self, runner: Arc<dyn HookLlmRunner>) -> Self {
        self.llm_runner = Some(runner);
        self
    }

    #[cfg(test)]
    pub fn with_http_client(mut self, http: reqwest::Client) -> Self {
        self.http = http;
        self
    }

    pub fn profile_root(&self) -> &Path {
        &self.profile_root
    }

    pub fn global_hooks_path(&self) -> PathBuf {
        self.profile_root.join(dwo_paths::HOOKS_FILE)
    }

    pub fn workspace_hooks_path(&self, cwd: &Path) -> Option<PathBuf> {
        let candidate = cwd.join(dwo_paths::HOOKS_FILE);
        let global = self.global_hooks_path();
        if normalize_file_key(&candidate) == normalize_file_key(&global) {
            return None;
        }
        Some(candidate)
    }

    /// Inspect global and optional workspace hooks, including disabled, untrusted,
    /// parse errors, and non-blocking warnings.
    pub fn inventory(&self, cwd: Option<&Path>) -> HookInventory {
        let state = HooksState::load(&self.profile_root);
        let global_path = self.global_hooks_path();
        let mut parsed_files = vec![parse_hooks_file(&global_path, HookScope::Global)];
        if let Some(ws_path) = cwd.and_then(|dir| self.workspace_hooks_path(dir))
            && ws_path.is_file()
        {
            parsed_files.push(parse_hooks_file(&ws_path, HookScope::Workspace));
        }

        let mut sources = Vec::with_capacity(parsed_files.len());
        let mut hooks = Vec::new();
        for parsed in parsed_files {
            let scope = parsed.scope.unwrap_or(HookScope::Global);
            let exists = parsed.source_path.is_file();
            let trust_status =
                state.trust_status(scope, &parsed.source_path, parsed.content_hash.as_deref());
            sources.push(HookSourceStatus {
                scope,
                path: parsed.source_path.clone(),
                exists,
                content_hash: parsed.content_hash.clone(),
                trust_status,
                parse_error: parsed.parse_error.clone(),
                warnings: parsed.warnings.clone(),
            });
            for hook in parsed.hooks {
                let enabled = state.is_enabled(&hook.id);
                hooks.push(HookListItem {
                    id: hook.id,
                    event: hook.event,
                    scope: hook.scope,
                    source_path: hook.source_path,
                    matcher: hook.matcher,
                    if_rule: hook.if_rule,
                    handler_type: hook.spec.kind(),
                    summary: hook.spec.summary(),
                    timeout_secs: hook.timeout_secs,
                    r#async: hook.spec.is_async(),
                    enabled,
                    trust_status,
                });
            }
        }
        hooks.sort_by_key(|h| h.event);
        HookInventory {
            global_file: global_path,
            sources,
            hooks,
        }
    }

    /// Load executable (enabled + trusted) hooks matching the given event and filters.
    fn collect_runnable_hooks(
        &self,
        cwd: &Path,
        event: HookEventName,
        matcher_target: Option<&str>,
        tool_name: Option<&str>,
        tool_input: Option<&Value>,
    ) -> Vec<ConfiguredHook> {
        let state = HooksState::load(&self.profile_root);
        let mut parsed_files = vec![parse_hooks_file(
            &self.global_hooks_path(),
            HookScope::Global,
        )];
        if let Some(ws_path) = self.workspace_hooks_path(cwd)
            && ws_path.is_file()
        {
            parsed_files.push(parse_hooks_file(&ws_path, HookScope::Workspace));
        }
        let mut runnable = Vec::new();
        for parsed in parsed_files {
            let scope = parsed.scope.unwrap_or(HookScope::Global);
            let trust =
                state.trust_status(scope, &parsed.source_path, parsed.content_hash.as_deref());
            if trust != HookTrustStatus::Trusted {
                continue;
            }
            for hook in parsed.hooks {
                if hook.event != event || !state.is_enabled(&hook.id) {
                    continue;
                }
                if hook_matches(&hook, matcher_target, tool_name, tool_input) {
                    runnable.push(hook);
                }
            }
        }
        runnable
    }

    /// Dispatch one lifecycle event across all matching enabled & trusted hooks in parallel.
    #[allow(clippy::too_many_arguments)]
    pub async fn dispatch(
        &self,
        event: HookEventName,
        ctx: &HookExecutionContext,
        parent_session_id: Option<&str>,
        matcher_target: Option<&str>,
        tool_name: Option<&str>,
        tool_input: Option<&Value>,
        extra_fields: Map<String, Value>,
        async_feedback: Option<&AsyncHookFeedbackFn>,
    ) -> HookBatchOutcome {
        let enriched_input = match (tool_name, tool_input) {
            (Some(name), Some(input)) => Some(enrich_tool_input(name, input)),
            (_, Some(input)) => Some(input.clone()),
            _ => None,
        };
        let hooks = self.collect_runnable_hooks(
            &ctx.cwd,
            event,
            matcher_target,
            tool_name,
            enriched_input.as_ref(),
        );
        if hooks.is_empty() {
            return HookBatchOutcome::default();
        }

        let mut payload = runner::build_base_payload(event, ctx, parent_session_id);
        if let Some(name) = tool_name {
            payload.insert("tool_name".to_string(), json!(name));
        }
        if let Some(input) = enriched_input {
            payload.insert("tool_input".to_string(), input);
        }
        for (k, v) in extra_fields {
            payload.insert(k, v);
        }
        let payload_val = Value::Object(payload);

        let futures = hooks.iter().map(|hook| {
            runner::execute_single_hook(
                hook,
                ctx,
                &payload_val,
                &self.http,
                self.llm_runner.as_ref(),
                async_feedback,
            )
        });
        let outcomes = join_all(futures).await;
        merge_outcomes(outcomes)
    }
}

fn merge_outcomes(outcomes: Vec<SingleHookOutcome>) -> HookBatchOutcome {
    let mut merged = HookBatchOutcome {
        continue_on_block: true,
        ..Default::default()
    };
    let mut contexts = Vec::new();
    for item in outcomes {
        if let Some(warn) = item.warning {
            merged.warnings.push(warn);
        }
        if let Some(ctx) = item.additional_context {
            contexts.push(ctx);
        }
        if let Some(updated) = item.updated_input {
            merged.updated_input = Some(updated);
        }
        if let Some(overwrite) = item.overwrite_result {
            merged.overwrite_result = Some(overwrite);
        }
        if item.decision > merged.decision {
            merged.decision = item.decision;
            merged.reason = item.reason;
            merged.continue_on_block = item.continue_on_block;
        } else if item.decision == merged.decision && item.decision == HookDecision::Deny {
            if merged.reason.is_none() {
                merged.reason = item.reason;
            }
            if !item.continue_on_block {
                merged.continue_on_block = false;
            }
        }
    }
    if !contexts.is_empty() {
        merged.additional_context = Some(contexts.join("\n\n"));
    }
    merged
}
