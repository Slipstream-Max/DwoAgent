import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../daemon/daemon_repository.dart';
import '../../../daemon/daemon_settings.dart';
import '../../settings/model/settings_models.dart';

/// `model.available` 的一份视图：模型目录 + daemon 对**新会话**的默认
/// （`default` 段）—— 默认模型 / 默认推理档位。
///
/// 新会话用什么模型、什么档位由 daemon 说了算：壳层把这份默认读进待建会话的
/// 配置和状态栏药丸。别让「啥都没有」的初始态直接去建会话 —— 档位跟模型不
/// 匹配（比如 deepseek 上没有 `off`）会被 daemon 拒掉，会话反而建不出来。
class SessionModelDirectory {
  const SessionModelDirectory({
    this.models = const [],
    this.providerLabels = const {},
    this.defaultModel = '',
    this.defaultReasoning = '',
  });

  /// 目录里的模型（`{id, name, provider, reasoning, defaultReasoning, ...}`）。
  final List<Map<String, Object?>> models;

  /// 供应商 id → 展示名（`cijing` → `Cijing`）；目录里的 `provider` 只是 id。
  final Map<String, String> providerLabels;

  /// daemon 给新会话的默认模型 id；读不到就是空串（未连接 / 老 daemon）。
  final String defaultModel;

  /// daemon 给新会话的默认推理档位（wire 值，如 `max` / `high`）；读不到就是空串。
  final String defaultReasoning;

  static const empty = SessionModelDirectory();

  /// 分组标题用的供应商名；映射里没有就退回 id。
  String providerLabel(String id) => providerLabelFor(providerLabels, id);

  /// 目录里按 id 找那个模型；没有就 null。
  Map<String, Object?>? modelById(String id) =>
      models.where((model) => model['id'] == id).firstOrNull;
}

/// 从共享设置快照读取模型目录和新会话默认，再接收对应字段的变化。
///
/// 状态栏药丸（显示名）、模型面板（分组列表）、待建会话的默认配置共用这一条；
/// 与设置页共用同一份 daemonSettingsProvider，不重复请求目录。
final sessionModelDirectoryProvider = FutureProvider<SessionModelDirectory>((
  ref,
) async {
  final connection = ref.watch(daemonConnectionProvider);
  if (connection == null) return SessionModelDirectory.empty;
  ref.watch(
    daemonSettingsProvider.select((state) {
      final data = state.asData?.value;
      final config = data?['config'] is Map
          ? jsonObject(data!['config'])
          : const <String, Object?>{};
      final models = config['models'] is Map
          ? jsonObject(config['models'])
          : const <String, Object?>{};
      final def = models['default'] is Map
          ? jsonObject(models['default'])
          : const <String, Object?>{};
      return (
        data?['availableModels'],
        data?['providers'],
        data?['providerPresets'],
        def['model'],
        def['reasoning'],
      );
    }),
  );
  final result = await ref.read(daemonSettingsProvider.future);
  final def = effectiveModelDefault(result);
  return SessionModelDirectory(
    models: (result['availableModels'] as List? ?? []).map(jsonObject).toList(),
    providerLabels: _providerLabels(
      result['providers'],
      result['providerPresets'],
    ),
    defaultModel: def['model'] is String ? def['model'] as String : '',
    defaultReasoning: def['reasoning'] is String
        ? def['reasoning'] as String
        : '',
  );
});

/// 从 `settings.snapshot` 的两块供应商配置里取 `displayName`。
///
/// 已配置的 `providers` 优先于内置 `providerPresets` —— 用户改过名字就按
/// 用户那份显示。值为空 / 缺字段的供应商不放进映射，调用方退回 id。
Map<String, String> _providerLabels(Object? providers, Object? presets) {
  final labels = <String, String>{};

  void addAll(Object? raw) {
    if (raw is! Map) return;
    for (final entry in raw.entries) {
      final spec = entry.value;
      if (spec is! Map) continue;
      final name = spec['displayName'];
      if (name is String && name.trim().isNotEmpty) {
        labels[entry.key.toString()] = name.trim();
      }
    }
  }

  addAll(presets);
  addAll(providers);
  return labels;
}
