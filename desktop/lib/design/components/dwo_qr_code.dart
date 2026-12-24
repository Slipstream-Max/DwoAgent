import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:zxing_lib/qrcode.dart' as zxing;

/// 一枚「连成一片」的二维码。
///
/// 和 `QrImageView` 的区别只在画法：码点不再是各自独立的小方块，而是
/// 按邻接关系长在一起 —— 相邻的两格共用一条边，外角才收圆；定位角也
/// 跟着收一点圆。二维码的模块矩阵原样保留，扫出来的内容不变。
///
/// 画的时候按物理像素铺版（0.5px 的整数倍），并朝暗邻格多压半像素：
/// 模块边正压在半个像素上时，相邻两块的抗锯齿会在拼缝处各留一半，
/// 看着就是「一格一格填出来的」浅网格。压住之后缝就没了。
class DwoQrCode extends StatelessWidget {
  const DwoQrCode({
    super.key,
    required this.data,
    required this.color,
    required this.size,
  });

  final String data;
  final Color color;

  /// 外框边长（逻辑像素）。码本身按模块数取整铺在里面、居中。
  final double size;

  @override
  Widget build(BuildContext context) {
    zxing.ByteMatrix? matrix;
    if (data.isNotEmpty) {
      try {
        matrix = zxing.Encoder.encode(data, zxing.ErrorCorrectionLevel.L).matrix;
      } catch (_) {
        matrix = null;
      }
    }

    return SizedBox.square(
      dimension: size,
      child: matrix == null
          ? null
          : CustomPaint(
              painter: _DwoQrPainter(
                data: data,
                matrix: matrix,
                color: color,
                devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
              ),
            ),
    );
  }
}

class _DwoQrPainter extends CustomPainter {
  const _DwoQrPainter({
    required this.data,
    required this.matrix,
    required this.color,
    required this.devicePixelRatio,
  });

  final String data;
  final zxing.ByteMatrix matrix;
  final Color color;
  final double devicePixelRatio;

  /// 码点的圆角（相对一个模块的边长）：0 = 直角，0.5 = 圆。
  static const _moduleRadius = 0.45;

  /// 定位角外框的圆角（单位是模块）。再大，OpenCV 那类解码器就开始
  /// 认不出那三个角了；0.6 是「看得出圆」又不吓着解码器的位置。
  static const _eyeRadius = 0.6;

  static const _finderModules = 7;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.shortestSide <= 0) return;

    final count = matrix.width;

    // 每个模块落在 0.5 个物理像素的整数倍上，尽量把 156 那格铺满；
    // 剩下的零头交给居中，不让它摊进每一道模块边里。
    final modulePixels = math.max(
      1.0,
      (size.shortestSide * devicePixelRatio / count * 2).floorToDouble() / 2,
    );
    final module = modulePixels / devicePixelRatio;
    final side = module * count;
    final origin = Offset(
      ((size.width - side) / 2 * devicePixelRatio).roundToDouble() /
          devicePixelRatio,
      ((size.height - side) / 2 * devicePixelRatio).roundToDouble() /
          devicePixelRatio,
    );

    canvas.save();
    canvas.translate(origin.dx, origin.dy);

    final paint = Paint()..color = color;
    // 拼缝补丁：半个物理像素。比这大，码点会显得胖；比这小，缝又露出来。
    final overlap = 0.5 / devicePixelRatio;

    for (var y = 0; y < count; y++) {
      for (var x = 0; x < count; x++) {
        if (_inFinder(x, y, count) || matrix.get(x, y) != 1) continue;
        _paintModule(canvas, paint, count, x, y, module, overlap);
      }
    }

    _paintEye(canvas, paint, 0, 0, module);
    _paintEye(canvas, paint, count - _finderModules, 0, module);
    _paintEye(canvas, paint, 0, count - _finderModules, module);

    canvas.restore();
  }

  bool _inFinder(int x, int y, int count) =>
      (x < _finderModules && y < _finderModules) ||
      (x >= count - _finderModules && y < _finderModules) ||
      (x < _finderModules && y >= count - _finderModules);

  void _paintModule(
    Canvas canvas,
    Paint paint,
    int count,
    int x,
    int y,
    double module,
    double overlap,
  ) {
    bool darkAt(int nx, int ny) =>
        nx >= 0 &&
        ny >= 0 &&
        nx < count &&
        ny < count &&
        matrix.get(nx, ny) == 1;

    final up = darkAt(x, y - 1);
    final down = darkAt(x, y + 1);
    final left = darkAt(x - 1, y);
    final right = darkAt(x + 1, y);

    // 只在「外角」收圆：两条边都朝白，斜角也是白。四面都被邻格围着
    // 的地方保持方角 —— 在那儿收圆会抠出一颗白点，反而更碎。
    final topLeft = !up && !left && !darkAt(x - 1, y - 1);
    final topRight = !up && !right && !darkAt(x + 1, y - 1);
    final bottomLeft = !down && !left && !darkAt(x - 1, y + 1);
    final bottomRight = !down && !right && !darkAt(x + 1, y + 1);

    // 朝暗邻格多画半个物理像素：盖住抗锯齿在拼缝处留下的浅线，也让
    // 斜角相接的两块连住，不抠白点。
    final rect = Rect.fromLTWH(
      x * module - (left ? overlap : 0),
      y * module - (up ? overlap : 0),
      module + (left ? overlap : 0) + (right ? overlap : 0),
      module + (up ? overlap : 0) + (down ? overlap : 0),
    );
    final radius = module * _moduleRadius;

    canvas.drawRRect(
      RRect.fromRectAndCorners(
        rect,
        topLeft: Radius.circular(topLeft ? radius : 0),
        topRight: Radius.circular(topRight ? radius : 0),
        bottomLeft: Radius.circular(bottomLeft ? radius : 0),
        bottomRight: Radius.circular(bottomRight ? radius : 0),
      ),
      paint,
    );
  }

  /// 定位角：7×7 的外圈（一模块粗）+ 3×3 的圆心，和码点同一套圆角。
  void _paintEye(Canvas canvas, Paint paint, int x, int y, double module) {
    final outer = Rect.fromLTWH(
      x * module,
      y * module,
      _finderModules * module,
      _finderModules * module,
    );
    final inner = outer.deflate(module);
    final radius = module * _eyeRadius;

    final ring = Path()
      ..fillType = PathFillType.evenOdd
      ..addRRect(RRect.fromRectAndRadius(outer, Radius.circular(radius)))
      ..addRRect(
        RRect.fromRectAndRadius(
          inner,
          Radius.circular(math.max(0, radius - module)),
        ),
      );
    canvas.drawPath(ring, paint);

    final dot = Rect.fromLTWH(
      x * module + 2 * module,
      y * module + 2 * module,
      3 * module,
      3 * module,
    );
    canvas.drawOval(dot, paint);
  }

  @override
  bool shouldRepaint(_DwoQrPainter oldDelegate) =>
      oldDelegate.data != data ||
      oldDelegate.color != color ||
      oldDelegate.devicePixelRatio != devicePixelRatio;
}
