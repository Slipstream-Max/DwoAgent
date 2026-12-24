import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../dwo_theme.dart';
import '../tokens/dwo_metrics.dart';
import 'dwo_icon_button.dart';
import 'dwo_popup.dart';
import 'dwo_selection_menu.dart';

/// 壳层对话框的卡片本体（稿子 `Popup · New Project` / `Popup · New Section`）。
///
/// 底 / 描边 / 阴影直接沿用浮层那套（`DwoPopupPanel`）：`$menu` 底、
/// `$menu-border` 内描边、阴影 `#0000001F`；只有圆角比浮层大（16 对 12）。
/// 宽度、padding、子项间距两张对话框各给各的 —— 稿子里这两版就不一样。
class ShellDialogPanel extends StatelessWidget {
  const ShellDialogPanel({
    super.key,
    required this.width,
    required this.padding,
    required this.gap,
    required this.children,
  });

  final double width;
  final EdgeInsetsGeometry padding;
  final double gap;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => DwoPopupPanel(
    width: math.max(
      240.0,
      math.min(width, MediaQuery.sizeOf(context).width - 32),
    ),
    radius: DwoMetrics.shellDialogRadius,
    child: Padding(
      padding: padding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: gap,
        children: children,
      ),
    ),
  );
}

/// 标题行：标题 + 右侧「关闭」。高度与关闭按钮尺寸两张对话框各给各的
/// （新建项目 26 / 22×22，新建分区 24 / 裸图标 18）。
class ShellDialogHead extends StatelessWidget {
  const ShellDialogHead({
    super.key,
    required this.title,
    required this.titleStyle,
    required this.height,
    required this.closeSize,
    required this.closeIcon,
    required this.closeRadius,
    required this.onClose,
  });

  final String title;
  final TextStyle titleStyle;
  final double height;
  final double closeSize;
  final double closeIcon;
  final double closeRadius;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: titleStyle.copyWith(color: context.dwo.textPrimary),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        DwoIconButton(
          icon: FLucideIcons.x,
          variant: DwoIconButtonVariant.ghost,
          size: closeSize,
          iconSize: closeIcon,
          radius: closeRadius,
          onPressed: onClose,
        ),
      ],
    ),
  );
}

/// 字段：`Label`（`$text-2`）+ 输入框，间距由调用方给。
class ShellDialogField extends StatelessWidget {
  const ShellDialogField({
    super.key,
    required this.label,
    required this.labelStyle,
    required this.gap,
    required this.child,
  });

  final String label;
  final TextStyle labelStyle;
  final double gap;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: gap,
    children: [
      Text(label, style: labelStyle.copyWith(color: context.dwo.textSecondary)),
      child,
    ],
  );
}

/// 对话框里的输入框：高 38、`$glass-track` 底、`$border-soft` 描边、
/// 内边距 `[0,12]`；圆角按对话框给（9 / 10）。
///
/// [trailing] 非空时是一根「正文 + 竖线 + 动作」的 bar（新建项目「位置」栏的
/// 浏览）；空着还是老样子，别的对话框不受影响。
class ShellDialogInput extends StatelessWidget {
  const ShellDialogInput({
    super.key,
    required this.controller,
    required this.hint,
    required this.textStyle,
    required this.radius,
    this.autofocus = true,
    this.obscureText = false,
    this.trailing,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String hint;
  final TextStyle textStyle;
  final double radius;
  final bool autofocus;
  final bool obscureText;

  /// 尾部动作（嵌在 bar 右端、和正文之间隔一条竖线）：新建项目「位置」栏那颗
  /// 浏览，传 [ShellDialogInputAction]。
  final Widget? trailing;

  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    final field = TextField(
      contextMenuBuilder: dwoEditableContextMenu,
      controller: controller,
      autofocus: autofocus,
      obscureText: obscureText,
      autocorrect: !obscureText,
      enableSuggestions: !obscureText,
      cursorColor: dwo.accent,
      style: textStyle.copyWith(color: dwo.textPrimary),
      decoration: InputDecoration(
        isDense: true,
        border: InputBorder.none,
        contentPadding: EdgeInsets.zero,
        hintText: hint,
        hintStyle: textStyle.copyWith(color: dwo.textSecondary),
      ),
      // 敲回车等于按主按钮。
      onSubmitted: onSubmitted,
    );

    final decoration = BoxDecoration(
      color: dwo.glassTrack,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: dwo.borderSoft),
    );

    final trailing = this.trailing;
    // 没挂尾部动作：还是老样子 —— 一根 bar 只装输入框（别的对话框走这条）。
    if (trailing == null) {
      return Container(
        height: DwoMetrics.shellDialogInputHeight,
        padding: DwoMetrics.shellDialogInputPadding,
        alignment: Alignment.centerLeft,
        decoration: decoration,
        child: field,
      );
    }

    // 挂了动作（新建项目「位置」栏的浏览）：正文 + 1px 竖线 + 动作三段一根 bar；
    // 裁进圆角 —— 动作 hover 的底色才不会把 bar 的圆角吃掉。
    return Container(
      height: DwoMetrics.shellDialogInputHeight,
      decoration: decoration,
      clipBehavior: Clip.antiAlias,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Container(
              padding: DwoMetrics.shellDialogInputPadding,
              alignment: Alignment.centerLeft,
              child: field,
            ),
          ),
          SizedBox(width: 1, child: ColoredBox(color: dwo.divider)),
          trailing,
        ],
      ),
    );
  }
}

