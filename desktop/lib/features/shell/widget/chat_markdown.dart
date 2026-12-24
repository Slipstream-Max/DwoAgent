import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:forui_lucide/forui_lucide.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:url_launcher/url_launcher.dart';

import '../../../app_shell/toast.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';

import '../data/chat_file_opener.dart';
import '../data/chat_file_transfer.dart';
import '../data/chat_trajectory.dart' show chatLinkPath, isChatDeliverablePath;
import '../state/chat_search.dart';
import 'chat_code_text.dart';
import 'chat_copy_button.dart';
import 'chat_download.dart';
import 'chat_markdown_image.dart';
import 'chat_markdown_latex.dart';
import 'chat_markdown_mermaid.dart';
import 'chat_scroll_anchor.dart';
import 'chat_media_viewer.dart';

part 'chat_markdown_history.dart';

const _blockSyntaxes = <md.BlockSyntax>[
  ChatLatexBlockSyntax(),
  MermaidBlockSyntax(),
  _SvgBlockSyntax(),
  _SvgMarkupBlockSyntax(),
];

/// Extracts the exact ordered plain-text segments rendered by [ChatMarkdown]
/// (prose, headings, inline code, links, lists, tables, blockquotes, and fenced
/// code blocks; excluding LaTeX/Mermaid/SVG diagrams and images).
List<String> extractChatMarkdownSearchSegments(
  String data, {
  bool softLineBreak = false,
}) => extractMarkdownSearchSegments(
  data,
  blockSyntaxes: _blockSyntaxes,
  inlineSyntaxes: [ChatLatexInlineSyntax(), _SvgMarkupInlineSyntax()],
  softLineBreak: softLineBreak,
);

/// Shared Dwo typography for transcript prose (the answer body).
///
/// GFM（表格 / 删除线 / 任务列表）由 flutter_markdown_plus 解析；行内 / 块级
/// 公式（`$…$`、`$$…$$`、`\(…\)`、`\[…\]`）由 [ChatLatexBlockSyntax] /
/// [ChatLatexInlineSyntax] →
/// flutter_math_fork 渲染；```mermaid / ```svg 围栏换成对应的图表卡片。
/// 表格只跟随正文排版和边框色，单元格底色 / 斑马纹 / 圆角 / 内边距和换行
/// 策略都交给包默认的 GFM 实现。
class ChatMarkdown extends StatefulWidget {
  const ChatMarkdown({
    super.key,
    required this.data,
    this.onOpenLink,
    this.directory,
    this.streaming = false,
    this.historyCache,
    this.bodyStyle,
    this.selectable = true,
    this.softLineBreak = false,
    this.searchTargetId,
  });

  final String data;
  final bool streaming;
  final ChatMarkdownCache? historyCache;

  /// Base directory for local images in this session's Markdown.
  final String? directory;

  /// Typography for prose. The answer body uses the default;
  /// the thought viewport passes its smaller [DwoText.shellChatThink] style.
  final TextStyle? bodyStyle;

  /// Whether to own a [SelectionArea]. A caller that already wraps several
  /// Markdown documents (the paged thought viewport) turns this off so the
  /// selection can span page and block boundaries.
  final bool selectable;

  /// Whether a single newline inside a paragraph stays a visible line break.
  ///
  /// Answer prose follows CommonMark and treats it as a space; the thought
  /// stream keeps one source line per rendered line, like a reasoning log.
  final bool softLineBreak;

  /// Optional search target id inside [ChatSearchScope]. When null (e.g.
  /// thought viewports), this document is excluded from in-session search
  /// highlighting.
  final String? searchTargetId;

  /// Optional override for tests or for hosting links in-app.
  ///
  /// Defaults to opening the system browser.
  final Future<void> Function(Uri uri)? onOpenLink;

  @override
  State<ChatMarkdown> createState() => _ChatMarkdownState();
}

class _ChatMarkdownState extends State<ChatMarkdown> {
  static const _chunkSize = 512;
  static const _tailReserve = 192;
  // A late reference definition or closing display-math delimiter can change
  // earlier blocks. Keep the normal whole-document renderer in those cases.
  static final _wholeDocument = RegExp(r'\]:|\[\^|\$\$|\\\[');
  static final _hasMermaid = RegExp(
    r'(`{3}|~{3})\s*mermaid',
    caseSensitive: false,
  );
  static final _hasSvg = RegExp(r'(<|(`{3}|~{3})\s*)svg', caseSensitive: false);

  final _chunks = <String>[];
  final _renderedChunks = <Widget>[];
  int _stableLength = 0;
  int _nextScan = 0;
  Widget? _rendered;
  bool _highlighting = false;
  Object? _lastColors;
  double? _lastBlockSpacing;

