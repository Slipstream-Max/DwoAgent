part of 'settings_usage.dart';

// Same bright data palette as the storage chart. UI accents stay separate.
const _lightUsageColors = [
  Color(0xFF4F93FF),
  Color(0xFF9B6BFF),
  Color(0xFF34C77B),
  Color(0xFFFFA940),
  Color(0xFF2CB5C0),
  Color(0xFFEC5B7E),
  Color(0xFFE0B422),
  Color(0xFF7B8FA6),
];
const _darkUsageColors = [
  Color(0xFF5FA8FF),
  Color(0xFFB38CFF),
  Color(0xFF4CD696),
  Color(0xFFFFB55A),
  Color(0xFF43C7D2),
  Color(0xFFF1809C),
  Color(0xFFE9C54A),
  Color(0xFF94A3B8),
];

class _UsageHeatmapSection extends StatefulWidget {
  const _UsageHeatmapSection({
    required this.days,
    required this.message,
    required this.selectedDate,
    required this.onSelect,
  });
  final List<DailyUsagePoint> days;
  final String message;
  final String? selectedDate;
  final ValueChanged<String>? onSelect;

  @override
  State<_UsageHeatmapSection> createState() => _UsageHeatmapSectionState();
}

class _UsageHeatmapSectionState extends State<_UsageHeatmapSection> {
  _HeatmapMetric _metric = _HeatmapMetric.tokens;

  @override
  Widget build(BuildContext context) {
    final l10n = DwoL10n.of(context);
    return _UsageSection(
      title: l10n.t('使用热力图'),
      subtitle: l10n.t('近一年'),
      action: _UsageTabs<_HeatmapMetric>(
        value: _metric,
        options: [
          (_HeatmapMetric.tokens, 'Tokens'),
          (_HeatmapMetric.requests, l10n.t('调用数')),
        ],
        onChanged: (value) => setState(() => _metric = value),
      ),
      child: widget.days.isEmpty || widget.onSelect == null
          ? _UsageMessage(text: widget.message, minHeight: 122)
          : _UsageHeatmap(
              days: widget.days,
              metric: _metric,
              selectedDate: widget.selectedDate,
              onSelect: widget.onSelect!,
            ),
    );
  }
}

class _UsageHeatmap extends StatelessWidget {
  const _UsageHeatmap({
    required this.days,
    required this.metric,
    required this.selectedDate,
    required this.onSelect,
  });
  final List<DailyUsagePoint> days;
  final _HeatmapMetric metric;
  final String? selectedDate;
  final ValueChanged<String> onSelect;

  int _value(DailyUsagePoint day) =>
      metric == _HeatmapMetric.tokens ? day.totalTokens : day.requestCount;

