import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// 滚动列表**两端**的渐隐过渡（默认纵向，也支持横向）。
///
/// 做法是在列表上面盖两条「[fadeColor] → 透明」的渐变（两端各一条）。
/// 列表背后是纯色时，这跟「把内容做成渐隐遮罩」在数学上是同一回事，但：
/// - 不用 `ShaderMask`，少一层 `saveLayer`（每帧少一次合成）；
/// - 强度是 0 时整条渐变都是全透明的 —— 静止的列表**一个像素都不会被动到**
///   （`ShaderMask` 那层合成会让黄金图整体位移 ±1）。
///
/// 强度跟「这一端还藏着多少内容」连续走：
/// - 正贴着这一端（没有藏起来的）强度是 0 —— 渐变全透明，等于没有；
/// - 往后滚多少就渐隐多少，滚满 [edgeFade] 到顶（再往后不再加深）。
///
/// 于是滑到端头时渐隐是**收**掉的，不会在越过 `maxScrollExtent` 的那一帧
/// "啪" 地关掉。
///
/// 强度由 [`ScrollMetricsNotification`] / [`ScrollNotification`] 推着走，
/// 两个都听：前者管「内容 / 视口尺寸变了」，后者管手势与惯性滚动。
///
/// [fadeColor] 传 `null` 走**遮罩**模式（`ShaderMask` + `dstIn`）：背景不是
/// 纯色（比如半透明的玻璃弹窗）时用这条 —— 不用猜底色，直接把内容淡出。
/// 两端的强度算法与上面完全一致。
class DwoScrollFade extends StatefulWidget {
  const DwoScrollFade({
    super.key,
    required this.child,
    this.fadeColor,
    this.edgeFade = 28,
    this.axis = Axis.vertical,
    this.fadeStart = true,
    this.startInset = 0,
  });

  /// 列表本体（一般是 `ClipRect` + `SingleChildScrollView` 那套）。
  final Widget child;

  /// 列表**背后**的底色 —— 盖上去的渐变用它。
  ///
  /// 必须跟真正垫在列表下面的颜色一致（侧栏里就是 `dwo.chrome`），不然
  /// 渐隐区会显出一块对不上的色斑。
  /// `null` = 遮罩模式（[ShaderMask]），适合背景不是纯色的地方。
  final Color? fadeColor;

  /// 两端渐隐的宽度。
  final double edgeFade;

  /// 滚动方向：侧栏 / 任务详情是纵向，标题栏 Tab 条是横向。
  final Axis axis;

  /// 顶端是否渐隐。若列表顶部有吸顶组头，把 [startInset] 设成组头高度，
  /// 渐隐会从组头下缘开始，不会把组头一起吃掉。
  final bool fadeStart;

  /// 顶端渐隐从这个位置开始（一般是吸顶组头的高度）：这一段以上保持
  /// 不透明，只淡它下面的内容。默认 0 = 从顶边开始。
  final double startInset;

  /// 某一端的渐隐强度 = 这一端藏起来的内容 / [edgeFade]，夹在 0–1。
  static double edgeStrength({
    required double hidden,
    required double edgeFade,
  }) => edgeFade <= 0 ? 0 : (hidden / edgeFade).clamp(0.0, 1.0);

