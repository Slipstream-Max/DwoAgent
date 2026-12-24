# Agent 工具

这些工具由 daemon 直接执行。根会话可见 10 个内置工具：`run_task`、`manage_task`、`read_file`、`file_edit`、`rest`、`todo`、`genui_page`、`run_subagent`、`manage_subagent` 和 `a2a`；子 Agent 仅可见最小工作工具集（`read_file`、`file_edit`、`run_task`、`manage_task`、`rest`，其中 `readonly=true` 时移除 `file_edit` 且 `rest` 不含 `agents`/`rounds`）；
扩展能力通过 [Skill](resources.md#skill) 和外部命令提供。

## run_task 与 manage_task

在 Session Workspace 中启动新任务或管理已有任务。

### `run_task`

| 参数 | 必填 | 说明 |
| --- | --- | --- |
| `command` | 是 | 在当前会话工作区全新交互式 Shell 中运行的命令 |
| `description` | 是 | 简短任务描述（用于 `list`、界面卡片标题及后台完成通知） |
| `wait_sec` | 否 | 本次调用最多等待退出的秒数（`0..=600`），默认 `60`；超时不中断进程，返回已有输出与 `task_id`。传 `0` 表示立即返回，并免除默认 10 分钟总时长上限（原 `long_task` 语义） |
| `detach` | 否 | 默认 `false`；设为 `true` 时命令在独立会话中启动，无 PTY，**不随客户端退出被杀**，只能用 `manage_task` 的 `kill` 停止。输出追加写入 `<profile>/runtime/attachments/detached/<task_id>.log`，需要查看时用 `read_file` 直接读该文件；`check` 只返回状态与文件路径 |

### `manage_task`

通过必填 `action` 明确指定动作：

| `action` | 参数 | 作用 |
| --- | --- | --- |
| `list` | 仅 `action` | 列出运行中及最近 5 分钟内刚结束的任务（`task_id`、`summary`、`status`、`exit_code`、`long_task`） |
| `check` | `task_id` | 非阻塞即时快照：立即返回当前 `status`、`exit_code` 与新增未读输出（静默时 `output` 为空） |
| `input` | `task_id`、`input`、可选 `wait_sec`（默认 `60`） | 向运行中任务写入标准输入（未带换行时自动补回车，空串表示敲回车）并等待新输出或退出 |
| `kill` | `task_id` | 终止整个进程树并读取尾部未读输出 |

新任务总是在当前 Session 的 Workspace 启动，工具没有 `cwd` 参数。单个任务输出最多保留 1 MiB，
返回给模型的结果最多 20,000 UTF-8 字节。

当用户在当前回合运行期间发来直接插话（steer）时，同一批工具中等待中的 `run_task`、`manage_task(input)`、`run_subagent`、`manage_subagent(input)` 与 `rest` 会 0 秒立即结束等待并转入后台，返回 `wait_reason: "user_steer"`（`rest` 使用 `wake_reason`）与当前实际状态和已读输出；该机制不会杀死底层进程或子 Agent，模型处理完插话后仍可用原 `task_id` / `agent_id` 继续等待或交互。

当任务在返回 `running` 后继续在后台运行，之后在没有工具调用等待它时
自然退出或达到总时长超时（状态 `timed_out`），daemon 会自动消费剩余增量输出并以
`<background_task_exited>` 内部消息回传上下文，同时在 transcript 记录一条可回放的
`background_task_exited` 系统通知（不生成用户气泡）：

- 会话处于空闲状态时，自动开启新一轮模型回合继续工作（若上下文已被空闲回收则按需重载）；
- 会话仍有活跃回合时，作为内部 steer 注入当前回合的下一步（不触发用户插话的即时后台化中断）；
- 若当时正在手动压缩上下文或在回合收尾边界，则暂存队列并在回到空闲后无缝续跑；
- 已被前景等待或 `kill` 直接返回终态的任务、以及因 `cancel` / 关闭 / 切换目录
  被停止的任务不会触发自动唤醒；已完成的一次性（`--once`）会话、A2A 已停止会话不会自动唤醒，
  连续无人工介入的自动唤醒达到上限（16 次）时会暂停并提示，收到新用户消息后重置计数。

命令由统一的 shell 包装执行并强制 UTF-8 输出：Windows 使用 PowerShell 7（`pwsh`）；
安装阶段优先复用 `PATH` 上已有的版本，命令包装内联 UTF-8 初始化。
Unix 使用 `sh`。环境快照中的 `shell` 字段与实际使用的 shell 一致。

## read_file

一次读取一个或多个文本文件或把图片加入模型上下文（通过 `files` 数组传入 1～16 个条目，每项包含 `path` 及可选的 `cursor`、`line_count`、`offset`；同时兼容旧版单文件顶层 `path` 传参）。

- 文本通过固定 64 KiB 流式缓冲读取并按连续行返回，单文件一次最多 500 行、20,000 UTF-8 字节，单次批量调用的合并文本上限为 80,000 UTF-8 字节；超出合并上限的剩余文本条目会返回 `status: "deferred"` 及 `next_cursor`/`next_offset` 供下次续读。
- 单个条目失败不会中断同一批里的其他文件（部分成功时整体 `status: "partial"`）。
- 使用 `cursor` 和 `next_cursor` 分页；`offset` 用于 Unicode 字符偏移。
- 支持 Unicode BOM、UTF-8 与自动识别的旧编码文本，以及 PNG、JPEG、GIF、WebP（单张上限 32 MiB，图片不占用文本字节预算）。
- 图片只有在当前模型声明支持 `imageInput`（`inline` 或 `fileRef`）时才会加入上下文，并统一归一化为 WebP。
- 相对路径相对 Session Workspace 解析。

## file_edit

使用一个结构化 patch 新建、修改、移动或删除文件。一次 tool batch 最多一个 file_edit 调用，
但一个 patch 可以包含多个文件的相关操作。confirm 模式会请求批准。

操作按顺序应用；某项失败时，之前的操作保持已应用，之后的操作不会执行、也不会再尝试。
结果中的 summary、failed 和 skipped 会列出成功数量、失败的操作与原因、以及被跳过的操作，
便于模型只补发缺失的部分。`file_edit` 还内置无锁乐观读后写脏检查（Stale-Read Guard）：若目标文件在当前会话最近一次 `read_file` / `file_edit` 之后被其他会话修改，写入会被拒绝并提示先重新 `read_file`。

## rest

统一多路等待工具，支持纯定时等待或同时等待多个后台任务（`tasks`）、子 Agent（`agents`，仅根会话）和 A2A 回合（`rounds`，仅根会话），支持 `mode: "any" | "all"`（默认 `any`）和 `seconds`（`1..=43200`，默认 `60`，单次最长 12 小时）。
任何目标失败、用户插话、未在监控列表中的后台任务退出或 A2A 消息均可提前唤醒。结果包含 `wake_reason`、已等待的毫秒数 `elapsed_ms` 和 UTC 唤醒时间 `current_time`。
`rest` 在普通模式也可以使用。模型工具列表只提供新名称，旧调用 `wait` 仍可解析。其他工具的 `wait_sec` 上限仍为 600 秒。跨天或定期执行的任务请用 `dwo schedule`。

## run_subagent 与 manage_subagent（仅根会话）

- `run_subagent`：一次并发启动 1～8 个直接子 Agent（单层树，不可嵌套），通过 `agents` 数组传入每个子会话配置（`prompt`、`title`、`readonly` 默认 `false`——设为 `true` 时移除 `file_edit` 并自动拒绝需要人工确认的写命令、`fork` 默认 `false`——复制父会话最新上下文并继承 `cache_key_seed` 以复用前缀缓存、`model` / `reasoning`；同时兼容旧版顶层单 `prompt` 传参），顶层支持 `wait_sec`（`0..=600`，默认 `60`，`0` 立刻全部后台启动）和 `wait_mode`（`"all"` 等全部结束，默认；`"any"` 任一结束即返回）。超时或提前返回时，未结束的子 Agent 继续在后台运行，完成后自动以 `<subagent_completed>` 回传父会话。
- `manage_subagent`：`action` 支持 `list`、`check`、`input`（带可选 `wait_sec`）和 `close`（取消、卸载并归档子会话，同时抑制后台完成回传）。

## a2a（仅根会话）

面向同工作区或其他根会话的对等协作工具，提供三个动作：

- `list`：返回待回复入站请求 `todo_replies`（含完整原始消息正文）与我方等待中的出站回合 `waiting_on_others`。
- `send`：向目标根会话发送消息并返回 `round_id`，可配合 `rest(rounds=[round_id])` 等待回执。
- `reply`：按 `round_id` 显式回复并结清该回合，同时返回剩余未结清的 `remaining_todo_replies`。

## genui_page

根会话使用此工具维护当前会话的生成 UI 页面。临时图表和问卷直接在聊天中使用 `openui` 围栏。工具根据所属会话定位目录，不接收其他会话的 ID。

| action | 参数 | 作用 |
| --- | --- | --- |
| `list` | 无 | 返回当前页面的 `pageId`、`title`、`revision` |
| `read` | `page_id` | 读取最新定义，不含用户填写的草稿 |
| `create` | `title`、`source` | 新建持久页面，源码从根节点开始，不加 Markdown 围栏 |
| `update` | `page_id`、`expected_revision`、新标题或完整源码 | 按 ID 原位更新，保留兼容的字段状态 |
| `delete` | `page_id`、`expected_revision` | 按用户要求删除页面，聊天记录保留 |

版本冲突时重新读取最新定义后合并修改。严格参数模式中未使用的字段填 `null`。工具不执行页面中的动作或查询。用户点击保存按钮走 [页面管理 RPC](api.md#保存的页面)。

## todo

读取或完整替换当前 Session 的执行清单。它只更新清单，不会启动另一轮模型调用。turn 结束仍有
未完成条目时，daemon 会保存清单并等待新的 prompt 或 /resume。

清单条目包含 content、priority 和 status。status 可为 pending、in_progress、completed 或
cancelled（允许同时存在多个 `in_progress` 条目以配合并行任务与子 Agent）；清空 entries 就是清除清单。

## 权限

两种 Session policy 的范围：

| policy | 行为 |
| --- | --- |
| full_access | 任务与文件操作直接执行，仍遵守显式 deny rule |
| confirm | `manage_task` 的 `list`、`check`、`kill` 直接放行；简单只读命令自动执行，其余 `run_task`、`manage_task(input)` 和 `file_edit` 请求批准 |

每次工具调用只经过一次授权。父 Session 创建子 Agent 时不能提高权限。
