part of '../dwo_rpc.dart';

/// Transport-independent duplex connection shared by management and ACP v2.
class DwoConnection implements DwoTransport {
  /// 一条管理请求最多等多久（**不是**连接超时，见 [connectLocal] /
  /// [connectWebSocket] 的 `timeout`）。
  ///
  /// daemon 有一批方法要等上游才回：`channel.weixin.poll` 是上游 35s 的
  /// 长轮询（扫码状态变了才回），`channel.weixin.begin` 又是 15s×2 枪。
  /// 以前连接的那点超时（本机是 3s）顺手当了请求超时，这两下全被砍在
  /// 半路上 —— 界面上只剩一句 `TimeoutException after 0:00:03`。
  static const Duration defaultRequestTimeout = Duration(seconds: 60);

  DwoConnection.fromMessages(Stream<JsonObject> messages,
      Future<void> Function(JsonObject) send, Future<void> Function() close,
      {Duration requestTimeout = defaultRequestTimeout})
      : this._(messages, (frame, _) => send(frame), close, requestTimeout);

  DwoConnection._(Stream<JsonObject> messages, this._send, this._closeTransport,
      this._requestTimeout) {
    _subscription = messages.listen(_receive,
        onError: _fail,
        onDone: () => _fail(StateError('Daemon connection closed')));
  }

  final Future<void> Function(JsonObject, String) _send;
  final Future<void> Function() _closeTransport;
  final Duration _requestTimeout;
  late final StreamSubscription<JsonObject> _subscription;

  /// 这条连接现在用的请求 deadline（[request] 等回话的上限）。
  Duration get requestTimeout => _requestTimeout;
  final _pending = <String, Completer<JsonObject>>{};
  final _sessionEvents = StreamController<JsonObject>.broadcast();
  final _btwDeltas = StreamController<JsonObject>.broadcast();
  final _progress = StreamController<JsonObject>.broadcast();
  StreamController<JsonObject>? _events;
  bool _subscribed = false;
  bool _closed = false;
  Future<void>? _closing;
  DateTime _lastActivity = DateTime.now();

  /// Native `session.event` push notifications emitted by watched sessions.
  Stream<JsonObject> get sessionEvents => _sessionEvents.stream;

  /// Private side replies never enter the session or management event streams.
  Stream<JsonObject> get btwDeltas => _btwDeltas.stream;

  /// One opt-in topic, independent of visible transcripts and inventory cursors.
  Stream<JsonObject> get sessionProgress => _progress.stream;

  /// Last inbound frame of any kind. A busy session stream proves the socket is
  /// alive even when a management reply is queued behind it.
  DateTime get lastActivity => _lastActivity;

