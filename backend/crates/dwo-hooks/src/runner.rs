use std::collections::BTreeMap;
use std::path::PathBuf;
use std::process::Stdio;
use std::sync::{Arc, OnceLock};
use std::time::Duration;

use anyhow::Result;
use async_trait::async_trait;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use tokio::io::AsyncWriteExt as _;
use tokio::process::Command;

use crate::schema::{ConfiguredHook, HookEventName, HookHandlerSpec, OnFailurePolicy};

fn ensure_tls_provider() {
    static INIT: OnceLock<()> = OnceLock::new();
    INIT.get_or_init(|| {
        let _ = rustls::crypto::ring::default_provider().install_default();
    });
}

/// Request passed to the host's LLM implementation for `type: "prompt"` hooks.
#[derive(Debug, Clone)]
pub struct PromptHookRequest {
    pub event: HookEventName,
    pub prompt: String,
    pub model: Option<String>,
    pub timeout: Duration,
}

/// Request passed to the host's read-only verification agent for `type: "agent"` hooks.
#[derive(Debug, Clone)]
pub struct AgentHookRequest {
    pub event: HookEventName,
    pub prompt: String,
    pub model: Option<String>,
    pub cwd: PathBuf,
    pub max_turns: u32,
    pub timeout: Duration,
}

/// Structured verdict returned by `prompt` and `agent` hooks.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct HookLlmVerdict {
    pub ok: bool,
    #[serde(default)]
    pub reason: Option<String>,
    #[serde(default)]
    pub impossible: bool,
}

/// Callback implemented by `dwo-agent-service` so `dwo-hooks` can execute `prompt`
/// and `agent` hooks without creating a circular crate dependency.
/// Implementations MUST run with hooks disabled to prevent recursive invocation.
#[async_trait]
pub trait HookLlmRunner: Send + Sync {
    async fn run_prompt_hook(&self, request: PromptHookRequest) -> Result<HookLlmVerdict>;
    async fn run_agent_hook(&self, request: AgentHookRequest) -> Result<HookLlmVerdict>;
}

/// Callback delivered when an `async: true` command hook finishes in the background.
pub type AsyncHookFeedbackFn = Arc<dyn Fn(HookEventName, String) + Send + Sync>;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Default)]
pub enum HookDecision {
    #[default]
    None,
    Allow,
    Ask,
    Deny,
}

#[derive(Debug, Clone, Default)]
pub struct SingleHookOutcome {
    pub decision: HookDecision,
    pub reason: Option<String>,
    pub additional_context: Option<String>,
    pub updated_input: Option<Value>,
    pub overwrite_result: Option<String>,
    /// When `false` on a blocking decision, signals the turn should end immediately rather than
    /// feeding the error back for self-correction (used by prompt hooks with `continueOnBlock: false`).
    pub continue_on_block: bool,
    pub warning: Option<String>,
}

#[derive(Debug, Clone, Default)]
pub struct HookExecutionContext {
    pub profile_root: PathBuf,
    pub cwd: PathBuf,
    pub session_id: String,
}

pub async fn execute_single_hook(
    hook: &ConfiguredHook,
    ctx: &HookExecutionContext,
    payload: &Value,
    http: &reqwest::Client,
    llm_runner: Option<&Arc<dyn HookLlmRunner>>,
    async_feedback: Option<&AsyncHookFeedbackFn>,
) -> SingleHookOutcome {
    match &hook.spec {
        HookHandlerSpec::Command {
            command,
            command_windows,
            args,
            shell,
            r#async,
            on_failure,
        } => {
            if *r#async {
                spawn_async_command(
                    hook.clone(),
                    ctx.clone(),
                    payload.clone(),
                    command.clone(),
                    command_windows.clone(),
                    args.clone(),
                    shell.clone(),
                    async_feedback.cloned(),
                );
                return SingleHookOutcome::default();
            }
            run_command_hook(
                hook,
                ctx,
                payload,
                command,
                command_windows.as_deref(),
                args.as_deref(),
                shell.as_deref(),
                *on_failure,
            )
            .await
        }
        HookHandlerSpec::Http {
            url,
            headers,
            allowed_env_vars,
            on_failure,
        } => {
            run_http_hook(
                hook,
                payload,
                http,
                url,
                headers,
                allowed_env_vars,
                *on_failure,
            )
            .await
        }
        HookHandlerSpec::Prompt {
            prompt,
            model,
            continue_on_block,
        } => {
            run_prompt_hook(
                hook,
                payload,
                llm_runner,
                prompt,
                model.as_deref(),
                *continue_on_block,
            )
            .await
        }
        HookHandlerSpec::Agent {
            prompt,
            model,
            max_turns,
        } => {
            run_agent_hook(
                hook,
                ctx,
                payload,
                llm_runner,
                prompt,
                model.as_deref(),
                *max_turns,
            )
            .await
        }
    }
}

