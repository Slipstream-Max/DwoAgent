import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../design/components/dwo_glass_window.dart';
import '../design/dwo_theme.dart';
import '../design/tokens/dwo_metrics.dart';

/// Windows 和 macOS 使用原生毛玻璃，Linux 使用实底与品牌图片混合。
///
/// [enabled] 只表示原生毛玻璃已开启；Linux 的图片背景不依赖它。
abstract final class DwoWindowGlass {
  static const _channel = MethodChannel('com.dwoagent.desktop/window_glass');

  static bool get usesOpaqueImage =>
      defaultTargetPlatform == TargetPlatform.linux;

  /// Win11（build 22000+）的 Acrylic 底色更实；Win10 的旧合成需要更高
  /// 的 Flutter 玻璃面不透明度，否则桌面的高对比细节会把文字压花。
  static bool get isWindows11 {
    if (!Platform.isWindows) return false;
    // Windows 11 的实际字符串形如：
    // "Windows 11 Pro" 10.0 (Build 26200)
    // 不能拿 "Windows 10.0.x" 去匹配，否则会把 Win11 误判成 Win10。
    final match = RegExp(
      r'Build\s+(\d+)',
      caseSensitive: false,
    ).firstMatch(Platform.operatingSystemVersion);
    final build = int.tryParse(match?.group(1) ?? '');
    return build != null && build >= 22000;
  }

  /// 壳层云图的不透明度；macOS 原生 `.sidebar` 已带磨砂底色，给轻染色档；
  /// Win11 保持 0.30，Win10 保持 0.55。
  static double get backdropOpacity => Platform.isMacOS
      ? DwoMetrics.shellGlassBackdropOpacityMacOS
      : isWindows11
      ? DwoMetrics.shellGlassBackdropOpacity
      : DwoMetrics.shellGlassBackdropOpacityWin10;

  /// 当前窗口是否真的开出了系统级模糊。
  static bool enabled = false;

  static bool? _dark;

  /// 壳层玻璃面（侧栏 / Titlebar）的底色。
  ///
  /// Linux 的实底与图片由 [DwoWindowBackdrop] 一起绘制，这层只承载内容。
  /// 原生毛玻璃打开后使用半透明主题色，其余情况保持实底。
  static Color surface(BuildContext context) {
    if (usesOpaqueImage) return const Color(0x00000000);
    final chrome = context.dwo.chrome;
    if (!enabled) return chrome;
    return chrome.withValues(
      alpha: Platform.isMacOS
          ? DwoMetrics.shellGlassOpacityMacOS
          : isWindows11
          ? DwoMetrics.shellGlassOpacity
          : DwoMetrics.shellGlassOpacityWin10,
    );
  }

  /// 图片与毛玻璃背景均不是纯色，滚动渐隐使用遮罩。
  static Color? fade(BuildContext context) =>
      enabled || usesOpaqueImage ? null : context.dwo.chrome;

  /// 打开系统毛玻璃（Windows DWM / macOS NSVisualEffectView）。失败时保持
  /// [enabled] 为假，壳层继续用实底。
  static Future<bool> enable({required bool dark}) async {
    try {
      enabled = await _applyNative(dark);
      _dark = enabled ? dark : null;
      return enabled;
    } catch (error) {
      debugPrint('窗口毛玻璃不可用，退回不透明底色：$error');
      enabled = false;
      return false;
    }
  }

  /// 窗口保持 cloaked，在 show 应用完窗口样式后再把效果顶一次。
  ///
  /// `window_manager` 显示窗口时会重新走一遍窗口样式；刚启动的那一帧偶尔会把
  /// 先设好的亚克力合成属性顶掉（表现就是“侧栏直接透出桌面、切一下亮暗又好了”）。
  /// 这里强制重放后才揭开窗口，避免用户看到玻璃从无到有的变化。
  static Future<void> reapply({required bool dark}) async {
    if (!enabled) return;
    _dark = null;
    await apply(dark: dark);
  }

  /// 主题亮 / 暗变化后同步系统毛玻璃明暗；没变化就不重复走平台通道。
  static Future<void> apply({required bool dark}) async {
    if (!enabled || _dark == dark) return;
    _dark = dark;
    try {
      await _applyNative(dark);
    } catch (error) {
      debugPrint('窗口毛玻璃明暗同步失败：$error');
    }
  }

  static Future<bool> _applyNative(bool dark) async =>
      await _channel.invokeMethod<bool>('apply', {'dark': dark}) ?? false;
}

/// 启动页、引导页和主界面共用的背景，确保切页时底色与图片一致。
class DwoWindowBackdrop extends StatelessWidget {
  const DwoWindowBackdrop({super.key, this.opacity = 1});

  final double opacity;

  @override
  Widget build(BuildContext context) {
    if (DwoWindowGlass.usesOpaqueImage) {
      return ColoredBox(
        color: context.dwo.chrome.withValues(alpha: opacity),
        child: DwoGlassBackdrop(
          alignment: Alignment.topLeft,
          opacity: DwoMetrics.linuxWindowBackdropOpacity * opacity,
        ),
      );
    }
    if (!DwoWindowGlass.enabled) return const SizedBox.shrink();
    return DwoGlassBackdrop(
      alignment: Alignment.topLeft,
      blurSigma: 20,
      opacity: DwoWindowGlass.backdropOpacity * opacity,
    );
  }
}
