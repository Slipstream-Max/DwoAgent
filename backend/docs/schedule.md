# Schedule（规划任务）

Schedule 用来安排未来的 Agent 回合。它保存一条提示词、一个时间规则、一个执行目标和运行状态；到点后由 daemon 投递原始提示词，并把结果写入运行历史。

规划任务有四个用户需要理解的字段：

- **name**：同一 scope 内唯一的任务标题。
- **prompt**：到点时投递给目标会话的消息。
- **when**：`once` 一次性时间，或带时区的五段 cron 周期。
- **target**：当前会话、已有会话、首次新建后复用，或每次新建。

新会话还可以指定 project、section 和 cwd；固定已有会话沿用该会话自己的落点。

一次性提醒应使用 `--in` 或 `--at`。周期工作才使用 `--cron`，不要用 cron 模拟一次性提醒。

## 状态与运行记录

条目状态是 `active`、`paused`、`blocked` 或 `ended`。

```text
active  --pause--> paused
paused  --resume（时间仍在未来）--> active
paused  --resume（一次性已过点）--> ended(expired)
active  --到点--> ended(fired)      # 一次性
active  --到点--> active             # 周期，推进到下一次
active  --目标会话失效--> blocked
active|paused|blocked --delete--> 删除条目与历史
```

一次性条目只消费一次。daemon 重启后，最多迟到 24 小时的一次性条目会补发一次，并将运行记录标记为 `late`；投递内容仍是原始 `prompt`。迟到超过 24 小时的条目记为 `missed`，不投递任何消息。周期条目错过时直接计算下一次，不补发。

暂停中的一次性条目恢复时，如果时间已经过去，会结束为 `expired`，写一条 `skipped` 记录，不投递消息。手动 `run` 始终产生 `scheduled: false` 的运行记录，也不会消费一次性计划。

运行记录的状态包括 `queued`、`running`、`completed`、`failed`、`cancelled`、`skipped` 和 `missed`。`dueAt`、`firedAt`、`late` 和 `finishReason` 用来解释迟到、未触发和过期，不会改变 prompt。

固定目标会话不存在或已经归档时，条目进入 `blocked`，该次运行记为 `skipped`。`new` 会在第一次触发时创建并保存会话；如果已绑定的会话后来归档，Schedule 会自愈并创建新的会话。`new-each` 每次都创建新的会话。

## 目标与落点

CLI 的 `--to` 取值如下：

| 值 | 行为 |
| --- | --- |
| `self` | 当前 Agent 会话；只在 Agent 会话中可用 |
| `<SESSION-ID>` | 复用指定的已有会话 |
| `new` | 第一次触发新建，后续触发复用 |
| `new-each` | 每次触发都新建 |

省略 `--to` 时，Agent 会话默认使用 `self`；外部 Shell 必须显式指定目标。固定已有会话不能同时指定 `--project`、`--section`、`--cwd` 或 `--session-title`。这些落点参数只适用于 `new` 和 `new-each`。

Project scope 与 global scope 都存放在 `database/dwo.sqlite3`。不读取旧 YAML，也不保留旧结构或接口。SQLite schema 一次性迁移时，旧条目统一记为 `creator: user`。

## 权限

用户可以管理所有规划任务。Agent 只能 `pause`、`resume` 或 `delete` 自己创建的条目；创建者必须是 `agent`，且 `sourceSessionId` 必须等于当前 Agent 会话。Agent 不能修改用户创建的条目，也不能用 `update` 改变任何条目。

`run` 不受创建者限制：Agent 可以手动触发任意条目，包括用户创建的。手动运行只记一条 `scheduled: false` 的运行，
不改变条目状态，也不消耗一次性计划。

`delete` 会删除条目和运行历史，但已经创建的目标会话不会被删除。`pause`、`resume` 和 `delete` 是三个独立操作；`delete --all` 会先检查全部选中条目的权限，任意一条无权操作时整批失败。

## CLI

```text
dwo schedule add <TITLE> --prompt <TEXT>
    (--in <DURATION> | --at <TIME> | --cron <EXPR>)
    [--to self|<SESSION-ID>|new|new-each]
    [--project <name|id>] [--section <name|id>] [--cwd <PATH>]
    [--timezone <TZ>] [--model <M>] [--reasoning <R>] [--policy <P>]
    [--session-title <TITLE>] [--disabled] [--json]

dwo schedule list [--all | --project <name|id> | --global] [--json]
dwo schedule status <TITLE> [--project ... | --global] [--json]
dwo schedule history <TITLE> [--limit N] [--project ... | --global] [--json]
dwo schedule pause <TITLE|--all> [...]
dwo schedule resume <TITLE|--all> [...]
dwo schedule delete <TITLE|--all> [--yes] [...]
dwo schedule run <TITLE> [...]
```

`--in` 接受正数的 `s`、`m`、`h`、`d`；`--at` 接受 RFC3339 或不带偏移的日期时间，不带偏移时按 `--timezone` 解释；`--cron` 是五段表达式。三者必须且只能提供一个，解析后已经过去的一次性时间会被拒绝。

## RPC 与事件

管理 RPC 为 `schedule.list`、`schedule.get`、`schedule.add`、`schedule.set`、`schedule.del`、`schedule.run` 和 `schedule.run.list`（暂停/恢复统一走 `schedule.set` 设置 `status`）。请求使用 `camelCase` 字段（`projectId`、`global`、`callerSessionId`、`entry`）。

Host 发布 `schedule.changed`（新增、修改、暂停、恢复、删除和定时状态变化）和 `schedule.run_recorded`（排队、执行及结束状态变化）事件。客户端重连后应先读取 `dwo.capabilities`，再通过 `event.subscribe` 补齐变化，必要时重新读取 Schedule 列表。

周期任务自动触发并开始执行时，客户端从实时的 `schedule.run_recorded` 事件读取 `scheduled: true`、`recurring: true` 和 `status: "running"`，按 `runId` 发送一次系统通知。点击通知可打开 `sessionId` 对应的会话。排队、手动触发、一次性计划和断线补发的事件均不触发这条启动提醒，执行结束沿用会话通知。

点击“立即运行”后，客户端按 `schedule.run` 返回的 `runId` 跟踪这次执行。排队和执行中均不提示完成。进入最终状态后，从这次运行的 `response` 或 `error` 获取结果摘要或失败原因。若任务产生了会话回合，`schedule.run_recorded` 和完成或失败的 `session.notified` 事件会携带相同的 `turnId`，客户端可用它合并重复提醒。

## 数据库与迁移

新表是 `schedule_scopes`、`schedule_entries` 和 `schedule_runs`。`run_count`、`bound_session_id` 和条目状态都在 entry 中持久化，不再使用独立的 state 表。迁移前最多创建一次 `database/dwo.sqlite3.pre-schedule.bak`，旧 schema 的 scope、job、state 和 run 在单事务中转换。

旧 CLI `dwo automation` 没有兼容别名；迁移完成后应使用 `dwo schedule`。
