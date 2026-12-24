part of 'view.dart';

void _scatter(_Drawing g, _Node n, Set<String> hidden) {
  final p = n.props,
      labels = _strings(p['labels']),
      groups = _strings(p['groups']);
  final xs = _samples(p['xs']),
      ys = _samples(p['ys']),
      sizes = _samples(p['sizes']);
  final maxSize = sizes.whereType<double>().fold<double>(1, math.max);
  final keys = groups.toSet().toList();
  final refs = _nodes(p['references']);
  final xRefs = refs.where((e) => e.props['axis'] == 'x');
  final yRefs = refs.where((e) => e.props['axis'] != 'x');
  final x = _Scale(
    [...xs, for (final r in xRefs) _sample(r.props['value'])],
    zero: false,
    pad: true,
  );
  final y = _Scale(
    [...ys, for (final r in yRefs) _sample(r.props['value'])],
    zero: false,
    pad: true,
  );
  final rect = Rect.fromLTRB(math.min(58, g.w * .2), 22, g.w - 21, g.h - 42);
  if (rect.width < 40 || rect.height < 40) return;
  double dx(double val) => rect.left + x.t(val) * rect.width;
  double dy(double val) => rect.bottom - y.t(val) * rect.height;
  g.text(n.stringOf('yLabel'), 2, 8, width: g.w - 4, strong: true);
  g.text(
    n.stringOf('xLabel'),
    rect.center.dx,
    g.h - 7,
    align: .5,
    strong: true,
    width: rect.width,
  );
  for (final v in x.ticks) {
    final a = dx(v);
    g.line(Offset(a, rect.top), Offset(a, rect.bottom), g.grid);
    g.text(
      _axisText(v, p['xFormat']),
      a,
      rect.bottom + 13,
      align: .5,
      width: rect.width / x.steps - 2,
    );
  }
  for (final v in y.ticks) {
    final b = dy(v);
    g.line(Offset(rect.left, b), Offset(rect.right, b), g.grid);
    g.text(
      _axisText(v, p['yFormat']),
      rect.left - 6,
      b,
      align: 1,
      width: rect.left - 8,
    );
  }
  for (final r in refs) {
    final v = _num(r.props['value']);
    if (r.props['axis'] == 'x') {
      g.line(
        Offset(dx(v), rect.top),
        Offset(dx(v), rect.bottom),
        g.muted,
        dashed: true,
      );
      g.text(
        r.stringOf('label'),
        dx(v) + 4,
        rect.top + 8,
        width: rect.right - dx(v),
      );
    } else {
      g.line(
        Offset(rect.left, dy(v)),
        Offset(rect.right, dy(v)),
        g.muted,
        dashed: true,
      );
      g.text(
        r.stringOf('label'),
        rect.right,
        dy(v) - 9,
        width: rect.width,
        align: 1,
      );
    }
  }
  final quadrants = _strings(p['quadrants']);
  if (xRefs.isNotEmpty && yRefs.isNotEmpty) {
    for (final (i, q) in quadrants.take(4).indexed) {
      final right = i.isOdd;
      g.text(
        q,
        right ? rect.right - 4 : rect.left + 4,
        i > 1 ? rect.bottom - 10 : rect.top + 10,
        width: rect.width / 2 - 8,
        align: right ? 1 : 0,
        color: g.muted.withValues(alpha: .75),
      );
    }
  }
  for (var i = 0; i < labels.length; i++) {
    final a = _get(xs, i), b = _get(ys, i), size = _get(sizes, i);
    final group = _str(_at(groups, i));
    if (a == null || b == null || hidden.contains(group)) continue;
    final j = math.max(0, keys.indexOf(group));
    final center = Offset(dx(a), dy(b));
    final radius = size == null
        ? 4.5
        : math.max(3.0, 13 * math.sqrt(math.max(0.0, size) / maxSize));
    g.point(center, radius, g.color(j).withValues(alpha: .78), j);
    final rtl = center.dx > rect.center.dx;
    if (labels.length <= 10) {
      g.text(
        labels[i],
        center.dx + (rtl ? -1 : 1) * (radius + 4),
        center.dy,
        align: rtl ? 1 : 0,
        width: rect.width * .4,
        color: g.ink,
      );
    }
    g.hit(
      Rect.fromCircle(center: center, radius: math.max(10, radius)),
      labels[i],
      [
        _tip(g.color(j), n.stringOf('xLabel'), formatMetric(a, p['xFormat'])),
        _tip(g.color(j), n.stringOf('yLabel'), formatMetric(b, p['yFormat'])),
        if (size != null)
          _tip(g.muted, n.stringOf('sizeLabel'), formatMetric(size)),
      ],
    );
  }
}

