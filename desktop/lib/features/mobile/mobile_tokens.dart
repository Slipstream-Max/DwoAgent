import 'package:flutter/material.dart';

import '../../design/dwo_theme.dart';
import '../../design/tokens/dwo_typography.dart';
import '../../l10n/dwo_l10n.dart';

/// Same tight edge and elevation as a desktop selection.
class MobileCard extends StatelessWidget {
  const MobileCard({
    super.key,
    required this.child,
    this.padding,
    this.color,
    this.radius = 22,
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final Color? color;
  final double radius;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final isDark = context.isDark;
    final fill = color ?? (isDark ? dwo.chatCodeSurface : Colors.white);
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radius),
      side: BorderSide(color: dwo.borderSoft, width: isDark ? 1 : 0.8),
    );

    final inner = padding == null
        ? child
        : Padding(padding: padding!, child: child);

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: isDark
            ? null
            : [dwo.selectedShadow.copyWith(color: const Color(0x0C102036))],
      ),
      child: Material(
        color: fill,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: onTap == null ? inner : InkWell(onTap: onTap, child: inner),
      ),
    );
  }
}

/// Circular mobile top-bar icon button matching `_CircleIconBtn` in the spec:
/// - Default: pure white + `0.8px` `borderSoft` (light) / `dwo.glassFill` (dark)
/// - Accent: vivid `#3566EF` (`dwo.composerActionActive`) + white icon
/// - Ghost: no fill, no border — just the glyph inside the 34pt hit box
/// - Unread: either a numeric badge or a 7px dot in vivid `#3566EF`
class MobileCircleButton extends StatelessWidget {
  const MobileCircleButton({
    super.key,
    required this.icon,
    this.tooltip,
    this.onPressed,
    this.accent = false,
    this.size = 36,
    this.badge,
    this.ghost = false,
    this.unreadDot = false,
  });

  final IconData icon;
  final String? tooltip;
  final VoidCallback? onPressed;
  final bool accent;
  final double size;
  final int? badge;

  /// 裸图标：不画底色和描边，命中区仍是 [size] 见方。
  final bool ghost;

  /// 未读只留一颗点（不再用数字贴纸）。
  final bool unreadDot;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final isDark = context.isDark;
    final enabled = onPressed != null;
    final fill = ghost
        ? Colors.transparent
        : accent
        ? (enabled ? dwo.composerActionActive : dwo.rowFill)
        : (isDark ? dwo.glassFill : Colors.white);
    final fg = ghost
        ? (enabled ? dwo.textPrimary : dwo.textDisabled)
        : accent
        ? (enabled ? Colors.white : dwo.textDisabled)
        : (enabled ? dwo.textPrimary : dwo.textDisabled);

    final button = Material(
      color: fill,
      shape: CircleBorder(
        side: ghost || accent
            ? BorderSide.none
            : BorderSide(color: dwo.borderSoft, width: 0.8),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        child: SizedBox.square(
          dimension: size,
          // 幽灵按钮没有底色兜着，图标自己要大一号才撑得住这个命中框。
          child: Icon(icon, size: size * (ghost ? 0.56 : 0.48), color: fg),
        ),
      ),
    );

    final wrapped = tooltip == null
        ? button
        : Tooltip(message: tooltip!, child: button);

