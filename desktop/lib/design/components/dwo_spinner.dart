import 'package:flutter/material.dart';
import 'package:flutter/widgets.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../dwo_theme.dart';
import '../tokens/dwo_metrics.dart';

/// 全局动画开关。
///
/// 应用里默认开着；测试里由 `loadDwoFonts()` 关掉 —— 一颗**一直转**的圆环
/// 每帧都在排新帧，`pumpAndSettle` 会一直等下去，整个测试套件就卡住了。
abstract final class DwoMotion {
  /// 显式开关（测试的 `loadDwoFonts()` 会关掉）。
  static bool enabled = true;

  /// 是不是跑在 `flutter_test` 那套 binding 里（类名带 `Test`）。
  ///
  /// 有测试没走 `loadDwoFonts()`，光靠 [enabled] 会漏；这里再兜一层，
  /// 免得哪个测试忘了关就把 `pumpAndSettle` 卡死。
  static bool get _inTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('Test');

  /// 现在到底要不要动。
  static bool get animating => enabled && !_inTest;
}

/// 转圈的 `loader-circle`：跑着的会话 / 任务挂它。
///
/// 一圈 [DwoMetrics.spinnerTurn]，`RotationTransition` 是线性的，转起来是匀速。
class DwoSpinner extends StatefulWidget {
  const DwoSpinner({
    super.key,
    this.size = DwoMetrics.shellSpinner,
    this.color,
    this.icon = FLucideIcons.loaderCircle,
  });

  final double size;
  final Color? color;
  final IconData icon;

  @override
  State<DwoSpinner> createState() => _DwoSpinnerState();
}

class _DwoSpinnerState extends State<DwoSpinner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: DwoMetrics.spinnerTurn,
  );

  @override
  void initState() {
    super.initState();
    if (DwoMotion.animating) _controller.repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final icon = Icon(
      widget.icon,
      size: widget.size,
      color: widget.color ?? context.dwo.accent,
    );

    // 关掉动画 / 系统开了「减弱动态效果」：就是一张静止的图。
    if (!DwoMotion.animating || MediaQuery.of(context).disableAnimations) {
      return icon;
    }

    // 单独圈一层重绘边界：圆环转起来是每帧都在动，不隔开的话它会把所在
    // 的整块内容都拖进每帧重绘（对话里等于**整条消息**、思考时等于整块
    // 思考预览）。边界一收，每帧只重画这颗图标本身。
    return RepaintBoundary(
      child: RotationTransition(turns: _controller, child: icon),
    );
  }
}
