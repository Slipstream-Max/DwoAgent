import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/design/components/dwo_window_controls.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/state/tab_peel.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar_transition.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';
import 'package:dwo_desktop/features/shell/widget/shell_titlebar.dart';

void main() {
  test('壳层初始状态里没有 Tab', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final state = container.read(shellControllerProvider);
    expect(state.tabs, isEmpty);
    expect(state.activeTabId, isNull);
    // 侧栏也不高亮任何一行。
    expect(state.selectedSessionId, isNull);
  });

  test('moveTab：只改排列，不动当前选中', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(shellControllerProvider.notifier);
    for (var i = 0; i < 3; i++) {
      notifier.addTab();
    }
    final before = container.read(shellControllerProvider).tabs;
    final active = container.read(shellControllerProvider).activeTabId;

    notifier.moveTab(0, 2);
    expect(container.read(shellControllerProvider).tabs.map((tab) => tab.id), [
      before[1].id,
      before[2].id,
      before[0].id,
    ]);
    expect(container.read(shellControllerProvider).activeTabId, active);

    notifier.moveTab(2, 0);
    expect(container.read(shellControllerProvider).tabs.map((tab) => tab.id), [
      before[0].id,
      before[1].id,
      before[2].id,
    ]);
    expect(container.read(shellControllerProvider).activeTabId, active);
  });

  testWidgets('Titlebar：启动只有 `+`，点它加一个 New Session', (tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1184,
              height: DwoMetrics.shellTitlebarHeight,
              child: ShellTitlebar(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(ShellTabView), findsNothing);
    expect(find.byIcon(FLucideIcons.plus), findsOneWidget);
    final plus = find.ancestor(
      of: find.byIcon(FLucideIcons.plus),
      matching: find.byType(SquareIconButton),
    );
    // 空标签栏的首颗按钮按悬停底色对齐，左、上、下等距。
    final header = tester.getRect(
      find.byKey(const ValueKey('titlebar-surface')),
    );
    final button = tester.getRect(plus);
    expect(button.left - header.left, button.top - header.top);
    expect(button.left - header.left, header.bottom - button.bottom);

    await tester.tap(find.byIcon(FLucideIcons.plus));
    await tester.pump();

    expect(find.byType(ShellTabView), findsOneWidget);
    expect(find.text('新会话'), findsOneWidget);
    // 贴边：第一条 Tab 直接坐在内容区左沿上，没有外留白、也没有左反角。
    expect(
      tester.getRect(find.byType(ShellTabView).first).left,
      closeTo(DwoMetrics.shellSidebarWidth, 0.5),
    );
    expect(
      tester.widget<ShellTabView>(find.byType(ShellTabView).first).leftFoot,
      0,
    );
    // 单条 Tab 不再铺到整条标题栏，最多 `shellTabMaxWidth`。
    expect(
      tester.widget<ShellTabView>(find.byType(ShellTabView)).width,
      DwoMetrics.shellTabMaxWidth,
    );
    final tabRect = tester.getRect(find.byType(ShellTabView));
    // 标签点击区域占满标题栏高度，选中底色与槽位四边各留 3。
    final selection = find.descendant(
      of: find.byType(ShellTabView),
      matching: find.byWidgetPredicate(
        (w) => w is DecoratedBox && w.decoration is ShapeDecoration,
      ),
    );
    expect(tabRect.height, DwoMetrics.shellTitlebarHeight);
    expect(tester.getRect(selection), tabRect.deflate(3));
    // 比较两块底色的边缘，间距与相邻的两条工作区标签一致。
    expect(
      tester.getRect(plus).left - tester.getRect(selection).right,
      DwoMetrics.workspaceTabInset.horizontal,
    );
    expect(
      tester.getSize(plus),
      const Size.square(DwoMetrics.shellSmallButton),
    );
    // `+` 和窗口三大金刚都按整条 40 高居中，不能一个高一个低。
    expect(
      tester.getCenter(find.byIcon(FLucideIcons.plus)).dy,
      tester.getCenter(find.byIcon(FLucideIcons.minus)).dy,
    );

    await tester.tap(find.byType(TabCloseButton));
    await tester.pumpAndSettle();
    expect(find.byType(ShellTabView), findsNothing);
    expect(tester.getRect(plus), button);
  });

  testWidgets('侧栏收起：第一条 Tab 贴紧折叠按钮', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(shellControllerProvider.notifier).addTab();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1184,
              height: DwoMetrics.shellTitlebarHeight,
              // 直接给 1，相当于侧栏已经完全收起，不用等过渡动画。
              child: ShellSidebarScope(progress: 1, child: ShellTitlebar()),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final listRect = tester.getRect(find.byType(ReorderableListView));
    // 收起后右边那 8px 收成 4，剩下 6px 让给第一条 Tab 的左脚。
    final collapsedLeft = DwoMetrics.shellSidebarToggleCollapsedWidth;
    expect(listRect.left, closeTo(collapsedLeft, 0.5));
    // Tab 本体离按钮右沿 10px，其中 6px 是它自己的反角、4px 是空。
    expect(
      tester.getRect(find.byType(ShellTabView).first).left,
      closeTo(
        DwoMetrics.shellSidebarToggleCollapsedWidth + DwoMetrics.shellTabFoot,
        0.5,
      ),
    );
  });

  testWidgets('Titlebar：拖左上角品牌区能拖动窗口', (tester) async {
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('window_manager'), (
      call,
    ) async {
      calls.add(call);
      // `startDragging` 在 Windows 上会先问一句是不是全屏。
      return call.method == 'isFullScreen' ? false : null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        const MethodChannel('window_manager'),
        null,
      ),
    );

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1184,
              height: DwoMetrics.shellTitlebarHeight,
              child: ShellTitlebar(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 品牌文字不能把指针吃掉，否则后面的窗口拖动层收不到这一次 pan。
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('DwoAgent')),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveBy(const Offset(20, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(60, 20));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(calls.map((call) => call.method), contains('startDragging'));
  });

  testWidgets('Titlebar：触控板双指拖动能移动窗口', (tester) async {
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('window_manager'), (
      call,
    ) async {
      calls.add(call);
      return call.method == 'isFullScreen' ? false : null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        const MethodChannel('window_manager'),
        null,
      ),
    );

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1184,
              height: DwoMetrics.shellTitlebarHeight,
              child: ShellTitlebar(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final cursor = tester.getCenter(find.text('DwoAgent'));
    final trackpad = await tester.createGesture(
      kind: PointerDeviceKind.trackpad,
    );
    await trackpad.panZoomStart(cursor);
    await tester.pump();
    await tester.pump();
    expect(calls.map((call) => call.method), contains('startDragging'));
    await trackpad.panZoomEnd();
  });

  testWidgets('Titlebar：把品牌区和加号右侧空白报成原生拖动区', (tester) async {
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('dwo/window_drag'), (
      call,
    ) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        const MethodChannel('dwo/window_drag'),
        null,
      ),
    );

    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1184,
              height: DwoMetrics.shellTitlebarHeight,
              child: ShellTitlebar(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(calls, isNotEmpty);
    final rects = calls.last.arguments as List<dynamic>;
    // 两个矩形 × 四个物理像素坐标。
    expect(rects, hasLength(8));
    expect(rects.every((value) => value is double), isTrue);
    expect(rects[2], greaterThan(rects[0]));
    expect(rects[3], greaterThan(rects[1]));
    expect(rects[6], greaterThan(rects[4]));
    expect(rects[7], greaterThan(rects[5]));

    // 启动时没有 Tab，`+` 右侧的空白从搜索区后面一直铺到窗口按钮。
    // 开出一条 Tab 后这段空白整体右移，原生拖动区必须跟着重报 —— 否则
    // 旧矩形会盖住新出现的 Tab，点 Tab / 拖 Tab 都会被 Windows 当成拖窗口。
    container.read(shellControllerProvider.notifier).addTab();
    await tester.pumpAndSettle();
    expect(calls.length, greaterThan(1), reason: 'Tab 出现后要重新上报拖动区');

    final updated = calls.last.arguments as List<dynamic>;
    expect(updated, hasLength(8));
    final dpr = tester.view.devicePixelRatio;
    final lastTabRight =
        tester.getRect(find.byType(ShellTabView).last).right * dpr;
    expect(updated[4], greaterThan(lastTabRight), reason: '拖动区不能盖住 Tab');
    final arrow = find.byKey(const ValueKey('tab-create-menu-root'));
    expect(
      updated[4],
      greaterThanOrEqualTo(tester.getRect(arrow).right * dpr),
      reason: '拖动区不能盖住新建菜单',
    );
  });

  testWidgets('设置模式：Tab 一条都不选中，点 Tab 退出设置切回会话', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(shellControllerProvider.notifier);
    notifier.addTab();
    final tabId = container.read(shellControllerProvider).tabs.single.id;
    notifier.openSettings();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 1184,
              height: DwoMetrics.shellTitlebarHeight,
              child: ShellTitlebar(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 设置模式跟工具 / 任务页同一套：Tab 都在，但一条不选中。
    expect(
      tester.widget<ShellTabView>(find.byType(ShellTabView)).active,
      isFalse,
    );

    // 点 Tab 就切回那个会话、顺便退出设置。
    await tester.tap(find.byType(ShellTabView));
    await tester.pump();

    final state = container.read(shellControllerProvider);
    expect(state.settingsSection, isNull);
    expect(state.activeTabId, tabId);
    expect(
      tester.widget<ShellTabView>(find.byType(ShellTabView)).active,
      isTrue,
    );
  });

  testWidgets('Tab 条：纵向鼠标滚轮也能横向滚动', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(shellControllerProvider.notifier);
    for (var i = 0; i < 8; i++) {
      notifier.addTab();
    }

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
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

    final listView = tester.widget<ReorderableListView>(
      find.descendant(
        of: find.byType(ShellTitlebar),
        matching: find.byType(ReorderableListView),
      ),
    );
    final controller = listView.scrollController!;
    expect(controller.position.maxScrollExtent, greaterThan(0));
    expect(controller.offset, 0);

    final center = tester.getCenter(find.byType(ReorderableListView));
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(center));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 120)));
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));

    // 反向滚轮能往回滚，不会只认一个方向。
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, -120)));
    await tester.pumpAndSettle();
    expect(controller.offset, 0);
  });

  testWidgets('Tab 条：`+` 跟着最后一条 Tab 走，铺满后停在右端', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(shellControllerProvider.notifier);
    notifier.addTab();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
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

    final plus = find.byIcon(FLucideIcons.plus);
    final controls = find.byType(DwoWindowControls);
    final plusButton = find.ancestor(
      of: plus,
      matching: find.byType(SquareIconButton),
    );
    double plusLeft() => tester.getTopLeft(plusButton).dx;
    double lastTabRight() =>
        tester.getRect(find.byType(ShellTabView).last).right;

    // 只有一条 Tab：`+` 就在它右边，离窗口右端还很远。
    final firstLeft = plusLeft();
    expect(
      tester.getRect(plusButton).right,
      lessThan(tester.getTopLeft(controls).dx - 100),
    );
    expect(firstLeft - lastTabRight(), DwoMetrics.workspaceTabInset.left);

    // 再加两条：标签条变长，`+` 跟着往右挪，仍然贴着最后一条。
    notifier.addTab();
    notifier.addTab();
    await tester.pumpAndSettle();
    expect(plusLeft(), greaterThan(firstLeft));
    expect(plusLeft() - lastTabRight(), DwoMetrics.workspaceTabInset.left);

    // 下拉按钮始终紧跟在加号之后，标签很多时两者都留在滚动区外。
    for (var i = 0; i < 8; i++) {
      notifier.addTab();
    }
    await tester.pumpAndSettle();
    final stoppedRight = tester.getRect(plusButton).right;
    expect(
      stoppedRight,
      closeTo(
        tester
            .getTopLeft(find.byKey(const ValueKey('tab-create-menu-root')))
            .dx,
        0.5,
      ),
    );

    notifier.addTab();
    notifier.addTab();
    await tester.pumpAndSettle();
    expect(tester.getRect(plusButton).right, closeTo(stoppedRight, 0.5));
  });

  testWidgets('Tab 条：拖拽 Tab 改变顺序', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(shellControllerProvider.notifier);
    for (var i = 0; i < 3; i++) {
      notifier.addTab();
    }
    final before = container.read(shellControllerProvider).tabs;
    final active = container.read(shellControllerProvider).activeTabId;

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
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
    final tabWidth = tester.getSize(firstTab).width;
    await tester.timedDrag(
      firstTab,
      Offset(tabWidth + 20, 0),
      const Duration(milliseconds: 600),
    );
    await tester.pumpAndSettle();

    expect(container.read(shellControllerProvider).tabs.map((tab) => tab.id), [
      before[1].id,
      before[0].id,
      before[2].id,
    ]);
    expect(container.read(shellControllerProvider).activeTabId, active);
  });

  testWidgets('Tab 条：拖过 `+` 时 `+` 不动', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(shellControllerProvider.notifier);
    for (var i = 0; i < 3; i++) {
      notifier.addTab();
    }

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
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

    final plus = find.byIcon(FLucideIcons.plus);
    final plusBefore = tester.getTopLeft(plus);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(ShellTabView).first),
    );
    await tester.pump();
    await gesture.moveBy(const Offset(120, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(700, 0));
    await tester.pump();

    expect(tester.getTopLeft(plus), plusBefore);

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('Tab 条：拖到左边缘会继续滚动到最前面', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(shellControllerProvider.notifier);
    for (var i = 0; i < 8; i++) {
      notifier.addTab();
    }

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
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

    final listView = tester.widget<ReorderableListView>(
      find.descendant(
        of: find.byType(ShellTitlebar),
        matching: find.byType(ReorderableListView),
      ),
    );
    final controller = listView.scrollController!;
    // 这些 Tab 是在建树前加的，`_revealLast` 没赶上；手动滚到末尾，
    // 再验证往左拖能否自己滚回最前面。
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    final startOffset = controller.offset;
    expect(controller.position.maxScrollExtent, greaterThan(0));
    expect(startOffset, greaterThan(0));

    final listRect = tester.getRect(find.byType(ReorderableListView));
    final tabs = find.byType(ShellTabView);

    // 指针拖到标签条左边界外，但 Proxy 只做视觉夹取，逻辑位置仍在外面，
    // 所以自动滚动会继续把前面的 Tab 翻出来。
    final gesture = await tester.startGesture(tester.getCenter(tabs.last));
    await tester.pump();
    await gesture.moveBy(const Offset(-40, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(-400, 0));
    await tester.pump();

    // 视觉夹取：逻辑矩形还在视口外，但绘制时会被推回标签条左槽位。
    final proxy = find.byKey(const ValueKey('tab-drag-proxy'));
    expect(proxy, findsOneWidget);
    final proxyRect = tester.getRect(proxy);
    final clamp = tester.renderObject(proxy);
    expect(
      (clamp as dynamic).debugPaintDx,
      closeTo(listRect.left - proxyRect.left, 0.5),
    );

    for (var i = 0; i < 120 && controller.offset > 0; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(controller.offset, lessThan(startOffset));
    expect(controller.offset, 0);

    await gesture.up();
    await tester.pumpAndSettle();

    // 松手后第一条完整露出来，左边缘是它自己的槽位，不是被裁掉一截。
    expect(
      tester.getRect(find.byType(ShellTabView).first).left,
      closeTo(listRect.left, 0.5),
    );
  });

  testWidgets('Tab 条：拖起和落回时保留工作区的独立圆角', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(shellControllerProvider.notifier);
    notifier.addTab();
    notifier.addTab();
    // `addTab` 会把新开的那条选中；这条测试要的是「活动 Tab 就是贴边的
    // 第一条」，所以显式选回去。
    notifier.selectTab(container.read(shellControllerProvider).tabs.first.id);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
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

    // 贴边：第一条没有左反角，左边槽位的进度是 0（内容区左上角跟着直角）。
    expect(
      tester.widget<ShellTabView>(find.byType(ShellTabView).first).leftFoot,
      0,
    );
    final peel = container.read(shellTabPeelProvider);
    expect(peel.surface.value, 0);

    final listRect = tester.getRect(find.byType(ReorderableListView));
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(ShellTabView).first),
      // 桌面是鼠标拖：slop 只有 1px，拖影几乎是从原位直接跟手。
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveBy(const Offset(12, 0));
    await tester.pump();
    // 拖影画出来才量得到位置，post-frame 再把进度发下去，所以再 pump 一帧。
    await tester.pump();

    final proxy = find.byKey(const ValueKey('tab-drag-proxy'));
    expect(proxy, findsOneWidget);
    final detach =
        (tester.renderObject(proxy) as dynamic).debugDetach as double;
    expect(detach, greaterThan(0));
    // 仍在第一槽位内。
    expect(detach, lessThan(DwoMetrics.shellTabPeelSpan));

    final dragPeel = peel.drag.value;
    // 拖动位置独立于标签的绘制形状。
    expect(
      dragPeel,
      closeTo((detach / DwoMetrics.shellTabPeelSpan).clamp(0.0, 1.0), 0.02),
    );
    expectWorkspaceTabShape(tester, proxy);

    await gesture.up();
    await tester.pumpAndSettle();

    // 落回第一位后，拖动进度归零。
    expect(peel.drag.value, 0);
    expect(peel.surface.value, 0);
    expect(
      tester.getRect(find.byType(ShellTabView).first).left,
      closeTo(listRect.left, 0.5),
    );
  });

  testWidgets('Tab 条：把第二条拖回最左边，松手之前角就合上', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(shellControllerProvider.notifier);
    notifier.addTab();
    notifier.addTab();
    final tabs = container.read(shellControllerProvider).tabs;
    // 活动的是第二条：内容区左上角本来该是 14 的圆角。
    notifier.selectTab(tabs[1].id);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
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

    final peel = container.read(shellTabPeelProvider);
    expect(peel.surface.value, closeTo(1, 0.001));

    final tabWidth = tester
        .widget<ShellTabView>(find.byType(ShellTabView).first)
        .width;
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(ShellTabView).at(1)),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    // 拖到离左边槽位只剩 10px（还没松手）。
    await gesture.moveBy(Offset(10 - tabWidth, 0));
    await tester.pump();
    await tester.pump();

    expect(peel.surface.value, closeTo(10 / DwoMetrics.shellTabPeelSpan, 0.05));

    await gesture.up();
    await tester.pumpAndSettle();

    // 落到第一位：现在它是活动 Tab，也是第一条，角是直角。
    expect(container.read(shellControllerProvider).tabs.first.id, tabs[1].id);
    expect(peel.surface.value, closeTo(0, 0.001));
    expect(
      tester.widget<ShellTabView>(find.byType(ShellTabView).first).leftFoot,
      0,
    );
  });

  testWidgets('Tab 条：拖走第一条时，顶上来的活动 Tab 让角变成直角', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(shellControllerProvider.notifier);
    notifier.addTab();
    notifier.addTab();
    final tabs = container.read(shellControllerProvider).tabs;
    // 活动的是第二条；被拖走的是第一条（它没底色）。
    notifier.selectTab(tabs[1].id);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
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

    final peel = container.read(shellTabPeelProvider);
    // 活动 Tab 不在第一位：角是圆的。
    expect(peel.surface.value, closeTo(1, 0.001));

    final tabWidth = tester
        .widget<ShellTabView>(find.byType(ShellTabView).first)
        .width;
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(ShellTabView).first),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    // 把第一条拖过第二条的中线：槽位换过来，活动那条顶到最左边。
    await gesture.moveBy(Offset(tabWidth, 0));
    await tester.pump();
    await tester.pump();

    expect(peel.surface.value, closeTo(0, 0.001));

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('Tab 条：拖走别的 Tab 时，让位的第一条要退回圆角', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(shellControllerProvider.notifier);
    notifier.addTab();
    notifier.addTab();
    final tabs = container.read(shellControllerProvider).tabs;
    // 活动的是第一条；去拖第二条（没底色）往左。
    notifier.selectTab(tabs.first.id);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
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

    final peel = container.read(shellTabPeelProvider);
    // 活动 Tab 就是第一条：角是直角。
    expect(peel.surface.value, closeTo(0, 0.001));

    final tabWidth = tester
        .widget<ShellTabView>(find.byType(ShellTabView).first)
        .width;
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(ShellTabView).at(1)),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveBy(Offset(10 - tabWidth, 0));
    await tester.pump();
    await tester.pump();

    // 第一条已经让到右边去了，这个角没人盖 —— 退回 14 的圆角。
    expect(peel.surface.value, closeTo(1, 0.001));

    await gesture.up();
    await tester.pumpAndSettle();
    expect(container.read(shellControllerProvider).tabs.first.id, tabs[1].id);
  });

  testWidgets('Tab 条：拖走第一条时，补位标签保留独立圆角', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(shellControllerProvider.notifier);
    notifier.addTab();
    notifier.addTab();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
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

    final tabWidth = tester
        .widget<ShellTabView>(find.byType(ShellTabView).first)
        .width;
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(ShellTabView).first),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    // 拖过中线：第二条补到第一槽。
    await gesture.moveBy(Offset(tabWidth, 0));
    await tester.pump();
    await tester.pump();

    // 拖动中列表里只剩补到第一槽的标签。
    final listTabs = find.descendant(
      of: find.byType(ReorderableListView),
      matching: find.byType(ShellTabView),
    );
    expect(listTabs, findsOneWidget);
    expectWorkspaceTabShape(tester, listTabs.first);

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('Tab 条：往左拖时，让位标签保留独立圆角', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(shellControllerProvider.notifier);
    notifier.addTab();
    notifier.addTab();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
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

    final tabWidth = tester
        .widget<ShellTabView>(find.byType(ShellTabView).first)
        .width;
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(ShellTabView).at(1)),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveBy(Offset(10 - tabWidth, 0));
    await tester.pump();
    await tester.pump();

    // 第一条让到第二槽时仍然保留四个圆角。
    final listTabs = find.descendant(
      of: find.byType(ReorderableListView),
      matching: find.byType(ShellTabView),
    );
    expectWorkspaceTabShape(tester, listTabs.first);

    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('Tab 条：点 × 关掉 Tab 不会被拖拽手势吃掉', (tester) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(shellControllerProvider.notifier);
    notifier.addTab();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(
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

    expect(find.byType(TabCloseButton), findsOneWidget);
    await tester.tap(find.byType(TabCloseButton));
    await tester.pump();

    expect(container.read(shellControllerProvider).tabs, isEmpty);
  });

  testWidgets('macOS 标题栏与侧栏：隐藏右上三键、品牌移至侧栏首行、触控板不误拖', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('window_manager'),
        (call) async {
          calls.add(call);
          if (call.method == 'isFullScreen') return false;
          if (call.method == 'isMaximized') return false;
          return null;
        },
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          null,
        ),
      );

      final container = ProviderContainer();
      addTearDown(container.dispose);
      container
          .read(shellControllerProvider.notifier)
          .resizeSidebar(DwoMetrics.shellSidebarMinWidth);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 1184,
                height: 600,
                child: Column(
                  children: [
                    ShellTitlebar(),
                    Expanded(
                      child: Row(
                        children: [
                          ShellSidebar(width: DwoMetrics.shellSidebarMinWidth),
                          Expanded(child: SizedBox.expand()),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // macOS 右上角不绘制 Windows 三键。
      expect(find.byIcon(FLucideIcons.minus), findsNothing);
      expect(find.byIcon(FLucideIcons.square), findsNothing);
      expect(tester.getSize(find.byType(DwoWindowControls)).width, 0);

      // 标题栏不再绘制 DwoAgent，品牌移到侧栏首行。
      expect(
        find.descendant(
          of: find.byType(ShellTitlebar),
          matching: find.text('DwoAgent'),
        ),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('mac-sidebar-brand')), findsOneWidget);

      // 最窄侧栏下搜索与折叠按钮仍在红绿灯安全区右侧。
      expect(
        tester.getTopLeft(find.byIcon(FLucideIcons.search)).dx,
        greaterThan(DwoMetrics.macTrafficLightsWidth),
      );

      // 切到设置模式，侧栏顶部仍保留 DwoAgent 品牌行。
      container
          .read(shellControllerProvider.notifier)
          .openSettings(SettingsSection.general);
      await tester.pump();
      expect(find.byKey(const ValueKey('mac-sidebar-brand')), findsOneWidget);

      // macOS 上触控板双指滑过标题栏空白处不会误触发 startDragging。
      final blankPoint = const Offset(110, 20);
      final trackpad = await tester.createGesture(
        kind: PointerDeviceKind.trackpad,
      );
      await trackpad.panZoomStart(blankPoint);
      await tester.pump();
      await trackpad.panZoomEnd();
      expect(calls.map((c) => c.method), isNot(contains('startDragging')));

      // 双击标题栏空白处触发缩放最大化。
      await tester.tapAt(blankPoint);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(blankPoint);
      await tester.pumpAndSettle();
      expect(calls.map((c) => c.method), contains('maximize'));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('macOS 收起侧栏：窗口态让出红绿灯安全区，全屏态安全区归零', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      var fullScreen = false;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('window_manager'),
        (call) async {
          if (call.method == 'isFullScreen') return fullScreen;
          return null;
        },
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          null,
        ),
      );

      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(shellControllerProvider.notifier).addTab();

      Future<void> pumpCollapsed() async {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              home: Scaffold(
                body: SizedBox(
                  key: ValueKey('mac-collapsed-$fullScreen'),
                  width: 1184,
                  height: DwoMetrics.shellTitlebarHeight,
                  child: const ShellSidebarScope(
                    progress: 1,
                    child: ShellTitlebar(),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
      }

      await pumpCollapsed();
      final toggleWindowed = tester.getRect(
        find.byIcon(FLucideIcons.panelLeft),
      );
      final tabWindowed = tester.getRect(find.byType(ShellTabView).first);
      expect(
        toggleWindowed.left,
        greaterThanOrEqualTo(
          DwoMetrics.macTrafficLightsWidth + DwoMetrics.shellGutter,
        ),
      );
      expect(tabWindowed.left, greaterThan(toggleWindowed.right));

      fullScreen = true;
      await pumpCollapsed();
      final toggleFullScreen = tester.getRect(
        find.byIcon(FLucideIcons.panelLeft),
      );
      expect(toggleFullScreen.left, lessThan(DwoMetrics.macTrafficLightsWidth));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

void expectWorkspaceTabShape(WidgetTester tester, Finder scope) {
  final body = tester
      .widgetList<Container>(
        find.descendant(of: scope, matching: find.byType(Container)),
      )
      .firstWhere((container) => container.decoration is ShapeDecoration);
  final shape = (body.decoration! as ShapeDecoration).shape;
  expect(shape, isA<RoundedRectangleBorder>());
  expect(
    (shape as RoundedRectangleBorder).borderRadius,
    BorderRadius.circular(DwoMetrics.shellTabRadius),
  );
  expect(body.margin, DwoMetrics.workspaceTabInset);
}
