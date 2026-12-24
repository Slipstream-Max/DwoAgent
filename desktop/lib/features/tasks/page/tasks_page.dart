import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_control.dart';
import '../../../design/components/dwo_scroll_page.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/task_models.dart';
import '../state/tasks_controller.dart';
import '../../settings/state/management_state.dart';
import '../../shell/state/shell_controller.dart';
import '../dialog/task_dialog.dart';
import '../widget/task_group_list.dart';
import '../widget/task_timeline.dart';
import '../widget/task_widgets.dart';

/// 任务页（稿子 `Tasks IvmHA`）。
///
/// 页头（`Tasks` + 副标题 + 刷新 + `新建任务`）→ 搜索 / `全部项目` → 状态页签
/// → 按项目分组的任务条（项目标题在卡片外）→ `执行历史`（筛子 + 行 +
/// `加载更多`）。
///
/// 右上角 `列表 / 甘特` 换看法：`甘特` 是按项目分组的时间轴（见
/// [TaskTimelineView]），和列表共用同一份筛选结果；执行历史只在列表里。
///
/// 列表一直在这页上；新建 / 编辑 / 详情是同一颗弹窗（[TaskDialog]）——
/// `draft` 一出现就弹出来，保存 / 删除 / 取消收起。
///
/// 这页上每一个能改的东西都对着后端的一支方法（见 [TaskJob] 上面那段注释）：
/// 开关 = `schedule.resume` / `.pause`、▶ = `schedule.run`、`删除` =
/// `schedule.delete`、`保存` = `schedule.add` / `.update`。界面里**不放**
/// 后端没有的开关（比如「给这条渠道指定会话」那种）。
class TasksPage extends ConsumerWidget {
  const TasksPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 新建 / 编辑 / 详情是一颗弹窗：列表永远在底下，草稿一出现就弹出来。
    return const TaskDialogHost(child: _TaskList());
  }
}

class _TaskList extends ConsumerWidget {
  const _TaskList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    // 弹窗里的草稿与编辑状态不影响底下的任务列表。
    ref.watch(
      tasksControllerProvider.select(
        (s) => (
          s.jobs,
          s.projects,
          s.runs,
          s.tab,
          s.query,
          s.layout,
          s.projectId,
          s.historyShown,
          s.historyJob,
        ),
      ),
    );
    final state = ref.read(tasksControllerProvider);
    final now = ref.watch(tasksNowProvider);
    final controller = ref.read(tasksControllerProvider.notifier);
    final loading = ref.watch(managementStatusProvider('tasks')).loading;
    final timeline = state.layout == TaskLayout.timeline;
    final visible = timeline ? const <TaskJob>[] : state.visibleJobs;
    final taskProjects = state.projects;
    final runs = timeline ? const <TaskRun>[] : state.filteredRuns;
    final shown = state.historyShown.clamp(0, runs.length);
    final historyJob = state.jobNamed(state.historyJob);

