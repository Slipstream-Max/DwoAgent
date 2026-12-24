part of 'view.dart';

class _DashboardTable extends StatefulWidget {
  const _DashboardTable({required this.n, required this.c});
  final _Node n;
  final StandardUiController c;
  @override
  State<_DashboardTable> createState() => _DashboardTableState();
}

class _DashboardTableState extends State<_DashboardTable> {
  int? _sort;
  bool _desc = false;
  int _page = 0;
  @override
  void didUpdateWidget(_DashboardTable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.n.props['search'] != widget.n.props['search'] ||
        oldWidget.n.props['pageSize'] != widget.n.props['pageSize']) {
      _page = 0;
    }
    if (oldWidget.n.componentId != widget.n.componentId) {
      _page = 0;
      _sort = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.n, d = context.dwo;
    final cols = _nodes(n.props['columns']);
    if (cols.isEmpty) return _noData(context);
    final values = [
      for (final col in cols)
        if (const {
              'number',
              'delta',
              'bar',
              'progress',
            }.contains(col.props['kind']) ||
            col.props['total'] != null)
          [
            for (final raw in _items(col.props['values']))
              _chartNumber(raw) ?? raw,
          ]
        else
          _items(col.props['values']),
    ];
    final len = values.map((l) => l.length).reduce(math.max);
    final terms = n.stringOf('search').toLowerCase().trim();
    final group = cols.indexWhere(
      (col) => col.props['label'] == n.props['groupBy'],
    );
    final indices = [
      for (var i = 0; i < len; i++)
        if (terms.isEmpty ||
            values.any(
              (column) => _str(_at(column, i)).toLowerCase().contains(terms),
            ))
          i,
    ];
    Object? value(int column, int row) => _at(values[column], row);
    if (_sort case final index? when index < cols.length) {
      indices.sort((a, b) {
        final left = value(index, a), right = value(index, b);
        if (left == null && right != null) return 1;
        if (left != null && right == null) return -1;
        final cmp = left is num && right is num
            ? left.compareTo(right)
            : _str(left).toLowerCase().compareTo(_str(right).toLowerCase());
        return cmp == 0
            ? a.compareTo(b)
            : _desc
            ? -cmp
            : cmp;
      });
    }
    final groups = <String, List<int>>{};
    for (final i in indices) {
      final name = group < 0 ? '' : _label(value(group, i));
      (groups[name] ??= []).add(i);
    }
    final pageSize = _num(n.props['pageSize'], 10).round().clamp(1, 100);
    final pages = math.max(1, (indices.length / pageSize).ceil());
    final page = _page.clamp(0, pages - 1);
    final rows = groups.values
        .expand((e) => e)
        .skip(page * pageSize)
        .take(pageSize)
        .toList();
    final high = [
      for (final col in values)
        col.whereType<num>().fold<double>(
          0,
          (a, b) => math.max(a, b.abs().toDouble()),
        ),
    ];
    num? total(int j) {
      final mode = cols[j].props['total'];
      if (mode == null) return null;
      final numbers = indices.map((i) => value(j, i)).whereType<num>();
      if (numbers.isEmpty) return null;
      final sum = numbers.reduce((a, b) => a + b);
      return mode == 'average' ? sum / numbers.length : sum;
    }

    final widths = [
      for (final col in cols)
        switch (col.props['kind']) {
          'primary' || 'person' || 'link' => 132.0,
          'sparkline' || 'bar' || 'progress' || 'date' => 119.0,
          _ => 105.0,
        },
    ];
    return _stack([
      LayoutBuilder(
        builder: (_, box) {
          final minimum = widths.reduce((a, b) => a + b);
          final ratio = box.hasBoundedWidth
              ? math.max(.80, box.maxWidth / minimum)
              : 1.0;
          Widget row(Widget Function(int) cell, {bool header = false}) =>
              Container(
                decoration: BoxDecoration(
                  color: header ? d.rowFill : null,
                  borderRadius: header ? BorderRadius.circular(7) : null,
                  border: header
                      ? null
                      : Border(
                          bottom: BorderSide(
                            color: d.borderSoft,
                            width: DwoMetrics.hairlineOf(context),
                          ),
                        ),
                ),
                child: Row(
                  children: [
                    for (var j = 0; j < cols.length; j++)
                      SizedBox(
                        width: widths[j] * ratio,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 9,
                          ),
                          child: cell(j),
                        ),
                      ),
                  ],
                ),
              );
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            primary: false,
            child: SizedBox(
              width: minimum * ratio + .001,
              child: _stack([
                row(
                  (j) => DwoAction(
                    onPressed: () => setState(() {
                      _desc = _sort == j ? !_desc : false;
                      _sort = j;
                      _page = 0;
                    }),
                    child: Row(
                      spacing: 4,
                      children: [
                        Expanded(
                          child: Text(
                            cols[j].stringOf('label'),
                            style: DwoText.fieldLabel.copyWith(
                              color: d.textPrimary,
                            ),
                          ),
                        ),
                        Icon(
                          _sort == j
                              ? (_desc
                                    ? FLucideIcons.arrowDown
                                    : FLucideIcons.arrowUp)
                              : FLucideIcons.chevronsUpDown,
                          size: 13,
                          color: _sort == j ? d.accent : d.textSecondary,
                        ),
                      ],
                    ),
                  ),
                  header: true,
                ),
                for (final (pos, i) in rows.indexed) ...[
                  if (group >= 0 &&
                      (pos == 0 ||
                          value(group, i) != value(group, rows[pos - 1])))
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 12, 8, 2),
                      child: Text(
                        '${_label(value(group, i))}  ·  ${groups[_label(value(group, i))]!.length}',
                        style: DwoText.fieldLabel.copyWith(
                          color: d.textSecondary,
                        ),
                      ),
                    ),
                  row((j) => _cell(context, cols[j], value(j, i), high[j])),
                ],
                if (n.props['totals'] == true &&
                    indices.isNotEmpty &&
                    cols.any((col) => col.props['total'] != null))
                  row(
                    (j) => Text(
                      cols[j].props['total'] != null
                          ? formatMetric(total(j), cols[j].props['format'])
                          : j == 0
                          ? context.tr('合计')
                          : '',
                      style: DwoText.fieldLabel.copyWith(
                        color: d.textPrimary,
                        fontFeatures: _figures,
                      ),
                    ),
                    header: true,
                  ),
              ], gap: 0),
            ),
          );
        },
      ),
      if (rows.isEmpty) _noData(context),
      if (pages > 1)
        Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 7,
          children: [
            _caption(
              context,
              '${page * pageSize + 1}–${page * pageSize + rows.length} / ${indices.length}',
            ),
            DwoIconButton.small(
              icon: FLucideIcons.chevronLeft,
              semanticLabel: context.tr('上一页'),
              onPressed: page <= 0
                  ? null
                  : () => setState(() => _page = page - 1),
            ),
            DwoIconButton.small(
              icon: FLucideIcons.chevronRight,
              semanticLabel: context.tr('下一页'),
              onPressed: page >= pages - 1
                  ? null
                  : () => setState(() => _page = page + 1),
            ),
          ],
        ),
    ], gap: 6);
  }

  Widget _cell(BuildContext context, _Node col, Object? v, double high) {
    final d = context.dwo, p = col.props, kind = p['kind'], f = p['format'];
    final numValue = kitNumber(v);
    final value = formatMetric(v, f);
    final base = DwoText.bodySmall.copyWith(
      color: d.textPrimary,
      fontFeatures: _figures,
    );
    if (v == null) return _caption(context, '—');
    switch (kind) {
      case 'badge':
        final tones = p['tones'];
        return Align(
          alignment: Alignment.centerLeft,
          child: _tag(
            context,
            value,
            color: _color(
              context,
              tones is Map ? tones[value] : null,
              d.textSecondary,
            ),
          ),
        );
      case 'chip':
        return Wrap(
          spacing: 3,
          runSpacing: 3,
          children: [for (final s in _strings(v)) _tag(context, s)],
        );
      case 'delta':
        if (numValue == null) break;
        return Text(
          f == 'percent'
              ? '${_signed(numValue)} pp'
              : _signed(numValue, f ?? 'percent'),
          style: base.copyWith(
            color: _movement(context, numValue, p['goodWhen']),
          ),
        );
      case 'bar':
      case 'progress':
        return _stack([
          Text(
            formatMetric(v, f ?? (kind == 'progress' ? 'percent' : null)),
            style: base,
          ),
          _meter(
            context,
            _num(v).abs(),
            kind == 'progress' ? 100 : high,
            _num(v) < 0 ? d.danger : d.accent,
          ),
        ], gap: 1);
      case 'states':
        return _states(context, _items(v));
      case 'sparkline':
        return _spark(context, _items(v), height: 24);
      case 'link':
        final uri = Uri.tryParse(value);
        if (uri != null &&
            const ['https', 'http'].contains(uri.scheme) &&
            uri.host.isNotEmpty) {
          return DwoAction(
            onPressed: () => unawaited(
              widget.c.runAction(ui.ActionValue('OpenUrl', [value])),
            ),
            child: Text(
              value.replaceFirst(RegExp('^https?://'), ''),
              style: base.copyWith(color: d.accent),
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
            ),
          );
        }
      case 'person':
        final initials = value
            .trim()
            .split(RegExp(r'\s+'))
            .take(2)
            .map((s) => s.characters.take(1).toString())
            .join()
            .toUpperCase();
        return Row(
          spacing: 6,
          children: [
            Container(
              width: 24,
              height: 24,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: d.accent.withValues(alpha: .12),
              ),
              child: FittedBox(
                child: _caption(context, initials, color: d.accent),
              ),
            ),
            Expanded(child: Text(value, style: base)),
          ],
        );
      case 'date':
        final date = DateTime.tryParse(value);
        if (date != null) {
          final time = value.length > 10;
          final en = DwoL10n.of(context).isEnglish;
          final pattern = en ? 'MMM d' : 'M月d日';
          return Text(
            DateFormat(
              time ? '$pattern HH:mm' : pattern,
              'en_US',
            ).format(date.toLocal()),
            style: base,
          );
        }
      case 'primary':
        return Text(value, style: base.copyWith(fontWeight: FontWeight.w600));
    }
    return Text(value, style: base);
  }
}
