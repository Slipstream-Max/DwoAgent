import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/tokens/dwo_metrics.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../model/shell_models.dart';
import '../state/new_session_state.dart';
import '../state/shell_controller.dart';
import '../../../design/components/dwo_dialog_shell.dart';

/// `Popup · New Section`（480 × 274）：名称 + 颜色 + 取消 / 创建。
///
/// 稿子这一帧的浮层名是 `New Section`，中文文案就是**新建分区**（稿子 Settings
/// 页里那颗按钮也写「新建分区」）。
///
/// 尺寸、字号、文案全部量自稿子：卡片 480 宽、左右 22 上下 20、子项间距 16、
/// 圆角 16；标题 16/600，关闭是裸的 18×18 图标；字段 label 13/500、与控件
/// 间距 8、输入框 436×38（圆角 10）；色板 6 × 34（圆角 9、色点 14、gap 8，
/// 选中的那颗描一圈 `$accent`）；页脚按钮高 36、内边距 `[0,16]`、圆角 10、
/// 文字 14（主按钮也是 500，只差底色）。
class NewSectionDialog extends ConsumerStatefulWidget {
  const NewSectionDialog({super.key});

  @override
  ConsumerState<NewSectionDialog> createState() => _NewSectionDialogState();
}

class _NewSectionDialogState extends ConsumerState<NewSectionDialog> {
  final _name = TextEditingController();

  /// 当前选中的色板。默认这一颗 = 稿子里画着选中态的那颗（`#80b3ff`）。
  Color _color = shellSectionSwatches[2];

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  /// 新主题挂在哪个项目上：hero 里那个（`newSessionProjectProvider`），
  /// 匹配不上就退回第一个 —— 分区选择弹层列的分区也是第一个项目的。
  ShellProject? get _project {
    final projects = ref.read(shellControllerProvider).projects;
    final name = ref.read(newSessionProjectProvider);
    return projects.where((project) => project.name == name).firstOrNull ??
        projects.firstOrNull;
  }

  void _submit() {
    final name = _name.text.trim();
    final project = _project;
    // 名称空着 / 一个项目都没有就什么都不做。
    if (name.isEmpty || project == null) return;

    ref
        .read(shellControllerProvider.notifier)
        .createSection(
          projectId: project.id,
          name: name,
          color: _color,
          // 建成功再切 hero 的分区；失败时别留一个不存在的分区名。
          onSuccess: () {
            // 同理：弹层已经关掉就别再改 hero 的分区。
            if (!mounted) return;
            ref.read(newSessionSectionProvider.notifier).select(name);
          },
        );
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.read(shellControllerProvider.notifier);

    return ShellDialogPanel(
      width: DwoMetrics.shellNewSectionWidth,
      padding: DwoMetrics.shellNewSectionPadding,
      gap: DwoMetrics.shellNewSectionGap,
      children: [
        ShellDialogHead(
          title: context.tr('新建分区'),
          titleStyle: DwoText.tileTitle,
          height: DwoMetrics.shellNewSectionHeadHeight,
          closeSize: DwoMetrics.shellNewSectionClose,
          closeIcon: DwoMetrics.shellNewSectionClose,
          closeRadius: DwoMetrics.shellNewSectionCloseRadius,
          onClose: controller.closeDialog,
        ),
        ShellDialogField(
          label: context.tr('名称'),
          labelStyle: DwoText.shellSectionDialogLabel,
          gap: DwoMetrics.shellNewSectionFieldGap,
          child: ShellDialogInput(
            controller: _name,
            hint: context.tr('例如：待查看'),
            textStyle: DwoText.shellSectionDialogInput,
            radius: DwoMetrics.shellNewSectionInputRadius,
            onSubmitted: (_) => _submit(),
          ),
        ),
        ShellDialogField(
          label: context.tr('颜色'),
          labelStyle: DwoText.shellSectionDialogLabel,
          gap: DwoMetrics.shellNewSectionFieldGap,
          child: SizedBox(
            height: DwoMetrics.shellNewSectionSwatch,
            child: Row(
              spacing: DwoMetrics.shellNewSectionSwatchGap,
              children: [
                for (final color in shellSectionSwatches)
                  ShellDialogSwatch(
                    color: color,
                    selected: color == _color,
                    onPressed: () => setState(() => _color = color),
                  ),
              ],
            ),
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
                style: DwoText.shellSectionDialogButton,
                radius: DwoMetrics.shellNewSectionButtonRadius,
                onPressed: controller.closeDialog,
              ),
              ShellDialogButton(
                label: context.tr('创建'),
                style: DwoText.shellSectionDialogButton,
                radius: DwoMetrics.shellNewSectionButtonRadius,
                primary: true,
                onPressed: _submit,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
