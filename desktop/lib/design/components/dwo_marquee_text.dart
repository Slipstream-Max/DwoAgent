import 'package:flutter/widgets.dart';

/// 悬停时来回滚动的单行文字。
///
/// 设计稿里的模型名 / 分支名都是单行、不换行的；名字比容器长的时候，
/// 不悬停就正常省略号截断，鼠标移上去才滚动（滚一轮 → 停一下 → 再来一轮）。
/// 文字放得下时它就是一段普通 [Text]，不会常驻动画控制器。
class DwoMarqueeText extends StatefulWidget {
  const DwoMarqueeText({
    super.key,
    required this.text,
    required this.style,
    this.gap = 40,
    this.speed = 32,
    this.pause = const Duration(milliseconds: 700),
  });

  final String text;
  final TextStyle style;

  /// 首尾两份文字之间的空档。
  final double gap;

  /// 每秒滚过的逻辑像素。
  final double speed;

  /// 滚完一轮后停留的时间。
  final Duration pause;

  @override
  State<DwoMarqueeText> createState() => _DwoMarqueeTextState();
}

class _DwoMarqueeTextState extends State<DwoMarqueeText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this);

  bool _hovered = false;

  /// 当前这一轮的文字宽度与「停顿时长占比」，滚动时按它们换算位移。
  double _travel = 0;
  double _pauseFraction = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _measure(double available) {
    final painter = TextPainter(
      text: TextSpan(text: widget.text, style: widget.style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final width = painter.width;
    painter.dispose();
    if (width <= available || available <= 0) {
      _travel = 0;
      _controller.stop();
      return;
    }
    final travel = width + widget.gap;
    final run = Duration(
      milliseconds: (travel / widget.speed * 1000).round().clamp(200, 20000),
    );
    final total = widget.pause + run;
    _travel = travel;
    _pauseFraction = widget.pause.inMilliseconds / total.inMilliseconds;
    if (_controller.duration != total) _controller.duration = total;
  }

  void _setHovered(bool value) {
    if (_hovered == value) return;
    setState(() => _hovered = value);
    if (value && _travel > 0) {
      _controller.repeat();
    } else if (!value) {
      _controller.stop();
      _controller.value = 0;
    }
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => _setHovered(true),
    onExit: (_) => _setHovered(false),
    child: LayoutBuilder(
      builder: (context, constraints) {
        _measure(constraints.maxWidth);
        if (_travel <= 0 || !_hovered) {
          return Text(
            widget.text,
            style: widget.style,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          );
        }
        return ClipRect(
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, child) {
              final value = _controller.value;
              final offset = value <= _pauseFraction
                  ? 0.0
                  : -_travel *
                        ((value - _pauseFraction) / (1 - _pauseFraction));
              return Transform.translate(
                offset: Offset(offset, 0),
                child: child,
              );
            },
            child: OverflowBox(
              alignment: Alignment.centerLeft,
              maxWidth: double.infinity,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(widget.text, style: widget.style, maxLines: 1),
                  SizedBox(width: widget.gap),
                  Text(widget.text, style: widget.style, maxLines: 1),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}
