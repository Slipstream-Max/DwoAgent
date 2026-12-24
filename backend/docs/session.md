# Session 与子 Agent

Session 默认是持久的 Agent 对话，SQLite repository 持久化模型上下文、完整
transcript、权限设置和终态摘要；当前运行状态只存在于 runtime。`session prompt --once`
创建的 Session 在回合结束后立即删除，其余 Session 持久。Project 只通过自己的
sessionAssignments 记录归属；Session header 不保存 project、section 或规则注入字段。

## SQLite 存储模型

- `events(session, seq)` 是 append-only 的 transcript，运行时只追加，不更新历史事件。
- `sessions.header/context` 是单行可变状态，不再为每次 token/updated_at 变化生成 document 版本。
- `compactions` 每次压缩保存一条不可变记录：`summary`、`covered_from_seq`、`through_seq`、
  `applied_at_seq`。任意事件点的上下文由“最后一个 `applied_at_seq` 不晚于该点的 summary +
  其后的事件”重建。
- `context_entries` 是当前请求的物化缓存，不是事实源；缓存缺失时 repository 会从 transcript
  和 compactions 重建。`load_at(session, seq)` 可在任意 transcript 位置重建 record，供 fork 使用。

## 创建 Session

~~~text
dwo session prompt "检查这个项目的结构" --cwd <path> --title "项目检查"
dwo session prompt "实现登录页" --project <project-id> [--section <section-id>]
~~~

| 选项 | 作用 |
| --- | --- |
| --cwd | 使用指定外部工作目录，不创建 Project assignment |
| --project | 使用 Project root，并记录 Session assignment |
| --section | 选择 Project Section；省略时使用默认 Section |
| --title | Session 标题 |
| --model / --reasoning | 覆盖默认模型和 reasoning |
| --policy | 使用 full_access 或 confirm |

cwd 与 project 不能同时指定。两者都省略时，Host 在 runtime/workspaces/<session-id> 创建
managed workspace。`dwo session prompt`（未带 `--to`）仅用于外部终端创建根 Session；
Agent 内部创建与管理直接子会话一律使用内置 `run_subagent` / `manage_subagent` 工具。

## 继续、Fork 和一次性会话

~~~text
dwo session prompt "补充检查错误处理" --to <session-id>
dwo session prompt "换一种方案验证" --from <session-id> --title "方案 B"
dwo session prompt "只检查 crates/dwo-auth" --policy confirm --once
dwo session fork <session-id> --turn 2
dwo session fork <session-id> --turn-id <turn-id>
~~~

内置 `run_subagent` 创建的子 Session 始终继承父 Session 的 cwd 和 Project assignment；
`fork: true` 复制父会话的 context、transcript、运行配置和 `cache_key_seed` 以复用前缀缓存。
CLI 的 `dwo session fork`（底层调用 `session.add` 带 `fromSessionId`）复制 context、transcript、父子关系和运行配置，也继承来源 Session 的工作目录与归属。
`--to` 和 `--from` 互斥，Fork 来源必须 idle；指定历史分支点的分支调用不要求来源 idle。
外部终端可用 `--to` 向任意已有 Session 发送 Prompt；Agent 会话内部通过 `--to` 进行跨会话 A2A 通信仅允许**根 Session ↔ 根 Session**（子会话不可发起也不可作为 A2A 目标，管理直接子会话一律使用 `run_subagent` / `manage_subagent`）。

由另一个 Session 通过 `session.prompt` 发来的 prompt 会带上 `source: session` 和
`relay`：发送方 id、标题 + `kind: prompt`；子会话结束时自动回传的最终回答使用
`kind: result`。durable event 的 `content` 保持原样，模型上下文在正文前加
`session-id：`，桌面端把来源渲染成气泡上方的胶囊（图标 + 会话标题 + 提问/回答），
不把 id 混进气泡正文；标题超长时省略，点击胶囊跳到来源会话；标题缺失时回退到 id。

