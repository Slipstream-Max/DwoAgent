part of '../chat_session_capsule.dart';

/// 胶囊浮层里前置控件的图标尺寸：和所有弹层的菜单项共用同一个 token。
const double _capsulePopupItemIcon = DwoMetrics.shellPopupItemIcon;

/// 胶囊浮层里的菜单项：和所有弹层共用同一套规格与交互。
DwoPopupItem _capsulePopupItem({
  required String title,
  IconData? leading,
  Widget? leadingWidget,
  IconData? trailing,
  Widget? trailingWidget,
  VoidCallback? onPressed,
  bool enabled = true,
  Color? foreground,
  Color? leadingColor,
}) {
  return DwoPopupItem(
    title: title,
    leading: leading,
    leadingWidget: leadingWidget,
    trailing: trailing,
    trailingWidget: trailingWidget,
    onPressed: onPressed,
    enabled: enabled,
    foreground: foreground,
    leadingColor: leadingColor,
    hoverShadow: true,
  );
}

Widget _capsuleStatusDot(Color color) => Container(
  width: DwoMetrics.shellUnreadDot,
  height: DwoMetrics.shellUnreadDot,
  decoration: BoxDecoration(color: color, shape: BoxShape.circle),
);

class _OverviewPlanRow extends StatelessWidget {
  const _OverviewPlanRow({required this.content, required this.status});

  final String content;
  final String status;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final isDone = status == 'completed';
    final isRunning = status == 'in_progress';
    final icon = isRunning
        ? DwoStepSpinner(size: _capsulePopupItemIcon, color: dwo.accent)
        : Icon(
            switch (status) {
              'completed' => FLucideIcons.circleCheck,
              'cancelled' => FLucideIcons.circleX,
              _ => FLucideIcons.circle,
            },
            size: _capsulePopupItemIcon,
            color: isDone ? dwo.textSecondary : dwo.textDisabled,
          );

    return Padding(
      padding: EdgeInsets.only(
        left: DwoMetrics.shellPopupItemPadding.left,
        right: DwoMetrics.shellPopupItemPadding.right,
        top: 4,
        bottom: 4,
      ),
      child: Row(
        spacing: DwoMetrics.shellPopupItemGap,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 2), child: icon),
          Expanded(
            child: Text(
              content,
              style: DwoText.shellMenuItem.copyWith(
                color: isRunning ? dwo.accent : dwo.textSecondary,
                decoration: TextDecoration.none,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CapsuleIconButton extends StatefulWidget {
  const _CapsuleIconButton({
    super.key,
    required this.tooltip,
    required this.active,
    required this.onTap,
    required this.child,
  });

  final String tooltip;
  final bool active;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_CapsuleIconButton> createState() => _CapsuleIconButtonState();
}

class _CapsuleIconButtonState extends State<_CapsuleIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            width: DwoMetrics.shellChatCapsuleButton,
            height: DwoMetrics.shellChatCapsuleButton,
            decoration: BoxDecoration(
              color: widget.active || _hovered ? dwo.menuHover : null,
              shape: BoxShape.circle,
            ),
            child: Center(child: widget.child),
          ),
        ),
      ),
    );
  }
}

class _PopoverMiniAction extends StatefulWidget {
  const _PopoverMiniAction({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_PopoverMiniAction> createState() => _PopoverMiniActionState();
}

class _PopoverMiniActionState extends State<_PopoverMiniAction> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              color: _hovered ? dwo.rowFill : null,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Center(
              child: Icon(
                widget.icon,
                size: 13,
                color: _hovered ? dwo.textPrimary : dwo.textSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _OverviewSection extends StatelessWidget {
  const _OverviewSection({
    required this.title,
    required this.icon,
    required this.count,
    this.countLabel,
    this.progress,
    required this.expanded,
    required this.onToggle,
    required this.children,
  });

  final String title;
  final IconData icon;
  final int count;
  final String? countLabel;
  final double? progress;
  final bool expanded;
  final VoidCallback onToggle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final badge = _CapsuleCountBadge(label: countLabel ?? '$count');
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 0,
      children: [
        _capsulePopupItem(
          leading: icon,
          title: title,
          foreground: dwo.textSecondary,
          leadingColor: dwo.textSecondary,
          trailingWidget: progress == null
              ? badge
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: DwoMetrics.shellPopupItemGap,
                  children: [
                    SizedBox(
                      width: 72,
                      height: 4,
                      child: LinearProgressIndicator(
                        value: progress!.clamp(0.0, 1.0),
                        borderRadius: BorderRadius.circular(2),
                        backgroundColor: dwo.divider,
                        color: dwo.accent,
                        trackGap: 0,
                        stopIndicatorRadius: 0,
                      ),
                    ),
                    badge,
                  ],
                ),
          onPressed: onToggle,
        ),
        if (expanded && children.isNotEmpty) ...children,
      ],
    );
  }
}

/// 浮层行尾的计数胶囊：所有行共用这一颗，「本轮修改」空状态的 0 也走它 ——
/// 一行裸文字、一行胶囊的话，右缘和字形位置都对不齐。
class _CapsuleCountBadge extends StatelessWidget {
  const _CapsuleCountBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: dwo.rowFill,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: DwoText.shellMenuMeta.copyWith(color: dwo.textSecondary),
      ),
    );
  }
}
