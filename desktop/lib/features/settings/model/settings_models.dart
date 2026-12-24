import 'model_catalog.dart';
import '../../../l10n/dwo_l10n.dart';

enum WebsocketMode { local, lan }

/// 设置页的几块（稿子 `04 Settings` 侧栏那几项，顺序照稿子）。
enum SettingsSection {
  general('常规'),
  speech('本地语音输入'),
  providers('供应商与模型'),
  connection('设备与连接'),
  usage('模型用量'),
  archived('存储管理'),
  about('关于');

  const SettingsSection(this.label);

  final String label;
}

/// 稿子 `Settings Full - 常规` 里「策略模式」的两档。
///
/// 跟壳层 `ShellPolicy` / 任务那套说的是同一件事（`confirm` /
/// `full_access`），只是标签照稿子用中文（稿子选中那格写的是「确认」）。
enum SettingsPolicyMode {
  fullAccess('full_access', '全权', '不限制文件和网络访问'),
  confirm('confirm', '确认', '执行前请求确认');

  const SettingsPolicyMode(this.id, this.label, this.description);

  final String id;
  final String label;
  final String description;

  static SettingsPolicyMode parse(Object? raw) => values.firstWhere(
    (mode) => mode.id == raw,
    orElse: () => SettingsPolicyMode.confirm,
  );
}

/// 「供应商与模型」里的一行：一个供应商与它下面几个模型。
class ProviderEntry {
  const ProviderEntry({
    required this.id,
    required this.label,
    required this.baseUrl,
    required this.modelCount,
    this.apiKey = '',
    this.envVar = '',
    this.models = const [],
    this.hostedTools = const [],
    this.imageFileUrl,
    this.promptCacheKey,
    bool? enabled,
    bool? active,
  }) : enabled = enabled ?? active ?? true;

  final String id;
  final String label;
  final String baseUrl;

  /// 是否启用（控制运行时模型列表与默认模型解析）。
  final bool enabled;

  /// Compatibility alias for [enabled].
  bool get active => enabled;
  final int modelCount;

  /// `Provider Detail` 里那两行（稿子 `Row API Key` / `Row API 环境变量`）。
  /// 生产值由 Host 的模型/Provider 快照读取；测试 fixture 可提供目录示例。
  final String apiKey;
  final String envVar;

  /// 服务端特性（向下继承给绑定模型，单模型可按需覆写）。
  final List<String> hostedTools;
  final String? imageFileUrl;
  final String? promptCacheKey;

  /// 这个 Provider 下面的模型（`Provider Detail` 的 `模型` 那一节）。
  final List<ModelEntry> models;

  /// 行下面那行小字：`https://api.openai.com/v1 · 5 个模型`。
  String get summary => '$baseUrl · ${DwoL10n.current.modelCount(modelCount)}';

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'baseUrl': baseUrl,
    'modelCount': modelCount,
    'enabled': enabled,
  };

  /// 落盘那份 `ui` 可能比现在这个类旧（少了 baseUrl / apiKey / models 这些
  /// 后加的字段），所以**缺什么就从目录里那一份补**，别把详情页留成空壳。
  static ProviderEntry fromJson(Map<String, Object?> json) {
    final id = json['id'] as String? ?? '';
    final known = _catalogProvider(id);

    return ProviderEntry(
      id: id,
      label: json['label'] as String? ?? known?.label ?? '',
      baseUrl: json['baseUrl'] as String? ?? known?.baseUrl ?? '',
      modelCount: json['modelCount'] as int? ?? known?.modelCount ?? 0,
      enabled: json['enabled'] as bool? ?? json['active'] as bool? ?? true,
      apiKey: known?.apiKey ?? '',
      envVar: known?.envVar ?? '',
      models: known?.models ?? const [],
    );
  }
}

/// 供应商预设：来自 `config/providers/provider-catalog.yaml`。
///
/// 它只说明地址、建议环境变量、服务端特性和默认带哪些模型，模型参数一律来自模型库。
/// 已经配好的供应商不在这一列里（那一份由 daemon 的 `providers` 给出）。
class ProviderPreset {
  const ProviderPreset({
    required this.id,
    required this.label,
    required this.baseUrl,
    this.apiKeyEnv = '',
    this.models = const [],
    this.modelNames = const {},
    this.modelEntries = const {},
    this.hostedTools = const [],
    this.imageFileUrl,
    this.promptCacheKey,
  });

