part of 'view.dart';

typedef _Node = ui.ElementNode;
typedef _Render = Widget Function(ui.ElementNode);

/// Pure rich content. ChatMarkdown handles Markdown, not the OpenUI splitter,
/// so a literal openui fence inside an explanation can't create a second view.
Map<String, ui.OpenUIComponentBuilder> _mediaBuilders(
  StandardUiController c,
  OpenUiDocument doc,
) => {
  'Mermaid': (_, n, _) => chatMermaid(n.stringOf('code')),
  'RawSvg': (_, n, _) => chatSvg(n.stringOf('code')),
  for (final name in ['MarkDownRenderer', 'Markdown'])
    name: (context, n, _) {
      final text =
          n.props[name == 'Markdown' ? 'text' : 'textMarkdown']?.toString() ??
          '';
      final child = ChatMarkdown(
        data: text,
        directory: doc.directory?.call(),
        streaming: c.isStreaming,
        onOpenLink: (uri) async {
          await c.runAction(ui.ActionValue('OpenUrl', [uri.toString()]));
        },
      );
      return switch (n.props['variant']) {
        'card' => DwoGlassCard(child: child),
        'sunk' => DwoGlassCard(fill: context.dwo.rowFill, child: child),
        _ => child,
      };
    },
  'Math': (context, n, _) => chatFormula(
    context,
    n.stringOf('tex'),
    inline: n.props['inline'] == true,
  ),
  for (final name in ['Code', 'CodeBlock'])
    name: (_, n, _) {
      final language = n.stringOf('language');
      final code = n.stringOf('code', n.stringOf('codeString'));
      return switch (language.toLowerCase()) {
        'mermaid' => chatMermaid(code),
        'svg' => chatSvg(code),
        _ => chatCodeBlock(code, language),
      };
    },
  for (final name in [
    'Image',
    'ImageBlock',
    'ImageText',
    'ImageTextLarge',
    'ImageGallery',
  ])
    name: (context, n, _) => _mediaImage(context, n, doc),
};

Widget _mediaImage(BuildContext context, _Node n, OpenUiDocument doc) {
  final d = context.dwo;
  final directory = doc.directory?.call();
  final alt = n.stringOf('alt');
  Widget picture(
    String source,
    String label, {
    double? width,
    double? height,
    bool compact = false,
  }) {
    if (source.trim().isEmpty) {
      return Text(
        label,
        style: DwoText.bodySmall.copyWith(color: d.textSecondary),
      );
    }
    return Semantics(
      image: true,
      label: label,
      child: ChatInlineImage(
        source: source,
        directory: directory,
        width: width,
        height: height,
        fit: n.props['fit'] == 'cover' ? BoxFit.cover : BoxFit.contain,
        compact: compact,
        errorLabel: label.isEmpty ? null : label,
      ),
    );
  }

  if (n.component == 'ImageGallery') {
    final images = _items(n.props['images']);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          for (final item in images)
            if (item is Map)
              SizedBox(
                width: 180,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    picture(
                      item['src']?.toString() ?? '',
                      item['alt']?.toString() ?? '',
                      width: 180,
                      height: 124,
                    ),
                    if (item['details'] != null)
                      _caption(context, item['details'].toString()),
                  ],
                ),
              )
            else
              picture(item.toString(), '', width: 180, height: 124),
        ],
      ),
    );
  }
  final src = n.stringOf('src');
  if (doc.standard?.kit == OpenUiKit.intelligent) {
    return LayoutBuilder(
      builder: (_, size) {
        final width = size.hasBoundedWidth ? size.maxWidth : 248.0;
        final ratio = _num(n.props['aspectRatio'], 16 / 9).clamp(.2, 8.0);
        return ClipRRect(
          borderRadius: BorderRadius.circular(_radius(n.props['radius'])),
          child: picture(
            src,
            alt,
            width: width,
            height: (width / ratio).clamp(24.0, 720.0),
            compact: true,
          ),
        );
      },
    );
  }
  final image = picture(src, alt);
  if (n.component == 'Image') return image;
  if (n.component == 'ImageBlock') {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [image, if (alt.isNotEmpty) _caption(context, alt)],
    );
  }
  final text = Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: 3,
    children: [
      Text(
        n.stringOf('title'),
        style: (n.props['bold'] == true ? DwoText.rowTitle : DwoText.body)
            .copyWith(color: d.textPrimary),
      ),
      if (n.stringOf('subtitle').isNotEmpty)
        _caption(context, n.stringOf('subtitle')),
    ],
  );
  if (n.component == 'ImageTextLarge' || n.props['layout'] == 'vertical') {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [image, text],
    );
  }
  return LayoutBuilder(
    builder: (_, size) {
      final side = math.min(
        size.maxWidth * .4,
        _num(n.props['imageSize'], 52).clamp(20.0, 156.0),
      );
      return Row(
        spacing: 10,
        children: [
          picture(src, alt, width: side, height: side),
          Expanded(child: text),
        ],
      );
    },
  );
}
