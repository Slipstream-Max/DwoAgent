import 'package:flutter/material.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/split_layout.dart';

/// 悬浮在分屏按钮上时弹出的布局缩略图。
class SplitLayoutPreview extends StatelessWidget {
  const SplitLayoutPreview({
    super.key,
    required this.group,
    required this.titles,
    this.activeTabId,
  });

  final ShellSplitGroup group;
  final Map<String, String> titles;

  /// 当前聚焦的窗格；预览里给它一档紫色底。null 时退回锚点 Tab。
  final String? activeTabId;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final active = activeTabId != null && group.contains(activeTabId!)
        ? activeTabId
        : group.anchorTabId;
    return Container(
      width: DwoMetrics.shellSplitPreviewWidth,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: dwo.menu,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: dwo.menuBorder),
        boxShadow: [
          BoxShadow(
            color: dwo.scrim.withValues(alpha: 0.22),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            spacing: 7,
            children: [
              Icon(
                FLucideIcons.splitSquareHorizontal,
                size: 14,
                color: dwo.splitAccent,
              ),
              Expanded(
                child: Text(
                  context.tr('分屏布局'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.sectionTitle.copyWith(
                    color: dwo.textPrimary,
                    fontSize: 12,
                  ),
                ),
              ),
              Text(
                DwoL10n.of(context).sessionCount(group.paneCount),
                style: DwoText.bodySmall.copyWith(
                  color: dwo.textSecondary,
                  fontSize: 10.5,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 98,
            child: LayoutBuilder(
              builder: (context, constraints) => Stack(
                children: [
                  for (final placement in splitPlacementsFor(group))
                    Positioned(
                      key: ValueKey('preview:${placement.tabId}'),
                      left: placement.rect.left * constraints.maxWidth + 2,
                      top: placement.rect.top * constraints.maxHeight + 2,
                      width: placement.rect.width * constraints.maxWidth - 4,
                      height: placement.rect.height * constraints.maxHeight - 4,
                      child: _MiniPane(
                        title: titles[placement.tabId] ?? context.tr('会话'),
                        active: placement.tabId == active,
                        locked: group.locked,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniPane extends StatelessWidget {
  const _MiniPane({
    required this.title,
    required this.active,
    required this.locked,
  });

  final String title;
  final bool active;
  final bool locked;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final color = locked ? dwo.border : dwo.splitAccent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      alignment: Alignment.centerLeft,
      decoration: BoxDecoration(
        color: active && !locked
            ? dwo.splitAccent.withValues(alpha: 0.16)
            : dwo.surface,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: active && !locked
              ? color
              : color.withValues(alpha: locked ? 1 : 0.55),
          width: active && !locked ? 1.4 : 1,
        ),
      ),
      child: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: DwoText.bodySmall.copyWith(
          color: active && !locked ? dwo.splitAccent : dwo.textSecondary,
          fontSize: 9.5,
          fontWeight: active && !locked ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
    );
  }
}

/// 把一张 Tab 拖起来时的胶囊影子。
///
/// 标签条本身不换形状 —— 只有浮在鼠标下面的拖拽反馈是胶囊。
class SplitTabDragFeedback extends StatelessWidget {
  const SplitTabDragFeedback({
    super.key,
    required this.title,
    required this.width,
    this.leading,
  });

  final String title;
  final double width;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Material(
      type: MaterialType.transparency,
      child: Container(
        width: width,
        height: 34,
        padding: const EdgeInsets.symmetric(horizontal: 13),
        decoration: BoxDecoration(
          color: dwo.surface,
          borderRadius: BorderRadius.circular(17),
          border: Border.all(color: dwo.splitAccent, width: 1.4),
          boxShadow: DwoMetrics.shellPopupShadow,
        ),
        child: Row(
          spacing: 8,
          children: [
            leading ??
                Icon(
                  FLucideIcons.splitSquareHorizontal,
                  size: DwoMetrics.shellTabIcon,
                  color: dwo.splitAccent,
                ),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DwoText.shellTab.copyWith(color: dwo.textPrimary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 拖拽 Tab 到工作区时铺在上面的吸附预览。
///
/// [group] 是「松手之后会变成的样子」：新窗格已经在正确的位置上，
/// [highlightedTabId] 那一格用实紫高亮，其余格子只描淡紫边。
class SplitDropOverlay extends StatelessWidget {
  const SplitDropOverlay({
    super.key,
    required this.group,
    required this.highlightedTabId,
    required this.titles,
  });

  final ShellSplitGroup group;
  final String highlightedTabId;
  final Map<String, String> titles;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return IgnorePointer(
      child: ColoredBox(
        color: dwo.scrim.withValues(alpha: 0.12),
        child: LayoutBuilder(
          builder: (context, constraints) => Stack(
            children: [
              for (final placement in splitPlacementsFor(group))
                Positioned(
                  key: ValueKey('drop:${placement.tabId}'),
                  left: placement.rect.left * constraints.maxWidth + 5,
                  top: placement.rect.top * constraints.maxHeight + 5,
                  width: placement.rect.width * constraints.maxWidth - 10,
                  height: placement.rect.height * constraints.maxHeight - 10,
                  child: _DropPane(
                    title: titles[placement.tabId] ?? context.tr('会话'),
                    highlighted: placement.tabId == highlightedTabId,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DropPane extends StatelessWidget {
  const _DropPane({required this.title, required this.highlighted});

  final String title;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 110),
      curve: Curves.easeOutCubic,
      decoration: BoxDecoration(
        color: highlighted
            ? dwo.splitAccent.withValues(alpha: 0.22)
            : dwo.surface.withValues(alpha: 0.46),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: highlighted
              ? dwo.splitAccent
              : dwo.splitAccent.withValues(alpha: 0.45),
          width: highlighted ? 2 : 1,
        ),
      ),
      padding: const EdgeInsets.all(10),
      child: Align(
        alignment: Alignment.topLeft,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: highlighted
                ? dwo.splitAccent
                : dwo.surface.withValues(alpha: 0.82),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DwoText.bodySmall.copyWith(
              color: highlighted ? dwo.onAccent : dwo.textSecondary,
              fontSize: 10.5,
              fontWeight: highlighted ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }
}
