import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_surface.dart';
import '../../../design/components/dwo_reveal.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/task_models.dart';
import '../model/task_schedule.dart';
import '../model/task_timeline.dart';
import '../state/tasks_controller.dart';

/// 任务页的「甘特」看法：左边按项目分组，右边一条 3 天 / 一周的时间轴。
///
/// **柱子 = 计划触发点**，**圆角块 = 那次实际跑完的时长**（块从柱子起、贴在
/// 柱子右边，不画成从柱子中心往两边长）；两个触发点之间那条淡色带子是
/// `周期连接`，不是执行时长。还没到点的触发点画一颗虚线小方块。
///
/// 和列表共用同一份筛选结果（[TasksState.visibleJobs]）：状态页签 / 项目筛子
/// 一改，这儿跟着改。点项目名只看该项目，再点一下取消。
class TaskTimelineView extends ConsumerStatefulWidget {
  const TaskTimelineView({
    super.key,
    this.loading = false,
    this.onJobTap,
    this.onRunTap,
  });

  /// 首屏还在读任务清单：空状态改说「正在加载」。
  final bool loading;

  /// 点左栏任务名：打开编辑 / 详情。
  final ValueChanged<TaskJob>? onJobTap;

  /// 点执行块：有会话就跳到那次会话。
  final ValueChanged<TaskRun>? onRunTap;

  @override
  ConsumerState<TaskTimelineView> createState() => _TaskTimelineViewState();
}

class _TaskTimelineViewState extends ConsumerState<TaskTimelineView> {
  static const _threeDays = 3;
  static const _week = 7;
  static const _barTop =
      (DwoMetrics.taskTimelineRow - DwoMetrics.taskTimelineBar) / 2;

  int _span = _threeDays;
  late DateTime _start;

  @override
  void initState() {
    super.initState();
    _start = _startFor(ref.read(tasksNowProvider), _span);
  }

  /// `3 天` = 今天及前两天；`周` = 本机时区里这一周的周一。
  DateTime _startFor(DateTime now, int span) {
    final today = DateUtils.dateOnly(now);
    if (span == _threeDays) {
      return today.subtract(const Duration(days: _threeDays - 1));
    }
    return today.subtract(Duration(days: today.weekday - 1));
  }

  void _setSpan(int span) {
    if (span == _span) return;
    final now = ref.read(tasksNowProvider);
    setState(() {
      _span = span;
      _start = _startFor(now, span);
    });
  }

  void _shift(int direction) {
    setState(() {
      _start = _start.add(Duration(days: direction * _span));
    });
  }

