import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../dwo_theme.dart';

/// Original bell silhouette with a rotating, genuinely transparent gear ring.
class DwoBrandMark extends StatefulWidget {
  const DwoBrandMark({super.key, this.spinning = false, this.size = 80});

  final bool spinning;
  final double size;

  @override
  State<DwoBrandMark> createState() => _DwoBrandMarkState();
}

class _DwoBrandMarkState extends State<DwoBrandMark>
    with SingleTickerProviderStateMixin {
  late final AnimationController _rotation = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 4),
  );
  ui.Picture? _bell;
  ui.Picture? _gear;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final pictures = await _BrandPictures.load();
    if (!mounted) return;
    setState(() {
      _bell = pictures.bell;
      _gear = pictures.gear;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateAnimation();
  }

  @override
  void didUpdateWidget(DwoBrandMark oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updateAnimation();
  }

  void _updateAnimation() {
    final animate = widget.spinning && !MediaQuery.disableAnimationsOf(context);
    if (animate && !_rotation.isAnimating) {
      _rotation.repeat();
    } else if (!animate) {
      _rotation.stop();
    }
  }

  @override
  void dispose() {
    _rotation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'DwoAgent',
    image: true,
    child: SizedBox.square(
      dimension: widget.size,
      child: CustomPaint(
        painter: _BrandMarkPainter(
          bell: _bell,
          gear: _gear,
          rotation: _rotation,
          color: context.isDark ? Colors.white : Colors.black,
        ),
      ),
    ),
  );
}

/// 图标只解析一次，进程内共享。
///
/// 每个 State 各自 `loadPicture` 的话，State 一旦被重建（列表插入、页面切换、
/// 热重载），就会有几帧 `_bell`/`_gear` 还是 null、什么都画不出来，看上去像
/// 图标闪了一下。共享之后重建也能立刻出图。
class _BrandPictures {
  static ({ui.Picture bell, ui.Picture gear})? _cached;

  // 缓存结果而不是 Future：Future 会绑在创建它的 zone 上，换一个 zone 再
  // await 就再也收不到回调了（测试里换 test 就会踩到）。
  static Future<({ui.Picture bell, ui.Picture gear})> load() async {
    final cached = _cached;
    if (cached != null) return cached;
    final pictures = await Future.wait([
      vg.loadPicture(
        const SvgAssetLoader('assets/branding/dwo-bell.svg'),
        null,
      ),
      vg.loadPicture(
        const SvgAssetLoader('assets/branding/dwo-gear-cutout.svg'),
        null,
      ),
    ]);
    final loaded = (bell: pictures[0].picture, gear: pictures[1].picture);
    final winner = _cached;
    if (winner != null) {
      // 并发加载时保留先到的那份，自己这份没人引用，直接释放。
      loaded.bell.dispose();
      loaded.gear.dispose();
      return winner;
    }
    return _cached = loaded;
  }
}

class _BrandMarkPainter extends CustomPainter {
  _BrandMarkPainter({
    required this.bell,
    required this.gear,
    required this.rotation,
    required this.color,
  }) : super(repaint: rotation);

  final ui.Picture? bell;
  final ui.Picture? gear;
  final Animation<double> rotation;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (bell == null || gear == null) return;
    final scale = math.min(size.width / 1202, size.height / 1309);
    canvas.save();
    canvas.translate(
      (size.width - 1202 * scale) / 2,
      (size.height - 1309 * scale) / 2,
    );
    canvas.scale(scale);
    const bounds = Rect.fromLTWH(0, 0, 1202, 1309);
    // Isolate the knockout so it reveals the page, not an opaque background.
    canvas.saveLayer(bounds, Paint());
    canvas.saveLayer(
      bounds,
      Paint()..colorFilter = ColorFilter.mode(color, BlendMode.srcIn),
    );
    canvas.drawPicture(bell!);
    canvas.restore();
    canvas.saveLayer(bounds, Paint()..blendMode = BlendMode.dstOut);
    canvas.translate(597, 699);
    canvas.rotate(rotation.value * math.pi * 2);
    canvas.translate(-597, -699);
    canvas.drawPicture(gear!);
    canvas.restore();
    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BrandMarkPainter oldDelegate) =>
      bell != oldDelegate.bell ||
      gear != oldDelegate.gear ||
      color != oldDelegate.color;
}
