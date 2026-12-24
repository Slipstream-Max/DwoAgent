import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/state/chat_state.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/chat_rail.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';

/// 对话左边那条信息条：一条消息一根短横，点了滚过去。
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  Future<void> pumpShell(WidgetTester tester, {Size? size}) async {
    tester.view.devicePixelRatio = 2;
    // The default shell can itself be narrow enough to hide the rail. Start
    // direct-click tests above the overlay breakpoint, after the sidebar.
    final wide = Size(
      DwoMetrics.shellSidebarWidth + DwoMetrics.shellChatRailOverlayBelow + 16,
      DwoMetrics.shellSize.height,
    );
    tester.view.physicalSize = (size ?? wide) * 2;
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

    await tester.tap(
      find.descendant(
        of: find.byType(ShellSidebar),
        matching: find.text('Implement desktop shell'),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('信息条在对话左边，一根短横一条消息；点一下滚过去', (tester) async {
    await pumpShell(tester);

    final rail = tester.getRect(find.byType(ShellChatRail));
    final chat = tester.getRect(find.byType(ChatBody));
    // 贴在对话左边那条空边上（离左缘收进去一点，别贴着窗口边），
    // 对话列自己是居中的，不吃它的位置。
    expect(
      rail.left,
      closeTo(chat.left + DwoMetrics.shellChatRailInset, 2),
      reason: '贴在对话左边',
    );
    expect(
      rail.width,
      closeTo(DwoMetrics.shellChatRailWidth, 0.5),
      reason: '就是一条窄条',
    );

    // 一条消息一根。
    final count = ProviderScope.containerOf(
      tester.element(find.byType(ShellChatRail)),
    ).read(chatConversationProvider).length;
    expect(find.byKey(const ValueKey('chat-rail-0')), findsOneWidget);
    expect(find.byKey(ValueKey('chat-rail-${count - 1}')), findsOneWidget);
    expect(find.byKey(ValueKey('chat-rail-$count')), findsNothing);

    final scrollable = find
        .descendant(
          of: find.byType(ChatBody),
          matching: find.byType(Scrollable),
        )
        .first;
    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.maxScrollExtent, greaterThan(0), reason: '这段对话得能滚');

    // 点最后一根：滚到底；再点第一根：滚回顶上。
    await tester.tap(find.byKey(ValueKey('chat-rail-${count - 1}')));
    await tester.pumpAndSettle();
    expect(position.pixels, position.maxScrollExtent);

    await tester.tap(find.byKey(const ValueKey('chat-rail-0')));
    await tester.pumpAndSettle();
    expect(
      position.pixels,
      DwoMetrics.shellChatVerticalPadding.top,
      reason: '定位到问题本身，越过列表顶部留白',
    );
  });
  testWidgets('鼠标凑近时最近那根伸长“接应”，走开就收回去', (tester) async {
    await pumpShell(tester);

    double tickWidth(int i) =>
        tester.getSize(find.byKey(ValueKey('chat-rail-$i'))).width;

    final idle = tickWidth(1);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(10, 10));
    addTearDown(() => mouse.removePointer());

    // 凑到第 1 根跟前（往右 26，在 reach 里）—— 它得伸出来接。
    final center = tester.getCenter(find.byKey(const ValueKey('chat-rail-1')));
    await mouse.moveTo(Offset(center.dx + 26, center.dy));
    await tester.pump(const Duration(milliseconds: 90));
    expect(tickWidth(1), greaterThan(idle + 6), reason: '最近那根要伸出来接');

    // 压到条子上：卡片要稳稳定住（不能自己盖上来又走，来回抽）。
    await mouse.moveTo(Offset(center.dx + 4, center.dy));
    await tester.pump(const Duration(milliseconds: 120));
    expect(
      find.byKey(const ValueKey('chat-rail-preview')),
      findsOneWidget,
      reason: '凑近那根要开卡片',
    );
    // 卡片锚在那根的中间（偏了就是“错位”）。
    final card = tester.getRect(
      find.byKey(const ValueKey('chat-rail-preview')),
    );
    final tick = tester.getRect(find.byKey(const ValueKey('chat-rail-1')));
    expect(
      (card.center.dy - tick.center.dy).abs(),
      lessThan(2),
      reason: '卡片要正对那一格（指哪根是哪根）',
    );
    expect(card.left - tick.right, greaterThan(10), reason: '卡片要和条子拉开点，别贴着');
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      find.byKey(const ValueKey('chat-rail-preview')),
      findsOneWidget,
      reason: '卡片不能自己来回抽',
    );

    // 鼠标走了就收回去。
    await mouse.moveTo(const Offset(-40, -40));
    await tester.pump(const Duration(milliseconds: 90));
    expect(tickWidth(1), lessThanOrEqualTo(idle + 2), reason: '走开就收回去');
  });

  testWidgets('条子上下空处没有点击手势、也不接应', (tester) async {
    await pumpShell(tester);
    final rail = find.byType(ShellChatRail);
    double tickWidth(int i) =>
        tester.getSize(find.byKey(ValueKey('chat-rail-$i'))).width;
    MouseRegion region() => tester.widget<MouseRegion>(
      find.descendant(of: rail, matching: find.byType(MouseRegion)),
    );
    final count = ProviderScope.containerOf(
      tester.element(find.byType(ShellChatRail)),
    ).read(chatConversationProvider).length;

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(620, 400));
    addTearDown(() => mouse.removePointer());

    // 贴着那一截：点击手势。
    final tick = tester.getRect(find.byKey(const ValueKey('chat-rail-1')));
    await mouse.moveTo(Offset(tick.center.dx + 20, tick.center.dy));
    await tester.pump(const Duration(milliseconds: 60));
    expect(region().cursor, SystemMouseCursors.click);

    // 出了这一截的空处：普通指针，最近那根也不“接应”。
    await mouse.moveTo(const Offset(620, 400));
    await tester.pump(const Duration(milliseconds: 90));
    final idle = tickWidth(count - 1);
    final last = tester.getRect(find.byKey(ValueKey('chat-rail-${count - 1}')));
    await mouse.moveTo(Offset(tick.center.dx + 20, last.bottom + 36));
    await tester.pump(const Duration(milliseconds: 90));
    expect(region().cursor, isNot(SystemMouseCursors.click));
    expect(
      tickWidth(count - 1),
      lessThanOrEqualTo(idle + 2),
      reason: '出了这一截就不该接应',
    );
  });

  testWidgets('窄窗收起时，只在那一截附近才滑出', (tester) async {
    await pumpShell(tester, size: const Size(700, 755));
    final rail = find.byType(ShellChatRail);
    AnimatedOpacity fade() => tester.widget<AnimatedOpacity>(
      find.descendant(of: rail, matching: find.byType(AnimatedOpacity)),
    );
    final count = ProviderScope.containerOf(
      tester.element(find.byType(ShellChatRail)),
    ).read(chatConversationProvider).length;
    final railRect = tester.getRect(rail);
    final first = tester.getRect(find.byKey(const ValueKey('chat-rail-0')));
    final last = tester.getRect(find.byKey(ValueKey('chat-rail-${count - 1}')));

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(600, 300));
    addTearDown(() => mouse.removePointer());
    await tester.pumpAndSettle();
    expect(fade().opacity, 0, reason: '默认收起');

    // 下面老远的空处：凑到左缘也不冒出来。
    await mouse.moveTo(Offset(railRect.right + 10, last.bottom + 80));
    await tester.pumpAndSettle();
    expect(fade().opacity, 0, reason: '出了这一截就一直收起');

    // 凑到那一截跟前：滑出来。
    await mouse.moveTo(
      Offset(
        railRect.right + DwoMetrics.shellChatRailNearbyGap - 4,
        first.center.dy,
      ),
    );
    await tester.pumpAndSettle();
    expect(fade().opacity, 1, reason: '贴着那一截才滑出');
  });
}