  final String id;
  final String label;
  final String baseUrl;

  /// 建议使用的环境变量名（`DEEPSEEK_API_KEY` 这种）。
  final String apiKeyEnv;

  /// `family/model` 引用，跟模型库对得上。
  final List<String> models;
  final Map<String, String> modelNames;

  /// 预设里每条模型的完整覆盖字段（例如显式 `modelId`、`capabilities`）。
  final Map<String, Map<String, Object?>> modelEntries;
  final List<String> hostedTools;
  final String? imageFileUrl;
  final String? promptCacheKey;

  /// 预设文件的 `models` 有两种写法：一串 `family/model` 引用，或者
  /// `{展示名: 引用}` / `{展示名: {profile: 引用}}` 的映射。这里统一成引用列表。
  static ProviderPreset fromWire(String id, Map<String, Object?> json) {
    final raw = json['models'];
    final models = <String>[];
    final modelNames = <String, String>{};
    final modelEntries = <String, Map<String, Object?>>{};
    if (raw is List) {
      for (final profile in raw.whereType<String>()) {
        models.add(profile);
        modelNames[profile.split('/').last] = profile;
      }
    } else if (raw is Map) {
      for (final entry in raw.entries) {
        final key = entry.key.toString();
        final value = entry.value;
        if (value is String) {
          models.add(value);
          modelNames[key] = value;
        } else if (value is Map && value['profile'] is String) {
          final profile = value['profile'] as String;
          models.add(profile);
          modelNames[key] = profile;
          modelEntries[key] = {
            for (final kv in value.entries) kv.key.toString(): kv.value,
          };
        }
      }
    }
    return ProviderPreset(
      id: id,
      label: (json['displayName'] as String?)?.trim().isNotEmpty == true
          ? json['displayName'] as String
          : id,
      baseUrl: json['baseUrl'] as String? ?? '',
      apiKeyEnv: json['apiKeyEnv'] as String? ?? '',
      models: models,
      modelNames: modelNames,
      modelEntries: modelEntries,
      hostedTools: (json['hostedTools'] as List? ?? const [])
          .whereType<String>()
          .toList(),
      imageFileUrl: (json['imageFileUrl'] as String?)?.trim().isNotEmpty == true
          ? (json['imageFileUrl'] as String).trim()
          : null,
      promptCacheKey:
          (json['promptCacheKey'] as String?)?.trim().isNotEmpty == true
          ? (json['promptCacheKey'] as String).trim()
          : null,
    );
  }
}

/// 「模型家族」那种行：一个家族与它下面几个模型。
class ModelFamilyEntry {
  const ModelFamilyEntry({
    required this.label,
    required this.modelCount,
    this.name,
    this.models = const [],
    this.customModelIds = const {},
  });

  final String label;
  final String? name;
  String get displayName =>
      (name?.trim().isNotEmpty ?? false) ? name!.trim() : label;
  final int modelCount;
  final List<ModelEntry> models;

  /// User-added/modified model ids in a catalog family (`model-extra.yaml`).
  final Set<String> customModelIds;

  String get summary => DwoL10n.current.modelCount(modelCount);

  Map<String, Object?> toJson() => {
    'label': label,
    if (name != null) 'displayName': name,
    'modelCount': modelCount,
  };

  /// 同 [ProviderEntry.fromJson]：老数据缺的那几项从目录里补。
  static ModelFamilyEntry fromJson(Map<String, Object?> json) {
    final label = json['label'] as String? ?? '';
    final known = _catalogFamily(label);

    return ModelFamilyEntry(
      label: label,
      name: json['displayName'] as String?,
      modelCount: json['modelCount'] as int? ?? known?.modelCount ?? 0,
      models: known?.models ?? const [],
    );
  }
}

/// 按供应商 id 取展示名；没有映射（老快照 / fixture）就退回 id。
///
/// `model.available` 里的 `provider` 是内部 id（`cijing`），不是配置里的
/// `displayName`（`Cijing`）—— 界面上要显示的是后者。
String providerLabelFor(Map<String, String> labels, String id) {
  final label = labels[id]?.trim();
  return label == null || label.isEmpty ? id : label;
}

