import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app_shell/client_platform.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../model/shell_models.dart';
import '../state/shell_controller.dart';
import '../widget/shell_overlay_scope.dart';
import '../../tools/dialog/add_skill_dialog.dart';
import 'new_project_dialog.dart';
import 'new_section_dialog.dart';
import 'project_settings_dialog.dart';
import 'section_settings_dialog.dart';

/// 壳层对话框宿主：整窗遮罩 + 居中的一块卡片。
///
/// 和浮层分开：浮层（`ShellPopupLayer`）贴着触发控件往上弹，对话框是居中的模态。
/// 同一时刻最多一个，点遮罩收起；两者互斥由状态层保证（见 `ShellController`
/// 的 `openDialog` / `togglePopup`）。
class ShellDialogLayer extends ConsumerWidget {
  const ShellDialogLayer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dialog = ref.watch(shellControllerProvider.select((s) => s.dialog));
    final mobile = ref.watch(mobileClientProvider);

    Widget alignPanel(Widget child) {
      if (!mobile) return Center(child: child);
      return Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SafeArea(
          child: Center(
            child: dwoScrollView(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: child,
            ),
          ),
        ),
      );
    }

    return Positioned.fill(
      child: AnimatedSwitcher(
        // 和浮层（`ShellPopupLayer`）同一套进出时长/曲线：淡入 + 一点点放大。
        // 之前这里是硬切，开关对话框会「啪」地跳出来，跟别的浮层不是一路手感。
        duration: DwoMetrics.shellPopupInDuration,
        reverseDuration: DwoMetrics.shellPopupOutDuration,
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.96, end: 1).animate(animation),
            child: child,
          ),
        ),
        child: dialog == null
            ? const SizedBox.shrink(key: ValueKey('shell-dialog:none'))
            : Stack(
                key: ValueKey('shell-dialog:${dialog.name}'),
                children: [
                  Positioned.fill(
                    child: GestureDetector(
                      excludeFromSemantics: true,
                      behavior: HitTestBehavior.opaque,
                      onTap: ref
                          .read(shellControllerProvider.notifier)
                          .closeDialog,
                      child: ColoredBox(color: context.dwo.scrim),
                    ),
                  ),
                  alignPanel(
                    ShellOverlayScope(
                      onDismiss: ref
                          .read(shellControllerProvider.notifier)
                          .closeDialog,
                      child: switch (dialog) {
                        ShellDialog.newProject => const NewProjectDialog(),
                        ShellDialog.newSection => const NewSectionDialog(),
                        ShellDialog.sectionSettings =>
                          const SectionSettingsDialog(),
                        ShellDialog.projectSettings =>
                          const ProjectSettingsDialog(),
                        ShellDialog.addSkill => const AddSkillDialog(),
                      },
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