  static Future<DwoConnection> connectLocal({
    String? endpoint,
    Duration timeout = const Duration(seconds: 30),
    Duration requestTimeout = defaultRequestTimeout,
  }) async {
    if (timeout <= Duration.zero || requestTimeout <= Duration.zero) {
      throw ArgumentError('Timeouts must be positive');
    }
    if (Platform.isWindows) {
      final pipe = await WindowsPipe.connect(
          endpoint ?? DwoEndpoint.localEndpoint(), timeout);
      // The pipe name is a predictable per-user digest: prove that the object
      // we opened belongs to this account before any RPC is written to it.
      final expected = _EpWin32.tokenSid;
      final owner = pipe.serverOwnerSid();
      if (expected == null || owner == null || owner != expected) {
        await pipe.close();
        throw StateError(
            'Refusing the local daemon pipe: it is not owned by the current user');
      }
      final messages = pipe.bytes
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .map(_decode);
      return DwoConnection._(
          messages,
          (_, encoded) => pipe.send(utf8.encode('$encoded\n')),
          pipe.close,
          requestTimeout);
    }
    final socket = await Socket.connect(
        InternetAddress(endpoint ?? DwoEndpoint.localEndpoint(),
            type: InternetAddressType.unix),
        0,
        timeout: timeout);
    socket.done.then<void>((_) {}, onError: (Object _) {});
    // Do not assume the directory is still ours: ask the kernel who is on the
    // other end. Linux and macOS always answer, so a missing answer is a
    // refusal there rather than a silent fallback.
    final peer = _unixPeerUid(socket);
    final mustVerify = Platform.isLinux || Platform.isMacOS;
    if (peer == null && mustVerify) {
      socket.destroy();
      throw StateError(
          'Cannot verify the owner of the local daemon socket; refusing to use it');
    }
    if (peer != null && peer != _EpPosix.uid) {
      socket.destroy();
      throw StateError(
          'Refusing the local daemon socket: it belongs to uid $peer, not ${_EpPosix.uid}');
    }
    // `IOSink` is not safe under concurrent `writeln`/`flush` (concurrent
    // requests otherwise fail with "StreamSink is bound to a stream"), so every
    // frame goes through one serialized tail, exactly like the Windows pipe.
    var writeTail = Future<void>.value();
    Future<void> send(JsonObject _, String encoded) {
      final result = writeTail.then((_) async {
        socket.writeln(encoded);
        await socket.flush();
      });
      // A failed frame must not poison the frames queued behind it; the
      // connection reports the error through the transport instead.
      writeTail = result.then<void>((_) {}, onError: (Object _) {});
      return result;
    }

    return DwoConnection._(
        socket
            .cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .map(_decode),
        send, () async {
      socket.destroy();
    }, requestTimeout);
  }

  static Future<DwoConnection> connectWebSocket(Uri endpoint,
      {required String token,
      Duration timeout = const Duration(seconds: 30),
      HttpClient? httpClient,
      Duration requestTimeout = defaultRequestTimeout}) async {
    if (!{'ws', 'wss'}.contains(endpoint.scheme) ||
        endpoint.host.isEmpty ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        (endpoint.path.isNotEmpty && endpoint.path != '/') ||
        token.trim().isEmpty ||
        timeout <= Duration.zero ||
        requestTimeout <= Duration.zero) {
      throw ArgumentError(
          'Expected WebSocket base address, token and positive timeout');
    }
    var abandoned = false;
    final connecting = WebSocket.connect(endpoint.toString(),
        headers: {'Authorization': 'Bearer $token'}, customClient: httpClient);
    connecting.then<void>((socket) {
      if (abandoned) unawaited(socket.close());
    }, onError: (Object _) {});
    final socket = await connecting.timeout(timeout, onTimeout: () {
      abandoned = true;
      throw TimeoutException('WebSocket handshake timed out');
    });
    // Keep the path through NAT / the public tunnel alive and notice a peer
    // that vanished while the app was suspended. Without an explicit ping a
    // phone can keep a half-open socket and every request after resume waits
    // for its own timeout instead of reconnecting once.
    socket.pingInterval = const Duration(seconds: 20);
    return DwoConnection._(
        socket.asyncMap<JsonObject>(_decodeSocketFrame),
        (_, encoded) async => socket.add(encoded),
        () async => socket.close(),
        requestTimeout);
  }

  // Keep small token deltas synchronous. asyncMap preserves wire order while
  // a large remote history page is decoded away from the UI isolate.
  static FutureOr<JsonObject> _decodeSocketFrame(dynamic message) {
    if (message is! String) {
      throw const FormatException('Expected a JSON text frame');
    }
    if (message.length >= 96 * 1024) {
      return Isolate.run(() => _decode(message));
    }
    return _decode(message);
  }

  static JsonObject _decode(String text) {
    final value = jsonDecode(text);
    if (value is! Map<String, dynamic>) {
      throw const FormatException('Expected a JSON object');
    }
    return Map<String, Object?>.from(value);
  }

