import 'package:flutter/widgets.dart';

import '../dwo_theme.dart';
import '../tokens/dwo_metrics.dart';
import '../tokens/dwo_typography.dart';

/// 按钮外观。
enum DwoButtonVariant {
  /// 主色实心（“添加”“保存”）。
  primary,

  /// 弱底（“取消”“测试连接”）。
  secondary,

  /// 弱底 + 危险色文字/图标（“删除”）。
  danger,

  /// 玻璃底（`$glass-track` + `$text`）：工具页那几颗（`添加技能` / `编辑`）。
  /// 和 [secondary] 只差底色那一档（`rowFill` → `glassTrack`）。
  glass,

  /// 透明底带细边线。
  outline,

  /// 透明底，无边线。
  ghost,
}

enum DwoButtonTone { success, danger }

/// 按钮尺寸：对话框底部用 regular（高 36 / 圆角 9），
/// 面板头部的“添加连接”用 compact（高 30 / 圆角 8），
/// 页里小节头那几颗（“添加技能”/“编辑”）用 small（高 32 / 圆角 8 / 文字 14）。
enum DwoButtonSize { small, compact, regular }

/// 设计稿里的 `Btn xxx`。
class DwoButton extends StatefulWidget {
  const DwoButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.variant = DwoButtonVariant.secondary,
    this.size = DwoButtonSize.regular,
    this.tone,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final DwoButtonVariant variant;
  final DwoButtonSize size;
  final DwoButtonTone? tone;

  @override
  State<DwoButton> createState() => _DwoButtonState();
}

class _DwoButtonState extends State<DwoButton> {
  bool _hovered = false;
  bool _focused = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final small = widget.size == DwoButtonSize.small;
    final (height, radius, horizontal) = switch (widget.size) {
      DwoButtonSize.small => (
        DwoMetrics.buttonSmallHeight,
        DwoMetrics.buttonSmallRadius,
        DwoMetrics.buttonSmallPadding,
      ),
      DwoButtonSize.compact => (
        DwoMetrics.buttonCompactHeight,
        DwoMetrics.buttonCompactRadius,
        DwoMetrics.buttonCompactPadding,
      ),
      DwoButtonSize.regular => (
        DwoMetrics.buttonHeight,
        DwoMetrics.buttonRadius,
        DwoMetrics.buttonPadding,
      ),
    };
    final enabled = widget.onPressed != null;

    final tint = switch (widget.tone) {
      DwoButtonTone.success => dwo.statusOk,
      DwoButtonTone.danger => dwo.dangerAction,
      null => null,
    };
    final (background, foreground) = switch (widget.variant) {
      DwoButtonVariant.primary => (tint ?? dwo.accent, dwo.onAccent),
      DwoButtonVariant.secondary => (dwo.rowFill, tint ?? dwo.textPrimary),
      DwoButtonVariant.outline || DwoButtonVariant.ghost => (
        const Color(0x00000000),
        tint ?? dwo.textPrimary,
      ),
      DwoButtonVariant.danger => (dwo.rowFill, dwo.dangerAction),
      DwoButtonVariant.glass => (dwo.glassTrack, dwo.textPrimary),
    };

    // 图标在主/次按钮上都比文字更弱一档（设计稿里 zap 用 $text-2）。
    // 玻璃底那颗相反：稿子里它的图标和文字同色（`$text`）。
    final iconColor = switch (widget.variant) {
      DwoButtonVariant.primary => dwo.onAccent,
      DwoButtonVariant.secondary => tint ?? dwo.textSecondary,
      DwoButtonVariant.outline || DwoButtonVariant.ghost => foreground,
      DwoButtonVariant.danger => dwo.dangerAction,
      DwoButtonVariant.glass => dwo.textPrimary,
    };

    return Semantics(
      button: true,
      enabled: enabled,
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
          onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 90),
            opacity: enabled
                ? (_pressed
                      ? 0.76
                      : _hovered
                      ? 0.88
                      : 1)
                : 0.5,
            child: Container(
              constraints: BoxConstraints(minHeight: height),
              padding: EdgeInsets.symmetric(
                horizontal: horizontal,
                vertical: 4,
              ),
              decoration: BoxDecoration(
                color: background,
                borderRadius: BorderRadius.circular(radius),
                border: _focused
                    ? Border.all(color: dwo.accent, width: 1.5)
                    : widget.variant == DwoButtonVariant.outline
                    ? Border.all(
                        color: tint ?? dwo.border,
                        width: DwoMetrics.hairlineOf(context),
                      )
                    : null,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: small
                    ? DwoMetrics.buttonSmallGap
                    : DwoMetrics.buttonIconGap,
                children: [
                  if (widget.icon case final icon?)
                    Icon(
                      icon,
                      size: small
                          ? DwoMetrics.buttonSmallIcon
                          : DwoMetrics.buttonIcon,
                      color: iconColor,
                    ),
                  Flexible(
                    child: Text(
                      widget.label,
                      textAlign: TextAlign.center,
                      style:
                          (small
                                  ? DwoText.buttonSmall
                                  : widget.variant == DwoButtonVariant.primary
                                  ? DwoText.buttonStrong
                                  : DwoText.button)
                              .copyWith(color: foreground),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
