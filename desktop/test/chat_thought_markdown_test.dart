import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:dwo_desktop/features/shell/widget/chat_thought_viewport.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets('thought prose renders Markdown blocks instead of raw markers', (
    tester,
  ) async {
    const text =
        '# 计划\n\n'
        '**重点** 与 `行内代码`\n\n'
        '- 第一项\n'
        '- 第二项\n\n'
        '```dart\n'
        'final value = 1;\n'
        '```\n\n'
        '| Name | Value |\n'
        '| :--- | ---: |\n'
        '| alpha | 42 |';
    await tester.pumpWidget(
      harness(
        Center(
          child: SizedBox(
            width: 520,
            child: ChatThoughtViewport(text: text, running: false),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(MarkdownBody), findsOneWidget);
    expect(find.byType(SelectionArea), findsOneWidget);
    expect(find.textContaining('计划', findRichText: true), findsOneWidget);
    expect(find.textContaining('重点', findRichText: true), findsOneWidget);
    expect(find.textContaining('第一项', findRichText: true), findsOneWidget);
    // 围栏代码块走聊天自己的卡片，语言名和代码文本都能找到。
    expect(find.text('dart'), findsOneWidget);
    expect(find.text('final value = 1;'), findsOneWidget);
    // GFM 表格也是渲染结果，不是一行管道字符。
    expect(find.textContaining('alpha', findRichText: true), findsOneWidget);
    expect(find.textContaining('| Name |', findRichText: true), findsNothing);
    expect(find.textContaining('**', findRichText: true), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('paged thought pages render independently as Markdown', (
    tester,
  ) async {
    await tester.pumpWidget(
      harness(
        Center(
          child: SizedBox(
            width: 520,
            child: ChatThoughtViewport(
              text: '',
              running: false,
              pageCount: () => 2,
              pageBuilder: (index) =>
                  index == 0 ? '# 第一页\n\n**重点**' : '## 第二页\n\n- 条目一\n- 条目二',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ChatMarkdown), findsNWidgets(2));
    expect(find.byType(MarkdownBody), findsNWidgets(2));
    // 分页共用外层一个 SelectionArea，页面内不再各建一棵。
    expect(find.byType(SelectionArea), findsOneWidget);
    expect(find.textContaining('第一页', findRichText: true), findsOneWidget);
    expect(find.textContaining('第二页', findRichText: true), findsOneWidget);
    expect(find.textContaining('条目二', findRichText: true), findsOneWidget);
    expect(find.textContaining('**', findRichText: true), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a growing thought page keeps rendering the new Markdown tail', (
    tester,
  ) async {
    final thought = ValueNotifier('正在检查');
    addTearDown(thought.dispose);
    await tester.pumpWidget(
      harness(
        Center(
          child: SizedBox(
            width: 520,
            child: ValueListenableBuilder(
              valueListenable: thought,
              builder: (_, text, _) => ChatThoughtViewport(
                text: '',
                running: true,
                pageCount: () => 1,
                pageBuilder: (_) => text,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('正在检查', findRichText: true), findsOneWidget);

    thought.value = '正在检查\n\n**已经确认** `Markdown`';
    await tester.pumpAndSettle();
    expect(find.textContaining('已经确认', findRichText: true), findsOneWidget);
    expect(find.textContaining('Markdown', findRichText: true), findsOneWidget);
    expect(find.textContaining('**', findRichText: true), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
