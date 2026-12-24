import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';

/// 最小脚手架：只搭 [ChatMarkdown] 需要的主题（设计 token 挂在 FTheme 上）。
Widget _chatHost(Widget child) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: dwoMaterialTheme(Brightness.dark),
  home: child,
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
          child: SizedBox(width: 640, child: ChatMarkdown(data: data)),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(r'行内公式 $…$ 由 flutter_math_fork 渲染', (tester) async {
    await pumpMarkdown(
      tester,
      r'当 $a \ne 0$ 时，判别式 $\Delta = b^2 - 4ac$ 决定根的个数。',
    );
    final rendered = tester.widgetList<Math>(find.byType(Math)).toList();
    expect(rendered, hasLength(2));
    for (final math in rendered) {
      expect(math.parseError, isNull);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(r'块级公式 $$…$$ 以 display 模式渲染', (tester) async {
    await pumpMarkdown(
      tester,
      '求根公式：\n\n\$\$\nx = \\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}\n\$\$\n\n完毕。',
    );
    final math = tester.widget<Math>(find.byType(Math));
    expect(math.mathStyle, MathStyle.display);
    expect(math.parseError, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(r'OpenAI 风格 \(…\) 行内公式', (tester) async {
    await pumpMarkdown(tester, r'公式 \(f(x) = x^2\) 渲染。');
    final math = tester.widget<Math>(find.byType(Math));
    expect(math.parseError, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(r'GFM 语法保持：表格可用、代码与货币里的 $ 不参与公式', (tester) async {
    const source =
        '| a | b |\n'
        '| --- | --- |\n'
        '| 1 | 2 |\n'
        '\n'
        '```dart\n'
        'final note = r"\$5";\n'
        '```\n'
        '\n'
        r'不是公式：$300 到 $400';
    await pumpMarkdown(tester, source);
    expect(find.byType(Table), findsOneWidget);
    expect(find.byType(Math), findsNothing);
    expect(find.textContaining('300', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(r'中文顿号/分号/括号与加粗后的行内公式不串行也不报错', (tester) async {
    const source = r'''
- 在每个线性层挂 forward hook，分块累加 $H_\ell = \sum X_{\ell}^\top X_{\ell}$（大小 $m\times m$）
- **为什么只留 $H$ 不留 $X$**：不管校准集有多少 token，$H$ 永远是 $m\times m$
- **输出**：长度为 $m$ 的向量 $t$；权重变成 $W_1 = D^{-1}W$（每行除以 $t_j$）
- **输入**：$W_1$、$H$、$D=\mathrm{diag}(t)$
- **输出**：旋转后的权重 $W'$、变换并加了正则的 Hessian $H_f$
- **为什么加 $\lambda$**：防止校准样本有限导致 $H'$ 病态
''';
    await pumpMarkdown(tester, source);

    final rendered = tester.widgetList<Math>(find.byType(Math)).toList();
    // 17 处行内公式应全部独立解析且零报错。
    expect(rendered, hasLength(17));
    for (final math in rendered) {
      expect(math.parseError, isNull);
    }
    expect(find.textContaining('Parser Error', findRichText: true), findsNothing);
    // 闭合加粗符号 `**` 必须正常生效，不能被公式吞掉导致裸露 `**`。
    expect(find.textContaining('**', findRichText: true), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(r'公式解析失败时回退为原文，不展示 Parser Error', (tester) async {
    await pumpMarkdown(
      tester,
      '行内坏公式 \$\\unknownmacro{x}\$ 和块级坏公式：\n\n\$\$\n\\badcommand{y}\n\$\$',
    );

    expect(find.textContaining('Parser Error', findRichText: true), findsNothing);
    expect(
      find.textContaining(r'$\unknownmacro{x}$', findRichText: true),
      findsOneWidget,
    );
    expect(
      find.textContaining(r'\badcommand{y}', findRichText: true),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(r'普通带空格的圆括号与方括号不被误当成公式', (tester) async {
    await pumpMarkdown(tester, '普通文本 ( hello world ) 与 [ foo bar ] 保持原文。');
    expect(find.byType(Math), findsNothing);
    expect(
      find.textContaining('( hello world )', findRichText: true),
      findsOneWidget,
    );
    expect(
      find.textContaining('[ foo bar ]', findRichText: true),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(r'公式内转义 \$ 与未闭合流式 $$ 块安全处理', (tester) async {
    await pumpMarkdown(
      tester,
      '成本 \$\\text{cost} = \\\$10\$。\n\n\$\$\nx + y',
    );
    final rendered = tester.widgetList<Math>(find.byType(Math)).toList();
    expect(rendered, hasLength(1));
    expect(rendered.single.parseError, isNull);
    // 未闭合的 `$$` 不应把后文吞成报错公式。
    expect(find.textContaining('Parser Error', findRichText: true), findsNothing);
    expect(find.textContaining('x + y', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
