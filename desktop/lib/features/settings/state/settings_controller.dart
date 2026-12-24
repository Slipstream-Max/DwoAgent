import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../daemon/daemon_repository.dart';
import '../../../daemon/daemon_settings.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../../storage/storage_providers.dart';
import '../model/settings_models.dart';
import '../model/settings_wire.dart';
import 'management_state.dart';

class SettingsController extends AsyncNotifier<SettingsSnapshot> {
  SettingsController({
    this.fixture,
    this.providersWireFixture,
    this.catalogWireFixture,
    this.availableModelsFixture,
    this.discoverModelsFixture,
  });

  final SettingsSnapshot? fixture;
  final Map<String, Object?>? providersWireFixture;
  final Map<String, Object?>? catalogWireFixture;
  final List<Map<String, Object?>>? availableModelsFixture;
  final Future<Map<String, Object?>> Function(Map<String, Object?> params)?
  discoverModelsFixture;

  static const _watchedKeys = [
    'config',
    'providers',
    'providerPresets',
    'families',
    'customFamilies',
    'customModels',
    'catalogRefs',
    'catalogModels',
    'catalogMeta',
    'prompts',
    'availableModels',
    'websocket',
    'daemon',
  ];
  static const _modelKeys = [
    'providers',
    'providerPresets',
    'families',
    'customFamilies',
    'customModels',
    'catalogRefs',
    'catalogModels',
  ];

  List<Object?> _modelSources = const [];
  Object? _modelsSource;
  Map<String, Object?> providersWire = {};
  Map<String, Object?> catalogWire = {};
  List<Map<String, Object?>> availableModels = [];

  Future<void> _saveTail = Future.value();
  int _optimisticEpoch = 0;

  ManagementClient get _remote => ManagementClient(ref, 'settings');

  @override
  Future<SettingsSnapshot> build() async {
    if (fixture != null) {
      providersWire = providersWireFixture ?? {};
      catalogWire = catalogWireFixture ?? {};
      availableModels = availableModelsFixture ?? const [];
      return fixture!;
    }
    final connection = ref.watch(daemonConnectionProvider);
    ref.listen(daemonSettingsProvider, (previous, next) {
      final value = next.asData?.value;
      final current = state.asData?.value;
      if (value == null || current == null) return;
      final old = previous?.asData?.value;
      if (old != null &&
          _watchedKeys.every((k) => identical(old[k], value[k]))) {
        return;
      }
      _optimisticEpoch++;
      state = AsyncData(_fromRemote(current, value));
    });
    _modelSources = const [];
    _modelsSource = null;
    providersWire = {};
    catalogWire = {};
    availableModels = [];

    final raw = await ref.read(settingsRepositoryProvider).readUiSettings();
    final local = SettingsSnapshot.fromJson({
      'uiFontSize': raw['uiFontSize'],
      'chatFontSize': raw['chatFontSize'],
      'inputPredictionEnabled': raw['inputPredictionEnabled'],
      'inputPredictionModel': raw['inputPredictionModel'],
      'inputPredictionReasoning': raw['inputPredictionReasoning'],
    }).copyWith(
      defaultModel: '',
      defaultReasoning: '',
      subagentModel: '',
      subagentReasoning: '',
      providers: [],
      modelFamilies: [],
      externalSkillDirs: [],
      systemPrompt: '',
      systemRules: '',
      wsEnabled: false,
      wsPort: 7878,
      wsMode: WebsocketMode.local,
    );
    if (connection == null) return local;

    final snapshot = await ref.read(daemonSettingsProvider.future);
    if (!ref.mounted || ref.read(daemonConnectionProvider) != connection) {
      return local;
    }
    return _fromRemote(
      local,
      ref.read(daemonSettingsProvider).asData?.value ?? snapshot,
    );
  }

