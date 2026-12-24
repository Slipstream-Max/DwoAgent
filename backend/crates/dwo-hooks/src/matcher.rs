use regex::Regex;
use serde_json::Value;

use crate::schema::{ConfiguredHook, HookEventName};

/// Return all tool-name aliases recognized for a `dwo` tool so hooks written for
/// Claude Code (`Bash`, `Edit`, `Write`, `Read`, `TodoWrite`, `AskUserQuestion`)
/// or Codex (`Shell`, `PowerShell`, `apply_patch`) match transparently alongside
/// native `dwo` tool names (`run_task`, `file_edit`, `read_file`, `todo`, `questionnaire`).
pub fn tool_name_aliases(dwo_tool_name: &str) -> &'static [&'static str] {
    match dwo_tool_name {
        "run_task" => &[
            "run_task",
            "Bash",
            "PowerShell",
            "Shell",
            "exec",
            "run_command",
        ],
        "file_edit" => &["file_edit", "Edit", "Write", "NotebookEdit", "apply_patch"],
        "read_file" => &["read_file", "Read", "view_file"],
        "todo" => &["todo", "TodoWrite", "TaskCreate", "TaskUpdate"],
        "questionnaire" => &["questionnaire", "AskUserQuestion"],
        "manage_task" => &["manage_task"],
        "rest" | "wait" => &["rest", "wait"],
        "run_subagent" => &["run_subagent", "Agent", "Task"],
        "manage_subagent" => &["manage_subagent"],
        "a2a" => &["a2a"],
        _ => &[],
    }
}

/// Extract target file paths from a `file_edit` unified patch (`*** Update File:`, `*** Add File:`, `*** Delete File:`).
pub fn extract_patch_file_paths(patch: &str) -> Vec<String> {
    let mut paths = Vec::new();
    for line in patch.lines() {
        let trimmed = line.trim();
        for prefix in [
            "*** Update File:",
            "*** Add File:",
            "*** Delete File:",
            "*** Move to:",
        ] {
            if let Some(rest) = trimmed.strip_prefix(prefix) {
                let p = rest.trim();
                if !p.is_empty() && !paths.iter().any(|existing| existing == p) {
                    paths.push(p.to_string());
                }
            }
        }
    }
    paths
}

/// Enrich `tool_input` JSON with Claude Code / Codex compatible convenience fields
/// (`file_path`, `file_paths`) without altering existing keys.
pub fn enrich_tool_input(tool_name: &str, tool_input: &Value) -> Value {
    let Some(obj) = tool_input.as_object() else {
        return tool_input.clone();
    };
    let mut enriched = obj.clone();
    match tool_name {
        "read_file" => {
            if !enriched.contains_key("file_path")
                && let Some(path) = enriched.get("path").cloned()
            {
                enriched.insert("file_path".to_string(), path);
            }
        }
        "file_edit" => {
            if let Some(patch) = enriched.get("patch").and_then(Value::as_str) {
                let paths = extract_patch_file_paths(patch);
                if let Some(first) = paths.first()
                    && !enriched.contains_key("file_path")
                {
                    enriched.insert("file_path".to_string(), Value::String(first.clone()));
                }
                if !paths.is_empty() && !enriched.contains_key("file_paths") {
                    enriched.insert(
                        "file_paths".to_string(),
                        Value::Array(paths.into_iter().map(Value::String).collect()),
                    );
                }
            }
        }
        _ => {}
    }
    Value::Object(enriched)
}

/// Check if a configured hook matches the current event's target string and tool input.
pub fn hook_matches(
    hook: &ConfiguredHook,
    matcher_target: Option<&str>,
    tool_name: Option<&str>,
    tool_input: Option<&Value>,
) -> bool {
    if hook.event.supports_matcher()
        && let Some(pattern) = hook.matcher.as_deref()
        && !matches_pattern(hook.event, pattern, matcher_target)
    {
        return false;
    }

    if let Some(if_rule) = hook.if_rule.as_deref() {
        if !hook.event.supports_if_filter() {
            return false;
        }
        let Some(tname) = tool_name else {
            return false;
        };
        if !matches_if_rule(if_rule, tname, tool_input) {
            return false;
        }
    }

    true
}

