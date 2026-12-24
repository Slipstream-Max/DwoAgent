import 'package:dwo_desktop/protocol/acp/chunk_list.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('appended text pages share history and preserve exact text', () {
    final empty = AcpTextDocument.empty;
    var document = empty;
    final expected = StringBuffer();
    for (var i = 0; i < 500; i++) {
      final delta = 'thought-$i ${'x' * 43}\n';
      expected.write(delta);
      document = document.append(delta);
    }

    final pages = [
      for (var i = 0; i < document.pageCount; i++) document.pageAt(i),
    ];
    expect(pages.join(), expected.toString());
    expect(
      pages.every((page) => page.length <= AcpTextDocument.pageSize),
      isTrue,
    );
    expect(empty.pageCount, 0);
    expect(empty.length, 0);
    expect(document.length, expected.length);
  });

  test('page boundaries keep surrogate pairs and heading markers intact', () {
    var document = AcpTextDocument.empty;
    document = document.append('a' * 511);
    document = document.append('😀');
    document = document.append('**first**');
    document = document.append('**second**');

    final pages = [
      for (var i = 0; i < document.pageCount; i++) document.pageAt(i),
    ];
    expect(pages.join(), '${'a' * 511}😀**first****second**');
    expect(document.hasHeadingJoin, isTrue);
    for (final page in pages) {
      if (page.isEmpty) continue;
      expect(page.codeUnitAt(0), isNot(inInclusiveRange(0xdc00, 0xdfff)));
      expect(
        page.codeUnitAt(page.length - 1),
        isNot(inInclusiveRange(0xd800, 0xdbff)),
      );
    }
  });

  test('a fenced code block stays on one page for per-page Markdown', () {
    final code = List.generate(30, (i) => 'final line$i = $i;').join('\n');
    final text = 'intro\n\n```dart\n$code\n```\n\noutro';
    final document = AcpTextDocument.fromText(text);
    final pages = [
      for (var i = 0; i < document.pageCount; i++) document.pageAt(i),
    ];

    expect(pages.join(), text);
    expect(pages, hasLength(2));
    expect(pages.first, startsWith('intro\n\n```dart\n'));
    expect(pages.first.trimRight(), endsWith('```'));
    expect(pages.first.length, greaterThan(AcpTextDocument.pageSize));
    expect(pages.last.trim(), 'outro');
  });

  test('a streaming fence waits for its closing line before paging', () {
    var document = AcpTextDocument.empty.append('```dart\n');
    for (var i = 0; i < 40; i++) {
      document = document.append('final line$i = $i;\n');
    }
    // The page target is already crossed, but splitting here would turn the
    // remainder into code without an opening fence.
    expect(document.pageCount, 1);
    expect(document.pageAt(0), startsWith('```dart\n'));

    document = document.append('```\n\noutro');
    final pages = [
      for (var i = 0; i < document.pageCount; i++) document.pageAt(i),
    ];
    expect(pages, hasLength(2));
    expect(pages.first, startsWith('```dart\n'));
    expect(pages.first.trimRight(), endsWith('```'));
    expect(pages.last.trim(), 'outro');
  });
}
