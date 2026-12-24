import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/design/tokens/dwo_typography.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/model/todo_models.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/state/chat_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/state/todo_state.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';

import 'support/gui_fixtures.dart';

/// 一个展开的项目、一条没有项目归属的会话：侧栏里四行都齐了
/// （组头 → 项目行 → 会话行 → 「会话」组头 → 未分类会话行）。
class _AlignmentController extends ShellController {
  _AlignmentController() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    projects: const [
      ShellProject(
        id: 'project-a',
        name: 'Alpha',
        sections: [
          ShellSection(
            id: 'section-a',
            name: '默认',
            color: Color(0xFF6B7280),
            sessions: [
              ShellSession(
                id: 'session-a1',
                title: 'Alpha session',
                unread: true,
              ),
            ],
          ),
        ],
      ),
    ],
    workSessions: const [
      ShellWorkSession(
        id: 'w-1',
        title: 'Loose session',
        workspace: 'runtime/workspaces/w-1',
        finishedAtMs: 1,
        turnResult: ShellTurnResult.completed,
      ),
      // 一条读过的会话：总数变 3，未读数仍是 2 —— count 不该再显示总数。
      ShellWorkSession(
        id: 'w-2',
        title: 'Read session',
        workspace: 'runtime/workspaces/w-2',
      ),
    ],
  );
}

List<Override> _overrides() => [
  shellControllerProvider.overrideWith(_AlignmentController.new),
  ...guiModelFixtureOverrides,
  chatConversationProvider.overrideWith(
    () => ChatConversation(initial: shellChatConversation),
  ),
  shellTodoProvider.overrideWith(
    () => ShellTodoController(initial: ShellTodoView(todo: shellTodoMock)),
  ),
];

Future<void> _pumpShell(WidgetTester tester) async {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = DwoMetrics.shellSize * 2;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      overrides: _overrides(),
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

void main() {
  testWidgets('组头 / 项目 / 会话：同一套竖线，inbox 两列跟项目动作同列', (tester) async {
    await _pumpShell(tester);

    final sidebar = find.byType(ShellSidebar);
    Finder inSidebar(Finder finder) =>
        find.descendant(of: sidebar, matching: finder);
    Finder header(String label) => inSidebar(find.text(label)).last;
    double left(Finder finder) => tester.getRect(finder).left;
    double centerX(Finder finder) => tester.getRect(finder).center.dx;
    double rowHeight(Finder label) {
      final boxes = find.ancestor(of: label, matching: find.byType(SizedBox));
      for (var i = 0; i < boxes.evaluate().length; i++) {
        final height = tester.getSize(boxes.at(i)).height;
        if (height == DwoMetrics.shellWorkCaptionHeight) return height;
      }
      fail('没找到 28 的组头行');
    }

    final projectHeader = header('项目');
    final sessionsHeader = header('会话');
    final inboxLabel = inSidebar(find.text('收件箱'));
    final alpha = inSidebar(find.text('Alpha'));
    final alphaSession = inSidebar(find.text('Alpha session'));
    final loose = inSidebar(find.text('Loose session'));

    // 各组头共用主题里的字号和界面字体。
    for (final header in [projectHeader, sessionsHeader, inboxLabel]) {
      final style = tester.widget<Text>(header).style;
      expect(style?.fontSize, DwoText.shellSectionHeader.fontSize);
      expect(style?.fontFamily, DwoFonts.ui);
    }
    expect(tester.widget<Text>(alpha).style?.fontSize, 15);
    expect(
      rowHeight(inboxLabel),
      closeTo(rowHeight(projectHeader), 0.5),
      reason: '「收件箱」跟「项目 / 会话」组头行同高',
    );

    // 组头跟未分组会话同一列（16）；项目名和项目里的会话同一列（40）。
    expect(
      left(projectHeader),
      closeTo(left(loose), 0.5),
      reason: '「项目」要跟下面的未分类会话标题左对齐',
    );
    expect(
      left(sessionsHeader),
      closeTo(left(loose), 0.5),
      reason: '「会话」要跟下面的未分类会话标题左对齐',
    );
    expect(
      left(inboxLabel),
      closeTo(left(projectHeader), 0.5),
      reason: '「收件箱」跟「项目 / 会话」组头同一条竖线、同一档字体',
    );
    expect(
      left(alpha),
      closeTo(left(alphaSession), 0.5),
      reason: '项目名和项目里的会话标题同一条线',
    );
    expect(
      left(alpha),
      closeTo(left(projectHeader) + 24, 0.5),
      reason: '项目名比组头多缩进一个 24 的 lead 槽',
    );

    // 组头不再画常驻箭头：标题行里没有 chevron 占位。
    final projectHeaderRow = find
        .ancestor(of: projectHeader, matching: find.byType(Row))
        .first;
    expect(
      find.descendant(
        of: projectHeaderRow,
        matching: find.byIcon(FLucideIcons.chevronDown),
      ),
      findsNothing,
      reason: '组头不再画箭头，文字直接从 16 开始',
    );

    // inbox 入口：count / inbox 两列跟「项目」标题行的排序 / 新建项目同列。
    final inbox = inSidebar(find.byIcon(FLucideIcons.inbox));
    final sort = inSidebar(find.byIcon(FLucideIcons.list));
    final newProject = inSidebar(find.byIcon(FLucideIcons.folderPlus));
    final count = inSidebar(find.text('2'));
    expect(
      centerX(inbox),
      closeTo(centerX(newProject), 0.5),
      reason: 'inbox 图标要跟「新建项目」同一条竖线',
    );
    expect(
      centerX(count),
      closeTo(centerX(sort), 0.5),
      reason: 'count 要跟「排列方式」同一条竖线',
    );
    expect(
      centerX(count),
      closeTo(centerX(inbox) - 28, 0.5),
      reason: 'count 占 24 的槽，中间隔 4',
    );
  });

  testWidgets('收件箱标题的点击区跟「会话」组头一样长（count 槽也算）', (tester) async {
    await _pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );

    final sidebar = find.byType(ShellSidebar);
    Finder inSidebar(Finder finder) =>
        find.descendant(of: sidebar, matching: finder);
    Rect tapRect(Finder label) => tester.getRect(
      find.ancestor(of: label, matching: find.byType(GestureDetector)).first,
    );

    final inboxTap = tapRect(inSidebar(find.text('收件箱')));
    final sessionsTap = tapRect(inSidebar(find.text('会话')).last);
    expect(
      inboxTap.left,
      closeTo(sessionsTap.left, 0.5),
      reason: '两行标题从同一条竖线开始',
    );
    expect(
      inboxTap.right,
      closeTo(sessionsTap.right, 0.5),
      reason: '收件箱的点击区不该被 count / 图标截短',
    );
    expect(
      inboxTap.height,
      closeTo(sessionsTap.height, 0.5),
      reason: '两行标题点击区同高',
    );

    // count 槽（标题右端和 inbox 图标之间）本来点了没反应，现在也算收件箱入口。
    final count = tester.getRect(inSidebar(find.text('2')));
    await tester.tapAt(Offset(count.center.dx, inboxTap.center.dy));
    await tester.pumpAndSettle();
    expect(container.read(shellControllerProvider).scope, ShellScope.inbox);
  });
}
