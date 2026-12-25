import 'dart:ui' as ui;

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/notifications/window_focus.dart';
import 'package:dwo_desktop/features/openui/book.dart';
import 'package:dwo_desktop/features/openui/session.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:dwo_desktop/features/openui/view.dart';
import 'package:dwo_desktop/features/openui/windows.dart';
import 'package:dwo_desktop/design/components/dwo_popup.dart';
import 'package:dwo_desktop/design/components/dwo_search_field.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/widget/chat_code_text.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/workspace.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/state/chat_state.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/shell_work_surface.dart';
import 'package:dwo_desktop/features/shell/widget/shell_titlebar.dart';
import 'package:dwo_desktop/features/shell/widget/workspace_tabs.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'support/gui_fixtures.dart';
import 'support/genui_store.dart';
import 'support/fake_window_link.dart';

final sessions = shellProjects.first.sections.first.sessions;
const turns = [
  ShellChatTurn(
    id: 'first',
    question: '之前的任务',
    startedAtMs: 10000000,
    blocks: [
      ShellChatToolGroup([
        ShellChatEdit(
          path: 'first.dart',
          diff: [
            ShellChatDiffLine(ShellChatDiffKind.removed, 'old', oldLine: 1),
          ],
        ),
      ]),
    ],
  ),
  ShellChatTurn(
    id: 'last',
    question: '检查项目',
    startedAtMs: 12000000,
    blocks: [
      ShellChatToolGroup([
        ShellChatEdit(
          path: 'lib/demo.dart',
          diff: [ShellChatDiffLine(ShellChatDiffKind.added, 'new', newLine: 1)],
        ),
        ShellChatRun(
          command: 'flutter test',
          terminalId: 'test-run',
          running: true,
          output: [
            ShellChatOutputLine('line one'),
            ShellChatOutputLine('line two'),
          ],
        ),
      ]),
      ShellChatUserMessage(id: 'steer', text: '也检查终端', recordedAtMs: 13000000),
      ShellChatParagraph('检查结束'),
    ],
  ),
];
void main() {
  test(
    'split nested groups, reorder, merge and contract without losing instances',
    () {
      WorkspaceNode tree = const WorkspaceGroup('root', [
        'a',
        'b',
        'c',
        'd',
        'e',
        'f',
      ], 'a');
      tree = tree
          .dock('b', 'root', Dock.right, '1')
          .dock('c', 'root', Dock.bottom, '2')
          .dock('d', 'g-1', Dock.left, '3')
          .dock('e', 'g-3', Dock.top, '4');
      expect(tree.groups.length, 5);
      tree = tree.resize('s-1', .63);
      tree = tree.dock('c', 'root', Dock.center, '5', index: 1);
      expect(tree.groups.length, 4);
      expect(tree.containing('c')!.tabs, ['a', 'c', 'f']);
      tree = tree.dock('a', 'root', Dock.center, '6', index: 3);
      expect(tree.containing('a')!.tabs, ['c', 'f', 'a']);
      final restored = WorkspaceNode.decode(tree.toJson(), {
        'a',
        'b',
        'c',
        'd',
        'e',
        'f',
      })!;
      expect(restored.toJson(), tree.toJson());
      expect((restored as WorkspaceSplit).ratio, .63);
      expect(restored.reconcile(['b'], 'a', 'b').groups.single.selected, 'b');
    },
  );
  test('independent duplicate targets, owner, selection, restore and BTW exclusion', () {
    final c = ProviderContainer(overrides: guiFixtureOverrides);
    addTearDown(c.dispose);
    final ctl = c.read(shellControllerProvider.notifier);
    ShellState shell() => c.read(shellControllerProvider);
    ctl.openSession(sessions.first);
    final original = shell().activeTabId!;
    final target = WorkspaceTarget(
      WorkspacePage.agent,
      sessions.first.id,
      object: sessions.first.children.first.id,
    );
    ctl.openView(target, source: original);
    final agent = shell().activeTabId!;
    ctl.openView(target, source: original);
    expect(shell().activeTabId, isNot(agent));
    ctl.selectTab(original);
    ctl.openSession(sessions.last);
    ctl.closeTab(original);
    expect(shell().isSessionVisible(target.owner!), isTrue);
    expect(shell().isSessionVisible(target.object!), isTrue);
    ctl.openView(
      WorkspaceTarget(WorkspacePage.btw, target.owner),
      source: agent,
    );
    final snap = workspaceSnapshot(shell());
    expect(snap.toString(), isNot(contains('btw')));
    final restored = restoreWorkspace(snap, shell())!;
    expect(restored.tabs.length, 3);
    expect(restored.tabs.where((t) => t.ownerId == target.owner).length, 2);
    expect(restored.workspace.groups.length, 3);
  });
  Future<void> openLauncher(
    WidgetTester tester, {
    String group = 'root',
  }) async {
    await tester.tap(find.byKey(ValueKey('tab-create-menu-$group')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(DwoPopupItem, '打开自由窗'));
    await tester.pumpAndSettle();
  }

  Future<ProviderContainer> mount(
    WidgetTester tester, {
    List<ShellChatTurn> conversation = turns,
    AcpSessionView Function()? currentSession,
    OpenUiBook? book,
    FakeWindowLink? window,
    bool fullShell = false,
  }) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final c = ProviderContainer(
      overrides: [
        ...guiFixtures(conversation: conversation),
        if (book != null)
          openUiBookProvider(sessions.first.id).overrideWithValue(book),
        if (window != null)
          openUiWindowsProvider.overrideWith((ref) {
            final service = OpenUiWindows(
              ref.container,
              launch: () async => window,
            );
            ref.onDispose(service.dispose);
            return service;
          }),
        chatForSessionProvider(sessions.first.id)
            .overrideWithValue(conversation),
        acpSessionProvider(sessions.first.id).overrideWith(
          (_) =>
              currentSession?.call() ??
              AcpSessionView(
                sessionId: sessions.first.id,
                plan: const {
                  'entries': [
                    {'content': '检查变更', 'status': 'completed'},
                    {'content': '测试', 'status': 'in_progress'},
                  ],
                },
              ),
        ),
      ],
    );
    addTearDown(c.dispose);
    c.read(shellControllerProvider.notifier).openSession(sessions.first);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.light),
          home: fullShell
              ? const Scaffold(body: ShellPage())
              : const Scaffold(
                  body: Column(
                    children: [
                      ShellTitlebar(),
                      Expanded(child: ShellWorkSurface()),
                    ],
                  ),
                ),
        ),
      ),
    );
    await tester.pump();
    return c;
  }

  testWidgets(
    'right opens retain the source, multiple agents and a private draft',
    (tester) async {
      final c = await mount(tester);
      final ctl = c.read(shellControllerProvider.notifier);
      ShellState shell() => c.read(shellControllerProvider);
      final source = shell().activeTabId!;
      ctl.addTab();
      ctl.selectTab(source);
      const agent = WorkspaceTarget(
        WorkspacePage.agent,
        's-implement',
        object: 's-verify',
      );
      ctl.openView(agent, source: source);
      final first = shell().activeTabId!;
      ctl.openView(agent, source: first);
      final second = shell().activeTabId!;
      expect(shell().workspace.containing(source)!.selected, source);
      ctl.openView(
        const WorkspaceTarget(WorkspacePage.btw, 's-implement'),
        source: second,
      );
      final private = shell().activeTabId!;
      ctl.dockTab(
        private,
        shell().workspace.containing(first)!.id,
        Dock.bottom,
      );
      await tester.pump();
      await tester.pump();
      final field = find.descendant(
        of: find.byKey(ValueKey('page-$private')),
        matching: find.byType(TextField),
      );
      await tester.enterText(field, 'private text');
      ctl.openView(
        const WorkspaceTarget(
          WorkspacePage.terminal,
          's-implement',
          object: 'test-run',
        ),
        source: source,
      );
      await tester.pump();
      await tester.pump();
      expect(shell().workspace.groups, hasLength(5));
      expect(find.text('private text'), findsOneWidget);
      expect(
        workspaceSnapshot(shell()).toString(),
        isNot(contains('private text')),
      );
      ctl.closeTab(private);
      await tester.pump();
      expect(find.text('private text'), findsNothing);
      expect(shell().workspace.groups, hasLength(4));
      expect(shell().isSessionVisible('s-verify'), isTrue);
      ctl.closeTab(first);
      await tester.pump();
      expect(shell().isSessionVisible('s-verify'), isTrue);
    },
  );
  testWidgets(
    'one glass frame stays aligned with the sidebar through resize and collapse',
    (tester) async {
      final c = await mount(tester, fullShell: true);
      final ctl = c.read(shellControllerProvider.notifier);
      final surface = find.byKey(const ValueKey('titlebar-surface'));
      final body = find.byType(ShellWorkSurface);
      double edge() {
        final header = tester.getRect(surface);
        final work = tester.getRect(body);
        final window = tester.getRect(find.byType(ShellPage));
        final inset = DwoMetrics.shellFrameInset(tester.view.devicePixelRatio);
        expect(header.top - window.top, inset);
        expect(window.right - header.right, inset);
        expect(window.bottom - work.bottom, inset);
        expect(header.left, closeTo(work.left, .01));
        expect(header.right, closeTo(work.right, .01));
        expect(header.bottom, closeTo(work.top, .01));
        return header.left;
      }

      expect(edge(), DwoMetrics.shellSidebarWidth);
      for (final width in [
        DwoMetrics.shellSidebarMinWidth,
        DwoMetrics.shellSidebarMaxWidth,
        317.5,
      ]) {
        ctl.resizeSidebar(width);
        await tester.pump();
        expect(edge(), width.roundToDouble());
      }
      ctl.toggleSidebar();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(edge(), inExclusiveRange(DwoMetrics.shellFrameInset(1), 318));
      await tester.pumpAndSettle();
      expect(edge(), DwoMetrics.shellFrameInset(1));
      ctl.toggleSidebar();
      await tester.pumpAndSettle();
      expect(edge(), 318);
    },
  );

  testWidgets('empty workspace meets the titlebar without a second corner', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = DwoMetrics.shellSize;
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    await tester.pumpWidget(
      harness(RepaintBoundary(key: key, child: const ShellPage())),
    );
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(key.currentContext!);
    final ctl = container.read(shellControllerProvider.notifier);

    Future<void> checkSeam() async {
      expect(container.read(shellControllerProvider).tabs, isEmpty);
      final corner = tester.getTopLeft(find.byType(ShellWorkSurface));
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(key),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          final x = corner.dx.round() + 1;
          int pixel(int y) => data.getUint32((y * image.width + x) * 4);
          final y = corner.dy.round();
          expect(pixel(y), pixel(y - 1));
          expect(pixel(y), pixel(y + 16));
        } finally {
          image.dispose();
        }
      });
    }

    await checkSeam();
    ctl.addTab();
    await tester.pumpAndSettle();
    ctl.toggleSidebar();
    ctl.closeTab(container.read(shellControllerProvider).activeTabId!);
    await tester.pumpAndSettle();
    await checkSeam();
  });

  testWidgets('rounded split headers and panes share one draggable glass gap', (
    tester,
  ) async {
    final c = await mount(tester, fullShell: true);
    final ctl = c.read(shellControllerProvider.notifier);
    ShellState shell() => c.read(shellControllerProvider);
    final source = shell().activeTabId!;
    ctl.openView(
      const WorkspaceTarget(WorkspacePage.timeline, 's-implement'),
      source: source,
    );
    final timeline = shell().activeTabId!;
    ctl.openView(
      const WorkspaceTarget(WorkspacePage.changes, 's-implement'),
      source: timeline,
    );
    final diff = shell().activeTabId!;
    ctl.dockTab(diff, shell().workspace.containing(timeline)!.id, Dock.bottom);
    await tester.pumpAndSettle();
    final split = shell().workspace as WorkspaceSplit;
    final lower = shell().workspace.containing(diff)!.id;
    Rect rect(String key) => tester.getRect(find.byKey(ValueKey(key)));

    void check() {
      final left = rect('page-$source');
      final right = rect('page-$timeline');
      final header = rect('header-$lower');
      final bottom = rect('page-$diff');
      final dpr = tester.view.devicePixelRatio;
      final gap = DwoMetrics.shellFrameInset(dpr);
      expect(rect('divider-${split.id}').width, 6);
      expect(rect('divider-${(split.second as WorkspaceSplit).id}').height, 6);
      expect(right.left - left.right, closeTo(gap, .01));
      expect(header.top - right.bottom, closeTo(gap, .01));
      expect(header.bottom, closeTo(bottom.top, .01));
      expect(header.left, closeTo(right.left, .01));
      expect(bottom.right, closeTo(right.right, .01));

      for (final key in [
        'header-$lower',
        'page-$source',
        'page-$timeline',
        'page-$diff',
      ]) {
        final clip = tester.widget<ClipRSuperellipse>(
          find
              .descendant(
                of: find.byKey(ValueKey(key)),
                matching: find.byType(ClipRSuperellipse),
              )
              .first,
        );
        expect(
          clip.borderRadius,
          key == 'header-$lower'
              ? const BorderRadius.vertical(top: DwoMetrics.shellFrameCorner)
              : const BorderRadius.vertical(
                  bottom: DwoMetrics.shellFrameCorner,
                ),
        );
      }

      final strip = rect('titlebar-surface');
      final frame = tester.getRect(find.byType(ShellPage));
      final physical = (strip.top - frame.top) * dpr;
      expect(physical, closeTo((3 * dpr).round(), .001));
      expect((frame.right - right.right) * dpr, closeTo(physical, .001));
      expect((frame.bottom - bottom.bottom) * dpr, closeTo(physical, .001));
      expect((right.left - left.right) * dpr, closeTo(physical, .001));
      expect((header.top - right.bottom) * dpr, closeTo(physical, .001));
      for (final edge in [left.right, right.left, header.top, right.bottom]) {
        expect(edge * dpr, closeTo((edge * dpr).round(), .001));
      }
      final clip = tester.widget<ClipPath>(
        find.byWidgetPredicate(
          (w) => w is ClipPath && w.clipper is WorkspaceHeaderClipper,
        ),
      );
      final path = clip.clipper!.getClip(strip.size);
      final edge = left.right - strip.left;
      // At the top both adjoining corners recede, at mid-height only the gap is clear.
      for (final x in [edge - 1, edge + gap + 1]) {
        expect(path.contains(Offset(x, 1)), isFalse);
        expect(path.contains(Offset(x, 20)), isTrue);
      }
      expect(path.contains(Offset(edge + gap / 2, 20)), isFalse);
      for (final x in [edge, edge + gap]) {
        expect(path.contains(Offset(x - .5 / dpr, 20)), x == edge);
        expect(path.contains(Offset(x + .5 / dpr, 20)), x != edge);
      }
    }

    check();
    final start = rect('page-$source').width;
    await tester.drag(
      find.byKey(ValueKey('divider-${split.id}')),
      const Offset(74, 0),
    );
    await tester.pumpAndSettle();
    expect(rect('page-$source').width, greaterThan(start));
    check();
    ctl.resizeSidebar(317.5);
    // Include nonstandard Windows scale factors and a move back to 100%.
    for (final dpr in [1.25, 128 / 96, 1.5, 1.75, 2.0, 2.25, 2.5, 3.0, 1.0]) {
      tester.view.devicePixelRatio = dpr;
      tester.view.physicalSize = const Size(1440, 900) * dpr;
      await tester.pumpAndSettle();
      check();
    }
    ctl.toggleSidebar();
    await tester.pumpAndSettle();
    check();
  });

  testWidgets('solid header and rounded tabs distinguish focus across panes', (
    tester,
  ) async {
    final c = await mount(tester);
    final ctl = c.read(shellControllerProvider.notifier);
    ShellState shell() => c.read(shellControllerProvider);
    final source = shell().activeTabId!;
    ctl.openView(
      const WorkspaceTarget(WorkspacePage.timeline, 's-implement'),
      source: source,
    );
    final timeline = shell().activeTabId!;
    ctl.openView(
      const WorkspaceTarget(WorkspacePage.changes, 's-implement'),
      source: timeline,
    );
    final diff = shell().activeTabId!;
    ctl.dockTab(diff, shell().workspace.containing(timeline)!.id, Dock.bottom);
    ctl.addTab();
    final other = shell().activeTabId!;
    ctl.selectTab(diff);
    await tester.pumpAndSettle();
    final surface = find.byKey(const ValueKey('titlebar-surface'));
    expect(
      tester.widget<ColoredBox>(surface).color,
      tester.element(surface).dwo.surface,
    );
    Color fill(String id) {
      final tab = find.byWidgetPredicate(
        (w) => w is ShellTabView && w.tab.id == id,
      );
      final shape = find.descendant(
        of: tab,
        matching: find.byWidgetPredicate(
          (w) => w is Container && w.decoration is ShapeDecoration,
        ),
      );
      final box = tester.widget<Container>(shape.first);
      final decoration = box.decoration! as ShapeDecoration;
      expect(decoration.shape, isA<RoundedRectangleBorder>());
      expect(box.margin, DwoMetrics.workspaceTabInset);
      return decoration.color!;
    }

    final active = fill(diff);
    final inactivePane = fill(timeline);
    expect(active.a, greaterThan(inactivePane.a));
    expect(inactivePane.a, greaterThan(0));
    expect(fill(other).a, 0);
    ctl.selectTab(timeline);
    await tester.pumpAndSettle();
    expect(fill(timeline), active);
    expect(fill(diff), inactivePane);
    expect(fill(other).a, 0);
  });

  testWidgets('the plus and its menu create topics in the originating pane', (
    tester,
  ) async {
    final c = await mount(tester, fullShell: true);
    final ctl = c.read(shellControllerProvider.notifier);
    ShellState shell() => c.read(shellControllerProvider);
    final source = shell().activeTabId!;
    ctl.openView(
      WorkspaceTarget(WorkspacePage.timeline, sessions.first.id),
      source: source,
    );
    final timeline = shell().activeTabId!;
    ctl.dockTab(
      timeline,
      shell().workspace.containing(source)!.id,
      Dock.bottom,
    );
    final group = shell().workspace.containing(timeline)!.id;
    ctl.selectTab(source);
    await tester.pumpAndSettle();
    final menu = find.byKey(ValueKey('tab-create-menu-$group'));
    final strip = find.byKey(ValueKey('header-$group'));
    final plus = find.descendant(
      of: strip,
      matching: find.byIcon(FLucideIcons.plus),
    );
    expect(tester.getCenter(plus).dx, lessThan(tester.getCenter(menu).dx));
    expect(
      find.byWidgetPredicate(
        (w) => w is WorkspaceIcon && w.page == WorkspacePage.launcher,
      ),
      findsNothing,
    );

    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.byType(DwoPopupItem), findsNWidgets(2));
    expect(shell().tabs, hasLength(2));
    await tester.tapAt(const Offset(20, 120));
    await tester.pumpAndSettle();
    expect(find.byType(DwoPopupPanel), findsNothing);
    expect(shell().activeTabId, source);

    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(DwoPopupItem, '新建话题'));
    await tester.pumpAndSettle();
    expect(shell().activeTab!.kind, ShellTabKind.newSession);
    expect(shell().workspace.containing(shell().activeTabId)!.id, group);
    expect(shell().tabs, hasLength(3));
    expect(find.byType(DwoPopupPanel), findsNothing);

    ctl.selectTab(source);
    await tester.pumpAndSettle();
    await tester.tap(plus);
    await tester.pumpAndSettle();
    expect(shell().activeTab!.kind, ShellTabKind.newSession);
    expect(shell().workspace.containing(shell().activeTabId)!.id, group);
    expect(shell().tabs, hasLength(4));
    expect(find.byType(DwoPopupPanel), findsNothing);

    ctl.selectTab(timeline);
    ctl.selectTab(source);
    await tester.pumpAndSettle();
    await openLauncher(tester, group: group);
    expect(shell().activeTab!.target!.page, WorkspacePage.launcher);
    expect(shell().activeTab!.ownerId, sessions.first.id);
    expect(shell().workspace.containing(source)!.selected, source);
    expect(shell().workspace.containing(timeline)!.selected, timeline);
    expect(shell().workspace.groups, hasLength(3));
  });

  testWidgets(
    'split drag tracks a tab across panes and cancels without opening details',
    (tester) async {
      final c = await mount(tester, fullShell: true);
      final ctl = c.read(shellControllerProvider.notifier);
      ShellState shell() => c.read(shellControllerProvider);
      final original = shell().activeTab!;
      ctl.openView(
        const WorkspaceTarget(WorkspacePage.timeline, 's-implement'),
        source: original.id,
      );
      final timeline = shell().activeTab!;
      ctl.selectTab(original.id);
      await tester.pumpAndSettle();
      final before = shell().workspace.toJson();
      final pill = find.byKey(const ValueKey('workspace-tab-feedback'));
      final panel = find.byKey(const ValueKey('session-details-popover'));
      Finder tab(ShellTab item) => find.byWidgetPredicate(
        (w) => w is ShellTabView && w.tab.id == item.id,
      );
      final from = tester.getCenter(tab(original));
      final gesture = await tester.startGesture(from);
      await tester.pump();
      expect(pill, findsNothing);
      await gesture.moveBy(const Offset(0, 55));
      await tester.pump();
      expect(pill, findsOneWidget);
      expect(
        find.descendant(of: pill, matching: find.text(original.title)),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: pill,
          matching: find.byIcon(FLucideIcons.messageSquare),
        ),
        findsOneWidget,
      );
      expect(tester.getSize(pill).height, 34);
      expect(tester.getCenter(pill), from + const Offset(0, 55));
      // Crossing the old flip threshold must not move the pill above the cursor.
      for (final y in [845.0, 847.0]) {
        final pointer = Offset(1050, y);
        await gesture.moveTo(pointer);
        await tester.pump();
        expect(tester.getCenter(pill), pointer);
      }
      await gesture.moveTo(const Offset(1438, 898));
      await tester.pump();
      final edge = tester.getRect(pill);
      expect(edge.right, lessThanOrEqualTo(1434));
      expect(edge.bottom, closeTo(894, .01));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(pill, findsNothing);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(shell().workspace.toJson(), before);
      expect(panel, findsNothing);

      final other = await tester.startGesture(tester.getCenter(tab(timeline)));
      await other.moveBy(const Offset(-35, 0));
      await tester.pump();
      expect(
        find.descendant(of: pill, matching: find.byType(WorkspaceIcon)),
        findsOneWidget,
      );
      await other.cancel();
      await tester.pumpAndSettle();
      expect(pill, findsNothing);
      expect(shell().workspace.toJson(), before);
      expect(panel, findsNothing);
    },
  );

  testWidgets('drag onto a lower edge then merge into the first bar', (
    tester,
  ) async {
    final c = await mount(tester);
    final ctl = c.read(shellControllerProvider.notifier);
    ShellState shell() => c.read(shellControllerProvider);
    ctl.addTab();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final source = find.byType(ShellTabView).last;
    final drag = await tester.startGesture(tester.getCenter(source));
    final pill = find.byKey(const ValueKey('workspace-tab-feedback'));
    await drag.moveBy(const Offset(28, 1));
    await tester.pump();
    expect(pill, findsNothing);
    await drag.moveTo(const Offset(700, 841));
    await tester.pump();
    expect(pill, findsOneWidget);
    expect(
      find.descendant(of: pill, matching: find.text(shell().activeTab!.title)),
      findsOneWidget,
    );
    final before = tester.getRect(pill);
    expect(before.center, const Offset(700, 841));
    await drag.moveBy(const Offset(42, -12));
    await tester.pump();
    expect(
      tester.getRect(pill).topLeft - before.topLeft,
      const Offset(42, -12),
    );
    await drag.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(pill, findsNothing);
    expect(shell().workspace.groups.length, 2);
    expect((shell().workspace as WorkspaceSplit).horizontal, false);
    final lower = find.byType(ShellTabView).last;
    final merge = await tester.startGesture(tester.getCenter(lower));
    await merge.moveBy(const Offset(28, 1));
    await tester.pump();
    await merge.moveTo(const Offset(294, 22));
    await tester.pump();
    expect(pill, findsOneWidget);
    expect(tester.getTopLeft(pill).dy, lessThan(60));
    await merge.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(pill, findsNothing);
    expect(shell().workspace.groups.length, 1);
    expect(shell().workspace.groups.first.tabs.length, 2);
  });
  testWidgets(
    'a free pane has cards and a local searchable session picker even without a source',
    (tester) async {
      final c = await mount(tester);
      final ctl = c.read(shellControllerProvider.notifier);
      ShellState shell() => c.read(shellControllerProvider);
      final original = shell().activeTab!;
      ctl.addTab();
      await tester.pump();
      await openLauncher(tester);
      await tester.pump();
      final id = shell().activeTabId!;
      expect(shell().activeTab?.ownerId, isNull);
      final pane = find.byKey(ValueKey('page-$id'));
      expect(
        find.descendant(of: pane, matching: find.byType(ListTile)),
        findsNothing,
      );
      expect(find.text('运行终端'), findsOneWidget);
      expect(
        find.descendant(of: pane, matching: find.text(sessions.first.title)),
        findsNothing,
      );
      await tester.tap(find.byTooltip('选择会话'));
      await tester.pumpAndSettle();
      final panel = find.byType(DwoPopupPanel);
      expect(panel, findsOneWidget);
      expect(
        tester.getTopLeft(panel).dx,
        greaterThanOrEqualTo(tester.getTopLeft(pane).dx),
      );
      final search = find.descendant(
        of: panel,
        matching: find.byType(TextField),
      );
      await tester.enterText(search, sessions.first.title);
      await tester.pump();
      await tester.tap(find.widgetWithText(DwoPopupItem, sessions.first.title));
      await tester.pumpAndSettle();
      expect(shell().activeTab?.id, id);
      expect(shell().activeTab?.ownerId, sessions.first.id);
      expect(
        shell().tabs.firstWhere((t) => t.id == original.id).sessionId,
        original.sessionId,
      );
      expect(
        find.descendant(of: pane, matching: find.byType(DwoSearchField)),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('筛选'));
      await tester.pumpAndSettle();
      expect(find.byType(PopupMenuItem<String>), findsNothing);
      final all = find.descendant(of: panel, matching: find.text('全部'));
      expect(all, findsOneWidget);
      final item = find.ancestor(of: all, matching: find.byType(DwoPopupItem));
      expect(tester.getSize(item).height, DwoMetrics.shellPopupItemHeight);
      await tester.tap(find.descendant(of: panel, matching: find.text('运行终端')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: pane, matching: find.text('demo.dart')),
        findsNothing,
      );
      await tester.tap(find.byTooltip('选择会话'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: panel, matching: find.text(sessions.last.title)),
      );
      await tester.pumpAndSettle();
      expect(shell().activeTab?.ownerId, sessions.last.id);
      expect(shell().activeTabId, id);
      expect(
        shell().tabs.firstWhere((t) => t.id == original.id).sessionId,
        original.sessionId,
      );
    },
  );

  testWidgets(
    'turn picker stays inside its pane and diff uses the shared search and syntax',
    (tester) async {
      final c = await mount(tester);
      final ctl = c.read(shellControllerProvider.notifier);
      ShellState shell() => c.read(shellControllerProvider);
      ctl.openView(
        WorkspaceTarget(WorkspacePage.changes, sessions.first.id),
        source: shell().activeTabId,
      );
      await tester.pumpAndSettle();
      final pane = find.byKey(ValueKey('page-${shell().activeTabId}'));
      expect(
        find.descendant(of: pane, matching: find.byType(DwoSearchField)),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: pane,
          matching: find.byWidgetPredicate(
            (w) => w is ChatCodeText && w.language == 'dart',
          ),
        ),
        findsWidgets,
      );
      await tester.tap(find.byTooltip('切换'));
      await tester.pumpAndSettle();
      final panel = find.byType(DwoPopupPanel);
      expect(
        tester.getTopLeft(panel).dx,
        greaterThanOrEqualTo(tester.getTopLeft(pane).dx),
      );
      expect(
        tester.getTopRight(panel).dx,
        lessThanOrEqualTo(tester.getTopRight(pane).dx),
      );
      await tester.tap(
        find.descendant(of: panel, matching: find.textContaining('第 1 轮')),
      );
      await tester.pumpAndSettle();
      expect(shell().activeTab?.target?.object, 'first');
      expect(panel, findsNothing);
    },
  );

  testWidgets(
    'launcher prioritizes live jobs, limits recent activity and searches the entire history',
    (tester) async {
      final c = await mount(
        tester,
        conversation: [
          ShellChatTurn(
            id: 'many',
            blocks: [
              ShellChatToolGroup([
                for (var i = 14; i >= 0; i--)
                  ShellChatRun(
                    command: 'echo $i',
                    summary: 'job-$i',
                    terminalId: 'job-$i',
                    recordedAtMs: 10000 + i,
                    running: i == 0,
                  ),
              ]),
            ],
          ),
        ],
      );
      await openLauncher(tester);
      await tester.pumpAndSettle();
      final tab = c.read(shellControllerProvider).activeTabId!;
      final pane = find.byKey(ValueKey('page-$tab'));
      Finder inside(Finder f) => find.descendant(of: pane, matching: f);
      expect(inside(find.text('job-0')), findsOneWidget);
      expect(
        tester.getTopLeft(inside(find.text('job-0'))).dy,
        lessThan(tester.getTopLeft(inside(find.text('job-14'))).dy),
      );
      expect(inside(find.text('job-6')), findsOneWidget);
      expect(inside(find.text('job-5')), findsNothing);
      await tester.enterText(inside(find.byType(TextField)), 'echo 5');
      await tester.pump();
      expect(inside(find.text('job-5')), findsOneWidget);
      expect(inside(find.text('job-0')), findsNothing);
      await tester.tap(inside(find.text('job-5')));
      await tester.pumpAndSettle();
      expect(
        c.read(shellControllerProvider).activeTab?.target?.object,
        'job-5',
      );
      await tester.tap(find.byTooltip('切换'));
      await tester.pumpAndSettle();
      await tester.drag(
        find.descendant(
          of: find.byType(DwoPopupPanel),
          matching: find.byType(ListView),
        ),
        const Offset(0, -400),
      );
      await tester.pumpAndSettle();
      expect(find.widgetWithText(DwoPopupItem, 'job-14'), findsOneWidget);
    },
  );

  testWidgets(
    'long workspace command expands into the output scroll view with no small inner viewport',
    (tester) async {
      final command = List.generate(14, (i) => 'echo line $i').join('\n');
      final c = await mount(
        tester,
        conversation: [
          ShellChatTurn(
            id: 'long',
            blocks: [
              ShellChatToolGroup([
                ShellChatRun(
                  command: command,
                  summary: 'Long command',
                  terminalId: 'long-run',
                  output: const [ShellChatOutputLine('Finished output')],
                ),
              ]),
            ],
          ),
        ],
      );
      final shell = c.read(shellControllerProvider);
      c
          .read(shellControllerProvider.notifier)
          .openView(
            WorkspaceTarget(
              WorkspacePage.terminal,
              sessions.first.id,
              object: 'long-run',
            ),
            source: shell.activeTabId,
          );
      await tester.pumpAndSettle();
      final pane = find.byKey(
        ValueKey('page-${c.read(shellControllerProvider).activeTabId}'),
      );
      final cmd = find.descendant(
        of: pane,
        matching: find.byWidgetPredicate(
          (w) => w is ChatCodeText && w.code == command,
        ),
      );
      expect(tester.widget<ChatCodeText>(cmd).maxLines, 1);
      expect(
        find.descendant(of: pane, matching: find.text(r'$')),
        findsNothing,
      );
      await tester.tap(cmd);
      await tester.pumpAndSettle();
      expect(tester.widget<ChatCodeText>(cmd).maxLines, isNull);
      expect(
        find.descendant(of: pane, matching: find.text(r'$')),
        findsNothing,
      );
      expect(tester.getSize(cmd).height, greaterThan(108));
      expect(
        find.ancestor(of: cmd, matching: find.byType(SingleChildScrollView)),
        findsNothing,
      );
      final viewport = find.ancestor(
        of: cmd,
        matching: find.byType(CustomScrollView),
      );
      expect(viewport, findsOneWidget);
      expect(
        find.descendant(of: viewport, matching: find.text('Finished output')),
        findsOneWidget,
      );
      await tester.tap(cmd);
      await tester.pumpAndSettle();
      expect(tester.widget<ChatCodeText>(cmd).maxLines, 1);
    },
  );

  testWidgets('timeline shows icons next to content and inline edit counts', (
    tester,
  ) async {
    final c = await mount(
      tester,
      conversation: const [
        ShellChatTurn(
          id: 'mixed',
          question: '计划一下',
          startedAtMs: 10000000,
          blocks: [
            ShellChatToolGroup([
              ShellChatThink(body: '准备检查', recordedAtMs: 10000100),
              ShellChatRun(
                command: 'flutter test',
                summary: '运行回归',
                recordedAtMs: 10000500,
              ),
              ShellChatEdit(
                path: 'src/old.dart → lib/updated.dart',
                recordedAtMs: 10000600,
                addedLines: 12,
                removedLines: 4,
              ),
              ShellChatEdit(path: 'failed.dart', failed: true),
            ]),
            ShellChatSessionMessage(
              direction: ShellSessionMessageDirection.sent,
              sessionId: 'child',
              title: '脚本检查',
              text: '请核对脚本',
              kind: ShellSessionMessageKind.spawn,
              recordedAtMs: 10000300,
            ),
            ShellChatUserMessage(
              id: 'steer',
              text: '顺便查一下',
              recordedAtMs: 10310000,
            ),
            ShellChatParagraph('检查结果', recordedAtMs: 10311000),
          ],
        ),
      ],
    );
    final shell = c.read(shellControllerProvider);
    c
        .read(shellControllerProvider.notifier)
        .openView(
          WorkspaceTarget(WorkspacePage.timeline, sessions.first.id),
          source: shell.activeTabId,
        );
    await tester.pumpAndSettle();
    final pane = find.byKey(
      ValueKey('page-${c.read(shellControllerProvider).activeTabId}'),
    );
    Finder label(String text) =>
        find.descendant(of: pane, matching: find.text(text));
    final dwo = tester.element(pane).dwo;
    for (final role in ['思考', '子 Agent', '终端', '修改', 'Agent']) {
      expect(label(role), findsNothing);
    }
    expect(tester.widget<Text>(label('Steer')).style?.color, dwo.accent);
    for (final (icon, text, color) in [
      (FLucideIcons.brain, '准备检查', dwo.textSecondary),
      (FLucideIcons.bot, '脚本检查', dwo.textPrimary),
      (FLucideIcons.squareTerminal, '运行回归', dwo.textSecondary),
      (FLucideIcons.filePenLine, 'updated.dart', dwo.textSecondary),
      (FLucideIcons.messageSquareText, '检查结果', dwo.textPrimary),
    ]) {
      final marker = find.descendant(of: pane, matching: find.byIcon(icon));
      expect(tester.widget<Icon>(marker).color, color);
      final gap =
          tester.getTopLeft(label(text)).dx - tester.getTopRight(marker).dx;
      expect(gap, closeTo(DwoMetrics.shellChatRowGap, .1));
    }
    expect(label('failed.dart'), findsNothing);
    expect(tester.widget<Text>(label('+12')).style?.color, dwo.chatDiffAddText);
    expect(tester.widget<Text>(label('−4')).style?.color, dwo.chatDiffDelText);
    expect(
      tester.getTopLeft(label('updated.dart')).dy,
      greaterThan(tester.getTopLeft(label('运行回归')).dy),
    );
    expect(
      tester.getTopLeft(label('脚本检查')).dy,
      lessThan(tester.getTopLeft(label('运行回归')).dy),
    );
    await tester.tap(label('脚本检查'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('trajectory-thread:child')),
      findsOneWidget,
    );
    Navigator.of(
      tester.element(find.byKey(const ValueKey('trajectory-thread:child'))),
    ).pop();
    await tester.pumpAndSettle();
    await tester.tap(label('updated.dart'));
    await tester.pumpAndSettle();
    final target = c.read(shellControllerProvider).activeTab!.target!;
    expect(target.page, WorkspacePage.changes);
    expect(target.object, 'mixed');
    expect(target.path, 'lib/updated.dart');
  });

  void expectNeutralAction(WidgetTester tester, String label) {
    final icon = find.descendant(
      of: find.byTooltip(label).first,
      matching: find.byType(Icon),
    );
    expect(
      tester.widget<Icon>(icon).color,
      tester.element(icon).dwo.textSecondary,
      reason: label,
    );
  }

  Future<OpenUiBook> libraryBook(TestPages daemon) async {
    final book = OpenUiBook(
      storage: InMemoryStorage(),
      key: 'genui-fixture',
      sources: {},
      send: (_) async => fail('unexpected message'),
      notify: (s) => fail(s),
    );
    addTearDown(book.dispose);
    await book.connect(daemon.call, pages: true);
    return book;
  }

  testWidgets(
    'Genui page links follow the same page through edits in a pane and a detached window',
    (tester) async {
      final store = TestPages();
      final data = store.create(
        '当日状态',
        'root=Col([Title("采样明细"),Text("旧内容")])',
      );
      final book = await libraryBook(store);
      final window = FakeWindowLink();
      final c = await mount(
        tester,
        book: book,
        window: window,
        conversation: [
          ShellChatTurn(
            id: 'saved',
            question: '创建一个看板',
            blocks: [
              const ShellChatToolGroup([ShellChatRead('one.md')]),
              ShellChatPageLink(
                session: sessions.first.id,
                id: data['pageId'] as String,
                title: '当日状态',
                action: 'create',
              ),
              const ShellChatParagraph('好的。', id: 'done'),
            ],
          ),
        ],
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('已创建页面'));
      await tester.pumpAndSettle();
      final tab = c.read(shellControllerProvider).activeTab!;
      expect(tab.target?.object, data['pageId']);
      expect(find.text('旧内容'), findsOneWidget);
      await tester.tap(find.byTooltip('在独立窗口打开'));
      await tester.pumpAndSettle();
      window.incoming.add({'type': 'ready'});
      window.incoming.add({'type': 'visible', 'value': true});
      store.revise(
        tab.target!.object!,
        'root=Col([Title("采样明细"),Text("新内容")])',
        title: '运行情况',
      );
      book.invalidate({'pageId': data['pageId'], 'revision': 2});
      await tester.pumpAndSettle();
      expect(book.pages.length, 1);
      expect(find.text('旧内容'), findsNothing);
      expect(find.text('新内容'), findsOneWidget);
      expect(c.read(shellControllerProvider).activeTab!.title, '运行情况');
      expect(c.read(shellControllerProvider).activeTab!.id, tab.id);
      expect(window.log.where((e) => e['type'] == 'openui'), hasLength(1));
      final update = window.log.singleWhere((e) => e['type'] == 'replace');
      expect((update['content'] as Map)['title'], '运行情况');
      expect((update['content'] as Map)['source'], contains('新内容'));
      window.incoming.add({
        'type': 'edit',
        'seq': 1,
        'remove': [],
        'set': {'old': 'stale'},
      });
      await tester.pumpAndSettle();
      expect(book.pages.single.edits, isEmpty);
      await tester.tap(find.byTooltip('视图操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(DwoPopupItem, '重命名'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '数据中心');
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存').last);
      await tester.pumpAndSettle();
      expect(book.pages.single.title, '数据中心');
      expect(
        window.log.where((e) => e['type'] == 'title').last['title'],
        '数据中心',
      );
      await tester.tap(find.byTooltip('视图操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(DwoPopupItem, '删除页面'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('dwo-confirm-ok')));
      await tester.pumpAndSettle();
      expect(book.pages, isEmpty);
      expect(window.incoming.isClosed, isTrue);
      expect(find.text('当前会话还没有已保存的页面'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Genui gallery switches only saved views in its own tab and toggles the inbox',
    (tester) async {
      final store = TestPages([
        chatView(
          'root=Stack([CardHeader("任务安排"),TextContent("先验证输入")])\n',
          message: 'views',
        ),
        chatView(
          'root=Stack([CardHeader("采样记录"),TextContent("当前共 8 项")])\n',
          message: 'views',
          index: 1,
        ),
      ]);
      final book = await libraryBook(store);
      final c = await mount(
        tester,
        book: book,
        conversation: const [
          ShellChatTurn(
            id: 'dashboards',
            question: '展示任务和采样',
            blocks: [
              ShellChatParagraph(
                '前文\n~~~openui-lang\nroot=Stack([CardHeader("任务安排"),TextContent("先验证输入")])\n~~~\n中段\n~~~openui\nroot=Stack([CardHeader("采样记录"),TextContent("当前共 8 项")])\n~~~\n后文',
                id: 'views',
              ),
            ],
          ),
        ],
      );
      await tester.pumpAndSettle();
      expect(book.pages, isEmpty);
      expect(find.byTooltip('保存到生成 UI'), findsNWidgets(2));
      expectNeutralAction(tester, '保存到生成 UI');
      await tester.tap(find.byTooltip('保存到生成 UI').first);
      await tester.pumpAndSettle();
      expect(book.pages.single.title, '任务安排');
      expectNeutralAction(tester, '查看已保存页面');
      await tester.tap(find.byTooltip('保存到生成 UI'));
      await tester.pumpAndSettle();
      expect(book.pages.length, 2);
      await tester.tap(find.byTooltip('查看已保存页面').first);
      await tester.pumpAndSettle();
      final before = c.read(shellControllerProvider).activeTab!;
      expect(before.title, '任务安排');
      expect(find.text('先验证输入'), findsNWidgets(2));
      expect(find.byTooltip('收起列表'), findsOneWidget);
      await tester.tap(find.text('采样记录').last);
      await tester.pumpAndSettle();
      final after = c.read(shellControllerProvider).activeTab!;
      expect(after.id, before.id);
      expect(after.ownerId, before.ownerId);
      expect(after.title, '采样记录');
      expect(find.text('当前共 8 项'), findsNWidgets(2));
      await tester.tap(find.byTooltip('收起列表'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('展开列表'), findsOneWidget);
      await tester.tap(find.byTooltip('视图操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(DwoPopupItem, '查看生成 UI 源码'));
      await tester.pumpAndSettle();
      expect(find.byType(ChatCodeText), findsOneWidget);
      expectNeutralAction(tester, '返回视图');
      await tester.tap(find.byTooltip('返回视图'));
      await tester.pumpAndSettle();
      expect(find.text('当前共 8 项'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Markdown, embedded view and enlarged pane share one document', (
    tester,
  ) async {
    final c = await mount(
      tester,
      conversation: const [
        ShellChatTurn(
          id: 'ui-test',
          question: '对比测试',
          blocks: [
            ShellChatParagraph(
              '前言\n~~~openui\nroot = Stack([field], "联动面板")\n\$mode = "FP4"\nfield = Select("精度","mode",\$mode,["FP4","FP8"])\n~~~\n后记',
              id: 'reply',
            ),
          ],
        ),
      ],
    );
    await tester.pumpAndSettle();
    expect(find.byType(OpenUiView), findsOneWidget);
    expect(find.textContaining('前言', findRichText: true), findsWidgets);
    expect(find.textContaining('后记', findRichText: true), findsWidgets);
    final owner = c.read(shellControllerProvider).activeTab!.sessionId;
    await tester.tap(find.byTooltip('放大查看'));
    await tester.pumpAndSettle();
    final tab = c.read(shellControllerProvider).activeTab!;
    expect(tab.target?.page, WorkspacePage.openui);
    expect(tab.ownerId, owner);
    expect(tab.title, '联动面板');
    expect(find.byType(OpenUiView), findsNWidgets(2));
    await tester.tap(find.text('FP4').last);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(DwoPopupItem, 'FP8'));
    await tester.pumpAndSettle();
    expect(find.text('FP8'), findsNWidgets(2));
    c.read(shellControllerProvider.notifier).closeTab(tab.id);
    await tester.pumpAndSettle();
    expect(find.text('FP8'), findsOneWidget);
    await openLauncher(tester);
    expect(find.text('联动面板'), findsNothing);
    await tester.tap(find.text('生成 UI').first);
    await tester.pumpAndSettle();
    expect(find.text('FP8'), findsOneWidget);
    expect(find.text('当前会话还没有已保存的页面'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  const monitorTurns = [
    ShellChatTurn(
      id: 'monitor',
      question: '看占用率曲线',
      blocks: [
        ShellChatParagraph(r'''~~~openui
root=Stack([CardHeader("占用率曲线"),TextContent(sample.state),MetricIndicatorInline($dwoTasks,"任务"),filter])
$filter="a"
sample=Query("file_data",{path:$filter},{state:"尚未取数"},2)
filter=Input("filter","筛选","text",null,$filter)
~~~''', id: 'monitor-view'),
      ],
    ),
  ];
  OpenUiBook monitorBook(List<String> reads) {
    final book = OpenUiBook(
      storage: InMemoryStorage(),
      key: 'test-view',
      sources: {},
      notify: (s) => fail(s),
      readTool: (_, args) async {
        reads.add(args['path'] as String);
        return {'state': '采样${reads.length}'};
      },
      send: (_) async {},
    );
    addTearDown(book.dispose);
    return book;
  }

  testWidgets(
    'inline monitors require a click and never restart on focus, tab or pane return',
    (tester) async {
      final reads = <String>[];
      final book = monitorBook(reads);
      final c = await mount(tester, conversation: monitorTurns, book: book);
      final ctl = c.read(shellControllerProvider.notifier);
      final chat = c.read(shellControllerProvider).activeTabId!;
      await tester.pumpAndSettle();
      final doc = book.entries.single.document!;
      expect(find.byTooltip('开始刷新'), findsOneWidget);
      expectNeutralAction(tester, '开始刷新');
      expectNeutralAction(tester, '在独立窗口打开');
      expectNeutralAction(tester, '放大查看');
      expect(find.text('尚未取数'), findsOneWidget);
      final initial = doc.sessionSources['dwoTasks'];
      book.refresh({'dwoTasks': 8}, invalidateSession: true);
      await tester.pump(const Duration(seconds: 6));
      expect(reads, isEmpty);
      expect(doc.sessionSources['dwoTasks'], initial);
      await tester.tap(find.byTooltip('开始刷新'));
      await tester.pumpAndSettle();
      expectNeutralAction(tester, '暂停刷新');
      expect(doc.sessionSources['dwoTasks'], 8);
      expect(reads, ['a']);
      expect(find.text('采样1'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(reads, hasLength(2));
      c.read(windowFocusProvider.notifier).set(false);
      await tester.pumpAndSettle();
      book.refresh({'dwoTasks': 12}, invalidateSession: true);
      c.read(windowFocusProvider.notifier).set(true);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 6));
      expect(find.byTooltip('继续刷新'), findsOneWidget);
      expectNeutralAction(tester, '继续刷新');
      expect(find.text('采样2'), findsOneWidget);
      expect(reads, hasLength(2));
      expect(doc.sessionSources['dwoTasks'], 8);
      await tester.enterText(
        find.descendant(
          of: find.byType(OpenUiView),
          matching: find.byType(TextField),
        ),
        'b',
      );
      await tester.pumpAndSettle();
      expect(reads, hasLength(2));
      await tester.tap(find.byTooltip('继续刷新'));
      await tester.pumpAndSettle();
      expect(doc.sessionSources['dwoTasks'], 12);
      expect(reads, ['a', 'a', 'b']);
      ctl.addTab();
      await tester.pumpAndSettle();
      ctl.selectTab(chat);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 6));
      expect(reads, hasLength(3));
      await tester.tap(find.byTooltip('继续刷新'));
      await tester.pumpAndSettle();
      expect(reads, hasLength(4));
      ctl.openView(
        WorkspaceTarget(WorkspacePage.timeline, sessions.first.id),
        source: chat,
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('继续刷新'), findsOneWidget);
      ctl.selectTab(chat);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 6));
      expect(reads, hasLength(4));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'visible OpenUI pane and separate window drive one sampler independent of chat focus',
    (tester) async {
      final reads = <String>[];
      final book = monitorBook(reads);
      final window = FakeWindowLink();
      final c = await mount(
        tester,
        conversation: monitorTurns,
        book: book,
        window: window,
      );
      final ctl = c.read(shellControllerProvider.notifier);
      final chat = c.read(shellControllerProvider).activeTabId!;
      await tester.pumpAndSettle();
      expect(reads, isEmpty);
      await tester.tap(find.byTooltip('放大查看'));
      await tester.pumpAndSettle();
      final panel = c.read(shellControllerProvider).activeTabId!;
      expect(reads, ['a']);
      ctl.selectTab(chat);
      c.read(windowFocusProvider.notifier).set(false);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      expect(reads, hasLength(2));
      c.read(windowFocusProvider.notifier).set(true);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('在独立窗口打开').last);
      await tester.pumpAndSettle();
      window.incoming.add({'type': 'ready'});
      window.incoming.add({'type': 'visible', 'value': true});
      await tester.pumpAndSettle();
      expect(reads, hasLength(2));
      await tester.pump(const Duration(seconds: 2));
      expect(reads, hasLength(3));
      ctl.closeTab(panel);
      await tester.pumpAndSettle();
      c.read(windowFocusProvider.notifier).set(false);
      await tester.pump(const Duration(seconds: 2));
      expect(reads, hasLength(4));
      window.close();
      await tester.pumpAndSettle();
      c.read(windowFocusProvider.notifier).set(true);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 6));
      expect(reads, hasLength(4));
      expect(find.byTooltip('继续刷新'), findsOneWidget);
      expect(find.text('采样4'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'opening a detached chart from idle starts only its own monitor and respects pause',
    (tester) async {
      final reads = <String>[];
      final book = monitorBook(reads);
      final window = FakeWindowLink();
      final c = await mount(
        tester,
        conversation: monitorTurns,
        book: book,
        window: window,
      );
      await tester.pumpAndSettle();
      expect(reads, isEmpty);
      await tester.tap(find.byTooltip('在独立窗口打开'));
      await tester.pumpAndSettle();
      expect(reads, isEmpty);
      window.incoming.add({'type': 'ready'});
      window.incoming.add({'type': 'visible', 'value': true});
      await tester.pumpAndSettle();
      expect(reads, ['a']);
      expect(window.log.last['paused'], false);
      window.incoming.add({'type': 'pause', 'value': true});
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('放大查看'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      expect(reads, ['a']);
      expect(find.byTooltip('继续刷新'), findsNWidgets(2));
      final ctl = c.read(shellControllerProvider.notifier);
      ctl.closeTab(c.read(shellControllerProvider).activeTabId!);
      await tester.pumpAndSettle();
      window.incoming.add({'type': 'pause', 'value': false});
      await tester.pumpAndSettle();
      expect(reads, hasLength(2));
      window.close();
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      expect(reads, hasLength(2));
      expect(find.byTooltip('继续刷新'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'playing one chat card does not start other queries from the same response',
    (tester) async {
      final reads = <String>[];
      final book = monitorBook(reads);
      final c = await mount(
        tester,
        book: book,
        conversation: const [
          ShellChatTurn(
            id: 'two',
            question: '分开显示',
            blocks: [
              ShellChatParagraph(r'''~~~openui
root=Stack([TextContent(a.state)])
a=Query("file_data",{path:"one"},{state:"第一张"},2)
~~~
~~~openui
root=Stack([TextContent(b.state)])
b=Query("file_data",{path:"two"},{state:"第二张"},2)
~~~''', id: 'paired'),
            ],
          ),
        ],
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('开始刷新'), findsNWidgets(2));
      await tester.tap(find.byTooltip('开始刷新').last);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      expect(reads, ['two', 'two']);
      expect(find.text('第一张'), findsOneWidget);
      c.read(windowFocusProvider.notifier).set(false);
      await tester.pumpAndSettle();
      expect(find.byTooltip('开始刷新'), findsOneWidget);
      expect(find.byTooltip('继续刷新'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'inline and expanded OpenUI use one independent window and one owner',
    (tester) async {
      final window = FakeWindowLink();
      final c = await mount(
        tester,
        window: window,
        conversation: const [
          ShellChatTurn(
            id: 'monitor',
            question: '显示实时进度',
            blocks: [
              ShellChatParagraph(r'''
~~~openui
root=Stack([CardHeader("任务数据"), MetricIndicatorInline($dwoTasks,"任务"), filter])
$filter="b"
filter=Input("filter","筛选","text",null,$filter)
~~~
''', id: 'dashboard'),
            ],
          ),
        ],
      );
      await tester.pumpAndSettle();
      final original = c.read(shellControllerProvider).activeTabId;
      await tester.tap(find.byTooltip('在独立窗口打开'));
      await tester.pumpAndSettle();
      expect(window.log.first['type'], 'openui');
      expect(window.log.first['title'], '任务数据');
      expect(c.read(shellControllerProvider).activeTabId, original);
      window.incoming.add({'type': 'ready'});
      window.incoming.add({'type': 'visible', 'value': true});
      await tester.tap(find.byTooltip('放大查看'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('在独立窗口打开'), findsNWidgets(2));
      await tester.tap(find.byTooltip('在独立窗口打开').last);
      await tester.pumpAndSettle();
      expect(window.log.where((e) => e['type'] == 'openui'), hasLength(1));
      expect(window.log.where((e) => e['type'] == 'focus'), hasLength(1));
      await tester.tap(find.byTooltip('暂停刷新').first);
      await tester.pumpAndSettle();
      expect(find.byTooltip('继续刷新'), findsNWidgets(2));
      expect(window.log.last['paused'], isTrue);
      window.incoming.add({
        'type': 'edit',
        'seq': 1,
        'set': {'filter': '独立窗输入'},
        'remove': [],
      });
      await tester.pumpAndSettle();
      expect(find.text('独立窗输入'), findsNWidgets(2));
      await tester.tap(find.byTooltip('重置视图').last);
      await tester.pumpAndSettle();
      expect(find.text('独立窗输入'), findsNothing);
      expect(window.log.last['edits'], isEmpty);
      expect(window.log.last['paused'], isTrue);
      window.close();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'OpenUI launcher has no demo data and stays in the selected session',
    (tester) async {
      final c = await mount(tester);
      ShellState shell() => c.read(shellControllerProvider);
      final original = shell().activeTab!;
      await openLauncher(tester);
      final launcherId = shell().activeTabId;
      expect(find.text('生成 UI'), findsOneWidget);
      expect(find.text('OpenUI 预览'), findsNothing);
      await tester.tap(find.text('生成 UI'));
      await tester.pumpAndSettle();
      expect(shell().activeTabId, launcherId);
      expect(shell().activeTab!.target?.page, WorkspacePage.openui);
      expect(shell().activeTab!.ownerId, original.ownerId);
      expect(shell().activeTab!.title, '生成 UI');
      final saved = workspaceSnapshot(shell());
      final oldTab = (saved['tabs'] as List).whereType<Map>().singleWhere(
        (tab) => tab['id'] == launcherId,
      );
      oldTab['title'] = 'OpenUI 预览';
      expect(restoreWorkspace(saved, shell())!.activeTab!.title, '生成 UI');
      expect(find.text('当前会话还没有已保存的页面'), findsOneWidget);
      expect(find.text('推理性能'), findsNothing);
      expect(find.byTooltip('重播流式生成'), findsNothing);
    },
  );

  testWidgets('open free page then select terminal and agent independently', (
    tester,
  ) async {
    final c = await mount(tester);
    final ctl = c.read(shellControllerProvider.notifier);
    ShellState shell() => c.read(shellControllerProvider);
    final source = shell().activeTabId!;
    await openLauncher(tester);
    await tester.pump();
    await tester.pump();
    expect(find.byType(WorkspaceTabs), findsNWidgets(2));
    expect(find.text('运行终端'), findsOneWidget);
    await tester.tap(find.text('运行终端'));
    await tester.pump();
    await tester.pump();
    expect(find.text('line one'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is ChatCodeText &&
            w.language == 'shell' &&
            w.code == 'flutter test',
      ),
      findsWidgets,
    );
    expect(shell().activeTab!.target!.object, 'test-run');
    await tester.tap(find.byTooltip('搜索').last);
    await tester.pump();
    await tester.enterText(find.byType(TextField).last, 'line');
    await tester.pump();
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('terminal-match-count')))
          .data,
      '1/2',
    );
    ctl.openView(
      const WorkspaceTarget(
        WorkspacePage.agent,
        's-implement',
        object: 's-verify',
      ),
      source: source,
    );
    await tester.pump();
    await tester.pump();
    expect(shell().workspace.groups.length, 3);
    ctl.closeTab(source);
    await tester.pump();
    expect(find.text('line one'), findsOneWidget);
  });
  testWidgets('the open Todo list follows the current plan in place', (
    tester,
  ) async {
    final id = sessions.first.id;
    AcpSessionView view(String? content) => AcpSessionView(
      sessionId: id,
      plan: content == null
          ? null
          : {
              'entries': [
                {'content': content, 'status': 'in_progress'},
              ],
            },
    );
    var current = view('检查变更');
    final c = await mount(tester, currentSession: () => current);
    await tester.tap(find.text('待办'));
    await tester.pump();
    expect(find.text('检查变更'), findsOneWidget);
    expect(find.text('0/1'), findsOneWidget);

    current = AcpSessionView(
      sessionId: id,
      plan: const {
        'entries': [
          {'content': '验证结果', 'status': 'completed'},
          {'content': '发布', 'status': 'in_progress'},
        ],
      },
    );
    c.invalidate(acpSessionProvider(id));
    await tester.pump();
    await tester.pump();
    expect(find.text('检查变更'), findsNothing);
    expect(find.text('验证结果'), findsOneWidget);
    expect(find.text('1/2'), findsOneWidget);
    expect(find.textContaining('待办 v'), findsNothing);

    current = view(null);
    c.invalidate(acpSessionProvider(id));
    await tester.pump();
    await tester.pump();
    expect(find.text('待办'), findsNothing);
    expect(find.text('验证结果'), findsNothing);
  });

  testWidgets('a long timeline clears the bottom edge below the status', (
    tester,
  ) async {
    final c = await mount(
      tester,
      conversation: [
        for (var i = 0; i < 22; i++)
          ShellChatTurn(id: 'turn-$i', question: '继续 $i'),
      ],
    );
    final ctl = c.read(shellControllerProvider.notifier);
    ctl.openView(
      const WorkspaceTarget(WorkspacePage.timeline, 's-implement'),
      source: c.read(shellControllerProvider).activeTabId,
    );
    await tester.pumpAndSettle();
    final timeline = find.byKey(const ValueKey('chat-trajectory-page'));
    final scroll = find
        .descendant(of: timeline, matching: find.byType(CustomScrollView))
        .first;
    await tester.drag(scroll, const Offset(0, -1400));
    await tester.pumpAndSettle();
    final status = find.byKey(const ValueKey('trajectory-status'));
    expect(
      tester.getBottomLeft(timeline).dy - tester.getBottomLeft(status).dy,
      greaterThanOrEqualTo(DwoMetrics.shellChatGap),
    );
  });

  testWidgets(
    'timeline lists turns directly and search only expands matching turns',
    (tester) async {
      final c = await mount(
        tester,
        conversation: [
          ...turns,
          const ShellChatTurn(id: 'new', question: '换个话题，开始设计问卷'),
          const ShellChatTurn(
            id: 'final',
            question: '继续',
            blocks: [ShellChatParagraph('一次只展示一道题。')],
          ),
        ],
      );
      final ctl = c.read(shellControllerProvider.notifier);
      final source = c.read(shellControllerProvider).activeTabId!;
      ctl.openView(
        const WorkspaceTarget(WorkspacePage.timeline, 's-implement'),
        source: source,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      Finder row(String kind, String id) =>
          find.byKey(ValueKey('trajectory-$kind:$id'));
      final page = find.byKey(const ValueKey('chat-trajectory-page'));
      expect(
        find.descendant(of: page, matching: find.byIcon(FLucideIcons.layers)),
        findsNothing,
      );
      expect(
        find.descendant(of: page, matching: find.text('之前的任务')),
        findsOneWidget,
      );
      for (final id in ['first', 'last', 'new', 'final']) {
        expect(row('phase', id), findsNothing);
        expect(row('turn', id), findsOneWidget);
      }
      expect(tester.getSize(row('turn', 'new')).height, 46);
      expect(tester.getSize(row('turn', 'final')).height, 316);
      await tester.tap(row('header', 'first'));
      await tester.pump();
      expect(tester.getSize(row('turn', 'first')).height, 316);
      expect(tester.getSize(row('turn', 'last')).height, 46);
      await tester.tap(row('header', 'first'));
      await tester.pump();
      expect(tester.getSize(row('turn', 'first')).height, 46);
      final timeline = c.read(shellControllerProvider).activeTabId!;
      c.read(chatFindRequestsProvider(timeline).notifier).open();
      await tester.pump();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('chat-trajectory-page')),
          matching: find.byType(DwoSearchField),
        ),
        findsOneWidget,
      );
      final search = find.descendant(
        of: find.byKey(const ValueKey('chat-trajectory-page')),
        matching: find.byType(TextField),
      );
      await tester.enterText(search, '也检查终端');
      await tester.pump();
      expect(row('turn', 'last'), findsOneWidget);
      expect(row('turn', 'final'), findsNothing);
      await tester.enterText(search, '一次只展示一道题');
      await tester.pump();
      expect(row('turn', 'new'), findsNothing);
      expect(row('turn', 'final'), findsOneWidget);
      await tester.enterText(search, '');
      await tester.pump();
      expect(row('turn', 'first'), findsOneWidget);
      expect(tester.getSize(row('turn', 'first')).height, 46);
      await tester.tap(row('source', 'new'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(c.read(shellControllerProvider).activeTabId, source);
      expect(c.read(chatTurnRequestsProvider(source)).$2, 'new');
    },
  );
  testWidgets(
    'activity above composer opens timeline, previous turn and temporary dialog',
    (tester) async {
      final c = await mount(tester);
      final ctl = c.read(shellControllerProvider.notifier);
      ShellState shell() => c.read(shellControllerProvider);
      final source = shell().activeTabId!;
      expect(find.text('待办'), findsOneWidget);
      await tester.tap(find.text('待办'));
      await tester.pump();
      expect(find.text('检查变更'), findsOneWidget);
      await tester.tap(find.text('活动详情'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('会话时间线'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(shell().activeTab!.target!.page, WorkspacePage.timeline);
      expect(find.text('修改 1'), findsNWidgets(2));
      await tester.tap(find.text('修改 1').first);
      await tester.pump();
      await tester.pump();
      expect(shell().activeTab!.target!.object, 'first');
      expect(find.text('old'), findsOneWidget);
      ctl.closeTab(shell().activeTabId!);
      await tester.pump();
      ctl.openView(
        const WorkspaceTarget(WorkspacePage.btw, 's-implement'),
        source: source,
      );
      await tester.pump();
      expect(find.text('临时提问'), findsOneWidget);
      ctl.closeTab(shell().activeTabId!);
      await tester.pump();
    },
  );
}