  void _resetChunks() {
    _chunks.clear();
    _renderedChunks.clear();
    _stableLength = 0;
    _nextScan = 0;
  }

  void _advanceChunks() {
    final data = widget.data;
    if (_highlighting || !widget.streaming || _wholeDocument.hasMatch(data)) {
      if (_chunks.isNotEmpty) _resetChunks();
      return;
    }
    if (data.length < _nextScan ||
        data.length - _stableLength < _chunkSize + _tailReserve) {
      return;
    }
    _nextScan = data.length + _tailReserve;
    final tail = data.substring(_stableLength);
    var start = 0;
    for (final end in _topLevelBlankBoundaries(tail)) {
      if (tail.length - end < _tailReserve) break;
      if (end - start < _chunkSize) continue;
      final chunk = tail.substring(start, end);
      if (chunk.trim().isEmpty) continue;
      _chunks.add(chunk);
      start = end;
    }
    _stableLength += start;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final colors = context.dwo;
    final blockSpacing = MarkdownStyleSheet.fromTheme(Theme.of(context))
        .blockSpacing;
    if (_lastColors != colors || _lastBlockSpacing != blockSpacing) {
      _lastColors = colors;
      _lastBlockSpacing = blockSpacing;
      _rendered = null;
      _renderedChunks.clear();
    }
  }

