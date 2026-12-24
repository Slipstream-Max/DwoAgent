import 'dart:io' show Platform;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/components/dwo_switch.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../state/tools_controller.dart';
import '../../shell/data/folder_picker.dart';
import '../../shell/state/shell_controller.dart';
import '../../../design/components/dwo_dialog_shell.dart';

/// 添加技能弹窗：支持单个技能目录、一次拖入多个目录、或包含多个技能的父目录，
/// 并支持「仅引用，不复制」开关直接登记外部路径而不复制到配置目录。
class AddSkillDialog extends ConsumerStatefulWidget {
  const AddSkillDialog({super.key});

  @override
  ConsumerState<AddSkillDialog> createState() => _AddSkillDialogState();
}

class _FolderEntry {
  _FolderEntry(this.path);

  final String path;
  bool checking = true;
  String? error;
  int skillCount = 0;
  bool isCollection = false;
}

class _AddSkillDialogState extends ConsumerState<AddSkillDialog> {
  final _folders = <_FolderEntry>[];
  bool _dragging = false;
  bool _referenceOnly = false;
  bool _saving = false;

  Future<void> _browse() async {
    if (_saving) return;
    final picked = await ref.read(folderPickerProvider).pickFolder();
    if (!mounted || picked == null) return;
    await _stage([picked]);
  }

  Future<void> _stage(List<String> paths) async {
    if (_saving) return;
    final fresh = <_FolderEntry>[];
    for (final raw in paths) {
      final path = raw.trim();
      if (path.isEmpty) continue;
      if (_folders.any((entry) => _samePath(entry.path, path))) continue;
      final entry = _FolderEntry(path);
      _folders.add(entry);
      fresh.add(entry);
    }
    if (fresh.isEmpty) return;
    setState(() {});
    final scan = ref.read(skillDirectoryScanProvider);
    for (final entry in fresh) {
      final result = await scan(entry.path);
      if (!mounted) return;
      setState(() {
        entry.checking = false;
        entry.error = result.error;
        entry.skillCount = result.skillPaths.length;
        entry.isCollection = result.isCollection;
      });
    }
  }

  void _remove(_FolderEntry entry) => setState(() => _folders.remove(entry));