  void _today() {
    final now = ref.read(tasksNowProvider);
    setState(() {
      _start = _startFor(now, _span);
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(tasksControllerProvider);
    final now = ref.watch(tasksNowProvider);
    final groups = _groups(state);
    final rangeEnd = _start.add(Duration(days: _span));
    final rowsHeight = groups.fold<double>(
      0,
      (sum, group) => sum + group.jobs.length * DwoMetrics.taskTimelineRow,
    );
    final chrome =
        DwoMetrics.taskTimelineHead +
        (groups.isEmpty ? 0 : DwoMetrics.taskTimelineRuler);
    final bodyHeight = groups.isEmpty ? 120.0 : rowsHeight;
    final desiredHeight = chrome + bodyHeight;

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : desiredHeight;
        final cardHeight = math.min(desiredHeight, math.max(chrome, maxHeight));
        final bodyViewport = math.max(0.0, cardHeight - chrome);

        return SizedBox(
          height: cardHeight,
          child: DwoGlassCard(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                _head(context),
                if (groups.isEmpty)
                  SizedBox(height: bodyViewport, child: _empty(context))
                else ...[
                  _ruler(context, now),
                  SizedBox(
                    height: bodyViewport,
                    child: dwoScrollView(
                      child: _body(
                        context,
                        state,
                        groups,
                        now,
                        rangeEnd,
                        constraints.maxWidth,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  /// 项目分组：按 `state.projects` 的顺序；不在列表里的（老数据 / 没有项目）
  /// 按 id 兜底排在后面。只留当前筛出来有任务的组。
  List<_TimelineGroup> _groups(TasksState state) {
    final byProject = <String, List<TaskJob>>{};
    for (final job in state.visibleJobs) {
      byProject.putIfAbsent(job.projectId, () => []).add(job);
    }

    final groups = <_TimelineGroup>[];
    for (final project in state.projects) {
      final jobs = byProject.remove(project.id);
      if (jobs == null) continue;
      groups.add(_TimelineGroup(project: project, jobs: jobs));
    }

    final rest = byProject.keys.toList()..sort();
    for (final id in rest) {
      final jobs = byProject[id]!..sort((a, b) => a.name.compareTo(b.name));
      groups.add(
        _TimelineGroup(
          project: TaskProject(id: id, name: jobs.first.project),
          jobs: jobs,
        ),
      );
    }
    return groups;
  }

  Widget _empty(BuildContext context) {
    final dwo = context.dwo;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 6,
        children: [
          Icon(FLucideIcons.calendarRange, size: 22, color: dwo.textSecondary),
          Text(
            widget.loading
                ? context.tr('正在加载规划任务…')
                : context.tr('这个范围里没有安排任务'),
            style: DwoText.taskMeta.copyWith(color: dwo.textSecondary),
          ),
        ],
      ),
    );
  }

  String _rangeLabel(BuildContext context) {
    final end = _start.add(Duration(days: _span - 1));
    if (DwoL10n.of(context).isEnglish) {
      const months = [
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
      ];
      return '${months[_start.month - 1]} ${_start.day} – '
          '${months[end.month - 1]} ${end.day}';
    }
    return '${_start.month}月${_start.day}日 – ${end.month}月${end.day}日';
  }

  Widget _head(BuildContext context) {
    final dwo = context.dwo;
    return Container(
      height: DwoMetrics.taskTimelineHead,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: dwo.borderSoft)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final english = DwoL10n.of(context).isEnglish;
          final showLegend =
              constraints.maxWidth > (english ? 860 : 750) &&
              MediaQuery.textScalerOf(context).scale(1) < 1.05;
          return Row(
            spacing: 10,
            children: [
              _MiniIconButton(
                icon: FLucideIcons.chevronLeft,
                tooltip: _span == _week
                    ? context.tr('上一周')
                    : _span == _threeDays
                    ? context.tr('前 3 天')
                    : context.tr('前一天'),
                onTap: () => _shift(-1),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 138),
                child: Text(
                  _rangeLabel(context),
                  textAlign: TextAlign.center,
                  style: DwoText.filterLabel.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: dwo.textPrimary,
                  ),
                ),
              ),
              _MiniIconButton(
                icon: FLucideIcons.chevronRight,
                tooltip: _span == _week
                    ? context.tr('下一周')
                    : _span == _threeDays
                    ? context.tr('后 3 天')
                    : context.tr('后一天'),
                onTap: () => _shift(1),
              ),
              const SizedBox(width: 2),
              _TextPill(label: context.tr('今天'), onTap: _today),
              const Spacer(),
              if (showLegend) ...[const _Legend(), const SizedBox(width: 6)],
              _SpanToggle(span: _span, onChanged: _setSpan),
            ],
          );
        },
      ),
    );
  }

  Widget _ruler(BuildContext context, DateTime now) {
    final dwo = context.dwo;
    final today = DateUtils.dateOnly(now);
    final days = [
      for (var i = 0; i < _span; i++) _start.add(Duration(days: i)),
    ];
    final sameMonth = days.every((day) => day.month == days.first.month);
    final english = DwoL10n.of(context).isEnglish;
    const weekdays = ['一', '二', '三', '四', '五', '六', '日'];
    const englishWeekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

    return Container(
      height: DwoMetrics.taskTimelineRuler,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: dwo.borderSoft)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: DwoMetrics.taskTimelineRail,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  context.tr('项目 / 任务'),
                  style: DwoText.taskMeta.copyWith(
                    fontSize: 11.5,
                    color: dwo.textSecondary,
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: Row(
              children: [
                for (final day in days)
                  Expanded(
                    child: Container(
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        border: Border(
                          left: day == days.first
                              ? BorderSide.none
                              : BorderSide(color: dwo.borderSoft),
                        ),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        spacing: 2,
                        children: [
                          Text(
                            english
                                ? englishWeekdays[day.weekday - 1]
                                : '周${weekdays[day.weekday - 1]}',
                            style: DwoText.taskMeta.copyWith(
                              fontSize: 11,
                              height: 1,
                              color: DateUtils.isSameDay(day, today)
                                  ? dwo.accent
                                  : dwo.textSecondary,
                            ),
                          ),
                          Text(
                            sameMonth
                                ? '${day.day}'
                                : '${day.month}/${day.day}',
                            style: DwoText.filterLabel.copyWith(
                              fontSize: 12.5,
                              height: 1,
                              fontWeight: FontWeight.w600,
                              color: DateUtils.isSameDay(day, today)
                                  ? dwo.accent
                                  : dwo.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(
    BuildContext context,
    TasksState state,
    List<_TimelineGroup> groups,
    DateTime now,
    DateTime rangeEnd,
    double maxWidth,
  ) {
    final dwo = context.dwo;
    final railWidth = DwoMetrics.taskTimelineRail;
    final laneWidth = math.max(0.0, maxWidth - railWidth);
    final heights = <double>[
      for (final group in groups)
        for (var i = 0; i < group.jobs.length; i++) DwoMetrics.taskTimelineRow,
    ];
    final totalHeight = heights.fold(0.0, (sum, height) => sum + height);
    final today = DateUtils.dateOnly(now);
    final todayIndex = today.isBefore(_start) || !today.isBefore(rangeEnd)
        ? null
        : today.difference(_start).inDays;
    final nowX = now.isBefore(_start) || !now.isBefore(rangeEnd)
        ? null
        : _x(now, _start, rangeEnd, laneWidth);

    final railRows = <Widget>[];
    final laneRows = <Widget>[];
    for (final group in groups) {
      for (final (index, job) in group.jobs.indexed) {
        final color = _jobColor(context, group.project, job);
        railRows.add(
          _jobRail(
            context,
            state,
            job,
            color,
            project: group.project,
            firstInProject: index == 0,
          ),
        );
        laneRows.add(
          _jobLane(context, state, job, color, now, rangeEnd, laneWidth),
        );
      }
    }

    return SizedBox(
      width: maxWidth,
      height: totalHeight,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: railWidth,
            child: Column(children: railRows),
          ),
          SizedBox(
            width: laneWidth,
            height: totalHeight,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: _GridPainter(
                      days: _span,
                      today: todayIndex,
                      line: dwo.borderSoft,
                      tint: dwo.accent.withValues(alpha: .035),
                    ),
                  ),
                ),
                Positioned.fill(
                  child: DwoReveal(
                    key: ValueKey(
                      'timeline-$_span-${state.projectId}-${groups.length}',
                    ),
                    duration: const Duration(milliseconds: 560),
                    child: Column(children: laneRows),
                  ),
                ),
                if (nowX != null) ...[
                  Positioned(
                    left: nowX,
                    top: 0,
                    bottom: 0,
                    width: 1.5,
                    child: IgnorePointer(
                      child: ColoredBox(
                        color: dwo.danger.withValues(alpha: .8),
                      ),
                    ),
                  ),
                  _nowPill(context, now, nowX, laneWidth),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Color _jobColor(BuildContext context, TaskProject project, TaskJob job) {
    final sectionColor = project.sectionColor(job.section);
    if (sectionColor != null) return sectionColor;
    return context.dwo.textSecondary.withValues(alpha: .62);
  }

  Widget _jobRail(
    BuildContext context,
    TasksState state,
    TaskJob job,
    Color color, {
    required TaskProject project,
    required bool firstInProject,
  }) {
    final dwo = context.dwo;
    final section = project.sectionLabel(job.section);
    final meta = [
      ?section,
      job.enabled
          ? job.scheduleLabel
          : '${job.statusLabel} · ${job.scheduleLabel}',
    ].join(' · ');
    final selected = state.projectId == project.id;

    // 46 高的行在最大字号下放不下「项目名 + 任务名 + 分区 / 计划」三行：先舍
    // 掉第三行，还不够就连项目名一起收掉 —— 行高和右边柱子的位置都不用跟着变。
    final scaler = MediaQuery.textScalerOf(context);
    final nameHeight = scaler.scale(12.5) * 1.15;
    final metaHeight = scaler.scale(10.5) * 1.15;
    final projectHeight = scaler.scale(10) * 1.1;
    var showProject = firstInProject;
    var showMeta = true;
    double needed() =>
        (showProject ? projectHeight + 1 : 0) +
        nameHeight +
        (showMeta ? metaHeight + 1 : 0);
    if (needed() > DwoMetrics.taskTimelineRow) showMeta = false;
    if (needed() > DwoMetrics.taskTimelineRow) showProject = false;

    return SizedBox(
      height: DwoMetrics.taskTimelineRow,
      child: Stack(
        children: [
          Positioned.fill(
            child: Tooltip(
              message: _jobTooltip(context, job),
              waitDuration: const Duration(milliseconds: 400),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => widget.onJobTap?.call(job),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 1,
                      children: [
                        if (showProject)
                          Padding(
                            padding: const EdgeInsets.only(left: 14),
                            child: Tooltip(
                              message: selected
                                  ? context.tr('取消只看这个项目')
                                  : '${context.tr('只看')} ${project.name}',
                              waitDuration: const Duration(milliseconds: 400),
                              child: MouseRegion(
                                cursor: SystemMouseCursors.click,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => ref
                                      .read(tasksControllerProvider.notifier)
                                      .setProject(selected ? null : project.id),
                                  child: Text(
                                    project.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: DwoText.taskMeta.copyWith(
                                      fontSize: 10,
                                      height: 1.1,
                                      letterSpacing: .15,
                                      fontWeight: FontWeight.w600,
                                      color: selected
                                          ? dwo.accent
                                          : dwo.textSecondary.withValues(
                                              alpha: .9,
                                            ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        Row(
                          spacing: 8,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                color: color,
                                shape: BoxShape.circle,
                              ),
                            ),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                spacing: 1,
                                children: [
                                  Text(
                                    job.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: DwoText.filterLabel.copyWith(
                                      fontSize: 12.5,
                                      height: 1.15,
                                      fontWeight: FontWeight.w500,
                                      color: job.enabled
                                          ? dwo.textPrimary
                                          : dwo.textSecondary,
                                    ),
                                  ),
                                  if (showMeta)
                                    Text(
                                      meta,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: DwoText.taskMeta.copyWith(
                                        fontSize: 10.5,
                                        height: 1.15,
                                        color: dwo.textSecondary,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 1,
            child: ColoredBox(color: dwo.borderSoft),
          ),
        ],
      ),
    );
  }

  Widget _jobLane(
    BuildContext context,
    TasksState state,
    TaskJob job,
    Color color,
    DateTime now,
    DateTime rangeEnd,
    double laneWidth,
  ) {
    final dwo = context.dwo;
    final entries = taskTimelineEntries(
      job: job,
      runs: state.runs,
      from: _start,
      to: rangeEnd,
    );
    final bars = <Widget>[];
    if (!job.enabled) {
      bars.add(
        Positioned(
          left: 0,
          right: 0,
          top: _barTop,
          height: DwoMetrics.taskTimelineBar,
          child: CustomPaint(
            painter: _DashedBorderPainter(
              color: color.withValues(alpha: .55),
              radius: DwoMetrics.taskTimelineBlockRadius,
            ),
          ),
        ),
      );
    } else {
      if (!job.plannedWhen.isOnce) {
        bars.addAll(_connections(entries, color, laneWidth, rangeEnd));
      }
      final dense =
          entries.length > 1 &&
          _x(entries[1].at, _start, rangeEnd, laneWidth) -
                  _x(entries.first.at, _start, rangeEnd, laneWidth) <
              10;
      final nextFuture = dense
          ? entries.indexWhere(
              (entry) => entry.run == null && entry.at.isAfter(now),
            )
          : -1;
      final denseLastRun = dense
          ? entries.lastIndexWhere((entry) => entry.run != null)
          : -1;
      for (final (index, entry) in entries.indexed) {
        final x = _x(entry.at, _start, rangeEnd, laneWidth);
        final run = entry.run;
        if (run != null) {
          final showBlock =
              !dense ||
              run.status == TaskRunStatus.failed ||
              index == denseLastRun;
          if (!showBlock) continue;
          final rawWidth = _width(run.duration, _start, rangeEnd, laneWidth);
          final available = math.max(0.0, laneWidth - x);
          final width = math.min(
            DwoMetrics.taskTimelinePillar +
                math.max(DwoMetrics.taskTimelineMinBlock, rawWidth),
            available,
          );
          if (width > 0) {
            bars.add(
              _runBlock(context, run, x, width, _runColor(context, color, run)),
            );
          }
        } else if (!job.plannedWhen.isOnce &&
            entry.at.isAfter(now) &&
            (!dense || index == nextFuture)) {
          final left = x + DwoMetrics.taskTimelinePillar;
          final available = math.max(0.0, laneWidth - left);
          if (available > 0) {
            bars.add(
              _pendingBlock(
                context,
                job,
                entry.at,
                left,
                math.min(DwoMetrics.taskTimelineMinBlock, available),
                color,
              ),
            );
          }
        }
        if (!dense ||
            (run != null &&
                (run.status == TaskRunStatus.failed ||
                    index == denseLastRun)) ||
            index == nextFuture ||
            index == 0 ||
            index == entries.length - 1) {
          bars.add(_pillar(context, job, entry, x, color));
        }
      }
    }

    return SizedBox(
      height: DwoMetrics.taskTimelineRow,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          ...bars,
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 1,
            child: ColoredBox(color: dwo.borderSoft),
          ),
        ],
      ),
    );
  }

  List<Widget> _connections(
    List<TaskTimelineEntry> entries,
    Color color,
    double laneWidth,
    DateTime rangeEnd,
  ) {
    if (entries.isEmpty) return const [];
    final xs = [
      for (final entry in entries) _x(entry.at, _start, rangeEnd, laneWidth),
    ];
    if (xs.length > 200) {
      return [
        Positioned(
          left: 0,
          top: _barTop,
          width: laneWidth,
          height: DwoMetrics.taskTimelineBar,
          child: IgnorePointer(
            child: ColoredBox(color: color.withValues(alpha: .1)),
          ),
        ),
      ];
    }
    final bands = <Widget>[];

    void band(double left, double right, double alpha) {
      final start = left.clamp(0.0, laneWidth);
      final end = right.clamp(0.0, laneWidth);
      if (end <= start) return;
      bands.add(
        Positioned(
          left: start,
          top: _barTop,
          width: end - start,
          height: DwoMetrics.taskTimelineBar,
          child: IgnorePointer(
            child: ColoredBox(color: color.withValues(alpha: alpha)),
          ),
        ),
      );
    }

    const halfPillar = DwoMetrics.taskTimelinePillar / 2;
    band(0, xs.first + halfPillar, .07);
    for (var i = 1; i < xs.length; i++) {
      band(xs[i - 1] + halfPillar, xs[i] + halfPillar, .16);
    }
    band(xs.last + halfPillar, laneWidth, .07);
    return bands;
  }

  Widget _runBlock(
    BuildContext context,
    TaskRun run,
    double x,
    double width,
    Color color,
  ) {
    return Positioned(
      left: x,
      top: _barTop,
      width: width,
      height: DwoMetrics.taskTimelineBar,
      child: Tooltip(
        message: _runTooltip(context, run),
        waitDuration: const Duration(milliseconds: 350),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => widget.onRunTap?.call(run),
            child: Container(
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(
                  DwoMetrics.taskTimelineBlockRadius,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _pendingBlock(
    BuildContext context,
    TaskJob job,
    DateTime at,
    double x,
    double width,
    Color color,
  ) {
    return Positioned(
      left: x,
      top: _barTop,
      width: width,
      height: DwoMetrics.taskTimelineBar,
      child: Tooltip(
        message: '${job.name}\n${taskAbsoluteLabel(at)} · ${context.tr('待执行')}',
        waitDuration: const Duration(milliseconds: 350),
        child: Container(
          decoration: BoxDecoration(
            color: color.withValues(alpha: .05),
            borderRadius: BorderRadius.circular(
              DwoMetrics.taskTimelineBlockRadius,
            ),
          ),
          child: CustomPaint(
            painter: _DashedBorderPainter(
              color: color.withValues(alpha: .65),
              radius: DwoMetrics.taskTimelineBlockRadius,
            ),
          ),
        ),
      ),
    );
  }

  Widget _pillar(
    BuildContext context,
    TaskJob job,
    TaskTimelineEntry entry,
    double x,
    Color color,
  ) {
    final oneShot = job.plannedWhen.isOnce;
    final width = oneShot
        ? DwoMetrics.taskTimelinePillar + 1
        : DwoMetrics.taskTimelinePillar;
    final height = oneShot
        ? DwoMetrics.taskTimelineBar + 6
        : DwoMetrics.taskTimelineBar;
    return Positioned(
      left: x,
      top: (DwoMetrics.taskTimelineRow - height) / 2,
      width: width,
      height: height,
      child: Tooltip(
        message: _entryTooltip(context, job, entry),
        waitDuration: const Duration(milliseconds: 350),
        child: Container(
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(oneShot ? 2 : 1),
            boxShadow: oneShot
                ? [
                    BoxShadow(
                      color: color.withValues(alpha: .35),
                      blurRadius: 5,
                      spreadRadius: 1,
                    ),
                  ]
                : null,
          ),
        ),
      ),
    );
  }

  Widget _nowPill(
    BuildContext context,
    DateTime now,
    double x,
    double laneWidth,
  ) {
    final dwo = context.dwo;
    const width = 42.0;
    final left = (x - width / 2)
        .clamp(0.0, math.max(0.0, laneWidth - width))
        .toDouble();
    return Positioned(
      left: left,
      top: 1,
      width: width,
      height: 18,
      child: IgnorePointer(
        child: Container(
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: dwo.danger,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            taskClock(now),
            style: const TextStyle(
              fontFamily: DwoFonts.cjk,
              fontFamilyFallback: DwoFonts.monoFallback,
              fontSize: 10,
              fontWeight: FontWeight.w600,
              color: Colors.white,
              height: 1,
            ),
          ),
        ),
      ),
    );
  }

  String _jobTooltip(BuildContext context, TaskJob job) {
    final lines = <String>[
      job.name,
      '${job.projectLabel} · ${job.scheduleLabel}',
      if (job.nextRunAt case final next?)
        '${context.tr('下次运行')} ${taskAbsoluteLabel(next)}',
      if (!job.enabled) job.statusLabel,
    ];
    return lines.join('\n');
  }

  String _entryTooltip(
    BuildContext context,
    TaskJob job,
    TaskTimelineEntry entry,
  ) {
    final when = taskAbsoluteLabel(entry.at);
    final run = entry.run;
    if (run == null) {
      return '${job.name}\n$when · '
          '${job.enabled ? context.tr('待执行') : job.statusLabel}';
    }
    return '${job.name}\n$when\n'
        '${run.statusLabel} · ${_durationLabel(context, run.duration)}';
  }

  String _runTooltip(BuildContext context, TaskRun run) {
    final duration = _durationLabel(context, run.duration);
    return '${run.job}\n${taskAbsoluteLabel(run.startedAt)}\n'
        '${run.statusLabel} · $duration';
  }

  String _durationLabel(BuildContext context, Duration? duration) {
    if (duration == null) return context.tr('执行中');
    final milliseconds = duration.inMilliseconds;
    if (milliseconds < 1000) return '${milliseconds}ms';
    final seconds = milliseconds / 1000;
    if (seconds < 60) return '${seconds.toStringAsFixed(1)}s';
    final minutes = seconds ~/ 60;
    final rest = seconds - minutes * 60;
    if (minutes < 60) return '${minutes}m ${rest.toStringAsFixed(0)}s';
    final hours = minutes ~/ 60;
    return '${hours}h ${(minutes - hours * 60).toString().padLeft(2, '0')}m';
  }

  Color _runColor(BuildContext context, Color color, TaskRun run) {
    final dwo = context.dwo;
    return switch (run.status) {
      TaskRunStatus.failed => dwo.danger,
      TaskRunStatus.skipped ||
      TaskRunStatus.missed ||
      TaskRunStatus.cancelled => dwo.textSecondary,
      _ => Color.lerp(color, Colors.white, .14)!,
    };
  }

  double _x(DateTime at, DateTime from, DateTime to, double width) {
    final total = to.difference(from).inMicroseconds;
    if (total <= 0) return 0;
    return at.difference(from).inMicroseconds / total * width;
  }

  double _width(Duration? duration, DateTime from, DateTime to, double width) {
    if (duration == null) return 0;
    final total = to.difference(from).inMicroseconds;
    if (total <= 0) return 0;
    return duration.inMicroseconds / total * width;
  }

  // __WIDGETS__
}

/// 一个项目分组；项目名只画在第一行左上角，不单独占一行。
class _TimelineGroup {
  const _TimelineGroup({required this.project, required this.jobs});

  final TaskProject project;
  final List<TaskJob> jobs;
}

/// 页头那颗 28×28 的小方按钮。
class _MiniIconButton extends StatelessWidget {
  const _MiniIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: dwo.glassFill,
              borderRadius: BorderRadius.circular(7),
              border: Border.all(color: dwo.borderSoft),
            ),
            child: Icon(icon, size: 15, color: dwo.textSecondary),
          ),
        ),
      ),
    );
  }
}

/// `今天` 那颗小胶囊。
class _TextPill extends StatelessWidget {
  const _TextPill({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: dwo.glassFill,
            borderRadius: BorderRadius.circular(7),
            border: Border.all(color: dwo.borderSoft),
          ),
          child: Text(
            label,
            style: DwoText.taskMeta.copyWith(
              fontSize: 11.5,
              color: dwo.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// `3 天 / 周` 那颗两档小开关。
class _SpanToggle extends StatelessWidget {
  const _SpanToggle({required this.span, required this.onChanged});

  final int span;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Container(
      height: DwoMetrics.taskTimelineToggleHeight,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: dwo.glassTrack,
        borderRadius: BorderRadius.circular(
          DwoMetrics.taskTimelineToggleRadius,
        ),
        border: Border.all(color: dwo.borderSoft),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [_spanButton(context, 3, '3天'), _spanButton(context, 7, '周')],
      ),
    );
  }

  Widget _spanButton(BuildContext context, int value, String label) {
    final dwo = context.dwo;
    final selected = span == value;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onChanged(value),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          height: 22,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? dwo.glassFill : Colors.transparent,
            borderRadius: BorderRadius.circular(5),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: .06),
                      blurRadius: 2,
                      offset: const Offset(0, 1),
                    ),
                  ]
                : null,
          ),
          child: Text(
            context.tr(label),
            style: DwoText.taskMeta.copyWith(
              fontSize: 11.5,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected ? dwo.textPrimary : dwo.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// 页头右侧那排图例：起始 / 执行时长 / 待执行 / 周期连接 / 一次性。
class _Legend extends StatelessWidget {
  const _Legend();

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 11,
      children: [
        _LegendItem(
          label: context.tr('起始'),
          child: Container(
            width: 3,
            height: 14,
            decoration: BoxDecoration(
              color: dwo.accent,
              borderRadius: BorderRadius.circular(1),
            ),
          ),
        ),
        _LegendItem(
          label: context.tr('执行时长'),
          child: Container(
            width: 10,
            height: 13,
            decoration: BoxDecoration(
              color: dwo.accent,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ),
        _LegendItem(
          label: context.tr('待执行'),
          child: SizedBox(
            width: 10,
            height: 13,
            child: CustomPaint(
              painter: _DashedBorderPainter(color: dwo.accent, radius: 2),
            ),
          ),
        ),
        _LegendItem(
          label: context.tr('周期连接'),
          child: Container(
            width: 15,
            height: 12,
            color: dwo.accent.withValues(alpha: .18),
          ),
        ),
        _LegendItem(
          label: context.tr('一次性'),
          child: Container(
            width: 3,
            height: 17,
            decoration: BoxDecoration(
              color: dwo.accent,
              borderRadius: BorderRadius.circular(1),
              boxShadow: [
                BoxShadow(
                  color: dwo.accent.withValues(alpha: .35),
                  blurRadius: 4,
                  spreadRadius: 1,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 5,
      children: [
        SizedBox(width: 16, height: 14, child: Center(child: child)),
        Text(
          label,
          style: DwoText.taskMeta.copyWith(
            fontSize: 10.5,
            color: dwo.textSecondary,
          ),
        ),
      ],
    );
  }
}

/// 竖着的日期分界 + 今天那一列很淡的底。
class _GridPainter extends CustomPainter {
  const _GridPainter({
    required this.days,
    required this.today,
    required this.line,
    required this.tint,
  });

  final int days;
  final int? today;
  final Color line;
  final Color tint;

  @override
  void paint(Canvas canvas, Size size) {
    if (days <= 0 || size.width <= 0) return;
    final dayWidth = size.width / days;
    final todayIndex = today;
    if (todayIndex != null && todayIndex >= 0 && todayIndex < days) {
      canvas.drawRect(
        Rect.fromLTWH(todayIndex * dayWidth, 0, dayWidth, size.height),
        Paint()..color = tint,
      );
    }
    final paint = Paint()
      ..color = line
      ..strokeWidth = 1;
    for (var index = 1; index < days; index++) {
      final x = index * dayWidth;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _GridPainter old) =>
      old.days != days ||
      old.today != today ||
      old.line != line ||
      old.tint != tint;
}

/// 虚线圆角框：待执行的 10px 小方块和暂停那条虚线带子都用它。
class _DashedBorderPainter extends CustomPainter {
  const _DashedBorderPainter({required this.color, required this.radius});

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)),
      );
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end = math.min(distance + 4, metric.length);
        canvas.drawPath(metric.extractPath(distance, end), paint);
        distance = end + 3;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedBorderPainter old) =>
      old.color != color || old.radius != radius;
}