/// Provider 底下的一个模型：列表行（`Row DeepSeek V4 Pro`）与详情页
/// （`Model Detail` / `Provider Model Detail`）共用这一套字段。
///
/// 生产模型目录来自 Host；文件下方的示例数据仅供界面测试 fixture 使用。
class ModelEntry {
  const ModelEntry({
    required this.label,
    required this.requestId,
    required this.context,
    required this.maxOutput,
    this.contextShort = '',
    this.image = false,
    this.audio = false,
    this.video = false,
    this.imageFileUrl,
    this.sideTools = const [],
    this.efforts = const [],
    this.defaultEffort = 'auto',
    this.reasoningSummary,
    this.promptCacheKey,
    this.thinking = true,
    this.profile = '',
    this.overrides = const [],
  });

  /// 展示名称（稿子 `Row Title`：`DeepSeek V4 Pro`）。
  final String label;

  /// 请求的 ID（稿子 `Model ID`：`deepseek-v4-pro`）。
  final String requestId;

  /// `总上下文`（稿子 `128000 tokens`）。
  final String context;

  /// `最大输出`（稿子 `16384 tokens`）。
  final String maxOutput;

  /// 列表行小字里那半句（稿子 `128k 上下文`）；空就退回 [context]。
  final String contextShort;

  /// 多模态输入支持。
  final bool image;
  final bool audio;
  final bool video;
  bool get vision => image;

  /// 仅 Provider 绑定模型有效：非空时走文件引用上传，空或 null 走内联。
  final String? imageFileUrl;
  final List<String> sideTools;
  final List<String> efforts;
  final String defaultEffort;
  final String? reasoningSummary;

  /// `缓存提示键`: `session`, a fixed prompt-cache routing key, or null.
  final String? promptCacheKey;
  final bool thinking;

  /// `模型 Profile`（稿子 `deepseek/deepseek-v4-pro`）。
  final String profile;

  /// `Override 参数` 那几行。
  final List<ModelOverride> overrides;

  /// 列表行的小字：`deepseek-v4-pro · 128k 上下文`。
  String get summary =>
      '$requestId · ${contextShort.isEmpty ? context : contextShort}';
}

/// `Provider Model Detail` 里「Override 参数」的一行。
class ModelOverride {
  const ModelOverride({required this.label, required this.value});

  final String label;
  final String value;
}

/// Metadata for the disk-backed, updatable `config/models/model-catalog.yaml` file.
class ModelCatalogMeta {
  const ModelCatalogMeta({
    required this.available,
    required this.path,
    this.schemaVersion = 0,
    required this.sourceUrl,
    required this.updatedAt,
    required this.modelCount,
    required this.sizeBytes,
    required this.defaultUrl,
  });

  final bool available;
  final String path;
  final int schemaVersion;
  final String sourceUrl;
  final String updatedAt;
  final int modelCount;
  final int sizeBytes;
  final String defaultUrl;

  factory ModelCatalogMeta.fromWire(Map<String, Object?> raw) =>
      ModelCatalogMeta(
        available: raw['available'] == true,
        path: raw['path']?.toString() ?? '',
        schemaVersion: (raw['schemaVersion'] as num?)?.toInt() ?? 0,
        sourceUrl:
            raw['sourceUrl']?.toString() ??
            raw['defaultUrl']?.toString() ??
            'https://models.dev/api.json',
        updatedAt: raw['updatedAt']?.toString() ?? '',
        modelCount: (raw['modelCount'] as num?)?.toInt() ?? 0,
        sizeBytes: (raw['sizeBytes'] as num?)?.toInt() ?? 0,
        defaultUrl:
            raw['defaultUrl']?.toString() ?? 'https://models.dev/api.json',
      );
}

/// Lightweight family summary returned by `model.family.list.all` (streamed
/// on demand from `config/models/model-catalog.yaml` + `model-extra.yaml`).
class CatalogFamilySummary {
  const CatalogFamilySummary({
    required this.family,
    required this.displayName,
    required this.modelCount,
    required this.maxContextWindowTokens,
    required this.source,
    required this.modified,
    this.matchedModels = const [],
  });

