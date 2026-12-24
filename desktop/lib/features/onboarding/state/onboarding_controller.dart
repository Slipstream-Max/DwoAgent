import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../daemon/daemon_settings.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../../storage/app_paths.dart';
import '../../settings/model/provider_draft_helpers.dart';
import '../../settings/model/provider_input_helpers.dart';
import '../../settings/model/settings_models.dart';
import '../../settings/page/model_detail_page.dart';
import '../../settings/state/management_state.dart';
import '../../settings/state/settings_controller.dart';
import '../../settings/widget/provider_discover_dialog.dart';

enum OnboardingScreen { startup, provider, channels, done }

class OnboardingState {
  const OnboardingState({
    this.screen = OnboardingScreen.startup,
    this.customMode = false,
    this.providerId,
    this.configuredProviderIds = const {},
    this.presetId,
    this.customName = '',
    this.baseUrl = '',
    this.apiKey = '',
    this.hostedTools = const [],
    this.imageFileUrl,
    this.promptCacheKey,
    this.models = const [],
    this.defaultDraft,
    this.modelsRevision = 0,
    this.busy = false,
    this.error,
  });

  final OnboardingScreen screen;

  /// true = 自定义提供商模式，false = 内置预置供应商模式。
  final bool customMode;

  /// 最近一次在引导里保存的供应商 id。
  final String? providerId;

  /// 本次引导流程中已经保存成功的供应商 id 集合。
  final Set<String> configuredProviderIds;

  /// 预置模式下选中的供应商 id。
  final String? presetId;

  /// 自定义模式下的供应商名称（同时作为 displayName 与 id）。
  final String customName;

  /// 连接地址：自定义模式下必填；预置模式下默认继承预设，展开高级区可覆写。
  final String baseUrl;

  /// 用户敲进去的 API Key。只活在内存里，存进 profile 之后立刻清掉。
  final String apiKey;

  /// 供应商级服务端特性（由预设或自动探测带入）。
  final List<String> hostedTools;
  final String? imageFileUrl;
  final String? promptCacheKey;

  /// 当前供应商的模型草稿列表（预置与自定义共用）。
  final List<ModelEditDraft> models;

  /// 选中的默认模型草稿；空或不在列表中时自动取第一个。
  final ModelEditDraft? defaultDraft;

  /// 模型草稿内部字段变更时自增，确保监听者刷新。
  final int modelsRevision;

  final bool busy;
  final String? error;

  ModelEditDraft? get effectiveDefaultDraft =>
      defaultDraft != null && models.contains(defaultDraft)
      ? defaultDraft
      : models.firstOrNull;

  int get step => switch (screen) {
    OnboardingScreen.provider => 1,
    OnboardingScreen.channels => 2,
    _ => 0,
  };

  OnboardingState copyWith({
    OnboardingScreen? screen,
    bool? customMode,
    String? providerId,
    Set<String>? configuredProviderIds,
    String? presetId,
    bool clearPresetId = false,
    String? customName,
    String? baseUrl,
    String? apiKey,
    List<String>? hostedTools,
    String? imageFileUrl,
    bool clearImageFileUrl = false,
    String? promptCacheKey,
    bool clearPromptCacheKey = false,
    List<ModelEditDraft>? models,
    ModelEditDraft? defaultDraft,
    bool clearDefaultDraft = false,
    int? modelsRevision,
    bool? busy,
    String? error,
    bool clearError = false,
  }) => OnboardingState(
    screen: screen ?? this.screen,
    customMode: customMode ?? this.customMode,
    providerId: providerId ?? this.providerId,
    configuredProviderIds: configuredProviderIds ?? this.configuredProviderIds,
    presetId: clearPresetId ? null : presetId ?? this.presetId,
    customName: customName ?? this.customName,
    baseUrl: baseUrl ?? this.baseUrl,
    apiKey: apiKey ?? this.apiKey,
    hostedTools: hostedTools ?? this.hostedTools,
    imageFileUrl: clearImageFileUrl
        ? null
        : imageFileUrl ?? this.imageFileUrl,
    promptCacheKey: clearPromptCacheKey
        ? null
        : promptCacheKey ?? this.promptCacheKey,
    models: models ?? this.models,
    defaultDraft: clearDefaultDraft ? null : defaultDraft ?? this.defaultDraft,
    modelsRevision: modelsRevision ?? this.modelsRevision,
    busy: busy ?? this.busy,
    error: clearError ? null : error ?? this.error,
  );
}