/// 输入框尾部动作（新建项目「位置」栏那颗浏览）：由 [ShellDialogInput] 的
/// `trailing` 摆进 bar 右端，和正文之间隔着一条 1px 竖线 —— 不是另起一颗按钮。
///
/// 与所在 bar 同高（外层 Row 拉满）、38 宽；hover 时这块亮一格（底 `$hover`、
/// 图标从 `$text-2` 提到 `$text`），右侧角跟着 bar 的圆角走（父级裁的）。
class ShellDialogInputAction extends StatefulWidget {
  const ShellDialogInputAction({
    super.key,
    required this.icon,
    this.width = DwoMetrics.shellDialogInputActionWidth,
    this.iconSize = DwoMetrics.shellDialogInputActionIcon,
    this.onPressed,
  });

  final IconData icon;
  final double width;
  final double iconSize;
  final VoidCallback? onPressed;

  @override
  State<ShellDialogInputAction> createState() => _ShellDialogInputActionState();
}

class _ShellDialogInputActionState extends State<ShellDialogInputAction> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 90),
          width: widget.width,
          color: _hovered ? dwo.hover : const Color(0x00000000),
          child: Center(
            child: Icon(
              widget.icon,
              size: widget.iconSize,
              color: _hovered ? dwo.textPrimary : dwo.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// 页脚按钮：高 36、内边距 `[0,16]`，圆角按对话框给。
///
/// 主按钮是 `$accent` 底 + `$menu` 字色（稿子里主按钮的文字色就是 `$menu`，不是白色）；
/// 次按钮是 `$glass-track` 底 + `$text` 字色。
class ShellDialogButton extends StatefulWidget {
  const ShellDialogButton({
    super.key,
    required this.label,
    required this.style,
    required this.radius,
    this.primary = false,
    this.danger = false,
    this.icon,
    this.iconSize = 14,
    this.padding = DwoMetrics.shellDialogButtonPadding,
    this.onPressed,
  });

  final String label;
  final TextStyle style;
  final double radius;
  final bool primary;

  /// 危险按钮（`删除分区`）：`dangerAction` 8% 的底 + `dangerAction` 的字与图标。
  final bool danger;

  /// 文字前面那颗图标（只有「删除分区」有）。
  final IconData? icon;

  final double iconSize;

  final EdgeInsetsGeometry padding;

  final VoidCallback? onPressed;

  @override
  State<ShellDialogButton> createState() => _ShellDialogButtonState();
}

class _ShellDialogButtonState extends State<ShellDialogButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final background = switch ((widget.primary, widget.danger)) {
      (true, _) => dwo.accent,
      (_, true) => dwo.dangerAction.withValues(alpha: 0.08),
      _ => dwo.glassTrack,
    };
    final foreground = switch ((widget.primary, widget.danger)) {
      (true, _) => dwo.menu,
      (_, true) => dwo.dangerAction,
      _ => dwo.textPrimary,
    };
    final enabled = widget.onPressed != null;

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onPressed,
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 90),
          // 没挂动作（「添加技能」一条都没摆上时那颗「添加」）淡一半 ——
          // 和 `DwoButton` 的禁用态同一档，看得出手感上是「按不动」。
          opacity: enabled ? (_hovered ? 0.88 : 1) : 0.5,
          child: Container(
            height: DwoMetrics.shellDialogFooterHeight,
            padding: widget.padding,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(widget.radius),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: DwoMetrics.shellDialogFooterGap,
              children: [
                if (widget.icon case final icon?)
                  Icon(icon, size: widget.iconSize, color: foreground),
                Text(
                  widget.label,
                  style: widget.style.copyWith(color: foreground),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 一颗色板（稿子 `Popup · New Section` 的 `Swatch N`）：34×34、圆角 9、
/// `$glass-track` 底，中间 14×14 的色点；选中的那颗描一圈 `$accent`。
class ShellDialogSwatch extends StatefulWidget {
  const ShellDialogSwatch({
    super.key,
    required this.color,
    required this.selected,
    required this.onPressed,
  });

  final Color color;
  final bool selected;
  final VoidCallback onPressed;

  @override
  State<ShellDialogSwatch> createState() => _ShellDialogSwatchState();
}

class _ShellDialogSwatchState extends State<ShellDialogSwatch> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onPressed,
        child: Container(
          width: DwoMetrics.shellNewSectionSwatch,
          height: DwoMetrics.shellNewSectionSwatch,
          decoration: BoxDecoration(
            color: _hovered ? dwo.glassFill : dwo.glassTrack,
            borderRadius: BorderRadius.circular(
              DwoMetrics.shellNewSectionSwatchRadius,
            ),
            border: widget.selected
                ? Border.all(color: dwo.accent)
                : Border.all(color: const Color(0x00000000)),
          ),
          child: Center(
            child: Container(
              width: DwoMetrics.shellNewSectionSwatchDot,
              height: DwoMetrics.shellNewSectionSwatchDot,
              decoration: BoxDecoration(
                color: widget.color,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
