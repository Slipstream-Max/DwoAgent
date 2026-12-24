import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dwo_desktop/daemon/daemon_repository.dart';
import 'package:dwo_desktop/features/settings/model/settings_wire.dart';

import 'package:dwo_desktop/features/channels/model/channel_models.dart';
import 'package:dwo_desktop/features/channels/state/channels_controller.dart';
import 'package:dwo_desktop/features/settings/model/model_catalog.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/state/management_state.dart';
import 'package:dwo_desktop/features/settings/state/settings_controller.dart';
import 'package:dwo_desktop/features/settings/state/websocket_tokens.dart';
import 'package:dwo_desktop/features/tasks/state/tasks_controller.dart';
import 'package:dwo_desktop/features/tools/model/hooks_models.dart';
import 'package:dwo_desktop/features/tools/state/hooks_controller.dart';
import 'package:dwo_desktop/features/tools/state/tools_controller.dart';

import 'shell_fixtures.dart';
export 'management_mock_data.dart';
import 'management_mock_data.dart';

/// Explicit management-page fixtures. Production providers remain empty while
/// disconnected; these overrides are opt-in in each UI test.
final List<Override> managementFixtureOverrides = managementFixtures();

/// 同 [managementFixtureOverrides]，[settings] 可以换掉 settings 那台控制器
/// （riverpod 不许同一个 provider 被覆盖两次，要换得整份重排）。
List<Override> managementFixtures({
  SettingsController Function()? settings,
  ChannelsState? channels,
  ToolsState? tools,
  HooksState? hooks,
}) => [
  settingsControllerProvider.overrideWith(settings ?? _settingsFixture),
  tasksControllerProvider.overrideWith(
    () => TasksController(fixture: managementTasksFixture),
  ),
  channelsControllerProvider.overrideWith(
    () => ChannelsController(fixture: channels ?? managementChannelsFixture),
  ),
  toolsControllerProvider.overrideWith(
    () => ToolsController(fixture: tools ?? managementToolsFixture),
  ),
  hooksControllerProvider.overrideWith(
    () => HooksController(fixture: hooks ?? const HooksState()),
  ),
  websocketTokenProvider.overrideWith(
    (ref) async => 'connection-token-fixture',
  ),
  managementFixtureProvider.overrideWith(
    (ref) => ManagementFixture(
      methods: managementCommandFixture.methods,
      execute: (method, params) async {
        final ok = await managementCommandFixture.execute(method, params);
        final settings = ref.read(settingsControllerProvider.notifier);
        if (ok && settings is FixtureSettingsController) {
          settings.confirm(method, params);
        }
        return ok;
      },
    ),
  ),
];

SettingsController _settingsFixture() => FixtureSettingsController(
  fixture: managementSettingsFixture,
  providersWireFixture: managementProvidersWire(),
  catalogWireFixture: managementCatalogWire(),
);

/// Use this with [shellFixtureOverrides] for the complete management-page UI.
final List<Override> managementGuiFixtureOverrides = managementGuiFixtures();

List<Override> managementGuiFixtures({
  SettingsController Function()? settings,
  ChannelsState? channels,
  ToolsState? tools,
  HooksState? hooks,
}) => [
  ...shellFixtureOverrides,
  ...managementFixtures(
    settings: settings,
    channels: channels,
    tools: tools,
    hooks: hooks,
  ),
];

final managementSettingsFixture = SettingsSnapshot(
  providers: [
    for (final provider in catalogProviders)
      if (provider.id == 'deepseek')
        ProviderEntry(
          id: provider.id,
          label: provider.label,
          baseUrl: provider.baseUrl,
          modelCount: provider.modelCount,
          apiKey: provider.apiKey,
          envVar: provider.envVar,
          hostedTools: const ['deepseek_web_search', 'deepseek_read_url'],
          imageFileUrl: 'https://api.deepseek.com/files',
          models: provider.models,
          enabled: true,
        ),
  ],
  customFamilies: managementCustomFamilies,
  providerPresets: {
    for (final provider in catalogProviders)
      provider.id: ProviderPreset(
        id: provider.id,
        label: provider.label,
        baseUrl: provider.baseUrl,
        apiKeyEnv: provider.envVar,
        hostedTools: provider.id == 'deepseek'
            ? const ['deepseek_web_search', 'deepseek_read_url']
            : const [],
        imageFileUrl: provider.id == 'deepseek'
            ? 'https://api.deepseek.com/files'
            : null,
        models: [for (final model in provider.models) model.profile],
      ),
  },
);

/// Only DeepSeek is customized in the default management-page fixture.
final managementCustomFamilies = ['deepseek'];