  Future<void> _submit() async {
    final ready = [
      for (final entry in _folders)
        if (!entry.checking && entry.error == null) entry.path,
    ];
    if (ready.isEmpty || _saving) return;
    setState(() => _saving = true);

    final failed = await ref
        .read(toolsControllerProvider.notifier)
        .addSkills(ready, referenceOnly: _referenceOnly);
    if (!mounted) return;
    if (failed.isEmpty) {
      ref.read(shellControllerProvider.notifier).closeDialog();
      return;
    }
    setState(() {
      _saving = false;
      _folders.removeWhere((entry) => !failed.contains(entry.path));
    });
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final controller = ref.read(shellControllerProvider.notifier);
    final ready = _folders
        .where((entry) => !entry.checking && entry.error == null)
        .length;

    return ShellDialogPanel(
      width: DwoMetrics.toolsAddDialogWidth,
      padding: DwoMetrics.toolsAddDialogPadding,
      gap: DwoMetrics.toolsAddDialogGap,
      children: [
        ShellDialogHead(
          title: context.tr('添加技能'),
          titleStyle: DwoText.tileTitle,
          height: DwoMetrics.toolsAddDialogHeadHeight,
          closeSize: DwoMetrics.toolsAddDialogClose,
          closeIcon: DwoMetrics.toolsAddDialogClose,
          closeRadius: DwoMetrics.toolsAddDialogCloseRadius,
          onClose: controller.closeDialog,
        ),
        DropTarget(
          onDragEntered: (_) => setState(() => _dragging = true),
          onDragExited: (_) => setState(() => _dragging = false),
          onDragDone: (details) {
            setState(() => _dragging = false);
            _stage([for (final file in details.files) file.path]);
          },
          child: _SkillDropZone(dragging: _dragging, onTap: _browse),
        ),
        if (_folders.isNotEmpty)
          _StagedList(entries: _folders, onRemove: _remove),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: dwo.glassFill,
            borderRadius: BorderRadius.circular(
              DwoMetrics.toolsAddDropListRadius,
            ),
            border: Border.all(
              color: dwo.borderSoft,
              width: DwoMetrics.hairlineOf(context),
            ),
          ),
          child: Row(
            spacing: 12,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    Text(
                      context.tr('仅引用，不复制'),
                      style: DwoText.bodySmall.copyWith(
                        fontWeight: FontWeight.w500,
                        color: dwo.textPrimary,
                      ),
                    ),
                    Text(
                      context.tr('保留原目录位置，不复制到本机配置目录'),
                      style: DwoText.hint.copyWith(
                        fontSize: 11.5,
                        color: dwo.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              DwoSwitch(
                key: const ValueKey('add-skill-reference-only'),
                value: _referenceOnly,
                size: DwoSwitchSize.compact,
                onChanged: _saving
                    ? null
                    : (value) => setState(() => _referenceOnly = value),
              ),
            ],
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
                radius: DwoMetrics.toolsAddDialogButtonRadius,
                onPressed: controller.closeDialog,
              ),
              ShellDialogButton(
                label: context.tr(_saving ? '添加中…' : '添加'),
                style: DwoText.shellSectionDialogButton,
                radius: DwoMetrics.toolsAddDialogButtonRadius,
                primary: true,
                onPressed: ready == 0 || _saving ? null : _submit,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

String _dedupeKey(String path) {
  final normalized = path
      .trim()
      .replaceAll('\\', '/')
      .replaceAll(RegExp(r'/+$'), '');
  return Platform.isWindows ? normalized.toLowerCase() : normalized;
}

bool _samePath(String a, String b) => _dedupeKey(a) == _dedupeKey(b);

class _SkillDropZone extends StatefulWidget {
  const _SkillDropZone({required this.dragging, required this.onTap});

  final bool dragging;
  final VoidCallback onTap;

  @override
  State<_SkillDropZone> createState() => _SkillDropZoneState();
}

class _SkillDropZoneState extends State<_SkillDropZone> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final dragging = widget.dragging;
    final border = dragging
        ? dwo.accent
        : (_hovered
              ? dwo.textSecondary.withValues(alpha: 0.50)
              : dwo.border);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          height: DwoMetrics.toolsAddDropHeight,
          decoration: BoxDecoration(
            color: dragging
                ? dwo.accent.withValues(alpha: 0.06)
                : _hovered
                ? dwo.glassInset
                : dwo.glassFill,
            borderRadius: BorderRadius.circular(DwoMetrics.toolsAddDropRadius),
          ),
          child: CustomPaint(
            painter: _DashedBorder(
              color: border,
              radius: DwoMetrics.toolsAddDropRadius,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: DwoMetrics.toolsAddDropTile,
                  height: DwoMetrics.toolsAddDropTile,
                  decoration: BoxDecoration(
                    color: dragging
                        ? dwo.accent.withValues(alpha: 0.12)
                        : dwo.glassInset,
                    borderRadius: BorderRadius.circular(
                      DwoMetrics.toolsAddDropTileRadius,
                    ),
                    border: Border.all(
                      color: dwo.borderSoft,
                      width: DwoMetrics.hairlineOf(context),
                    ),
                  ),
                  child: Center(
                    child: Icon(
                      FLucideIcons.folderUp,
                      size: DwoMetrics.toolsAddDropIcon,
                      color: dragging ? dwo.accent : dwo.textSecondary,
                    ),
                  ),
                ),
                const SizedBox(height: DwoMetrics.toolsAddDropGap),
                Text(
                  dragging
                      ? context.tr('松手就加进列表')
                      : context.tr('拖拽文件夹到此处，或点击选择'),
                  style: DwoText.toolsAddDropTitle.copyWith(
                    color: dragging ? dwo.accent : dwo.textPrimary,
                  ),
                ),
                const SizedBox(height: DwoMetrics.toolsAddDropTextGap),
                Text(
                  context.tr('支持单个、多个或含多个技能的父文件夹'),
                  style: DwoText.toolsAddDropHint.copyWith(
                    color: dwo.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DashedBorder extends CustomPainter {
  const _DashedBorder({required this.color, required this.radius});

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    const width = DwoMetrics.toolsAddDropBorderWidth;
    const dash = DwoMetrics.toolsAddDropDash;
    const period = dash + DwoMetrics.toolsAddDropDashGap;
    final outline = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(width / 2),
          Radius.circular(radius),
        ),
      );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    for (final metric in outline.computeMetrics()) {
      for (var start = 0.0; start < metric.length; start += period) {
        final end = (start + dash).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(start, end), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorder old) =>
      old.color != color || old.radius != radius;
}

class _StagedList extends StatelessWidget {
  const _StagedList({required this.entries, required this.onRemove});

  final List<_FolderEntry> entries;
  final ValueChanged<_FolderEntry> onRemove;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final radius = BorderRadius.circular(DwoMetrics.toolsAddDropListRadius);

    // This container caps the list height and clips it to the rounded border.
    // ignore: avoid_unnecessary_containers
    return Container(
      constraints: const BoxConstraints(
        maxHeight: DwoMetrics.toolsAddDropListMaxHeight,
      ),
      decoration: BoxDecoration(
        color: dwo.glassFill,
        borderRadius: radius,
        border: Border.all(
          color: dwo.borderSoft,
          width: DwoMetrics.hairlineOf(context),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: dwoScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (index, entry) in entries.indexed) ...[
              if (index > 0)
                const DwoDivider(
                  indent: DwoMetrics.toolsAddDropRowInset,
                  endIndent: DwoMetrics.toolsAddDropRowInset,
                ),
              _StagedRow(entry: entry, onRemove: () => onRemove(entry)),
            ],
          ],
        ),
      ),
    );
  }
}

class _StagedRow extends StatelessWidget {
  const _StagedRow({required this.entry, required this.onRemove});

  final _FolderEntry entry;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final error = entry.error;
    final name = skillNameOf(entry.path);
    final l10n = DwoL10n.of(context);
    final countLabel = !entry.checking && error == null && entry.isCollection
        ? (l10n.isEnglish
              ? '${entry.skillCount} skills'
              : '${entry.skillCount} 个技能')
        : null;

    return SizedBox(
      height: DwoMetrics.toolsAddDropRowHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: DwoMetrics.toolsAddDropRowInset,
        ),
        child: Row(
          spacing: DwoMetrics.toolsAddDropRowGap,
          children: [
            Container(
              width: DwoMetrics.toolsAddDropRowTile,
              height: DwoMetrics.toolsAddDropRowTile,
              decoration: BoxDecoration(
                color: dwo.glassInset,
                borderRadius: BorderRadius.circular(
                  DwoMetrics.toolsAddDropRowTileRadius,
                ),
              ),
              child: Center(
                child: Icon(
                  error == null
                      ? (entry.isCollection
                            ? FLucideIcons.folders
                            : FLucideIcons.folderOpen)
                      : FLucideIcons.circleAlert,
                  size: DwoMetrics.toolsAddDropRowTileIcon,
                  color: error == null ? dwo.textSecondary : dwo.danger,
                ),
              ),
            ),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: DwoMetrics.toolsAddDropTextGap,
                children: [
                  Row(
                    spacing: 6,
                    children: [
                      Flexible(
                        child: Text(
                          name.isEmpty ? entry.path : name,
                          style: DwoText.toolsAddFolderName.copyWith(
                            color: dwo.textPrimary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (countLabel != null)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: dwo.glassInset,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            countLabel,
                            style: DwoText.hint.copyWith(
                              fontSize: 10.5,
                              color: dwo.textSecondary,
                            ),
                          ),
                        ),
                    ],
                  ),
                  Text(
                    entry.checking ? context.tr('检查中…') : error ?? entry.path,
                    style:
                        (error == null
                                ? DwoText.toolsAddFolderPath
                                : DwoText.toolsAddFolderError)
                            .copyWith(
                              color: error == null
                                  ? dwo.textSecondary
                                  : dwo.danger,
                            ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            DwoIconButton(
              icon: FLucideIcons.x,
              variant: DwoIconButtonVariant.plain,
              size: DwoMetrics.toolsAddDropRowAction,
              iconSize: DwoMetrics.toolsAddDropRowActionIcon,
              radius: DwoMetrics.toolsAddDropRowActionRadius,
              onPressed: onRemove,
            ),
          ],
        ),
      ),
    );
  }
}
