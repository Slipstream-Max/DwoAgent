import 'package:dwo_desktop/design/components/dwo_surface.dart';
import 'package:dwo_desktop/design/components/dwo_control.dart';
import 'package:dwo_desktop/design/components/dwo_button.dart';
import 'package:dwo_desktop/design/components/dwo_model_label.dart';
import 'package:dwo_desktop/design/components/dwo_model_menu_list.dart';
import 'package:dwo_desktop/design/components/dwo_popup.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_typography.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/channels/page/channels_page.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/page/provider_detail_page.dart';
import 'package:dwo_desktop/features/settings/page/settings_page.dart';
import 'package:dwo_desktop/features/settings/state/archived_sessions.dart';
import 'package:dwo_desktop/features/settings/state/settings_controller.dart';
import 'package:dwo_desktop/features/settings/widget/settings_detail.dart';
import 'package:dwo_desktop/features/speech/local_speech.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'support/dwo_fonts.dart';
import 'support/fake_speech.dart';
import 'support/management_fixtures.dart';
import 'support/shell_fixtures.dart';

/// 设置页（`04 Settings`）的行为。
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  late ProviderContainer container;

  SettingsSnapshot snapshot() =>
      container.read(settingsControllerProvider).asData!.value;

  Finder modelValue(String name, String effort) => find.byWidgetPredicate(
    (w) => w is DwoModelLabel && w.name == name && w.effort == effort,
    description: '$name $effort',
  );

  Finder fontSizeValue(String label, int size) => find.descendant(
    of: find.ancestor(of: find.text(label), matching: find.byType(Row)).first,
    matching: find.text('$size'),
  );

  /// 归档页 fixture：两条，时间差固定（黄金图里是稳定的 `3 小时前` / `4 天前`）。
  List<ArchivedSessionEntry> archivedSessionsFixture() {
    final now = DateTime.now().millisecondsSinceEpoch;
    return [
      ArchivedSessionEntry(
        id: 'session-archived-1',
        title: '旧版对齐修复讨论',
        updatedAtMs: now - const Duration(hours: 3).inMilliseconds,
      ),
      ArchivedSessionEntry(
        id: 'session-archived-2',
        title: '压缩策略草稿',
        updatedAtMs: now - const Duration(days: 4).inMilliseconds,
      ),
    ];
  }

  /// [overrides] 不传就是默认那套 [managementGuiFixtureOverrides]；要换某组
  /// fixture（比如设置控制器）就整份传进来 —— riverpod 不许同一个 provider
  /// 被覆盖两次。
  Future<void> pumpShell(
    WidgetTester tester, {
    List<Override>? overrides,
    List<ArchivedSessionEntry>? archived,
  }) async {
    resetManagementCommandCalls();
    container = ProviderContainer(
      overrides: [
        ...(overrides ?? managementGuiFixtureOverrides),
        archivedSessionsProvider.overrideWith(
          (ref) => archived ?? archivedSessionsFixture(),
        ),
      ],
    );
    addTearDown(container.dispose);

    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const ShellPage(),
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// 左下角「本机」→ `Popup · User Menu` → 那颗 `Settings`。
  Future<void> openSettings(WidgetTester tester) async {
    await tester.tap(find.text('本机'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
  }

  /// 「辅助任务」默认收起，展开后可选择各项模型。
  Future<void> expandAuxiliaryTasks(WidgetTester tester) async {
    final more = find.text('更多');
    await tester.ensureVisible(more);
    await tester.pumpAndSettle();
    await tester.tap(more);
    await tester.pumpAndSettle();
  }

  /// 往某行右边的输入框里打字（`SettingsInputRow` 的可编辑态）。
  Future<void> enterRowValue(
    WidgetTester tester,
    String label,
    String value,
  ) async {
    final mapped = switch (label) {
      '请求的 ID' => '请求 ID',
      '模型名称' => 'Model ID',
      '压缩比例' => '压缩阈值',
      _ => label,
    };
    final row = find.byKey(ValueKey('field-$mapped'), skipOffstage: false);
    final effectiveRow = row.evaluate().isNotEmpty
        ? row
        : find.byWidgetPredicate(
            (w) => w is SettingsInputRow && w.label == label,
            skipOffstage: false,
          );
    final field = find.descendant(
      of: effectiveRow,
      matching: find.byType(TextField, skipOffstage: false),
      skipOffstage: false,
    );
    await tester.ensureVisible(field.first);
    await tester.enterText(field.first, value);
    await tester.pumpAndSettle();
  }

  testWidgets('本地语音输入直接从设置侧栏打开，无需启动录音或下载', (tester) async {
    final speech = FakeSpeech(installed: false);
    await pumpShell(
      tester,
      overrides: [
        ...managementGuiFixtureOverrides,
        localSpeechProvider.overrideWithValue(speech),
      ],
    );
    await openSettings(tester);
    await tester.tap(find.text('本地语音输入'));
    await tester.pumpAndSettle();
    expect(
      container.read(shellControllerProvider).settingsSection,
      SettingsSection.speech,
    );
    expect(find.text('选择文件夹'), findsOneWidget);
    expect(find.text('选择压缩包'), findsOneWidget);
    expect(speech.downloads, 0);
    expect(speech.take, isNull);
  });

  testWidgets('设置：用户菜单进入「常规」，也可从侧栏进入「关于」', (tester) async {
    await pumpShell(tester);
    await openSettings(tester);

    expect(
      container.read(shellControllerProvider).settingsSection,
      SettingsSection.general,
    );
    // 所有设置分区都应出现在侧栏中。
    for (final section in SettingsSection.values) {
      expect(find.text(section.label), findsWidgets);
    }
    // 页标题就是当前分区名，不再统一写「设置」。
    expect(find.text('设置'), findsNothing);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            widget.data == SettingsSection.general.label &&
            widget.style?.fontSize == DwoText.pageTitleLarge.fontSize,
      ),
      findsOneWidget,
    );
    // 设置侧栏跟主侧栏同一套：左边一颗 16 的 Lucide 图标，再是文字。
    for (final icon in [
      FLucideIcons.settings2,
      FLucideIcons.boxes,
      FLucideIcons.plug,
      FLucideIcons.chartColumn,
      FLucideIcons.hardDrive,
      FLucideIcons.info,
    ]) {
      expect(
        find.descendant(
          of: find.byType(ShellSidebar),
          matching: find.byIcon(icon),
        ),
        findsOneWidget,
        reason: '设置侧栏图标：$icon',
      );
    }
    // 「常规」这一块的三组。
    for (final label in [
      '外观',
      '主题',
      '界面字号',
      '聊天字号',
      '恢复默认字号',
      '通用',
      '策略模式',
      '默认模型',
      '子会话模型',
      '辅助任务',
      '压缩触发比例',
      '后台压缩',
      '上下文',
      '日志',
      '日志级别',
      '日志保留天数',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    // 值走稿子那几档。
    expect(
      fontSizeValue('界面字号', SettingsSnapshot.defaultUiFontSize),
      findsOneWidget,
    );
    expect(
      fontSizeValue('聊天字号', SettingsSnapshot.defaultChatFontSize),
      findsOneWidget,
    );
    expect(modelValue('openai/gpt-5.6-sol', 'High'), findsOneWidget);
    expect(find.text('14 天'), findsOneWidget);
    expect(find.text('跟随会话'), findsOneWidget);
    expect(find.text('无'), findsNothing);

    await tester.tap(find.text('关于'));
    await tester.pumpAndSettle();
    expect(
      container.read(shellControllerProvider).settingsSection,
      SettingsSection.about,
    );
    expect(find.text('立即检查更新'), findsOneWidget);
  });

  testWidgets('设置：后台压缩开关落到 model.set_default', (tester) async {
    await pumpShell(tester);
    await openSettings(tester);

    final toggle = find.byKey(const ValueKey('background-compaction'));
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();

    expect(managementCommandCalls.last.method, 'config.set');
    expect(
      (managementCommandCalls.last.params['context']
          as Map)['backgroundCompaction'],
      true,
    );
    expect(snapshot().backgroundCompaction, true);
    expect(snapshot().backgroundCompactionLeadTokens, 20000);
  });

  testWidgets('设置：压缩触发比例每次 ±5 个百分点', (tester) async {
    await pumpShell(tester);
    await openSettings(tester);

    // 「压缩触发比例」那行右边的步进器（页面里还有字号和日志天数两颗）。
    final ratio = find.descendant(
      of: find
          .ancestor(of: find.text('压缩触发比例'), matching: find.byType(Row))
          .first,
      matching: find.byType(DwoStepper),
    );
    await tester.ensureVisible(ratio);
    await tester.pumpAndSettle();

    // fixture 是 0.5，所以这一格显示 50%。
    expect(find.text('50%'), findsOneWidget);
    await tester.tap(
      find.descendant(of: ratio, matching: find.byIcon(FLucideIcons.plus)),
    );
    await tester.pumpAndSettle();
    expect(
      (managementCommandCalls.last.params['context']
          as Map)['compactionTriggerRatio'],
      0.55,
    );
    expect(snapshot().compressRatio, closeTo(0.55, 1e-9));
    expect(find.text('55%'), findsOneWidget);

    await tester.tap(
      find.descendant(of: ratio, matching: find.byIcon(FLucideIcons.minus)),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: ratio, matching: find.byIcon(FLucideIcons.minus)),
    );
    await tester.pumpAndSettle();
    expect(snapshot().compressRatio, closeTo(0.45, 1e-9));
  });

  testWidgets('设置：辅助任务默认收起，更多展开标题生成与会话预测', (tester) async {
    await pumpShell(tester);
    await openSettings(tester);

    expect(find.text('标题生成'), findsNothing);
    expect(find.text('会话预测'), findsNothing);
    expect(find.text('会话脉络'), findsNothing);

    final more = find.text('更多');
    expect(more, findsOneWidget);
    await tester.ensureVisible(more);
    await tester.pumpAndSettle();
    await tester.tap(more);
    await tester.pumpAndSettle();

    expect(find.text('标题生成'), findsOneWidget);
    expect(find.text('会话预测'), findsOneWidget);
    expect(find.text('收起'), findsOneWidget);

    await tester.tap(find.text('收起'));
    await tester.pumpAndSettle();
    expect(find.text('标题生成'), findsNothing);
  });

  /// 卡片 / 输入框的包边按 DPR 反算成**一条物理像素**，跟聊天页的
  /// diff / 终端框同一档；不跟着 2× 屏一起变成 2 物理像素。
  testWidgets('设置：卡片包边固定 1 物理像素', (tester) async {
    await pumpShell(tester);
    await openSettings(tester);

    final card = find.byType(DwoGlassCard).first;
    final widths = tester
        .widgetList<DecoratedBox>(
          find.descendant(of: card, matching: find.byType(DecoratedBox)),
        )
        .map((box) => (box.decoration as BoxDecoration).border)
        .whereType<Border>()
        .map((border) => border.top.width);

    expect(widths, contains(0.5));
  });

  /// 「默认模型」行写的是模型目录里的显示名（不是 `provider/model` id），
  /// 后面跟目录里的推理档位名。
  testWidgets('设置：默认模型行显示目录里的名字', (tester) async {
    await pumpShell(
      tester,
      // 目录里有显示名：行上要写成名字。
      overrides: managementGuiFixtures(
        settings: () => FixtureSettingsController(
          fixture: managementSettingsFixture,
          providersWireFixture: managementProvidersWire(),
          catalogWireFixture: managementCatalogWire(),
          availableModelsFixture: const [
            {
              'id': 'openai/gpt-5.6-sol',
              'name': 'GPT 5.6 Sol',
              'provider': 'openai',
              'reasoning': [
                {'id': 'high', 'name': 'High'},
              ],
            },
          ],
        ),
      ),
    );
    await openSettings(tester);

    final value = modelValue('GPT 5.6 Sol', 'High');
    final name = find.descendant(of: value, matching: find.text('GPT 5.6 Sol'));
    final effort = find.descendant(of: value, matching: find.text('High'));
    final colors = tester.element(value).dwo;
    final style = tester.widget<Text>(name).style!;
    expect(style.fontWeight, FontWeight.w600);
    expect(style.fontSize, 13);
    expect(style.color, colors.textPrimary);
    expect(tester.widget<Text>(effort).style!.color, colors.textSecondary);
    expect(tester.getTopLeft(effort).dx - tester.getTopRight(name).dx, 4);
    expect(tester.widget<DwoModelLabel>(value).open, isFalse);

    // 档位与名称共用原来的桌面浮层入口。
    await tester.tap(effort);
    await tester.pumpAndSettle();
    expect(tester.widget<DwoModelLabel>(value).open, isTrue);
    expect(
      find.descendant(
        of: find.byType(DwoPopupPanel),
        matching: find.text('GPT 5.6 Sol'),
      ),
      findsNWidgets(2),
    );
  });

  testWidgets('窄窗口省略长模型名，保留推理档位且两行右侧对齐', (tester) async {
    const longName = 'DeepSeek V4.1 Flash Research Preview Extended Context';
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(490, 420);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: managementGuiFixtures(
          settings: () => FixtureSettingsController(
            fixture: managementSettingsFixture.copyWith(
              defaultModel: longName,
              defaultReasoning: 'max',
              subagentModel: 'Flash',
              subagentReasoning: 'low',
            ),
          ),
        ),
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.light),
          home: const Scaffold(
            body: SettingsPage(
              section: SettingsSection.general,
              generalPanel: SettingsGeneralPanel.models,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      tester.widget<Text>(find.text(longName)).overflow,
      TextOverflow.ellipsis,
    );
    expect(find.text('Max').hitTestable(), findsOneWidget);
    expect(
      tester.getTopRight(modelValue(longName, 'Max')).dx,
      tester.getTopRight(modelValue('Flash', 'Low')).dx,
    );
  });

  testWidgets('默认模型切换到无推理档位的模型会清空旧值，切回时使用模型默认档位', (tester) async {
    await pumpShell(
      tester,
      overrides: managementGuiFixtures(
        settings: () => FixtureSettingsController(
          fixture: managementSettingsFixture.copyWith(
            defaultModel: 'deepseek/deepseek-v4-pro',
            defaultReasoning: 'high',
          ),
          providersWireFixture: managementProvidersWire(),
          catalogWireFixture: managementCatalogWire(),
          availableModelsFixture: const [
            {
              'id': 'deepseek/deepseek-v4-pro',
              'name': 'DeepSeek V4 Pro',
              'provider': 'deepseek',
              'reasoning': [
                {'id': 'low', 'name': 'Low'},
                {'id': 'high', 'name': 'High'},
              ],
              'defaultReasoning': 'high',
            },
            {
              'id': 'mistral/codestral-latest',
              'name': 'Codestral',
              'provider': 'mistral',
              'reasoning': [],
              'defaultReasoning': 'auto',
            },
          ],
        ),
      ),
    );
    await openSettings(tester);

    Future<void> switchModel(String current, String effort, String next) async {
      await tester.tap(modelValue(current, effort));
      await tester.pumpAndSettle();
      await tester.tap(
        find
            .descendant(
              of: find.byType(DwoPopupPanel),
              matching: find.text(current),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(next));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(8, 8));
      await tester.pumpAndSettle();
      expect(managementCommandCalls.last.method, 'config.set');
    }

    await switchModel('DeepSeek V4 Pro', 'High', 'Codestral');
    expect(managementCommandCalls.last.params['models'], {
      'default': {'model': 'mistral/codestral-latest', 'reasoning': null},
    });
    expect(snapshot().defaultReasoning, isEmpty);

    await switchModel('Codestral', '', 'DeepSeek V4 Pro');
    expect(managementCommandCalls.last.params['models'], {
      'default': {'model': 'deepseek/deepseek-v4-pro', 'reasoning': 'high'},
    });
    expect(snapshot().defaultReasoning, 'high');
  });

  /// 子代理选择模型，再切回跟随会话会清除覆盖。
  testWidgets('设置：子代理模型行写入 model.set_subagent', (tester) async {
    await pumpShell(
      tester,
      overrides: managementGuiFixtures(
        settings: () => FixtureSettingsController(
          fixture: managementSettingsFixture,
          providersWireFixture: managementProvidersWire(),
          catalogWireFixture: managementCatalogWire(),
          availableModelsFixture: const [
            {
              'id': 'deepseek/deepseek-v4-pro',
              'name': 'DeepSeek V4 Pro',
              'provider': 'deepseek',
              'reasoning': [
                {'id': 'high', 'name': 'High'},
              ],
            },
            {
              'id': 'deepseek/deepseek-flash',
              'name': 'DeepSeek Flash',
              'provider': 'deepseek',
              'reasoning': [
                {'id': 'low', 'name': 'Low'},
              ],
            },
          ],
        ),
      ),
    );
    await openSettings(tester);

    await tester.ensureVisible(find.byKey(const ValueKey('mode-subagent')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mode-subagent')));
    await tester.pumpAndSettle();
    await tester.tap(
      find
          .descendant(
            of: find.byType(DwoPopupPanel),
            matching: find.text('选择模型'),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.byType(DwoPopupPanel), findsOneWidget);
    expect(find.text('搜索模型'), findsOneWidget);
    await tester.tap(find.text('DeepSeek Flash'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();

    final saved = managementCommandCalls.last;
    expect(saved.method, 'config.set');
    expect(
      ((saved.params['models'] as Map)['subagent'] as Map)['model'],
      'deepseek/deepseek-flash',
    );
    expect(
      ((saved.params['models'] as Map)['subagent'] as Map)['reasoning'],
      'low',
    );
    expect(snapshot().subagentModel, 'deepseek/deepseek-flash');
    expect(modelValue('DeepSeek Flash', 'Low'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('mode-subagent')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(DwoPopupPanel),
        matching: find.text('跟随会话'),
      ),
    );
    await tester.pumpAndSettle();

    final cleared = managementCommandCalls.last;
    expect(cleared.method, 'config.set');
    expect((cleared.params['models'] as Map)['subagent'], isNull);
    expect(snapshot().subagentModel, '');
    expect(find.text('跟随会话'), findsWidgets);
  });

  /// 模型列表长了以后，每次点开都停在当前模型上，而不是从顶部开始。
  testWidgets('设置：模型选择器打开时停在当前模型', (tester) async {
    final models = [
      for (var i = 0; i < 24; i++)
        {
          'id': 'demo/model-$i',
          'name': 'Model $i',
          'provider': 'demo',
          'reasoning': [
            {'id': 'low', 'name': 'Low'},
          ],
        },
    ];
    await pumpShell(
      tester,
      overrides: managementGuiFixtures(
        settings: () => FixtureSettingsController(
          fixture: managementSettingsFixture.copyWith(
            subagentModel: 'demo/model-20',
            subagentReasoning: 'low',
          ),
          providersWireFixture: managementProvidersWire(),
          catalogWireFixture: managementCatalogWire(),
          availableModelsFixture: models,
        ),
      ),
    );
    await openSettings(tester);

    await tester.ensureVisible(find.byKey(const ValueKey('mode-subagent')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mode-subagent')));
    await tester.pumpAndSettle();
    // 面板底行写着当前模型名，点它滑进模型列表。
    await tester.tap(
      find
          .descendant(
            of: find.byType(DwoPopupPanel),
            matching: find.text('Model 20'),
          )
          .first,
    );
    await tester.pumpAndSettle();

    final listScrollable = find
        .descendant(
          of: find.byType(DwoPopupPanel),
          matching: find.byType(Scrollable),
        )
        .last;
    expect(
      tester.state<ScrollableState>(listScrollable).position.pixels,
      greaterThan(0),
    );
  });

  /// 设置卡片里的分隔线和行内容使用同一左右内距。
  testWidgets('设置：卡片里的分隔线与行内容对齐', (tester) async {
    await pumpShell(tester);
    await openSettings(tester);

    final card = find.byType(DwoGlassCard).first;
    final divider = find
        .descendant(of: card, matching: find.byType(DwoDivider))
        .first;
    final line = find.descendant(
      of: divider,
      matching: find.byType(ColoredBox),
    );

    final cardRect = tester.getRect(card);
    final lineRect = tester.getRect(line);
    expect(lineRect.left - cardRect.left, DwoMetrics.settingsRowInset);
    expect(cardRect.right - lineRect.right, DwoMetrics.settingsRowInset);
    expect(
      tester.getTopLeft(find.text('主题')).dx - tester.getTopLeft(card).dx,
      DwoMetrics.settingsRowInset,
    );
  });

  testWidgets('设置：字号那颗步进器改的是状态，也写回 settings', (tester) async {
    await pumpShell(tester);
    await openSettings(tester);

    expect(snapshot().uiFontSize, SettingsSnapshot.defaultUiFontSize);

    // 「界面字号」那行右边那颗 `+`（`−` / `+` 依次是两颗，取该行的）。
    final row = find.ancestor(
      of: find.text('界面字号'),
      matching: find.byType(Row),
    );
    await tester.tap(
      find.descendant(of: row.first, matching: find.byIcon(FLucideIcons.plus)),
    );
    await tester.pumpAndSettle();
    expect(snapshot().uiFontSize, SettingsSnapshot.defaultUiFontSize + 1);
    expect(
      fontSizeValue('界面字号', SettingsSnapshot.defaultUiFontSize + 1),
      findsOneWidget,
    );

    // 「恢复默认字号」同步重置设置和输入框。
    await tester.tap(find.byIcon(FLucideIcons.rotateCcw));
    await tester.pumpAndSettle();
    expect(snapshot().uiFontSize, SettingsSnapshot.defaultUiFontSize);
    expect(
      fontSizeValue('界面字号', SettingsSnapshot.defaultUiFontSize),
      findsOneWidget,
    );
  });

  testWidgets('设置：预测可跟随会话或选择模型和思维档位', (tester) async {
    await pumpShell(
      tester,
      overrides: managementGuiFixtures(
        settings: () => FixtureSettingsController(
          fixture: managementSettingsFixture,
          providersWireFixture: managementProvidersWire(),
          catalogWireFixture: managementCatalogWire(),
          availableModelsFixture: const [
            {
              'id': 'deepseek/deepseek-flash',
              'name': 'DeepSeek Flash',
              'provider': 'deepseek',
              'defaultReasoning': 'low',
              'reasoning': [
                {'id': 'low', 'name': 'Low'},
                {'id': 'max', 'name': 'Max'},
              ],
            },
          ],
        ),
      ),
    );
    await openSettings(tester);

    await expandAuxiliaryTasks(tester);
    expect(snapshot().inputPredictionEnabled, isFalse);
    expect(find.text('会话预测'), findsOneWidget);
    expect(find.text('预测模型'), findsNothing);
    await tester.ensureVisible(find.byKey(const ValueKey('mode-prediction')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mode-prediction')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(DwoPopupPanel),
        matching: find.text('跟随会话'),
      ),
    );
    await tester.pumpAndSettle();
    expect(snapshot().inputPredictionEnabled, isTrue);
    expect(snapshot().inputPredictionModel, isEmpty);

    await tester.tap(find.byKey(const ValueKey('mode-prediction')));
    await tester.pumpAndSettle();
    await tester.tap(
      find
          .descendant(
            of: find.byType(DwoPopupPanel),
            matching: find.text('选择模型'),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.byType(DwoPopupPanel), findsOneWidget);
    expect(find.text('搜索模型'), findsOneWidget);
    await tester.tap(find.text('DeepSeek Flash'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Max'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();

    expect(snapshot().inputPredictionModel, 'deepseek/deepseek-flash');
    expect(snapshot().inputPredictionReasoning, 'max');
    expect(modelValue('DeepSeek Flash', 'Max'), findsOneWidget);
  });

  testWidgets('设置：标题关闭和标题模型会保存到 daemon', (tester) async {
    await pumpShell(
      tester,
      overrides: managementGuiFixtures(
        settings: () => FixtureSettingsController(
          fixture: managementSettingsFixture,
          availableModelsFixture: const [
            {
              'id': 'deepseek/deepseek-flash',
              'name': 'DeepSeek Flash',
              'provider': 'deepseek',
              'defaultReasoning': 'low',
              'reasoning': [
                {'id': 'low', 'name': 'Low'},
              ],
            },
          ],
        ),
      ),
    );
    await openSettings(tester);

    await expandAuxiliaryTasks(tester);
    await tester.tap(find.byKey(const ValueKey('mode-title')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(DwoPopupPanel),
        matching: find.text('无（截取前 10 字）'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      (managementCommandCalls.last.params['models']
          as Map)['titleGenerationEnabled'],
      false,
    );
    expect(snapshot().titleGenerationEnabled, false);

    await tester.tap(find.byKey(const ValueKey('mode-title')));
    await tester.pumpAndSettle();
    await tester.tap(
      find
          .descendant(
            of: find.byType(DwoPopupPanel),
            matching: find.text('选择模型'),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.byType(DwoPopupPanel), findsOneWidget);
    expect(find.text('搜索模型'), findsOneWidget);
    await tester.tap(find.text('DeepSeek Flash'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(
      ((managementCommandCalls.last.params['models'] as Map)['title']
          as Map)['model'],
      'deepseek/deepseek-flash',
    );
    expect(snapshot().titleGenerationEnabled, true);
  });

  testWidgets('设置：Provider 与连接正文', (tester) async {
    await pumpShell(tester);
    await openSettings(tester);

    Future<void> tapSection(SettingsSection section) async {
      await tester.tap(find.text(section.label).first);
      await tester.pumpAndSettle();
    }

    await tapSection(SettingsSection.providers);
    expect(find.byKey(const ValueKey('providers-tab')), findsOneWidget);
    expect(find.byKey(const ValueKey('families-tab')), findsOneWidget);
    expect(find.text('deepseek'), findsOneWidget);
    expect(find.text('新建'), findsOneWidget);

    await tapSection(SettingsSection.connection);
    expect(find.text('远程 WebSocket'), findsOneWidget);
    // 本地 IPC 那行没用了，已经去掉。
    expect(find.text('本地 IPC'), findsNothing);
    expect(find.text('IP 模式'), findsOneWidget);
    expect(find.text('7878'), findsOneWidget);
    expect(find.text('Token'), findsOneWidget);
    expect(find.text('••••••••'), findsOneWidget);
    expect(find.text('connection-token-fixture'), findsNothing);
  });

  testWidgets('设置：WebSocket 关着时只留开关，不显示地址和 Token', (tester) async {
    final settings = managementSettingsFixture.copyWith(wsEnabled: false);
    await pumpShell(
      tester,
      overrides: managementGuiFixtures(
        settings: () => FixtureSettingsController(fixture: settings),
      ),
    );
    await openSettings(tester);
    await tester.tap(find.text(SettingsSection.connection.label).first);
    await tester.pumpAndSettle();

    expect(find.text('远程 WebSocket'), findsOneWidget);
    expect(find.text('访问范围'), findsNothing);
    expect(find.text('Token'), findsNothing);
  });

  testWidgets('设置：Token 默认遮蔽，点击眼睛显示或隐藏，复制始终使用真值', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await pumpShell(tester);
    await openSettings(tester);
    await tester.tap(find.text(SettingsSection.connection.label).first);
    await tester.pumpAndSettle();

    expect(find.text('connection-token-fixture'), findsNothing);
    expect(find.text('••••••••'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('toggle-websocket-token')));
    await tester.pumpAndSettle();
    expect(find.text('connection-token-fixture'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('toggle-websocket-token')));
    await tester.pumpAndSettle();
    expect(find.text('connection-token-fixture'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('copy-Token')));
    await tester.pumpAndSettle();

    expect(copied, ['connection-token-fixture']);
  });

  testWidgets('连接范围沿用侧栏动画，保存后仍保留同一个控件', (tester) async {
    await pumpShell(tester);
    await openSettings(tester);
    await tester.tap(find.text(SettingsSection.connection.label).first);
    await tester.pumpAndSettle();
    final control = find.byType(DwoSegmented<WebsocketMode>);
    final original = tester.element(control);
    final local = find.descendant(
      of: control,
      matching: find.byWidgetPredicate(
        (w) => w is DwoSegment && w.label == '仅本机',
      ),
    );
    final lan = find.descendant(
      of: control,
      matching: find.byWidgetPredicate(
        (w) => w is DwoSegment && w.label == '局域网',
      ),
    );
    final expanded = tester.getSize(local).width;
    expect(
      tester.getTopLeft(lan).dx - tester.getTopRight(local).dx,
      closeTo(5, .01),
    );
    await tester.tap(lan);
    await tester.pumpAndSettle();
    expect(managementCommandCalls, isEmpty);
    await tester.pump(const Duration(seconds: 5));
    await tester.tap(find.byKey(const ValueKey('confirm-lan-mode')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final middle = tester.getSize(local).width;
    await tester.pumpAndSettle();
    expect(identical(tester.element(control), original), isTrue);
    expect(middle, greaterThan(tester.getSize(local).width));
    expect(middle, lessThan(expanded));
    expect(
      tester.getTopLeft(lan).dx - tester.getTopRight(local).dx,
      closeTo(5, .01),
    );
    expect(snapshot().wsMode, WebsocketMode.lan);
    expect(managementCommandCalls.last.method, 'websocket.set');
    expect(managementCommandCalls.last.params, {'mode': 'lan'});
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置：供应商弹窗中的模型卡片展开和收起', (tester) async {
    await pumpShell(tester);
    await openSettings(tester);
    await tester.tap(find.text(SettingsSection.providers.label).first);
    await tester.pumpAndSettle();

    // 列表里第一个是 Provider 那份 deepseek（family 那块也有一个同名）。
    await tester.tap(find.text('deepseek').first);
    await tester.pumpAndSettle();

    // `Provider Detail`：`连接` 四行 + `模型` 一节（带计数）。
    expect(find.text('名称'), findsOneWidget);
    expect(find.text('Base URL'), findsOneWidget);
    expect(find.text('认证方式'), findsNothing);
    expect(find.text('API Key'), findsOneWidget);
    expect(find.text('已配置 · 输入可替换'), findsOneWidget);
    expect(find.text('新建模型'), findsOneWidget);
    expect(find.text('deepseek-v4-pro'), findsOneWidget);

    await tester.tap(find.text('deepseek-v4-pro'));
    await tester.pumpAndSettle();

    // `Provider Model Detail`：紧凑双列/三列与可展开能力抽屉，页脚保存 / 取消在。
    expect(find.text('展示名称'), findsOneWidget);
    expect(find.text('请求 ID'), findsOneWidget);
    expect(find.text('总上下文'), findsOneWidget);
    expect(find.text('最大输出'), findsOneWidget);
    expect(find.text('压缩阈值'), findsOneWidget);
    expect(find.text('基础模型'), findsNothing);
    expect(find.text('采样与 Extra Body'), findsOneWidget);
    // 「编辑配置」和 Override 弹窗那套都撤了：改完直接落 `model.upsert`。
    expect(find.text('编辑配置'), findsNothing);
    expect(find.text('Override 参数'), findsNothing);
    expect(find.text('选择参数'), findsNothing);
    expect(find.text('添加参数'), findsNothing);
    expect(find.text('保存'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);

    // 再点卡片标题，收起字段，仍在同一个弹窗。
    await tester.tap(find.text('deepseek-v4-pro').first);
    await tester.pumpAndSettle();
    expect(find.text('认证方式'), findsNothing);
    expect(find.text('API Key'), findsOneWidget);
  });

  testWidgets('设置：家族弹窗中展开模型配置', (tester) async {
    await pumpShell(tester);
    await openSettings(tester);
    await tester.tap(find.text(SettingsSection.providers.label).first);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('families-tab')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('family-deepseek')));
    await tester.pumpAndSettle();

    // 模型库家族弹窗移除冗余连接/名称卡片，标题处直接标注模型库家族。
    expect(find.text('名称'), findsNothing);
    expect(find.text('Base URL'), findsNothing);
    expect(find.text('API 环境变量'), findsNothing);
    expect(find.textContaining('模型库家族'), findsOneWidget);
    expect(find.text('deepseek-v4-pro'), findsOneWidget);

    await tester.tap(find.text('deepseek-v4-pro'));
    await tester.pumpAndSettle();

    // `Model Detail`：双列基础 + 多模态与思考两个可展开能力标签（托管工具已归属供应商）。
    expect(find.text('Model ID'), findsOneWidget);
    expect(find.text('总上下文'), findsOneWidget);
    expect(find.text('最大输出'), findsOneWidget);
    expect(find.text('工具调用'), findsNothing);
    expect(find.text('多模态'), findsOneWidget);
    expect(find.text('思考'), findsOneWidget);
    expect(find.text('托管工具'), findsNothing);

    // 模型库家族参数现在可直接编辑，保存后作为增量写入 model-extra。
    await tester.ensureVisible(find.byKey(const ValueKey('model-select-图像输入')));
    await tester.tap(find.byKey(const ValueKey('model-select-图像输入')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('capability-drawer-vision')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('modality-chip-image')), findsOneWidget);
  });

  testWidgets('设置：供应商工具按模型单独保存', (tester) async {
    await pumpShell(tester);
    await openSettings(tester);
    await tester.tap(find.text(SettingsSection.providers.label).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('provider-deepseek')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('deepseek-v4-pro'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('deepseek-v4-pro'));
    await tester.pumpAndSettle();
    final toolRow = find.byKey(const ValueKey('model-select-供应商工具'));
    await tester.ensureVisible(toolRow);
    await tester.tap(toolRow);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('hosted-tool-input')),
      'custom_search',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    final params = managementCommandCalls.last.params;
    expect(params['hostedTools'], ['deepseek_web_search', 'deepseek_read_url']);
    expect(
      ((params['models'] as Map)['deepseek-v4-pro'] as Map)['hostedTools'],
      ['custom_search'],
    );
  });

  testWidgets('设置：模型家族页不带 Base URL —— 地址归供应商', (tester) async {
    await pumpShell(tester);
    await openSettings(tester);
    await tester.tap(find.text(SettingsSection.providers.label).first);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('families-tab')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('family-deepseek')));
    await tester.pumpAndSettle();

    // 模型库家族弹窗只保留标题身份与模型列表，不带 Base URL 与只读名称框。
    expect(find.text('编辑配置'), findsNothing);
    expect(find.text('Base URL'), findsNothing);
    expect(find.text('名称'), findsNothing);
    expect(find.text('保存'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);
  });

  testWidgets('设置：新建模型家族 —— 没配模型不给保存，配好一起提交', (tester) async {
    await pumpShell(tester);
    await openSettings(tester);
    await tester.tap(find.text(SettingsSection.providers.label).first);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('families-tab')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('new-family')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('new-family')));
    await tester.pumpAndSettle();

    // 新建家族弹窗，模型先空着。
    expect(find.text('新建模型家族'), findsWidgets);
    expect(find.text('还没有模型'), findsOneWidget);

    // 名称、模型都缺：先拦名称，再拦模型；两次都不发命令。
    final before = managementCommandCalls.length;
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('名称不能为空'), findsOneWidget);

    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('catalog-name')),
        matching: find.byType(TextField),
        skipOffstage: false,
      ),
      'moonshot',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('新建模型家族至少要配置一个模型'), findsOneWidget);
    expect(managementCommandCalls.length, before);

    // 「新建模型」在弹窗中插入展开卡片，填写时不发命令。
    await tester.tap(find.text('新建模型'));
    await tester.pumpAndSettle();
    await enterRowValue(tester, '模型名称', 'moonshot-v1');
    await enterRowValue(tester, '总上下文', '131072');
    await enterRowValue(tester, '最大输出', '16384');
    // 字段留在本地草稿，最后在固定页脚统一保存。
    expect(managementCommandCalls.length, before);

    // 这次保存放行：family + 草稿模型整单提交。
    await tester.ensureVisible(find.text('保存'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final call = managementCommandCalls.last;
    expect(call.method, 'model.family.add');
    expect(call.params['family'], 'moonshot');
    final spec = call.params['spec']! as Map<String, Object?>;
    final model =
        (spec['models']! as Map<String, Object?>)['moonshot-v1']!
            as Map<String, Object?>;
    expect(model['contextWindowTokens'], 131072);
    expect(model['maxOutputTokens'], 16384);
    // 家族模型的 id 就是键：编辑页那套 Provider 专属字段别漏进来。
    expect(model.containsKey('modelId'), isFalse);
    expect(model.containsKey('profile'), isFalse);

    // 回到列表：这行 Family 出现了。
    expect(find.text('moonshot'), findsOneWidget);
    expect(snapshot().modelFamilies.last.label, 'moonshot');
  });

  testWidgets('设置：供应商页直接改 Base URL / API Key 保存，不再要「编辑配置」', (tester) async {
    await pumpShell(tester);
    await openSettings(tester);
    await tester.tap(find.text(SettingsSection.providers.label).first);
    await tester.pumpAndSettle();

    await tester.tap(find.text('deepseek').first);
    await tester.pumpAndSettle();

    // 这一屏自己就是表单：没有「编辑配置」，页脚两颗都在。
    expect(find.text('编辑配置'), findsNothing);
    expect(find.text('保存'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);

    await enterRowValue(tester, 'Base URL', 'https://api.deepseek.com/v2');
    await enterRowValue(tester, 'API Key', 'sk-test-123');

    await tester.ensureVisible(find.text('保存'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    // 后端是 merge，但 spec.models 不能为空：原样带上目录里那份。
    final call = managementCommandCalls.last;
    expect(call.method, 'provider.set');
    expect(call.params['id'], 'deepseek');
    final spec = call.params;
    expect(spec['baseUrl'], 'https://api.deepseek.com/v2');
    expect(spec['apiKey'], 'sk-test-123');
    expect(spec['apiKeyEnv'], isNull);
    expect(
      (spec['models']! as Map).keys,
      containsAll(['deepseek-v4-pro', 'deepseek-flash']),
    );

    // 回写后列表里那份跟着变。
    final provider = snapshot().providers.singleWhere(
      (p) => p.id == 'deepseek',
    );
    expect(provider.baseUrl, 'https://api.deepseek.com/v2');
    expect(provider.modelCount, 2);
  });

  testWidgets('设置：新建供应商 —— 没配模型不给保存，配好一起提交', (tester) async {
    await pumpShell(tester);
    await openSettings(tester);
    await tester.tap(find.text(SettingsSection.providers.label).first);
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byKey(const ValueKey('new-provider')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('new-provider')));
    await tester.pumpAndSettle();
    if (find
        .byKey(const ValueKey('create-custom-provider'))
        .evaluate()
        .isNotEmpty) {
      await tester.tap(find.byKey(const ValueKey('create-custom-provider')));
      await tester.pumpAndSettle();
    }

    // 新建供应商弹窗，模型先空着。
    expect(find.text('新建供应商'), findsWidgets);
    expect(find.text('还没有模型'), findsOneWidget);

    // 名称、模型都缺：先拦名称，再拦模型；两次都不发命令。
    final before = managementCommandCalls.length;
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('名称不能为空'), findsOneWidget);

    await enterRowValue(tester, '名称', 'moonshot');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('新建供应商至少要配置一个模型'), findsOneWidget);
    expect(managementCommandCalls.length, before);

    // Select a catalog model before editing the new provider entry.
    await tester.tap(find.text('新建模型'));
    await tester.pumpAndSettle();
    final catalogModel = find.descendant(
      of: find.byType(DwoPopupPanel).last,
      matching: find.text('DeepSeek Flash'),
    );
    // 面板顶部多了「自定义模型」一行，列表短了一截，先滚到目标再点。
    await tester.scrollUntilVisible(
      catalogModel,
      96,
      scrollable: find.descendant(
        of: find.byType(DwoModelMenuList).last,
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(catalogModel);
    await tester.pumpAndSettle();

    await tester.tap(find.text('DeepSeek Flash'));
    await tester.pumpAndSettle();
    await enterRowValue(tester, '展示名称', 'moonshot-v1');
    await enterRowValue(tester, '请求的 ID', 'moonshot-v1');

    expect(managementCommandCalls.length, before);

    // 这次保存放行：供应商 + 草稿模型整单提交。
    await tester.ensureVisible(find.text('保存'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    final call = managementCommandCalls.last;
    expect(call.method, 'provider.add');
    expect(call.params['id'], 'moonshot');
    final spec = call.params;
    final models = spec['models']! as Map<String, Object?>;
    final model = models['moonshot-v1']! as Map<String, Object?>;
    expect(model['modelId'], 'moonshot-v1');

    // 回到列表：这行供应商出现了。
    expect(find.text('moonshot'), findsOneWidget);
    expect(snapshot().providers.last.id, 'moonshot');
  });

  testWidgets('设置：Back to app 退回来还是原来那一页', (tester) async {
    await pumpShell(tester);
    // 先进频道页，再进设置 —— 退出来应该还在频道页。
    await tester.tap(find.text('频道'));
    await tester.pumpAndSettle();
    await openSettings(tester);
    expect(container.read(shellControllerProvider).settingsSection, isNotNull);

    await tester.tap(find.text('返回应用'));
    await tester.pumpAndSettle();

    expect(container.read(shellControllerProvider).settingsSection, isNull);
    expect(container.read(shellControllerProvider).nav, ShellNav.channels);
    expect(find.byType(ChannelsPage), findsOneWidget);
  });

  testWidgets('设置：供应商一个模型都没有时，那块给一行占位', (tester) async {
    container = ProviderContainer(overrides: managementGuiFixtureOverrides);
    addTearDown(container.dispose);
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    const empty = ProviderEntry(
      id: 'empty',
      label: 'empty',
      baseUrl: 'https://example.com/v1',
      modelCount: 0,
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: Scaffold(
            body: ModelCatalogDialog.provider(
              entry: empty,
              onSave: (_, _) async => true,
            ),
          ),
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 「模型」那节：计数 0，卡里给一行占位（不是一张空卡片）。
    expect(find.text('模型'), findsOneWidget);
    expect(find.text('0'), findsOneWidget);
    expect(find.text('还没有模型'), findsOneWidget);
  });

  /// 详情页那几屏的黄金图：`Provider Detail` / `Model Family` /
  /// `Model Detail` / `Provider Model Detail` + `Popup · Override`。
  Future<void> openProviders(WidgetTester tester) async {
    await pumpShell(tester);
    await openSettings(tester);
    await tester.tap(find.text(SettingsSection.providers.label).first);
    await tester.pumpAndSettle();
  }

  testWidgets('设置：模型家族外面只展示已修改项，全部家族收进「显示全部」弹窗', (tester) async {
    await openProviders(tester);
    await tester.tap(find.byKey(const ValueKey('families-tab')));
    await tester.pumpAndSettle();

    // 外面只展示被修改过的家族（fixture 里只有 deepseek），且无额外全量模型库大卡片，带搜索框。
    expect(find.text('config/models/model-catalog.yaml'), findsNothing);
    expect(find.byKey(const ValueKey('families-search')), findsOneWidget);
    expect(find.byKey(const ValueKey('show-all-families')), findsOneWidget);
    expect(find.byKey(const ValueKey('family-deepseek')), findsOneWidget);
    expect(find.text('已修改'), findsOneWidget);
    for (final label in ['Claude', 'Grok', 'OpenAI', 'Qwen', 'Zhipu']) {
      expect(find.text(label), findsNothing);
    }

    // 外层搜索框实时过滤已修改家族。
    await tester.enterText(
      find.byKey(const ValueKey('families-search')),
      'nonexistent',
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('family-deepseek')), findsNothing);
    expect(find.text('没有匹配的项'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('families-search')), '');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('family-deepseek')), findsOneWidget);

    // 点「显示全部」展开弹窗，看到全部内置与已修改家族并可搜索点开。
    await tester.tap(find.byKey(const ValueKey('show-all-families')));
    await tester.pumpAndSettle();
    expect(find.text('全部模型家族'), findsOneWidget);
    for (final id in [
      'claude',
      'deepseek',
      'grok',
      'openai',
      'qwen',
      'zhipu',
    ]) {
      expect(find.byKey(ValueKey('picker-$id')), findsOneWidget);
    }

    await tester.enterText(
      find.byKey(const ValueKey('catalog-picker-search')),
      'claude',
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('picker-claude')), findsOneWidget);
    expect(find.byKey(const ValueKey('picker-openai')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('picker-claude')));
    await tester.pumpAndSettle();
    expect(find.textContaining('模型库家族'), findsOneWidget);
  });

  testWidgets('设置：供应商外面只展示已配置项，全部供应商收进「显示全部」弹窗，「新建」直开自定义', (tester) async {
    await openProviders(tester);

    expect(find.byKey(const ValueKey('providers-search')), findsOneWidget);
    expect(find.byKey(const ValueKey('show-all-providers')), findsOneWidget);
    expect(find.text('deepseek'), findsOneWidget);
    for (final label in ['grok', 'openai', 'qwen', 'zhipu']) {
      expect(find.text(label), findsNothing);
    }

    // 外层搜索框实时过滤已启用供应商。
    await tester.enterText(
      find.byKey(const ValueKey('providers-search')),
      'nomatch',
    );
    await tester.pumpAndSettle();
    expect(find.text('deepseek'), findsNothing);
    expect(find.text('没有匹配的项'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('providers-search')), '');
    await tester.pumpAndSettle();
    expect(find.text('deepseek'), findsOneWidget);

    // 点「显示全部」看到全部供应商（含已配置与未配置预设）。
    await tester.tap(find.byKey(const ValueKey('show-all-providers')));
    await tester.pumpAndSettle();
    expect(find.text('全部供应商'), findsOneWidget);
    expect(find.byKey(const ValueKey('picker-deepseek')), findsOneWidget);
    for (final id in ['grok', 'openai', 'qwen', 'zhipu']) {
      expect(find.byKey(ValueKey('picker-$id')), findsOneWidget);
    }
    await tester.tap(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.byIcon(FLucideIcons.x),
      ),
    );
    await tester.pumpAndSettle();

    // 点「+ 新建」直接打开新建自定义供应商弹窗。
    await tester.tap(find.byKey(const ValueKey('new-provider')));
    await tester.pumpAndSettle();
    expect(find.text('新建供应商'), findsWidgets);
  });

  testWidgets('设置 · 显示全部供应商（黄金图）', (tester) async {
    await openProviders(tester);
    await tester.tap(find.byKey(const ValueKey('show-all-providers')));
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_settings_providers_all.png'),
    );
  }, tags: 'golden');

  testWidgets('设置 · 显示全部供应商并展开一项（黄金图）', (tester) async {
    await openProviders(tester);
    await tester.tap(find.byKey(const ValueKey('show-all-providers')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('picker-deepseek')));
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_settings_providers_all_expanded.png'),
    );
  }, tags: 'golden');

  testWidgets('设置 · 显示全部模型家族（黄金图）', (tester) async {
    await openProviders(tester);
    await tester.tap(find.byKey(const ValueKey('families-tab')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('show-all-families')));
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_settings_families_all.png'),
    );
  }, tags: 'golden');

  testWidgets('设置 · 显示全部模型家族并展开一项（黄金图）', (tester) async {
    await openProviders(tester);
    await tester.tap(find.byKey(const ValueKey('families-tab')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('show-all-families')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('picker-claude')));
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_settings_families_all_expanded.png'),
    );
  }, tags: 'golden');

  testWidgets('设置 · Provider Detail（黄金图）', (tester) async {
    await openProviders(tester);
    await tester.tap(find.text('deepseek').first);
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_settings_provider_detail.png'),
    );
  }, tags: 'golden');

  testWidgets('设置 · Model Family（黄金图）', (tester) async {
    await openProviders(tester);
    await tester.tap(find.byKey(const ValueKey('families-tab')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('deepseek').last);
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_settings_model_family.png'),
    );
  }, tags: 'golden');

  testWidgets('设置 · Model Detail（黄金图）', (tester) async {
    await openProviders(tester);
    await tester.tap(find.byKey(const ValueKey('families-tab')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('deepseek').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('deepseek-v4-pro'));
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_settings_model_detail.png'),
    );
  }, tags: 'golden');

  testWidgets('设置 · 新建模型家族（黄金图）', (tester) async {
    await openProviders(tester);
    await tester.tap(find.byKey(const ValueKey('families-tab')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('new-family')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('new-family')));
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_settings_model_family_new.png'),
    );
  }, tags: 'golden');

  testWidgets('设置 · Provider Model Detail（黄金图）', (tester) async {
    await openProviders(tester);
    await tester.tap(find.text('deepseek').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('deepseek-v4-pro'));
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_settings_provider_model_detail.png'),
    );
  }, tags: 'golden');

  testWidgets('设置 · 新建供应商（黄金图）', (tester) async {
    await openProviders(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('new-provider')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('new-provider')));
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_settings_provider_detail_new.png'),
    );
  }, tags: 'golden');

  testWidgets('设置 · 新建供应商（亮色黄金图）', (tester) async {
    container = ProviderContainer(overrides: managementGuiFixtureOverrides);
    addTearDown(container.dispose);

    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.light),
          home: const ShellPage(),
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('本机'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(SettingsSection.providers.label).first);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('new-provider')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('new-provider')));
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_settings_provider_detail_new_light.png'),
    );
  }, tags: 'golden');

  /// 各块的黄金图（`04 Settings` + `Settings Full - 常规 … 归档`）。
  Future<void> golden(
    WidgetTester tester,
    SettingsSection section,
    String file,
  ) async {
    await pumpShell(tester);
    await openSettings(tester);
    if (section != SettingsSection.general) {
      await tester.tap(find.text(section.label).first);
      await tester.pumpAndSettle();
    }
    if (section == SettingsSection.archived) {
      // 归档列表现在收在存储管理页底部，黄金图仍对准归档这一块。
      await tester.scrollUntilVisible(
        find.text('归档的会话'),
        500,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
    }
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/$file.png'),
    );
  }

  testWidgets('设置 · 常规（黄金图）', (tester) async {
    await golden(tester, SettingsSection.general, 'shell_settings_general');
  }, tags: 'golden');

  testWidgets('设置 · 供应商与模型（黄金图）', (tester) async {
    await golden(tester, SettingsSection.providers, 'shell_settings_providers');
  }, tags: 'golden');

  testWidgets('设置 · 连接（黄金图）', (tester) async {
    await golden(
      tester,
      SettingsSection.connection,
      'shell_settings_connection',
    );
  }, tags: 'golden');

  testWidgets('设置 · 归档：列出归档过的会话', (tester) async {
    await pumpShell(tester);
    await openSettings(tester);
    await tester.tap(find.text(SettingsSection.archived.label));
    await tester.pumpAndSettle();

    expect(
      container.read(shellControllerProvider).settingsSection,
      SettingsSection.archived,
    );
    expect(find.text('归档的会话'), findsOneWidget);
    expect(find.text('旧版对齐修复讨论'), findsOneWidget);
    expect(find.text('压缩策略草稿'), findsOneWidget);
    expect(find.text('3 小时前'), findsOneWidget);
    expect(find.text('4 天前'), findsOneWidget);
    // 小节头右边那颗删除全部：有归档会话时可点。
    final deleteAll = find.byKey(const ValueKey('delete-all-archived'));
    expect(deleteAll, findsOneWidget);
    expect(tester.widget<DwoButton>(deleteAll).onPressed, isNotNull);
  });

  testWidgets('设置 · 归档：没有会话时删除全部不可点', (tester) async {
    await pumpShell(tester, archived: const []);
    await openSettings(tester);
    await tester.tap(find.text(SettingsSection.archived.label));
    await tester.pumpAndSettle();

    expect(find.text('还没有归档的会话'), findsOneWidget);
    final deleteAll = find.byKey(const ValueKey('delete-all-archived'));
    expect(deleteAll, findsOneWidget);
    expect(tester.widget<DwoButton>(deleteAll).onPressed, isNull);
  });

  testWidgets('设置 · 归档：删除全部先确认，再交给壳层批量删除', (tester) async {
    final shell = _RecordingShellController();
    await pumpShell(
      tester,
      overrides: [
        ...shellFixtures(controller: () => shell),
        ...managementFixtures(),
      ],
    );
    await openSettings(tester);
    await tester.tap(find.text(SettingsSection.archived.label));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('delete-all-archived')));
    await tester.pumpAndSettle();
    expect(find.text('删除全部归档会话'), findsOneWidget);
    expect(find.textContaining('全部 2 个已归档会话'), findsOneWidget);

    // 取消不动手。
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(shell.deleted, isEmpty);

    await tester.tap(find.byKey(const ValueKey('delete-all-archived')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-delete-all-archived')));
    await tester.pumpAndSettle();
    expect(shell.deleted, ['session-archived-1', 'session-archived-2']);
  });

  testWidgets('设置 · 归档（黄金图）', (tester) async {
    await golden(tester, SettingsSection.archived, 'shell_settings_archived');
  }, tags: 'golden');
}

class _RecordingShellController extends ShellController {
  _RecordingShellController() : super(fixtureMode: true);

  final deleted = <String>[];

  @override
  Future<bool> deleteArchivedSessions(Iterable<String> sessionIds) async {
    deleted.addAll(sessionIds);
    return true;
  }
}
