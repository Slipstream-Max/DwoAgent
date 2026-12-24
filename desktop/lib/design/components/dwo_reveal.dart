import 'package:flutter/widgets.dart';

import 'dwo_spinner.dart';

/// 从左向右揭示子组件的一次性进场动画。
///
/// 图表类内容（柱状图 / 热力图 / 甘特图）在首次出现时用一条会移动的裁切线
/// 从左边长出来，而不是凭空整块出现。布局尺寸不变，只是绘制被裁掉右侧。
///
/// 测试里 [DwoMotion.animating] 为 false，系统开启「减弱动态效果」时也直接
/// 显示最终状态，不会拖住 `pumpAndSettle`。
class DwoReveal extends StatelessWidget {
  const DwoReveal({
    super.key,
    required this.child,
    this.duration = const Duration(milliseconds: 520),
    this.curve = Curves.easeOutCubic,
  });

  final Widget child;
  final Duration duration;
  final Curve curve;

  @override
  Widget build(BuildContext context) {
    final animate =
        DwoMotion.animating && !MediaQuery.of(context).disableAnimations;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: animate ? duration : Duration.zero,
      curve: curve,
      // Keep the subtree mounted at the last frame, including scroll position
      // and any active chart tooltip. Only the clip needs to go away.
      builder: (context, value, child) => ClipRect(
        clipBehavior: value >= 1 ? Clip.none : Clip.hardEdge,
        clipper: value >= 1 ? null : _RevealClipper(value),
        child: child,
      ),
      child: child,
    );
  }
}

class _RevealClipper extends CustomClipper<Rect> {
  const _RevealClipper(this.progress);

  final double progress;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * progress, size.height);

  @override
  bool shouldReclip(covariant _RevealClipper oldClipper) =>
      oldClipper.progress != progress;
}
