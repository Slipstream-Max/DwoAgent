import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsProperties;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_reveal.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/usage_models.dart';
import '../state/usage_controller.dart';

part 'settings_usage_charts.dart';
part 'settings_usage_sessions.dart';

const _pageSize = 5;

enum _HeatmapMetric { tokens, requests }

enum _SessionOrder { usage, recent }

DateTime? _calendarDate(String? date) => date == null || date.isEmpty
    ? null
    : DateTime.tryParse('${date}T00:00:00Z');

String _isoDate(DateTime date) => date.toIso8601String().substring(0, 10);

String _shortDate(BuildContext context, DateTime date) =>
    DwoL10n.of(context).isEnglish
    ? '${date.month}/${date.day}'
    : '${date.month}月${date.day}日';

String _pct(double share) =>
    share > 0 && share < .01 ? '<1%' : '${(share * 100).round()}%';

String _shortModel(String model) {
  final slash = model.indexOf('/');
  return slash > 0 && slash + 1 < model.length
      ? model.substring(slash + 1)
      : model;
}

TextStyle _usageText(
  BuildContext context, {
  double size = 13,
  bool primary = false,
  FontWeight? weight,
}) => DwoText.bodySmall.copyWith(
  fontSize: size,
  fontWeight: weight,
  color: primary ? context.dwo.textPrimary : context.dwo.textSecondary,
  fontFeatures: const [FontFeature.tabularFigures()],
);

/// Settings model usage. Only the trend and session list share the paged range.
class SettingsUsageSection extends ConsumerStatefulWidget {
  const SettingsUsageSection({super.key});

  @override
  ConsumerState<SettingsUsageSection> createState() =>
      _SettingsUsageSectionState();
}

class _SettingsUsageSectionState extends ConsumerState<SettingsUsageSection> {
  int _days = 30;
  int _window = 0;
  String? _selectedDate;
  final _colorIndices = <String, int>{};

  void _setWindow(int days, int window) => setState(() {
    _days = days;
    _window = window;
    _selectedDate = null;
  });

  void _select(String? date, DateTime today) => setState(() {
    _selectedDate = _selectedDate == date ? null : date;
    final selected = _calendarDate(_selectedDate);
    if (selected != null) _window = today.difference(selected).inDays ~/ _days;
  });

  Color _modelColor(BuildContext context, String model) {
    final palette = context.isDark ? _darkUsageColors : _lightUsageColors;
    return palette[_colorIndices.putIfAbsent(
          model,
          () => _colorIndices.length,
        ) %
        palette.length];
  }