pub fn build_http_client() -> reqwest::Client {
    ensure_tls_provider();
    reqwest::Client::builder()
        .timeout(Duration::from_secs(60))
        .build()
        .unwrap_or_else(|_| reqwest::Client::new())
}

#[allow(clippy::too_many_arguments)]
fn spawn_async_command(
    hook: ConfiguredHook,
    ctx: HookExecutionContext,
    payload: Value,
    command: String,
    command_windows: Option<String>,
    args: Option<Vec<String>>,
    shell: Option<String>,
    feedback: Option<AsyncHookFeedbackFn>,
) {
    tokio::spawn(async move {
        let outcome = run_command_hook(
            &hook,
            &ctx,
            &payload,
            &command,
            command_windows.as_deref(),
            args.as_deref(),
            shell.as_deref(),
            OnFailurePolicy::Continue,
        )
        .await;
        if let Some(cb) = feedback {
            let msg = outcome
                .additional_context
                .or_else(|| {
                    (outcome.decision == HookDecision::Deny)
                        .then_some(outcome.reason)
                        .flatten()
                })
                .filter(|s| !s.trim().is_empty());
            if let Some(text) = msg {
                cb(hook.event, text);
            }
        }
    });
}

#[allow(clippy::too_many_arguments)]
async fn run_command_hook(
    hook: &ConfiguredHook,
    ctx: &HookExecutionContext,
    payload: &Value,
    command: &str,
    command_windows: Option<&str>,
    args: Option<&[String]>,
    shell: Option<&str>,
    on_failure: OnFailurePolicy,
) -> SingleHookOutcome {
    let raw_cmd = if cfg!(windows) {
        command_windows.unwrap_or(command)
    } else {
        command
    };
    let effective_cmd = substitute_path_vars(raw_cmd, ctx);
    let mut cmd = if let Some(arg_vec) = args {
        let mut c = Command::new(&effective_cmd);
        for arg in arg_vec {
            c.arg(substitute_path_vars(arg, ctx));
        }
        c
    } else {
        build_shell_command(&effective_cmd, shell)
    };

    let working_dir = if ctx.cwd.is_dir() {
        &ctx.cwd
    } else {
        &ctx.profile_root
    };
    cmd.current_dir(working_dir)
        .env("DWO_PROJECT_DIR", &ctx.cwd)
        .env("CLAUDE_PROJECT_DIR", &ctx.cwd)
        .env("DWO_PROFILE_DIR", &ctx.profile_root)
        .env("DWO_SESSION_ID", &ctx.session_id)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .kill_on_drop(true);

    let mut child = match cmd.spawn() {
        Ok(child) => child,
        Err(error) => {
            return failure_outcome(
                hook,
                on_failure,
                format!("spawn hook command `{effective_cmd}` failed: {error}"),
            );
        }
    };

    let stdin_bytes = serde_json::to_vec(payload).unwrap_or_default();
    if let Some(mut stdin) = child.stdin.take() {
        let _ = stdin.write_all(&stdin_bytes).await;
        let _ = stdin.shutdown().await;
    }

    let timeout = Duration::from_secs(hook.timeout_secs);
    let output = match tokio::time::timeout(timeout, child.wait_with_output()).await {
        Ok(Ok(output)) => output,
        Ok(Err(error)) => {
            return failure_outcome(
                hook,
                on_failure,
                format!("hook command I/O failed: {error}"),
            );
        }
        Err(_) => {
            return failure_outcome(
                hook,
                on_failure,
                format!("hook command timed out after {}s", hook.timeout_secs),
            );
        }
    };

    let code = output.status.code().unwrap_or(-1);
    let stdout = String::from_utf8_lossy(&output.stdout).trim().to_string();
    let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();

    if code == 2 {
        let reason = if !stderr.is_empty() {
            stderr
        } else if !stdout.is_empty() {
            stdout
        } else {
            format!("Blocked by {} hook", hook.event.as_str())
        };
        if hook.event == HookEventName::PostToolUse {
            return SingleHookOutcome {
                additional_context: Some(reason),
                continue_on_block: true,
                ..Default::default()
            };
        }
        if hook.event.supports_blocking() {
            return SingleHookOutcome {
                decision: HookDecision::Deny,
                reason: Some(reason),
                continue_on_block: true,
                ..Default::default()
            };
        }
        return SingleHookOutcome {
            warning: Some(reason),
            ..Default::default()
        };
    }

    if code == 0 {
        return parse_json_or_text_output(hook.event, &stdout);
    }

    let detail = if !stderr.is_empty() {
        stderr
    } else if !stdout.is_empty() {
        stdout
    } else {
        format!("exited with code {code}")
    };
    failure_outcome(
        hook,
        on_failure,
        format!("hook failed (exit {code}): {detail}"),
    )
}

