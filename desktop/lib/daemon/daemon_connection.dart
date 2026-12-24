import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/connection/data/connection_repository.dart';
import '../features/connection/data/device_pairing.dart'
    show DeviceInvite, withDeviceRoute;
import '../features/connection/data/connect_bridge.dart';
import '../features/connection/model/connection_profile.dart';
import '../features/connection/state/connection_controller.dart';
import '../l10n/dwo_l10n.dart';
import '../storage/app_paths.dart';
import 'launcher_exit.dart';

const _eventHistory = 256;
typedef EventResume = ({int cursor, String bootId});

/// 一条能力表（`dwo.capabilities` 的 `methods`）是否支持指定方法。
bool capabilitySupports(Iterable<String> methods, String method) =>
    methods.contains(method);

class DaemonConnection {
  DaemonConnection({
    required this.profile,
    required this.rpc,
    required this.capabilities,
    this.endpoint,
  });

  final ConnectionProfile profile;
  final DwoRpcClient rpc;
  final DwoCapabilities capabilities;
  final Uri? endpoint;
  DwoConnection get transport => rpc.transport as DwoConnection;
  DwoEventSubscription? _handshakeEvents;
  DateTime? _lastRouteRefresh;
  DateTime _lastStateCheck = DateTime.now();

  /// True only if the previous inventory can be advanced by a contiguous
  /// replay from this host. The shell must also have that inventory cached.
  bool get replayedInventory => _replayedInventory;
  bool _replayedInventory = false;

  /// The shell starts before the first replayed event. Delivery is async, so
  /// the transport can already be ahead when this connection is dropped.
  int? get initialEventCursor => _initialEventCursor;
  int? _initialEventCursor;
  int? get receivedEventCursor => _receivedEventCursor;
  int? _receivedEventCursor;

  /// 这条连接能不能调 `method`（见 [capabilitySupports]）。
  bool supports(String method) =>
      capabilitySupports(capabilities.methods, method);

  /// Releases only client resources. No lifecycle RPC is sent.
  Future<void> close() => rpc.close();
}

class DaemonConnector {
  const DaemonConnector(this._localDaemonLauncher);

  final LocalDaemonLauncher _localDaemonLauncher;

