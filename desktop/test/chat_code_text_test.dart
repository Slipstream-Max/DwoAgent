import 'package:dwo_desktop/design/tokens/dwo_colors.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_search.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/chat_code_text.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart' show harness;

TextStyle? _style(InlineSpan span, String token) {
  final offset = span.toPlainText().indexOf(token);
  expect(offset, isNonNegative, reason: token);
  return span.getSpanForPosition(TextPosition(offset: offset))?.style;
}

InlineSpan _rendered(WidgetTester tester, String code) =>
    tester.widget<Text>(find.text(code)).textSpan!;

void main() {
  setUpAll(loadDwoFonts);

  test('workspace PowerShell commands and file diffs keep syntax and source intact', () {
    const command = r"$p='lib/app.dart'; $s=Get-Content $p";
    const code = "final title = 'hello';";
    for (final colors in [DwoColors.light, DwoColors.dark]) {
      final cmd = chatCodeSpan(command, 'shell', colors);
      expect(cmd.toPlainText(), command);
      expect(_style(cmd, r'$p')?.color, colors.codeVariable);
      expect(_style(cmd, 'lib/app.dart')?.color, colors.codeString);
      final diff = chatCodeSpan(
        code,
        chatCodeLanguageForPath('src/app.dart'),
        colors,
      );
      expect(diff.toPlainText(), code);
      expect(_style(diff, 'final')?.color, colors.codeKeyword);
      expect(_style(diff, 'hello')?.color, colors.codeString);
      expect(chatCodeLanguageForPath(r'C:\src\ui.TSX'), 'typescript');
      expect(chatCodeLanguageForPath('src/shell.ps1'), 'powershell');
    }
  });

  test('shell commands color executables, switches, pipes and quoted text', () {
    const colors = DwoColors.light;
    const code = 'git log --oneline | rg "foo --bar" # 中文\ncargo test -p dwo';
    for (final language in ['shell', 'sh', 'bash', 'zsh']) {
      final span = chatCodeSpan(code, language, colors);
      expect(span.toPlainText(), code);
      for (final exe in ['git', 'rg', 'cargo']) {
        expect(_style(span, exe)?.color, colors.codeFunction);
      }
      expect(_style(span, '--oneline')?.color, colors.codeVariable);
      expect(_style(span, '|')?.color, colors.codeKeyword);
      expect(_style(span, '--bar')?.color, colors.codeString);
      expect(_style(span, '中文')?.color, colors.textSecondary);
    }
  });

  test('PowerShell variables and cmdlets work in terminals and fences', () {
    const code = r'Get-ChildItem -Path "$env:HOME" | Select-Object -First 3';
    const colors = DwoColors.dark;
    for (final language in ['shell', 'PowerShell', 'pwsh', 'ps1']) {
      final span = chatCodeSpan(code, language, colors);
      expect(span.toPlainText(), code);
      expect(_style(span, 'Get-ChildItem')?.color, colors.codeFunction);
      expect(_style(span, r'$env:HOME')?.color, colors.codeVariable);
      expect(_style(span, '-First')?.color, isNotNull);
    }
  });

  test(
    'language aliases preserve source and unknown or large blocks stay plain',
    () {
      for (final (language, code, token) in [
        ('JS', 'const x = "👋";', 'const'),
        ('tsx', 'const x = <span />;', 'span'),
        ('rs', 'let x = 42;', 'let'),
        ('py', 'print("hello")', 'print'),
        ('svg', '<svg width="50" />', 'width'),
        ('json', '{"result":true}', 'result'),
        ('cmd', 'echo %USERPROFILE%', '%USERPROFILE%'),
      ]) {
        final span = chatCodeSpan(code, language, DwoColors.dark);
        expect(span.toPlainText(), code);
        expect(_style(span, token)?.color, isNotNull, reason: language);
      }
      for (final (language, code) in [
        ('', r'C:\temp\new project'),
        ('unrecognized', 'final x = 1;'),
        ('dart', 'final x = 1;\n' * 2000),
      ]) {
        final span = chatCodeSpan(code, language, DwoColors.dark);
        expect(span.text, code);
        expect(span.children, isNull);
      }
    },
  );

  testWidgets(
    'search spans across tokens without losing syntax or caret on theme switch',
    (tester) async {
      const code = 'final value = 42; // 保留原文';
      const data = '```dart\n$code\n```';
      final snapshot = buildChatSearchSnapshot(
        open: true,
        query: const ChatSearchQuery(text: 'value = 42'),
        conversation: const [
          ShellChatTurn(id: 't1', blocks: [ShellChatParagraph(data)]),
        ],
        extractMarkdownSegments: extractChatMarkdownSearchSegments,
      );
      final key = GlobalKey();
      final caret = ChatSearchActiveCaret();
      for (final colors in [DwoColors.light, DwoColors.dark]) {
        await tester.pumpWidget(
          harness(
            ChatSearchScope(
              snapshot: snapshot,
              activeAnchorKey: key,
              activeCaret: caret,
              child: ChatMarkdown(
                data: data,
                searchTargetId: ChatSearchTargetIds.paragraph('t1', 0),
              ),
            ),
            brightness: colors.brightness,
          ),
        );
        await tester.pumpAndSettle();
        final span = _rendered(tester, code);
        expect(_style(span, 'final')?.color, colors.codeKeyword);
        expect(_style(span, '42')?.color, colors.codeLiteral);
        expect(
          _style(span, 'value')?.backgroundColor,
          colors.chatSearchActiveMatch,
        );
        expect(
          _style(span, '42')?.backgroundColor,
          colors.chatSearchActiveMatch,
        );
        expect(_style(span, '//')?.backgroundColor, isNull);
        expect(key.currentContext, isNotNull);
        expect(caret.charOffset, code.indexOf('value'));
        expect(caret.plainLength, code.length);
      }
    },
  );

  testWidgets(
    'terminal summary and output stay plain while the expanded command is colored',
    (tester) async {
      const command = 'git status --short';
      await tester.pumpWidget(
        harness(
          const ChatBody(
            conversation: [
              ShellChatTurn(
                blocks: [
                  ShellChatToolGroup([
                    ShellChatRun(
                      summary: '查看改动',
                      command: command,
                      output: [ShellChatOutputLine('output --short')],
                    ),
                  ]),
                ],
              ),
            ],
          ),
        ),
      );
      expect(_style(_rendered(tester, '查看改动'), '查看')?.color, isNull);
      await tester.tap(find.text('查看改动'));
      await tester.pumpAndSettle();
      final span = _rendered(tester, command);
      expect(_style(span, 'git')?.color, DwoColors.dark.codeFunction);
      expect(_style(span, '--short')?.color, DwoColors.dark.codeVariable);
      expect(tester.widget<Text>(find.text('output --short')).textSpan, isNull);
    },
  );

  testWidgets(
    'a growing fence shows the tail immediately and colors it after a pause',
    (tester) async {
      final prefix = 'final first = 1; // ${'x' * 1024}';
      final code = '$prefix\nfinal next = 42;';
      Future<void> show(String text) => tester.pumpWidget(
        harness(ChatMarkdown(data: '```dart\n$text', streaming: true)),
      );
      await show(prefix);
      await show(code);
      expect(
        _style(_rendered(tester, code), 'final')?.color,
        DwoColors.dark.codeKeyword,
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(
        _style(_rendered(tester, code), '42')?.color,
        DwoColors.dark.codeLiteral,
      );
    },
  );
}
