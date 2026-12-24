# API 说明

Dwo 对外有两套协议：

| 协议 | 用途 | 入口 |
| --- | --- | --- |
| ACP v1/v2 | 创建 Session、提交 prompt、接收 Agent 事件 | dwo acp 或 WebSocket /acp |
| Management RPC v4 | 管理配置、Project、Channel、Schedule、Session 元数据和事件 | 本地 IPC 或 WebSocket /dwo |

不要用 Management RPC 发送聊天 prompt；聊天交互统一走 ACP。Rust 协议注册表（100 个方法、16 个事件）见
[dwo-protocol](../crates/dwo-protocol/README.md)。

## Envelope 与命名约定

Management RPC v4 使用 JSON-RPC 2.0 envelope。IPC 请求必须带 `route: "dwo"`；WebSocket `/dwo` 发送
相同 JSON。全协议统一采用：

- **方法名**：`<resource>.<verb>`（`snake_case`），核心动词收敛为 `list` / `get` / `set` / `add` / `del`；
- **参数与返回值**：JSON 字段统一 `camelCase`；
- **声明式权限边界**：`dwo.capabilities` 中每个 `methodSpecs` 携带 `localOnly` / `agentAllowed` 标记，
  远程连接可读取状态但不可修改本机生命周期、WebSocket/Tunnel/配对设备或打开本机目录。

~~~json
{
  "jsonrpc": "2.0",
  "id": "request-1",
  "route": "dwo",
  "method": "dwo.capabilities",
  "params": {}
}
~~~

客户端启动后先调用 `dwo.capabilities`（确认 `protocolVersion >= 4`），读取当前 Host 支持的方法、
query/command 类型、副作用、访问作用域、事件和协议能力。未知 method、参数错误和业务校验失败返回结构化 error。

## Management RPC v4

### Daemon、配置、供应商与模型

~~~text
daemon.get / daemon.set / daemon.stop
config.get / config.set
provider.list.active / provider.list.all / provider.add / provider.add.autofill / provider.set / provider.del
model.list.available / model.add / model.del
model.family.list.active / model.family.list.all / model.family.add / model.family.set / model.family.del
model.catalog.get / model.catalog.sync / model.catalog.set
prompt.list / prompt.get / prompt.set / prompt.del
~~~

客户端连接时通过 `event.subscribe` 建立事件游标，并按域并行读取所需配置切片（`daemon.get`、
`config.get`、`provider.list.all`、`model.list.available`、`model.family.list.active`、
`model.catalog.get`、`prompt.list`、`websocket.get`、`channel.list`），不再依赖 monolithic 快照接口。

- `config.set` 接受局部字段 patch（如默认模型、辅助模型、压缩阈值、日志级别、会话预测等），
  通过内存 `ArcSwap` + 原子写盘快速生效；单字段更新不再重扫无关目录。
- `daemon.get` 返回健康状态、本机开机自启与防睡眠电源策略；`daemon.set`（仅本机）更新自启/电源策略，
  `daemon.stop`（仅本机）请求退出后端。变更后发出 `daemon.changed`。
- `config.changed` / `provider.changed` / `model.changed` / `prompt.changed` 按域精准推送变更值，
  API Key 不会出现在查询结果或事件中。无效外部配置变更保留上一份有效运行状态并发出 `config.apply_failed`。

### Project

~~~text
project.list / project.get / project.add / project.set / project.del
project.rule.get / project.rule.set
project.section.list / project.section.add / project.section.set / project.section.del
project.session.set / project.session.del
~~~

Project 只记录 `pwd`、Section 和 Session assignment。`project.rule.{get,set}` 读写项目根目录的
`AGENTS.md`。Section 删除要求没有 Session assignment 或 Schedule 条目引用。

### Session、产物和附件

~~~text
session.list / session.get / session.add / session.set / session.del
session.turn.list / session.prompt.edit / session.prompt.suggest
session.artifacts / workspace.read
session.openui.list / session.openui.update
session.genui.list / session.genui.manage
attachment.begin / attachment.chunk / attachment.finish / attachment.abort
~~~

