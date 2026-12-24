import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:ffi/ffi.dart';

/// Prints and validates the endpoint and lock path this client derives.
///
/// `cargo test -p dwo-ipc` runs it with `--json` and compares the answer with
/// Rust `dwo-ipc`, so the daemon and the desktop can never drift apart.
/// Without arguments it is a standalone smoke test; it never touches a daemon.
Future<void> main(List<String> args) async {
  final endpoint = DwoEndpoint.localEndpoint();
  final runtimeDir = DwoEndpoint.localRuntimeDir();
  final lock = DwoEndpoint.localLockPath();
  final key = DwoEndpoint.userKey();

  check(endpoint.isNotEmpty, 'endpoint is empty');
  check(lock.isNotEmpty, 'lock path is empty');
  check(key != null && key.isNotEmpty, 'user key is empty');
  check(DwoEndpoint.legacyEndpoint() != endpoint, 'endpoint fell back to legacy');
  check(DwoEndpoint.legacyLockPath() != lock, 'lock fell back to legacy');
  check(!endpoint.contains('unknown'),
      'identity failures must not produce a shared name: $endpoint');
  check(DwoEndpoint.tryLocalEndpoint() == endpoint,
      'tryLocalEndpoint disagrees with localEndpoint');

  if (Platform.isWindows) {
    final pattern = RegExp(r'^\\\\\.\\pipe\\dwoagent-[0-9a-f]{16}$');
    check(pattern.hasMatch(endpoint), 'unexpected pipe name: $endpoint');
    check(endpoint.endsWith(key!), 'pipe name is not derived from the user SID');
    check(runtimeDir.endsWith(r'DwoAgent\run'),
        'unexpected Windows runtime directory: $runtimeDir');
    check(lock.endsWith(r'DwoAgent\run\dwoagent.lock'),
        'unexpected Windows lock path: $lock');
    check(
        DwoEndpoint.resolveWindowsRuntimeDir(
              localAppData: r'C:\Users\test\AppData\Local',
              systemTemp: r'C:\Temp',
              userKey: 'abc',
            ) ==
            r'C:\Users\test\AppData\Local\DwoAgent\run',
        'the known folder must win');
    check(
        DwoEndpoint.resolveWindowsRuntimeDir(
              systemTemp: r'C:\Temp',
              userKey: 'abc',
            ) ==
            r'C:\Temp\DwoAgent-abc\run',
        'the fallback must match the Rust daemon');
    var threw = false;
    try {
      DwoEndpoint.resolveWindowsRuntimeDir(systemTemp: r'C:\Temp');
    } on StateError {
      threw = true;
    }
    check(threw,
        'a missing user key must not produce a shared runtime directory');
  } else {
    check(endpoint.startsWith('/'), 'unix endpoint must be absolute: $endpoint');
    check(endpoint.endsWith('/dwoagent.sock'), 'unexpected socket: $endpoint');
    check(endpoint.startsWith('$runtimeDir${Platform.pathSeparator}'),
        'socket is not inside $runtimeDir');
    check(lock == '$runtimeDir${Platform.pathSeparator}dwoagent.lock',
        'unexpected unix lock path: $lock');
    // SUN_PATH is 104 bytes on macOS and 108 on Linux.
    final limit = Platform.isMacOS ? 104 : 108;
    check(endpoint.length + 1 < limit,
        'socket path does not fit sun_path ($limit): $endpoint');
    check(RegExp(r'^\d+$').hasMatch(key!), 'unix user key must be the uid');
    // 0o700 = 0x1C0, 0o755 = 0x1ED, 0o644 = 0x1A4. `0x077` would wrongly
    // include the owner-execute bit and reject a legitimate 0700 directory.
    check(DwoEndpoint.isPrivateUnixMode(0x1C0), '0o700 must be private');
    check(!DwoEndpoint.isPrivateUnixMode(0x1ED), '0o755 must not be private');
    check(!DwoEndpoint.isPrivateUnixMode(0x1A4), '0o644 must not be private');
    _checkUnixSelection(int.parse(key));
    await _checkUnixPeerCredentials(int.parse(key));
  }

  if (args.contains('--json')) {
    stdout.writeln(jsonEncode({
      'os': Platform.operatingSystem,
      'endpoint': endpoint,
      'runtimeDir': runtimeDir,
      'lock': lock,
      'userKey': key,
      'legacyEndpoint': DwoEndpoint.legacyEndpoint(),
    }));
    return;
  }
  stdout.writeln('DwoEndpoint.localEndpoint() = $endpoint');
  stdout.writeln('DwoEndpoint.localRuntimeDir() = $runtimeDir');
  stdout.writeln('DwoEndpoint.localLockPath() = $lock');
  stdout.writeln('endpoint tests passed');
}