fn build_shell_command(script: &str, shell: Option<&str>) -> Command {
    match shell.map(|s| s.to_ascii_lowercase()).as_deref() {
        Some("powershell" | "pwsh") => {
            let bin = if cfg!(windows) {
                "powershell.exe"
            } else {
                "pwsh"
            };
            let mut c = Command::new(bin);
            c.args(["-NoProfile", "-NonInteractive", "-Command", script]);
            c
        }
        Some("cmd") if cfg!(windows) => {
            let mut c = Command::new("cmd.exe");
            c.args(["/C", script]);
            c
        }
        Some("bash") => {
            let mut c = Command::new("bash");
            c.args(["-c", script]);
            c
        }
        _ if cfg!(windows) => {
            let mut c = Command::new("powershell.exe");
            c.args(["-NoProfile", "-NonInteractive", "-Command", script]);
            c
        }
        _ => {
            let mut c = Command::new("sh");
            c.args(["-c", script]);
            c
        }
    }
}

fn substitute_path_vars(input: &str, ctx: &HookExecutionContext) -> String {
    let cwd = ctx.cwd.to_string_lossy();
    let profile = ctx.profile_root.to_string_lossy();
    input
        .replace("${CLAUDE_PROJECT_DIR}", &cwd)
        .replace("${DWO_PROJECT_DIR}", &cwd)
        .replace("${DWO_PROFILE_DIR}", &profile)
        .replace("$CLAUDE_PROJECT_DIR", &cwd)
        .replace("$DWO_PROJECT_DIR", &cwd)
        .replace("$DWO_PROFILE_DIR", &profile)
}

async fn run_http_hook(
    hook: &ConfiguredHook,
    payload: &Value,
    http: &reqwest::Client,
    url: &str,
    headers: &BTreeMap<String, String>,
    allowed_env_vars: &[String],
    on_failure: OnFailurePolicy,
) -> SingleHookOutcome {
    let mut req = http
        .post(url)
        .timeout(Duration::from_secs(hook.timeout_secs))
        .header("Content-Type", "application/json")
        .json(payload);
    for (name, raw_val) in headers {
        let interpolated = interpolate_allowed_env_vars(raw_val, allowed_env_vars);
        req = req.header(name, interpolated);
    }
    let response = match req.send().await {
        Ok(resp) => resp,
        Err(error) => {
            return failure_outcome(
                hook,
                on_failure,
                format!("HTTP hook request failed: {error}"),
            );
        }
    };
    let status = response.status();
    let body = response.text().await.unwrap_or_default();
    if !status.is_success() {
        return failure_outcome(
            hook,
            on_failure,
            format!("HTTP hook returned HTTP {status}: {}", body.trim()),
        );
    }
    parse_json_or_text_output(hook.event, body.trim())
}

