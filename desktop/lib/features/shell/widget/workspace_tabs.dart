import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../model/workspace.dart';
import '../state/shell_controller.dart';
import 'shell_sidebar_transition.dart';
import 'shell_titlebar.dart';

class WorkspaceIcon extends StatelessWidget {
  const WorkspaceIcon(this.page, {super.key, this.size = 16, this.color});
  final WorkspacePage page;
  final double size;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final ink = color ?? context.dwo.textSecondary;
    if (page == WorkspacePage.launcher) {
      return CustomPaint(size: Size.square(size), painter: _Windows(ink));
    }
    return Icon(
      switch (page) {
        WorkspacePage.timeline => FLucideIcons.route,
        WorkspacePage.changes => FLucideIcons.fileDiff,
        WorkspacePage.outputs => FLucideIcons.packageOpen,
        WorkspacePage.agent => FLucideIcons.bot,
        WorkspacePage.terminal => FLucideIcons.squareTerminal,
        WorkspacePage.btw => FLucideIcons.messageCircleQuestionMark,
        WorkspacePage.openui => FLucideIcons.blocks,
        WorkspacePage.folder => FLucideIcons.folder,
        _ => FLucideIcons.fileText,
      },
      color: ink,
      size: size,
    );
  }
}

class _Windows extends CustomPainter {
  const _Windows(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.9
      ..color = color;
    canvas.drawPath(
      Path()
        ..moveTo(4, 16)
        ..quadraticBezierTo(2, 16, 2, 14)
        ..lineTo(2, 5)
        ..quadraticBezierTo(2, 3, 4, 3)
        ..lineTo(15, 3)
        ..quadraticBezierTo(17, 3, 17, 5),
      pen,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(7, 8, 22, 21),
        const Radius.circular(2),
      ),
      pen,
    );
    canvas.drawLine(const Offset(7, 12), const Offset(22, 12), pen);
  }

  @override
  bool shouldRepaint(_Windows oldDelegate) => color != oldDelegate.color;
}

/// Snap the first edge once, then add the same whole-pixel gap as the frame.
/// Rounding the halves separately can add a pixel when the gap is odd.
({Rect first, Rect second, double offset}) workspaceSplitBounds(
  WorkspaceSplit split,
  Rect bounds,
  double dpr,
) {
  final horizontal = split.horizontal;
  final span = horizontal ? bounds.width : bounds.height;
  final offset = splitOffset(split, span);
  final gap = math.min(
    DwoMetrics.shellFrameInset(dpr),
    2 * math.min(offset, span - offset),
  );
  final start = DwoMetrics.snapToPixel(
    offset - gap / 2,
    dpr,
  ).clamp(0.0, span - gap).toDouble();
  final x = bounds.left + start;
  final y = bounds.top + start;
  return (
    first: Rect.fromLTRB(
      bounds.left,
      bounds.top,
      horizontal ? x : bounds.right,
      horizontal ? bounds.bottom : y,
    ),
    second: Rect.fromLTRB(
      horizontal ? x + gap : bounds.left,
      horizontal ? bounds.top : y + gap,
      bounds.right,
      bounds.bottom,
    ),
    offset: start + gap / 2,
  );
}

Iterable<(WorkspaceGroup, Rect)> _topFrames(
  WorkspaceNode node,
  Rect rect,
  double dpr,
) sync* {
  if (node is WorkspaceGroup) {
    yield (node, rect);
    return;
  }
  final split = node as WorkspaceSplit;
  if (!split.horizontal) {
    yield* _topFrames(split.first, rect, dpr);
    return;
  }
  final panes = workspaceSplitBounds(split, rect, dpr);
  yield* _topFrames(split.first, panes.first, dpr);
  yield* _topFrames(split.second, panes.second, dpr);
}

/// Clip just the background, leaving window drag and tab drop targets intact.
class WorkspaceHeaderClipper extends CustomClipper<Path> {
  const WorkspaceHeaderClipper(this.root, this.dpr);
  final WorkspaceNode root;
  final double dpr;

  @override
  Path getClip(Size size) {
    final path = Path();
    for (final (_, rect) in _topFrames(root, Offset.zero & size, dpr)) {
      path.addRSuperellipse(
        BorderRadius.only(
          topLeft: DwoMetrics.shellFrameCorner,
          topRight: rect.right == size.width
              ? Radius.zero
              : DwoMetrics.shellFrameCorner,
        ).toRSuperellipse(rect),
      );
    }
    return path;
  }

  @override
  bool shouldReclip(WorkspaceHeaderClipper oldClipper) =>
      oldClipper.root != root || oldClipper.dpr != dpr;
}