ACP 专用路由方法（不对外暴露于 `/dwo`）：

~~~text
session.prompt / session.cancel / session.killTerminal / session.resume / session.compact / session.respond / session.watch
session.progress.watch / session.progress.unwatch
session.btw / session.btw.cancel
~~~

- `session.killTerminal`（`sessionId`、`terminalId`）只终止该会话自己的后台终端，不影响会话的
  当前 turn；终端不属于该会话时返回 `terminal not found in session`。

- `session.list` 支持整数分页游标 `cursor`、`limit`、`all`、`cwd`、`archived`、`forked`、`includeArchived`，
  返回轻量 metadata。`session.get` 返回单会话 header、运行状态与 `a2a` 联系态，不加载完整 transcript。
- `session.list.compact` 为本机和远程会话清单省略了问答预览。客户端在能力表中确认该方法可用后再调用。
  - 首次连接及无法续接的重连按 `session.list` 的规则分页。有未回答问卷时返回 `pendingQuestionnaireId`，
    客户端只需为这些会话读取问题详情。
  - 收到的 `session.changed` 只包含会话 ID 时，传 `{"all":true,"sessionIds":["…"]}` 查询 1 至 64 个会话。
    定向查询不分页，不包含归档会话。成功返回后可从本地清单移除本批未命中的 ID。
    事件丢失、项目变化、单批超过上限或服务端未提供该能力时，客户端重新获取完整清单。
- `session.add` 统一负责新建会话（可选 `title`、`cwd`、`projectId`、`sectionId`）与从已有会话分支
  （传 `fromSessionId`，以及可选 `turn` / `turnId` / `messageId` 三选一）。分支上下文通过
  `load_at(through_seq)` 重建，包含分支点之前的压缩摘要和消息。
  当 `dwo.capabilities` 返回 `sessionAddConfig: true` 时，新建会话可以同时传入 `model`、`reasoning` 和
  `policyMode`，响应中的 `session` 与 `session.set` 返回的会话头一致。手选模型只用于本次创建，
  不修改全局默认。分支继承原会话配置，不接受这三个字段。