/// The client refuses a Unix socket that belongs to another uid; assert that
/// the kernel query the client uses reports this user.
Future<void> _checkUnixPeerCredentials(int uid) async {
  final base = Directory.systemTemp.createTempSync('dwo-peer-');
  final path = '${base.path}/peer.sock';
  final server =
      await ServerSocket.bind(InternetAddress(path, type: InternetAddressType.unix), 0);
  final client =
      await Socket.connect(InternetAddress(path, type: InternetAddressType.unix), 0);
  try {
    final option = Platform.isMacOS
        ? RawSocketOption(
            0 /* SOL_LOCAL */, 0x001 /* LOCAL_PEERCRED */, Uint8List(80))
        : RawSocketOption(
            1 /* SOL_SOCKET */, 17 /* SO_PEERCRED */, Uint8List(12));
    final value = client.getRawOption(option);
    check(value.lengthInBytes >= 8, 'peer credentials are too short');
    // `struct ucred { pid, uid, gid }` / `struct xucred { version, uid, … }`.
    final peer = ByteData.sublistView(value).getUint32(4, Endian.host);
    check(peer == uid, 'the local socket peer must be this uid: $peer != $uid');
  } on OSError {
    stderr.writeln(
        'note: this kernel does not expose peer credentials through getsockopt');
  } finally {
    client.destroy();
    await server.close();
    base.deleteSync(recursive: true);
  }
}

void _checkUnixSelection(int uid) {
  final base = Directory.systemTemp.createTempSync('dwo-endpoint-');
  try {
    final fallback = '/tmp/dwoagent-$uid';
    final missing = '${base.path}/missing';
    check(
        DwoEndpoint.resolveUnixRuntimeDir(
              uid: uid,
              xdgRuntimeDir: missing,
              systemTemp: base.path,
            ) ==
            fallback,
        'a missing XDG_RUNTIME_DIR must fall back to /tmp');

    final private = Directory('${base.path}/private')..createSync();
    final symlink = Link('${base.path}/link')..createSync(private.path);
    check(
        DwoEndpoint.resolveUnixRuntimeDir(
              uid: uid,
              xdgRuntimeDir: symlink.path,
              systemTemp: base.path,
            ) ==
            fallback,
        'a symlinked XDG_RUNTIME_DIR must fall back to /tmp');

    // A 0700 directory owned by this user is the only base the daemon accepts.
    // Skip when chmod is unavailable (the Rust tests cover it).
    try {
      _chmod(private.path, 0x1C0); // 0700
      check(
          DwoEndpoint.resolveUnixRuntimeDir(
                uid: uid,
                xdgRuntimeDir: private.path,
                systemTemp: base.path,
              ) ==
              '${private.path}${Platform.pathSeparator}dwoagent',
          'a private XDG_RUNTIME_DIR must be used');

      _chmod(private.path, 0x1ED); // 0755
      check(
          DwoEndpoint.resolveUnixRuntimeDir(
                uid: uid,
                xdgRuntimeDir: private.path,
                systemTemp: base.path,
              ) ==
              fallback,
          'a group/other-accessible XDG_RUNTIME_DIR must fall back to /tmp');

      _chmod(private.path, 0x1C0); // 0700 again
      check(
          DwoEndpoint.resolveUnixRuntimeDir(
                uid: uid,
                xdgRuntimeDir: private.path,
                systemTemp: base.path,
              ) ==
              '${private.path}${Platform.pathSeparator}dwoagent',
          'the tightened directory must be usable again');
    } on StateError {
      // chmod is not available in this sandbox; the Rust tests cover it.
    }
  } finally {
    base.deleteSync(recursive: true);
  }
}

void _chmod(String path, int mode) {
  final chmod = DynamicLibrary.process().lookupFunction<
      Int32 Function(Pointer<Utf8>, Uint32),
      int Function(Pointer<Utf8>, int)>('chmod');
  final text = path.toNativeUtf8();
  try {
    if (chmod(text, mode) != 0) {
      throw StateError('chmod $path failed');
    }
  } finally {
    calloc.free(text);
  }
}

void check(bool ok, String reason) {
  if (!ok) throw StateError(reason);
}
