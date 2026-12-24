import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/shell_controller.dart';

/// 侧栏右缘的拖拽把手：8 宽的热区跨在边界上，拖它调侧栏宽。
///
/// **什么都不画**。侧栏和内容之间本来就没有分隔线，所以这儿只管两件事：
/// 换指针形状、改宽度。
///
/// 设计稿里没有这个控件（`05 Collapsed` 只画了收起后的样子），尺寸是自己定的。
class SidebarResizeHandle extends ConsumerStatefulWidget {
  const SidebarResizeHandle({super.key});

  @override
  ConsumerState<SidebarResizeHandle> createState() =>
      _SidebarResizeHandleState();
}

class _SidebarResizeHandleState extends ConsumerState<SidebarResizeHandle> {
  /// 按下时的宽度与指针 x。宽度按「起点 + 总位移」算，不逐帧累加 ——
  /// 累加会漂（每帧都被夹一次、还带着取整误差）。
  double _startWidth = 0;
  double _startX = 0;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.resizeLeftRight,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      // 起点要取「按下」的位置：默认的 `DragStartBehavior.start` 报的是越过
      // slop 之后的位置，那样宽度会比鼠标慢半拍。
      dragStartBehavior: DragStartBehavior.down,
      onHorizontalDragStart: (details) {
        _startWidth = ref.read(shellControllerProvider).sidebarWidth;
        _startX = details.globalPosition.dx;
        // 布局要跟着动，先把浮层收掉（它还挂在旧位置上）。
        ref.read(shellControllerProvider.notifier).closePopup();
      },
      onHorizontalDragUpdate: (details) => ref
          .read(shellControllerProvider.notifier)
          .resizeSidebar(_startWidth + details.globalPosition.dx - _startX),
      child: const SizedBox.expand(),
    ),
  );
}
