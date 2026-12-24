part of 'chat_markdown.dart';

/// Per transcript. Cache just the Markdown document and the colored spans
/// belonging to its fences, never links, selection state or a BuildContext.
class ChatMarkdownCache {
  static const _maxDocuments = 24;
  static const _maxCharacters = 64 * 1024;
  final _documents = <String, List<md.Node>>{};
  final _fences = Expando<ChatCodeSyntax>();
  int _characters = 0;

  ChatCodeSyntax _syntaxFor(md.Element fence) =>
      _fences[fence] ??= ChatCodeSyntax();

  List<md.Node> _parse(MarkdownBody body) {
    final data = body.data;
    final cached = _documents.remove(data);
    if (cached != null) return _documents[data] = cached;
    // Parse the entire document before splitting it. References can be
    // defined after the paragraph which uses them.
    final nodes = md.Document(
      blockSyntaxes: body.blockSyntaxes,
      inlineSyntaxes: body.inlineSyntaxes,
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
    ).parseLines(const LineSplitter().convert(data));
    if (data.length > _maxCharacters) return nodes;
    while (_documents.length >= _maxDocuments ||
        _characters + data.length > _maxCharacters) {
      final oldest = _documents.keys.first;
      _characters -= oldest.length;
      _documents.remove(oldest);
    }
    _characters += data.length;
    return _documents[data] = nodes;
  }
}

/// Use the same MarkdownBuilder as MarkdownBody. Keeping the parsed nodes
/// separate lets us lay out a few root blocks at a time outside the viewport.
class _HistoryMarkdownBody extends StatefulWidget {
  const _HistoryMarkdownBody({
    super.key,
    required this.body,
    required this.cache,
  });

  final MarkdownBody body;
  final ChatMarkdownCache cache;

  @override
  State<_HistoryMarkdownBody> createState() => _HistoryMarkdownBodyState();
}

class _HistoryMarkdownBodyState extends State<_HistoryMarkdownBody>
    implements MarkdownBuilderDelegate {
  final _links = <TapGestureRecognizer>[];
  final _children = <Widget>[];
  List<md.Node>? _nodes;
  MarkdownStyleSheet? _style;
  int _next = 0;
  bool _queued = false;
  bool _started = false;

  @override
  GestureRecognizer createLink(String text, String? href, String title) {
    final link = TapGestureRecognizer()
      ..onTap = () => widget.body.onTapLink?.call(text, href, title);
    _links.add(link);
    return link;
  }

  @override
  TextSpan formatText(MarkdownStyleSheet styleSheet, String code) => TextSpan(
    text: code.replaceFirst(RegExp(r'\n$'), ''),
    style: styleSheet.code,
  );

  void _reset() {
    for (final link in _links) {
      link.dispose();
    }
    _links.clear();
    _children.clear();
    _nodes = null;
    _style = null;
    _next = 0;
    _started = false;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reset();
  }

  @override
  void didUpdateWidget(_HistoryMarkdownBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.body != widget.body || oldWidget.cache != widget.cache) {
      _reset();
    }
  }

  @override
  void dispose() {
    _reset();
    super.dispose();
  }

  void _continueNextFrame() {
    if (_queued) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _queued = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final body = widget.body;
    final style = _style ??= MarkdownStyleSheet.fromTheme(Theme.of(context))
        .copyWith(textScaler: MediaQuery.textScalerOf(context))
        .merge(body.styleSheet);
    return LayoutBuilder(
      builder: (context, _) {
        // Leave room for the question, actions and row layout on insertion.
        if (!_started &&
            body.data.length > 512 &&
            ChatHistoryRow.deferOffscreenBlocks(context)) {
          _started = true;
          _continueNextFrame();
          return const SizedBox.shrink();
        }
        _started = true;
        final first = _nodes == null;
        final nodes = _nodes ??= widget.cache._parse(body);
        // Avoid an unbounded number of passes over a very long Column.
        // Keep the first batch small when it also has to parse the document.
        final batch = nodes.length > 48 ? (nodes.length / 16).ceil() : 3;
        final limit = _next + (first && nodes.length > 6 ? 1 : batch);
        final partial =
            limit < nodes.length &&
            ChatHistoryRow.deferOffscreenBlocks(context);
        final end = partial ? limit : nodes.length;
        if (_next < end) {
          final children = MarkdownBuilder(
            delegate: this,
            selectable: body.selectable,
            styleSheet: style,
            imageDirectory: body.imageDirectory,
            imageBuilder: body.imageBuilder,
            checkboxBuilder: body.checkboxBuilder,
            bulletBuilder: body.bulletBuilder,
            builders: body.builders,
            paddingBuilders: body.paddingBuilders,
            listItemCrossAxisAlignment: body.listItemCrossAxisAlignment,
            fitContent: body.fitContent,
            softLineBreak: body.softLineBreak,
          ).build(_next == 0 && !partial ? nodes : nodes.sublist(_next, end));
          if (_children.isNotEmpty && children.isNotEmpty) {
            _children.add(SizedBox(height: style.blockSpacing));
          }
          _children.addAll(children);
          _next = end;
        }
        if (partial) _continueNextFrame();
        return body.build(context, List.of(_children));
      },
    );
  }
}
