part of 'view.dart';

// CSV fields arrive as strings. Keep codes and year columns available as
// labels, and never turn a missing sample into a zero.
final _metricLiteral = RegExp(
  r'^([+\-−]?)[$€£¥₹]?\s*((?:\d+|\d{1,3}(?:,\d{3})+|\d{1,2}(?:,\d\d)+,\d{3})(?:\.\d+)?)\s*([kKmMbB%]?)$',
);
num? _chartNumber(Object? input) {
  if (input is num) return input.isFinite ? input : null;
  if (input is! String) return null;
  final text = input.trim();
  final plain = double.tryParse(text);
  if (plain != null) return plain.isFinite ? plain : null;
  final match = _metricLiteral.firstMatch(text);
  if (match == null) return null;
  final sign = const {'-', '−'}.contains(match[1]) ? -1 : 1;
  final unit = switch (match[3]?.toLowerCase()) {
    'k' => 1e3,
    'm' => 1e6,
    'b' => 1e9,
    _ => 1,
  };
  final value = double.parse(match[2]!.replaceAll(',', '')) * sign * unit;
  return value.isFinite ? value : null;
}

({String category, List<String> measures}) _recordColumns(
  List<Map> rows,
  Map<String, Object?> props,
) {
  final columns = {for (final row in rows) ...row.keys.whereType<String>()};
  final text = rows.first.keys.whereType<String>().where(
    (k) => rows.first[k] is String,
  );
  const blank = {'', 'n/a', '-', '—', '–'};
  final asNumber = <String, bool>{};
  bool numeric(String k) => asNumber.putIfAbsent(k, () {
    var any = false;
    for (final row in rows) {
      final v = row[k];
      if (v == null || blank.contains(_str(v).trim().toLowerCase())) continue;
      if (_chartNumber(v) == null) return false;
      any = true;
    }
    return any;
  });
  final x =
      props['x']?.toString() ??
      text.where((k) => !numeric(k)).firstOrNull ??
      text.firstOrNull ??
      columns.firstOrNull ??
      '';
  final explicit = _strings(props['series']);
  if (explicit.isNotEmpty) return (category: x, measures: explicit);
  final numbers = <String>[], strings = <String>[], ids = <String>[];
  final code = RegExp(r'^(?:0\d|\d{7,}$)');
  final year = RegExp(r'^(?:19|20)\d{2}$');
  for (final k in columns) {
    if (k == x) continue;
    if (rows.any((r) => r[k] is num)) {
      numbers.add(k);
    } else if (numeric(k)) {
      final values = rows
          .map((r) => _str(r[k]).trim())
          .where((v) => !blank.contains(v.toLowerCase()));
      if (values.any(code.hasMatch) || values.every(year.hasMatch)) {
        ids.add(k);
      } else {
        strings.add(k);
      }
    }
  }
  return (
    category: x,
    measures: numbers.isEmpty && strings.isEmpty
        ? ids
        : [...numbers, ...strings],
  );
}

/// Intelligent UI provides records. Dashboard provides named columns. They
/// converge on the same painter, legend, hit testing and overlay.
Widget _intelligentChart(
  BuildContext context,
  _Node n,
  StandardUiController c,
) {
  final p = n.props;
  final rows = _items(p['data']).whereType<Map>().toList();
  if (rows.isEmpty || rows.first.isEmpty) return _noData(context);
  final type = n.stringOf('type', 'line');
  final (category: x, measures: keys) = _recordColumns(rows, p);
  if (keys.isEmpty) return _noData(context);
  final labels = [for (final row in rows) _str(row[x])];
  final props = <String, Object?>{
    'labels': labels,
    'type': type,
    'stacked': p['stacked'],
  };
  var kind = 'TimeSeries';
  if (type == 'pie' || type == 'donut') {
    kind = 'Donut';
    props['values'] = [for (final row in rows) _chartNumber(row[keys.first])];
    props['display'] = p['format'];
  } else if (type == 'scatter') {
    kind = 'Scatter';
    props.addAll({
      'labels': [
        for (final k in keys)
          for (final row in rows) '$k · ${row[x]}',
      ],
      'xs': [
        for (final _ in keys)
          for (final row in rows) _chartNumber(row[x]),
      ],
      'ys': [
        for (final k in keys)
          for (final row in rows) _chartNumber(row[k]),
      ],
      'groups': [
        for (final k in keys)
          for (final _ in rows) k,
      ],
      'xLabel': x,
      'yLabel': keys.join(' / '),
    });
  } else {
    props['series'] = [
      for (final k in keys)
        _Node('Series', {
          'name': k,
          'values': [for (final row in rows) _chartNumber(row[k])],
        }, n.statementId),
    ];
  }
  return _Plot(
    n: _Node(kind, props, n.statementId),
    c: c,
    height: _num(p['height'], 232).clamp(110, 800),
  );
}