- `dwo.capabilities` 的 `sessionPersistent: true` 表示支持 [Persistent](session.md#persistent-持续执行模式)。`session.add` 新建、`session.prompt` 和单会话 `session.set` 接受布尔字段 `persistent`。省略时新会话默认关闭，已有会话保持原值。`session.add` 分支继承来源开关。
  `session.get` 在 `record.info.persistent` 返回状态，列表项、会话配置和 `ConfigChanged` 事件的配置中也有 `persistent`。
- `session.set` 支持更新 `title`、`policyMode`、`model`、`reasoning`、`persistent`、`regenerateTitle`、`archived`
  （含批量 `ids` + `archived: true`）。`session.del` 仅删除已归档会话（重复删除已不存在会话返回幂等成功）。
- `session.resume` 沿用上一个 `turnId`。已经运行时返回 `already_running`，不会重复提交。没有可恢复的回合和待收消息时返回错误。
- `session.watch` 在返回初始视图后按顺序推送 `session.event`。本机与远程客户端都可传
  `coalesceDeltas: true` 减少连续文本片段的传输开销。默认关闭，旧服务端忽略该字段。
  - 首段立即发送。同一会话、序号、轮次、步骤和消息内，只有类型相同且版本连续的正文或思考片段可以合并。
    合并窗口为 16 毫秒，合并后文本最多 4 KiB，单个更大的原始片段直接发送。
  - 接收端将 `delta` 追加一次，`revision` 表示本批最后一个版本。审批、工具、回滚等事件保持原顺序。
    完整轮次索引仍可用于跳转。手机与远程桌面首屏按 `spineLimit: 16` 和 `turns: 3` 请求摘要与最近正文。
- `session.turn.list` 统一承载四种轮次视图模式：
  - 默认 `view` 模式（`turns`、`spineLimit`、`afterTurnId`、`sinceSeq`）：返回导航 turn 索引、轻量 Spine、
    最近 N 轮 transcript 及运行态；`turns: 0` 供桌面端初始化导航并配合 ACP 回放；
  - `mode: "spine"`（或传 `beforeTurnId`）：按页向前加载更早的 Spine；
  - `mode: "history"`（或传 `aroundTurnId` + `radius`）：按需加载目标轮次窗口的完整 transcript；
  - `mode: "search"`（或传 `query` + `matchCase` / `wholeWord` / `useRegex`）：全文搜索历史轮次。
- `session.prompt.edit` 使用 `sessionId`、`turnId`、`messageId`、`message` 和 `confirmRewind`，
  在保留对应位置之前上下文的前提下重写用户提问并重新执行；会删掉后续轮次时要求 `confirmRewind: true`。
- `session.prompt.suggest` 接受 `sessionId`、`expectedTurnId` 及可选 `model`、`reasoning`，
  仅对最新且正常完成的回合生成只读下一句输入建议。
- 本机用户和已配对的客户端可通过 `session.artifacts` 传入 `sessionId`，返回 `{"paths":["报告.pdf", "图片/封面.png"]}`。
  范围是该话题保留的所有轮次，包括文件编辑工具新建的文件和助手回复中的本地 Markdown 文件或图片链接。
  路径按最近一次出现或更新倒序排列，按工作区去重，并跟随话题记录中的移动、删除及回滚。
  列表独立于客户端的翻页进度，不扫描工作区。文件在话题外被移除时，下载可能返回 `not_found`。
- `workspace.read` 按需下载话题工作区文件和该话题的受管附件。传入 `sessionId`、`path`、
  `offset`（默认 0）和 `length`（默认及上限 512 KiB）。返回 `name`、`size`、`offset`、
  `version`、`data`（Base64）和 `eof`。继续读取时带回首片的 `version`，版本冲突时丢弃已有片段并重新下载。
  客户端应分别确认两项能力。旧主机不支持话题产物查询时，只展示已加载记录里的产物并标明范围。
- `attachment.*` 用于远程客户端分片上传大于内联上限的附件（单文件上限 50 MiB，默认每片 512 KiB）：
  依次调用 `attachment.begin`、`attachment.chunk`、`attachment.finish`（或 `attachment.abort` 清理）。

Host 通过 `session.changed` 通知创建、标题/配置更新、开始、结束、归档及删除，并通过 `session.notified`
推送需桌面通知的会话事件（完成/失败/权限请求/问卷）。

#### 生成 UI 状态

本地用户和已配对设备可以调用以下两个方法。客户端先在能力表中检查支持情况。视图标识由 `sessionId`、助手的 `messageId` 和从 0 开始的 `blockIndex` 组成。原始程序来自该助手消息，初值由客户端按程序求值。服务端只存消息内的位置和用户状态，不保存查询响应或执行表达式。

| RPC | 请求与结果 |
| --- | --- |
| `session.openui.list` | 传 `sessionId`，可用 `messageId` 定位一条消息。每页最多 16 块，按消息和块倒序。若 `next` 非空，原样放入下次请求的 `before`。每项包含 `source`、`messageId`、`blockIndex`、`recordedAtMs`、`revision` 及下述状态。 |
| `session.openui.update` | 传 `sessionId` 和 `patch`。补丁必填 `messageId`、`blockIndex`、`expectedRevision`。可用 `set` 对象修改字段，用 `remove` 数组撤销覆盖，恢复程序默认值。返回 `applied`、`changed`、`revision` 和完整状态。 |

状态包含 `overrides`（当前覆盖），`baseline`（上次普通消息被接受时的覆盖），`submitted` 和 `submittedValues`（显式提交成功后的动作和字段快照）。后两者成对设置，后续修改会清除回执。没有修改时不增加版本。写入版本落后时返回 `applied=false` 和最新值，客户端只重放自己仍在编辑的字段。状态总计最多 64 KiB，最多 512 个覆盖字段，`dwo` 前缀保留给宿主。

修改成功后，订阅端收到 `session.openui.changed`，只含视图标识和新版本号，按需重新读取对应消息。编辑历史导致回退时，事件携带 `sessionId` 和 `rewind=true`，客户端重新列举该会话。分支复制所保留的消息及对应状态，之后各自修改。删除会话时状态随原消息清理。

#### 保存的页面

页面目录按会话独立。仅本地用户及已配对客户端可读写，普通聊天里的 `openui` 围栏不会自动进入目录。

- `session.genui.list` 传 `sessionId`，可用 `pageId` 定位。结果的 `pages` 最多 12 项，返回的 `next` 非空时作为下一次的 `before`。每项包含 `pageId`、`title`、`source`、`updatedAtMs`、定义版本 `revision`、填写版本 `stateRevision` 及上节的状态字段。源自聊天的页面还携带 `originMessageId` 和 `originBlockIndex`。
- `session.genui.manage` 传 `sessionId` 和 `command`。命令的 `action` 为 `save` 时，提供 `messageId`、`blockIndex`、`title`，服务端从原消息复制定义和当前覆盖值，重复保存同一块返回已有页面。其余命令提供 `pageId` 和定义的 `expectedRevision`。`rename` 另传 `title`，`delete` 删除当前页面，`edit` 另传 `patch`，其中 `expectedRevision` 对应填写版本。命令返回 `applied`、`changed`、`deleted` 和 `page`。发生冲突时先读取返回的最新定义。
- 页面变化触发 `session.genui.changed`，包含 `sessionId`、`pageId`、`revision`、`deleted` 和可选的 `stateRevision`。通知只用于重新读取这一页。保存后和原消息分别维护状态。回退聊天记录时页面仍保留，分支不会复制页面目录。
- 根会话用 [genui_page](tools.md#genui_page) 维护页面定义。Agent 读不到未提交的表单草稿。提交和普通消息携带的变更经 `session.prompt` 送入原会话。详情见 [客户端生成 UI 说明](../../desktop/docs/openui.md)。

### Schedule

~~~text
schedule.list / schedule.get / schedule.add / schedule.set / schedule.del
schedule.run / schedule.run.list
~~~

`schedule.set` 统一覆盖条目修改以及状态切换（`status: "paused" | "active"`）。请求参数使用 `camelCase`
（`projectId`、`global`、`callerSessionId`、`entry`），配置与历史存于 `database/dwo.sqlite3`，
详见 [schedule.md](schedule.md)。

### Skill、Channel、WebSocket、Tunnel、Device、Storage、Usage 与 Workspace

~~~text
skill.list / skill.get / skill.add / skill.set / skill.del
skill.search_path.set / skill.install.inspect / skill.install.commit

channel.list / channel.get / channel.set / channel.send
channel.bind.begin / channel.bind.poll / channel.bind.cancel
channel.account.set / channel.account.del

websocket.get / websocket.set / websocket.token.get / websocket.token.reset
tunnel.list / tunnel.set
device.list / device.pending.get / device.pending.set / device.invite.add / device.set / device.del / device.route.list

storage.get / storage.session.list / storage.vacuum / storage.workspace.del / storage.log.del / storage.open
usage.get
workspace.list
~~~

所有六大内置渠道（`weixin`、`telegram`、`feishu`、`qq`、`discord`、`wecom`）统一使用 `channel.*` 命名空间，
不再使用动态 `channel.<name>.*` 方法名。启停按单个账号独立控制（`channel.account.set` 的 `enabled` 字段），
`channel.get` / `channel.account.set` / `channel.account.del` 均支持按全局唯一账号 ID（含唯一短前缀）定位，
`channel.send` 按 `accountId` → `callerSessionId` 的来源账号 → 全系统唯一启用账号自动路由（唯一对外对 Agent 开放的 channel 方法）。

## 事件和断线恢复

~~~text
event.subscribe / event.read
~~~

16 个标准事件名称（与 RPC 方法名完全无碰撞）：

- `config.changed`、`config.apply_failed`
- `provider.changed`、`model.changed`、`prompt.changed`
- `daemon.changed`
- `project.changed`、`session.changed`、`session.notified`
- `schedule.changed`、`schedule.run_recorded`
- `skill.changed`、`channel.changed`
- `websocket.changed`、`tunnel.changed`、`device.changed`

### 会话短状态

本机、远程桌面和手机共用一条管理事件流。客户端在 `dwo.capabilities` 中检查 `event.read`，
支持时用 `event.subscribe` 传 `{"sessionState":true}`。首次订阅先取得 `bootId` 与 `nextCursor`，
再读取项目和会话清单。没有打开会话也能接收以下变更。

| `session.changed` 的参数 | 客户端行为 |
| --- | --- |
| `sessionId` 和 `session` | 以 `session.list.compact` 同格式的摘要替换该行，包含运行阶段、待批请求或问卷 ID、最后一轮结果和时间 |
| `sessionId` 和 `removed: true` | 移除已归档或删除的会话 |
| 只有 `sessionId` | 摘要超过 4096 字节或暂不可用，定向补读 |
| 无 ID | 重新同步清单 |

同一服务进程重连时带已收到的 `cursor` 重新订阅。连接未断、应用恢复或发现序号缺口时，
用 `event.read` 传 `{"cursor":123,"limit":256,"sessionState":true}` 补读。一条事件仅应用一次，
回放不重复提醒，且不会覆盖订阅本身。历史保留 256 条。服务重启、历史截断或客户端没有可复用的
完整快照时重新读取清单。旧客户端继续收到原来的事件格式。

聊天正文独立使用 `session.watch` 和 `session.event`。只有可见聊天窗格订阅正文，离开时调用
`session.unwatch`，保留会话本身的运行状态。列表和通知只消费摘要。没有正文订阅也不影响任务运行。

### 临时提问

`session.btw` 接受 `sessionId`、独立的 `requestId`、`context`、`history`（问题与回答的二元数组列表）和 `question`，可选 `model` 与 `reasoning`。
能力表的 `events` 包含 `session.btw.delta` 时，可传 `stream: true`。该连接会先收到零到多条同名通知，
按 `params.sessionId` 与 `params.requestId` 匹配，依次追加 `params.text`。最后用 RPC 结果的 `answer` 覆盖预览。
旧服务端省略 `stream` 即可。取消时向 `session.btw.cancel` 传同一对 ID。
临时提问不创建主会话轮次，通知不进入订阅和历史回放。

### 跟踪一个话题

客户端检查能力表中的 `session.progress.watch`。用户主动跟踪时传 `{"sessionId":"…"}`，
在同一条已鉴权的连接上取得一份进度快照。后续 JSON-RPC 通知的方法为 `session.progress`，
其 `params` 与首帧结构相同。每帧覆盖前一帧，独立于管理事件游标。重新连接后重新订阅。

```json
{"sessionId":"…","action":"editing","contextPercent":24,"todo":{"done":1,"total":3,"current":2,"label":"修改代码"}}
```

没有计划时 `todo` 为 `null`，没有明确活动项时 `current` 和 `label` 为 `null`。活动项从 1 开始。
上下文容量未知时省略百分比显示。任务名称使用预设类别，帧内不传文件路径、命令、推理或回答原文。
状态去重后最多每 300 毫秒更新一次。每条连接仅保留最后一次订阅，
`session.progress.unwatch` 传 `{}` 或连接关闭时释放。归档和删除发出 `removed`。
停止跟踪或关闭通知均不取消电脑正在执行的任务。

## Transport 和安全

本地 IPC 使用系统权限；WebSocket 使用一枚 Token 或已配对设备凭据，同一连接同时承载 Management RPC v4 和
ACP v2 聊天。Token 使用本机绑定密钥的 AES-256-GCM 信封加密保存在 `secrets/websocket.secret`，不会通过
`config.get` 返回，仅在本机通过 `websocket.token.get` / `websocket.token.reset` 查看或重置。
