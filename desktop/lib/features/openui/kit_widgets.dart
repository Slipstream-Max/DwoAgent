part of 'view.dart';

const _figures = [FontFeature.tabularFigures()];
double _num(Object? value, [double fallback = 0]) {
  final v = kitNumber(value)?.toDouble();
  return v == null || !v.isFinite ? fallback : v;
}

double _space(Object? value, [double fallback = 8]) =>
    value == null ? fallback : (_num(value) * 4).clamp(0.0, 96.0);
double _radius(Object? value) => switch (value) {
  'sm' => 6,
  'lg' => DwoMetrics.cardRadius,
  'xl' => 18,
  'full' => 999,
  num v when v.isFinite => v.toDouble().clamp(0, 999),
  _ => DwoMetrics.rowRadius,
};
List<Object?> _items(Object? value) => switch (value) {
  final List list => list.cast<Object?>(),
  null => const [],
  _ => [value],
};
List<_Node> _nodes(Object? value) => [
  for (final child in _items(value))
    if (child is _Node)
      child
    else if (child is List)
      ...child.whereType<_Node>(),
];
Object? _at(List list, int i) => i >= 0 && i < list.length ? list[i] : null;
String _str(Object? value, [String fallback = '']) =>
    value?.toString() ?? fallback;
List<String> _strings(Object? value) => [
  for (final item in _items(value)) _str(item),
];
String _label(Object? text) => _str(text, '—');
List<Color> _palette(BuildContext context) {
  final d = context.dwo;
  return [
    d.accent,
    d.chatDiffAddText,
    d.warning,
    d.danger,
    Color.lerp(d.accent, d.chatDiffAddText, .6)!,
    Color.lerp(d.accent, d.textPrimary, .52)!,
    Color.lerp(d.danger, d.warning, .54)!,
    d.textSecondary,
  ];
}

Color _color(BuildContext context, Object? raw, [Color? fallback]) {
  final d = context.dwo;
  final key = _str(raw).trim().toLowerCase();
  if (key.startsWith('chart')) {
    final i = int.tryParse(key.substring(5));
    if (i != null && i > 0) return _palette(context)[(i - 1) % 8];
  }
  if (key.startsWith('#')) {
    var hex = key.substring(1);
    if (hex.length == 3 || hex.length == 4) {
      hex = hex.split('').map((s) => s + s).join();
    }
    if (hex.length == 8) {
      hex = hex.substring(6) + hex.substring(0, 6);
    } else if (hex.length == 6) {
      hex = 'ff$hex';
    }
    if (hex.length == 8) {
      final n = int.tryParse(hex, radix: 16);
      if (n != null) return Color(n);
    }
  }
  if (key.startsWith('rgb') || key.startsWith('hsl')) {
    final a = RegExp(r'[-+]?(?:\d*\.)?\d+%?')
        .allMatches(key)
        .map((m) => m[0]!)
        .toList();
    double channel(int i, double scale) {
      final v = a[i];
      return (v.endsWith('%')
              ? _num(v.substring(0, v.length - 1)) * scale / 100
              : _num(v))
          .clamp(0, scale);
    }

    if (a.length >= 3) {
      final alpha = a.length >= 4 ? channel(3, 1) : 1.0;
      if (key.startsWith('hsl')) {
        return HSLColor.fromAHSL(
          alpha,
          channel(0, 360),
          channel(1, 1),
          channel(2, 1),
        ).toColor();
      }
      return Color.fromRGBO(
        channel(0, 255).round(),
        channel(1, 255).round(),
        channel(2, 255).round(),
        alpha,
      );
    }
  }
  return switch (key) {
    'none' || 'transparent' => Colors.transparent,
    'primary' || 'accent' || 'info' || 'blue' || 'link' => d.accent,
    'danger' || 'bad' || 'red' || 'negative' || 'error' => d.danger,
    'warning' || 'warn' || 'orange' || 'yellow' => d.warning,
    'positive' || 'success' || 'good' || 'green' => d.chatDiffAddText,
    'neutral' || 'muted' || 'gray' || 'grey' || 'secondary' => d.textSecondary,
    'faint' => d.textSecondary.withValues(alpha: .7),
    'surface' || 'hover' || 'pressed' => d.rowFill,
    'canvas' || 'onink' => d.surface,
    'border' || 'line' => d.border,
    'ink' || 'text' || 'currentcolor' => d.textPrimary,
    'black' => Colors.black,
    'white' => Colors.white,
    'teal' || 'cyan' => Color.lerp(d.accent, d.chatDiffAddText, .55)!,
    'purple' || 'violet' => Color.lerp(d.accent, d.danger, .43)!,
    'pink' => Color.lerp(d.danger, d.surface, .25)!,
    _ => fallback ?? d.textPrimary,
  };
}

