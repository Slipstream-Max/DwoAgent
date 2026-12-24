# dwo

dwo 是长期运行的 dwoagent Host 和控制 CLI。一个 daemon 持有 profile、Session、Project、
Channel、模型客户端和工具 runtime；CLI 与 ACP 通过本地 IPC 连接，不会各自创建
SessionService。

~~~text
crates/dwo-agent/       binary composition entry point
crates/dwo-cli/         commands, profile initialization, rendering
crates/dwo-host/        long-running state owner and management APIs
crates/dwo-client/      local named-pipe/Unix-socket transport
crates/dwo-server/      remote /acp and /dwo transport
crates/dwo-acp/         ACP v1/v2 adapters
crates/dwo-channels/    message platform adapters
crates/dwo-protocol/    Dwo RPC envelopes and method registry
~~~

只有 dwo serve 构造 Host。外部命令通过 IPC 调用 Host；Channel runtime 在 daemon 内运行，
并复用同一套 Session 和 Project 逻辑。

## 常用命令

~~~text
dwo init [--path <profile-dir>] [--autostart] [--json]
dwo serve
dwo daemon start|stop|status
dwo daemon autostart enable|disable|status
dwo config-show

dwo session list [--all|--sub] [--archived] [--forked]
dwo session prompt <message> [--cwd <path> | --project <name|id> [--section <name|id>]] [--once]
dwo session status [<id>]
dwo session watch [<id>] [--start N] [--end N] [--last N]
dwo session set [<id>] [--title <t>] [--policy <p>] [--model <m>] [--reasoning <r>]
dwo session cancel [<id>]
dwo session archive|unarchive|delete <id>

dwo project list|status|create|update|archive ...

dwo schedule list [--all | --project <id> | --global]
dwo schedule status|history|run <title>
dwo schedule add|pause|resume|delete ...
dwo acp [--protocol v1|v2]
~~~

Agent 创建子会话时不能传 `--cwd`/`--project`/`--section`；子会话固定继承调用方的 cwd、
Project 和 Section。

project create 接收 --cwd <path>，名称可省略；创建时自动得到默认 Section。Project 只管理
pwd、Section、Session assignment、规则文件和 Schedule scope。
Session 通过 assignment 记录到 Project 的 Section，SQLite 中的 Session header 不保存这些属性。

创建 Session 时：

| 参数 | 行为 |
| --- | --- |
| --project <id> | 使用 Project root，并写入 Section assignment |
| --cwd <path> | 使用外部 cwd，不创建 Project |
| 两者都省略 | 在 runtime/workspaces/<session-id> 创建 managed workspace |

子 Session 和 Fork 默认继承父 Session 的 cwd、Project、Section、model 和 policy；
权限只能收紧。--to 继续已有 Session，--from 从 idle Session Fork，两者互斥。

Session 默认是持久 Session；`session prompt --once` 创建的会话在回合结束后自动归档并立即
删除。其余 Session 先 archive 再 delete。
Archive 在 SQLite 中设置 archived 标记；delete 时 Host 清理 Project assignment 并真正删除
SQLite Session 记录和 DWO 管理的 workspace。

## Runtime 布局

~~~text
profile.yaml
resource/prompts/System.md
resource/prompts/AGENTS.md
resource/skills/
resource/models/
resource/providers/
data/dwo.sqlite3
secrets/providers/<provider-id>.secret
secrets/channels/<channel>/<random-uuid>.secret
secrets/channels/pending/<channel>.secret
secrets/websocket.secret
runtime/workspaces/<session-id>/
runtime/attachments/
logs/
~~~

Project 和 Session 持久化细节见 [Project 文件与行为](../../docs/projects.md) 和
[Session 与子 Agent](../../docs/session.md)。旧版 JSON/JSONL 导入工具已移除；
daemon 不扫描或导入旧文件，只会在打开旧 SQLite schema 时自动升级。
Projects 和 Schedules 现在也在 `data/dwo.sqlite3` 中；旧 `runtime/projects`
首次导入后改名为 `*.legacy` 备份。Schedule 不导入旧 YAML。

Project rules 位于 <project.pwd>/AGENTS.md，由 project.rules.get/set 读写。Prompt 使用
profile rules 和当前 cwd 下的 AGENTS.md，不复制规则到 Session。

Project assignment 的 Section 不改变 Session cwd，项目 Session 使用 Project root。Global
Schedule 可以指定 cwd；Project Schedule 使用 Project root。CLI 的 `--to new-each` 每次新建、
`--to new` 首次新建后复用、`--to <session-id>` 继承目标 Session 的 cwd 与 assignment。

Windows 使用 named pipe；桌面安装器通过用户登录启动项拉起隐藏的 daemon。macOS 使用 Unix
domain socket。`serve` 保持前台运行，由调用方管理后台生命周期。完整命令与 schema 见
[docs/cli.md](../../docs/cli.md)、[docs/projects.md](../../docs/projects.md) 和
[docs/schedule.md](../../docs/schedule.md)。
