# Contributing to DwoAgent

Start with the [build guide](BUILD.md). A fix can usually be tested without a live model account. Use fake transports and synthetic conversations for tests.

## Pick the right layer

| Change | Where to start |
| --- | --- |
| Runtime or tools | [Session service](backend/crates/dwo-agent-service/) and [tool implementations](backend/crates/dwo-tools/) |
| CLI behavior | [Command definitions](backend/crates/dwo-cli/src/lib.rs) and [CLI reference](backend/docs/cli.md) |
| Desktop or mobile UI | [Flutter features](desktop/lib/features/) and [shared design components](desktop/lib/design/) |
| Transport | [Protocol](backend/crates/dwo-protocol/) and [Dart RPC](desktop/packages/dwo_rpc/) |

## Before a pull request

- Check that you can contribute your changes under [MITNC-1.1](LICENSE). Preserve the original terms and notices for third-party material.
- Describe the user-visible behavior, include a small reproduction and list the checks you ran.
- For a bug fix, add a regression test. For UI changes, review both light and dark appearances. Keep screenshots free of real accounts, directories and keys.
- Keep Rust and Dart protocol changes compatible with older clients and document new fields.
- Include only files required for the change. Exclude build directories, local settings, profiles, credentials and logs.

Follow the [security reporting guide](SECURITY.md) for sensitive issues.