  Future<DaemonConnection> open(
    ConnectionProfile profile,
    ConnectionCredentials tokens, {
    EventResume? resumeState,
  }) async {
    late final DwoConnection transport;
    Uri? connectedEndpoint;
    if (profile.isLocal) {
      await _localDaemonLauncher.prepareInstalledMac();
      DwoConnection? local;
      Object? firstError;
      // 这儿的 3 秒只管**开管道**（daemon 没起来要赶紧回头拉 launcher）；
      // 请求本身另有 `DwoConnection.defaultRequestTimeout`（60s）——
      // 微信扫码的 poll 是上游 35s 长轮询，不能拿连接这 3 秒去卡它。
      try {
        local = await DwoConnection.connectLocal(
          timeout: const Duration(seconds: 3),
        );
      } catch (connectionError) {
        firstError = connectionError;
      }
      if (local == null) {
        // launcher 的退出码只反映它自己的健康探测；即使 daemon 已经起来，
        // 探测失败也会让它以非 0 退出。所以失败后再连一次，保证点一次就能连上。
        Object? startupError;
        try {
          await _localDaemonLauncher.ensureStarted();
        } catch (error) {
          startupError = error;
        }
        try {
          local = await DwoConnection.connectLocal(
            timeout: const Duration(seconds: 3),
          );
        } catch (retryError) {
          final logPath = _localDaemonLauncher.logPath;
          throw StateError(
            '本机后端启动失败：${startupError ?? retryError}\n日志：$logPath\n首次连接错误：$firstError',
          );
        }
      }
      transport = local;
    } else {
      final endpoints = profile.endpoints
          .where(
            (endpoint) => profile.pairingHostId != null
                ? endpoint.scheme == 'wss' || validPeerRoute(endpoint)
                : {'ws', 'wss'}.contains(endpoint.scheme),
          )
          .toList();
      if (endpoints.isEmpty) {
        throw FormatException(DwoL10n.translate('请输入有效的 WebSocket 地址'));
      }
      if (!tokens.isComplete) throw StateError('Token 不能为空');
      final (route, connected) = await firstConnected<DwoConnection>(
        endpoints,
        (route) => withDeviceRoute(
          route,
          profile.lanPin,
          tokens.token!,
          (endpoint, client, timeout) => DwoConnection.connectWebSocket(
            endpoint,
            token: tokens.token!,
            httpClient: client,
            timeout: profile.pairingHostId == null
                ? const Duration(seconds: 30)
                : timeout,
          ),
        ),
        (transport) => transport.close(),
      );
      connectedEndpoint = route;
      transport = connected;
    }
    final rpc = DwoRpcClient(transport);
    try {
      // All requests carry their own ID. Re-negotiate the caller's scope on
      // this socket, but don't wait a full RTT between independent reads.
      late final DwoCapabilities capabilities;
      late final JsonObject status;
      DwoEventSubscription? subscription;
      await Future.wait<void>([
        rpc.capabilities(compact: !profile.isLocal).then((value) {
          capabilities = value;
        }),
        rpc.daemonGet(healthOnly: true).then((value) {
          status = value;
        }),
        if (resumeState != null)
          rpc
              .subscribeEvents(
                cursor: resumeState.cursor,
                bootId: resumeState.bootId,
                limit: _eventHistory,
                sessionState: true,
              )
              .then((value) {
                subscription = value;
              }),
      ], eagerError: true);
      if (capabilities.protocolVersion < 4) {
        throw StateError(
          DwoL10n.translate('当前 daemon 不支持 Management RPC v4，请更新后端'),
        );
      }
      if (status['healthy'] != true) {
        throw StateError(DwoL10n.translate('daemon 尚未就绪'));
      }
      if (profile.isLocal && Platform.isMacOS) {
        final paths = AppPaths.current;
        final remotePath = status['profileRoot'];
        if (paths != null && paths.installed && remotePath is String) {
          final active = await Directory(remotePath).resolveSymbolicLinks();
          final expected = await Directory(paths.profilePath)
              .resolveSymbolicLinks();
          if (active != expected) {
            throw StateError('本机后端正在使用其他 profile：$remotePath');
          }
        }
      }
      return DaemonConnection(
        profile: profile,
        rpc: rpc,
        capabilities: capabilities,
        endpoint: connectedEndpoint,
      ).._handshakeEvents = subscription;
    } catch (_) {
      await rpc.close();
      rethrow;
    }
  }
}

final daemonConnectorProvider = Provider<DaemonConnector>(
  (ref) => DaemonConnector(const LocalDaemonLauncher()),
);

class LocalDaemonLauncher {
  const LocalDaemonLauncher();

  static Future<void>? _macSetup;

  Future<void> prepareInstalledMac() async {
    if (!Platform.isMacOS) return;
    final paths = AppPaths.current ?? await AppPaths.initialize();
    if (!paths.installed) return;
    final setup = _macSetup ??= _prepareMac(paths);
    try {
      await setup;
    } catch (_) {
      if (identical(_macSetup, setup)) _macSetup = null;
      rethrow;
    }
  }

  static Future<void> _prepareMac(AppPaths paths) async {
    final result = await Process.run(paths.daemonPath, [
      'desktop-setup',
      '--path',
      paths.profilePath,
    ]);
    final info = '${result.stderr}'.trim();
    if (result.exitCode != 0) {
      throw StateError(
        info.isEmpty ? 'DwoAgent setup: ${result.exitCode}' : info,
      );
    }
    if (info.isNotEmpty) {
      await File(paths.launcherLogPath).writeAsString(
        '${DateTime.now().toIso8601String()} $info\n',
        mode: FileMode.append,
      );
    }
  }

  String get logPath =>
      AppPaths.current?.launcherLogPath ??
      'logs${Platform.pathSeparator}launcher.log';

  Future<void> ensureStarted() async {
    final paths = AppPaths.current ?? await AppPaths.initialize();
    final launcher = File(paths.launcherPath);
    if (!await launcher.exists()) {
      throw StateError('找不到后端启动器：${paths.launcherPath}');
    }
    final process = await Process.start(launcher.path, [
      '--path',
      paths.profilePath,
    ]);
    await waitForLauncherExit(process);
  }
}

enum DaemonConnectionPhase { disconnected, connecting, connected, reconnecting }

