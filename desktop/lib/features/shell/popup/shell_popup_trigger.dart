import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/components/dwo_action.dart';
import '../model/shell_models.dart';
import '../state/composer_state.dart' show composerTargetTabProvider;
import '../state/shell_controller.dart';

/// 触发控件的当前状态，交给 [ShellTriggerBuilder] 决定外观。
class ShellTriggerState {
  const ShellTriggerState({required this.hovered, required this.open});

  final bool hovered;

  /// 这个控件的浮层是不是正开着（用来把箭头翻下去）。
  final bool open;
}

typedef ShellTriggerBuilder = Widget Function(
  BuildContext context,
  ShellTriggerState state,
);

/// 把任意控件接成浮层锚点。
///
/// 点一下记下它在窗口坐标系里的矩形，再交给浮层宿主 —— 浮层是贴着这个
/// 矩形往上弹的，所以每个浮层都长在它自己的触发控件上。
/// 打开另一个浮层会把当前这个挤掉（壳层里浮层互斥）。
class ShellPopupTrigger extends ConsumerStatefulWidget {
  const ShellPopupTrigger({
    super.key,
    required this.popup,
    required this.builder,
    this.semanticLabel,
  });

  final ShellPopup popup;
  final String? semanticLabel;
  final ShellTriggerBuilder builder;

  @override
  ConsumerState<ShellPopupTrigger> createState() => _ShellPopupTriggerState();
}

class _ShellPopupTriggerState extends ConsumerState<ShellPopupTrigger> {
  final GlobalKey _anchorKey = GlobalKey();

  bool _hovered = false;

  void _toggle() {
    final box = _anchorKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    final controller = ref.read(shellControllerProvider.notifier);
    // Keyboard and accessibility actions do not send a pointer-down event.
    // In split view, apply the popup to the pane containing this trigger.
    final tabId = ref.read(composerTargetTabProvider);
    if (tabId != null &&
        tabId != ref.read(shellControllerProvider).activeTabId) {
      controller.selectTab(tabId);
    }
    controller.togglePopup(widget.popup, rect);
  }

  @override
  Widget build(BuildContext context) {
    final open = ref.watch(
      shellControllerProvider.select(
        (state) => state.popup?.popup == widget.popup,
      ),
    );

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: DwoAction(
        label: widget.semanticLabel,
        expanded: open,
        onPressed: _toggle,
        child: KeyedSubtree(
          key: _anchorKey,
          child: widget.builder(
            context,
            ShellTriggerState(hovered: _hovered, open: open),
          ),
        ),
      ),
    );
  }
}