/// Interpolate `$VAR` and `${VAR}` ONLY for env var names explicitly listed in `allowed_env_vars`.
pub fn interpolate_allowed_env_vars(template: &str, allowed_env_vars: &[String]) -> String {
    let mut out = String::with_capacity(template.len());
    let chars: Vec<char> = template.chars().collect();
    let mut i = 0;
    while i < chars.len() {
        if chars[i] == '$' {
            if i + 1 < chars.len() && chars[i + 1] == '{' {
                if let Some(close_rel) = chars[i + 2..].iter().position(|&c| c == '}') {
                    let var_name: String = chars[i + 2..i + 2 + close_rel].iter().collect();
                    if allowed_env_vars.iter().any(|allowed| allowed == &var_name)
                        && let Ok(val) = std::env::var(&var_name)
                    {
                        out.push_str(&val);
                    }
                    i = i + 2 + close_rel + 1;
                    continue;
                }
            } else if i + 1 < chars.len()
                && (chars[i + 1].is_ascii_alphabetic() || chars[i + 1] == '_')
            {
                let mut end = i + 2;
                while end < chars.len() && (chars[end].is_ascii_alphanumeric() || chars[end] == '_')
                {
                    end += 1;
                }
                let var_name: String = chars[i + 1..end].iter().collect();
                if allowed_env_vars.iter().any(|allowed| allowed == &var_name)
                    && let Ok(val) = std::env::var(&var_name)
                {
                    out.push_str(&val);
                }
                i = end;
                continue;
            }
        }
        out.push(chars[i]);
        i += 1;
    }
    out
}

async fn run_prompt_hook(
    hook: &ConfiguredHook,
    payload: &Value,
    llm_runner: Option<&Arc<dyn HookLlmRunner>>,
    prompt_template: &str,
    model: Option<&str>,
    continue_on_block: bool,
) -> SingleHookOutcome {
    let Some(runner) = llm_runner else {
        return SingleHookOutcome {
            warning: Some("prompt hook skipped: LLM runner is not configured".to_string()),
            ..Default::default()
        };
    };
    let rendered = render_llm_hook_prompt(prompt_template, payload);
    let req = PromptHookRequest {
        event: hook.event,
        prompt: rendered,
        model: model.map(ToOwned::to_owned),
        timeout: Duration::from_secs(hook.timeout_secs),
    };
    match tokio::time::timeout(req.timeout, runner.run_prompt_hook(req.clone())).await {
        Ok(Ok(verdict)) => verdict_to_outcome(hook.event, verdict, continue_on_block),
        Ok(Err(error)) => SingleHookOutcome {
            warning: Some(format!("prompt hook failed: {error}")),
            ..Default::default()
        },
        Err(_) => SingleHookOutcome {
            warning: Some(format!(
                "prompt hook timed out after {}s",
                hook.timeout_secs
            )),
            ..Default::default()
        },
    }
}

async fn run_agent_hook(
    hook: &ConfiguredHook,
    ctx: &HookExecutionContext,
    payload: &Value,
    llm_runner: Option<&Arc<dyn HookLlmRunner>>,
    prompt_template: &str,
    model: Option<&str>,
    max_turns: u32,
) -> SingleHookOutcome {
    let Some(runner) = llm_runner else {
        return SingleHookOutcome {
            warning: Some("agent hook skipped: LLM runner is not configured".to_string()),
            ..Default::default()
        };
    };
    let rendered = render_llm_hook_prompt(prompt_template, payload);
    let req = AgentHookRequest {
        event: hook.event,
        prompt: rendered,
        model: model.map(ToOwned::to_owned),
        cwd: ctx.cwd.clone(),
        max_turns,
        timeout: Duration::from_secs(hook.timeout_secs),
    };
    match tokio::time::timeout(req.timeout, runner.run_agent_hook(req.clone())).await {
        Ok(Ok(verdict)) => {
            // Per Anthropic spec, agent hooks ignore `impossible` and behave like `continueOnBlock: true`.
            verdict_to_outcome(
                hook.event,
                HookLlmVerdict {
                    impossible: false,
                    ..verdict
                },
                true,
            )
        }
        Ok(Err(error)) => SingleHookOutcome {
            warning: Some(format!("agent hook failed: {error}")),
            ..Default::default()
        },
        Err(_) => SingleHookOutcome {
            warning: Some(format!("agent hook timed out after {}s", hook.timeout_secs)),
            ..Default::default()
        },
    }
}

fn render_llm_hook_prompt(template: &str, payload: &Value) -> String {
    let args_json = serde_json::to_string_pretty(payload).unwrap_or_else(|_| "{}".to_string());
    if template.contains("$ARGUMENTS") {
        template.replace("$ARGUMENTS", &args_json)
    } else {
        format!("{template}\n\nHook event JSON:\n```json\n{args_json}\n```")
    }
}

