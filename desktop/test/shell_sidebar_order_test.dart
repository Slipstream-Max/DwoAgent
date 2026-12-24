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

/// 两条项目、项目 A 里两条会话：拖拽测试要有第二个落点。
class _OrderShellController extends ShellController {
  _OrderShellController() : super(fixtureMode: true);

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
              ShellSession(id: 'session-a1', title: 'First session'),
              ShellSession(id: 'session-a2', title: 'Second session'),
            ],
          ),
        ],
      ),
      ShellProject(
        id: 'project-b',
        name: 'Beta',
        sections: [
          ShellSection(
            id: 'section-b',
            name: '默认',
            color: Color(0xFF6B7280),
            sessions: [ShellSession(id: 'session-b1', title: 'Beta session')],
          ),
        ],
      ),
    ],
  );
}

List<Override> _overrides() => [
  shellControllerProvider.overrideWith(_OrderShellController.new),
  newSessionProjectProvider.overrideWith(
    () => NewSessionProject(initialName: 'Alpha'),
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

List<String> _projectIds(WidgetTester tester) {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(ShellPage)),
  );
  return [
    for (final project in container.read(shellControllerProvider).projects)
      project.id,
  ];
}

List<String> _sessionIds(WidgetTester tester) {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(ShellPage)),
  );
  return [
    for (final session
        in container
            .read(shellControllerProvider)
            .projects
            .first
            .sections
            .first
            .sessions)
      session.id,
  ];
}

Finder _sidebarText(String text) =>
    find.descendant(of: find.byType(ShellSidebar), matching: find.text(text));

void main() {
  testWidgets('项目行上下拖动：项目顺序跟着换', (tester) async {
    await _pumpShell(tester);
    expect(_projectIds(tester), ['project-a', 'project-b']);

    final source = _sidebarText('Alpha');
    final target = _sidebarText('Beta');
    final gesture = await tester.startGesture(tester.getCenter(source));
    // 现在是长按再拖：先按住过 300ms 的门槛，才进入排序。
    await tester.pump(const Duration(milliseconds: 350));
    // 落在 Beta 行的下半截 = 插到 Beta 后面。
    await gesture.moveTo(tester.getCenter(target) + const Offset(0, 12));
    await tester.pump();
    expect(find.byKey(const ValueKey('sidebar-drop-line')), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sidebar-drop-line')), findsNothing);

    expect(_projectIds(tester), ['project-b', 'project-a']);
  });

  testWidgets('会话行上下拖动：同一分区里换顺序', (tester) async {
    await _pumpShell(tester);
    expect(_sessionIds(tester), ['session-a1', 'session-a2']);

    final source = _sidebarText('First session');
    final target = _sidebarText('Second session');
    final gesture = await tester.startGesture(tester.getCenter(source));
    await tester.pump(const Duration(milliseconds: 350));
    // 落在 Second 行的下半截 = 插到它后面。
    await gesture.moveTo(tester.getCenter(target) + const Offset(0, 10));
    await tester.pump();
    expect(find.byKey(const ValueKey('sidebar-drop-line')), findsOneWidget);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sidebar-drop-line')), findsNothing);

    expect(_sessionIds(tester), ['session-a2', 'session-a1']);
  });
}
