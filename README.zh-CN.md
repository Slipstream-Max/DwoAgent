<h1 align="center">
  <a href="https://github.com/Slipstream-Max/DwoAgent"><img src="desktop/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_128.png" alt="赤铎 DwoAgent" width="64" valign="middle" /></a> 赤铎 DwoAgent
</h1>

<p align="center">
  <a href="https://github.com/Slipstream-Max/DwoRelease/releases/latest"><img src="https://img.shields.io/github/v/release/Slipstream-Max/DwoRelease?style=flat&amp;label=%E4%B8%8B%E8%BD%BD&amp;color=2563EB" alt="下载最新版本" /></a>
  <a href="backend/README.md"><img src="https://img.shields.io/badge/Rust%20%E6%A0%B8%E5%BF%83-~6--10%20MB-82542F?style=flat" alt="Rust 核心 ~6-10 MB" /></a>
  <a href="https://arena.frontierharness.org/deepseek-v4.1-flash-1017/"><img src="https://img.shields.io/badge/FrontierHarness%20Arena-92.0%25%20%7C%2011m%2036s-16A34A?style=flat" alt="FrontierHarness Arena 92.0% 通过率" /></a>
  <a href="desktop/README.md"><img src="https://img.shields.io/badge/Flutter-%E6%A1%8C%E9%9D%A2%E7%AB%AF%20%26%20%E7%A7%BB%E5%8A%A8%E7%AB%AF-02569B?style=flat" alt="Flutter 桌面端与移动端" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-256449?style=flat" alt="Apache-2.0 许可证" /></a>
  <img src="https://img.shields.io/badge/Windows%20%7C%20macOS%20%7C%20Linux%20%7C%20Android%20%7C%20iOS-4493F8?style=flat" alt="支持平台" />
</p>

<p align="center">
  <sub><a href="README.md">English</a> · <b>简体中文</b></sub>
</p>

<h2 align="center">令有所达，事有所成</h2>

<p align="center">
  Apache-2.0 开源。赤铎的本质是一个<strong>极小、轻量常驻（~6–10 MB）、高性能的原生 Rust Agent 核心</strong>，配合<strong>克制简约的工具设计</strong>与<strong>无限互联架构</strong>（六大主流 IM、内置远程隧道、局域网加密 WebSocket、移动端与 ACP）；上层搭配 Flutter 跨平台工作台，提供<strong>规划任务与甘特时间线、分屏 / 独立窗 / 桌面小窗 / 自由窗以及实时生成 UI（GenUI）</strong>。
</p>

<h3 align="center">
  <a href="#安装与下载"><ins>下载赤铎</ins></a> &nbsp;·&nbsp; <a href="#benchmark-评测表现"><ins>Arena 92.0% 评测</ins></a> &nbsp;·&nbsp; <a href="BUILD.md"><ins>从源码构建 →</ins></a>
</h3>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/workspace-zh-dark.png" />
    <img src="media/workspace-zh-light.png" width="960" alt="赤铎桌面工作台中，左侧会话排查订单接口延迟，右侧对比加缓存前后的 P95 曲线" />
  </picture>
</p>

---

## 核心理念与亮点

<table>
<tr>
<td width="48%" valign="middle">

### 极小、轻量常驻、高性能

守护进程、Agent 循环、SQLite 存储与工具引擎全部编译为单一原生 Rust 二进制，基础常驻仅约 **6–10 MB**（相比动辄 ~1 GB 的 Electron/Node 方案轻量百倍）。窗口可以随时关闭，后台任务、脱离终端与规划任务照常运行。依靠 SQLite 惰性引用、流式定长请求编码与 5 分钟空闲 Actor 回收，长期常驻依然轻快稳健。

[后端文档](backend/docs/README.md) · [守护进程生命周期 →](backend/docs/daemon.md)

</td>
<td width="52%" align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/core-zh-dark.png" />
    <img src="media/core-zh-light.png" width="100%" alt="会话展开 dwo daemon status 的输出，确认后台服务和六个规划任务仍在运行" />
  </picture>
</td>
</tr>
<tr>
<td width="48%" valign="middle">

### 简约克制的工具设计

