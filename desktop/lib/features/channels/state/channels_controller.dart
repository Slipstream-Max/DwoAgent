import 'dart:async';

import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../daemon/daemon_repository.dart';
import '../../../daemon/daemon_settings.dart';
import '../../settings/state/management_state.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/channel_models.dart';

class ChannelsState {
  const ChannelsState({required this.entries, this.selectedKind, this.bind});
  final List<ChannelEntry> entries;
  final ChannelKind? selectedKind;
  final ChannelBindSession? bind;
  ChannelEntry? get selected =>
      entries.where((e) => e.kind == selectedKind).firstOrNull;
  ChannelsState copyWith({
    List<ChannelEntry>? entries,
    ChannelKind? selectedKind,
    bool clearSelected = false,
    ChannelBindSession? bind,
    bool clearBind = false,
  }) => ChannelsState(
    entries: entries ?? this.entries,
    selectedKind: clearSelected ? null : selectedKind ?? this.selectedKind,
    bind: clearBind ? null : bind ?? this.bind,
  );
}

class ChannelsController extends Notifier<ChannelsState> {
  ChannelsController({this.fixture});
  final ChannelsState? fixture;
  Timer? _poll;
  int _generation = 0;
  int _bindingGeneration = 0;
  bool _polling = false;
  void Function()? _cancelRemoteBinding;
  final Map<ChannelKind, int> _channelReads = {};
  final Map<ChannelKind, Map<String, Object?>> _configs = {};
  final Map<ChannelKind, Object?> _channelSources = {};
  ManagementClient get _remote => ManagementClient(ref, 'channels');
  static const _empty = ChannelsState(entries: []);

  @override
  ChannelsState build() {
    if (fixture != null) return fixture!;
    ref.onDispose(stopBindPolling);
    ref.listen(daemonConnectionProvider, (_, next) {
      stopBindPolling();
      _generation++;
      _configs.clear();
      _channelSources.clear();
      state = _empty;
      // Shared settings must observe the replacement before we read its future.
      scheduleMicrotask(() {
        if (ref.mounted) unawaited(refresh());
      });
    });
    ref.listen(daemonSettingsProvider, (previous, next) {
      final channels = next.asData?.value['channels'];
      if (channels is Map &&
          !identical(previous?.asData?.value['channels'], channels)) {
        _applyChannels(jsonObject(channels));
      }
    });
    Future.microtask(refresh);
    return _empty;
  }

  Future<void> refresh() async {
    if (fixture != null) return;
    final generation = ++_generation;
    if (!ref.mounted) return;
    final connection = ref.read(daemonConnectionProvider);
    if (connection == null) return;
    final status = ref.read(managementStatusProvider('channels').notifier);
    status.set(const ManagementStatus(loading: true));
    try {
      final snapshot = await ref.read(daemonSettingsProvider.future);
      if (!ref.mounted ||
          ref.read(daemonConnectionProvider) != connection ||
          generation != _generation) {
        return;
      }
      _applyChannels(
        jsonObject(
          (ref.read(daemonSettingsProvider).asData?.value ??
                  snapshot)['channels'] ??
              {},
        ),
      );
      status.set(const ManagementStatus());
    } catch (error) {
      if (ref.mounted &&
          ref.read(daemonConnectionProvider) == connection &&
          generation == _generation) {
        _remote.fail(error);
      }
    }
  }

  void _applyChannels(Map<String, Object?> channels) {
    final entries = <ChannelEntry>[];
    for (final kind in ChannelKind.values) {
      final existing = state.entries
          .where((entry) => entry.kind == kind)
          .firstOrNull;
      if (existing != null &&
          identical(_channelSources[kind], channels[kind.id])) {
        entries.add(existing);
        continue;
      }
      _channelSources[kind] = channels[kind.id];
      _channelReads[kind] = (_channelReads[kind] ?? 0) + 1;
      final value = jsonObject(channels[kind.id] ?? {});
      final config = jsonObject(value['config'] ?? {});
      _configs[kind] = config;
      entries.add(
        ChannelEntry.fromWire({
          ...value,
          'name': kind.id,
        }, ChannelConfig.fromWire(config)),
      );
    }
    state = state.copyWith(entries: entries);
  }

