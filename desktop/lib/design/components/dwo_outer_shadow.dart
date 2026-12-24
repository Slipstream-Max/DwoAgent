import 'package:flutter/widgets.dart';

/// **只画在形状外侧**的阴影。
///
/// Flutter 的 `BoxShadow` 是"盒子背后一整块模糊矩形"，填色只要带透明度，
/// 影子就会从填色底下透出来 —— 亮色壳层里选中行/选中 Tab 会整块发灰
/// （实测 236,238,240，设计稿是 250,252,255）。设计稿的 `outer shadow`
/// 是把形状自己挖掉的，所以这里也照样挖：把阴影裁剪到圆角矩形**之外**。
class DwoOuterShadow extends StatelessWidget {
  const DwoOuterShadow({
    super.key,
    required this.child,
    required this.borderRadius,
    this.color = const Color(0x3D000000),
    this.blurRadius = 2,
    this.offset = const Offset(0, 1),
  });

  final Widget child;
  final BorderRadius borderRadius;
  final Color color;
  final double blurRadius;
  final Offset offset;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _OuterShadowPainter(
      borderRadius: borderRadius,
      color: color,
      blurRadius: blurRadius,
      offset: offset,
    ),
    child: child,
  );
}

class _OuterShadowPainter extends CustomPainter {
  const _OuterShadowPainter({
    required this.borderRadius,
    required this.color,
    required this.blurRadius,
    required this.offset,
  });

  final BorderRadius borderRadius;
  final Color color;
  final double blurRadius;
  final Offset offset;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final shape = borderRadius.toRRect(rect);
    final outside = Path()
      ..addRect(rect.inflate(blurRadius * 3 + offset.distance));

    canvas.save();
    canvas.clipPath(
      Path.combine(PathOperation.difference, outside, Path()..addRRect(shape)),
    );
    canvas.translate(offset.dx, offset.dy);
    // 用 BoxShadow 自带的画笔，模糊半径的换算跟别处一致。
    canvas.drawRRect(
      shape,
      BoxShadow(color: color, blurRadius: blurRadius).toPaint(),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_OuterShadowPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.color != color ||
      oldDelegate.blurRadius != blurRadius ||
      oldDelegate.offset != offset;
}
