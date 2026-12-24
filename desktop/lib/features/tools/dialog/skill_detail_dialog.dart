// `TextField` / `InputDecoration` 在 material 那边（自绘的外观照旧走 `Dwo*`）。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../app_shell/toast.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_scroll_fade.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/components/dwo_switch.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../settings/state/management_state.dart';
import '../model/tools_models.dart';
import '../state/tools_controller.dart';

/// 技能详情弹窗（稿子 `Skill Detail U6AWgS`，改成列表上浮的一层）。
///
/// 头：图标块 + 名字 / 描述 + 开关 + ✕；主体是 `基本信息` 卡 + `内容` 块；
/// 页脚左边 `删除`（危险色，点一下先要确认），右边 `打开目录` / `关闭`。
///
/// 删的是**目录**：后端 `skill.uninstall` 只收目录名（`my-coffee` 目录里
/// 叫 `my-coffee-cli`），见 [ToolsController.remove]。
class SkillDetailDialog extends ConsumerStatefulWidget {
  const SkillDetailDialog({
    super.key,
    required this.name,
    required this.onClose,
  });

  /// 技能名（`ToolsSkill.name`）—— 弹窗自己从 controller 里取最新那份快照，
  /// 正文异步回来 / 开关拨过之后跟着更新。
  final String name;

  final VoidCallback onClose;

  @override
  ConsumerState<SkillDetailDialog> createState() => _SkillDetailDialogState();
}

class _SkillDetailDialogState extends ConsumerState<SkillDetailDialog> {
  /// `删除` 按过、还没确认。
  bool _confirmDelete = false;

  /// `skill.uninstall` 正在走。
  bool _deleting = false;