  bool canConfigure(ChannelKind kind) =>
      (fixture != null || _configs.containsKey(kind)) &&
      _remote.supports('channel.set');
  void open(ChannelKind kind) {
    stopBindPolling();
    state = state.copyWith(selectedKind: kind, clearBind: true);
    unawaited(refreshChannel(kind));
  }

  void backToList() {
    stopBindPolling();
    state = state.copyWith(clearSelected: true, clearBind: true);
  }

  /// 单账号独立启停开关；渠道状态由“是否存在已启用账号”自动推导。
  Future<bool> setAccountEnabled(
    ChannelKind kind,
    String accountId,
    bool enabled,
  ) async {
    if (fixture != null) {
      _applyAccountEnabled(kind, accountId, enabled);
      return true;
    }
    final saved = await _remote.command('channel.account.set', {
      'channel': kind.id,
      'accountId': accountId,
      'enabled': enabled,
    }, reload: () => refreshChannel(kind));
    if (saved && ref.mounted) {
      _applyAccountEnabled(kind, accountId, enabled);
    }
    return saved;
  }

  void _applyAccountEnabled(ChannelKind kind, String accountId, bool enabled) {
    state = state.copyWith(
      entries: [
        for (final entry in state.entries)
          if (entry.kind == kind)
            entry.copyWith(
              accounts: [
                for (final account in entry.accounts)
                  if (account.id == accountId)
                    account.withEnabled(enabled)
                  else
                    account,
              ],
            )
          else
            entry,
      ],
    );
  }

  Future<bool> saveConfig(ChannelKind kind, ChannelConfig config) async {
    if (fixture != null) {
      state = state.copyWith(
        entries: [
          for (final item in state.entries)
            item.kind == kind ? item.copyWith(config: config) : item,
        ],
      );
      return true;
    }
    final original = _configs[kind];
    if (original == null) {
      _remote.fail(StateError(DwoL10n.translate('渠道配置不可用')));
      return false;
    }
    final patch = <String, Object?>{
      for (final entry in config.toWire(kind).entries)
        if (original[entry.key] != entry.value) entry.key: entry.value,
    };
    if (patch.isEmpty) return true;
    final saved = await _remote.command('channel.set', {
      'channel': kind.id, 'config': patch,
    });
    return saved;
  }

  /// 暂存下一次绑定的加密凭据，已绑定账号各自的凭据保持独立。
  Future<bool> saveToken(ChannelKind kind, String token) =>
      _remote.command('channel.set', {'channel': kind.id, 'credentials': {'token': token}});

  /// 飞书向导暂存下一次绑定的 App ID / Secret。
  Future<bool> saveFeishuCredentials(String appId, String appSecret) =>
      _remote.command('channel.set', {
        'channel': 'feishu', 'credentials': {'appId': appId, 'appSecret': appSecret},

      });

  Future<bool> renameAccount(
    ChannelKind kind,
    String accountId,
    String name,
  ) async {
    final trimmed = name.trim();
    if (fixture != null) {
      state = state.copyWith(
        entries: [
          for (final entry in state.entries)
            if (entry.kind == kind)
              entry.copyWith(
                accounts: [
                  for (final account in entry.accounts)
                    if (account.id == accountId)
                      account.withDisplayName(trimmed.isEmpty ? null : trimmed)
                    else
                      account,
                ],
              )
            else
              entry,
        ],
      );
      return true;
    }
    return _remote.command('channel.account.set', {
      'channel': kind.id, 'accountId': accountId,
      'name': trimmed,
    }, reload: () => refreshChannel(kind));
  }

  Future<bool> unbindAccount(ChannelKind kind, String accountId) async {
    if (fixture != null) {
      state = state.copyWith(
        entries: [
          for (final item in state.entries)
            if (item.kind == kind) _withoutAccount(item, accountId) else item,
        ],
      );
      return true;
    }
    final result = await _remote.command('channel.account.del', {
      'channel': kind.id, 'accountId': accountId,
    });
    if (result && ref.mounted) {
      await refreshChannel(kind);
    }
    return result;
  }

  /// 账号级跨会话推送开关。常规里的 popup 和渠道详情行尾铃铛共用这一条命令，
  /// 写的是同一份账号配置。
  Future<bool> setAccountNotify(
    ChannelKind kind,
    String accountId,
    bool notify,
  ) {
    if (fixture != null) {
      state = state.copyWith(
        entries: [
          for (final entry in state.entries)
            if (entry.kind == kind)
              entry.copyWith(
                accounts: [
                  for (final account in entry.accounts)
                    if (account.id == accountId)
                      account.withNotify(notify)
                    else
                      account,
                ],
              )
            else
              entry,
        ],
      );
      return Future.value(true);
    }
    return _remote.command('channel.account.set', {
      'channel': kind.id, 'accountId': accountId,
      'notify': notify,
    }, reload: () => refreshChannel(kind));
  }

