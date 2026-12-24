part of 'view.dart';

typedef _Part = ({
  String name,
  String group,
  double value,
  double? old,
  int index,
});
List<_Part> _partData(_Node n, {String other = '…'}) {
  final p = n.props,
      names = _strings(p['labels']),
      values = _samples(p['values']),
      previous = _samples(p['previous']),
      groups = _strings(p['groups']);
  final data = <_Part>[
    for (final (i, name) in names.indexed)
      if ((_get(values, i) ?? 0) > 0)
        (
          name: name,
          group: _str(_at(groups, i)),
          value: values[i]!,
          old: _get(previous, i),
          index: i,
        ),
  ];
  if (n.component == 'Treemap' || data.length <= 8) return data;
  data.sort((a, b) => b.value.compareTo(a.value));
  return [
    for (final (i, e) in data.take(7).indexed)
      (name: e.name, group: e.group, value: e.value, old: e.old, index: i),
    (
      name: other,
      group: '',
      value: _sum(data.skip(7).map((e) => e.value)),
      old: previous.isEmpty ? null : _sum(data.skip(7).map((e) => e.old)),
      index: 7,
    ),
  ];
}

Widget _shares(BuildContext context, _Node n, Set<String> hidden) {
  final items = _partData(
    n,
    other: context.tr('其他'),
  ).where((e) => !hidden.contains(e.name)).toList();
  final total = _sum(items.map((e) => e.value));
  return Wrap(
    spacing: 12,
    runSpacing: 4,
    children: [
      for (final e in items)
        _caption(
          context,
          '${e.name}  ${n.props['display'] == 'number' ? formatMetric(e.value, n.props['format']) : formatMetric(e.value / total, 'ratio')}',
        ),
    ],
  );
}

