use std::path::PathBuf;

use serde::Serialize;
use serde_json::{Map, Value};
use thiserror::Error;

use crate::a2a_tool::A2aRequest;
use crate::subagent::{ManageSubagentRequest, RunSubagentRequest, RunSubagentSpec};
use crate::terminal::TerminalId;
use crate::todo::{TodoRequest, validate_entries};
use crate::wait::{WaitMode, WaitRequest};

pub const DEFAULT_WAIT_SEC: u64 = 60;
pub const MAX_WAIT_SEC: u64 = 600;
/// Standalone rest only. Keep the shorter task and subagent wait_sec limits.
pub const MAX_REST_SEC: u64 = 12 * 60 * 60;
pub const DEFAULT_TASK_TIMEOUT_MS: u64 = 600_000;
pub const MAX_TASK_SUMMARY_CHARS: usize = 120;
pub(crate) const DEFAULT_READ_FILE_LINES: usize = 500;
pub(crate) const MAX_READ_FILE_LINES: usize = 500;
pub(crate) const MAX_READ_FILE_BATCH: usize = 16;
pub(crate) const MAX_RUN_SUBAGENT_BATCH: usize = 8;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ParsedToolCall {
    pub id: String,
    pub call: ToolCall,
    pub raw_arguments: Map<String, Value>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ToolCall {
    RunTask(RunTaskArgs),
    ManageTask(ManageTaskArgs),
    FileEdit(FileEditArgs),
    ReadFile(ReadFileArgs),
    Todo(TodoRequest),
    GenUiPage(crate::genui::GenUiRequest),
    Wait(WaitRequest),
    RunSubagent(RunSubagentRequest),
    ManageSubagent(ManageSubagentRequest),
    A2a(A2aRequest),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReadFileArgs {
    pub files: Vec<ReadFileEntry>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReadFileEntry {
    pub path: PathBuf,
    pub cursor: usize,
    pub line_count: usize,
    pub offset: usize,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RunTaskArgs {
    pub command: String,
    pub description: String,
    pub wait_ms: u64,
    pub timeout_ms: Option<u64>,
    /// Run the command outside the terminal lifecycle: no PTY, own session,
    /// survives `shutdown_all`, and is only stopped through `manage_task kill`.
    pub detach: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ManageTaskArgs {
    List,
    Check {
        task_id: TerminalId,
    },
    Input {
        task_id: TerminalId,
        input: String,
        wait_ms: u64,
    },
    Kill {
        task_id: TerminalId,
    },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FileEditArgs {
    pub patch: String,
}

impl ToolCall {
    pub fn name(&self) -> &'static str {
        match self {
            Self::RunTask(_) => "run_task",
            Self::ManageTask(_) => "manage_task",
            Self::FileEdit(_) => "file_edit",
            Self::ReadFile(_) => "read_file",
            Self::Todo(_) => "todo",
            Self::GenUiPage(_) => "genui_page",
            Self::Wait(_) => "rest",
            Self::RunSubagent(_) => "run_subagent",
            Self::ManageSubagent(_) => "manage_subagent",
            Self::A2a(_) => "a2a",
        }
    }
}

#[derive(Debug, Error, Clone, PartialEq, Eq, Serialize)]
#[error("{message}")]
pub struct ToolCallParseError {
    pub id: String,
    pub name: String,
    pub message: String,
}

impl ParsedToolCall {
    pub fn parse(raw: Value) -> Result<Self, ToolCallParseError> {
        let object = raw
            .as_object()
            .ok_or_else(|| parse_error("", "", "Tool call must be an object."))?;
        let id = string_field(object, &["tool_call_id", "id"])
            .unwrap_or_default()
            .trim()
            .to_string();
        let name = string_field(object, &["name"])
            .unwrap_or_default()
            .trim()
            .to_string();
        if id.is_empty() {
            return Err(parse_error(&id, &name, "Tool call id is required."));
        }
        if name.is_empty() {
            return Err(parse_error(&id, &name, "Tool name is required."));
        }
        let arguments = parse_arguments(object.get("arguments"))
            .map_err(|message| parse_error(&id, &name, message))?;
        let call = match name.as_str() {
            "run_task" => ToolCall::RunTask(
                parse_run_task(&arguments).map_err(|message| parse_error(&id, &name, message))?,
            ),
            "manage_task" => ToolCall::ManageTask(
                parse_manage_task(&arguments)
                    .map_err(|message| parse_error(&id, &name, message))?,
            ),
            "file_edit" => ToolCall::FileEdit(
                parse_file_edit(&arguments).map_err(|message| parse_error(&id, &name, message))?,
            ),
            "read_file" => ToolCall::ReadFile(
                parse_read_file(&arguments).map_err(|message| parse_error(&id, &name, message))?,
            ),
            "genui_page" => ToolCall::GenUiPage(
                crate::genui::GenUiRequest::parse(Value::Object(arguments.clone()))
                    .map_err(|message| parse_error(&id, &name, message))?,
            ),
            "todo" => ToolCall::Todo(
                parse_todo(&arguments).map_err(|message| parse_error(&id, &name, message))?,
            ),
            // Older conversation history may still refer to the former name.
            "rest" | "wait" => ToolCall::Wait(
                parse_rest(&arguments).map_err(|message| parse_error(&id, &name, message))?,
            ),
            "run_subagent" => ToolCall::RunSubagent(
                parse_run_subagent(&arguments)
                    .map_err(|message| parse_error(&id, &name, message))?,
            ),
            "manage_subagent" => ToolCall::ManageSubagent(
                parse_manage_subagent(&arguments)
                    .map_err(|message| parse_error(&id, &name, message))?,
            ),
            "a2a" => ToolCall::A2a(
                parse_a2a(&arguments).map_err(|message| parse_error(&id, &name, message))?,
            ),
            _ => return Err(parse_error(&id, &name, format!("Unknown tool: {name}"))),
        };
        Ok(Self {
            id,
            call,
            raw_arguments: arguments,
        })
    }
}

fn parse_todo(args: &Map<String, Value>) -> Result<TodoRequest, String> {
    let mut request: TodoRequest = serde_json::from_value(Value::Object(args.clone()))
        .map_err(|error| format!("Invalid todo arguments: {error}"))?;
    match request.action {
        crate::todo::TodoAction::Get if !request.entries.is_empty() => {
            return Err("todo get requires an empty entries array".to_string());
        }
        crate::todo::TodoAction::Update => validate_entries(&mut request.entries)?,
        _ => {}
    }
    Ok(request)
}

fn parse_rest(args: &Map<String, Value>) -> Result<WaitRequest, String> {
    reject_unknown_fields(args, &["seconds", "tasks", "agents", "rounds", "mode"])?;
    let seconds = match args.get("seconds") {
        None | Some(Value::Null) => DEFAULT_WAIT_SEC,
        Some(value) => value
            .as_u64()
            .filter(|value| (1..=MAX_REST_SEC).contains(value))
            .ok_or_else(|| {
                format!("Argument seconds must be an integer between 1 and {MAX_REST_SEC} (12 hours). Use dwo schedule for future turns.")
            })?,
    };
    let tasks = optional_string_array(args, "tasks")?;
    let agents = optional_string_array(args, "agents")?;
    let rounds = optional_string_array(args, "rounds")?;
    let mode = match optional_string(args, "mode")?.as_deref() {
        None => WaitMode::Any,
        Some(raw) => match raw.trim() {
            "any" => WaitMode::Any,
            "all" => WaitMode::All,
            other => {
                return Err(format!(
                    "Invalid rest mode '{other}'; expected 'any' or 'all'."
                ));
            }
        },
    };
    Ok(WaitRequest {
        timeout_ms: seconds * 1_000,
        tasks,
        agents,
        rounds,
        mode,
    })
}

fn parse_run_subagent(args: &Map<String, Value>) -> Result<RunSubagentRequest, String> {
    if let Some(raw_agents) = args.get("agents") {
        reject_unknown_fields(args, &["agents", "wait_sec", "wait_mode"])?;
        let Value::Array(items) = raw_agents else {
            return Err("Argument agents must be an array.".to_string());
        };
        if items.is_empty() {
            return Err("run_subagent agents must contain at least one subagent.".to_string());
        }
        if items.len() > MAX_RUN_SUBAGENT_BATCH {
            return Err(format!(
                "run_subagent accepts at most {MAX_RUN_SUBAGENT_BATCH} subagents per call."
            ));
        }
        let mut agents = Vec::with_capacity(items.len());
        for item in items {
            let Value::Object(spec) = item else {
                return Err("Each run_subagent entry must be an object with a prompt.".to_string());
            };
            agents.push(parse_run_subagent_spec(spec)?);
        }
        let wait_sec = zero_or_wait_sec_field(args, DEFAULT_WAIT_SEC)?;
        let wait_mode = parse_subagent_wait_mode(args)?;
        return Ok(RunSubagentRequest {
            agents,
            wait_ms: wait_sec * 1_000,
            wait_mode,
        });
    }
    if args.contains_key("prompt") {
        reject_unknown_fields(
            args,
            &[
                "prompt",
                "title",
                "readonly",
                "fork",
                "model",
                "reasoning",
                "wait_sec",
                "wait_mode",
            ],
        )?;
        let spec = parse_run_subagent_spec_fields(args)?;
        let wait_sec = zero_or_wait_sec_field(args, DEFAULT_WAIT_SEC)?;
        let wait_mode = parse_subagent_wait_mode(args)?;
        return Ok(RunSubagentRequest {
            agents: vec![spec],
            wait_ms: wait_sec * 1_000,
            wait_mode,
        });
    }
    Err("Missing argument: agents".to_string())
}

fn parse_run_subagent_spec(args: &Map<String, Value>) -> Result<RunSubagentSpec, String> {
    reject_unknown_fields(
        args,
        &["prompt", "title", "readonly", "fork", "model", "reasoning"],
    )?;
    parse_run_subagent_spec_fields(args)
}

fn parse_run_subagent_spec_fields(args: &Map<String, Value>) -> Result<RunSubagentSpec, String> {
    let prompt = required_string(args, "prompt")?;
    if prompt.trim().is_empty() {
        return Err("run_subagent prompt must not be empty.".to_string());
    }
    let title = optional_string(args, "title")?
        .map(|value| value.trim().to_string())
        .filter(|value| !value.is_empty());
    let readonly = optional_bool(args, "readonly")?.unwrap_or(false);
    let fork = optional_bool(args, "fork")?.unwrap_or(false);
    let model = optional_string(args, "model")?
        .map(|value| value.trim().to_string())
        .filter(|value| !value.is_empty());
    let reasoning = optional_string(args, "reasoning")?
        .map(|value| value.trim().to_string())
        .filter(|value| !value.is_empty());
    Ok(RunSubagentSpec {
        prompt,
        title,
        readonly,
        fork,
        model,
        reasoning,
    })
}

fn parse_subagent_wait_mode(args: &Map<String, Value>) -> Result<WaitMode, String> {
    match optional_string(args, "wait_mode")?.as_deref() {
        None => Ok(WaitMode::All),
        Some(raw) => match raw.trim() {
            "all" => Ok(WaitMode::All),
            "any" => Ok(WaitMode::Any),
            other => Err(format!(
                "Invalid wait_mode '{other}'; expected 'all' or 'any'."
            )),
        },
    }
}

fn parse_manage_subagent(args: &Map<String, Value>) -> Result<ManageSubagentRequest, String> {
    reject_unknown_fields(args, &["action", "agent_id", "message", "wait_sec"])?;
    let action = required_string(args, "action")?;
    let agent_id = optional_string(args, "agent_id")?
        .map(|value| value.trim().to_string())
        .filter(|value| !value.is_empty());
    let message = optional_string(args, "message")?;
    match action.trim() {
        "list" => {
            if agent_id.is_some() {
                return Err("agent_id must not be provided when action is list.".to_string());
            }
            if message.as_deref().is_some_and(|value| !value.is_empty()) {
                return Err("message is only valid when action is input.".to_string());
            }
            let _ = optional_zero_or_wait_sec_field(args)?;
            Ok(ManageSubagentRequest::List)
        }
        "check" => {
            let agent_id =
                agent_id.ok_or_else(|| "agent_id is required when action is check.".to_string())?;
            if message.as_deref().is_some_and(|value| !value.is_empty()) {
                return Err("message is only valid when action is input.".to_string());
            }
            let _ = optional_zero_or_wait_sec_field(args)?;
            Ok(ManageSubagentRequest::Check { agent_id })
        }
        "input" => {
            let agent_id =
                agent_id.ok_or_else(|| "agent_id is required when action is input.".to_string())?;
            let message = message.ok_or_else(|| "Missing argument: message".to_string())?;
            if message.trim().is_empty() {
                return Err("manage_subagent message must not be empty.".to_string());
            }
            let wait_sec = zero_or_wait_sec_field(args, DEFAULT_WAIT_SEC)?;
            Ok(ManageSubagentRequest::Input {
                agent_id,
                message,
                wait_ms: wait_sec * 1_000,
            })
        }
        "close" => {
            let agent_id =
                agent_id.ok_or_else(|| "agent_id is required when action is close.".to_string())?;
            if message.as_deref().is_some_and(|value| !value.is_empty()) {
                return Err("message is only valid when action is input.".to_string());
            }
            let _ = optional_zero_or_wait_sec_field(args)?;
            Ok(ManageSubagentRequest::Close { agent_id })
        }
        other => Err(format!(
            "Invalid manage_subagent action '{other}'; expected one of: list, check, input, close."
        )),
    }
}

fn parse_a2a(args: &Map<String, Value>) -> Result<A2aRequest, String> {
    reject_unknown_fields(args, &["action", "to", "message"])?;
    let action = required_string(args, "action")?;
    let to = optional_string(args, "to")?
        .map(|value| value.trim().to_string())
        .filter(|value| !value.is_empty());
    let message = optional_string(args, "message")?;
    match action.trim() {
        "list" => {
            if to.is_some() || message.is_some() {
                return Err("a2a list does not accept to or message.".to_string());
            }
            Ok(A2aRequest::List)
        }
        "send" => {
            let to = to.ok_or_else(|| "to is required when action is send.".to_string())?;
            let message = message.ok_or_else(|| "Missing argument: message".to_string())?;
            if message.trim().is_empty() {
                return Err("a2a message must not be empty.".to_string());
            }
            Ok(A2aRequest::Send { to, message })
        }
        other => Err(format!(
            "Invalid a2a action '{other}'; expected one of: list, send."
        )),
    }
}

fn optional_string_array(args: &Map<String, Value>, key: &str) -> Result<Vec<String>, String> {
    match args.get(key) {
        None | Some(Value::Null) => Ok(Vec::new()),
        Some(Value::Array(items)) => {
            let mut out = Vec::with_capacity(items.len());
            for item in items {
                let value = item
                    .as_str()
                    .map(str::trim)
                    .filter(|value| !value.is_empty())
                    .ok_or_else(|| {
                        format!("Argument {key} must be an array of non-empty strings.")
                    })?;
                if !out.iter().any(|existing| existing == value) {
                    out.push(value.to_string());
                }
            }
            Ok(out)
        }
        Some(_) => Err(format!("Argument {key} must be an array of strings.")),
    }
}

fn zero_or_wait_sec_field(args: &Map<String, Value>, default: u64) -> Result<u64, String> {
    Ok(optional_zero_or_wait_sec_field(args)?.unwrap_or(default))
}

fn optional_zero_or_wait_sec_field(args: &Map<String, Value>) -> Result<Option<u64>, String> {
    match args.get("wait_sec") {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Number(value)) => value
            .as_u64()
            .filter(|value| *value <= MAX_WAIT_SEC)
            .map(Some)
            .ok_or_else(|| {
                format!("Argument wait_sec must be an integer between 0 and {MAX_WAIT_SEC}.")
            }),
        Some(_) => Err(format!(
            "Argument wait_sec must be an integer between 0 and {MAX_WAIT_SEC}."
        )),
    }
}

fn parse_arguments(value: Option<&Value>) -> Result<Map<String, Value>, String> {
    match value {
        None | Some(Value::Null) => Ok(Map::new()),
        Some(Value::Object(map)) => Ok(map.clone()),
        Some(Value::String(raw)) => serde_json::from_str::<Map<String, Value>>(raw)
            .map_err(|error| format!("Tool arguments are not valid JSON: {error}")),
        Some(_) => {
            Err("Tool arguments must be a JSON object or an encoded JSON object.".to_string())
        }
    }
}

fn reject_unknown_fields(args: &Map<String, Value>, allowed: &[&str]) -> Result<(), String> {
    for key in args.keys() {
        if !allowed.contains(&key.as_str()) {
            return Err(format!("Unknown argument: {key}"));
        }
    }
    Ok(())
}

fn parse_run_task(args: &Map<String, Value>) -> Result<RunTaskArgs, String> {
    reject_unknown_fields(args, &["command", "description", "wait_sec", "detach"])?;
    let command = required_string(args, "command")?;
    if command.trim().is_empty() {
        return Err("run_task command must not be empty.".to_string());
    }
    let description = required_string(args, "description")?;
    let description = description.trim().to_string();
    if description.is_empty() {
        return Err("run_task description must not be empty.".to_string());
    }
    if description.chars().count() > MAX_TASK_SUMMARY_CHARS {
        return Err(format!(
            "run_task description must not exceed {MAX_TASK_SUMMARY_CHARS} characters."
        ));
    }
    let detach = optional_bool(args, "detach")?.unwrap_or(false);
    // `wait_sec: 0` means "return immediately"; it replaces the old
    // `long_task` flag. Both `0` and `detach` lift the 10-minute cap.
    let wait_sec = wait_sec_field_allow_zero(args, DEFAULT_WAIT_SEC)?;
    let background = wait_sec == 0 || detach;
    let timeout_ms = (!background).then_some(DEFAULT_TASK_TIMEOUT_MS);
    Ok(RunTaskArgs {
        command,
        description,
        wait_ms: wait_sec * 1_000,
        timeout_ms,
        detach,
    })
}

fn parse_manage_task(args: &Map<String, Value>) -> Result<ManageTaskArgs, String> {
    reject_unknown_fields(args, &["action", "task_id", "input", "wait_sec"])?;
    let action = required_string(args, "action")?;
    let task_id = optional_string(args, "task_id")?.filter(|id| !id.trim().is_empty());
    let input = optional_string(args, "input")?;
    match action.trim() {
        "list" => {
            if task_id.is_some() {
                return Err("task_id must not be provided when action is list.".to_string());
            }
            if input.as_deref().is_some_and(|value| !value.is_empty()) {
                return Err("input is only valid when action is input.".to_string());
            }
            let _ = optional_wait_sec_field(args)?;
            Ok(ManageTaskArgs::List)
        }
        "check" => {
            let task_id =
                task_id.ok_or_else(|| "task_id is required when action is check.".to_string())?;
            if input.as_deref().is_some_and(|value| !value.is_empty()) {
                return Err("input is only valid when action is input.".to_string());
            }
            let _ = optional_wait_sec_field(args)?;
            Ok(ManageTaskArgs::Check {
                task_id: TerminalId::parse(&task_id)?,
            })
        }
        "input" => {
            let task_id =
                task_id.ok_or_else(|| "task_id is required when action is input.".to_string())?;
            let input = input.ok_or_else(|| "Missing argument: input".to_string())?;
            let wait_sec = wait_sec_field(args, DEFAULT_WAIT_SEC)?;
            Ok(ManageTaskArgs::Input {
                task_id: TerminalId::parse(&task_id)?,
                input,
                wait_ms: wait_sec * 1_000,
            })
        }
        "kill" => {
            let task_id =
                task_id.ok_or_else(|| "task_id is required when action is kill.".to_string())?;
            if input.as_deref().is_some_and(|value| !value.is_empty()) {
                return Err("input is only valid when action is input.".to_string());
            }
            let _ = optional_wait_sec_field(args)?;
            Ok(ManageTaskArgs::Kill {
                task_id: TerminalId::parse(&task_id)?,
            })
        }
        other => Err(format!(
            "Invalid manage_task action '{other}'; expected one of: list, check, input, kill."
        )),
    }
}

fn parse_file_edit(args: &Map<String, Value>) -> Result<FileEditArgs, String> {
    let patch = required_string(args, "patch")?;
    if patch.trim().is_empty() {
        return Err("file_edit patch must not be empty.".to_string());
    }
    Ok(FileEditArgs { patch })
}

fn parse_read_file(args: &Map<String, Value>) -> Result<ReadFileArgs, String> {
    if let Some(raw_files) = args.get("files") {
        reject_unknown_fields(args, &["files"])?;
        let Value::Array(items) = raw_files else {
            return Err("Argument files must be an array.".to_string());
        };
        if items.is_empty() {
            return Err("read_file files must contain at least one file.".to_string());
        }
        if items.len() > MAX_READ_FILE_BATCH {
            return Err(format!(
                "read_file accepts at most {MAX_READ_FILE_BATCH} files per call."
            ));
        }
        let mut files = Vec::with_capacity(items.len());
        for item in items {
            match item {
                Value::Object(entry) => files.push(parse_read_file_entry(entry)?),
                Value::String(path) => {
                    if path.trim().is_empty() {
                        return Err("read_file path must not be empty.".to_string());
                    }
                    files.push(ReadFileEntry {
                        path: PathBuf::from(path),
                        cursor: 1,
                        line_count: DEFAULT_READ_FILE_LINES,
                        offset: 0,
                    });
                }
                _ => {
                    return Err("Each read_file entry must be an object with a path.".to_string());
                }
            }
        }
        return Ok(ReadFileArgs { files });
    }
    if args.contains_key("path") {
        return Ok(ReadFileArgs {
            files: vec![parse_read_file_entry(args)?],
        });
    }
    Err("Missing argument: files".to_string())
}

fn parse_read_file_entry(args: &Map<String, Value>) -> Result<ReadFileEntry, String> {
    reject_unknown_fields(args, &["path", "cursor", "line_count", "offset"])?;
    let path = required_string(args, "path")?;
    if path.trim().is_empty() {
        return Err("read_file path must not be empty.".to_string());
    }
    let cursor = match args.get("cursor") {
        None | Some(Value::Null) => 1,
        Some(Value::Number(value)) => value
            .as_u64()
            .and_then(|value| usize::try_from(value).ok())
            .filter(|value| *value > 0)
            .ok_or_else(|| "Argument cursor must be a positive integer.".to_string())?,
        Some(_) => return Err("Argument cursor must be a positive integer.".to_string()),
    };
    let line_count = match args.get("line_count") {
        None | Some(Value::Null) => DEFAULT_READ_FILE_LINES,
        Some(Value::Number(value)) => value
            .as_u64()
            .and_then(|value| usize::try_from(value).ok())
            .filter(|value| (1..=MAX_READ_FILE_LINES).contains(value))
            .ok_or_else(|| {
                format!(
                    "Argument line_count must be an integer between 1 and {MAX_READ_FILE_LINES}."
                )
            })?,
        Some(_) => {
            return Err(format!(
                "Argument line_count must be an integer between 1 and {MAX_READ_FILE_LINES}."
            ));
        }
    };
    let offset = match args.get("offset") {
        None | Some(Value::Null) => 0,
        Some(Value::Number(value)) => value
            .as_u64()
            .and_then(|value| usize::try_from(value).ok())
            .ok_or_else(|| "Argument offset must be a non-negative integer.".to_string())?,
        Some(_) => return Err("Argument offset must be a non-negative integer.".to_string()),
    };
    Ok(ReadFileEntry {
        path: PathBuf::from(path),
        cursor,
        line_count,
        offset,
    })
}

fn required_string(args: &Map<String, Value>, key: &str) -> Result<String, String> {
    optional_string(args, key)?.ok_or_else(|| format!("Missing argument: {key}"))
}

fn optional_string(args: &Map<String, Value>, key: &str) -> Result<Option<String>, String> {
    match args.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(value)) => Ok(Some(value.clone())),
        Some(_) => Err(format!("Argument {key} must be a string.")),
    }
}

fn optional_bool(args: &Map<String, Value>, key: &str) -> Result<Option<bool>, String> {
    match args.get(key) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Bool(value)) => Ok(Some(*value)),
        Some(_) => Err(format!("Argument {key} must be a boolean.")),
    }
}