在跨会话 A2A 通信中，根会话默认通过内置 `a2a` 工具（`list` / `send` / `reply`）完成对等通信，并通过 `run_subagent` / `manage_subagent` 管理直接子 Agent（`readonly` 只读探索、`fork` 继承 `cache_key_seed` 复用前缀缓存，子会话 `TurnCompleted` 不向人类端推送重复通知）；同工作区有其他根会话启动或结束回合时，`env_watcher` 仅在上升沿/下降沿注入 `ActiveSiblings` 提示，空闲或持续运行期间零噪音。
A2A 回合具备两项收口保护：当旧会话还有待答问卷时，该回合结束不会提前将入站 A2A 回合标记为 `no_reply`（人类回答后新回合会自动重绑未结清回合）；若根会话在无待答问卷的情况下准备结束回合但仍有未回复的已消费入站请求，运行时会触发一次 1-shot Stop-Hook 提醒其调用 `a2a(action="reply")`。
若接收方会话在被联系的回合结束前仍未显式回复，或在等待超时（默认 1 小时，可通过 `DWO_A2A_WAIT_MS` 调整）前仍未回复，
系统向发起方投递 `no_reply` / `wait_expired` 状态时会自动附带该回合最终回答的预览（最多
500 个字符，提示通过 `dwo session watch <id>` 查看全文），避免发起方错过实际执行产出；
已显式停止的会话不会因为后台消息自动唤醒，直到收到人工恢复（`session resume`）。

`dwo session resume <id>` 延续最近一个回合的 ID 和步骤进度，不增加回合数。运行中的会话直接返回当前回合。没有历史和待收消息时会提示没有可恢复的回合。若会话从未执行过但已有暂存的消息，恢复时直接处理这条消息。另一根会话请求恢复时，新的通信回执也指向原回合。

`session.add`（带 `fromSessionId`）默认复制最新已完成 turn；若最新 turn 正在运行，则从最近的已落盘用户 prompt 或无待处理工具调用的最终回答分支（channel `/fork` 同理）。`--turn N` 或 `--turn-id` 只复制到指定已结束 turn 的上下文。
`messageId` 可把分支点细化到单条用户 prompt 或已完成的最终回答：复制到该消息（含）为止，并重新计算这个
未完成 turn 的索引；不能与 `turn`/`turnId` 同时出现。桌面端每条用户消息的分支按钮走这条路径。
分支标题为 `第 N 轮 <原标题>`，同轮重复 fork 会追加 ` （1）`、` （2）`。桌面端调用
`session.add` 传 `fromSessionId` 及可选 `turn` / `turnId` / `messageId`；都不传时取最新 turn。`session prompt --from`
仍按旧语义复制整份 Session，不设置分支目标。

`session.prompt.edit` 以 `turnId` + `messageId` 定位一条用户 prompt，并在该 prompt 之前
的持久上下文上重写它，然后从同一个 turn 继续执行。它会删除该 prompt 之后（含同轮
后续 steer 和 turn）的 transcript；删除后续 turn 时必须带 `confirmRewind: true`。
编辑不会撤销已经执行过的工具副作用。

`--once` Session 在 turn 结束后自动归档并立即删除；删除后不能再使用 `--to` 继续，也不能
转换为持久 Session。需要保留就省略 `--once`。

## 系统通知与会话活动

`Notification` 事件默认只广播、不写入 transcript：`status`（状态条）、压缩进度与终态、
模型重试/重试耗尽、图片回退和 `fork_completed` 都属于这一类。少数需要随历史回放的系统提示
（如 `a2a_inbox` 与后台终端自动续跑的 `background_terminal_exited` / `background_terminal_wake_limit`）
会持久化到 transcript，供前端展示轻量提示条并在 `load_at`/fork 重建上下文时还原后台终端结果。客户端按 `messageId`
原地刷新同一行：自动/手动压缩的 started 和终态共用一个 `compaction:<id>` id，模型重试
和重试耗尽共用一个 turn 内的 `model-retry` id。

需要回放的事实不放在通知里：