class DaemonConnectionState {
  const DaemonConnectionState({
    this.phase = DaemonConnectionPhase.disconnected,
    this.connection,
    this.error,
    this.revision = 0,
  });

  final DaemonConnectionPhase phase;
  final DaemonConnection? connection;
  final String? error;
  final int revision;
}

/// One active host per GUI scope. Switching hosts invalidates all remote state.
class DaemonConnectionController extends Notifier<DaemonConnectionState> {
  final _eventBus = StreamController<(DaemonConnection, DwoEvent)>.broadcast();
  // A queued replay from a detached socket must never update its successor.
  Stream<DwoEvent> get events => _eventBus.stream
      .where((entry) => identical(entry.$1, _owned))
      .map((entry) => entry.$2);
  StreamSubscription<DwoEvent>? _events;
  Timer? _heartbeat;
  Timer? _retry;
  Timer? _refresh;
  DaemonConnection? _owned;
  ConnectionProfile? _profile;
  ConnectionCredentials? _tokens;
  int _generation = 0;
  int _switchGeneration = 0;
  int _attempt = 0;
  int _healthCheck = 0;
  int? _resumeCheck;
  bool _suspended = false;
  Future<void>? _opening;
  int _openingGeneration = -1;
  final _cursors = <String, int>{};
  final _bootIds = <String, String>{};
  final _stateHosts = <String>{};
  final _buffered = SplayTreeMap<int, DwoEvent>();
  Future<bool>? _eventRead;
  bool _retryEventRead = false;
  int _stalledReads = 0;

  @override
  DaemonConnectionState build() {
    ref.onDispose(() {
      _generation++;
      _switchGeneration++;
      _healthCheck++;
      _heartbeat?.cancel();
      _retry?.cancel();
      _refresh?.cancel();
      _eventBus.close();
      unawaited(_events?.cancel());
      unawaited(_owned?.close());
    });
    return const DaemonConnectionState();
  }

  Future<void> connect(
    ConnectionProfile profile,
    ConnectionCredentials tokens,
  ) async {
    final attempt = ++_switchGeneration;
    final hadConnection = _owned != null;
    if (!hadConnection) {
      state = DaemonConnectionState(
        phase: DaemonConnectionPhase.connecting,
        revision: state.revision,
      );
    }
    DaemonConnection? candidate;
    try {
      candidate = await _openCandidate(profile, tokens);
      if (!ref.mounted || attempt != _switchGeneration) {
        await candidate.close();
        return;
      }
      final subscription = await _subscribe(candidate);
      if (!ref.mounted || attempt != _switchGeneration) {
        await candidate.close();
        return;
      }
      final generation = ++_generation;
      final events = _events;
      final previous = _owned;
      _retry?.cancel();
      _heartbeat?.cancel();
      _refresh?.cancel();
      _profile = profile;
      _tokens = tokens;
      _activate(candidate, subscription, generation);
      unawaited(events?.cancel());
      unawaited(previous?.close());
    } catch (error) {
      await candidate?.close();
      if (!ref.mounted || attempt != _switchGeneration) return;
      if (_owned == null && _profile == null) {
        state = DaemonConnectionState(
          error: error.toString(),
          revision: state.revision,
        );
      }
      rethrow;
    }
  }

  Future<DaemonConnection> _openCandidate(
    ConnectionProfile profile,
    ConnectionCredentials tokens,
  ) async {
    final key = _hostKey(profile);
    final cursor = _cursors[key];
    final boot = _bootIds[key];
    // Only pipeline a subscription after this host negotiated state replay.
    // Probe-only connections and first contact never subscribe speculatively.
    final resume =
        !profile.isLocal &&
            _stateHosts.contains(key) &&
            cursor != null &&
            boot != null
        ? (cursor: cursor, bootId: boot)
        : null;
    try {
      return await ref
          .read(daemonConnectorProvider)
          .open(profile, tokens, resumeState: resume);
    } on DwoRpcException {
      // The server may have been downgraded. Negotiate first on the retry.
      _stateHosts.remove(key);
      rethrow;
    }
  }