IconData? _icon(Object? name) {
  final k = _str(name).toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');
  return openUiIcons[k] ??
      switch (k) {
        'barchart' || 'barchart3' => FLucideIcons.chartColumn,
        'linechart' => FLucideIcons.chartLine,
        'checkcircle' || 'checkcircle2' => FLucideIcons.circleCheck,
        'alertcircle' => FLucideIcons.circleAlert,
        'alerttriangle' => FLucideIcons.triangleAlert,
        'help' || 'helpcircle' => FLucideIcons.circleQuestionMark,
        _ => null,
      };
}

Widget _caption(
  BuildContext context,
  String text, {
  Color? color,
  int? lines,
}) => Text(
  text,
  maxLines: lines,
  overflow: lines != null ? TextOverflow.ellipsis : null,
  style: DwoText.hint.copyWith(color: color ?? context.dwo.textSecondary),
);
Widget _noData(BuildContext context) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 20),
  child: Center(child: _caption(context, context.tr('暂无数据'))),
);
Widget _tag(BuildContext context, String text, {Color? color, IconData? icon}) {
  final ink = color ?? context.dwo.textSecondary;
  return Container(
    decoration: BoxDecoration(
      color: ink.withValues(alpha: .105),
      borderRadius: BorderRadius.circular(6),
    ),
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 5,
      children: [
        if (icon != null) Icon(icon, size: 13, color: ink),
        Flexible(
          child: Text(
            text,
            style: DwoText.badge.copyWith(color: ink, fontFeatures: _figures),
          ),
        ),
      ],
    ),
  );
}

/// Intrinsically sized rows keep text at its natural height while the column
/// count shrinks in narrow panes. No fixed child aspect ratio for cards.
Widget _columns(
  List<Widget> children, {
  int? columns,
  double minWidth = 178,
  double gap = 10,
  bool equalHeight = false,
}) {
  if (children.isEmpty) return const SizedBox.shrink();
  return LayoutBuilder(
    builder: (context, box) {
      final width = box.hasBoundedWidth ? box.maxWidth : 560.0;
      final fit = ((width + gap) / (math.max(1.0, minWidth) + gap))
          .floor()
          .clamp(1, children.length);
      final count = math.min(fit, columns?.clamp(1, 24) ?? fit);
      final side = math.max(0.0, (width - gap * (count - 1)) / count);
      if (equalHeight && count > 1) {
        return _stack([
          for (var start = 0; start < children.length; start += count)
            _levelRow([
              for (var j = 0; j < count; j++)
                (
                  side,
                  start + j < children.length
                      ? children[start + j]
                      : const SizedBox.shrink(),
                ),
            ], gap),
        ], gap: gap);
      }
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final child in children) SizedBox(width: side, child: child),
        ],
      );
    },
  );
}

/// Flutter's table height pass can align cards even when their contents
/// include LayoutBuilders, which cannot be measured by IntrinsicHeight.
Widget _levelRow(List<(double, Widget)> cells, double gap) {
  if (cells.length == 1) return cells.first.$2;
  return Table(
    defaultVerticalAlignment: TableCellVerticalAlignment.intrinsicHeight,
    columnWidths: {
      for (final (i, cell) in cells.indexed) ...{
        2 * i: FixedColumnWidth(cell.$1),
        if (i < cells.length - 1) 2 * i + 1: FixedColumnWidth(gap),
      },
    },
    children: [
      TableRow(
        children: [
          for (final (i, cell) in cells.indexed) ...[
            if (i != 0) const SizedBox.shrink(),
            cell.$2,
          ],
        ],
      ),
    ],
  );
}