  @override
  Widget build(BuildContext context) {
    final l10n = DwoL10n.of(context);
    final overviewAsync = ref.watch(usageOverviewProvider);
    final overview = overviewAsync.value;
    final today = _calendarDate(overview?.toDate);
    final oldest = _calendarDate(overview?.fromDate);
    final historyLength = today != null && oldest != null
        ? today.difference(oldest).inDays + 1
        : 0;
    final window = historyLength > 0
        ? math.min(_window, (historyLength - 1) ~/ _days)
        : 0;
    final end = historyLength > 0
        ? today!.subtract(Duration(days: window * _days))
        : null;
    final start = historyLength > 0
        ? today!.subtract(
            Duration(
              days: math.min(historyLength - 1, (window + 1) * _days - 1),
            ),
          )
        : null;
    final selected = _calendarDate(_selectedDate);
    final selectedDate =
        selected != null &&
            start != null &&
            end != null &&
            !selected.isBefore(start) &&
            !selected.isAfter(end)
        ? _selectedDate
        : null;

    final periodQuery = end == null
        ? null
        : (days: _days, endDate: _isoDate(end));
    final periodAsync = periodQuery == null
        ? null
        : ref.watch(usagePeriodProvider(periodQuery));
    final period = periodAsync?.value;
    // 选中日期只影响会话列表：趋势图继续用整段区间，避免选中时整张图重画。
    final dayQuery = periodQuery != null && selectedDate != null
        ? (days: _days, endDate: periodQuery.endDate, date: selectedDate)
        : null;
    final overviewMessage = l10n.t(
      overviewAsync.isLoading ? '正在加载模型用量…' : '模型用量数据暂时读不出来',
    );
    final periodMessage = periodQuery == null
        ? overviewMessage
        : l10n.t(periodAsync!.isLoading ? '正在加载模型用量…' : '模型用量数据暂时读不出来');

    final tokensByModel = <String, int>{};
    for (final point in period?.dailyModels ?? const <DailyModelUsage>[]) {
      tokensByModel.update(
        point.model,
        (sum) => sum + point.totalTokens,
        ifAbsent: () => point.totalTokens,
      );
    }
    final modelOrder = tokensByModel.keys.toList()
      ..sort((a, b) {
        final comparison = tokensByModel[b]!.compareTo(tokensByModel[a]!);
        return comparison == 0 ? a.compareTo(b) : comparison;
      });
    final colors = <String, Color>{
      for (final model in modelOrder) model: _modelColor(context, model),
    };

    final rangeLabel = start == null || end == null
        ? '—'
        : '${_shortDate(context, start)} – ${_shortDate(context, end)}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: DwoMetrics.settingsCardGap,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: DwoButton(
            key: const ValueKey('usage-refresh'),
            label: l10n.t('刷新'),
            icon: FLucideIcons.refreshCw,
            // 和「存储管理」那颗刷新同档；compact 只用于面板头。
            size: DwoButtonSize.small,
            onPressed:
                overviewAsync.isLoading || (periodAsync?.isLoading ?? false)
                ? null
                : () {
                    ref.invalidate(usageOverviewProvider);
                    if (periodQuery != null) {
                      ref.invalidate(usagePeriodProvider(periodQuery));
                    }
                    if (dayQuery != null) {
                      ref.invalidate(usageDaySessionsProvider(dayQuery));
                    }
                  },
          ),
        ),
        _UsageOverview(totals: overview?.totals),
        _UsageHeatmapSection(
          days: overview?.daily ?? const [],
          message: overviewMessage,
          selectedDate: selectedDate,
          onSelect: today == null ? null : (date) => _select(date, today),
        ),
        _UsageSection(
          title: l10n.t('模型 Token 用量趋势'),
          action: Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              _UsageTabs<int>(
                value: _days,
                options: [(7, l10n.t('7 天')), (30, l10n.t('30 天'))],
                onChanged: (days) {
                  if (days != _days) _setWindow(days, window * _days ~/ days);
                },
              ),
              _UsagePager(
                label: rangeLabel,
                labelKey: const ValueKey('usage-period-range'),
                previousLabel: l10n.t('上一时间段'),
                nextLabel: l10n.t('下一时间段'),
                previous: (window + 1) * _days < historyLength
                    ? () => _setWindow(_days, window + 1)
                    : null,
                next: window > 0 ? () => _setWindow(_days, window - 1) : null,
              ),
            ],
          ),
          child: period == null || start == null || end == null || today == null
              ? _UsageMessage(text: periodMessage, minHeight: 211)
              : _UsageTrend(
                  summary: period,
                  colors: colors,
                  modelOrder: modelOrder,
                  selectedDate: selectedDate,
                  onSelect: (date) => _select(date, today),
                ),
        ),
        _UsageSessionSection(
          periodQuery: periodQuery,
          dayQuery: dayQuery,
          period: period,
          periodMessage: periodMessage,
          onClear: selectedDate != null && today != null
              ? () => _select(null, today)
              : null,
          modelColor: _modelColor,
        ),
      ],
    );
  }
}

class _UsageOverview extends StatelessWidget {
  const _UsageOverview({required this.totals});
  final UsageTotals? totals;