  final String family;
  final String displayName;
  final int modelCount;
  final int maxContextWindowTokens;

  /// `catalog` | `custom`
  final String source;
  final bool modified;
  final List<String> matchedModels;

  factory CatalogFamilySummary.fromWire(Map<String, Object?> raw) =>
      CatalogFamilySummary(
        family: raw['family']?.toString() ?? '',
        displayName: (raw['displayName']?.toString().trim().isNotEmpty ?? false)
            ? raw['displayName']!.toString().trim()
            : (raw['family']?.toString() ?? ''),
        modelCount: (raw['modelCount'] as num?)?.toInt() ?? 0,
        maxContextWindowTokens:
            (raw['maxContextWindowTokens'] as num?)?.toInt() ?? 0,
        source: raw['source']?.toString() ?? 'catalog',
        modified: raw['modified'] == true,
        matchedModels: [
          for (final item in (raw['matchedModels'] as List? ?? const []))
            if (item != null && '$item'.trim().isNotEmpty) '$item'.trim(),
        ],
      );
}

/// Full single-family payload returned by `model.catalog.family` (streamed on demand).
class LoadedCatalogFamily {
  const LoadedCatalogFamily({
    required this.entry,
    required this.rawSpec,
    required this.source,
    required this.modified,
    required this.resettable,
  });

  final ModelFamilyEntry entry;
  final Map<String, Object?> rawSpec;
  final String source;
  final bool modified;
  final bool resettable;
}

class SettingsSnapshot {
  const SettingsSnapshot({
    this.uiFontSize = defaultUiFontSize,
    this.chatFontSize = defaultChatFontSize,
    this.inputPredictionEnabled = false,
    this.inputPredictionModel = '',
    this.inputPredictionReasoning = '',
    this.titleGenerationEnabled = true,
    this.titleModel = '',
    this.titleReasoning = '',
    this.summaryModel = '',
    this.summaryReasoning = '',
    this.policyMode = SettingsPolicyMode.confirm,
    this.defaultModel = 'openai/gpt-5.6-sol',
    this.defaultReasoning = 'high',
    this.subagentModel = '',
    this.subagentReasoning = '',
    this.compressRatio = 0.5,
    this.backgroundCompaction = false,
    this.backgroundCompactionLeadTokens = 20000,
    this.logLevel = 'info',
    this.externalSkillDirs = defaultExternalSkillDirs,
    this.wsEnabled = true,
    this.wsPort = 7878,
    this.wsMode = WebsocketMode.local,
    this.autostartEnabled = false,
    this.powerPolicyEnabled = false,
    this.powerPolicySupported = false,
    this.logRetentionDays = 14,
    this.providers = defaultProviders,
    this.providerPresets = const {},
    this.modelFamilies = defaultModelFamilies,
    this.customFamilies = const [],
    this.catalogRefs = const {},
    this.catalogModels = const [],
    this.catalogMeta,
    this.systemPrompt = defaultSystemPrompt,
    this.systemRules = defaultSystemRules,
  });

  /// 「界面字号」默认 14。
  static const defaultUiFontSize = 14;

  /// 「聊天字号」默认 15。
  static const defaultChatFontSize = 15;

  /// 两个字号滑条共用的缩放基准（15 → 1.0）。
  ///
  /// 基准独立于默认值：默认值可以分别取 14 / 15，但同一个数字在界面和
  /// 聊天里必须换算成同一个倍率，否则「都填 14」时视觉大小仍会不同。
  static const fontScaleBase = 15;
  static const minFontSize = 11;
  static const maxFontSize = 20;

  /// Provider / 模型这两块的**唯一真源**是 `dwoagent` 那份模型目录
  /// （`crates/dwo-model-client/resources/models/*.yaml`），由
  /// `tools/gen_model_catalog.py` 生成到 `model_catalog.dart` —— 别在这儿手抄。
  static const defaultProviders = catalogProviders;
  static const defaultModelFamilies = catalogFamilies;

  static const defaultExternalSkillDirs = <String>[
    r'~\.dwoagent\skills',
    r'~\.codex\skills',
  ];

  static const defaultSystemPrompt =
      '你是 DwoAgent，一个在用户本机干活的编程助手。'
      '先读代码再动手；改完要说清楚改了什么、怎么验的。';