  @override
  void didUpdateWidget(covariant ChatMarkdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.streaming != widget.streaming ||
        !widget.data.startsWith(oldWidget.data)) {
      _resetChunks();
    }
    if (oldWidget.directory != widget.directory ||
        oldWidget.onOpenLink != widget.onOpenLink ||
        oldWidget.bodyStyle != widget.bodyStyle ||
        oldWidget.selectable != widget.selectable ||
        oldWidget.softLineBreak != widget.softLineBreak ||
        oldWidget.searchTargetId != widget.searchTargetId) {
      _renderedChunks.clear();
    }
    if (oldWidget.data != widget.data ||
        oldWidget.historyCache != widget.historyCache ||
        oldWidget.streaming != widget.streaming ||
        oldWidget.directory != widget.directory ||
        oldWidget.onOpenLink != widget.onOpenLink ||
        oldWidget.bodyStyle != widget.bodyStyle ||
        oldWidget.selectable != widget.selectable ||
        oldWidget.softLineBreak != widget.softLineBreak ||
        oldWidget.searchTargetId != widget.searchTargetId) {
      _rendered = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final searchTargetId = widget.searchTargetId;
    final searchScope = searchTargetId == null
        ? null
        : ChatSearchScope.maybeOf(context);
    final shouldHighlight =
        searchTargetId != null &&
        searchScope != null &&
        searchScope.snapshot.isActive &&
        searchScope.snapshot.hasMatchesInTarget(searchTargetId);
    if (shouldHighlight != _highlighting) {
      _highlighting = shouldHighlight;
      _rendered = null;
      _resetChunks();
    }
    if (_rendered != null) return _rendered!;
    _advanceChunks();
    final colors = context.dwo;
    final requested = widget.bodyStyle ?? DwoText.shellChatBody;
    final body = requested.color == null
        ? requested.copyWith(color: colors.textPrimary)
        : requested;
    final baseSize = body.fontSize ?? DwoText.shellChatBody.fontSize!;
    final blockSpacing = MarkdownStyleSheet.fromTheme(Theme.of(context))
        .blockSpacing!;
    final styleSheet = MarkdownStyleSheet(
      blockSpacing: blockSpacing,
      p: body,
      h1: body.copyWith(fontSize: baseSize * 1.6, fontWeight: FontWeight.w600),
      h2: body.copyWith(
        fontSize: baseSize * 4 / 3,
        fontWeight: FontWeight.w600,
      ),
      h3: body.copyWith(
        fontSize: baseSize * 17 / 15,
        fontWeight: FontWeight.w600,
      ),
      h4: body.copyWith(fontWeight: FontWeight.w600),
      strong: body.copyWith(fontWeight: FontWeight.w700),
      em: body.copyWith(fontStyle: FontStyle.italic),
      a: body.copyWith(color: colors.accent),
      code: DwoText.shellChatCode.copyWith(
        color: colors.textPrimary,
        // 行内代码的底色必须留一点透明度：Flutter 在 RenderParagraph.paint
        // 里先画 SelectionArea 的高亮、再让 TextPainter 画文字（含
        // TextStyle.backgroundColor），不透明底色会把整块高亮盖掉——
        // 于是 `code` 选中时毫无反应。用带透明度的 rowFill：代码块照样
        // 有底色，选中时高亮又能从下面透上来。
        backgroundColor: colors.rowFill,
      ),
      blockquote: body.copyWith(color: colors.textSecondary),
      blockquoteDecoration: BoxDecoration(
        border: Border(left: BorderSide(color: colors.chatThinkBar, width: 2)),
      ),
      codeblockDecoration: BoxDecoration(
        color: colors.chatCodeSurface,
        borderRadius: BorderRadius.circular(8),
      ),
      codeblockPadding: const EdgeInsets.all(10),
      listBullet: body,
      tableBody: body,
      tableHead: body.copyWith(fontWeight: FontWeight.w600),
      tableBorder: TableBorder.all(color: colors.borderSoft),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.borderSoft)),
      ),
    );
    final inlineSyntaxes = <md.InlineSyntax>[
      ChatLatexInlineSyntax(),
      _SvgMarkupInlineSyntax(),
    ];
    Widget renderBody(String data, int index) {
      final cache = widget.streaming || _highlighting
          ? null
          : widget.historyCache;
      // flutter_markdown_plus 1.0.12 appends custom block tags to a shared
      // list on each parse. Don't register diagram blocks for ordinary prose.
      final builders = <String, MarkdownElementBuilder>{
        'latex': _LatexBuilder(style: body),
        if (_hasMermaid.hasMatch(data)) 'mermaid': MermaidElementBuilder(),
        if (_hasSvg.hasMatch(data)) ...{
          'svg': _SvgFenceBuilder(),
          'svg-markup': _SvgMarkupBuilder(block: true),
          'svg-markup-inline': _SvgMarkupBuilder(block: false),
        },
        'img': _ImageBuilder(directory: widget.directory),
        'pre': _FenceBuilder(cache),
      };
      if (_highlighting && searchTargetId != null) {
        return _HighlightMarkdownBody(
          data: data,
          key: ValueKey((widget.directory, index, 'search')),
          searchTargetId: searchTargetId,
          fitContent: false,
          softLineBreak: widget.softLineBreak,
          blockSyntaxes: _blockSyntaxes,
          inlineSyntaxes: inlineSyntaxes,
          builders: builders,
          onTapLink: (text, href, title) => unawaited(_openLink(context, href)),
          styleSheet: styleSheet,
        );
      }
      final markdown = MarkdownBody(
        data: data,
        key: ValueKey((widget.directory, index)),
        fitContent: false,
        softLineBreak: widget.softLineBreak,
        blockSyntaxes: _blockSyntaxes,
        inlineSyntaxes: inlineSyntaxes,
        builders: builders,
        onTapLink: (text, href, title) => unawaited(_openLink(context, href)),
        // 表格只跟随正文排版与聊天色板；表头底色、斑马纹、圆角、单元格
        // 内边距和换行策略都交给 flutter_markdown_plus 的 GFM 默认实现。
        styleSheet: styleSheet,
      );
      return cache == null
          ? markdown
          : _HistoryMarkdownBody(
              key: markdown.key,
              body: markdown,
              cache: cache,
            );
    }

    for (var i = _renderedChunks.length; i < _chunks.length; i++) {
      _renderedChunks.add(renderBody(_chunks[i], i));
    }
    final tail = renderBody(
      widget.data.substring(_stableLength),
      _chunks.length,
    );
    final content = _renderedChunks.isEmpty
        ? tail
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final chunk in _renderedChunks) ...[
                chunk,
                SizedBox(height: blockSpacing),
              ],
              tail,
            ],
          );
    return _rendered = widget.selectable
        ? SelectionArea(
            contextMenuBuilder: dwoSelectableContextMenu,
            child: content,
          )
        : content;
  }

  Future<void> _openLink(BuildContext context, String? href) async {
    try {
      final raw = href?.trim() ?? '';
      if (raw.isEmpty || raw.startsWith('#')) return;
      if (widget.onOpenLink == null && raw.startsWith('data:')) {
        await saveChatContent(context, source: raw);
        return;
      }
      final uri = _linkUri(raw);
      final opener = widget.onOpenLink;
      if (opener != null && uri != null) {
        await opener(uri);
        return;
      }
      // A bare report.pdf can look like a domain. For host file links
      // resolve against the originating session, not this machine's path.
      final fileLink = uri?.scheme == 'file' || isChatDeliverablePath(raw);
      if (fileLink && opener == null) {
        final host = ProviderScope.containerOf(
          context,
          listen: false,
        ).read(daemonConnectionProvider);
        if (host == null) {
          showDwoToast(context, context.tr('请先连接电脑'), isError: true);
          return;
        }
        if (!host.profile.isLocal) {
          final file = chatLinkPath(raw);
          await saveChatContent(
            context,
            source: file,
            remote: remoteChatFile(context, file),
          );
          return;
        }
      }
      if (uri == null) return;
      final launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched && context.mounted) _showOpenFailed(context);
    } catch (error) {
      debugPrint('Could not open message link: ${error.runtimeType}');
      if (context.mounted) _showOpenFailed(context);
    }
  }

  Uri? _linkUri(String? href) {
    final value = href?.trim();
    if (value == null || value.isEmpty || value.startsWith('#')) return null;
    if (value.startsWith('//')) return Uri.tryParse('https:$value');

    final uri = Uri.tryParse(value);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      return uri.host.isEmpty ? null : uri;
    }
    if (uri?.scheme == 'file') {
      return ChatFileOpener.resolve(value, directory: widget.directory);
    }
    if (widget.directory != null &&
        uri?.hasScheme == false &&
        !value.contains('/') &&
        isChatDeliverablePath(value)) {
      return ChatFileOpener.resolve(value, directory: widget.directory);
    }
    if (RegExp(
      r'^(?:(?:www\.)?[\w-]+(?:\.[\w-]+)+|localhost|127(?:\.\d{1,3}){3})(?::\d+)?(?:[/?#].*)?$',
      caseSensitive: false,
    ).hasMatch(value)) {
      final web = Uri.tryParse('https://$value');
      return web?.host.isNotEmpty == true ? web : null;
    }
    final isWindowsPath = RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(value);
    if ((uri?.hasScheme ?? false) && !isWindowsPath) return null;
    return ChatFileOpener.resolve(value, directory: widget.directory);
  }

  static void _showOpenFailed(BuildContext context) {
    if (!context.mounted) return;
    showDwoToast(context, context.tr('无法打开链接'), isError: true);
  }
}