  Future<DwoEventSubscription> _subscribe(DaemonConnection connection) {
    final existing = connection._handshakeEvents;
    if (existing != null) {
      connection._handshakeEvents = null;
      return Future.value(existing);
    }
    final withState = connection.supports('event.read');
    final key = _hostKey(connection.profile);
    return connection.rpc.subscribeEvents(
      cursor: _cursors[key],
      bootId: withState ? _bootIds[key] : null,
      limit: withState ? _eventHistory : 500,
      sessionState: withState,
    );
  }

  static bool _continuous(DwoEventReplay replay) {
    if (replay.truncated) return false;
    var cursor = replay.cursor;
    for (final event in replay.events) {
      if (event.seq != ++cursor) return false;
    }
    return cursor == replay.nextCursor;
  }

  void _activate(
    DaemonConnection connection,
    DwoEventSubscription subscription,
    int generation,
  ) {
    final hostKey = _hostKey(connection.profile);
    final previousCursor = _cursors[hostKey];
    final previousBootId = _bootIds[hostKey];
    final replay = subscription.replay;
    final nextBootId = replay.bootId;
    final sameBoot =
        previousBootId != null &&
        nextBootId != null &&
        previousBootId == nextBootId;
    if (nextBootId != null && nextBootId.isNotEmpty) {
      _bootIds[hostKey] = nextBootId;
    } else {
      _bootIds.remove(hostKey);
    }
    final withState = connection.supports('event.read');
    if (withState) {
      _stateHosts.add(hostKey);
    } else {
      _stateHosts.remove(hostKey);
    }
    connection._replayedInventory =
        withState &&
        sameBoot &&
        previousCursor != null &&
        replay.cursor <= previousCursor &&
        _continuous(replay);
    _buffered.clear();
    _eventRead = null;
    _retryEventRead = false;
    _stalledReads = 0;
    // An existing socket can advance while its replacement is handshaking.
    _cursors[hostKey] =
        sameBoot &&
            previousCursor != null &&
            previousCursor > replay.nextCursor &&
            !replay.truncated
        ? previousCursor
        : replay.nextCursor;
    connection._receivedEventCursor = _cursors[hostKey];
    connection._initialEventCursor = withState
        ? (connection.replayedInventory ? previousCursor : _cursors[hostKey])
        : null;
    _owned = connection;
    _healthCheck++;
    _attempt = 0;
    _retry?.cancel();
    _retry = null;
    state = DaemonConnectionState(
      phase: DaemonConnectionPhase.connected,
      connection: connection,
      revision: state.revision + 1,
    );
    if (sameBoot &&
        !replay.truncated &&
        (!withState || connection.replayedInventory)) {
      for (final missed in replay.events) {
        if (generation != _generation) break;
        if (previousCursor != null && missed.seq <= previousCursor) continue;
        _eventBus.add((connection, missed));
      }
    }
    _events = subscription.events.listen(
      (event) {
        if (generation != _generation || !identical(connection, _owned)) return;
        if (withState) {
          final cursor = _cursors[hostKey]!;
          if (event.seq <= cursor) return;
          if (event.seq > cursor + 1) {
            // Keep later live patches behind the gap, including notifications.
            _buffered[event.seq] = event;
            if (_buffered.length > _eventHistory) {
              _resync(hostKey, _buffered.lastKey()!);
            } else if (_eventRead == null && !_suspended && !_retryEventRead) {
              unawaited(_catchUp(connection));
            }
            return;
          }
        }
        connection._lastStateCheck = DateTime.now();
        _publishEvent(hostKey, event);
        _flushBuffered(hostKey);
      },
      onError: (Object error) {
        if (identical(connection, _owned)) _lost(generation, error);
      },
      onDone: () {
        if (identical(connection, _owned)) {
          _lost(generation, StateError(DwoL10n.translate('管理连接已关闭')));
        }
      },
    );
    unawaited(_syncPairedRoutes(connection, generation));
    _startHeartbeat(connection, generation);
  }

  void _publishEvent(String hostKey, DwoEvent event) {
    final source = _owned!;
    source._receivedEventCursor = event.seq;
    _cursors[hostKey] = event.seq;
    _eventBus.add((source, event));
  }

  void _flushBuffered(String hostKey) {
    while (_buffered.isNotEmpty) {
      final seq = _cursors[hostKey]! + 1;
      final next = _buffered.remove(seq);
      if (next == null) break;
      _publishEvent(hostKey, next);
    }
    if (_buffered.isEmpty) _stalledReads = 0;
  }

