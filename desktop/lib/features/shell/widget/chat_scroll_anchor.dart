import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:super_sliver_list/super_sliver_list.dart';

/// Tracks mounted chat turn widgets by index so scroll anchoring and the rail
/// can query currently laid-out items without an external index-scroll package.
class ChatScrollController extends ScrollController {
  ChatScrollController({
    super.initialScrollOffset,
    super.keepScrollOffset,
    this.listController,
  });

  final ListController? listController;
  (int, int)? get visibleRange =>
      listController?.isAttached == true ? listController!.visibleRange : null;
  final Map<int, ChatScrollTagState> tagMap = {};
}

class ChatScrollTag extends StatefulWidget {
  const ChatScrollTag({
    super.key,
    required this.controller,
    required this.index,
    required this.child,
  });

  final ChatScrollController controller;
  final int index;
  final Widget child;

  @override
  State<ChatScrollTag> createState() => ChatScrollTagState();
}

class ChatScrollTagState extends State<ChatScrollTag> {
  @override
  void initState() {
    super.initState();
    widget.controller.tagMap[widget.index] = this;
  }

  @override
  void didUpdateWidget(covariant ChatScrollTag oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        oldWidget.index != widget.index) {
      if (identical(oldWidget.controller.tagMap[oldWidget.index], this)) {
        oldWidget.controller.tagMap.remove(oldWidget.index);
      }
      widget.controller.tagMap[widget.index] = this;
    }
  }

  @override
  void dispose() {
    if (identical(widget.controller.tagMap[widget.index], this)) {
      widget.controller.tagMap.remove(widget.index);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Snapshot immediately before a transcript update. Corrections happen inside
/// layout, keeping an active drag/ballistic scroll alive instead of jumpTo-ing
/// to an offset captured before an asynchronous history request.
class ChatScrollAnchorData {
  const ChatScrollAnchorData(this.target, this.leading, {this.targetIndex});
  final RenderBox target;
  final double leading;
  final int? targetIndex;

  static ChatScrollAnchorData? capture(
    ChatScrollController controller, {
    bool Function(int index)? preferIndex,
    int? Function(int index)? resolveTargetIndex,
  }) {
    if (!controller.hasClients ||
        !controller.position.hasContentDimensions ||
        controller.offset <= 0) {
      return null;
    }
    final top = controller.offset;
    final bottom = top + controller.position.viewportDimension;
    RenderBox? preferredBox;
    int? preferredIndex;
    var preferredOffset = double.infinity;
    RenderBox? fallbackBox;
    int? fallbackIndex;
    var fallbackOffset = double.infinity;
    for (final entry in controller.tagMap.entries) {
      final index = entry.key;
      final box = entry.value.context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) continue;
      final start = viewport.getOffsetToReveal(box, 0).offset;
      if (start >= bottom || start + box.size.height <= top) continue;
      if (preferIndex == null || preferIndex(index)) {
        if (start < preferredOffset) {
          preferredBox = box;
          preferredIndex = index;
          preferredOffset = start;
        }
      } else if (start < fallbackOffset) {
        fallbackBox = box;
        fallbackIndex = index;
        fallbackOffset = start;
      }
    }
    final chosenBox = preferredBox ?? fallbackBox;
    final chosenIndex = preferredIndex ?? fallbackIndex;
    final chosenOffset = preferredBox != null
        ? preferredOffset
        : fallbackOffset;
    if (chosenBox == null || chosenIndex == null) return null;
    final resolvedIndex = resolveTargetIndex != null
        ? resolveTargetIndex(chosenIndex)
        : chosenIndex;
    return ChatScrollAnchorData(
      chosenBox,
      chosenOffset - top,
      targetIndex: resolvedIndex,
    );
  }
}

typedef ChatItemExtentEstimator = double Function(int index, double width);

/// While a large answer is being prepared in the scroll cache, the list uses
/// the row's previous measurement (or its original estimate). Only publish a
/// new measurement when all blocks have been laid out.
class ChatHistoryRow extends SingleChildRenderObjectWidget {
  const ChatHistoryRow({super.key, required this.onSize, required super.child});

  final ValueChanged<Size> onSize;

  /// Called by the answer's LayoutBuilder, after the row's placement is known.
  /// A jump into a partially prepared row finishes it before this frame paints.
  static bool deferOffscreenBlocks(BuildContext context) {
    final row = context.findAncestorRenderObjectOfType<_RenderChatHistoryRow>();
    if (row == null || !row._canDefer) return false;
    row._partial = true;
    return true;
  }

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderChatHistoryRow(onSize);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderChatHistoryRow).onSize = onSize;
  }
}