  SettingsSnapshot _fromRemote(
    SettingsSnapshot current,
    Map<String, Object?> remote,
  ) {
    final providers = jsonObject(remote['providers'] ?? {});
    final activeFamilies = jsonObject(remote['families'] ?? {});
    final catalog = <String, Object?>{
      'families': activeFamilies,
      'customModels': remote['customModels'] ?? const {},
      'catalogRefs': remote['catalogRefs'] ?? const {},
    };
    final nextSources = [for (final k in _modelKeys) remote[k]];
    final modelsChanged =
        _modelSources.length != nextSources.length ||
        [
          for (var i = 0; i < nextSources.length; i++) i,
        ].any((i) => !identical(_modelSources[i], nextSources[i]));
    _modelSources = nextSources;
    providersWire = providers;
    catalogWire = catalog;
    if (!identical(_modelsSource, remote['availableModels'])) {
      _modelsSource = remote['availableModels'];
      availableModels = (remote['availableModels'] as List? ?? [])
          .map(jsonObject)
          .toList();
    }
    final config = jsonObject(remote['config'] ?? {});
    final logging = jsonObject(config['logging'] ?? {});
    final context = jsonObject(config['context'] ?? {});
    final models = jsonObject(config['models'] ?? {});
    final defaultSel = effectiveModelDefault(remote);
    final subagentSel = jsonObject(models['subagent'] ?? {});
    final titleSel = jsonObject(models['title'] ?? {});
    final summarySel = jsonObject(models['summary'] ?? {});
    final prompts = jsonObject(remote['prompts'] ?? {});
    final websocket = jsonObject(remote['websocket'] ?? {});
    final daemon = jsonObject(remote['daemon'] ?? {});
    final powerPolicy = jsonObject(daemon['powerPolicy'] ?? {});
    return current.copyWith(
      policyMode: SettingsPolicyMode.parse(config['policyMode']),
      defaultModel: defaultSel['model'] as String? ?? '',
      defaultReasoning: defaultSel['reasoning'] as String? ?? '',
      subagentModel: subagentSel['model'] as String? ?? '',
      subagentReasoning: subagentSel['reasoning'] as String? ?? '',
      titleGenerationEnabled: models['titleGenerationEnabled'] as bool? ?? true,
      titleModel: titleSel['model'] as String? ?? '',
      titleReasoning: titleSel['reasoning'] as String? ?? '',
      summaryModel: summarySel['model'] as String? ?? '',
      summaryReasoning: summarySel['reasoning'] as String? ?? '',
      compressRatio:
          (context['compactionTriggerRatio'] as num?)?.toDouble() ?? 0,
      backgroundCompaction: context['backgroundCompaction'] as bool? ?? false,
      backgroundCompactionLeadTokens:
          (context['backgroundCompactionLeadTokens'] as num?)?.toInt() ?? 20000,
      logLevel: logging['level'] as String? ?? '',
      logRetentionDays: logging['retentionDays'] as int? ?? 0,
      externalSkillDirs: _paths(config['externalSkillsDirs']),
      providers: modelsChanged
          ? providersFromWire(providersWire, catalogWire)
          : null,
      providerPresets: modelsChanged
          ? providerPresetsFromWire(jsonObject(remote['providerPresets'] ?? {}))
          : null,
      modelFamilies: modelsChanged ? familiesFromWire(catalogWire) : null,
      customFamilies: modelsChanged
          ? (remote['customFamilies'] as List? ?? const [])
                .whereType<String>()
                .toList()
          : null,
      catalogRefs: modelsChanged
          ? catalogRefsFromWire(jsonObject(remote['catalogRefs'] ?? {}))
          : null,
      catalogModels: modelsChanged
          ? (remote['catalogModels'] as List? ?? const [])
                .whereType<Map>()
                .map(jsonObject)
                .toList()
          : null,
      catalogMeta: remote['catalogMeta'] is Map
          ? ModelCatalogMeta.fromWire(jsonObject(remote['catalogMeta']))
          : null,
      systemPrompt:
          prompts['SYSTEM.md'] as String? ??
          prompts['System.md'] as String? ??
          '',
      systemRules: prompts['AGENTS.md'] as String? ?? '',
      wsEnabled: websocket['enabled'] == true,
      wsPort: (websocket['port'] as num?)?.toInt() ?? 7878,
      wsMode: websocket['mode'] == 'lan'
          ? WebsocketMode.lan
          : WebsocketMode.local,
      autostartEnabled: daemon['autostart'] == true,
      powerPolicyEnabled: powerPolicy['enabled'] == true,
      powerPolicySupported: powerPolicy['supported'] == true,
    );
  }