typedef _TipLine = ({Color color, String name, String value});
typedef _Hit = ({
  Rect rect,
  Path? shape,
  String label,
  List<_TipLine> rows,
  int? index,
});
typedef _Scene = void Function(_Drawing drawing);
_TipLine _tip(Color color, String key, String value) =>
    (color: color, name: key, value: value);

/// A single, bounded canvas. Hot regions are built from the actual paint
/// geometry, so resizing a pane doesn't leave an independent hit-test scale.
class _ChartCanvas extends StatefulWidget {
  const _ChartCanvas({
    required this.height,
    required this.draw,
    required this.description,
    this.onHover,
    this.highlight,
  });
  final double height;
  final _Scene draw;
  final String description;
  final ValueChanged<int?>? onHover;
  final int? highlight;
  @override
  State<_ChartCanvas> createState() => _ChartCanvasState();
}

class _ChartCanvasState extends State<_ChartCanvas> {
  final _hits = <_Hit>[];
  final _tip = ValueNotifier<(_Hit, Offset)?>(null);

  @override
  void didUpdateWidget(_ChartCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_tip.value == null) return;
    // A live sample or a resize can change what is under a stationary
    // pointer. Geometry for the new series is only available after paint.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final point = _tip.value?.$2;
      if (point != null) _select(point);
    });
  }

  @override
  void dispose() {
    _tip.dispose();
    super.dispose();
  }

  _Hit? _find(Offset point) {
    for (final h in _hits.reversed) {
      if (h.rect.contains(point) &&
          (h.shape == null || h.shape!.contains(point))) {
        return h;
      }
    }
    return null;
  }

  void _select(Offset? point) {
    final next = point == null ? null : _find(point);
    final prev = _tip.value?.$1.index;
    _tip.value = next == null ? null : (next, point!);
    if (prev != next?.index) widget.onHover?.call(next?.index);
  }

  @override
  Widget build(BuildContext context) {
    final d = context.dwo;
    return Semantics(
      label: widget.description,
      child: SizedBox(
        height: widget.height,
        width: double.infinity,
        child: MouseRegion(
          onHover: (e) => _select(e.localPosition),
          onExit: (_) => _select(null),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (e) => _select(e.localPosition),
            onTapCancel: () => _select(null),
            onHorizontalDragUpdate: (e) => _select(e.localPosition),
            child: Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.none,
              children: [
                RepaintBoundary(
                  child: CustomPaint(
                    painter: _ScenePainter(
                      widget.draw,
                      _hits,
                      _palette(context),
                      d.textPrimary,
                      d.textSecondary,
                      d.borderSoft,
                      d.surface,
                      widget.highlight,
                    ),
                  ),
                ),
                ValueListenableBuilder(
                  valueListenable: _tip,
                  builder: (_, selection, _) {
                    if (selection == null) return const SizedBox.shrink();
                    final (hit, where) = selection;
                    return Stack(
                      clipBehavior: Clip.none,
                      fit: StackFit.expand,
                      children: [
                        if (hit.rect.width < 60 &&
                            hit.rect.height > widget.height * .62)
                          Positioned(
                            left: hit.rect.center.dx,
                            top: hit.rect.top,
                            height: hit.rect.height,
                            width: 1,
                            child: ColoredBox(color: d.border),
                          ),
                        _ChartPointTip(
                          anchor: where,
                          plotHeight: widget.height,
                          label: hit.label,
                          rows: hit.rows,
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ScenePainter extends CustomPainter {
  _ScenePainter(
    this.draw,
    this.hits,
    this.palette,
    this.ink,
    this.muted,
    this.grid,
    this.surface,
    this.selected,
  );
  final _Scene draw;
  final List<_Hit> hits;
  final List<Color> palette;
  final Color ink, muted, grid, surface;
  final int? selected;
  @override
  void paint(Canvas canvas, Size size) {
    hits.clear();
    if (size.width < 24 || size.height < 12) return;
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    draw(_Drawing(canvas, size, this));
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ScenePainter old) => true;
}

class _Drawing {
  _Drawing(this.canvas, this.size, this.theme);
  final Canvas canvas;
  final Size size;
  final _ScenePainter theme;
  double get w => size.width;
  double get h => size.height;
  Color get muted => theme.muted;
  Color get ink => theme.ink;
  Color get grid => theme.grid;
  Color get surface => theme.surface;
  Color color(int i) => theme.palette[i % theme.palette.length];
  Color movement(num dx, Object? goodWhen) => dx == 0 || goodWhen == 'neutral'
      ? muted
      : (dx > 0) == (goodWhen != 'down')
      ? color(1)
      : color(3);
  void hit(
    Rect rect,
    String label,
    List<_TipLine> rows, {
    Path? path,
    int? index,
  }) {
    theme.hits.add((
      rect: rect,
      label: label,
      rows: rows,
      shape: path,
      index: index,
    ));
  }

  void rect(Rect box, Color color, {double radius = 3}) {
    if (box.width <= 0 || box.height <= 0 || !box.isFinite) return;
    canvas.drawRRect(
      RRect.fromRectAndRadius(box, Radius.circular(radius)),
      Paint()..color = color,
    );
  }

  void line(
    Offset a,
    Offset b,
    Color color, {
    double width = 1,
    bool dashed = false,
  }) {
    if (!a.isFinite || !b.isFinite) return;
    final pen = Paint()
      ..color = color
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round;
    if (!dashed) {
      canvas.drawLine(a, b, pen);
      return;
    }
    final d = (b - a).distance;
    if (d <= 0) return;
    for (var s = 0.0; s < math.min(10000, d); s += 7) {
      canvas.drawLine(
        Offset.lerp(a, b, s / d)!,
        Offset.lerp(a, b, math.min(1.0, (s + 4) / d))!,
        pen,
      );
    }
  }

  void dot(Offset center, double r, Color color, {bool ring = false}) {
    if (!center.isFinite || !r.isFinite) return;
    canvas.drawCircle(center, r, Paint()..color = color);
    if (ring) {
      canvas.drawCircle(center, math.max(0, r - 1.8), Paint()..color = surface);
    }
  }

  void point(Offset center, double r, Color color, int index) {
    final style = index % 4;
    if (style == 0) {
      dot(center, r, color);
      return;
    }
    if (style == 1) {
      rect(
        Rect.fromCenter(center: center, width: 1.74 * r, height: 1.74 * r),
        color,
        radius: 1.5,
      );
      return;
    }
    final shape = Path();
    final sides = style == 2 ? 3 : 4;
    for (var j = 0; j < sides; j++) {
      final o =
          center +
          Offset.fromDirection(
            -math.pi / 2 + math.pi * 2 * j / sides,
            1.15 * r,
          );
      if (j == 0) {
        shape.moveTo(o.dx, o.dy);
      } else {
        shape.lineTo(o.dx, o.dy);
      }
    }
    canvas.drawPath(shape..close(), Paint()..color = color);
  }

  void text(
    String value,
    double x,
    double y, {
    double width = 150,
    Color? color,
    double align = 0,
    bool strong = false,
    bool large = false,
  }) {
    if (value.isEmpty || width < 2 || !x.isFinite || !y.isFinite) return;
    final style = (large ? DwoText.rowTitle : DwoText.hint).copyWith(
      color: color ?? muted,
      fontFeatures: _figures,
      fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
    );
    final tp = TextPainter(
      text: TextSpan(text: value, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: width);
    canvas.save();
    canvas.clipRect(
      Rect.fromLTWH(x - width * align, y - tp.height / 2, width, tp.height + 1),
    );
    tp.paint(canvas, Offset(x - tp.width * align, y - tp.height / 2));
    canvas.restore();
    tp.dispose();
  }
}

class _Plot extends StatefulWidget {
  const _Plot({
    required this.n,
    required this.c,
    this.height,
    this.compact = false,
  });
  final _Node n;
  final StandardUiController c;
  final double? height;
  final bool compact;
  @override
  State<_Plot> createState() => _PlotState();
}

class _PlotState extends State<_Plot> {
  final _hidden = <String>{};
  bool? _start;
  @override
  void didUpdateWidget(_Plot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.n.component != widget.n.component ||
        oldWidget.n.statementId != widget.n.statementId) {
      _hidden.clear();
      _start = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.n, p = n.props, kind = n.component, c = widget.c;
    final palette = _palette(context), d = context.dwo;
    final grouped = kind == 'Scatter';
    final time = kind == 'TimeSeries' || kind == 'Bars';
    final parts = const {
      'Donut',
      'SegmentedBar',
      'Split',
      'Treemap',
    }.contains(kind);
    final series = _nodes(p[kind == 'Funnel' ? 'segments' : 'series']);
    final labels = _strings(p['labels']);
    final groups = _strings(p['groups']).toSet().toList();
    final horizontal = kind == 'Bars' && p['orientation'] != 'vertical';
    final legend = grouped || kind == 'Treemap' && groups.isNotEmpty
        ? groups
        : time || kind == 'Funnel'
        ? [for (final s in series) s.stringOf('name')]
        : parts
        ? _partData(n).map((e) => e.name).toList()
        : <String>[];
    final compare = c.compare;
    final compTitle = c.compareLabel.isEmpty
        ? context.tr('上一周期')
        : c.compareLabel;
    final start = _start ?? p['basis'] == 'start';
    final local = _PlotLabels.of(context);
    final tall =
        horizontal ||
        const {
          'Dumbbell',
          'Intervals',
          'Distribution',
          'Leaderboard',
          'Funnel',
        }.contains(kind);
    final rowHeight = horizontal && series.length > 1 && p['stacked'] != true
        ? 48.0
        : 38.0;
    final height =
        widget.height ??
        switch (kind) {
          'Split' => 16.0,
          'SegmentedBar' => 27.0,
          'Flow' => _ChartHeight.of(context) ?? 305.0,
          _ when tall => math.max(
            _ChartHeight.of(context) ?? 80.0,
            math.min(
                      labels.length,
                      kind == 'Leaderboard'
                          ? _num(
                              p['limit'],
                              labels.length.toDouble(),
                            ).clamp(1, 4096)
                          : 4096,
                    ) *
                    rowHeight +
                33,
          ),
          _ => _ChartHeight.of(context) ?? 242.0,
        };
    final hidden = Set<String>.of(_hidden);
    final plot = _ChartCanvas(
      height: height,
      description: [kind, ...labels.take(20), ...legend.take(20)].join(' · '),
      draw: (g) {
        switch (kind) {
          case 'TimeSeries':
          case 'Bars':
            _seriesPlot(g, n, hidden, compare, compTitle, horizontal);
          case 'Scatter':
            _scatter(g, n, hidden);
          case 'Dumbbell':
          case 'Distribution':
          case 'Intervals':
          case 'Leaderboard':
            _comparison(g, n, local);
          case 'Waterfall':
            _waterfall(g, n, local);
          case 'Funnel':
            _funnel(g, n, start, compare, compTitle, local);
          case 'Flow':
            _sankey(g, n, compare, compTitle, local);
          default:
            _composition(g, n, hidden, compare, compTitle, local);
        }
      },
    );
    if (labels.isEmpty && kind != 'Flow' || time && series.isEmpty) {
      return _noData(context);
    }
    final cap = _ChartHeight.of(context) ?? 362.0;
    final noXY = grouped
        ? [
            for (var i = 0; i < labels.length; i++)
              if (_at(_items(p['xs']), i) == null ||
                  _at(_items(p['ys']), i) == null)
                labels[i],
          ]
        : <String>[];
    return _stack([
      if (kind == 'Funnel')
        _chips(
          context,
          [
            (key: 'step', label: context.tr('逐步转化'), detail: ''),
            (key: 'start', label: context.tr('从首步算'), detail: ''),
          ],
          [start ? 'start' : 'step'],
          (v) => setState(() => _start = v == 'start'),
        ),
      if (!widget.compact &&
          legend.isNotEmpty &&
          legend.length <= 32 &&
          kind != 'Split')
        Wrap(
          spacing: 12,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final (i, name) in legend.indexed)
              DwoAction(
                selected: !hidden.contains(name),
                onPressed: kind == 'Funnel'
                    ? null
                    : () => setState(() {
                        if (!_hidden.remove(name) &&
                            legend.any(
                              (e) => e != name && !_hidden.contains(e),
                            )) {
                          _hidden.add(name);
                        }
                      }),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 6,
                    children: [
                      Container(
                        width: 9,
                        height: 9,
                        decoration: BoxDecoration(
                          color: hidden.contains(name)
                              ? d.border
                              : palette[i % palette.length],
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                      Flexible(
                        child: _caption(
                          context,
                          name,
                          color: hidden.contains(name)
                              ? d.textSecondary
                              : d.textPrimary,
                          lines: 1,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (compare && series.any((e) => e.props['previous'] != null))
              _caption(context, '┄  $compTitle'),
          ],
        ),
      if (tall && height > cap)
        SizedBox(
          height: cap,
          child: SingleChildScrollView(primary: false, child: plot),
        )
      else
        plot,
      if (noXY.isNotEmpty)
        _caption(
          context,
          '${context.tr('暂无数据')} · ${noXY.join('、')}',
          lines: 2,
        ),
      if (parts && kind != 'Split' && kind != 'Treemap')
        _shares(context, n, hidden),
      if (kind == 'Bars' && p['diverging'] != null)
        Wrap(
          spacing: 12,
          children: [
            for (final (i, s) in _strings(p['diverging']).indexed)
              _tag(
                context,
                s,
                color: _movement(context, i == 0 ? 1 : -1, p['goodWhen']),
              ),
          ],
        ),
    ], gap: 8);
  }
}

class _PlotLabels {
  _PlotLabels.of(BuildContext context)
    : before = context.tr('之前'),
      after = context.tr('之后'),
      total = context.tr('合计'),
      change = context.tr('变化'),
      share = context.tr('占比'),
      baseline = context.tr('基准线'),
      loss = context.tr('流失'),
      other = context.tr('其他');
  final String before, after, total, change, share, baseline, loss, other;
}
