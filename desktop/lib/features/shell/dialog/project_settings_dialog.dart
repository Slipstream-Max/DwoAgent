import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../app_shell/client_platform.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../data/folder_picker.dart';
import '../state/shell_controller.dart';
import '../../../design/components/dwo_dialog_shell.dart';

/// Project settings: rename the project and move its working directory.
///
/// The daemon canonicalizes `pwd` and re-hangs every session assigned to the
/// project, so changing this field is the supported way to move a project.
class ProjectSettingsDialog extends ConsumerStatefulWidget {
  const ProjectSettingsDialog({super.key});

  @override
  ConsumerState<ProjectSettingsDialog> createState() =>
      _ProjectSettingsDialogState();
}

class _ProjectSettingsDialogState extends ConsumerState<ProjectSettingsDialog> {
  late final TextEditingController _name;
  late final TextEditingController _pwd;

  @override
  void initState() {
    super.initState();
    final state = ref.read(shellControllerProvider);
    final project = state.projects
        .where((item) => item.id == state.dialogProjectId)
        .firstOrNull;
    _name = TextEditingController(text: project?.name ?? '');
    _pwd = TextEditingController(text: project?.pwd ?? '');
  }

  @override
  void dispose() {
    _name.dispose();
    _pwd.dispose();
    super.dispose();
  }

  Future<void> _browse() async {
    final initial = _pwd.text.trim();
    final picked = await ref
        .read(folderPickerProvider)
        .pickFolder(initialDirectory: initial.isEmpty ? null : initial);
    if (!mounted || picked == null) return;
    final path = picked.trim();
    if (path.isEmpty) return;
    _pwd.value = TextEditingValue(
      text: path,
      selection: TextSelection.collapsed(offset: path.length),
    );
  }

  void _submit(String projectId) {
    final name = _name.text.trim();
    final pwd = _pwd.text.trim();
    if (name.isEmpty || pwd.isEmpty) return;
    ref
        .read(shellControllerProvider.notifier)
        .updateProject(id: projectId, name: name, pwd: pwd);
  }

  @override
  Widget build(BuildContext context) {
    final mobile = ref.watch(mobileClientProvider);
    final state = ref.watch(shellControllerProvider);
    final project = state.projects
        .where((item) => item.id == state.dialogProjectId)
        .firstOrNull;
    if (project == null) return const SizedBox.shrink();

    final controller = ref.read(shellControllerProvider.notifier);
    return ShellDialogPanel(
      width: DwoMetrics.shellNewProjectWidth,
      padding: const EdgeInsets.all(DwoMetrics.shellNewProjectPadding),
      gap: DwoMetrics.shellNewProjectGap,
      children: [
        ShellDialogHead(
          title: context.tr('编辑项目'),
          titleStyle: DwoText.dialogTitle,
          height: DwoMetrics.shellNewProjectHeadHeight,
          closeSize: DwoMetrics.shellNewProjectClose,
          closeIcon: DwoMetrics.shellNewProjectCloseIcon,
          closeRadius: DwoMetrics.shellNewProjectCloseRadius,
          onClose: controller.closeDialog,
        ),
        ShellDialogField(
          label: context.tr('项目名称'),
          labelStyle: DwoText.fieldLabel,
          gap: DwoMetrics.shellNewProjectFieldGap,
          child: ShellDialogInput(
            controller: _name,
            hint: context.tr('例如：文档站'),
            textStyle: DwoText.body,
            radius: DwoMetrics.shellNewProjectInputRadius,
            onSubmitted: (_) => _submit(project.id),
          ),
        ),
        ShellDialogField(
          label: mobile
              ? (DwoL10n.current.isEnglish ? 'Folder on the computer' : '电脑上的目录')
              : context.tr('位置'),
          labelStyle: DwoText.fieldLabel,
          gap: DwoMetrics.shellNewProjectFieldGap,
          child: ShellDialogInput(
            controller: _pwd,
            hint: '~/Projects/doc-site',
            textStyle: DwoText.body,
            radius: DwoMetrics.shellNewProjectInputRadius,
            trailing: mobile
                ? null
                : ShellDialogInputAction(
                    icon: FLucideIcons.folderOpen,
                    onPressed: _browse,
                  ),
            onSubmitted: (_) => _submit(project.id),
          ),
        ),
        SizedBox(
          height: DwoMetrics.shellDialogFooterHeight,
          child: Row(
            spacing: DwoMetrics.shellDialogFooterGap,
            children: [
              const Spacer(),
              ShellDialogButton(
                label: context.tr('取消'),
                style: DwoText.button,
                radius: DwoMetrics.shellNewProjectButtonRadius,
                onPressed: controller.closeDialog,
              ),
              ShellDialogButton(
                label: context.tr('保存'),
                style: DwoText.buttonStrong,
                radius: DwoMetrics.shellNewProjectButtonRadius,
                primary: true,
                onPressed: () => _submit(project.id),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