拒绝把几十个脆弱臃肿的专用工具塞进上下文。赤铎围绕极简高可靠原语构建：交互与后台 Shell（`run_task` / `manage_task`，支持 0 秒插话后台化与退出自动唤醒）、批量 `read_file`、带乐观脏读保护的结构化 `file_edit`、`todo`、统一多路等待 `rest`、`genui_page`，以及并发子 Agent（仅暴露最小 5 项工具）与根会话 `a2a`。其余能力通过热加载 **Skills** 与外部命令按需扩展——这也是 **Arena 92.0% 通过率与速度第 1** 的根本底座。

[工具说明](backend/docs/tools.md) · [Prompt 与 Skills →](backend/docs/resources.md)

</td>
<td width="52%" align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/tools-zh-dark.png" />
    <img src="media/tools-zh-light.png" width="100%" alt="定制页的技能列表，可以分别启用或停用文档、看板和发布说明等技能" />
  </picture>
</td>
</tr>
<tr>
<td width="48%" valign="middle">

### 无限互联：IM、远程隧道、WebSocket 与 ACP

无需公网 IP，一个人可从同一桌面同时操控本机、远程机与公司机，整个团队也能共用同一台后台：

- **六大主流 IM**：原生接入微信、QQ、飞书、Telegram、Discord、企业微信（多账号、跨会话主动推送、`/watch` 与 `/allow`）
- **内置跨网远程隧道（`dwo-connect`）**：内置 **Iroh (QUIC)**、**EasyTier (P2P Mesh)** 与 **OpenTunnel (WSS)**，自带证书指纹校验与主机审批
- **局域网直连与加密 WebSocket**：桌面多机切换，以及 **Android / iOS** 扫码配对、**灵动岛 / 流体云实时进度**与经授权的**手机远程终端**
- **ACP 协议支持**：支持 `stdio` 与 WebSocket 桥接，外部 IDE 与第三方编辑器直连同一后台

[消息渠道](backend/docs/channels.md) · [远程隧道](backend/connect/README.md) · [移动端](desktop/docs/mobile.md) · [ACP 接入 →](backend/docs/acp.md)

</td>
<td width="52%" align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/connect-zh-dark.png" />
    <img src="media/connect-zh-light.png" width="100%" alt="手机端的六个消息频道及其绑定和启用状态" />
  </picture>
</td>
</tr>
</table>

### 自动化规划任务与甘特时间线

把每日和周期工作交给无人值守计划——早间合入代码摘要、每 30 分钟回归测试、或一次性交付提醒。选定项目、目标会话与 Cron 周期，在 3 天 / 周甘特图时间线上对齐跨项目日程并追溯每次执行记录。

[配置规划任务 →](backend/docs/schedule.md)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/timeline-zh-dark.png" />
    <img src="media/timeline-zh-light.png" width="866" alt="规划任务的周视图，六条任务按执行时间、重复周期和当前进度排列" />
  </picture>
</p>

### 分屏、独立窗、小窗与自由窗

工作区形态随任务自由切换，彻底告别固定四格限制：拖放任意标签即可上下左右嵌套**自由分屏**；在**自由窗**里按需并排打开对话、逐轮文件修改 Diff、运行终端、时间线、产物与文件/文件夹；把监控看板弹出为可缩放的**独立置顶窗口**；或一键收拢为贴边悬停的**桌面小窗**（紧凑态 / 侧边聊天态），不遮挡手头工作也能随时追问与切换话题。

[工作区与窗口指南 →](desktop/docs/workspace-and-features.md)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/split-zh-dark.png" />
    <img src="media/split-zh-light.png" width="960" alt="三个窗格同时显示 CSV 导入预览的会话、文件修改和测试结果" />
  </picture>
</p>

### 生成 UI（GenUI），即时交互看板

把 Agent 的任意回答变成原生交互界面——实时 CPU/GPU 占用曲线、统计看板、离线地图、可编辑表格，以及能直接回传本会话的表单。内置 3 套组件库共 **179 个原生组件**（通用库 82 · Dashboard 46 · Intelligent UI 51），支持本地文件 / HTTP 定时轮询、保存为长期看板（`genui_page`）、独立置顶浮窗与跨设备表单状态同步。