Widget _stack(
  List<Widget> children, {
  double gap = 10,
  CrossAxisAlignment align = CrossAxisAlignment.stretch,
}) => Column(
  mainAxisSize: MainAxisSize.min,
  crossAxisAlignment: align,
  spacing: gap,
  children: children,
);

Widget _slot(Object? input, _Render render) {
  if (input is _Node) return render(input);
  if (input is List) {
    return _stack([for (final entry in input) _slot(entry, render)]);
  }
  return Text(_str(input));
}

typedef _Option = ({String key, String label, String detail});
List<_Option> _options(Object? input) {
  final options = <_Option>[];
  for (final v in _items(input).expand((e) => e is List ? e : [e])) {
    if (v == null) continue;
    if (v is Map) {
      final key = _str(v['value'] ?? v['label']);
      if (key.isEmpty && v['label'] == null) continue;
      options.add((
        key: key,
        label: _str(v['label'], key),
        detail: _str(v['description']),
      ));
    } else {
      options.add((key: _str(v), label: _str(v), detail: ''));
    }
  }
  return options;
}

Widget _selectOne(
  BuildContext context,
  List<_Option> options,
  Object? value,
  ValueChanged<String> onChanged, {
  String hint = '',
}) {
  final labels = <String, String>{};
  final counts = <String, int>{};
  for (final option in options) {
    counts.update(option.label, (x) => x + 1, ifAbsent: () => 1);
  }
  for (final option in options) {
    labels[counts[option.label] == 1
            ? option.label
            : '${option.label} · ${option.key}'] =
        option.key;
  }
  final selected = labels.entries
      .where((e) => e.value == value?.toString())
      .firstOrNull
      ?.key;
  return LayoutBuilder(
    builder: (context, box) => DwoChoice(
      options: labels.keys.toList(),
      value: selected ?? '',
      onSelected: (label) {
        if (labels[label] case final v?) onChanged(v);
      },
      width: box.maxWidth.clamp(155.0, 360.0),
      child: _fieldBox(
        context,
        selected ?? (hint.isEmpty ? context.tr('请选择') : hint),
        FLucideIcons.chevronDown,
        placeholder: selected == null,
      ),
    ),
  );
}

Widget _chips(
  BuildContext context,
  List<_Option> options,
  Iterable<String> chosen,
  ValueChanged<String> select, {
  bool cards = false,
  bool block = false,
}) {
  final d = context.dwo;
  Widget item(_Option opt) {
    final selected = chosen.contains(opt.key);
    return DwoAction(
      selected: selected,
      onPressed: () => select(opt.key),
      radius: DwoMetrics.rowRadius,
      child: Container(
        decoration: BoxDecoration(
          color: selected ? d.accent.withValues(alpha: .105) : d.inputFill,
          borderRadius: BorderRadius.circular(DwoMetrics.rowRadius),
          border: Border.all(color: selected ? d.accent : d.borderSoft),
        ),
        padding: EdgeInsets.symmetric(
          horizontal: cards ? 13 : 10,
          vertical: cards ? 11 : 6,
        ),
        child: _stack(
          [
            Text(
              opt.label,
              textAlign: block ? TextAlign.center : null,
              style: DwoText.bodySmall.copyWith(
                color: selected ? d.accent : d.textPrimary,
                fontWeight: selected ? FontWeight.w600 : null,
              ),
            ),
            if (opt.detail.isNotEmpty) _caption(context, opt.detail),
          ],
          align: block || cards
              ? CrossAxisAlignment.stretch
              : CrossAxisAlignment.start,
          gap: 3,
        ),
      ),
    );
  }

  final chips = options.map(item).toList();
  if (cards || block) {
    return _columns(chips, minWidth: cards ? 160 : 84, gap: 6);
  }
  return Wrap(spacing: 6, runSpacing: 6, children: chips);
}