fn verdict_to_outcome(
    event: HookEventName,
    verdict: HookLlmVerdict,
    continue_on_block: bool,
) -> SingleHookOutcome {
    if verdict.ok {
        return SingleHookOutcome::default();
    }
    if event == HookEventName::Stop && verdict.impossible {
        return SingleHookOutcome::default();
    }
    let reason = verdict
        .reason
        .filter(|r| !r.trim().is_empty())
        .unwrap_or_else(|| format!("Blocked by {} hook", event.as_str()));
    if event == HookEventName::PostToolUse {
        return SingleHookOutcome {
            decision: if continue_on_block {
                HookDecision::None
            } else {
                HookDecision::Deny
            },
            reason: (!continue_on_block).then(|| reason.clone()),
            additional_context: Some(reason),
            continue_on_block,
            ..Default::default()
        };
    }
    if event.supports_blocking() {
        SingleHookOutcome {
            decision: HookDecision::Deny,
            reason: Some(reason),
            continue_on_block: if event == HookEventName::Stop {
                true
            } else {
                continue_on_block
            },
            ..Default::default()
        }
    } else {
        SingleHookOutcome {
            warning: Some(reason),
            ..Default::default()
        }
    }
}

/// Parse structured JSON returned on stdout (command) or response body (HTTP), supporting both
/// Claude Code (`hookSpecificOutput` + top-level `decision`) and Codex conventions.
pub fn parse_json_or_text_output(event: HookEventName, raw: &str) -> SingleHookOutcome {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return SingleHookOutcome::default();
    }
    let Ok(value) = serde_json::from_str::<Value>(trimmed) else {
        // Plain-text stdout injects context on UserPromptSubmit / PostCompact (Claude Code behavior).
        if matches!(
            event,
            HookEventName::UserPromptSubmit
                | HookEventName::PostCompact
                | HookEventName::PreCompact
        ) {
            return SingleHookOutcome {
                additional_context: Some(trimmed.to_string()),
                ..Default::default()
            };
        }
        return SingleHookOutcome::default();
    };
    let Some(obj) = value.as_object() else {
        return SingleHookOutcome::default();
    };

    let mut out = SingleHookOutcome {
        continue_on_block: true,
        ..Default::default()
    };

    // 1. Top-level `continue: false` blocks execution with `stopReason` / `reason`.
    if obj.get("continue").and_then(Value::as_bool) == Some(false) {
        out.decision = HookDecision::Deny;
        out.continue_on_block = false;
        out.reason = obj
            .get("stopReason")
            .or_else(|| obj.get("reason"))
            .and_then(Value::as_str)
            .map(ToOwned::to_owned);
    }

    // 2. Top-level `decision` (`"block"`, `"deny"`, `"allow"`, `"ask"`).
    if let Some(decision) = obj.get("decision").and_then(Value::as_str) {
        match decision {
            "block" | "deny" => {
                out.decision = HookDecision::Deny;
                if out.reason.is_none() {
                    out.reason = obj
                        .get("reason")
                        .and_then(Value::as_str)
                        .map(ToOwned::to_owned);
                }
            }
            "ask" => {
                if out.decision < HookDecision::Ask {
                    out.decision = HookDecision::Ask;
                }
                if out.reason.is_none() {
                    out.reason = obj
                        .get("reason")
                        .and_then(Value::as_str)
                        .map(ToOwned::to_owned);
                }
            }
            "allow" if out.decision == HookDecision::None => {
                out.decision = HookDecision::Allow;
            }
            _ => {}
        }
    }

    // 3. Top-level `additionalContext` / `systemMessage` / `overwriteResult`.
    if let Some(ctx) = obj
        .get("additionalContext")
        .or_else(|| obj.get("systemMessage"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        out.additional_context = Some(ctx.to_string());
    }
    if let Some(overwrite) = obj.get("overwriteResult").and_then(Value::as_str) {
        out.overwrite_result = Some(overwrite.to_string());
    }

    // 4. `hookSpecificOutput` (Claude Code / Codex structured fields).
    if let Some(specific) = obj.get("hookSpecificOutput").and_then(Value::as_object) {
        if let Some(ctx) = specific
            .get("additionalContext")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            out.additional_context = Some(ctx.to_string());
        }
        if let Some(updated) = specific.get("updatedInput") {
            out.updated_input = Some(updated.clone());
        }
        if let Some(pd) = specific.get("permissionDecision").and_then(Value::as_str) {
            match pd {
                "deny" | "block" => {
                    out.decision = HookDecision::Deny;
                    out.reason = specific
                        .get("permissionDecisionReason")
                        .and_then(Value::as_str)
                        .map(ToOwned::to_owned)
                        .or(out.reason);
                }
                "ask" => {
                    if out.decision < HookDecision::Ask {
                        out.decision = HookDecision::Ask;
                    }
                    out.reason = specific
                        .get("permissionDecisionReason")
                        .and_then(Value::as_str)
                        .map(ToOwned::to_owned)
                        .or(out.reason);
                }
                "allow" if out.decision == HookDecision::None => {
                    out.decision = HookDecision::Allow;
                }
                _ => {}
            }
        }
        // `PermissionRequest` nested `decision: { behavior: "allow" | "deny", message?, updatedInput? }`.
        if let Some(perm_dec) = specific.get("decision").and_then(Value::as_object) {
            if let Some(behavior) = perm_dec.get("behavior").and_then(Value::as_str) {
                match behavior {
                    "deny" | "block" => {
                        out.decision = HookDecision::Deny;
                        out.reason = perm_dec
                            .get("message")
                            .and_then(Value::as_str)
                            .map(ToOwned::to_owned)
                            .or(out.reason);
                    }
                    "allow" if out.decision == HookDecision::None => {
                        out.decision = HookDecision::Allow;
                    }
                    _ => {}
                }
            }
            if let Some(updated) = perm_dec.get("updatedInput") {
                out.updated_input = Some(updated.clone());
            }
        }
    }

    // 5. Fallback for prompt-style JSON `{"ok": false, "reason": "..."}` returned by command/HTTP.
    if let Some(ok) = obj.get("ok").and_then(Value::as_bool)
        && !ok
    {
        out.decision = HookDecision::Deny;
        if out.reason.is_none() {
            out.reason = obj
                .get("reason")
                .and_then(Value::as_str)
                .map(ToOwned::to_owned);
        }
    }

    out
}

