import 'dart:ui' as ui;

import 'package:dwo_desktop/design/components/dwo_spinner.dart';
import 'package:dwo_desktop/design/components/dwo_step_spinner.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

class StepBinding extends AutomatedTestWidgetsFlutterBinding {}

class _LineCanvas implements Canvas {
  final lines =
      <
        ({Offset start, Offset end, double width, Color color, StrokeCap cap})
      >[];

  @override
  void drawLine(Offset p1, Offset p2, Paint paint) => lines.add((
    start: p1,
    end: p2,
    width: paint.strokeWidth,
    color: paint.color,
    cap: paint.strokeCap,
  ));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final binding = StepBinding();
  setUp(() {
    DwoMotion.enabled = true;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });
  tearDown(() {
    DwoMotion.enabled = false;
  });

  Widget app(Widget child, {bool tickers = true}) => MaterialApp(
    theme: dwoMaterialTheme(Brightness.dark),
    home: TickerMode(
      enabled: tickers,
      child: Center(child: child),
    ),
  );

  Future<void> flush(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
  }

  Finder transform([Finder? of]) => find.descendant(
    of: of ?? find.byType(DwoStepSpinner),
    matching: find.byType(Transform, skipOffstage: false),
    skipOffstage: false,
  );
  ui.Offset position(WidgetTester tester, [Finder? of]) {
    final matrix = tester.widget<Transform>(transform(of)).transform;
    // The static highlight points upwards; compare its transformed direction.
    return Offset(-matrix.storage[4], -matrix.storage[5]);
  }

