<h1 align="center">
  <img src="desktop/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_128.png" alt="" width="60" valign="middle" /> 赤铎 DwoAgent
</h1>

<p align="center">
  <a href="https://github.com/Slipstream-Max/DwoRelease/releases/latest"><img alt="下载最新版本" src="https://img.shields.io/github/v/release/Slipstream-Max/DwoRelease?label=download&amp;color=376CB8" /></a>
  <a href="backend/README.md"><img alt="Rust 后端" src="https://img.shields.io/badge/runtime-Rust-82542F" /></a>
  <a href="desktop/README.md"><img alt="Flutter 客户端" src="https://img.shields.io/badge/client-Flutter-2378A2" /></a>
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-Apache--2.0-256449" /></a>
</p>
<p align="center"><a href="README.md">English</a> · <b>简体中文</b></p>

<h2 align="center">在电脑上开工，拿起手机接着聊。</h2>
<p align="center">
  赤铎是运行在你自己电脑上的个人 Agent。让它改一段代码，分屏看它改了哪些文件，关掉窗口让测试继续跑。出门后用手机接回同一段会话，查看结果、补充要求或处理审批。
</p>
<h3 align="center">
  <a href="https://github.com/Slipstream-Max/DwoRelease/releases/latest">下载赤铎</a> · <a href="#快速上手">快速上手</a> · <a href="BUILD.md">从源码构建</a>
</h3>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/workspace-zh-dark.png" />
    <img src="media/workspace-zh-light.png" width="100%" alt="左侧讨论如何预览 CSV 导入，右侧检查同一轮改动的代码和测试" />
  </picture>
</p>

## 可以用赤铎做什么

<table>
<tr>
<td width="48%" valign="middle">

### 让一件事持续做下去

在模型菜单里打开「持续执行」，让 Agent 等待构建结果、排查失败并继续验证。模型名旁的 ∞ 表示当前会话已开启持续执行。思维强度仍可单独选择，也可以随时叫停。

[了解持续执行机制](backend/docs/session.md#persistent-持续执行模式)

</td>
<td width="52%" align="center">
  <img src="media/mode-zh-light.png" width="215" alt="思维强度为 Max，持续执行已开启" />
</td>
</tr>
<tr>
<td width="48%" valign="middle">

### 把重复的事交给规划任务

每天早上整理昨天合入的代码，或每半小时检查一次导入测试。选择项目和目标会话，在时间线上查看什么时候执行，点开记录就能追溯每次的结果。

[配置规划任务](backend/docs/schedule.md)

</td>
<td width="52%" align="center">
  <img src="media/timeline-zh-light.png" width="100%" alt="规划任务时间线上的代码摘要、周报和导入回归测试" />
</td>
</tr>
<tr>
<td width="48%" valign="middle">

### 在常用的聊天工具里接着聊

接入微信、QQ、飞书、Telegram、Discord 或企业微信，选择账号要连接的会话。用手机补一句要求，回到电脑还能看到完整的上下文和文件改动。

[连接消息渠道](backend/docs/channels.md)

</td>
<td width="52%" align="center">
  <img src="media/channels-zh-light.png" width="100%" alt="六种消息渠道的账号与连接状态" />
</td>
</tr>
</table>

### 同一段会话，多种工作方式

- **边聊边检查。** 把文件修改、终端和时间线拖到会话旁边，逐轮查看实际改动。[工作区与分屏](desktop/docs/workspace-and-features.md)
- **让子 Agent 分工。** 一边追踪调用路径，一边检查测试覆盖，结果回到主会话。[会话与协作](backend/docs/session.md)
- **自己选模型。** 配置服务地址和模型，为不同会话选择合适的思维强度。[模型与服务商](backend/docs/models.md)
- **接入自己的工具。** 编辑器可以通过 ACP 连接，也可以使用 Dart RPC 客户端，或把 Rust 会话服务嵌入自己的应用。[ACP](backend/docs/acp.md) · [Dart 客户端](desktop/packages/dwo_rpc/README.md) · [Rust 会话服务](backend/crates/dwo-agent-service/README.md)

## 快速上手

1. 为 Windows、macOS 或 Linux [下载安装包](https://github.com/Slipstream-Max/DwoRelease/releases/latest)。任务运行时保持主机唤醒。需要在手机上使用时，[配对一台运行中的主机](desktop/docs/mobile.md)。
2. 在赤铎里配置模型服务，选择一个项目目录。第一次使用建议选择「确认」权限模式，先看清要执行的操作。
3. 从一个具体的问题开始，例如「这个项目在哪里校验 CSV 文件？帮我找出调用路径和对应的测试。」

后台服务运行、模型配置完成且 `dwo` 在 PATH 中时，也可以直接从终端开始。

```sh
dwo daemon status
dwo session prompt --cwd . "找出 CSV 导入的调用路径和相关测试。"
dwo session list
```

会话和工具进程由主机上的 Rust 服务管理，关闭客户端后仍可继续运行。模型请求会发给你配置的服务商。连接敏感项目之前，请先查看[配置与权限](backend/docs/profile.md)。源码可能包含最新安装包尚未提供的功能。

## 仓库结构

| 目录 | 内容 | 文档 |
| --- | --- | --- |
| [backend](backend/) | Rust 后台服务、CLI、会话运行时、工具、消息渠道和连接组件 | [后端文档](backend/docs/README.md) · [命令参考](backend/docs/cli.md) |
| [desktop](desktop/) | Flutter 桌面及移动客户端、通用 UI 组件、Dart RPC | [前端文档](desktop/docs/README.md) · [移动端](desktop/docs/mobile.md) |

截图来自客户端使用示例数据时的界面。

[构建与测试](BUILD.md) · [参与贡献](CONTRIBUTING.md) · [安全反馈](SECURITY.md) · [第三方声明](THIRD_PARTY_NOTICES.md)

## 许可与署名

DwoAgent 自有的 Rust 后端和 Flutter 客户端代码采用 [Apache-2.0](LICENSE)，允许商用。分发改版时，请附上许可证，在修改过的文件中显著标明修改，并保留 [NOTICE](NOTICE) 中适用的署名。可以把 NOTICE 文件放进安装包，也可以把署名放在随附文档、源码或产品通常展示第三方声明的位置。

向客户介绍改版来源时，可以这样写。

> 本产品基于 Slipstream-Max 开发的 DwoAgent（赤铎）修改而来。

第三方代码、字体和其他素材的授权见[第三方声明](THIRD_PARTY_NOTICES.md)。
