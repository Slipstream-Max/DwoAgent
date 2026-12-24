part of 'view.dart';

// Only the fixed SVG vocabulary is serialized. No expression becomes markup,
// a URL, an element name, or an arbitrary attribute.
const _shapes = <String, String>{
  'Rect': 'x y width height rx',
  'Circle': 'cx cy r',
  'Ellipse': 'cx cy rx ry',
  'Line': 'x1 y1 x2 y2',
  'Polygon': '',
  'Polyline': '',
  'Path': '',
  'G': '',
  'SvgText': 'x y',
};
final _points = RegExp(r'^[\d\s,.Ee+-]+$');
final _pathData = RegExp(r'^[MmZzLlHhVvCcSsQqTtAa\d\s,.Ee+-]+$');
final _transform = RegExp(
  r'(translate|scale|matrix|rotate|skewX|skewY)\(([^()]+)\)',
);
const _xml = HtmlEscape(HtmlEscapeMode.element);
String? _checkedTransform(String text) {
  if (text.length > 500 || text.isEmpty) return null;
  final parts = _transform.allMatches(text);
  if (parts.map((m) => m[0]).join() !=
      text.replaceAll(RegExp(r'\)\s+(?=[a-z])'), ')')) {
    return null;
  }
  for (final part in parts) {
    final values = part[2]!.trim().split(RegExp(r'[\s,]+'));
    final valid = switch (part[1]) {
      'rotate' => const [1, 3],
      'translate' || 'scale' => const [1, 2],
      'matrix' => const [6],
      _ => const [1],
    };
    if (!valid.contains(values.length) ||
        values.any((s) => kitNumber(s) == null)) {
      return null;
    }
  }
  return text;
}

String _svgPaint(BuildContext context, Object? value) {
  if (value == 'none' || value == 'transparent') return 'none';
  final hex = _color(
    context,
    value,
  ).toARGB32().toRadixString(16).padLeft(8, '0');
  return '#${hex.substring(2)}';
}

String _shapeMarkup(BuildContext context, _Node n) {
  final kind = n.component, fields = _shapes[kind], p = n.props;
  if (fields == null) return '';
  final tag = kind == 'SvgText' ? 'text' : kind.toLowerCase();
  final line = kind == 'Line' || kind == 'Polyline';
  final attrs = <String, String>{};
  for (final field in fields.split(' ')) {
    if (field.isEmpty || field == 'rx' && kind == 'Rect' && p[field] == null) {
      continue;
    }
    final v = kitNumber(p[field]);
    if (v == null || v.abs() > 1e7) return '';
    attrs[field] = v.toString();
  }
  if (p['opacity'] != null) {
    attrs['opacity'] = _num(p['opacity'], 1).clamp(0, 1).toString();
  }
  if (kind == 'G') {
    final t = _checkedTransform(n.stringOf('transform'));
    if (t != null) attrs['transform'] = t;
  } else {
    attrs['fill'] = _svgPaint(
      context,
      p['fill'] ?? (line || p['stroke'] != null ? 'none' : 'ink'),
    );
    if (line || p['stroke'] != null) {
      attrs['stroke'] = _svgPaint(context, p['stroke'] ?? 'ink');
      attrs['stroke-width'] = _num(
        p['strokeWidth'],
        line ? 2 : 1,
      ).clamp(0, 200).toString();
    }
    if (kind == 'Path' || kind == 'Polygon' || kind == 'Polyline') {
      final key = kind == 'Path' ? 'd' : 'points';
      final value = n.stringOf(key);
      if (value.length > 20000 ||
          !(kind == 'Path' ? _pathData : _points).hasMatch(value)) {
        return '';
      }
      attrs[key] = value;
    }
    if (kind == 'SvgText') {
      attrs['font-size'] = _num(p['size'], 12).clamp(1, 256).toString();
      attrs['text-anchor'] = switch (p['anchor']) {
        'middle' => 'middle',
        'end' => 'end',
        _ => 'start',
      };
      attrs['font-weight'] = switch (p['weight']) {
        'semibold' => '600',
        'medium' => '500',
        _ => '400',
      };
      attrs['font-family'] = DwoFonts.cjk;
    }
  }
  final body = switch (kind) {
    'G' => _nodes(
      p['children'],
    ).map((item) => _shapeMarkup(context, item)).join(),
    'SvgText' => _xml.convert(_str(p['text'])),
    _ => '',
  };
  final attributes = attrs.entries
      .map((e) => '${e.key}="${e.value}"')
      .join(' ');
  return '<$tag $attributes>$body</$tag>';
}

Widget _drawing(BuildContext context, _Node n, _Render render) {
  final view = n
      .stringOf('viewBox', '0 0 300 180')
      .trim()
      .split(RegExp(r'[\s,]+'))
      .map(kitNumber)
      .whereType<num>()
      .toList();
  final label = n.stringOf('label');
  if (view.length != 4 ||
      view[2] <= 0 ||
      view[3] <= 0 ||
      view.any((n) => n.abs() > 1e7)) {
    return _noData(context);
  }
  final children = _nodes(n.props['children']);
  final graphics = children.map((e) => _shapeMarkup(context, e)).join();
  final markup =
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="${view.join(' ')}" stroke-linecap="round" stroke-linejoin="round">$graphics</svg>';
  Widget picture() => SvgPicture.string(
    markup,
    fit: BoxFit.contain,
    semanticsLabel: label.isEmpty ? null : label,
    errorBuilder: (context, _, _) => chatCodeBlock(markup, 'svg'),
  );
  return _stack([
    LayoutBuilder(
      builder: (context, box) {
        final max = box.hasBoundedWidth ? box.maxWidth : 520.0;
        final width = _length(n.props['width'], max) ?? max;
        final height =
            _length(n.props['height'], box.maxHeight) ??
            (width * view[3] / view[2]).clamp(28.0, 640.0);
        return ChatMediaPreview(
          code: markup,
          isSvg: true,
          compact: true,
          enlarged: SizedBox(
            width: math.max(640, width),
            height: math.max(640, width) * view[3] / view[2],
            child: picture(),
          ),
          child: SizedBox(width: width, height: height, child: picture()),
        );
      },
    ),
    for (final item in children)
      if (!_shapes.containsKey(item.component)) render(item),
  ]);
}