class OnboardingController extends Notifier<OnboardingState> {
  static final _invalidProviderNamePattern = RegExp(r'[/\\:*?"<>|]');

  String? _probedBaseUrl;

  static bool isEnvVarInput(String value, {String? presetEnvHint}) =>
      isProviderEnvVarInput(value, presetEnvHint: presetEnvHint);

  static String cleanKeyInput(String value) => cleanProviderKeyInput(value);

  static String normalizeBaseUrl(String raw) => normalizeProviderBaseUrl(raw);

  static List<String> discoverBaseUrlCandidates(String raw) =>
      discoverProviderBaseUrlCandidates(raw);

  static bool isLocalUrl(String raw) => isLocalProviderUrl(raw);

  /// True when a preset allows leaving API Key empty (local endpoint without
  /// a suggested key environment variable, such as Ollama).
  static bool isOptionalKeyPreset(ProviderPreset preset, String baseUrl) =>
      preset.apiKeyEnv.isEmpty && isLocalUrl(baseUrl);

  @override
  OnboardingState build() => const OnboardingState();

  void start() {
    _probedBaseUrl = null;
    state = const OnboardingState(
      screen: OnboardingScreen.provider,
      customMode: false,
    );
  }

  /// 换预置供应商：Base URL 与模型列表一起切过去；同厂切换渠道时可保留已填 Key。
  void selectPreset(String id, {bool preserveKey = false}) {
    _probedBaseUrl = null;
    final snapshot = ref.read(settingsControllerProvider).asData?.value;
    final preset = snapshot?.providerPresets[id];
    final existingProvider = snapshot?.providers
        .where((p) => p.id == id && p.active)
        .firstOrNull;
    List<ModelEditDraft> models;
    if (preset == null) {
      models = const <ModelEditDraft>[];
    } else if (preset.models.isEmpty &&
        existingProvider != null &&
        existingProvider.models.isNotEmpty) {
      models = [
        for (final model in existingProvider.models)
          ModelEditDraft(
            model,
            family: false,
            baseModel: snapshot?.catalogRefs[model.profile],
            raw: {
              'modelId': model.requestId,
              if (model.profile.isNotEmpty) 'profile': model.profile,
            },
          )..name = model.label,
      ];
    } else {
      models = _draftsFromPreset(snapshot, preset);
    }
    state = state.copyWith(
      customMode: false,
      presetId: id,
      baseUrl: existingProvider?.baseUrl.trim().isNotEmpty == true
          ? existingProvider!.baseUrl
          : (preset?.baseUrl ?? ''),
      apiKey: preserveKey ? state.apiKey : '',
      hostedTools: preset?.hostedTools ?? const [],
      imageFileUrl: preset?.imageFileUrl,
      clearImageFileUrl: preset?.imageFileUrl == null,
      promptCacheKey: preset?.promptCacheKey,
      clearPromptCacheKey: preset?.promptCacheKey == null,
      models: models,
      defaultDraft: models.firstOrNull,
      clearDefaultDraft: models.isEmpty,
      modelsRevision: state.modelsRevision + 1,
      clearError: true,
    );
  }

  /// 关闭提供商弹窗后清理草稿选中状态。
  void clearProviderSelection() {
    _probedBaseUrl = null;
    state = state.copyWith(
      customMode: false,
      clearPresetId: true,
      customName: '',
      baseUrl: '',
      apiKey: '',
      hostedTools: const [],
      clearImageFileUrl: true,
      clearPromptCacheKey: true,
      models: const [],
      clearDefaultDraft: true,
      modelsRevision: state.modelsRevision + 1,
      clearError: true,
    );
  }

