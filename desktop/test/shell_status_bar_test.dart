import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/design/components/dwo_popup.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/context_budget.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/model/workspace.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/popup/context_popup.dart';
import 'package:dwo_desktop/features/shell/popup/model_popup.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/model_options.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/shell_status_bar.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';
import 'support/memory_daemon_transport.dart' as daemon;

/// 状态栏：那圈上下文环点开是 `Popup · Context` 的用量条
/// （已用 / 压缩线 / 输出预留三段，数字悬停才出）；
/// 模型药丸显示模型名，后面是推理档位或持续执行图标。
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  /// [overrides] 不传就是默认那套 [guiFixtureOverrides]；要换某组 fixture
  /// 数据（比如模型目录）就整份传进来 —— riverpod 不许同一个 provider
  /// 被覆盖两次。
  Future<void> pumpShell(
    WidgetTester tester, {
    List<Override>? overrides,
    Brightness brightness = Brightness.dark,
  }) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides ?? guiFixtureOverrides,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(brightness),
          home: const ShellPage(),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final brightness in Brightness.values) {
    testWidgets(
      'Persistent is a centered, independent menu action in $brightness',
      (tester) async {
        await pumpShell(tester, brightness: brightness);
        final scope = ProviderScope.containerOf(
          tester.element(find.byType(ShellPage)),
        );
        final mode = find.byKey(const ValueKey('model-persistent'));
        expect(mode, findsNothing);
        await tester.tap(find.text('GPT 5.6 Sol'));
        await tester.pumpAndSettle();
        final menu = find.byType(ModelPopup);
        Finder inMenu(Finder child) =>
            find.descendant(of: menu, matching: child);
        final label = find.text('持续执行');
        final icon = inMenu(find.byIcon(FLucideIcons.infinity));
        final indicator = find.descendant(
          of: find.byType(ShellStatusBar),
          matching: find.byIcon(FLucideIcons.infinity),
        );
        final separators = inMenu(find.byType(DwoPopupSeparator));
        final upper = tester.getCenter(separators.at(0)).dy;
        final lower = tester.getCenter(separators.at(1)).dy;
        final middle = (upper + lower) / 2;
        expect(tester.getCenter(inMenu(find.text('Max'))).dy, lessThan(upper));
        expect(
          tester.getCenter(inMenu(find.text('GPT 5.6 Sol')).first).dy,
          greaterThan(lower),
        );
        expect(tester.getSize(mode).height, DwoMetrics.shellPopupItemHeight);
        for (final element in [label, icon, mode]) {
          expect(tester.getCenter(element).dy, closeTo(middle, .01));
        }

        final colors = tester.element(label).dwo;
        void checkMode(bool enabled) {
          final color = enabled ? colors.accent : colors.textPrimary;
          expect(tester.widget<Icon>(icon).color, color);
          expect(tester.widget<Text>(label).style!.color, color);
          expect(tester.widget<DwoPopupItem>(mode).selected, isFalse);
          expect(tester.widget<DwoPopupItem>(mode).trailing, isNull);
          final flags = find.semantics
              .byLabel('持续执行')
              .evaluate()
              .single
              .getSemanticsData()
              .flagsCollection;
          expect(flags.isButton, isTrue);
          expect(flags.isToggled, enabled ? Tristate.isTrue : Tristate.isFalse);
          final state = scope.read(shellControllerProvider);
          expect(state.popup?.popup, ShellPopup.model);
          expect(state.persistent, enabled);
          expect(indicator, enabled ? findsOneWidget : findsNothing);
          if (enabled) {
            expect(tester.widget<Icon>(indicator).color, colors.accent);
            expect(tester.widget<Icon>(indicator).semanticLabel, '持续执行');
          }
        }

        checkMode(false);
        // Tap the empty end of the row to exercise its full hit target.
        await tester.tapAt(
          tester.getRect(mode).centerRight - const Offset(8, 0),
        );
        await tester.pumpAndSettle();
        checkMode(true);
        expect(
          scope.read(shellControllerProvider).reasoning,
          ShellReasoning.off,
        );
        final modelRow = inMenu(find.text('GPT 5.6 Sol')).first;
        await tester.tap(modelRow);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 56));
        // The shrinking panel must not open a gap between the two pages.
        final group = find.ancestor(
          of: modelRow,
          matching: find.byType(DwoPopupGroup),
        );
        final searchCenter = tester.getCenter(inMenu(find.byType(TextField)));
        expect(
          tester.getBottomLeft(group).dy,
          closeTo(searchCenter.dy - DwoMetrics.shellModelSearchHeight / 2, .01),
        );
        await tester.pumpAndSettle();
        expect(mode, findsNothing);
        expect(
          scope.read(shellControllerProvider).modelStage,
          ModelPanelStage.models,
        );
        await tester.tap(inMenu(find.text('GPT 5.6 Terra')).hitTestable());
        await tester.pumpAndSettle();
        checkMode(true);
        await tester.tap(icon);
        await tester.pumpAndSettle();
        checkMode(false);
      },
    );
  }

  testWidgets('Persistent belongs to the clicked split pane', (tester) async {
    await pumpShell(tester);
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    ShellState state() => scope.read(shellControllerProvider);
    final ctl = scope.read(shellControllerProvider.notifier);
    ctl.addTab();
    final left = state().activeTabId!;
    ctl.addTab();
    final right = state().activeTabId!;
    ctl.dockTab(right, state().workspace.containing(left)!.id, Dock.right);
    await tester.pumpAndSettle();

    Future<void> open(String pane) async {
      await tester.tap(
        find.descendant(
          of: find.byKey(ValueKey('split-status-bar:$pane')),
          matching: find.text('GPT 5.6 Sol'),
        ),
      );
      await tester.pumpAndSettle();
      expect(state().activeTabId, pane);
      expect(
        find.byKey(const ValueKey('model-persistent')).hitTestable(),
        findsOneWidget,
      );
    }

    await open(left);
    await tester.tap(find.text('持续执行'));
    await tester.pumpAndSettle();
    expect(state().persistent, isTrue);
    ctl.closePopup();
    await tester.pumpAndSettle();
    await open(right);
    expect(state().persistent, isFalse);
    expect(state().tabs.firstWhere((t) => t.id == left).persistent, isTrue);
    Finder indicator(String pane) => find.descendant(
      of: find.byKey(ValueKey('split-status-bar:$pane')),
      matching: find.byIcon(FLucideIcons.infinity),
    );
    expect(indicator(left), findsOneWidget);
    expect(indicator(right), findsNothing);
  });

  testWidgets(
    'Persistent availability follows the host even without reasoning options',
    (tester) async {
      for (final enabled in [false, true]) {
        final transport = daemon.MemoryTransport();
        final connection = daemon.connection(
          transport,
          sessionPersistent: enabled,
        );
        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey(enabled),
            overrides: [
              daemonConnectionProvider.overrideWithValue(connection),
              activeReasoningOptionsProvider.overrideWithValue(const []),
            ],
            child: MaterialApp(
              theme: dwoMaterialTheme(Brightness.light),
              home: const Scaffold(body: Center(child: ModelPopup())),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('model-persistent')),
          enabled ? findsOneWidget : findsNothing,
        );
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets('点开环：用量明细浮层，点外收起', (tester) async {
    await pumpShell(tester);

    // fixture 没有真会话：环和浮层都吃那组演示用量（240k / 1M）。
    await tester.tap(find.text('24%'));
    await tester.pumpAndSettle();

    expect(find.text('上下文窗口'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ContextPopup),
        matching: find.text('24%'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(ContextPopup),
        matching: find.text('240k / 1M'),
      ),
      findsOneWidget,
    );

    // 点空白处收起（浮层下面那层吃这一下）。
    await tester.tapAt(const Offset(600, 200));
    await tester.pumpAndSettle();
    expect(find.byType(ContextPopup), findsNothing);
  });

  testWidgets('会话报了用量：百分比与「已用 / 共」都跟着走', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...guiFixtureOverrides,
          activeAcpSessionProvider.overrideWithValue(
            const AcpSessionView(
              sessionId: 'usage',
              usage: {'used': 285000, 'size': 375000},
            ),
          ),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child: const Material(
                  type: MaterialType.transparency,
                  child: ContextPopup(),
                ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('上下文窗口'), findsOneWidget);
    expect(find.text('76%'), findsOneWidget);
    expect(find.text('285k / 375k'), findsOneWidget);
  });

  testWidgets('上下文弹窗仅展示上下文指标，并可选附加缓存命中率与 token 速度', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...guiFixtureOverrides,
          activeAcpSessionProvider.overrideWithValue(
            const AcpSessionView(
              sessionId: 'hosted-usage',
              usage: {
                'used': 161291,
                'size': 1000000,
                '_meta': {
                  'dwo': {
                    'lastRequest': {
                      'inputTokens': 981001,
                      'cachedTokens': 971264,
                      'outputTokens': 6913,
                      'durationMs': 120000,
                    },
                  },
                },
              },
            ),
          ),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child: const Material(
                  type: MaterialType.transparency,
                  child: ContextPopup(),
                ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('16%'), findsOneWidget);
    expect(find.text('161.29k / 1M'), findsOneWidget);
    expect(find.text('缓存命中 99%'), findsOneWidget);
    expect(find.text('57.6 tok/s'), findsOneWidget);
    expect(find.textContaining('上次请求'), findsNothing);
  });

  /// 模型药丸上写的是模型目录里的**显示名**，不是 `provider/model` 那种
  /// profile id（对齐模型列表里勾选的那行）。
  testWidgets('模型药丸：显示目录里的模型名', (tester) async {
    await pumpShell(
      tester,
      // 目录里 id 和名字不是一回事：药丸上得写名字。
      overrides: guiFixtures(
        models: const [
          {
            'id': 'deepseek/deepseek-flash',
            'name': 'DeepSeek V4.1 Flash',
            'provider': 'deepseek',
          },
        ],
      ),
    );

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    container
        .read(shellControllerProvider.notifier)
        .setModel('deepseek/deepseek-flash');
    await tester.pumpAndSettle();

    final model = find.text('DeepSeek V4.1 Flash');
    final effort = find.descendant(
      of: find.byType(ShellStatusBar),
      matching: find.text('关闭'),
    );
    final nameStyle = tester.widget<Text>(model).style!;
    final effortStyle = tester.widget<Text>(effort).style!;
    final colors = tester.element(model).dwo;
    expect(nameStyle.fontWeight, FontWeight.w600);
    expect(nameStyle.color, colors.textPrimary);
    expect(effortStyle.color, colors.textSecondary);
    expect(tester.getTopLeft(effort).dx - tester.getTopRight(model).dx, 4);

    // 档位和名称共用同一个桌面浮层入口。
    await tester.tap(effort);
    await tester.pumpAndSettle();
    expect(find.byType(ModelPopup), findsOneWidget);
    expect(
      find.descendant(of: find.byType(ModelPopup), matching: model),
      findsWidgets,
    );
  });

  testWidgets('持续执行在底栏替换 Max，关闭后恢复原档位', (tester) async {
    await pumpShell(tester);
    final scope = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    final ctl = scope.read(shellControllerProvider.notifier);
    ctl.setReasoning(ShellReasoning.max);
    await tester.pumpAndSettle();

    Finder inBar(Finder child) =>
        find.descendant(of: find.byType(ShellStatusBar), matching: child);
    final max = inBar(find.text('Max'));
    final indicator = inBar(find.byIcon(FLucideIcons.infinity));
    final mode = find.byKey(const ValueKey('model-persistent'));
    await tester.tap(max);
    await tester.pumpAndSettle();
    await tester.tap(mode);
    await tester.pumpAndSettle();
    expect(find.text('Max'), findsOneWidget); // 菜单仍显示实际档位。
    ctl.closePopup();
    await tester.pumpAndSettle();
    expect(max, findsNothing);
    expect(indicator, findsOneWidget);
    expect(scope.read(shellControllerProvider).reasoning, ShellReasoning.max);
    final name = inBar(find.text('GPT 5.6 Sol'));
    expect(tester.getCenter(indicator).dy, tester.getCenter(name).dy);
    expect(tester.getTopLeft(indicator).dx - tester.getTopRight(name).dx, 4);

    await tester.tap(indicator);
    await tester.pumpAndSettle();
    await tester.tap(mode);
    await tester.pumpAndSettle();
    expect(max, findsOneWidget);
    expect(indicator, findsNothing);
  });

  /// 崭新会话（还没挑过模型）：药丸退回 **daemon 的默认模型**，不是空着 ——
  /// 「· Off」这种只有档位没有名字的形态不该出现。
  testWidgets('模型药丸：没挑过模型时退回 daemon 默认模型', (tester) async {
    await pumpShell(
      tester,
      overrides: guiFixtures(
        defaultModel: 'deepseek/deepseek-flash',
        models: const [
          {
            'id': 'deepseek/deepseek-flash',
            'name': 'DeepSeek V4.1 Flash',
            'provider': 'deepseek',
          },
        ],
      ),
    );

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    // fixture 初始是挑好的 `GPT 5.6 Sol`；清掉它模拟「崭新会话」。
    container.read(shellControllerProvider.notifier).setModel('');
    await tester.pumpAndSettle();

    expect(find.text('DeepSeek V4.1 Flash'), findsOneWidget);
    expect(
      find.descendant(of: find.byType(ShellStatusBar), matching: find.text('关闭')),
      findsOneWidget,
    );
  });

  testWidgets('模型药丸：没有配置任何模型时显示未配置模型', (tester) async {
    await pumpShell(
      tester,
      overrides: guiFixtures(defaultModel: '', models: const []),
    );

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    container.read(shellControllerProvider.notifier).setModel('');
    await tester.pumpAndSettle();

    expect(find.text('未配置模型'), findsOneWidget);
  });

  testWidgets('模型药丸：未设置推理档位时不显示多余分隔点', (tester) async {
    await pumpShell(
      tester,
      overrides: guiFixtures(
        defaultModel: 'custom/plain',
        defaultReasoning: '',
        models: const [
          {
            'id': 'custom/plain',
            'name': 'Custom Plain',
            'provider': 'custom',
            'reasoning': <Object>[],
          },
        ],
      ),
    );

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    container.read(shellControllerProvider.notifier).setModel('custom/plain');
    await tester.pumpAndSettle();

    expect(find.text('Custom Plain'), findsOneWidget);
    expect(find.textContaining('Custom Plain ·'), findsNothing);
  });

  group('用量换算', () {
    test('formatTokenCount：k / M 去零', () {
      expect(formatTokenCount(280000), '280k');
      expect(formatTokenCount(371000), '371k');
      expect(formatTokenCount(1050000), '1.05M');
      expect(formatTokenCount(1000000), '1M');
      expect(formatTokenCount(1500), '1.5k');
      expect(formatTokenCount(999), '999');
    });

    test('contextFraction：要有 used / size 两个数', () {
      expect(
        contextFraction(const {'used': 280000, 'size': 371000}),
        closeTo(0.7547, 0.001),
      );
      expect(contextFraction(const {'used': 1, 'size': 0}), isNull);
      expect(contextFraction(const {}), isNull);
      expect(contextFraction(null), isNull);
    });
  });

  group('上下文预算', () {
    test('窗口、输出预留和压缩线跟 daemon 一个算法', () {
      const budget = ContextBudget(
        windowTokens: 1000000,
        outputTokens: 384000,
        triggerRatio: 0.7,
        background: true,
        leadTokens: 20000,
      );

      expect(budget.inputTokens, 616000);
      expect(budget.compactTokens, 431200);
      expect(budget.compactSoftTokens, 411200);
    });

    test('后台压缩关着 / 窗口太小时没有预压缩线', () {
      expect(
        const ContextBudget(
          windowTokens: 1000000,
          outputTokens: 384000,
          triggerRatio: 0.7,
        ).compactSoftTokens,
        isNull,
      );
      expect(
        const ContextBudget(
          windowTokens: 32000,
          outputTokens: 8000,
          triggerRatio: 0.7,
          background: true,
        ).compactSoftTokens,
        isNull,
      );
    });

    test('档位跟着压缩线走，拿不到压缩线退回 30 / 60', () {
      const budget = ContextBudget(
        windowTokens: 1000000,
        outputTokens: 384000,
        triggerRatio: 0.7,
      );

      expect(contextLevelOf(0.22, budget), ContextLevel.normal);
      expect(contextLevelOf(0.34, budget), ContextLevel.warning);
      expect(contextLevelOf(0.40, budget), ContextLevel.danger);

      expect(contextLevelOf(0.29, const ContextBudget()), ContextLevel.normal);
      expect(contextLevelOf(0.31, const ContextBudget()), ContextLevel.warning);
      expect(contextLevelOf(0.61, const ContextBudget()), ContextLevel.danger);
    });

    test('百分比：有量但不到 1% 不写成 0%', () {
      expect(formatContextPercent(0), '0%');
      expect(formatContextPercent(0.004), '<1%');
      expect(formatContextPercent(0.24), '24%');
      expect(formatContextPercent(0.999), '100%');
    });
  });

  group('模型显示名', () {
    test('目录里有这条就用 name，没有就退回 id', () {
      const models = <Map<String, Object?>>[
        {'id': 'deepseek/deepseek-flash', 'name': 'DeepSeek V4.1 Flash'},
      ];
      expect(
        modelDisplayName(models, 'deepseek/deepseek-flash'),
        'DeepSeek V4.1 Flash',
      );
      expect(modelDisplayName(models, 'unknown/model'), 'unknown/model');
      expect(modelDisplayName(models, ''), '');
      expect(modelDisplayName(const [], 'gpt'), 'gpt');
    });
  });
}
