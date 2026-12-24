import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/dwo_theme.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../state/composer_state.dart';

/// 从外面（资源管理器）把文件拖进来：**投放区就是输入条这一块**，拖到别处不算。
///
/// 提示也画在输入条自己的范围里（一圈 accent 描边 + 一句话），不铺全屏 —— 越出输入条
/// 那一格都不该有东西冒出来。
///
/// Windows 那边是 OLE 的 drop target（`desktop_drop` 注册的）—— 跟 `pasteboard`
/// 一样是原生插件，**加了插件必须整个重跑 App**，热重载 / 热重启都不认。
class ComposerDropTarget extends ConsumerStatefulWidget {
  const ComposerDropTarget({super.key, required this.child, this.onDropPaths});

  final Widget child;
  final ValueChanged<List<String>>? onDropPaths;

  @override
  ConsumerState<ComposerDropTarget> createState() => _ComposerDropTargetState();
}

class _ComposerDropTargetState extends ConsumerState<ComposerDropTarget> {
  var _hovering = false;

  @override
  Widget build(BuildContext context) => DropTarget(
    onDragEntered: (_) => setState(() => _hovering = true),
    onDragExited: (_) => setState(() => _hovering = false),
    onDragDone: (details) {
      setState(() => _hovering = false);
      final paths = [for (final file in details.files) file.path];
      if (paths.isEmpty) return;
      if (widget.onDropPaths case final onDropPaths?) {
        onDropPaths(paths);
      } else {
        ref.read(composerProvider.notifier).attachPaths(paths);
      }
    },
    child: Stack(
      children: [
        widget.child,
        if (_hovering) const Positioned.fill(child: _DropFrame()),
      ],
    ),
  );
}

/// 拖着东西悬在输入条上时那一圈：accent 描边 + 「松手就挂到输入条上」。
class _DropFrame extends StatelessWidget {
  const _DropFrame();

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: dwo.accent.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(DwoMetrics.shellComposerRadius),
          border: Border.all(color: dwo.accent, width: 1.5),
        ),
        child: Center(
          child: Container(
            padding: DwoMetrics.shellDropHintPadding,
            decoration: BoxDecoration(
              color: dwo.menu,
              borderRadius: BorderRadius.circular(
                DwoMetrics.shellDropHintRadius,
              ),
              border: Border.all(color: dwo.borderSoft),
            ),
            child: Text(
              context.tr('松手就挂到输入条上'),
              style: DwoText.shellAttachName.copyWith(color: dwo.textPrimary),
            ),
          ),
        ),
      ),
    );
  }
}