void _comparison(_Drawing g, _Node n, _PlotLabels l) {
  final kind = n.component,
      p = n.props,
      labels = _strings(p['labels']),
      f = p['format'];
  final ranking = kind == 'Leaderboard',
      interval = kind == 'Intervals',
      box = kind == 'Distribution';
  final keys = switch (kind) {
    'Intervals' => ['lows', 'estimates', 'highs'],
    'Distribution' => ['mins', 'q1s', 'medians', 'q3s', 'maxes'],
    'Dumbbell' => ['before', 'after'],
    _ => ['values'],
  };
  final names = switch (kind) {
    'Intervals' => ['−', '•', '+'],
    'Distribution' => ['Min', 'Q1', 'Q2', 'Q3', 'Max'],
    'Dumbbell' => [
      n.stringOf('beforeLabel', l.before),
      n.stringOf('afterLabel', l.after),
    ],
    _ => [''],
  };
  final cols = keys.map((k) => _samples(p[k])).toList(),
      previous = _samples(p['previous']);
  final order = List.generate(labels.length, (i) => i);
  if (ranking) {
    order.sort(
      (a, b) => (_get(cols.first, b) ?? 0).compareTo(_get(cols.first, a) ?? 0),
    );
  }
  final size = ranking
      ? _num(p['limit'], order.length.toDouble()).toInt().clamp(1, order.length)
      : order.length;
  final baseline = _num(p['baseline']);
  final scale = _Scale([
    for (final col in cols) ...col,
    if (interval) baseline,
  ], zero: ranking);
  final r = Rect.fromLTRB(
    math.min(132, g.w * .29),
    22,
    g.w - math.min(g.w * .24, ranking ? 91 : 65),
    g.h - 9,
  );
  if (r.width < 16 || size == 0) return;
  final h = r.height / size;
  double dx(double v) => r.left + scale.t(v) * r.width;
  if (interval) {
    g.line(
      Offset(dx(baseline), r.top - 3),
      Offset(dx(baseline), r.bottom),
      g.muted,
      dashed: true,
    );
    g.text(
      n.stringOf('baselineLabel', l.baseline),
      dx(baseline),
      9,
      align: .5,
      width: 90,
    );
  } else if (kind == 'Dumbbell') {
    for (var i = 0; i < 2; i++) {
      final left = r.left + r.width / 2 * i;
      g.dot(Offset(left + 4, 9), 3.5, i == 0 ? g.muted : g.color(0));
      g.text(names[i], left + 12, 9, width: r.width / 2 - 12);
    }
  } else if (box) {
    for (final v in scale.ticks) {
      g.text(
        _axisText(v, f),
        dx(v),
        8,
        align: .5,
        width: r.width / scale.steps,
      );
      g.line(Offset(dx(v), r.top), Offset(dx(v), r.bottom), g.grid);
    }
  }
  for (var j = 0; j < size; j++) {
    final i = order[j], y = r.top + h * (j + .5);
    g.text(labels[i], 0, y, width: r.left - 9, color: g.ink);
    final values = cols.map((col) => _get(col, i)).toList();
    if (values.any((e) => e == null)) continue;
    final data = values.cast<double>();
    final coords = data.map(dx).toList();
    final from = coords.first, to = coords.last;
    final middle = data[data.length ~/ 2];
    final trend = ranking
        ? data.first - (_get(previous, i) ?? data.first)
        : data.last - data.first;
    final good = p['goodWhen'];
    Color color = g.color(0);
    if (ranking) {
      final bar = Rect.fromPoints(Offset(dx(0), y - 5), Offset(from, y + 5));
      g.rect(Rect.fromLTRB(r.left, y - 5, r.right, y + 5), g.grid);
      g.rect(bar, g.color(0));
    } else {
      if (interval) {
        color = data.first > baseline
            ? g.movement(1, good)
            : data.last < baseline
            ? g.movement(-1, good)
            : g.muted;
      } else if (!box && good != null) {
        color = g.movement(trend, good);
      }
      g.line(Offset(from, y), Offset(to, y), box ? g.muted : color, width: 1.8);
      if (box || interval) {
        for (final x in [from, to]) {
          g.line(
            Offset(x, y - 5),
            Offset(x, y + 5),
            box ? g.muted : color,
            width: 1.5,
          );
        }
      }
      if (box) {
        g.rect(
          Rect.fromPoints(Offset(coords[1], y - 9), Offset(coords[3], y + 9)),
          Color.alphaBlend(color.withValues(alpha: .28), g.surface),
        );
        g.line(
          Offset(coords[2], y - 9),
          Offset(coords[2], y + 9),
          color,
          width: 2,
        );
      } else if (interval) {
        g.dot(Offset(coords[1], y), 4, color);
      } else {
        g.dot(Offset(from, y), 4.5, g.muted, ring: true);
        g.dot(Offset(to, y), 4.5, color);
      }
    }
    final prev = _get(previous, i),
        delta = prev == null || !ranking
            ? null
            : prev == 0
            ? _signed(trend, f)
            : _signed(100 * trend / prev.abs(), 'percent');
    g.text(
      formatMetric(middle, f),
      g.w - 1,
      y - (delta == null ? 0 : 7),
      align: 1,
      width: g.w - r.right - 7,
      strong: true,
      color: g.ink,
    );
    if (delta != null) {
      g.text(
        delta,
        g.w - 1,
        y + 8,
        align: 1,
        width: g.w - r.right - 7,
        color: g.movement(trend, good),
      );
    }
    g.hit(Rect.fromLTWH(0, y - h / 2, g.w, h), labels[i], [
      for (final (j, v) in data.indexed)
        _tip(color, names[j], formatMetric(v, f)),
      if (delta != null) _tip(g.movement(trend, good), l.change, delta),
    ]);
  }
}

