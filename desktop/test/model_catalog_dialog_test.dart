import 'dart:async';

import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/design/components/dwo_button.dart';
import 'package:dwo_desktop/design/components/dwo_dialog.dart';
import 'package:dwo_desktop/design/components/dwo_icon_button.dart';
import 'package:dwo_desktop/design/components/dwo_popup.dart';
import 'package:dwo_desktop/features/settings/widget/catalog_visuals.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/model/settings_wire.dart';
import 'package:dwo_desktop/features/settings/page/model_detail_page.dart';
import 'package:dwo_desktop/features/settings/page/provider_detail_page.dart';
import 'package:dwo_desktop/features/settings/state/settings_controller.dart';
import 'package:dwo_desktop/features/settings/state/management_state.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'support/dwo_fonts.dart';
import 'support/management_fixtures.dart';

Map<String, Object?> catalog({String id = 'custom'}) => {
  'families': {
    id: {
      'models': {
        for (final name in ['model-a', 'model-b'])
          name: {
            'contextWindowTokens': 16000,
            'maxOutputTokens': 1000,
            'reasoning': {
              'efforts': ['auto', 'high'],
              'default': 'high',
            },
            'capabilities': {'image': true},
            'temperature': 0.3,
            'extraBody': {'custom_flag': true},
          },
      },
    },
  },
};

