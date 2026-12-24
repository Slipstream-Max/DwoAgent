<h1 align="center">
  <a href="https://github.com/Slipstream-Max/DwoAgent"><img src="desktop/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_128.png" alt="DwoAgent" width="64" valign="middle" /></a> DwoAgent
</h1>

<p align="center">
  <a href="https://github.com/Slipstream-Max/DwoRelease/releases/latest"><img src="https://img.shields.io/github/v/release/Slipstream-Max/DwoRelease?style=flat&amp;label=release&amp;color=2563EB" alt="Latest release" /></a>
  <a href="backend/README.md"><img src="https://img.shields.io/badge/Rust%20Core-~6--10%20MB-82542F?style=flat" alt="Rust Core ~6-10 MB" /></a>
  <a href="https://arena.frontierharness.org/deepseek-v4.1-flash-1017/"><img src="https://img.shields.io/badge/FrontierHarness%20Arena-92.0%25%20%7C%2011m%2036s-16A34A?style=flat" alt="FrontierHarness Arena 92.0% pass rate" /></a>
  <a href="desktop/README.md"><img src="https://img.shields.io/badge/Flutter-Desktop%20%26%20Mobile-02569B?style=flat" alt="Flutter Desktop and Mobile" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-256449?style=flat" alt="License: Apache-2.0" /></a>
  <img src="https://img.shields.io/badge/Windows%20%7C%20macOS%20%7C%20Linux%20%7C%20Android%20%7C%20iOS-4493F8?style=flat" alt="Supported platforms" />
</p>

<p align="center">
  <sub><b>English</b> · <a href="README.zh-CN.md">简体中文</a></sub>
</p>

<h2 align="center">Tiny. Always-on. Connected everywhere.</h2>

<p align="center">
  I wanted an agent I could leave running on my computer. It had to be small, fast, and ready whenever I needed it, with everything I use day to day. I tried what was out there, but something always felt missing.<br />
  So I built DwoAgent.
</p>

<h3 align="center">
  <a href="#install"><ins>Download DwoAgent</ins></a> &nbsp;·&nbsp; <a href="#benchmark"><ins>92.0% Arena Benchmark</ins></a> &nbsp;·&nbsp; <a href="BUILD.md"><ins>Build from Source →</ins></a>
</h3>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/workspace-en-dark.png" />
    <img src="media/workspace-en-light.png" width="960" alt="An orders API investigation beside its saved dashboard comparing P95 latency before and after caching" />
  </picture>
</p>

---

## Core Architecture &amp; Features

<table>
<tr>
<td width="48%" valign="middle">

### Tiny, Always-On &amp; High Performance

Everything — daemon, agent loop, SQLite store, and tool engine — compiles into a single native Rust binary idling at **~6–10 MB RAM** (~100× lighter than typical Electron/Node stacks). Close the window whenever you want; active sessions, detached tasks, and scheduled jobs keep running on the host. Lazy transcript references, streaming fixed-length request encoding, and 5-minute idle actor recycling keep long-running hosts fast and lean.

[Backend Docs](backend/docs/README.md) · [Daemon Lifecycle →](backend/docs/daemon.md)

</td>
<td width="52%" align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/core-en-dark.png" />
    <img src="media/core-en-light.png" width="100%" alt="Expanded dwo daemon status output in a conversation confirming the host is running with six scheduled tasks" />
  </picture>
</td>
</tr>
<tr>
<td width="48%" valign="middle">

### Minimalist, Disciplined Toolset

Instead of stuffing dozens of brittle single-purpose tools into every prompt, DwoAgent builds on a clean, battle-tested primitive set: interactive &amp; detached shells (`run_task` / `manage_task` with 0s user-steer &amp; auto-wake), batch `read_file`, structured multi-file `file_edit` (with stale-read guard), `todo`, unified `rest`, `genui_page`, plus parallel `run_subagent` (5 minimal tools) &amp; peer `a2a`. Everything else extends cleanly via hot-reloaded **Skills** and CLI commands.

[Tools Reference](backend/docs/tools.md) · [Prompt &amp; Skills →](backend/docs/resources.md)

</td>
<td width="52%" align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/tools-en-dark.png" />
    <img src="media/tools-en-light.png" width="100%" alt="The Customize page with individual toggles for documentation, dashboard and release skills" />
  </picture>
</td>
</tr>
<tr>
<td width="48%" valign="middle">

### Borderless Connectivity

One person can steer multiple hosts from a single desktop; an entire team can share one host — no public IP required:

