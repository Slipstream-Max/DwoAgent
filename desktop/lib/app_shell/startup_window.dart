import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../design/components/dwo_glass_window.dart';
import '../design/tokens/dwo_metrics.dart';
import 'window_glass.dart';

/// 最小的窗口外框尺寸：宽度 = 屏幕逻辑宽度 ÷ 3（能缩到屏宽的 1/3），再夹一道
/// [DwoMetrics.windowOuterMinWidthFloor]；高度照旧用 [DwoMetrics.windowOuterMinSize]
/// —— 玻璃页（登录 / 连接设置）是按 755 高设计的。取不到屏幕尺寸时退回兜底值。
Size minimumWindowSize() {
  try {
    final displays = WidgetsBinding.instance.platformDispatcher.displays;
    if (displays.isEmpty) return DwoMetrics.windowOuterMinSize;
    final display = displays.first;
    final logicalWidth = display.size.width / display.devicePixelRatio;
    return Size(
      math.max(logicalWidth / 3, DwoMetrics.windowOuterMinWidthFloor),
      DwoMetrics.windowOuterMinSize.height,
    );
  } catch (error) {
    debugPrint('拿不到屏幕尺寸，最小窗口宽度退回兜底值：$error');
    return DwoMetrics.windowOuterMinSize;
  }
}

final startupWindowVisibleProvider =
    NotifierProvider<StartupWindowVisibility, bool>(
      StartupWindowVisibility.new,
    );

class StartupWindowVisibility extends Notifier<bool> {
  @override
  bool build() => true;

  void setVisible(bool value) => state = value;
}

abstract final class DwoStartupWindow {
  static const _channel = MethodChannel('dwo/window_startup');

  static Future<void> prepare() => _channel.invokeMethod<void>('prepare');

  static Future<void> precacheAssets({
    required bool dark,
    bool? blurred,
  }) async {
    final ready = Completer<void>();
    final stream = DwoGlassBackdrop.imageProvider(
      dark: dark,
      blurred:
          blurred ??
          (DwoWindowGlass.enabled && !DwoWindowGlass.usesOpaqueImage),
    ).resolve(const ImageConfiguration());
    final listener = ImageStreamListener(
      (image, synchronousCall) {
        image.dispose();
        if (!ready.isCompleted) ready.complete();
      },
      onError: (Object error, StackTrace? stack) {
        if (!ready.isCompleted) ready.completeError(error, stack);
      },
    );
    stream.addListener(listener);
    try {
      await Future.wait([
        ready.future,
        _precacheSvg('assets/branding/dwo-bell.svg'),
        _precacheSvg('assets/branding/dwo-gear-cutout.svg'),
      ]);
    } finally {
      stream.removeListener(listener);
    }
  }

  static Future<void> prepareFrame({required bool dark}) async {
    await precacheAssets(dark: dark);
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  }

  // Future.wait cannot consume the SVG cache's SynchronousFuture directly.
  static Future<void> _precacheSvg(String asset) async {
    await SvgAssetLoader(asset).loadBytes(null);
  }

  static Future<void> reveal() => _channel.invokeMethod<void>('reveal');
}