- `TurnCancelled` / `TurnFailed` 是 durable event，`SessionInfo.last_turn_status`
  另外保存终态；客户端从事件或 header 合成“已停止/失败”提示。
- 子会话与跨会话通信动作直接由内置工具调用（`run_subagent` / `manage_subagent` / `a2a` / `rest`）
  自身的输入输出落盘并回放渲染。
- 压缩次数和摘要保存在 `SessionContext.compaction`，不依赖压缩通知回放。

## 配置继承和权限

新建或 Fork 时默认继承父 Session 的 cwd、policy、model 和 reasoning，也可以用选项覆盖。
配置 `model.subagent` 后，新子会话（含 Fork）默认改用它的模型和 reasoning；
显式传 `--model` / `--reasoning` 仍优先。
权限只能收紧：

~~~text
confirm < full_access
~~~

Project rules 不会注入 Session 文件；模型直接按当前 cwd 加载 profile rules 和 AGENTS.md。

## 运行中的消息

同一个 Session 可以同时被 CLI、ACP 和消息 channel 使用。运行中的新 prompt 按 FIFO 排队，
在模型响应或 tool-call batch 边界进入下一步。需要中断时使用：

~~~text
dwo session cancel <session-id>
~~~

取消会清理排队的用户 prompt；已经到达的内部 watcher 或子 Agent 结果仍会写入 context。

## Persistent 持续执行模式

Persistent 是会话级开关，默认关闭，独立于模型、推理强度和权限策略。用户分叉继承开关，子 Agent 默认关闭。两者都从自己的回合开始计时。

~~~text
dwo session prompt --persistent "跟进测试结果，修复并验证"
dwo session set <session-id> --persistent on
dwo session set <session-id> --persistent off
dwo session prompt "完成本轮检查即可" --to <session-id> --persistent=off
~~~

开启后，模型会继续推进用户目标、跟进未完成的工作并验证结果。完成后即可结束，用户指定的时限和停止指令优先。首条请求前启用会写入系统提示词。中途切换在下次模型请求前追加指令，保留上下文前缀。压缩时按最新开关重建系统提示词，移除旧的模式指令和时间提醒。

