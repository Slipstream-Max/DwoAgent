part of 'view.dart';

String _format(num n) => n == n.round() ? n.toStringAsFixed(0) : '$n';

class _Grid extends StatelessWidget {
  const _Grid({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, size) {
      if (children.isEmpty) return const SizedBox.shrink();
      final scale = MediaQuery.textScalerOf(context).scale(13) / 13;
      if (size.maxWidth < children.length * (74 * scale + 6)) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: children,
        );
      }
      return Row(
        spacing: 10,
        children: [for (final widget in children) Expanded(child: widget)],
      );
    },
  );
}

class _Metric extends StatelessWidget {
  const _Metric({
    required this.title,
    required this.value,
    required this.unit,
    this.icon,
  });
  final String title, unit;
  final num value;
  final String? icon;

  @override
  Widget build(BuildContext context) {
    final d = context.dwo;
    final glyph = switch (icon) {
      'gauge' => FLucideIcons.gauge,
      'timer' => FLucideIcons.timer,
      'memory' => FLucideIcons.memoryStick,
      _ => null,
    };
    return LayoutBuilder(
      builder: (_, size) {
        final compact =
            size.maxWidth < MediaQuery.textScalerOf(context).scale(140);
        return DwoGlassCard(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 7 : 16,
            vertical: 13,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 6,
            children: [
              Row(
                spacing: 7,
                children: [
                  if (!compact && glyph != null)
                    Icon(glyph, size: 15, color: d.accent),
                  Flexible(
                    child: Text(
                      title,
                      style: DwoText.bodySmall.copyWith(color: d.textSecondary),
                    ),
                  ),
                ],
              ),
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: _format(value),
                      style: (compact ? DwoText.dialogTitle : DwoText.pageTitle)
                          .copyWith(color: d.textPrimary),
                    ),
                    TextSpan(
                      text: '  $unit',
                      style: (compact ? DwoText.hint : DwoText.bodySmall)
                          .copyWith(color: d.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Table extends StatelessWidget {
  const _Table({
    required this.headers,
    required this.rows,
    this.selected,
    this.onSelected,
  });
  final ValueChanged<String>? onSelected;
  final List<String> headers;
  final List<List> rows;
  final String? selected;

  @override
  Widget build(BuildContext context) {
    final d = context.dwo;
    return LayoutBuilder(
      builder: (_, size) {
        final narrow =
            size.maxWidth < MediaQuery.textScalerOf(context).scale(380);
        Widget row(List cells, {bool header = false}) {
          final active = !header && cells.first == selected;
          final content = DecoratedBox(
            decoration: BoxDecoration(
              color: active ? d.accent.withValues(alpha: .14) : null,
              borderRadius: BorderRadius.circular(DwoMetrics.shellPillRadius),
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                vertical: 8,
                horizontal: narrow ? 4 : 10,
              ),
              child: Row(
                spacing: 4,
                children: [
                  for (final (i, cell) in cells.indexed)
                    Expanded(
                      flex: i == 0 && cells.length > 1 ? 2 : 3,
                      child: cell is Widget
                          ? cell
                          : Text(
                              narrow && header
                                  ? '$cell'.replaceFirst(' (', '\n(')
                                  : '$cell',
                              textAlign: i == 0
                                  ? TextAlign.start
                                  : TextAlign.end,
                              style:
                                  (header && narrow
                                          ? DwoText.hint
                                          : DwoText.bodySmall)
                                      .copyWith(
                                        color: header
                                            ? d.textSecondary
                                            : d.textPrimary,
                                        fontWeight: active
                                            ? FontWeight.w600
                                            : null,
                                        fontFeatures: const [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                            ),
                    ),
                ],
              ),
            ),
          );
          if (header || onSelected == null) return content;
          return DwoAction(
            selected: active,
            radius: DwoMetrics.shellPillRadius,
            onPressed: () => onSelected!('${cells.first}'),
            child: content,
          );
        }

        final table = Column(
          children: [
            row(headers, header: true),
            const DwoDivider(),
            const SizedBox(height: 4),
            for (final values in rows) row(values),
          ],
        );
        final minWidth =
            headers.length * MediaQuery.textScalerOf(context).scale(72);
        if (!size.hasBoundedWidth) {
          return SizedBox(width: minWidth, child: table);
        }
        if (size.maxWidth >= minWidth) return table;
        return SingleChildScrollView(
          primary: false,
          scrollDirection: Axis.horizontal,
          child: SizedBox(width: minWidth, child: table),
        );
      },
    );
  }
}

class _LineChart extends StatefulWidget {
  const _LineChart({
    required this.title,
    required this.axis,
    required this.unit,
    required this.x,
    required this.y,
  });
  final String title, axis, unit;
  final List<num> x, y;

  @override
  State<_LineChart> createState() => _LineChartState();
}

class _LineChartState extends State<_LineChart> {
  int? hover;
  int? pinned;

  @override
  Widget build(BuildContext context) {
    final d = context.dwo;
    final x = widget.x, y = widget.y;
    final index = (hover ?? pinned ?? x.length - 1).clamp(0, x.length - 1);
    final top = math.max(1, y.reduce(math.max)).toDouble();
    final step = math
        .pow(10, (math.log(top / 4) / math.ln10).floor())
        .toDouble();
    final ceiling = (top / (4 * step)).ceil() * 4 * step;
    final axisStyle = DwoText.hint.copyWith(color: d.textSecondary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Text(
              widget.title,
              style: DwoText.rowTitle.copyWith(color: d.textPrimary),
            ),
            Text.rich(
              TextSpan(
                style: DwoText.bodySmall.copyWith(color: d.textSecondary),
                children: [
                  TextSpan(text: '${widget.axis} ${x.last}  ·  '),
                  TextSpan(
                    text: '${_format(y.last)} ${widget.unit}',
                    style: DwoText.fieldLabel.copyWith(color: d.accent),
                  ),
                ],
              ),
            ),
          ],
        ),
        LayoutBuilder(
          builder: (_, size) {
            final width = size.maxWidth;
            final height = (width * .31).clamp(134.0, 212.0);
            final left = MediaQuery.textScalerOf(context).scale(30);
            final span = math.max(width - left - 12, 1.0);
            final points = [
              for (var i = 0; i < x.length; i++)
                Offset(
                  left + (x[i] - x.first) / (x.last - x.first) * span,
                  height * (1 - y[i] / ceiling),
                ),
            ];
            int nearest(double dx) {
              var best = 0;
              for (var i = 1; i < points.length; i++) {
                if ((points[i].dx - dx).abs() < (points[best].dx - dx).abs()) {
                  best = i;
                }
              }
              return best;
            }

            // Label actual x positions, dropping crowded ticks, never data points.
            final ticks = <int>[0];
            final gap = MediaQuery.textScalerOf(context).scale(27);
            for (var i = 1; i < points.length - 1; i++) {
              if (points[i].dx - points[ticks.last].dx >= gap &&
                  points.last.dx - points[i].dx >= gap) {
                ticks.add(i);
              }
            }
            ticks.add(points.length - 1);
            return Semantics(
              label: [
                for (var i = 0; i < x.length; i++)
                  '${widget.axis} ${x[i]}，${y[i]} ${widget.unit}',
              ].join('，'),
              child: MouseRegion(
                cursor: SystemMouseCursors.precise,
                onHover: (event) {
                  final next = nearest(event.localPosition.dx);
                  if (hover != next) setState(() => hover = next);
                },
                onExit: (_) => setState(() => hover = null),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (event) {
                    final next = nearest(event.localPosition.dx);
                    setState(() => pinned = pinned == next ? null : next);
                  },
                  child: Padding(
                    padding: const EdgeInsets.only(top: 7),
                    child: SizedBox(
                      height:
                          height + MediaQuery.textScalerOf(context).scale(26),
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Positioned(
                            top: 0,
                            left: 0,
                            right: 0,
                            height: height,
                            child: CustomPaint(
                              painter: _Series(
                                points,
                                index,
                                d.accent,
                                d.divider,
                                d.surface,
                                DwoMetrics.hairlineOf(context),
                              ),
                            ),
                          ),
                          for (var i = 0; i <= 4; i++)
                            Positioned(
                              left: 0,
                              top: height * (1 - i / 4),
                              child: FractionalTranslation(
                                translation: const Offset(0, -.5),
                                child: Text(
                                  _format(ceiling * i / 4),
                                  style: axisStyle,
                                ),
                              ),
                            ),
                          for (final i in ticks)
                            Positioned(
                              left: points[i].dx,
                              top: height + 7,
                              child: FractionalTranslation(
                                translation: const Offset(-.5, 0),
                                child: Text('${x[i]}', style: axisStyle),
                              ),
                            ),
                          if (hover != null || pinned != null)
                            _ChartPointTip(
                              anchor: points[index],
                              plotHeight: height,
                              label: '${widget.axis} ${x[index]}',
                              rows: [
                                (
                                  color: d.accent,
                                  name: '',
                                  value: '${_format(y[index])} ${widget.unit}',
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _Series extends CustomPainter {
  const _Series(
    this.points,
    this.index,
    this.ink,
    this.grid,
    this.surface,
    this.stroke,
  );
  final List<Offset> points;
  final int index;
  final Color ink, grid, surface;
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final a = points.first.dx, b = points.last.dx;
    final pen = Paint()
      ..strokeWidth = stroke
      ..color = grid;
    for (var i = 0; i <= 4; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(a, y), Offset(b, y), pen);
    }
    final line = Path()..addPolygon(points, false);
    final area = Path.from(line)
      ..lineTo(b, size.height)
      ..lineTo(a, size.height)
      ..close();
    canvas.drawPath(
      area,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [ink.withValues(alpha: .2), ink.withValues(alpha: .01)],
        ).createShader(Offset.zero & size),
    );
    canvas.drawPath(
      line,
      pen
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 2
        ..color = ink,
    );
    final point = points[index];
    canvas.drawLine(
      point,
      Offset(point.dx, size.height),
      pen
        ..strokeWidth = 1
        ..color = ink.withValues(alpha: .45),
    );
    canvas.drawCircle(
      point,
      8,
      pen
        ..style = PaintingStyle.fill
        ..color = ink.withValues(alpha: .15),
    );
    canvas.drawCircle(point, 4.5, pen..color = ink);
    canvas.drawCircle(point, 2.4, pen..color = surface);
  }

  @override
  bool shouldRepaint(_Series oldDelegate) =>
      index != oldDelegate.index ||
      ink != oldDelegate.ink ||
      grid != oldDelegate.grid ||
      surface != oldDelegate.surface ||
      stroke != oldDelegate.stroke ||
      points != oldDelegate.points;
}
