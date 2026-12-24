import 'dart:io';
import 'dart:ui' as ui;

import 'package:dwo_desktop/design/components/dwo_popup.dart';
import 'package:dwo_desktop/design/components/dwo_button.dart';
import 'package:dwo_desktop/design/components/dwo_row.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/page/model_detail_page.dart';
import 'package:dwo_desktop/features/settings/page/provider_detail_page.dart';
import 'package:dwo_desktop/features/settings/state/settings_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';

const _model = ModelEntry(
  label: 'qwen3.8-max',
  requestId: 'qwen3.8-max',
  context: '1000000',
  maxOutput: '65536',
  sideTools: ['web_search'],
  efforts: ['low', 'high'],
  defaultEffort: 'high',
);
const _family = ModelFamilyEntry(
  label: 'qwen',
  modelCount: 1,
  models: [_model],
);
final _catalog = <String, Object?>{
  'families': {
    'qwen': {
      'models': {
        _model.requestId: {
          'contextWindowTokens': 1000000,
          'maxOutputTokens': 65536,
          'reasoning': {'efforts': _model.efforts, 'default': 'high'},
        },
      },
    },
  },
};

void main() {
  setUpAll(loadDwoFonts);

  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    Brightness brightness = Brightness.light,
    GlobalKey? capture,
  }) async {
    tester.view.physicalSize = const Size(1200, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsControllerProvider.overrideWith(
            () => SettingsController(
              fixture: const SettingsSnapshot(modelFamilies: [_family]),
              catalogWireFixture: _catalog,
            ),
          ),
        ],
        child: MaterialApp(
          theme: dwoMaterialTheme(brightness),
          builder: (context, page) => RepaintBoundary(
            key: capture,
            child: Material(type: MaterialType.transparency, child: page!),
          ),
          home: Builder(
            builder: (context) => Scaffold(
              backgroundColor: context.dwo.surface,
              body: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(child: SizedBox(width: 800, child: child)),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Widget editor({
    bool family = true,
    List<String> tools = const ['web_search', 'web_extractor'],
    List<String> providerHostedTools = const ['web_search'],
    bool clearTools = false,
    Future<bool> Function(String, Map<String, Object?>)? save,
  }) {
    final draft = ModelEditDraft(
      _model,
      family: family,
      raw: family
          ? const {}
          : {
              'modelId': _model.requestId,
              'profile': 'qwen/${_model.requestId}',
              if (!clearTools) 'hostedTools': _model.sideTools,
            },
    );
    if (clearTools) draft.value.remove('hostedTools');
    return StatefulBuilder(
      builder: (context, setState) => Column(
        children: [
          ModelEditorFields(
            draft: draft,
            family: family,
            hostedToolOptions: tools,
            providerHostedTools: clearTools ? const [] : providerHostedTools,
            families: const [_family],
            onChanged: () => setState(() {}),
          ),
          DwoButton(
            label: '保存',
            onPressed: () => save?.call(draft.name, draft.value),
          ),
        ],
      ),
    );
  }

  testWidgets(
    'model tools can be added per provider model and empty list explains where to add',
    (tester) async {
      await pump(tester, editor(family: false));
      expect(find.text('工具调用'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('model-select-供应商工具')));
      await tester.pumpAndSettle();
      final drawer = find.byKey(const ValueKey('capability-drawer-tools'));
      expect(drawer, findsOneWidget);
      expect(
        find.descendant(of: drawer, matching: find.text('web_search')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: drawer, matching: find.text('web_extractor')),
        findsOneWidget,
      );
      expect(find.text('file_search'), findsNothing);
      expect(find.text('code_interpreter'), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('hosted-tool-input')),
        'custom_search',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: drawer, matching: find.text('custom_search')),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox());
      await pump(
        tester,
        editor(
          family: false,
          tools: [],
          providerHostedTools: const [],
          clearTools: true,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('model-select-供应商工具')));
      await tester.pumpAndSettle();
      expect(find.text('还没有供应商工具，可在下方添加'), findsOneWidget);
    },
  );

  testWidgets(
    'reasoning options and removing the default saves a valid grouped fallback',
    (tester) async {
      Map<String, Object?>? saved;
      await pump(
        tester,
        editor(
          family: true,
          save: (_, value) async {
            saved = value;
            return false;
          },
        ),
      );
      await tester.tap(find.byKey(const ValueKey('model-select-支持的推理强度')));
      await tester.pumpAndSettle();
      for (final effort in reasoningOptions) {
        expect(find.byKey(ValueKey('effort-chip-$effort')), findsOneWidget);
      }
      expect(find.text('minimal'), findsNothing);
      expect(find.text('none'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('effort-chip-high')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('保存'));
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      final reasoning = saved!['reasoning'] as Map?;
      expect(reasoning?['efforts'], ['low']);
      expect(reasoning?['default'], 'low');
      expect(saved!.containsKey('reasoningEfforts'), isFalse);
      expect(saved!.containsKey('defaultReasoningEffort'), isFalse);
      expect(saved!['capabilities'], isNot(contains('toolCalls')));
    },
  );

  testWidgets('family model editor hides server tools and saves clean intrinsic spec', (
    tester,
  ) async {
    Map<String, Object?>? saved;
    await pump(
      tester,
      ModelCatalogDialog.family(
        entry: _family,
        onSave: (_, spec) async {
          saved = spec;
          return false;
        },
      ),
    );
    await tester.tap(find.text('qwen3.8-max'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('model-select-供应商工具')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('model-select-图像输入')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('modality-chip-image')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(saved!.containsKey('hostedTools'), isFalse);
    final savedModel = (saved!['models'] as Map)['qwen3.8-max'] as Map;
    expect(savedModel.containsKey('hostedTools'), isFalse);
    expect((savedModel['capabilities'] as Map)['image'], isTrue);
  });

  testWidgets(
    'bottom choice opens above and large menus stay scrollable inside the window',
    (tester) async {
      tester.view.physicalSize = const Size(480, 240);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      String? selected;
      await tester.pumpWidget(
        MaterialApp(
          theme: dwoMaterialTheme(Brightness.light),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomRight,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: DwoChoice(
                  options: List.generate(30, (i) => 'option-$i'),
                  value: 'option-0',
                  onSelected: (value) => selected = value,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byType(DwoChoice));
      await tester.pumpAndSettle();
      final rect = tester.getRect(find.byType(DwoPopupPanel));
      expect(rect.top, greaterThanOrEqualTo(12));
      expect(
        rect.bottom,
        lessThan(tester.getTopLeft(find.byType(DwoChoice)).dy),
      );
      expect(rect.right, lessThanOrEqualTo(468));
      await tester.drag(find.byType(DwoPopupPanel), const Offset(0, -1600));
      await tester.pumpAndSettle();
      await tester.tap(find.text('option-29'));
      await tester.pumpAndSettle();
      expect(selected, 'option-29');
      expect(tester.takeException(), isNull);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets('family visual review ${brightness.name}', (tester) async {
      final capture = GlobalKey();
      await pump(
        tester,
        ModelCatalogDialog.family(
          entry: _family,
          onSave: (_, _) async => false,
        ),
        brightness: brightness,
        capture: capture,
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('qwen3.8-max').first);
      await tester.pumpAndSettle();
      for (final open in [false, true]) {
        if (open) {
          await tester.tap(find.byKey(const ValueKey('model-select-支持的推理强度')));
          await tester.pumpAndSettle();
        }
        final boundary =
            capture.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        await tester.runAsync(() async {
          final image = await boundary.toImage();
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          image.dispose();
          final file = File(
            '.tmp/model-popup-20261023/screenshots/family-${brightness.name}${open ? '-dropdown' : ''}.png',
          );
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes!.buffer.asUint8List());
        });
      }
    });
  }
}