  ChannelEntry _withoutAccount(ChannelEntry entry, String id) {
    final remaining = entry.accounts
        .where((account) => account.id != id)
        .toList();
    return entry.copyWith(
      accounts: remaining,
      connected: remaining.isNotEmpty,
    );
  }

  Future<void> refreshChannel(ChannelKind kind) async {
    if (fixture != null || !ref.mounted) return;
    final connection = ref.read(daemonConnectionProvider);
    if (connection?.supports('channel.get') != true) return;
    final generation = _generation;
    final read = (_channelReads[kind] ?? 0) + 1;
    _channelReads[kind] = read;
    try {
      final value = await ref
          .read(daemonRepositoryProvider)
          .object('channel.get', {'channel': kind.id});
      if (!ref.mounted ||
          generation != _generation ||
          _channelReads[kind] != read ||
          ref.read(daemonConnectionProvider) != connection) {
        return;
      }
      _applySummary(kind, value);
    } catch (error) {
      if (ref.mounted &&
          ref.read(daemonConnectionProvider) == connection &&
          generation == _generation &&
          _channelReads[kind] == read) {
        _remote.fail(error);
      }
    }
  }

  void _applySummary(ChannelKind kind, Map<String, Object?> value) {
    _channelReads[kind] = (_channelReads[kind] ?? 0) + 1;
    final wireConfig = value['config'];
    if (wireConfig is Map) {
      _configs[kind] = Map<String, Object?>.from(wireConfig);
    }
    state = state.copyWith(
      entries: [
        for (final item in state.entries)
          item.kind == kind
              ? ChannelEntry.fromWire(
                  {...value, 'name': kind.id},
                  wireConfig is Map
                      ? ChannelConfig.fromWire(
                          Map<String, Object?>.from(wireConfig),
                        )
                      : item.config,
                )
              : item,
      ],
    );
  }

  Future<bool> beginBind(ChannelKind kind) async {
    stopBindPolling();
    if (fixture != null) {
      // 界面测试可以注入一次失败（决定向导落到第 1 / 第 2 步）。
      final failure = channelMockBindFailures[kind];
      if (failure != null) {
        state = state.copyWith(
          bind: ChannelBindSession(
            kind: kind,
            bindingId: '',
            method: channelBindMethods[kind]!,
            status: ChannelBindStatus.failed,
            message: failure,
          ),
        );
        return false;
      }
      final payload = channelMockBinds[kind]!;
      state = state.copyWith(
        bind: ChannelBindSession(
          kind: kind,
          bindingId: payload.bindingId,
          method: channelBindMethods[kind]!,
          qrcode: payload.qrcode,
          code: payload.code,
          botUsername: payload.botUsername,
        ),
      );
      return true;
    }
    final generation = _bindingGeneration;
    final connection = ref.read(daemonConnectionProvider);
    final repository = ref.read(daemonRepositoryProvider);
    state = state.copyWith(clearBind: true);
    try {
      if (!_remote.supports('channel.bind.begin') ||
          !_remote.supports('channel.bind.poll')) {
        throw UnsupportedError(DwoL10n.translate('当前 daemon 不支持该渠道绑定'));
      }
      // daemon 侧现在给上游封了 15s×2 枪（最多 ~30s 必有结果）——客户端在
      // 那之上再留一点余量封顶，兜的只剩「daemon 自己卡住」这种情况。
      final result = await repository
          .object('channel.bind.begin', {'channel': kind.id})
          .timeout(const Duration(seconds: 35));
      void cancelRemote() {
        if (connection?.supports('channel.bind.cancel') != true) return;
        unawaited(
          repository
              .object('channel.bind.cancel', {
                'channel': kind.id, 'bindingId': result['binding_id'],
              })
              .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
        );
      }

      if (!ref.mounted ||
          generation != _bindingGeneration ||
          ref.read(daemonConnectionProvider) != connection) {
        cancelRemote();
        return false;
      }
      _cancelRemoteBinding = cancelRemote;
      state = state.copyWith(
        bind: ChannelBindSession(
          kind: kind,
          bindingId: result['binding_id'] as String,
          method: channelBindMethods[kind]!,
          qrcode: result['qrcode'] as String?,
          code: result['code'] as String?,
          botUsername: result['bot_username'] as String?,
        ),
      );
      _schedulePoll();
      return true;
    } catch (error) {
      if (ref.mounted && generation == _bindingGeneration) {
        final timeout = error is TimeoutException;
        // 「凭据还没设置」是向导的正常起点（分流回第 1 / 2 步）—— 不飘红字，
        // 也别把管理状态打成 error。
        final missing =
            (error is DwoRpcException &&
                error.code == 'CREDENTIALS_MISSING') ||
            error.toString().contains(channelCredentialsMissingMarker);
        state = state.copyWith(
          bind: ChannelBindSession(
            kind: kind,
            bindingId: '',
            method: channelBindMethods[kind]!,
            status: ChannelBindStatus.failed,
            message: timeout
                ? DwoL10n.translate('生成超时（上游没响应），再试一次')
                : error.toString(),
          ),
        );
        if (!timeout && !missing) _remote.fail(error);
      }
      return false;
    }
  }