/// Observe blanks consumed by the root grammar, not blank lines within a
/// continuing list, quote, table or fence. No inline parse or widgets needed.
List<int> _topLevelBlankBoundaries(String text) {
  final lines = <md.Line>[];
  final offsets = <md.Line, int>{};
  var offset = 0;
  for (final line in const LineSplitter().convert(text)) {
    final parsed = md.Line(line);
    lines.add(parsed);
    offsets[parsed] = offset;
    offset += line.length;
    if (offset < text.length) {
      if (text.codeUnitAt(offset) == 13 &&
          offset + 1 < text.length &&
          text.codeUnitAt(offset + 1) == 10) {
        offset++;
      }
      offset++;
    }
  }
  final document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    blockSyntaxes: _blockSyntaxes,
    encodeHtml: false,
  );
  final parser = md.BlockParser(lines, document);
  final index = parser.blockSyntaxes.indexWhere(
    (s) => s is md.EmptyBlockSyntax,
  );
  if (index < 0) return const [];
  final boundaries = <int>[];
  parser.blockSyntaxes[index] = _ObservedBlank(offsets, boundaries);
  parser.parseLines();
  return boundaries;
}

class _ObservedBlank extends md.EmptyBlockSyntax {
  const _ObservedBlank(this.offsets, this.boundaries);

  final Map<md.Line, int> offsets;
  final List<int> boundaries;

  @override
  md.Node? parse(md.BlockParser parser) {
    super.parse(parser);
    // Don't commit based on a partial line. HTML blocks also inspect their
    // preceding syntax, so avoid starting a chunk with an HTML opener.
    if (!parser.isDone &&
        parser.peek(1) != null &&
        !parser.current.isBlankLine &&
        !parser.current.content.trimLeft().startsWith('<')) {
      boundaries.add(offsets[parser.current]!);
    }
    return null;
  }
}

/// 公式节点：块级公式保留复制按钮，行内公式作为 [WidgetSpan] 留在正文行内。
///
/// 解析或渲染失败时回退为原始 Markdown 文本，而不是暴露红字 `Parser Error`。
class _LatexBuilder extends MarkdownElementBuilder {
  _LatexBuilder({required this.style});

  final TextStyle style;

  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final tex = element.textContent.trim();
    if (tex.isEmpty) return const SizedBox.shrink();
    final raw = element.attributes['raw'] ?? tex;
    if (element.attributes['MathStyle'] == 'display') {
      return _Formula(
        tex: tex,
        source: tex,
        fallbackText: raw,
        style: style,
        inline: false,
      );
    }
    final effectiveStyle = preferredStyle ?? parentStyle ?? style;
    return Text.rich(
      TextSpan(
        children: [
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Math.tex(
              tex,
              textStyle: effectiveStyle,
              mathStyle: MathStyle.text,
              onErrorFallback: (_) => Text(raw, style: effectiveStyle),
            ),
          ),
        ],
      ),
    );
  }
}

/// ```svg 围栏只截取完整闭合的块；未闭合时留给普通代码块，避免预览半截 SVG。
class _SvgBlockSyntax extends md.FencedCodeBlockSyntax {
  const _SvgBlockSyntax();