fn matches_pattern(event: HookEventName, pattern: &str, target: Option<&str>) -> bool {
    let trimmed = pattern.trim();
    if trimmed.is_empty() || trimmed == "*" {
        return true;
    }
    let Some(target) = target else {
        return false;
    };

    let candidates: Vec<&str> = match event {
        HookEventName::PreToolUse
        | HookEventName::PermissionRequest
        | HookEventName::PostToolUse => {
            let aliases = tool_name_aliases(target);
            if aliases.is_empty() {
                vec![target]
            } else {
                aliases.to_vec()
            }
        }
        _ => vec![target],
    };

    // Comma-separated plain alternatives (Claude Code supports `"Edit, Write"` as equivalent to `"Edit|Write"`).
    if trimmed.contains(',') && !contains_regex_meta(trimmed) {
        return trimmed.split(',').map(str::trim).any(|alt| {
            !alt.is_empty() && candidates.iter().any(|cand| cand.eq_ignore_ascii_case(alt))
        });
    }

    // Plain alternation `A|B` or exact name.
    if !contains_regex_meta_except_pipe(trimmed) {
        return trimmed.split('|').map(str::trim).any(|alt| {
            !alt.is_empty() && candidates.iter().any(|cand| cand.eq_ignore_ascii_case(alt))
        });
    }

    // Regex match (anchored check if user wrote `^...$`, substring/full match otherwise).
    match Regex::new(trimmed) {
        Ok(re) => candidates.iter().any(|cand| re.is_match(cand)),
        Err(_) => false,
    }
}

fn contains_regex_meta(s: &str) -> bool {
    s.chars().any(|c| {
        matches!(
            c,
            '.' | '*' | '+' | '?' | '(' | ')' | '[' | ']' | '{' | '}' | '^' | '$' | '\\' | '|'
        )
    })
}

fn contains_regex_meta_except_pipe(s: &str) -> bool {
    s.chars().any(|c| {
        matches!(
            c,
            '.' | '*' | '+' | '?' | '(' | ')' | '[' | ']' | '{' | '}' | '^' | '$' | '\\'
        )
    })
}

/// Evaluate a Claude Code `if` rule such as `Bash(git *)`, `Edit(*.rs)`, `Read(.env*)`, `run_task(cargo *)`.
pub fn matches_if_rule(rule: &str, tool_name: &str, tool_input: Option<&Value>) -> bool {
    let trimmed = rule.trim();
    if trimmed.is_empty() {
        return true;
    }
    let (rule_tool, arg_pattern) = if let Some(open) = trimmed.find('(') {
        if let Some(rest) = trimmed[open + 1..].strip_suffix(')') {
            (trimmed[..open].trim(), Some(rest.trim()))
        } else {
            (trimmed, None)
        }
    } else {
        (trimmed, None)
    };

    let aliases = tool_name_aliases(tool_name);
    let tool_ok = if aliases.is_empty() {
        tool_name.eq_ignore_ascii_case(rule_tool)
    } else {
        aliases.iter().any(|a| a.eq_ignore_ascii_case(rule_tool))
    };
    if !tool_ok {
        return false;
    }

    let Some(arg_pattern) = arg_pattern.filter(|p| !p.is_empty()) else {
        return true;
    };
    let Some(input) = tool_input else {
        return false;
    };

    match tool_name {
        "run_task" => {
            let Some(command) = input.get("command").and_then(Value::as_str) else {
                return false;
            };
            matches_shell_command_pattern(arg_pattern, command)
        }
        "file_edit" => {
            let mut paths = Vec::new();
            if let Some(p) = input.get("file_path").and_then(Value::as_str) {
                paths.push(p.to_string());
            }
            if let Some(arr) = input.get("file_paths").and_then(Value::as_array) {
                for v in arr.iter().filter_map(Value::as_str) {
                    if !paths.iter().any(|e| e == v) {
                        paths.push(v.to_string());
                    }
                }
            }
            if paths.is_empty()
                && let Some(patch) = input.get("patch").and_then(Value::as_str)
            {
                paths = extract_patch_file_paths(patch);
            }
            paths.iter().any(|p| glob_matches_path(arg_pattern, p))
        }
        "read_file" => {
            let path = input
                .get("path")
                .or_else(|| input.get("file_path"))
                .and_then(Value::as_str);
            path.is_some_and(|p| glob_matches_path(arg_pattern, p))
        }
        _ => true,
    }
}

