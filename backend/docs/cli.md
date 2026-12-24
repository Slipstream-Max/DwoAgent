# CLI 命令参考

dwo 是 daemon 的命令行客户端。除 serve 外，命令通过本地 IPC 调用已运行的 daemon。新建的
默认 Profile 位于 `~/.dwoagent/profile/profile.yaml`。旧版目录由独立迁移脚本处理，CLI
不会扫描或兼容旧位置。

## Profile 与 daemon

~~~text
dwo init [--path <profile-dir>] [--autostart] [--json]
dwo onboard status|complete|skip [--json]
dwo desktop-setup [--uninstall]          # 仅 macOS
dwo serve
dwo daemon start|stop|status [--json]
dwo daemon autostart enable|disable|status [--json]
dwo config-show
~~~

`dwo init` 建目录和默认 `profile.yaml`；`--autostart` 追加注册开机自启。PowerShell 由
Windows 安装器解压到安装目录的 `runtime\pwsh\<version>`，daemon 先解析安装目录、再回退
`PATH`，Profile 内不再保存运行时。桌面应用由独立的 Windows 安装器安装和卸载；CLI 不提供
安装或卸载命令。`--path` 指向 Profile 目录，不是 `profile.yaml` 文件。

`daemon start` 在 Unix 用 `setsid` 把 `dwo serve` 放进独立 session，在 Windows 用
`DETACHED_PROCESS` 等创建标志，所以关闭启动它的终端不会带走 daemon。子进程的
stdout/stderr 追加到 `<profile>/logs/daemon.log`；启动失败会立即报出退出码、日志路径和
最后一段输出。`daemon stop` 与 `SIGINT`/`SIGTERM`（Windows 为 Ctrl-C 和控制台关闭事件）
都走同一个 shutdown token。自启在 Windows 用注册表 Run 项，在 Linux 用 systemd user unit，
在 macOS 用 LaunchAgent；细节见 [Daemon 生命周期](daemon.md)。

## Session

~~~text
dwo session list [--all|--sub] [--archived] [--forked] [--num N] [--page N] [--json]
dwo session fork [SESSION] [--turn N | --turn-id TURN_ID]
dwo session status [<id>] [--json]
dwo session resume <id>
dwo session cancel [<id>]
dwo session approve [<id>] [--permission <id>] [--reason <text>]
dwo session deny    [<id>] [--permission <id>] [--reason <text>]
dwo session watch   [<id>] [--start N] [--end N] [--last N] [--json]
dwo session prompt  [<message> | --prompt-file <PATH>] [options]
dwo session set     [<id>] [--title <t>] [--policy <p>] [--model <m>] [--reasoning <r>] [--persistent <on|off>] [--regenerate-title]
dwo session archive|unarchive|delete <id>
~~~

**省略 id** 的看这里：CLI 在 agent 终端里运行时，会从 `DWO_SESSION_ID` 取当前会话 id；
daemon 仍用进程所属的终端 job 判断调用方身份和权限。人在外部 Shell 里运行必须显式给 id。

`list` 对 agent 默认 `--sub`（只看自己这棵树），对人默认 `--all`。

`watch` 只输出内容事件（用户输入、assistant 正文与 reasoning），跳过工具调用；
`--last 3` 取最后三条，`--start/--end` 按过滤后的下标切片。

`approve`/`deny` 省略 `--permission` 时取该会话当前 pending 的那个请求。

prompt 选项：

~~~text
--prompt-file <path>         # 从 UTF-8 .txt / .md 文件读取 prompt（上限 1 MiB，与 <message> 互斥）
--title <title>
--cwd <path>
--project <name|id> [--section <name|id>]
--policy <full_access|confirm>
--model <provider/modelId>
--reasoning <mode>
--persistent[=on|off]        # 单写 --persistent 即开启，省略时沿用会话设置
--to <session-id>            # 向已有会话发 prompt
--from <session-id>          # fork 后发 prompt
--once                       # 跑完立刻删掉这条会话
~~~

