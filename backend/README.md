# 赤铎 Dwo Agent

<p align="center">
  <a href="https://www.rust-lang.org/"><img src="https://img.shields.io/badge/Rust-000000?style=for-the-badge&amp;logo=rust&amp;logoColor=white" alt="Rust"></a>
  <a href="https://github.com/Slipstream-Max"><img src="https://img.shields.io/badge/Built%20by-Slipstream__Max-B7410E?style=for-the-badge&amp;logo=github&amp;logoColor=white" alt="Built by Slipstream_Max"></a>
</p>

<p align="center">
  <strong>小巧、常驻设备、支持所有必须功能的最简Agent</strong>
</p>

## 🤔 为什么做了赤铎

一直想要一个能常驻在设备上的 Agent——体积小、性能好、功能完整，随叫随到。可看了一圈现成的，总觉得差点意思。

OpenClaw 功能很全，代价是常驻内存、组件数量和整体复杂度也跟着上去了：CLI、Web UI、gateway 和 runtime 全塞在一个大项目里，想把 Agent core 单独拎出来，牵一发动全身。另一头呢，很多轻量的 claw 项目只做了最基本的 agent loop——session、skills、子agent、权限、消息渠道、多端协作，这些日常真要用起来的东西却没补齐。各种厂商成熟的 Agent 呢？确实好用，可一切都已经定型，想从头调 system prompt、工具和存储，也得脱层皮。🫠

于是就有了赤铎：保留日常使用需要的功能：多平台互联、工具支持、子agent，克制但是必要的工具集合，提供了配置prompt，工具的接口。用户只需要稍加配置就能作为长期使用的个人 Agent。而我们的core和上层的抽象解耦，可以剥离开，方便继续开发和做实验。

按需拼装——单独用也行，组合起来就是一个完整的个人 Agent。✨

## ✨ 特点