  /// 切到「自定义提供商」模式。
  void selectCustomProvider() => state = state.copyWith(
    customMode: true,
    clearPresetId: true,
    customName: '',
    baseUrl: '',
    apiKey: '',
    hostedTools: const [],
    clearImageFileUrl: true,
    clearPromptCacheKey: true,
    models: const [],
    clearDefaultDraft: true,
    modelsRevision: state.modelsRevision + 1,
    clearError: true,
  );

  void setCustomName(String value) =>
      state = state.copyWith(customName: value, clearError: true);

  void setBaseUrl(String value) {
    _probedBaseUrl = null;
    state = state.copyWith(baseUrl: value, clearError: true);
  }

  /// Records the Base URL verified during model auto-discovery so submit
  /// keeps the exact working endpoint without re-rewriting it.
  void acceptProbedBaseUrl(String url) {
    _probedBaseUrl = url;
    if (state.baseUrl.trim() != url) {
      state = state.copyWith(baseUrl: url, clearError: true);
    }
  }

  void setApiKey(String value) =>
      state = state.copyWith(apiKey: value, clearError: true);

  void applySuggestedServerFeatures({
    List<String> hostedTools = const [],
    String? imageFileUrl,
    String? promptCacheKey,
  }) {
    state = state.copyWith(
      hostedTools: state.hostedTools.isEmpty && hostedTools.isNotEmpty
          ? [...hostedTools]
          : null,
      imageFileUrl:
          (state.imageFileUrl == null || state.imageFileUrl!.isEmpty) &&
              imageFileUrl != null &&
              imageFileUrl.isNotEmpty
          ? imageFileUrl
          : null,
      promptCacheKey:
          (state.promptCacheKey == null || state.promptCacheKey!.isEmpty) &&
              promptCacheKey != null &&
              promptCacheKey.isNotEmpty
          ? promptCacheKey
          : null,
    );
  }

  void notifyModelsChanged() => state = state.copyWith(
    modelsRevision: state.modelsRevision + 1,
    clearError: true,
  );

  /// 从模型库往当前供应商里追加一条模型。
  ModelEditDraft? addCatalogModel(String profile) {
    final snapshot = ref.read(settingsControllerProvider).asData?.value;
    if (snapshot == null) return null;
    final draft = buildCatalogModelDraft(
      profile: profile,
      families: snapshot.modelFamilies,
      existing: state.models,
      catalogRefs: snapshot.catalogRefs,
      catalogModels: snapshot.catalogModels,
    );
    if (draft == null) return null;
    final nextModels = [...state.models, draft];
    state = state.copyWith(
      models: nextModels,
      defaultDraft: state.effectiveDefaultDraft ?? draft,
      modelsRevision: state.modelsRevision + 1,
      clearError: true,
    );
    return draft;
  }

  /// 添加一条完全自定义模型，预填常用上下文/输出默认参数降低新手门槛。
  ModelEditDraft addCustomModel() {
    final draft = ModelEditDraft(
      const ModelEntry(
        label: '',
        requestId: '',
        context: '128000',
        maxOutput: '8192',
      ),
      family: false,
      isNew: true,
      raw: {
        'modelId': '',
        'profile': '',
        'contextWindowTokens': 128000,
        'maxOutputTokens': 8192,
      },
    );
    final nextModels = [...state.models, draft];
    state = state.copyWith(
      models: nextModels,
      defaultDraft: state.effectiveDefaultDraft ?? draft,
      modelsRevision: state.modelsRevision + 1,
      clearError: true,
    );
    return draft;
  }

  void removeModel(ModelEditDraft draft) {
    final nextModels = state.models
        .where((item) => !identical(item, draft))
        .toList();
    final nextDefault = identical(state.defaultDraft, draft)
        ? nextModels.firstOrNull
        : state.defaultDraft;
    state = state.copyWith(
      models: nextModels,
      defaultDraft: nextDefault,
      clearDefaultDraft: nextDefault == null,
      modelsRevision: state.modelsRevision + 1,
      clearError: true,
    );
  }