[生成 UI 文档 →](desktop/docs/openui.md)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/genui-zh-dark.png" />
    <img src="media/genui-zh-light.png" width="800" alt="GenUI 主机监控看板展示处理器和内存曲线、磁盘分布与进程表" />
  </picture>
</p>

**更多开箱即用能力：**

- **[持续执行模式（∞）](backend/docs/session.md#persistent-持续执行模式)**：会话级独立开关（与模型、思维强度解耦），提供 24 小时软预算自动跟进构建、排查失败并完成验证，随时可插话或叫停。
- **[`/btw` 临时提问](desktop/docs/workspace-and-features.md)**：随时开启旁路提问标签并独立选模型，基于当前上下文快照快速追问，不打断、不污染主线程。
- **[逐轮会话时间线](desktop/docs/chat-and-performance.md)**：沿时间线回看工具调用、Agent 间对话与每轮 Diff；支持就地编辑重绕或从任意消息分叉新分支。
- **[项目看板与规则热加载](backend/docs/projects.md)**：按项目与自定义分区管理会话、置顶重要话题，可视化编辑 `AGENTS.md`、`System.md` 与 Skills 并实时热生效。
- **[后台提前预压缩](backend/docs/models.md#能力和上下文)**：模型上下文与完整 SQLite 记录分离存储，到达硬压缩线前在后台无感预压缩，切换模型也不丢原始历史。
- **[本地语音识别](desktop/docs/chat-and-performance.md)**：内置端侧离线 ASR 语音听写（ONNXRuntime / X-ASR），输入框开口即转文字。
- **[本地加密与分级权限](backend/docs/profile.md)**：API Key、渠道凭据与隧道种子均使用本机绑定密钥 **AES-256-GCM** 信封加密，配合 `confirm` / `full_access` 权限边界（子 Agent 只能收紧）。
- **[并行子 Agent 与 A2A 直聊](backend/docs/session.md)**：一次并发派出 1–8 个子 Agent（支持 `readonly` 与复用前缀缓存的 `fork`），已有根会话间也能直接发信协作。

---

## Benchmark 评测表现

极简高效的 Rust 运行时 + 克制工具集 + 后台预压缩与前缀缓存友好设计，直接转化为硬核评测成绩。

在 **[FrontierHarness Arena · DeepSeek-V4.1-Flash-1017 榜单](https://arena.frontierharness.org/deepseek-v4.1-flash-1017/)**（`frontier-harness-eval-lite@v1.0.0`，25 道工程任务 × 每题 4 次 = 100 次计分，推理强度 `max`，核验记录见 [Arena #82](https://github.com/frontier-harness-eval/arena/issues/82#issuecomment-7850579611)）中：

- **92.0% 通过率（92 / 100）**——在排除其他社区提交、对比榜单全部 22 个主流官方 Harness 时位列 **第 1**。
- **每题平均 11 分 36 秒（每通过 12 分 37 秒）**——对比全部 22 个主流官方 Harness 速度 **第 1**（比最快官方方案 ZCode 快约 **21%**，每通过用时比 OpenCode v2 与 Claude Code 快约 **44%**）。
- **每题平均成本 \$0.060（每通过 \$0.065）**——稳居成本与通过率的帕累托前沿。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/arena-zh-dark.png" />
    <img src="media/arena-zh-light.png" width="900" alt="DwoAgent 与四个官方方案的 Arena 结果，DwoAgent 通过 92 次，平均用时 11 分 36 秒" />
  </picture>
</p>

| Harness 方案 | 通过率 | 每题平均用时 | 每通过用时 | 每题平均成本 |
| :--- | :---: | :---: | :---: | :---: |
| **★ DwoAgent**（`v1.0.17`） | **92.0%**（92/100） | **11 分 36 秒** | **12 分 37 秒** | **\$0.060** |
| OpenCode v2 | 89.0%（89/100） | 20 分 41 秒 | 23 分 14 秒 | \$0.050 |
| ZCode | 88.0%（88/100） | 14 分 44 秒 | 16 分 45 秒 | \$0.044 |
| mini-SWE-agent | 87.0%（87/100） | 14 分 58 秒 | 17 分 12 秒 | \$0.056 |
| KimiCode | 87.0%（87/100） | 15 分 54 秒 | 18 分 17 秒 | \$0.059 |
| Cline CLI | 85.0%（85/100） | 17 分 55 秒 | 21 分 04 秒 | \$0.060 |
| DSH Code | 85.0%（85/100） | 19 分 49 秒 | 23 分 19 秒 | \$0.071 |
| Claude Code | 84.0%（84/100） | 18 分 34 秒 | 22 分 06 秒 | \$0.056 |
| Hermes Agent | 81.0%（81/100） | 17 分 59 秒 | 22 分 12 秒 | \$0.100 |
| Codex CLI | 80.0%（80/100） | 20 分 57 秒 | 26 分 11 秒 | \$0.046 |

<sub>数据取自 <a href="https://arena.frontierharness.org/deepseek-v4.1-flash-1017/">FrontierHarness Arena</a>（`lite.json`），图中对比 DwoAgent 和通过率最高的四个官方方案，表格列出更多官方方案；完整 37 组方案及每题轨迹可直接访问原榜单查看。</sub>

---

## 支持的模型、连接协议与平台

内置 **9 大模型家族**、**30 个官方 Provider 预设**，并兼容**任意 OpenAI Responses API 网关**——填入你自己的 API Key 即可使用，并按会话自由调节推理强度。

<p>
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=openai.com&amp;sz=64" alt="OpenAI" width="16" valign="middle" /> OpenAI</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=claude.ai&amp;sz=64" alt="Claude" width="16" valign="middle" /> Claude</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=deepmind.google&amp;sz=64" alt="Gemini" width="16" valign="middle" /> Gemini</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=deepseek.com&amp;sz=64" alt="DeepSeek" width="16" valign="middle" /> DeepSeek</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=x.ai&amp;sz=64" alt="Grok" width="16" valign="middle" /> Grok</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=qwen.ai&amp;sz=64" alt="通义千问 Qwen" width="16" valign="middle" /> Qwen</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=kimi.com&amp;sz=64" alt="Kimi" width="16" valign="middle" /> Kimi</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=z.ai&amp;sz=64" alt="智谱 GLM" width="16" valign="middle" /> 智谱 GLM</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=hunyuan.tencent.com&amp;sz=64" alt="腾讯混元" width="16" valign="middle" /> 腾讯混元</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd>+ 任意 Responses API</kbd></a>
</p>

**消息渠道、隧道与接入方式：**

<p>
  <a href="backend/docs/channels.md"><kbd><img src="desktop/assets/images/channel-wechat.svg" alt="微信" width="16" valign="middle" /> 微信</kbd></a> &nbsp;
  <a href="backend/docs/channels.md"><kbd><img src="desktop/assets/images/channel-qq.svg" alt="QQ" width="16" valign="middle" /> QQ</kbd></a> &nbsp;
  <a href="backend/docs/channels.md"><kbd><img src="desktop/assets/images/channel-feishu.png" alt="飞书" width="16" valign="middle" /> 飞书</kbd></a> &nbsp;
  <a href="backend/docs/channels.md"><kbd><img src="desktop/assets/images/channel-telegram.svg" alt="Telegram" width="16" valign="middle" /> Telegram</kbd></a> &nbsp;
  <a href="backend/docs/channels.md"><kbd><img src="desktop/assets/images/channel-discord.svg" alt="Discord" width="16" valign="middle" /> Discord</kbd></a> &nbsp;
  <a href="backend/docs/channels.md"><kbd><img src="desktop/assets/images/channel-wecom.svg" alt="企业微信" width="16" valign="middle" /> 企业微信</kbd></a> &nbsp;
  <a href="backend/connect/README.md"><kbd>Iroh / EasyTier / OpenTunnel</kbd></a> &nbsp;
  <a href="backend/docs/websocket.md"><kbd>局域网 / WSS</kbd></a> &nbsp;
  <a href="backend/docs/acp.md"><kbd>ACP 编辑器</kbd></a> &nbsp;
  <a href="backend/docs/cli.md"><kbd>dwo CLI</kbd></a>
</p>

---

## 安装与下载

### 桌面端 — Windows、macOS、Linux

- **[前往 Releases 下载最新版](https://github.com/Slipstream-Max/DwoRelease/releases/latest)** — 提供完整安装包与 SHA-256 校验文件：
  - **Windows**：`x64` / `ARM64` 安装程序（`.exe`）
  - **macOS**：Apple Silicon `ARM64`（`.dmg`）
  - **Linux**：Debian / Ubuntu `x64` / `ARM64`（`.deb`）

### 移动端 — Android、iOS

通过局域网或内置远程隧道与电脑主机扫码配对，随时通过灵动岛 / 流体云跟进实时进度、处理权限审批、打开手机远程终端或下载生成文件。

- **Android：** [前往最新 Release 下载 APK](https://github.com/Slipstream-Max/DwoRelease/releases/latest)（Android 7.0+，ARM64）
- **iOS：** [加入 TestFlight 测试](https://testflight.apple.com/join/2jZuTccJ)（iOS 15+，限 10,000 人） · [手机配对指南](desktop/docs/mobile.md)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/inbox-zh-dark.png" />
    <img src="media/inbox-zh-light.png" width="31%" alt="手机收件箱按待处理、运行中和已完成归类主机上的任务" />
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/approve-zh-dark.png" />
    <img src="media/approve-zh-light.png" width="31%" alt="手机端审批弹窗显示需要确认的订单接口测试命令" />
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/mobile-zh-dark.png" />
    <img src="media/mobile-zh-light.png" width="31%" alt="手机端的订单接口会话中，表格列出加缓存前后的延迟、错误率和请求数" />
  </picture>
</p>

### 命令行快速上手

后台服务运行、模型配置完成且 `dwo` 在 `PATH` 中时，也可以直接从终端驱动同一套持久会话：

```sh
dwo daemon status
dwo session prompt --cwd . "找出 CSV 导入的调用路径和相关测试。"
dwo session list
```

> 会话和工具进程由主机上的 Rust 守护进程管理，关闭前端窗口不会中断正在运行的任务。模型请求直连你自行配置的服务商；连接敏感项目前请先查看[配置与权限](backend/docs/profile.md)。

---

## 仓库结构与开发

希望从源码编译、运行测试或嵌入 Rust 运行时？请查看 **[BUILD.md](BUILD.md)** 与 **[CONTRIBUTING.md](CONTRIBUTING.md)**。

| 目录 | 内容 | 文档入口 |
| :--- | :--- | :--- |
| **[backend/](backend/)** | Rust 守护进程（`dwo`）、CLI、会话运行时、极简工具集、六大渠道适配、ACP 与 `dwo-connect` 隧道 | [后端文档](backend/docs/README.md) · [命令参考](backend/docs/cli.md) · [Rust 会话服务](backend/crates/dwo-agent-service/README.md) |
| **[desktop/](desktop/)** | Flutter 桌面及移动客户端、GenUI 三套组件库、分屏/独立窗/小窗/自由窗、本地 ASR 与 Dart RPC | [前端文档](desktop/docs/README.md) · [生成 UI](desktop/docs/openui.md) · [移动端](desktop/docs/mobile.md) · [Dart RPC](desktop/packages/dwo_rpc/README.md) |

[构建与测试](BUILD.md) · [参与贡献](CONTRIBUTING.md) · [安全反馈](SECURITY.md) · [第三方声明](THIRD_PARTY_NOTICES.md)

<sub>截图由 Flutter 客户端实际渲染。界面演示使用示例会话和数据，评测图使用上文引用的 Arena 数据。源码可能包含最新安装包尚未发布的功能。</sub>

---

## 许可与署名

DwoAgent 自有的 Rust 后端和 Flutter 客户端代码采用 **[Apache-2.0](LICENSE)** 协议开源，允许商用、修改和闭源分发。分发改版时，请附上许可证，在修改过的文件中显著标明修改，并保留 **[NOTICE](NOTICE)** 中适用的署名（例如放进安装包的 `NOTICE` 文件、随附文档、源码或产品展示第三方声明的位置）。

向客户介绍改版来源时，可参考如下写法：

> 本产品基于 Slipstream-Max 开发的 DwoAgent（赤铎）修改而来。

第三方代码、字体、地图与其他素材的授权条款见 **[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)**。
