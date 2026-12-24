use std::collections::{BTreeMap, HashMap};
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};
use sha2::{Digest as _, Sha256};

/// The 9 lifecycle hook events supported by `dwo`, using exact Claude Code / Codex names.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
pub enum HookEventName {
    UserPromptSubmit,
    Stop,
    PreModelRequest,
    PostModelRequest,
    PreToolUse,
    PermissionRequest,
    PostToolUse,
    PreCompact,
    PostCompact,
}

impl HookEventName {
    pub const ALL: [Self; 9] = [
        Self::UserPromptSubmit,
        Self::Stop,
        Self::PreModelRequest,
        Self::PostModelRequest,
        Self::PreToolUse,
        Self::PermissionRequest,
        Self::PostToolUse,
        Self::PreCompact,
        Self::PostCompact,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Self::UserPromptSubmit => "UserPromptSubmit",
            Self::Stop => "Stop",
            Self::PreModelRequest => "PreModelRequest",
            Self::PostModelRequest => "PostModelRequest",
            Self::PreToolUse => "PreToolUse",
            Self::PermissionRequest => "PermissionRequest",
            Self::PostToolUse => "PostToolUse",
            Self::PreCompact => "PreCompact",
            Self::PostCompact => "PostCompact",
        }
    }

    pub fn parse(raw: &str) -> Option<Self> {
        match raw {
            "UserPromptSubmit" => Some(Self::UserPromptSubmit),
            "Stop" => Some(Self::Stop),
            "PreModelRequest" => Some(Self::PreModelRequest),
            "PostModelRequest" => Some(Self::PostModelRequest),
            "PreToolUse" => Some(Self::PreToolUse),
            "PermissionRequest" => Some(Self::PermissionRequest),
            "PostToolUse" => Some(Self::PostToolUse),
            "PreCompact" => Some(Self::PreCompact),
            "PostCompact" => Some(Self::PostCompact),
            _ => None,
        }
    }

    pub fn supports_matcher(self) -> bool {
        matches!(
            self,
            Self::PreToolUse
                | Self::PermissionRequest
                | Self::PostToolUse
                | Self::PreCompact
                | Self::PostCompact
        )
    }

    pub fn supports_if_filter(self) -> bool {
        matches!(
            self,
            Self::PreToolUse | Self::PermissionRequest | Self::PostToolUse
        )
    }

    pub fn supports_blocking(self) -> bool {
        matches!(
            self,
            Self::UserPromptSubmit
                | Self::Stop
                | Self::PreModelRequest
                | Self::PreToolUse
                | Self::PermissionRequest
                | Self::PostToolUse
                | Self::PreCompact
        )
    }

    pub fn default_timeout_secs(self, kind: HookHandlerKind) -> u64 {
        match kind {
            HookHandlerKind::Prompt => 30,
            HookHandlerKind::Agent => {
                if self == Self::UserPromptSubmit {
                    30
                } else {
                    60
                }
            }
            HookHandlerKind::Command | HookHandlerKind::Http => {
                if self == Self::UserPromptSubmit {
                    30
                } else {
                    60
                }
            }
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum HookScope {
    Global,
    Workspace,
}

impl HookScope {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Global => "global",
            Self::Workspace => "workspace",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum HookTrustStatus {
    Trusted,
    Untrusted,
    Modified,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum OnFailurePolicy {
    #[default]
    Continue,
    Block,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum HookHandlerKind {
    Command,
    Http,
    Prompt,
    Agent,
}

impl HookHandlerKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Command => "command",
            Self::Http => "http",
            Self::Prompt => "prompt",
            Self::Agent => "agent",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum HookHandlerSpec {
    Command {
        command: String,
        command_windows: Option<String>,
        args: Option<Vec<String>>,
        shell: Option<String>,
        r#async: bool,
        on_failure: OnFailurePolicy,
    },
    Http {
        url: String,
        headers: BTreeMap<String, String>,
        allowed_env_vars: Vec<String>,
        on_failure: OnFailurePolicy,
    },
    Prompt {
        prompt: String,
        model: Option<String>,
        continue_on_block: bool,
    },
    Agent {
        prompt: String,
        model: Option<String>,
        max_turns: u32,
    },
}

impl HookHandlerSpec {
    pub fn kind(&self) -> HookHandlerKind {
        match self {
            Self::Command { .. } => HookHandlerKind::Command,
            Self::Http { .. } => HookHandlerKind::Http,
            Self::Prompt { .. } => HookHandlerKind::Prompt,
            Self::Agent { .. } => HookHandlerKind::Agent,
        }
    }

    pub fn summary(&self) -> String {
        match self {
            Self::Command {
                command,
                command_windows,
                args,
                ..
            } => {
                let effective = if cfg!(windows) {
                    command_windows.as_deref().unwrap_or(command)
                } else {
                    command.as_str()
                };
                match args {
                    Some(args) if !args.is_empty() => format!("{effective} {}", args.join(" ")),
                    _ => effective.to_string(),
                }
            }
            Self::Http { url, .. } => url.clone(),
            Self::Prompt { prompt, .. } | Self::Agent { prompt, .. } => {
                let first_line = prompt.lines().next().unwrap_or("").trim();
                let mut truncated: String = first_line.chars().take(120).collect();
                if first_line.chars().count() > 120 {
                    truncated.push('…');
                }
                truncated
            }
        }
    }

    pub fn is_async(&self) -> bool {
        matches!(self, Self::Command { r#async: true, .. })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ConfiguredHook {
    pub id: String,
    pub event: HookEventName,
    pub scope: HookScope,
    pub source_path: PathBuf,
    pub matcher: Option<String>,
    pub if_rule: Option<String>,
    pub timeout_secs: u64,
    pub status_message: Option<String>,
    pub spec: HookHandlerSpec,
}

#[derive(Debug, Clone, Default)]
pub struct ParsedHooksFile {
    pub source_path: PathBuf,
    pub scope: Option<HookScope>,
    pub content_hash: Option<String>,
    pub hooks: Vec<ConfiguredHook>,
    pub warnings: Vec<String>,
    pub parse_error: Option<String>,
}

pub fn sha256_prefixed(bytes: &[u8]) -> String {
    let digest = Sha256::digest(bytes);
    let mut out = String::with_capacity(7 + digest.len() * 2);
    out.push_str("sha256:");
    for b in digest {
        use std::fmt::Write as _;
        let _ = write!(out, "{b:02x}");
    }
    out
}

/// Parse a Claude Code / Codex compatible `hooks.json` file.
pub fn parse_hooks_file(path: &Path, scope: HookScope) -> ParsedHooksFile {
    let mut result = ParsedHooksFile {
        source_path: path.to_path_buf(),
        scope: Some(scope),
        ..Default::default()
    };
    let bytes = match std::fs::read(path) {
        Ok(bytes) => bytes,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return result,
        Err(error) => {
            result.parse_error = Some(format!("read {}: {error}", path.display()));
            return result;
        }
    };
    result.content_hash = Some(sha256_prefixed(&bytes));
    let raw = match std::str::from_utf8(&bytes) {
        Ok(raw) => raw,
        Err(error) => {
            result.parse_error = Some(format!("{} is not valid UTF-8: {error}", path.display()));
            return result;
        }
    };
    if raw.trim().is_empty() {
        return result;
    }
    let root_value: Value = match serde_json::from_str(raw) {
        Ok(value) => value,
        Err(error) => {
            result.parse_error = Some(format!("invalid JSON in {}: {error}", path.display()));
            return result;
        }
    };
    let Some(root_obj) = root_value.as_object() else {
        result.parse_error = Some(format!("{} must be a JSON object", path.display()));
        return result;
    };

    // Standard Claude Code / Codex format wraps events under `"hooks": { ... }`.
    // Also tolerate root-level event keys if `"hooks"` is omitted.
    let events_map = match root_obj.get("hooks") {
        Some(Value::Object(map)) => map,
        Some(_) => {
            result.parse_error = Some(format!(
                "`hooks` field in {} must be a JSON object",
                path.display()
            ));
            return result;
        }
        None => root_obj,
    };

    let mut occurrence_counts: HashMap<String, usize> = HashMap::new();
    let mut event_keys: Vec<&String> = events_map.keys().collect();
    event_keys.sort();

    for key in event_keys {
        let Some(event) = HookEventName::parse(key) else {
            result.warnings.push(format!(
                "unsupported hook event `{key}` in {} (ignored)",
                path.display()
            ));
            continue;
        };
        let Some(groups) = events_map.get(key).and_then(Value::as_array) else {
            result.warnings.push(format!(
                "hook event `{key}` in {} must map to an array",
                path.display()
            ));
            continue;
        };
        for (group_idx, group_val) in groups.iter().enumerate() {
            let Some(group_obj) = group_val.as_object() else {
                result.warnings.push(format!(
                    "`{key}[{group_idx}]` in {} must be an object",
                    path.display()
                ));
                continue;
            };
            // Support both grouped `{ matcher?, hooks: [...] }` (Claude/Codex standard)
            // and flat handler objects `{ type: "command", ... }`.
            let matcher = group_obj
                .get("matcher")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(ToOwned::to_owned);
            let handlers_slice: Vec<&Map<String, Value>> =
                if let Some(arr) = group_obj.get("hooks").and_then(Value::as_array) {
                    arr.iter().filter_map(Value::as_object).collect()
                } else if group_obj.contains_key("type")
                    || group_obj.contains_key("command")
                    || group_obj.contains_key("url")
                    || group_obj.contains_key("prompt")
                {
                    vec![group_obj]
                } else {
                    result.warnings.push(format!(
                        "`{key}[{group_idx}]` in {} has no `hooks` array",
                        path.display()
                    ));
                    continue;
                };

            for (handler_idx, handler_obj) in handlers_slice.into_iter().enumerate() {
                match parse_handler(event, handler_obj) {
                    Ok((spec, if_rule, timeout_secs, status_message)) => {
                        let base_id = compute_hook_base_id(
                            scope,
                            path,
                            event,
                            matcher.as_deref(),
                            if_rule.as_deref(),
                            &spec,
                        );
                        let count = occurrence_counts.entry(base_id.clone()).or_insert(0);
                        let id = if *count == 0 {
                            base_id
                        } else {
                            format!("{base_id}:{}", *count)
                        };
                        *count += 1;
                        result.hooks.push(ConfiguredHook {
                            id,
                            event,
                            scope,
                            source_path: path.to_path_buf(),
                            matcher: matcher.clone(),
                            if_rule,
                            timeout_secs,
                            status_message,
                            spec,
                        });
                    }
                    Err(warning) => {
                        result.warnings.push(format!(
                            "skipping `{key}[{group_idx}].hooks[{handler_idx}]` in {}: {warning}",
                            path.display()
                        ));
                    }
                }
            }
        }
    }

    // Preserve deterministic event order matching HookEventName::ALL.
    result.hooks.sort_by_key(|h| h.event);
    result
}

fn parse_handler(
    event: HookEventName,
    obj: &Map<String, Value>,
) -> Result<(HookHandlerSpec, Option<String>, u64, Option<String>), String> {
    let raw_type = obj
        .get("type")
        .and_then(Value::as_str)
        .map(str::trim)
        .unwrap_or_else(|| {
            if obj.contains_key("url") {
                "http"
            } else if obj.contains_key("prompt") {
                "prompt"
            } else {
                "command"
            }
        });

    let if_rule = obj
        .get("if")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(ToOwned::to_owned);
    let status_message = obj
        .get("statusMessage")
        .or_else(|| obj.get("status_message"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(ToOwned::to_owned);
    let timeout_override = parse_timeout_secs(obj);
    let on_failure = match obj
        .get("onFailure")
        .or_else(|| obj.get("on_failure"))
        .and_then(Value::as_str)
        .map(str::trim)
    {
        Some("block") => OnFailurePolicy::Block,
        _ => OnFailurePolicy::Continue,
    };

    let spec = match raw_type {
        "command" => {
            let command = obj
                .get("command")
                .and_then(Value::as_str)
                .map(str::trim)
                .unwrap_or_default()
                .to_string();
            let command_windows = obj
                .get("command_windows")
                .or_else(|| obj.get("commandWindows"))
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(ToOwned::to_owned);
            if command.is_empty() && command_windows.is_none() {
                return Err("command hook requires non-empty `command`".to_string());
            }
            let args = obj.get("args").and_then(Value::as_array).map(|items| {
                items
                    .iter()
                    .filter_map(Value::as_str)
                    .map(ToOwned::to_owned)
                    .collect::<Vec<_>>()
            });
            let shell = obj
                .get("shell")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(ToOwned::to_owned);
            let r#async = obj.get("async").and_then(Value::as_bool).unwrap_or(false);
            HookHandlerSpec::Command {
                command,
                command_windows,
                args,
                shell,
                r#async,
                on_failure,
            }
        }
        "http" => {
            let url = obj
                .get("url")
                .and_then(Value::as_str)
                .map(str::trim)
                .unwrap_or_default()
                .to_string();
            if url.is_empty() {
                return Err("http hook requires non-empty `url`".to_string());
            }
            let mut headers = BTreeMap::new();
            if let Some(map) = obj.get("headers").and_then(Value::as_object) {
                for (k, v) in map {
                    if let Some(s) = v.as_str() {
                        headers.insert(k.clone(), s.to_string());
                    }
                }
            }
            let allowed_env_vars = obj
                .get("allowedEnvVars")
                .or_else(|| obj.get("allowed_env_vars"))
                .and_then(Value::as_array)
                .map(|arr| {
                    arr.iter()
                        .filter_map(Value::as_str)
                        .map(ToOwned::to_owned)
                        .collect()
                })
                .unwrap_or_default();
            HookHandlerSpec::Http {
                url,
                headers,
                allowed_env_vars,
                on_failure,
            }
        }
        "prompt" => {
            let prompt = obj
                .get("prompt")
                .and_then(Value::as_str)
                .map(str::trim)
                .unwrap_or_default()
                .to_string();
            if prompt.is_empty() {
                return Err("prompt hook requires non-empty `prompt`".to_string());
            }
            let model = obj
                .get("model")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(ToOwned::to_owned);
            let continue_on_block = obj
                .get("continueOnBlock")
                .or_else(|| obj.get("continue_on_block"))
                .and_then(Value::as_bool)
                .unwrap_or(false);
            HookHandlerSpec::Prompt {
                prompt,
                model,
                continue_on_block,
            }
        }
        "agent" => {
            let prompt = obj
                .get("prompt")
                .and_then(Value::as_str)
                .map(str::trim)
                .unwrap_or_default()
                .to_string();
            if prompt.is_empty() {
                return Err("agent hook requires non-empty `prompt`".to_string());
            }
            let model = obj
                .get("model")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(ToOwned::to_owned);
            let max_turns = obj
                .get("maxTurns")
                .or_else(|| obj.get("max_turns"))
                .and_then(Value::as_u64)
                .map(|v| (v as u32).clamp(1, 50))
                .unwrap_or(15);
            HookHandlerSpec::Agent {
                prompt,
                model,
                max_turns,
            }
        }
        other => return Err(format!("unsupported hook handler type `{other}`")),
    };

    let timeout_secs = timeout_override
        .unwrap_or_else(|| event.default_timeout_secs(spec.kind()))
        .clamp(1, 600);
    Ok((spec, if_rule, timeout_secs, status_message))
}

fn parse_timeout_secs(obj: &Map<String, Value>) -> Option<u64> {
    if let Some(sec) = obj
        .get("timeout")
        .or_else(|| obj.get("timeoutSec"))
        .or_else(|| obj.get("timeout_sec"))
        .and_then(Value::as_u64)
    {
        return Some(sec);
    }
    obj.get("timeoutMs")
        .or_else(|| obj.get("timeout_ms"))
        .and_then(Value::as_u64)
        .map(|ms| ms.div_ceil(1000).max(1))
}

fn compute_hook_base_id(
    scope: HookScope,
    path: &Path,
    event: HookEventName,
    matcher: Option<&str>,
    if_rule: Option<&str>,
    spec: &HookHandlerSpec,
) -> String {
    let mut hasher = Sha256::new();
    hasher.update(scope.as_str().as_bytes());
    hasher.update(b"\0");
    if scope == HookScope::Workspace {
        let norm = normalize_file_key(path);
        hasher.update(norm.as_bytes());
        hasher.update(b"\0");
    }
    hasher.update(event.as_str().as_bytes());
    hasher.update(b"\0");
    hasher.update(matcher.unwrap_or("").as_bytes());
    hasher.update(b"\0");
    hasher.update(if_rule.unwrap_or("").as_bytes());
    hasher.update(b"\0");
    if let Ok(json) = serde_json::to_vec(spec) {
        hasher.update(&json);
    }
    let digest = hasher.finalize();
    let mut hex = String::with_capacity(12);
    for b in &digest[..6] {
        use std::fmt::Write as _;
        let _ = write!(hex, "{b:02x}");
    }
    format!("{}:{}:{hex}", scope.as_str(), event.as_str())
}

pub fn normalize_file_key(path: &Path) -> String {
    let resolved = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    let raw = resolved.to_string_lossy();
    let stripped = raw
        .strip_prefix(r"\\?\UNC\")
        .map(|rest| format!("//{rest}"))
        .or_else(|| raw.strip_prefix(r"\\?\").map(ToOwned::to_owned))
        .unwrap_or_else(|| raw.into_owned());
    let slashes = stripped.replace('\\', "/");
    let trimmed = slashes.trim_end_matches('/');
    if cfg!(windows) {
        trimmed.to_ascii_lowercase()
    } else {
        trimmed.to_string()
    }
}
