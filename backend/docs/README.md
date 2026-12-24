# 赤铎文档

每个主题只有一个主文档。根目录 [README](../README.md) 只负责安装和最小配置；详细内容按下面
的职责拆分。

| 文档 | 内容 |
| --- | --- |
| [Profile 配置](profile.md) | profile.yaml 全部字段、默认值、Provider、Channel 字段和资源目录 |
| [模型与 Provider](models.md) | Model List、新增模型、模型能力和支持范围 |
| [Prompt 与 Skill](resources.md) | Prompt/Rule、Skill 目录、优先级和资源热加载 |
| [Channel 配置与行为](channels.md) | 微信、QQ、飞书、Telegram、Discord、企业微信的配置、绑定和消息行为 |
| [CLI 命令参考](cli.md) | dwo 的全部命令，按资源分类 |
| [Daemon 生命周期](daemon.md) | 后台启动、信号与停止、Windows/Linux/macOS 开机自启 |
| [Project 与 Workspace](projects.md) | Project、Section、Session assignment、规则文件和 Workspace 容错 |
| [Schedule（规划任务）](schedule.md) | 一次性与周期计划、目标会话、状态、历史和无人值守行为 |
| [Slash Commands](slash-commands.md) | ACP 和消息平台中的 / 命令 |
| [ACP 连接](acp.md) | ACP Client 配置、v1/v2 和输入输出能力 |
| [WebSocket 连接](websocket.md) | 统一 WebSocket 入口、Token、TLS 和远程连接 |
| [本地 IPC](ipc.md) | 每用户端点与实例锁、Windows DACL / Unix 0600、旧端点升级 |
| [Session 与子 Agent](session.md) | 创建、继续、Fork、临时子 Agent、按需加载和持久化 |
| [Agent 工具](tools.md) | run_task、manage_task、read_file、file_edit、todo、wait、子 Agent 和权限 |
| [API 说明](api.md) | ACP 与 Management RPC 的边界、方法和事件 |

源码级 Rust API 另见 [dwo-protocol](../crates/dwo-protocol/README.md)、
[dwo-host](../crates/dwo-host/README.md) 和
[dwo-agent-service](../crates/dwo-agent-service/README.md)。
