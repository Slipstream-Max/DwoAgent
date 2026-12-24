@Tags(['golden'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/board/page/project_board_page.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';

import 'support/dwo_fonts.dart';
import 'support/shell_fixtures.dart';

/// 项目看板页的黄金图（`flutter test --update-goldens` 生成/更新）。
///
/// 尺寸就是设计稿根帧尺寸（1192×755），和别的壳层黄金图一个口径。四屏 + 那颗
/// 铅笔开出来的弹层各一张 —— 它们都要先点出来才画得出来。
///
/// 和稿子那四帧的**已知差异**（都写进 `docs/design/project-board-spec.md` 了）：
///
/// - 卡片上的会话标题、计数用的是壳层那一份 mock（侧栏看见的就是这几条），
///   不是稿子 `Project Board` 帧里另写的一套文案；
/// - 列的顺序跟着项目的 `order`（和侧栏一致：进行中 → 待查看 → 待办 → 已完成），
///   稿子那张看板帧画的是 待办 打头；
/// - 会话行下面那句里的时间是相对值（稿子写的是 `今天 11:02` 那种绝对时间）。
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  /// 侧栏里那颗开看板的小按钮（标题栏那张看板 Tab 上也有一颗同款图标）。
  Finder boardAction() => find.descendant(
    of: find.byType(ShellSidebar),
    matching: find.byIcon(FLucideIcons.squareKanban),
  );

  Future<void> pumpShell(WidgetTester tester, Brightness brightness) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: shellFixtureOverrides,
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

  Future<void> openBoard(WidgetTester tester) async {
    await tester.tap(boardAction());
    await tester.pumpAndSettle();
  }

  testWidgets('Project Board（暗色）', (tester) async {
    await pumpShell(tester, Brightness.dark);
    await openBoard(tester);

    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_board.png'),
    );
  });

  testWidgets('Project Board（亮色）', (tester) async {
    await pumpShell(tester, Brightness.light);
    await openBoard(tester);

    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_board_light.png'),
    );
  });

  testWidgets('Project Sessions（会话那一屏）', (tester) async {
    await pumpShell(tester, Brightness.dark);
    await openBoard(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(ProjectBoardPage),
        matching: find.text('会话'),
      ),
    );
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_board_sessions.png'),
    );
  });

  testWidgets('Project Rules（规则那一屏）', (tester) async {
    await pumpShell(tester, Brightness.dark);
    await openBoard(tester);
    await tester.tap(find.text('规则'));
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_board_rules.png'),
    );
  });

  testWidgets('主题设置弹层（列头那颗铅笔）', (tester) async {
    await pumpShell(tester, Brightness.dark);
    await openBoard(tester);
    await tester.tap(find.byIcon(FLucideIcons.pencil).first);
    await tester.pumpAndSettle();

    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_dialog_section_settings.png'),
    );
  });
}