  static const defaultSystemRules =
      '1. 不碰用户没让改的文件；\n'
      '2. 跑命令前先说一句要跑什么；\n'
      '3. 命令失败要如实报，不要粉饰。';

  final int uiFontSize;
  final int chatFontSize;
  final bool inputPredictionEnabled;
  final String inputPredictionModel;
  final String inputPredictionReasoning;
  final bool titleGenerationEnabled;
  final String titleModel;
  final String titleReasoning;
  final String summaryModel;
  final String summaryReasoning;
  final SettingsPolicyMode policyMode;
  final String defaultModel;
  final String defaultReasoning;

  /// 「子代理模型」：新子会话没显式指定模型时用它；空 = 跟随父会话。
  final String subagentModel;

  /// 子代理模型那一档推理强度；空 = 用模型自己的默认档。
  final String subagentReasoning;

  final double compressRatio;

  /// 到了硬线才同步压缩；打开后提前 [backgroundCompactionLeadTokens]
  /// 个 token 先跑一遍，跑完就地换上去。
  final bool backgroundCompaction;
  final int backgroundCompactionLeadTokens;
  final String logLevel;

  /// `连接` 那节：WebSocket 开关、端口和访问范围。
  ///
  /// 这三项归 Host，连接时读取 Host 快照；断开时不得假装配置已保存。
  /// Token 不在这份快照里（`settings.snapshot` 不带密钥），设置页开着
  /// WebSocket 时另走 `websocket.token`。
  /// 外置技能目录路径列表。
  final List<String> externalSkillDirs;

  final bool wsEnabled;
  final int wsPort;
  final WebsocketMode wsMode;
  final bool autostartEnabled;
  final bool powerPolicyEnabled;
  final bool powerPolicySupported;
  final int logRetentionDays;
  final List<ProviderEntry> providers;

  /// 内置但还没配的供应商（`resources/providers/*.yaml`）。
  final Map<String, ProviderPreset> providerPresets;
  final List<ModelFamilyEntry> modelFamilies;

  /// 用户动过的家族（`config/models/model-extra.yaml`）。没给就是没有。
  final List<String> customFamilies;

  /// 当前已配置供应商与内置预设引用到的 `config/models/model-catalog.yaml` 条目。
  final Map<String, ModelEntry> catalogRefs;

  /// `config/models/model-catalog.yaml` 全量轻量索引（用于「添加模型」搜索）。
  final List<Map<String, Object?>> catalogModels;

  /// `config/models/model-catalog.yaml` 头部状态信息。
  final ModelCatalogMeta? catalogMeta;
  final String systemPrompt;
  final String systemRules;

  /// 供应商 id → 展示名（`cijing` → `Cijing`）。
  ///
  /// 模型选择器和对话页的模型面板都按 id 分组，分组标题从这份映射取名字，
  /// 别把内部 id 直接摆到界面上。
  Map<String, String> get providerLabels => {
    for (final preset in providerPresets.values)
      preset.id: preset.label.trim().isEmpty ? preset.id : preset.label,
    for (final provider in providers)
      provider.id: provider.label.trim().isEmpty ? provider.id : provider.label,
  };

  bool get isDefaultFontSizes =>
      uiFontSize == defaultUiFontSize && chatFontSize == defaultChatFontSize;