/// `provider.list.all` 的线形状（从 [catalogProviders] 翻出来）。
Map<String, Object?> managementProvidersWire() => {
  for (final provider in catalogProviders)
    if (provider.id == 'deepseek')
      provider.id: {
        'baseUrl': provider.baseUrl,
        if (provider.apiKey.isEmpty) 'apiKeyEnv': provider.envVar,
        'apiKeyConfigured': provider.apiKey.isNotEmpty,
        'enabled': true,
        'hostedTools': const ['deepseek_web_search', 'deepseek_read_url'],
        'imageFileUrl': 'https://api.deepseek.com/files',
        'models': {
          for (final model in provider.models)
            model.requestId: {
              'modelId': model.requestId,
              'profile': model.profile,
              if (model.requestId == 'deepseek-v4-pro')
                'hostedTools': const <String>[],
              ..._modelSpecWire(model),
            },
        },
      },
};

/// `model.family.list.active` 的线形状（从 [catalogFamilies] 翻出来）：fixture 快照
/// 不走 wire，但「编辑 → 保存」这类回写路径要读它，得先喂上。
Map<String, Object?> managementCatalogWire() => {
  'customFamilies': managementCustomFamilies,
  'customModels': const <String, Object?>{},
  'families': {
    for (final family in catalogFamilies)
      family.label: {
        'models': {
          for (final model in family.models)
            model.requestId: _modelSpecWire(model),
        },
      },
  },
};

Map<String, Object?> _modelSpecWire(ModelEntry model) => {
  'contextWindowTokens': _tokens(model.context),
  'maxOutputTokens': _tokens(model.maxOutput),
  if (model.image || model.audio || model.video)
    'capabilities': {
      if (model.image) 'image': true,
      if (model.audio) 'audio': true,
      if (model.video) 'video': true,
    },
  if (model.efforts.isNotEmpty || model.reasoningSummary != null)
    'reasoning': {
      if (model.efforts.isNotEmpty) 'efforts': model.efforts,
      if (model.efforts.isNotEmpty) 'default': model.defaultEffort,
      if (model.reasoningSummary != null) 'summary': model.reasoningSummary,
    },
};

int _tokens(String value) => int.tryParse(value.split(' ').first) ?? 0;

final managementTasksFixture = TasksState(
  jobs: taskJobsMock,
  runs: [
    for (final run in taskRunsMock)
      run.copyWith(
        projectId: taskJobsMock
            .singleWhere((job) => job.name == run.job)
            .projectId,
      ),
  ],
  projects: taskProjects,
  modelCatalog: taskModelCatalog,
  sessions: taskSessionsMock,
);

const managementChannelsFixture = ChannelsState(entries: channelsMock);

Map<String, Object?> confirmedChannelBind(
  ChannelKind kind, {
  bool enabled = true,
  List<ChannelAccount>? accounts,
}) => {
  'status': 'confirmed',
  'channel': {
    'name': kind.id,
    'enabled': enabled,
    'connected': true,
    'accounts': [
      for (final account
          in accounts ??
              [
                ChannelAccount(
                  id: '00000000-0000-4000-8000-000000000001',
                  userId: channelsMockBoundUser[kind]!,
                  enabled: enabled,
                ),
              ])
        {
          'id': account.id,
          'user_id': account.userId,
          'display_name': account.displayName,
          'selected_session_id': account.selectedSessionId,
          'enabled': account.enabled,
          'notify': account.notify,
        },
    ],
  },
};

final managementToolsFixture = ToolsState(
  skills: toolsSkills,
  query: '',
  selectedName: null,
);

/// A command recorder for tests which exercise a real controller RPC boundary.
/// It deliberately does not mutate management state: tests must either provide
/// a controller fixture for in-memory behavior or assert the exact command.
final managementCommandCalls = <ManagementCommandCall>[];

final managementCommandFixture = ManagementFixture(
  methods: {
    'config.set',
    'provider.add',
    'provider.set',
    'provider.del',
    'model.family.list.all',
    'model.family.get',
    'model.family.add',
    'model.family.set',
    'model.family.del',
    'model.catalog.sync',
    'prompt.set',
    'websocket.set',
    'websocket.token.reset',
    'daemon.set',
    'daemon.stop',
    'schedule.add',
    'schedule.set',
    'schedule.del',
    'schedule.run',
    'channel.get',
    'channel.set',
    'channel.bind.begin',
    'channel.bind.poll',
    'channel.bind.cancel',
    'channel.account.set',
    'channel.account.del',
    'channel.send',
    'skill.add',
    'skill.set',
    'skill.del',
    'skill.ref.add',
    'skill.ref.del',
    'hook.list',
    'hook.set',
    'hook.trust',
    'hook.open',
  },
  execute: _recordManagementCommand,
);

