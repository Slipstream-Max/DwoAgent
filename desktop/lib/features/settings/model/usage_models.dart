/// 模型用量时间范围。
enum UsageRange {
  days7('7d', '7 天'),
  days30('30d', '30 天'),
  months6('6m', '近半年'),
  year1('1y', '近一年');

  const UsageRange(this.wire, this.label);

  final String wire;
  final String label;

  static UsageRange parse(String? raw) =>
      values.firstWhere((v) => v.wire == raw, orElse: () => UsageRange.months6);
}

/// `usage.summary` / `usage.period` 响应模型。
class UsageSummary {
  const UsageSummary({
    required this.range,
    required this.fromDate,
    required this.toDate,
    required this.selectedDate,
    required this.totals,
    required this.daily,
    this.dailyModels = const [],
    required this.models,
    required this.sessions,
  });

  final UsageRange range;
  final String fromDate;
  final String toDate;
  final String? selectedDate;
  final UsageTotals totals;
  final List<DailyUsagePoint> daily;
  final List<DailyModelUsage> dailyModels;
  final List<ModelUsageItem> models;
  final List<SessionUsageItem> sessions;

  factory UsageSummary.fromJson(Map<String, Object?> json) {
    final totalsRaw = json['totals'];
    final dailyRaw = json['daily'];
    final dailyModelsRaw = json['dailyModels'];
    final modelsRaw = json['models'];
    final sessionsRaw = json['sessions'];
    return UsageSummary(
      range: UsageRange.parse(json['range']?.toString()),
      fromDate: json['fromDate']?.toString() ?? '',
      toDate: json['toDate']?.toString() ?? '',
      selectedDate: json['selectedDate']?.toString(),
      totals: totalsRaw is Map
          ? UsageTotals.fromJson(Map<String, Object?>.from(totalsRaw))
          : const UsageTotals.empty(),
      daily: dailyRaw is List
          ? [
              for (final item in dailyRaw)
                if (item is Map)
                  DailyUsagePoint.fromJson(Map<String, Object?>.from(item)),
            ]
          : const [],
      dailyModels: dailyModelsRaw is List
          ? [
              for (final item in dailyModelsRaw)
                if (item is Map)
                  DailyModelUsage.fromJson(Map<String, Object?>.from(item)),
            ]
          : const [],
      models: modelsRaw is List
          ? [
              for (final item in modelsRaw)
                if (item is Map)
                  ModelUsageItem.fromJson(Map<String, Object?>.from(item)),
            ]
          : const [],
      sessions: sessionsRaw is List
          ? [
              for (final item in sessionsRaw)
                if (item is Map)
                  SessionUsageItem.fromJson(Map<String, Object?>.from(item)),
            ]
          : const [],
    );
  }
}

class DailyModelUsage {
  const DailyModelUsage({
    required this.date,
    required this.model,
    required this.totalTokens,
  });

  final String date;
  final String model;
  final int totalTokens;

  factory DailyModelUsage.fromJson(Map<String, Object?> json) =>
      DailyModelUsage(
        date: json['date']?.toString() ?? '',
        model: json['model']?.toString() ?? '',
        totalTokens: _asInt(json['totalTokens']),
      );
}

class UsageTotals {
  const UsageTotals({
    required this.inputTokens,
    required this.cachedTokens,
    required this.outputTokens,
    required this.totalTokens,
    required this.requestCount,
    required this.activeDays,
    required this.streakDays,
  });

  const UsageTotals.empty()
    : inputTokens = 0,
      cachedTokens = 0,
      outputTokens = 0,
      totalTokens = 0,
      requestCount = 0,
      activeDays = 0,
      streakDays = 0;

  final int inputTokens;
  final int cachedTokens;
  final int outputTokens;
  final int totalTokens;
  final int requestCount;
  final int activeDays;
  final int streakDays;

  int get cacheHitPercent {
    return _computeCacheHitPercent(
      inputTokens: inputTokens,
      cachedTokens: cachedTokens,
    );
  }

  factory UsageTotals.fromJson(Map<String, Object?> json) => UsageTotals(
    inputTokens: _asInt(json['inputTokens']),
    cachedTokens: _asInt(json['cachedTokens']),
    outputTokens: _asInt(json['outputTokens']),
    totalTokens: _asInt(json['totalTokens']),
    requestCount: _asInt(json['requestCount']),
    activeDays: _asInt(json['activeDays']),
    streakDays: _asInt(json['streakDays']),
  );
}

class DailyUsagePoint {
  const DailyUsagePoint({
    required this.date,
    required this.inputTokens,
    required this.cachedTokens,
    required this.outputTokens,
    required this.totalTokens,
    required this.requestCount,
  });

  final String date; // YYYY-MM-DD
  final int inputTokens;
  final int cachedTokens;
  final int outputTokens;
  final int totalTokens;
  final int requestCount;

  DateTime? get parsedDate => DateTime.tryParse(date);

  int get cacheHitPercent {
    return _computeCacheHitPercent(
      inputTokens: inputTokens,
      cachedTokens: cachedTokens,
    );
  }

  factory DailyUsagePoint.fromJson(Map<String, Object?> json) =>
      DailyUsagePoint(
        date: json['date']?.toString() ?? '',
        inputTokens: _asInt(json['inputTokens']),
        cachedTokens: _asInt(json['cachedTokens']),
        outputTokens: _asInt(json['outputTokens']),
        totalTokens: _asInt(json['totalTokens']),
        requestCount: _asInt(json['requestCount']),
      );
}