  List<String> _paths(Object? raw) => raw is List
      ? [
          for (final item in raw)
            if (item is String)
              item
            else if (item is Map && item['path'] is String)
              item['path'] as String,
        ]
      : const [];

  List<String> get modelChoices => [
    for (final model in availableModels)
      if (model['id'] is String) model['id'] as String,
  ];

  List<String> reasoningChoices(String modelId) {
    final raw = availableModels
        .where((m) => m['id'] == modelId)
        .firstOrNull?['reasoning'];
    if (raw is! List) return const [];
    return [
      for (final effort in raw)
        if (effort is Map && effort['id'] != null) effort['id'].toString(),
    ];
  }

  // ── Local GUI preferences ──────────────────────────────────────────────────

  Future<void> save(SettingsSnapshot next) async {
    try {
      await ref.read(settingsRepositoryProvider).updateUiSettings({
        'uiFontSize': next.uiFontSize,
        'chatFontSize': next.chatFontSize,
        'inputPredictionEnabled': next.inputPredictionEnabled,
        'inputPredictionModel': next.inputPredictionModel,
        'inputPredictionReasoning': next.inputPredictionReasoning,
      });
      if (ref.mounted && state.asData != null) {
        state = AsyncData(
          state.asData!.value.copyWith(
            uiFontSize: next.uiFontSize,
            chatFontSize: next.chatFontSize,
            inputPredictionEnabled: next.inputPredictionEnabled,
            inputPredictionModel: next.inputPredictionModel,
            inputPredictionReasoning: next.inputPredictionReasoning,
          ),
        );
      }
    } catch (error) {
      _remote.fail(error);
    }
  }

