import 'package:markdown/markdown.dart' as md;

/// 块级公式语法：支持 `$$...$$`（单行或多行）与 `\[...\]`（单行或多行）。
///
/// 相比上游 `flutter_markdown_plus_latex`：
/// - 拒绝把单行孤立的 `$` 当作块级公式，避免未闭合时吞掉后文；
/// - 支持行首最多 3 个空格缩进以及单行 `$$...$$`；
/// - 流式输出里未闭合的多行块不作为公式吞噬，留给后续 Markdown 正常显示原文。
class ChatLatexBlockSyntax extends md.BlockSyntax {
  const ChatLatexBlockSyntax();

  static final _singleLineDollar = RegExp(r'^ {0,3}\$\$(.+?)\$\$[ \t]*$');
  static final _singleLineBracket = RegExp(r'^ {0,3}\\\[(.+?)\\\][ \t]*$');
  static final _openDollar = RegExp(r'^ {0,3}\$\$[ \t]*$');
  static final _openBracket = RegExp(r'^ {0,3}\\\[[ \t]*$');
  static final _closeBracket = RegExp(r'^ {0,3}\\\][ \t]*$');

  static final _trigger = RegExp(r'^ {0,3}(?:\$\$|\\\[)');

  @override
  RegExp get pattern => _trigger;

  @override
  bool canParse(md.BlockParser parser) {
    final line = parser.current.content;
    if (_singleLineDollar.hasMatch(line) || _singleLineBracket.hasMatch(line)) {
      return true;
    }
    final RegExp closing;
    if (_openDollar.hasMatch(line)) {
      closing = _openDollar;
    } else if (_openBracket.hasMatch(line)) {
      closing = _closeBracket;
    } else {
      return false;
    }
    return _hasClosingLine(parser, closing);
  }

  bool _hasClosingLine(md.BlockParser parser, RegExp closing) {
    for (var ahead = 1; ; ahead++) {
      final next = parser.peek(ahead);
      if (next == null) return false;
      if (closing.hasMatch(next.content)) return true;
    }
  }

  @override
  md.Node? parse(md.BlockParser parser) {
    final line = parser.current.content;
    final singleDollar = _singleLineDollar.firstMatch(line);
    if (singleDollar != null) {
      final tex = singleDollar[1]!.trim();
      parser.advance();
      return _displayNode(tex, raw: line.trim());
    }
    final singleBracket = _singleLineBracket.firstMatch(line);
    if (singleBracket != null) {
      final tex = singleBracket[1]!.trim();
      parser.advance();
      return _displayNode(tex, raw: line.trim());
    }

    final closing = _openDollar.hasMatch(line) ? _openDollar : _closeBracket;
    final rawLines = <String>[line];
    final bodyLines = <String>[];
    parser.advance();
    while (!parser.isDone) {
      final current = parser.current.content;
      rawLines.add(current);
      parser.advance();
      if (closing.hasMatch(current)) break;
      bodyLines.add(current);
    }
    return _displayNode(
      bodyLines.join('\n').trim(),
      raw: rawLines.join('\n').trim(),
    );
  }

  md.Element _displayNode(String tex, {required String raw}) {
    final element = md.Element.text('latex', tex);
    element.attributes['MathStyle'] = 'display';
    element.attributes['raw'] = raw;
    return element;
  }
}

/// 行内公式语法：支持 `$$...$$`、`$...$`、`\( ... \)`、`\[ ... \]`。
///
/// 替代上游 `flutter_markdown_plus_latex` 的 `LatexInlineSyntax`：
/// 1. 去掉了对闭合定界符后字符的窄白名单（原包只认空白和少数标点，导致中文顿号、
///    分号、括号或 Markdown `**` 后的 `$` 无法闭合，向后跨正文吞并到下一个 `$`，
///    把多个公式连同中间 `$` 塞进 KaTeX，触发 `Can't use function '$' in math mode`）；
/// 2. 公式体内禁止未转义的裸 `$`，即使某处未闭合也绝不会跨公式串联；
/// 3. 遵循 Pandoc / KaTeX 习惯收紧行内 `$...$`：开 `$` 后不跟空白、闭 `$` 前不跟空白、
///    闭 `$` 后不紧跟数字，避免 `$300 到 $400` 这类货币文本误触发；
/// 4. 不再把普通的 `( ... )` 或 `[ ... ]` 当作公式。
class ChatLatexInlineSyntax extends md.InlineSyntax {
  ChatLatexInlineSyntax() : super(_pattern);

  // 只匹配四种常见定界符：
  // - $$...$$（行内 display，内容不含未转义的 $）
  // - $...$（行内 text，不允许首尾空白，内容不含未转义的 $ 与换行，闭合后不接数字）
  // - \(...\)（行内 text，允许内容含转义，不含未闭合换行外的跨段）
  // - \[...\]（行内 display）
  static const _pattern =
      r'(?:'
      r'\$\$(?!\$)((?:\\.|[^\\$\n])+?)\$\$(?!\$)'
      r'|'
      r'\$(?![\s$])((?:\\.|[^\\$\n])+?)(?<![\s\\])\$(?![0-9$])'
      r'|'
      r'\\\(((?:\\.|[^\\\n])+?)\\\)'
      r'|'
      r'\\\[((?:\\.|[^\\\n])+?)\\\]'
      r')';

  @override
  bool tryMatch(md.InlineParser parser, [int? startMatchPos]) {
    final pos = startMatchPos ?? parser.pos;
    final char = parser.source.codeUnitAt(pos);
    // 快速过滤：只从 `$` (0x24) 或 `\` (0x5C) 开始尝试。
    if (char != 0x24 && char != 0x5C) return false;
    // 被反斜杠转义的 `\$` / `\\(` 不作为公式起点（连续偶数个反斜杠除外）。
    if (_isEscaped(parser.source, pos)) return false;
    // 避免从 `$$` 的第二个 `$` 起步把 `$$x$$` 拆成 `$` + `$x$`。
    if (char == 0x24 && pos > 0 && parser.source.codeUnitAt(pos - 1) == 0x24) {
      return false;
    }
    return super.tryMatch(parser, pos);
  }

  static bool _isEscaped(String source, int index) {
    var slashes = 0;
    for (var i = index - 1; i >= 0 && source.codeUnitAt(i) == 0x5C; i--) {
      slashes++;
    }
    return slashes.isOdd;
  }

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final raw = match.group(0)!;
    final String tex;
    final String mathStyle;
    if (match.group(1) != null) {
      tex = match.group(1)!.trim();
      mathStyle = 'display';
    } else if (match.group(2) != null) {
      tex = match.group(2)!;
      mathStyle = 'text';
    } else if (match.group(3) != null) {
      tex = match.group(3)!.trim();
      mathStyle = 'text';
    } else {
      tex = match.group(4)!.trim();
      mathStyle = 'display';
    }

    if (tex.isEmpty) {
      parser.addNode(md.Text(raw));
      return true;
    }

    final element = md.Element.text('latex', tex);
    element.attributes['MathStyle'] = mathStyle;
    element.attributes['raw'] = raw;
    parser.addNode(element);
    return true;
  }
}
