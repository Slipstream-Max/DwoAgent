// `TextField` / `InputDecoration` 在 material 那边。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_control.dart';
import '../../../design/components/dwo_row.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/components/dwo_switch.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../settings/state/settings_controller.dart';
import '../../settings/widget/management_feedback.dart';
import '../../settings/widget/settings_model_picker.dart';
import '../model/task_models.dart';
import '../model/task_schedule.dart';
import '../state/tasks_controller.dart';
import 'task_editor_widgets.dart';
import 'task_widgets.dart';

/// `生效星期` 那七格的标签（周一 ~ 周日）。
const _weekdayLabels = ['一', '二', '三', '四', '五', '六', '日'];

String _two(int value) => value.toString().padLeft(2, '0');

/// 「对话」那三种模式的图标。
IconData _sessionModeIcon(TaskSessionMode mode) => switch (mode) {
  TaskSessionMode.newEveryTime => FLucideIcons.plus,
  TaskSessionMode.newOnce => FLucideIcons.messageSquarePlus,
  TaskSessionMode.fixed => FLucideIcons.messageSquare,
};

/// 任务表单（弹窗主体）：`任务标题` / `任务指令` / `基本信息` / `计划`。
///
/// 新建与编辑走**同一张表**，每一段对应后端一个字段：
///
/// - 任务标题 / 任务指令 → `name` / `prompt`（两块同一版式、各带小节头；
///   编辑时标题也能改：后端 `name` 传旧名定位、`job.name` 是新名）；
/// - 位置 → `project_id` / `section_id` / `cwd`（`Work` = 全局 scope；
///   「选择文件夹…」= 后端 `--cwd`）；
/// - 对话 → `session.mode` / `behavior`（`固定会话` 时再选出 `sessionId`）；
/// - 模型 + 推理强度 → `model` / `reasoning`（复用设置页那颗 [DwoModelPicker]）；
/// - 重复 / 间隔 / 时间 / 工作日启动 / 生效星期 / 生效日期 → `schedule.cron`
///   —— 界面上不出现 cron，但拼出来的必须是五段表达式（见 [taskBuildCron]）；
/// - 下次运行是**只读**预览：按本机时区粗算一个（见 [taskNextRun]），保存之后
///   以 Host 回的 `next_run_at` 为准。
///
/// 时区和权限策略在界面上不出现（任务存 `local` + `full_access`）。新建的任务
/// 保存后默认开启。
class TaskForm extends ConsumerWidget {
  const TaskForm({super.key, required this.draft, required this.creating});

  final TaskDraft draft;

  /// 新建还是编辑。
  final bool creating;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final taskState = ref.watch(tasksControllerProvider);
    final controller = ref.read(tasksControllerProvider.notifier);
    final now = ref.watch(tasksNowProvider);
    final providerLabels =
        ref.watch(settingsControllerProvider).asData?.value.providerLabels ??
        const <String, String>{};

    final oneShot = draft.whenType == TaskWhenType.once;
    final repeat = oneShot ? null : taskRepeatOf(draft.cron);
    final hour = taskHourOf(draft.cron) ?? 9;
    final minute = taskMinuteOf(draft.cron) ?? 0;
    final workdays = taskWorkdaysOf(draft.cron);
    final days = taskWeekdaysOf(draft.cron);
    final monthDays = taskMonthDaysOf(draft.cron).toSet();
    final intervalUnit =
        taskIntervalUnitOf(draft.cron) ?? TaskIntervalUnit.minutes;
    final interval = taskIntervalValueOf(draft.cron) ?? 30;
    final next = draft.enabled
        ? (oneShot ? draft.onceAt : taskNextRun(now, draft.cron))
        : null;
    final weekdayLabels = DwoL10n.of(context).isEnglish
        ? const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun']
        : _weekdayLabels;

