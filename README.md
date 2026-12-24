<h1 align="center">
  <img src="desktop/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_128.png" alt="" width="60" valign="middle" /> DwoAgent
</h1>

<p align="center">
  <a href="https://github.com/Slipstream-Max/DwoRelease/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/Slipstream-Max/DwoRelease?label=download&amp;color=376CB8" /></a>
  <a href="backend/README.md"><img alt="Rust runtime" src="https://img.shields.io/badge/runtime-Rust-82542F" /></a>
  <a href="desktop/README.md"><img alt="Flutter client" src="https://img.shields.io/badge/client-Flutter-2378A2" /></a>
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/badge/license-Apache--2.0-256449" /></a>
</p>
<p align="center"><b>English</b> · <a href="README.zh-CN.md">简体中文</a></p>

<h2 align="center">Start a task at your desk. Pick it up on your phone.</h2>
<p align="center">
  DwoAgent runs on a computer you control. Ask it to change code, check the diff in a split pane, and close the window while the tests run. Reconnect from another device to review the result or give it new instructions.
</p>
<h3 align="center">
  <a href="https://github.com/Slipstream-Max/DwoRelease/releases/latest">Download DwoAgent</a> · <a href="#quick-start">Quick start</a> · <a href="BUILD.md">Build from source</a>
</h3>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/workspace-en-dark.png" />
    <img src="media/workspace-en-light.png" width="100%" alt="A conversation about a CSV import next to the code and tests DwoAgent changed" />
  </picture>
</p>

## What you can do

<table>
<tr>
<td width="48%" valign="middle">

### Keep a task running

Turn on **Persistent** for one conversation. The agent can wait for a build, check the result and continue working. The ∞ beside the model name shows which session is in this mode. You can still change reasoning effort or stop the task.

[How Persistent works](backend/docs/session.md#persistent-持续执行模式)

</td>
<td width="52%" align="center">
  <img src="media/mode-en-dark.png" width="215" alt="Persistent enabled with Max reasoning selected" />
</td>
</tr>
<tr>
<td width="48%" valign="middle">

### Schedule the next run

Have DwoAgent summarize merged changes each morning or run a regression check every 30 minutes. Choose a project, a conversation and a schedule. Inspect the timeline and individual runs in the client.

[Scheduling guide](backend/docs/schedule.md)

</td>
<td width="52%" align="center">
  <img src="media/timeline-en-dark.png" width="100%" alt="Daily code digest and import checks on the schedule timeline" />
</td>
</tr>
<tr>
<td width="48%" valign="middle">

### Reply from a chat app

Connect WeChat, QQ, Feishu, Telegram, Discord or WeCom. Pick the session a channel should use, send a follow-up, then open the full conversation on your computer.

[Connect a channel](backend/docs/channels.md)

</td>
<td width="52%" align="center">
  <img src="media/channels-en-dark.png" width="100%" alt="DwoAgent account connections for six messaging platforms" />
</td>
</tr>
</table>

### Work in the same session across tools

- **Review changes.** Open the file diff, a terminal or the conversation timeline beside your chat. [Workspace guide](desktop/docs/workspace-and-features.md)
- **Delegate a subtask.** Have one agent trace a call path while another checks the test suite. Follow both from the parent session. [Sessions](backend/docs/session.md)
- **Use your own provider.** Configure an endpoint and model, then choose the reasoning effort for each conversation. [Models and providers](backend/docs/models.md)
- **Build on the runtime.** Connect an editor through ACP, use the Dart RPC package, or embed the Rust session service. [ACP](backend/docs/acp.md) · [Dart client](desktop/packages/dwo_rpc/README.md) · [Rust service](backend/crates/dwo-agent-service/README.md)

## Quick start

1. [Download a build](https://github.com/Slipstream-Max/DwoRelease/releases/latest) for Windows, macOS or Linux. Keep the host computer awake while it works. For mobile access, [pair your phone with a running host](desktop/docs/mobile.md).
2. Open DwoAgent and configure a model provider. Choose a project folder and start with the **Confirm** permission policy so you can review requests.
3. Ask a concrete question about the project. Try *“Where does this app validate a CSV file? Show me the call path and the tests that cover it.”*

With the daemon running and a model configured, you can also work from a terminal with `dwo` on your PATH.

```sh
dwo daemon status
dwo session prompt --cwd . "Trace the CSV import path and list the relevant tests."
dwo session list
```

The Rust daemon owns the session and tool processes. Closing a client leaves that work on the host. Your configured provider receives the model requests. Review the [profile settings](backend/docs/profile.md) before connecting sensitive projects. The current source can include features newer than the latest installer.

## Inside the repository

| Project | What it contains | Start here |
| --- | --- | --- |
| [backend](backend/) | Rust daemon, CLI, session runtime, tools, channel adapters and connection helper | [Backend docs](backend/docs/README.md) · [CLI reference](backend/docs/cli.md) |
| [desktop](desktop/) | Flutter desktop and mobile clients, shared UI components and Dart RPC | [Client docs](desktop/docs/README.md) · [Mobile](desktop/docs/mobile.md) |

Screenshots use sample data. Most detailed engineering notes are in Chinese.

[Build and test](BUILD.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [Third-party notices](THIRD_PARTY_NOTICES.md)

## License and attribution

DwoAgent’s original Rust and Flutter code is available under the [Apache License 2.0](LICENSE), which allows commercial use. When distributing a modified version, include the license, clearly mark the files you changed and keep the applicable attributions from [NOTICE](NOTICE). You can ship a NOTICE file with the installer or include the attributions in the accompanying documentation, source or usual third-party notices screen.

Here is one way to describe a modified version to customers.

> This product is a modified version of DwoAgent, originally developed by Slipstream-Max.

See [third-party notices](THIRD_PARTY_NOTICES.md) for the terms that apply to external code, fonts and other assets.