  void addDiscoveredModels(
    List<ProviderDiscoveredImport> imports, {
    String? recommendedDefaultId,
  }) {
    if (imports.isEmpty) return;
    final wasEmpty = state.models.isEmpty;
    final added = draftsFromDiscoveredImports(imports, existing: state.models);
    if (added.isEmpty) return;
    final nextModels = [...state.models, ...added];
    final recommendedDraft = recommendedDefaultId == null
        ? null
        : added
              .where((d) => d.value['modelId'] == recommendedDefaultId)
              .firstOrNull;
    final nextDefault = wasEmpty
        ? (recommendedDraft ?? nextModels.firstOrNull)
        : (state.effectiveDefaultDraft ??
              recommendedDraft ??
              nextModels.firstOrNull);
    state = state.copyWith(
      models: nextModels,
      defaultDraft: nextDefault,
      modelsRevision: state.modelsRevision + 1,
      clearError: true,
    );
  }

  void goTo(OnboardingScreen screen) =>
      state = state.copyWith(screen: screen, clearError: true);

  /// 预置供应商测试 / 获取模型前的快速凭据校验（避免空 Key 发无意义请求）。
  bool validatePresetInputs() {
    final snapshot = ref.read(settingsControllerProvider).asData?.value;
    if (snapshot == null) {
      _setError(DwoL10n.translate('配置还没读出来，请稍后再试'));
      return false;
    }
    final preset =
        snapshot.providerPresets[state.presetId] ??
        snapshot.providerPresets.values.firstOrNull;
    if (preset == null) {
      _setError(DwoL10n.translate('没有可用的预置供应商'));
      return false;
    }
    final rawUrl = state.baseUrl.trim();
    final presetUrl = preset.baseUrl.trim();
    if (rawUrl.isNotEmpty && !isValidHttpUrl(rawUrl)) {
      _setError(DwoL10n.translate('请填写有效的 Base URL'));
      return false;
    }
    final baseUrl = rawUrl.isEmpty ? presetUrl : rawUrl;
    if (baseUrl.isEmpty || !isValidHttpUrl(baseUrl)) {
      _setError(DwoL10n.translate('请填写有效的 Base URL'));
      return false;
    }
    final configured =
        state.configuredProviderIds.contains(preset.id) ||
        state.providerId == preset.id ||
        snapshot.providers.any((p) => p.id == preset.id && p.active);
    final key = cleanKeyInput(state.apiKey);
    if (!isEnvVarInput(key, presetEnvHint: preset.apiKeyEnv)) {
      final keyOptional = isOptionalKeyPreset(preset, baseUrl);
      if (key.isEmpty && !configured && !keyOptional) {
        _setError(DwoL10n.translate('请填写 API Key'));
        return false;
      }
    }
    state = state.copyWith(clearError: true);
    return true;
  }

