import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/design/components/dwo_popup.dart';
import 'package:dwo_desktop/design/components/dwo_outer_shadow.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/model/todo_models.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/popup/shell_popup_trigger.dart';
import 'package:dwo_desktop/features/shell/state/chat_state.dart';
import 'package:dwo_desktop/features/shell/state/new_session_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/state/todo_state.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';

import 'support/gui_fixtures.dart';

/// 带「未分类会话」的壳层 fixture：右键菜单要有一条会话行可以点。
class _PlacementShellController extends ShellController {
  _PlacementShellController() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    workSessions: const [
      ShellWorkSession(
        id: 'w-121',
        title: '121',
        workspace: 'runtime/workspaces/w-121',
      ),
    ],
  );
}

List<Override> _overrides() => [
  shellControllerProvider.overrideWith(_PlacementShellController.new),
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

void main() {
  testWidgets('项目 `⋯` 菜单：从按钮下方展开，右缘对齐侧栏', (tester) async {
    await _pumpShell(tester);

    final trigger = find.byWidgetPredicate(
      (widget) => widget is RowAction && widget.icon == FLucideIcons.ellipsis,
    );
    final triggerRect = tester.getRect(trigger);
    final rowRect = tester.getRect(
      find.byKey(const ValueKey('project-row-dwoagent')),
    );

    await tester.tap(trigger);
    await tester.pumpAndSettle();

    final menu = tester.getRect(find.byType(DwoPopupPanel));

    // 顶边 = `⋯` 下沿 + 4：从按钮下面出来，不再悬在行上方。
    expect(menu.top, moreOrLessEquals(triggerRect.bottom + 4, epsilon: 0.01));
    expect(menu.top, greaterThan(triggerRect.top));
    expect(menu.top, greaterThan(rowRect.center.dy));

    // 右缘对齐项目行（= 侧栏内容右缘）；菜单整块都在侧栏里，不横穿到对话区。
    expect(menu.right, moreOrLessEquals(rowRect.right, epsilon: 0.01));
    expect(menu.right, lessThanOrEqualTo(DwoMetrics.shellSidebarWidth));
  });

  testWidgets('会话右键菜单：从点击位置下方展开', (tester) async {
    await _pumpShell(tester);

    final title = find.text('Implement desktop shell');
    await tester.ensureVisible(title);
    await tester.pumpAndSettle();
    final rowRect = tester.getRect(
      find.ancestor(of: title, matching: find.byType(DwoOuterShadow)).first,
    );
    final point = rowRect.center;

    final gesture = await tester.startGesture(
      point,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await gesture.up();
    await tester.pumpAndSettle();

    final menu = tester.getRect(find.byType(DwoPopupPanel));

    // 锚点是**指针**：顶边 = 点击点 + 4，菜单从点击处往下长。
    expect(menu.top, moreOrLessEquals(point.dy + 4, epsilon: 0.01));
    expect(menu.top, greaterThan(rowRect.top));
    expect(menu.bottom, greaterThan(point.dy));

    // 默认左对齐指针（侧栏在窗口左半屏）：菜单从指针右边展开。
    expect(menu.left, moreOrLessEquals(point.dx, epsilon: 0.01));
  });

  testWidgets('会话右键菜单：下方放不下才翻到点击点上方', (tester) async {
    await _pumpShell(tester);

    // 「会话」组贴在侧栏底部，下面塞不下一整张菜单。
    final title = find.text('121');
    await tester.ensureVisible(title);
    await tester.pumpAndSettle();
    final point = tester
        .getRect(
          find.ancestor(of: title, matching: find.byType(DwoOuterShadow)).first,
        )
        .center;

    final gesture = await tester.startGesture(
      point,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await gesture.up();
    await tester.pumpAndSettle();

    final menu = tester.getRect(find.byType(DwoPopupPanel));

    // 翻上去：底边 = 点击点 - 4，不盖住指针。
    expect(menu.bottom, moreOrLessEquals(point.dy - 4, epsilon: 0.01));
    expect(menu.bottom, lessThan(point.dy));
  });

  testWidgets('普通浮层（本机）：仍然向上弹，缝 4px', (tester) async {
    await _pumpShell(tester);

    final trigger = find
        .ancestor(of: find.text('本机'), matching: find.byType(ShellPopupTrigger))
        .first;
    final triggerRect = tester.getRect(trigger);

    await tester.tap(find.text('本机'));
    await tester.pumpAndSettle();

    final menu = tester.getRect(find.byType(DwoPopupPanel));

    expect(menu.bottom, moreOrLessEquals(triggerRect.top - 4, epsilon: 0.01));
    expect(menu.top, lessThan(triggerRect.top));
  });
}
