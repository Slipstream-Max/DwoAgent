import 'dart:math';
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app_shell/client_platform.dart';
import '../../../storage/storage_providers.dart';
import '../../../daemon/daemon_connection.dart';
import '../data/connection_probe.dart';
import '../../../l10n/dwo_l10n.dart';
import '../data/connection_repository.dart';
import '../model/connection_profile.dart';

final connectionRepositoryProvider = Provider<ConnectionRepository>(
  (ref) => ConnectionRepository(
    ref.watch(storageProvider),
    ref.watch(secretStoreProvider),
    allowLocal: !ref.watch(mobileClientProvider),
  ),
);

/// 探测实现。真实 transport 接进来时替换这里。
final connectionProbeProvider = Provider<ConnectionProbe>(
  (ref) => DaemonConnectionProbe(ref.watch(daemonConnectorProvider)),
);

/// 登录页/连接设置页看到的整体状态。
class ConnectionState {
  const ConnectionState({
    this.connections = const [],
    this.status = const {},
    this.activeId,
    this.pendingId,
    this.errors = const {},
  });

  final List<ConnectionProfile> connections;

  /// 每个连接当前的运行时状态。
  final Map<String, ConnectionStatus> status;

  /// 当前已连接（进入应用）的连接。
  final String? activeId;
  final String? pendingId;
  final Map<String, String> errors;

  ConnectionProfile? get defaultConnection {
    for (final connection in connections) {
      if (connection.isDefault) return connection;
    }
    return connections.firstOrNull;
  }

  ConnectionStatus statusOf(String id) =>
      status[id] ?? ConnectionStatus.unknown;

  ConnectionState copyWith({
    List<ConnectionProfile>? connections,
    Map<String, ConnectionStatus>? status,
    String? activeId,
    bool clearActiveId = false,
    String? pendingId,
    bool clearPendingId = false,
    Map<String, String>? errors,
  }) => ConnectionState(
    connections: connections ?? this.connections,
    status: status ?? this.status,
    activeId: clearActiveId ? null : (activeId ?? this.activeId),
    pendingId: clearPendingId ? null : (pendingId ?? this.pendingId),
    errors: errors ?? this.errors,
  );
}

class ConnectionController extends AsyncNotifier<ConnectionState> {
  /// 连接表的读改写串成一条队列：两个弹层同时保存时，后一个不能基于旧列表
  /// 把前一个刚加 / 刚删的连接覆盖掉。
  Future<void> _writeTail = Future.value();
  int _connectGeneration = 0;
  final _probeGenerations = <String, int>{};

  ConnectionRepository get _repository =>
      ref.read(connectionRepositoryProvider);

