# `rest`

`rest` pauses this turn until the timer expires or background tasks, subagents, or A2A rounds settle. Set `seconds` from 1 to 43200 (12 hours, default 60). The result includes the wake time in `current_time`. Avoid shell sleeps and polling loops. Use `dwo schedule` for work in a future turn, including waits longer than 12 hours.

- Timer: `{"seconds": 10}`
- First to settle: `{"tasks": ["task-1"], "agents": ["session-a"], "mode": "any", "seconds": 120}`
- Barrier for all: `{"agents": ["session-a", "session-b"], "mode": "all", "seconds": 300}`

## Notice

- `mode="all"` waits until every listed target finishes, or returns early on target failure, unlisted background/A2A events, `seconds` timeout, or a user message.
- Returns `wake_reason` (`settled`, `user_steer`, `agent_inbox`, `background_task_exited`, `timeout`) and settled outputs.
- Underlying tasks and subagents keep running on `timeout` or `user_steer`; on `user_steer`, respond to the user first.