[Persistent 持续执行模式](session.md#persistent-持续执行模式)默认关闭。可用 `dwo session prompt --persistent "检查并修复失败的测试"` 新建并开启，也可用 `dwo session set <id> --persistent off` 关闭。

多行文本（尤其在 Windows 下）建议优先通过 `--prompt-file` 传参，避免命令行转发壳在首行换行处截断参数。

`--cwd` 和 `--project` 互斥；`--section` 要求 `--project`。外部 Shell 新建根 Session 时，
两者都省略会创建 runtime/workspaces/<session-id>。`--to` 与 `--from` 互斥；`--to` 不接受
`--once`，`--from` 可以配合 `--once`（fork 出来的会话跑完即删）。`--ephemeral` 已移除；
一次性会话请用 `--once`。

`--cwd`、`--project`、`--section` 只用于外部 Shell 新建根 Session；Agent 创建子会话时
Host 会拒绝这三个参数，子会话固定继承调用方的 cwd、Project 和 Section。

身份与权限（daemon 侧强制执行，不靠环境变量）：

1. 子会话不能创建子会话（`prompt`/`from` 新建时要求 root）。
2. agent 会话不能 `delete` 任何会话。
3. 子会话的 policy 不能高于父会话；agent 只能 `set` 自己，且不能改自己的 policy。
4. 跨会话 A2A（含内置 `a2a` 工具与 Agent 终端内 `session prompt --to`）仅限根会话之间；子会话不可发起，也不可作为 A2A 目标（管理直接子会话一律使用 `run_subagent` / `manage_subagent`）。

## Project

~~~text
dwo project list
dwo project status <name|id>
dwo project create --project <name> [--cwd <path>]
dwo project create --project <project> --section <name>
dwo project update <new-name> --project <project-id> [--cwd <path>]
dwo project update <new-name> --section <section-id>
dwo project archive <name|id>
~~~

Project 创建时会规范化 cwd 并建一个默认 Section；`project update --cwd` 会把该项目的所有
Session 重挂到新目录。用 `--cwd` 创建的 Session，如果已存在同 pwd 的 Project，会自动归入其
默认 Section；创建或修改 Project 时也会自动收养这些 Session。省略 `--section` 的会话、Schedule 条目
都落在默认 Section。`--cwd` 省略时用当前目录。Section 只能通过 `project create/update`
管理，没有独立的 `dwo section` 命令；`archive/reorder` 不提供。

## Provider、Skill、Channel 和 WebSocket

~~~text
dwo provider list
dwo provider show <provider> [--json]
dwo provider default [<provider/modelId>] [--reasoning <mode>] [--subagent <provider/modelId>] [--subagent-reasoning <mode>]
dwo provider set <provider> [--name <display>] [--url <baseUrl>] (--api-key-stdin | --api-key-env <ENV>) --model <DISPLAY[/REQ]=FAMILY/MODEL>... [--default <m>] [--default-reasoning <r>] [--subagent <m>]
dwo provider set-key <provider>          # 从 stdin 读取 API Key 加密保存到 secrets/providers/
dwo provider clear-key <provider>
dwo provider remove <provider>
dwo provider apply -f <spec.yaml>
dwo provider export <provider> [-o <spec.yaml>]
dwo skill list|add|remove ...
dwo channel list [--channel <weixin|qq|telegram|feishu|discord|wecom>] [--enabled | --disabled]
dwo channel status <account_id | channel>
dwo channel bind --channel <weixin|qq|telegram|feishu|discord|wecom> [--token-stdin]
dwo channel unbind <account_id>
dwo channel enable <account_id>
dwo channel disable <account_id>
dwo channel set <account_id | channel> [--name <昵称>] [--notify <bool>] [--streaming <bool>] [--replay-turns <0..10>] [--output-mode <last|immediate>]
dwo channel send (--text <text> | --file <path>) [--account <id>]
dwo websocket enable|disable|status
~~~

`dwo provider default` 负责修改默认模型与默认子 Agent 模型；`set` / `apply` / `set-key` / `remove` 可在命令行完整增删和配置 Provider（密钥通过 stdin 读取并以 AES-256-GCM 加密写入 `secrets/providers/<provider>.secret`，不回显明文）。`channel bind --token-stdin` 目前用于从标准输入读取 Discord Bot Token。`websocket status` 只显示
enabled、running、port、mode 四项。详细字段见 [Profile](profile.md)、
[资源](resources.md)、[Channel](channels.md) 和 [WebSocket](websocket.md)。

`channel list` 列出所有已绑定账号（包含 `channel`、`id`、`enabled`、`notify`、`selected_session_id` 等字段）；`status`、`unbind`、`enable`、`disable`、`set`、`send --account` 中的账号 ID 均支持完整 UUID 或唯一短前缀。`channel send` 省略 `--account` 时，在渠道会话（以及由其派生的分叉、子 Agent 和定时任务会话）中会自动回发给来源账号；桌面会话在全系统仅启用一个账号时也会自动路由到该账号。

## Schedule（规划任务）

~~~text
dwo schedule add <TITLE> --prompt <TEXT>
    (--in <DURATION> | --at <TIME> | --cron <EXPR>)
    [--to self|<SESSION-ID>|new|new-each]
    [--project <name|id>] [--section <name|id>] [--cwd <PATH>]
    [--timezone <TZ>] [--model <M>] [--reasoning <R>] [--policy <P>]
    [--session-title <TITLE>] [--disabled] [--json]
dwo schedule list [--all | --project <name|id> | --global] [--json]
dwo schedule status <TITLE> [--project <name|id> | --global] [--json]
dwo schedule history <TITLE> [--limit N] [--project <name|id> | --global] [--json]
dwo schedule pause <TITLE|--all> [...]
dwo schedule resume <TITLE|--all> [...]
dwo schedule delete <TITLE|--all> [--yes] [...]
dwo schedule run <TITLE> [...]
~~~

一次性任务用 `--in` 或 `--at`，周期任务用五段 `--cron`；三者必须且只能提供一个。
`--in` 接受正数的 `s`、`m`、`h`、`d`；`--at` 不带偏移时按 `--timezone` 解释。

`--project`、`--global`、`--cwd` 两两互斥；`--section` 需要 `--project`。

`status`、`pause`、`resume`、`run`、`delete` 不带 scope 时，按名字在 global 和所有项目
中查找；重名时用 `--project` 或 `--global` 消歧。`list --all` 与 `--project`/`--global`
互斥。

目标行为：

| `--to` | 行为 |
| --- | --- |
| `new-each` | 每次触发都新建会话 |
| `new` | 第一次触发新建，之后复用这一条 |
| `<SESSION-ID>` | 永远复用已有会话 |

落点只对 `new`/`new-each` 有意义：`--project <p>` 落在 p 的**默认 Section**；
`--project <p> --section <s>` 落在 s；`--global` 落在未分类。都不给时跟随调用方会话所在的
Project（外部 Shell 调用且没有 scope 时 → global）。Agent 只能暂停、恢复或删除自己创建的条目。
Schema 和触发规则见 [Schedule](schedule.md)。

## ACP

~~~text
dwo acp [--protocol <v1|v2>]
~~~

默认 v2，通过 stdio 与 ACP Client 通信，再经本地 IPC 连接 daemon。