    return DwoScrollPage(
      slivers: [
        dwoSliverBox(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      context.tr('规划任务'),
                      style: DwoText.pageTitleLarge.copyWith(
                        color: dwo.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  _TaskLayoutToggle(
                    layout: state.layout,
                    onChanged: controller.setLayout,
                  ),
                  const SizedBox(width: 10),
                  DwoButton(
                    label: context.tr('新建任务'),
                    icon: FLucideIcons.plus,
                    variant: DwoButtonVariant.glass,
                    size: DwoButtonSize.small,
                    onPressed:
                        ref.watch(managementSupportsProvider('schedule.add')) &&
                            !ref.watch(managementStatusProvider('tasks')).busy
                        ? controller.startCreate
                        : null,
                  ),
                ],
              ),
              const SizedBox(height: DwoMetrics.taskHeadGap),
              // 页签在左、项目筛选在右，同一行对齐（筛选那颗是胶囊宽：`Row` 给的
              // 是无界主轴约束，不撑满整行）。
              Row(
                children: [
                  Row(
                    spacing: DwoMetrics.taskTabGap,
                    children: [
                      for (final tab in TaskTab.values)
                        _TabChip(
                          key: ValueKey('task-tab-${tab.name}'),
                          tab: tab,
                          count: state.countOf(tab),
                          selected: state.tab == tab,
                          onTap: () => controller.setTab(tab),
                        ),
                    ],
                  ),
                  const Spacer(),
                  TaskFilter(
                    label: _projectLabel(state.projectId, taskProjects),
                    options: [
                      context.tr('全部项目'),
                      for (final project in taskProjects) project.name,
                    ],
                    onSelected: (label) {
                      final all = context.tr('全部项目');
                      controller.setProject(
                        label == all
                            ? null
                            : taskProjects
                                  .firstWhere(
                                    (project) => project.name == label,
                                  )
                                  .id,
                      );
                    },
                  ),
                ],
              ),
              const SizedBox(height: DwoMetrics.taskBlockGap),
            ],
          ),
        ),
        if (timeline)
          dwoSliverBox(
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: (MediaQuery.sizeOf(context).height - 236)
                    .clamp(420.0, 720.0)
                    .toDouble(),
              ),
              child: TaskTimelineView(
                loading: loading,
                onJobTap: (job) => controller.startEdit(job.key),
                onRunTap: (run) => _openRun(ref, run),
              ),
            ),
          )
        else ...[
          if (visible.isEmpty)
            dwoSliverBox(
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text(
                    loading ? context.tr('正在加载规划任务…') : context.tr('没有匹配的任务'),
                    style: DwoText.taskMeta.copyWith(color: dwo.textSecondary),
                  ),
                ),
              ),
            )
          else
            for (final (index, group) in _projectGroups(
              state,
              visible,
            ).indexed) ...[
              if (index > 0)
                const SliverToBoxAdapter(child: SizedBox(height: 18)),
              TaskProjectGroup(
                key: ValueKey(group.project.id),
                project: group.project,
                jobs: group.jobs,
                now: now,
              ),
            ],
          dwoSliverBox(
            Padding(
              padding: EdgeInsets.only(
                top:
                    DwoMetrics.taskHistoryHeadGap * 3 +
                    DwoMetrics.taskHistoryPad,
                bottom: shown == 0
                    ? DwoMetrics.taskHistoryHeadGap
                    : DwoMetrics.taskHistoryHeadGap - DwoMetrics.taskRunRowGap,
              ),
              child: Row(
                spacing: DwoMetrics.sectionHeadGap,
                children: [
                  Text(
                    context.tr('执行历史'),
                    style: DwoText.historyTitle.copyWith(
                      color: dwo.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  TaskFilter(
                    label: historyJob == null
                        ? context.tr('所有任务')
                        : '${historyJob.project} · ${historyJob.name}',
                    options: [
                      context.tr('所有任务'),
                      for (final job in state.jobs)
                        '${job.project} · ${job.name}',
                    ],
                    onSelected: (label) {
                      final all = context.tr('所有任务');
                      controller.setHistoryJob(
                        label == all
                            ? null
                            : state.jobs
                                  .firstWhere(
                                    (job) =>
                                        '${job.project} · ${job.name}' == label,
                                  )
                                  .key,
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
          SliverFixedExtentList.builder(
            itemCount: shown,
            itemExtent: DwoMetrics.taskRunRowHeight + DwoMetrics.taskRunRowGap,
            itemBuilder: (_, index) {
              final run = runs[index];
              return Padding(
                padding: const EdgeInsets.only(top: DwoMetrics.taskRunRowGap),
                child: TaskRunRow(
                  run: run,
                  now: now,
                  title: run.job,
                  onTap: () => _openRun(ref, run),
                ),
              );
            },
          ),
          if (shown < runs.length)
            dwoSliverBox(
              Padding(
                padding: const EdgeInsets.only(top: DwoMetrics.taskMoreTopGap),
                child: Center(
                  child: DwoButton(
                    label: DwoL10n.of(context).loadMore(runs.length - shown),
                    variant: DwoButtonVariant.glass,
                    size: DwoButtonSize.small,
                    onPressed: controller.loadMoreHistory,
                  ),
                ),
              ),
            ),
          const SliverToBoxAdapter(
            child: SizedBox(height: DwoMetrics.taskHistoryPad),
          ),
        ],
      ],
    );
  }

  /// `全部项目` 那颗筛子现在写什么。
  String _projectLabel(String? projectId, List<TaskProject> taskProjects) {
    if (projectId == null) return DwoL10n.translate('全部项目');
    for (final project in taskProjects) {
      if (project.id == projectId) return project.name;
    }
    return DwoL10n.translate('全部项目');
  }

  /// 按 `state.projects` 的顺序分组；老数据 / 没登记的项目按 id 兜底排在后面。
  List<({TaskProject project, List<TaskJob> jobs})> _projectGroups(
    TasksState state,
    List<TaskJob> jobs,
  ) {
    final byProject = <String, List<TaskJob>>{};
    for (final job in jobs) {
      byProject.putIfAbsent(job.projectId, () => []).add(job);
    }

    final groups = <({TaskProject project, List<TaskJob> jobs})>[];
    for (final project in state.projects) {
      final grouped = byProject.remove(project.id);
      if (grouped == null) continue;
      groups.add((project: project, jobs: grouped));
    }

    final rest = byProject.keys.toList()..sort();
    for (final id in rest) {
      final grouped = byProject[id]!..sort((a, b) => a.name.compareTo(b.name));
      groups.add((
        project: TaskProject(id: id, name: grouped.first.project),
        jobs: grouped,
      ));
    }
    return groups;
  }
}

/// 状态页签（`全部 4` / `已启用 3` / `已暂停 1`）：高 32 / 圆角 8 / 内边距 `[0,12]`，
/// 选中那颗是 `$selected` 底。
class _TabChip extends StatefulWidget {
  const _TabChip({
    super.key,
    required this.tab,
    required this.count,
    required this.selected,
    required this.onTap,
  });

  final TaskTab tab;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_TabChip> createState() => _TabChipState();
}

class _TabChipState extends State<_TabChip> {
  bool _hovered = false;

  double _measureWidth(BuildContext context, String text, TextStyle style) {
    final resolved = DefaultTextStyle.of(context).style.merge(style);
    final painter = TextPainter(
      text: TextSpan(text: text, style: resolved),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final selected = widget.selected;
    final label = context.tr(widget.tab.label);
    final baseStyle = DwoText.filterLabel;
    final strut = StrutStyle.fromTextStyle(baseStyle, forceStrutHeight: true);
    final regularStyle = baseStyle.copyWith(fontWeight: FontWeight.w500);
    final boldStyle = baseStyle.copyWith(fontWeight: FontWeight.w600);
    final visibleStyle = baseStyle.copyWith(
      color: selected ? dwo.textPrimary : dwo.textSecondary,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
    );
    final regularWidth = _measureWidth(context, label, regularStyle);
    final boldWidth = _measureWidth(context, label, boldStyle);
    final minLabelWidth = regularWidth > boldWidth ? regularWidth : boldWidth;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          height: DwoMetrics.taskTabHeight,
          padding: DwoMetrics.taskTabPadding,
          decoration: BoxDecoration(
            color: selected ? dwo.selected : (_hovered ? dwo.rowFill : null),
            borderRadius: BorderRadius.circular(DwoMetrics.taskTabRadius),
            // 选中的那颗是白胶囊，压在 `$surface` 上要是不描边，亮色下就
            // 只剩一团更难分辨的白；未选中保留透明描边避免切换左右跳动。
            border: Border.all(
              color: selected ? dwo.border : const Color(0x00000000),
            ),
          ),
          child: Row(
            spacing: DwoMetrics.taskTabGap,
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(minWidth: minLabelWidth),
                child: Center(
                  child: Text(label, style: visibleStyle, strutStyle: strut),
                ),
              ),
              Text(
                '${widget.count}',
                style: baseStyle.copyWith(color: dwo.textSecondary),
                strutStyle: strut,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 结果行点一下直接跳去**这次跑出来的会话**（历史里带着 `session_id`）。
/// 没有会话就什么都不做 —— 不拿「新建任务」弹窗去做兜底。
void _openRun(WidgetRef ref, TaskRun run) {
  final sessionId = run.sessionId;
  if (sessionId == null || sessionId.isEmpty) return;
  ref.read(shellControllerProvider.notifier).openSessionById(sessionId);
}

/// 页头右上角那颗 `列表 / 甘特` 两档开关：图标 + 文案常驻，选中那颗底下是一块
/// 会滑过去的白胶囊（跟设置页主题预设同一个动效）。
class _TaskLayoutToggle extends StatelessWidget {
  const _TaskLayoutToggle({required this.layout, required this.onChanged});

  final TaskLayout layout;
  final ValueChanged<TaskLayout> onChanged;

  @override
  Widget build(BuildContext context) => DwoSlidingSegmented<TaskLayout>(
    value: layout,
    onChanged: onChanged,
    height: DwoMetrics.taskLayoutToggleHeight,
    radius: DwoMetrics.taskLayoutToggleRadius,
    // 两档的字都短，12 的左右内边距把胶囊撑得太宽；9 / 间距 5 贴得紧一点，
    // 和右边那颗 `新建任务` 的分量也更配。
    itemPadding: 9,
    iconGap: 5,
    options: [
      DwoSegmentOption(
        value: TaskLayout.list,
        icon: FLucideIcons.list,
        label: context.tr(TaskLayout.list.label),
      ),
      DwoSegmentOption(
        value: TaskLayout.timeline,
        icon: FLucideIcons.chartGantt,
        label: context.tr(TaskLayout.timeline.label),
      ),
    ],
  );
}