    /// 改计划：把当前认得出来的那几档重新拼成 cron。
    void setSchedule({
      TaskRepeat? repeat,
      int? hour,
      int? minute,
      bool? workdays,
      Set<int>? weekdays,
      Set<int>? monthDays,
      TaskIntervalUnit? intervalUnit,
      int? interval,
    }) {
      controller.updateDraft(
        (draft) => draft.copyWith(
          whenType: TaskWhenType.repeat,
          cron: taskBuildCron(
            repeat: repeat ?? taskRepeatOf(draft.cron) ?? TaskRepeat.daily,
            hour: hour ?? taskHourOf(draft.cron) ?? 9,
            minute: minute ?? taskMinuteOf(draft.cron) ?? 0,
            workdays: workdays ?? taskWorkdaysOf(draft.cron),
            weekdays: weekdays ?? taskWeekdaysOf(draft.cron),
            monthDays: monthDays ?? taskMonthDaysOf(draft.cron).toSet(),
            intervalUnit:
                intervalUnit ??
                taskIntervalUnitOf(draft.cron) ??
                TaskIntervalUnit.minutes,
            interval: interval ?? taskIntervalValueOf(draft.cron) ?? 30,
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 标题在上、指令在下：两块同一版式（无边框的大输入块），各带小节头。
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: DwoMetrics.cardSectionGap,
          children: [
            DwoSectionHead(title: context.tr('任务标题')),
            ManagementGate(
              method: creating ? 'schedule.add' : 'schedule.set',
              child: DwoGlassCard(
                padding: DwoMetrics.editorPromptPadding,
                child: _TextBlockField(
                  initial: draft.name,
                  hint: context.tr('例如：每日站会摘要'),
                  maxLines: 1,
                  onChanged: (name) => controller.updateDraft(
                    (draft) => draft.copyWith(name: name),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: DwoMetrics.editorBlockGap),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: DwoMetrics.cardSectionGap,
          children: [
            DwoSectionHead(title: context.tr('任务指令')),
            DwoGlassCard(
              padding: DwoMetrics.editorPromptPadding,
              child: _TextBlockField(
                initial: draft.prompt,
                hint: context.tr('写下这条任务每次要做什么 —— 比如汇总昨天的进展、跑一遍测试。'),
                onChanged: (text) => controller.updateDraft(
                  (draft) => draft.copyWith(prompt: text),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: DwoMetrics.editorBlockGap),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: DwoMetrics.cardSectionGap,
          children: [
            DwoSectionHead(title: context.tr('基本信息')),
            DwoGlassCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DwoRow(
                    label: context.tr('位置'),
                    child: ManagementGate(
                      method: creating ? 'schedule.add' : 'schedule.set',
                      child: TaskLocationPicker(
                        projects: taskState.projects,
                        projectId: draft.projectId ?? '',
                        section: draft.section,
                        cwd: draft.cwd,
                        allowProjectChange:
                            creating &&
                            draft.sessionMode != TaskSessionMode.fixed,
                        onChanged: (projectId, section, cwd) =>
                            controller.updateDraft(
                              (draft) => draft.copyWith(
                                projectId: projectId,
                                section: section,
                                clearSection: section == null,
                                cwd: cwd,
                                clearCwd: cwd == null,
                              ),
                            ),
                      ),
                    ),
                  ),
                  const DwoDivider(),
                  DwoRow(
                    label: context.tr('对话'),
                    child: ManagementGate(
                      method: creating ? 'schedule.add' : 'schedule.set',
                      child: DwoSegmented<TaskSessionMode>(
                        options: [
                          for (final mode in TaskSessionMode.values)
                            DwoSegmentOption(
                              value: mode,
                              icon: _sessionModeIcon(mode),
                              label: mode.label,
                            ),
                        ],
                        value: draft.sessionMode,
                        onChanged: (mode) => controller.updateDraft(
                          (draft) => draft.copyWith(sessionMode: mode),
                        ),
                      ),
                    ),
                  ),
                  if (draft.sessionMode == TaskSessionMode.fixed) ...[
                    const DwoDivider(),
                    DwoRow(
                      label: context.tr('继续的对话'),
                      child: TaskSessionPicker(
                        sessions: taskState.sessions,
                        sessionId: draft.sessionId,
                        now: now,
                        onChanged: (id) => controller.updateDraft(
                          (draft) => draft.copyWith(sessionId: id),
                        ),
                      ),
                    ),
                  ],
                  const DwoDivider(),
                  DwoRow(
                    label: context.tr('模型'),
                    child: DwoModelPicker(
                      model: draft.model ?? '',
                      reasoning: draft.reasoning ?? '',
                      models: taskState.modelCatalog,
                      providerLabels: providerLabels,
                      unsetLabel: context.tr('跟随默认模型'),
                      onChanged: (model, reasoning) => controller.updateDraft(
                        (draft) => draft.copyWith(
                          model: model.isEmpty ? null : model,
                          clearModel: model.isEmpty,
                          reasoning: reasoning.isEmpty ? null : reasoning,
                          clearReasoning: reasoning.isEmpty,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: DwoMetrics.editorBlockGap),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: DwoMetrics.cardSectionGap,
          children: [
            DwoSectionHead(title: context.tr('计划')),
            DwoGlassCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DwoRow(
                    label: context.tr('重复'),
                    child: DwoChoice(
                      options: [
                        context.tr('一次性'),
                        for (final mode in TaskRepeat.values)
                          context.tr(mode.label),
                      ],
                      value: oneShot
                          ? context.tr('一次性')
                          : repeat == null
                          ? draft.cron
                          : context.tr(repeat.label),
                      onSelected: (label) {
                        if (label == context.tr('一次性')) {
                          controller.updateDraft(
                            (d) => d.copyWith(
                              whenType: TaskWhenType.once,
                              onceAt:
                                  d.onceAt ??
                                  now.add(const Duration(minutes: 30)),
                            ),
                          );
                        } else {
                          setSchedule(
                            repeat: TaskRepeat.values.firstWhere(
                              (mode) => context.tr(mode.label) == label,
                            ),
                          );
                        }
                      },
                    ),
                  ),
                  const DwoDivider(),
                  if (oneShot) ...[
                    TaskDateTimeField(
                      value: draft.onceAt,
                      fallback: now.add(const Duration(minutes: 30)),
                      onChanged: (at) =>
                          controller.updateDraft((d) => d.copyWith(onceAt: at)),
                    ),
                    const DwoDivider(),
                  ] else if (repeat == TaskRepeat.interval) ...[
                    DwoRow(
                      label: context.tr('间隔'),
                      child: Row(
                        spacing: DwoMetrics.editorTimeGap,
                        children: [
                          DwoInput(
                            key: ValueKey(intervalUnit),
                            width: DwoMetrics.editorTimeBoxWidth,
                            mono: true,
                            center: true,
                            initial: '$interval',
                            onChanged: (text) => setSchedule(
                              interval: int.tryParse(text) ?? interval,
                            ),
                          ),
                          DwoChoice(
                            width: 110,
                            options: [
                              for (final unit in TaskIntervalUnit.values)
                                context.tr(unit.label),
                            ],
                            value: context.tr(intervalUnit.label),
                            onSelected: (label) => setSchedule(
                              intervalUnit: TaskIntervalUnit.values.firstWhere(
                                (unit) => context.tr(unit.label) == label,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const DwoDivider(),
                  ] else ...[
                    DwoRow(
                      label: context.tr('时间'),
                      child: Row(
                        spacing: DwoMetrics.editorTimeGap,
                        children: [
                          DwoInput(
                            width: DwoMetrics.editorTimeBoxWidth,
                            mono: true,
                            center: true,
                            initial: _two(hour),
                            onChanged: (text) =>
                                setSchedule(hour: int.tryParse(text) ?? hour),
                          ),
                          Text(
                            ':',
                            style: DwoText.rowValueMono.copyWith(
                              color: dwo.textSecondary,
                            ),
                          ),
                          DwoInput(
                            width: DwoMetrics.editorTimeBoxWidth,
                            mono: true,
                            center: true,
                            initial: _two(minute),
                            onChanged: (text) => setSchedule(
                              minute: int.tryParse(text) ?? minute,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const DwoDivider(),
                  ],
                  if (repeat == TaskRepeat.daily) ...[
                    DwoRow(
                      label: context.tr('工作日启动'),
                      child: DwoSwitch(
                        value: workdays,
                        size: DwoSwitchSize.compact,
                        onChanged: (value) => setSchedule(workdays: value),
                      ),
                    ),
                    const DwoDivider(),
                  ],
                  if (repeat == TaskRepeat.weekly) ...[
                    DwoRow(
                      label: context.tr('生效星期'),
                      child: Row(
                        spacing: DwoMetrics.editorDayGap,
                        children: [
                          for (final (index, label) in weekdayLabels.indexed)
                            TaskDayToggle(
                              label: label,
                              selected: days.contains(index + 1),
                              onTap: () {
                                final next = {...days};
                                next.contains(index + 1)
                                    ? next.remove(index + 1)
                                    : next.add(index + 1);
                                setSchedule(weekdays: next);
                              },
                            ),
                        ],
                      ),
                    ),
                    const DwoDivider(),
                  ],
                  if (repeat == TaskRepeat.monthly) ...[
                    DwoRow(
                      label: context.tr('生效日期'),
                      child: TaskMonthDayPicker(
                        selected: monthDays,
                        onChanged: (next) => setSchedule(monthDays: next),
                      ),
                    ),
                    const DwoDivider(),
                  ],
                  DwoRow(
                    label: context.tr('下次运行'),
                    child: Text(
                      next == null ? '—' : taskAbsoluteLabel(next),
                      style: DwoText.rowValueMono.copyWith(
                        color: next == null
                            ? dwo.textSecondary
                            : dwo.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// 标题块 / 指令块（`padding 20`、15 / 行高 1.6 —— 两块同款，标题在上、
/// 指令在下）。
class _TextBlockField extends StatefulWidget {
  const _TextBlockField({
    required this.initial,
    required this.hint,
    required this.onChanged,
    this.maxLines,
  });

  final String initial;
  final String hint;

  /// 行数上限：标题块 1（单行），指令块 null（不限）。
  final int? maxLines;

  final ValueChanged<String> onChanged;

  @override
  State<_TextBlockField> createState() => _TextBlockFieldState();
}

class _TextBlockFieldState extends State<_TextBlockField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );
  final FocusNode _focus = FocusNode();

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return TextField(
      contextMenuBuilder: dwoEditableContextMenu,
      controller: _controller,
      focusNode: _focus,
      onChanged: widget.onChanged,
      cursorColor: dwo.accent,
      cursorWidth: 1.4,
      maxLines: widget.maxLines,
      minLines: widget.maxLines == null ? 2 : 1,
      style: DwoText.detailTitle.copyWith(
        fontSize: 15,
        fontWeight: FontWeight.normal,
        height: 1.6,
        color: dwo.textPrimary,
      ),
      decoration: InputDecoration(
        isDense: true,
        border: InputBorder.none,
        contentPadding: EdgeInsets.zero,
        hintText: widget.hint,
        hintStyle: DwoText.taskPrompt.copyWith(color: dwo.textSecondary),
      ),
    );
  }
}
