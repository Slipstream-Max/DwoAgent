import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

typedef WindowMessage = Map<String, Object?>;

/// One private, short-lived rendezvous per desktop window. Secondary processes
/// do not initialize profiles, open a daemon connection, or run the main shell.
class DwoWindowLink {
  DwoWindowLink._(this._socket);
  static const _key = 'DWO_AUX_WINDOW';
  static const _timeout = Duration(seconds: 18);
  final WebSocket _socket;

  static bool get isChild => Platform.environment.containsKey(_key);

  Stream<WindowMessage> get messages =>
      _socket.map((data) => jsonDecode(data as String) as WindowMessage);

  void send(WindowMessage message) {
    if (_socket.readyState == WebSocket.open) _socket.add(jsonEncode(message));
  }

  void close() {
    unawaited(_socket.close());
  }

  static Future<DwoWindowLink> connect() async {
    final parts = Platform.environment[_key]!.split('.');
    final port = int.parse(parts.first);
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final socket = await WebSocket.connect(
        'ws://127.0.0.1:$port/',
        headers: {HttpHeaders.authorizationHeader: 'Bearer ${parts.last}'},
        customClient: client,
        compression: CompressionOptions.compressionOff,
      ).timeout(_timeout);
      return DwoWindowLink._(socket);
    } finally {
      client.close();
    }
  }

  static Future<DwoWindowLink> launch() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final random = Random.secure();
    final key = base64Url.encode(List.generate(32, (_) => random.nextInt(256)));
    final accepted = Completer<DwoWindowLink>();
    server.listen((request) async {
      if (accepted.isCompleted ||
          request.headers[HttpHeaders.authorizationHeader]?.singleOrNull !=
              'Bearer $key' ||
          !WebSocketTransformer.isUpgradeRequest(request)) {
        request.response.statusCode = HttpStatus.forbidden;
        await request.response.close();
        return;
      }
      try {
        final socket = await WebSocketTransformer.upgrade(
          request,
          compression: CompressionOptions.compressionOff,
        );
        if (accepted.isCompleted) {
          await socket.close();
        } else {
          accepted.complete(DwoWindowLink._(socket));
        }
      } catch (error, stack) {
        if (!accepted.isCompleted) accepted.completeError(error, stack);
      }
    });
    try {
      final child = await Process.start(
        Platform.resolvedExecutable,
        const [],
        workingDirectory: File(Platform.resolvedExecutable).parent.path,
        environment: {_key: '${server.port}.$key'},
      );
      unawaited(child.stdin.close());
      unawaited(child.stdout.drain<void>());
      unawaited(child.stderr.drain<void>());
      unawaited(
        child.exitCode.then((code) {
          if (!accepted.isCompleted) {
            accepted.completeError(StateError('Window exited ($code)'));
          }
        }),
      );
      return await accepted.future.timeout(
        _timeout,
        onTimeout: () {
          child.kill();
          throw TimeoutException('Window did not connect');
        },
      );
    } finally {
      await server.close(force: true);
    }
  }
}