void _composition(
  _Drawing g,
  _Node n,
  Set<String> hidden,
  bool compare,
  String prevTitle,
  _PlotLabels l,
) {
  final p = n.props, kind = n.component, format = p['format'];
  final all = _partData(n, other: l.other);
  final groups = all
      .map((e) => e.group)
      .where((e) => e.isNotEmpty)
      .toSet()
      .toList();
  final items = all
      .where((e) => !hidden.contains(groups.isEmpty ? e.name : e.group))
      .toList();
  final total = _sum(items.map((e) => e.value)),
      prev = _sum(items.map((e) => e.old));
  if (items.isEmpty || total <= 0) return;
  Color color(_Part e) =>
      g.color(groups.isEmpty ? e.index : groups.indexOf(e.group));
  List<_TipLine> tooltip(_Part e) => [
    _tip(color(e), e.group, formatMetric(e.value, format)),
    _tip(color(e), l.share, formatMetric(e.value / total, 'ratio')),
    if (compare && prev > 0 && e.old != null)
      _tip(
        g.muted,
        prevTitle,
        '${_signed(100 * (e.value / total - e.old! / prev))} pp',
      ),
  ];
  if (kind == 'Treemap') {
    // Binary partition by cumulative weight. Subdivide parent areas first
    // to keep siblings together, then split along each rectangle's long side.
    void tile(List<_Part> entries, Rect r, bool byGroup) {
      if (entries.isEmpty || r.width < 1 || r.height < 1) return;
      if (byGroup && entries.every((e) => e.group == entries.first.group)) {
        final label = entries.first.group;
        final show = r.height > 65 && r.width > 62;
        if (show) {
          g.text(
            label,
            r.left + 4,
            r.top + 9,
            width: r.width - 6,
            strong: true,
            color: g.ink,
          );
        }
        tile(
          entries,
          Rect.fromLTRB(r.left, r.top + (show ? 19 : 0), r.right, r.bottom),
          false,
        );
        return;
      }
      if (entries.length == 1) {
        final e = entries.first, base = color(e);
        final fill = Color.alphaBlend(
          base.withValues(
            alpha: groups.isEmpty ? 0.82 : .6 + (e.index % 4) * .09,
          ),
          g.surface,
        );
        final ink = fill.computeLuminance() > .41 ? Colors.black : Colors.white;
        g.rect(r.deflate(1.5), fill, radius: 5);
        if (r.height > 20 && r.width > 27) {
          g.text(
            e.name,
            r.left + 7,
            r.top + 13,
            width: r.width - 14,
            strong: true,
            color: ink,
          );
        }
        if (r.height > 44) {
          g.text(
            formatMetric(e.value, format),
            r.left + 7,
            r.top + 32,
            width: r.width - 14,
            color: ink,
          );
        }
        g.hit(r, e.name, tooltip(e));
        return;
      }
      final amount = _sum(entries.map((e) => e.value));
      var left = 0.0, best = double.infinity, fraction = .5;
      var cut = 1;
      for (var j = 1; j < entries.length; j++) {
        left += entries[j - 1].value;
        if (byGroup && entries[j].group == entries[j - 1].group) continue;
        final diff = (left / amount - .5).abs();
        if (diff < best) {
          best = diff;
          cut = j;
          fraction = left / amount;
        }
      }
      final wide = r.width >= r.height;
      final x = r.left + r.width * fraction, y = r.top + r.height * fraction;
      tile(
        entries.sublist(0, cut),
        Rect.fromLTRB(r.left, r.top, wide ? x : r.right, wide ? r.bottom : y),
        byGroup,
      );
      tile(
        entries.sublist(cut),
        Rect.fromLTRB(wide ? x : r.left, wide ? r.top : y, r.right, r.bottom),
        byGroup,
      );
    }

    items.sort(
      (a, b) => groups.isNotEmpty && a.group != b.group
          ? a.group.compareTo(b.group)
          : b.value.compareTo(a.value),
    );
    tile(items, Offset.zero & g.size, groups.isNotEmpty);
    return;
  }
  if (kind == 'Donut') {
    final center = g.size.center(Offset.zero),
        outer = math.min(g.w, g.h) / 2 - 4;
    final hole = p['type'] == 'pie' ? 0.0 : outer * .68;
    var start = -math.pi / 2;
    for (final e in items) {
      final sweep = math.pi * 2 * e.value / total;
      final gap = items.length == 1 ? 0.0 : math.min(sweep * .2, .025);
      final path = Path()
        ..arcTo(
          Rect.fromCircle(center: center, radius: outer),
          start + gap / 2,
          sweep - gap,
          true,
        );
      if (hole == 0) {
        path.lineTo(center.dx, center.dy);
      } else {
        path.arcTo(
          Rect.fromCircle(center: center, radius: hole),
          start + sweep - gap / 2,
          -sweep + gap,
          false,
        );
      }
      g.canvas.drawPath(path..close(), Paint()..color = color(e));
      g.hit(path.getBounds(), e.name, tooltip(e), path: path);
      start += sweep;
    }
    if (hole > 0) {
      g.text(
        formatMetric(total, format),
        center.dx,
        center.dy - 7,
        width: hole * 1.85,
        align: .5,
        strong: true,
        large: true,
        color: g.ink,
      );
      g.text(
        n.stringOf('centerLabel', l.total),
        center.dx,
        center.dy + 12,
        width: hole * 1.8,
        align: .5,
      );
    }
    return;
  }
  var x = 0.0;
  for (final e in items) {
    final width = e.value / total * g.w;
    final box = Rect.fromLTWH(x, 0, width, g.h);
    g.rect(box.deflate(.7), color(e), radius: 3);
    if (g.h >= 24 && width > 54) {
      g.text(
        formatMetric(e.value / total, 'ratio'),
        box.center.dx,
        box.center.dy,
        width: width - 4,
        align: .5,
        color: color(e).computeLuminance() > .39 ? Colors.black : Colors.white,
        strong: true,
      );
    }
    g.hit(box, e.name, tooltip(e));
    x += width;
  }
}

