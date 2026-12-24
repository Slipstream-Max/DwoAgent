import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/popup/spotlight_palette.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/shell_titlebar.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';

/// Spotlight 搜索面板：开 / 搜 / 键盘选 / 四类结果。
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  Future<ProviderContainer> pumpShell(WidgetTester tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: guiFixtures(),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const ShellPage(),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(tester.element(find.byType(ShellPage)));
  }

  Future<void> openPalette(WidgetTester tester) async {
    await tester.tap(
      find.descendant(
        of: find.byType(ShellTitlebar),
        matching: find.byIcon(FLucideIcons.search),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder paletteText(String text) => find.descendant(
    of: find.byType(SpotlightOverlay),
    matching: find.byWidgetPredicate(
      (widget) => widget is Text && widget.data == text,
    ),
  );

  Finder paletteRow(String id) => find.byKey(ValueKey('spotlight:$id'));

  testWidgets('点搜索图标：Spotlight 打开，最近会话和两个常驻动作都在', (tester) async {
    final container = await pumpShell(tester);

    await openPalette(tester);

    expect(container.read(shellControllerProvider).searchOpen, isTrue);
    expect(paletteText('搜索会话、项目和分区'), findsOneWidget);
    expect(paletteText('最近会话'), findsOneWidget);
    expect(paletteText('Implement desktop shell'), findsOneWidget);
    expect(paletteText('快捷操作'), findsOneWidget);
    expect(paletteText('新建会话'), findsOneWidget);
    expect(paletteText('新建项目'), findsOneWidget);
    // 单行结果：项目名在右端，分区名不再占第二行。
    expect(paletteText('dwoagent'), findsWidgets);
    expect(paletteText('进行中'), findsNothing);
  });

  testWidgets('搜会话：过滤、点结果打开这条会话，面板自动收起', (tester) async {
    final container = await pumpShell(tester);
    await openPalette(tester);

    await tester.enterText(
      find.descendant(
        of: find.byType(SpotlightOverlay),
        matching: find.byType(TextField),
      ),
      'prototype',
    );
    await tester.pumpAndSettle();

    expect(paletteText('会话'), findsOneWidget);
    expect(paletteText('Prototype design review'), findsOneWidget);
    expect(paletteText('最近会话'), findsNothing);
    // 没命中的会话不再占位。
    expect(paletteText('Implement desktop shell'), findsNothing);

    await tester.tap(paletteRow('session:s-prototype'));
    await tester.pumpAndSettle();

    final state = container.read(shellControllerProvider);
    expect(state.searchOpen, isFalse);
    expect(state.activeTab?.sessionId, 's-prototype');
  });

  testWidgets('搜项目：点结果打开这个项目的看板', (tester) async {
    final container = await pumpShell(tester);
    await openPalette(tester);

    await tester.enterText(
      find.descendant(
        of: find.byType(SpotlightOverlay),
        matching: find.byType(TextField),
      ),
      'dwoagent',
    );
    await tester.pumpAndSettle();

    expect(paletteText('项目'), findsOneWidget);
    await tester.tap(paletteRow('project:dwoagent'));
    await tester.pumpAndSettle();

    final state = container.read(shellControllerProvider);
    expect(state.searchOpen, isFalse);
    expect(state.activeTab?.kind, ShellTabKind.board);
    expect(state.activeTab?.projectId, 'dwoagent');
  });

  testWidgets('搜分区：打开项目看板的「会话」屏', (tester) async {
    final container = await pumpShell(tester);
    await openPalette(tester);

    await tester.enterText(
      find.descendant(
        of: find.byType(SpotlightOverlay),
        matching: find.byType(TextField),
      ),
      '待查看',
    );
    await tester.pumpAndSettle();

    expect(paletteText('分区'), findsOneWidget);
    expect(paletteText('待查看'), findsOneWidget);
    await tester.tap(paletteRow('section:sec-review'));
    await tester.pumpAndSettle();

    final state = container.read(shellControllerProvider);
    expect(state.searchOpen, isFalse);
    expect(state.activeTab?.kind, ShellTabKind.board);
    expect(state.activeTab?.projectId, 'dwoagent');
    expect(state.boardSection, ShellBoardSection.sessions);
  });

  testWidgets('快捷操作常驻：搜不到东西也在，新建项目照常打开对话框', (tester) async {
    final container = await pumpShell(tester);
    await openPalette(tester);

    await tester.enterText(
      find.descendant(
        of: find.byType(SpotlightOverlay),
        matching: find.byType(TextField),
      ),
      'zzz-no-such-thing',
    );
    await tester.pumpAndSettle();

    expect(paletteText('没有找到“zzz-no-such-thing”相关的内容'), findsOneWidget);
    expect(paletteText('快捷操作'), findsOneWidget);
    expect(paletteText('新建会话'), findsOneWidget);
    expect(paletteText('新建项目'), findsOneWidget);

    await tester.tap(paletteRow('action:new-project'));
    await tester.pumpAndSettle();

    final state = container.read(shellControllerProvider);
    expect(state.searchOpen, isFalse);
    expect(state.dialog, ShellDialog.newProject);
  });

  testWidgets('点遮罩收起面板', (tester) async {
    final container = await pumpShell(tester);
    await openPalette(tester);
    expect(container.read(shellControllerProvider).searchOpen, isTrue);

    await tester.tapAt(const Offset(20, 200));
    await tester.pumpAndSettle();
    expect(container.read(shellControllerProvider).searchOpen, isFalse);
  });

  testWidgets('搜出结果时面板不扩张', (tester) async {
    await pumpShell(tester);
    await openPalette(tester);

    final panel = find.byKey(const ValueKey('spotlight:panel'));
    final before = tester.getSize(panel);

    await tester.enterText(
      find.descendant(
        of: find.byType(SpotlightOverlay),
        matching: find.byType(TextField),
      ),
      'prototype',
    );
    await tester.pumpAndSettle();

    expect(tester.getSize(panel), before);
    expect(tester.getSize(panel).height, DwoMetrics.shellSpotlightHeight);
  });

  testWidgets('设置模式：Titlebar 不再显示搜索图标', (tester) async {
    final container = await pumpShell(tester);
    final icon = find.descendant(
      of: find.byType(ShellTitlebar),
      matching: find.byIcon(FLucideIcons.search),
    );
    expect(icon, findsOneWidget);

    container.read(shellControllerProvider.notifier).openSettings();
    await tester.pumpAndSettle();
    expect(icon, findsNothing);

    container.read(shellControllerProvider.notifier).closeSettings();
    await tester.pumpAndSettle();
    expect(icon, findsOneWidget);
  });
}