  void _resync(String hostKey, int cursor) {
    _buffered.clear();
    _retryEventRead = false;
    _stalledReads = 0;
    _publishEvent(
      hostKey,
      DwoEvent(
        seq: cursor,
        name: 'session.resync',
        params: const {},
        isReplay: true,
      ),
    );
  }

  // Never leave all subsequent live events stuck behind one unfillable gap.
  void _retryOrResync(String hostKey) {
    if (_buffered.isNotEmpty && ++_stalledReads >= 2) {
      _resync(hostKey, _buffered.lastKey()!);
    } else {
      _retryEventRead = true;
      // A gap can be observed partway through a long idle interval.
      // If a probe is in flight it schedules the retry on completion.
      if (_heartbeat != null && _owned != null) {
        _startHeartbeat(_owned!, _generation);
      }
    }
  }

  /// Read only missing sequence numbers. A second event.subscribe would
  /// replace the existing stream and could lose updates during the handoff.
  Future<bool> _catchUp(DaemonConnection connection) {
    // A wake-up, a heartbeat and a live gap can all require the same page.
    // Keep one read in flight and let every caller observe its result.
    return _eventRead ??= _readPage(connection).whenComplete(() {
      if (!ref.mounted || !identical(_owned, connection)) return;
      _eventRead = null;
      if (!_suspended && !_retryEventRead && _buffered.isNotEmpty) {
        unawaited(_catchUp(connection));
      }
    });
  }

  Future<bool> _readPage(DaemonConnection connection) async {
    final hostKey = _hostKey(connection.profile);
    final cursor = _cursors[hostKey]!;
    final boot = _bootIds[hostKey];
    if (boot == null || !connection.supports('event.read')) {
      _resync(hostKey, cursor);
      return true;
    }
    _retryEventRead = false;
    final generation = _generation;
    bool current() =>
        ref.mounted &&
        generation == _generation &&
        identical(connection, _owned);
    try {
      final replay = await connection.rpc
          .readEvents(
            cursor: cursor,
            bootId: boot,
            limit: _eventHistory,
            sessionState: true,
          )
          .timeout(const Duration(seconds: 4));
      if (!current()) return false;
      connection._lastStateCheck = DateTime.now();
      if (replay.bootId != boot) {
        final next = replay.bootId;
        if (next == null || next.isEmpty) {
          _bootIds.remove(hostKey);
        } else {
          _bootIds[hostKey] = next;
        }
        _resync(hostKey, replay.nextCursor);
        return true;
      }
      if (replay.cursor != cursor || !_continuous(replay)) {
        final latest = _buffered.lastKey() ?? _cursors[hostKey]!;
        _resync(
          hostKey,
          latest > replay.nextCursor ? latest : replay.nextCursor,
        );
        return true;
      }
      for (final event in replay.events) {
        // Live frames may already have arrived while event.read was in flight.
        if (event.seq <= _cursors[hostKey]!) continue;
        _publishEvent(hostKey, _buffered.remove(event.seq) ?? event);
      }
      _flushBuffered(hostKey);
      if (_cursors[hostKey] != cursor) {
        _stalledReads = 0;
      } else if (_buffered.isNotEmpty) {
        _retryOrResync(hostKey);
      }
      return true;
    } catch (error) {
      // Preserve the cursor across temporary failures. The next healthy
      // heartbeat retries this small read without reloading every session.
      if (!current()) return false;
      if (error is FormatException ||
          (error is DwoRpcException && error.code == 'method_not_found')) {
        _stateHosts.remove(hostKey);
        _resync(hostKey, _buffered.lastKey() ?? _cursors[hostKey]!);
        return true;
      } else {
        _retryOrResync(hostKey);
      }
      // An explicit RPC error still proves the transport is responsive.
      return error is DwoRpcException;
    }
  }

  bool _canProbeCursor(DaemonConnection connection) {
    final key = _hostKey(connection.profile);
    return _stateHosts.contains(key) && _bootIds.containsKey(key);
  }

