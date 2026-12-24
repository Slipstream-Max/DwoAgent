# `rest`

`rest` pauses the current turn for a timer or until background tasks settle. Set `seconds` from 1 to 43200 (12 hours, default 60). The result includes the wake time in `current_time`. Avoid shell sleeps and polling loops.

- Timer: `{"seconds": 10}`
- First to settle: `{"tasks": ["task-1", "task-2"], "mode": "any", "seconds": 120}`
- Barrier for all: `{"tasks": ["task-1", "task-2"], "mode": "all", "seconds": 300}`

## Notice

- `mode="all"` waits until every listed task finishes, or returns early on task failure, unlisted background task exit, `seconds` timeout, or a user message.
- Returns `wake_reason` (`settled`, `user_steer`, `background_task_exited`, `timeout`) and settled outputs.
- Underlying tasks keep running on `timeout` or `user_steer`.
