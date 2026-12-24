# Third-party notices

The [MIT License](LICENSE) covers DwoAgent’s original code. The following materials retain their respective terms.

## Persistent instructions

OpenAI Codex<br />
Copyright 2025 OpenAI

DwoAgent adapts two prompt fields, `persistent_instructions` and `persistent_turn_budget`, from [OpenAI Codex, rust-v0.179.0](https://github.com/openai/codex/blob/def35dcf1e9d26e96d542cbe87d9db15d088cb6b/codex-rs/models-manager/models.json). See the [upstream attribution](https://github.com/openai/codex/blob/def35dcf1e9d26e96d542cbe87d9db15d088cb6b/NOTICE) and the [Apache License 2.0](backend/licenses/Apache-2.0.txt).

Slipstream-Max modified the [mode instructions](backend/crates/dwo-agent-service/prompts/persistent.md) and [budget guidance](backend/crates/dwo-agent-service/src/persistent.rs) for DwoAgent’s session controls, periodic reminders, shell clock queries, `rest` tool, task schedules and progress reporting.

## README badges

The Rust, Dart and Flutter marks come from [Simple Icons](https://simpleicons.org/). The ACP and FrontierHarness marks come from the [Agent Client Protocol brand assets](https://agentclientprotocol.com/brand) and [FrontierHarness Arena](https://arena.frontierharness.org/). The Agent and GenUI badges use the [Bot](https://lucide.dev/icons/bot) and [Blocks](https://lucide.dev/icons/blocks) icons from Lucide. Their [ISC license](https://lucide.dev/license) is included in each SVG.

## Benchmark images

The README uses the [light](media/frontierharness-speed-light.png) and [dark](media/frontierharness-speed-dark.png) screenshots of the [FrontierHarness Arena](https://arena.frontierharness.org/deepseek-v4.1-flash-1017/) Speed view, captured on 24 December 2026. The chart and the marks it displays belong to their respective owners.

## Windows terminal

The Windows pseudoconsole helper includes [code from WezTerm](backend/crates/dwo-pty/src/win/procthreadattr.rs). Its MIT license and Wez Furlong’s copyright notice appear at the top of that file.

## Client and connection helper

| Component | Terms or attribution |
| --- | --- |
| Fira Code | [SIL Open Font License](desktop/assets/fonts/licenses/FiraCode-OFL.txt) |
| HarmonyOS Sans SC | [Huawei font source and terms](desktop/assets/fonts/licenses/HarmonyOS-Sans-LICENSE.txt). Downloaded separately for local builds. |
| OpenUI map data | [Map sources, licenses and country-name data](desktop/assets/licenses/OpenUI-maps.txt) |
| X-ASR and ONNX Runtime | [Apache License 2.0](desktop/assets/licenses/X-ASR-Apache-2.0.txt) and [MIT](desktop/assets/licenses/ONNXRuntime-MIT.txt) |
| EasyTier | [LGPL 3.0](desktop/assets/licenses/EasyTier-LGPL-3.0.txt) and [GPL 3.0](desktop/assets/licenses/GPL-3.0.txt). See the [connection helper](backend/connect/README.md) and its [pinned sources](backend/connect/Cargo.toml). |
| Iroh | [MIT](desktop/assets/licenses/iroh-MIT.txt) and [BSD 3-Clause](desktop/assets/licenses/iroh-BSD3.txt) notices |
| OpenTunnel | [MIT](desktop/assets/licenses/OpenTunnel-MIT.txt) |
| Local Windows plugin variants | [flutter_local_notifications_windows](desktop/packages/flutter_local_notifications_windows/LICENSE) and [flutter_secure_storage_windows](desktop/packages/flutter_secure_storage_windows/LICENSE) |

The service names and icons in the channel picker identify integrations with their respective services. Product names, logos and trademarks belong to their respective owners.

See the [runtime lockfile](backend/Cargo.lock), [connection helper lockfile](backend/connect/Cargo.lock) and [Flutter lockfile](desktop/pubspec.lock) for the dependency versions used by this source snapshot.