fn matches_shell_command_pattern(pattern: &str, command: &str) -> bool {
    // Check full command first, then split simple subcommands on `&&`, `||`, `;`, `|`.
    let segments = split_simple_subcommands(command);
    segments
        .iter()
        .any(|seg| wildcard_match(pattern, strip_leading_env_assignments(seg)))
}

fn split_simple_subcommands(command: &str) -> Vec<&str> {
    let mut parts = Vec::new();
    let mut current = command.trim();
    if !current.is_empty() {
        parts.push(current);
    }
    for delim in ["&&", "||", ";", "|"] {
        let mut next = Vec::new();
        for part in parts {
            for piece in part.split(delim) {
                let p = piece.trim();
                if !p.is_empty() {
                    next.push(p);
                }
            }
        }
        parts = next;
    }
    current = command.trim();
    if !current.is_empty() && !parts.contains(&current) {
        parts.push(current);
    }
    parts
}

fn strip_leading_env_assignments(cmd: &str) -> &str {
    let mut rest = cmd.trim();
    while let Some((first, tail)) = rest.split_once(char::is_whitespace) {
        if let Some((key, _)) = first.split_once('=')
            && !key.is_empty()
            && key.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
        {
            rest = tail.trim_start();
            continue;
        }
        break;
    }
    rest
}

fn glob_matches_path(pattern: &str, path: &str) -> bool {
    let norm_pat = pattern.replace('\\', "/");
    let norm_path = path.replace('\\', "/");
    if wildcard_match(&norm_pat, &norm_path) {
        return true;
    }
    // If pattern has no slash (e.g. `*.rs` or `.env*`), also match against basename.
    if !norm_pat.contains('/')
        && let Some(file_name) = norm_path.rsplit('/').next()
        && wildcard_match(&norm_pat, file_name)
    {
        return true;
    }
    // Support `**/...` matching at root too.
    if let Some(stripped) = norm_pat.strip_prefix("**/")
        && wildcard_match(stripped, &norm_path)
    {
        return true;
    }
    false
}

/// Simple `*` / `?` wildcard matcher (case-insensitive on Windows paths, exact otherwise).
pub fn wildcard_match(pattern: &str, text: &str) -> bool {
    let pat: Vec<char> = if cfg!(windows) {
        pattern.to_ascii_lowercase().chars().collect()
    } else {
        pattern.chars().collect()
    };
    let txt: Vec<char> = if cfg!(windows) {
        text.to_ascii_lowercase().chars().collect()
    } else {
        text.chars().collect()
    };
    let (mut pi, mut ti) = (0usize, 0usize);
    let (mut star_pi, mut star_ti) = (None, 0usize);
    while ti < txt.len() {
        if pi < pat.len() && (pat[pi] == '?' || pat[pi] == txt[ti]) {
            pi += 1;
            ti += 1;
        } else if pi < pat.len() && pat[pi] == '*' {
            star_pi = Some(pi);
            star_ti = ti;
            pi += 1;
        } else if let Some(sp) = star_pi {
            pi = sp + 1;
            star_ti += 1;
            ti = star_ti;
        } else {
            return false;
        }
    }
    while pi < pat.len() && pat[pi] == '*' {
        pi += 1;
    }
    pi == pat.len()
}
