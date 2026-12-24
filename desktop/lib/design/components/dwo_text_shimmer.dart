import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'dwo_spinner.dart';

/// 柔和的文字周期性扫光组件。
///
/// 活跃态（[active] 为 true）下，一条平滑的高对比度波峰按固定周期从左向右
/// 扫过文字，随后短暂停顿再进入下一轮；非活跃态直接原样返回 [child]，既不
/// 占位也不增加合成层。
///
/// 布局尺寸在活跃与静止之间**完全一致**，避免行首插拔图标造成文字左右跳动。
/// 测试里 [DwoMotion.animating] 为 false、或系统开启「减弱动态效果」时自动
/// 退化为静态文字，不会卡住 `pumpAndSettle`。
class DwoTextShimmer extends StatefulWidget {
  const DwoTextShimmer({
    super.key,
    required this.active,
    required this.baseColor,
    required this.highlightColor,
    required this.child,
    this.period = const Duration(milliseconds: 2200),
    this.sweepFraction = 0.72,
  }) : assert(sweepFraction > 0 && sweepFraction <= 1);

  final bool active;
  final Color baseColor;
  final Color highlightColor;
  final Widget child;

  /// 完整周期时长（含扫光与结尾停顿）。
  final Duration period;

  /// 扫光阶段占整周期的比例，剩余时间保持静止底色作为呼吸间隔。
  final double sweepFraction;

  /// 根据周期进度 [cycleProgress]（`0..1`）和渲染区域 [bounds] 生成本次扫光的
  /// 渐变及对应坐标矩形。
  static ({LinearGradient gradient, Rect rect}) waveFor({
    required double cycleProgress,
    required double sweepFraction,
    required Rect bounds,
    required Color baseColor,
    required Color highlightColor,
  }) {
    final width = bounds.width;
    if (width <= 0 || cycleProgress >= sweepFraction) {
      return (
        gradient: LinearGradient(colors: [baseColor, baseColor]),
        rect: bounds,
      );
    }

    final raw = (cycleProgress / sweepFraction).clamp(0.0, 1.0);
    final eased = Curves.easeInOut.transform(raw);
    final bandWidth = math.max(56.0, width * 0.36).clamp(56.0, 128.0);
    final half = bandWidth / 2;
    final center = -half + (width + bandWidth) * eased;

    final soft = Color.lerp(baseColor, highlightColor, 0.21)!;
    final mid = Color.lerp(baseColor, highlightColor, 0.65)!;

    return (
      gradient: LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        tileMode: TileMode.clamp,
        stops: const [0.0, 0.15, 0.30, 0.50, 0.70, 0.85, 1.0],
        colors: [
          baseColor,
          soft,
          mid,
          highlightColor,
          mid,
          soft,
          baseColor,
        ],
      ),
      rect: Rect.fromLTRB(
        bounds.left + center - half,
        bounds.top,
        bounds.left + center + half,
        bounds.bottom,
      ),
    );
  }

  @override
  State<DwoTextShimmer> createState() => _DwoTextShimmerState();
}

class _DwoTextShimmerState extends State<DwoTextShimmer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.period,
  );
  bool _reduceMotion = false;

  bool get _shouldAnimate =>
      widget.active && DwoMotion.animating && !_reduceMotion;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant DwoTextShimmer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.period != widget.period) {
      _controller.duration = widget.period;
      if (_controller.isAnimating) {
        _controller.repeat();
      }
    }
    _syncAnimation();
  }

  void _syncAnimation() {
    if (_shouldAnimate) {
      if (!_controller.isAnimating) {
        _controller.repeat();
      }
    } else if (_controller.isAnimating || _controller.value != 0) {
      _controller
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_shouldAnimate) return widget.child;

    // 单独收一层重绘边界：扫光每帧刷新时只重画这一小段文字，不波及整条消息。
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        child: widget.child,
        builder: (context, child) => ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) {
            final wave = DwoTextShimmer.waveFor(
              cycleProgress: _controller.value,
              sweepFraction: widget.sweepFraction,
              bounds: bounds,
              baseColor: widget.baseColor,
              highlightColor: widget.highlightColor,
            );
            return wave.gradient.createShader(wave.rect);
          },
          child: child,
        ),
      ),
    );
  }
}
