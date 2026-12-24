import 'package:dwo_desktop/design/components/dwo_button.dart';
import 'package:dwo_desktop/design/components/dwo_dialog.dart';
import 'package:dwo_desktop/design/components/dwo_popup.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/model/settings_wire.dart';
import 'package:dwo_desktop/features/settings/page/provider_detail_page.dart';
import 'package:dwo_desktop/features/settings/state/management_state.dart';
import 'package:dwo_desktop/features/settings/state/settings_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/management_fixtures.dart';

Map<String, Object?> _discoverCatalogWire() => {
  'families': {
    'deepseek': {
      'models': {
        'deepseek-v4-pro': {
          'modelName': 'DeepSeek V4 Pro',
          'contextWindowTokens': 1000000,
          'maxOutputTokens': 384000,
          'reasoning': {
            'efforts': ['low', 'high', 'max'],
            'default': 'high',
          },
          'capabilities': {'image': true},
        },
        'deepseek-flash': {
          'modelName': 'DeepSeek Flash',
          'contextWindowTokens': 1000000,
          'maxOutputTokens': 384000,
          'reasoning': {
            'efforts': ['low', 'high', 'max'],
            'default': 'high',
          },
          'capabilities': {'image': true},
        },
      },
    },
    'anthropic': {
      'models': {
        'claude-opus-4-8': {
          'modelName': 'Claude Opus 4.8',
          'contextWindowTokens': 1000000,
          'maxOutputTokens': 128000,
          'reasoning': {
            'efforts': ['low', 'medium', 'high', 'xhigh', 'max'],
            'default': 'high',
          },
          'capabilities': {'image': true},
        },
      },
    },
  },
};

