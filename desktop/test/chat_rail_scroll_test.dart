import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/chat_rail.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dwo_desktop/features/shell/widget/chat_scroll_anchor.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';

List<ShellChatTurn> _conversation(int count) => [
  for (var i = 0; i < count; i++)
    ShellChatTurn(
      id: 'turn$i',
      question: 'question $i',
      blocks: [ShellChatParagraph('answer $i')],
    ),
];

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets('短会话条子不封顶、没有内部滚动', (tester) async {
    tester.view.physicalSize = const Size(1000, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      harness(ChatSurface(conversation: _conversation(8))),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(ShellChatRail),
        matching: find.byType(SingleChildScrollView),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('刻度跟随滚动时平移画布，静止时直接画圆角', (tester) async {
    tester.view.physicalSize = const Size(1000, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      harness(ChatSurface(conversation: _conversation(2))),
    );
    await tester.pumpAndSettle();
    final marker = find.descendant(
      of: find.byKey(const ValueKey('chat-rail-1')),
      matching: find.byType(DecoratedBox),
    );
    final size = tester.getSize(marker);
    expect(size, const Size(DwoMetrics.shellChatRailTickActive, 3));
    final painter = tester
        .widget<DecoratedBox>(marker)
        .decoration
        .createBoxPainter();
    addTearDown(painter.dispose);
    void draw(Canvas canvas, double y) =>
        painter.paint(canvas, Offset(0, y), ImageConfiguration(size: size));
    RRect capsule(double y) => RRect.fromRectAndRadius(
      Offset(0, y) & size,
      const Radius.circular(1.5),
    );
    expect(
      (Canvas canvas) => draw(canvas, 6.5),
      paints..rrect(rrect: capsule(6.5)),
    );
    expect(
      (Canvas canvas) => draw(canvas, 6.375),
      paints
        ..save()
        ..translate(x: 0, y: 6.375)
        ..rrect(rrect: capsule(0))
        ..restore(),
    );
  });

  testWidgets('600 轮只挂载附近刻度，预览和点击仍然对应真实轮次', (tester) async {
    tester.view.physicalSize = const Size(1000, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      harness(ChatSurface(conversation: _conversation(600))),
    );
    await tester.pumpAndSettle();
    final rail = find.byType(ShellChatRail);
    final ticks = find.descendant(
      of: rail,
      matching: find.byWidgetPredicate(
        (w) =>
            w is GestureDetector &&
            w.key is ValueKey<String> &&
            (w.key! as ValueKey<String>).value.startsWith('chat-rail-'),
        skipOffstage: false,
      ),
      skipOffstage: false,
    );
    expect(ticks.evaluate().length, lessThan(50));
    expect(find.byKey(const ValueKey('chat-rail-0')), findsNothing);
    expect(find.byKey(const ValueKey('chat-rail-599')), findsOneWidget);

    final body = find.byType(ChatBody);
    final scroll =
        tester.widget<ChatBody>(body).controller! as ChatScrollController;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(body));
    for (final index in [590, 3]) {
      if (index == 3) {
        scroll.jumpTo(0);
        await tester.pumpAndSettle();
      }
      final tick = find.byKey(ValueKey('chat-rail-$index'));
      await mouse.moveTo(tester.getCenter(tick));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('chat-rail-preview')),
          matching: find.text('question $index'),
        ),
        findsOneWidget,
      );
      await tester.tap(tick);
      await mouse.moveTo(tester.getCenter(body));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byWidget(scroll.tagMap[index]!.widget)).dy,
        closeTo(tester.getTopLeft(body).dy, 1),
      );
      expect(ticks.evaluate().length, lessThan(50));
    }
    await mouse.removePointer();
    expect(tester.takeException(), isNull);
  });

  testWidgets('长会话条子封顶，窗口跟着当前那条走', (tester) async {
    tester.view.physicalSize = const Size(1000, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      harness(ChatSurface(conversation: _conversation(40))),
    );
    await tester.pumpAndSettle();

    final window = find.descendant(
      of: find.byType(ShellChatRail),
      matching: find.byType(SingleChildScrollView),
    );
    expect(window, findsOneWidget);
    expect(tester.getSize(window).height, DwoMetrics.shellChatRailMaxHeight);

    // 对话开在底部 → 窗口贴着“当前那条”，上面几十根全被收在窗口外。
    final windowRect = tester.getRect(window);
    final firstRect = tester.getRect(find.byKey(const ValueKey('chat-rail-0')));
    expect(firstRect.bottom, lessThanOrEqualTo(windowRect.top + 0.5));

    // 窗口里挑一根点过去 —— 跳得到，问题顶到对话区上沿。
    await tester.tap(find.byKey(const ValueKey('chat-rail-20')));
    await tester.pumpAndSettle();
    expect(find.text('question 20'), findsOneWidget);
    final controller =
        tester.widget<ChatBody>(find.byType(ChatBody)).controller!
            as ChatScrollController;
    final tag = controller.tagMap[20]!;
    expect(
      tester.getTopLeft(find.byWidget(tag.widget)).dy,
      closeTo(tester.getTopLeft(find.byType(ChatBody)).dy, 1),
    );

    // 甩回开头：窗口跟着挪上去，头几根又落回窗口里。
    for (var i = 0; i < 6; i++) {
      await tester.drag(find.byType(ChatBody), const Offset(0, 1600));
      await tester.pumpAndSettle();
    }
    final backToTop = tester.getRect(window);
    final firstBack = tester.getRect(find.byKey(const ValueKey('chat-rail-0')));
    expect(firstBack.top, greaterThanOrEqualTo(backToTop.top - 0.5));
    expect(firstBack.bottom, lessThanOrEqualTo(backToTop.bottom + 0.5));
    expect(tester.takeException(), isNull);
  });
}