/// Extract a `HookLlmVerdict` from a model's raw response text (tolerating fenced ```json blocks).
pub fn parse_llm_verdict_text(raw: &str) -> Result<HookLlmVerdict> {
    let trimmed = raw.trim();
    if let Ok(v) = serde_json::from_str::<HookLlmVerdict>(trimmed) {
        return Ok(v);
    }
    // Strip markdown code fence if present.
    let unfenced = trimmed
        .strip_prefix("```json")
        .or_else(|| trimmed.strip_prefix("```"))
        .and_then(|s| s.strip_suffix("```"))
        .map(str::trim)
        .unwrap_or(trimmed);
    if let Ok(v) = serde_json::from_str::<HookLlmVerdict>(unfenced) {
        return Ok(v);
    }
    if let (Some(start), Some(end)) = (unfenced.find('{'), unfenced.rfind('}'))
        && start < end
        && let Ok(v) = serde_json::from_str::<HookLlmVerdict>(&unfenced[start..=end])
    {
        return Ok(v);
    }
    anyhow::bail!("could not parse JSON verdict from hook model output: {trimmed}")
}

fn failure_outcome(
    hook: &ConfiguredHook,
    on_failure: OnFailurePolicy,
    message: String,
) -> SingleHookOutcome {
    tracing::warn!(
        event = "hook.execution_failed",
        hook_id = %hook.id,
        hook_event = hook.event.as_str(),
        error = %message,
        "hook execution failed"
    );
    if on_failure == OnFailurePolicy::Block && hook.event.supports_blocking() {
        SingleHookOutcome {
            decision: HookDecision::Deny,
            reason: Some(message),
            continue_on_block: true,
            ..Default::default()
        }
    } else {
        SingleHookOutcome {
            warning: Some(message),
            ..Default::default()
        }
    }
}

pub fn build_base_payload(
    event: HookEventName,
    ctx: &HookExecutionContext,
    parent_session_id: Option<&str>,
) -> serde_json::Map<String, Value> {
    let mut map = serde_json::Map::new();
    map.insert("hook_event_name".to_string(), json!(event.as_str()));
    map.insert("session_id".to_string(), json!(ctx.session_id));
    map.insert("cwd".to_string(), json!(ctx.cwd.display().to_string()));
    if let Some(parent) = parent_session_id {
        map.insert("parent_session_id".to_string(), json!(parent));
    }
    map
}
