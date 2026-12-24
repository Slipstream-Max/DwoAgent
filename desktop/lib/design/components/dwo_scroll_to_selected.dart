import 'dart:async';

import 'package:flutter/widgets.dart';

/// 列表第一次摆好（以及选中项换人）之后，把选中项滚进视口。
///
/// 模型选择器那种「点开就该停在当前项」的列表用它：等第一帧布局完成再
/// `Scrollable.ensureVisible`，直接跳到 [alignment] 指定的位置（默认居中），
/// 不做动画 —— 面板出现时位置已经对了，不会先闪一下顶部再滚下来。
class DwoScrollToSelected extends StatefulWidget {
  const DwoScrollToSelected({
    super.key,
    required this.selectedKey,
    required this.selected,
    required this.child,
    this.alignment = 0.5,
  });

  /// 挂在选中项上的 key；筛选后选中项不在树里时什么都不做。
  final GlobalKey selectedKey;

  /// 当前选中的值（模型 id 等）；换人时再对一次位。
  final Object? selected;

  final Widget child;

  /// 0 = 贴视口顶边，1 = 贴底边，0.5 = 居中。
  final double alignment;

  @override
  State<DwoScrollToSelected> createState() => _DwoScrollToSelectedState();
}

class _DwoScrollToSelectedState extends State<DwoScrollToSelected> {
  @override
  void initState() {
    super.initState();
    _reveal();
  }

  @override
  void didUpdateWidget(covariant DwoScrollToSelected oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) _reveal();
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = widget.selectedKey.currentContext;
      if (target == null) return;
      unawaited(
        Scrollable.ensureVisible(
          target,
          alignment: widget.alignment,
          duration: Duration.zero,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