  testWidgets('one discrete step at 500ms with no intermediate frames', (
    tester,
  ) async {
    await tester.pumpWidget(app(const DwoStepSpinner(size: 24)));
    await flush(tester);
    final start = position(tester);
    await tester.pump(const Duration(milliseconds: 499));
    expect(position(tester), start);
    expect(binding.hasScheduledFrame, isFalse);
    await tester.pump(const Duration(milliseconds: 1));
    expect(position(tester), isNot(start));
    expect(binding.hasScheduledFrame, isFalse);
    await tester.pump(const Duration(milliseconds: 500 * 7));
    expect((position(tester) - start).distance, lessThan(.0001));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('starts without clicks, messages or forced visibility updates', (
    tester,
  ) async {
    await tester.pumpWidget(app(const DwoStepSpinner(size: 20)));
    final before = position(tester);
    for (var step = 0; step < 4; step++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(position(tester), isNot(before));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('all sizes advance by 45 degrees and complete a 4000ms turn', (
    tester,
  ) async {
    const sizes = [10.0, 12.0, 16.0, 20.0, 24.0];
    await tester.pumpWidget(
      app(
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final size in sizes)
              DwoStepSpinner(key: ValueKey(size), size: size),
          ],
        ),
      ),
    );
    await flush(tester);
    await tester.pump(const Duration(milliseconds: 500));
    for (final size in sizes) {
      final value = position(tester, find.byKey(ValueKey(size)));
      expect(value.dx, closeTo(.70710678, .00001));
      expect(value.dy, closeTo(-.70710678, .00001));
    }
    await tester.pump(const Duration(milliseconds: 500 * 7));
    for (final size in sizes) {
      final value = position(tester, find.byKey(ValueKey(size)));
      expect(value.dx, closeTo(0, .00001));
      expect(value.dy, closeTo(-1, .00001));
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('minimum supported size is 10px', () {
    expect(() => DwoStepSpinner(size: 8), throwsAssertionError);
    expect(const DwoStepSpinner(size: 10).size, 10);
  });

  testWidgets('all eight muted strokes and the accent share length and width', (
    tester,
  ) async {
    for (final size in [10.0, 12.0, 16.0, 20.0, 24.0]) {
      const accent = Colors.blue;
      await tester.pumpWidget(app(DwoStepSpinner(size: size, color: accent)));
      await flush(tester);
      final painters = tester
          .widgetList<CustomPaint>(
            find.descendant(
              of: find.byType(DwoStepSpinner),
              matching: find.byType(CustomPaint),
            ),
          )
          .map((widget) => widget.painter!)
          .toList();
      final fixed = _LineCanvas();
      final active = _LineCanvas();
      painters[0].paint(fixed, Size.square(size));
      painters[1].paint(active, Size.square(size));
      expect(fixed.lines, hasLength(8));
      expect(active.lines, hasLength(1));
      final current = active.lines.single;
      expect(current.width, closeTo(size * .06, .00001));
      expect(
        (current.end - current.start).distance,
        closeTo(size * .18, .00001),
      );
      expect(
        (current.start - Offset(size / 2, size / 2)).distance,
        closeTo(size * .23, .00001),
      );
      expect(
        (current.end - Offset(size / 2, size / 2)).distance,
        closeTo(size * .41, .00001),
      );
      for (final line in fixed.lines) {
        expect(line.width, current.width);
        expect(
          (line.end - line.start).distance,
          closeTo((current.end - current.start).distance, .00001),
        );
        expect(line.cap, current.cap);
        expect(line.color, fixed.lines.first.color);
        expect(line.color, isNot(accent));
      }
      expect(
        (fixed.lines.first.start - current.start).distance,
        lessThan(.00001),
      );
      expect((fixed.lines.first.end - current.end).distance, lessThan(.00001));
      expect(current.color.toARGB32(), accent.toARGB32());
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('fixed strokes and highlight picture are reused at every size', (
    tester,
  ) async {
    for (final size in [10.0, 12.0, 16.0, 20.0, 24.0]) {
      await tester.pumpWidget(app(DwoStepSpinner(size: size)));
      await flush(tester);
      final strokes = find
          .descendant(
            of: find.byType(DwoStepSpinner),
            matching: find.byType(CustomPaint),
          )
          .first;
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find
            .ancestor(of: strokes, matching: find.byType(RepaintBoundary))
            .first,
      );
      final layer = boundary.debugLayer;
      final paints = boundary.debugSymmetricPaintCount;
      final builder = find.descendant(
        of: find.byType(DwoStepSpinner),
        matching: find.byWidgetPredicate(
          (w) => w is ValueListenableBuilder<int>,
        ),
      );
      final graphic = tester.widget<ValueListenableBuilder<int>>(builder).child;
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(boundary.debugLayer, same(layer));
      expect(boundary.debugSymmetricPaintCount, paints);
      expect(
        tester.widget<ValueListenableBuilder<int>>(builder).child,
        same(graphic),
      );
      expect(tester.widget<Transform>(transform()).filterQuality, isNull);
      for (final type in [
        BackdropFilter,
        ShaderMask,
        Opacity,
        AnimatedPositioned,
        AnimatedBuilder,
      ]) {
        expect(
          find.descendant(
            of: find.byType(DwoStepSpinner),
            matching: find.byType(type),
          ),
          findsNothing,
        );
      }
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('startup does not wait for a focus or resumed notification', (
    tester,
  ) async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpWidget(app(const DwoStepSpinner(size: 24)));
    var before = position(tester);
    for (var step = 0; step < 12; step++) {
      await tester.pump(const Duration(milliseconds: 500));
      final after = position(tester);
      expect(after, isNot(before));
      before = after;
      expect(binding.hasScheduledFrame, isFalse);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('native focus events do not gate the independent clock', (
    tester,
  ) async {
    await tester.pumpWidget(app(const DwoStepSpinner(size: 16)));
    await flush(tester);
    void focus(ui.ViewFocusState state) => binding.handleViewFocusChanged(
      ui.ViewFocusEvent(
        viewId: tester.view.viewId,
        state: state,
        direction: ui.ViewFocusDirection.undefined,
      ),
    );
    focus(ui.ViewFocusState.unfocused);
    final before = position(tester);
    await tester.pump(const Duration(milliseconds: 1000));
    expect(position(tester), isNot(before));
    final unfocused = position(tester);
    focus(ui.ViewFocusState.focused);
    await tester.pump(const Duration(milliseconds: 500));
    expect(position(tester), isNot(unfocused));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('explicit TickerMode pauses; Offstage does not run detection', (
    tester,
  ) async {
    const spinner = DwoStepSpinner(size: 16);
    await tester.pumpWidget(app(spinner));
    await flush(tester);
    await tester.pumpWidget(app(spinner, tickers: false));
    final before = position(tester);
    await tester.pump(const Duration(milliseconds: 1000));
    expect(position(tester), before);
    await tester.pumpWidget(app(spinner));
    await flush(tester);
    await tester.pump(const Duration(milliseconds: 500));
    expect(position(tester), isNot(before));
    await tester.pumpWidget(app(const Offstage(child: spinner)));
    await flush(tester);
    final hidden = position(
      tester,
      find.byType(DwoStepSpinner, skipOffstage: false),
    );
    await tester.pump(const Duration(milliseconds: 1000));
    expect(
      position(tester, find.byType(DwoStepSpinner, skipOffstage: false)),
      isNot(hidden),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('mounted list items tick without viewport detection', (
    tester,
  ) async {
    final scroll = ScrollController();
    const first = ValueKey('first');
    const last = ValueKey('last');
    await tester.pumpWidget(
      app(
        SizedBox(
          height: 80,
          child: SingleChildScrollView(
            controller: scroll,
            child: const Column(
              children: [
                DwoStepSpinner(key: first),
                SizedBox(height: 1000),
                DwoStepSpinner(key: last),
              ],
            ),
          ),
        ),
      ),
    );
    await flush(tester);
    final a = position(tester, find.byKey(first));
    final b = position(tester, find.byKey(last));
    await tester.pump(const Duration(milliseconds: 500));
    expect(position(tester, find.byKey(first)), isNot(a));
    expect(position(tester, find.byKey(last)), isNot(b));
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await flush(tester);
    final stopped = position(tester, find.byKey(first));
    await tester.pump(const Duration(milliseconds: 500));
    expect(position(tester, find.byKey(first)), isNot(stopped));
    expect(position(tester, find.byKey(last)), isNot(b));
    await tester.pumpWidget(const SizedBox.shrink());
    scroll.dispose();
  });

  testWidgets('64 visible spinners advance together and dispose their timer', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        Wrap(
          children: List.generate(64, (_) => const DwoStepSpinner(size: 24)),
        ),
      ),
    );
    await flush(tester);
    final all = find.byType(DwoStepSpinner);
    final before = position(tester, all.first);
    await tester.pump(const Duration(milliseconds: 500));
    final after = position(tester, all.first);
    expect(after, isNot(before));
    for (var i = 0; i < 64; i++) {
      expect(position(tester, all.at(i)), after);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 500));
    expect(binding.hasScheduledFrame, isFalse);
  });
}
