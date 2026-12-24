import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_secure_storage_windows/flutter_secure_storage_windows.dart';
import 'package:window_manager/window_manager.dart';

import 'app.dart';
import 'app_shell/auxiliary_window.dart';
import 'app_shell/window_link.dart';
import 'app_shell/client_platform.dart';
import 'app_shell/image_cache.dart';
import 'app_shell/provider_scope.dart';
import 'app_shell/startup_window.dart';
import 'app_shell/window_glass.dart';
import 'app_shell/linux_window_frame.dart';
import 'design/tokens/dwo_metrics.dart';
import 'features/notifications/notification_presenter.dart';
import 'features/openui/window_content.dart';
import 'features/settings/state/about_controller.dart';
import 'features/shell/data/session_seen.dart';
import 'features/shell/debug/scroll_trace.dart';
import 'features/theme/state/theme_controller.dart';
import 'storage/app_paths.dart';
import 'storage/dwo_storage.dart';
import 'storage/settings_repository.dart';

/// 桌面端语义树的常开句柄（见 [main]）：不 dispose，伴进程一生。
// ignore: unused_element — 只持有、不读，保住句柄就是在保住语义树。
SemanticsHandle? _semanticsHandle;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 桌面端常开语义树：Flutter 默认只在无障碍客户端「敲门」时才生成，
  // 但 Windows 的 UIA（Narrator、agent-desktop 这类自动化）在这版引擎上
  // 敲不开，只能看到一棵空的 FLUTTERVIEW。显式打开后控件才会带名字、
  // 带 Invoke/Value 模式出现在 UIA 里，屏幕阅读器和 UI 自动化都能用。
  if (!isMobileClient) {
    _semanticsHandle = WidgetsBinding.instance.ensureSemantics();
  }
  configureDwoImageCache(PaintingBinding.instance.imageCache);
  if (!isMobileClient && DwoWindowLink.isChild) {
    try {
      await runAuxiliaryWindow(
        (initial, link, notify) => switch (initial['type']) {
          'openui' => OpenUiWindowContent(initial, link, notify),
          _ => throw UnsupportedError('Unknown window type'),
        },
      );
    } catch (error) {
      debugPrint('独立窗口连接已断开 $error');
    }
    // The owner closed its link. Leave no orphan window or second desktop.
    exit(0);
  }
  installScrollTrace();
  // 通知中心：跨桌面与移动端统一通过 flutter_local_notifications 初始化。
  try {
    await initializeDwoNotifications();
  } catch (error) {
    debugPrint('通知中心初始化失败：$error');
  }
  final paths = await AppPaths.initialize();
  await SessionSeen.load(paths.clientPath);
  if (Platform.isWindows) {
    FlutterSecureStorageWindows.configureDataDirectory(paths.clientPath);
  }
  final storage = await _openStorage();
  final container = await prepareDwoContainer(storage: storage);
  if (isMobileClient) {
    runApp(
      DwoProviderScope(
        storage: storage,
        container: container,
        child: const DwoApp(),
      ),
    );
    return;
  }
  container.read(startupWindowVisibleProvider.notifier).setVisible(false);
  unawaited(container.read(aboutControllerProvider).start());
  final mode = container.read(themeControllerProvider).requireValue;
  final brightness = switch (mode) {
    DwoThemeMode.light => Brightness.light,
    DwoThemeMode.dark => Brightness.dark,
    DwoThemeMode.system =>
      WidgetsBinding.instance.platformDispatcher.platformBrightness,
  };
  final dark = brightness == Brightness.dark;
  await windowManager.ensureInitialized();
  if (Platform.isWindows) {
    await DwoStartupWindow.prepare();
  }
  // Linux paints opaque themed content inside its rounded clip. Native alpha
  // is only needed for the small cut-out areas outside the window corners.
  final options = WindowOptions(
    // 注意传的是**外框**尺寸：无边框窗口的隐藏 resize 边框会吃掉一圈，
    // 客户区才是设计稿的 1192×755。
    size: DwoMetrics.windowOuterSize,
    // 最小宽度按屏幕算：能缩到屏宽的 1/3（1440 的屏 → 480）。
    minimumSize: minimumWindowSize(),
    center: true,
    title: 'DwoAgent',
    titleBarStyle: TitleBarStyle.hidden,
    backgroundColor: Colors.transparent,
  );
  await windowManager.waitUntilReadyToShow(options);
  // Configure native chrome with the saved theme before the first frame.
  if (Platform.isWindows || Platform.isMacOS) {
    await DwoWindowGlass.enable(dark: dark);
  }
  runApp(
    DwoProviderScope(
      storage: storage,
      container: container,
      child: Platform.isLinux
          ? const DwoLinuxWindowFrame(child: DwoApp())
          : const DwoApp(),
    ),
  );
  // Windows is still cloaked; showing now lets the engine render its first frame.
  await windowManager.show();
  debugPrint('Startup window: preparing themed frame');
  await DwoStartupWindow.prepareFrame(dark: dark);
  debugPrint('Startup window: themed frame ready');
  if (Platform.isWindows) {
    await DwoWindowGlass.reapply(dark: dark);
    await DwoStartupWindow.reveal();
  } else if (Platform.isMacOS) {
    await DwoWindowGlass.reapply(dark: dark);
  }
  debugPrint('Startup window: revealed');
  await windowManager.focus();
  container.read(startupWindowVisibleProvider.notifier).setVisible(true);
}

/// 前端自己的存储（连接表、主题、token 副本）。
///
/// 拿不到应用数据目录时退回内存实现，UI 仍然可用。
Future<DwoStorage> _openStorage() async {
  try {
    return await JsonFileStorage.openDefault();
  } catch (error) {
    debugPrint('落盘存储不可用，退回内存存储：$error');
    return InMemoryStorage();
  }
}
