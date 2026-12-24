import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/tokens/dwo_metrics.dart';
import '../state/shell_controller.dart';

/// 侧栏收起 / 展开的过渡进度，挂在 Titlebar 和 Body 的共同祖先上。
///
/// **只跟 `sidebarHidden` 有关**：拖拽调宽时不走这里（那时进度恒为 0，宽度直接
/// 进 state）—— 否则每一次拖动都会被动画拖成橡皮筋。
class ShellSidebarScope extends InheritedWidget {
  const ShellSidebarScope({
    super.key,
    required this.progress,
    required super.child,
  });

  /// 0 = 完全展开（宽度 = `state.sidebarWidth`），1 = 完全收起。
  final double progress;

  /// 取当前进度；不在壳层里（比如单独测某个控件）时按 0（展开）算。
  static double of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<ShellSidebarScope>()
          ?.progress ??
      0;

  /// The visible edge of the glass column, shared by the header and body.
  static double visibleWidth(BuildContext context, double width) =>
      DwoMetrics.snapToPixel(
        width * (1 - of(context)),
        MediaQuery.devicePixelRatioOf(context),
      );

  @override
  bool updateShouldNotify(ShellSidebarScope oldWidget) =>
      oldWidget.progress != progress;
}

/// 把 `sidebarHidden` 的变化跑成 0 → 1 的动画，用 [ShellSidebarScope] 透下去。
///
/// 侧栏和 Titlebar 的 Search Area 读的是同一个进度，所以过渡过程中两块也一直
/// 对齐（不会各动各的）。
class ShellSidebarTransition extends ConsumerStatefulWidget {
  const ShellSidebarTransition({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<ShellSidebarTransition> createState() =>
      _ShellSidebarTransitionState();
}

class _ShellSidebarTransitionState extends ConsumerState<ShellSidebarTransition>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _progress;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: DwoMetrics.shellSidebarAnimDuration,
      // 一开始就是收起态（比如热重载之后）时不补动画。
      value: ref.read(shellControllerProvider).sidebarHidden ? 1 : 0,
    );
    _progress = _controller.drive(CurveTween(curve: Curves.easeOutCubic));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      shellControllerProvider.select((state) => state.sidebarHidden),
      (_, hidden) => hidden ? _controller.forward() : _controller.reverse(),
    );

    return AnimatedBuilder(
      animation: _progress,
      builder: (context, child) =>
          ShellSidebarScope(progress: _progress.value, child: child!),
      child: widget.child,
    );
  }
}
