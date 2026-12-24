import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';

const _section =
    '### Heading\n\n'
    'A paragraph with **bold** text and [an inline link](https://example.com).\n\n'
    '1. Start of a loose list.\n\n'
    '   A second paragraph in the same list item.\n\n'
    '2. The next item.\n\n'
    '> A quotation.\n>\n> Continued.\n\n'
    '| Name | Value |\n| :--- | ---: |\n| alpha | 42 |\n\n'
    '```dart\nfinal first = 1;\n\nfinal second = 2;\n```\n\n';

void main() {
  setUpAll(loadDwoFonts);

  Future<void> show(
    WidgetTester tester,
    String text, {
    bool streaming = true,
    Future<void> Function(Uri)? onOpenLink,
  }) async {
    await tester.pumpWidget(
      harness(
        Align(
          alignment: Alignment.topLeft,
          child: SingleChildScrollView(
            child: SizedBox(
              width: 640,
              child: ChatMarkdown(
                data: text,
                streaming: streaming,
                onOpenLink: onOpenLink,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  final bodies = find.byType(MarkdownBody, skipOffstage: false);

  testWidgets('reuses sealed Markdown and updates the tail', (tester) async {
    final prefix = _section * 9;
    await show(tester, '${prefix}Growing tail');
    final before = tester.widgetList<MarkdownBody>(bodies).toList();
    expect(before.length, greaterThan(2));
    expect(find.byType(SelectionArea), findsOneWidget);
    expect(before.map((body) => body.data).join(), '${prefix}Growing tail');

    await show(tester, '${prefix}Growing tail plus one token');
    final after = tester.widgetList<MarkdownBody>(bodies).toList();
    expect(after.length, before.length);
    for (var i = 0; i < before.length - 1; i++) {
      expect(after[i], same(before[i]));
    }
    expect(after.last.data, endsWith('Growing tail plus one token'));

    await show(tester, 'Replaced text');
    expect(tester.widget<MarkdownBody>(bodies).data, 'Replaced text');
  });

  testWidgets('chunked GFM keeps the same text and layout as one document', (
    tester,
  ) async {
    final text = (_section * 8).replaceAll('\n', '\r\n');
    List<(String, Offset, Size)> render() => [
      for (final element
          in find
              .descendant(
                of: find.byType(ChatMarkdown),
                matching: find.byType(RichText, skipOffstage: false),
              )
              .evaluate())
        if (element.renderObject case final RenderBox box)
          (
            (element.widget as RichText).text.toPlainText(),
            box.localToGlobal(Offset.zero),
            box.size,
          ),
    ];
    await show(tester, text, streaming: false);
    final original = render();
    await show(tester, text);
    expect(bodies, findsAtLeast(2));
    expect(render(), original);
    expect(tester.takeException(), isNull);
  });

  testWidgets('late reference definitions resolve links in the prefix', (
    tester,
  ) async {
    const label = 'reference link';
    var called = <Uri>[];
    Future<void> open(Uri uri) async => called.add(uri);
    final prefix = '[$label][target]\n\n${_section * 8}';
    await show(tester, prefix, onOpenLink: open);
    expect(bodies, findsAtLeast(2));

    final markdown = '$prefix\n[target]: https://example.com/final\n';
    await show(tester, markdown, onOpenLink: open);
    expect(tester.widget<MarkdownBody>(bodies).data, markdown);
    await tester.tap(find.text(label, findRichText: true));
    expect(called, [Uri.parse('https://example.com/final')]);
  });

  testWidgets('unfinished fences are never sealed across internal blanks', (
    tester,
  ) async {
    final prefix = _section * 8;
    final fence = '```\n${'code line\n\n' * 100}still in code';
    await show(tester, '$prefix$fence');
    final parts = tester.widgetList<MarkdownBody>(bodies).toList();
    expect(parts.length, greaterThan(1));
    expect(parts.last.data, endsWith(fence));
    expect(
      parts.take(parts.length - 1).any((b) => b.data.contains('code line')),
      isFalse,
    );
  });
}
