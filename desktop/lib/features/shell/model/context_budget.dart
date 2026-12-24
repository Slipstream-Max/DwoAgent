import 'dart:math' as math;
import 'dart:ui' show Color;

import '../../../design/tokens/dwo_colors.dart';
import '../../settings/model/settings_models.dart';

/// 上下文环的三档：正常 / 接近压缩 / 到压缩线。
enum ContextLevel { normal, warning, danger }

/// 当前模型的上下文预算：窗口、输出预留、压缩线。
///
/// 窗口优先用 daemon 报的 `usage.size`；`maxOutputTokens` 和模型级
/// `compactionTriggerRatio` 覆盖值从设置快照里那条模型记录补。窗口拿不到时
/// 只画一条空轨道 —— 不猜。
///
/// 硬压缩线的算法跟 daemon 的 `ModelConfig::compact_trigger_tokens()` 一致：
/// `(窗口 - 输出预留) × 压缩比例`；后台预压缩线是它再往前让
/// `backgroundCompactionLeadTokens`。
class ContextBudget {
  const ContextBudget({
    this.windowTokens,
    this.outputTokens,
    this.triggerRatio = fallbackTriggerRatio,
    this.background = false,
    this.leadTokens = fallbackLeadTokens,
    this.serverCompactSoftTokens,
  });

  /// 拿不到配置时用的兜底：daemon 的默认压缩比例与提前量。
  static const fallbackTriggerRatio = 0.7;
  static const fallbackLeadTokens = 20000;

  /// 小于这个窗口不跑后台压缩（跟 daemon 的
  /// `MIN_BACKGROUND_COMPACTION_WINDOW_TOKENS` 一致）。
  static const minBackgroundWindowTokens = 64000;

  /// 模型的总上下文窗口（tokens）。
  final int? windowTokens;

  /// 输出预留（`maxOutputTokens`）。
  final int? outputTokens;

  /// `compactionTriggerRatio`。
  final double triggerRatio;

  /// `backgroundCompaction`。
  final bool background;

  /// `backgroundCompactionLeadTokens`。
  final int leadTokens;

  /// 服务端直接下发的软压缩阈值（`usage.compactSoftTokens`）。
  final int? serverCompactSoftTokens;

  /// 能放输入的上限：窗口减输出预留；缺输出预留就当整个窗口都能放。
  int? get inputTokens {
    final window = windowTokens;
    if (window == null || window <= 0) return null;
    final output = outputTokens;
    if (output == null || output <= 0 || output >= window) return window;
    return window - output;
  }

  /// 硬压缩线：到这儿下次请求前必须压缩。
  int? get compactTokens {
    final input = inputTokens;
    if (input == null) return null;
    final ratio = triggerRatio.isFinite ? triggerRatio.clamp(0.01, 1.0) : 1.0;
    return math.max(1, math.min(input, (input * ratio).floor()));
  }

  /// 后台预压缩线；优先使用 daemon 下发的 `compactSoftTokens`，缺失时按本地规则兜底。
  int? get compactSoftTokens {
    final server = serverCompactSoftTokens;
    if (server != null && server > 0) return server;
    final hard = compactTokens;
    final window = windowTokens;
    if (!background || hard == null || window == null) return null;
    if (window < minBackgroundWindowTokens) return null;
    final soft = hard - leadTokens;
    if (soft <= 0) return null;
    // 跟 daemon 一样：提前量吃掉硬线的四分之三就不算“提前”了。
    if (soft * 4 < hard) return null;
    return soft;
  }
}

/// 环 / 进度条的档位。
///
/// 有压缩线就按它分档（压缩线 75% 起黄、92% 起红），没有就退回
/// 总窗口的 30% / 60%。
ContextLevel contextLevelOf(double fraction, ContextBudget budget) {
  final window = budget.windowTokens;
  final hard = budget.compactTokens;
  if (window != null && window > 0 && hard != null) {
    final hardFraction = hard / window;
    if (fraction >= hardFraction * 0.92) return ContextLevel.danger;
    if (fraction >= hardFraction * 0.75) return ContextLevel.warning;
    return ContextLevel.normal;
  }
  if (fraction >= 0.6) return ContextLevel.danger;
  if (fraction >= 0.3) return ContextLevel.warning;
  return ContextLevel.normal;
}

/// 档位对应的前景色。
Color contextLevelColor(DwoColors dwo, ContextLevel level) => switch (level) {
  ContextLevel.normal => dwo.textSecondary,
  ContextLevel.warning => dwo.warning,
  ContextLevel.danger => dwo.danger,
};

/// `0.24` → `24%`；有量但不到 1% 写 `<1%`，别看着像没动。
String formatContextPercent(double fraction) {
  if (!fraction.isFinite || fraction <= 0) return '0%';
  final percent = fraction * 100;
  if (percent < 1) return '<1%';
  return '${percent.round()}%';
}