void _sankey(
  _Drawing g,
  _Node n,
  bool compare,
  String prevTitle,
  _PlotLabels l,
) {
  final p = n.props, f = p['format'];
  final from = _strings(p['from']),
      to = _strings(p['to']),
      values = _samples(p['values']),
      old = _samples(p['previous']);
  final edges = <(String, String, double, double?)>[];
  final incoming = <String, double>{},
      outgoing = <String, double>{},
      priorIn = <String, double>{},
      priorOut = <String, double>{};
  final graph = <String, Set<String>>{};
  bool reaches(String source, String dest) {
    final queue = [source], touched = <String>{};
    while (queue.isNotEmpty) {
      final key = queue.removeLast();
      if (key == dest) return true;
      if (touched.add(key)) queue.addAll(graph[key] ?? {});
    }
    return false;
  }

  for (var i = 0; i < math.min(from.length, to.length) && i < 512; i++) {
    final value = _get(values, i);
    final a = from[i], b = to[i];
    if (value == null ||
        value <= 0 ||
        a.isEmpty ||
        b.isEmpty ||
        reaches(b, a)) {
      continue;
    }
    (graph[a] ??= {}).add(b);
    graph.putIfAbsent(b, () => {});
    edges.add((a, b, value, _get(old, i)));
    outgoing[a] = (outgoing[a] ?? 0) + value;
    incoming[b] = (incoming[b] ?? 0) + value;
    priorOut[a] = (priorOut[a] ?? 0) + (_get(old, i) ?? 0);
    priorIn[b] = (priorIn[b] ?? 0) + (_get(old, i) ?? 0);
  }
  if (edges.isEmpty) return;
  final nodes = graph.keys.toList();
  final depths = {for (final key in nodes) key: 0};
  final pending = {for (final key in nodes) key: 0};
  for (final children in graph.values) {
    for (final k in children) {
      pending[k] = pending[k]! + 1;
    }
  }
  final roots = nodes.where((k) => pending[k] == 0).toList();
  while (roots.isNotEmpty) {
    final k = roots.removeLast();
    for (final dest in graph[k]!) {
      depths[dest] = math.max(depths[dest]!, depths[k]! + 1);
      pending[dest] = pending[dest]! - 1;
      if (pending[dest] == 0) roots.add(dest);
    }
  }
  final columns = List.generate(
    depths.values.reduce(math.max) + 1,
    (_) => <String>[],
  );
  for (final k in nodes) {
    columns[depths[k]!].add(k);
  }
  double weight(String k) => math.max(incoming[k] ?? 0, outgoing[k] ?? 0);
  final gap = math.min(
    27.0,
    g.h / (columns.map((c) => c.length).reduce(math.max) * 2.6),
  );
  final scale = columns
      .map((col) => (g.h - col.length * gap) / _sum(col.map(weight)))
      .reduce(math.min);
  final positions = <String, Rect>{};
  final sent = <String, double>{}, received = <String, double>{};
  final dx = (g.w - 12) / (columns.length - 1);
  for (final (i, col) in columns.indexed) {
    var y =
        (g.h - _sum(col.map(weight)) * scale - (col.length - 1) * gap) / 2 + 5;
    for (final key in col) {
      positions[key] = Rect.fromLTWH(1 + i * dx, y, 10, weight(key) * scale);
      sent[key] = received[key] = y;
      y += weight(key) * scale + gap;
    }
  }
  Color ink(String k) =>
      RegExp(
        r'^(Dropped|Exited|Churned|流失|退出)',
        caseSensitive: false,
      ).hasMatch(k)
      ? g.muted
      : g.color(nodes.indexOf(k));
  for (final (a, b, v, prev) in edges) {
    final x = positions[a]!.right,
        y = sent[a]!,
        right = positions[b]!.left,
        target = received[b]!,
        h = v * scale;
    final mid = (x + right) / 2;
    final path = Path()
      ..moveTo(x, y)
      ..cubicTo(mid, y, mid, target, right, target)
      ..lineTo(right, target + h)
      ..cubicTo(mid, target + h, mid, y + h, x, y + h)
      ..close();
    g.canvas.drawPath(
      path,
      Paint()
        ..shader = LinearGradient(
          colors: [
            ink(a).withValues(alpha: .32),
            ink(b).withValues(alpha: .23),
          ],
        ).createShader(path.getBounds()),
    );
    g.hit(path.getBounds(), '$a → $b', [
      _tip(ink(a), l.total, formatMetric(v, f)),
      _tip(ink(b), l.share, formatMetric(v / weight(a), 'ratio')),
      if (compare && prev != null)
        _tip(g.muted, prevTitle, _signed(v - prev, f)),
    ], path: path);
    sent[a] = y + h;
    received[b] = target + h;
  }
  for (final k in nodes) {
    final box = positions[k]!, last = depths[k] == columns.length - 1;
    final value = weight(k),
        before = math.max(priorIn[k] ?? 0.0, priorOut[k] ?? 0.0);
    g.rect(box, ink(k), radius: 3);
    final text = '$k  ${formatMetric(value, f)}';
    final width = math.min(dx + 6, g.w / columns.length * 1.24);
    final align = last
        ? 1.0
        : depths[k] == 0
        ? 0.0
        : .5;
    final x = last
        ? box.right
        : align == 0
        ? box.left
        : box.center.dx;
    if (gap >= 16) {
      g.text(
        text,
        x,
        box.top - 10,
        width: width,
        align: align,
        strong: true,
        color: g.ink,
      );
    }
    g.hit(box.inflate(6), k, [
      _tip(ink(k), l.total, formatMetric(value, f)),
      if (compare && old.isNotEmpty)
        _tip(g.muted, prevTitle, _signed(value - before, f)),
    ]);
  }
}

