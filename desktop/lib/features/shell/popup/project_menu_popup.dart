import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../l10n/dwo_l10n.dart';
import '../state/shell_controller.dart';

/// 侧栏项目行 `⋯` 的菜单：`编辑`（名称 + 工作目录）/ `删除`。
///
/// 编辑走居中对话框；菜单本身只负责打开它并收起。
class ProjectMenuPopup extends ConsumerWidget {
  const ProjectMenuPopup({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final state = ref.watch(shellControllerProvider);
    final project = state.projects
        .where((project) => project.id == state.projectMenuId)
        .firstOrNull;
    if (project == null) return const SizedBox.shrink();

    void close() => ref.read(shellControllerProvider.notifier).closePopup();

    return DwoPopupPanel(
      width: DwoMetrics.menuWidth,
      child: DwoPopupGroup(
        children: [
          DwoPopupItem(
            leading: FLucideIcons.pencil,
            title: context.tr('编辑'),
            onPressed: () {
              ref
                  .read(shellControllerProvider.notifier)
                  .openProjectSettings(project.id);
              close();
            },
          ),
          const DwoPopupSeparator(inset: 0),
          DwoPopupItem(
            leading: FLucideIcons.trash2,
            title: context.tr('删除'),
            foreground: dwo.dangerAction,
            leadingColor: dwo.dangerAction,
            onPressed: () async {
              final controller = ref.read(shellControllerProvider.notifier);
              close();
              final confirmed = await showDwoConfirmDialog(
                context: context,
                title: context.tr('删除项目'),
                message: DwoL10n.of(context).isEnglish
                    ? 'Remove project “${project.name}” from the sidebar? Sessions and local files will not be deleted.'
                    : '确定从侧栏移除项目「${project.name}」？本地文件和会话记录不会被删除。',
                confirmLabel: context.tr('删除'),
              );
              if (confirmed) controller.deleteProject(project.id);
            },
          ),
        ],
      ),
    );
  }
}
