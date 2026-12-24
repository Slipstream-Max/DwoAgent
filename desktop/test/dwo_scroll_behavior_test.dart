import 'package:dwo_desktop/design/components/dwo_extent_sliver.dart';
import 'package:dwo_desktop/design/components/dwo_scroll_behavior.dart';
import 'package:dwo_desktop/design/components/dwo_scroll_fade.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

class _CountPaint extends CustomPainter {
  int calls = 0;

  @override
  void paint(Canvas canvas, Size size) {
    calls++;
    canvas.drawRect(Offset.zero & size, Paint());
  }

  @override
  bool shouldRepaint(_CountPaint oldDelegate) => oldDelegate != this;
}

Widget _app(Widget child) => MaterialApp(
  theme: ThemeData(platform: TargetPlatform.windows),
  scrollBehavior: const DwoScrollBehavior(),
  home: Material(
    child: Center(child: SizedBox(width: 300, height: 200, child: child)),
  ),
);

void main() {
  for (final axis in Axis.values) {
    testWidgets('retains unchanged $axis content across fast scrolls', (
      tester,
    ) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final painter = _CountPaint();
      await tester.pumpWidget(
        _app(
          dwoScrollView(
            controller: controller,
            scrollDirection: axis,
            child: CustomPaint(size: const Size.square(6000), painter: painter),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final before = painter.calls;
      expect(before, greaterThan(0));
      for (var i = 1; i <= 30; i++) {
        controller.jumpTo(i * 150);
        await tester.pump();
      }
      expect(controller.offset, 4500);
      expect(painter.calls, before);
    });
  }

  testWidgets('one scrollbar per controller including nested lists', (
    tester,
  ) async {
    final outer = ScrollController();
    final inner = ScrollController();
    addTearDown(outer.dispose);
    addTearDown(inner.dispose);
    await tester.pumpWidget(
      _app(
        Scrollbar(
          controller: outer,
          child: dwoScrollView(
            controller: outer,
            child: SizedBox(
              height: 350,
              child: ListView.builder(
                controller: inner,
                itemCount: 80,
                itemExtent: 30,
                itemBuilder: (_, i) => Text('row $i'),
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.bySubtype<RawScrollbar>(), findsNWidgets(2));
    for (final c in [outer, inner]) {
      expect(
        find.byWidgetPredicate((w) => w is RawScrollbar && w.controller == c),
        findsOneWidget,
      );
      c.jumpTo(100);
      await tester.pump();
    }
    expect(outer.offset, 100);
    expect(inner.offset, 100);
  });

  testWidgets(
    'no mask layer for panels that fit, preserve state when resized',
    (tester) async {
      final c = ScrollController();
      addTearDown(c.dispose);
      Future<void> show(double h) async {
        await tester.pumpWidget(
          _app(
            DwoScrollFade(
              child: dwoScrollView(
                controller: c,
                child: SizedBox(height: h),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await show(100);
      final position = c.position;
      expect(tester.layers.whereType<ShaderMaskLayer>(), isEmpty);
      await show(900);
      expect(tester.layers.whereType<ShaderMaskLayer>(), isNotEmpty);
      c.jumpTo(500);
      await tester.pumpAndSettle();
      await show(150);
      expect(c.position, same(position));
      expect(c.offset, 0);
      expect(tester.layers.whereType<ShaderMaskLayer>(), isEmpty);
    },
  );

  testWidgets(
    'varied extents are measured once, including jumps and a shrinking data set',
    (tester) async {
      var reads = 0;
      final c = ScrollController();
      addTearDown(c.dispose);
      Future<void> show(int n) async {
        await tester.pumpWidget(
          _app(
            DwoExtentList(
              controller: c,
              padding: EdgeInsets.zero,
              itemCount: n,
              extent: (i) {
                reads++;
                return i.isEven ? 46 : 336;
              },
              itemBuilder: (_, i) => SizedBox(key: ValueKey(i)),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await show(10000);
      expect(c.position.maxScrollExtent, 5000 * 382 - 200);
      final start = reads;
      for (final i in [4999, 1, 2500, 0, 4900]) {
        c.jumpTo(382.0 * i);
        await tester.pump();
        final row = find.byKey(ValueKey(i * 2));
        expect(
          tester.getTopLeft(row).dy,
          tester.getTopLeft(find.byType(DwoExtentList)).dy,
        );
        expect(tester.getSize(row).height, 46);
        expect(tester.getSize(find.byKey(ValueKey(i * 2 + 1))).height, 336);
      }
      expect(reads, start);
      await show(3);
      expect(c.position.maxScrollExtent, 228);
      expect(c.offset, 228);
      await show(0);
      expect(c.position.maxScrollExtent, 0);
      await show(2);
      expect(c.position.maxScrollExtent, 182);
    },
  );
}