void _funnel(
  _Drawing g,
  _Node n,
  bool start,
  bool compare,
  String prevTitle,
  _PlotLabels l,
) {
  final p = n.props,
      f = p['format'],
      labels = _strings(p['labels']),
      v = _samples(p['values']),
      prev = _samples(p['previous']);
  final segments = _nodes(p['segments']);
  final segmentValues = segments
      .map((el) => _samples(el.props['values']))
      .toList();
  if (labels.isEmpty || v.isEmpty) return;
  final max = [
    ...v,
    if (compare) ...prev,
  ].whereType<double>().fold<double>(1e-10, math.max);
  final box = Rect.fromLTRB(
    math.min(110, g.w * .27),
    6,
    g.w - math.min(84, g.w * .27),
    g.h - 7,
  );
  final h = box.height / labels.length;
  final bars = p['shape'] == 'bars';
  final rates = [
    for (var i = 0; i < labels.length; i++)
      (_get(v, i) ?? 0) /
          math.max(1e-10, _get(v, start || i == 0 ? 0 : i - 1) ?? 0),
  ];
  final weakest = rates.length > 1
      ? rates.indexOf(rates.skip(1).reduce(math.min), 1)
      : -1;
  for (final (i, name) in labels.indexed) {
    final value = _get(v, i) ?? 0, next = _get(v, i + 1) ?? value;
    final step = box.width * math.max(0, value) / max,
        bottom = bars ? step : box.width * math.max(0, next) / max;
    final center = box.top + (i + .5) * h;
    final left = bars ? box.left : box.center.dx - step / 2;
    final x = bars ? box.left : box.center.dx - bottom / 2;
    final top = center - h * .38, end = center + h * .38;
    final poly = Path()
      ..moveTo(left, top)
      ..lineTo(left + step, top)
      ..lineTo(x + bottom, end)
      ..lineTo(x, end)
      ..close();
    final ink = i == weakest ? g.color(2) : g.color(0);
    g.text(name, 0, center, width: box.left - 6, color: g.ink);
    g.canvas.drawPath(
      poly,
      Paint()
        ..color = segments.isEmpty
            ? ink.withValues(alpha: 1 - .42 * i / labels.length)
            : g.grid,
    );
    final tip = [
      _tip(ink, '', formatMetric(value, f)),
      _tip(ink, l.share, formatMetric(rates[i], 'ratio')),
    ];
    if (i > 0) {
      tip.add(
        _tip(
          g.muted,
          l.loss,
          formatMetric((_get(v, i - 1) ?? value) - value, f),
        ),
      );
    }
    if (segments.isNotEmpty) {
      var offset = 0.0;
      g.canvas.save();
      g.canvas.clipPath(poly);
      for (final (j, s) in segments.indexed) {
        final amount = _get(segmentValues[j], i) ?? 0;
        final fraction = value > 0 ? amount / value : 0.0;
        final band = Path()
          ..moveTo(left + step * offset, top)
          ..lineTo(left + step * (offset + fraction), top)
          ..lineTo(x + bottom * (offset + fraction), end)
          ..lineTo(x + bottom * offset, end)
          ..close();
        g.canvas.drawPath(band, Paint()..color = g.color(j));
        tip.add(_tip(g.color(j), s.stringOf('name'), formatMetric(amount, f)));
        offset += fraction;
      }
      g.canvas.restore();
    } else if (compare && _get(prev, i) != null) {
      final mark = bars
          ? box.left + box.width * prev[i]! / max
          : box.center.dx + box.width * prev[i]! / max / 2;
      g.line(Offset(mark, top), Offset(mark, end), g.muted, width: 2);
      tip.add(_tip(g.muted, prevTitle, formatMetric(prev[i], f)));
    }
    g.text(
      formatMetric(value, f),
      g.w - 1,
      center - 7,
      align: 1,
      width: g.w - box.right - 5,
      color: g.ink,
      strong: true,
    );
    g.text(
      formatMetric(rates[i], 'ratio'),
      g.w - 1,
      center + 8,
      align: 1,
      width: g.w - box.right - 5,
      color: i == weakest ? ink : g.muted,
    );
    g.hit(Rect.fromLTWH(0, center - h / 2, g.w, h), name, tip);
  }
}
