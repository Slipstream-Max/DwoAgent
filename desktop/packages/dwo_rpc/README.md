# Dwo Dart connection and RPC

`DwoConnection` is one duplex connection for management RPC and ACP v2 chat.
Windows uses overlapped named-pipe I/O directly; Unix uses a domain socket.
Remote clients use one WebSocket at the base URL, authenticated by one token.
The desktop never starts a CLI bridge process.

## Local endpoint and lock path

`DwoConnection.connectLocal()` derives its endpoint from `DwoEndpoint`, which
mirrors Rust `dwo-client` (`crates/dwo-client/src/endpoint.rs`) byte for byte:

| platform | endpoint | daemon lock |
| --- | --- | --- |
| Windows | `\\.\pipe\dwoagent-<fnv1a64(sid)>` | `%LOCALAPPDATA%\DwoAgent\run\dwoagent.lock` |
| Linux | `$XDG_RUNTIME_DIR/dwoagent/dwoagent.sock` | `<runtime dir>/dwoagent.lock` |
| Linux, no private `XDG_RUNTIME_DIR` | `/tmp/dwoagent-<uid>/dwoagent.sock` | same directory |
| macOS | `<per-user temp>/dwoagent/dwoagent.sock` | same directory |

The identity comes from the process token's user SID or `getuid`, never from
`USER`/`USERNAME` (forgeable), and no `whoami`/`id` subprocess is spawned.
The old shared `\\.\pipe\dwoagent` / `$TMPDIR/dwoagent.sock` endpoint is
**never** used as a fallback: another account could own that name. A daemon
built before this change therefore has to be restarted after an upgrade.
If the identity cannot be read, `localEndpoint()` throws instead of inventing a
shared name. On Unix the XDG/user-temp base must be a real 0700 directory owned
by this uid (checked through `statx`/`getattrlist`, with a create-probe fallback
for non-root), so the desktop and the daemon always select the same directory.

`test/endpoint_parity_test.dart` prints the derived paths as JSON;
`cargo test -p dwo-client` compares them with the Rust answer.

```dart
final connection = await DwoConnection.connectLocal();
// Or: DwoConnection.connectWebSocket(Uri.parse('ws://192.168.8.100:7878'), token: token)
final rpc = DwoRpcClient(connection);
final status = await rpc.daemonStatus();
final subscription = await rpc.subscribeEvents(cursor: lastCursor);
final events = subscription.events.listen(onEvent, onError: onError);
// Pass connection.acpMessages and connection.sendAcp to the ACP v2 client.
// The ACP client only cancels its own listener; rpc owns physical connection.
await events.cancel();
await connection.close();
```

Management frames use the existing JSON-RPC envelope with `route: dwo`.
Chat frames use `{route: acp, message: <unmodified ACP v2 JSON-RPC message>}`.
The wrapper keeps both ID spaces and bidirectional ACP permission requests separate.
One connection supports one management event subscription and an ACP message stream.
Replay/live management events are buffered until subscribed. Requests may finish
out of order, late/duplicate replies are ignored, and pending calls fail on EOF.
Closing is idempotent and does not cancel accepted daemon turns.

`sessions()` automatically reads all `{sessions, nextCursor}` pages;
`sessionsPage()` supports incremental loading. Side-effect calls accept stable
request IDs, but reconnect changes client identity; do not blindly retry commands
across connections. Query `dwo.capabilities` before using optional methods.

Verification in this directory:

```sh
dart analyze
dart run test/dwo_rpc_test.dart
dart run test/session_pagination_test.dart
dart run test/websocket_transport_test.dart
dart run test/request_deadline_test.dart
dart run test/local_connection_test.dart --mock
dart run test/endpoint_parity_test.dart
```

Everything above is self-contained: fake transports, a loopback WebSocket
server, and an in-process duplex connection for `--mock`. None of them touch an
installed daemon.

`test/local_connection_test.dart` is the only script that wants a **real local
IPC endpoint**, and it has three modes:

| mode | command | needs |
| --- | --- | --- |
| `--mock` | `dart run test/local_connection_test.dart --mock` | nothing |
| read-only | `dart run test/local_connection_test.dart --read-only` | the installed daemon |
| endpoint | `dart run test/local_connection_test.dart <endpoint>` | a test listener |

Run it with no arguments and it prints the skip note above and exits 0, so a CI
job can simply run every file in this directory.

The real Windows pipe test runs from `cargo test -p dwo-transport`
(`native_dart_client_uses_real_local_listener_without_helper_processes`): it
starts a private test listener and then runs this script against it. `cargo test`
finds `dart` on `PATH` and this directory on its own; `DWO_TEST_DART` /
`DWO_TEST_DART_SCRIPT` override both, and `DWO_SKIP_DART_TEST=1` skips the test
with an explicit reason. It covers ACP/RPC ID collisions, concurrent management,
UTF-8 writes larger than 64 KiB, subscriptions, and repeated
cancellation/reconnect. It does not touch the installed daemon.