  @override
  Widget build(BuildContext context) {
    final l10n = DwoL10n.of(context);
    final dwo = context.dwo;
    final dark = context.isDark;
    final neutral = Color.alphaBlend(
      dwo.rowFill,
      Color.alphaBlend(dwo.glassFill, dwo.surface),
    );
    final tint = dark ? const Color(0xFF301E56) : Colors.white;
    final accent = dark ? _darkUsageColors[1] : _lightUsageColors[0];
    final palette = [
      neutral,
      for (final t in [.22, .44, .72]) Color.lerp(tint, accent, t)!,
      accent,
    ];
    final peak = days.fold<int>(0, (peak, day) => math.max(peak, _value(day)));
    final first = _calendarDate(days.first.date);
    final leading = (first?.weekday ?? 1) - 1;
    final weeks = (days.length + leading + 6) ~/ 7;
    final names = l10n.isEnglish
        ? const ['Mon', '', 'Wed', '', 'Fri', '', '']
        : const ['一', '', '三', '', '五', '', ''];
    final months = <int, String>{};
    for (var i = 0; i < days.length; i++) {
      if (!days[i].date.endsWith('-01')) continue;
      final date = _calendarDate(days[i].date);
      if (date != null && date.day == 1) {
        months[(i + leading) ~/ 7] = l10n.isEnglish
            ? const [
                'Jan',
                'Feb',
                'Mar',
                'Apr',
                'May',
                'Jun',
                'Jul',
                'Aug',
                'Sep',
                'Oct',
                'Nov',
                'Dec',
              ][date.month - 1]
            : '${date.month}月';
      }
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        spacing: 12,
        children: [
          Expanded(
            child: DwoReveal(
              duration: const Duration(milliseconds: 560),
              child: LayoutBuilder(
                builder: (context, size) {
                  const gap = _HeatmapPainter.gap;
                  final axis = l10n.isEnglish ? 29.0 : 18.0;
                  final cell =
                      ((size.maxWidth - axis - (weeks - 1) * gap) / weeks)
                          .clamp(8.0, 18.0);
                  final stride = cell + gap;
                  final grid = RepaintBoundary(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          height: 18,
                          width: axis + weeks * stride - gap,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              for (final month in months.entries)
                                Positioned(
                                  left: axis + month.key * stride,
                                  top: 0,
                                  child: Text(
                                    month.value,
                                    style: _usageText(context, size: 11),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SizedBox(
                              width: axis,
                              child: Column(
                                spacing: gap,
                                children: [
                                  for (final name in names)
                                    SizedBox(
                                      height: cell,
                                      child: Align(
                                        alignment: Alignment.centerLeft,
                                        child: Text(
                                          name,
                                          style: _usageText(context, size: 11),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            _HeatmapGrid(
                              painter: _HeatmapPainter(
                                days: days,
                                leading: leading,
                                cell: cell,
                                metric: metric,
                                peak: peak,
                                palette: palette,
                                selectedDate: selectedDate,
                                selectionColor: dwo.textPrimary,
                                l10n: l10n,
                                onSelect: onSelect,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                  return axis + weeks * stride - gap <= size.maxWidth + .01
                      ? grid
                      : SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          reverse: true,
                          child: grid,
                        );
                },
              ),
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 3,
            children: [
              Text(l10n.t('多'), style: _usageText(context, size: 11)),
              for (final color in palette.reversed)
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              Text(l10n.t('少'), style: _usageText(context, size: 11)),
            ],
          ),
        ],
      ),
    );
  }
}

/// One pointer target for the year. Only the hovered day needs a tooltip.
class _HeatmapGrid extends StatefulWidget {
  const _HeatmapGrid({required this.painter});
  final _HeatmapPainter painter;

  @override
  State<_HeatmapGrid> createState() => _HeatmapGridState();
}

class _HeatmapGridState extends State<_HeatmapGrid> {
  int? _hovered;

  void _track(PointerEvent event) {
    final index = widget.painter.indexAt(event.localPosition);
    if (_hovered != index) setState(() => _hovered = index);
  }

  @override
  Widget build(BuildContext context) {
    final painter = widget.painter;
    final index = _hovered;
    final day = index == null ? null : painter.days.elementAtOrNull(index);
    return MouseRegion(
      onEnter: _track,
      onHover: _track,
      cursor: day == null ? MouseCursor.defer : SystemMouseCursors.click,
      child: Listener(
        onPointerDown: _track,
        child: RawTooltip(
          semanticsTooltip: null,
          ignorePointer: true,
          // Selecting a date doesn't leave this shared hover region. Keep
          // tracking the next cell until the pointer actually exits.
          enableTapToDismiss: false,
          hoverDelay: const Duration(milliseconds: 60),
          positionDelegate: (details) => positionDependentBox(
            size: details.overlaySize,
            childSize: details.tooltipSize,
            target:
                details.target -
                details.targetSize.center(Offset.zero) +
                painter.rectAt(index ?? 0).center,
            verticalOffset: 14,
            preferBelow: false,
          ),
          tooltipBuilder: (context, animation) {
            if (day == null) return const SizedBox.shrink();
            return FadeTransition(
              opacity: animation,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                decoration: _usageTipDecoration(context),
                child: RichText(
                  textScaler: MediaQuery.textScalerOf(context),
                  text: TextSpan(
                    text: '${day.date}  ',
                    style: _usageText(context, primary: true),
                    children: [
                      TextSpan(
                        text: painter.description(day),
                        style: _usageText(context),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
          child: GestureDetector(
            excludeFromSemantics: true,
            onTapUp: (details) {
              final i = painter.indexAt(details.localPosition);
              if (i != null) painter.onSelect(painter.days[i].date);
            },
            child: CustomPaint(
              key: const ValueKey('usage-heatmap-grid'),
              size: painter.size,
              painter: painter,
            ),
          ),
        ),
      ),
    );
  }
}

/// Weeks run left to right. Painting, hit testing and screen readers use
/// the same cell geometry, including the blanks around partial weeks.
class _HeatmapPainter extends CustomPainter {
  const _HeatmapPainter({
    required this.days,
    required this.leading,
    required this.cell,
    required this.metric,
    required this.peak,
    required this.palette,
    required this.selectedDate,
    required this.selectionColor,
    required this.l10n,
    required this.onSelect,
  });

  static const gap = 3.0;
  final List<DailyUsagePoint> days;
  final int leading;
  final double cell;
  final _HeatmapMetric metric;
  final int peak;
  final List<Color> palette;
  final String? selectedDate;
  final Color selectionColor;
  final DwoL10n l10n;
  final ValueChanged<String> onSelect;

  double get stride => cell + gap;
  Size get size =>
      Size(((days.length + leading + 6) ~/ 7) * stride - gap, 7 * stride - gap);

  Rect rectAt(int index) {
    final slot = leading + index;
    return Rect.fromLTWH((slot ~/ 7) * stride, (slot % 7) * stride, cell, cell);
  }

  int? indexAt(Offset point) {
    if (!size.contains(point)) return null;
    final index = (point.dx ~/ stride) * 7 + point.dy ~/ stride - leading;
    return index >= 0 && index < days.length && rectAt(index).contains(point)
        ? index
        : null;
  }

  String description(DailyUsagePoint day) =>
      day.totalTokens == 0 && day.requestCount == 0
      ? l10n.t('无调用记录')
      : '${formatUsageTokens(day.totalTokens)} Tokens · ${formatUsageCount(day.requestCount)} ${l10n.t('次调用')} · ${l10n.t('缓存命中')} ${day.cacheHitPercent}%';

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    for (var i = 0; i < days.length; i++) {
      final day = days[i];
      final value = metric == _HeatmapMetric.tokens
          ? day.totalTokens
          : day.requestCount;
      final level = value <= 0 || peak <= 0
          ? 0
          : (math.sqrt(value / peak) * 4).ceil().clamp(1, 4);
      final rect = RRect.fromRectAndRadius(rectAt(i), const Radius.circular(3));
      canvas.drawRRect(rect, paint..color = palette[level]);
      if (selectedDate == day.date) {
        canvas.drawRRect(
          rect.deflate(.75),
          Paint()
            ..color = selectionColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5,
        );
      }
    }
  }

  @override
  SemanticsBuilderCallback get semanticsBuilder =>
      (size) => [
        for (final (index, day) in days.indexed)
          CustomPainterSemantics(
            key: ValueKey('usage-cell-${day.date}'),
            rect: rectAt(index),
            properties: SemanticsProperties(
              textDirection: TextDirection.ltr,
              label: '${day.date}  ${description(day)}',
              selected: selectedDate == day.date,
              button: true,
              onTap: () => onSelect(day.date),
            ),
          ),
      ];

  @override
  bool shouldRepaint(_HeatmapPainter old) =>
      days != old.days ||
      cell != old.cell ||
      metric != old.metric ||
      selectedDate != old.selectedDate ||
      selectionColor != old.selectionColor ||
      !listEquals(palette, old.palette);

  @override
  bool shouldRebuildSemantics(_HeatmapPainter old) =>
      days != old.days ||
      cell != old.cell ||
      selectedDate != old.selectedDate ||
      l10n.language != old.l10n.language;
}

class _UsageTrend extends StatelessWidget {
  const _UsageTrend({
    required this.summary,
    required this.colors,
    required this.modelOrder,
    required this.selectedDate,
    required this.onSelect,
  });
  final UsageSummary summary;
  final Map<String, Color> colors;
  final List<String> modelOrder;
  final String? selectedDate;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final points = <String, Map<String, int>>{};
    for (final point in summary.dailyModels) {
      (points[point.date] ??= {})[point.model] = point.totalTokens;
    }
    final peak = summary.daily.fold<int>(
      0,
      (peak, day) => math.max(peak, day.totalTokens),
    );
    final unit = peak > 3
        ? math.pow(10, (math.log(peak / 3) / math.ln10).floor()).toInt()
        : 1;
    final step = math.max(unit, (peak / (3 * unit)).ceil() * unit);
    final days = summary.daily;
    const plotHeight = 144.0;
    const axis = 42.0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          if (modelOrder.isNotEmpty)
            Wrap(
              spacing: 16,
              runSpacing: 4,
              children: [
                for (final model in modelOrder)
                  _UsageModelLabel(
                    name: _shortModel(model),
                    color: colors[model]!,
                  ),
              ],
            ),
          LayoutBuilder(
            builder: (context, size) {
              final ticks = math.max(1, ((size.maxWidth - axis) / 44).floor());
              final every = days.length <= ticks
                  ? 1
                  : (days.length / math.min(ticks, 6)).ceil();
              return SizedBox(
                height: plotHeight + 18,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    for (var tick = 0; tick <= 3; tick++)
                      Positioned(
                        left: 0,
                        top: plotHeight * tick / 3 - 6,
                        width: axis,
                        child: Text(
                          formatUsageTokens(step * (3 - tick)),
                          style: _usageText(context, size: 11),
                        ),
                      ),
                    Positioned.fill(
                      left: axis,
                      child: DwoReveal(
                        key: ValueKey(
                          'usage-trend-${summary.fromDate}-${summary.toDate}-${days.length}',
                        ),
                        duration: const Duration(milliseconds: 620),
                        child: RepaintBoundary(
                          child: Row(
                            children: [
                              for (var index = 0; index < days.length; index++)
                                Expanded(
                                  child: _TrendDay(
                                    day: days[index],
                                    height: plotHeight,
                                    maximum: 3 * step,
                                    values: [
                                      for (final model in modelOrder)
                                        if (points[days[index].date]?[model]
                                            case final int tokens
                                            when tokens > 0)
                                          (
                                            model: model,
                                            color: colors[model]!,
                                            tokens: tokens,
                                          ),
                                    ],
                                    showLabel: index % every == 0,
                                    selected: selectedDate == days[index].date,
                                    onTap: () => onSelect(days[index].date),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (peak == 0)
                      Positioned.fill(
                        left: axis,
                        bottom: 18,
                        child: IgnorePointer(
                          child: Center(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: Color.alphaBlend(
                                  context.dwo.glassFill,
                                  context.dwo.surface,
                                ),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(8),
                                child: Text(
                                  DwoL10n.of(context).t('无调用记录'),
                                  style: _usageText(context),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

typedef _TokenSegment = ({String model, Color color, int tokens});

class _TrendDay extends StatelessWidget {
  const _TrendDay({
    required this.day,
    required this.height,
    required this.maximum,
    required this.values,
    required this.showLabel,
    required this.selected,
    required this.onTap,
  });
  final DailyUsagePoint day;
  final double height;
  final int maximum;
  final List<_TokenSegment> values;
  final bool showLabel;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final date = _calendarDate(day.date);
    return Column(
      children: [
        SizedBox(
          key: ValueKey('usage-bar-${day.date}'),
          height: height,
          child: _UsageTip(
            rich: WidgetSpan(
              child: _UsageDetail(
                title: day.date,
                tokens: day.totalTokens,
                values: values,
              ),
            ),
            child: Semantics(
              label:
                  '${day.date}, ${formatUsageTokens(day.totalTokens)} Tokens',
              selected: selected,
              child: Material(
                color: selected ? context.dwo.rowFill : Colors.transparent,
                borderRadius: BorderRadius.circular(4),
                child: InkWell(
                  canRequestFocus: false,
                  hoverColor: context.dwo.rowFill,
                  borderRadius: BorderRadius.circular(4),
                  onTap: onTap,
                  child: LayoutBuilder(
                    builder: (context, size) {
                      // The edges of two consecutive dates meet on the same lattice.
                      final columns = math.max(
                        3,
                        (size.maxWidth / 6.5).round(),
                      );
                      final width = size.maxWidth - size.maxWidth / columns;
                      final barHeight = height * day.totalTokens / maximum;
                      final dotsHeight = math.max(0.0, height - barHeight - 3);
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          if (dotsHeight > 0)
                            Align(
                              alignment: Alignment.topCenter,
                              child: IgnorePointer(
                                child: CustomPaint(
                                  size: Size(size.maxWidth, dotsHeight),
                                  painter: _BarPixels(
                                    context.dwo.textSecondary.withValues(
                                      alpha: context.isDark ? .28 : .24,
                                    ),
                                    columns,
                                  ),
                                ),
                              ),
                            ),
                          if (values.isNotEmpty && barHeight > 0)
                            Align(
                              alignment: Alignment.bottomCenter,
                              child: ClipRRect(
                                borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(3),
                                ),
                                child: SizedBox(
                                  width: width,
                                  height: barHeight,
                                  child: Column(
                                    children: [
                                      for (final value in values.reversed)
                                        Expanded(
                                          flex: value.tokens,
                                          child: ColoredBox(
                                            color: value.color,
                                            child: const SizedBox.expand(),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
        if (showLabel && date != null)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: SizedBox(
              height: 14,
              child: OverflowBox(
                minWidth: 40,
                maxWidth: 40,
                child: Text(
                  '${date.month}/${date.day}',
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  style: _usageText(context, size: 11),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _BarPixels extends CustomPainter {
  const _BarPixels(this.color, this.columns);
  final Color color;
  final int columns;

  @override
  void paint(Canvas canvas, Size size) {
    final pitch = size.width / columns;
    final edge = math.min(pitch * .4, 1.7);
    final paint = Paint()..color = color;
    for (var column = 0; column < columns; column++) {
      final x = (column + .5) * pitch - edge / 2;
      for (var y = 2.0; y + edge <= size.height; y += 7) {
        canvas.drawRect(Rect.fromLTWH(x, y, edge, edge), paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _BarPixels oldDelegate) =>
      oldDelegate.columns != columns || oldDelegate.color != color;
}

BoxDecoration _usageTipDecoration(BuildContext context) => BoxDecoration(
  color: context.dwo.menu,
  borderRadius: BorderRadius.circular(8),
  border: Border.all(color: context.dwo.menuBorder),
  boxShadow: [context.dwo.floatingShadow],
);

class _UsageTip extends StatelessWidget {
  const _UsageTip({required this.rich, required this.child});
  final InlineSpan rich;
  final Widget child;

  @override
  Widget build(BuildContext context) => Tooltip(
    richMessage: rich,
    preferBelow: false,
    verticalOffset: 14,
    waitDuration: const Duration(milliseconds: 60),
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
    decoration: _usageTipDecoration(context),
    child: child,
  );
}

class _UsageModelLabel extends StatelessWidget {
  const _UsageModelLabel({
    required this.name,
    required this.color,
    this.dotSize = 8,
  });
  final String name;
  final Color color;
  final double dotSize;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 5,
    children: [
      Container(
        width: dotSize,
        height: dotSize,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(dotSize == 8 ? 2 : dotSize),
        ),
      ),
      Flexible(
        child: Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: _usageText(context, size: 12),
        ),
      ),
    ],
  );
}

class _UsageDetail extends StatelessWidget {
  const _UsageDetail({
    required this.title,
    required this.tokens,
    required this.values,
  });
  final String title;
  final int tokens;
  final List<_TokenSegment> values;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 222,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 5,
      children: [
        Row(
          spacing: 8,
          children: [
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _usageText(
                  context,
                  primary: true,
                ).copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            Text(
              '${formatUsageTokens(tokens)} Tokens',
              style: _usageText(context, size: 12),
            ),
          ],
        ),
        if (values.isEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              DwoL10n.of(context).t('无调用记录'),
              style: _usageText(context),
            ),
          ),
        if (values.isNotEmpty) ...[
          const DwoDivider(),
          for (final v in values.take(10))
            Row(
              spacing: 6,
              children: [
                Expanded(
                  child: _UsageModelLabel(
                    name: _shortModel(v.model),
                    color: v.color,
                  ),
                ),
                Text(
                  formatUsageTokens(v.tokens),
                  style: _usageText(context, size: 12, primary: true),
                ),
                SizedBox(
                  width: 30,
                  child: Text(
                    _pct(tokens > 0 ? v.tokens / tokens : 0),
                    textAlign: TextAlign.right,
                    style: _usageText(context, size: 11),
                  ),
                ),
              ],
            ),
          if (values.length > 10)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '+${values.length - 10} ${DwoL10n.of(context).t('模型')}',
                style: _usageText(context, size: 12),
              ),
            ),
        ],
      ],
    ),
  );
}
