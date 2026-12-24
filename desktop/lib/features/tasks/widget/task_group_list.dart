import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_scroll_page.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/components/dwo_switch.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../settings/state/management_state.dart';
import '../../settings/widget/management_feedback.dart';
import '../model/task_models.dart';
import '../model/task_schedule.dart';
import '../state/tasks_controller.dart';

const _groupHeaderHeight = 28.0;
const _groupRowHeight = 56.0;
const _groupRowInset = 15.0;
const _groupCardGap = 7.0;
const _identityWidth = 148.0;
const _chipMaxWidth = 196.0;
const _nextWidth = 100.0;
const _actionsWidth = 66.0;

/// 一个项目分组：项目名在卡片外单独一行，点整行收起 / 展开。
///
/// 卡片里只放这个项目的任务行；行首圆点和分区名取任务所属分区的颜色 / 名字，
/// 不再重复项目名。
class TaskProjectGroup extends ConsumerStatefulWidget {
  const TaskProjectGroup({
    super.key,
    required this.project,
    required this.jobs,
    required this.now,
  });

  final TaskProject project;
  final List<TaskJob> jobs;
  final DateTime now;

  @override
  ConsumerState<TaskProjectGroup> createState() => _TaskProjectGroupState();
}

class _TaskProjectGroupState extends ConsumerState<TaskProjectGroup> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return SliverMainAxisGroup(
      slivers: [
        dwoSliverBox(
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _expanded = !_expanded),
              child: SizedBox(
                height: _groupHeaderHeight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 7,
                  children: [
                    Icon(
                      _expanded
                          ? FLucideIcons.chevronDown
                          : FLucideIcons.chevronRight,
                      size: 12,
                      color: dwo.textSecondary,
                    ),
                    Flexible(
                      child: Text(
                        widget.project.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DwoText.taskMeta.copyWith(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: dwo.textSecondary,
                        ),
                      ),
                    ),
                    Text(
                      '${widget.jobs.length}',
                      style: DwoText.taskMeta.copyWith(
                        fontSize: 10.5,
                        color: dwo.textSecondary.withValues(alpha: .55),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (_expanded) ...[
          const SliverToBoxAdapter(child: SizedBox(height: _groupCardGap)),
          DwoSliverCard(
            itemCount: widget.jobs.length,
            itemExtent: _groupRowHeight,
            divider: false,
            itemBuilder: (_, index) => _TaskGroupRow(
              job: widget.jobs[index],
              project: widget.project,
              now: widget.now,
              last: index == widget.jobs.length - 1,
            ),
          ),
        ],
      ],
    );
  }
}

class _TaskGroupRow extends ConsumerWidget {
  const _TaskGroupRow({
    required this.job,
    required this.project,
    required this.now,
    required this.last,
  });

  final TaskJob job;
  final TaskProject project;
  final DateTime now;
  final bool last;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final controller = ref.read(tasksControllerProvider.notifier);
    final accent =
        project.sectionColor(job.section) ??
        dwo.textSecondary.withValues(alpha: .55);
    final section = project.sectionLabel(job.section);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => controller.startEdit(job.key),
        child: Stack(
          children: [
            Container(
              height: _groupRowHeight,
              padding: const EdgeInsets.symmetric(horizontal: _groupRowInset),
              child: Row(
                spacing: 12,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: job.enabled
                          ? accent
                          : accent.withValues(alpha: .5),
                      shape: BoxShape.circle,
                    ),
                  ),
                  SizedBox(
                    width: _identityWidth,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Text(
                          job.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.taskName.copyWith(
                            fontSize: 14,
                            color: dwo.textPrimary,
                          ),
                        ),
                        if (section != null)
                          Text(
                            section,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DwoText.taskMeta.copyWith(
                              fontSize: 10.5,
                              color: dwo.textSecondary,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Tooltip(
                      message: job.prompt,
                      waitDuration: const Duration(milliseconds: 400),
                      child: Text(
                        job.prompt,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DwoText.taskMeta.copyWith(
                          fontSize: 12,
                          color: dwo.textSecondary,
                        ),
                      ),
                    ),
                  ),
                  _GroupScheduleChip(label: job.scheduleLabel),
                  SizedBox(
                    width: _nextWidth,
                    child: Text(
                      _nextLabel(context, job, now),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.taskMeta.copyWith(
                        fontSize: 10.5,
                        color: dwo.textSecondary,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: _actionsWidth,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      spacing: 6,
                      children: [
                        DwoSwitch(
                          value: job.enabled,
                          size: DwoSwitchSize.compact,
                          onChanged:
                              job.canToggle &&
                                  ref.watch(
                                    managementSupportsProvider('schedule.set'),
                                  ) &&
                                  !ref
                                      .watch(managementStatusProvider('tasks'))
                                      .busy
                              ? (enabled) =>
                                    controller.setEnabled(job.key, enabled)
                              : null,
                        ),
                        ManagementGate(
                          method: 'schedule.run',
                          scope: 'tasks',
                          child: _GroupAction(
                            icon: FLucideIcons.play,
                            tooltip: context.tr('立即运行'),
                            onTap: () => controller.runNow(job.key),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (!last)
              const Positioned(
                left: _groupRowInset,
                right: _groupRowInset,
                bottom: 0,
                child: DwoDivider(),
              ),
          ],
        ),
      ),
    );
  }
}

String _nextLabel(BuildContext context, TaskJob job, DateTime now) {
  if (job.nextRunAt case final next?) {
    final prefix = DwoL10n.current.isEnglish ? 'Next' : '下次';
    return '$prefix ${taskRelativeLabel(now, next)}';
  }
  return job.statusLabel;
}

class _GroupScheduleChip extends StatelessWidget {
  const _GroupScheduleChip({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Container(
      height: 24,
      constraints: const BoxConstraints(maxWidth: _chipMaxWidth),
      padding: const EdgeInsets.symmetric(horizontal: 9),
      decoration: BoxDecoration(
        color: dwo.glassTrack,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: dwo.borderSoft),
      ),
      child: Tooltip(
        message: label,
        waitDuration: const Duration(milliseconds: 400),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 6,
          children: [
            Icon(FLucideIcons.clock3, size: 12, color: dwo.textSecondary),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DwoText.scheduleChip.copyWith(
                  fontSize: 11,
                  color: dwo.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GroupAction extends StatelessWidget {
  const _GroupAction({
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
            width: 27,
            height: 27,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: dwo.borderSoft),
            ),
            child: Icon(icon, size: 13, color: dwo.textPrimary),
          ),
        ),
      ),
    );
  }
}