  @override
  Widget build(BuildContext context) {
    final l10n = DwoL10n.of(context);
    final t = totals ?? const UsageTotals.empty();
    final avg = t.activeDays > 0 ? (t.totalTokens / t.activeDays).round() : 0;
    final items = [
      (
        FLucideIcons.sparkles,
        context.dwo.accent,
        l10n.t('总 Token 消耗'),
        formatUsageTokens(t.totalTokens),
        '${l10n.t('入')} ${formatUsageTokens(t.inputTokens)} · ${l10n.t('出')} ${formatUsageTokens(t.outputTokens)}',
      ),
      (
        FLucideIcons.zap,
        const Color(0xFF34C77B),
        l10n.t('缓存命中率'),
        '${t.cacheHitPercent}%',
        '${l10n.t('已命中')} ${formatUsageTokens(t.cachedTokens)}',
      ),
      (
        FLucideIcons.activity,
        const Color(0xFF9E6FF5),
        l10n.t('模型调用次数'),
        formatUsageCount(t.requestCount),
        '${l10n.t('活跃')} ${t.activeDays} ${l10n.t('天')}',
      ),
      (
        FLucideIcons.flame,
        const Color(0xFFF39C38),
        l10n.t('连续活跃'),
        '${t.streakDays} ${l10n.t('天')}',
        '${l10n.t('日均')} ${formatUsageTokens(avg)}',
      ),
    ];
    return DwoGlassCard(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final columns = constraints.maxWidth >= 560 ? 4 : 2;
          return Column(
            spacing: 10,
            children: [
              for (var from = 0; from < items.length; from += columns) ...[
                if (from > 0) const DwoDivider(indent: 12, endIndent: 12),
                Row(
                  children: [
                    for (var i = from; i < from + columns; i++) ...[
                      if (i > from)
                        SizedBox(
                          height: 46,
                          width: 1,
                          child: ColoredBox(color: context.dwo.divider),
                        ),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Column(
                            spacing: 2,
                            children: [
                              Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                spacing: 5,
                                children: [
                                  Icon(
                                    items[i].$1,
                                    color: items[i].$2,
                                    size: 14,
                                  ),
                                  Flexible(
                                    child: Text(
                                      items[i].$3,
                                      style: _usageText(
                                        context,
                                        weight: FontWeight.w500,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
                              ),
                              Text(
                                totals == null ? '—' : items[i].$4,
                                style: DwoText.tileTitle.copyWith(
                                  fontSize: 21,
                                  color: context.dwo.textPrimary,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              Text(
                                totals == null ? '—' : items[i].$5,
                                style: _usageText(context, size: 12),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _UsageSection extends StatelessWidget {
  const _UsageSection({
    required this.title,
    this.subtitle,
    required this.action,
    required this.child,
  });
  final String title;
  final String? subtitle;
  final Widget action;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: DwoMetrics.settingsHeadGap,
    children: [
      LayoutBuilder(
        builder: (context, constraints) {
          final heading = Wrap(
            spacing: DwoMetrics.sectionHeadGap,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                title,
                style: DwoText.sectionHead.copyWith(
                  // 跟 `DwoSectionHead` 一致：小节标题是次级色。
                  color: context.dwo.textSecondary,
                ),
              ),
              if (subtitle case final text?)
                // 和「归档的会话 2」那颗计数同款：14 / w500 / 次级色。
                Text(
                  text,
                  style: DwoText.sectionCount.copyWith(
                    color: context.dwo.textSecondary,
                  ),
                ),
            ],
          );
          return constraints.maxWidth >= 640
              ? Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  spacing: 8,
                  children: [
                    Flexible(child: heading),
                    Flexible(flex: 2, child: action),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 6,
                  children: [heading, action],
                );
        },
      ),
      DwoGlassCard(padding: EdgeInsets.zero, child: child),
    ],
  );
}

class _UsageTabs<T> extends StatelessWidget {
  const _UsageTabs({
    required this.value,
    required this.options,
    required this.onChanged,
  });
  final T value;
  final List<(T, String)> options;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(3),
    decoration: BoxDecoration(
      color: context.dwo.glassTrack,
      borderRadius: BorderRadius.circular(9),
      border: Border.all(color: context.dwo.borderSoft),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (option, label) in options)
          Semantics(
            selected: value == option,
            child: Material(
              color: value == option
                  ? context.dwo.glassThumb
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () => onChanged(option),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  child: Text(
                    label,
                    style: _usageText(
                      context,
                      primary: value == option,
                      weight: value == option
                          ? FontWeight.w600
                          : FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

class _UsagePager extends StatelessWidget {
  const _UsagePager({
    required this.label,
    this.labelKey,
    required this.previousLabel,
    required this.nextLabel,
    this.previous,
    this.next,
  });
  final String label;
  final Key? labelKey;
  final String previousLabel;
  final String nextLabel;
  final VoidCallback? previous;
  final VoidCallback? next;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 4,
    children: [
      _arrow(context, FLucideIcons.chevronLeft, previousLabel, previous),
      Flexible(
        child: Text(
          label,
          key: labelKey,
          style: _usageText(context, primary: true, weight: FontWeight.w500),
          textAlign: TextAlign.center,
        ),
      ),
      _arrow(context, FLucideIcons.chevronRight, nextLabel, next),
    ],
  );

  Widget _arrow(
    BuildContext context,
    IconData icon,
    String label,
    VoidCallback? callback,
  ) => IconButton(
    tooltip: label,
    icon: Icon(icon, size: 16),
    onPressed: callback,
    style: IconButton.styleFrom(
      padding: EdgeInsets.zero,
      minimumSize: const Size.square(30),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.standard,
      foregroundColor: context.dwo.textPrimary,
      disabledForegroundColor: context.dwo.textDisabled,
      backgroundColor: context.dwo.rowFill,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
    ),
  );
}

class _UsageMessage extends StatelessWidget {
  const _UsageMessage({required this.text, this.minHeight = 64});
  final String text;
  final double minHeight;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(minHeight: minHeight),
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: _usageText(context),
        ),
      ),
    ),
  );
}