class _RenderChatHistoryRow extends RenderProxyBox {
  _RenderChatHistoryRow(this.onSize);
  ValueChanged<Size> onSize;
  bool _canDefer = false;
  bool _partial = false;

  @override
  void performLayout() {
    final previous = hasSize ? size.height : null;
    if (previous != null && !_partial) {
      super.performLayout();
      onSize(size);
      return;
    }
    // The sliver wraps its rows in repaint and semantics boundaries. On first
    // insertion only the adjacent row has a layout offset. Use its edge, never
    // a descendant's size or getOffsetToReveal during layout.
    RenderObject row = this;
    while (row.parent is RenderBox) {
      row = row.parent!;
    }
    final list = row.parent;
    final data = row.parentData;
    final anchor = list?.parent;
    if (list is! RenderSliverMultiBoxAdaptor ||
        data is! SliverMultiBoxAdaptorParentData ||
        anchor is! _RenderChatScrollAnchor ||
        anchor.estimateItemExtent == null) {
      super.performLayout();
      onSize(size);
      return;
    }
    final sliver = list.constraints;
    final estimate = anchor.estimateItemExtent!;
    final index = data.index!;
    final before =
        data.previousSibling?.parentData as SliverMultiBoxAdaptorParentData?;
    final after =
        data.nextSibling?.parentData as SliverMultiBoxAdaptorParentData?;
    final start =
        data.layoutOffset ??
        (before?.layoutOffset != null && index > 0
            ? before!.layoutOffset! +
                  estimate(index - 1, sliver.crossAxisExtent)
            : null);
    final end = previous != null && start != null
        ? start + previous
        : after?.layoutOffset;
    final top = sliver.scrollOffset;
    final bottom = top + sliver.remainingPaintExtent;
    const margin = 400.0;
    final wasPartial = _partial;
    _partial = false;
    // A row with an existing offset can also be replacing a placeholder
    // during hydration. Let transcript reflow resolve in its original pass.
    _canDefer =
        anchor._anchor == null &&
        (wasPartial || data.layoutOffset == null) &&
        ((end != null && end < top - margin) ||
            (start != null && start > bottom + margin));
    super.performLayout();
    _canDefer = false;
    if (_partial) {
      final extent = previous ?? estimate(index, sliver.crossAxisExtent);
      size = constraints.constrain(Size(size.width, extent));
    } else {
      if (wasPartial && previous != null && end != null && end <= top) {
        anchor._preparedDelta += size.height - previous;
      }
      onSize(size);
    }
  }
}

class ChatScrollAnchor extends SingleChildRenderObjectWidget {
  const ChatScrollAnchor({
    super.key,
    required this.anchor,
    this.estimateItemExtent,
    this.itemCount = 0,
    required super.child,
  });
  final ChatScrollAnchorData? anchor;
  final ChatItemExtentEstimator? estimateItemExtent;
  final int itemCount;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderChatScrollAnchor(anchor, estimateItemExtent, itemCount);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderObject renderObject,
  ) {
    (renderObject as _RenderChatScrollAnchor)
      ..estimateItemExtent = estimateItemExtent
      ..itemCount = itemCount
      ..updateAnchor(anchor);
  }
}

class _RenderChatScrollAnchor extends RenderProxySliver {
  _RenderChatScrollAnchor(
    ChatScrollAnchorData? anchor,
    this.estimateItemExtent,
    this.itemCount,
  ) : _anchor = anchor,
      _last = anchor;
  ChatScrollAnchorData? _anchor;
  ChatScrollAnchorData? _last;
  int _detachedPasses = 0;
  double _preparedDelta = 0;
  ChatItemExtentEstimator? estimateItemExtent;
  int itemCount;

