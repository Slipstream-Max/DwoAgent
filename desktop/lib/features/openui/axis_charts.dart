part of 'view.dart';

double? _sample(Object? x) {
  final v = kitNumber(x)?.toDouble();
  return v != null && v.abs() < 1e100 ? v : null;
}

List<double?> _samples(Object? list) => _items(list).map(_sample).toList();
double? _get(List<double?> a, int i) => i < 0 || i >= a.length ? null : a[i];
double _sum(Iterable<double?> a) =>
    a.whereType<double>().fold(0.0, (a, b) => a + b);

class _Scale {
  _Scale(Iterable<double?> data, {bool zero = true, bool pad = false}) {
    var lo = zero ? 0.0 : double.infinity,
        hi = zero ? 0.0 : double.negativeInfinity;
    for (final v in data) {
      if (v == null || !v.isFinite) continue;
      lo = math.min(lo, v);
      hi = math.max(hi, v);
    }
    if (!lo.isFinite || !hi.isFinite) {
      lo = 0;
      hi = 1;
    }
    if (hi == lo) {
      hi += lo.abs() * .08 + 1;
      if (!zero) lo -= lo.abs() * .08 + 1;
    }
    if (pad) {
      final gap = (hi - lo) * .08;
      lo -= gap;
      hi += gap;
    }
    final rough = (hi - lo) / 4;
    final pot = math
        .pow(10, (math.log(math.max(rough, 1e-100)) / math.ln10).floor())
        .toDouble();
    final step =
        ([
          1.0,
          2.0,
          2.5,
          5.0,
          10.0,
        ].firstWhere((k) => k * pot >= rough, orElse: () => 10)) *
        pot;
    min = (lo / step).floorToDouble() * step;
    max = (hi / step).ceilToDouble() * step;
    if (max <= min || !(max - min).isFinite) {
      min = 0;
      max = 1;
    }
    steps = ((max - min) / step).round().clamp(2, 8);
  }
  late double min, max;
  late int steps;
  double t(double v) => ((v - min) / (max - min)).clamp(0, 1);
  Iterable<double> get ticks sync* {
    for (var i = 0; i <= steps; i++) {
      yield min + (max - min) * i / steps;
    }
  }
}

String _axisText(double n, Object? f) =>
    formatMetric(n, f == null && n.abs() >= 10000 ? 'compact' : f);

void _linePath(
  _Drawing g,
  List<Offset> ps,
  Color color, {
  String curve = 'linear',
  bool dashed = false,
  List<Offset>? base,
  double fill = 0,
  double weight = 2,
}) {
  if (ps.isEmpty) return;
  if (ps.length == 1) {
    g.dot(ps.first, 2.8, color);
    return;
  }
  final path = Path()..moveTo(ps.first.dx, ps.first.dy);
  for (var j = 1; j < ps.length; j++) {
    final a = ps[j - 1], b = ps[j];
    if (curve == 'smooth') {
      final x = (a.dx + b.dx) / 2;
      path.cubicTo(x, a.dy, x, b.dy, b.dx, b.dy);
    } else {
      if (curve == 'step') path.lineTo(b.dx, a.dy);
      path.lineTo(b.dx, b.dy);
    }
  }
  if (base != null && fill > 0) {
    final area = Path.from(path);
    for (final p in base.reversed) {
      area.lineTo(p.dx, p.dy);
    }
    g.canvas.drawPath(
      area..close(),
      Paint()..color = color.withValues(alpha: fill),
    );
  }
  if (weight == 0) return;
  final pen = Paint()
    ..color = color
    ..strokeWidth = weight
    ..style = PaintingStyle.stroke
    ..strokeJoin = StrokeJoin.round
    ..strokeCap = StrokeCap.round;
  if (dashed) {
    for (final m in path.computeMetrics()) {
      for (var x = 0.0; x < math.min(m.length, 50000); x += 8) {
        g.canvas.drawPath(m.extractPath(x, x + 4), pen);
      }
    }
  } else {
    g.canvas.drawPath(path, pen);
  }
}

Widget _spark(
  BuildContext context,
  List values, {
  List previous = const [],
  required double height,
}) {
  final current = _samples(values), prev = _samples(previous);
  final scale = _Scale([...current, ...prev], zero: false, pad: true);
  return _ChartCanvas(
    height: height,
    description: values.join(' · '),
    draw: (g) {
      final count = math.max(current.length, prev.length);
      if (count == 0) return;
      final slot = g.w / count;
      for (final a in [prev, current]) {
        final ghost = a == prev;
        final points = <Offset>[];
        for (var i = 0; i <= a.length; i++) {
          final v = _get(a, i);
          if (v == null) {
            _linePath(
              g,
              points,
              ghost ? g.muted : g.color(0),
              dashed: ghost,
              weight: 1.6,
            );
            points.clear();
            continue;
          }
          points.add(Offset((i + .5) * slot, 2 + (g.h - 4) * (1 - scale.t(v))));
          if (!ghost) {
            g.hit(Rect.fromLTWH(i * slot, 0, slot, g.h), '', [
              _tip(g.color(0), '', formatMetric(v)),
            ]);
          }
        }
      }
    },
  );
}

