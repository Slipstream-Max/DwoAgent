part of 'view.dart';

Widget _dashboard(
  BuildContext context,
  String name,
  _Node n,
  StandardUiController c,
  _Render render,
) {
  final p = n.props, d = context.dwo;
  List<_Node> nodes(String key) => _nodes(p[key]);
  List<Widget> list(String key) => nodes(key).map(render).toList();
  if (boundProps.containsKey(name)) return _filter(context, n, c);
  switch (name) {
    case 'Dashboard':
      return _stack(list('children'), gap: 16);
    case 'Section':
      return _stack([
        _stack([
          Text(
            n.stringOf('title'),
            style: DwoText.sectionTitle.copyWith(color: d.textPrimary),
          ),
          if (n.stringOf('description').isNotEmpty)
            Text(
              n.stringOf('description'),
              style: DwoText.bodySmall.copyWith(color: d.textSecondary),
            ),
        ], gap: 3),
        ...list('rows'),
      ], gap: 12);
    case 'FilterBar':
      return _columns(list('filters'), minWidth: 208, gap: 10);
    case 'Row':
      return _dashboardRow(context, n, render);
    case 'Card':
      return _boardCard(context, n, render);
    case 'Kpis':
      return _columns(
        list('items'),
        minWidth: 155,
        columns: 6,
        equalHeight: true,
      );
    case 'Kpi':
    case 'Stat':
    case 'KeyValue':
      return _summaryMetric(context, n, render);
    case 'KeyValues':
      return _stack(list('rows'), gap: 11);
    case 'Progress':
    case 'Goal':
      return _goal(context, n, c);
    case 'States':
      return _states(context, _items(p['states']));
    case 'Trend':
      return _spark(
        context,
        _items(p['values']),
        previous: c.compare ? _items(p['previous']) : const [],
        height: 40,
      );
    case 'Table':
      return _DashboardTable(n: n, c: c);
    case 'StatusTimeline':
    case 'Heatmap':
    case 'Cohorts':
      return _Matrix(n: n);
    case 'PointMap':
    case 'GeoMap':
      return _MapChart(n: n, c: c);
    case 'SmallMultiples':
      final series = nodes('series');
      return _columns(
        [
          for (final s in series)
            _stack([
              Text(
                s.stringOf('name'),
                style: DwoText.fieldLabel.copyWith(color: d.textPrimary),
              ),
              _Plot(
                n: _Node('TimeSeries', {
                  ...p,
                  'series': [s],
                }, s.statementId),
                c: c,
                height: 142,
                compact: true,
              ),
            ], gap: 5),
        ],
        columns: _num(p['columns'], 2).toInt(),
        minWidth: 196,
        gap: 16,
      );
    default:
      return _Plot(n: n, c: c);
  }
}

const _spans = {
  'quarter': 3,
  'third': 4,
  'half': 6,
  'two-thirds': 8,
  'three-quarters': 9,
  'full': 12,
};

Widget _dashboardRow(BuildContext context, _Node n, _Render render) {
  final cards = _nodes(n.props['items']);
  final kinds = {
    for (final card in cards)
      for (final e in _nodes(card.props['content'])) e.component,
  };
  final automatic = kinds.any({'Flow', 'GeoMap'}.contains)
      ? 560.0
      : kinds.any({'PointMap', 'Cohorts'}.contains)
      ? 480.0
      : kinds.every({'Stat', 'KeyValues', 'SegmentedBar', 'Goal'}.contains)
      ? 320.0
      : 400.0;
  final h =
      kinds.contains('Table') ||
          (n.props['height'] == null &&
              kinds.every(
                {
                  'GeoMap',
                  'PointMap',
                  'Cohorts',
                  'Heatmap',
                  'StatusTimeline',
                  'KeyValues',
                  'Goal',
                  'Stat',
                  'SegmentedBar',
                }.contains,
              ))
      ? null
      : _num(n.props['height'], automatic).clamp(240.0, 640.0);
  return LayoutBuilder(
    builder: (context, b) {
      const gap = 12.0;
      final width = b.hasBoundedWidth ? b.maxWidth : 560.0;
      final cell = (width + gap) / 12;
      final spans = [
        for (final card in cards)
          _spans[card.props['width']] ?? (cards.length == 1 ? 12 : 6),
      ];
      // A narrow pane stacks a whole row, avoiding a stranded half-width card.
      final narrow = spans.any((span) => span * cell - gap < 238);
      if (!narrow && cards.length > 1 && spans.reduce((a, b) => a + b) == 12) {
        return _levelRow([
          for (final (i, card) in cards.indexed)
            (
              math.max(0.0, spans[i] * cell - gap),
              _boardCard(context, card, render, height: h),
            ),
        ], gap);
      }
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final (index, card) in cards.indexed)
            SizedBox(
              width: narrow ? width : math.max(0, spans[index] * cell - gap),
              child: _boardCard(
                context,
                card,
                render,
                height: narrow && n.props['height'] == null ? null : h,
              ),
            ),
        ],
      );
    },
  );
}