fn wait_sec_field(args: &Map<String, Value>, default: u64) -> Result<u64, String> {
    Ok(optional_wait_sec_field(args)?.unwrap_or(default))
}

fn wait_sec_field_allow_zero(args: &Map<String, Value>, default: u64) -> Result<u64, String> {
    match args.get("wait_sec") {
        None | Some(Value::Null) => Ok(default),
        Some(Value::Number(value)) => value
            .as_u64()
            .filter(|value| *value <= MAX_WAIT_SEC)
            .ok_or_else(|| {
                format!("Argument wait_sec must be an integer between 0 and {MAX_WAIT_SEC}.")
            }),
        Some(_) => Err(format!(
            "Argument wait_sec must be an integer between 0 and {MAX_WAIT_SEC}."
        )),
    }
}

fn optional_wait_sec_field(args: &Map<String, Value>) -> Result<Option<u64>, String> {
    match args.get("wait_sec") {
        None | Some(Value::Null) => Ok(None),
        Some(Value::Number(value)) => value
            .as_u64()
            .filter(|value| (1..=MAX_WAIT_SEC).contains(value))
            .map(Some)
            .ok_or_else(|| {
                format!("Argument wait_sec must be an integer between 1 and {MAX_WAIT_SEC}.")
            }),
        Some(_) => Err(format!(
            "Argument wait_sec must be an integer between 1 and {MAX_WAIT_SEC}."
        )),
    }
}

