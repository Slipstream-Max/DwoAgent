import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/chat_scrollbar.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';

class _PaintCounter extends CustomPainter {
  int paints = 0;

  @override
  void paint(Canvas canvas, Size size) => paints++;

  @override
  bool shouldRepaint(_PaintCounter oldDelegate) => false;
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  List<ShellChatTurn> conversation() => List.generate(
    40,
    (i) => ShellChatTurn(
      id: 'turn-$i',
      question: 'question $i',
      blocks: [
        ShellChatParagraph(
          List.filled(
            i % 5 == 0 ? 35 : 1,
            'answer $i with uneven row height',
          ).join('\n\n'),
        ),
      ],
    ),
  );

  testWidgets('moving the thumb leaves the surrounding shell painted', (
    tester,
  ) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final parent = _PaintCounter();
    await tester.pumpWidget(
      harness(
        CustomPaint(
          painter: parent,
          child: ChatScrollbar(
            controller: controller,
            onSeekStart: () {},
            onSeekEnd: () {},
            child: ScrollConfiguration(
              behavior: const MaterialScrollBehavior().copyWith(
                scrollbars: false,
              ),
              child: SingleChildScrollView(
                controller: controller,
                child: const SizedBox(height: 5000),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final thumb = find.byKey(const ValueKey('chat-scroll-thumb'));
    final top = tester.getTopLeft(thumb).dy;
    final paints = parent.paints;
    controller.jumpTo(500);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(thumb).dy, greaterThan(top));
    expect(parent.paints, paints);
  });

  testWidgets(
    'equal wheel distances move the thumb equally across turn edges',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 800);
      addTearDown(tester.view.reset);
      final turns = List.generate(
        7,
        (i) => ShellChatTurn(
          id: 'turn-$i',
          question: 'question $i',
          blocks: [
            ShellChatParagraph(
              List.filled(i.isEven ? 10 : 1, 'answer $i').join('\n\n'),
            ),
          ],
        ),
      );
      await tester.pumpWidget(harness(ChatSurface(conversation: turns)));
      await tester.pumpAndSettle();
      final body = find.byType(ChatBody);
      final controller = tester.widget<ChatBody>(body).controller!;
      final thumb = find.byKey(const ValueKey('chat-scroll-thumb'));
      final pointer = TestPointer(7, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(pointer.hover(tester.getCenter(body)));
      await tester.sendEventToBinding(
        pointer.scroll(const Offset(0, -1000000)),
      );
      await tester.pumpAndSettle();
      final movements = <double>[];
      var top = tester.getTopLeft(thumb).dy;
      for (var i = 0; i < 60 && controller.position.extentAfter > 70; i++) {
        final before = controller.offset;
        await tester.sendEventToBinding(pointer.scroll(const Offset(0, 60)));
        await tester.pumpAndSettle();
        expect(controller.offset - before, closeTo(60, .1));
        final next = tester.getTopLeft(thumb).dy;
        movements.add(next - top);
        top = next;
      }
      expect(movements.length, greaterThan(15));
      movements.sort();
      expect(
        movements.last / movements.first,
        lessThan(1.05),
        reason: 'Short and long turns must use the same pixel scale',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('thumb advances monotonically through uneven lazy rows', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(harness(ChatSurface(conversation: conversation())));
    await tester.pumpAndSettle();
    final body = find.byType(ChatBody);
    final controller = tester.widget<ChatBody>(body).controller!;
    final thumb = find.byKey(const ValueKey('chat-scroll-thumb'));
    final pointer = TestPointer(7, PointerDeviceKind.mouse);
    final point = tester.getCenter(body) - const Offset(0, 200);
    await tester.sendEventToBinding(pointer.hover(point));
    Future<void> wheel(double delta) async {
      await tester.sendEventToBinding(pointer.scroll(Offset(0, delta)));
      await tester.pumpAndSettle();
    }

    await wheel(-1000000);
    expect(controller.offset, closeTo(0, 1));
    var top = tester.getTopLeft(thumb).dy;
    final estimates = <int>{};
    for (var i = 0; i < 75; i++) {
      await wheel(140);
      estimates.add(controller.position.maxScrollExtent.round());
      final next = tester.getTopLeft(thumb).dy;
      expect(
        next,
        greaterThanOrEqualTo(top - .1),
        reason: 'Wheel down at step $i',
      );
      final metrics = controller.position;
      expect(
        tester.getSize(thumb).height,
        closeTo(
          (tester.getSize(body).height *
                  metrics.viewportDimension /
                  (metrics.maxScrollExtent + metrics.viewportDimension))
              .clamp(36.0, tester.getSize(body).height),
          .1,
        ),
        reason: 'Thumb size follows content height rather than turn count',
      );
      top = next;
    }
    expect(
      estimates.length,
      greaterThan(3),
      reason: 'Exercise changing lazy height estimates',
    );
    for (var i = 0; i < 75; i++) {
      await wheel(-140);
      final next = tester.getTopLeft(thumb).dy;
      expect(next, lessThanOrEqualTo(top + .1), reason: 'Wheel up at step $i');
      top = next;
    }
    expect(controller.offset, closeTo(0, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('thumb drag moves content on every frame at one pixel scale', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      harness(
        ChatSurface(
          conversation: List.generate(
            7,
            (i) => ShellChatTurn(
              id: 't$i',
              question: 'q$i',
              blocks: [
                ShellChatParagraph(
                  List.filled(i.isEven ? 10 : 1, 'answer $i').join('\n\n'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final body = find.byType(ChatBody);
    final controller = tester.widget<ChatBody>(body).controller!;
    final thumb = find.byKey(const ValueKey('chat-scroll-thumb'));
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(body),
        scrollDelta: const Offset(0, -1000000),
      ),
    );
    await tester.pumpAndSettle();
    final scale =
        controller.position.maxScrollExtent /
        (tester.getSize(body).height - tester.getSize(thumb).height);
    final mouse = await tester.startGesture(
      tester.getCenter(thumb),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveBy(const Offset(0, 8));
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      final before = controller.offset;
      final beforeThumb = tester.getTopLeft(thumb).dy;
      await mouse.moveBy(const Offset(0, 8));
      await tester.pump();
      expect(
        controller.offset - before,
        closeTo(8 * scale, .1),
        reason: 'Drag frame $i',
      );
      expect(tester.getTopLeft(thumb).dy - beforeThumb, closeTo(8, .1));
    }
    final beforeRelease = controller.offset;
    await mouse.up();
    await tester.pumpAndSettle();
    expect(controller.offset, closeTo(beforeRelease, .1));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'dragging stable thumb seeks across turns and reaches both ends',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        harness(ChatSurface(conversation: conversation())),
      );
      await tester.pumpAndSettle();
      final thumb = find.byKey(const ValueKey('chat-scroll-thumb'));
      final body = find.byType(ChatBody);
      final controller = tester.widget<ChatBody>(body).controller!;
      final bounds = tester.getRect(body);
      final mouse = await tester.startGesture(
        tester.getCenter(thumb),
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(0, -20));
      await tester.pump();
      await mouse.moveTo(Offset(bounds.right - 3, bounds.top + 1));
      await tester.pump();
      await mouse.up();
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(0, 1));
      final back = await tester.startGesture(
        tester.getCenter(thumb),
        kind: PointerDeviceKind.mouse,
      );
      await back.moveBy(const Offset(0, 20));
      await tester.pump();
      await back.moveTo(Offset(bounds.right - 3, bounds.bottom - 1));
      await tester.pump();
      await back.up();
      await tester.pumpAndSettle();
      expect(controller.position.extentAfter, closeTo(0, 1));
      expect(tester.takeException(), isNull);
    },
  );
}
