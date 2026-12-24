import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/chat_code_text.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:dwo_desktop/features/shell/widget/chat_scroll_anchor.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart' show harness;

const _sections = 10;

String _answer(int turn) => [
  for (var i = 0; i < _sections; i++)
    '### Section $turn.$i\n\n'
        'A **formatted** answer with `code` and a [link][ref].\n\n'
        '- first\n- second\n\n'
        '```dart\nfinal n = $i;\nprint(n);\n```\n\n',
  '[ref]: https://example.com/$turn',
].join();

Future<ChatScrollController> _mount(
  WidgetTester tester, {
  String? answer,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1000, 800);
  addTearDown(tester.view.reset);
  final turns = List.generate(
    24,
    (i) => ShellChatTurn(
      id: 'turn-$i',
      question: 'Question $i',
      blocks: [ShellChatParagraph(answer ?? _answer(i))],
    ),
  );
  await tester.pumpWidget(harness(ChatSurface(conversation: turns)));
  await tester.pumpAndSettle();
  return tester.widget<ChatBody>(find.byType(ChatBody)).controller!
      as ChatScrollController;
}

int _codeBlocks(ChatScrollTagState tag) => find
    .descendant(
      of: find.byWidget(tag.widget, skipOffstage: false),
      matching: find.byType(ChatCodeText, skipOffstage: false),
      skipOffstage: false,
    )
    .evaluate()
    .length;

Rect _bounds(WidgetTester tester, ChatScrollTagState tag) =>
    tester.getRect(find.byWidget(tag.widget, skipOffstage: false));

Future<void> _wheel(WidgetTester tester, double delta) async {
  await tester.sendEventToBinding(
    PointerScrollEvent(
      position: tester.getCenter(find.byType(ChatBody)),
      scrollDelta: Offset(0, delta),
    ),
  );
  await tester.pump(const Duration(milliseconds: 8));
}