  @override
  Widget build(BuildContext context) {
    final skill = ref.watch(
      toolsControllerProvider.select((state) => state.findSkill(widget.name)),
    );
    // 删掉之后这里会拿到 null：等页面把这一层收掉就行。
    if (skill == null) return const SizedBox.shrink();

    final busy = ref.watch(managementStatusProvider('tools')).busy;
    final canDelete =
        skill.managed &&
        ref.watch(managementSupportsProvider('skill.del')) &&
        !busy;

    return DwoPopupPanel(
      width: DwoMetrics.toolsDetailDialogWidth,
      radius: DwoMetrics.shellDialogRadius,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxHeight: DwoMetrics.toolsDetailDialogMaxHeight,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _head(context, skill),
            Flexible(
              child: DwoScrollFade(
                edgeFade: DwoMetrics.shellListEdgeFade,
                child: dwoScrollView(
                  padding: const EdgeInsets.fromLTRB(22, 8, 22, 8),
                  child: _body(context, skill),
                ),
              ),
            ),
            _footer(context, skill, canDelete: canDelete),
          ],
        ),
      ),
    );
  }

  /// 头：图标块 40 → 名字（mono 18）/ 描述 → 开关 → ✕。
  Widget _head(BuildContext context, ToolsSkill skill) {
    final dwo = context.dwo;

    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 18, 14, 6),
      child: Row(
        spacing: 12,
        children: [
          Container(
            width: DwoMetrics.toolsRowTile,
            height: DwoMetrics.toolsRowTile,
            decoration: BoxDecoration(
              color: dwo.glassInset,
              borderRadius: BorderRadius.circular(
                DwoMetrics.toolsRowTileRadius,
              ),
            ),
            child: Center(
              child: Icon(
                FLucideIcons.sparkles,
                size: DwoMetrics.toolsRowTileIcon,
                color: dwo.textPrimary,
              ),
            ),
          ),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: DwoMetrics.toolsRowTextGap,
              children: [
                Text(
                  skill.name,
                  style: DwoText.toolsRowName.copyWith(
                    fontSize: 18,
                    color: dwo.textPrimary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (skill.description.isNotEmpty)
                  Text(
                    skill.description,
                    style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          DwoSwitch(
            value: skill.enabled,
            onChanged:
                ref.watch(managementSupportsProvider('skill.set')) &&
                    !ref.watch(managementStatusProvider('tools')).busy
                ? (enabled) => ref
                      .read(toolsControllerProvider.notifier)
                      .setEnabled(skill.key, enabled)
                : null,
          ),
          DwoIconButton.small(
            icon: FLucideIcons.x,
            color: dwo.textSecondary,
            onPressed: widget.onClose,
          ),
        ],
      ),
    );
  }

  /// 主体：`基本信息` 卡（路径 / 描述）+ `内容` 块（只读）。
  Widget _body(BuildContext context, ToolsSkill skill) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DwoSectionHead(title: context.tr('基本信息')),
        const SizedBox(height: DwoMetrics.cardSectionGap),
        DwoGlassCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _InfoRow(
                label: context.tr('路径'),
                text: skill.displayDirectoryPath,
                mono: true,
              ),
              const DwoDivider(),
              _InfoRow(
                label: context.tr('描述'),
                text: context.tr(skill.description),
              ),
            ],
          ),
        ),
        const SizedBox(height: DwoMetrics.detailDialogSectionGap),
        DwoSectionHead(title: context.tr('内容')),
        const SizedBox(height: DwoMetrics.detailBodyGap),
        _ContentBlock(content: skill.content),
      ],
    );
  }

  /// 页脚：平时 `删除`（左）/ `打开目录` `关闭`（右）；确认中换成一句提醒 +
  /// `取消` / `删除`。
  Widget _footer(
    BuildContext context,
    ToolsSkill skill, {
    required bool canDelete,
  }) {
    final dwo = context.dwo;

    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 4, 22, 18),
      child: AnimatedSwitcher(
        duration: DwoMetrics.shellPopupInDuration,
        child: _confirmDelete
            ? Row(
                key: const ValueKey('skill-delete-confirm'),
                spacing: DwoMetrics.actionGap,
                children: [
                  Expanded(
                    child: Text(
                      DwoL10n.of(context).deleteSkillConfirm(skill.name),
                      style: DwoText.bodySmall.copyWith(
                        color: dwo.dangerAction,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  DwoButton(
                    label: context.tr('取消'),
                    variant: DwoButtonVariant.secondary,
                    onPressed: _deleting
                        ? null
                        : () => setState(() => _confirmDelete = false),
                  ),
                  DwoButton(
                    label: context.tr(_deleting ? '删除中…' : '删除'),
                    icon: FLucideIcons.trash2,
                    variant: DwoButtonVariant.danger,
                    onPressed: _deleting || !canDelete
                        ? null
                        : () => _delete(skill.key),
                  ),
                ],
              )
            : Row(
                key: const ValueKey('skill-detail-actions'),
                spacing: DwoMetrics.actionGap,
                children: [
                  DwoButton(
                    label: context.tr('删除'),
                    icon: FLucideIcons.trash2,
                    variant: DwoButtonVariant.danger,
                    onPressed: canDelete
                        ? () => setState(() => _confirmDelete = true)
                        : null,
                  ),
                  const Spacer(),
                  DwoButton(
                    label: context.tr('打开目录'),
                    icon: FLucideIcons.folderOpen,
                    variant: DwoButtonVariant.glass,
                    onPressed: () => _openDirectory(context, skill),
                  ),
                  DwoButton(
                    label: context.tr('关闭'),
                    variant: DwoButtonVariant.secondary,
                    onPressed: widget.onClose,
                  ),
                ],
              ),
      ),
    );
  }

  Future<void> _delete(String name) async {
    setState(() => _deleting = true);
    final removed = await ref
        .read(toolsControllerProvider.notifier)
        .remove(name);
    if (!mounted) return;
    if (removed) {
      // 删掉就把弹窗收掉；列表由 controller 的本地状态更新。
      widget.onClose();
    } else {
      // 失败就留在确认态，让用户重试或取消。
      setState(() => _deleting = false);
    }
  }

  /// 用资源管理器翻开技能目录 —— 要改 `SKILL.md` 就去那里改。
  ///
  /// 远程连接只把路径亮出来（本机的资源管理器够不到对端的盘）。
  Future<void> _openDirectory(BuildContext context, ToolsSkill skill) async {
    final toast = ref.read(toastProvider.notifier);
    final path = skill.directoryPath;
    final connection = ref.read(daemonConnectionProvider);
    if (connection == null || !connection.profile.isLocal) {
      toast.show(DwoL10n.of(context).remoteSkillDir(path));
      return;
    }
    // daemon 给的是 canonicalize 过的 `\\?\C:\…`，资源管理器不认那个前缀；
    // 展示形又是 `/` 分隔的，一并换回反斜杠。
    var local = Platform.isWindows ? path.replaceAll('/', '\\') : path;
    if (Platform.isWindows && local.startsWith('\\\\?\\')) {
      local = local.substring(4);
    }
    try {
      if (!await Directory(local).exists()) throw StateError('技能目录不存在');
      final result = await Process.run(
        Platform.isWindows
            ? 'explorer.exe'
            : Platform.isMacOS
            ? 'open'
            : 'xdg-open',
        [local],
      );
      if (!Platform.isWindows && result.exitCode != 0) {
        throw StateError('无法打开技能目录');
      }
    } catch (error) {
      if (context.mounted) toast.show(error.toString(), isError: true);
    }
  }
}

