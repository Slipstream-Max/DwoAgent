import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/widget/chat_copy_button.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';

Widget _chatHost(Widget child) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: dwoMaterialTheme(Brightness.light),
  home: Scaffold(body: child),
  builder: (context, child) => Material(type: MaterialType.transparency, child: child),
);

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  Future<void> pumpMarkdown(WidgetTester tester, String data) async {
    await tester.pumpWidget(
      _chatHost(
        Center(
          child: SizedBox(width: 760, child: ChatMarkdown(data: data)),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('无语言代码块不再空出标题行', (tester) async {
    const path =
        r'C:\Users\alice\AppData\Local\AIR Music Technology\EnginePrime\Logs\';
    await pumpMarkdown(tester, '日志目录：\n\n```\n$path\n```');

    final block = tester.getRect(
      find
          .ancestor(
            of: find.byType(ChatCopyButton),
            matching: find.byType(Container),
          )
          .last,
    );
    final code = tester.getRect(find.text(path));
    final copy = tester.getRect(find.byType(ChatCopyButton));

    // 第一行代码贴着上内边距（10），而不是被 28px 的空标题行推下去。
    expect(code.top - block.top, lessThan(16));
    // 复制按钮落在代码右侧，且和第一行大致同高。
    expect(copy.left, greaterThan(code.right));
    expect((copy.center.dy - code.center.dy).abs(), lessThanOrEqualTo(4));
  });

  testWidgets('带语言代码块仍显示语言标题行', (tester) async {
    await pumpMarkdown(tester, '```dart\nfinal x = 1;\n```');

    expect(find.text('dart'), findsOneWidget);
    final block = tester.getRect(
      find
          .ancestor(
            of: find.byType(ChatCopyButton),
            matching: find.byType(Container),
          )
          .last,
    );
    final label = tester.getRect(find.text('dart'));
    final code = tester.getRect(find.text('final x = 1;'));
    final copy = tester.getRect(find.byType(ChatCopyButton));

    expect(label.left, lessThan(copy.left));
    // 标题高度跟随字号，代码紧贴标题下方，不为 28px 的复制按钮加高标题行。
    expect(label.top - block.top, lessThan(16));
    expect(code.top - label.bottom, closeTo(2, 0.1));
    expect(code.top, lessThan(copy.bottom));
  });
}
