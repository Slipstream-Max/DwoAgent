import 'package:flutter/material.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_scroll_page.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_typography.dart';

/// 定制页的可折叠分组容器：样式对齐「规划任务」的 `TaskProjectGroup`
/// （标题、计数、可选操作行在卡片外，点击标题行展开/收起，内容置于 `DwoGlassCard` 中）。
class CustomizationGroup extends StatefulWidget {
  const CustomizationGroup({
    super.key,
    required this.title,
    this.child,
    this.rows,
    this.asSliver = false,
    this.subtitle,
    this.count,
    this.tooltip,
    this.trailing,
    this.initiallyExpanded = true,
  }) : assert((child == null) != (rows == null));

  final String title;
  final String? subtitle;
  final int? count;
  final String? tooltip;
  final Widget? trailing;
  final Widget? child;
  final DwoSliverCard? rows;
  final bool asSliver;
  final bool initiallyExpanded;

  @override
  State<CustomizationGroup> createState() => _CustomizationGroupState();
}

class _CustomizationGroupState extends State<CustomizationGroup> {
  late bool _expanded = widget.initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    Widget titleWidget = Text(
      widget.title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: DwoText.taskMeta.copyWith(
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        color: dwo.textSecondary,
      ),
    );
    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      titleWidget = Tooltip(
        message: widget.tooltip!,
        waitDuration: const Duration(milliseconds: 350),
        child: titleWidget,
      );
    }

    final header = SizedBox(
      height: 28,
      child: Row(
        spacing: 7,
        children: [
          Expanded(
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _expanded = !_expanded),
                child: Row(
                  spacing: 7,
                  children: [
                    Icon(
                      _expanded
                          ? FLucideIcons.chevronDown
                          : FLucideIcons.chevronRight,
                      size: 12,
                      color: dwo.textSecondary,
                    ),
                    Flexible(child: titleWidget),
                    if (widget.subtitle != null && widget.subtitle!.isNotEmpty)
                      Flexible(
                        child: Text(
                          widget.subtitle!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.taskMeta.copyWith(
                            fontSize: 11.5,
                            color: dwo.textSecondary.withValues(alpha: 0.72),
                          ),
                        ),
                      ),
                    if (widget.count != null)
                      Text(
                        '${widget.count}',
                        style: DwoText.taskMeta.copyWith(
                          fontSize: 10.5,
                          color: dwo.textSecondary.withValues(alpha: 0.55),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (widget.trailing != null) widget.trailing!,
        ],
      ),
    );
    const gap = SizedBox(height: 7);
    Widget card() =>
        DwoGlassCard(padding: EdgeInsets.zero, child: widget.child!);
    if (widget.asSliver) {
      return SliverMainAxisGroup(
        slivers: [
          dwoSliverBox(header),
          if (_expanded) ...[
            const SliverToBoxAdapter(child: gap),
            widget.rows ?? dwoSliverBox(card()),
          ],
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header,
        if (_expanded) ...[gap, widget.rows?.buildBox(context) ?? card()],
      ],
    );
  }
}
