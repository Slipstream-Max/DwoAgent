part of 'view.dart';

// 0.20.4 plots all the samples within a single slot. Keep its scale,
// density and label geometry, and use the same slot centers for hits,
// axis labels and drawing. Paint with Dwo fonts, including CJK labels.
class _StandardTrend extends StatefulWidget {
  const _StandardTrend({required this.node, required this.palette});
  final ui.ElementNode node;
  final List<Color> palette;
  @override
  State<_StandardTrend> createState() => _StandardTrendState();
}

class _StandardTrendState extends State<_StandardTrend> {
  final hidden = <String>{};
  int? focus;
  double _focusY = 0;
  final _scroll = ScrollController();

  void _dismiss() {
    if (focus != null) setState(() => focus = null);
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_dismiss);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.node;
    final d = context.dwo;
    final raw = n.props['labels'], series = n.props['series'];
    final labels = raw is List ? [for (final l in raw) '$l'] : <String>[];
    final names = <String>[], all = <List<double?>>[];
    if (series is List) {
      for (final v in series) {
        final props = v is ui.ElementNode ? v.props : v;
        if (props is! Map || props['values'] is! List) continue;
        names.add('${props["category"] ?? ""}');
        all.add([
          for (final item in (props['values'] as List).take(labels.length))
            if (item is num && item.isFinite) item.toDouble() else null,
        ]);
      }
    }
    if (labels.isEmpty || names.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Center(
          child: Text(
            context.tr('暂无数据'),
            style: DwoText.bodySmall.copyWith(color: d.textSecondary),
          ),
        ),
      );
    }
    final colors = widget.palette;
    final axis = DwoText.hint.copyWith(color: d.textSecondary);
    final xLabel = n.stringOf('xLabel'), yLabel = n.stringOf('yLabel');
    final selected = focus != null && focus! < labels.length ? focus : null;
    final height = n.numOf('height', 214).toDouble().clamp(138.0, 640.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          runSpacing: 4,
          spacing: 8,
          children: [
            if (yLabel.isNotEmpty) Text(yLabel, style: axis),
            if (xLabel.isNotEmpty) Text(xLabel, style: axis),
          ],
        ),
        LayoutBuilder(
          builder: (context, box) {
            final width = box.hasBoundedWidth ? box.maxWidth : 300.0;
            if (width < 64) return const SizedBox.shrink();
            final layout = ui.cartesianLayout(
              categories: labels,
              all: all,
              stacked: false,
              viewport: Size(width, height - 12),
              density: n.stringOf('density', 'default'),
              condensed:
                  n.props['condensed'] == true ||
                  (n.props['condensed'] == null &&
                      n.props['density'] == null &&
                      labels.length * 48 <= width - 40),
              tickVariant: n.props['tickVariant'] as String?,
            );
            final domain = layout.domain;
            final tick = ui.axisTickFormatter(domain.ticks);
            // Measure in the actual app font. The package uses a default
            // TextPainter whose width differs from the desktop's typeface.
            final gutter = math.min(
              width * .35,
              domain.ticks.fold<double>(layout.axisW, (w, t) {
                final p = TextPainter(
                  text: TextSpan(text: tick(t), style: axis),
                  textDirection: TextDirection.ltr,
                )..layout();
                final widest = math.max(w, p.width + 10);
                p.dispose();
                return widest;
              }),
            );
            final content = layout.needsScroll
                ? layout.contentWidth
                : width - gutter;
            final slot = content / labels.length;
            final plotH = height - math.max(layout.labelH, 26) - 12;
            void locate(Offset p) {
              final index = (p.dx / slot).floor().clamp(0, labels.length - 1);
              if (index != focus) {
                setState(() {
                  focus = index;
                  _focusY = p.dy;
                });
              }
            }

            final plot = MouseRegion(
              onHover: (e) => locate(e.localPosition),
              onExit: (_) => _dismiss(),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapUp: (d) => locate(d.localPosition),
                onLongPressStart: (d) => locate(d.localPosition),
                onLongPressMoveUpdate: (d) => locate(d.localPosition),
                child: CustomPaint(
                  size: Size(content, height),
                  painter: _TrendPainter(
                    layout: layout,
                    plotH: plotH,
                    labels: labels,
                    values: all,
                    colors: colors,
                    hidden: {
                      for (final (i, name) in names.indexed)
                        if (hidden.contains(name)) i,
                    },
                    selected: selected,
                    variant: n.stringOf('variant', 'natural'),
                    area: n.component == 'AreaChart',
                    style: axis,
                    grid: d.borderSoft,
                  ),
                ),
              ),
            );
            return SizedBox(
              height: height,
              child: Row(
                children: [
                  SizedBox(
                    width: gutter,
                    child: Stack(
                      children: [
                        for (final t in domain.ticks)
                          Positioned(
                            top: ui.yForValue(t, domain, plotH),
                            right: 7,
                            left: 0,
                            height: 16,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerRight,
                              child: Text(tick(t), style: axis),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: TapRegion(
                      key: const ValueKey('openui-trend-viewport'),
                      onTapOutside: (_) => _dismiss(),
                      child: Stack(
                        children: [
                          layout.needsScroll
                              ? ScrollConfiguration(
                                  behavior: ScrollConfiguration.of(context)
                                      .copyWith(scrollbars: false),
                                  child: Scrollbar(
                                    controller: _scroll,
                                    thumbVisibility: true,
                                    thickness: 3,
                                    child: SingleChildScrollView(
                                      controller: _scroll,
                                      primary: false,
                                      scrollDirection: Axis.horizontal,
                                      child: plot,
                                    ),
                                  ),
                                )
                              : plot,
                          // Keep the readout in viewport coordinates, outside
                          // both the scrolling canvas and the layout of the axes.
                          if (selected != null)
                            _ChartPointTip(
                              anchor: Offset(
                                (selected + .5) * slot -
                                    (layout.needsScroll && _scroll.hasClients
                                        ? _scroll.offset
                                        : 0),
                                _focusY,
                              ),
                              plotHeight: plotH + 8,
                              label: labels[selected],
                              rows: [
                                for (final (i, name) in names.indexed)
                                  if (!hidden.contains(name))
                                    (
                                      color: colors[i % colors.length],
                                      name: name,
                                      value: switch (all[i].elementAtOrNull(
                                        selected,
                                      )) {
                                        final value? => _format(value),
                                        null => '—',
                                      },
                                    ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
        Wrap(
          spacing: 12,
          runSpacing: 4,
          children: [
            for (final (i, name) in names.indexed)
              DwoAction(
                onPressed: () => setState(() {
                  if (!hidden.remove(name)) hidden.add(name);
                }),
                selected: !hidden.contains(name),
                radius: DwoMetrics.shellPillRadius,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 4,
                    horizontal: 5,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 6,
                    children: [
                      Container(
                        height: 3,
                        width: 14,
                        decoration: BoxDecoration(
                          color: hidden.contains(name)
                              ? d.border
                              : colors[i % colors.length],
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      Flexible(
                        child: Text(
                          name,
                          style: DwoText.bodySmall.copyWith(
                            color: hidden.contains(name)
                                ? d.textSecondary
                                : d.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// Values float next to the crosshair. They never take up a row in the
/// dashboard or intercept gestures meant for the plot beneath them.
class _ChartPointTip extends StatelessWidget {
  const _ChartPointTip({
    required this.anchor,
    required this.plotHeight,
    required this.label,
    required this.rows,
  });

  final Offset anchor;
  final double plotHeight;
  final String label;
  final List<({Color color, String name, String value})> rows;

  @override
  Widget build(BuildContext context) {
    final d = context.dwo;
    final muted = DwoText.hint.copyWith(color: d.textSecondary);
    final valueStyle = DwoText.badge.copyWith(
      color: d.textPrimary,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      height: plotHeight,
      child: IgnorePointer(
        child: CustomSingleChildLayout(
          delegate: _PointTipPosition(anchor),
          child: FittedBox(
            key: const ValueKey('openui-chart-point-tip'),
            fit: BoxFit.scaleDown,
            child: Container(
              padding: DwoMetrics.shellHoverCardPadding,
              decoration: BoxDecoration(
                color: d.menu,
                borderRadius: BorderRadius.circular(
                  DwoMetrics.shellHoverCardRadius,
                ),
                border: Border.all(
                  color: d.menuBorder,
                  width: DwoMetrics.hairlineOf(context),
                ),
                boxShadow: DwoMetrics.shellPopupShadow,
              ),
              child: IntrinsicWidth(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 3,
                  children: [
                    if (label.isNotEmpty)
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 180),
                        child: Text(
                          label,
                          style: muted,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    for (final row in rows)
                      Row(
                        spacing: 6,
                        children: [
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: row.color,
                              shape: BoxShape.circle,
                            ),
                            child: const SizedBox.square(dimension: 6),
                          ),
                          if (row.name.isNotEmpty)
                            Expanded(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 110,
                                ),
                                child: Text(
                                  row.name,
                                  style: muted,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          Text(row.value, style: valueStyle),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PointTipPosition extends SingleChildLayoutDelegate {
  const _PointTipPosition(this.anchor);
  final Offset anchor;

  static const _inset = 4.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen().deflate(const EdgeInsets.all(_inset));

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    const gap = 12.0;
    final right = anchor.dx + gap;
    final left = anchor.dx - gap - childSize.width;
    final fitsRight = right + childSize.width <= size.width - _inset;
    final fitsLeft = left >= _inset;
    final x = fitsRight
        ? right
        : fitsLeft
        ? left
        : anchor.dx - childSize.width / 2;
    // Narrow panes may not fit either side. Place it above or below the finger.
    final y = fitsRight || fitsLeft
        ? anchor.dy - childSize.height / 2
        : anchor.dy > size.height / 2
        ? anchor.dy - childSize.height - gap
        : anchor.dy + gap;
    return Offset(
      x.clamp(_inset, size.width - childSize.width - _inset),
      y.clamp(_inset, size.height - childSize.height - _inset),
    );
  }

  @override
  bool shouldRelayout(_PointTipPosition oldDelegate) =>
      anchor != oldDelegate.anchor;
}

class _TrendPainter extends CustomPainter {
  const _TrendPainter({
    required this.layout,
    required this.plotH,
    required this.labels,
    required this.values,
    required this.hidden,
    required this.colors,
    required this.selected,
    required this.variant,
    required this.area,
    required this.style,
    required this.grid,
  });
  final ui.CartesianLayout layout;
  final double plotH;
  final List<String> labels;
  final List<List<double?>> values;
  final Set<int> hidden;
  final List<Color> colors;
  final int? selected;
  final String variant;
  final bool area;
  final TextStyle style;
  final Color grid;
  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || plotH <= 0) return;
    final domain = layout.domain;
    final step = size.width / labels.length;
    double x(int i) => (i + .5) * step;
    double y(double value) => 8 + ui.yForValue(value, domain, plotH);
    final line = Paint()
      ..strokeWidth = 1
      ..color = grid;
    for (final t in domain.ticks) {
      canvas.drawLine(Offset(0, y(t)), Offset(size.width, y(t)), line);
    }
    if (selected case final i?) {
      canvas.drawLine(Offset(x(i), 8), Offset(x(i), plotH + 8), line);
    }
    for (final (si, series) in values.indexed) {
      if (hidden.contains(si)) continue;
      final color = colors[si % colors.length];
      final pen = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..color = color;
      Path? path;
      Offset? end;
      double start = 0;
      for (var i = 0; i <= series.length; i++) {
        final v = i < series.length ? series[i] : null;
        if (v == null) {
          if (path != null && end != null) {
            if (area) {
              final fill = Path.from(path)
                ..lineTo(end.dx, y(0))
                ..lineTo(start, y(0))
                ..close();
              canvas.drawPath(
                fill,
                Paint()..color = color.withValues(alpha: .12),
              );
            }
            canvas.drawPath(path, pen);
            if (start == end.dx) {
              canvas.drawCircle(end, 2.5, Paint()..color = color);
            }
          }
          path = null;
          end = null;
          continue;
        }
        final p = Offset(x(i), y(v));
        if (path == null || end == null) {
          start = p.dx;
          path = Path()..moveTo(p.dx, p.dy);
        } else if (variant == 'step') {
          path
            ..lineTo(p.dx, end.dy)
            ..lineTo(p.dx, p.dy);
        } else if (variant == 'natural' && series.length > 2) {
          final middle = (end.dx + p.dx) * .5;
          path.cubicTo(middle, end.dy, middle, p.dy, p.dx, p.dy);
        } else {
          path.lineTo(p.dx, p.dy);
        }
        if (selected == i) canvas.drawCircle(p, 3.5, Paint()..color = color);
        end = p;
      }
    }
    final stride = math.max(
      layout.labelInterval,
      layout.condensed ? (32 / step).ceil() : 1,
    );
    for (var i = 0; i < labels.length; i += stride) {
      final tp = TextPainter(
        text: TextSpan(text: labels[i], style: style),
        maxLines: math.max(1, layout.lineCap),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
        ellipsis: '…',
      )..layout(maxWidth: math.max(1, layout.labelWidth - 3));
      canvas.save();
      canvas.translate(
        x(i).clamp(
          tp.width / 2,
          math.max(tp.width / 2, size.width - tp.width / 2),
        ),
        plotH + 14,
      );
      canvas.rotate(layout.labelAngle);
      tp.paint(canvas, Offset(-tp.width / 2, 0));
      canvas.restore();
      tp.dispose();
    }
  }

  @override
  bool shouldRepaint(_TrendPainter oldDelegate) => true;
}