  @override
  Future<JsonObject> request(JsonObject envelope) async {
    if (_closed) throw StateError('Daemon connection closed');
    final id = envelope['id'];
    if (envelope['jsonrpc'] != '2.0' || id is! String || id.isEmpty) {
      throw ArgumentError(
          'RPC requests require jsonrpc 2.0 and a non-empty string id');
    }
    if (_pending.containsKey(id)) throw StateError('Duplicate request id: $id');
    // Validate before registering the request and reuse the exact wire payload.
    final encoded = jsonEncode(envelope);
    final pending = Completer<JsonObject>();
    _pending[id] = pending;
    // Attach an error handler before a synchronous transport failure can fire.
    // The daemon gives side questions up to 120s, including first-token time.
    final timeout = envelope['method'] == 'session.btw' &&
            _requestTimeout == defaultRequestTimeout
        ? const Duration(seconds: 130)
        : _requestTimeout;
    final response = pending.future.timeout(timeout, onTimeout: () {
      throw TimeoutException(
        '${envelope['method']} 没有在 ${timeout.inSeconds}s 内返回',
        timeout,
      );
    });
    unawaited(_send(envelope, encoded)
        .catchError((Object error, StackTrace stack) => _fail(error, stack)));
    try {
      return await response;
    } finally {
      if (identical(_pending[id], pending)) _pending.remove(id);
    }
  }

  @override
  Future<DwoRawSubscription> subscribe(JsonObject envelope) async {
    if (_closed || _subscribed) {
      throw StateError('One management subscription per connection');
    }
    if (envelope['method'] != 'event.subscribe') {
      throw ArgumentError('Expected event.subscribe');
    }
    _subscribed = true;
    final events = StreamController<JsonObject>();
    _events = events;
    try {
      final response = await request(envelope);
      return DwoRawSubscription(response, events.stream);
    } catch (_) {
      await close();
      rethrow;
    }
  }

  void _receive(JsonObject frame) {
    if (_closed) return;
    _lastActivity = DateTime.now();
    try {
      if (frame['jsonrpc'] != '2.0') {
        throw const FormatException('Invalid RPC version');
      } else if (frame.containsKey('id')) {
        final id = frame['id'];
        if (id is! String ||
            frame.containsKey('result') == frame.containsKey('error') ||
            (frame.containsKey('error') && frame['error'] is! Map)) {
          throw const FormatException('Invalid RPC response');
        }
        _pending.remove(id)?.complete(frame);
      } else if (frame['method'] == 'session.btw.delta') {
        final params = frame['params'];
        if (params is Map && _btwDeltas.hasListener) {
          _btwDeltas.add(Map<String, Object?>.from(params));
        }
      } else if (frame['method'] == 'session.progress') {
        final params = frame['params'];
        if (params is Map && _progress.hasListener) {
          _progress.add(Map<String, Object?>.from(params));
        }
      } else if (frame['method'] == 'session.event') {
        final params = frame['params'];
        if (params is! Map) {
          throw const FormatException('Invalid session.event payload');
        }
        _sessionEvents.add(Map<String, Object?>.from(params));
      } else {
        DwoEvent.fromEnvelope(frame);
        _events?.add(frame);
      }
    } catch (error, stack) {
      _fail(error, stack);
    }
  }

  void _fail(Object error, [StackTrace? stack]) {
    if (_closed) return;
    for (final pending in _pending.values) {
      pending.completeError(error, stack);
    }
    _pending.clear();
    _events?.addError(error, stack);
    if (_sessionEvents.hasListener) _sessionEvents.addError(error, stack);
    unawaited(close());
  }

  @override
  Future<void> close() => _closing ??= _close();
  Future<void> _close() async {
    _closed = true;
    for (final pending in _pending.values) {
      pending.completeError(StateError('Daemon connection closed'));
    }
    _pending.clear();
    unawaited(_sessionEvents.close());
    unawaited(_btwDeltas.close());
    unawaited(_progress.close());
    final events = _events;
    _events = null;
    if (events != null) unawaited(events.close());
    await _subscription.cancel();
    await _closeTransport();
  }
}
