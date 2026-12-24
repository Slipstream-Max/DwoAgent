import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:re_highlight/re_highlight.dart';

import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_colors.dart';
import '../state/chat_search.dart';
import 'chat_code_grammar.dart';

class ChatCodeSearch {
  const ChatCodeSearch({
    required this.matcher,
    required this.startMatchIndex,
    required this.activeLocalIndex,
    required this.activeAnchorKey,
    required this.activeCaret,
  });

  final RegExp matcher;
  final int startMatchIndex;
  final int? activeLocalIndex;
  final GlobalKey activeAnchorKey;
  final ChatSearchActiveCaret activeCaret;
}

/// A completed fence can reuse its colors when the lazy row is recreated.
/// It never owns a widget, context, selection, or search highlight.
class ChatCodeSyntax {
  (String, String, DwoColors, TextSpan)? _entry;

  TextSpan resolve(String code, String language, DwoColors colors) {
    final entry = _entry;
    if (entry != null &&
        entry.$1 == code &&
        entry.$2 == language &&
        entry.$3 == colors) {
      return entry.$4;
    }
    final span = chatCodeSpan(code, language, colors);
    _entry = (code, language, colors, span);
    return span;
  }
}

/// One selectable paragraph. Keep live output local to the mounted block.
class ChatCodeText extends StatefulWidget {
  const ChatCodeText(
    this.code, {
    super.key,
    required this.language,
    required this.style,
    this.syntax,
    this.search,
    this.maxLines,
    this.overflow,
  });

  final String code;
  final String language;
  final TextStyle style;
  final ChatCodeSyntax? syntax;
  final ChatCodeSearch? search;
  final int? maxLines;
  final TextOverflow? overflow;

  @override
  State<ChatCodeText> createState() => _ChatCodeTextState();
}

class _ChatCodeTextState extends State<ChatCodeText> {
  TextSpan? _syntax;
  int _parsedLength = 0;
  Timer? _settle;

  @override
  void dispose() {
    _settle?.cancel();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syntax = null;
  }

  @override
  void didUpdateWidget(ChatCodeText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.code == oldWidget.code &&
        widget.language == oldWidget.language) {
      return;
    }
    _settle?.cancel();
    // Show streamed text immediately. For longer fences, retain the colored
    // prefix and parse the whole block only after a pause in the stream.
    if (widget.language == oldWidget.language &&
        widget.language.isNotEmpty &&
        widget.code.length > 1024 &&
        widget.code.length <= _maxCodeLength &&
        widget.code.startsWith(oldWidget.code)) {
      _settle = Timer(const Duration(milliseconds: 150), () {
        setState(() => _syntax = null);
      });
    } else {
      _syntax = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.dwo;
    if (_syntax == null) {
      _syntax =
          widget.syntax?.resolve(widget.code, widget.language, colors) ??
          chatCodeSpan(widget.code, widget.language, colors);
      _parsedLength = widget.code.length;
    }
    var span = _syntax!;
    if (_parsedLength < widget.code.length) {
      span = TextSpan(
        children: [
          span,
          TextSpan(text: widget.code.substring(_parsedLength)),
        ],
      );
    }
    GlobalKey? anchor;
    if (widget.search case final search?) {
      final result = highlightInlineSpan(
        root: span,
        matcher: search.matcher,
        matchColor: colors.chatSearchMatch,
        activeMatchColor: colors.chatSearchActiveMatch,
        startMatchIndex: search.startMatchIndex,
        activeLocalIndex: search.activeLocalIndex,
      );
      span = result.span;
      if (result.activeCharOffset case final offset?) {
        search.activeCaret.set(offset, result.plainLength);
        anchor = search.activeAnchorKey;
      }
    }
    return Text.rich(
      span,
      key: anchor,
      style: widget.style,
      maxLines: widget.maxLines,
      overflow: widget.overflow,
    );
  }
}

const _maxCodeLength = 16 * 1024;

final _powerShell = RegExp(
  r'(?:^|[|&;])\s*(?:pwsh|powershell|[a-z]+-[a-z]+)\b|\$env:|\$\w+\s*=',
  multiLine: true,
  caseSensitive: false,
);

String chatCodeLanguageForPath(String path) {
  final file = path.split(RegExp(r'[/\\]')).last.toLowerCase();
  if (file == 'cmakelists.txt') return 'cmake';
  if (file.startsWith('dockerfile')) return 'dockerfile';
  return switch (file.split('.').last) {
    'ps1' || 'psm1' || 'psd1' => 'powershell',
    'cmd' || 'bat' => 'dos',
    'sh' => 'bash',
    'ts' || 'tsx' || 'mts' => 'typescript',
    'js' || 'jsx' || 'mjs' || 'cjs' => 'javascript',
    'html' || 'plist' || 'svg' => 'xml',
    'md' => 'markdown',
    final ext => ext,
  };
}

/// Only use an explicit grammar. Guessing across all languages on every
/// streaming update is expensive and often misclassifies paths and logs.
TextSpan chatCodeSpan(String code, String language, DwoColors colors) {
  final plain = TextSpan(text: code);
  if (language.isEmpty || code.isEmpty || code.length > _maxCodeLength) {
    return plain;
  }
  final name = switch (language.toLowerCase()) {
    'shell' || 'terminal' => _powerShell.hasMatch(code) ? 'powershell' : 'bash',
    'zsh' => 'bash',
    'batch' => 'dos',
    'jsonc' => 'json',
    final name => name,
  };
  try {
    final highlight = chatCodeGrammar(name);
    if (highlight == null) return plain;
    final result = highlight.highlight(code: code, language: name);
    if (result.errorRaised != null || result.illegal) return plain;
    final renderer = _CodeRenderer(colors);
    result.render(renderer);
    final span = TextSpan(children: renderer.spans);
    // Even a partial token tree must never change selection or search offsets.
    return span.toPlainText() == code ? span : plain;
  } catch (_) {
    // Unsupported grammar constructs and incomplete streamed input are text.
    return plain;
  }
}

/// Flatten nested scopes in one pass. Only set foreground colors so the
/// paragraph retains its font metrics and selection/search backgrounds.
class _CodeRenderer implements HighlightRenderer {
  _CodeRenderer(this.colors);

  final DwoColors colors;
  final spans = <TextSpan>[];
  final _stack = <Color?>[null];

  @override
  void openNode(DataNode node) {
    final scope = node.scope?.split('.').first;
    _stack.add(switch (scope) {
      'keyword' || 'operator' || 'meta' || 'doctag' => colors.codeKeyword,
      'title' || 'command' || 'built_in' || 'section' => colors.codeFunction,
      'string' || 'regexp' || 'quote' || 'addition' => colors.codeString,
      'number' || 'literal' || 'symbol' || 'bullet' => colors.codeLiteral,
      'type' || 'name' || 'tag' || 'selector-tag' => colors.codeType,
      'attr' ||
      'attribute' ||
      'property' ||
      'variable' ||
      'option' => colors.codeVariable,
      'comment' => colors.textSecondary,
      'deletion' => colors.danger,
      'subst' => null,
      _ => _stack.last,
    });
  }

  @override
  void closeNode(DataNode node) => _stack.removeLast();

  @override
  void addText(String text) {
    final color = _stack.last;
    spans.add(
      TextSpan(
        text: text,
        style: color == null ? null : TextStyle(color: color),
      ),
    );
  }
}