  /// 第一步：保存预置或自定义供应商 + 模型列表，保存后留在第一步由用户选择默认模型或继续配置。
  ///
  /// 这一步**不能跳过** —— 没有可用的供应商，后面配好频道也跑不起来。
  Future<bool> submitProviderStep() async {
    if (state.busy) return false;
    final snapshot = ref.read(settingsControllerProvider).asData?.value;
    if (snapshot == null) {
      _setError(DwoL10n.translate('配置还没读出来，请稍后再试'));
      return false;
    }

    final l10n = DwoL10n.current;
    late final String providerId;
    late final String displayName;
    late final String baseUrl;
    final key = cleanKeyInput(state.apiKey);
    late final bool useEnv;
    late final String envName;

    if (state.customMode) {
      final rawUrl = state.baseUrl.trim();
      final typedName = state.customName.trim();
      if (typedName.isEmpty) {
        final derived = suggestProviderNameFromUrl(rawUrl);
        if (derived.isEmpty) {
          _setError(DwoL10n.translate('请填写供应商名称'));
          return false;
        }
        var candidate = derived;
        var suffix = 2;
        while (candidate != state.providerId &&
            snapshot.providers.any((provider) => provider.id == candidate)) {
          candidate = '$derived-${suffix++}';
        }
        displayName = candidate;
      } else {
        displayName = typedName;
      }
      if (displayName == '.' ||
          displayName == '..' ||
          _invalidProviderNamePattern.hasMatch(displayName)) {
        _setError(DwoL10n.translate('供应商名称不能包含路径或非法文件名字符'));
        return false;
      }
      providerId = displayName;
      if (providerId != state.providerId &&
          snapshot.providers.any((provider) => provider.id == providerId)) {
        _setError(DwoL10n.translate('供应商名称已存在'));
        return false;
      }
      if (!isValidHttpUrl(rawUrl)) {
        _setError(DwoL10n.translate('请填写有效的 Base URL'));
        return false;
      }
      baseUrl = _probedBaseUrl ?? normalizeBaseUrl(rawUrl);
      if (isEnvVarInput(key)) {
        useEnv = true;
        envName = key;
      } else {
        useEnv = false;
        envName = '';
      }
    } else {
      final presets = snapshot.providerPresets;
      final preset = presets[state.presetId] ?? presets.values.firstOrNull;
      if (preset == null) {
        _setError(DwoL10n.translate('没有可用的预置供应商'));
        return false;
      }
      providerId = preset.id;
      displayName = preset.label;
      final rawUrl = state.baseUrl.trim();
      final presetUrl = preset.baseUrl.trim();
      if (rawUrl.isNotEmpty && !isValidHttpUrl(rawUrl)) {
        _setError(DwoL10n.translate('请填写有效的 Base URL'));
        return false;
      }
      baseUrl = rawUrl.isEmpty
          ? presetUrl
          : (rawUrl == presetUrl
                ? rawUrl
                : (_probedBaseUrl ?? normalizeBaseUrl(rawUrl)));
      final configured =
          state.configuredProviderIds.contains(preset.id) ||
          state.providerId == preset.id ||
          snapshot.providers.any(
            (provider) => provider.id == preset.id && provider.active,
          );
      if (isEnvVarInput(key, presetEnvHint: preset.apiKeyEnv)) {
        useEnv = true;
        envName = key;
      } else {
        useEnv = false;
        envName = '';
        final keyOptional = isOptionalKeyPreset(preset, baseUrl);
        if (key.isEmpty && !configured && !keyOptional) {
          _setError(DwoL10n.translate('请填写 API Key'));
          return false;
        }
      }
    }

    if (state.models.isEmpty) {
      _setError(DwoL10n.translate('请至少添加一个模型'));
      return false;
    }

    final names = <String>{};
    final requestIds = <String>{};
    final models = <String, Object?>{};
    String? selectedModelId;
    final defaultDraft = state.effectiveDefaultDraft;
    for (final draft in state.models) {
      final modelName = draft.name.trim();
      if (modelName.isEmpty) {
        _setError(DwoL10n.translate('模型名称不能为空'));
        return false;
      }
      if (!names.add(modelName)) {
        _setError(l10n.modelNameDuplicate(modelName));
        return false;
      }
      final value = Map<String, Object?>.from(draft.value);
      final id = (value['modelId']?.toString() ?? '').trim();
      value['modelId'] = id;
      if (id.isEmpty) {
        _setError(l10n.modelRequestIdRequired(modelName));
        return false;
      }
      if (!requestIds.add(id)) {
        _setError(l10n.requestIdDuplicate(id));
        return false;
      }
      final modelError = validateProviderModelDraft(
        l10n,
        modelName,
        value,
        snapshot.modelFamilies,
        catalogRefs: snapshot.catalogRefs,
        knownCatalogIds: {
          for (final item in snapshot.catalogModels)
            if (item['id'] is String) item['id'] as String,
        },
        fallbackBase: draft.baseModel,
      );
      if (modelError != null) {
        _setError(modelError);
        return false;
      }
      if (identical(draft, defaultDraft)) {
        selectedModelId = id;
      }
      models[modelName] = value;
    }
    selectedModelId ??= requestIds.first;

    final spec = <String, Object?>{
      'displayName': displayName,
      'enabled': true,
      if (baseUrl.isNotEmpty) 'baseUrl': baseUrl,
      // 自动识别环境变量名或直接填写的 Key；留空时不带 `apiKey`。
      if (useEnv)
        'apiKeyEnv': envName
      else if (key.isNotEmpty)
        'apiKey': key,
      if (state.hostedTools.isNotEmpty) 'hostedTools': [...state.hostedTools],
      if (state.imageFileUrl != null && state.imageFileUrl!.trim().isNotEmpty)
        'imageFileUrl': state.imageFileUrl!.trim(),
      if (state.promptCacheKey != null &&
          state.promptCacheKey!.trim().isNotEmpty)
        'promptCacheKey': state.promptCacheKey!.trim(),
      'models': models,
    };

    state = state.copyWith(busy: true, clearError: true);
    try {
      final settings = ref.read(settingsControllerProvider.notifier);
      if (await _saveCustomFamily(providerId, models)) {
        return false;
      }
      final enabledIds = {
        for (final p in snapshot.providers)
          if (p.enabled) p.id,
      };
      final currentDefault = snapshot.defaultModel.trim();
      final defaultSlash = currentDefault.indexOf('/');
      final hasValidDefault =
          defaultSlash > 0 &&
          enabledIds.contains(currentDefault.substring(0, defaultSlash));
      final nextDefault = hasValidDefault
          ? null
          : '$providerId/$selectedModelId';
      if (!await settings.upsertProvider(
        providerId,
        spec,
        defaultModel: nextDefault,
      )) {
        _setError(
          ref.read(managementStatusProvider('settings')).error ??
              DwoL10n.translate('供应商保存失败，请稍后重试'),
        );
        return false;
      }
      if (!ref.mounted) return false;
      _probedBaseUrl = null;
      state = state.copyWith(
        screen: OnboardingScreen.provider,
        customMode: false,
        providerId: providerId,
        configuredProviderIds: {...state.configuredProviderIds, providerId},
        clearPresetId: true,
        customName: '',
        baseUrl: '',
        apiKey: '',
        hostedTools: const [],
        clearImageFileUrl: true,
        clearPromptCacheKey: true,
        models: const [],
        clearDefaultDraft: true,
        modelsRevision: state.modelsRevision + 1,
        busy: false,
        clearError: true,
      );
      return true;
    } catch (error) {
      _setError('$error');
      return false;
    }
  }