  @override
  bool canParse(md.BlockParser parser) {
    final match = pattern.firstMatch(parser.current.content);
    if (match == null) return false;
    final info =
        match.namedGroup('backtickInfo') ?? match.namedGroup('tildeInfo') ?? '';
    if (info.trim().toLowerCase() != 'svg') return false;
    final marker = match.namedGroup('backtick') ?? match.namedGroup('tilde')!;
    for (var i = 1; ; i++) {
      final line = parser.peek(i);
      if (line == null) return false;
      if (!line.content.trimLeft().startsWith(marker)) continue;
      final closing = pattern.firstMatch(line.content);
      if (closing == null) continue;
      final suffix =
          closing.namedGroup('backtickInfo') ??
          closing.namedGroup('tildeInfo') ??
          '';
      if (suffix.trim().isEmpty) return true;
    }
  }

  @override
  md.Node parse(md.BlockParser parser) {
    final match = pattern.firstMatch(parser.current.content)!;
    final marker = match.namedGroup('backtick') ?? match.namedGroup('tilde')!;
    final indent = match[1]!.length;
    final code = parseChildLines(
      parser,
      marker,
      indent,
    ).map((line) => line.content).join('\n').trim();
    return md.Element('svg', [md.Text(code)]);
  }
}

/// 已闭合的 SVG 围栏和正文中的 SVG 共用同一预览。
class _SvgFenceBuilder extends MarkdownElementBuilder {
  _SvgFenceBuilder();

  @override
  bool isBlockElement() => true;

  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final code = element.textContent.trim();
    if (code.isEmpty) return const SizedBox.shrink();
    return _RawSvg(code: code);
  }
}

/// 直接贴在正文里的 `<svg>…</svg>`（无语言围栏、非图片语法）。
///
/// 行首的整段 SVG 交给块级语法；夹在文字里的交给行内语法，两者共用同一个
/// 预览组件。未闭合的标签会落回源码卡片。
class _SvgMarkupBlockSyntax extends md.BlockSyntax {
  const _SvgMarkupBlockSyntax();

  @override
  RegExp get pattern => RegExp(r'^<svg(?:\s|>|/)', caseSensitive: false);

  @override
  md.Node parse(md.BlockParser parser) {
    final buffer = StringBuffer();
    while (!parser.isDone) {
      final line = parser.current.content;
      buffer.writeln(line);
      parser.advance();
      if (line.contains('</svg>')) break;
    }
    return md.Element('svg-markup', [md.Text(buffer.toString().trim())]);
  }
}

class _SvgMarkupInlineSyntax extends md.InlineSyntax {
  _SvgMarkupInlineSyntax()
    : super(r'<svg[\s\S]*?<\/svg>', startCharacter: 0x3C);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Element.text('svg-markup-inline', match[0]!.trim()));
    return true;
  }
}

class _SvgMarkupBuilder extends MarkdownElementBuilder {
  _SvgMarkupBuilder({required this.block});

  final bool block;

  @override
  bool isBlockElement() => block;

  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final code = element.textContent.trim();
    if (code.isEmpty) return const SizedBox.shrink();
    final preview = _RawSvg(code: code);
    if (block) return preview;
    return Text.rich(
      TextSpan(
        children: [
          WidgetSpan(alignment: PlaceholderAlignment.middle, child: preview),
        ],
      ),
    );
  }
}

/// OpenUI uses the same selectable code, formula and SVG surfaces as Markdown.
Widget chatCodeBlock(String code, String language) =>
    _CodeBlock(code: code, language: language);

Widget chatFormula(BuildContext context, String tex, {bool inline = false}) =>
    _Formula(
      tex: tex,
      source: tex,
      fallbackText: tex,
      style: DwoText.body.copyWith(color: context.dwo.textPrimary),
      inline: inline,
    );

Widget chatSvg(String code) => _RawSvg(code: code);

class _RawSvg extends StatelessWidget {
  const _RawSvg({required this.code});

  final String code;

  @override
  Widget build(BuildContext context) {
    Widget picture({required bool enlarged}) => SvgPicture.string(
      code,
      fit: BoxFit.contain,
      theme: SvgTheme(currentColor: context.dwo.textPrimary),
      errorBuilder: (context, error, stack) => SizedBox(
        width: enlarged ? 520 : ChatMediaPreview.bounds.maxWidth,
        child: SingleChildScrollView(
          child: _CodeBlock(code: code, language: 'svg'),
        ),
      ),
    );
    return ChatMediaPreview(
      code: code,
      isSvg: true,
      enlarged: picture(enlarged: true),
      child: picture(enlarged: false),
    );
  }
}

