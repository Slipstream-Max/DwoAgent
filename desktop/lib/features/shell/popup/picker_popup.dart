import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_action.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../model/shell_models.dart';
import '../state/new_session_state.dart';
import '../state/shell_controller.dart';
import '../../../l10n/dwo_l10n.dart';

/// `Popup · Project Picker`：hero 里点项目名弹出来的项目选择。
///
/// 尺寸照稿子（见 `docs/design/pickers-spec.md`）：卡片 300 宽、搜索行 38；
/// 行、分组、分隔与所有弹层共用同一套 `shellPopup*` token。
class ProjectPickerPopup extends ConsumerWidget {
  const ProjectPickerPopup({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final projects = ref.watch(
      shellControllerProvider.select((s) => s.projects),
    );
    final current = ref.watch(newSessionProjectProvider);

    return _PickerCard(
      searchPlaceholder: l10n.t('搜索项目'),
      buildGroups: (query) => [
        [
          for (final project in projects)
            if (project.name.toLowerCase().contains(query))
              _PickerEntry(
                label: project.name,
                selected: project.name == current,
                lead: Icon(
                  FLucideIcons.folder,
                  size: DwoMetrics.shellPopupItemIcon,
                  color: dwo.textPrimary,
                ),
                onTap: () {
                  // 「换项目」顺带把 hero 的分区带到这个项目里 —— 上个项目的
                  // 分区不该留在新项目名下（`selectNewSessionProject`）。
                  final controller = ref.read(shellControllerProvider.notifier);
                  controller.selectNewSessionProject(project.name);
                  controller.closePopup();
                },
              ),
        ],
        [
          _PickerEntry(
            label: l10n.t('新建项目'),
            lead: Icon(
              FLucideIcons.plus,
              size: DwoMetrics.shellPopupItemIcon,
              color: dwo.textPrimary,
            ),
            // 开「新建项目」对话框（稿子 `Popup · New Project`）。
            onTap: () => ref
                .read(shellControllerProvider.notifier)
                .openDialog(ShellDialog.newProject),
          ),
          _PickerEntry(
            label: l10n.t('不选择项目'),
            lead: Icon(
              FLucideIcons.x,
              size: DwoMetrics.shellPopupItemIcon,
              color: dwo.textPrimary,
            ),
            // 「不选择项目」这一下**什么都不建**：只把 hero 大字的项目 / 分区清掉，
            // 文案退成「在这做什么？」。会话留到发出第一条消息时才建（见
            // `ShellController.createUnassignedSession`）。
            onTap: () =>
                ref.read(shellControllerProvider.notifier).deselectProject(),
          ),
        ],
      ],
    );
  }
}

/// `Popup · Section Picker`：hero 里点主题名弹出来的分区选择。
class SectionPickerPopup extends ConsumerWidget {
  const SectionPickerPopup({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final projects = ref.watch(
      shellControllerProvider.select((s) => s.projects),
    );
    final projectName = ref.watch(newSessionProjectProvider);
    final sections =
        projects.where((p) => p.name == projectName).firstOrNull?.sections ??
        const <ShellSection>[];
    final current = ref.watch(newSessionSectionProvider);

    return _PickerCard(
      searchPlaceholder: l10n.t('搜索分区'),
      buildGroups: (query) => [
        [
          for (final section in sections)
            if (section.name.toLowerCase().contains(query))
              _PickerEntry(
                label: section.name,
                selected: section.name == current,
                lead: SizedBox(
                  width: DwoMetrics.shellPickerDotSlot,
                  height: DwoMetrics.shellPopupItemHeight,
                  child: Center(
                    child: Container(
                      width: DwoMetrics.shellSecDot,
                      height: DwoMetrics.shellSecDot,
                      decoration: BoxDecoration(
                        color: section.color,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
                onTap: () {
                  ref
                      .read(newSessionSectionProvider.notifier)
                      .select(section.name);
                  ref.read(shellControllerProvider.notifier).closePopup();
                },
              ),
        ],
        [
          _PickerEntry(
            label: l10n.t('新建分区'),
            lead: Icon(
              FLucideIcons.plus,
              size: DwoMetrics.shellPopupItemIcon,
              color: dwo.textPrimary,
            ),
            // 浮层名是 `New Section`，中文按稿子叫「新建分区」
            // （稿子 `Popup · New Section`）。
            onTap: () => ref
                .read(shellControllerProvider.notifier)
                .openDialog(ShellDialog.newSection),
          ),
        ],
      ],
    );
  }
}

/// 一行菜单项的数据。
class _PickerEntry {
  const _PickerEntry({
    required this.label,
    required this.lead,
    this.selected = false,
    this.onTap,
  });

  final String label;
  final Widget lead;
  final bool selected;
  final VoidCallback? onTap;
}

/// 卡片骨架：搜索行（38）→（分隔块 → 分组）×N，自上而下照稿子拼。
///
/// 搜索是本地状态：改一次词就重算一次 `buildGroups`，列表跟着过滤。
class _PickerCard extends ConsumerStatefulWidget {
  const _PickerCard({
    required this.searchPlaceholder,
    required this.buildGroups,
  });

  final String searchPlaceholder;
  final List<List<_PickerEntry>> Function(String query) buildGroups;

  @override
  ConsumerState<_PickerCard> createState() => _PickerCardState();
}

class _PickerCardState extends ConsumerState<_PickerCard> {
  final _search = TextEditingController();
  int _focusedIndex = -1;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final groups = widget.buildGroups(_search.text.trim().toLowerCase());
    final flat = <_PickerEntry>[for (final group in groups) ...group];
    final clampedIndex = flat.isEmpty || _focusedIndex < 0
        ? -1
        : _focusedIndex.clamp(0, flat.length - 1);
    var entryIndex = 0;

    return FocusScope(
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        if (event.logicalKey == LogicalKeyboardKey.escape) {
          ref.read(shellControllerProvider.notifier).closePopup();
          return KeyEventResult.handled;
        }
        if (flat.isEmpty) return KeyEventResult.ignored;
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          setState(() {
            _focusedIndex = clampedIndex < 0
                ? 0
                : (clampedIndex + 1) % flat.length;
          });
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          setState(() {
            _focusedIndex = clampedIndex <= 0
                ? flat.length - 1
                : clampedIndex - 1;
          });
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter) {
          final target = clampedIndex >= 0 ? flat[clampedIndex] : flat.first;
          target.onTap?.call();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: DwoPopupPanel(
        width: DwoMetrics.shellPopupPickerWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: DwoMetrics.shellPickerSearchPadding,
              child: SizedBox(
                height: DwoMetrics.shellPickerSearchHeight,
                child: Row(
                  spacing: DwoMetrics.shellPopupItemGap,
                  children: [
                    Icon(
                      FLucideIcons.search,
                      size: DwoMetrics.shellPopupItemIcon,
                      color: dwo.textSecondary,
                    ),
                    Expanded(
                      child: TextField(
                        contextMenuBuilder: dwoEditableContextMenu,
                        controller: _search,
                        onChanged: (_) => setState(() => _focusedIndex = -1),
                        cursorColor: dwo.accent,
                        style: DwoText.shellMenuItem.copyWith(
                          color: dwo.textPrimary,
                        ),
                        decoration: InputDecoration.collapsed(
                          hintText: widget.searchPlaceholder,
                          hintStyle: DwoText.shellMenuItem.copyWith(
                            color: dwo.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Flexible(
              child: dwoScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final group in groups) ...[
                      if (group.isNotEmpty) ...[
                        // 分隔带留在面板内：左右各让出分组那 5，细线不贴两边。
                        const DwoPopupSeparator(),
                        DwoPopupGroup(
                          children: [
                            for (final entry in group)
                              _PickerRow(
                                label: entry.label,
                                lead: entry.lead,
                                selected:
                                    entry.selected ||
                                    entryIndex++ == clampedIndex,
                                onTap: entry.onTap,
                              ),
                          ],
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 菜单里的一行：lead（图标或色点）+ 名字 + 选中打勾。
class _PickerRow extends ConsumerWidget {
  const _PickerRow({
    required this.label,
    required this.lead,
    this.selected = false,
    this.onTap,
  });

  final String label;
  final Widget lead;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final close =
        onTap ?? ref.read(shellControllerProvider.notifier).closePopup;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: DwoAction(
        selected: selected,
        onPressed: close,
        child: SizedBox(
          height: DwoMetrics.shellPickerItemHeight,
          child: Padding(
            padding: DwoMetrics.shellPickerItemPadding,
            child: Row(
              spacing: DwoMetrics.shellPopupItemGap,
              children: [
                lead,
                Expanded(
                  child: Text(
                    label,
                    style: DwoText.shellMenuItem.copyWith(
                      color: dwo.textPrimary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (selected)
                  Icon(
                    FLucideIcons.check,
                    size: DwoMetrics.shellPopupItemIcon,
                    color: dwo.accent,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
