import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/tokens/dwo_metrics.dart';
import '../model/shell_models.dart';
import '../state/shell_controller.dart';
import '../widget/shell_overlay_scope.dart';
import 'context_popup.dart';
import 'model_popup.dart';
import 'policy_popup.dart';
import 'device_menu_popup.dart';
import 'picker_popup.dart';
import 'project_menu_popup.dart';
import 'session_menu_popup.dart';

/// 面板宽度（设计稿：用户菜单 / 策略 / 模型）。
double shellPopupWidth(ShellPopup popup) => switch (popup) {
  ShellPopup.userMenu => DwoMetrics.shellPopupUserWidth,
  ShellPopup.policy => DwoMetrics.shellPopupPolicyWidth,
  ShellPopup.model => DwoMetrics.shellModelPanelWidth,
  ShellPopup.context => DwoMetrics.shellPopupContextWidth,
  ShellPopup.projectPicker => DwoMetrics.shellPopupPickerWidth,
  ShellPopup.sectionPicker => DwoMetrics.shellPopupPickerWidth,
  ShellPopup.projectMenu => DwoMetrics.menuWidth,
  ShellPopup.sessionMenu => DwoMetrics.menuWidth,
  ShellPopup.none => 0,
};

/// 浮层横向怎么对到触发控件：默认按锚点所在半屏贴左 / 贴右。
/// 上下文那圈环要**对准中线**弹 —— 面板比环宽得多，贴右缘会让整块偏左。
bool shellPopupCentersOnAnchor(ShellPopup popup) => popup == ShellPopup.context;

/// 右键 / `⋯` 菜单默认从锚点**下方**展开（下面真放不下才翻上去）。
///
/// 普通浮层（状态栏 / 页脚）还是优先往上弹 —— 它们贴在窗口底部，
/// 往下没有空间。
bool shellPopupDropsDown(ShellPopup popup) =>
    popup == ShellPopup.projectMenu || popup == ShellPopup.sessionMenu;

/// 壳层浮层宿主：同一时刻只画一个面板。
///
/// 面板贴着它**自己的**触发控件：普通浮层往上弹，右键 / `⋯` 菜单从下方
/// 展开（[shellPopupDropsDown]），缝统一是 [DwoMetrics.shellPopupGap]。
/// 横向按锚点所在半屏贴左或贴右，再夹进窗口内。点别处会先吃掉这一次
/// 点击再收起（标准菜单行为）。
class ShellPopupLayer extends ConsumerStatefulWidget {
  const ShellPopupLayer({super.key});

  @override
  ConsumerState<ShellPopupLayer> createState() => _ShellPopupLayerState();
}