  /// 两端渐隐合用的渐变：端头是 [fadeColor]、透明度各随两端的强度，
  /// 到 [edgeFade] 处淡到全透明，中间什么都不盖。
  ///
  /// 两端渐隐各占 [edgeFade] 宽；视口窄到装不下两段时各收一半（别让两段
  /// 叠在一起、把中间也啃掉）。
  static LinearGradient edgeGradient({
    required double extent,
    required double edgeFade,
    required double startStrength,
    required double endStrength,
    required Color fadeColor,
    double startInset = 0,
    Axis axis = Axis.vertical,
  }) {
    final clear = fadeColor.withValues(alpha: 0);
    if (extent <= 0 ||
        edgeFade <= 0 ||
        (startStrength <= 0 && endStrength <= 0)) {
      return LinearGradient(colors: [clear, clear]);
    }
    final vertical = axis == Axis.vertical;
    final begin = vertical ? Alignment.topCenter : Alignment.centerLeft;
    final end = vertical ? Alignment.bottomCenter : Alignment.centerRight;
    final inset = startInset.clamp(0.0, extent);
    if (inset <= 0) {
      final zone = math.min(edgeFade, extent / 2);
      return LinearGradient(
        begin: begin,
        end: end,
        colors: [
          fadeColor.withValues(alpha: startStrength),
          clear,
          clear,
          fadeColor.withValues(alpha: endStrength),
        ],
        stops: [0, zone / extent, 1 - zone / extent, 1],
      );
    }

    // 吸顶条那一段不盖（overlay 全透明），从它下缘才开始渐隐。
    final zone = math.min(edgeFade, (extent - inset) / 2);
    if (zone <= 0) return LinearGradient(colors: [clear, clear]);
    final topEnd = inset + zone;
    final bottomStart = extent - zone;
    // 组头那一段必须是一整块透明/实底；36 到 37 只隔 1px，从这里才开始淡。
    final fadeStart = math.min(inset + 1, topEnd);
    return LinearGradient(
      begin: begin,
      end: end,
      colors: [
        clear,
        clear,
        fadeColor.withValues(alpha: startStrength),
        clear,
        clear,
        fadeColor.withValues(alpha: endStrength),
      ],
      stops: [
        0,
        inset / extent,
        fadeStart / extent,
        topEnd / extent,
        bottomStart / extent,
        1,
      ],
    );
  }

  /// 遮罩模式的渐变：颜色恒为黑，**alpha = 1 − 强度**（强度 0 时全不透明，
  /// 等于没盖；强度 1 时端头全透明，内容淡出）。
  static LinearGradient edgeMaskGradient({
    required double extent,
    required double edgeFade,
    required double startStrength,
    required double endStrength,
    double startInset = 0,
    Axis axis = Axis.vertical,
  }) {
    const solid = Color(0xFF000000);
    if (extent <= 0 ||
        edgeFade <= 0 ||
        (startStrength <= 0 && endStrength <= 0)) {
      return const LinearGradient(colors: [solid, solid]);
    }
    final vertical = axis == Axis.vertical;
    final begin = vertical ? Alignment.topCenter : Alignment.centerLeft;
    final end = vertical ? Alignment.bottomCenter : Alignment.centerRight;
    final inset = startInset.clamp(0.0, extent);
    if (inset <= 0) {
      final zone = math.min(edgeFade, extent / 2);
      return LinearGradient(
        begin: begin,
        end: end,
        colors: [
          solid.withValues(alpha: 1 - startStrength),
          solid,
          solid,
          solid.withValues(alpha: 1 - endStrength),
        ],
        stops: [0, zone / extent, 1 - zone / extent, 1],
      );
    }

    // 吸顶条那一段保持全不透明；从它下缘才开始把内容淡出。
    final zone = math.min(edgeFade, (extent - inset) / 2);
    if (zone <= 0) return const LinearGradient(colors: [solid, solid]);
    final topEnd = inset + zone;
    final bottomStart = extent - zone;
    final fadeStart = math.min(inset + 1, topEnd);
    return LinearGradient(
      begin: begin,
      end: end,
      colors: [
        solid,
        solid,
        solid.withValues(alpha: 1 - startStrength),
        solid,
        solid,
        solid.withValues(alpha: 1 - endStrength),
      ],
      stops: [
        0,
        inset / extent,
        fadeStart / extent,
        topEnd / extent,
        bottomStart / extent,
        1,
      ],
    );
  }

  @override
  State<DwoScrollFade> createState() => _DwoScrollFadeState();
}

class _DwoScrollFadeState extends State<DwoScrollFade> {
  /// 两端当前的渐隐强度（0 = 不渐隐）。
  double _start = 0;
  double _end = 0;
  ScrollMetrics? _pendingMetrics;