| 亮点 | 说明 |
| --- | --- |
| **Rust 原生实现** | daemon 和 agent loop 运行在同一个原生二进制中，基础 daemon 实际常驻内存约 `6 MB`，也能处理多个并行 session。内存占用会随活跃 session、channel 连接变化。 |
| **克制的内置工具** | 根会话内置 `run_task`、`manage_task`、`read_file`、`file_edit`、`rest`、`todo`、`genui_page`、`run_subagent`、`manage_subagent` 与 `a2a`；子 Agent 仅暴露最小工作工具集（`readonly=true` 时移除 `file_edit`）；更多能力通过 skills 和外部命令按需扩展。 |
| **模型与 Provider** | 内置 OpenAI、Claude、Gemini、DeepSeek、Grok、Qwen、Kimi、智谱、腾讯混元（Hy4）等 9 个模型家族与官方 Provider 预设，统一走 Responses API；本地工具与 Provider 托管工具（如 Web Search）可在同一轮并存并回放；支持按模型配置 `promptCacheKey`、文件引用传图及辅助任务模型（标题/摘要）。 |
| **多平台接入** | 桌面端通过每用户隔离的本地 IPC 或单一加密 WebSocket 直接连接 daemon，同一连接承载 Management RPC v4 与 ACP v2 聊天；外部 IDE 使用 ACP stdio 桥接；微信、QQ、飞书、Telegram、Discord、企业微信六大消息平台通过渠道适配接入（支持多账号与跨会话主动推送）。 |
| **多端接力** | 同一个 session 可以同时被 CLI、ACP 和各个 channel 使用：任意已连接端点都能查看进度、取消任务、处理权限请求和继续发消息；运行中的新消息按 FIFO 排队，在模型响应或工具调用边界加入当前 turn，且用户插话会立即将等待中的任务/子 Agent/多路 `rest` 转入后台返回 `user_steer`（不中断底层执行）。 |
| **子 Agent 与 A2A** | 根会话通过内置 `run_subagent` / `manage_subagent` 委派子 Agent（支持 `readonly` 只读探索、`fork` 共享前缀缓存，结果自动回传），并通过 `a2a`（`list`/`send`/`reply`）与同工作区活跃兄弟会话协作；`env_watcher` 按边沿注入活跃兄弟会话，`file_edit` 内置乐观读后写脏检查，A2A 在结束前会提醒处理尚未回复的请求。 |
| **Project 与 Section** | Project 持久化工作路径、Section 和 Session assignment。Schedule 按 project 或 global scope 保存。 |
| **Schedule 规划任务** | 每个 Project 有独立的一次性或 cron 计划、目标会话和执行历史；按无人值守方式运行，超时自动取消，需要人工确认的权限请求自动拒绝。 |
| **[Persistent 持续执行](docs/session.md#persistent-持续执行模式)** | 用 `--persistent` 按会话开启，支持运行中切换。模型收到滚动时间预算和低频报时，可用 `rest` 等待外部事件。 |
| **持久化会话与上下文** | 模型上下文与完整 transcript 分开存放在 `database/dwo.sqlite3`；支持到达硬压缩线前的后台提前预压缩，上下文压缩和模型切换都不会丢原始记录。 |
| **两种权限模式与机密保护** | `full_access` 适合可信环境，`confirm` 会请求确认；子 Agent 只能收紧、不能放宽。API Key、渠道凭据与 WebSocket Token 使用本机绑定密钥的 AES-256-GCM 信封加密保存于 `secrets/*.secret`。 |
| **文件化配置** | system prompt、`AGENTS.md`、skills、模型目录与 Provider 覆写都放在固定目录里，改完由 watcher 热加载进现有 session。 |
| **可嵌入 Core** | `dwo-agent-service` 是独立的 session 运行时，暴露 session、repository、model、event 和 config API；宿主二进制通过本地 IPC 托管它，并把 ACP、微信等入口适配进来，桌面应用、IDE、服务端程序或实验项目都可以直接复用。 |

## 安装

需要 Rust 1.95 或更新版本，以及模型服务的 API Key。

~~~bash
# Run from the monorepo root.
cd backend
cargo build --release -p dwo-agent
~~~

Windows PowerShell：

~~~powershell
$env:DEEPSEEK_API_KEY = "your-key"
.\target\release\dwo.exe init
.\target\release\dwo.exe daemon start
.\target\release\dwo.exe daemon status
~~~

macOS / Linux：

~~~bash
export DEEPSEEK_API_KEY="your-key"
./target/release/dwo init
./target/release/dwo daemon start
./target/release/dwo daemon status
~~~

[桌面客户端发行包](https://github.com/Slipstream-Max/DwoRelease/releases/latest)。CLI 的 `init` 默认只准备 Profile，
不会安装自身、修改 PATH 或注册自启动；可显式加 `--autostart`。Windows ARM64 必须在 Visual Studio Developer
PowerShell 中执行 Cargo，确保 ring 等原生依赖能找到 ARM64 C 工具链。

## 最小配置

已有 `~/.dwoagent/profile/profile.yaml` 时继续使用原目录。新安装的默认 Profile 位于
Windows `%LOCALAPPDATA%\DwoAgent\profile`、Linux `$XDG_DATA_HOME/dwoagent/profile`
（默认 `~/.local/share/dwoagent/profile`），或 macOS `~/.dwoagent/profile`。
配置文件名统一为 `profile.yaml`：

~~~yaml
policyMode: confirm
context:
  compactionTriggerRatio: 0.7
model:
  default:
    model: deepseek/deepseek-v4-pro
  providers:
    deepseek:
      apiKeyEnv: DEEPSEEK_API_KEY
~~~

修改后检查：

~~~text
dwo config-show
dwo daemon status
~~~

完整字段、默认值和目录结构见 [Profile 配置](docs/profile.md)。新增模型和声明能力见
[模型与 Provider](docs/models.md)。

## 开始使用

从终端提交任务：

~~~text
dwo session prompt "检查这个项目并说明结构" --cwd <path>
dwo session list
dwo session watch <session-id>
~~~

其他入口：

| 入口 | 文档 |
| --- | --- |
| IDE / ACP Client | [ACP 连接](docs/acp.md) |
| 微信、QQ、飞书、Telegram、Discord、企业微信 | [Channel 配置与行为](docs/channels.md) |
| 远程 ACP / Management RPC | [WebSocket 连接](docs/websocket.md) |
| 所有 CLI 命令 | [CLI 命令参考](docs/cli.md) |

完整文档目录见 [docs/README.md](docs/README.md)。

## 开发

~~~powershell
cargo fmt --all
cargo test --workspace
~~~

Windows ARM64 请在 Visual Studio Developer PowerShell 中运行以上命令。

[Apache-2.0](../LICENSE) · [项目署名](../NOTICE) · [第三方声明](../THIRD_PARTY_NOTICES.md)