fn string_field<'a>(object: &'a Map<String, Value>, keys: &[&str]) -> Option<&'a str> {
    keys.iter()
        .find_map(|key| object.get(*key).and_then(Value::as_str))
}

fn parse_error(id: &str, name: &str, message: impl Into<String>) -> ToolCallParseError {
    ToolCallParseError {
        id: id.to_string(),
        name: name.to_string(),
        message: message.into(),
    }
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn rest_accepts_up_to_twelve_hours_without_extending_task_waits() {
        let parse = |name: &str, arguments: Value| {
            ParsedToolCall::parse(json!({"id":"r","name":name,"arguments":arguments}))
        };
        for (name, input, ms) in [
            ("rest", json!({}), 60_000),
            ("rest", json!({"seconds":1}), 1000),
            ("rest", json!({"seconds":43200}), 43_200_000),
            ("wait", json!({"seconds":650}), 650_000),
        ] {
            let call = parse(name, input).unwrap().call;
            assert_eq!(call.name(), "rest");
            assert!(matches!(call, ToolCall::Wait(req) if req.timeout_ms == ms));
        }
        for seconds in [json!(0), json!(-1), json!(1.25), json!(43201), json!("1")] {
            assert!(parse("rest", json!({"seconds":seconds})).is_err());
        }
        assert!(
            parse(
                "run_task",
                json!({"command":"echo 1", "description":"echo","wait_sec":601})
            )
            .is_err()
        );
        assert!(parse("run_subagent", json!({"prompt":"test","wait_sec":601})).is_err());
    }

    #[test]
    fn accepts_string_and_object_arguments_for_run_task() {
        for arguments in [
            json!({"command":"rg foo", "description":"Search foo"}),
            json!(r#"{"command":"rg foo", "description":"Search foo"}"#),
        ] {
            let parsed = ParsedToolCall::parse(json!({
                "id": "call-1",
                "name": "run_task",
                "arguments": arguments,
            }))
            .unwrap();
            assert_eq!(
                parsed.call,
                ToolCall::RunTask(RunTaskArgs {
                    command: "rg foo".to_string(),
                    description: "Search foo".to_string(),
                    wait_ms: 60_000,
                    timeout_ms: Some(600_000),
                    detach: false,
                })
            );
        }
    }

    #[test]
    fn wait_zero_disables_timeout_and_detach_is_independent() {
        let parsed = ParsedToolCall::parse(json!({
            "id": "call-1",
            "name": "run_task",
            "arguments": {"command": "npm run dev", "description": "Start dev server", "wait_sec": 0},
        }))
        .unwrap();
        assert_eq!(
            parsed.call,
            ToolCall::RunTask(RunTaskArgs {
                command: "npm run dev".to_string(),
                description: "Start dev server".to_string(),
                wait_ms: 0,
                timeout_ms: None,
                detach: false,
            })
        );

        let explicit = ParsedToolCall::parse(json!({
            "id": "call-2",
            "name": "run_task",
            "arguments": {"command": "npm run dev", "description": "Start dev server", "wait_sec": 10},
        }))
        .unwrap();
        assert!(matches!(
            explicit.call,
            ToolCall::RunTask(RunTaskArgs {
                wait_ms: 10_000,
                timeout_ms: Some(_),
                detach: false,
                ..
            })
        ));

        let detached = ParsedToolCall::parse(json!({
            "id": "call-3",
            "name": "run_task",
            "arguments": {"command": "python -m http.server 8080", "description": "Serve", "detach": true},
        }))
        .unwrap();
        assert!(matches!(
            detached.call,
            ToolCall::RunTask(RunTaskArgs {
                timeout_ms: None,
                detach: true,
                ..
            })
        ));
    }

    #[test]
    fn run_task_requires_command_and_description_and_rejects_cwd() {
        let missing_description = ParsedToolCall::parse(json!({
            "id": "call-1",
            "name": "run_task",
            "arguments": {"command": "echo hi"},
        }))
        .unwrap_err();
        assert!(
            missing_description
                .message
                .contains("Missing argument: description")
        );

        let unknown_cwd = ParsedToolCall::parse(json!({
            "id": "call-2",
            "name": "run_task",
            "arguments": {"command": "echo hi", "description": "Echo", "cwd": "/tmp"},
        }))
        .unwrap_err();
        assert!(unknown_cwd.message.contains("Unknown argument: cwd"));

        let legacy_cmd = ParsedToolCall::parse(json!({
            "id": "call-3",
            "name": "run_task",
            "arguments": {"cmd": "echo hi", "description": "Echo"},
        }))
        .unwrap_err();
        assert!(legacy_cmd.message.contains("Unknown argument: cmd"));

        let legacy_summary = ParsedToolCall::parse(json!({
            "id": "call-4",
            "name": "run_task",
            "arguments": {"command": "echo hi", "summary": "Echo"},
        }))
        .unwrap_err();
        assert!(legacy_summary.message.contains("Unknown argument: summary"));
    }

    #[test]
    fn manage_task_parses_list_check_input_and_kill_including_endpoint_defaults() {
        let list = ParsedToolCall::parse(json!({
            "id": "m-1",
            "name": "manage_task",
            "arguments": {"action": "list", "task_id": "", "input": "", "wait_sec": 60},
        }))
        .unwrap();
        assert_eq!(list.call, ToolCall::ManageTask(ManageTaskArgs::List));

        let check = ParsedToolCall::parse(json!({
            "id": "m-2",
            "name": "manage_task",
            "arguments": {"action": "check", "task_id": "task-1"},
        }))
        .unwrap();
        assert_eq!(
            check.call,
            ToolCall::ManageTask(ManageTaskArgs::Check {
                task_id: TerminalId::parse("task-1").unwrap(),
            })
        );

        let input = ParsedToolCall::parse(json!({
            "id": "m-3",
            "name": "manage_task",
            "arguments": {"action": "input", "task_id": "task-1", "input": "y", "wait_sec": 15},
        }))
        .unwrap();
        assert_eq!(
            input.call,
            ToolCall::ManageTask(ManageTaskArgs::Input {
                task_id: TerminalId::parse("task-1").unwrap(),
                input: "y".to_string(),
                wait_ms: 15_000,
            })
        );

        let empty_enter = ParsedToolCall::parse(json!({
            "id": "m-3b",
            "name": "manage_task",
            "arguments": {"action": "input", "task_id": "task-1", "input": ""},
        }))
        .unwrap();
        assert_eq!(
            empty_enter.call,
            ToolCall::ManageTask(ManageTaskArgs::Input {
                task_id: TerminalId::parse("task-1").unwrap(),
                input: String::new(),
                wait_ms: 60_000,
            })
        );

        let kill = ParsedToolCall::parse(json!({
            "id": "m-4",
            "name": "manage_task",
            "arguments": {"action": "kill", "task_id": "task-1"},
        }))
        .unwrap();
        assert_eq!(
            kill.call,
            ToolCall::ManageTask(ManageTaskArgs::Kill {
                task_id: TerminalId::parse("task-1").unwrap(),
            })
        );
    }

    #[test]
    fn manage_task_validates_action_specific_fields() {
        let list_with_id = ParsedToolCall::parse(json!({
            "id": "m-1",
            "name": "manage_task",
            "arguments": {"action": "list", "task_id": "task-1"},
        }))
        .unwrap_err();
        assert!(
            list_with_id
                .message
                .contains("task_id must not be provided")
        );

        let check_without_id = ParsedToolCall::parse(json!({
            "id": "m-2",
            "name": "manage_task",
            "arguments": {"action": "check"},
        }))
        .unwrap_err();
        assert!(check_without_id.message.contains("task_id is required"));

        let check_with_input = ParsedToolCall::parse(json!({
            "id": "m-3",
            "name": "manage_task",
            "arguments": {"action": "check", "task_id": "task-1", "input": "ls"},
        }))
        .unwrap_err();
        assert!(
            check_with_input
                .message
                .contains("only valid when action is input")
        );

        let input_missing = ParsedToolCall::parse(json!({
            "id": "m-4",
            "name": "manage_task",
            "arguments": {"action": "input", "task_id": "task-1"},
        }))
        .unwrap_err();
        assert!(input_missing.message.contains("Missing argument: input"));
    }

    #[test]
    fn read_file_accepts_bounded_line_count() {
        let parsed = ParsedToolCall::parse(json!({
            "id": "call-1",
            "name": "read_file",
            "arguments": {"files": [{"path":"src/main.rs", "cursor":20, "line_count":40}]},
        }))
        .unwrap();
        assert_eq!(
            parsed.call,
            ToolCall::ReadFile(ReadFileArgs {
                files: vec![ReadFileEntry {
                    path: PathBuf::from("src/main.rs"),
                    cursor: 20,
                    line_count: 40,
                    offset: 0,
                }],
            })
        );

        let error = ParsedToolCall::parse(json!({
            "id": "call-2",
            "name": "read_file",
            "arguments": {"files": [{"path":"src/main.rs", "line_count":501}]},
        }))
        .unwrap_err();
        assert!(error.message.contains("between 1 and 500"));
    }

    #[test]
    fn read_file_accepts_multiple_files_string_shorthand_and_legacy_single_path() {
        let batch = ParsedToolCall::parse(json!({
            "id": "call-batch",
            "name": "read_file",
            "arguments": {
                "files": [
                    {"path": "src/a.rs"},
                    {"path": "src/b.rs", "cursor": 120, "line_count": 80, "offset": 4},
                    "assets/shot.png"
                ]
            },
        }))
        .unwrap();
        assert_eq!(
            batch.call,
            ToolCall::ReadFile(ReadFileArgs {
                files: vec![
                    ReadFileEntry {
                        path: PathBuf::from("src/a.rs"),
                        cursor: 1,
                        line_count: DEFAULT_READ_FILE_LINES,
                        offset: 0,
                    },
                    ReadFileEntry {
                        path: PathBuf::from("src/b.rs"),
                        cursor: 120,
                        line_count: 80,
                        offset: 4,
                    },
                    ReadFileEntry {
                        path: PathBuf::from("assets/shot.png"),
                        cursor: 1,
                        line_count: DEFAULT_READ_FILE_LINES,
                        offset: 0,
                    },
                ],
            })
        );

        let legacy = ParsedToolCall::parse(json!({
            "id": "call-legacy",
            "name": "read_file",
            "arguments": {"path": "src/legacy.rs", "cursor": 5, "line_count": 10},
        }))
        .unwrap();
        assert_eq!(
            legacy.call,
            ToolCall::ReadFile(ReadFileArgs {
                files: vec![ReadFileEntry {
                    path: PathBuf::from("src/legacy.rs"),
                    cursor: 5,
                    line_count: 10,
                    offset: 0,
                }],
            })
        );

        let empty = ParsedToolCall::parse(json!({
            "id": "call-empty",
            "name": "read_file",
            "arguments": {"files": []},
        }))
        .unwrap_err();
        assert!(empty.message.contains("at least one file"));

        let mixed = ParsedToolCall::parse(json!({
            "id": "call-mixed",
            "name": "read_file",
            "arguments": {"files": [{"path": "a.rs"}], "path": "b.rs"},
        }))
        .unwrap_err();
        assert!(mixed.message.contains("Unknown argument: path"));

        let too_many = ParsedToolCall::parse(json!({
            "id": "call-many",
            "name": "read_file",
            "arguments": {
                "files": (0..=MAX_READ_FILE_BATCH).map(|i| json!({"path": format!("f{i}.rs")})).collect::<Vec<_>>()
            },
        }))
        .unwrap_err();
        assert!(too_many.message.contains("at most 16 files"));
    }

    #[test]
    fn todo_get_requires_empty_entries() {
        let parsed = ParsedToolCall::parse(json!({
            "id":"todo-get",
            "name":"todo",
            "arguments":{"action":"get", "entries":[]}
        }))
        .unwrap();
        assert!(matches!(
            parsed.call,
            ToolCall::Todo(TodoRequest {
                action: crate::todo::TodoAction::Get,
                ref entries,
            }) if entries.is_empty()
        ));

        let error = ParsedToolCall::parse(json!({
            "id":"todo-get",
            "name":"todo",
            "arguments":{"action":"get", "entries":[{
                "content":"no", "priority":"low", "status":"pending"
            }]}
        }))
        .unwrap_err();
        assert!(error.message.contains("empty entries"));
    }

    #[test]
    fn read_file_accepts_a_unicode_character_offset() {
        let parsed = ParsedToolCall::parse(json!({
            "id": "call-offset",
            "name": "read_file",
            "arguments": {"files": [{"path":"big.html", "cursor":8, "line_count":3, "offset":12000}]},
        }))
        .unwrap();
        assert_eq!(
            parsed.call,
            ToolCall::ReadFile(ReadFileArgs {
                files: vec![ReadFileEntry {
                    path: PathBuf::from("big.html"),
                    cursor: 8,
                    line_count: 3,
                    offset: 12000,
                }],
            })
        );
    }

    #[test]
    fn a2a_accepts_list_and_send_and_rejects_reply() {
        let list = ParsedToolCall::parse(json!({
            "id": "a2a-1",
            "name": "a2a",
            "arguments": {"action": "list"},
        }))
        .unwrap();
        assert_eq!(list.call, ToolCall::A2a(A2aRequest::List));

        let send = ParsedToolCall::parse(json!({
            "id": "a2a-2",
            "name": "a2a",
            "arguments": {"action": "send", "to": "sess-peer", "message": "hello"},
        }))
        .unwrap();
        assert_eq!(
            send.call,
            ToolCall::A2a(A2aRequest::Send {
                to: "sess-peer".to_string(),
                message: "hello".to_string(),
            })
        );

        let reply_err = ParsedToolCall::parse(json!({
            "id": "a2a-3",
            "name": "a2a",
            "arguments": {"action": "reply", "to": "sess-peer", "message": "hi"},
        }))
        .unwrap_err();
        assert!(reply_err.message.contains("expected one of: list, send"));

        let round_err = ParsedToolCall::parse(json!({
            "id": "a2a-4",
            "name": "a2a",
            "arguments": {"action": "send", "to": "sess-peer", "round_id": "r-1", "message": "hi"},
        }))
        .unwrap_err();
        assert!(round_err.message.contains("Unknown argument"));
    }

    #[test]
    fn run_subagent_accepts_batch_agents_wait_mode_and_legacy_single_prompt() {
        let batch = ParsedToolCall::parse(json!({
            "id": "sub-batch",
            "name": "run_subagent",
            "arguments": {
                "agents": [
                    {"title": "Backend", "prompt": "check rust", "readonly": true},
                    {"title": "Frontend", "prompt": "check flutter", "fork": true, "model": "deepseek/deepseek-v4"}
                ],
                "wait_sec": 30,
                "wait_mode": "any"
            }
        }))
        .unwrap();
        assert_eq!(
            batch.call,
            ToolCall::RunSubagent(RunSubagentRequest {
                agents: vec![
                    RunSubagentSpec {
                        prompt: "check rust".to_string(),
                        title: Some("Backend".to_string()),
                        readonly: true,
                        fork: false,
                        model: None,
                        reasoning: None,
                    },
                    RunSubagentSpec {
                        prompt: "check flutter".to_string(),
                        title: Some("Frontend".to_string()),
                        readonly: false,
                        fork: true,
                        model: Some("deepseek/deepseek-v4".to_string()),
                        reasoning: None,
                    },
                ],
                wait_ms: 30_000,
                wait_mode: WaitMode::Any,
            })
        );

        let legacy = ParsedToolCall::parse(json!({
            "id": "sub-legacy",
            "name": "run_subagent",
            "arguments": {"prompt": "inspect", "readonly": true, "wait_sec": 0}
        }))
        .unwrap();
        assert_eq!(
            legacy.call,
            ToolCall::RunSubagent(RunSubagentRequest {
                agents: vec![RunSubagentSpec {
                    prompt: "inspect".to_string(),
                    title: None,
                    readonly: true,
                    fork: false,
                    model: None,
                    reasoning: None,
                }],
                wait_ms: 0,
                wait_mode: WaitMode::All,
            })
        );

        let empty = ParsedToolCall::parse(json!({
            "id": "sub-empty",
            "name": "run_subagent",
            "arguments": {"agents": []}
        }))
        .unwrap_err();
        assert!(empty.message.contains("at least one subagent"));

        let too_many = ParsedToolCall::parse(json!({
            "id": "sub-many",
            "name": "run_subagent",
            "arguments": {
                "agents": (0..=MAX_RUN_SUBAGENT_BATCH)
                    .map(|i| json!({"prompt": format!("task {i}")}))
                    .collect::<Vec<_>>()
            }
        }))
        .unwrap_err();
        assert!(too_many.message.contains("at most 8 subagents"));

        let bad_mode = ParsedToolCall::parse(json!({
            "id": "sub-mode",
            "name": "run_subagent",
            "arguments": {"agents": [{"prompt": "hi"}], "wait_mode": "first"}
        }))
        .unwrap_err();
        assert!(bad_mode.message.contains("expected 'all' or 'any'"));
    }
}