- **6 Mainstream IMs**: WeChat, QQ, Feishu, Telegram, Discord, and WeCom (multi-account, active push, `/watch` &amp; `/allow`)
- **Built-in Remote Tunnels (`dwo-connect`)**: **Iroh (QUIC)**, **EasyTier (P2P Mesh)**, and **OpenTunnel (WSS)** with TLS cert-pinning and host device approval
- **LAN Direct &amp; Encrypted WebSocket**: desktop multi-host switching and QR-paired **Android / iOS** apps with **Dynamic Island / Live Activities** and authorized **Remote Mobile Terminals**
- **ACP Protocol**: `stdio` &amp; WebSocket bridges for external IDEs and custom clients

[Channels](backend/docs/channels.md) · [Tunnels](backend/connect/README.md) · [Mobile](desktop/docs/mobile.md) · [ACP →](backend/docs/acp.md)

</td>
<td width="52%" align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/connect-en-dark.png" />
    <img src="media/connect-en-light.png" width="100%" alt="Mobile Channels page showing connection and binding status for six messaging services" />
  </picture>
</td>
</tr>
</table>

### Automation &amp; Gantt Timeline

Put daily and recurring work on autopilot — morning commit digests, 30-minute regression sweeps, or one-shot reminders. Pick a project, target session, and Cron cadence, then inspect upcoming runs, durations, and execution history on a 3-day or weekly Gantt timeline.

[Scheduling Guide →](backend/docs/schedule.md)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/timeline-en-dark.png" />
    <img src="media/timeline-en-light.png" width="866" alt="A weekly Gantt view with six recurring tasks, completed runs and upcoming work" />
  </picture>
</p>

### Split Panes, Pop-out &amp; Mini Windows, and Free Windows

Shape the workspace to the task with zero rigid pane limits. Drag and dock any tab left, right, top, or bottom into nested **Split Panes**; attach **Free Windows** for conversations, per-turn File Diffs, Live Terminals, Timelines, Outputs, and Files/Folders; detach live dashboards into **always-on-top independent windows**; or collapse the shell into a pinned **Mini Window** (`compact` HUD / `chat` sidecar) hovering over whatever app you are working in.

[Workspace &amp; Window Guide →](desktop/docs/workspace-and-features.md)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/split-en-dark.png" />
    <img src="media/split-en-light.png" width="960" alt="Three panes showing a CSV dry-run request, its file changes and the passing test output" />
  </picture>
</p>

### Generative UI (GenUI)

Turn any agent answer into a live native interface — real-time CPU/GPU curves, interactive charts, offline maps, editable tables, and forms that submit straight back to the session. Powered by **179 native components** across 3 libraries (`Stack` 82 · `Dashboard` 46 · `Intelligent UI` 51), with live file/HTTP polling, persistent saved pages (`genui_page`), pop-out always-on-top windows, and cross-device synced form state.

[GenUI Guide →](desktop/docs/openui.md)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/genui-en-dark.png" />
    <img src="media/genui-en-light.png" width="800" alt="A native GenUI dashboard showing CPU and memory trends, disk usage and a process table" />
  </picture>
</p>

**Also in the box:**

