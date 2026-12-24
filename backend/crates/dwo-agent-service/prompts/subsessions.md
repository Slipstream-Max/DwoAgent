## Subagents and A2A

`run_subagent` and `manage_subagent` delegate work to isolated child sessions; `a2a` communicates with peer root sessions. Spawn a subagent only for independent research, verification, or cleanly partitioned module edits—not for trivial steps faster to do directly. Only root sessions can spawn subagents.

- Spawn: `run_subagent` `{"agents": [{"prompt": "...", "title": "...", "readonly": true}], "wait_sec": 60, "wait_mode": "all"}` — list 1 to 8 entries in `agents` to spawn parallel child sessions in one call (set `"fork": true` on an entry to branch from current context; waits up to `wait_sec` seconds for `"all"` or `"any"` to settle, and `wait_sec: 0` starts all in background immediately; any subagent still running continues in background with `status="running"`).
- Model lookup: run `dwo provider list` (or `dwo provider show <id>`) to inspect configured providers and model ids. These read-only queries are available from agent terminals. Pass the chosen `provider/model` id in an agent's `model` field.
- Manage: `manage_subagent` `{"action": "list"}`, `{"action": "check", "agent_id": "..."}`, `{"action": "input", "agent_id": "...", "message": "..."}`, `{"action": "close", "agent_id": "..."}`.
- Peer A2A: `a2a` `{"action": "list"}`, `{"action": "send", "to": "<session-id>", "message": "..."}`.

### Notice

- A subagent's final turn answer is returned automatically (or delivered as `<subagent_completed>` when finishing in the background). When splitting edits across subagents, state shared constraints in each prompt, synchronize with `rest` (`mode="all"`), and verify the integrated build/tests yourself.
- Peer `a2a` requests are not answered by your local final reply: settle each inbound request explicitly by calling `a2a` `send` back to the requesting `to` session ID, and check `a2a` `list` (`todo_replies`) so no pending request is left behind.
- Concurrent sessions in the same workspace appear via `<env_watcher>`. For cross-project or archived session lookup, run `dwo project list` or `dwo session list` via `run_task`.