  /// One health check at a time, scheduled after the previous result.
  ///
  /// A periodic timer could stack requests while the app is suspended and a
  /// reply is stuck behind a long replay; a self-rescheduling timer keeps the
  /// first failure authoritative instead of racing several stale checks.
  void _startHeartbeat(DaemonConnection connection, int generation) {
    _heartbeat?.cancel();
    _heartbeat = null;
    if (_suspended || !ref.mounted) return;
    const remoteInterval = Duration(seconds: 15);
    final delay = connection.profile.isLocal || _retryEventRead
        ? const Duration(seconds: 5)
        : remoteInterval;
    _heartbeat = Timer(delay, () async {
      _heartbeat = null;
      if (_suspended ||
          !ref.mounted ||
          generation != _generation ||
          !identical(_owned, connection)) {
        return;
      }
      // A contiguous live event is already a signal of stream health.
      final since = DateTime.now().difference(connection._lastStateCheck);
      if (!connection.profile.isLocal &&
          !_retryEventRead &&
          !since.isNegative &&
          since < remoteInterval) {
        unawaited(_syncPairedRoutes(connection, generation));
        _startHeartbeat(connection, generation);
        return;
      }
      final check = ++_healthCheck;
      await _checkConnection(connection, generation, check, resume: false);
    });
  }

  Future<void> _syncPairedRoutes(
    DaemonConnection connection,
    int generation,
  ) async {
    if (connection.profile.pairingHostId == null ||
        !connection.supports('device.route.list')) {
      return;
    }
    final now = DateTime.now();
    final last = connection._lastRouteRefresh;
    if (last != null &&
        !now.isBefore(last) &&
        now.difference(last) < const Duration(minutes: 1)) {
      return;
    }
    connection._lastRouteRefresh = now;
    try {
      final result = await connection.rpc
          .call('device.route.list')
          .timeout(const Duration(seconds: 2));
      if (!ref.mounted || generation != _generation || _owned != connection) {
        return;
      }
      final current = _profile;
      if (current == null || current.id != connection.profile.id) return;
      final suppliedPin = result['lanPin'];
      final pin =
          suppliedPin is String &&
              RegExp(r'^[0-9a-f]{64}$').hasMatch(suppliedPin)
          ? suppliedPin
          : current.lanPin;
      final routes = DeviceInvite.parseRoutes(result['routes'], pin);
      if (routes == null) return;
      // Retain stable peer IDs across temporary relay outages. A disabled
      // provider disappears on the next successful route refresh.
      final activePeers = result['activePeers'] as List? ?? const [];
      final preferred = {
        ...routes,
        for (final previous in current.endpoints)
          if (result['authoritative'] != true ||
              (validPeerRoute(previous) &&
                  activePeers.contains(previous.scheme) &&
                  !routes.any((route) => route.scheme == previous.scheme)))
            previous,
      };
      // Prefer the endpoint that is actually carrying this connection, so a
      // phone on cellular does not spend the next handshake timing out on
      // unreachable LAN addresses first. Newly advertised routes still follow
      // it as alternates, so a retired tunnel endpoint is replaced on the next
      // reconnect instead of being forgotten while it is still usable.
      final connected = connection.endpoint;
      final ordered = <Uri>[
        if (connected != null && preferred.contains(connected)) connected,
        ...preferred
            .where((uri) => DeviceInvite.privateLanAddress(uri.host))
            .where((uri) => uri != connected)
            .take(4),
        ...preferred
            .where((uri) => !DeviceInvite.privateLanAddress(uri.host))
            .where((uri) => uri != connected)
            .take(4),
      ];
      if (ordered.map((route) => route.toString()).join('\n') ==
              current.endpoints.join('\n') &&
          pin == current.lanPin) {
        return;
      }
      final updated = current.copyWith(
        address: ordered.first.toString(),
        alternateAddresses: ordered
            .skip(1)
            .map((uri) => uri.toString())
            .toList(),
        lanPin: pin,
      );
      _profile = updated;
      await ref
          .read(connectionControllerProvider.notifier)
          .refreshPairedRoutes(updated);
    } catch (_) {
      // An authenticated reconnect can still use the last known addresses.
      connection._lastRouteRefresh = null;
    }
  }

