import 'dart:ui' show ImageFilter, TileMode;

import 'package:flutter/widgets.dart';
import 'package:window_manager/window_manager.dart';

import '../dwo_theme.dart';
import 'dwo_window_controls.dart';

/// 无边框玻璃窗口的壳：整窗背景图 + 拖动区。
///
/// 背景图**只在这里渲染一次**。登录页 ↔ 连接设置页共用这一个壳，
/// 切页时只替换 [child]，背景不会被重建、不会重新解码，也就不会闪。
///
/// 设计稿根帧是 1192×755 + 圆角 16 + `clip`；窗口圆角需要真正的窗口透明，
/// 现在先把背景铺满整窗（`DwoMetrics.pageRadius` 留给后续）。
class DwoGlassWindow extends StatefulWidget {
  const DwoGlassWindow({super.key, required this.child, this.draggable = true});

  final Widget child;

  /// 无边框窗口没有标题栏，靠拖动背景挪窗口。
  final bool draggable;

  @override
  State<DwoGlassWindow> createState() => _DwoGlassWindowState();

  static Future<void> _startDragging() async {
    try {
      await windowManager.startDragging();
    } catch (_) {}
  }
}

class _DwoGlassWindowState extends State<DwoGlassWindow> {
  @override
  void dispose() {
    // These large login-only images are no longer useful in the chat shell.
    const AssetImage(DwoGlassBackdrop.lightAsset).evict();
    const AssetImage(DwoGlassBackdrop.darkAsset).evict();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      const DwoGlassBackdrop(),
      if (widget.draggable)
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onPanStart: (_) => DwoGlassWindow._startDragging(),
          ),
        ),
      widget.child,
      // 窗口按钮在最上层：无边框窗口总得留个能关的地方。
      const Positioned(top: 0, right: 0, child: DwoWindowControls()),
    ],
  );
}

/// 登录页 / 壳层共用的品牌底图。
///
/// 云图本身带一点蓝 / 紫，壳层把它垫在透明玻璃面下面，侧栏和 Titlebar
/// 就不再只是「透出桌面」，而是有一层和首页一致的色调。
class DwoGlassBackdrop extends StatelessWidget {
  const DwoGlassBackdrop({
    super.key,
    this.opacity = 1,
    this.blurSigma = 0,
    this.alignment = Alignment.center,
  });

  static const lightAsset = 'assets/images/login-bg-light.webp';
  static const darkAsset = 'assets/images/login-bg-dark.webp';
  static const lightBlurredAsset = 'assets/images/login-bg-light-blurred.webp';
  static const darkBlurredAsset = 'assets/images/login-bg-dark-blurred.webp';

  static ImageProvider imageProvider({
    required bool dark,
    bool blurred = false,
  }) {
    final asset = dark
        ? (blurred ? darkBlurredAsset : darkAsset)
        : (blurred ? lightBlurredAsset : lightAsset);
    return ResizeImage.resizeIfNeeded(
      blurred ? 512 : null,
      null,
      AssetImage(asset),
    );
  }

  final double opacity;

  /// 0 = 不糊；壳层用它把云图糊成一层色调。
  final double blurSigma;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    // The shell's fixed cloud blur is baked to avoid full-window filter surfaces.
    final preblurred = blurSigma == 20;
    final image = Image(
      image: imageProvider(dark: context.isDark, blurred: preblurred),
      fit: BoxFit.cover,
      alignment: alignment,
      filterQuality: FilterQuality.medium,
      opacity: opacity < 1 ? AlwaysStoppedAnimation(opacity) : null,
    );
    return preblurred || blurSigma <= 0
        ? image
        : ClipRect(
            child: ImageFiltered(
              imageFilter: ImageFilter.blur(
                sigmaX: blurSigma,
                sigmaY: blurSigma,
                tileMode: TileMode.clamp,
              ),
              child: image,
            ),
          );
  }
}