- 每回合开启时提供 24 小时软预算。满 12 小时后的下一次模型请求将截止时间更新为当时起的 24 小时。压缩不会重置回合预算。取消后重新加载并执行 `resume`，沿用原预算和报时间隔。
- 首次请求和压缩后提供当前 UTC 时间。此后距离上次报时至少 5 分钟才在模型请求前补一次，不单独启动请求。`rest` 返回的时间也计入间隔。精确时间可用 `run_task` 查询。
- [`rest`](tools.md#rest) 单次最多等待 12 小时，支持用户插话唤醒。需要跨天调度的任务可用 `dwo schedule`。以上时间参数固定。

## 查看、归档和删除

~~~text
dwo session list [--all] [--archived]
dwo session status <session-id>
dwo session set <session-id> [--title <title>] [--policy <policy>] [--model <model>] [--reasoning <mode>] [--persistent <on|off>]
dwo session archive <session-id>
dwo session delete <session-id>
~~~

archive 在 SQLite session 记录上设置 archived 标记，并由 Host 清理 Project assignment。
Archive Session 可以查询，但不能继续执行 Prompt 或作为 fixed
Schedule 目标。delete 只接受 archived Session，成功后才真正删除 SQLite 中的 session
记录和 DWO 管理的 managed workspace；Project root 和外部 cwd 不会被删除。
对已不存在的 Session 重复 delete 返回成功，现存的未归档 Session 仍拒绝删除。

list 默认显示当前调用上下文可见的 Session；--all 显示 Host 中全部 active Session，--archived
显示归档内容。轮次浏览、Spine 分页、历史窗口与全文搜索统一使用 `session.turn.list`。

## ACP 和 Channel

ACP new_session 可以只提供 cwd；Host 将它作为 external Session，不创建隐藏 Project。消息
channel 维护当前选择的 Session，/new 创建、/use 切换、/fork 复制并切换。入口差异见
[ACP 连接](acp.md)、[Channel 配置与行为](channels.md) 和 [Slash Commands](slash-commands.md)。

规则来源和 Project 路径解析见 [Project 文件与行为](projects.md)；定时触发见
[Schedule](schedule.md)。

## 查看、执行与内存生命周期

最终边界：SQLite repository 负责持久化，轻量 view 负责展示，runtime 只负责执行。

| 层 | 持有内容 | 生命周期 |
| --- | --- | --- |
| profile/config | YAML 配置与模型目录 | Host 必要配置；变更通知后重读 |
| session header | 标题、工作目录绑定、模型选择、用量、最后终态 | SQLite header 查询，不带 context 正文 |
| transcript | 用户消息、最终回答、工具结果与 turn 边界 | SQLite events；完整 snapshot 全量读取，view/history 按范围读取 |
| turn index | 预览、turn ID、时间、终态、起始 seq | SQLite turns；导航只持摘要 |
| actor | 执行任务、工具环境、终端与流式控制 | prompt 激活；空闲五分钟后回收，无活终端时退出 |
| model context | 当前有效模型历史的 descriptor、正文引用与系统提示 | prompt/压缩时恢复引用，正文按需读取；空闲五分钟后释放，活终端不阻止回收 |
| watch | 有界事件队列、步骤补齐状态、事件序号 | 跟随查看者，跨 runtime 生命周期 |

一个 turn 从 idle prompt 开始，到自然完成、错误或取消结束。运行中的 steer 和问卷回复归入当前 turn；internal prompt 也使用持久化的 TurnStarted 边界。

`phase` 是当前执行状态，例如 idle、running、waiting_permission；它不代表是否已经加载 runtime。`seq` 是同一事件流中递增的事件序号，用于把初始 view 与之后的增量接起来，不是 turn 编号，也不是 transcript 的文件偏移。

桌面打开时先用 `session.turn.list(turns: 0)` 取得导航索引、Spine 和状态，再由 ACP 回放最近三轮，避免重复传输 transcript。历史详细内容按需通过 `session.turn.list(aroundTurnId: ...)` 加载并做 LRU 预算控制，实时缓存保留最近三轮。完整左侧导航保留轻量摘要。关闭、切换连接和 LRU 回收都会阻止旧响应重新填回内容。列表由 `session.changed` / `project.changed` 事件驱动。

模型请求必须发送当前有效的全部上下文，但后端无需让全部历史正文同时驻留内存。加载 context
只恢复 descriptor 和惰性正文引用；请求编码逐条读取正文，写入有界上传缓冲后释放。新增消息在
提交前短暂驻留，提交成功后改为 repository 引用。单条大消息、模型输出和压缩仍有临时内存开销。
配置继续使用 YAML，旧 JSON/JSONL 只由独立迁移工具读取。

执行中的消息引用在 actor 已提交快照、执行任务与模型请求之间共享，只有实际修改的消息才复制。
创建不可变消息时记录 provider 输入编码长度，后续请求用长度提示计算准确 Content-Length，
再通过固定缓冲逐条编码、发送。标题和运行配置只写 header；context、header 与 checkpoint
事件在 SQLite 事务内提交。上传、模型输出与终端转发使用有界缓冲和背压。

终端存活时，空闲 actor 只保留 header、工具/终端控制和有界终端回放，不持有模型上下文与最近三轮 transcript。被动 view 按需读 transcript 窗口；下一次 prompt 才恢复 context。显式完整 snapshot 可以临时读完整 context，但不把它重新留在 actor 中。`loaded` 表示 actor 存活，有终端的轻量 actor 也可以是 loaded，不表示历史正文常驻。重复空闲清理不因这种 actor 重写 header。

SQLite 采用单写者 + 只读快照连接与共享只读文本 chunk，避免列表/view 等被动查询阻塞在运行期保存后面；
模型请求使用惰性上下文引用配合流式定长编码，避免整份历史常驻或反复整树拷贝。
