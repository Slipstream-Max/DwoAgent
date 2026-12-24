import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:dwo_desktop/features/shell/widget/chat_thought_viewport.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  String lines(int count) =>
      List.generate(count, (i) => '思考 $i：检查真实换行高度和展示窗口是否一致。').join('\n');

  testWidgets(
    'thought follows each burst immediately after layout without animation',
    (tester) async {
      final text = ValueNotifier(lines(2));
      addTearDown(text.dispose);
      await tester.pumpWidget(
        harness(
          Center(
            child: SizedBox(
              width: 420,
              child: ValueListenableBuilder(
                valueListenable: text,
                builder: (_, value, _) =>
                    ChatThoughtViewport(text: value, running: true),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      expect(position.maxScrollExtent, 0);
      text.value = lines(45);
      await tester.pump();
      expect(position.viewportDimension, DwoMetrics.shellChatThinkHeight);
      expect(
        position.maxScrollExtent,
        closeTo(
          tester.getSize(find.text(text.value)).height -
              position.viewportDimension,
          .1,
        ),
      );
      expect(position.extentAfter, closeTo(0, .1));
      for (var frame = 0; frame < 20; frame++) {
        text.value = lines(46 + frame * 3);
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          position.extentAfter,
          closeTo(0, .1),
          reason: 'Fast output must not build up a scrolling backlog',
        );
      }
      expect(
        tester.binding.transientCallbackCount,
        0,
        reason:
            'Following new thought content must not run an animation ticker',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('manual reading pauses motion until returning to the tail', (
    tester,
  ) async {
    final text = ValueNotifier(lines(25));
    addTearDown(text.dispose);
    await tester.pumpWidget(
      harness(
        Center(
          child: SizedBox(
            width: 420,
            child: ValueListenableBuilder(
              valueListenable: text,
              builder: (_, value, _) =>
                  ChatThoughtViewport(text: value, running: true),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    expect(position.extentAfter, closeTo(0, .1));
    final at = tester.getCenter(find.byKey(const ValueKey('chat-think-box')));
    await tester.sendEventToBinding(
      PointerScrollEvent(position: at, scrollDelta: const Offset(0, -100)),
    );
    await tester.pump();
    final reading = position.pixels;
    expect(position.extentAfter, greaterThan(0));
    text.value = lines(40);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(position.pixels, reading);
    await tester.sendEventToBinding(
      PointerScrollEvent(position: at, scrollDelta: const Offset(0, 100000)),
    );
    await tester.pump();
    expect(position.extentAfter, closeTo(0, .1));
    final tail = position.pixels;
    text.value = lines(45);
    await tester.pump();
    expect(position.pixels, greaterThan(tail));
    expect(position.extentAfter, closeTo(0, .1));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('finished thought starts at beginning and respects scaled text', (
    tester,
  ) async {
    await tester.pumpWidget(
      harness(
        Center(
          child: SizedBox(
            width: 300,
            child: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(2)),
              child: ChatThoughtViewport(text: lines(30), running: false),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    expect(position.pixels, 0);
    expect(position.viewportDimension, DwoMetrics.shellChatThinkHeight);
    expect(position.maxScrollExtent, greaterThan(1000));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'live thought builds its tail and builds older pages on scroll up',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(600, 500);
      addTearDown(tester.view.reset);
      final built = <int>{};
      const pageCount = 3000;

      await tester.pumpWidget(
        harness(
          Center(
            child: SizedBox(
              width: 420,
              child: ChatThoughtViewport(
                text: '',
                running: true,
                pageCount: () => pageCount,
                pageBuilder: (index) {
                  built.add(index);
                  return 'Page $index ${'thought words ' * 48}';
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(built.length, lessThan(30));
      expect(built.any((index) => index >= pageCount - 30), isTrue);
      expect(built.any((index) => index < pageCount ~/ 2), isFalse);

      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(
            find.byKey(const ValueKey('chat-think-box')),
          ),
          scrollDelta: const Offset(0, -1200),
        ),
      );
      await tester.pumpAndSettle();

      expect(position.pixels, greaterThan(0));
      expect(built.any((index) => index < pageCount - 5), isTrue);
      expect(built.length, lessThan(60));
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(
            find.byKey(const ValueKey('chat-think-box')),
          ),
          scrollDelta: const Offset(0, -100000),
        ),
      );
      await tester.pumpAndSettle();
      expect(built.any((index) => index < pageCount - 30), isTrue);
      expect(built.length, lessThan(100));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('new live pages do not pull the user away while reading above', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 500);
    addTearDown(tester.view.reset);
    final pages = ValueNotifier(100);
    addTearDown(pages.dispose);

    Finder thoughtBox() => find.byKey(const ValueKey('chat-think-box'));
    Finder visiblePageLabels() => find.byWidgetPredicate((widget) {
      if (widget is! ChatMarkdown || !widget.data.startsWith('Page ')) {
        return false;
      }
      final rect = tester.getRect(find.byWidget(widget));
      final viewport = tester.getRect(thoughtBox());
      return rect.overlaps(viewport);
    });

    await tester.pumpWidget(
      harness(
        Center(
          child: SizedBox(
            width: 420,
            child: ValueListenableBuilder(
              valueListenable: pages,
              builder: (_, count, _) => ChatThoughtViewport(
                text: '',
                running: true,
                pageCount: () => count,
                pageBuilder: (index) =>
                    'Page $index ${'reading content ' * 36}',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final boxPosition = tester.getCenter(thoughtBox());
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: boxPosition,
        scrollDelta: const Offset(0, -1200),
      ),
    );
    await tester.pumpAndSettle();
    final before = visiblePageLabels()
        .evaluate()
        .map((element) => (element.widget as ChatMarkdown).data)
        .toSet();
    expect(before, isNotEmpty);

    pages.value = 101;
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pumpAndSettle();
    final after = visiblePageLabels()
        .evaluate()
        .map((element) => (element.widget as ChatMarkdown).data)
        .toSet();

    expect(after, containsAll(before));
    expect(tester.takeException(), isNull);
  });

  testWidgets('growing live thought only builds pages near its tail', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 500);
    addTearDown(tester.view.reset);
    final pages = ValueNotifier(1);
    addTearDown(pages.dispose);
    final built = <int>{};
    await tester.pumpWidget(
      harness(
        Center(
          child: SizedBox(
            width: 420,
            child: ValueListenableBuilder(
              valueListenable: pages,
              builder: (_, count, _) => ChatThoughtViewport(
                text: '',
                running: true,
                pageCount: () => count,
                pageBuilder: (index) {
                  built.add(index);
                  return 'Page $index ${'thought words ' * 48}';
                },
              ),
            ),
          ),
        ),
      ),
    );
    var mostBuiltInFrame = 0;
    for (var count = 31; count <= 3001; count += 30) {
      built.clear();
      pages.value = count;
      await tester.pump();
      if (built.length > mostBuiltInFrame) mostBuiltInFrame = built.length;
    }
    await tester.pump();
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    expect(position.extentAfter, closeTo(0, .1));
    expect(built.contains(3000), isTrue);
    expect(mostBuiltInFrame, lessThan(80));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a short paged thought is only as tall as its text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 700);
    addTearDown(tester.view.reset);
    const body =
        'Preview files are tracked in the repo, so keeping a preview for the '
        'sticky header is consistent.\n'
        'But the generated images are four PNGs, which is fine.';

    await tester.pumpWidget(
      harness(
        Center(
          child: SizedBox(
            width: 420,
            child: ChatThoughtViewport(
              text: '',
              running: false,
              pageCount: () => 1,
              pageBuilder: (_) => body,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final box = tester.getSize(find.byKey(const ValueKey('chat-think-box')));
    final text = tester.getSize(find.text(body));
    expect(
      box.height,
      closeTo(text.height, .1),
      reason: 'Short work must not reserve the whole thought window',
    );
    expect(box.height, lessThan(DwoMetrics.shellChatThinkHeight));
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    expect(position.maxScrollExtent, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a paged thought grows to the window cap and keeps following', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 700);
    addTearDown(tester.view.reset);
    final pages = ValueNotifier(1);
    addTearDown(pages.dispose);

    await tester.pumpWidget(
      harness(
        Center(
          child: SizedBox(
            width: 420,
            child: ValueListenableBuilder(
              valueListenable: pages,
              builder: (_, count, _) => ChatThoughtViewport(
                text: '',
                running: true,
                pageCount: () => count,
                pageBuilder: (_) => '一行还在长的思考。',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    expect(
      tester.getSize(find.byKey(const ValueKey('chat-think-box'))).height,
      lessThan(DwoMetrics.shellChatThinkHeight),
    );

    pages.value = 40;
    await tester.pump();
    await tester.pump();
    expect(
      tester.getSize(find.byKey(const ValueKey('chat-think-box'))).height,
      DwoMetrics.shellChatThinkHeight,
    );
    expect(position.maxScrollExtent, greaterThan(0));
    expect(position.extentAfter, closeTo(0, .1));
    expect(tester.takeException(), isNull);
  });
}