class _ChartHeight extends InheritedWidget {
  const _ChartHeight(this.height, {required super.child});
  final double height;
  static double? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ChartHeight>()?.height;
  @override
  bool updateShouldNotify(_ChartHeight oldWidget) => height != oldWidget.height;
}

Widget _boardCard(
  BuildContext context,
  _Node card,
  _Render render, {
  double? height,
}) {
  final d = context.dwo;
  final sub = card.stringOf('subtitle'), title = card.stringOf('title');
  final controls = _nodes(card.props['controls']);
  final content = _nodes(card.props['content']);
  final hasStat = content.any((e) => e.component == 'Stat');
  final body = _stack([
    if (title.isNotEmpty || sub.isNotEmpty)
      _stack([
        if (title.isNotEmpty)
          Text(title, style: DwoText.tileTitle.copyWith(color: d.textPrimary)),
        if (sub.isNotEmpty) _caption(context, sub),
      ], gap: 3),
    if (controls.isNotEmpty)
      _columns(controls.map(render).toList(), minWidth: 130, gap: 8),
    for (final item in content) render(item),
  ], gap: 12);
  return DwoGlassCard(
    padding: const EdgeInsets.all(14),
    child: height == null
        ? body
        : ConstrainedBox(
            constraints: BoxConstraints(minHeight: height - 28),
            child: _ChartHeight(
              (height -
                      106 -
                      (sub.isEmpty ? 0 : 20) -
                      (controls.isEmpty ? 0 : 56) -
                      (hasStat ? 52 : 0))
                  .clamp(124, 520),
              child: body,
            ),
          ),
  );
}

Color _movement(BuildContext context, num value, Object? goodWhen) {
  final d = context.dwo;
  if (value == 0 || goodWhen == 'neutral') return d.textSecondary;
  return (value > 0) == (goodWhen != 'down') ? d.chatDiffAddText : d.danger;
}

String _signed(num value, [Object? format]) =>
    '${value > 0 ? '+' : ''}${formatMetric(value, format)}';
Widget? _delta(
  BuildContext context,
  Object? current,
  Object? previous,
  Object? goodWhen, {
  Object? format,
}) {
  final a = kitNumber(current), b = kitNumber(previous);
  if (a == null || b == null) return null;
  final diff = a - b;
  final kind = format is Map ? format['type'] : format;
  final text = switch (kind) {
    'ratio' => '${_signed(diff * 100)} pp',
    'percent' => '${_signed(diff)} pp',
    _ when b == 0 => _signed(diff, format),
    _ => _signed(100 * diff / b.abs(), 'percent'),
  };
  return _tag(context, text, color: _movement(context, diff, goodWhen));
}

Widget _summaryMetric(BuildContext context, _Node n, _Render render) {
  final p = n.props, d = context.dwo;
  final title = n.stringOf('label'),
      small = n.component == 'KeyValue',
      kpi = n.component == 'Kpi';
  final chart = n.nodeOf('chart');
  final delta = _delta(
    context,
    p['value'],
    p['previous'],
    p['goodWhen'],
    format: p['format'],
  );
  final val = Text(
    formatMetric(p['value'], p['format']),
    style: (small ? DwoText.rowTitle : DwoText.pageTitle).copyWith(
      color: d.textPrimary,
      fontFeatures: _figures,
    ),
  );
  final value = Wrap(
    spacing: 7,
    runSpacing: 4,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      if (p['tone'] != null)
        DecoratedBox(
          decoration: BoxDecoration(
            color: _color(context, p['tone']),
            shape: BoxShape.circle,
          ),
          child: const SizedBox.square(dimension: 7),
        ),
      val,
      ?delta,
    ],
  );
  if (small) {
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: 4,
      children: [
        Text(title, style: DwoText.bodySmall.copyWith(color: d.textSecondary)),
        value,
      ],
    );
  }
  final body = _stack([
    if (title.isNotEmpty)
      Text(title, style: DwoText.bodySmall.copyWith(color: d.textSecondary)),
    value,
    if (n.stringOf('hint').isNotEmpty) _caption(context, n.stringOf('hint')),
    if (chart != null)
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: SizedBox(
          height: 40,
          child: Align(
            alignment: Alignment.centerLeft,
            child: chart.component == 'Progress'
                ? _meter(
                    context,
                    _num(p['value']),
                    _num(chart.props['target']),
                    d.accent,
                  )
                : render(chart),
          ),
        ),
      ),
  ], gap: 4);
  return kpi
      ? DwoGlassCard(padding: const EdgeInsets.all(13), child: body)
      : body;
}