/// 从设置快照 + 当前用量拼出预算。
ContextBudget contextBudgetFor({
  required SettingsSnapshot? settings,
  required Map<String, Object?>? usage,
  required String modelId,
}) {
  final entry = settings == null ? null : _modelEntryFor(settings, modelId);
  final size = usage?['size'];
  final window = size is num && size > 0
      ? size.toInt()
      : _tokensOf(entry?.context);

  var ratio = settings?.compressRatio ?? ContextBudget.fallbackTriggerRatio;
  if (!ratio.isFinite || ratio <= 0 || ratio > 1) {
    ratio = ContextBudget.fallbackTriggerRatio;
  }
  for (final override in entry?.overrides ?? const <ModelOverride>[]) {
    if (override.label != 'compactionTriggerRatio') continue;
    final parsed = double.tryParse(override.value);
    if (parsed != null && parsed > 0 && parsed <= 1) ratio = parsed;
  }

  final serverSoft =
      (usage?['compactSoftTokens'] as num?)?.toInt() ??
      (usage?['compact_soft_tokens'] as num?)?.toInt();

  return ContextBudget(
    windowTokens: window,
    outputTokens: _tokensOf(entry?.maxOutput),
    triggerRatio: ratio,
    background: settings?.backgroundCompaction ?? false,
    leadTokens:
        settings?.backgroundCompactionLeadTokens ??
        ContextBudget.fallbackLeadTokens,
    serverCompactSoftTokens: serverSoft != null && serverSoft > 0
        ? serverSoft
        : null,
  );
}

/// 目录里那条模型记录：先按 `provider/modelId` 精确找，再按 id / 家族兜一遍。
ModelEntry? _modelEntryFor(SettingsSnapshot settings, String modelId) {
  if (modelId.isEmpty) return null;
  final slash = modelId.indexOf('/');
  final providerId = slash < 0 ? '' : modelId.substring(0, slash);
  final requestId = slash < 0 ? modelId : modelId.substring(slash + 1);

  for (final provider in settings.providers) {
    if (provider.id != providerId) continue;
    for (final model in provider.models) {
      if (model.requestId == requestId) return model;
    }
  }
  for (final provider in settings.providers) {
    for (final model in provider.models) {
      if (model.requestId == requestId || model.profile == modelId) {
        return model;
      }
    }
  }
  for (final family in settings.modelFamilies) {
    for (final model in family.models) {
      if (model.requestId == requestId) return model;
    }
  }
  return null;
}

/// 最近一次已完成模型请求的 provider 指标，用于展示缓存命中率与生成速度。
class LastRequestUsage {
  const LastRequestUsage({
    required this.inputTokens,
    required this.cachedTokens,
    required this.outputTokens,
    required this.durationMs,
  });

  final int inputTokens;
  final int cachedTokens;
  final int outputTokens;
  final int durationMs;

  /// 缓存命中率（0.0 – 1.0）；没有输入计数时为 null。
  double? get cacheHitRate =>
      inputTokens > 0 ? (cachedTokens / inputTokens).clamp(0.0, 1.0) : null;

  /// 输出生成速度（tokens / s，按开始串流到结束串流的有效生成耗时计算）；
  /// 缺少输出或串流耗时数据时为 null。
  double? get tokensPerSecond => outputTokens > 0 && durationMs > 0
      ? outputTokens * 1000.0 / durationMs
      : null;
}

String formatTokenSpeed(double tokensPerSecond) {
  if (!tokensPerSecond.isFinite || tokensPerSecond <= 0) return '0 tok/s';
  if (tokensPerSecond >= 100) return '${tokensPerSecond.round()} tok/s';
  final text = tokensPerSecond
      .toStringAsFixed(1)
      .replaceFirst(RegExp(r'\.0$'), '');
  return '$text tok/s';
}

/// 从 ACP `usage_update` 里解析最近一次请求的指标。
LastRequestUsage? lastRequestUsageOf(Map<String, Object?>? usage) {
  final meta = usage?['_meta'];
  final dwo = meta is Map ? meta['dwo'] : null;
  final raw = dwo is Map ? dwo['lastRequest'] : usage?['lastRequest'];
  if (raw is! Map) return null;
  int readInt(String camel, String snake) {
    final value = raw[camel] ?? raw[snake];
    return value is num && value > 0 ? value.toInt() : 0;
  }

  final input = readInt('inputTokens', 'input_tokens');
  final output = readInt('outputTokens', 'output_tokens');
  if (input == 0 && output == 0) return null;
  return LastRequestUsage(
    inputTokens: input,
    cachedTokens: readInt('cachedTokens', 'cached_tokens'),
    outputTokens: output,
    durationMs: readInt('durationMs', 'duration_ms'),
  );
}

/// `'1000000'` / `'1000000 tokens'` → `1000000`；`'未提供'` → null。
int? _tokensOf(String? raw) {
  if (raw == null) return null;
  final match = RegExp(r'\d+').firstMatch(raw);
  if (match == null) return null;
  final value = int.tryParse(match.group(0)!);
  return value == null || value <= 0 ? null : value;
}
