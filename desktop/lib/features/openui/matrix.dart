part of 'view.dart';

/// Sparse input. A missing observation stays empty, even when a later
/// observation for the same row is present.
class _Matrix extends StatefulWidget {
  const _Matrix({required this.n});
  final _Node n;
  @override
  State<_Matrix> createState() => _MatrixState();
}

class _MatrixState extends State<_Matrix> {
  String? _mode;
  @override
  Widget build(BuildContext context) {
    final n = widget.n, d = context.dwo, p = n.props;
    final status = n.component == 'StatusTimeline',
        cohort = n.component == 'Cohorts';
    final rowNames = _strings(
      p[status
          ? 'labels'
          : cohort
          ? 'cohorts'
          : 'rows'],
    );
    final columnNames = _strings(p[cohort || status ? 'periods' : 'columns']);
    final values = _items(p[status ? 'states' : 'values']),
        sizes = _samples(p['sizes']);
    final cells = <(String, String), Object?>{};
    final rows = rowNames.toSet().toList(), cols = columnNames.toSet().toList();
    if (rows.isEmpty || cols.isEmpty) return _noData(context);
    final cohortSize = <String, double>{};
    for (final (i, v) in values.indexed) {
      if (v is List && i < rows.length) {
        for (final (j, x) in v.take(cols.length).indexed) {
          cells[(rows[i], cols[j])] = x;
        }
        if (_get(sizes, i) case final num size) {
          cohortSize[rows[i]] = size.toDouble();
        }
      } else if (i < rowNames.length && i < columnNames.length) {
        cells[(rowNames[i], columnNames[i])] = v;
        if (_get(sizes, i) case final num size) {
          cohortSize[rowNames[i]] = size.toDouble();
        }
      }
    }
    final options = {
      'none': context.tr('隐藏数值'),
      if (cohort) ...{
        'percent': context.tr('留存率'),
        if (sizes.isNotEmpty) 'people': context.tr('人数'),
      } else ...{
        'count': context.tr('数值'),
        'total': context.tr('总占比'),
        'row': context.tr('行占比'),
      },
    };
    final defaultView = n.stringOf('view', cohort ? 'percent' : 'count');
    final mode = _mode ?? (p['showValues'] == true ? defaultView : 'none');
    final metric = mode == 'none' ? defaultView : mode;
    final sums = <String, double>{};
    for (final entry in cells.entries) {
      final k = entry.key.$1;
      sums[k] = (sums[k] ?? 0) + (_sample(entry.value) ?? 0);
    }
    final sum = _sum(sums.values), mid = _sample(p['midpoint']);
    final sample = <(String, String), double>{};
    for (final e in cells.entries) {
      final v = _sample(e.value);
      if (v == null) continue;
      final key = e.key.$1;
      final denom = metric == 'row' ? sums[key] ?? 0 : sum;
      sample[e.key] = switch (metric) {
        'people' =>
          v * (cohortSize[key] ?? 0) / (p['format'] == 'ratio' ? 1 : 100),
        'total' || 'row' => denom == 0 ? 0 : v / denom,
        _ => v,
      };
    }
    final peak = sample.values
        .map((v) => (v - (mid ?? 0)).abs())
        .fold<double>(1e-10, math.max);
    final statusNames = {
      'good': context.tr('正常'),
      'warning': context.tr('降级'),
      'bad': context.tr('中断'),
    };
    final statusColors = {
      'good': d.chatDiffAddText,
      'warning': d.warning,
      'bad': d.danger,
    };
    final fmt = metric == 'people'
        ? 'number'
        : metric == 'row' || metric == 'total'
        ? 'ratio'
        : p['format'] ?? (cohort ? 'percent' : null);
    final rowHeight = status ? 25.0 : 34.0;
    final chartHeight = rowHeight * rows.length + 30;
    final cap = _ChartHeight.of(context) ?? 364.0;
    final display = mode != 'none' && !status;
    final minCell = status
        ? 12.0
        : display
        ? 62.0
        : 26.0;
    return _stack([
      if (!status)
        Align(
          alignment: Alignment.centerLeft,
          child: SizedBox(
            width: 164,
            child: _selectOne(
              context,
              [
                for (final e in options.entries)
                  (key: e.key, label: e.value, detail: ''),
              ],
              mode,
              (choice) => setState(() => _mode = choice),
            ),
          ),
        ),
      LayoutBuilder(
        builder: (_, box) {
          final start = math.min(124.0, box.maxWidth * .31);
          final step = math.max(minCell, (box.maxWidth - start) / cols.length);
          final width = start + cols.length * step;
          final chart = _ChartCanvas(
            height: chartHeight,
            description: '${n.component} · ${rows.take(12).join(', ')}',
            draw: (g) {
              final every = math.max(1, (56 / step).ceil());
              final rowPositions = {
                    for (final (i, label) in rows.indexed) label: i,
                  },
                  colPositions = {
                    for (final (i, label) in cols.indexed) label: i,
                  };
              for (var j = 0; j < cols.length; j += every) {
                final room = math.min(step * every, width - start - j * step);
                g.text(
                  cols[j],
                  start + j * step + room / 2,
                  12,
                  align: .5,
                  width: room - 2,
                );
              }
              for (final (i, row) in rows.indexed) {
                final center = 27 + (i + .5) * rowHeight;
                g.text(
                  row,
                  start - 7,
                  center,
                  width: start - 9,
                  align: 1,
                  color: g.ink,
                );
                if (status) {
                  g.rect(
                    Rect.fromLTWH(start, center - 7, width - start, 14),
                    g.grid,
                  );
                }
              }
              for (final e in cells.entries) {
                final (row, col) = e.key;
                final x = start + colPositions[col]! * step,
                    y = 27 + rowPositions[row]! * rowHeight;
                final rect = Rect.fromLTWH(x, y, step, rowHeight);
                final v = sample[e.key];
                final color = status
                    ? statusColors[e.value] ?? g.grid
                    : v == null
                    ? g.grid
                    : Color.alphaBlend(
                        (mid != null && v < mid ? g.color(3) : g.color(0))
                            .withValues(
                              alpha:
                                  (.09 + .84 * ((v - (mid ?? 0)).abs() / peak))
                                      .clamp(0, 1),
                            ),
                        g.surface,
                      );
                final text = status
                    ? statusNames[e.value] ?? '—'
                    : formatMetric(metric == 'people' ? v?.round() : v, fmt);
                g.rect(
                  status
                      ? Rect.fromLTWH(
                          x + 1,
                          y + (rowHeight - 14) / 2,
                          step - 2,
                          14,
                        )
                      : rect.deflate(1.5),
                  color,
                );
                if (display) {
                  g.text(
                    text,
                    rect.center.dx,
                    rect.center.dy,
                    width: step - 6,
                    align: .5,
                    color: color.computeLuminance() > .39
                        ? Colors.black
                        : Colors.white,
                  );
                }
                g.hit(rect, '$row · $col', [
                  _tip(color, '', text),
                  if (cohortSize[row] != null)
                    _tip(g.muted, 'N', formatMetric(cohortSize[row])),
                ]);
              }
            },
          );
          final body = width > box.maxWidth + .1
              ? SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  primary: false,
                  child: SizedBox(width: width, child: chart),
                )
              : chart;
          return chartHeight <= cap
              ? body
              : SizedBox(
                  height: cap,
                  child: SingleChildScrollView(primary: false, child: body),
                );
        },
      ),
      if (status)
        Wrap(
          spacing: 10,
          runSpacing: 3,
          children: [
            for (final e in statusNames.entries)
              _tag(context, e.value, color: statusColors[e.key]),
          ],
        ),
    ], gap: 6);
  }
}
