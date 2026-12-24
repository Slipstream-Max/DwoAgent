import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/board/page/project_board_page.dart';
import 'package:dwo_desktop/features/board/widget/board_kanban.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';

class _BoardShell extends ShellController {
  _BoardShell(this.project) : super(fixtureMode: true);
  final ShellProject project;
  @override
  ShellState build() => super.build().copyWith(projects: [project]);
}

ShellProject _project(int columns, int rows) => ShellProject(
  id: 'big',
  name: 'Project',
  sections: List.generate(
    columns,
    (x) => ShellSection(
      id: 's$x',
      name: 'Section $x',
      color: Colors.blue,
      sessions: List.generate(
        rows,
        (y) => ShellSession(id: '$x-$y', title: 'Card $x-$y'),
      ),
    ),
  ),
);

Future<ProviderContainer> _mount(
  WidgetTester tester,
  ShellProject project, {
  double scale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(940, 700);
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      shellControllerProvider.overrideWith(() => _BoardShell(project)),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: dwoMaterialTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Material(
          child: Consumer(
            builder: (context, ref, _) => ProjectBoardPage(
              project: ref.watch(
                shellControllerProvider.select((s) => s.projects.first),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  final cards = find.byType(Draggable<ShellSession>, skipOffstage: false);
  ScrollPosition vertical(WidgetTester tester) => Scrollable.of(
    tester.element(find.byType(BoardKanban)),
    axis: Axis.vertical,
  ).position;
  Rect rect(WidgetTester tester, String title) =>
      tester.getRect(find.ancestor(of: find.text(title), matching: cards));

  testWidgets('看板只挂载可见区域和缓冲区，两个轴跳到底后可以回到第一张', (tester) async {
    await _mount(tester, _project(25, 100));
    final y = vertical(tester);
    final x = tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byType(BoardKanban),
            matching: find.byType(Scrollable),
          ),
        )
        .position;
    expect(cards.evaluate().length, inInclusiveRange(1, 170));
    expect(find.text('Card 0-0').hitTestable(), findsOneWidget);
    expect(find.text('Card 24-0', skipOffstage: false), findsNothing);
    final height = y.maxScrollExtent;
    final width = x.maxScrollExtent;

    x.jumpTo(width);
    y.jumpTo(height);
    await tester.pumpAndSettle();
    expect(find.text('Card 24-99').hitTestable(), findsOneWidget);
    expect(find.text('Card 0-0', skipOffstage: false), findsNothing);
    expect(cards.evaluate().length, lessThan(170));
    expect(y.maxScrollExtent, height);
    expect(x.maxScrollExtent, width);

    x.jumpTo(0);
    y.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.text('Card 0-0').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('拖拽过程中滚出原位置，仍可跨列投放并释放原卡', (tester) async {
    final container = await _mount(tester, _project(4, 125));
    final gesture = await tester.startGesture(rect(tester, 'Card 0-0').center);
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    final y = vertical(tester);
    y.jumpTo(y.maxScrollExtent / 2);
    await tester.pumpAndSettle();
    expect(find.text('Card 0-1', skipOffstage: false), findsNothing);
    expect(find.text('Card 0-0', skipOffstage: false), findsNWidgets(2));
    final target = rect(tester, 'Card 1-63');
    await gesture.moveTo(target.topCenter + const Offset(0, 5));
    await tester.pumpAndSettle();
    await gesture.up();
    await tester.pumpAndSettle();
    final sections = container
        .read(shellControllerProvider)
        .projects
        .first
        .sections;
    expect(sections[1].sessions[63].id, '0-0');
    expect(find.text('Card 0-0', skipOffstage: false), findsOneWidget);
    expect(rect(tester, 'Card 0-0').left, closeTo(target.left, 0.1));
    expect(find.text('Card 0-2', skipOffstage: false), findsNothing);
  });

  testWidgets('长列滚到中间后，跨列投放仍按完整列表的根会话索引定位', (tester) async {
    final project = _project(4, 125);
    final container = await _mount(tester, project);
    final y = vertical(tester);
    y.jumpTo(y.maxScrollExtent / 2);
    await tester.pumpAndSettle();
    expect(find.text('Card 0-0', skipOffstage: false), findsNothing);
    final source = rect(tester, 'Card 0-62');
    final target = rect(tester, 'Card 1-63');
    final gesture = await tester.startGesture(source.center);
    await gesture.moveTo(source.center + const Offset(28, 0));
    await tester.pump();
    await gesture.moveTo(target.topCenter + const Offset(0, 5));
    await tester.pump();
    await tester.pump(DwoMetrics.boardDropYield);
    final shifted = rect(tester, 'Card 1-63');
    expect(
      shifted.top - target.top,
      closeTo(source.height + DwoMetrics.boardColumnInnerGap, 0.1),
    );
    await gesture.up();
    await tester.pumpAndSettle();
    final sections = container
        .read(shellControllerProvider)
        .projects
        .first
        .sections;
    expect(sections[1].sessions[63].id, '0-62');
    expect(sections[0].sessions.length, 124);
    expect(sections[2].sessions, same(project.sections[2].sessions));
    expect(rect(tester, 'Card 1-63').top, closeTo(shifted.top, 0.1));
    expect(cards.evaluate().length, lessThan(150));
  });

  testWidgets('多行标题和大字号下展开子会话，卡片保持间距，跨列移动整段不跳位', (tester) async {
    const childTitle =
        'Agent task with a long title that wraps to several lines';
    const parentTitle = '分区内带未读标记和子会话的长标题，滚动时同样需要保留全部内容';
    const parent = ShellSession(
      id: 'root',
      title: parentTitle,
      unread: true,
      children: [ShellSession(id: 'child', title: childTitle, agent: true)],
    );
    final project = _project(2, 60);
    final first = project.sections.first;
    await _mount(
      tester,
      project.copyWith(
        sections: [
          first.copyWith(sessions: [parent, ...first.sessions]),
          project.sections.last,
        ],
      ),
      scale: 1.35,
    );
    final before = vertical(tester).maxScrollExtent;
    await tester.tap(find.text('1 agent'));
    await tester.pumpAndSettle();
    final root = rect(tester, parentTitle);
    final child = rect(tester, childTitle);
    final next = rect(tester, 'Card 0-0');
    const gap = DwoMetrics.boardColumnInnerGap;
    expect(child.top - root.bottom, closeTo(gap, 0.2));
    expect(next.top - child.bottom, closeTo(gap, 0.2));
    expect(
      vertical(tester).maxScrollExtent - before,
      closeTo(child.height + gap, 0.2),
    );
    final dest = rect(tester, 'Card 1-0');
    final gesture = await tester.startGesture(
      root.topCenter + const Offset(0, 18),
    );
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    await gesture.moveTo(dest.topCenter + const Offset(0, 5));
    await tester.pump();
    await tester.pump(DwoMetrics.boardDropYield);
    final shifted = rect(tester, 'Card 1-0');
    expect(shifted.top - dest.top, closeTo(next.top - root.top, 0.2));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(rect(tester, 'Card 1-0').top, closeTo(shifted.top, 0.2));
    expect(rect(tester, childTitle).left, closeTo(dest.left, 0.2));
  });
}
