import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_switch.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../settings/state/management_state.dart';
import '../state/tasks_controller.dart';
import '../widget/task_form.dart';

/// 新建 / 编辑 / 详情一体的任务弹窗（跟「绑定 Channel」那颗二维码窗口一个路数：
/// 居中、遮罩、圆角 16 的面板）。
///
/// 头：`任务详情`（新建时是 `新建任务`）+ 开关 + 关闭；主体是 [TaskForm]
/// （可滚，上下两端渐隐）；底部左边 `删除`、右边 `确定`。没有单独的「编辑」
/// 按钮 —— 打开就是可改的表单。
class TaskDialog extends ConsumerWidget {
  const TaskDialog({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(tasksControllerProvider);
    final draft = state.draft;
    if (draft == null) return const SizedBox.shrink();
    final controller = ref.read(tasksControllerProvider.notifier);
    // 头部那几颗（开关 / 立即运行 / 删除）跟着**打开的这条任务**走：用
    // `selected` 而不是重新按名字查 —— 改标题的时候名字已经变了。
    final job = state.jobNamed(state.selected);
    final creating = state.creating;
    final canSave = ref.watch(
      managementSupportsProvider(creating ? 'schedule.add' : 'schedule.set'),
    );
    final busy = ref.watch(managementStatusProvider('tasks')).busy;

    return DwoFormDialog(
      title: context.tr(creating ? '新建任务' : '任务详情'),
      width: DwoMetrics.taskDialogWidth,
      maxHeight: DwoMetrics.taskDialogMaxHeight,
      onClose: controller.cancelEditing,
      headerActions: [
        if (!creating && job != null)
          DwoSwitch(
            value: draft.enabled,
            onChanged:
                ref.watch(managementSupportsProvider('schedule.set')) &&
                    !busy &&
                    job.canToggle
                ? (enabled) => controller.updateDraft(
                    (current) => current.copyWith(enabled: enabled),
                  )
                : null,
          ),
      ],
      actions: [
        if (!creating && job != null)
          DwoButton(
            label: context.tr('删除'),
            icon: FLucideIcons.trash2,
            variant: DwoButtonVariant.danger,
            onPressed:
                ref.watch(managementSupportsProvider('schedule.del')) &&
                    !busy
                ? () async {
                    final confirmed = await showDwoConfirmDialog(
                      context: context,
                      title: context.tr('删除任务'),
                      message: DwoL10n.of(context).isEnglish
                          ? 'Permanently delete scheduled task “${job.name}”?'
                          : '删除后无法恢复，确定删除定时任务「${job.name}」？',
                      confirmLabel: context.tr('删除'),
                    );
                    if (confirmed) await controller.remove(job.key);
                  }
                : null,
          ),
        const Spacer(),
        DwoButton(
          label: context.tr('确定'),
          variant: DwoButtonVariant.primary,
          onPressed: draft.valid && canSave && !busy
              ? controller.saveDraft
              : null,
        ),
      ],
      child: TaskForm(draft: draft, creating: creating),
    );
  }
}

/// 挂在任务页外面：`draft` 一出现就把弹窗推上去；草稿被清掉（保存 / 删除 /
/// 取消）就把路由收回来。
class TaskDialogHost extends ConsumerStatefulWidget {
  const TaskDialogHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<TaskDialogHost> createState() => _TaskDialogHostState();
}

class _TaskDialogHostState extends ConsumerState<TaskDialogHost> {
  bool _visible = false;

  @override
  Widget build(BuildContext context) {
    ref.listen(tasksControllerProvider.select((state) => state.draft), (
      previous,
      next,
    ) {
      if (next != null && !_visible) {
        _visible = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_show());
        });
      } else if (next == null && _visible) {
        _visible = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) Navigator.of(context).maybePop();
        });
      }
    });
    return widget.child;
  }

  Future<void> _show() async {
    await showDwoDialog<void>(
      context: context,
      builder: (_) => const TaskDialog(),
    );
    _visible = false;
    // 点遮罩 / 系统返回：把草稿也收掉（X / 删除 / 保存这几条路本来就是空的）。
    if (mounted) ref.read(tasksControllerProvider.notifier).cancelEditing();
  }
}
