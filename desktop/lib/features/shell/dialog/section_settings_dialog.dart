import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/tokens/dwo_metrics.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../model/shell_models.dart';
import '../state/shell_controller.dart';
import '../../../design/components/dwo_dialog_shell.dart';

/// 看板列头那颗铅笔开的「分区设置」（稿子 `Popup · Section Settings y6VF5`）。
///
/// 和「新建分区」（`Popup · New Section`）同一族：名称 + 颜色 + 取消 / 保存。
/// 差别有两条：
///
/// - 它改的是**已有的**那个分区，所以页脚左边多一颗「删除分区」；
/// - 稿子这两张的数不完全一样（这张四边 22、子项间距 14、标题 17/600、
///   关闭 22×22、名称 label 12/600、颜色 label 13/500…），所以尺寸各写各的。
///
/// 改谁由壳层给：`ShellState.dialogSectionId`。分区 id 全局唯一，弹层自己从
/// `projects` 里把它属于哪个项目找出来 —— 所以不用再传项目 id。
///
/// 项目下这一层就叫**分区**：稿子这张的标题是「分区设置」、页脚是「删除分区」，
/// `Popup · New Section` 那张的标题也是「新建分区」。别跟**主题**撞名 —— 那个
/// 指的是亮 / 暗那套（`theme_controller` / `dwo_theme`）。
class SectionSettingsDialog extends ConsumerStatefulWidget {
  const SectionSettingsDialog({super.key});

  @override
  ConsumerState<SectionSettingsDialog> createState() =>
      _SectionSettingsDialogState();
}

class _SectionSettingsDialogState extends ConsumerState<SectionSettingsDialog> {
  late final TextEditingController _name;

  /// 正在改的分区 id。分区本身每拍都可能被刷新换成新对象，所以 build 里
  /// 重新查；这里只记「是谁」。
  String? _sectionId;

  /// 弹层里最后一次看到的服务端名字 / 颜色。外面改了、而用户没动过这一格时，
  /// 草稿跟着同步；用户已经改过就保留草稿（保存时以用户为准）。
  String _knownName = '';
  Color _knownColor = shellSectionSwatches.first;
  Color _color = shellSectionSwatches.first;
  bool _nameDirty = false;
  bool _syncingName = false;

  @override
  void initState() {
    super.initState();
    final state = ref.read(shellControllerProvider);
    final section = _find(state.projects, state.dialogSectionId);
    _sectionId = section?.id ?? state.dialogSectionId;
    _knownName = section?.name ?? '';
    _knownColor = section?.color ?? shellSectionSwatches.first;
    _color = _knownColor;
    _name = TextEditingController(text: _knownName);
    _name.addListener(_onNameChanged);
  }

  @override
  void dispose() {
    _name.removeListener(_onNameChanged);
    _name.dispose();
    super.dispose();
  }

  void _onNameChanged() {
    if (_syncingName) return;
    final dirty = _name.text != _knownName;
    if (dirty != _nameDirty) setState(() => _nameDirty = dirty);
  }