  Future<void> submitVerifyCode(String code) async {
    if (state.bind?.status != ChannelBindStatus.needVerifyCode ||
        code.trim().isEmpty) {
      return;
    }
    await pollBind(verifyCode: code.trim());
  }

  void stopBindPolling() {
    _stopPolling();
    final cancel = _cancelRemoteBinding;
    _cancelRemoteBinding = null;
    cancel?.call();
  }

  void cancelBind() {
    stopBindPolling();
    state = state.copyWith(clearBind: true);
  }

  void _stopPolling() {
    _bindingGeneration++;
    _poll?.cancel();
    _poll = null;
    _polling = false;
  }

  void _schedulePoll() {
    _poll?.cancel();
    _poll = Timer(
      const Duration(milliseconds: 1200),
      () => unawaited(pollBind()),
    );
  }

  Future<void> pollBind({String? verifyCode}) async {
    final bind = state.bind;
    if (bind == null || !bind.status.active || _polling) return;
    if (bind.status == ChannelBindStatus.needVerifyCode && verifyCode == null) {
      return;
    }
    _poll?.cancel();
    _polling = true;
    final generation = _bindingGeneration;
    try {
      final result = await ref.read(daemonRepositoryProvider).object(
        'channel.bind.poll',
        {'channel': bind.kind.id, 'bindingId': bind.bindingId, 'verifyCode': ?verifyCode},
      );
      if (!ref.mounted || generation != _bindingGeneration) return;
      final next = switch (result['status']) {
        'waiting' => ChannelBindStatus.waiting,
        'scanned' => ChannelBindStatus.scanned,
        'need_verify_code' => ChannelBindStatus.needVerifyCode,
        'confirmed' => ChannelBindStatus.confirmed,
        'expired' => ChannelBindStatus.expired,
        'failed' => ChannelBindStatus.failed,
        _ => throw FormatException('未知绑定状态: ${result['status']}'),
      };
      state = state.copyWith(
        bind: bind.copyWith(
          status: next,
          message: result['message'] as String?,
        ),
      );
      if (next == ChannelBindStatus.confirmed) {
        _cancelRemoteBinding = null;
        final summary = result['channel'];
        if (summary is Map) {
          _applySummary(bind.kind, Map<String, Object?>.from(summary));
        } else {
          await refreshChannel(bind.kind);
        }
      } else if (next.active && next != ChannelBindStatus.needVerifyCode) {
        _schedulePoll();
      }
    } catch (error) {
      if (ref.mounted && generation == _bindingGeneration) {
        state = state.copyWith(
          bind: bind.copyWith(
            status: ChannelBindStatus.failed,
            // 超时那句 Dart 原文（`TimeoutException after …`）对用户没意义。
            message: error is TimeoutException
                ? DwoL10n.translate('等待结果超时，关掉重开一个')
                : error.toString(),
          ),
        );
        _remote.fail(error);
      }
    } finally {
      if (generation == _bindingGeneration) _polling = false;
    }
  }
}

final channelsControllerProvider =
    NotifierProvider<ChannelsController, ChannelsState>(ChannelsController.new);
