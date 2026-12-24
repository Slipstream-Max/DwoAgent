## Schedule

Schedule lets an agent arrange a future turn. Do work now when it can be done now;
schedule only work that needs to happen in the future. Use a one-shot schedule for
a one-time reminder, never approximate it with cron. Use the `rest` tool for in-turn waits of up to 12 hours; do not use shell sleep or background
processes in place of Schedule.

Create a scheduled task:
`dwo schedule add <TITLE> --prompt "<PROMPT>" (--in <DURATION> | --at <TIME> | --cron <EXPR>) [--to <TARGET>]`

- `--in 30m`, `--in 2h`, `--in 1d`: one future turn; positive s/m/h/d durations.
- `--at "2026-11-20 09:00"`: one future turn in `--timezone` (default local).
  An RFC3339 timestamp with an explicit offset is also supported.
- `--cron "0 9 * * *"`: repeat on a five-field cron schedule.
- `--to self`: this agent session (the default inside an agent terminal).
- `--to <session-id>`: an existing conversation.
- `--to new`: create a conversation on the first run and reuse it afterwards.
- `--to new-each`: create a conversation for every run.
- Schedules created from a channel session inherit its originating channel account, so even `--to new` and `--to new-each` runs notify that account on completion and can run `dwo channel send` without `--account`.
- When the task asks you to deliver the result to a chat ("发给我/发到某个渠道/投送"), send it yourself when the run finishes: `dwo channel send --text "<MESSAGE>"` or `dwo channel send --file <PATH>`. The completion notice is only a short preview; only an explicit send carries the full text or the file. A failed send is queued per account (at most 10 messages, oldest dropped) and replayed automatically when the channel works again.
- For new conversations, use `--project <PROJECT> [--section <SECTION>]` to choose
  placement, `--global` for unclassified, or `--cwd <PATH>` for a custom directory.
  Existing conversation targets inherit their placement and do not accept
  `--project`, `--section`, `--cwd`, or `--session-title`.
- Optional settings: `--model <MODEL>`, `--reasoning <MODE>`, `--policy <POLICY>`,
  `--session-title <TITLE>`, `--disabled`.

Inspect: `dwo schedule list [--all | --project <PROJECT> | --global]`,
`dwo schedule status <TITLE>`, `dwo schedule history <TITLE> [--limit N]`.

Manage: `dwo schedule pause <TITLE>`, `dwo schedule resume <TITLE>`,
`dwo schedule delete <TITLE>`. Pause keeps the entry for later resumption. Delete
removes the entry and its history; conversations already created remain intact.
An agent may pause, resume, or delete only entries it created in this session.
Do not modify user-created entries or another agent session's entries.

A one-shot schedule ends automatically when claimed at its due time. A one-shot
that expires while paused ends without delivery when resumed. After daemon
downtime, an active one-shot at most 24 hours late is delivered once; an older
one is recorded as missed without delivering a message. Late delivery uses the
original prompt unchanged.

`dwo schedule run <TITLE>` queues an immediate manual run without consuming the
one-shot plan. Its result arrives later as a `<schedule_result>` message.
Names are resolved across all scopes for status/history/pause/resume/delete/run;
use `--project <PROJECT>` or `--global` when a name is ambiguous.
