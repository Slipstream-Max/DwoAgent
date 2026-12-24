part of 'view.dart';

typedef _Region = ({List<String> names, Path path});
String _regionKey(String name) =>
    name.toLowerCase().replaceAll(RegExp(r"[\s.,()'’-]"), '');

class _Atlas {
  _Atlas(this.us, this.regions);
  final bool us;
  final List<_Region> regions;
  static final _cache = <bool, Future<_Atlas>>{};
  static Future<_Atlas> load(bool us) =>
      _cache.putIfAbsent(us, () => _read(us));
  static Future<_Atlas> _read(bool us) async {
    final data = jsonDecode(
      await rootBundle.loadString('assets/openui/${us ? 'us' : 'world'}.json'),
    ) as Map;
    final transform = data['transform'] as Map;
    final scale = (transform['scale'] as List).cast<num>(),
        offset = (transform['translate'] as List).cast<num>();
    // TopoJSON arcs are delta coded, shared between adjacent regions and may
    // be traversed in either direction. Project each vertex only once.
    final arcs = <List<Offset>>[];
    for (final arc in (data['arcs'] as List).cast<List>()) {
      var x = 0.0, y = 0.0;
      arcs.add([
        for (final step in arc.cast<List>())
          _project(
            us,
            (x += _num(step[0])) * scale[0] + offset[0],
            (y += _num(step[1])) * scale[1] + offset[1],
          ),
      ]);
    }
    final shapes = <_Region>[];
    for (final feature in (data['features'] as List).cast<Map>()) {
      final names = _strings(feature['aliases']);
      if (names.first == 'Antarctica') continue;
      final polygons = feature['type'] == 'Polygon'
          ? [feature['arcs']]
          : feature['arcs'] as List;
      final path = Path()..fillType = PathFillType.evenOdd;
      for (final polygon in polygons.cast<List>()) {
        for (final ring in polygon.cast<List>()) {
          final points = <Offset>[];
          for (final id in ring.cast<int>()) {
            points.addAll(id < 0 ? arcs[~id].reversed : arcs[id]);
          }
          if (points.isEmpty) continue;
          // The atlas reuses the ±180° endpoint for both sides. Keep each
          // ring continuous and clip its wrapped copy at the antimeridian.
          if (!us) {
            for (var i = 1; i < points.length; i++) {
              final dx = points[i].dx - points[i - 1].dx;
              if (dx.abs() > .5) {
                points[i] = points[i].translate(-dx.roundToDouble(), 0);
              }
            }
            if (points.any((v) => v.dx < 0)) {
              path.addPolygon([
                for (final v in points) v.translate(1, 0),
              ], true);
            } else if (points.any((v) => v.dx > 1)) {
              path.addPolygon([
                for (final v in points) v.translate(-1, 0),
              ], true);
            }
          }
          path.addPolygon(points, true);
        }
      }
      if (names.contains('GB')) names.add('UK');
      if (names.contains('US')) names.add('United States');
      if (names.contains('TW')) names.add('台湾');
      if (names.contains('CN')) names.add('中华人民共和国');
      shapes.add((names: names.map(_regionKey).toList(), path: path));
    }
    return _Atlas(us, shapes);
  }

  /// Same normalized coordinates for topology and the caller's markers.
  /// The US map puts Alaska, Hawaii and the islands below the mainland.
  static Offset _project(bool us, double lon, double lat) {
    if (!us) return Offset((lon + 180) / 360, (85 - lat) / 145);
    if (lat > 50) {
      final degrees = lon > 0 ? lon - 360 : lon;
      return Offset(.025 + (degrees + 190) * .0037, .985 - (lat - 50) * .0084);
    }
    if (lat < 24) {
      if (lon < -140 && lat > 0) {
        return Offset(.345 + (lon + 160) * .012, .96 - (lat - 19) * .014);
      }
      if (lon < -140) {
        return Offset(.55 + (lon + 171) * .012, .94 - (lat + 14) * .014);
      }
      if (lon > 0) {
        return Offset(.63 + (lon - 145) * .012, .94 - (lat - 14) * .014);
      }
      return Offset(.93 + (lon + 67) * .014, .94 - (lat - 18) * .017);
    }
    const deg = math.pi / 180, n = .6029;
    final rho = math.sqrt(1.349 - 2 * n * math.sin(lat * deg)) / n;
    final theta = n * (lon + 96) * deg;
    return Offset(
      .5 + rho * math.sin(theta) / .79,
      (rho * math.cos(theta) - 1.02) / .56,
    );
  }