/// 基本信息里的一行：左边 label，右边值（路径那行等宽），高 56。
class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.text, this.mono = false});

  final String label;
  final String text;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return SizedBox(
      height: DwoMetrics.infoRowHeight,
      child: Row(
        spacing: DwoMetrics.infoRowGap,
        children: [
          Text(label, style: DwoText.rowLabel.copyWith(color: dwo.textPrimary)),
          Expanded(
            child: Text(
              text,
              textAlign: TextAlign.right,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: (mono ? DwoText.rowValueMono : DwoText.rowValue).copyWith(
                color: dwo.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// `内容` 块：`SKILL.md` 原文，只读。
///
/// 仍用 `TextField`（不是一列 `Text`）：跟以前一样能选、行高稳；只读时关掉
/// 光标 / 选择，鼠标也不变成文字形。
class _ContentBlock extends StatefulWidget {
  const _ContentBlock({required this.content});

  final String content;

  @override
  State<_ContentBlock> createState() => _ContentBlockState();
}

class _ContentBlockState extends State<_ContentBlock> {
  late final _CodeController _controller = _CodeController(
    text: widget.content,
  );

  @override
  void didUpdateWidget(covariant _ContentBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.content != oldWidget.content) {
      _controller.text = widget.content;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    _controller
      ..primary = dwo.textPrimary
      ..secondary = dwo.textSecondary;

    final style = DwoText.toolsCode;

    return DwoGlassCard(
      padding: DwoMetrics.toolsCodePadding,
      child: TextField(
        contextMenuBuilder: dwoEditableContextMenu,
        controller: _controller,
        readOnly: true,
        showCursor: false,
        enableInteractiveSelection: true,
        mouseCursor: SystemMouseCursors.text,
        maxLines: null,
        style: style,
        strutStyle: StrutStyle.fromTextStyle(style, forceStrutHeight: true),
        decoration: const InputDecoration(
          isDense: true,
          border: InputBorder.none,
          contentPadding: EdgeInsets.zero,
        ),
      ),
    );
  }
}

/// `#` 开头的行用主色 + w500，其余用次要色；空行照样占一行。
class _CodeController extends TextEditingController {
  _CodeController({super.text});

  Color primary = const Color(0xFF000000);
  Color secondary = const Color(0xFF888888);

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final lines = text.replaceAll('\r\n', '\n').split('\n');

    return TextSpan(
      style: style,
      children: [
        for (var i = 0; i < lines.length; i++)
          TextSpan(
            text: i == lines.length - 1 ? lines[i] : '${lines[i]}\n',
            style: lines[i].trimLeft().startsWith('#')
                ? TextStyle(color: primary, fontWeight: FontWeight.w500)
                : TextStyle(color: secondary),
          ),
      ],
    );
  }
}