  Future<void> _open(int generation, {bool initial = false}) async {
    final profile = _profile;
    final tokens = _tokens;
    if (profile == null || tokens == null || generation != _generation) return;
    state = DaemonConnectionState(
      phase: initial
          ? DaemonConnectionPhase.connecting
          : DaemonConnectionPhase.reconnecting,
      revision: state.revision,
      error: state.error,
    );
    DaemonConnection? connection;
    try {
      connection = await _openCandidate(profile, tokens);
      if (generation != _generation) {
        await connection.close();
        return;
      }
      final subscription = await _subscribe(connection);
      if (generation != _generation) {
        await connection.close();
        return;
      }
      _activate(connection, subscription, generation);
    } catch (error) {
      await connection?.close();
      if (generation != _generation) return;
      state = DaemonConnectionState(
        phase: initial
            ? DaemonConnectionPhase.disconnected
            : DaemonConnectionPhase.reconnecting,
        error: error.toString(),
        revision: state.revision,
      );
      if (initial) rethrow;
      _scheduleRetry(generation);
    }
  }

  /// Coalesce retry/probe triggers into one in-flight connection attempt.
  Future<void> _startOpen(int generation, {bool initial = false}) {
    final pending = _opening;
    if (pending != null && _openingGeneration == generation) return pending;
    final future = _open(generation, initial: initial);
    _opening = future;
    _openingGeneration = generation;
    return future.whenComplete(() {
      if (identical(_opening, future)) {
        _opening = null;
        _openingGeneration = -1;
      }
    });
  }

  void refresh() {
    _refresh?.cancel();
    _refresh = Timer(const Duration(milliseconds: 100), () {
      if (state.connection == null) return;
      state = DaemonConnectionState(
        phase: state.phase,
        connection: state.connection,
        revision: state.revision + 1,
      );
    });
  }

  String _hostKey(ConnectionProfile profile) => profile.pairingHostId != null
      ? '${profile.id}|pair:${profile.pairingHostId}'
      : '${profile.id}|${profile.endpoint ?? 'local'}';

  void _lost(int generation, Object error) {
    if (generation != _generation || state.connection == null) return;
    _healthCheck++;
    _heartbeat?.cancel();
    _heartbeat = null;
    unawaited(_events?.cancel());
    _events = null;
    _buffered.clear();
    final connection = _owned;
    _owned = null;
    unawaited(connection?.close());
    state = DaemonConnectionState(
      phase: DaemonConnectionPhase.reconnecting,
      error: error.toString(),
      revision: state.revision + 1,
    );
    if (!_suspended) _scheduleRetry(generation);
  }

  void _scheduleRetry(int generation) {
    _retry?.cancel();
    _retry = null;
    if (_suspended || !ref.mounted) return;
    final delay = Duration(seconds: 1 << (_attempt++).clamp(0, 4));
    _retry = Timer(delay, () {
      _retry = null;
      unawaited(_startOpen(generation));
    });
  }

  /// Immediately probes an active connection or restarts a backed-off retry.
  ///
  /// Mobile OSes suspend sockets in the background; invoking this on
  /// `AppLifecycleState.resumed` recovers immediately instead of waiting for
  /// heartbeat or exponential backoff timers. A single slow reply must not
  /// tear down a healthy socket: mobile radios often need a moment after wake,
  /// and a reconnect would trigger a full replay behind which the next probe
  /// queues again. Only two consecutive timeouts count as a loss.
  void probeOrReconnect() {
    if (!ref.mounted) return;
    _suspended = false;
    // A wake-up is a fresh chance: do not inherit the 16s backoff accumulated
    // by failures while the app was in the background.
    _attempt = 0;
    if (_owned == null) {
      if (_profile != null &&
          _tokens != null &&
          (state.phase == DaemonConnectionPhase.reconnecting ||
              state.phase == DaemonConnectionPhase.disconnected)) {
        _retry?.cancel();
        _retry = null;
        unawaited(_startOpen(_generation));
      }
      return;
    }
    final connection = _owned!;
    final generation = _generation;
    if (_resumeCheck == _healthCheck) return;
    // Invalidate any heartbeat check that was in flight when the app was
    // suspended. Its eventual timeout says nothing about the socket now.
    final check = ++_healthCheck;
    _resumeCheck = check;
    _heartbeat?.cancel();
    _heartbeat = null;
    unawaited(_checkConnection(connection, generation, check, resume: true));
  }

