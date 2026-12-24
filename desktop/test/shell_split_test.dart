import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodCall, MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/model/split_layout.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/widget/composer_action_button.dart';
import 'package:dwo_desktop/features/shell/widget/shell_composer.dart';
import 'package:dwo_desktop/features/shell/widget/shell_split_surface.dart';
import 'package:dwo_desktop/features/shell/widget/shell_status_bar.dart';
import 'package:dwo_desktop/features/shell/widget/shell_titlebar.dart';
import 'package:dwo_desktop/features/shell/widget/shell_todo.dart';
import 'package:dwo_desktop/features/shell/widget/split_layout_preview.dart';

import 'support/gui_fixtures.dart';

void main() {
  test('分屏：第二个窗格左右二等分', () {
    final group = ShellSplitGroup.single('a')
        .addPane('b', ShellSplitSlot.rightTop);
    expect(group.leftTabs, ['a']);
    expect(group.rightTabs, ['b']);
    expect(group.columnRatio, 0.5);
    expect(splitPlacementsFor(group), hasLength(2));
  });

  test('分屏：第三 / 第四个窗格形成 2×2', () {
    final three = ShellSplitGroup.single('a')
        .addPane('b', ShellSplitSlot.rightTop)
        .addPane('c', ShellSplitSlot.rightBottom);
    expect(three.leftTabs, ['a']);
    expect(three.rightTabs, ['b', 'c']);
    expect(three.paneCount, 3);

    final four = three.addPane('d', ShellSplitSlot.leftTop);
    expect(four.leftTabs, ['d', 'a']);
    expect(four.rightTabs, ['b', 'c']);
    expect(splitPlacementsFor(four), hasLength(4));
    expect(
      splitPlacementsFor(four)
          .every((item) => item.rect.width == 0.5 && item.rect.height == 0.5),
      isTrue,
    );
  });

  test('分屏：关掉一个 Tab 后面板会整理成 2 窗格', () {
    final group = ShellSplitGroup.single('a')
        .addPane('b', ShellSplitSlot.rightTop)
        .addPane('c', ShellSplitSlot.rightBottom)
        .addPane('d', ShellSplitSlot.leftBottom);
    final pruned = group.prune({'a', 'b', 'c', 'd'}..remove('a'));
    expect(pruned, isNotNull);
    expect(pruned!.paneCount, 3);
    expect(pruned.leftTabs, isNotEmpty);
    expect(pruned.rightTabs, hasLength(2));
  });

  test('分屏：清单刷新没删人时保留分割比例', () {
    final group = ShellSplitGroup.single('a')
        .addPane('b', ShellSplitSlot.rightTop)
        .copyWith(columnRatio: 0.7, rowRatio: 0.3);
    final pruned = group.prune({'a', 'b'});
    expect(pruned, same(group));
    expect(pruned!.columnRatio, 0.7);
    expect(pruned.rowRatio, 0.3);
  });

  test('控制器：开启、拖入、固定、拖动比例、取消分组', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    controller.addTab();
    controller.addTab();
    controller.addTab();
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();

    controller.toggleSplit(ids[0]);
    expect(container.read(shellControllerProvider).splitGroup?.paneCount, 1);

    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);
    var group = container.read(shellControllerProvider).splitGroup!;
    expect(group.leftTabs, [ids[0]]);
    expect(group.rightTabs, [ids[1]]);
    expect(container.read(shellControllerProvider).activeTabId, ids[1]);

    controller.addTabToSplit(ids[2], ShellSplitSlot.leftTop);
    group = container.read(shellControllerProvider).splitGroup!;
    expect(group.paneCount, 3);
    expect(group.leftTabs, hasLength(2));
    expect(group.rightTabs, hasLength(1));

    controller.setSplitRatios(columnRatio: 0.72, rowRatio: 0.34);
    group = container.read(shellControllerProvider).splitGroup!;
    expect(group.columnRatio, closeTo(0.72, 0.001));
    expect(group.rowRatio, closeTo(0.34, 0.001));

    controller.toggleSplit(ids[1]);
    expect(container.read(shellControllerProvider).splitGroup!.locked, isTrue);

    controller.ungroupSplit();
    expect(container.read(shellControllerProvider).splitGroup, isNull);
  });

  test('控制器：关掉组外 Tab 不动比例，关掉组内 Tab 会整理分组', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    for (var i = 0; i < 5; i++) {
      controller.addTab();
    }
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();
    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);
    controller.addTabToSplit(ids[2], ShellSplitSlot.leftTop);
    controller.addTabToSplit(ids[3], ShellSplitSlot.rightTop);
    controller.setSplitRatios(columnRatio: 0.7, rowRatio: 0.3);

    controller.closeTab(ids[4]);
    var group = container.read(shellControllerProvider).splitGroup!;
    expect(group.paneCount, 4);
    expect(group.columnRatio, closeTo(0.7, 0.001));
    expect(group.rowRatio, closeTo(0.3, 0.001));

    controller.closeTab(ids[0]);
    group = container.read(shellControllerProvider).splitGroup!;
    expect(group.paneCount, 3);
    expect(group.tabIds, isNot(contains(ids[0])));
  });

  test('控制器：单窗格分屏再点一次就退出，不留下假分组', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    controller.addTab();
    final id = container.read(shellControllerProvider).tabs.single.id;

    controller.toggleSplit(id);
    expect(container.read(shellControllerProvider).splitGroups, hasLength(1));
    expect(container.read(shellControllerProvider).splitGroup!.paneCount, 1);

    controller.toggleSplit(id);
    expect(container.read(shellControllerProvider).splitGroups, isEmpty);
    expect(container.read(shellControllerProvider).splitGroup, isNull);
  });

  test('控制器：单窗格临时分组在焦点离开时自动清掉', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    controller.addTab();
    controller.addTab();
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();

    controller.toggleSplit(ids[0]);
    expect(container.read(shellControllerProvider).splitGroup!.paneCount, 1);

    controller.selectTab(ids[1]);
    expect(container.read(shellControllerProvider).splitGroups, isEmpty);
    expect(container.read(shellControllerProvider).splitGroup, isNull);
  });

  test('控制器：固定之后还能再点开继续调节', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    controller.addTab();
    controller.addTab();
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();

    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);
    controller.toggleSplit(ids[0]);
    expect(container.read(shellControllerProvider).splitGroup!.locked, isTrue);

    controller.toggleSplit(ids[0]);
    expect(container.read(shellControllerProvider).splitGroup!.locked, isFalse);
    expect(container.read(shellControllerProvider).splitGroup!.paneCount, 2);
  });

  test('控制器：可以同时保留多个分屏组，切到组外不丢组', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    for (var i = 0; i < 5; i++) {
      controller.addTab();
    }
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();

    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);
    controller.toggleSplit(ids[0]);
    controller.toggleSplit(ids[2]);
    controller.addTabToSplit(ids[3], ShellSplitSlot.leftTop);

    var groups = container.read(shellControllerProvider).splitGroups;
    expect(groups, hasLength(2));
    expect(
      groups.map((group) => group.anchorTabId),
      containsAll([ids[0], ids[2]]),
    );
    expect(
      container.read(shellControllerProvider).splitGroup!.anchorTabId,
      ids[2],
    );

    controller.setSplitRatios(groupId: ids[0], columnRatio: 0.7);
    groups = container.read(shellControllerProvider).splitGroups;
    expect(
      groups.firstWhere((group) => group.anchorTabId == ids[0]).columnRatio,
      closeTo(0.7, 0.001),
    );
    expect(
      groups.firstWhere((group) => group.anchorTabId == ids[2]).columnRatio,
      closeTo(0.5, 0.001),
    );

    controller.selectTab(ids[4]);
    expect(container.read(shellControllerProvider).splitGroup, isNull);
    expect(container.read(shellControllerProvider).splitGroups, hasLength(2));

    controller.selectTab(ids[2]);
    expect(
      container.read(shellControllerProvider).splitGroup!.anchorTabId,
      ids[2],
    );

    controller.ungroupSplit(ids[0]);
    groups = container.read(shellControllerProvider).splitGroups;
    expect(groups, hasLength(1));
    expect(groups.single.anchorTabId, ids[2]);
  });

  test('控制器：标签条整组拖动时按整组重排', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    for (var i = 0; i < 3; i++) {
      controller.addTab();
    }
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();
    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);

    controller.reorderTabs([ids[2], ids[0], ids[1]]);
    expect(container.read(shellControllerProvider).tabs.map((tab) => tab.id), [
      ids[2],
      ids[0],
      ids[1],
    ]);
  });

  testWidgets('普通聊天 Tab 图标不误触分屏；进入分屏后点分组分屏图标可锁定', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    controller.addTab();
    controller.addTab();
    controller.addTab();
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(
            body: SizedBox(
              width: 1184,
              height: DwoMetrics.shellTitlebarHeight,
              child: ShellTitlebar(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final firstTab = find.byType(ShellTabView).first;
    final chatIcon = find.descendant(
      of: firstTab,
      matching: find.byIcon(FLucideIcons.messageSquare),
    );
    await tester.tap(chatIcon);
    await tester.pump();
    // 未绑定会话的新标签仍然只切换，不弹会话详情，也不触发分屏。
    expect(find.byKey(const ValueKey('session-details-popover')), findsNothing);
    expect(container.read(shellControllerProvider).splitGroup, isNull);

    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);
    await tester.pump();
    expect(container.read(shellControllerProvider).splitGroup!.paneCount, 2);

    final splitIcon = find.descendant(
      of: find.byType(ShellSplitTabView),
      matching: find.byIcon(FLucideIcons.splitSquareHorizontal),
    );
    await tester.tap(splitIcon);
    await tester.pump();
    expect(container.read(shellControllerProvider).splitGroup!.locked, isTrue);
  });

  testWidgets('悬浮分屏按钮会出布局预览', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    controller.addTab();
    final id = container.read(shellControllerProvider).tabs.single.id;
    controller.toggleSplit(id);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(
            body: SizedBox(
              width: 1184,
              height: DwoMetrics.shellTitlebarHeight,
              child: ShellTitlebar(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final icon = find.descendant(
      of: find.byType(ShellTabView).first,
      matching: find.byIcon(FLucideIcons.splitSquareHorizontal),
    );
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(tester.getCenter(icon)));
    await tester.pump(const Duration(milliseconds: 240));
    expect(find.byType(SplitLayoutPreview), findsOneWidget);

    await tester.sendEventToBinding(pointer.hover(const Offset(900, 400)));
    await tester.pump();
    expect(find.byType(SplitLayoutPreview), findsNothing);
  });

  testWidgets('悬浮普通 chat 图标保持消息图标，不切换成分屏图标', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(shellControllerProvider.notifier).addTab();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(
            body: SizedBox(
              width: 1184,
              height: DwoMetrics.shellTitlebarHeight,
              child: ShellTitlebar(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final tab = find.byType(ShellTabView);
    final chatIcon = find.descendant(
      of: tab,
      matching: find.byIcon(FLucideIcons.messageSquare),
    );
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(tester.getCenter(chatIcon)));
    await tester.pump(const Duration(milliseconds: 220));

    expect(
      find.descendant(
        of: tab,
        matching: find.byIcon(FLucideIcons.splitSquareHorizontal),
      ),
      findsNothing,
    );
    expect(find.byType(SplitLayoutPreview), findsNothing);

    await tester.sendEventToBinding(pointer.hover(const Offset(900, 400)));
    await tester.pump();
  });

  testWidgets('分屏组：悬浮分屏按钮显示当前组结构', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    controller.addTab();
    controller.addTab();
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();
    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(
            body: SizedBox(
              width: 1184,
              height: DwoMetrics.shellTitlebarHeight,
              child: ShellTitlebar(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final icon = find.descendant(
      of: find.byType(ShellSplitTabView),
      matching: find.byIcon(FLucideIcons.splitSquareHorizontal),
    );
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(tester.getCenter(icon)));
    await tester.pump(const Duration(milliseconds: 240));

    final preview = tester.widget<SplitLayoutPreview>(
      find.byType(SplitLayoutPreview),
    );
    expect(preview.group.paneCount, 2);
    expect(find.textContaining('准备就绪'), findsNothing);
    expect(find.textContaining('点击分屏按钮开始'), findsNothing);

    await tester.sendEventToBinding(pointer.hover(const Offset(900, 400)));
    await tester.pump();
    expect(find.byType(SplitLayoutPreview), findsNothing);
  });

  testWidgets('右键分屏按钮：确认后取消分组', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    controller.addTab();
    controller.addTab();
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();
    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(
            body: SizedBox(
              width: 1184,
              height: DwoMetrics.shellTitlebarHeight,
              child: ShellTitlebar(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final icon = find.descendant(
      of: find.byType(ShellSplitTabView),
      matching: find.byIcon(FLucideIcons.splitSquareHorizontal),
    );
    final gesture = await tester.startGesture(
      tester.getCenter(icon),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await gesture.up();
    await tester.pumpAndSettle();

    expect(find.text('取消分屏分组'), findsOneWidget);
    await tester.tap(find.text('取消分组'));
    await tester.pumpAndSettle();
    expect(container.read(shellControllerProvider).splitGroup, isNull);
  });

  testWidgets('分屏工作区：两窗格 + 可拖分割线', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    controller.addTab();
    controller.addTab();
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();
    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(
            body: SizedBox(width: 900, height: 600, child: _SplitHarness()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ShellSplitPane), findsNWidgets(2));
    for (final id in ids) {
      final frame = tester.widget<Container>(
        find.byKey(ValueKey('split-pane-frame:$id')),
      );
      expect(frame.decoration, isNull);
      expect(frame.margin, isNull);
    }
    final left = tester.getRect(find.byKey(ValueKey('split-pane:${ids[0]}')));
    final right = tester.getRect(find.byKey(ValueKey('split-pane:${ids[1]}')));
    expect(left.left, lessThan(right.left));
    expect(left.right, lessThanOrEqualTo(right.left + 6));

    final divider = find.byKey(const ValueKey('split-divider-column'));
    expect(divider, findsOneWidget);
    await tester.drag(divider, const Offset(50, 0));
    await tester.pump();
    expect(
      container.read(shellControllerProvider).splitGroup!.columnRatio,
      greaterThan(0.5),
    );
  });

  testWidgets('分屏工作区：静止时不画分割线，窗格也不描边', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    controller.addTab();
    controller.addTab();
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();
    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(
            body: SizedBox(width: 900, height: 600, child: _SplitHarness()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 鼠标没压上来时分割线一个像素都不落：分屏不会平白多出一条亮线。
    final line = find.descendant(
      of: find.byKey(const ValueKey('split-divider-column')),
      matching: find.byType(Container),
    );
    expect(line, findsOneWidget);
    expect(tester.getSize(line).width, 0);
    final lineBox = tester.widget<Container>(line).decoration;
    expect(
      lineBox is BoxDecoration ? lineBox.color : null,
      const Color(0x00000000),
    );

    // 窗格外面也不再套一层描边：聚焦状态只由标签条上的 Tab 表达。
    for (final id in ids) {
      final frame = tester.widget<Container>(
        find.byKey(ValueKey('split-pane-frame:$id')),
      );
      expect(frame.child, isA<ProviderScope>());
    }
  });

  testWidgets('分屏工作区：四等分时横分割线横跨整行', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    for (var i = 0; i < 4; i++) {
      controller.addTab();
    }
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();
    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);
    controller.addTabToSplit(ids[2], ShellSplitSlot.leftTop);
    controller.addTabToSplit(ids[3], ShellSplitSlot.rightTop);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(
            body: SizedBox(width: 900, height: 600, child: _SplitHarness()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ShellSplitPane), findsNWidgets(4));
    final horizontal = tester.getRect(
      find.byKey(const ValueKey('split-divider-row')),
    );
    final surfaceWidth = tester.getSize(find.byType(ShellSplitSurface)).width;
    expect(horizontal.width, closeTo(surfaceWidth, 1));
    final topLeft = tester.getRect(
      find.byKey(ValueKey('split-pane:${ids[2]}')),
    );
    final bottomRight = tester.getRect(
      find.byKey(ValueKey('split-pane:${ids[1]}')),
    );
    expect(topLeft.top, lessThan(bottomRight.top));
    expect(topLeft.left, lessThan(bottomRight.left));
  });

  testWidgets('分屏工作区：每个窗格都有输入条和状态栏', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    controller.addTab();
    controller.addTab();
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();
    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(
            body: SizedBox(width: 900, height: 600, child: _SplitHarness()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ShellSplitPane), findsNWidgets(2));
    expect(find.byType(ShellComposerWrap), findsNWidgets(2));
    expect(find.byType(ShellStatusBar), findsNWidgets(2));
    for (final id in ids) {
      final pane = find.byKey(ValueKey('split-pane:$id'));
      expect(
        find.descendant(of: pane, matching: find.byType(ShellComposerWrap)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: pane, matching: find.byType(ShellStatusBar)),
        findsOneWidget,
      );
    }
    // 点非活动窗格的状态栏，焦点必须先落到这个窗格，后面的配置浮层
    // 才不会改到隔壁。
    final inactiveBar = find.byKey(ValueKey('split-status-bar:${ids[0]}'));
    await tester.tap(
      find.descendant(
        of: inactiveBar,
        matching: find.byIcon(FLucideIcons.shieldAlert),
      ),
    );
    await tester.pumpAndSettle();
    expect(container.read(shellControllerProvider).activeTabId, ids[0]);
    expect(
      container.read(shellControllerProvider).popup?.popup,
      ShellPopup.policy,
    );
    container.read(shellControllerProvider.notifier).closePopup();
    await tester.pump();
    // 读屏直接执行按钮动作，没有鼠标按下事件，也要切到正确的窗格。
    final other = find.byKey(ValueKey('split-status-bar:${ids[1]}'));
    final trigger = tester.getSemantics(
      find.descendant(
        of: other,
        matching: find.byIcon(FLucideIcons.shieldAlert),
      ),
    );
    tester.semantics.tap(
      find.semantics.byPredicate((node) => node.id == trigger.id),
    );
    await tester.pumpAndSettle();
    expect(container.read(shellControllerProvider).activeTabId, ids[1]);
    expect(
      container.read(shellControllerProvider).popup?.popup,
      ShellPopup.policy,
    );
    controller.closePopup();
    await tester.pump();
  });

  testWidgets('分屏工作区：动作键按各自会话显示停止 / 继续', (tester) async {
    final container = ProviderContainer(
      overrides: [
        shellControllerProvider.overrideWith(
          () => ShellController(fixtureMode: true),
        ),
        acpSessionProvider('running').overrideWithValue(
          const AcpSessionView(sessionId: 'running', state: 'running'),
        ),
        acpSessionProvider('paused').overrideWithValue(
          const AcpSessionView(
            sessionId: 'paused',
            state: 'idle',
            stopReason: 'cancelled',
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    controller.openSession(const ShellSession(id: 'running', title: 'Running'));
    controller.openSession(const ShellSession(id: 'paused', title: 'Paused'));
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();
    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(
            body: SizedBox(width: 900, height: 600, child: _SplitHarness()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final runningPane = find.byKey(ValueKey('split-pane:${ids[0]}'));
    final pausedPane = find.byKey(ValueKey('split-pane:${ids[1]}'));
    expect(
      find.descendant(
        of: runningPane,
        matching: find.byKey(ComposerActionButton.stopKey),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: pausedPane,
        matching: find.byKey(ComposerActionButton.resumeKey),
      ),
      findsOneWidget,
    );
  });

  testWidgets('分屏工作区：两个窗格都显示自己的 Todo / 子 Agent', (tester) async {
    const planA = {
      'entries': [
        {'content': '左边第一步', 'status': 'in_progress'},
      ],
    };
    const planB = {
      'entries': [
        {'content': '右边第一步', 'status': 'in_progress'},
      ],
    };
    final container = ProviderContainer(
      overrides: [
        shellControllerProvider.overrideWith(
          () => ShellController(fixtureMode: true),
        ),
        acpSessionProvider('a').overrideWithValue(
          const AcpSessionView(sessionId: 'a', state: 'running', plan: planA),
        ),
        acpSessionProvider('b').overrideWithValue(
          const AcpSessionView(sessionId: 'b', state: 'running', plan: planB),
        ),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    controller.openSession(
      const ShellSession(id: 'a', title: 'A', hasConversation: true),
    );
    controller.openSession(
      const ShellSession(id: 'b', title: 'B', hasConversation: true),
    );
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();
    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);
    // 只让左边那格聚焦：右边那格不聚焦也必须照画自己的那两段。
    controller.selectTab(ids[0]);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(
            body: SizedBox(width: 1200, height: 700, child: _SplitHarness()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ShellTodoStrips), findsNWidgets(2));
    expect(
      find.descendant(
        of: find.byKey(ValueKey('split-pane:${ids[0]}')),
        matching: find.textContaining('左边第一步'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(ValueKey('split-pane:${ids[1]}')),
        matching: find.textContaining('右边第一步'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('分屏组：顶部合并成一个整体，每个标题都有关闭按钮', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    for (var i = 0; i < 3; i++) {
      controller.addTab();
    }
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();
    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(
            body: SizedBox(
              width: 1184,
              height: DwoMetrics.shellTitlebarHeight,
              child: ShellTitlebar(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final groupTab = find.byType(ShellSplitTabView);
    expect(groupTab, findsOneWidget);
    expect(find.byKey(ValueKey('split-group-tab:${ids[0]}')), findsOneWidget);
    final tabs = find.byType(ShellTabView);
    expect(tabs, findsOneWidget);
    expect(
      find.descendant(of: groupTab, matching: find.byType(TabCloseButton)),
      findsNWidgets(2),
    );
    expect(
      find.descendant(of: tabs, matching: find.byType(TabCloseButton)),
      findsNothing,
    );
    expect(
      find.byKey(ValueKey('split-group-separator:${ids[0]}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('split-group-separator:${ids[1]}')),
      findsNothing,
    );
  });

  testWidgets('分屏组：在标签条里拖动时整组一起移动', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    for (var i = 0; i < 3; i++) {
      controller.addTab();
    }
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();
    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);
    controller.toggleSplit(ids[0]);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(
            body: SizedBox(
              width: 1184,
              height: DwoMetrics.shellTitlebarHeight,
              child: ShellTitlebar(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final group = find.byKey(ValueKey('split-group-tab:${ids[0]}'));
    expect(group, findsOneWidget);
    final groupWidth = tester.getSize(group).width;
    final dragHandle = find.descendant(
      of: group,
      matching: find.byIcon(FLucideIcons.splitSquareHorizontal),
    );
    await tester.timedDrag(
      dragHandle,
      Offset(groupWidth + 20, 0),
      const Duration(milliseconds: 600),
    );
    await tester.pumpAndSettle();

    expect(container.read(shellControllerProvider).tabs.map((tab) => tab.id), [
      ids[2],
      ids[0],
      ids[1],
    ]);
  });

  testWidgets('拖拽样式：普通模式不用胶囊，分屏编辑模式才用', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    for (var i = 0; i < 4; i++) {
      controller.addTab();
    }
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();
    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);
    controller.toggleSplit(ids[0]);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(
            body: SizedBox(
              width: 1184,
              height: DwoMetrics.shellTitlebarHeight,
              child: ShellTitlebar(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final group = find.byKey(ValueKey('split-group-tab:${ids[0]}'));
    final groupIcon = find.descendant(
      of: group,
      matching: find.byIcon(FLucideIcons.splitSquareHorizontal),
    );
    final normalTab = find.byType(ShellTabView).first;

    // 普通模式：普通 Tab 和整组分屏 Tab 都只是普通排序，不弹胶囊。
    var gesture = await tester.startGesture(tester.getCenter(normalTab));
    await gesture.moveBy(const Offset(24, 0));
    await tester.pump();
    expect(find.byType(SplitTabDragFeedback), findsNothing);
    await gesture.cancel();
    await tester.pumpAndSettle();

    gesture = await tester.startGesture(tester.getCenter(groupIcon));
    await gesture.moveBy(const Offset(24, 0));
    await tester.pump();
    expect(find.byType(SplitTabDragFeedback), findsNothing);
    await gesture.cancel();
    await tester.pumpAndSettle();

    // 点分屏按钮进入编辑模式：整组、组内标题、普通 Tab 都改用胶囊。
    await tester.tap(groupIcon);
    await tester.pumpAndSettle();

    gesture = await tester.startGesture(tester.getCenter(groupIcon));
    await gesture.moveBy(const Offset(24, 0));
    await tester.pump();
    expect(find.byType(SplitTabDragFeedback), findsOneWidget);
    await gesture.cancel();
    await tester.pumpAndSettle();

    final paneB = find.descendant(
      of: group,
      matching: find.byWidgetPredicate(
        (widget) => widget is Draggable<String> && widget.data == ids[1],
      ),
    );
    gesture = await tester.startGesture(tester.getCenter(paneB));
    await gesture.moveBy(const Offset(24, 0));
    await tester.pump();
    expect(find.byType(SplitTabDragFeedback), findsOneWidget);
    await gesture.cancel();
    await tester.pumpAndSettle();

    gesture = await tester.startGesture(tester.getCenter(normalTab));
    await gesture.moveBy(const Offset(0, 24));
    await tester.pump();
    expect(find.byType(SplitTabDragFeedback), findsOneWidget);
    await gesture.cancel();
    await tester.pumpAndSettle();
  });

  testWidgets('分屏组：拖组内标题交换两个窗格的位置', (tester) async {
    final container = ProviderContainer(
      overrides: [
        shellControllerProvider.overrideWith(
          () => ShellController(fixtureMode: true),
        ),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(shellControllerProvider.notifier);
    controller.openSession(const ShellSession(id: 'a', title: 'Pane A'));
    controller.openSession(const ShellSession(id: 'b', title: 'Pane B'));
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();
    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(
            body: SizedBox(
              width: 1184,
              height: DwoMetrics.shellTitlebarHeight,
              child: ShellTitlebar(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final group = find.byType(ShellSplitTabView);
    final paneA = find.descendant(of: group, matching: find.text('Pane A'));
    final paneB = find.descendant(of: group, matching: find.text('Pane B'));
    final from = tester.getCenter(paneB);
    final to = tester.getCenter(paneA);
    final gesture = await tester.startGesture(from);
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    expect(find.byType(SplitTabDragFeedback), findsOneWidget);
    await gesture.moveTo(to);
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    final swapped = container.read(shellControllerProvider).splitGroup!;
    expect(swapped.leftTabs, [ids[1]]);
    expect(swapped.rightTabs, [ids[0]]);
    expect(container.read(shellControllerProvider).tabs.map((tab) => tab.id), [
      ids[1],
      ids[0],
    ]);
  });

  testWidgets('编辑模式：拖组内标题到工作区显示落点示意并换位', (tester) async {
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
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    final controller = container.read(shellControllerProvider.notifier);
    controller.addTab();
    controller.addTab();
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();
    controller.toggleSplit(ids[0]);
    controller.addTabToSplit(ids[1], ShellSplitSlot.rightTop);
    await tester.pumpAndSettle();

    final group = find.byType(ShellSplitTabView);
    final paneA = find.descendant(
      of: group,
      matching: find.byWidgetPredicate(
        (widget) => widget is Draggable<String> && widget.data == ids[0],
      ),
    );
    final surface = find.byType(ShellSplitSurface);
    final target = tester.getCenter(surface) + const Offset(200, 0);
    final gesture = await tester.startGesture(tester.getCenter(paneA));
    await gesture.moveBy(const Offset(0, 40));
    await tester.pump();
    await gesture.moveTo(target);
    await tester.pump(const Duration(milliseconds: 80));

    expect(find.byType(SplitDropOverlay), findsOneWidget);
    expect(find.byType(SplitLayoutPreview), findsNothing);

    await gesture.up();
    await tester.pumpAndSettle();

    final swapped = container.read(shellControllerProvider).splitGroup!;
    expect(swapped.leftTabs, [ids[1]]);
    expect(swapped.rightTabs, [ids[0]]);
  });

  testWidgets('从标签条把另一个 Tab 拖进分屏右侧', (tester) async {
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
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ShellPage)),
    );
    final controller = container.read(shellControllerProvider.notifier);
    controller.addTab();
    controller.addTab();
    controller.addTab();
    final ids = container
        .read(shellControllerProvider)
        .tabs
        .map((tab) => tab.id)
        .toList();
    controller.toggleSplit(ids[0]);
    await tester.pumpAndSettle();

    final secondTab = find.byType(ShellTabView).at(1);
    final surface = find.byType(ShellSplitSurface);
    final target = tester.getCenter(surface) + const Offset(180, 40);
    final gesture = await tester.startGesture(tester.getCenter(secondTab));
    await gesture.moveBy(const Offset(0, 40));
    await tester.pump();
    await gesture.moveTo(target);
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byType(SplitDropOverlay), findsOneWidget);
    expect(find.byType(SplitTabDragFeedback), findsOneWidget);

    await gesture.up();
    await tester.pumpAndSettle();

    final group = container.read(shellControllerProvider).splitGroup!;
    expect(group.paneCount, 2);
    expect(group.leftTabs, [ids[0]]);
    expect(group.rightTabs, [ids[1]]);
  });

  testWidgets(
    'macOS 分屏编辑态拖 Tab 进分屏不误触窗口 startDragging',
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
    (tester) async {
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('window_manager'),
        (call) async {
          calls.add(call);
          return call.method == 'isFullScreen' ? false : null;
        },
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          null,
        ),
      );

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
            builder: (context, child) =>
                Material(type: MaterialType.transparency, child: child),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(ShellPage)),
      );
      final controller = container.read(shellControllerProvider.notifier);
      controller.addTab();
      controller.addTab();
      final ids = container
          .read(shellControllerProvider)
          .tabs
          .map((tab) => tab.id)
          .toList();
      controller.toggleSplit(ids[0]);
      await tester.pumpAndSettle();

      final secondTab = find.byType(ShellTabView).at(1);
      final surface = find.byType(ShellSplitSurface);
      final target = tester.getCenter(surface) + const Offset(180, 40);
      final gesture = await tester.startGesture(
        tester.getCenter(secondTab),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveBy(const Offset(0, 40));
      await tester.pump();
      await gesture.moveTo(target);
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.byType(SplitDropOverlay), findsOneWidget);
      expect(find.byType(SplitTabDragFeedback), findsOneWidget);

      await gesture.up();
      await tester.pumpAndSettle();

      expect(calls.map((c) => c.method), isNot(contains('startDragging')));
      final group = container.read(shellControllerProvider).splitGroup!;
      expect(group.paneCount, 2);
      expect(group.leftTabs, [ids[0]]);
      expect(group.rightTabs, [ids[1]]);
    },
  );
}

class _SplitHarness extends ConsumerWidget {
  const _SplitHarness();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final group = ref.watch(
      shellControllerProvider.select((state) => state.splitGroup),
    );
    if (group == null) return const SizedBox.shrink();
    return ShellSplitSurface(group: group);
  }
}