  Size size(double width) => Size(width, width * (us ? 0.68 : .44));
  Offset position(double lon, double lat, Size size) {
    final xy = _project(us, lon, lat);
    return Offset(size.width * xy.dx, size.height * xy.dy);
  }

  Size? _last;
  List<_Region>? _paths;
  List<_Region> sized(Size size) {
    if (_last == size) return _paths!;
    _last = size;
    final transform = Matrix4.diagonal3Values(
      size.width,
      size.height,
      1,
    ).storage;
    return _paths = [
      for (final region in regions)
        (names: region.names, path: region.path.transform(transform)),
    ];
  }
}

class _MapChart extends StatefulWidget {
  const _MapChart({required this.n, required this.c});
  final _Node n;
  final StandardUiController c;
  @override
  State<_MapChart> createState() => _MapChartState();
}

class _MapChartState extends State<_MapChart> {
  int? _hover;
  bool? _total;
  void _highlight(int? index) {
    if (mounted && _hover != index) setState(() => _hover = index);
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.n, p = n.props, d = context.dwo;
    final points = n.component == 'PointMap', us = p['region'] == 'us';
    final labels = _strings(p['labels']),
        values = _samples(p['values']),
        old = _samples(p['previous']);
    final lats = _samples(p['lats']),
        lons = _samples(p['lons']),
        groups = _strings(p['groups']);
    final palette = _palette(context);
    final order = List.generate(labels.length, (i) => i)
      ..sort((a, b) => (_get(values, b) ?? 0).compareTo(_get(values, a) ?? 0));
    final indices = {for (final i in order) _regionKey(labels[i]): i};
    final limit = _num(
      p['limit'],
      order.length.toDouble(),
    ).toInt().clamp(1, 4096);
    final groupNames = groups.toSet().toList();
    final sum = _sum(values),
        max = values.whereType<double>().fold<double>(.00001, math.max);
    final total = _total ?? p['view'] == 'total';
    String amount(int i) => total && sum > 0
        ? formatMetric((_get(values, i) ?? 0) / sum, 'ratio')
        : formatMetric(_get(values, i), p['format']);
    int group(int i) => math.max(0, groupNames.indexOf(_str(_at(groups, i))));
    Color color(int i) => palette[group(i) % palette.length];
    List<_TipLine> tips(int i) => [
      _tip(color(i), n.stringOf('valueLabel', _str(_at(groups, i))), amount(i)),
      if (_get(old, i) != null && _get(values, i) != null)
        _tip(
          _movement(context, values[i]! - old[i]!, p['goodWhen']),
          widget.c.compareLabel,
          _signed(values[i]! - old[i]!, p['format']),
        ),
    ];
    if (order.isEmpty) return _noData(context);
    final map = FutureBuilder(
      future: _Atlas.load(us),
      builder: (context, snap) {
        if (snap.hasError) return _noData(context);
        final atlas = snap.data;
        return LayoutBuilder(
          builder: (_, box) {
            final w = box.maxWidth;
            if (atlas == null) {
              return SizedBox(
                height: w * (us ? 0.68 : 0.44),
                child: const Center(child: DwoSpinner()),
              );
            }
            return _ChartCanvas(
              height: atlas.size(w).height,
              description: labels.take(12).join(' · '),
              onHover: _highlight,
              highlight: _hover,
              draw: (g) {
                for (final region in atlas.sized(g.size)) {
                  final i = points
                      ? null
                      : region.names
                            .map((e) => indices[e])
                            .whereType<int>()
                            .firstOrNull;
                  final active = i != null && i == g.theme.selected;
                  var fill = g.grid;
                  if (i != null && _get(values, i) != null) {
                    final ratio = (values[i]! / max).clamp(0, 1);
                    fill = Color.alphaBlend(
                      g
                          .color(0)
                          .withValues(alpha: active ? 1 : .2 + .72 * ratio),
                      g.surface,
                    );
                    g.hit(
                      region.path.getBounds(),
                      labels[i],
                      tips(i),
                      path: region.path,
                      index: i,
                    );
                  }
                  g.canvas.drawPath(region.path, Paint()..color = fill);
                  g.canvas.drawPath(
                    region.path,
                    Paint()
                      ..color = active ? g.ink : g.surface
                      ..style = PaintingStyle.stroke
                      ..strokeWidth = active ? 1.2 : .55,
                  );
                }
                if (!points) return;
                for (final i in order) {
                  final lon = _get(lons, i), lat = _get(lats, i);
                  if (lon == null ||
                      lat == null ||
                      lon.abs() > 180 ||
                      lat.abs() > 90) {
                    continue;
                  }
                  final center = atlas.position(lon, lat, g.size);
                  if (!(Offset.zero & g.size).contains(center)) continue;
                  final active = i == g.theme.selected;
                  final radius =
                      3 +
                      math.sqrt(
                            ((_get(values, i) ?? 0) / max).clamp(0.0, 1.0),
                          ) *
                          math.min(w * .026, 13) +
                      (active ? 2 : 0);
                  final shade = color(i);
                  if (active) g.dot(center, radius + 2, g.surface);
                  g.point(
                    center,
                    radius,
                    shade.withValues(alpha: active ? 1 : .8),
                    group(i),
                  );
                  if (order.take(8).contains(i) || active) {
                    g.text(
                      labels[i],
                      center.dx.clamp(
                        math.min(40, w / 2),
                        math.max(w - 40, w / 2),
                      ),
                      center.dy - radius - 9,
                      align: .5,
                      width: 80,
                      strong: active,
                      color: g.ink,
                    );
                  }
                  g.hit(
                    Rect.fromCircle(center: center, radius: radius + 3),
                    labels[i],
                    tips(i),
                    index: i,
                  );
                }
              },
            );
          },
        );
      },
    );
    final list = ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: math.min(_ChartHeight.of(context) ?? 244, 318),
      ),
      child: ListView.builder(
        primary: false,
        shrinkWrap: true,
        itemCount: math.min(limit, order.length),
        itemBuilder: (_, j) {
          final i = order[j];
          final delta = _delta(
            context,
            _get(values, i),
            _get(old, i),
            p['goodWhen'],
            format: p['format'],
          );
          return MouseRegion(
            onEnter: (_) => _highlight(i),
            onExit: (_) => _highlight(null),
            child: DwoAction(
              onPressed: () => _highlight(_hover == i ? null : i),
              selected: _hover == i,
              child: Container(
                decoration: BoxDecoration(
                  color: _hover == i ? d.accent.withValues(alpha: .12) : null,
                  borderRadius: BorderRadius.circular(6),
                ),
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 7),
                child: Row(
                  spacing: 7,
                  children: [
                    Icon(FLucideIcons.mapPin, size: 13, color: color(i)),
                    Expanded(
                      child: _caption(
                        context,
                        labels[i],
                        color: d.textPrimary,
                        lines: 1,
                      ),
                    ),
                    Flexible(
                      child: _caption(
                        context,
                        amount(i),
                        color: d.textPrimary,
                        lines: 1,
                      ),
                    ),
                    if (delta != null) Flexible(child: delta),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    return _stack([
      if (!points)
        _chips(
          context,
          [
            (key: 'count', label: context.tr('数值'), detail: ''),
            (key: 'total', label: context.tr('总占比'), detail: ''),
          ],
          [total ? 'total' : 'count'],
          (key) => setState(() => _total = key == 'total'),
        ),
      if (points && groupNames.isNotEmpty)
        Wrap(
          spacing: 9,
          runSpacing: 4,
          children: [
            for (final (i, name) in groupNames.indexed)
              _tag(context, name, color: palette[i % palette.length]),
          ],
        ),
      LayoutBuilder(
        builder: (_, b) => b.maxWidth > 580
            ? Row(
                spacing: 12,
                children: [
                  Expanded(flex: 3, child: map),
                  Expanded(flex: 2, child: list),
                ],
              )
            : _stack([map, list]),
      ),
    ]);
  }
}
