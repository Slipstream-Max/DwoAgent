import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/components/dwo_scroll_page.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../settings/state/management_state.dart';
import '../model/tools_models.dart';
import '../state/hooks_controller.dart';
import '../state/tools_controller.dart';
import '../widget/customization_hooks_tab.dart';
import '../widget/customization_prompts_tab.dart';
import '../widget/customization_skills_tab.dart';

/// 定制工作区页（原侧边栏「工具」升级）：
///
/// 三段式分段控件：`Skills | 提示词与规则 | Hooks`，右上角操作按钮位置固定，
/// 随分段切换为「添加技能 / 保存 / 编辑 hooks.json」。
class ToolsPage extends ConsumerStatefulWidget {
  const ToolsPage({
    super.key,
    required this.onAddSkill,
    this.activeSessionId,
    this.initialTab = CustomizationTab.skills,
  });

  /// 「添加技能」按钮回调 → 壳层的 `ShellDialog.addSkill`。
  final VoidCallback onAddSkill;

  /// 当前活跃会话 ID（用于同步探测该会话工作区的 `.agents/hooks.json`）。
  final String? activeSessionId;

  final CustomizationTab initialTab;

  @override
  ConsumerState<ToolsPage> createState() => _ToolsPageState();
}

class _ToolsPageState extends ConsumerState<ToolsPage>
    with PromptEditing<ToolsPage> {
  late CustomizationTab _tab = widget.initialTab;

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (mounted) _refreshHooks();
    });
  }

  void _refreshHooks() => unawaited(
    ref
        .read(hooksControllerProvider.notifier)
        .refresh(sessionId: widget.activeSessionId),
  );

  @override
  void didUpdateWidget(covariant ToolsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.activeSessionId != oldWidget.activeSessionId) _refreshHooks();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final (skillCount, query) = ref.watch(
      visibleSkillsProvider.select((s) => (s.count, s.query)),
    );
    final toolsController = ref.read(toolsControllerProvider.notifier);
    final (hookCount, hooksLoading) = ref.watch(
      hooksControllerProvider.select((s) => (s.hooks.length, s.loading)),
    );
    final hooksController = ref.read(hooksControllerProvider.notifier);
    if (_tab == CustomizationTab.prompts) watchPromptDrafts();

    final canAddSkill =
        (ref.watch(managementSupportsProvider('skill.add')) ||
            ref.watch(managementSupportsProvider('skill.ref.add'))) &&
        !ref.watch(managementStatusProvider('tools')).busy;
    final canEditPrompts =
        ref.watch(managementSupportsProvider('prompt.set')) &&
        !ref.watch(managementStatusProvider('settings')).busy;
    final canOpenHooks = ref.watch(managementSupportsProvider('hook.open'));

    final Widget primaryAction = switch (_tab) {
      CustomizationTab.skills => DwoButton(
        key: const ValueKey('customization-primary-add-skill'),
        label: context.tr('添加技能'),
        icon: FLucideIcons.plus,
        variant: DwoButtonVariant.glass,
        size: DwoButtonSize.small,
        onPressed: canAddSkill ? widget.onAddSkill : null,
      ),
      CustomizationTab.prompts => DwoButton(
        key: const ValueKey('customization-primary-save-prompts'),
        label: context.tr(savingPrompts ? '保存中…' : '保存'),
        icon: FLucideIcons.check,
        variant: promptsDirty
            ? DwoButtonVariant.primary
            : DwoButtonVariant.glass,
        size: DwoButtonSize.small,
        onPressed: canEditPrompts && promptsDirty && !savingPrompts
            ? savePrompts
            : null,
      ),
      CustomizationTab.hooks => DwoButton(
        key: const ValueKey('customization-primary-edit-hooks'),
        label: context.tr('编辑 hooks.json'),
        icon: FLucideIcons.squarePen,
        variant: DwoButtonVariant.glass,
        size: DwoButtonSize.small,
        onPressed: canOpenHooks ? () => hooksController.openInEditor() : null,
      ),
    };

    return DwoScrollPage(
      slivers: [
        dwoSliverBox(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      context.tr('定制'),
                      style: DwoText.pageTitleLarge.copyWith(
                        color: dwo.textPrimary,
                      ),
                    ),
                  ),
                  primaryAction,
                ],
              ),
              const SizedBox(height: DwoMetrics.pageHeadGap),
              SizedBox(
                height: DwoMetrics.toolsSearchHeight,
                child: Row(
                  spacing: 12,
                  children: [
                    Row(
                      spacing: DwoMetrics.taskTabGap,
                      children: [
                        _CustomizationTabChip(
                          key: const ValueKey('customization-tab-skills'),
                          label: 'Skills',
                          count: skillCount,
                          selected: _tab == CustomizationTab.skills,
                          onTap: () =>
                              setState(() => _tab = CustomizationTab.skills),
                        ),
                        _CustomizationTabChip(
                          key: const ValueKey('customization-tab-prompts'),
                          label: context.tr('提示词与规则'),
                          selected: _tab == CustomizationTab.prompts,
                          onTap: () =>
                              setState(() => _tab = CustomizationTab.prompts),
                        ),
                        _CustomizationTabChip(
                          key: const ValueKey('customization-tab-hooks'),
                          label: 'Hooks',
                          count: hookCount,
                          selected: _tab == CustomizationTab.hooks,
                          onTap: () {
                            setState(() => _tab = CustomizationTab.hooks);
                            unawaited(
                              hooksController.refresh(
                                sessionId: widget.activeSessionId,
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                    const Spacer(),
                    if (_tab == CustomizationTab.skills)
                      _SearchField(
                        onChanged: toolsController.setQuery,
                        query: query,
                      )
                    else if (_tab == CustomizationTab.prompts && promptsDirty)
                      DwoButton(
                        label: context.tr('撤销修改'),
                        variant: DwoButtonVariant.glass,
                        size: DwoButtonSize.small,
                        onPressed: savingPrompts ? null : resetPrompts,
                      )
                    else if (_tab == CustomizationTab.hooks)
                      Tooltip(
                        message: context.tr('刷新'),
                        child: DwoIconButton.small(
                          icon: FLucideIcons.refreshCw,
                          color: dwo.textSecondary,
                          onPressed: hooksLoading
                              ? null
                              : () => hooksController.refresh(
                                  sessionId: widget.activeSessionId,
                                ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: DwoMetrics.taskBlockGap),
            ],
          ),
        ),
        switch (_tab) {
          CustomizationTab.skills => const CustomizationSkillsTab(),
          CustomizationTab.prompts => dwoSliverBox(
            promptEditor(enabled: canEditPrompts),
          ),
          CustomizationTab.hooks => const CustomizationHooksTab(asSliver: true),
        },
      ],
    );
  }
}

class _CustomizationTabChip extends StatefulWidget {
  const _CustomizationTabChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.count,
  });

  final String label;
  final int? count;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_CustomizationTabChip> createState() => _CustomizationTabChipState();
}

class _CustomizationTabChipState extends State<_CustomizationTabChip> {
  bool _hovered = false;

  double _measureWidth(BuildContext context, String text, TextStyle style) {
    final resolved = DefaultTextStyle.of(context).style.merge(style);
    final painter = TextPainter(
      text: TextSpan(text: text, style: resolved),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final selected = widget.selected;
    final baseStyle = DwoText.filterLabel;
    final strut = StrutStyle.fromTextStyle(baseStyle, forceStrutHeight: true);
    final regularStyle = baseStyle.copyWith(fontWeight: FontWeight.w500);
    final boldStyle = baseStyle.copyWith(fontWeight: FontWeight.w600);
    final visibleStyle = baseStyle.copyWith(
      color: selected ? dwo.textPrimary : dwo.textSecondary,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
    );
    final regularWidth = _measureWidth(context, widget.label, regularStyle);
    final boldWidth = _measureWidth(context, widget.label, boldStyle);
    final minLabelWidth = regularWidth > boldWidth ? regularWidth : boldWidth;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          height: DwoMetrics.taskTabHeight,
          padding: DwoMetrics.taskTabPadding,
          decoration: BoxDecoration(
            color: selected ? dwo.selected : (_hovered ? dwo.rowFill : null),
            borderRadius: BorderRadius.circular(DwoMetrics.taskTabRadius),
            // 未选中也保留同宽透明描边，避免切换页签时因 2px 边框有无导致左右跳动。
            border: Border.all(
              color: selected ? dwo.border : const Color(0x00000000),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: DwoMetrics.taskTabGap,
            children: [
              // 始终按 w600 预留文字宽度，避免中/英文在 w500 ↔ w600 间切换抖动。
              ConstrainedBox(
                constraints: BoxConstraints(minWidth: minLabelWidth),
                child: Center(
                  child: Text(
                    widget.label,
                    style: visibleStyle,
                    strutStyle: strut,
                  ),
                ),
              ),
              if (widget.count != null)
                Text(
                  '${widget.count}',
                  style: baseStyle.copyWith(color: dwo.textSecondary),
                  strutStyle: strut,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SearchField extends StatefulWidget {
  const _SearchField({required this.onChanged, required this.query});

  final ValueChanged<String> onChanged;
  final String query;

  @override
  State<_SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<_SearchField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.query,
  );

  @override
  void didUpdateWidget(covariant _SearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.query != _controller.text) {
      _controller.value = TextEditingValue(
        text: widget.query,
        selection: TextSelection.collapsed(offset: widget.query.length),
      );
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
    final style = DwoText.toolsSearchHint.copyWith(color: dwo.textPrimary);

    return Container(
      width: DwoMetrics.toolsSearchWidth,
      height: DwoMetrics.toolsSearchHeight,
      padding: DwoMetrics.toolsSearchPadding,
      decoration: BoxDecoration(
        color: dwo.glassFill,
        borderRadius: BorderRadius.circular(DwoMetrics.toolsSearchRadius),
        border: Border.all(color: dwo.borderSoft),
      ),
      child: Row(
        spacing: DwoMetrics.toolsSearchGap,
        children: [
          Icon(
            FLucideIcons.search,
            size: DwoMetrics.toolsSearchIcon,
            color: dwo.textSecondary,
          ),
          Expanded(
            child: TextField(
              contextMenuBuilder: dwoEditableContextMenu,
              controller: _controller,
              onChanged: widget.onChanged,
              cursorColor: dwo.accent,
              cursorWidth: 1.4,
              style: style,
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: EdgeInsets.zero,
                hintText: context.tr('搜索技能'),
                hintStyle: style.copyWith(color: dwo.textSecondary),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
