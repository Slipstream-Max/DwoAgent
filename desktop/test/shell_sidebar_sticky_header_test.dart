import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';

import 'support/gui_fixtures.dart';

/// 够长的项目树 + 会话组：两边都能滚到吸顶组头交接的位置。
class _StickySidebarController extends ShellController {
  _StickySidebarController() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    projects: [
      ShellProject(
        id: 'sticky-project',
        name: 'Sticky project',
        sections: [
          ShellSection(
            id: 'sticky-section',
            name: 'Sessions',
            color: const Color(0xFF6FD3A3),
            sessions: [
              for (var i = 0; i < 60; i++)
                ShellSession(id: 'sticky-$i', title: 'Project session $i'),
            ],
          ),
        ],
      ),
    ],
    workSessions: [
      for (var i = 0; i < 60; i++)
        ShellWorkSession(
          id: 'sticky-work-$i',
          title: 'Work session $i',
          workspace: 'runtime/workspaces/sticky-work-$i',
        ),
    ],
  );
}

/// Inbox 的三段都塞满：能滚到「已完成」「更久远」各自接替「进行中」。
class _StickyInboxController extends ShellController {
  _StickyInboxController() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    projects: const [],
    workSessions: [
      for (var i = 0; i < 30; i++)
        ShellWorkSession(
          id: 'inbox-active-$i',
          title: 'Active session $i',
          workspace: 'runtime/workspaces/inbox-active-$i',
          running: true,
        ),
      for (var i = 0; i < 30; i++)
        ShellWorkSession(
          id: 'inbox-done-$i',
          title: 'Done session $i',
          workspace: 'runtime/workspaces/inbox-done-$i',
          finishedAgo: const Duration(hours: 3),
        ),
      for (var i = 0; i < 30; i++)
        ShellWorkSession(
          id: 'inbox-older-$i',
          title: 'Older session $i',
          workspace: 'runtime/workspaces/inbox-older-$i',
          finishedAgo: const Duration(days: 400),
        ),
    ],
  );
}

Future<void> _pumpShell(
  WidgetTester tester, {
  ShellController Function()? controller,
}) async {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = DwoMetrics.shellSize * 2;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      overrides: guiFixtures(
        controller: controller ?? _StickySidebarController.new,
      ),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: dwoMaterialTheme(Brightness.dark),
        home: const ShellPage(),
        builder: (context, child) => Material(type: MaterialType.transparency, child: child),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _sidebarScrollable() => find
    .descendant(
      of: find.byType(ShellSidebar),
      matching: find.byType(Scrollable),
    )
    .first;

Finder _pinnedHeader() => find.byKey(const ValueKey('sidebar-pinned-header'));

Finder _pinnedLabel(String label) =>
    find.descendant(of: _pinnedHeader(), matching: find.text(label));

void main() {
  testWidgets('项目组头吸顶：滚进项目树后仍能在顶上点标题收起', (tester) async {
    await _pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    final scrollable = _sidebarScrollable();
    final position = tester.state<ScrollableState>(scrollable).position;

    position.jumpTo(400);
    await tester.pumpAndSettle();

    // 吸顶条在滚动列表外面，贴着列表顶边；标题还是「项目」。
    expect(
      tester.getBottomLeft(_pinnedHeader()).dy,
      closeTo(tester.getTopLeft(scrollable).dy, 0.5),
    );
    expect(_pinnedLabel('项目'), findsOneWidget);
    expect(_pinnedLabel('会话'), findsNothing);

    // 吸顶条不在滚动区里；列表本体照常能拖。
    final beforeDrag = position.pixels;
    await tester.drag(scrollable, const Offset(0, -60));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(beforeDrag));

    // 点吸顶条上的「项目」= 收起整组，跟没滚时一模一样。
    await tester.tap(_pinnedLabel('项目'));
    await tester.pumpAndSettle();
    expect(container.read(shellControllerProvider).projectsExpanded, isFalse);
    expect(find.text('Project session 0'), findsNothing);
  });

  testWidgets('会话组头接替项目：滚到会话组时吸顶条换成会话，并且点得动', (tester) async {
    await _pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    final scrollable = _sidebarScrollable();
    final position = tester.state<ScrollableState>(scrollable).position;

    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();

    // 「会话」接替「项目」：顶上只有一条，且文字位置没跳。
    expect(_pinnedLabel('会话'), findsOneWidget);
    expect(_pinnedLabel('项目'), findsNothing);
    expect(
      tester.getBottomLeft(_pinnedHeader()).dy,
      closeTo(tester.getTopLeft(scrollable).dy, 0.5),
    );

    await tester.tap(_pinnedLabel('会话'));
    await tester.pumpAndSettle();
    expect(container.read(shellControllerProvider).sessionsExpanded, isFalse);

    // 滚回顶上，「项目」组头原样回来。
    position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(_pinnedLabel('项目'), findsOneWidget);
    expect(_pinnedLabel('会话'), findsNothing);
  });

  testWidgets('Inbox 组头吸顶：进行中 → 已完成 → 更久远 依次接替', (tester) async {
    await _pumpShell(tester, controller: _StickyInboxController.new);
    await tester.tap(find.byIcon(FLucideIcons.inbox).first);
    await tester.pumpAndSettle();

    final scrollable = _sidebarScrollable();
    final position = tester.state<ScrollableState>(scrollable).position;
    final pinned = find.byKey(const ValueKey('inbox-pinned-header'));
    Finder pinnedLabel(String label) =>
        find.descendant(of: pinned, matching: find.text(label));

    // 停在顶上：「进行中」就是吸顶条，贴着列表顶边。
    expect(pinnedLabel('进行中'), findsOneWidget);
    expect(
      tester.getBottomLeft(pinned).dy,
      closeTo(tester.getTopLeft(scrollable).dy, 0.5),
    );

    // 滚到「已完成」组第一行贴住列表顶边：吸顶条换成「已完成」。
    await tester.scrollUntilVisible(
      find.text('Done session 0'),
      150,
      scrollable: scrollable,
    );
    final doneTop = tester.getTopLeft(find.text('Done session 0')).dy;
    final switchToDone =
        position.pixels + (doneTop - tester.getTopLeft(scrollable).dy);
    position.jumpTo(switchToDone + 2);
    await tester.pumpAndSettle();
    expect(pinnedLabel('已完成'), findsOneWidget);
    expect(pinnedLabel('进行中'), findsNothing);
    expect(
      tester.getBottomLeft(pinned).dy,
      closeTo(tester.getTopLeft(scrollable).dy, 0.5),
    );

    // 再往下：「更久远」接替「已完成」。
    await tester.scrollUntilVisible(
      find.text('Older session 0'),
      150,
      scrollable: scrollable,
    );
    final olderTop = tester.getTopLeft(find.text('Older session 0')).dy;
    final switchToOlder =
        position.pixels + (olderTop - tester.getTopLeft(scrollable).dy);
    position.jumpTo(switchToOlder + 2);
    await tester.pumpAndSettle();
    expect(pinnedLabel('更久远'), findsOneWidget);
    expect(pinnedLabel('已完成'), findsNothing);

    // 滚回顶上：「进行中」原样回来。
    position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(pinnedLabel('进行中'), findsOneWidget);
    expect(pinnedLabel('更久远'), findsNothing);
  });
}
