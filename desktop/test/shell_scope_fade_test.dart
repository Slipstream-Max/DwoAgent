import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';

import 'support/shell_fixtures.dart';

/// 侧栏的范围切换现在是**原地渐隐渐显**：两块列表叠在同一个位置同时淡入淡出，
/// 不做左右横滑。点 inbox 图标进 inbox，再点一次回会话。
void main() {
  testWidgets('侧栏：inbox 入口原地渐隐渐显，不横滑', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: shellFixtureOverrides,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const ShellPage(),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final sidebar = find.byType(ShellSidebar);
    final inboxIcon = find.descendant(
      of: sidebar,
      matching: find.byIcon(FLucideIcons.inbox),
    );
    Finder inSidebar(Finder finder) =>
        find.descendant(of: sidebar, matching: finder);
    // 会话页是 CustomScrollView（带吸顶组头），Inbox 还是 ListView；找共同的
    // Scrollable，两块列表在同一个位置叠着。
    Finder scrolls() => inSidebar(find.byType(Scrollable));

    expect(inSidebar(find.text('项目')), findsOneWidget);
    expect(inSidebar(find.text('进行中')), findsNothing);
    final beforeX = tester.getTopLeft(scrolls()).dx;
    final projectsTop = tester.getTopLeft(inSidebar(find.text('项目'))).dy;

    await tester.tap(inboxIcon);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));

    // 半程：旧页在退、新页在进，两页都还在树里。
    expect(inSidebar(find.text('项目')), findsOneWidget);
    expect(inSidebar(find.text('进行中')), findsOneWidget);
    final fades = inSidebar(find.byType(FadeTransition));
    expect(fades, findsNWidgets(2));
    for (var i = 0; i < 2; i++) {
      final opacity = tester.widget<FadeTransition>(fades.at(i)).opacity.value;
      expect(opacity, greaterThan(0), reason: '半程两页都应该是可见的');
      expect(opacity, lessThan(1), reason: '半程两页都应该还在过渡中');
    }

    // 两页叠在同一个位置：横坐标跟切换前完全一样，没有左右位移。
    expect(scrolls(), findsNWidgets(2));
    final lefts = [
      tester.getTopLeft(scrolls().at(0)).dx,
      tester.getTopLeft(scrolls().at(1)).dx,
    ];
    expect(lefts[0], closeTo(lefts[1], .01));
    expect(lefts[0], closeTo(beforeX, .01));

    await tester.pumpAndSettle();
    expect(inSidebar(find.text('项目')), findsNothing);
    expect(inSidebar(find.text('进行中')), findsOneWidget);
    // 两块列表共用同一个顶 padding：收件箱到「进行中」的间距，
    // 必须跟到「项目」的间距一样。
    expect(
      tester.getTopLeft(inSidebar(find.text('进行中'))).dy,
      closeTo(projectsTop, 0.5),
      reason: '「进行中」和「项目」都要贴着同一个列表顶边，间距一致',
    );
    final context = tester.element(find.byType(ShellPage));
    expect(tester.widget<Icon>(inboxIcon).color, context.dwo.accent);

    // 再点一次：回到会话页，同样原地渐隐。
    await tester.tap(inboxIcon);
    await tester.pumpAndSettle();
    expect(inSidebar(find.text('项目')), findsOneWidget);
    expect(inSidebar(find.text('进行中')), findsNothing);
  });
}