  /// 把「没有 profile」的完全自定义模型先写进同名模型家族，再回填 `profile`。
  Future<bool> _saveCustomFamily(
    String providerId,
    Map<String, Object?> models,
  ) async {
    final saved = await saveCustomFamilyForModels(
      settings: ref.read(settingsControllerProvider.notifier),
      providerId: providerId,
      models: models,
    );
    if (!saved) {
      _setError(
        ref.read(managementStatusProvider('settings')).error ??
            DwoL10n.translate('供应商保存失败，请稍后重试'),
      );
      return true;
    }
    return false;
  }

  void _setError(String message) {
    if (ref.mounted) state = state.copyWith(busy: false, error: message);
  }

  Future<void> skipStep() async {
    if (state.busy) return;
    if (state.screen == OnboardingScreen.channels) {
      await complete(skipped: true);
    }
  }

  Future<void> complete({bool skipped = false}) async {
    state = state.copyWith(busy: true, clearError: true);
    try {
      final connection = ref.read(daemonConnectionProvider);
      if (connection != null && !connection.capabilities.sessionAddConfig) {
        await ref
            .read(daemonSettingsProvider.notifier)
            .ensureLegacyDefault(connection);
        if (!ref.mounted) return;
        if (ref.read(daemonConnectionProvider) != connection) {
          state = state.copyWith(busy: false);
          return;
        }
      }
      if (connection != null && connection.supports('onboarding.set')) {
        await connection.rpc.onboardingSet({'done': true, 'skipped': skipped});
      } else if (connection == null || connection.profile.isLocal) {
        final paths = AppPaths.current ?? await AppPaths.initialize();
        final sep = Platform.pathSeparator;
        final file = File(
          '${paths.profilePath}${sep}config${sep}onboarding.json',
        );
        await file.parent.create(recursive: true);
        await file.writeAsString(
          const JsonEncoder.withIndent(
            '  ',
          ).convert({'done': true, 'skipped': skipped}),
        );
        final legacy = File('${paths.profilePath}${sep}onboarding.json');
        if (await legacy.exists()) {
          try {
            await legacy.delete();
          } catch (_) {}
        }
      }
      _finish();
    } catch (error) {
      _setError('$error');
    }
  }