/// Markdown 图片：把原始 src 直接交给 [ChatInlineImage]。
///
/// 不经过 flutter_markdown_plus 的默认 `Uri` 解析，坏掉的 data URL 也能落到
/// 「无法加载图片」的占位，而不是静默消失。
class _ImageBuilder extends MarkdownElementBuilder {
  _ImageBuilder({required this.directory});

  final String? directory;

  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final raw = element.attributes['src']?.trim();
    if (raw == null || raw.isEmpty) return const SizedBox.shrink();
    var source = raw;
    double? width;
    double? height;
    // GFM 图片支持 `#宽x高` 后缀，和 flutter_markdown_plus 的默认实现一致。
    final hash = raw.lastIndexOf('#');
    if (hash > 0) {
      final dimensions = raw.substring(hash + 1).split('x');
      if (dimensions.length == 2) {
        final parsedWidth = double.tryParse(dimensions[0]);
        final parsedHeight = double.tryParse(dimensions[1]);
        if (parsedWidth != null && parsedHeight != null) {
          width = parsedWidth;
          height = parsedHeight;
          source = raw.substring(0, hash);
        }
      }
    }
    return ChatInlineImage(
      source:
          RegExp(r'^(?:https?:|data:)', caseSensitive: false).hasMatch(source)
          ? source
          : chatLinkPath(source),
      directory: directory,
      width: width,
      height: height,
    );
  }
}

/// 普通围栏代码块 → [_CodeBlock]；语言取自 `<code class="language-…">`。
class _FenceBuilder extends MarkdownElementBuilder {
  _FenceBuilder(this.cache);

  final ChatMarkdownCache? cache;

  // "pre" is already a built-in block tag.
  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    var code = element.textContent;
    if (code.endsWith('\n')) code = code.substring(0, code.length - 1);
    return _CodeBlock(
      code: code,
      language: _languageOf(element),
      syntax: cache?._syntaxFor(element),
    );
  }

  String _languageOf(md.Element element) {
    for (final child in element.children ?? const <md.Node>[]) {
      if (child is! md.Element || child.tag != 'code') continue;
      final className = child.attributes['class'] ?? '';
      final match = RegExp(r'(?:^|\s)language-(\S+)').firstMatch(className);
      return match?.group(1) ?? '';
    }
    return '';
  }
}

class _CodeBlock extends StatefulWidget {
  const _CodeBlock({
    super.key,
    required this.code,
    required this.language,
    this.syntax,
    this.searchHighlight,
  });
  final String code;
  final String language;
  final ChatCodeSyntax? syntax;
  final ChatCodeSearch? searchHighlight;

  @override
  State<_CodeBlock> createState() => _CodeBlockState();
}

class _CodeBlockState extends State<_CodeBlock> {
  final _horizontal = ScrollController();

  @override
  void dispose() {
    _horizontal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final language = widget.language.trim();
    final copy = ChatCopyButton(text: widget.code, label: context.tr('复制代码'));
    final code = Scrollbar(
      controller: _horizontal,
      child: dwoScrollView(
        controller: _horizontal,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.only(bottom: 8),
        // The surrounding SelectionArea handles both code and prose. A
        // separate editable selection tree per block adds streaming cost.
        child: ChatCodeText(
          widget.code,
          language: language,
          syntax: widget.syntax,
          style: DwoText.shellChatCode.copyWith(color: dwo.textPrimary),
          search: widget.searchHighlight,
        ),
      ),
    );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: dwo.chatCodeSurface,
        border: Border.all(color: dwo.borderSoft),
        borderRadius: BorderRadius.circular(8),
      ),
      // The copy button floats in the top-right corner rather than occupying a
      // full header row: an unlabelled fence would otherwise reserve 28px of
      // empty surface, and a labelled one only needs a single caption line.
      child: ConstrainedBox(
        // A fence can be empty; keep the floating copy target inside the stack.
        constraints: const BoxConstraints(minHeight: 28),
        child: Stack(
          children: [
            Padding(
              // Keep the copy button's hit target out of the scrollable code.
              padding: const EdgeInsets.only(right: 56),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (language.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text(
                        language,
                        style: DwoText.shellChatFoot.copyWith(
                          color: dwo.textSecondary,
                        ),
                      ),
                    ),
                  code,
                ],
              ),
            ),
            // Keep the full 28px hit target independent of the caption height.
            Positioned(
              top: 0,
              right: 28,
              child: Tooltip(
                message: context.tr('下载代码'),
                child: DwoIconButton(
                  icon: FLucideIcons.download,
                  variant: DwoIconButtonVariant.plain,
                  size: 28,
                  iconSize: 14,
                  semanticLabel: context.tr('下载代码'),
                  onPressed: () => saveChatContent(
                    context,
                    name: codeFileName(language),
                    bytes: utf8.encode(widget.code),
                  ),
                ),
              ),
            ),
            Positioned(top: 0, right: 0, child: copy),
          ],
        ),
      ),
    );
  }
}