    if (unreadDot) {
      return Stack(
        clipBehavior: Clip.none,
        children: [
          wrapped,
          Positioned(
            right: 3,
            top: 3,
            child: IgnorePointer(
              child: Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: dwo.composerActionActive,
                  shape: BoxShape.circle,
                  border: Border.all(color: dwo.surface, width: 1.2),
                ),
              ),
            ),
          ),
        ],
      );
    }

    if (badge == null || badge! <= 0) return wrapped;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        wrapped,
        Positioned(
          right: -2,
          top: -2,
          child: IgnorePointer(
            child: Container(
              constraints: const BoxConstraints(minWidth: 16),
              height: 16,
              padding: const EdgeInsets.symmetric(horizontal: 4.5),
              decoration: BoxDecoration(
                color: dwo.composerActionActive,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: dwo.surface, width: 1.5),
              ),
              alignment: Alignment.center,
              child: Text(
                badge! > 99 ? '99+' : '$badge',
                style: const TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                  height: 1,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Primary vivid-blue full-width CTA (`#3566EF` + soft royal-blue glow shadow).
class MobilePrimaryButton extends StatelessWidget {
  const MobilePrimaryButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.height = 52,
    this.radius = 16,
    this.glow = true,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final double height;
  final double radius;
  final bool glow;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final enabled = onPressed != null;
    final bg = enabled ? dwo.composerActionActive : dwo.rowFill;
    final fg = enabled ? Colors.white : dwo.textDisabled;

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: enabled && glow
            ? const [
                BoxShadow(
                  color: Color(0x3D3566EF),
                  blurRadius: 16,
                  offset: Offset(0, 6),
                ),
              ]
            : null,
      ),
      child: Material(
        color: bg,
        borderRadius: BorderRadius.circular(radius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: SizedBox(
            height: height,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: 9,
                children: [
                  if (icon != null) Icon(icon, size: 19, color: fg),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.rowTitle.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: fg,
                      ),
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

/// Clean neutral secondary action button built strictly on Dwo surface/border tokens.
class MobileSecondaryButton extends StatelessWidget {
  const MobileSecondaryButton({
    super.key,
    required this.label,
    this.icon,
    this.onPressed,
    this.danger = false,
    this.height = 44,
    this.radius = 13,
    this.compact = false,
    this.maxLines = 1,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool danger;
  final double height;
  final double radius;
  final bool compact;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final isDark = context.isDark;
    final enabled = onPressed != null;
    final fill = danger
        ? dwo.danger.withValues(alpha: isDark ? 0.14 : 0.08)
        : (isDark ? dwo.chatCodeSurface : Colors.white);
    final border = danger
        ? dwo.danger.withValues(alpha: enabled ? 0.38 : 0.18)
        : dwo.borderSoft;
    final fg = !enabled
        ? dwo.textDisabled
        : danger
        ? dwo.danger
        : dwo.textPrimary;

    return Material(
      color: fill,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
        side: BorderSide(color: border, width: 0.9),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        child: SizedBox(
          height: height,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 16),
            child: Row(
              mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: 7,
              children: [
                if (icon != null)
                  Icon(icon, size: compact ? 15 : 16.5, color: fg),
                Flexible(
                  child: Text(
                    label,
                    maxLines: maxLines,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.button.copyWith(
                      fontSize: compact ? 13 : 14,
                      fontWeight: FontWeight.w500,
                      color: fg,
                    ),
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

/// Unified Dwo-styled mobile confirmation dialog (zero Material purple).
Future<bool?> showMobileConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  bool danger = false,
}) {
  final dwo = context.dwo;
  return showDialog<bool>(
    context: context,
    barrierColor: dwo.scrim,
    builder: (dialogContext) => Dialog(
      backgroundColor: dwo.dialog,
      surfaceTintColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 28),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: dwo.borderSoft),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              style: DwoText.dialogTitle.copyWith(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: dwo.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              style: DwoText.body.copyWith(
                color: dwo.textSecondary,
                height: 1.45,
              ),
            ),
            const SizedBox(height: 18),
            Row(
              spacing: 10,
              children: [
                Expanded(
                  child: MobileSecondaryButton(
                    label: context.tr('取消'),
                    height: 42,
                    onPressed: () => Navigator.of(dialogContext).pop(false),
                  ),
                ),
                Expanded(
                  child: danger
                      ? MobileSecondaryButton(
                          label: confirmLabel,
                          danger: true,
                          height: 42,
                          onPressed: () =>
                              Navigator.of(dialogContext).pop(true),
                        )
                      : MobilePrimaryButton(
                          label: confirmLabel,
                          height: 42,
                          radius: 13,
                          glow: false,
                          onPressed: () =>
                              Navigator.of(dialogContext).pop(true),
                        ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}
