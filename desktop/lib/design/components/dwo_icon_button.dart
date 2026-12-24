import 'package:flutter/widgets.dart';

import '../dwo_theme.dart';
import '../tokens/dwo_metrics.dart';

/// 圆角小图标按钮。
///
/// 三种设计稿形态：
/// - [DwoIconButtonVariant.glass]：32×32 / 圆角 8，`#ffffffb3` / `#0b1220b3` 底，
///   用于登录页与连接设置页的主题切换、设置、关闭。
/// - [DwoIconButtonVariant.plain]：透明底，hover 才显形，用于列表行的「⋯」。
/// - [DwoIconButtonVariant.ghost]：无底无 hover，用于对话框标题右侧的小关闭。
enum DwoIconButtonVariant { glass, plain, ghost }

class DwoIconButton extends StatefulWidget {
  const DwoIconButton({
    super.key,
    required this.icon,
    this.onPressed,
    this.variant = DwoIconButtonVariant.glass,
    this.size = DwoMetrics.chromeButtonSize,
    this.iconSize = DwoMetrics.chromeButtonIcon,
    this.radius = DwoMetrics.chromeButtonRadius,
    this.color,
    this.semanticLabel,
  });

  /// 对话框标题右侧的 26×26 小关闭按钮。
  const DwoIconButton.small({
    super.key,
    required this.icon,
    this.onPressed,
    this.color,
    this.semanticLabel,
  }) : variant = DwoIconButtonVariant.ghost,
       size = DwoMetrics.dialogCloseButtonSize,
       iconSize = DwoMetrics.dialogCloseIcon,
       radius = DwoMetrics.dialogCloseButtonRadius;

  final IconData icon;
  final VoidCallback? onPressed;
  final DwoIconButtonVariant variant;
  final double size;
  final double iconSize;
  final double radius;

  /// 覆盖图标颜色；默认按 [variant] 取。
  final Color? color;
  final String? semanticLabel;

  @override
  State<DwoIconButton> createState() => _DwoIconButtonState();
}

class _DwoIconButtonState extends State<DwoIconButton> {
  bool _hovered = false;
  bool _focused = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final enabled = widget.onPressed != null;
    final glass = widget.variant == DwoIconButtonVariant.glass;
    final hoverable = widget.variant != DwoIconButtonVariant.ghost;

    final background = switch (widget.variant) {
      DwoIconButtonVariant.glass => dwo.chromeButtonFill,
      DwoIconButtonVariant.plain || DwoIconButtonVariant.ghost =>
        (_hovered || _pressed) && hoverable && enabled
            ? dwo.hover
            : const Color(0x00000000),
    };

    final iconColor =
        widget.color ??
        switch (widget.variant) {
          DwoIconButtonVariant.glass =>
            dwo.brightness == Brightness.dark
                ? const Color(0xFFFFFFFF)
                : const Color(0xFF000000),
          DwoIconButtonVariant.plain ||
          DwoIconButtonVariant.ghost => dwo.textSecondary,
        };

    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.semanticLabel,
      child: FocusableActionDetector(
        enabled: enabled,
        mouseCursor: enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onShowHoverHighlight: (value) => setState(() => _hovered = value),
        onShowFocusHighlight: (value) => setState(() => _focused = value),
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onPressed?.call();
              return null;
            },
          ),
        },
        child: GestureDetector(
          // 命中区 = 整个按钮方块：默认的 deferToChild 只命中字形本身，
          // 鼠标差几个像素就是“点了没反应”（复制键那种最气人的事）。
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 90),
            opacity: enabled ? (_pressed ? 0.72 : 1) : 0.45,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 90),
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(
                color: background,
                borderRadius: BorderRadius.circular(widget.radius),
                border: _focused
                    ? Border.all(color: dwo.accent, width: 1.5)
                    : glass
                    ? Border.all(color: dwo.chromeButtonBorder)
                    : null,
              ),
              child: Center(
                child: Icon(
                  widget.icon,
                  size: widget.iconSize,
                  color: iconColor,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 设计稿里手绘的三个 3×3 圆点（`⋯`），不是图标字体。
class DwoMoreButton extends StatefulWidget {
  const DwoMoreButton({
    super.key,
    this.onPressed,
    this.size = const Size(22, 18),
    this.radius = DwoMetrics.tileMoreButtonRadius,
    this.subtle = false,
    this.semanticLabel,
  });

  final VoidCallback? onPressed;
  final Size size;
  final double radius;

  /// 卡片默认态只淡显三点（设计稿 `opacity .65`），hover 才给底。
  final bool subtle;
  final String? semanticLabel;

  @override
  State<DwoMoreButton> createState() => _DwoMoreButtonState();
}

class _DwoMoreButtonState extends State<DwoMoreButton> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final enabled = widget.onPressed != null;
    final dotColor = dwo.textPrimary;

    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.semanticLabel,
      child: FocusableActionDetector(
        enabled: enabled,
        mouseCursor: enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onShowHoverHighlight: (value) => setState(() => _hovered = value),
        onShowFocusHighlight: (value) => setState(() => _focused = value),
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onPressed?.call();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 90),
            opacity: !enabled
                ? 0.45
                : widget.subtle && !_hovered && !_focused
                ? 0.65
                : 1,
            child: Container(
              width: widget.size.width,
              height: widget.size.height,
              decoration: BoxDecoration(
                color: _hovered || _focused
                    ? dwo.rowFill
                    : const Color(0x00000000),
                borderRadius: BorderRadius.circular(widget.radius),
                border: _focused
                    ? Border.all(color: dwo.accent, width: 1.5)
                    : null,
              ),
              child: Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 2,
                  children: [
                    for (var i = 0; i < 3; i++)
                      Container(
                        width: 3,
                        height: 3,
                        decoration: BoxDecoration(
                          color: dotColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
