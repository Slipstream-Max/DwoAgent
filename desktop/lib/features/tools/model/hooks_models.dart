import '../../../daemon/daemon_repository.dart';
import 'tools_models.dart';

/// 9 个生命周期事件的规范顺序与中文说明。
class HookEventMeta {
  const HookEventMeta({
    required this.name,
    required this.label,
    required this.order,
  });

  final String name;
  final String label;
  final int order;
}

const List<HookEventMeta> kHookEventMetas = [
  HookEventMeta(name: 'UserPromptSubmit', label: '用户提交提示词', order: 0),
  HookEventMeta(name: 'Stop', label: '轮次结束前', order: 1),
  HookEventMeta(name: 'PreModelRequest', label: '模型请求前', order: 2),
  HookEventMeta(name: 'PostModelRequest', label: '模型响应后', order: 3),
  HookEventMeta(name: 'PreToolUse', label: '工具调用前', order: 4),
  HookEventMeta(name: 'PermissionRequest', label: '权限确认时', order: 5),
  HookEventMeta(name: 'PostToolUse', label: '工具调用后', order: 6),
  HookEventMeta(name: 'PreCompact', label: '上下文压缩前', order: 7),
  HookEventMeta(name: 'PostCompact', label: '上下文压缩后', order: 8),
];

HookEventMeta hookEventMetaOf(String eventName) {
  for (final meta in kHookEventMetas) {
    if (meta.name == eventName) return meta;
  }
  return HookEventMeta(name: eventName, label: eventName, order: 99);
}

class HookSourceItem {
  const HookSourceItem({
    required this.scope,
    required this.path,
    required this.exists,
    required this.trustStatus,
    this.contentHash,
    this.parseError,
    this.warnings = const [],
  });

  final String scope; // 'global' | 'workspace'
  final String path;
  final bool exists;
  final String trustStatus; // 'trusted' | 'untrusted' | 'modified'
  final String? contentHash;
  final String? parseError;
  final List<String> warnings;

  bool get isWorkspace => scope == 'workspace';
  bool get needsTrust =>
      isWorkspace && exists && trustStatus != 'trusted';

  String get displayPath => contractHomePath(path);

  factory HookSourceItem.fromWire(Map<String, Object?> json) => HookSourceItem(
    scope: json['scope'] as String? ?? 'global',
    path: json['path'] as String? ?? '',
    exists: json['exists'] == true,
    contentHash: json['contentHash'] as String?,
    trustStatus: json['trustStatus'] as String? ?? 'trusted',
    parseError: json['parseError'] as String?,
    warnings: (json['warnings'] as List? ?? const [])
        .whereType<String>()
        .toList(),
  );
}

class HookItem {
  const HookItem({
    required this.id,
    required this.event,
    required this.scope,
    required this.sourcePath,
    required this.handlerType,
    required this.summary,
    required this.timeoutSecs,
    required this.isAsync,
    required this.enabled,
    required this.trustStatus,
    this.matcher,
    this.ifRule,
  });

  final String id;
  final String event;
  final String scope; // 'global' | 'workspace'
  final String sourcePath;
  final String? matcher;
  final String? ifRule;
  final String handlerType; // 'command' | 'http' | 'prompt' | 'agent'
  final String summary;
  final int timeoutSecs;
  final bool isAsync;
  final bool enabled;
  final String trustStatus; // 'trusted' | 'untrusted' | 'modified'

  bool get isWorkspace => scope == 'workspace';
  bool get isTrusted => trustStatus == 'trusted';

  factory HookItem.fromWire(Map<String, Object?> json) => HookItem(
    id: json['id'] as String? ?? '',
    event: json['event'] as String? ?? '',
    scope: json['scope'] as String? ?? 'global',
    sourcePath: json['sourcePath'] as String? ?? '',
    matcher: (json['matcher'] as String?)?.trim().isNotEmpty == true
        ? json['matcher'] as String
        : null,
    ifRule: (json['ifRule'] as String?)?.trim().isNotEmpty == true
        ? json['ifRule'] as String
        : null,
    handlerType: json['handlerType'] as String? ?? 'command',
    summary: json['summary'] as String? ?? '',
    timeoutSecs: (json['timeoutSecs'] as num?)?.toInt() ?? 60,
    isAsync: json['async'] == true,
    enabled: json['enabled'] != false,
    trustStatus: json['trustStatus'] as String? ?? 'trusted',
  );

  HookItem copyWith({bool? enabled, String? trustStatus}) => HookItem(
    id: id,
    event: event,
    scope: scope,
    sourcePath: sourcePath,
    matcher: matcher,
    ifRule: ifRule,
    handlerType: handlerType,
    summary: summary,
    timeoutSecs: timeoutSecs,
    isAsync: isAsync,
    enabled: enabled ?? this.enabled,
    trustStatus: trustStatus ?? this.trustStatus,
  );
}

class HooksState {
  const HooksState({
    this.globalFile = '',
    this.sources = const [],
    this.hooks = const [],
    this.loading = false,
    this.error,
  });

  final String globalFile;
  final List<HookSourceItem> sources;
  final List<HookItem> hooks;
  final bool loading;
  final String? error;

  List<HookSourceItem> get untrustedSources =>
      sources.where((s) => s.needsTrust).toList();

  List<HookSourceItem> get errorSources =>
      sources.where((s) => s.parseError != null).toList();

  List<String> get allWarnings => [
    for (final s in sources) ...s.warnings,
  ];

  /// 按规范生命周期顺序分组的 Hooks（仅包含至少有 1 条 hook 的事件）。
  List<({HookEventMeta meta, List<HookItem> items})> get grouped {
    final map = <String, List<HookItem>>{};
    for (final hook in hooks) {
      map.putIfAbsent(hook.event, () => []).add(hook);
    }
    final entries = [
      for (final entry in map.entries)
        (meta: hookEventMetaOf(entry.key), items: entry.value),
    ];
    entries.sort((a, b) => a.meta.order.compareTo(b.meta.order));
    return entries;
  }

  factory HooksState.fromWire(Map<String, Object?> raw) => HooksState(
    globalFile: raw['globalFile'] as String? ?? '',
    sources: [
      for (final item in raw['sources'] as List? ?? const [])
        HookSourceItem.fromWire(jsonObject(item)),
    ],
    hooks: [
      for (final item in raw['hooks'] as List? ?? const [])
        HookItem.fromWire(jsonObject(item)),
    ],
  );

  HooksState copyWith({
    String? globalFile,
    List<HookSourceItem>? sources,
    List<HookItem>? hooks,
    bool? loading,
    String? error,
    bool clearError = false,
  }) => HooksState(
    globalFile: globalFile ?? this.globalFile,
    sources: sources ?? this.sources,
    hooks: hooks ?? this.hooks,
    loading: loading ?? this.loading,
    error: clearError ? null : error ?? this.error,
  );
}