class _ShellPopupLayerState extends ConsumerState<ShellPopupLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _animation = AnimationController(
    vsync: this,
    duration: DwoMetrics.shellPopupInDuration,
    reverseDuration: DwoMetrics.shellPopupOutDuration,
  );

  /// 正在画的那个锚点；收起动画播完才置空。
  ShellPopupAnchor? _shown;

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(shellControllerProvider.select((s) => s.popup), (_, next) {
      if (next != null) {
        // 换内容不重播动画；从关闭态或淡出途中打开则顺滑淡入。
        final wasClosed = _shown == null;
        final wasReversing = _animation.status == AnimationStatus.reverse;
        setState(() => _shown = next);
        if (wasClosed) {
          _animation.forward(from: 0);
        } else if (wasReversing) {
          _animation.forward();
        }
      } else {
        _animation.reverse().whenComplete(() {
          if (mounted && ref.read(shellControllerProvider).popup == null) {
            setState(() => _shown = null);
          }
        });
      }
    });

    final anchor = _shown;
    final closing =
        ref.watch(shellControllerProvider.select((s) => s.popup)) == null;

    return Positioned.fill(
      child: anchor == null
          ? const SizedBox.shrink()
          : LayoutBuilder(
              builder: (context, constraints) {
                final rect = anchor.rect;
                final width = shellPopupWidth(anchor.popup);
                final margin = DwoMetrics.shellPopupMargin;
                final dropDown = shellPopupDropsDown(anchor.popup);

                return IgnorePointer(
                  ignoring: closing,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: GestureDetector(
                          excludeFromSemantics: true,
                          behavior: HitTestBehavior.opaque,
                          onTap: () => ref
                              .read(shellControllerProvider.notifier)
                              .closePopup(),
                        ),
                      ),
                      Positioned.fill(
                        child: CustomSingleChildLayout(
                          delegate: _PopupPlacement(
                            rect: rect,
                            margin: margin,
                            width: width,
                            gap: DwoMetrics.shellPopupGap,
                            center: shellPopupCentersOnAnchor(anchor.popup),
                            dropDown: dropDown,
                            alignEnd: anchor.alignEnd,
                            alignRight: anchor.alignRight,
                          ),
                          child: AnimatedBuilder(
                            animation: _animation,
                            builder: (context, child) => Opacity(
                              opacity: _animation.value.clamp(0, 1),
                              child: Transform.translate(
                                offset: Offset(
                                  0,
                                  8 *
                                      (1 -
                                          Curves.easeOutCubic.transform(
                                            _animation.value,
                                          )),
                                ),
                                child: child,
                              ),
                            ),
                            child: ShellOverlayScope(
                              key: ValueKey(anchor.popup),
                              onDismiss: () => ref
                                  .read(shellControllerProvider.notifier)
                                  .closePopup(),
                              child: _panelFor(anchor.popup),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }

  Widget _panelFor(ShellPopup popup) => switch (popup) {
    ShellPopup.userMenu => const DeviceMenuPopup(),
    ShellPopup.policy => const PolicyPopup(),
    ShellPopup.model => const ModelPopup(),
    ShellPopup.context => const ContextPopup(),
    ShellPopup.projectPicker => const ProjectPickerPopup(),
    ShellPopup.sectionPicker => const SectionPickerPopup(),
    ShellPopup.projectMenu => const ProjectMenuPopup(),
    ShellPopup.sessionMenu => const SessionMenuPopup(),
    ShellPopup.none => const SizedBox.shrink(),
  };
}

/// 面板的落位：
///
/// * 普通浮层：上方放得下就往上弹（底边离触发控件上沿 [gap]），
///   上方不够就翻到下面去；
/// * [dropDown]（右键 / `⋯` 菜单）：优先从下方展开（顶边离锚点下沿 [gap]），
///   下面真放不下才翻上去；
/// * 横向按锚点所在半屏贴左或贴右（[center] 时对准锚点中线，
///   [alignEnd] 时右缘对齐 [alignRight] / 锚点右缘），最后夹进窗口内。
///
/// 面板高度只有布局时才知道，所以必须在这里量。
class _PopupPlacement extends SingleChildLayoutDelegate {
  const _PopupPlacement({
    required this.rect,
    required this.margin,
    required this.width,
    required this.gap,
    required this.center,
    required this.dropDown,
    required this.alignEnd,
    required this.alignRight,
  });

  final Rect rect;
  final double margin;
  final double width;
  final double gap;

  /// 对准 [rect] 的中线摆（而不是贴左 / 贴右缘）。
  final bool center;

  /// 优先从锚点下方展开。
  final bool dropDown;

  /// 右缘对齐 [alignRight]（null 时用 [rect] 的右缘）。
  final bool alignEnd;

  /// [alignEnd] 时要对齐的 x；null 时用 [rect].right。
  final double? alignRight;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        maxWidth: width,
        maxHeight: math.max(120.0, constraints.maxHeight - margin * 2),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final aboveTop = rect.top - gap - childSize.height;
    final belowTop = rect.bottom + gap;
    final aboveFits = aboveTop >= margin;
    final belowFits = belowTop + childSize.height <= size.height - margin;
    // 菜单优先下方，普通浮层优先上方；两边都放不下时各按自己的偏好，
    // 最后再 clamp 进窗口。
    final useBelow = dropDown
        ? (belowFits || !aboveFits)
        : (!aboveFits && belowFits);
    final top = useBelow ? belowTop : aboveTop;
    final left = center
        ? rect.center.dx - childSize.width / 2
        : alignEnd
        ? (alignRight ?? rect.right) - childSize.width
        : rect.center.dx > size.width / 2
        ? rect.right - childSize.width
        : rect.left;
    return Offset(
      left.clamp(
        margin,
        math.max(margin, size.width - childSize.width - margin),
      ),
      top.clamp(
        margin,
        math.max(margin, size.height - childSize.height - margin),
      ),
    );
  }

  @override
  bool shouldRelayout(_PopupPlacement oldDelegate) =>
      oldDelegate.rect != rect ||
      oldDelegate.margin != margin ||
      oldDelegate.width != width ||
      oldDelegate.gap != gap ||
      oldDelegate.center != center ||
      oldDelegate.dropDown != dropDown ||
      oldDelegate.alignEnd != alignEnd ||
      oldDelegate.alignRight != alignRight;
}