  void updateAnchor(ChatScrollAnchorData? value) {
    if (identical(value, _last)) return;
    _last = value;
    _anchor = value;
    _detachedPasses = 0;
    markNeedsLayout();
  }

  (double, bool)? _resolveLayoutOffset(ChatScrollAnchorData anchor) {
    if (anchor.target.attached) {
      // The direct list row owns its offset. Reading a descendant's size through
      // getOffsetToReveal during sliver layout violates Flutter's layout contract.
      RenderObject row = anchor.target;
      while (row.parent != null && row.parent != child) {
        row = row.parent!;
      }
      if (row.parent == child) {
        final data = row.parentData;
        if (data is SliverMultiBoxAdaptorParentData &&
            data.layoutOffset != null) {
          return (data.layoutOffset!, true);
        }
      }
    }
    // Fallback when earlier rows expanded/shrank enough during super.performLayout()
    // for SuperSliverList.collectGarbage() to detach `anchor.target` before we run.
    final targetIndex = anchor.targetIndex;
    final list = child;
    if (targetIndex == null ||
        targetIndex < 0 ||
        targetIndex >= itemCount ||
        list is! RenderSliverMultiBoxAdaptor) {
      return null;
    }
    RenderBox? current = list.firstChild;
    while (current != null) {
      if (list.indexOf(current) == targetIndex) {
        final data = current.parentData;
        if (data is SliverMultiBoxAdaptorParentData &&
            data.layoutOffset != null) {
          return (data.layoutOffset!, true);
        }
        break;
      }
      current = list.childAfter(current);
    }
    final estimator = estimateItemExtent;
    if (estimator == null) return null;
    final width = constraints.crossAxisExtent;
    final last = list.lastChild;
    if (last != null) {
      final lastIndex = list.indexOf(last);
      final lastData = last.parentData;
      if (targetIndex > lastIndex &&
          lastData is SliverMultiBoxAdaptorParentData &&
          lastData.layoutOffset != null) {
        var offset = lastData.layoutOffset!;
        for (var i = lastIndex; i < targetIndex; i++) {
          offset += estimator(i, width);
        }
        return (offset, false);
      }
    }
    final first = list.firstChild;
    if (first != null) {
      final firstIndex = list.indexOf(first);
      final firstData = first.parentData;
      if (targetIndex < firstIndex &&
          firstData is SliverMultiBoxAdaptorParentData &&
          firstData.layoutOffset != null) {
        var offset = firstData.layoutOffset!;
        for (var i = targetIndex; i < firstIndex; i++) {
          offset -= estimator(i, width);
        }
        return (offset, false);
      }
    }
    var offset = 0.0;
    for (var i = 0; i < targetIndex; i++) {
      offset += estimator(i, width);
    }
    return (offset, false);
  }

  @override
  void performLayout() {
    super.performLayout();
    // The child can request another layout pass of its own. Let it finish
    // before correcting a newly measured row, even if the two deltas cancel.
    if (geometry?.scrollOffsetCorrection != null) return;
    final preparedDelta = _preparedDelta;
    _preparedDelta = 0;
    // Keep the content under the cursor still when a cached row above the
    // viewport finishes. An explicit transcript anchor takes precedence.
    if (_anchor == null && preparedDelta.abs() > .01) {
      geometry = SliverGeometry(scrollOffsetCorrection: preparedDelta);
      return;
    }
    final anchor = _anchor;
    if (anchor == null) return;
    final resolved = _resolveLayoutOffset(anchor);
    if (resolved == null) {
      _anchor = null;
      _detachedPasses = 0;
      return;
    }
    final (layoutOffset, exact) = resolved;
    final viewport = RenderAbstractViewport.maybeOf(this);
    if (viewport is! RenderViewportBase) {
      _anchor = null;
      _detachedPasses = 0;
      return;
    }
    final start = constraints.precedingScrollExtent + layoutOffset;
    final correction = start - anchor.leading - viewport.offset.pixels;
    if (!exact && correction.abs() > .01 && _detachedPasses < 2) {
      _detachedPasses++;
    } else {
      _anchor = null;
      _detachedPasses = 0;
    }
    if (correction.abs() > .01) {
      geometry = SliverGeometry(scrollOffsetCorrection: correction);
    }
  }
}