class WorkspaceTopBars extends ConsumerWidget {
  const WorkspaceTopBars({
    super.key,
    required this.gapKey,
    required this.macInset,
    required this.onGeometryChanged,
  });
  final Key gapKey;
  final double macInset;
  final VoidCallback onGeometryChanged;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final root = ref.watch(shellControllerProvider.select((s) => s.workspace));
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final progress = ShellSidebarScope.of(context);
    final leading =
        progress * (DwoMetrics.shellSidebarToggleWidth(progress) + macInset);
    final controls = defaultTargetPlatform == TargetPlatform.macOS
        ? 0.0
        : 3 * DwoMetrics.windowControlWidth;
    return LayoutBuilder(
      builder: (context, c) {
        onGeometryChanged();
        final bars = <Widget>[];
        final area = Rect.fromLTWH(
          0,
          0,
          c.maxWidth + leading + controls,
          c.maxHeight,
        );
        for (final (group, rect) in _topFrames(root, area, dpr)) {
          final x = math.max(0.0, rect.left - leading);
          final end = math.min(c.maxWidth, rect.right - leading);
          if (end <= x) continue;
          bars.add(
            Positioned(
              left: x,
              width: end - x,
              top: 0,
              bottom: 0,
              child: WorkspaceTabs(
                group: group,
                gapKey: x == 0 ? gapKey : null,
                macInset: macInset,
                onGeometryChanged: onGeometryChanged,
              ),
            ),
          );
        }
        return Stack(children: bars);
      },
    );
  }
}

class WorkspaceDrag {
  final targets =
      <Object, ({String group, Dock side, int? index})? Function(Offset?)>{};
  String? source;
  String? tab;
  bool dismissed = false;
  ({String group, Dock side, int? index})? drop;

  // ReorderableListView only tracks the horizontal axis. The workspace
  // feedback uses the same pointer as the existing dock targets.
  final floating = ValueNotifier(false);
  OverlayEntry? _feedback;
  Offset _pointer = Offset.zero;
  Rect? _strip;

  void start(
    String group,
    String id, {
    required OverlayState overlay,
    required Rect? strip,
    required Widget feedback,
  }) {
    finish();
    dismissed = false;
    source = group;
    tab = id;
    _strip = strip;
    _feedback = OverlayEntry(
      builder: (context) {
        if (!floating.value) return const SizedBox.shrink();
        final box = overlay.context.findRenderObject() as RenderBox;
        return Positioned.fill(
          child: IgnorePointer(
            child: ExcludeSemantics(
              child: CustomSingleChildLayout(
                delegate: _TabFeedbackLayout(box.globalToLocal(_pointer)),
                child: feedback,
              ),
            ),
          ),
        );
      },
    );
    overlay.insert(_feedback!);
    HardwareKeyboard.instance.addHandler(key);
  }

  bool key(KeyEvent e) {
    if (e.logicalKey != LogicalKeyboardKey.escape) return false;
    dismissed = true;
    finish();
    return true;
  }

  void move(Offset? p) {
    if (p != null) {
      _pointer = p;
      // 横向滑到单栏两端时保留原有的边缘滚动。分屏的相邻栏可能等高。
      final strip = _strip;
      final show = strip == null || p.dy < strip.top || p.dy >= strip.bottom;
      if (show || floating.value) {
        floating.value = show;
        _feedback?.markNeedsBuild();
      }
    }
    drop = null;
    for (final entry in targets.values) {
      final candidate = entry(p);
      if (candidate != null) drop = candidate;
    }
  }

  void finish() {
    if (source == null) return;
    HardwareKeyboard.instance.removeHandler(key);
    _feedback?.remove();
    _feedback?.dispose();
    _feedback = null;
    floating.value = false;
    source = null;
    tab = null;
    move(null);
  }
}

/// 拖动时让指针落在胶囊中心，只有触及窗口边缘时才限制位置。
class _TabFeedbackLayout extends SingleChildLayoutDelegate {
  const _TabFeedbackLayout(this.pointer);
  final Offset pointer;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    const margin = 6.0;
    final origin = pointer - childSize.center(Offset.zero);
    return Offset(
      origin.dx.clamp(
        margin,
        math.max(margin, size.width - childSize.width - margin),
      ),
      origin.dy.clamp(
        margin,
        math.max(margin, size.height - childSize.height - margin),
      ),
    );
  }

  @override
  bool shouldRelayout(_TabFeedbackLayout oldDelegate) =>
      pointer != oldDelegate.pointer;
}

final workspaceDragProvider = Provider<WorkspaceDrag>((ref) {
  final drag = WorkspaceDrag();
  ref.onDispose(() {
    drag.finish();
    drag.floating.dispose();
  });
  return drag;
});

class WorkspaceTabs extends StatelessWidget {
  const WorkspaceTabs({
    super.key,
    required this.group,
    this.gapKey,
    this.macInset = 0,
    this.onGeometryChanged,
  });
  final WorkspaceGroup group;
  final Key? gapKey;
  final double macInset;
  final VoidCallback? onGeometryChanged;
  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: GroupTabStrip(
          key: ValueKey(group.id),
          group: group,
          gapKey: gapKey,
          macTrafficInset: macInset,
          onGeometryChanged: onGeometryChanged ?? _noop,
        ),
      ),
    ],
  );
  static void _noop() {}
}