  Future<void> _saveLocal(
    SettingsSnapshot? Function(SettingsSnapshot current) update,
  ) {
    final result = _saveTail.then((_) async {
      final current = state.asData?.value;
      if (current == null) return;
      final next = update(current);
      if (next != null) await save(next);
    });
    _saveTail = result.then((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> setUiFontSize(int value) => _saveLocal(
    (s) => s.copyWith(
      uiFontSize: value.clamp(
        SettingsSnapshot.minFontSize,
        SettingsSnapshot.maxFontSize,
      ),
    ),
  );

  Future<void> setChatFontSize(int value) => _saveLocal(
    (s) => s.copyWith(
      chatFontSize: value.clamp(
        SettingsSnapshot.minFontSize,
        SettingsSnapshot.maxFontSize,
      ),
    ),
  );

  Future<void> resetFontSizes() => _saveLocal(
    (s) => s.copyWith(
      uiFontSize: SettingsSnapshot.defaultUiFontSize,
      chatFontSize: SettingsSnapshot.defaultChatFontSize,
    ),
  );

  Future<void> setInputPredictionEnabled(bool value) => _saveLocal(
    (s) => s.inputPredictionEnabled == value
        ? null
        : s.copyWith(inputPredictionEnabled: value),
  );

  Future<void> setInputPredictionModelAndReasoning(
    String model,
    String reasoning,
  ) => _saveLocal(
    (s) =>
        s.inputPredictionModel == model &&
            s.inputPredictionReasoning == reasoning
        ? null
        : s.copyWith(
            inputPredictionModel: model,
            inputPredictionReasoning: reasoning,
          ),
  );

  Future<void> setInputPredictionMode(String mode) => _saveLocal(
    (s) => s.copyWith(
      inputPredictionEnabled: mode != 'none',
      inputPredictionModel: mode == 'model' ? s.inputPredictionModel : '',
      inputPredictionReasoning: mode == 'model'
          ? s.inputPredictionReasoning
          : '',
    ),
  );

  // ── Remote daemon commands ─────────────────────────────────────────────────

  Future<bool> _write(String method, Map<String, Object?> params) =>
      _remote.command(method, params);

  /// 偏好类设置乐观更新：先立即更新 UI，写入失败且期间没有更新的乐观编辑时自动回滚。
  Future<bool> _writeOptimistic(
    String method,
    Map<String, Object?> params,
    SettingsSnapshot Function(SettingsSnapshot current) apply,
  ) async {
    final previous = state.asData?.value;
    if (previous == null) return _write(method, params);
    final epoch = ++_optimisticEpoch;
    state = AsyncData(apply(previous));
    final ok = await _write(method, params);
    if (!ok && ref.mounted && _optimisticEpoch == epoch) {
      state = AsyncData(previous);
    }
    return ok;
  }

  Future<bool> _reject(String message) async {
    _remote.fail(UnsupportedError(DwoL10n.translate(message)));
    return false;
  }

  Future<bool> setPolicyMode(SettingsPolicyMode mode) => _writeOptimistic(
    'config.set',
    {'policyMode': mode.id},
    (s) => s.copyWith(policyMode: mode),
  );

  Future<bool> _configModels({
    String? model,
    String? reasoning,
    bool? titleGenerationEnabled,
    String? titleModel,
    String? titleReasoning,
  }) async {
    if (state.asData?.value == null) return false;
    final models = <String, Object?>{
      if (model != null || reasoning != null)
        'default': <String, Object?>{
          'model': ?model,
          if (reasoning != null)
            'reasoning': reasoning.isEmpty ? null : reasoning,
        },
      'titleGenerationEnabled': ?titleGenerationEnabled,
      if (titleModel != null)
        'title': titleModel.isEmpty
            ? null
            : <String, Object?>{
                'model': titleModel,
                if (titleReasoning != null && titleReasoning.isNotEmpty)
                  'reasoning': titleReasoning,
              },
    };
    return _writeOptimistic(
      'config.set',
      {'models': models},
      (s) => s.copyWith(
        defaultModel: model ?? s.defaultModel,
        defaultReasoning: reasoning ?? s.defaultReasoning,
        titleGenerationEnabled:
            titleGenerationEnabled ?? s.titleGenerationEnabled,
        titleModel: titleModel ?? s.titleModel,
        titleReasoning: titleModel == ''
            ? ''
            : (titleReasoning ?? s.titleReasoning),
      ),
    );
  }

  Future<bool> setDefaultModelAndReasoning(String model, String reasoning) =>
      _configModels(model: model, reasoning: reasoning);

  Future<bool> setTitleMode(String mode) => _configModels(
    titleGenerationEnabled: mode != 'none',
    titleModel: mode == 'model' ? null : '',
  );

  Future<bool> setTitleModelAndReasoning(String model, String reasoning) =>
      _configModels(
        titleGenerationEnabled: true,
        titleModel: model,
        titleReasoning: reasoning,
      );

  Future<bool> setSubagentModelAndReasoning(String model, String reasoning) =>
      _writeOptimistic(
        'config.set',
        {
          'models': {
            'subagent': model.isEmpty
                ? null
                : <String, Object?>{
                    'model': model,
                    if (reasoning.isNotEmpty) 'reasoning': reasoning,
                  },
          },
        },
        (s) => s.copyWith(
          subagentModel: model,
          subagentReasoning: model.isEmpty ? '' : reasoning,
        ),
      );

  Future<bool> _configContext({double? ratio, bool? backgroundCompaction}) {
    if (state.asData?.value == null) return Future.value(false);
    return _writeOptimistic(
      'config.set',
      {
        'context': {
          'compactionTriggerRatio': ?ratio,
          'backgroundCompaction': ?backgroundCompaction,
        },
      },
      (s) => s.copyWith(
        compressRatio: ratio ?? s.compressRatio,
        backgroundCompaction: backgroundCompaction ?? s.backgroundCompaction,
      ),
    );
  }

  Future<bool> setCompressRatio(String raw) {
    var value = double.tryParse(raw.trim().replaceAll('%', ''));
    if (value != null && value > 1) value /= 100;
    if (value == null || value <= 0 || value > 1) {
      return _reject('压缩触发比例必须大于 0 且不超过 1');
    }
    return _configContext(ratio: value);
  }

  Future<bool> setBackgroundCompaction(bool enabled) =>
      _configContext(backgroundCompaction: enabled);

  Future<bool> setCompressRatioPercent(int percent) =>
      percent < 1 || percent > 100
      ? _reject('压缩触发比例必须大于 0 且不超过 1')
      : _configContext(ratio: percent / 100);

  Future<bool> setSystemPrompt(String text) =>
      _write('prompt.set', {'name': 'SYSTEM.md', 'content': text});
  Future<bool> setSystemRules(String text) =>
      _write('prompt.set', {'name': 'AGENTS.md', 'content': text});

  Future<bool> setWsEnabled(bool enabled) =>
      _write('websocket.set', {'enabled': enabled});
  Future<bool> resetWsToken() => _write('websocket.token.reset', {});
  Future<bool> setWsMode(WebsocketMode mode) =>
      _write('websocket.set', {'mode': mode.name});

  Future<bool> setWsPort(String raw) {
    final port = int.tryParse(raw.trim());
    return port == null || port < 1 || port > 65535
        ? _reject('端口必须是 1 到 65535 的整数')
        : _write('websocket.set', {'port': port});
  }

  Future<bool> setAutostart(bool enabled) => _writeOptimistic(
    'daemon.set',
    {'autostart': enabled},
    (s) => s.copyWith(autostartEnabled: enabled),
  );

  Future<bool> setPowerPolicy(bool enabled) => _writeOptimistic(
    'daemon.set',
    {'powerPolicy': enabled},
    (s) => s.copyWith(powerPolicyEnabled: enabled),
  );

  Future<bool> shutdownDaemon() => _write('daemon.stop', {});

  Future<bool> _writeLogging({String? level, int? retentionDays}) {
    if (state.asData?.value == null) return Future.value(false);
    return _writeOptimistic(
      'config.set',
      {
        'logging': {'level': ?level, 'retentionDays': ?retentionDays},
      },
      (s) => s.copyWith(
        logLevel: level ?? s.logLevel,
        logRetentionDays: retentionDays ?? s.logRetentionDays,
      ),
    );
  }

  Future<bool> setLogLevel(String value) => _writeLogging(level: value);
  Future<bool> setLogRetentionDays(int value) =>
      _writeLogging(retentionDays: value.clamp(1, 365));

  // ── Providers & model families ─────────────────────────────────────────────

  Future<bool> _saveProvider(
    String method,
    String id,
    Map<String, Object?> provider, {
    String? defaultModel,
    String? defaultReasoning,
  }) => _write(method, {
    'id': id,
    for (final entry in provider.entries)
      if (entry.key != 'apiKeyConfigured' && entry.key != 'active')
        entry.key: entry.value,
    if (defaultModel != null && defaultModel.isNotEmpty)
      'default': defaultModel,
    if (defaultReasoning != null && defaultReasoning.isNotEmpty)
      'defaultReasoning': defaultReasoning,
  });

  Future<bool> addProvider(
    String id,
    Map<String, Object?> provider, {
    String? defaultModel,
    String? defaultReasoning,
  }) => _saveProvider(
    'provider.add',
    id,
    provider,
    defaultModel: defaultModel,
    defaultReasoning: defaultReasoning,
  );

  Future<bool> setProvider(
    String id,
    Map<String, Object?> provider, {
    String? defaultModel,
    String? defaultReasoning,
  }) => _saveProvider(
    'provider.set',
    id,
    provider,
    defaultModel: defaultModel,
    defaultReasoning: defaultReasoning,
  );

  Future<bool> upsertProvider(
    String id,
    Map<String, Object?> provider, {
    String? defaultModel,
    String? defaultReasoning,
  }) => _saveProvider(
    providersWire.containsKey(id) ? 'provider.set' : 'provider.add',
    id,
    provider,
    defaultModel: defaultModel,
    defaultReasoning: defaultReasoning,
  );

  Future<bool> deleteProvider(String id) =>
      _write('provider.del', {'id': id});

  Future<Map<String, Object?>> discoverProviderModels({
    String? provider,
    String? baseUrl,
    String? apiKey,
    String? apiKeyEnv,
    Map<String, String>? headers,
  }) async {
    final params = <String, Object?>{
      if (provider != null && provider.trim().isNotEmpty)
        'id': provider.trim(),
      if (baseUrl != null && baseUrl.trim().isNotEmpty)
        'baseUrl': baseUrl.trim(),
      if (apiKey != null && apiKey.trim().isNotEmpty) 'apiKey': apiKey.trim(),
      if (apiKeyEnv != null && apiKeyEnv.trim().isNotEmpty)
        'apiKeyEnv': apiKeyEnv.trim(),
      if (headers != null && headers.isNotEmpty) 'headers': headers,
    };
    if (discoverModelsFixture != null) return discoverModelsFixture!(params);
    if (ref.read(daemonConnectionProvider) == null) {
      throw StateError(DwoL10n.translate('尚未连接 daemon'));
    }
    return jsonObject(
      await ref
          .read(daemonRepositoryProvider)
          .value('provider.add.autofill', params)
          .timeout(const Duration(seconds: 20)),
    );
  }

  Future<Map<String, Object?>> updateModelCatalog({
    String? url,
    bool force = false,
  }) async {
    if (ref.read(daemonConnectionProvider) == null) {
      throw StateError(DwoL10n.translate('尚未连接 daemon'));
    }
    final result = jsonObject(
      await ref
          .read(daemonRepositoryProvider)
          .value('model.catalog.sync', {
            if (url != null && url.trim().isNotEmpty) 'url': url.trim(),
            if (force) 'force': true,
          })
          .timeout(const Duration(seconds: 90)),
    );
    final catalogRaw = result['catalog'];
    if (ref.mounted && state.asData != null && catalogRaw is Map) {
      state = AsyncData(
        state.asData!.value.copyWith(
          catalogMeta: ModelCatalogMeta.fromWire(jsonObject(catalogRaw)),
        ),
      );
    }
    return result;
  }

  Future<List<CatalogFamilySummary>> browseCatalogFamilies({
    String query = '',
  }) async {
    if (ref.read(daemonConnectionProvider) == null) return const [];
    final trimmed = query.trim();
    final result = jsonObject(
      await ref
          .read(daemonRepositoryProvider)
          .value('model.family.list.all', {
            if (trimmed.isNotEmpty) 'query': trimmed,
          })
          .timeout(const Duration(seconds: 20)),
    );
    return [
      for (final item in (result['families'] as List? ?? const []))
        if (item is Map) CatalogFamilySummary.fromWire(jsonObject(item)),
    ];
  }

  Future<LoadedCatalogFamily?> loadCatalogFamily(String familyId) async {
    if (ref.read(daemonConnectionProvider) == null) return null;
    final result = jsonObject(
      await ref
          .read(daemonRepositoryProvider)
          .value('model.family.get', {'family': familyId})
          .timeout(const Duration(seconds: 20)),
    );
    final spec = jsonObject(result['spec'] ?? {});
    if (spec.isEmpty) return null;
    final modelsMap = jsonObject(spec['models'] ?? {});
    final customIds = {
      for (final id in (result['customModels'] as List? ?? const []))
        if (id is String) id,
    };
    return LoadedCatalogFamily(
      entry: ModelFamilyEntry(
        label: familyId,
        name: spec['displayName'] as String?,
        modelCount: modelsMap.length,
        models: [
          for (final m in modelsMap.entries)
            modelFromWire(
              m.key,
              jsonObject(m.value),
              profileFallback: '$familyId/${m.key}',
            ),
        ],
        customModelIds: customIds,
      ),
      rawSpec: spec,
      source: result['source']?.toString() ?? 'catalog',
      modified: result['modified'] == true,
      resettable: result['resettable'] == true,
    );
  }

  Future<bool> addFamily(String family, Map<String, Object?> spec) =>
      _write('model.family.add', {'family': family, 'spec': spec});

  Future<bool> setFamily(
    String family,
    Map<String, Object?> spec, {
    bool replaceModels = false,
  }) => _write('model.family.set', {
    'family': family,
    'spec': spec,
    if (replaceModels) 'replaceModels': true,
  });

  Future<bool> upsertFamily(
    String family,
    Map<String, Object?> spec, {
    bool replaceModels = false,
  }) => jsonObject(catalogWire['families'] ?? {}).containsKey(family)
      ? setFamily(family, spec, replaceModels: replaceModels)
      : addFamily(family, spec);

  Future<bool> deleteFamily(String family) =>
      _write('model.family.del', {'family': family});
}

final settingsControllerProvider =
    AsyncNotifierProvider<SettingsController, SettingsSnapshot>(
      SettingsController.new,
    );
