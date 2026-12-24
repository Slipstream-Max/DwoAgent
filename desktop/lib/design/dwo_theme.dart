import 'package:flutter/material.dart';

import 'tokens/dwo_colors.dart';
import 'tokens/dwo_typography.dart';

/// 取 Dwo 语义色（通过 Flutter `ThemeData.extensions` 下发）。
extension DwoBuildContext on BuildContext {
  /// 当前主题的 Dwo 语义色。
  DwoColors get dwo {
    final theme = Theme.of(this);
    return theme.extension<DwoColors>() ??
        (theme.brightness == Brightness.dark
            ? DwoColors.dark
            : DwoColors.light);
  }

  bool get isDark => Theme.of(this).brightness == Brightness.dark;
}

/// Material 侧主题：承载 Dwo 色板 + 字体兜底。
///
/// 显式把 `DwoColors` 绑定到 Material 3 `ColorScheme` 与常用按钮/弹窗/输入框
/// 主题，彻底杜绝 Material 3 默认紫（`#6750A4`）在任何控件上漏出。
ThemeData dwoMaterialTheme(Brightness brightness, {bool touch = false}) {
  final dwo = brightness == Brightness.dark ? DwoColors.dark : DwoColors.light;
  final isDark = brightness == Brightness.dark;

  final colorScheme =
      (isDark ? const ColorScheme.dark() : const ColorScheme.light()).copyWith(
        primary: dwo.composerActionActive,
        onPrimary: dwo.onAccent,
        primaryContainer: dwo.badgeDefaultFill,
        onPrimaryContainer: dwo.accent,
        secondary: dwo.accent,
        onSecondary: dwo.onAccent,
        secondaryContainer: dwo.rowFill,
        onSecondaryContainer: dwo.textPrimary,
        tertiary: dwo.accent,
        onTertiary: dwo.onAccent,
        surface: dwo.surface,
        onSurface: dwo.textPrimary,
        onSurfaceVariant: dwo.textSecondary,
        surfaceContainerLowest: isDark ? dwo.surface : Colors.white,
        surfaceContainerLow: isDark ? dwo.chrome : const Color(0xFFF6F9FD),
        surfaceContainer: isDark ? dwo.chatCodeSurface : Colors.white,
        surfaceContainerHigh: isDark ? dwo.chrome : const Color(0xFFECF1F7),
        surfaceContainerHighest: isDark
            ? dwo.boardCard
            : const Color(0xFFE5ECF5),
        outline: dwo.border,
        outlineVariant: dwo.borderSoft,
        error: dwo.danger,
        onError: dwo.onAccent,
        surfaceTint: Colors.transparent,
      );

  return ThemeData(
    brightness: brightness,
    useMaterial3: true,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: dwo.surface,
    canvasColor: dwo.surface,
    dividerColor: dwo.divider,
    fontFamily: DwoFonts.ui,
    splashFactory: touch ? InkSparkle.splashFactory : NoSplash.splashFactory,
    appBarTheme: AppBarTheme(
      backgroundColor: dwo.surface,
      foregroundColor: dwo.textPrimary,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: DwoText.rowTitle.copyWith(
        fontSize: 17,
        fontWeight: FontWeight.w700,
        color: dwo.textPrimary,
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: dwo.dialog,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: DwoText.dialogTitle.copyWith(
        fontSize: 17,
        fontWeight: FontWeight.w700,
        color: dwo.textPrimary,
      ),
      contentTextStyle: DwoText.body.copyWith(color: dwo.textSecondary),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: dwo.composerActionActive,
        foregroundColor: dwo.onAccent,
        disabledBackgroundColor: dwo.rowFill,
        disabledForegroundColor: dwo.textDisabled,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
        textStyle: DwoText.buttonStrong.copyWith(fontSize: 14.5),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: dwo.textPrimary,
        disabledForegroundColor: dwo.textDisabled,
        backgroundColor: isDark ? dwo.chatCodeSurface : Colors.white,
        side: BorderSide(color: dwo.border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
        textStyle: DwoText.button.copyWith(fontSize: 14),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: dwo.accent,
        disabledForegroundColor: dwo.textDisabled,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        textStyle: DwoText.button.copyWith(fontSize: 14),
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: dwo.composerActionActive,
      linearTrackColor: dwo.borderSoft,
      circularTrackColor: dwo.borderSoft,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: isDark ? dwo.chatCodeSurface : dwo.textPrimary,
      contentTextStyle: DwoText.bodySmall.copyWith(color: Colors.white),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    listTileTheme: ListTileThemeData(
      textColor: dwo.textPrimary,
      iconColor: dwo.textSecondary,
    ),
    // 选中高亮跟 Dwo 的主色走（Material 默认是 M3 那套蓝紫），
    // 聊天正文、输入框、代码块里看起来才是同一个蓝。
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: dwo.accent,
      selectionColor: dwo.accent.withValues(alpha: 0.28),
      selectionHandleColor: dwo.accent,
    ),
    extensions: [dwo],
  );
}