/// Subclass of [MarkdownWidget] used only when the enclosing paragraph has
/// active in-session search hits. Reuses `_MarkdownWidgetState`'s parsed AST
/// and cached widget tree across Prev/Next navigation without re-parsing.
class _HighlightMarkdownBody extends MarkdownWidget {
  const _HighlightMarkdownBody({
    super.key,
    required super.data,
    required this.searchTargetId,
    super.styleSheet,
    super.onTapLink,
    super.blockSyntaxes,
    super.inlineSyntaxes,
    super.builders,
    super.fitContent = true,
    super.softLineBreak = false,
  });

  final String searchTargetId;

  @override
  Widget build(BuildContext context, List<Widget>? children) {
    final list = children ?? const <Widget>[];
    if (list.isEmpty) return const SizedBox.shrink();

    final scope = ChatSearchScope.maybeOf(context);
    final List<Widget> rendered;
    if (scope != null &&
        scope.snapshot.isActive &&
        scope.snapshot.hasMatchesInTarget(searchTargetId)) {
      final dwo = context.dwo;
      final matcher = scope.snapshot.matcher!;
      final activeLocalIndex = scope.snapshot.activeLocalIndexFor(
        searchTargetId,
      );
      final cursor = _HighlightCursor();
      rendered = [
        for (final child in list)
          _decorateNode(
            child,
            matcher: matcher,
            matchColor: dwo.chatSearchMatch,
            activeMatchColor: dwo.chatSearchActiveMatch,
            activeLocalIndex: activeLocalIndex,
            activeAnchorKey: scope.activeAnchorKey,
            activeCaret: scope.activeCaret,
            cursor: cursor,
          ),
      ];
    } else {
      rendered = list;
    }

    if (rendered.length == 1) return rendered.single;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: fitContent
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.stretch,
      children: rendered,
    );
  }

  Widget _decorateNode(
    Widget widget, {
    required RegExp matcher,
    required Color matchColor,
    required Color activeMatchColor,
    required int? activeLocalIndex,
    required GlobalKey activeAnchorKey,
    required ChatSearchActiveCaret activeCaret,
    required _HighlightCursor cursor,
  }) {
    if (widget is Text && widget.textSpan != null) {
      final result = highlightInlineSpan(
        root: widget.textSpan!,
        matcher: matcher,
        matchColor: matchColor,
        activeMatchColor: activeMatchColor,
        startMatchIndex: cursor.index,
        activeLocalIndex: activeLocalIndex,
      );
      cursor.index += result.matchCount;
      if (result.matchCount == 0) return widget;
      final hasActive = result.activeCharOffset != null;
      if (hasActive) {
        activeCaret.set(result.activeCharOffset!, result.plainLength);
      }
      return Text.rich(
        result.span,
        key: hasActive ? activeAnchorKey : widget.key,
        style: widget.style,
        strutStyle: widget.strutStyle,
        textAlign: widget.textAlign,
        textDirection: widget.textDirection,
        locale: widget.locale,
        softWrap: widget.softWrap,
        overflow: widget.overflow,
        textScaler: widget.textScaler,
        maxLines: widget.maxLines,
        semanticsLabel: widget.semanticsLabel,
        textWidthBasis: widget.textWidthBasis,
        textHeightBehavior: widget.textHeightBehavior,
        selectionColor: widget.selectionColor,
      );
    }

    if (widget is _CodeBlock) {
      var count = 0;
      for (final match in matcher.allMatches(widget.code)) {
        if (match.end > match.start) count++;
      }
      final start = cursor.index;
      cursor.index += count;
      if (count == 0) return widget;
      return _CodeBlock(
        key: widget.key,
        code: widget.code,
        language: widget.language,
        searchHighlight: ChatCodeSearch(
          matcher: matcher,
          startMatchIndex: start,
          activeLocalIndex: activeLocalIndex,
          activeAnchorKey: activeAnchorKey,
          activeCaret: activeCaret,
        ),
      );
    }

    Widget recurse(Widget child) => _decorateNode(
      child,
      matcher: matcher,
      matchColor: matchColor,
      activeMatchColor: activeMatchColor,
      activeLocalIndex: activeLocalIndex,
      activeAnchorKey: activeAnchorKey,
      activeCaret: activeCaret,
      cursor: cursor,
    );

    if (widget is Column) {
      return Column(
        key: widget.key,
        mainAxisAlignment: widget.mainAxisAlignment,
        mainAxisSize: widget.mainAxisSize,
        crossAxisAlignment: widget.crossAxisAlignment,
        textDirection: widget.textDirection,
        verticalDirection: widget.verticalDirection,
        textBaseline: widget.textBaseline,
        spacing: widget.spacing,
        children: [for (final child in widget.children) recurse(child)],
      );
    }

    if (widget is Row) {
      return Row(
        key: widget.key,
        mainAxisAlignment: widget.mainAxisAlignment,
        mainAxisSize: widget.mainAxisSize,
        crossAxisAlignment: widget.crossAxisAlignment,
        textDirection: widget.textDirection,
        verticalDirection: widget.verticalDirection,
        textBaseline: widget.textBaseline,
        spacing: widget.spacing,
        children: [for (final child in widget.children) recurse(child)],
      );
    }

    if (widget is Wrap) {
      return Wrap(
        key: widget.key,
        direction: widget.direction,
        alignment: widget.alignment,
        spacing: widget.spacing,
        runAlignment: widget.runAlignment,
        runSpacing: widget.runSpacing,
        crossAxisAlignment: widget.crossAxisAlignment,
        textDirection: widget.textDirection,
        verticalDirection: widget.verticalDirection,
        clipBehavior: widget.clipBehavior,
        children: [for (final child in widget.children) recurse(child)],
      );
    }

    if (widget is Padding && widget.child != null) {
      return Padding(
        key: widget.key,
        padding: widget.padding,
        child: recurse(widget.child!),
      );
    }

    if (widget is DecoratedBox && widget.child != null) {
      return DecoratedBox(
        key: widget.key,
        decoration: widget.decoration,
        position: widget.position,
        child: recurse(widget.child!),
      );
    }

    if (widget is Container && widget.child != null) {
      return Container(
        key: widget.key,
        alignment: widget.alignment,
        padding: widget.padding,
        decoration: widget.decoration,
        foregroundDecoration: widget.foregroundDecoration,
        constraints: widget.constraints,
        margin: widget.margin,
        transform: widget.transform,
        transformAlignment: widget.transformAlignment,
        clipBehavior: widget.clipBehavior,
        child: recurse(widget.child!),
      );
    }

    if (widget is ClipRRect && widget.child != null) {
      return ClipRRect(
        key: widget.key,
        borderRadius: widget.borderRadius,
        clipper: widget.clipper,
        clipBehavior: widget.clipBehavior,
        child: recurse(widget.child!),
      );
    }

    if (widget is DefaultTextStyle) {
      return DefaultTextStyle(
        key: widget.key,
        style: widget.style,
        textAlign: widget.textAlign,
        softWrap: widget.softWrap,
        overflow: widget.overflow,
        maxLines: widget.maxLines,
        textWidthBasis: widget.textWidthBasis,
        textHeightBehavior: widget.textHeightBehavior,
        child: recurse(widget.child),
      );
    }

    if (widget is Expanded) {
      return Expanded(
        key: widget.key,
        flex: widget.flex,
        child: recurse(widget.child),
      );
    }

    if (widget is Flexible) {
      return Flexible(
        key: widget.key,
        flex: widget.flex,
        fit: widget.fit,
        child: recurse(widget.child),
      );
    }

    if (widget is Table) {
      return Table(
        key: widget.key,
        columnWidths: widget.columnWidths,
        defaultColumnWidth: widget.defaultColumnWidth,
        textDirection: widget.textDirection,
        border: widget.border,
        defaultVerticalAlignment: widget.defaultVerticalAlignment,
        textBaseline: widget.textBaseline,
        children: [
          for (final row in widget.children)
            TableRow(
              key: row.key,
              decoration: row.decoration,
              children: [for (final cell in row.children) recurse(cell)],
            ),
        ],
      );
    }

    if (widget is TableCell) {
      return TableCell(
        key: widget.key,
        verticalAlignment: widget.verticalAlignment,
        child: recurse(widget.child),
      );
    }

    return widget;
  }
}

class _HighlightCursor {
  int index = 0;
}

class _Formula extends StatelessWidget {
  const _Formula({
    required this.tex,
    required this.source,
    required this.fallbackText,
    required this.style,
    required this.inline,
  });
  final String tex;
  final String source;
  final String fallbackText;
  final TextStyle style;
  final bool inline;

  @override
  Widget build(BuildContext context) => dwoScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Math.tex(
          tex,
          textStyle: style,
          mathStyle: inline ? MathStyle.text : MathStyle.display,
          onErrorFallback: (_) => Text(fallbackText, style: style),
        ),
        ChatCopyButton(text: source, label: context.tr('复制 LaTeX')),
      ],
    ),
  );
}
