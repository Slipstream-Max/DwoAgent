# dwo-tools

Provider-neutral tool execution used by `dwo-agent-service`. Each loaded
session owns a `ToolManager`, while policy and file-edit coordination are
shared by the service.

## Ownership

```text
SessionService
|- Arc<ToolPolicyEngine>
|- Arc<FileEditManager>     shared by every session; FIFO mutation lock
`- SessionHandle
   `- ToolManager           one per loaded session
      |- TerminalManager    one registry per session
      |- Arc<FileEditManager>
      `- Arc<ToolPolicyEngine>
```

The root model sees `run_task`, `manage_task`, `read_file`, `file_edit`, `rest`,
`todo`, `genui_page`, `run_subagent`, `manage_subagent`, and `a2a`. `read_file` pages UTF-8 text at 500 lines and injects supported
image content only when the selected model accepts image input.

The `rest` tool waits for 1 to 43,200 seconds (default 60) and returns a
`wake_reason` and UTC `current_time`. The agent service handles early wakeups
for messages and background work. The parser also accepts the old `wait`
name. The separate `wait_sec` parameters on task and subagent calls retain
their 600-second maximum.

## Call path

```text
raw calls
  -> ParsedToolCall::parse
  -> ToolManager::execute_batch
  -> ToolPolicyEngine::authorize(intent, SessionMode) (exactly once)
  -> optional confirmation callback
  -> TerminalManager | shared FileEditManager
  -> ordered ToolResult list
```

Task calls in one batch execute concurrently. A batch may contain at most one
`file_edit`; multiple file-edit calls are rejected without applying any of them.
One patch may still contain operations for multiple files. The shared
`FileEditManager` mutex serializes accepted edits across sessions. Results
retain input order. Invalid arguments and unknown names return per-call errors
and do not abort the batch.

## Task execution (`run_task` & `manage_task`)

- `run_task`: starts a new interactive PTY in the session workspace (`command`
  and `description` required, optional `wait_sec` defaulting to 60s; `wait_sec=0`
  returns immediately and disables the default 10-minute total runtime limit;
  optional `detach=true` starts the command in its own session without a PTY so
  it survives client shutdown; its output is appended to
  `<profile>/runtime/attachments/detached/<task_id>.log`, which callers read
  directly; `check` only reports the path).
- `manage_task`: explicit `action` enum:
  - `list`: active and recently finished tasks (`task_id`, `summary`, `status`,
    `exit_code`, `long_task`).
  - `check`: non-blocking instant snapshot of `status`, `exit_code`, and unread
    incremental `output`.
  - `input`: writes a line to `task_id` stdin (appending Enter automatically if
    absent) and waits up to `wait_sec` (default 60s).
  - `kill`: terminates the process tree and drains trailing output.

Each task retains at most 1 MiB of completed output plus a bounded current line
(16 Ki characters). Model results retain the head and tail with an omission
marker and are capped at 20,000 UTF-8 bytes.

## Policy

Global command deny rules take precedence. `full_access` otherwise allows task
and file operations. `confirm` automatically allows `manage_task` `list`,
`check`, and `kill`, plus configured or simple read-only `run_task` / `input`
commands, and confirms everything else (`run_task`, `manage_task(input)`, and
`file_edit`).