  Future<void> _checkConnection(
    DaemonConnection connection,
    int generation,
    int check, {
    required bool resume,
  }) async {
    final cursorProbe = _canProbeCursor(connection);
    final alive = await _probe(connection, check, cursorProbe);
    if (_resumeCheck == check) _resumeCheck = null;
    if (!ref.mounted ||
        _suspended ||
        generation != _generation ||
        check != _healthCheck ||
        !identical(_owned, connection)) {
      return;
    }
    // A slow control reply may be queued behind a running turn. Don't
    // restart a busy socket and put a replay in front of the next probe.
    if (!alive && !_activeRecently(connection)) {
      _lost(generation, StateError(DwoL10n.translate('管理连接已断开')));
      return;
    }
    if (resume && !cursorProbe) {
      // Legacy servers cannot prove continuity. Reconcile their inventory
      // once on resume, never on every periodic health check.
      final key = _hostKey(connection.profile);
      _resync(key, _cursors[key]!);
    }
    unawaited(_syncPairedRoutes(connection, generation));
    _startHeartbeat(connection, generation);
  }

  static bool _activeRecently(DaemonConnection connection) =>
      DateTime.now().difference(connection.transport.lastActivity) <
      const Duration(seconds: 5);

  Future<bool> _probe(
    DaemonConnection connection,
    int check,
    bool cursorProbe,
  ) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      if (!ref.mounted ||
          check != _healthCheck ||
          !identical(_owned, connection)) {
        return false;
      }
      try {
        if (cursorProbe) {
          // This round trip verifies liveness and reconciles the cursor even
          // when the missing patch is the very last event in the stream.
          if (await _catchUp(connection)) return true;
        } else {
          await connection.rpc
              .daemonGet(healthOnly: true)
              .timeout(const Duration(seconds: 4));
          connection._lastStateCheck = DateTime.now();
          return true;
        }
      } on TimeoutException {
        // Give a sleeping radio one more chance below.
      } catch (_) {
        // A transport error is definitive; only timeouts get a second chance.
        return false;
      }
      if (attempt == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
    return false;
  }

  /// Stop background probing/reconnecting without closing the transport.
  ///
  /// Android/iOS freeze the isolate shortly after `paused`; any heartbeat that
  /// happens to fire first would otherwise mark the socket lost and leave a
  /// backoff timer that keeps reconnecting as soon as the app wakes.
  void suspend() {
    if (!ref.mounted) return;
    _suspended = true;
    _healthCheck++;
    _heartbeat?.cancel();
    _heartbeat = null;
    _retry?.cancel();
    _retry = null;
  }

  /// Reconcile only after a real suspension. A momentary loss of focus (such
  /// as a permission dialog) must not replace a pending wake-up probe.
  void resume() {
    if (!ref.mounted) return;
    if (!_suspended && _owned != null) return;
    probeOrReconnect();
  }

  /// Invalidate an unfinished host switch without closing an active host.
  void cancelPendingConnect() {
    _switchGeneration++;
    if (_owned == null) {
      state = DaemonConnectionState(revision: state.revision);
    }
  }

  Future<void> disconnect() async {
    _generation++;
    _switchGeneration++;
    _healthCheck++;
    _suspended = false;
    _attempt = 0;
    _profile = null;
    _tokens = null;
    _retry?.cancel();
    _heartbeat?.cancel();
    _refresh?.cancel();
    final events = _events;
    final connection = _owned;
    _events = null;
    _buffered.clear();
    _owned = null;
    state = DaemonConnectionState(revision: state.revision + 1);
    await events?.cancel();
    await connection?.close();
  }
}

final daemonControllerProvider =
    NotifierProvider<DaemonConnectionController, DaemonConnectionState>(
      DaemonConnectionController.new,
    );

final daemonConnectionProvider = Provider<DaemonConnection?>(
  (ref) => ref.watch(daemonControllerProvider.select((s) => s.connection)),
);

final daemonRevisionProvider = Provider<int>(
  (ref) => ref.watch(daemonControllerProvider.select((s) => s.revision)),
);

/// Backend events are exposed independently from the connection revision.
/// Consumers can patch the affected object without rebuilding their page.
final daemonEventsProvider = StreamProvider<DwoEvent>((ref) {
  return ref.read(daemonControllerProvider.notifier).events;
});