  void _finish() {
    if (ref.mounted) {
      state = state.copyWith(screen: OnboardingScreen.done, busy: false);
    }
  }

  void dismiss() => ref.read(onboardingStatusProvider.notifier).markDone();
}

List<ModelEditDraft> _draftsFromPreset(
  SettingsSnapshot? snapshot,
  ProviderPreset preset,
) => draftsFromProviderPreset(
  snapshot,
  preset,
  includeMissingCatalogModels: true,
);

final onboardingControllerProvider =
    NotifierProvider<OnboardingController, OnboardingState>(
      OnboardingController.new,
    );

class OnboardingStatus extends AsyncNotifier<bool> {
  /// 引导刚把自己的状态写进 profile：就地更新缓存。
  ///
  /// 不走 `ref.invalidate` —— 重新跑状态检查的那一小段里 provider
  /// 是 loading，`onboardingVisibleProvider` 会跟着变 true，刚点完「开始使用」
  /// 又闪回引导页。
  void markDone() => state = const AsyncData(false);

  @override
  Future<bool> build() async {
    final connection = ref.watch(daemonConnectionProvider);
    if (connection == null) return false;
    try {
      final snapshot = await ref.read(settingsControllerProvider.future);
      // 聚合站可能已启用但尚未获取模型，此时仍需配置。
      // 只在每次建立连接时评估一次，因此：
      // 1. 引导第一步刚保存完首个提供商时不会把第二步切走；
      // 2. 在设置页删光最后一个提供商时会留在设置页，下次启动再进引导。
      if (!snapshot.providers.any((p) => p.enabled && p.models.isNotEmpty)) {
        return true;
      }
    } catch (_) {
      // 读取远端配置失败时退回检查本机引导标记。
    }
    if (connection.supports('onboarding.get')) {
      try {
        final result = await connection.rpc.onboardingGet();
        return result['required'] == true || result['done'] != true;
      } catch (_) {}
    }
    if (!connection.profile.isLocal) return false;
    return _readLocalOnboardingRequired();
  }

  Future<bool> _readLocalOnboardingRequired() async {
    final paths = AppPaths.current ?? await AppPaths.initialize();
    final sep = Platform.pathSeparator;
    final primary = File(
      '${paths.profilePath}${sep}config${sep}onboarding.json',
    );
    final legacy = File('${paths.profilePath}${sep}onboarding.json');
    final file = await primary.exists()
        ? primary
        : (await legacy.exists() ? legacy : null);
    if (file == null) return false;
    try {
      final raw = jsonDecode(await file.readAsString());
      return raw is! Map || raw['done'] != true;
    } catch (_) {
      return true;
    }
  }
}

final onboardingStatusProvider = AsyncNotifierProvider<OnboardingStatus, bool>(
  OnboardingStatus.new,
);

final onboardingVisibleProvider = Provider<bool>((ref) {
  if (ref.watch(daemonConnectionProvider) == null) return false;
  final status = ref.watch(onboardingStatusProvider);
  return status.isLoading || status.asData?.value == true;
});
