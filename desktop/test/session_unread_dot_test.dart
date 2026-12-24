import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/model/todo_models.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/state/chat_state.dart';
import 'package:dwo_desktop/features/shell/state/new_session_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/state/todo_state.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';

import 'support/gui_fixtures.dart';

/// 两条会话：一条「刚跑完」，一条干净的。点由 `finishedAtMs` 决定，
/// `SessionSeen` 的已读水位在测试里是 0，所以 1000 一开始会点亮。
class _DotShellController extends ShellController {
  _DotShellController() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    projects: const [
      ShellProject(
        id: 'p-dot',
        name: '点',
        sections: [
          ShellSection(
            id: 'sec-dot',
            name: '默认',
            color: Color(0xFF6B7280),
            sessions: [
              ShellSession(
                id: 's-dot-a',
                title: '刚跑完的那条',
                turnResult: ShellTurnResult.completed,
                finishedAtMs: 1000,
              ),
              ShellSession(id: 's-dot-b', title: '另一条'),
            ],
          ),
        ],
      ),
    ],
    workSessions: const [],
  );

  /// 模拟「这一轮刚结束」：把这条会话的结束时间往后推。
  void finish(String sessionId, int finishedAt) {
    ShellSession mark(ShellSession session) => session.id == sessionId
        ? session.copyWith(
            turnResult: ShellTurnResult.completed,
            finishedAtMs: finishedAt,
          )
        : session;
    state = state.copyWith(
      projects: [
        for (final project in state.projects)
          project.copyWith(
            sections: [
              for (final section in project.sections)
                section.copyWith(sessions: section.sessions.map(mark).toList()),
            ],
          ),
      ],
    );
  }
}

List<Override> _overrides() => [
  shellControllerProvider.overrideWith(_DotShellController.new),
  newSessionProjectProvider.overrideWith(
    () => NewSessionProject(initialName: 'dwoagent'),
  ),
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

_DotShellController _controllerOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ShellPage)))
            .read(shellControllerProvider.notifier)
        as _DotShellController;

void main() {
  testWidgets('正在看的会话：回合结束不点，切走也不补', (tester) async {
    await _pumpShell(tester);
    final controller = _controllerOf(tester);
    final dot = find.byKey(sessionUnreadDotKey('s-dot-a'));

    // 还没打开：这一轮结束还没看过，行尾点着。
    expect(dot, findsOneWidget);

    // 点开它 —— 看过就不点了。
    await tester.tap(find.text('刚跑完的那条'));
    await tester.pumpAndSettle();
    expect(dot, findsNothing);

    // 就在眼前时这一轮跑完：点**不亮**（以前这里会冒一颗，点它也不消）。
    controller.finish('s-dot-a', 5000);
    await tester.pumpAndSettle();
    expect(dot, findsNothing);

    // 切到另一条再回来：也不会补一颗 —— 刚才摆在眼前时已经记成已读。
    await tester.tap(find.text('另一条'));
    await tester.pumpAndSettle();
    expect(dot, findsNothing);

    // 再点回来还是干净的。
    await tester.tap(find.text('刚跑完的那条').first);
    await tester.pumpAndSettle();
    expect(dot, findsNothing);
  });

  testWidgets('没摆在眼前的会话：回合结束照样点，点开才灭', (tester) async {
    await _pumpShell(tester);
    final controller = _controllerOf(tester);
    final dot = find.byKey(sessionUnreadDotKey('s-dot-a'));

    await tester.tap(find.text('另一条'));
    await tester.pumpAndSettle();

    // 它在后台跑完：行尾该点。
    controller.finish('s-dot-a', 9000);
    await tester.pumpAndSettle();
    expect(dot, findsOneWidget);

    // 点开它：看过即灭。
    await tester.tap(find.text('刚跑完的那条').first);
    await tester.pumpAndSettle();
    expect(dot, findsNothing);
  });
}
