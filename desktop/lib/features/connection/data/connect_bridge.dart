import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../storage/app_paths.dart';

typedef _DialNative = Uint16 Function(Pointer<Uint8>, UintPtr);
typedef _Dial = int Function(Pointer<Uint8>, int);

bool isPeerRoute(Uri route) =>
    const {'iroh', 'easytier'}.contains(route.scheme);

bool validPeerRoute(Uri route) =>
    isPeerRoute(route) &&
    !route.hasPort &&
    route.userInfo.isEmpty &&
    !route.hasQuery &&
    !route.hasFragment &&
    const {'', '/'}.contains(route.path) &&
    RegExp(r'^[0-9a-f]{64}$').hasMatch(route.host);

/// Returns a single-use local socket for one end-to-end pinned WSS handshake.
/// Only the EasyTier adapter needs an admission key. The original pairing
/// token stays with Dart's WebSocket client.
Future<Uri> dialPeer(Uri route, String token) async {
  if (!validPeerRoute(route)) throw const FormatException('Invalid peer');
  final request = jsonEncode({
    'channel': route.scheme,
    'id': route.host,
    if (route.scheme == 'easytier')
      'key': base64Encode(
        sha256.convert(utf8.encode('dwo/easytier/v1:$token')).bytes,
      ),
  });
  if (Platform.isAndroid) {
    const channel = MethodChannel('com.dwoagent.mobile/pairing');
    if (await channel.invokeMethod<bool>('loadConnect') != true) {
      throw StateError('Android connection provider unavailable');
    }
  }
  final port = Platform.isAndroid || Platform.isIOS
      ? _nativeDial(request)
      : await _desktopDial(request);
  if (port < 1 || port > 65535) {
    throw StateError('Connection provider unavailable');
  }
  return Uri(scheme: 'wss', host: '127.0.0.1', port: port, path: '/');
}

int _nativeDial(String request) {
  final lib = Platform.isAndroid
      ? DynamicLibrary.open('libdwo_connect.so')
      : DynamicLibrary.process();
  final dial = lib.lookupFunction<_DialNative, _Dial>('dwo_connect_dial');
  final bytes = utf8.encode(request);
  final input = calloc<Uint8>(bytes.length);
  try {
    input.asTypedList(bytes.length).setAll(0, bytes);
    return dial(input, bytes.length);
  } finally {
    calloc.free(input);
  }
}

Future<int> _desktopDial(String request) async {
  final paths = AppPaths.current;
  if (paths == null) throw StateError('Backend not initialized');
  final backend = File(paths.daemonPath).parent;
  final file = backend.uri
      .resolve('connect/')
      .resolve(Platform.isWindows ? 'dwo-connect.exe' : 'dwo-connect')
      .toFilePath();
  const developmentProgram = String.fromEnvironment('DWO_CONNECT_BIN');
  final program =
      kDebugMode && !paths.installed && developmentProgram.isNotEmpty
      ? developmentProgram
      : file;
  final process = await Process.start(program, ['dial']);
  unawaited(process.stderr.drain<void>());
  try {
    process.stdin.writeln(request);
    await process.stdin.close();
    final line = await process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 5));
    return int.parse(line);
  } catch (_) {
    process.kill();
    rethrow;
  }
}

/// Start cheap routes first. The winning socket alone sends a pairing request.
/// Abandoning an attempt must never leave an authenticated socket running.
Future<(Uri, T)> firstConnected<T>(
  Iterable<Uri> routes,
  Future<T> Function(Uri route) open,
  Future<void> Function(T socket) close, {
  Duration stagger = const Duration(milliseconds: 250),
}) {
  final result = Completer<(Uri, T)>();
  final candidates = routes.toSet().toList();
  var remaining = candidates.length;
  if (remaining == 0) return Future.error(StateError('No route'));
  Future<void> attempt(Uri route, int index) async {
    if (index > 0) await Future<void>.delayed(stagger * index);
    if (result.isCompleted) return;
    try {
      final socket = await open(route);
      if (result.isCompleted) {
        await close(socket);
      } else {
        result.complete((route, socket));
      }
    } catch (error, stack) {
      if (--remaining == 0 && !result.isCompleted) {
        result.completeError(error, stack);
      }
    }
  }

  for (final (index, route) in candidates.indexed) {
    unawaited(attempt(route, index));
  }
  return result.future;
}