void _waterfall(_Drawing g, _Node n, _PlotLabels l) {
  final p = n.props,
      labels = _strings(p['labels']),
      values = _samples(p['values']),
      f = p['format'];
  final subtotals = _strings(p['subtotals']).toSet();
  final bars = <(double, double, bool)>[];
  var total = 0.0;
  for (final (i, label) in labels.indexed) {
    final sub = subtotals.contains(label);
    final base = i == 0 || sub ? 0.0 : total;
    if (!sub) total += _get(values, i) ?? 0;
    bars.add((base, total, sub || i == 0));
  }
  bars.add((0, total, true));
  labels.add(n.stringOf('endLabel', l.total));
  final scale = _Scale(bars.map((b) => b.$2));
  double y(double v) => g.h - 30 - scale.t(v) * (g.h - 58);
  final slot = g.w / bars.length;
  final width = math.min(50.0, slot * .66);
  g.line(Offset(0, y(0)), Offset(g.w, y(0)), g.grid);
  for (final (i, bar) in bars.indexed) {
    final (start, end, subtotal) = bar;
    final delta = end - start;
    final x = (i + .5) * slot;
    final color = subtotal ? g.color(0) : g.movement(delta, p['goodWhen']);
    if (i > 0) {
      g.line(
        Offset(x - slot + width / 2, y(bars[i - 1].$2)),
        Offset(x - width / 2, y(bars[i - 1].$2)),
        g.muted,
        dashed: true,
      );
    }
    final box = Rect.fromPoints(
      Offset(x - width / 2, y(start)),
      Offset(x + width / 2, y(end)),
    );
    g.rect(box, color);
    final value = subtotal ? formatMetric(end, f) : _signed(delta, f);
    g.text(
      value,
      x,
      box.top - 10,
      align: .5,
      width: slot - 2,
      strong: true,
      color: color,
    );
    g.text(labels[i], x, g.h - 12, align: .5, width: slot - 2);
    g.hit(Rect.fromLTWH(i * slot, 0, slot, g.h), labels[i], [
      if (!subtotal) _tip(color, l.change, value),
      _tip(g.color(0), l.total, formatMetric(end, f)),
    ]);
  }
}