class _Band {
  _Band(_Node node, int index, String kind, bool compare)
    : name = node.stringOf('name'),
      color = index,
      mark = node.stringOf('mark', kind),
      values = _samples(node.props['values']),
      previous = compare ? _samples(node.props['previous']) : const [],
      lower = _samples(node.props['lows']),
      upper = _samples(node.props['highs']);
  final String name, mark;
  final int color;
  final List<double?> values, previous, lower, upper;
}

void _seriesPlot(
  _Drawing g,
  _Node n,
  Set<String> hidden,
  bool compare,
  String prevTitle,
  bool horizontal,
) {
  final p = n.props, labels = _strings(p['labels']), count = labels.length;
  if (count == 0 || g.w < 80 || g.h < 55) return;
  final kind = n.component == 'Bars' ? 'bar' : n.stringOf('type', 'line');
  final series = [
    for (final (i, e) in _nodes(p['series']).indexed)
      if (!hidden.contains(e.stringOf('name'))) _Band(e, i, kind, compare),
  ];
  final percent = p['stacked'] == 'percent',
      stack = percent || p['stacked'] == true;
  final format = percent ? 'percent' : p['format'];
  final bars = series.where((s) => s.mark == 'bar').toList();
  final refs = _nodes(p['references']), markers = _nodes(p['markers']);
  final forecast = labels.indexWhere((e) => e == p['forecastFrom']);
  final positive = List.filled(count, 0.0), negative = List.filled(count, 0.0);
  final totals = List.generate(
    count,
    (i) => _sum(series.map((s) => _get(s.values, i)?.abs())),
  );
  final prevTotals = List.generate(
    count,
    (i) => _sum(series.map((s) => _get(s.previous, i)?.abs())),
  );
  double convert(double v, int i, [bool old = false]) {
    final total = old ? prevTotals[i] : totals[i];
    return percent && total > 0 ? v / total * 100 : v;
  }

  final points = <double?>[for (final r in refs) _sample(r.props['value'])];
  final starts = <List<double>>[], ends = <List<double?>>[];
  for (final s in series) {
    final from = <double>[], to = <double?>[];
    for (var i = 0; i < count; i++) {
      final v = _get(s.values, i);
      final acc = (v ?? 0) < 0 ? negative : positive;
      from.add(acc[i]);
      final finalValue = v == null ? null : acc[i] + convert(v, i);
      to.add(finalValue);
      if (stack && finalValue != null) acc[i] = finalValue;
      points.add(finalValue);
      final prev = _get(s.previous, i);
      if (prev != null) points.add(convert(prev, i, true));
      points
        ..add(_get(s.lower, i))
        ..add(_get(s.upper, i));
    }
    starts.add(from);
    ends.add(to);
  }
  final scale = _Scale(points);
  final x0 = horizontal
      ? math.min(117.0, g.w * .28)
      : math.min(68.0, math.max(34.0, g.w * .138));
  final r = Rect.fromLTRB(
    x0,
    markers.isNotEmpty ? 27 : 15,
    g.w - (horizontal ? 18 : 7),
    g.h - 25,
  );
  if (r.isEmpty) return;
  final slot = (horizontal ? r.height : r.width) / count;
  double ax(double value) => horizontal
      ? r.left + scale.t(value) * r.width
      : r.bottom - scale.t(value) * r.height;
  double cat(int i) => (horizontal ? r.top : r.left) + (i + .5) * slot;
  for (final v in scale.ticks) {
    final at = ax(v);
    if (horizontal) {
      g.line(Offset(at, r.top), Offset(at, r.bottom), g.grid);
      g.text(
        _axisText(v, format),
        at,
        r.bottom + 14,
        align: .5,
        width: math.min(54.0, r.width / scale.steps - 2),
      );
    } else {
      g.line(Offset(r.left, at), Offset(r.right, at), g.grid);
      g.text(_axisText(v, format), r.left - 6, at, align: 1, width: r.left - 7);
    }
  }
  if (forecast >= 0 && !horizontal) {
    g.rect(
      Rect.fromLTRB(cat(forecast) - slot / 2, r.top, r.right, r.bottom),
      g.color(0).withValues(alpha: .06),
    );
  }
  final stride = (68 / slot).ceil().clamp(1, count);
  for (var i = 0; i < count; i++) {
    if (horizontal) {
      g.text(labels[i], r.left - 8, cat(i), width: r.left - 9, align: 1);
    } else if (i % stride == 0) {
      final width = math.min(r.width, slot * stride - 3);
      g.text(
        labels[i],
        cat(i).clamp(width / 2, g.w - width / 2),
        r.bottom + 15,
        width: width,
        align: .5,
      );
    }
    final tip = <_TipLine>[];
    for (final s in series) {
      final value = _get(s.values, i), prev = _get(s.previous, i);
      tip.add(
        _tip(
          g.color(s.color),
          s.name,
          formatMetric(value == null ? null : convert(value, i), format),
        ),
      );
      if (prev != null) {
        tip.add(
          _tip(
            g.muted,
            prevTitle,
            formatMetric(convert(prev, i, true), format),
          ),
        );
      }
      if (_get(s.lower, i) != null && _get(s.upper, i) != null) {
        tip.add(
          _tip(
            g.muted,
            '',
            '${formatMetric(s.lower[i], format)} – ${formatMetric(s.upper[i], format)}',
          ),
        );
      }
    }
    g.hit(
      horizontal
          ? Rect.fromLTWH(r.left, cat(i) - slot / 2, r.width, slot)
          : Rect.fromLTWH(cat(i) - slot / 2, r.top, slot, r.height),
      labels[i],
      tip,
      index: i,
    );
  }
  for (final marker in markers) {
    final i = labels.indexOf(marker.stringOf('at'));
    if (i < 0) continue;
    final x = cat(i);
    g.line(Offset(x, r.top), Offset(x, r.bottom), g.muted, dashed: true);
    g.text(
      marker.stringOf('label'),
      x.clamp(32.0, g.w - 32),
      11,
      width: 64,
      align: .5,
      strong: true,
    );
  }
  for (final (j, s) in series.indexed) {
    final color = g.color(s.color);
    if (s.mark == 'bar' || horizontal) {
      final slots = stack ? 1 : math.max(1, bars.length);
      final width = math.min(36.0, slot * .74 / slots);
      for (var i = 0; i < count; i++) {
        final v = ends[j][i];
        if (v == null) continue;
        final start = ax(starts[j][i]);
        final center =
            cat(i) + (stack ? 0 : bars.indexOf(s) - (slots - 1) / 2) * width;
        final a = math.max(.6, width * .9);
        Rect bar(double end) => horizontal
            ? Rect.fromPoints(
                Offset(start, center - a / 2),
                Offset(end, center + a / 2),
              )
            : Rect.fromPoints(
                Offset(center - a / 2, start),
                Offset(center + a / 2, end),
              );
        final old = _get(s.previous, i);
        if (old != null && !stack) {
          g.rect(bar(ax(convert(old, i, true))), g.muted.withValues(alpha: .2));
        }
        final ink = p['diverging'] == null
            ? color
            : g.movement(v, p['goodWhen']);
        g.rect(
          bar(ax(v)),
          ink.withValues(alpha: forecast >= 0 && i >= forecast ? 0.48 : .91),
          radius: stack ? 1 : 2.5,
        );
        if (old != null) {
          final x = ax(convert(old, i, true));
          if (horizontal) {
            g.line(
              Offset(x, center - a / 2),
              Offset(x, center + a / 2),
              g.muted,
              width: 2,
            );
          } else {
            g.line(
              Offset(center - a / 2, x),
              Offset(center + a / 2, x),
              g.muted,
              width: 2,
            );
          }
        }
      }
      continue;
    }
    void trace(List<double?> data, {bool prev = false, bool band = false}) {
      final ps = <Offset>[], bottom = <Offset>[];
      void flush(bool dotted) {
        _linePath(
          g,
          ps,
          prev ? color.withValues(alpha: .52) : color,
          curve: n.stringOf('curve', 'smooth'),
          dashed: prev || dotted,
          base: bottom,
          fill: band
              ? 0.13
              : !prev && s.mark == 'area'
              ? (stack ? 0.40 : .16)
              : 0,
          weight: band
              ? 0
              : prev
              ? 1.45
              : 2.0,
        );
        ps.clear();
        bottom.clear();
      }

      for (var i = 0; i <= count; i++) {
        final num = i < count ? _get(data, i) : null;
        if (num == null || band && _get(s.lower, i) == null) {
          flush(forecast >= 0 && i > forecast);
          continue;
        }
        if (i == forecast && ps.isNotEmpty) {
          final last = ps.last, base = bottom.last;
          flush(false);
          ps.add(last);
          bottom.add(base);
        }
        ps.add(Offset(cat(i), ax(prev ? convert(num, i, true) : num)));
        bottom.add(Offset(cat(i), ax(band ? s.lower[i]! : starts[j][i])));
      }
    }

    if (s.lower.isNotEmpty && s.upper.isNotEmpty) trace(s.upper, band: true);
    if (s.previous.isNotEmpty) trace(s.previous, prev: true);
    trace(ends[j]);
    if (count < 14) {
      for (var i = 0; i < count; i++) {
        if (ends[j][i] case final value?) {
          g.dot(Offset(cat(i), ax(value)), 2.65, color);
        }
      }
    }
  }
  for (final ref in refs) {
    final v = _sample(ref.props['value']);
    if (v == null) continue;
    final at = ax(v);
    final label = ref.stringOf('label');
    if (horizontal) {
      g.line(Offset(at, r.top), Offset(at, r.bottom), g.muted, dashed: true);
      g.text(label, at.clamp(36.0, g.w - 36), 7, width: 72, align: .5);
    } else {
      g.line(Offset(r.left, at), Offset(r.right, at), g.muted, dashed: true);
      g.text(label, r.right - 4, at - 9, align: 1, color: g.ink);
    }
  }
}
