import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/design/components/dwo_outer_shadow.dart';
import 'package:dwo_desktop/design/components/dwo_step_spinner.dart';
import 'package:dwo_desktop/design/components/dwo_popup.dart';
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

/// 带「未分类会话」的壳层 fixture：「会话」组的行和 Inbox 的行都要点得开。
class _ClickShellController extends ShellController {
  _ClickShellController() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    workSessions: const [
      ShellWorkSession(
        id: 'w-121',
        title: '121',
        workspace: 'runtime/workspaces/w-121',
      ),
      ShellWorkSession(
        id: 'w-bruh',
        title: 'bruh',
        workspace: 'runtime/workspaces/w-bruh',
        // 跑着的那条：右端要挂转圈（跟 Project / Inbox 对齐）。
        running: true,
      ),
    ],
  );
}

List<Override> _overrides() => [
  shellControllerProvider.overrideWith(_ClickShellController.new),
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
  testWidgets('会话组：会话行点得开', (tester) async {
    await _pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );

    // 侧栏现在按视口构建：滚到工作会话附近后再验证行内控件。
    final scrollable = find
        .descendant(
          of: find.byType(ShellSidebar),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('bruh'),
      120,
      scrollable: scrollable,
    );
    expect(find.text('bruh'), findsOneWidget);

    // 跑着的那条（`bruh`）右端有转圈，跟 Project / Inbox 对齐；`121` 静着，没有。
    final spinner = find.descendant(
      of: find.ancestor(
        of: find.text('bruh'),
        matching: find.byType(DwoOuterShadow),
      ),
      matching: find.byType(DwoStepSpinner),
    );
    expect(spinner, findsOneWidget);
    expect(tester.getSize(spinner), const Size(20, 20));
    final spinnerCenter = tester.getCenter(spinner);
    final titleCenter = tester.getCenter(find.text('bruh'));
    expect(spinnerCenter.dx, greaterThan(titleCenter.dx));
    expect((spinnerCenter.dy - titleCenter.dy).abs(), lessThan(2));

    // 两组标题行占掉一截：会话组在项目树下面，可能落在视口外。
    await tester.scrollUntilVisible(
      find.text('121'),
      120,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('121'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final state = container.read(shellControllerProvider);
    expect(state.activeTab?.sessionId, 'w-121');
    expect(state.activeTab?.title, '121');
    expect(state.selectedSessionId, 'w-121');
  });

  testWidgets('侧栏行：快速上下拖只滚动，长按才进入排序', (tester) async {
    await _pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    final before = container
        .read(shellControllerProvider)
        .workSessions
        .map((session) => session.id)
        .toList();

    // 行外面挂的必须是长按拖，不是按下就拖。
    expect(
      find.byWidgetPredicate((widget) => widget is LongPressDraggable),
      findsWidgets,
    );

    final row = find.text('121');
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();

    // 快速上下拖（远小于 300ms 的长按门槛）应该交给列表滚动，不能改排序。
    await tester.drag(row, const Offset(0, -50));
    await tester.pumpAndSettle();
    expect(
      container
          .read(shellControllerProvider)
          .workSessions
          .map((session) => session.id)
          .toList(),
      before,
    );
  });

  testWidgets('会话行右键：弹出 修改标题 / 重新生成标题 / 归档 菜单', (tester) async {
    await _pumpShell(tester);
    final row = find.text('121');
    expect(row, findsOneWidget);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(
      tester.getCenter(row),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await gesture.up();
    await tester.pumpAndSettle();

    expect(find.text('修改标题'), findsOneWidget);
    expect(find.text('重新生成标题'), findsOneWidget);
    expect(find.text('归档'), findsOneWidget);

    // 「修改标题」就地换成输入框，预填当前标题。
    await tester.tap(find.text('修改标题'));
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(
      find.descendant(
        of: find.byType(DwoPopupPanel),
        matching: find.byType(TextField),
      ),
    );
    expect(field.controller?.text, '121');
  });

  testWidgets('项目行右键：弹出 编辑 / 删除 菜单', (tester) async {
    await _pumpShell(tester);

    // 整行都挂着 `⋯` 那张菜单：右键文件夹图标那一段就行。
    final gesture = await tester.startGesture(
      tester.getCenter(find.byIcon(FLucideIcons.folderOpen).first),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await gesture.up();
    await tester.pumpAndSettle();

    expect(find.text('编辑'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
  });

  testWidgets('项目视图：会话行右键也弹出菜单', (tester) async {
    await _pumpShell(tester);

    // 项目范围（默认段）里，项目下面挂的会话行走的是 `_SessionRow`。
    final row = find.text('Audit sidebar actions');
    expect(row, findsOneWidget);
    final gesture = await tester.startGesture(
      tester.getCenter(row),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await gesture.up();
    await tester.pumpAndSettle();

    expect(find.text('修改标题'), findsOneWidget);
    expect(find.text('重新生成标题'), findsOneWidget);
    expect(find.text('归档'), findsOneWidget);
  });

  testWidgets('Inbox：会话行点得开', (tester) async {
    await _pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );

    await tester.tap(find.byIcon(FLucideIcons.inbox).first);
    await tester.pumpAndSettle();

    final row = find.text('Audit sidebar actions');
    expect(row, findsOneWidget);
    await tester.ensureVisible(row);
    await tester.pump();
    await tester.tap(row);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final state = container.read(shellControllerProvider);
    expect(state.activeTab?.sessionId, 's-audit');
    expect(state.selectedSessionId, 's-audit');
  });

  testWidgets('Inbox：跑着的转圈在行内垂直居中', (tester) async {
    await _pumpShell(tester);
    await tester.tap(find.byIcon(FLucideIcons.inbox).first);
    await tester.pumpAndSettle();

    final sidebar = find.byType(ShellSidebar);
    final spinners = find.descendant(
      of: sidebar,
      matching: find.byType(DwoStepSpinner),
    );
    final workings = find.descendant(of: sidebar, matching: find.text('工作中'));
    // Inbox 现在把 Work 里跑着的会话也收进来：项目一条 + Work 一条。
    expect(spinners, findsNWidgets(2));
    expect(workings, findsNWidgets(2));

    for (var i = 0; i < 2; i++) {
      final spinner = tester.getRect(spinners.at(i));
      final rowFinder = find
          .ancestor(of: spinners.at(i), matching: find.byType(DwoOuterShadow))
          .first;
      final row = tester.getRect(rowFinder);
      final working = tester.getCenter(
        find.descendant(of: rowFinder, matching: find.text('工作中')),
      );
      // 整行居中，不再挂在第二行（`working`）上贴着行底。
      expect((spinner.center.dy - row.center.dy).abs(), lessThan(1.5));
      expect(spinner.center.dy, lessThan(working.dy));
    }
  });

  testWidgets('置顶：右键置顶后落在收件箱下面，左侧 pin + 行尾三点', (tester) async {
    await _pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );

    final row = find.text('121');
    expect(row, findsOneWidget);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();

    // 右键置顶。
    final gesture = await tester.startGesture(
      tester.getCenter(row),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await gesture.up();
    await gesture.removePointer();
    await tester.pumpAndSettle();
    expect(find.text('置顶'), findsOneWidget);
    await tester.tap(find.text('置顶'));
    await tester.pumpAndSettle();

    final pinned = find.byKey(const ValueKey('pinned-session-w-121'));
    expect(pinned, findsOneWidget);
    // 位置：收件箱 → 置顶行 → 项目，中间没有「置顶」组头。
    final inboxY = tester.getTopLeft(find.text('收件箱')).dy;
    final pinnedY = tester.getTopLeft(pinned).dy;
    expect(inboxY, lessThan(pinnedY));
    expect(pinnedY, lessThan(tester.getTopLeft(find.text('项目')).dy));
    expect(find.text('置顶'), findsNothing);
    // 置顶后下面「会话」组里不再重复出现这条。
    expect(
      find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.text('121'),
      ),
      findsNothing,
    );

    // pin 常驻在标题左边，标题跟下面项目里的会话标题同一条竖线。
    final pin = find.descendant(
      of: pinned,
      matching: find.byIcon(FLucideIcons.pin),
    );
    expect(pin, findsOneWidget);
    final pinnedTitle = find.descendant(of: pinned, matching: find.text('121'));
    expect(
      tester.getCenter(pin).dx,
      lessThan(tester.getTopLeft(pinnedTitle).dx),
    );
    expect(
      tester.getTopLeft(pinnedTitle).dx,
      tester.getTopLeft(find.text('Implement desktop shell')).dx,
    );

    // 行尾只有悬浮时才出现三个点；不再有第二颗 pin。
    final dots = find.descendant(
      of: pinned,
      matching: find.byIcon(FLucideIcons.ellipsis),
    );
    expect(dots, findsNothing);
    final pinBefore = tester.getCenter(pin);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(pinned));
    await tester.pumpAndSettle();

    expect(dots, findsOneWidget);
    // 三个点出现不能把 pin 挤走：pin 的位置在悬浮前后保持不变。
    expect(tester.getCenter(pin), pinBefore);
    expect(tester.getCenter(dots).dx, greaterThan(pinBefore.dx));
    // 行尾只有三个点，pin 只在左边那一颗。
    expect(
      find.descendant(of: pinned, matching: find.byIcon(FLucideIcons.pin)),
      findsOneWidget,
    );

    // 三个点打开的是同一张会话菜单。
    await tester.tap(dots);
    await tester.pumpAndSettle();
    expect(container.read(shellControllerProvider).activeTab, isNull);
    expect(find.text('取消置顶'), findsOneWidget);
    expect(find.text('修改标题'), findsOneWidget);
    expect(find.text('重新生成标题'), findsOneWidget);
    expect(find.text('归档'), findsOneWidget);

    // 取消置顶后整组消失。
    await tester.tap(find.text('取消置顶'));
    await tester.pumpAndSettle();
    expect(pinned, findsNothing);
    expect(find.text('置顶'), findsNothing);
    // 取消置顶后回到下面的列表里。
    expect(
      find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.text('121'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('置顶行：点左侧 pin 取消置顶，不打开会话', (tester) async {
    await _pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    container
        .read(shellControllerProvider.notifier)
        .togglePinnedSession('w-121');
    await tester.pumpAndSettle();

    final pinned = find.byKey(const ValueKey('pinned-session-w-121'));
    final pin = find.descendant(
      of: pinned,
      matching: find.byIcon(FLucideIcons.pin),
    );
    expect(pin, findsOneWidget);

    await tester.tap(pin);
    await tester.pumpAndSettle();

    expect(pinned, findsNothing);
    final state = container.read(shellControllerProvider);
    expect(state.pinnedSessionIds, isEmpty);
    expect(state.activeTab, isNull);
    // 回到下面「会话」组。
    expect(
      find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.text('121'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('置顶：分区视图里也不重复出现', (tester) async {
    await _pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    container.read(shellControllerProvider.notifier).toggleListMode();
    await tester.pumpAndSettle();
    expect(find.text('进行中'), findsOneWidget);
    final listRow = find.descendant(
      of: find.byType(CustomScrollView),
      matching: find.text('Audit sidebar actions'),
    );
    expect(listRow, findsOneWidget);

    container
        .read(shellControllerProvider.notifier)
        .togglePinnedSession('s-audit');
    await tester.pumpAndSettle();

    // 分区视图里也不再重复出现，只留在顶部置顶区。
    expect(listRow, findsNothing);
    expect(
      find.byKey(const ValueKey('pinned-session-s-audit')),
      findsOneWidget,
    );
  });

  testWidgets('置顶：不限制条数，全部展开在收件箱下面', (tester) async {
    await _pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    const ids = [
      's-implement',
      's-verify',
      's-audit',
      's-prototype',
      's-rpc',
      's-tools',
      's-channels',
      's-settings',
      's-shell',
      's-theme',
      'w-121',
      'w-bruh',
    ];
    for (final id in ids) {
      container.read(shellControllerProvider.notifier).togglePinnedSession(id);
    }
    await tester.pumpAndSettle();

    // 十二条全部在树上：没有「最多 5 条」的截断。
    for (final id in ids) {
      expect(
        find.byKey(ValueKey('pinned-session-$id')),
        findsOneWidget,
        reason: id,
      );
    }
  });

  testWidgets('置顶：Inbox 页同样排在最上面', (tester) async {
    await _pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    container
        .read(shellControllerProvider.notifier)
        .togglePinnedSession('s-audit');
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(FLucideIcons.inbox).first);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('pinned-session-s-audit')),
      findsOneWidget,
    );
    expect(find.text('置顶'), findsNothing);
    expect(
      tester
          .getTopLeft(find.byKey(const ValueKey('pinned-session-s-audit')))
          .dy,
      lessThan(tester.getTopLeft(find.text('进行中')).dy),
    );

    // 置顶的这条从收件箱三段里拿掉，只留在顶部置顶区。
    expect(
      find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.text('Audit sidebar actions'),
      ),
      findsNothing,
    );

    // 收件箱里悬浮置顶行：右边也只有三个点，pin 只在左边那一颗。
    final pinned = find.byKey(const ValueKey('pinned-session-s-audit'));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(pinned));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: pinned, matching: find.byIcon(FLucideIcons.pin)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: pinned, matching: find.byIcon(FLucideIcons.ellipsis)),
      findsOneWidget,
    );
  });

  testWidgets('会话行：行尾只有三个点，置顶后也不画 pin', (tester) async {
    await _pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    final rowText = find.descendant(
      of: find.byType(CustomScrollView),
      matching: find.text('Audit sidebar actions'),
    );
    final row = find
        .ancestor(of: rowText, matching: find.byType(DwoOuterShadow))
        .first;
    expect(row, findsOneWidget);

    final pin = find.descendant(of: row, matching: find.byIcon(FLucideIcons.pin));
    final dots = find.descendant(
      of: row,
      matching: find.byIcon(FLucideIcons.ellipsis),
    );

    // 默认两个动作都不显示。
    expect(pin, findsNothing);
    expect(dots, findsNothing);

    // 悬浮整行：只出现三个点，行尾不再画 pin。
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(rowText));
    await tester.pumpAndSettle();
    expect(pin, findsNothing);
    expect(dots, findsOneWidget);

    // 置顶后：这条从下面的列表里整个消失，挪到顶部置顶区。
    container
        .read(shellControllerProvider.notifier)
        .togglePinnedSession('s-audit');
    await tester.pumpAndSettle();
    await mouse.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    expect(rowText, findsNothing);
    final pinned = find.byKey(const ValueKey('pinned-session-s-audit'));
    expect(pinned, findsOneWidget);
    // 置顶行右侧也不会常驻 pin：pin 只有左边那一颗，三个点要悬浮才出现。
    expect(
      find.descendant(of: pinned, matching: find.byIcon(FLucideIcons.pin)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: pinned, matching: find.byIcon(FLucideIcons.ellipsis)),
      findsNothing,
    );
  });

  testWidgets('置顶行：pin 在标题左边，状态在行尾，悬浮换成三个点', (tester) async {
    await _pumpShell(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );

    // `s-implement` 是跑着的：置顶后行首是 pin，行尾是转圈。
    container
        .read(shellControllerProvider.notifier)
        .togglePinnedSession('s-implement');
    await tester.pumpAndSettle();

    final pinned = find.byKey(const ValueKey('pinned-session-s-implement'));
    expect(pinned, findsOneWidget);
    // 父会话置顶只把父行挪走，子会话仍留在下面的项目树里。
    expect(
      find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.text('Implement desktop shell'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.text('Verify board interactions'),
      ),
      findsOneWidget,
    );
    final pin = find.descendant(
      of: pinned,
      matching: find.byIcon(FLucideIcons.pin),
    );
    final spinner = find.descendant(
      of: pinned,
      matching: find.byType(DwoStepSpinner),
    );
    final title = find.descendant(
      of: pinned,
      matching: find.text('Implement desktop shell'),
    );
    expect(pin, findsOneWidget);
    expect(spinner, findsOneWidget);
    expect(
      find.descendant(of: pinned, matching: find.byIcon(FLucideIcons.ellipsis)),
      findsNothing,
    );
    final pinBefore = tester.getCenter(pin);
    expect(pinBefore.dx, lessThan(tester.getTopLeft(title).dx));
    expect(
      tester.getCenter(spinner).dx,
      greaterThan(tester.getTopLeft(title).dx),
    );

    // 悬浮：转圈让位给三个点，pin 原地不动。
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(pinned));
    await tester.pumpAndSettle();
    expect(spinner, findsNothing);
    final dots = find.descendant(
      of: pinned,
      matching: find.byIcon(FLucideIcons.ellipsis),
    );
    expect(dots, findsOneWidget);
    expect(tester.getCenter(pin), pinBefore);
    expect(tester.getCenter(dots).dx, greaterThan(pinBefore.dx));

    // 移开：三个点收起，转圈回到行尾，pin 还是不动。
    await mouse.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    expect(spinner, findsOneWidget);
    expect(dots, findsNothing);
    expect(tester.getCenter(pin), pinBefore);
    expect(
      tester.getCenter(spinner).dx,
      greaterThan(tester.getTopLeft(title).dx),
    );
  });

  testWidgets('会话组：调起子 Agent 时父行显示 chevron、子行显示 bot，点击箭头收起与展开', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          shellControllerProvider.overrideWith(_TreeWorkShellController.new),
          ...guiModelFixtureOverrides,
          chatConversationProvider.overrideWith(
            () => ChatConversation(initial: shellChatConversation),
          ),
          shellTodoProvider.overrideWith(
            () => ShellTodoController(initial: ShellTodoView(todo: shellTodoMock)),
          ),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const ShellPage(),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    final sidebar = find.byType(ShellSidebar);
    Finder rowOf(String label) => find.ancestor(
      of: find.descendant(of: sidebar, matching: find.text(label)),
      matching: find.byType(DwoOuterShadow),
    );

    expect(find.text('模型算力性能测试工具'), findsOneWidget);
    expect(find.text('wb_proj_a 子任务'), findsOneWidget);

    final parentRow = rowOf('模型算力性能测试工具');
    final childRow = rowOf('wb_proj_a 子任务');
    final chevronUp = find.descendant(
      of: parentRow,
      matching: find.byIcon(FLucideIcons.chevronUp),
    );
    final botIcon = find.descendant(
      of: childRow,
      matching: find.byIcon(FLucideIcons.bot),
    );
    expect(chevronUp, findsOneWidget);
    expect(botIcon, findsOneWidget);
    expect(
      find.descendant(of: childRow, matching: find.byType(DwoStepSpinner)),
      findsOneWidget,
    );
    // 父行 chevron 与子行 bot 在同一列，父子标题也在同一列，且子行排在父行正下方。
    expect(
      tester.getCenter(chevronUp).dx,
      closeTo(tester.getCenter(botIcon).dx, 0.5),
    );
    expect(
      tester.getTopLeft(find.text('模型算力性能测试工具')).dx,
      closeTo(tester.getTopLeft(find.text('wb_proj_a 子任务')).dx, 0.5),
    );
    expect(
      tester.getCenter(childRow).dy,
      greaterThan(tester.getCenter(parentRow).dy),
    );

    // 点击父行箭头收起子会话。
    await tester.tap(chevronUp);
    await tester.pumpAndSettle();
    expect(find.text('wb_proj_a 子任务'), findsNothing);
    final chevronRight = find.descendant(
      of: rowOf('模型算力性能测试工具'),
      matching: find.byIcon(FLucideIcons.chevronRight),
    );
    expect(chevronRight, findsOneWidget);

    // 再次点击箭头展开子会话，并点击子会话打开对应标签。
    await tester.tap(chevronRight);
    await tester.pumpAndSettle();
    expect(find.text('wb_proj_a 子任务'), findsOneWidget);

    await tester.tap(find.text('wb_proj_a 子任务'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(container.read(shellControllerProvider).activeTab?.sessionId, 'w-sub-1');
  });
}

class _TreeWorkShellController extends ShellController {
  _TreeWorkShellController() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    projects: const [],
    workSessions: const [
      ShellWorkSession(
        id: 'w-parent',
        title: '模型算力性能测试工具',
        workspace: 'runtime/workspaces/w-parent',
        running: true,
        children: [
          ShellWorkSession(
            id: 'w-sub-1',
            title: 'wb_proj_a 子任务',
            workspace: 'runtime/workspaces/w-sub-1',
            agent: true,
            running: true,
          ),
        ],
      ),
    ],
  );
}
