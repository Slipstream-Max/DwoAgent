import 'package:flutter/material.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_row.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/task_models.dart';
import '../model/task_schedule.dart';

/// 状态那几种颜色：`已完成` / `执行中` 走 `$accent`，
/// `失败` 走 `$danger`，`排队中` / `已取消` 淡一档（稿子 `已取消` 那行连图标
/// 一起是 `$text-2`）。
Color taskRunColor(BuildContext context, TaskRunStatus status) {
  final dwo = context.dwo;
  return switch (status) {
    TaskRunStatus.completed || TaskRunStatus.running => dwo.accent,
    TaskRunStatus.failed => dwo.danger,
    TaskRunStatus.queued ||
    TaskRunStatus.cancelled ||
    TaskRunStatus.skipped ||
    TaskRunStatus.missed => dwo.textSecondary,
  };
}

IconData taskRunIcon(TaskRunStatus status) => switch (status) {
  TaskRunStatus.queued => FLucideIcons.hourglass,
  TaskRunStatus.running => FLucideIcons.loaderCircle,
  TaskRunStatus.completed => FLucideIcons.circleCheck,
  TaskRunStatus.failed => FLucideIcons.circleX,
  TaskRunStatus.cancelled => FLucideIcons.circleSlash,
  TaskRunStatus.skipped || TaskRunStatus.missed => FLucideIcons.clockAlert,
};

/// 历史那行右边的时间：`今天 09:00 · 12.4s`。
///
/// 还在跑的（`执行中` / `排队中`）没有时长，尾巴上写状态；
/// 跑完的写用时（`finished_at - started_at`，一位小数）。
String taskRunTimeLabel(DateTime now, TaskRun run) {
  final clock = taskRelativeLabel(now, run.startedAt);
  final tail = switch (run.status) {
    TaskRunStatus.running => DwoL10n.translate('运行中'),
    TaskRunStatus.queued => DwoL10n.translate('排队中'),
    _ =>
      run.duration == null
          ? '—'
          : '${(run.duration!.inMilliseconds / 1000).toStringAsFixed(1)}s',
  };
  return '$clock · $tail';
}

/// 执行历史里的一行（稿子 `Run …`）：高 64 / 圆角 12 / 左右 18。
///
/// 左边一个状态图标，然后 `名字 · 状态 · 触发方式`，右边是时间 + chevron。
/// 列表页那行写任务名，详情页写 `第 12 次`（稿子就是这两种）。
class TaskRunRow extends StatelessWidget {
  const TaskRunRow({
    super.key,
    required this.run,
    required this.now,
    required this.title,
    this.onTap,
  });

  final TaskRun run;
  final DateTime now;
  final String title;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final color = taskRunColor(context, run.status);

    return MouseRegion(
      cursor: onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: DwoMetrics.taskRunRowHeight,
          padding: DwoMetrics.taskRunRowPadding,
          decoration: BoxDecoration(
            color: dwo.glassFill,
            borderRadius: BorderRadius.circular(DwoMetrics.taskRunRowRadius),
            border: Border.all(color: dwo.borderSoft),
          ),
          child: Row(
            spacing: DwoMetrics.sectionHeadGap,
            children: [
              Icon(
                taskRunIcon(run.status),
                size: DwoMetrics.taskRunIcon,
                color: color,
              ),
              Text(
                title,
                style: DwoText.runJob.copyWith(color: dwo.textPrimary),
              ),
              Tooltip(
                message: [
                  if (run.dueAt case final due?)
                    '${DwoL10n.translate('计划时间')}: ${taskAbsoluteLabel(due)}',
                  if (run.firedAt case final fired?)
                    '${DwoL10n.translate('实际触发')}: ${taskAbsoluteLabel(fired)}',
                  ?run.finishReason,
                  ?run.error,
                ].join('\n'),
                child: Text(
                  run.statusLabel,
                  style: DwoText.runStatus.copyWith(color: color),
                ),
              ),
              Text(
                run.sourceLabel,
                style: DwoText.runSource.copyWith(color: dwo.textSecondary),
              ),
              const Spacer(),
              Text(
                taskRunTimeLabel(now, run),
                style: DwoText.runTime.copyWith(color: dwo.textSecondary),
              ),
              Icon(
                FLucideIcons.chevronRight,
                size: DwoMetrics.taskRunChevron,
                color: dwo.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 卡片上那颗计划胶囊（`每天 09:00`）。
class TaskScheduleChip extends StatelessWidget {
  const TaskScheduleChip({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return Container(
      height: DwoMetrics.taskScheduleRowHeight,
      padding: DwoMetrics.taskChipPadding,
      decoration: BoxDecoration(
        color: dwo.glassTrack,
        borderRadius: BorderRadius.circular(DwoMetrics.taskChipRadius),
      ),
      child: Row(
        spacing: DwoMetrics.taskChipGap,
        children: [
          Icon(
            FLucideIcons.clock3,
            size: DwoMetrics.taskChipIcon,
            color: dwo.textSecondary,
          ),
          Text(
            label,
            style: DwoText.scheduleChip.copyWith(color: dwo.textPrimary),
          ),
        ],
      ),
    );
  }
}

/// `生效星期` 里的一格（36×36 / 圆角 10）：选中是 `$accent` 底 + `$accent` 描边，
/// 没选中是 `$glass-inset` + `$border-soft`。
class TaskDayToggle extends StatelessWidget {
  const TaskDayToggle({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: DwoMetrics.editorDay,
          height: DwoMetrics.editorDay,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? dwo.accent : dwo.glassInset,
            borderRadius: BorderRadius.circular(DwoMetrics.editorDayRadius),
            border: Border.all(color: selected ? dwo.accent : dwo.borderSoft),
          ),
          child: Text(
            label,
            style: DwoText.dayLabel.copyWith(
              color: selected ? dwo.onAccent : dwo.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// 页头那排筛子（`全部项目` / `所有任务` / `所有结果`）：高 38 / 圆角 10 /
/// `$glass-fill` 底 + `$border-soft` 描边，值 + chevron。
class TaskFilter extends StatelessWidget {
  const TaskFilter({
    super.key,
    required this.label,
    required this.options,
    required this.onSelected,
  });

  final String label;
  final List<String> options;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return Container(
      height: DwoMetrics.taskFilterHeight,
      padding: DwoMetrics.taskFilterPadding,
      decoration: BoxDecoration(
        color: dwo.glassFill,
        borderRadius: BorderRadius.circular(DwoMetrics.taskFilterRadius),
        border: Border.all(color: dwo.borderSoft),
      ),
      child: DwoChoice(
        options: options,
        value: label,
        onSelected: onSelected,
        child: Row(
          spacing: DwoMetrics.taskFilterGap,
          children: [
            Text(
              label,
              style: DwoText.filterLabel.copyWith(color: dwo.textPrimary),
            ),
            Icon(
              FLucideIcons.chevronDown,
              size: DwoMetrics.taskFilterChevron,
              color: dwo.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}