class ManagementCommandCall {
  const ManagementCommandCall(this.method, this.params);
  final String method;
  final Map<String, Object?> params;
}

Future<bool> _recordManagementCommand(
  String method,
  Map<String, Object?> params,
) async {
  managementCommandCalls.add(ManagementCommandCall(method, params));
  return true;
}

void resetManagementCommandCalls() => managementCommandCalls.clear();

/// Rendering fixtures confirm writes in memory; production receives daemon patches.
class FixtureSettingsController extends SettingsController {
  FixtureSettingsController({
    super.fixture,
    super.providersWireFixture,
    super.catalogWireFixture,
    super.availableModelsFixture,
    super.discoverModelsFixture,
  });

  void confirm(String method, Map<String, Object?> params) {
    var current = state.asData?.value;
    if (current == null) return;
    switch (method) {
      case 'config.set':
        if (params['policyMode'] != null) {
          current = current.copyWith(
            policyMode: SettingsPolicyMode.parse(params['policyMode']),
          );
        }
        if (params['logging'] is Map) {
          final logging = jsonObject(params['logging']);
          current = current.copyWith(
            logLevel: logging['level'] as String?,
            logRetentionDays: (logging['retentionDays'] as num?)?.toInt(),
          );
        }
        if (params['context'] is Map) {
          final ctx = jsonObject(params['context']);
          current = current.copyWith(
            compressRatio: (ctx['compactionTriggerRatio'] as num?)?.toDouble(),
            backgroundCompaction: ctx['backgroundCompaction'] as bool?,
            backgroundCompactionLeadTokens:
                (ctx['backgroundCompactionLeadTokens'] as num?)?.toInt(),
          );
        }
        if (params['models'] is Map) {
          final models = jsonObject(params['models']);
          if (models['default'] is Map) {
            final def = jsonObject(models['default']);
            current = current.copyWith(
              defaultModel: def['model'] as String?,
              defaultReasoning: def.containsKey('reasoning')
                  ? def['reasoning'] as String? ?? ''
                  : null,
            );
          }
          if (models.containsKey('subagent')) {
            final sub = models['subagent'] is Map
                ? jsonObject(models['subagent'])
                : null;
            current = current.copyWith(
              subagentModel: sub?['model'] as String? ?? '',
              subagentReasoning: sub?['reasoning'] as String? ?? '',
            );
          }
          if (models.containsKey('titleGenerationEnabled')) {
            current = current.copyWith(
              titleGenerationEnabled: models['titleGenerationEnabled'] as bool?,
            );
          }
          if (models.containsKey('title')) {
            final title = models['title'] is Map
                ? jsonObject(models['title'])
                : null;
            current = current.copyWith(
              titleModel: title?['model'] as String? ?? '',
              titleReasoning: title?['reasoning'] as String? ?? '',
            );
          }
          if (models.containsKey('summary')) {
            final summary = models['summary'] is Map
                ? jsonObject(models['summary'])
                : null;
            current = current.copyWith(
              summaryModel: summary?['model'] as String? ?? '',
              summaryReasoning: summary?['reasoning'] as String? ?? '',
            );
          }
        }
        if (params['externalSkillsDirs'] is List) {
          current = current.copyWith(
            externalSkillDirs: (params['externalSkillsDirs'] as List)
                .whereType<String>()
                .toList(),
          );
        }
      case 'prompt.set':
        final name = params['name'] as String? ?? 'SYSTEM.md';
        if (name == 'AGENTS.md') {
          current = current.copyWith(systemRules: params['content'] as String?);
        } else {
          current = current.copyWith(
            systemPrompt: params['content'] as String?,
          );
        }
      case 'provider.add':
      case 'provider.set':
        final id = params['id'] as String;
        final previous = jsonObject(providersWire[id] ?? {});
        final provider = <String, Object?>{
          if (method == 'provider.set') ...previous,
          for (final entry in params.entries)
            if (!const {
              'id',
              'default',
              'defaultReasoning',
              'subagent',
            }.contains(entry.key))
              entry.key: entry.value,
        };
        final configured = params.containsKey('apiKey')
            ? params['apiKey'] is String &&
                  (params['apiKey'] as String).isNotEmpty
            : provider['apiKeyEnv'] == null &&
                  previous['apiKeyConfigured'] == true;
        provider.remove('apiKey');
        provider['apiKeyConfigured'] = configured;
        provider['enabled'] = params.containsKey('enabled')
            ? params['enabled'] == true
            : (previous['enabled'] is bool
                  ? previous['enabled'] == true
                  : true);
        providersWire = {...providersWire, id: provider};
        final explicitDefault = params['default'] as String?;
        if (explicitDefault != null && explicitDefault.isNotEmpty) {
          current = current.copyWith(defaultModel: explicitDefault);
        }
      case 'model.family.add':
      case 'model.family.set':
        final family = params['family'] as String;
        catalogWire = {
          ...catalogWire,
          'families': {
            ...jsonObject(catalogWire['families'] ?? {}),
            family: params['spec'],
          },
        };
        current = current.copyWith(
          customFamilies: {...current.customFamilies, family}.toList(),
        );
      case 'provider.del':
        providersWire = {...providersWire}..remove(params['id']);
      case 'model.family.del':
        final families = {...jsonObject(catalogWire['families'] ?? {})};
        final family = params['family'] as String;
        if (_isCatalogFamily(family)) {
          families[family] = jsonObject(
            managementCatalogWire()['families'],
          )[family];
        } else {
          families.remove(family);
        }
        catalogWire = {...catalogWire, 'families': families};
        final custom = {...current.customFamilies};
        custom.remove(family);
        current = current.copyWith(customFamilies: custom.toList());
      case 'websocket.set':
        current = current.copyWith(
          wsEnabled: params['enabled'] as bool? ?? current.wsEnabled,
          wsPort: (params['port'] as num?)?.toInt() ?? current.wsPort,
          wsMode: params['mode'] == null
              ? current.wsMode
              : WebsocketMode.values.byName(params['mode'] as String),
        );
      case 'daemon.set':
        if (params.containsKey('autostart')) {
          current = current.copyWith(
            autostartEnabled: params['autostart'] == true,
          );
        }
        if (params.containsKey('powerPolicy')) {
          current = current.copyWith(
            powerPolicyEnabled: params['powerPolicy'] == true,
          );
        }
    }
    state = AsyncData(
      current.copyWith(
        providers: providersFromWire(providersWire, catalogWire),
        modelFamilies: familiesFromWire(catalogWire),
      ),
    );
  }