  static ShellSection? _find(List<ShellProject> projects, String? id) {
    if (id == null) return null;
    for (final project in projects) {
      for (final section in project.sections) {
        if (section.id == id) return section;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.read(shellControllerProvider.notifier);
    // 监听放 build 里、同步放回调里：外部刷新换掉分区那一拍，不能直接改
    // `TextEditingController`（会通知正在 build 的输入框），下一拍再改。
    ref.listen<ShellSection?>(
      shellControllerProvider.select(
        (state) => _find(state.projects, _sectionId),
      ),
      (previous, next) {
        if (next == null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            ref.read(shellControllerProvider.notifier).closeDialog();
          });
          return;
        }
        if (_syncDraft(next)) setState(() {});
      },
    );
    final section = ref.watch(
      shellControllerProvider.select(
        (state) => _find(state.projects, _sectionId),
      ),
    );
    // 分区在开弹层之后被删掉了：下一帧把弹层收掉，别留一个保存会报错的空壳。
    if (section == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref.read(shellControllerProvider.notifier).closeDialog();
      });
      return const SizedBox.shrink();
    }

    return ShellDialogPanel(
      width: DwoMetrics.sectionSettingsWidth,
      padding: DwoMetrics.sectionSettingsPadding,
      gap: DwoMetrics.sectionSettingsGap,
      children: [
        ShellDialogHead(
          title: context.tr('分区设置'),
          titleStyle: DwoText.dialogTitle,
          height: DwoMetrics.sectionSettingsHeadHeight,
          closeSize: DwoMetrics.sectionSettingsClose,
          closeIcon: DwoMetrics.sectionSettingsCloseIcon,
          closeRadius: DwoMetrics.sectionSettingsCloseRadius,
          onClose: controller.closeDialog,
        ),
        ShellDialogField(
          label: context.tr('名称'),
          labelStyle: DwoText.fieldLabel,
          gap: DwoMetrics.sectionSettingsNameGap,
          child: ShellDialogInput(
            controller: _name,
            hint: context.tr('例如：待查看'),
            textStyle: DwoText.body,
            radius: DwoMetrics.sectionSettingsInputRadius,
            onSubmitted: (_) => _submit(),
          ),
        ),
        ShellDialogField(
          label: context.tr('颜色'),
          labelStyle: DwoText.sectionSettingsLabel,
          gap: DwoMetrics.sectionSettingsColorGap,
          child: SizedBox(
            height: DwoMetrics.shellNewSectionSwatch,
            child: Row(
              spacing: DwoMetrics.sectionSettingsSwatchGap,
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
              ShellDialogButton(
                label: context.tr('删除分区'),
                icon: FLucideIcons.trash2,
                style: DwoText.button,
                radius: DwoMetrics.sectionSettingsButtonRadius,
                padding: DwoMetrics.sectionSettingsDeletePadding,
                iconSize: DwoMetrics.sectionSettingsDeleteIcon,
                danger: true,
                onPressed: () => controller.deleteSection(section.id),
              ),
              const Spacer(),
              ShellDialogButton(
                label: context.tr('取消'),
                style: DwoText.button,
                radius: DwoMetrics.sectionSettingsButtonRadius,
                onPressed: controller.closeDialog,
              ),
              ShellDialogButton(
                label: context.tr('保存'),
                style: DwoText.buttonStrong,
                radius: DwoMetrics.sectionSettingsButtonRadius,
                primary: true,
                onPressed: _submit,
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _submit() {
    final id = _sectionId;
    if (id == null) return;
    // 提交这一刻再查一次：弹层开着时分区可能已经被删 / 被刷新换了。
    final current = _find(ref.read(shellControllerProvider).projects, id);
    if (current == null) {
      ref.read(shellControllerProvider.notifier).closeDialog();
      return;
    }
    final name = _name.text.trim();
    if (name.isEmpty) return;
    ref
        .read(shellControllerProvider.notifier)
        .updateSection(id: id, name: name, color: _color);
  }

  /// 外部刷新改了名字 / 颜色时，只同步用户没动过的那一格。
  ///
  /// 返回是否动了本地草稿（颜色 / 输入框），由调用方决定要不要 `setState`。
  bool _syncDraft(ShellSection section) {
    var changed = false;
    if (section.name != _knownName) {
      final serverName = section.name;
      _knownName = serverName;
      if (!_nameDirty) {
        _syncingName = true;
        _name.text = serverName;
        _syncingName = false;
        _nameDirty = false;
        changed = true;
      }
    }
    if (section.color != _knownColor) {
      final serverColor = section.color;
      if (_color == _knownColor) {
        _color = serverColor;
        changed = true;
      }
      _knownColor = serverColor;
    }
    return changed;
  }
}