  void _syncEdges(ScrollMetrics metrics) {
    // 窗口连续缩放时，滚动位置的修正可能在 viewport 布局期间发出通知。
    // 合并同一帧中的修正，布局结束后再更新渐隐。
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_pendingMetrics == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final pending = _pendingMetrics;
          _pendingMetrics = null;
          if (mounted && pending != null) _syncEdges(pending);
        });
      }
      _pendingMetrics = metrics;
      return;
    }
    // A reversed chat group starts at the bottom. Fade the physical edge
    // where more messages are hidden, including when the offset is zero.
    final reverse = axisDirectionIsReversed(metrics.axisDirection);
    final start = widget.fadeStart
        ? DwoScrollFade.edgeStrength(
            hidden: reverse ? metrics.extentAfter : metrics.extentBefore,
            edgeFade: widget.edgeFade,
          )
        : 0.0;
    final end = DwoScrollFade.edgeStrength(
      hidden: reverse ? metrics.extentBefore : metrics.extentAfter,
      edgeFade: widget.edgeFade,
    );
    if (start == _start && end == _end) return;
    setState(() {
      _start = start;
      _end = end;
    });
  }

  @override
  Widget build(BuildContext context) {
    final fadeColor = widget.fadeColor;
    final horizontal = widget.axis == Axis.horizontal;
    // 侧栏的固定组头现在在滚动列表外面，startInset 不再被侧栏使用；这里
    // 保持原来的二选一，避免滚动中切换 overlay / ShaderMask 重建 Scrollable。
    final body = fadeColor == null
        ? _EdgeMask(
            enabled: _start > 0 || _end > 0,
            shaderCallback: (bounds) => DwoScrollFade.edgeMaskGradient(
              extent: horizontal ? bounds.width : bounds.height,
              edgeFade: widget.edgeFade,
              startStrength: _start,
              endStrength: _end,
              startInset: widget.startInset,
              axis: widget.axis,
            ).createShader(bounds),
            child: widget.child,
          )
        : Stack(
            // 约束原样透给列表：加这一层前后，列表拿到的约束与尺寸完全一样。
            fit: StackFit.passthrough,
            children: [
              widget.child,
              Positioned.fill(
                // 渐隐层不吃指针：被盖住的那半行还是点得到的。
                child: IgnorePointer(
                  child: LayoutBuilder(
                    builder: (context, constraints) => DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: DwoScrollFade.edgeGradient(
                          extent: horizontal
                              ? constraints.maxWidth
                              : constraints.maxHeight,
                          edgeFade: widget.edgeFade,
                          startStrength: _start,
                          endStrength: _end,
                          startInset: widget.startInset,
                          fadeColor: fadeColor,
                          axis: widget.axis,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );

    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        // Nested inputs scroll too. Only the immediate viewport on our axis
        // controls this fade; editable text can notify during its own layout.
        if (notification.depth == 0 &&
            notification.metrics.axis == widget.axis) {
          _syncEdges(notification.metrics);
        }
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.depth == 0 &&
              notification.metrics.axis == widget.axis) {
            _syncEdges(notification.metrics);
          }
          return false;
        },
        child: body,
      ),
    );
  }
}

// An opaque dstIn mask does nothing but still allocates a compositing layer.
// Keep the same child and scroll position when overflow appears/disappears.
class _EdgeMask extends ShaderMask {
  const _EdgeMask({
    required this.enabled,
    required super.shaderCallback,
    required super.child,
  }) : super(blendMode: BlendMode.dstIn);

  final bool enabled;

  @override
  RenderShaderMask createRenderObject(BuildContext context) =>
      _RenderEdgeMask(enabled, shaderCallback: shaderCallback);

  @override
  void updateRenderObject(BuildContext context, RenderShaderMask renderObject) {
    super.updateRenderObject(context, renderObject);
    (renderObject as _RenderEdgeMask).enabled = enabled;
  }
}

class _RenderEdgeMask extends RenderShaderMask {
  _RenderEdgeMask(this._enabled, {required super.shaderCallback})
    : super(blendMode: BlendMode.dstIn);

  bool _enabled;
  set enabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_enabled) {
      super.paint(context, offset);
      return;
    }
    layer = null;
    if (child != null) context.paintChild(child!, offset);
  }
}