  bool _isCatalogFamily(String id) =>
      catalogFamilies.any((family) => family.label == id);

  @override
  Future<List<CatalogFamilySummary>> browseCatalogFamilies({
    String query = '',
  }) async {
    final snap = state.asData?.value;
    if (snap == null) return const [];
    final customSet = snap.customFamilies.toSet();
    final needle = query.trim().toLowerCase();
    final items = <CatalogFamilySummary>[];
    for (final family in snap.modelFamilies) {
      final matched = <String>[];
      var hit =
          needle.isEmpty ||
          family.label.toLowerCase().contains(needle) ||
          family.displayName.toLowerCase().contains(needle);
      var maxCtx = 0;
      for (final m in family.models) {
        final ctx = _parseCompactTokens(m.context);
        if (ctx > maxCtx) maxCtx = ctx;
        if (needle.isNotEmpty &&
            (m.requestId.toLowerCase().contains(needle) ||
                m.label.toLowerCase().contains(needle))) {
          hit = true;
          if (matched.length < 4 && !matched.contains(m.label)) {
            matched.add(m.label);
          }
        }
      }
      if (!hit) continue;
      final inCatalog = _isCatalogFamily(family.label);
      items.add(
        CatalogFamilySummary(
          family: family.label,
          displayName: family.displayName,
          modelCount: family.modelCount,
          maxContextWindowTokens: maxCtx,
          source: inCatalog ? 'catalog' : 'custom',
          modified: customSet.contains(family.label),
          matchedModels: matched,
        ),
      );
    }
    items.sort((a, b) {
      int rank(CatalogFamilySummary e) =>
          e.source == 'custom' ? 0 : (e.modified ? 1 : 2);
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : a.family.compareTo(b.family);
    });
    return items;
  }

  @override
  Future<LoadedCatalogFamily?> loadCatalogFamily(String familyId) async {
    final snap = state.asData?.value;
    final local = snap?.modelFamilies
        .where((f) => f.label == familyId)
        .firstOrNull;
    if (local == null) return null;
    final inCatalog = _isCatalogFamily(familyId);
    return LoadedCatalogFamily(
      entry: local,
      rawSpec: jsonObject(
        jsonObject(catalogWire['families'] ?? {})[familyId] ?? {},
      ),
      source: inCatalog ? 'catalog' : 'custom',
      modified: snap?.customFamilies.contains(familyId) ?? false,
      resettable: inCatalog,
    );
  }
}

int _parseCompactTokens(String raw) {
  final text = raw.trim().toLowerCase().replaceAll(',', '');
  final m = RegExp(r'^(\d+(?:\.\d+)?)\s*([km])?$').firstMatch(text);
  if (m == null) return 0;
  final base = double.tryParse(m.group(1)!) ?? 0;
  return switch (m.group(2)) {
    'm' => (base * 1000000).round(),
    'k' => (base * 1000).round(),
    _ => base.round(),
  };
}