  Future<T> _serialize<T>(Future<T> Function() action) {
    final result = _writeTail.then((_) => action());
    _writeTail = result.then((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  @override
  Future<ConnectionState> build() async {
    ref.listen(daemonControllerProvider, (_, next) {
      final current = state.asData?.value;
      if (current == null || current.activeId == null) return;
      _setStatus(current.activeId!, switch (next.phase) {
        DaemonConnectionPhase.connected => ConnectionStatus.online,
        DaemonConnectionPhase.connecting ||
        DaemonConnectionPhase.reconnecting => ConnectionStatus.testing,
        DaemonConnectionPhase.disconnected => ConnectionStatus.offline,
      });
    });
    final connections = await _repository.load();
    return ConnectionState(connections: connections);
  }

  /// 新建一条远程连接；[makeDefault] 为真时同时改默认项。
  Future<ConnectionProfile> addConnection({
    required String name,
    required String address,
    required ConnectionCredentials tokens,
    bool makeDefault = false,
  }) => _serialize(() async {
    final current = state.requireValue;
    final profile = ConnectionProfile(
      id: _newId(),
      name: name,
      address: address,
    );
    await _repository.saveTokens(profile, tokens);
    var connections = [...current.connections, profile];
    if (makeDefault) connections = _withDefault(connections, profile.id);
    await _persist(connections);
    return _byId(profile.id);
  });

  /// 编辑已有连接（名称 / 地址 / token / 默认位）。
  Future<ConnectionProfile> savePairedConnection({
    required String hostId,
    required String name,
    required List<Uri> routes,
    required String token,
    String? lanPin,
  }) => _serialize(() async {
    final current = state.requireValue;
    final existing = current.connections
        .where((connection) => connection.pairingHostId == hostId)
        .firstOrNull;
    final profile = (existing ?? ConnectionProfile(id: _newId(), name: name))
        .copyWith(
          name: name,
          address: routes.first.toString(),
          alternateAddresses: routes
              .skip(1)
              .map((route) => route.toString())
              .toList(growable: false),
          pairingHostId: hostId,
          lanPin: lanPin,
        );
    await _repository.saveTokens(profile, ConnectionCredentials(token: token));
    await _persist([
      for (final connection in current.connections)
        if (connection.id == profile.id) profile else connection,
      if (existing == null) profile,
    ]);
    return profile;
  });

  Future<void> refreshPairedRoutes(ConnectionProfile profile) =>
      _serialize(() async {
        final current = state.asData?.value;
        final stored = current?.connections
            .where((item) => item.id == profile.id)
            .firstOrNull;
        if (current == null ||
            stored == null ||
            stored.pairingHostId != profile.pairingHostId) {
          return;
        }
        final updated = stored.copyWith(
          address: profile.address,
          alternateAddresses: profile.alternateAddresses,
          lanPin: profile.lanPin,
        );
        await _persist([
          for (final item in current.connections)
            if (item.id == updated.id) updated else item,
        ]);
      });

  Future<void> updateConnection({
    required String id,
    required String name,
    required String? address,
    required ConnectionCredentials tokens,
    required bool isDefault,
  }) => _serialize(() async {
    final current = state.requireValue;
    var connections = [
      for (final connection in current.connections)
        if (connection.id == id)
          connection.copyWith(
            name: name,
            address: connection.isLocal ? null : address,
            isDefault: isDefault,
          )
        else
          connection,
    ];
    connections = isDefault
        ? _withDefault(connections, id)
        : _withoutDefault(connections, id);
    await _repository.saveTokens(_byId(id), tokens);
    await _persist(connections);
  });

  /// 删除一条连接（本机不允许删）。
  Future<void> removeConnection(String id) => _serialize(() async {
    final current = state.requireValue;
    final target = current.connections.where((it) => it.id == id).firstOrNull;
    if (target == null || target.isLocal) return;
    if (current.activeId == id || current.pendingId == id) {
      throw StateError(DwoL10n.translate('请先切换到其他设备'));
    }

    var connections = [
      for (final connection in current.connections)
        if (connection.id != id) connection,
    ];
    // 删掉的是默认项时，把默认位交给本机（没有本机就给第一条）。
    if (target.isDefault) {
      final fallbackId = connections.where((it) => it.isLocal).firstOrNull?.id;
      final fallback = fallbackId ?? connections.firstOrNull?.id;
      if (fallback == null) {
        connections = [];
      } else {
        connections = _withDefault(connections, fallback);
      }
    }
    await _repository.deleteTokens(id);
    await _persist(connections);
  });

  Future<void> setDefault(String id) => _serialize(() async {
    final current = state.requireValue;
    await _persist(_withDefault(current.connections, id));
  });

  /// “测试连接”。编辑对话框里用当前表单值，列表里用已保存的值。
  Future<ProbeResult> testConnection({
    required ConnectionProfile profile,
    String? address,
    String? token,
  }) async {
    final generation = (_probeGenerations[profile.id] ?? 0) + 1;
    _probeGenerations[profile.id] = generation;
    final effectiveTokens = token == null
        ? await _repository.tokensFor(profile)
        : ConnectionCredentials(token: token);
    _setStatus(profile.id, ConnectionStatus.testing);
    final result = await ref
        .read(connectionProbeProvider)
        .probe(
          profile: profile,
          address: address,
          token: effectiveTokens.token,
        );
    if (!ref.mounted || generation != _probeGenerations[profile.id]) {
      return result;
    }
    _setStatus(
      profile.id,
      result.ok ? ConnectionStatus.online : ConnectionStatus.offline,
    );
    return result;
  }

  /// 记下“这条连接被用过了”，并把它提到列表前面。
  Future<ProbeResult> connect(ConnectionProfile profile) async {
    if (state.requireValue.pendingId != null) {
      return ProbeResult.failure(DwoL10n.translate('正在连接…'));
    }
    final generation = ++_connectGeneration;
    final current = state.requireValue;
    state = AsyncData(
      current.copyWith(
        pendingId: profile.id,
        errors: {...current.errors}..remove(profile.id),
        status: {...current.status, profile.id: ConnectionStatus.testing},
      ),
    );
    final stopwatch = Stopwatch()..start();
    try {
      final tokens = await _repository.tokensFor(profile);
      if (!ref.mounted || generation != _connectGeneration) {
        return ProbeResult.failure(DwoL10n.translate('连接已取消'));
      }
      await ref
          .read(daemonControllerProvider.notifier)
          .connect(profile, tokens);
      // 连接过程中用户可能又点了另一条 / 退出登录：别再把它设成当前连接。
      if (!ref.mounted || generation != _connectGeneration) {
        return ProbeResult.failure(DwoL10n.translate('连接已取消'));
      }
      await markConnected(profile.id, generation: generation);
      if (!ref.mounted || generation != _connectGeneration) {
        return ProbeResult.failure(DwoL10n.translate('连接已取消'));
      }
      _setStatus(profile.id, ConnectionStatus.online);
      return ProbeResult.success(stopwatch.elapsed);
    } catch (error) {
      if (ref.mounted && generation == _connectGeneration) {
        _setStatus(profile.id, ConnectionStatus.offline);
        state = AsyncData(
          state.requireValue.copyWith(
            errors: {
              ...state.requireValue.errors,
              profile.id: error.toString(),
            },
          ),
        );
      }
      return ProbeResult.failure(error.toString());
    } finally {
      if (ref.mounted && generation == _connectGeneration) {
        state = AsyncData(state.requireValue.copyWith(clearPendingId: true));
      }
    }
  }

  void cancelPendingConnection(String id) {
    final current = state.asData?.value;
    if (current == null || current.pendingId != id) return;
    _connectGeneration++;
    ref.read(daemonControllerProvider.notifier).cancelPendingConnect();
    state = AsyncData(
      current.copyWith(
        clearPendingId: true,
        status: {...current.status, id: ConnectionStatus.offline},
      ),
    );
  }

  Future<void> markConnected(String id, {int? generation}) =>
      _serialize(() async {
        if (!ref.mounted ||
            (generation != null && generation != _connectGeneration)) {
          return;
        }
        final current = state.requireValue;
        final connections = [
          for (final connection in current.connections)
            if (connection.id == id)
              connection.copyWith(lastConnectedAt: DateTime.now())
            else
              connection,
        ];
        await _persist(
          connections,
          activeId: id,
          stillCurrent: generation == null
              ? null
              : () => generation == _connectGeneration,
        );
      });

  void _setStatus(String id, ConnectionStatus status) {
    final current = state.requireValue;
    state = AsyncData(
      current.copyWith(status: {...current.status, id: status}),
    );
  }

  /// 退出登录：只忘掉"当前连的是谁"，连接表和 token 都留着。
  void disconnect() {
    _connectGeneration++;
    final current = state.requireValue;
    final id = current.activeId;
    // Clear the active host before closing its transport, so an intentional
    // disconnect cannot be reported as a failed connection by the listener.
    state = AsyncData(
      current.copyWith(
        clearActiveId: true,
        status: {...current.status, ?id: ConnectionStatus.unknown},
      ),
    );
    unawaited(ref.read(daemonControllerProvider.notifier).disconnect());
  }

  Future<void> _persist(
    List<ConnectionProfile> connections, {
    String? activeId,
    bool Function()? stillCurrent,
  }) async {
    await _repository.save(connections);
    if (!ref.mounted || (stillCurrent != null && !stillCurrent())) return;
    state = AsyncData(
      state.requireValue.copyWith(connections: connections, activeId: activeId),
    );
  }

  ConnectionProfile _byId(String id) =>
      state.requireValue.connections.firstWhere((it) => it.id == id);

  List<ConnectionProfile> _withDefault(
    List<ConnectionProfile> connections,
    String id,
  ) => [
    for (final connection in connections)
      connection.copyWith(isDefault: connection.id == id),
  ];

  List<ConnectionProfile> _withoutDefault(
    List<ConnectionProfile> connections,
    String id,
  ) => [
    for (final connection in connections)
      if (connection.id == id)
        connection.copyWith(isDefault: false)
      else
        connection,
  ];

  String _newId() {
    final random = Random();
    final suffix = List.generate(
      8,
      (_) => '0123456789abcdef'[random.nextInt(16)],
    ).join();
    return 'conn-$suffix';
  }
}

final connectionControllerProvider =
    AsyncNotifierProvider<ConnectionController, ConnectionState>(
      ConnectionController.new,
    );