void main() {
  setUpAll(loadDwoFonts);
  late ProviderContainer container;
  Future<void> open(
    WidgetTester tester, {
    bool family = true,
    bool resettable = false,
    Map<String, Object?>? catalogWire,
    Map<String, Object?> providersWire = const {},
    List<String> customFamilies = const [],
    List<Map<String, Object?>> catalogModels = const [],
    ProviderPreset? builtinPreset,
    bool allowExistingModelRemoval = false,
    Set<String> removableModelIds = const {},
    Future<bool> Function(String, Map<String, Object?>)? save,
    DaemonConnection? Function()? connection,
    ManagementFixture? management,
    Brightness brightness = Brightness.dark,
  }) async {
    resetManagementCommandCalls();
    final wire = catalogWire ?? catalog();
    final initial = SettingsSnapshot(
      modelFamilies: familiesFromWire(wire),
      customFamilies: customFamilies,
      catalogModels: catalogModels,
      providers: providersFromWire(providersWire, wire),
    );
    final overrides = [
      if (connection != null)
        daemonConnectionProvider.overrideWith((ref) => connection()),
      ...managementGuiFixtures(
        settings: () => FixtureSettingsController(
          fixture: initial,
          catalogWireFixture: wire,
          providersWireFixture: providersWire,
        ),
      ),
    ];
    if (management != null) {
      overrides.removeWhere(
        (override) => override.origin == managementFixtureProvider,
      );
      overrides.add(managementFixtureProvider.overrideWithValue(management));
    }
    container = ProviderContainer(overrides: overrides);
    addTearDown(container.dispose);
    await container.read(settingsControllerProvider.future);
    tester.view.physicalSize = const Size(1192, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(brightness),
          home: Builder(
            builder: (context) => Scaffold(
              body: DwoButton(
                label: '打开',
                onPressed: () => showDwoDialog<void>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) {
                    final snapshot = container
                        .read(settingsControllerProvider)
                        .requireValue;
                    return family
                        ? ModelCatalogDialog.family(
                            entry: snapshot.modelFamilies.first,
                            resettable: resettable,
                            allowExistingModelRemoval:
                                allowExistingModelRemoval,
                            removableModelIds: removableModelIds,
                            onSave: save,
                          )
                        : ModelCatalogDialog.provider(
                            entry: snapshot.providers.first,
                            resettable: resettable || builtinPreset != null,
                            builtinPreset: builtinPreset,
                            allowExistingModelRemoval:
                                allowExistingModelRemoval,
                            removableModelIds: removableModelIds,
                            onSave: save,
                          );
                  },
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
  }

  Finder input(String label) {
    final mapped = switch (label) {
      '请求的 ID' => '请求 ID',
      '模型名称' => 'Model ID',
      '压缩比例' => '压缩阈值',
      '文件接口 URL' => '文件上传接口 URL',
      _ => label,
    };
    return find.descendant(
      of: find.byKey(ValueKey('field-$mapped')),
      matching: find.byType(TextField),
    );
  }

  Future<void> enter(WidgetTester tester, String label, String value) async {
    await tester.ensureVisible(input(label));
    await tester.enterText(input(label), value);
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  test(
    'modelName labels catalog models and preserves explicit provider aliases',
    () {
      final wire = catalog();
      final models =
          ((wire['families'] as Map)['custom'] as Map)['models'] as Map;
      (models['model-a'] as Map)['modelName'] = 'Friendly A';
      final family = familiesFromWire(wire).single;
      expect(family.models.first.label, 'Friendly A');
      expect(family.models.first.requestId, 'model-a');
      expect(family.models.last.label, 'model-b');
      final explicit = providersFromWire({
        'gateway': {
          'enabled': true,
          'models': {
            'My Alias': {
              'modelId': 'deployment-a',
              'profile': 'custom/model-a',
            },
          },
        },
      }, wire).single.models.single;
      expect(explicit.label, 'My Alias');
      expect(explicit.requestId, 'deployment-a');
    },
  );

  testWidgets('family display name is editable without changing its model ID', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, find.text('model-a'));
    await enter(tester, '展示名称', 'Friendly A');
    expect(find.text('Friendly A'), findsNWidgets(2));
    await tap(tester, find.text('保存'));
    final models =
        (managementCommandCalls.single.params['spec'] as Map)['models'] as Map;
    expect(models['model-a']['modelName'], 'Friendly A');
    expect(models.containsKey('Friendly A'), isFalse);
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await tap(tester, find.text('Friendly A'));
    expect(
      tester.widget<TextField>(input('展示名称')).controller!.text,
      'Friendly A',
    );
  });

  testWidgets(
    'catalog base models are read-only while additions stay editable',
    (tester) async {
      final wire = <String, Object?>{
        'families': {
          'alibaba': {
            'models': {
              'qwen3.8-max': {
                'modelName': 'Qwen3.8 Max',
                'contextWindowTokens': 1000000,
                'maxOutputTokens': 131072,
                'reasoning': {
                  'efforts': ['low', 'medium', 'xhigh'],
                  'default': 'xhigh',
                },
                'capabilities': {'image': true},
              },
              'qwen-added': {
                'modelName': 'Added Qwen',
                'contextWindowTokens': 32000,
                'maxOutputTokens': 2000,
              },
            },
          },
        },
        'customModels': {
          'alibaba': ['qwen-added'],
        },
      };
      await open(
        tester,
        resettable: true,
        catalogWire: wire,
        allowExistingModelRemoval: true,
        removableModelIds: const {'qwen-added'},
      );
      await tap(tester, find.text('Qwen3.8 Max'));
      expect(
        find.byKey(const ValueKey('delete-model-qwen3.8-max')),
        findsNothing,
      );
      expect(find.text('官方模型 · 只读'), findsOneWidget);
      expect(input('总上下文'), findsNothing);
      await tap(tester, find.text('Added Qwen'));
      await enter(tester, '总上下文', '64000');
      await tap(tester, find.text('保存'));
      final spec = managementCommandCalls.single.params['spec'] as Map;
      final models = spec['models'] as Map;
      expect(models['qwen3.8-max']['modelName'], 'Qwen3.8 Max');
      expect(models['qwen3.8-max']['contextWindowTokens'], 1000000);
      expect(models['qwen-added']['contextWindowTokens'], 64000);
    },
  );

  testWidgets(
    'built-in provider model resets while custom provider models delete',
    (tester) async {
      const preset = ProviderPreset(
        id: 'openai',
        label: 'OpenAI',
        baseUrl: 'https://api.openai.com/v1',
        models: ['openai/model-a'],
        modelNames: {'Model A': 'openai/model-a'},
      );
      await open(
        tester,
        family: false,
        catalogWire: catalog(id: 'openai'),
        providersWire: {
          'openai': {
            'models': {
              'Custom Alias': {
                'modelId': 'deployment-a',
                'profile': 'openai/model-a',
              },
            },
          },
        },
        builtinPreset: preset,
      );
      await tap(tester, find.text('Custom Alias'));
      expect(
        find.byKey(const ValueKey('reset-model-deployment-a')),
        findsOneWidget,
      );
      await tap(tester, find.byKey(const ValueKey('reset-model-deployment-a')));
      expect(
        tester.widget<TextField>(input('展示名称')).controller!.text,
        'Model A',
      );
      await tap(tester, find.text('保存'));
      final models = managementCommandCalls.single.params['models'] as Map;
      expect(models['Model A'], {
        'modelId': 'model-a',
        'profile': 'openai/model-a',
      });
    },
  );

  testWidgets('custom family model cards expose individual deletion', (
    tester,
  ) async {
    await open(
      tester,
      allowExistingModelRemoval: true,
      removableModelIds: const {'model-a', 'model-b'},
    );
    await tap(tester, find.text('model-a'));
    expect(find.byKey(const ValueKey('delete-model-model-a')), findsOneWidget);
    expect(find.byKey(const ValueKey('reset-model-model-a')), findsNothing);
    await tap(tester, find.byKey(const ValueKey('delete-model-model-a')));
    await tap(tester, find.text('保存'));
    final models =
        (managementCommandCalls.single.params['spec'] as Map)['models'] as Map;
    expect(models.keys, ['model-b']);
  });

  testWidgets(
    'provider adds directly from searchable names and fills both fields',
    (tester) async {
      final wire = catalog();
      final models =
          ((wire['families'] as Map)['custom'] as Map)['models'] as Map;
      (models['model-a'] as Map)['modelName'] = 'Friendly A';
      await open(
        tester,
        family: false,
        catalogWire: wire,
        providersWire: {
          'gateway': {'models': <String, Object?>{}},
        },
      );
      await tap(tester, find.text('新建模型'));
      expect(find.byType(ModelEditCard), findsNothing);
      final search = find.descendant(
        of: find.byType(DwoPopupPanel).last,
        matching: find.byType(TextField),
      );
      await tester.enterText(search, 'model-a');
      await tester.pumpAndSettle();
      expect(find.text('Friendly A'), findsOneWidget);
      expect(find.text('model-b'), findsNothing);
      await tap(tester, find.text('Friendly A'));
      expect(find.byType(ModelEditCard), findsOneWidget);
      expect(find.byType(ModelEditorFields), findsNothing);
      await tap(tester, find.text('Friendly A'));
      expect(
        tester.widget<TextField>(input('展示名称')).controller!.text,
        'Friendly A',
      );
      expect(
        tester.widget<TextField>(input('请求的 ID')).controller!.text,
        'model-a',
      );
      expect(find.text('总上下文'), findsOneWidget);
      expect(find.text('最大输出'), findsOneWidget);
      expect(find.text('压缩阈值'), findsOneWidget);
      expect(find.text('采样与 Extra Body'), findsOneWidget);
      expect(find.byKey(const ValueKey('base-model-picker')), findsNothing);
      await tap(tester, find.text('新建模型'));
      expect(find.text('Friendly A'), findsNWidgets(3));
      expect(
        find.descendant(
          of: find.byType(DwoPopupPanel).last,
          matching: find.text('Friendly A'),
        ),
        findsNothing,
      );
      await tester.tapAt(const Offset(8, 8));
      await tester.pumpAndSettle();
      await enter(tester, '展示名称', 'My Deployment');
      await enter(tester, '请求的 ID', 'deployment-a');
      await tap(tester, find.text('保存'));
      final saved = managementCommandCalls.single.params['models'] as Map;
      expect(saved['My Deployment'], {
        'modelId': 'deployment-a',
        'profile': 'custom/model-a',
      });
    },
  );

  testWidgets('catalog family title is qwen and family name is read only', (
    tester,
  ) async {
    await open(tester, resettable: true, catalogWire: catalog(id: 'qwen'));
    expect(find.text('qwen'), findsOneWidget);
    expect(find.textContaining('模型库家族'), findsOneWidget);
    expect(find.text('名称'), findsNothing);
    expect(input('名称'), findsNothing);
    await tap(tester, find.text('取消'));
    expect(find.byType(Dialog), findsNothing);
    expect(managementCommandCalls, isEmpty);
  });

  for (final brightness in Brightness.values) {
    testWidgets('catalog uses the task popup scrim ${brightness.name}', (
      tester,
    ) async {
      await open(tester, brightness: brightness);
      final expected = tester
          .element(find.byType(ModelCatalogDialog))
          .dwo
          .scrim;
      final scrims = find.byWidgetPredicate(
        (w) => w is ModalBarrier && (w.color?.a ?? 0) > 0,
      );
      expect(scrims, findsOneWidget);
      expect(tester.widget<ModalBarrier>(scrims).color, expected);
      await tap(tester, find.byKey(const ValueKey('remove-catalog-owner')));
      expect(scrims, findsNWidgets(2));
      for (final barrier in tester.widgetList<ModalBarrier>(scrims)) {
        expect(barrier.color, expected);
      }
    });
  }

  testWidgets('catalog families reset; non-preset providers delete', (
    tester,
  ) async {
    await open(tester, resettable: true, catalogWire: catalog(id: 'qwen'));
    final reset = find.byKey(const ValueKey('remove-catalog-owner'));
    expect(tester.widget<DwoButton>(reset).label, '重置');
    await tap(tester, reset);
    expect(find.text('重置模型家族「qwen」？'), findsOneWidget);
    await tap(
      tester,
      find.byKey(const ValueKey('confirm-remove-catalog-owner')),
    );
    expect(managementCommandCalls.single.method, 'model.family.del');
    expect(managementCommandCalls.single.params, {'family': 'qwen'});
    expect(find.byType(ModelCatalogDialog), findsNothing);

    await open(
      tester,
      family: false,
      catalogWire: catalog(id: 'qwen'),
      providersWire: {
        'qwen': {
          'apiKeyConfigured': true,
          'enabled': true,
          'models': {
            'Model A': {'modelId': 'model-a', 'profile': 'qwen/model-a'},
          },
        },
      },
    );
    final remove = find.byKey(const ValueKey('remove-catalog-owner'));
    expect(tester.widget<DwoButton>(remove).label, '删除');
    await tap(tester, remove);
    await tap(
      tester,
      find.byKey(const ValueKey('confirm-remove-catalog-owner')),
    );
    expect(managementCommandCalls.single.method, 'provider.del');
    expect(managementCommandCalls.single.params, {'id': 'qwen'});
    expect(
      container.read(settingsControllerProvider).requireValue.providers,
      isEmpty,
    );
  });

  testWidgets('custom family deletion can be cancelled and then confirmed', (
    tester,
  ) async {
    await open(tester);
    final remove = find.byKey(const ValueKey('remove-catalog-owner'));
    expect(tester.widget<DwoButton>(remove).label, '删除');
    await tap(tester, remove);
    await tap(
      tester,
      find.descendant(of: find.byType(Dialog).last, matching: find.text('取消')),
    );
    expect(managementCommandCalls, isEmpty);
    expect(find.byType(ModelCatalogDialog), findsOneWidget);
    await tap(tester, remove);
    await tap(
      tester,
      find.byKey(const ValueKey('confirm-remove-catalog-owner')),
    );
    expect(managementCommandCalls.single.method, 'model.family.del');
    expect(managementCommandCalls.single.params, {'family': 'custom'});
    expect(
      container.read(settingsControllerProvider).requireValue.modelFamilies,
      isEmpty,
    );
  });

  testWidgets(
    'a rejected delete keeps edits; pending delete disables all actions',
    (tester) async {
      final completion = Completer<bool>();
      await open(
        tester,
        management: ManagementFixture(
          methods: managementCommandFixture.methods,
          execute: (method, params) async {
            await completion.future;
            throw StateError('仍有模型引用这个家族');
          },
        ),
      );
      await enter(tester, '名称', 'Keep this draft');
      await tap(tester, find.byKey(const ValueKey('remove-catalog-owner')));
      await tester.tap(
        find.byKey(const ValueKey('confirm-remove-catalog-owner')),
      );
      await tester.pump();
      expect(
        tester
            .widget<DwoButton>(
              find.byKey(const ValueKey('remove-catalog-owner')),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<DwoButton>(
              find.ancestor(
                of: find.text('保存'),
                matching: find.byType(DwoButton),
              ),
            )
            .onPressed,
        isNull,
      );
      completion.complete(false);
      await tester.pumpAndSettle();
      expect(find.byType(ModelCatalogDialog), findsOneWidget);
      expect(find.textContaining('仍有模型引用这个家族'), findsOneWidget);
      expect(
        tester.widget<TextField>(input('名称')).controller!.text,
        'Keep this draft',
      );
      await tester.pump(const Duration(seconds: 3));
    },
  );

  testWidgets('custom family name persists while profile key stays stable', (
    tester,
  ) async {
    await open(tester);
    await enter(tester, '名称', 'My Family');
    await tap(tester, find.text('保存'));
    final call = managementCommandCalls.single;
    expect(call.params['family'], 'custom');
    expect((call.params['spec'] as Map)['displayName'], 'My Family');
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input('名称')).controller!.text, 'My Family');
    expect(
      container
          .read(settingsControllerProvider)
          .requireValue
          .modelFamilies
          .first
          .label,
      'custom',
    );
  });

  testWidgets('existing family models are editable and omit server tools', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, find.text('model-a'));
    expect(input('总上下文'), findsOneWidget);
    expect(input('最大输出'), findsOneWidget);
    expect(input('展示名称'), findsOneWidget);
    expect(find.byKey(const ValueKey('model-select-供应商工具')), findsNothing);
    await tap(tester, find.byKey(const ValueKey('model-select-支持的推理强度')));
    expect(
      find.byKey(const ValueKey('capability-drawer-thinking')),
      findsOneWidget,
    );
    expect(find.text('只读'), findsNothing);
    await tap(tester, find.byKey(const ValueKey('effort-chip-high')));
    await tap(tester, find.text('保存'));
    final saved =
        (managementCommandCalls.single.params['spec'] as Map)['models'] as Map;
    expect(saved['model-a']['contextWindowTokens'], 16000);
    expect(saved['model-a']['reasoning'], {
      'efforts': ['auto'],
      'default': 'auto',
    });
    expect(saved['model-a']['temperature'], 0.3);
    expect(saved['model-a']['extraBody'], {'custom_flag': true});
    expect((saved['model-a'] as Map).containsKey('hostedTools'), isFalse);
  });

  testWidgets('new card keeps unsaved fields after collapse', (tester) async {
    await open(tester);
    await tap(tester, find.text('新建模型'));
    await enter(tester, '模型名称', 'fresh');
    await enter(tester, '总上下文', '32000');
    await tap(tester, find.text('fresh').first);
    expect(find.byType(ModelEditorFields), findsNothing);
    await tap(tester, find.text('fresh').first);
    expect(tester.widget<TextField>(input('总上下文')).controller!.text, '32000');
    expect(managementCommandCalls, isEmpty);
  });

  testWidgets('cancel discards owner and model edits', (tester) async {
    await open(tester);
    await enter(tester, '名称', 'Discarded');
    await tap(tester, find.text('新建模型'));
    await enter(tester, '总上下文', '32000');
    await tap(tester, find.text('取消'));
    expect(managementCommandCalls, isEmpty);
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input('名称')).controller!.text, 'custom');
    expect(find.text('新建模型'), findsOneWidget);
    expect(find.byType(ModelEditorFields), findsNothing);
  });

  testWidgets('new blank card expands and duplicate model names are rejected', (
    tester,
  ) async {
    await open(tester);
    await tap(tester, find.text('新建模型'));
    expect(find.byType(ModelEditorFields), findsOneWidget);
    expect(tester.widget<TextField>(input('模型名称')).controller!.text, isEmpty);
    await enter(tester, '模型名称', 'model-a');
    await enter(tester, '总上下文', '8000');
    await enter(tester, '最大输出', '500');
    await tap(tester, find.text('保存'));
    expect(find.text('模型名称「model-a」重复'), findsOneWidget);
    expect(managementCommandCalls, isEmpty);
    await enter(tester, '模型名称', 'model-c');
    await tap(tester, find.text('保存'));
    final models =
        (managementCommandCalls.single.params['spec'] as Map)['models'] as Map;
    expect(models.length, 3);
    expect((models['model-c'] as Map).containsKey('hostedTools'), isFalse);
  });

  testWidgets(
    'failed save preserves draft; in-flight save cannot be duplicated',
    (tester) async {
      final completion = Completer<bool>();
      var saves = 0;
      await open(
        tester,
        save: (_, _) {
          saves++;
          return completion.future;
        },
      );
      await enter(tester, '名称', 'Keep me');
      await tester.tap(find.text('保存'));
      await tester.pump();
      await tester.tap(find.text('保存'));
      await tester.pump();
      expect(saves, 1);
      expect(
        tester
            .widget<DwoButton>(
              find.ancestor(
                of: find.text('取消'),
                matching: find.byType(DwoButton),
              ),
            )
            .onPressed,
        isNull,
      );
      completion.complete(false);
      await tester.pumpAndSettle();
      expect(find.text('保存失败，请重试'), findsOneWidget);
      expect(tester.widget<TextField>(input('名称')).controller!.text, 'Keep me');
    },
  );

  testWidgets(
    'connection-only save keeps explicit models and redacted credentials',
    (tester) async {
      await open(
        tester,
        family: false,
        catalogWire: catalog(id: 'qwen'),
        providersWire: {
          'qwen': {
            'apiKeyConfigured': true,
            'enabled': true,
            'models': {
              'Model A': {'modelId': 'model-a', 'profile': 'qwen/model-a'},
            },
          },
        },
      );
      await enter(tester, 'Base URL', 'https://example.com/changed');
      await tap(tester, find.text('保存'));
      final spec = managementCommandCalls.single.params;
      expect(spec['baseUrl'], 'https://example.com/changed');
      expect((spec['models'] as Map).containsKey('Model A'), isTrue);
      expect(spec.containsKey('apiKey'), isFalse);
      expect(spec.containsKey('apiKeyConfigured'), isFalse);
    },
  );

  testWidgets(
    'changing host closes the editor and its open capability drawer',
    (tester) async {
      DaemonConnection? activeConnection;
      await open(tester, connection: () => activeConnection);
      await tap(tester, find.text('model-a'));
      await tap(tester, find.byKey(const ValueKey('model-select-支持的推理强度')));
      expect(
        find.byKey(const ValueKey('capability-drawer-thinking')),
        findsOneWidget,
      );
      activeConnection = _TestConnection();
      container.invalidate(daemonConnectionProvider);
      container.read(daemonConnectionProvider);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(ModelCatalogDialog), findsNothing);
      expect(managementCommandCalls, isEmpty);
    },
  );

  testWidgets(
    'prompt cache key shows the provider default and can clear it on model override',
    (tester) async {
      await open(
        tester,
        family: false,
        providersWire: {
          'gateway': {
            'baseUrl': 'https://example.com/v1',
            'enabled': true,
            'promptCacheKey': 'session',
            'models': {
              'Alpha': {'modelId': 'a', 'profile': 'custom/model-a'},
            },
          },
        },
      );
      await tap(tester, find.text('Alpha'));
      expect(find.text('缓存提示键'), findsOneWidget);
      expect(
        tester
            .widget<CatalogSegmentedBar<String>>(
              find.byKey(const ValueKey('prompt-cache-key-select')),
            )
            .value,
        'session',
      );

      await tap(
        tester,
        find.byKey(const ValueKey('prompt-cache-key-option-none')),
      );
      expect(
        tester
            .widget<CatalogSegmentedBar<String>>(
              find.byKey(const ValueKey('prompt-cache-key-select')),
            )
            .value,
        'off',
      );
      await tap(tester, find.text('保存'));

      final saved =
          (managementCommandCalls.last.params['models'] as Map)['Alpha'] as Map;
      expect(saved['promptCacheKey'], 'off');
    },
  );

  testWidgets('prompt cache key custom input replaces the custom option', (
    tester,
  ) async {
    await open(
      tester,
      family: false,
      providersWire: {
        'gateway': {
          'baseUrl': 'https://example.com/v1',
          'enabled': true,
          'models': {
            'Alpha': {'modelId': 'a', 'profile': 'custom/model-a'},
          },
        },
      },
    );
    await tap(tester, find.text('Alpha'));
    await tap(
      tester,
      find.byKey(const ValueKey('prompt-cache-key-option-__custom__')),
    );
    expect(
      find.byKey(const ValueKey('prompt-cache-key-input')),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const ValueKey('prompt-cache-key-input')),
      'team-cache',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('prompt-cache-key-input')),
          )
          .controller!
          .text,
      'team-cache',
    );
    await tap(tester, find.text('保存'));

    final saved =
        (managementCommandCalls.last.params['models'] as Map)['Alpha'] as Map;
    expect(saved['promptCacheKey'], 'team-cache');
  });

  testWidgets('prompt cache key chooses session from the dropdown', (
    tester,
  ) async {
    await open(
      tester,
      family: false,
      providersWire: {
        'gateway': {
          'baseUrl': 'https://example.com/v1',
          'enabled': true,
          'models': {
            'Alpha': {'modelId': 'a', 'profile': 'custom/model-a'},
          },
        },
      },
    );
    await tap(tester, find.text('Alpha'));
    await tap(
      tester,
      find.byKey(const ValueKey('prompt-cache-key-option-session')),
    );
    expect(
      tester
          .widget<CatalogSegmentedBar<String>>(
            find.byKey(const ValueKey('prompt-cache-key-select')),
          )
          .value,
      'session',
    );
    await tap(tester, find.text('保存'));

    final saved =
        (managementCommandCalls.last.params['models'] as Map)['Alpha'] as Map;
    expect(saved['promptCacheKey'], 'session');
  });

  testWidgets('prompt cache key rejects reserved custom values', (
    tester,
  ) async {
    await open(
      tester,
      family: false,
      providersWire: {
        'gateway': {
          'baseUrl': 'https://example.com/v1',
          'enabled': true,
          'models': {
            'Alpha': {'modelId': 'a', 'profile': 'custom/model-a'},
          },
        },
      },
    );
    await tap(tester, find.text('Alpha'));
    await tap(
      tester,
      find.byKey(const ValueKey('prompt-cache-key-option-__custom__')),
    );
    await tester.enterText(
      find.byKey(const ValueKey('prompt-cache-key-input')),
      'session',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('session 是保留值，请选择“按会话”'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('prompt-cache-key-input')),
      'off',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('off 是保留值，请选择“关闭”'), findsOneWidget);
  });

  testWidgets(
    'provider model override can set and reset the prompt cache key',
    (tester) async {
      await open(
        tester,
        family: false,
        providersWire: {
          'gateway': {
            'baseUrl': 'https://example.com/v1',
            'enabled': true,
            'promptCacheKey': 'session',
            'models': {
              'Alpha': {'modelId': 'a', 'profile': 'custom/model-a'},
            },
          },
        },
      );
      await tap(tester, find.text('Alpha'));
      const reset = ValueKey('reset-parameter-缓存提示键');
      String cacheSeg() => tester
          .widget<CatalogSegmentedBar<String>>(
            find.byKey(const ValueKey('prompt-cache-key-select')),
          )
          .value;
      expect(find.text('缓存提示键'), findsOneWidget);
      expect(cacheSeg(), 'session');
      expect(find.byKey(reset), findsNothing);

      await tap(
        tester,
        find.byKey(const ValueKey('prompt-cache-key-option-none')),
      );
      expect(cacheSeg(), 'off');
      expect(find.byKey(reset), findsOneWidget);
      await tap(tester, find.text('保存'));
      Map saved() =>
          (managementCommandCalls.last.params['models'] as Map)['Alpha'] as Map;
      expect(saved()['promptCacheKey'], 'off');

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tap(tester, find.text('Alpha'));
      expect(cacheSeg(), 'off');
      await tap(tester, find.byKey(reset));
      expect(cacheSeg(), 'session');
      expect(find.byKey(reset), findsNothing);
      await tap(tester, find.text('保存'));
      expect(saved().containsKey('promptCacheKey'), isFalse);
    },
  );

  testWidgets('provider name is editable and saved without changing its ID', (
    tester,
  ) async {
    await open(
      tester,
      family: false,
      catalogWire: catalog(id: 'qwen'),
      providersWire: {
        'qwen': {
          'apiKeyConfigured': true,
          'enabled': true,
          'models': {
            'Model A': {'modelId': 'model-a', 'profile': 'qwen/model-a'},
          },
        },
      },
    );
    await enter(tester, '名称', 'My Provider');
    await tap(tester, find.text('保存'));
    expect(managementCommandCalls.single.params['id'], 'qwen');
    expect(managementCommandCalls.single.params['displayName'], 'My Provider');
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(input('名称')).controller!.text,
      'My Provider',
    );
  });

  testWidgets(
    'configured API key has status, clear really clears, and unified input auto-detects env var vs key',
    (tester) async {
      await open(
        tester,
        family: false,
        catalogWire: catalog(id: 'qwen'),
        providersWire: {
          'qwen': {
            'apiKeyConfigured': true,
            'enabled': true,
            'models': {
              'Model A': {'modelId': 'model-a', 'profile': 'qwen/model-a'},
            },
          },
        },
      );
      // 不再拆「密钥 / 环境变量」切换条。
      expect(find.text('环境变量'), findsNothing);
      expect(find.text('密钥'), findsNothing);
      expect(find.text('已配置 · 输入可替换'), findsOneWidget);
      await tap(tester, find.byKey(const ValueKey('provider-auth-clear')));
      await tap(tester, find.text('保存'));
      var spec = managementCommandCalls.last.params;
      expect(spec.containsKey('apiKey'), isTrue);
      expect(spec['apiKey'], isNull);
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      // 直接输入环境变量名：自动取消隐藏并按 apiKeyEnv 提交。
      await enter(tester, 'API Key', 'MY_MODEL_KEY');
      expect(tester.widget<TextField>(input('API Key')).obscureText, isFalse);
      await tap(tester, find.text('保存'));
      spec = managementCommandCalls.last.params;
      expect(spec['apiKey'], isNull);
      expect(spec['apiKeyEnv'], 'MY_MODEL_KEY');
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(input('API Key')).controller!.text,
        'MY_MODEL_KEY',
      );
      expect(tester.widget<TextField>(input('API Key')).obscureText, isFalse);
      // 替换为明文密钥：自动隐藏并按 apiKey 提交、清空 apiKeyEnv。
      await enter(tester, 'API Key', 'replacement');
      expect(tester.widget<TextField>(input('API Key')).obscureText, isTrue);
      await tap(tester, find.text('保存'));
      spec = managementCommandCalls.last.params;
      expect(spec['apiKey'], 'replacement');
      expect(spec['apiKeyEnv'], isNull);
    },
  );

  testWidgets('unified API key input keeps focus and auto-toggles masking', (
    tester,
  ) async {
    await open(
      tester,
      family: false,
      providersWire: {'gateway': <String, Object?>{}},
    );
    await enter(tester, 'API Key', 'sk-local-draft');
    expect(tester.widget<TextField>(input('API Key')).obscureText, isTrue);
    await enter(tester, 'API Key', 'MY_KEY_ENV');
    expect(tester.widget<TextField>(input('API Key')).obscureText, isFalse);
    await enter(tester, 'API Key', 'sk-local-draft');
    expect(tester.widget<TextField>(input('API Key')).obscureText, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'provider model picker selects by family; overrides save and reset inheritance',
    (tester) async {
      await open(
        tester,
        family: false,
        providersWire: {
          'gateway': {
            'baseUrl': 'https://example.com/v1',
            'models': {
              'Existing': {'modelId': 'existing', 'profile': 'custom/model-a'},
            },
          },
        },
      );
      await tap(tester, find.text('新建模型'));
      expect(find.byType(ModelEditorFields), findsNothing);
      expect(find.text('custom'), findsWidgets);
      await tap(
        tester,
        find.descendant(
          of: find.byType(DwoPopupPanel).last,
          matching: find.text('model-b'),
        ),
      );
      await tap(tester, find.text('model-b'));
      await enter(tester, '展示名称', 'Picked');
      expect(
        tester.widget<TextField>(input('请求的 ID')).controller!.text,
        'model-b',
      );
      await enter(tester, '总上下文', '20000');
      await enter(tester, '压缩阈值', '0.7');
      await tap(tester, find.byKey(const ValueKey('model-select-支持的推理强度')));
      await tap(tester, find.byKey(const ValueKey('effort-chip-high')));
      await tap(tester, find.text('保存'));
      final models = managementCommandCalls.last.params['models'] as Map;
      expect(models['Picked']['profile'], 'custom/model-b');
      expect(models['Picked']['contextWindowTokens'], 20000);
      expect(models['Picked']['compactionTriggerRatio'], 0.7);
      expect(models['Picked']['reasoning'], {
        'efforts': ['auto'],
        'default': 'auto',
      });
      expect((models['Picked'] as Map).containsKey('hostedTools'), isFalse);
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tap(tester, find.text('Picked'));
      await enter(tester, '总上下文', '');
      await enter(tester, '压缩阈值', '');
      await tap(tester, find.byKey(const ValueKey('model-select-支持的推理强度')));
      await tap(
        tester,
        find.byKey(const ValueKey('reset-model-select-支持的推理强度')),
      );
      await tap(tester, find.text('保存'));
      final reset =
          (managementCommandCalls.last.params['models'] as Map)['Picked']
              as Map;
      expect(reset.containsKey('contextWindowTokens'), isFalse);
      expect(reset.containsKey('compactionTriggerRatio'), isFalse);
      expect(reset.containsKey('reasoning'), isFalse);
    },
  );

  testWidgets(
    'provider null overrides inherit and an empty tool override disables all tools',
    (tester) async {
      await open(
        tester,
        family: false,
        providersWire: {
          'gateway': {
            'baseUrl': 'https://example.com/v1',
            'enabled': true,
            'hostedTools': ['web_search'],
            'models': {
              'Alpha': {
                'modelId': 'a',
                'profile': 'custom/model-a',
                'contextWindowTokens': null,
                'capabilities': null,
                'hostedTools': null,
                'reasoning': null,
              },
            },
          },
        },
      );
      await tap(tester, find.text('Alpha'));
      expect(find.text('覆盖供应商工具'), findsNothing);
      expect(find.text('覆盖支持的推理强度'), findsNothing);
      await tap(tester, find.byKey(const ValueKey('model-select-供应商工具')));
      expect(
        find.byKey(const ValueKey('hosted-tool-chip-web_search')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('reset-model-select-供应商工具')),
        findsNothing,
      );
      await tap(
        tester,
        find.byKey(const ValueKey('hosted-tool-chip-web_search')),
      );
      await tap(tester, find.byKey(const ValueKey('model-select-支持的推理强度')));
      await tap(tester, find.byKey(const ValueKey('effort-chip-high')));
      await tap(
        tester,
        find.byKey(const ValueKey('provider-model-parameters')),
      );
      await enter(tester, 'Extra Body', '{invalid');
      await tap(tester, find.text('保存'));
      expect(find.text('Extra Body 必须为 JSON 对象'), findsOneWidget);
      expect(managementCommandCalls, isEmpty);
      await enter(tester, 'Extra Body', '{}');
      await tap(tester, find.text('保存'));
      final spec =
          (managementCommandCalls.single.params['models'] as Map)['Alpha']
              as Map;
      expect(spec['hostedTools'], isEmpty);
      expect(spec['reasoning'], {
        'efforts': ['auto'],
        'default': 'auto',
      });
      expect(spec.containsKey('contextWindowTokens'), isFalse);
    },
  );

  testWidgets(
    'provider model card has no nested picker and groups direct parameter edits',
    (tester) async {
      await open(
        tester,
        family: false,
        providersWire: {
          'gateway': {
            'baseUrl': 'https://example.com/v1',
            'enabled': true,
            'hostedTools': ['web_search'],
            'models': {
              'Alpha': {'modelId': 'a', 'profile': 'custom/model-a'},
            },
          },
        },
      );
      await tap(tester, find.text('Alpha'));
      expect(find.text('更多参数'), findsNothing);
      expect(find.byKey(const ValueKey('base-model-picker')), findsNothing);
      expect(find.text('基础模型'), findsNothing);
      expect(find.text('总上下文'), findsOneWidget);
      expect(find.text('最大输出'), findsOneWidget);
      expect(find.text('压缩阈值'), findsOneWidget);
      expect(find.text('缓存提示键'), findsOneWidget);
      expect(find.text('多模态'), findsOneWidget);
      expect(find.text('图片'), findsOneWidget);
      expect(find.text('思考'), findsOneWidget);
      expect(find.text('high · 2档'), findsOneWidget);
      expect(find.text('托管工具'), findsOneWidget);
      expect(find.text('1 个'), findsOneWidget);
      expect(find.text('采样与 Extra Body'), findsOneWidget);

      await enter(tester, '总上下文', '24000');
      expect(tester.widget<TextField>(input('总上下文')).controller!.text, '24000');
      await enter(tester, '最大输出', '2000');
      await enter(tester, '压缩阈值', '0.6');

      // Vision drawer: fileRef prefills default /files URL, then disable image modality.
      await tap(tester, find.byKey(const ValueKey('model-select-图像输入')));
      await tap(tester, find.byKey(const ValueKey('vision-option-fileRef')));
      expect(find.text('文件上传接口 URL'), findsOneWidget);
      expect(
        tester.widget<TextField>(input('文件上传接口 URL')).controller!.text,
        'https://example.com/v1/files',
      );
      await tap(tester, find.byKey(const ValueKey('modality-chip-image')));

      // Thinking drawer: switch default effort & reasoning summary.
      await tap(tester, find.byKey(const ValueKey('model-select-支持的推理强度')));
      await tap(tester, find.byKey(const ValueKey('default-effort-auto')));
      await tap(tester, find.byKey(const ValueKey('reasoning-summary-auto')));

      // Expand sampling & Extra Body section.
      await tap(
        tester,
        find.byKey(const ValueKey('provider-model-parameters')),
      );
      await enter(tester, '温度', '0.5');
      await enter(tester, 'Top P', '0.8');
      await enter(tester, 'Extra Body', '{"new_flag":true}');

      // Collapse & reopen sampling keeps edited values.
      await tap(
        tester,
        find.byKey(const ValueKey('provider-model-parameters')),
      );
      expect(find.text('温度'), findsNothing);
      await tap(
        tester,
        find.byKey(const ValueKey('provider-model-parameters')),
      );
      expect(tester.widget<TextField>(input('温度')).controller!.text, '0.5');

      final resetContext = find.byKey(const ValueKey('reset-parameter-总上下文'));
      expect(
        tester.widget<DwoIconButton>(resetContext).icon,
        FLucideIcons.rotateCcw,
      );
      await tap(tester, find.text('保存'));
      Map saved() =>
          (managementCommandCalls.last.params['models'] as Map)['Alpha'] as Map;
      expect(saved()['contextWindowTokens'], 24000);
      expect(saved()['maxOutputTokens'], 2000);
      expect(saved()['compactionTriggerRatio'], 0.6);
      expect(saved()['capabilities'], <String, Object?>{});
      expect(saved()['reasoning'], {
        'efforts': ['auto', 'high'],
        'default': 'auto',
        'summary': 'auto',
      });
      expect(saved()['temperature'], 0.5);
      expect(saved()['topP'], 0.8);
      expect(saved()['extraBody'], {'new_flag': true});
      expect(saved().containsKey('hostedTools'), isFalse);

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      await tap(tester, find.text('Alpha'));
      expect(tester.widget<TextField>(input('总上下文')).controller!.text, '24000');
      for (final label in ['总上下文', '最大输出', '压缩阈值']) {
        await tap(tester, find.byKey(ValueKey('reset-parameter-$label')));
        expect(
          tester.widget<TextField>(input(label)).controller!.text,
          isEmpty,
        );
      }
      await tap(tester, find.byKey(const ValueKey('model-select-图像输入')));
      await tap(tester, find.byKey(const ValueKey('reset-model-select-图像输入')));
      await tap(tester, find.byKey(const ValueKey('model-select-支持的推理强度')));
      await tap(
        tester,
        find.byKey(const ValueKey('reset-model-select-支持的推理强度')),
      );
      expect(find.text('图片'), findsOneWidget);
      expect(find.text('high · 2档'), findsOneWidget);
      await tap(
        tester,
        find.byKey(const ValueKey('provider-model-parameters')),
      );
      for (final label in ['温度', 'Top P', 'Extra Body']) {
        await tap(tester, find.byKey(ValueKey('reset-parameter-$label')));
        expect(
          tester.widget<TextField>(input(label)).controller!.text,
          isEmpty,
        );
      }
      await tap(tester, find.text('保存'));
      expect(saved(), {'modelId': 'a', 'profile': 'custom/model-a'});
    },
  );

  testWidgets(
    'provider keeps its profile while new selection inherits the selected model',
    (tester) async {
      final wire = catalog();
      final models =
          ((wire['families'] as Map)['custom'] as Map)['models'] as Map;
      (models['model-a'] as Map)['reasoning'] = {
        'efforts': ['auto', 'high'],
        'default': 'high',
        'summary': 'auto',
      };
      (models['model-b'] as Map)['capabilities'] = <String, Object?>{};
      (models['model-b'] as Map)['reasoning'] = {
        'efforts': ['auto', 'high'],
        'default': 'auto',
      };
      await open(
        tester,
        family: false,
        catalogWire: wire,
        providersWire: {
          'gateway': {
            'enabled': true,
            'models': {
              'Alpha': {'modelId': 'a', 'profile': 'custom/model-a'},
            },
          },
        },
      );
      await tap(tester, find.text('Alpha'));
      expect(find.text('图片'), findsOneWidget);
      expect(find.text('high · 2档'), findsOneWidget);
      await tap(tester, find.byKey(const ValueKey('model-select-支持的推理强度')));
      expect(
        tester
            .widget<CatalogSegmentedBar<bool>>(
              find.descendant(
                of: find.byKey(const ValueKey('capability-drawer-thinking')),
                matching: find.byType(CatalogSegmentedBar<bool>),
              ),
            )
            .value,
        isTrue,
      );
      await tap(tester, find.text('新建模型'));
      await tap(
        tester,
        find.descendant(
          of: find.byType(DwoPopupPanel).last,
          matching: find.text('model-b'),
        ),
      );
      await tap(tester, find.text('Alpha').first);
      await tap(tester, find.text('model-b'));
      expect(find.text('仅文本'), findsOneWidget);
      expect(find.text('auto · 2档'), findsOneWidget);
      await tap(tester, find.byKey(const ValueKey('model-select-支持的推理强度')));
      expect(
        tester
            .widget<CatalogSegmentedBar<bool>>(
              find.descendant(
                of: find.byKey(const ValueKey('capability-drawer-thinking')),
                matching: find.byType(CatalogSegmentedBar<bool>),
              ),
            )
            .value,
        isFalse,
      );
      await tap(tester, find.text('保存'));
      final saved =
          (managementCommandCalls.single.params['models'] as Map)['Alpha']
              as Map;
      expect(saved, {'modelId': 'a', 'profile': 'custom/model-a'});
      final savedModels = managementCommandCalls.single.params['models'] as Map;
      expect(savedModels['model-b'], {
        'modelId': 'model-b',
        'profile': 'custom/model-b',
      });
    },
  );

  testWidgets(
    'provider rejects duplicate request IDs and preserves override values',
    (tester) async {
      await open(
        tester,
        family: false,
        providersWire: {
          'gateway': {
            'baseUrl': 'https://example.com/v1',
            'models': {
              'Alpha': {
                'modelId': 'a',
                'profile': 'custom/model-a',
                'temperature': 0.7,
              },
              'Beta': {'modelId': 'b', 'profile': 'custom/model-b'},
            },
          },
        },
      );
      await tap(tester, find.text('Alpha'));
      await enter(tester, '请求的 ID', 'b');
      await tap(tester, find.text('保存'));
      expect(find.text('请求 ID「b」重复'), findsOneWidget);
      expect(managementCommandCalls, isEmpty);
      await enter(tester, '请求的 ID', 'new-a');
      await enter(tester, '展示名称', 'Renamed');
      await tap(tester, find.text('保存'));
      final models = managementCommandCalls.single.params['models'] as Map;
      expect(models.keys, ['Renamed', 'Beta']);
      expect(models['Renamed']['temperature'], 0.7);
      expect(models['Renamed']['profile'], 'custom/model-a');
    },
  );

  testWidgets('custom model seeds a blank card and a provider family', (
    tester,
  ) async {
    await open(
      tester,
      family: false,
      providersWire: {
        'gateway': {
          'baseUrl': 'https://example.com/v1',
          'models': {
            'Alpha': {'modelId': 'a', 'profile': 'custom/model-a'},
          },
        },
      },
    );
    await tap(tester, find.text('新建模型'));
    // 目录里没有的模型：列表最上面那一项。
    await tap(tester, find.text('自定义模型'));

    expect(find.byType(ModelEditorFields), findsOneWidget);
    // 自定义卡片字段多，撑高一点，省得断言落在视口外。
    tester.view.physicalSize = const Size(1192, 1800);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(input('展示名称')).controller!.text, isEmpty);
    expect(tester.widget<TextField>(input('请求的 ID')).controller!.text, isEmpty);
    expect(tester.widget<TextField>(input('总上下文')).controller!.text, isEmpty);

    await enter(tester, '展示名称', 'Local Model');
    await enter(tester, '请求的 ID', 'local-model');
    await enter(tester, '总上下文', '32000');
    await enter(tester, '最大输出', '2000');
    await tap(tester, find.text('保存'));

    expect(managementCommandCalls, hasLength(2));
    final family = managementCommandCalls.first;
    expect(family.method, 'model.family.add');
    expect(family.params['family'], 'gateway');
    final familyModels = (family.params['spec'] as Map)['models'] as Map;
    expect(familyModels['local-model'], {
      'modelName': 'Local Model',
      'contextWindowTokens': 32000,
      'maxOutputTokens': 2000,
    });

    final models = managementCommandCalls.last.params['models'] as Map;
    expect(models['Local Model']['modelId'], 'local-model');
    expect(models['Local Model']['profile'], 'gateway/local-model');
    expect(models['Local Model']['contextWindowTokens'], 32000);
  });

  testWidgets('provider supports filtered multi-select batch deletion', (
    tester,
  ) async {
    await open(
      tester,
      family: false,
      allowExistingModelRemoval: true,
      removableModelIds: const {'a', 'b', 'c'},
      providersWire: {
        'gateway': {
          'baseUrl': 'https://example.com/v1',
          'models': {
            'Alpha Free': {'modelId': 'a', 'profile': 'custom/model-a'},
            'Beta Free': {'modelId': 'b', 'profile': 'custom/model-b'},
            'Gamma Keep': {'modelId': 'c', 'profile': 'custom/model-a'},
          },
        },
      },
    );

    await tap(
      tester,
      find.byKey(const ValueKey('provider-models-batch-toggle')),
    );
    expect(
      find.byKey(const ValueKey('provider-models-select-all')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('provider-models-batch-delete')),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const ValueKey('provider-models-filter')),
      'free',
    );
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(const ValueKey('provider-models-select-all')));
    expect(find.text('删除 (2)'), findsOneWidget);

    await tap(
      tester,
      find.byKey(const ValueKey('provider-models-batch-delete')),
    );
    // Clear search and confirm only Gamma Keep remains.
    await tester.enterText(
      find.byKey(const ValueKey('provider-models-filter')),
      '',
    );
    await tester.pumpAndSettle();
    expect(find.text('Alpha Free'), findsNothing);
    expect(find.text('Beta Free'), findsNothing);
    expect(find.text('Gamma Keep'), findsOneWidget);

    await tap(tester, find.text('保存'));
    final models = managementCommandCalls.single.params['models'] as Map;
    expect(models.keys.toList(), ['Gamma Keep']);
  });

  testWidgets(
    'catalog family multi-select deletes only removable custom models and locks built-ins',
    (tester) async {
      final wire = <String, Object?>{
        'families': {
          'alibaba': {
            'models': {
              'qwen-builtin': {
                'modelName': 'Qwen Builtin',
                'contextWindowTokens': 1000000,
                'maxOutputTokens': 131072,
              },
              'qwen-custom-1': {
                'modelName': 'Qwen Custom 1',
                'contextWindowTokens': 64000,
                'maxOutputTokens': 8000,
              },
              'qwen-custom-2': {
                'modelName': 'Qwen Custom 2',
                'contextWindowTokens': 64000,
                'maxOutputTokens': 8000,
              },
            },
          },
        },
        'customModels': {
          'alibaba': ['qwen-custom-1', 'qwen-custom-2'],
        },
      };
      await open(
        tester,
        family: true,
        resettable: true,
        catalogWire: wire,
        allowExistingModelRemoval: true,
        removableModelIds: const {'qwen-custom-1', 'qwen-custom-2'},
      );

      await tap(
        tester,
        find.byKey(const ValueKey('provider-models-batch-toggle')),
      );
      await tap(
        tester,
        find.byKey(const ValueKey('provider-models-select-all')),
      );
      // Only the 2 custom models are selectable; built-in model stays locked.
      expect(find.text('删除 (2)'), findsOneWidget);
      await tap(
        tester,
        find.byKey(const ValueKey('provider-models-batch-delete')),
      );
      expect(find.text('Qwen Builtin'), findsOneWidget);
      expect(find.text('Qwen Custom 1'), findsNothing);
      expect(find.text('Qwen Custom 2'), findsNothing);

      await tap(tester, find.text('保存'));
      final models =
          (managementCommandCalls.single.params['spec'] as Map)['models']
              as Map;
      expect(models.keys.toList(), ['qwen-builtin']);
    },
  );

  testWidgets(
    'fallback provider model can be reassigned to an existing preset template and detached back',
    (tester) async {
      final wire = <String, Object?>{
        'families': {
          'custom': {
            'displayName': 'Custom',
            'models': {
              'model-a': {
                'modelName': 'Preset Alpha',
                'contextWindowTokens': 256000,
                'maxOutputTokens': 64000,
                'reasoning': {
                  'efforts': ['low', 'high'],
                  'default': 'high',
                },
                'capabilities': {'image': true},
              },
            },
          },
          'gateway': {
            'models': {
              'unknown-model': {
                'modelName': 'Unknown Model',
                'contextWindowTokens': 128000,
                'maxOutputTokens': 32000,
              },
            },
          },
        },
      };
      await open(
        tester,
        family: false,
        catalogWire: wire,
        customFamilies: const ['gateway'],
        providersWire: {
          'gateway': {
            'baseUrl': 'https://example.com/v1',
            'models': {
              'Unknown Model': {
                'modelId': 'unknown-model',
                'profile': 'gateway/unknown-model',
                'contextWindowTokens': 128000,
                'maxOutputTokens': 32000,
              },
            },
          },
        },
      );

      // Saved provider-local fallback displays subtle Fallback badge.
      expect(find.text('兜底'), findsOneWidget);
      await tap(tester, find.text('Unknown Model'));

      // Reassign to existing preset template `custom/model-a` ("Preset Alpha").
      await tap(
        tester,
        find.byKey(const ValueKey('model-template-btn-unknown-model')),
      );
      await tap(tester, find.text('Preset Alpha'));

      // Fallback badge disappears and stale 128000 / 32000 overrides clear to inherit 256k / 64k.
      expect(find.text('兜底'), findsNothing);
      expect(find.text('256k / 64k'), findsOneWidget);
      expect(tester.widget<TextField>(input('总上下文')).controller!.text, isEmpty);
      expect(tester.widget<TextField>(input('最大输出')).controller!.text, isEmpty);

      // Detach back to custom snapshots effective values (256000 / 64000) into the draft.
      await tap(
        tester,
        find.byKey(const ValueKey('model-template-btn-unknown-model')),
      );
      await tap(tester, find.text('自定义（不绑定模板）'));
      expect(
        tester.widget<TextField>(input('总上下文')).controller!.text,
        '256000',
      );
      expect(tester.widget<TextField>(input('最大输出')).controller!.text, '64000');

      // Re-bind again and save cleanly.
      await tap(
        tester,
        find.byKey(const ValueKey('model-template-btn-unknown-model')),
      );
      await tap(tester, find.text('Preset Alpha'));
      await tap(tester, find.text('保存'));

      expect(managementCommandCalls, hasLength(1));
      final savedModels = managementCommandCalls.single.params['models'] as Map;
      final saved = savedModels['Unknown Model'] as Map;
      expect(saved['modelId'], 'unknown-model');
      expect(saved['profile'], 'custom/model-a');
      expect(saved.containsKey('contextWindowTokens'), isFalse);
      expect(saved.containsKey('maxOutputTokens'), isFalse);
    },
  );
}

class _TestConnection implements DaemonConnection {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