Widget _meter(
  BuildContext context,
  double value,
  double target,
  Color color, {
  double? previous,
  double? pace,
}) {
  final top = math.max(
    .0000001,
    math.max(value, math.max(target, previous ?? 0)),
  );
  final d = context.dwo;
  return LayoutBuilder(
    builder: (_, box) {
      final width = box.hasBoundedWidth ? box.maxWidth : 160.0;
      Widget marker(double at, Color color) => Positioned(
        left: (at / top * width - 1).clamp(0, math.max(0.0, width - 2)),
        top: 0,
        bottom: 0,
        child: ColoredBox(color: color, child: const SizedBox(width: 2)),
      );
      return SizedBox(
        width: width,
        height: 14,
        child: Stack(
          alignment: Alignment.centerLeft,
          children: [
            Container(
              height: 7,
              decoration: BoxDecoration(
                color: d.borderSoft,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            FractionallySizedBox(
              widthFactor: (value / top).clamp(0, 1),
              child: Container(
                height: 7,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
            if (previous != null) marker(previous, d.textSecondary),
            if (pace != null) marker(target * pace, d.textPrimary),
            if (value > target) marker(target, d.textPrimary),
          ],
        ),
      );
    },
  );
}

Widget _goal(BuildContext context, _Node n, StandardUiController c) {
  final d = context.dwo, p = n.props;
  final value = _num(p['value']),
      target = _num(p['target']),
      down = p['goodWhen'] == 'down';
  final pace = kitNumber(p['pace'])?.toDouble().clamp(0.0, 1.0);
  final diff = value - target;
  final good = down ? diff <= 0 : diff >= 0;
  final behind =
      pace != null && (down ? value > target * pace : value < target * pace);
  final color = good
      ? d.chatDiffAddText
      : down && diff > 0
      ? d.danger
      : behind
      ? d.warning
      : d.accent;
  return _stack([
    Wrap(
      alignment: WrapAlignment.spaceBetween,
      spacing: 8,
      runSpacing: 3,
      children: [
        Text(
          n.stringOf('label'),
          style: DwoText.fieldLabel.copyWith(color: d.textPrimary),
        ),
        Text(
          '${formatMetric(value, p['format'])} / ${formatMetric(target, p['format'])}',
          style: DwoText.bodySmall.copyWith(
            color: d.textPrimary,
            fontFeatures: _figures,
          ),
        ),
      ],
    ),
    _meter(
      context,
      value,
      target,
      color,
      pace: pace,
      previous: c.compare ? kitNumber(p['previous'])?.toDouble() : null,
    ),
    Wrap(
      alignment: WrapAlignment.spaceBetween,
      spacing: 6,
      children: [
        _caption(
          context,
          target == 0 ? '—' : formatMetric(value / target, 'ratio'),
          color: color,
        ),
        if (diff > 0)
          _caption(
            context,
            '${context.tr('超出')} ${formatMetric(diff, p['format'])}',
            color: color,
          )
        else if (pace != null)
          _caption(
            context,
            '${context.tr('预期进度')} ${formatMetric(pace, 'ratio')}',
          ),
      ],
    ),
  ], gap: 5);
}

Widget _states(BuildContext context, List items) {
  if (items.isEmpty) return _noData(context);
  return Row(
    spacing: items.length > 28 ? 0 : 2,
    children: [
      for (final state in items)
        Expanded(
          child: Container(
            height: 10,
            decoration: BoxDecoration(
              color: _color(context, state, context.dwo.borderSoft),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
    ],
  );
}