  SettingsSnapshot copyWith({
    List<String>? externalSkillDirs,
    bool? wsEnabled,
    int? wsPort,
    WebsocketMode? wsMode,
    bool? autostartEnabled,
    bool? powerPolicyEnabled,
    bool? powerPolicySupported,
    int? uiFontSize,
    int? chatFontSize,
    bool? inputPredictionEnabled,
    String? inputPredictionModel,
    String? inputPredictionReasoning,
    bool? titleGenerationEnabled,
    String? titleModel,
    String? titleReasoning,
    String? summaryModel,
    String? summaryReasoning,
    SettingsPolicyMode? policyMode,
    String? defaultModel,
    String? defaultReasoning,
    String? subagentModel,
    String? subagentReasoning,
    double? compressRatio,
    bool? backgroundCompaction,
    int? backgroundCompactionLeadTokens,
    String? logLevel,
    int? logRetentionDays,
    List<ProviderEntry>? providers,
    Map<String, ProviderPreset>? providerPresets,
    List<ModelFamilyEntry>? modelFamilies,
    List<String>? customFamilies,
    Map<String, ModelEntry>? catalogRefs,
    List<Map<String, Object?>>? catalogModels,
    ModelCatalogMeta? catalogMeta,
    String? systemPrompt,
    String? systemRules,
  }) => SettingsSnapshot(
    externalSkillDirs: externalSkillDirs ?? this.externalSkillDirs,
    wsEnabled: wsEnabled ?? this.wsEnabled,
    wsPort: wsPort ?? this.wsPort,
    wsMode: wsMode ?? this.wsMode,
    autostartEnabled: autostartEnabled ?? this.autostartEnabled,
    powerPolicyEnabled: powerPolicyEnabled ?? this.powerPolicyEnabled,
    powerPolicySupported: powerPolicySupported ?? this.powerPolicySupported,
    uiFontSize: uiFontSize ?? this.uiFontSize,
    chatFontSize: chatFontSize ?? this.chatFontSize,
    inputPredictionEnabled:
        inputPredictionEnabled ?? this.inputPredictionEnabled,
    inputPredictionModel: inputPredictionModel ?? this.inputPredictionModel,
    inputPredictionReasoning:
        inputPredictionReasoning ?? this.inputPredictionReasoning,
    titleGenerationEnabled:
        titleGenerationEnabled ?? this.titleGenerationEnabled,
    titleModel: titleModel ?? this.titleModel,
    titleReasoning: titleReasoning ?? this.titleReasoning,
    summaryModel: summaryModel ?? this.summaryModel,
    summaryReasoning: summaryReasoning ?? this.summaryReasoning,
    policyMode: policyMode ?? this.policyMode,
    defaultModel: defaultModel ?? this.defaultModel,
    defaultReasoning: defaultReasoning ?? this.defaultReasoning,
    subagentModel: subagentModel ?? this.subagentModel,
    subagentReasoning: subagentReasoning ?? this.subagentReasoning,
    compressRatio: compressRatio ?? this.compressRatio,
    backgroundCompaction: backgroundCompaction ?? this.backgroundCompaction,
    backgroundCompactionLeadTokens:
        backgroundCompactionLeadTokens ?? this.backgroundCompactionLeadTokens,
    logLevel: logLevel ?? this.logLevel,
    logRetentionDays: logRetentionDays ?? this.logRetentionDays,
    providers: providers ?? this.providers,
    providerPresets: providerPresets ?? this.providerPresets,
    modelFamilies: modelFamilies ?? this.modelFamilies,
    customFamilies: customFamilies ?? this.customFamilies,
    catalogRefs: catalogRefs ?? this.catalogRefs,
    catalogModels: catalogModels ?? this.catalogModels,
    catalogMeta: catalogMeta ?? this.catalogMeta,
    systemPrompt: systemPrompt ?? this.systemPrompt,
    systemRules: systemRules ?? this.systemRules,
  );

  Map<String, Object?> toJson() => {
    'uiFontSize': uiFontSize,
    'chatFontSize': chatFontSize,
    'inputPredictionEnabled': inputPredictionEnabled,
    'inputPredictionModel': inputPredictionModel,
    'inputPredictionReasoning': inputPredictionReasoning,
    'titleGenerationEnabled': titleGenerationEnabled,
    'titleModel': titleModel,
    'titleReasoning': titleReasoning,
    'summaryModel': summaryModel,
    'summaryReasoning': summaryReasoning,
    'policyMode': policyMode.id,
    'defaultModel': defaultModel,
    'defaultReasoning': defaultReasoning,
    'subagentModel': subagentModel,
    'subagentReasoning': subagentReasoning,
    'compressRatio': compressRatio,
    'backgroundCompaction': backgroundCompaction,
    'backgroundCompactionLeadTokens': backgroundCompactionLeadTokens,
    'logLevel': logLevel,
    'externalSkillDirs': externalSkillDirs,
    'wsEnabled': wsEnabled,
    'wsPort': wsPort,
    'wsMode': wsMode.name,
    'logRetentionDays': logRetentionDays,
    'providers': [for (final provider in providers) provider.toJson()],
    'modelFamilies': [for (final family in modelFamilies) family.toJson()],
    'systemPrompt': systemPrompt,
    'systemRules': systemRules,
  };

