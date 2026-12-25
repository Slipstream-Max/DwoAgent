# Build DwoAgent from source

The Rust runtime and Flutter client build independently. The packaged desktop application includes a launcher and the runtime. In a development checkout, start the local runtime before running the Flutter client.

## Prerequisites

- Rust 1.95 or later and the native C/C++ toolchain for your platform. On Windows ARM64, use a Visual Studio Developer PowerShell with ARM64 C++ tools and `lld-link` available.
- Flutter with a Dart SDK satisfying [pubspec.yaml](desktop/pubspec.yaml). The Windows ARM64 build here was checked using Flutter `3.52.0-0.2.pre`, revision `19946f91c8d9de18a4674460d015229cc0b2534f`, and Dart `3.14.0-248.0.dev`. Check the desktop platform toolchain with `flutter doctor -v`.
- Python 3.10+ for the font preparation helper. The optional network bridge also needs CMake and `protoc`.

For prebuilt packages, see [DwoAgent Releases](https://github.com/Slipstream-Max/DwoAgent/releases/latest).

## 1. Build the host

From the root of the checkout, enter the Rust workspace and build the CLI, daemon and launcher.

```sh
cd backend
cargo build --locked --release -p dwo-agent -p dwo-launcher
```

On Windows ARM64 the explicit target command is

```powershell
cargo build --locked --release --target aarch64-pc-windows-msvc -p dwo-agent -p dwo-launcher
```

The runtime binary is named `dwo` (`dwo.exe` on Windows). Cargo puts it in `target/release`, or in `target/<target-triple>/release` for an explicit target. The snippets below assume that you are in `backend`.

Use one host per operating-system user. If DwoAgent is already running, check which profile is active before starting another build. A different profile path does not create a second IPC endpoint. See [local IPC](backend/docs/ipc.md).

**Windows ARM64**

```powershell
$dwo = ".\target\aarch64-pc-windows-msvc\release\dwo.exe"
& $dwo --version
& $dwo init
& $dwo daemon start
& $dwo daemon status
```

**macOS and Linux**

```sh
./target/release/dwo --version
./target/release/dwo init
./target/release/dwo daemon start
./target/release/dwo daemon status
```

`init` prepares a profile and keeps existing user files. Set `DWO_PROFILE` before running the CLI and client to choose a different directory. For a development profile, use a directory outside the checkout.

The host starts without bundled resources. To reuse a compatible resource pack from a DwoAgent installation, set `DWO_RESOURCES_DIR` to its `resources` directory before running `dwo init`. It should contain the `models`, `providers` and `skills` folders. Use only a distribution you trust. Your personal profile is a different directory.

## 2. Run the client

From the repository root, review the [HarmonyOS Sans terms](desktop/assets/fonts/licenses/HarmonyOS-Sans-LICENSE.txt). Huawei distributes the font separately. The helper downloads its archive and verifies the two required SHA-256 hashes. You can instead supply a previously downloaded archive with `--archive PATH`.

```sh
cd desktop
python tool/prepare_fonts.py
flutter pub get --enforce-lockfile
flutter run -d windows
```

Substitute `macos` or `linux` as appropriate. Use `python3` if that is your local Python command. On Windows, a standalone Flutter build can be produced with `flutter build windows --release --no-pub`. It still needs a running host or a launcher and runtime in the app's `backend` directory.

Open the provider settings, configure the endpoint and credentials, select a model, then choose a project. For a source checkout without a catalog, run `dwo provider catalog update` with the daemon running or use the catalog update action in Settings. See [model configuration](backend/docs/models.md) and [profile options](backend/docs/profile.md). Keep credentials outside the repository.

## 3. Optional connectivity

Local IPC works without the standalone helper. For the built-in remote transports, run the following from the repository root.

```sh
cargo build --locked --release --manifest-path backend/connect/Cargo.toml --target-dir backend/target --bin dwo-connect
```

When using an explicit target, add the same `--target` as the main runtime. Put the resulting executable in a `connect` subdirectory next to the runtime. See [connection helper](backend/connect/README.md), [remote host setup](backend/docs/websocket.md) and [mobile pairing](desktop/docs/mobile.md).

## Verify a change

For a quick check, run these commands in their respective directories.

```sh
# backend/
cargo test --locked -p dwo-model-client --test profile_serialization
```

```sh
# desktop/
python tool/prepare_fonts.py --check
flutter test --no-pub test/shell_status_bar_test.dart test/shell_titlebar_test.dart
flutter test --no-pub --tags golden --run-skipped test/shell_golden_test.dart
```

The main Rust workspace uses `cargo test --workspace`. The optional helper has its own workspace. Use `cargo test --locked --manifest-path connect/Cargo.toml --lib` from `backend`. Flutter separates ordinary tests from pixel comparisons. Run `flutter test` and `flutter test --tags golden --run-skipped` from `desktop`. Review visual differences before updating a baseline.

Tests that validate packaged model presets, skill seeding and OpenUI examples need the corresponding distribution resources at `resources/` beside `backend/` and `desktop/`. The application can be compiled and the quick checks above can run without that pack. Keep locally supplied resources out of source control.

## Distributing a build

Before distributing a build, review the exclusions in section 2 of [MITNC-1.1](LICENSE). Include the complete license, copyright notice, SPDX identifier (`LicenseRef-MITNC-1.1`) and required attribution with any copy or substantial portion of DwoAgent’s original code. The license also applies to covered modifications you redistribute or sublicense.

Keep the [third-party notices](THIRD_PARTY_NOTICES.md) and the relevant licenses with your build. For example, distributions that include the adapted Persistent instructions should include the [Apache License 2.0](backend/licenses/Apache-2.0.txt) and the OpenAI Codex attribution from the notices. Check the terms for any optional components you ship, including the connection helper.
