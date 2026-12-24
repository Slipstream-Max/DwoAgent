import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';

/// 会话页里那张「等确认」的工具卡片（`Confirm` 模式）。
///
/// 稿子没有这一帧，是产品要的：`Confirm` 模式下，要动仓库 / 网络的那条工具先
/// 摆一张卡片让人点 `拒绝` / `允许`；换成 `Full Access` 就不问，卡片也不出现。
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  Future<void> pumpChat(WidgetTester tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: guiFixtureOverrides,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const ShellPage(),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 侧栏点那条有 mock 对话的会话，进对话页。
    await tester.tap(
      find.descendant(
        of: find.byType(ShellSidebar),
        matching: find.text('Implement desktop shell'),
      ),
    );
    await tester.pumpAndSettle();
    // 等确认那条挂在第二轮，往下滚一点就看得见。
    await tester.tap(find.byKey(const ValueKey('chat-rail-1')));
    await tester.pumpAndSettle();
  }

  testWidgets('mock 会话里摆着待确认的卡片：点「允许」记下来', (tester) async {
    await pumpChat(tester);
    expect(find.text('允许'), findsOneWidget);
    expect(find.text('拒绝'), findsOneWidget);
    expect(find.textContaining('cargo publish'), findsOneWidget);

    await tester.tap(find.text('允许'));
    await tester.pumpAndSettle();
    expect(find.text('已允许'), findsOneWidget);
    expect(find.text('允许'), findsNothing);
  });
}