- **[Persistent Mode (`∞`)](backend/docs/session.md#persistent-持续执行模式)**: per-session toggle (decoupled from model &amp; reasoning effort) with a 24-hour soft budget to wait for builds, debug failures, and verify until the job is done.
- **[`/btw` Side Questions](desktop/docs/workspace-and-features.md)**: open an ephemeral side-chat tab with an independent model on a snapshot of the active session — zero interruption or context pollution.
- **[Turn-by-Turn Session Timeline](desktop/docs/chat-and-performance.md)**: walk every tool call, A2A agent exchange, and file diff turn by turn; edit-rewind any prompt or fork a new branch from any message.
- **[Project Kanban &amp; Hot-Reloaded Rules](backend/docs/projects.md)**: organize sessions into project boards and custom sections, pin priority threads, and edit `AGENTS.md`, `System.md`, and Skills with instant hot reload.
- **[Background Pre-Compaction](backend/docs/models.md#能力和上下文)**: full SQLite transcript and active model context stay separate; pre-compaction runs ahead of the threshold in the background without losing original history.
- **[Local Voice Recognition](desktop/docs/chat-and-performance.md)**: built-in on-device offline ASR dictation (ONNXRuntime / X-ASR) right inside the composer.
- **[Local Encryption &amp; Scoped Permissions](backend/docs/profile.md)**: API keys, channel credentials, and tunnel seeds sealed with machine-bound **AES-256-GCM**, paired with `confirm` / `full_access` policies (subagents can only tighten).
- **[Parallel Subagents &amp; Peer A2A](backend/docs/session.md)**: fan out 1–8 parallel subagents (`readonly` or prefix-cache-sharing `fork`) or let existing root sessions message and reply to each other directly.

---

## Benchmark

DwoAgent v1.0.17 is a community entry on the **[FrontierHarness Arena leaderboard for DeepSeek-V4.1-Flash-1017](https://arena.frontierharness.org/deepseek-v4.1-flash-1017/)**. We ran 25 engineering tasks four times each with reasoning effort set to `max`, for 100 trials on `frontier-harness-eval-lite@v1.0.0`. [See the review of our submission](https://github.com/frontier-harness-eval/arena/issues/82#issuecomment-7850579611).

- **92.0% pass rate** (92/100). OpenCode v2 had the highest pass rate among the 22 official harnesses at 89.0%.
- **11m 36s per task** on average, about 21% less time than ZCode (14m 44s), the fastest official harness. Time per pass was 12m 37s.
- **\$0.060 per task** and \$0.065 per pass on average.

<p align="center">
  <a href="https://arena.frontierharness.org/deepseek-v4.1-flash-1017/">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="media/frontierharness-speed-dark.png" />
      <img src="media/frontierharness-speed-light.png" width="900" alt="FrontierHarness Arena speed plot for DeepSeek V4.1 Flash 1017. DwoAgent passed 92% of trials and averaged 11 minutes 36 seconds per task." />
    </picture>
  </a>
  <br />
  <sub>The <a href="https://arena.frontierharness.org/deepseek-v4.1-flash-1017/">FrontierHarness Arena</a> Speed chart shows all 37 entries, with DwoAgent highlighted.</sub>
</p>

| Harness | Pass Rate | Avg Time / Task | Time / Pass | Avg Cost / Task |
| :--- | :---: | :---: | :---: | :---: |
| **★ DwoAgent** (`v1.0.17`) | **92.0%** (92/100) | **11m 36s** | **12m 37s** | **\$0.060** |
| OpenCode v2 | 89.0% (89/100) | 20m 41s | 23m 14s | \$0.050 |
| ZCode | 88.0% (88/100) | 14m 44s | 16m 45s | \$0.044 |
| mini-SWE-agent | 87.0% (87/100) | 14m 58s | 17m 12s | \$0.056 |
| KimiCode | 87.0% (87/100) | 15m 54s | 18m 17s | \$0.059 |
| Cline CLI | 85.0% (85/100) | 17m 55s | 21m 04s | \$0.060 |
| DSH Code | 85.0% (85/100) | 19m 49s | 23m 19s | \$0.071 |
| Claude Code | 84.0% (84/100) | 18m 34s | 22m 06s | \$0.056 |
| Hermes Agent | 81.0% (81/100) | 17m 59s | 22m 12s | \$0.100 |
| Codex CLI | 80.0% (80/100) | 20m 57s | 26m 11s | \$0.046 |

<sub>This selection from <a href="https://arena.frontierharness.org/data/lite.json">the Arena dataset</a> compares DwoAgent with a subset of the official harnesses.</sub>

---

## Supported Models, Protocols &amp; Platforms

Works with **9 built-in model families**, **30 official provider presets**, and **any OpenAI Responses API-compatible gateway** — bring your own API key and tune reasoning effort per session.

<p>
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=openai.com&amp;sz=64" alt="OpenAI" width="16" valign="middle" /> OpenAI</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=claude.ai&amp;sz=64" alt="Claude" width="16" valign="middle" /> Claude</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=deepmind.google&amp;sz=64" alt="Gemini" width="16" valign="middle" /> Gemini</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=deepseek.com&amp;sz=64" alt="DeepSeek" width="16" valign="middle" /> DeepSeek</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=x.ai&amp;sz=64" alt="Grok" width="16" valign="middle" /> Grok</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=qwen.ai&amp;sz=64" alt="Qwen" width="16" valign="middle" /> Qwen</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=kimi.com&amp;sz=64" alt="Kimi" width="16" valign="middle" /> Kimi</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=z.ai&amp;sz=64" alt="Zhipu GLM" width="16" valign="middle" /> Zhipu GLM</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd><img src="https://www.google.com/s2/favicons?domain=hunyuan.tencent.com&amp;sz=64" alt="Tencent Hunyuan" width="16" valign="middle" /> Hunyuan</kbd></a> &nbsp;
  <a href="backend/docs/models.md"><kbd>+ Any Responses API</kbd></a>
</p>

**Channels, Tunnels &amp; Bridges:**

<p>
  <a href="backend/docs/channels.md"><kbd><img src="desktop/assets/images/channel-wechat.svg" alt="WeChat" width="16" valign="middle" /> WeChat</kbd></a> &nbsp;
  <a href="backend/docs/channels.md"><kbd><img src="desktop/assets/images/channel-qq.svg" alt="QQ" width="16" valign="middle" /> QQ</kbd></a> &nbsp;
  <a href="backend/docs/channels.md"><kbd><img src="desktop/assets/images/channel-feishu.png" alt="Feishu" width="16" valign="middle" /> Feishu</kbd></a> &nbsp;
  <a href="backend/docs/channels.md"><kbd><img src="desktop/assets/images/channel-telegram.svg" alt="Telegram" width="16" valign="middle" /> Telegram</kbd></a> &nbsp;
  <a href="backend/docs/channels.md"><kbd><img src="desktop/assets/images/channel-discord.svg" alt="Discord" width="16" valign="middle" /> Discord</kbd></a> &nbsp;
  <a href="backend/docs/channels.md"><kbd><img src="desktop/assets/images/channel-wecom.svg" alt="WeCom" width="16" valign="middle" /> WeCom</kbd></a> &nbsp;
  <a href="backend/connect/README.md"><kbd>Iroh / EasyTier / OpenTunnel</kbd></a> &nbsp;
  <a href="backend/docs/websocket.md"><kbd>LAN / WSS</kbd></a> &nbsp;
  <a href="backend/docs/acp.md"><kbd>ACP (IDE)</kbd></a> &nbsp;
  <a href="backend/docs/cli.md"><kbd>dwo CLI</kbd></a>
</p>

---

## Install

### Desktop — Windows, macOS, Linux

- **[Download the latest release](https://github.com/Slipstream-Max/DwoRelease/releases/latest)** — includes installers and SHA-256 checksums for:
  - **Windows**: `x64` &amp; `ARM64` (`.exe` installer)
  - **macOS**: Apple Silicon `ARM64` (`.dmg`)
  - **Linux**: Debian / Ubuntu `x64` &amp; `ARM64` (`.deb`)

### Mobile — Android, iOS

Pair with any running host via QR code over LAN or built-in remote tunnels to follow Live Activities, approve actions, run authorized remote terminals, and download generated files.

- **Android:** [Download APK from Latest Release](https://github.com/Slipstream-Max/DwoRelease/releases/latest) (Android 7.0+, ARM64)
- **iOS:** [Join TestFlight Beta](https://testflight.apple.com/join/2jZuTccJ) (iOS 15+, up to 10,000 testers) · [Mobile Pairing Guide](desktop/docs/mobile.md)

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/inbox-en-dark.png" />
    <img src="media/inbox-en-light.png" width="31%" alt="The mobile inbox groups tasks on the host by pending, running and done" />
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/approve-en-dark.png" />
    <img src="media/approve-en-light.png" width="31%" alt="A mobile approval sheet shows the exact order API test command before it runs" />
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="media/mobile-en-dark.png" />
    <img src="media/mobile-en-light.png" width="31%" alt="The orders conversation on mobile compares latency, errors and throughput before and after caching" />
  </picture>
</p>

### CLI Quick Start

Once DwoAgent is installed (or built from source) with a provider configured and `dwo` on your `PATH`, drive the same persistent sessions from any terminal:

```sh
dwo daemon status
dwo session prompt --cwd . "Trace the CSV import path and list the relevant tests."
dwo session list
```

> The Rust daemon owns all sessions and tool processes, so closing the UI leaves active work running on the host. Model requests go directly to the provider you configure. Review [profile &amp; permissions](backend/docs/profile.md) before connecting sensitive repositories.

---

## Developing

Want to build from source, run tests, or embed the Rust runtime? See **[BUILD.md](BUILD.md)** and **[CONTRIBUTING.md](CONTRIBUTING.md)**.

| Directory | Contents | Docs |
| :--- | :--- | :--- |
| **[backend/](backend/)** | Rust daemon (`dwo`), CLI, session runtime, minimalist tools, 6 channel adapters, ACP &amp; `dwo-connect` tunnels | [Backend Docs](backend/docs/README.md) · [CLI Reference](backend/docs/cli.md) · [Rust Service](backend/crates/dwo-agent-service/README.md) |
| **[desktop/](desktop/)** | Flutter desktop &amp; mobile clients, GenUI 3 component libraries, split/mini/free windows, local ASR &amp; Dart RPC | [Client Docs](desktop/docs/README.md) · [GenUI](desktop/docs/openui.md) · [Mobile](desktop/docs/mobile.md) · [Dart RPC](desktop/packages/dwo_rpc/README.md) |

[Build &amp; Test](BUILD.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [Third-Party Notices](THIRD_PARTY_NOTICES.md)

<sub>Product screenshots use the Flutter client with sample sessions and data. The benchmark chart comes from FrontierHarness Arena. Most detailed engineering notes in `docs/` are written in Chinese.</sub>

---

## License &amp; Attribution

DwoAgent’s original Rust and Flutter source code is licensed under the **[Apache License 2.0](LICENSE)**, which permits commercial use, modification, and redistribution. When distributing a modified version, include the license, mark the files you changed, and retain applicable attributions from **[NOTICE](NOTICE)** (for example in the installer’s `NOTICE` file, accompanying documentation, source, or third-party notices screen).

Suggested attribution for derivative products:

> This product is a modified version of DwoAgent, originally developed by Slipstream-Max.

See **[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)** for licenses covering third-party code, fonts, maps, and other assets.
