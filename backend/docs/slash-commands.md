# Slash Commands

ACP（stdio 和 WebSocket /acp）和消息 Channel 共用以下命令。WebSocket /dwo 使用 Management RPC。

| 命令 | ACP | 微信/QQ/飞书/Telegram/Discord/企业微信 |
| --- | --- | --- |
| /cancel、/compact、/resume、/fork、/status | 支持 | 支持 |
| /skill、/skill <name> [prompt] | 支持 | 支持 |
| /help、/list、/new、/use | 不支持 | 支持 |
| /name <备注名> | 不支持 | 给当前渠道账号设置备注；不改变会话 |
| /watch [N] | 不支持 | 支持；默认最近 3 块，`/watch 5` 看 5 块 |
| /model、/think、/policy | 使用客户端配置选项 | 支持 |
| /allow、/deny | 使用客户端权限交互 | 支持 |

## 共同命令

| 命令 | 行为 |
| --- | --- |
| /cancel | 取消当前执行；重新加载 ACP v1 会话后也可用，不依赖 Cancel 按钮 |
| /compact | 压缩模型上下文；忙碌时返回错误，不取消当前任务 |
| /resume | 空闲时延续上一回合，沿用原 turn ID 和步号进度，不追加“继续”或空消息。运行中保持原回合 |
| /fork [N] | 从当前 Session 的第 N 轮分支（省略则最新轮），返回新 ID 并切换过去 |
| /status | 显示会话配置与状态，不取消任务，也不向模型追加消息 |

这些本地命令不接受参数。ACP v1 Send now 的配对 cancel 不会因为查询状态或执行其他本地命令而被转发为取消；显式 `/cancel` 仍会取消。
ACP v1 客户端仍可能在本地命令返回后把按钮显示为发送，后台任务状态不受影响。
ACP 协议的 `session/resume` 只重新连接会话，不等同于 `/resume`。

`/skill <name> [prompt]` 是唯一的 Prompt Directive，会展开为指定 Skill 的引用并交给模型。
它支持出现在正文中和重复出现；未知 Skill 保持原文。单独的 `/skill` 在 Channel 中是命令，
直接返回可用技能列表（ACP 不识别，按普通文本处理）。ACP 发布可用 Skill 补全。

## Channel 会话管理

```text
/list
/list 2
/list "我的项目"
/list "我的项目" 2

/new
/new "我的项目"
/new "我的项目" "开发"

/use
/use 短ID
/use 1
/use "我的项目" 1
```

`/list` 默认显示 Inbox：所有未归档的顶层会话（含已归属项目的会话），按「进行中优先、
活跃时间倒序」排序，并分为「进行中 / 已完成」两段。项目列表按分区组织，分区内同样排序。
每页 20 条，编号跨页连续；第 1 页刷新列表，后续页与 `/use` 复用该范围的列表快照，防止后台排序变化导致选错。
没有快照时（例如直接 `/use 3`），编号会按当前列表实时解析并记住，无需先 `/list`。
Inbox 和各项目的编号互相独立；`/use 1` 始终使用最近的 Inbox 列表。纯数字项目名可用 `/list "123" 1` 指定。

`/new` 创建无项目归属的 work（Managed Workspace）会话；指定项目时使用项目的默认未分类分区，
第二个参数指定分区。创建后自动选中。项目/分区名必须精确匹配；不存在或重名会报错，不自动创建。
名称带空格时用引号包起来。

`/use` 支持编号或短 ID；不带参数时直接列出会话供选择。归档入口已收回 CLI：
`dwo session archive <id>`（Channel 不再暴露 `/del`）。`/help` 显示命令列表。

`/use` 会在问答回放后提示旧会话中遗留的待答问卷，并订阅后续消息；
即使 `replayTurns: 0`，待答问卷也会补发。已处理的历史问卷不再补发。

### /watch

`/watch` 是只读的一次性快照，不订阅实时事件，也不影响当前 Turn。它从当前会话最近一条
用户提示之后，取最近 N 个「思考 / 回复」块（默认 3 块），按时间正序返回一条消息；
最后一块就是最新的内容。Tool Call 只在开头的「调用 N 次」里计数，不展示工具名、参数或输出。
当前 Turn 还在运行时，会把 `active_step` 已生成的部分思考或回复接在最后。

```text
从上次提示
思考 3 次 · 调用 2 次

💭 思考：
...

✍️ 回复：
...
```

生成 UI 表单在文字渠道中显示为编号问题。直接发送答案即可，回复按普通消息送入当前会话。
历史待答问卷仍可在 DwoAgent 客户端作答或跳过。

跨会话权限请求可用 `/allow 12ab34cd` 或 `/deny 12ab34cd` 处理。不带短 ID 时作用于当前会话。

## Channel 配置与权限

`/name 我的微信` 给发出命令的账号设置备注，支持空格，无需引号，最多 64 个字符。
备注加密保存并同步到桌面账号列表；此命令不创建会话、不提交 prompt，也不发给同会话的其他账号。
桌面端点击账号名称后的铅笔也可以修改备注；留空恢复显示原始账号 ID。

| 命令 | 行为 |
| --- | --- |
| /model | 按 provider 分组列出可用模型，显示当前模型 |
| /model model | 使用唯一的模型名称或模型 ID 切换；重名时报错 |
| /model provider/model | 按 provider 与模型 ID/名称精确切换 |
| /think | 列出当前模型支持的强度和当前有效值；未显式设置时显示模型默认值 |
| /think level | 校验并设置支持的强度；off 仅在模型支持时可用 |
| /policy | 列出 full_access、confirm，并显示当前值 |
| /policy mode | 修改权限模式 |
| /allow [短ID\|id] | 批准当前会话、指定会话或指定请求 |
| /deny [短ID\|id] | 拒绝当前会话、指定会话或指定请求 |

Telegram 的 `/status@bot_name` 会规范化为 `/status`。Channel 中未知 `/command` 返回命令错误；
ACP 中未识别的命令通常作为普通 Prompt 传给模型。普通消息排队，不取消工具；需要中断使用 `/cancel`。