void main() {
  setUpAll(loadDwoFonts);

  Future<ProviderContainer> openProviderDialog(
    WidgetTester tester, {
    required Map<String, Object?> providersWire,
    ProviderEntry? entry,
    ProviderPreset? preset,
    ProviderPreset? builtinPreset,
    Future<Map<String, Object?>> Function(Map<String, Object?>)?
    discoverModelsFixture,
  }) async {
    resetManagementCommandCalls();
    final catalogWire = _discoverCatalogWire();
    final snapshot = SettingsSnapshot(
      modelFamilies: familiesFromWire(catalogWire),
      providers: providersFromWire(providersWire, catalogWire),
    );
    final overrides = managementGuiFixtures(
      settings: () => FixtureSettingsController(
        fixture: snapshot,
        catalogWireFixture: catalogWire,
        providersWireFixture: providersWire,
        discoverModelsFixture: discoverModelsFixture,
      ),
    );
    overrides.removeWhere(
      (override) => override.origin == managementFixtureProvider,
    );
    overrides.add(
      managementFixtureProvider.overrideWith(
        (ref) => ManagementFixture(
          methods: {
            ...managementCommandFixture.methods,
            'provider.add.autofill',
          },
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
    );

    final container = ProviderContainer(overrides: overrides);
    addTearDown(container.dispose);
    await container.read(settingsControllerProvider.future);
    tester.view.physicalSize = const Size(1280, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: Builder(
            builder: (context) => Scaffold(
              body: DwoButton(
                label: '打开',
                onPressed: () => showDwoDialog<void>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) => ModelCatalogDialog.provider(
                    entry: entry ?? snapshot.providers.firstOrNull,
                    preset: preset,
                    builtinPreset: builtinPreset,
                    resettable: builtinPreset != null,
                    allowExistingModelRemoval: true,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets(
    'manual model add writes minimal profile bindings while server features stay on provider',
    (tester) async {
      // 1. Custom provider adding deepseek/deepseek-v4-pro -> minimal binding; no server tools inherited.
      await openProviderDialog(
        tester,
        providersWire: {
          'my-gateway': {
            'baseUrl': 'https://gateway.example.com/v1',
            'enabled': true,
            'models': {
              'Existing': {
                'modelId': 'existing',
                'profile': 'anthropic/claude-opus-4-8',
              },
            },
          },
        },
      );
      await tester.tap(find.byKey(const ValueKey('add-provider-model-menu')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(DwoPopupPanel).last,
          matching: find.text('DeepSeek V4 Pro'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      final customParams = managementCommandCalls.last.params;
      expect(customParams['hostedTools'], isEmpty);
      expect(customParams['imageFileUrl'], isNull);
      final customModels = customParams['models'] as Map;
      expect(customModels['DeepSeek V4 Pro'], {
        'modelId': 'deepseek-v4-pro',
        'profile': 'deepseek/deepseek-v4-pro',
      });

      // 2. DeepSeek preset keeps provider-level hostedTools and imageFileUrl while model binding stays clean.
      const officialPreset = ProviderPreset(
        id: 'deepseek',
        label: 'DeepSeek',
        baseUrl: 'https://api.deepseek.com',
        apiKeyEnv: 'DEEPSEEK_API_KEY',
        hostedTools: ['deepseek_web_search', 'deepseek_read_url'],
        imageFileUrl: 'https://api.deepseek.com/files',
        models: ['deepseek/deepseek-v4-pro'],
      );
      await openProviderDialog(
        tester,
        builtinPreset: officialPreset,
        providersWire: {
          'deepseek': {
            'baseUrl': 'https://api.deepseek.com',
            'enabled': true,
            'hostedTools': ['deepseek_web_search', 'deepseek_read_url'],
            'imageFileUrl': 'https://api.deepseek.com/files',
            'models': {
              'DeepSeek V4 Pro': {
                'modelId': 'deepseek-v4-pro',
                'profile': 'deepseek/deepseek-v4-pro',
              },
            },
          },
        },
      );
      await tester.tap(find.byKey(const ValueKey('add-provider-model-menu')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(DwoPopupPanel).last,
          matching: find.text('DeepSeek Flash'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      final officialParams = managementCommandCalls.last.params;
      expect(officialParams['hostedTools'], [
        'deepseek_web_search',
        'deepseek_read_url',
      ]);
      expect(officialParams['imageFileUrl'], 'https://api.deepseek.com/files');
      final officialModels = officialParams['models'] as Map;
      expect(officialModels['DeepSeek Flash'], {
        'modelId': 'deepseek-flash',
        'profile': 'deepseek/deepseek-flash',
      });
    },
  );

  testWidgets(
    'discover dialog filters, rebinds profile, imports fallback and matched models, and saves Option A custom family',
    (tester) async {
      Map<String, Object?>? capturedParams;
      await openProviderDialog(
        tester,
        providersWire: {
          'my-gateway': {
            'baseUrl': 'https://gateway.example.com/v1',
            'enabled': true,
            'models': {
              'Already Added': {
                'modelId': 'anthropic/claude-opus-4-8',
                'profile': 'anthropic/claude-opus-4-8',
              },
            },
          },
        },
        discoverModelsFixture: (params) async {
          capturedParams = params;
          return {
            'endpoint': 'https://gateway.example.com/v1/models',
            'filteredOutCount': 3,
            'models': [
              {
                'id': 'anthropic/claude-opus-4-8',
                'displayName': 'Claude Opus 4.8',
                'alreadyConfigured': true,
                'matchKind': 'normalized',
                'matchedProfile': 'anthropic/claude-opus-4-8',
                'suggestedEntry': {
                  'modelId': 'anthropic/claude-opus-4-8',
                  'profile': 'anthropic/claude-opus-4-8',
                },
              },
              {
                'id': 'ds-v4-pro',
                'displayName': 'DeepSeek V4 Pro',
                'alreadyConfigured': false,
                'matchKind': 'fuzzy',
                'matchedProfile': 'deepseek/deepseek-v4-pro',
                'upstream': {'contextWindowTokens': 256000},
                'suggestedEntry': {
                  'modelId': 'ds-v4-pro',
                  'profile': 'deepseek/deepseek-v4-pro',
                  'contextWindowTokens': 256000,
                  'maxOutputTokens': 32000,
                },
              },
              {
                'id': 'ep-custom-rebound',
                'displayName': 'ep-custom-rebound',
                'alreadyConfigured': false,
                'matchKind': 'unmatched',
                'upstream': {'contextWindowTokens': 200000},
                'suggestedEntry': {
                  'modelId': 'ep-custom-rebound',
                  'contextWindowTokens': 200000,
                  'maxOutputTokens': 32000,
                },
              },
              {
                'id': 'ep-unknown-01',
                'displayName': 'ep-unknown-01',
                'alreadyConfigured': false,
                'matchKind': 'unmatched',
                'suggestedEntry': {
                  'modelId': 'ep-unknown-01',
                  'contextWindowTokens': 128000,
                  'maxOutputTokens': 32000,
                },
              },
            ],
          };
        },
      );

      await tester.tap(find.byKey(const ValueKey('add-provider-model-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('filter-provider-models')));
      await tester.pumpAndSettle();

      expect(capturedParams?['id'], 'my-gateway');
      expect(capturedParams?['baseUrl'], 'https://gateway.example.com/v1');
      // Minimal grouped layout without double-modal stacking or badge noise.
      expect(find.byType(Dialog), findsNothing);
      expect(find.byKey(const ValueKey('discover-back-btn')), findsOneWidget);
      expect(find.text('已识别'), findsOneWidget);
      expect(find.text('未识别'), findsOneWidget);
      expect(find.text('已添加'), findsOneWidget);
      expect(find.textContaining('已过滤 3 个非对话模型'), findsOneWidget);
      expect(find.text('精确匹配'), findsNothing);
      expect(find.text('默认兜底'), findsNothing);
      expect(find.text('无视觉'), findsNothing);
      expect(find.text('不思考'), findsNothing);
      expect(
        find.byKey(const ValueKey('discover-fuzzy-dot-ds-v4-pro')),
        findsOneWidget,
      );

      // Rebind `ep-custom-rebound` to DeepSeek V4 Pro -> auto-checks it, stays
      // in its frozen initial group (below `未识别`), preserves upstream 200k.
      final unmatchedTop = tester.getTopLeft(find.text('未识别')).dy;
      await tester.tap(
        find.byKey(const ValueKey('discover-profile-btn-ep-custom-rebound')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(DwoPopupPanel).last,
          matching: find.text('DeepSeek V4 Pro'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('ep-custom-rebound')).dy,
        greaterThan(unmatchedTop),
      );
      expect(find.text('已选 1 项'), findsOneWidget);

      // Also check `ds-v4-pro` and `ep-unknown-01`.
      await tester.tap(find.byKey(const ValueKey('discover-row-ds-v4-pro')));
      await tester.tap(find.byKey(const ValueKey('discover-row-ep-unknown-01')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('discover-import-btn')));
      await tester.pumpAndSettle();

      // Save the provider: Option A saves `ep-unknown-01` into `my-gateway` family first, then `provider.set`.
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      expect(managementCommandCalls, hasLength(2));
      final familyUpsert = managementCommandCalls.first;
      expect(familyUpsert.method, 'model.family.add');
      expect(familyUpsert.params['family'], 'my-gateway');
      final familyModels =
          (familyUpsert.params['spec'] as Map)['models'] as Map;
      expect(familyModels['ep-unknown-01'], {
        'modelName': 'ep-unknown-01',
        'contextWindowTokens': 128000,
        'maxOutputTokens': 32000,
      });

      final providerUpsert = managementCommandCalls.last;
      expect(providerUpsert.method, 'provider.set');
      final savedModels = providerUpsert.params['models'] as Map;
      expect(savedModels['ep-unknown-01']['profile'], 'my-gateway/ep-unknown-01');
      expect(savedModels['DeepSeek V4 Pro']['modelId'], 'ds-v4-pro');
      expect(savedModels['DeepSeek V4 Pro']['contextWindowTokens'], 256000);
      expect(
        (savedModels['DeepSeek V4 Pro'] as Map).containsKey('hostedTools'),
        isFalse,
      );
      expect(savedModels['DeepSeek V4 Pro (2)']['modelId'], 'ep-custom-rebound');
      expect(
        savedModels['DeepSeek V4 Pro (2)']['profile'],
        'deepseek/deepseek-v4-pro',
      );
      expect(
        savedModels['DeepSeek V4 Pro (2)']['contextWindowTokens'],
        200000,
      );
      expect(
        (savedModels['DeepSeek V4 Pro (2)'] as Map).containsKey('hostedTools'),
        isFalse,
      );
    },
  );

  testWidgets('discover dialog surfaces errors and recovers on retry', (
    tester,
  ) async {
    var attempts = 0;
    await openProviderDialog(
      tester,
      providersWire: {
        'private-gw': {
          'baseUrl': 'https://private.example.com/v1',
          'enabled': true,
          'models': {
            'Existing': {
              'modelId': 'existing',
              'profile': 'anthropic/claude-opus-4-8',
            },
          },
        },
      },
      discoverModelsFixture: (_) async {
        attempts += 1;
        if (attempts == 1) {
          throw Exception('HTTP 401 Unauthorized');
        }
        return {
          'endpoint': 'https://private.example.com/v1/models',
          'filteredOutCount': 0,
          'models': [
            {
              'id': 'claude-opus-4-8',
              'displayName': 'Claude Opus 4.8',
              'alreadyConfigured': false,
              'matchKind': 'exact',
              'matchedProfile': 'anthropic/claude-opus-4-8',
              'suggestedEntry': {
                'modelId': 'claude-opus-4-8',
                'profile': 'anthropic/claude-opus-4-8',
              },
            },
          ],
        };
      },
    );

    await tester.tap(find.byKey(const ValueKey('add-provider-model-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('filter-provider-models')));
    await tester.pumpAndSettle();

    expect(find.text('无法获取模型列表'), findsOneWidget);
    expect(find.textContaining('HTTP 401 Unauthorized'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('discover-retry-btn')));
    await tester.pumpAndSettle();

    expect(find.text('claude-opus-4-8'), findsOneWidget);
    expect(find.text('已识别'), findsOneWidget);
    expect(find.text('Claude Opus 4.8'), findsOneWidget);
  });

  testWidgets(
    'one-click configure imports all discovered models including modelCatalog baseSpec and saves directly',
    (tester) async {
      await openProviderDialog(
        tester,
        providersWire: {
          'my-gateway': {
            'baseUrl': 'https://gateway.example.com/v1',
            'enabled': true,
            'models': <String, Object?>{},
          },
        },
        discoverModelsFixture: (params) async => {
          'endpoint': 'https://gateway.example.com/v1/models',
          'recommendedDefaultId': 'minimax/minimax-m2.5',
          'filteredOutCount': 1,
          'models': [
            {
              'id': 'minimax/minimax-m2.5',
              'displayName': 'MiniMax M2.5',
              'alreadyConfigured': false,
              'matchKind': 'exact',
              'matchSource': 'modelCatalog',
              'matchedProfile': 'minimax/minimax-m2.5',
              'baseSpec': {
                'modelName': 'MiniMax M2.5',
                'contextWindowTokens': 512000,
                'maxOutputTokens': 65536,
                'capabilities': {'image': true},
                'reasoning': {
                  'efforts': ['low', 'high'],
                  'default': 'high',
                },
              },
              'suggestedEntry': {
                'modelId': 'minimax/minimax-m2.5',
                'profile': 'minimax/minimax-m2.5',
              },
            },
            {
              'id': 'ep-unknown-02',
              'displayName': 'ep-unknown-02',
              'alreadyConfigured': false,
              'matchKind': 'unmatched',
              'suggestedEntry': {
                'modelId': 'ep-unknown-02',
                'contextWindowTokens': 128000,
                'maxOutputTokens': 32000,
                'reasoning': {'summary': 'auto'},
                'temperature': 0.5,
                'topP': 0.9,
              },
            },
          ],
        },
      );

      await tester.tap(find.byKey(const ValueKey('discover-provider-models')));
      await tester.pumpAndSettle();

      // Directly imported without opening the manual selection view.
      expect(find.byKey(const ValueKey('discover-back-btn')), findsNothing);
      expect(
        find.byKey(const ValueKey('provider-quick-config-notice')),
        findsOneWidget,
      );
      expect(find.text('MiniMax M2.5'), findsOneWidget);
      expect(find.text('ep-unknown-02'), findsOneWidget);

      // Inline search box filters the provider's imported models live.
      await tester.enterText(
        find.byKey(const ValueKey('provider-models-filter')),
        'minimax',
      );
      await tester.pumpAndSettle();
      expect(find.text('MiniMax M2.5'), findsOneWidget);
      expect(find.text('ep-unknown-02'), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('provider-models-filter')),
        '',
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();

      // Only `ep-unknown-02` goes into `config/models/model-extra.yaml`; `minimax/minimax-m2.5`
      // keeps its direct reference to `config/models/model-catalog.yaml`.
      expect(managementCommandCalls, hasLength(2));
      final familyUpsert = managementCommandCalls.first;
      expect(familyUpsert.method, 'model.family.add');
      final familyModels =
          (familyUpsert.params['spec'] as Map)['models'] as Map;
      expect(familyModels.containsKey('ep-unknown-02'), isTrue);
      expect(familyModels.containsKey('minimax/minimax-m2.5'), isFalse);
      final epSpec = familyModels['ep-unknown-02'] as Map;
      expect(epSpec['temperature'], 0.5);
      expect(epSpec['topP'], 0.9);
      expect((epSpec['reasoning'] as Map)['summary'], 'auto');
      expect(epSpec.containsKey('promptCacheKey'), isFalse);
      expect(epSpec.containsKey('extraBody'), isFalse);

      final providerUpsert = managementCommandCalls.last;
      expect(providerUpsert.method, 'provider.set');
      final savedModels = providerUpsert.params['models'] as Map;
      expect(
        (savedModels['MiniMax M2.5'] as Map)['profile'],
        'minimax/minimax-m2.5',
      );
    },
  );
}