Future<void> _document(
  WidgetTester tester,
  String data, {
  ChatMarkdownCache? cache,
  Brightness brightness = Brightness.light,
  double scale = 1,
  Future<void> Function(Uri)? onOpenLink,
}) async {
  await tester.pumpWidget(
    harness(
      MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: SingleChildScrollView(
          child: ChatMarkdown(
            data: data,
            historyCache: cache,
            onOpenLink: onOpenLink,
          ),
        ),
      ),
      brightness: brightness,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadDwoFonts);

  testWidgets(
    'cached documents keep the original layout and use current links',
    (tester) async {
      const data =
          '[reference][url]\n\n'
          '## Title\n\n**bold** and `inline`\n\n'
          '- a\n- b\n\n> quote\n\n'
          '| X | Y |\n| --- | --- |\n| cell | |\n\n'
          '```dart\nfinal a = 42;\n```\n\n'
          '[url]: https://example.com/target';
      final cache = ChatMarkdownCache();
      final calls = <Uri>[];
      final paragraphs = find.descendant(
        of: find.byType(ChatMarkdown),
        matching: find.byType(RichText, skipOffstage: false),
      );
      List<(String, Offset, Size)> layout() => [
        for (final element in paragraphs.evaluate())
          if (element.renderObject case final RenderBox box)
            (
              (element.widget as RichText).text.toPlainText(),
              box.localToGlobal(Offset.zero),
              box.size,
            ),
      ];
      for (final brightness in Brightness.values) {
        final scale = brightness == Brightness.dark ? 1.25 : 1.0;
        await _document(tester, data, brightness: brightness, scale: scale);
        final expected = layout();
        await _document(
          tester,
          data,
          cache: cache,
          brightness: brightness,
          scale: scale,
          onOpenLink: (_) async => fail('stale link handler'),
        );
        expect(layout(), expected);
        await _document(
          tester,
          data,
          cache: cache,
          brightness: brightness,
          scale: scale,
          onOpenLink: (uri) async => calls.add(uri),
        );
        expect(layout(), expected);
        await tester.tap(find.text('reference', findRichText: true));
      }
      expect(calls, List.filled(2, Uri.parse('https://example.com/target')));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('completed code reuses spans until theme change or eviction', (
    tester,
  ) async {
    const code = '```dart\nfinal value = 1;\n```';
    final cache = ChatMarkdownCache();
    InlineSpan syntax() => tester
        .widget<Text>(
          find.descendant(
            of: find.byType(ChatCodeText),
            matching: find.byType(Text),
          ),
        )
        .textSpan!;
    await _document(tester, code, cache: cache);
    final initial = syntax();
    await _document(tester, 'next', cache: cache);
    await _document(tester, code, cache: cache);
    expect(syntax(), same(initial));
    await _document(tester, code, cache: cache, brightness: Brightness.dark);
    final dark = syntax();
    expect(dark, isNot(same(initial)));
    expect(dark.toPlainText(), initial.toPlainText());
    for (var i = 0; i < 25; i++) {
      await _document(
        tester,
        'new reply $i',
        cache: cache,
        brightness: Brightness.dark,
      );
    }
    await _document(tester, code, cache: cache, brightness: Brightness.dark);
    expect(syntax(), isNot(same(dark)));
    expect(syntax().toPlainText(), initial.toPlainText());
  });

  testWidgets(
    'cached answers are prepared over frames without moving visible text',
    (tester) async {
      final controller = await _mount(tester);
      final view = tester.getRect(find.byType(ChatBody));
      final staged = <int>{};
      for (final delta in [-80.0, 80.0]) {
        for (var frame = 0; frame < 90; frame++) {
          final active = controller.tagMap.values.firstWhere(
            (tag) => _bounds(tester, tag).overlaps(view),
          );
          final top = _bounds(tester, active).top;
          await _wheel(tester, delta);
          expect(_bounds(tester, active).top, closeTo(top - delta, .1));
          for (final entry in controller.tagMap.entries) {
            final tag = entry.value;
            if (_codeBlocks(tag) < _sections) {
              staged.add(entry.key);
              expect(_bounds(tester, tag).overlaps(view), isFalse);
            }
          }
        }
      }
      expect(staged.length, greaterThanOrEqualTo(2));
      await tester.pumpAndSettle();
      expect(controller.position.extentAfter, closeTo(0, 1));
      for (final tag in controller.tagMap.values) {
        expect(_codeBlocks(tag), _sections);
      }
    },
  );

  testWidgets(
    'jumping into the cache finishes the answer in the landing frame',
    (tester) async {
      final controller = await _mount(tester);
      final view = tester.getRect(find.byType(ChatBody));
      for (var i = 0; i < 50; i++) {
        await _wheel(tester, -90);
        for (final entry in controller.tagMap.entries) {
          final tag = entry.value;
          if (_codeBlocks(tag) == _sections) continue;
          final index = entry.key;
          final top = _bounds(tester, tag).top;
          expect(top, lessThan(view.top));
          controller.jumpTo(controller.offset + top - view.top + 100);
          await tester.pump();
          final landed = controller.tagMap[index]!;
          expect(_bounds(tester, landed).overlaps(view), isTrue);
          expect(_codeBlocks(landed), _sections);
          await tester.pumpAndSettle();
          return;
        }
      }
      fail('Did not encounter an offscreen answer being prepared.');
    },
  );

  testWidgets('prepared blocks have the same text and positions as the tail', (
    tester,
  ) async {
    final controller = await _mount(tester, answer: _answer(0));
    List<(String, Offset, Size)> layout(ChatScrollTagState tag) {
      final markdown = find.descendant(
        of: find.byWidget(tag.widget, skipOffstage: false),
        matching: find.byType(ChatMarkdown, skipOffstage: false),
        skipOffstage: false,
      );
      final root = tester.renderObject<RenderBox>(markdown);
      final paragraphs = find.descendant(
        of: markdown,
        matching: find.byType(RichText, skipOffstage: false),
        skipOffstage: false,
      );
      return [
        for (final element in paragraphs.evaluate())
          if (element.renderObject case final RenderBox box)
            (
              (element.widget as RichText).text.toPlainText(),
              box.localToGlobal(Offset.zero, ancestor: root),
              box.size,
            ),
      ];
    }

    final expected = layout(controller.tagMap[23]!);
    expect(expected.length, greaterThan(_sections));
    for (var i = 0; i < 50; i++) {
      await _wheel(tester, -90);
      for (final tag in controller.tagMap.values) {
        if (_codeBlocks(tag) == _sections) continue;
        await tester.pumpAndSettle();
        expect(layout(tag), expected);
        return;
      }
    }
    fail('Did not encounter a partially prepared answer.');
  });

  testWidgets('fast scrolling and resize never reveal a partial plain answer', (
    tester,
  ) async {
    final answer = '一句普通文字，没有格式标记。' * 24;
    final controller = await _mount(tester, answer: answer);
    for (final delta in [-480.0, -1100.0, -1700.0, 800.0, -120.0, 1600.0]) {
      if (delta == 800) tester.view.physicalSize = const Size(730, 680);
      await _wheel(tester, delta);
      final view = tester.getRect(find.byType(ChatBody));
      var visible = 0;
      for (final tag in controller.tagMap.values) {
        if (!_bounds(tester, tag).overlaps(view)) continue;
        visible++;
        expect(
          find.descendant(
            of: find.byWidget(tag.widget, skipOffstage: false),
            matching: find.text(
              answer,
              findRichText: true,
              skipOffstage: false,
            ),
            skipOffstage: false,
          ),
          findsOneWidget,
        );
      }
      expect(visible, greaterThan(0));
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