class ModelUsageItem {
  const ModelUsageItem({
    required this.model,
    required this.provider,
    required this.inputTokens,
    required this.cachedTokens,
    required this.outputTokens,
    required this.totalTokens,
    required this.requestCount,
  });

  final String model;
  final String provider;
  final int inputTokens;
  final int cachedTokens;
  final int outputTokens;
  final int totalTokens;
  final int requestCount;

  String get shortModelName {
    final idx = model.indexOf('/');
    return idx > 0 && idx + 1 < model.length ? model.substring(idx + 1) : model;
  }

  String get displayProvider {
    if (provider.isNotEmpty) return provider;
    final idx = model.indexOf('/');
    return idx > 0 ? model.substring(0, idx) : '';
  }

  int get cacheHitPercent {
    return _computeCacheHitPercent(
      inputTokens: inputTokens,
      cachedTokens: cachedTokens,
    );
  }

  factory ModelUsageItem.fromJson(Map<String, Object?> json) => ModelUsageItem(
    model: json['model']?.toString() ?? '',
    provider: json['provider']?.toString() ?? '',
    inputTokens: _asInt(json['inputTokens']),
    cachedTokens: _asInt(json['cachedTokens']),
    outputTokens: _asInt(json['outputTokens']),
    totalTokens: _asInt(json['totalTokens']),
    requestCount: _asInt(json['requestCount']),
  );
}

class SessionUsageItem {
  const SessionUsageItem({
    required this.sessionId,
    required this.title,
    required this.projectId,
    required this.projectName,
    required this.archived,
    required this.deleted,
    required this.inputTokens,
    required this.cachedTokens,
    required this.outputTokens,
    required this.totalTokens,
    required this.requestCount,
    required this.activeDays,
    required this.firstAtMs,
    required this.lastAtMs,
    this.lastUsageDate,
    required this.recentDailyTokens,
    required this.models,
  });

  final String sessionId;
  final String title;
  final String? projectId;
  final String? projectName;
  final bool archived;
  final bool deleted;
  final int inputTokens;
  final int cachedTokens;
  final int outputTokens;
  final int totalTokens;
  final int requestCount;
  final int activeDays;
  final int firstAtMs;
  final int lastAtMs;
  final String? lastUsageDate;
  final List<int> recentDailyTokens;
  final List<ModelUsageItem> models;

  factory SessionUsageItem.fromJson(Map<String, Object?> json) {
    final recentRaw = json['recentDailyTokens'];
    final modelsRaw = json['models'];
    return SessionUsageItem(
      sessionId: json['sessionId']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      projectId: json['projectId']?.toString(),
      projectName: json['projectName']?.toString(),
      archived: json['archived'] == true,
      deleted: json['deleted'] == true,
      inputTokens: _asInt(json['inputTokens']),
      cachedTokens: _asInt(json['cachedTokens']),
      outputTokens: _asInt(json['outputTokens']),
      totalTokens: _asInt(json['totalTokens']),
      requestCount: _asInt(json['requestCount']),
      activeDays: _asInt(json['activeDays']),
      firstAtMs: _asInt(json['firstAtMs']),
      lastAtMs: _asInt(json['lastAtMs']),
      lastUsageDate: json['lastUsageDate']?.toString(),
      recentDailyTokens: recentRaw is List
          ? [for (final v in recentRaw) _asInt(v)]
          : const [],
      models: modelsRaw is List
          ? [
              for (final item in modelsRaw)
                if (item is Map)
                  ModelUsageItem.fromJson(Map<String, Object?>.from(item)),
            ]
          : const [],
    );
  }
}

int _asInt(Object? raw) => (raw as num?)?.toInt() ?? 0;

/// Responses / OpenAI / DeepSeek / Gemini 的 `input_tokens` 已包含 `cached_tokens`
/// （`cached_tokens <= input_tokens`），直接按 `cached / input` 计算命中率；
/// 若上游只报未命中输入导致 `cached > input`，再退回 `cached / (input + cached)`。
int _computeCacheHitPercent({
  required int inputTokens,
  required int cachedTokens,
}) {
  if (cachedTokens <= 0) return 0;
  final denom = cachedTokens <= inputTokens
      ? inputTokens
      : inputTokens + cachedTokens;
  if (denom <= 0) return 0;
  return (cachedTokens * 100 / denom).round().clamp(0, 100);
}

/// 紧凑格式化 Token 数（`12.4M` / `640K` / `980`）。
String formatUsageTokens(int n) {
  if (n >= 1000000000) return '${(n / 1000000000).toStringAsFixed(2)}B';
  if (n >= 1000000) {
    final v = n / 1000000;
    return v >= 100 ? '${v.toStringAsFixed(0)}M' : '${v.toStringAsFixed(1)}M';
  }
  if (n >= 1000) {
    final v = n / 1000;
    return v >= 100 ? '${v.toStringAsFixed(0)}K' : '${v.toStringAsFixed(1)}K';
  }
  return '$n';
}

/// 千位分隔整数（`1,758`）。
String formatUsageCount(int n) {
  final s = n.toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
    buf.write(s[i]);
  }
  return buf.toString();
}
