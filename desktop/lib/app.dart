import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'design/components/dwo_scroll_behavior.dart';
import 'design/dwo_theme.dart';
import 'features/notifications/dwo_notification_host.dart';
import 'features/settings/state/language_controller.dart';
import 'features/settings/widget/about_diagnostics_prompt.dart';
import 'features/settings/widget/dwo_font_scale.dart';
import 'features/settings/widget/update_prompt.dart';
import 'features/theme/state/theme_controller.dart';
import 'l10n/dwo_l10n.dart';
import 'storage/settings_repository.dart';
import 'app_shell/glass_router.dart';
import 'app_shell/client_platform.dart';
import 'app_shell/toast.dart';
import 'app_shell/window_glass.dart';
import 'features/mobile/mobile_client.dart';
import 'features/shell/dialog/shell_dialog_layer.dart';

/// 应用根。
///
/// Dwo 语义色通过 [dwoMaterialTheme] 挂在 `ThemeData.extensions` 上。
class DwoApp extends ConsumerWidget {
  const DwoApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode =
        ref.watch(themeControllerProvider).value ?? DwoThemeMode.system;
    final language =
        ref.watch(languageControllerProvider).value ?? DwoLanguage.zh;
    final mobile = ref.watch(mobileClientProvider);
    final brightness = switch (mode) {
      DwoThemeMode.light => Brightness.light,
      DwoThemeMode.dark => Brightness.dark,
      DwoThemeMode.system => MediaQuery.platformBrightnessOf(context),
    };

    if (DwoWindowGlass.enabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(DwoWindowGlass.apply(dark: brightness == Brightness.dark));
      });
    }

    return MaterialApp(
      scrollBehavior: const DwoScrollBehavior(),
      title: 'DwoAgent',
      debugShowCheckedModeBanner: false,
      locale: language.locale,
      supportedLocales: [for (final value in DwoLanguage.values) value.locale],
      localizationsDelegates: dwoLocalizationDelegates,
      theme: dwoMaterialTheme(brightness, touch: mobile),
      // 不换 key：语言变化只做原地重建，保留 Tab、滚动位置和弹窗状态。
      home: mobile
          ? const MobileClient()
          : const AboutDiagnosticsPrompt(child: DwoGlassRouter()),
      builder: (context, child) => DwoUiFontScale(
        child: Material(
          type: MaterialType.transparency,
          child: DwoNotificationHost(
            child: mobile
                // Shell dialogs sit above all routes. Their text fields need
                // an overlay here for the mobile selection handles and menu.
                ? Overlay.wrap(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        child ?? const SizedBox.shrink(),
                        if (Platform.isAndroid) const AndroidUpdateBanner(),
                        const ShellDialogLayer(),
                        const DwoToastLayer(),
                      ],
                    ),
                  )
                : (child ?? const SizedBox.shrink()),
          ),
        ),
      ),
    );
  }
}
