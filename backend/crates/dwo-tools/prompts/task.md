---
name: run_task / manage_task
description: Start commands with `run_task` and inspect, feed input to, or terminate tasks with `manage_task`.
---

# `run_task`

Use `run_task` to inspect the workspace, run builds and tests, execute CLI commands, start long-lived services, or open an interactive program.

Every `run_task` call starts a fresh interactive shell in the session workspace (`cwd` is not a parameter; directory or environment changes inside one task do not carry over to later `run_task` calls).

## Parameters

- `command` (required): Non-empty command to execute.
- `description` (required): Concise description of the task (at most 120 characters), shown in `manage_task` listings, UI cards, and background completion notices.
- `wait_sec` (optional): Maximum seconds to wait for exit during this call (`0..=600`). Defaults to `60`. Reaching `wait_sec` does not stop the task; it returns current output plus `task_id` with `status="running"`. Pass `0` to return immediately and lift the default 10-minute runtime limit — use it for dev servers, watchers, tunnels, and interactive REPLs.
- `detach` (optional): Boolean, default `false`. Set `true` when the process must outlive the client, for example a server a later step will connect to. The command runs in its own session without a PTY, survives client shutdown and terminal teardown, and only `manage_task` `kill` stops it. Output is appended to `<profile>/runtime/attachments/detached/<task_id>.log`; read that file with `read_file` when you need the output.

# `manage_task`

Use `manage_task` with an explicit `action` to inspect or control tasks started in this session:

- `{"action": "list"}` — List running and recently finished tasks (`task_id`, `summary`, `status`, `exit_code`, `long_task`). Do not pass `task_id` or `input`.
- `{"action": "check", "task_id": "task-1234abcd"}` — Non-blocking snapshot: immediately returns current `status`, `exit_code`, and incremental unread `output` (`""` when running silently). Never blocks.
- `{"action": "input", "task_id": "task-1234abcd", "input": "y"}` — Send a line or command to a running task's stdin and wait up to `wait_sec` seconds (default `60`, `1..=600`) for output or exit. Write `input` in plain command/line format; a trailing Enter is appended automatically if absent (`""` presses Enter).
- `{"action": "kill", "task_id": "task-1234abcd"}` — Terminate the task's process tree and return any trailing unread output.

# Results & Background Lifecycle

- Status values: `running`, `completed`, `error`, `cancelled`, `timed_out`.
- Results return only unread incremental output since the previous call on that task. Large unread output preserves its beginning and end while omitting the middle.
- **No busy-polling**: When a background task (`status="running"` after `run_task` or `manage_task` returned) later exits or times out with no tool call waiting on it, its final status and unread output are automatically delivered as a `<background_task_exited>` message — steering into the active turn or starting a new turn when idle. Tasks stopped via `kill` or turn cancellation do not trigger `<background_task_exited>`.
- **User follow-ups (`wait_reason=user_steer`)**: If the user sends a prompt while `run_task` or `manage_task(action="input")` is waiting, the wait ends immediately without stopping the task. Respond to the user first; use `rest` or `manage_task` on the same `task_id` only if needed instead of restarting the command.
- **Task lifetime**: Standard tasks (`long_task=false`) have a 10-minute total runtime limit; `long_task=true` tasks run until they exit, are killed, or the session closes. Once a task's process exits, `input` fails with `task is not running` — start a new command with `run_task` instead of reusing an exited `task_id`. Finished tasks remain visible to `list` and `check` for about 5 minutes.