  static SettingsSnapshot fromJson(Map<String, Object?> json) {
    const fallback = SettingsSnapshot();
    int asInt(Object? raw, int orElse) =>
        raw is int ? raw : (raw is num ? raw.toInt() : orElse);
    List<T> asList<T>(
      Object? raw,
      T Function(Map<String, Object?>) parse,
      List<T> orElse,
    ) => raw is List
        ? [
            for (final item in raw)
              if (item is Map<String, Object?>) parse(item),
          ]
        : orElse;

    return SettingsSnapshot(
      uiFontSize: asInt(json['uiFontSize'], fallback.uiFontSize),
      chatFontSize: asInt(json['chatFontSize'], fallback.chatFontSize),
      inputPredictionEnabled: json['inputPredictionEnabled'] as bool? ?? false,
      inputPredictionModel: json['inputPredictionModel'] as String? ?? '',
      inputPredictionReasoning:
          json['inputPredictionReasoning'] as String? ?? '',
      titleGenerationEnabled: json['titleGenerationEnabled'] as bool? ?? true,
      titleModel: json['titleModel'] as String? ?? '',
      titleReasoning: json['titleReasoning'] as String? ?? '',
      summaryModel: json['summaryModel'] as String? ?? '',
      summaryReasoning: json['summaryReasoning'] as String? ?? '',
      policyMode: SettingsPolicyMode.parse(json['policyMode']),
      defaultModel: json['defaultModel'] as String? ?? fallback.defaultModel,
      defaultReasoning:
          json['defaultReasoning'] as String? ?? fallback.defaultReasoning,
      subagentModel: json['subagentModel'] as String? ?? fallback.subagentModel,
      subagentReasoning:
          json['subagentReasoning'] as String? ?? fallback.subagentReasoning,
      compressRatio:
          (json['compressRatio'] as num?)?.toDouble() ?? fallback.compressRatio,
      backgroundCompaction:
          json['backgroundCompaction'] as bool? ??
          fallback.backgroundCompaction,
      backgroundCompactionLeadTokens:
          (json['backgroundCompactionLeadTokens'] as num?)?.toInt() ??
          fallback.backgroundCompactionLeadTokens,
      logLevel: json['logLevel'] as String? ?? fallback.logLevel,
      externalSkillDirs:
          (json['externalSkillDirs'] as List?)?.cast<String>() ??
          fallback.externalSkillDirs,
      wsEnabled: json['wsEnabled'] as bool? ?? fallback.wsEnabled,
      wsPort: asInt(json['wsPort'], fallback.wsPort),
      wsMode: json['wsMode'] == 'lan' ? WebsocketMode.lan : WebsocketMode.local,
      logRetentionDays: asInt(
        json['logRetentionDays'],
        fallback.logRetentionDays,
      ),
      providers: asList(
        json['providers'],
        ProviderEntry.fromJson,
        fallback.providers,
      ),
      modelFamilies: asList(
        json['modelFamilies'],
        ModelFamilyEntry.fromJson,
        fallback.modelFamilies,
      ),
      systemPrompt: json['systemPrompt'] as String? ?? fallback.systemPrompt,
      systemRules: json['systemRules'] as String? ?? fallback.systemRules,
    );
  }
}

/// 「默认推理强度」那几档（跟壳层 `Popup · Thinking` 一套）。
const reasoningOptions = <String>[
  'off',
  'auto',
  'low',
  'medium',
  'high',
  'xhigh',
  'max',
];

/// 「日志级别」那颗下拉里的几档。
const logLevels = <String>['trace', 'debug', 'info', 'warn', 'error'];

/// 目录里按 id 找那个 Provider（找不到就 null）。
ProviderEntry? _catalogProvider(String id) {
  for (final entry in catalogProviders) {
    if (entry.id == id) return entry;
  }
  return null;
}

/// 目录里按 label 找那个 family。
ModelFamilyEntry? _catalogFamily(String label) {
  for (final entry in catalogFamilies) {
    if (entry.label == label) return entry;
  }
  return null;
}
