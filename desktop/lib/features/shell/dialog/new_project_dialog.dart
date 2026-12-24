import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../app_shell/client_platform.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../data/folder_picker.dart';
import '../state/shell_controller.dart';
import '../../../design/components/dwo_dialog_shell.dart';

/// `Popup · New Project`（520 × 270）：项目名称 + 位置 + 取消 / 创建项目。
///
/// 尺寸、字号、文案全部量自稿子：卡片 520 宽、四边 padding 22、子项间距 14、
/// 圆角 16；标题 17/600，关闭按钮 22×22（圆角 7、图标 15）；字段 label 12/600、
/// 与输入框间距 6、输入框 476×38（圆角 9、`$glass-track` 底）；页脚按钮高 36、
/// 内边距 `[0,16]`、圆角 9、文字 13（主按钮 600）。
///
/// 稿子之外后加的两件事：
/// - 「位置」栏右端嵌着一颗浏览（一条 1px 竖线隔开、同一根 bar 里）：开系统目录
///   对话框挑文件夹；
/// - 目录名**自动带进「项目名称」**（手动改过就不动），名称空着创建也拿它兜底。
///
/// 「创建项目」之后把新项目**选成 hero 里的当前项目** —— 和点项目选择弹层里
/// 那一条是同一个效果。
class NewProjectDialog extends ConsumerStatefulWidget {
  const NewProjectDialog({super.key});

  @override
  ConsumerState<NewProjectDialog> createState() => _NewProjectDialogState();
}

class _NewProjectDialogState extends ConsumerState<NewProjectDialog> {
  final _name = TextEditingController();
  final _pwd = TextEditingController();

  /// 上一次**自动**带进「项目名称」的目录名。用户没再手动改过的话，下一次选目录
  /// 就把它换掉；改过就再也不动名称了（见 [_applyFolderName]）。
  String? _autoName;

  @override
  void dispose() {
    _name.dispose();
    _pwd.dispose();
    super.dispose();
  }

  /// 「位置」栏右边那颗浏览按钮：开系统目录对话框挑一个文件夹。
  ///
  /// 选中后：路径填进「位置」、目录名带进「项目名称」（见 [_applyFolderName]）；
  /// 取消 / 出错（`pickFolder` 回 `null`）就什么都不动。
  Future<void> _browse() async {
    final initial = _pwd.text.trim();
    final picked = await ref
        .read(folderPickerProvider)
        .pickFolder(initialDirectory: initial.isEmpty ? null : initial);
    if (!mounted || picked == null) return;
    final path = picked.trim();
    if (path.isEmpty) return;
    _setText(_pwd, path);
    _applyFolderName(path);
  }

  /// 目录名自动带进「项目名称」：只填**没被手动改过**的名称 —— 空着、或者还挂着
  /// 上一次自动填的那颗；用户自己敲过的名字不动。
  void _applyFolderName(String path) {
    final derived = _folderNameOf(path);
    if (derived.isEmpty) return;
    final current = _name.text.trim();
    if (current.isNotEmpty && current != _autoName) return;
    _setText(_name, derived);
    _autoName = derived;
  }

  void _submit() {
    final typed = _name.text.trim();
    final pwd = _pwd.text.trim();
    // 名称空着就拿「位置」的目录名兜底（后端 `project.create` 省略名称时也是这么
    // 倒的）；连目录名都推不出来就什么都不做（按钮还能接着点）。
    final name = typed.isNotEmpty ? typed : _folderNameOf(pwd);
    if (name.isEmpty) return;

    final controller = ref.read(shellControllerProvider.notifier);
    // 建成功再把 hero 切过去；失败时不能指向一个不存在的项目。
    controller.createProject(
      name: name,
      pwd: pwd,
      onSuccess: () {
        // 写请求在路上的几秒里用户可能已经关掉这个弹层、换了 hero 的项目：
        // 旧弹层的成功回包别再把手里的项目抢回来。
        if (!mounted) return;
        controller.selectNewSessionProject(name);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final mobile = ref.watch(mobileClientProvider);
    final controller = ref.read(shellControllerProvider.notifier);

    return ShellDialogPanel(
      width: DwoMetrics.shellNewProjectWidth,
      padding: const EdgeInsets.all(DwoMetrics.shellNewProjectPadding),
      gap: DwoMetrics.shellNewProjectGap,
      children: [
        ShellDialogHead(
          title: context.tr('新建项目'),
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
            onSubmitted: (_) => _submit(),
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
            autofocus: false,
            // 稿子里没有这颗（功能后加）：bar 右端嵌一颗浏览，点开系统目录对话框。
            trailing: mobile
                ? null
                : ShellDialogInputAction(
                    icon: FLucideIcons.folderOpen,
                    onPressed: _browse,
                  ),
            onSubmitted: (_) => _submit(),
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
                label: context.tr('创建项目'),
                style: DwoText.buttonStrong,
                radius: DwoMetrics.shellNewProjectButtonRadius,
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

/// 把一段文字放进输入框、光标收到末尾 —— 直接赋 `.text` 会把 selection 摆成
/// `-1`（光标没了），这两个框都是程序帮着填的，光标留末尾更顺。
void _setText(TextEditingController controller, String text) {
  controller.value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
  );
}

/// 从一条路径里取最后一段目录名：`C:\work\doc-site` / `~/Projects/doc-site/` →
/// `doc-site`。两种分隔符都收（系统对话框在 Windows 上给 `\`，用户手打的多半是
/// `/`）；盘符根（`C:`）没有目录名，回空串 —— 那种就当推不出来。
String _folderNameOf(String path) {
  final segments = path
      .trim()
      .replaceAll('\\', '/')
      .split('/')
      .where((segment) => segment.isNotEmpty)
      .toList();
  if (segments.isEmpty) return '';
  final last = segments.last;
  return last.endsWith(':') ? '' : last;
}
