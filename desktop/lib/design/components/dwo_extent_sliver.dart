import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Fixed but unequal row heights. Offsets start at zero, end at the full
/// extent and are replaced, never mutated, when rows change.
class DwoExtentSliver extends SliverMultiBoxAdaptorWidget {
  DwoExtentSliver({
    super.key,
    required this.offsets,
    required IndexedWidgetBuilder itemBuilder,
    bool addAutomaticKeepAlives = true,
  }) : super(
         delegate: SliverChildBuilderDelegate(
           itemBuilder,
           childCount: offsets.length - 1,
           addAutomaticKeepAlives: addAutomaticKeepAlives,
         ),
       );

  const DwoExtentSliver._(this.offsets, SliverChildDelegate children)
    : super(delegate: children);

  final List<double> offsets;

  @override
  RenderSliverVariedExtentList createRenderObject(BuildContext context) =>
      _IndexedRows(context as SliverMultiBoxAdaptorElement, offsets);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderSliverVariedExtentList renderObject,
  ) {
    (renderObject as _IndexedRows).offsets = offsets;
  }
}

class DwoExtentList extends ListView {
  DwoExtentList({
    super.key,
    super.controller,
    super.primary,
    super.padding,
    required int itemCount,
    required double Function(int) extent,
    required super.itemBuilder,
  }) : offsets = _measure(itemCount, extent),
       super.builder(itemCount: itemCount);

  final List<double> offsets;
  static List<double> _measure(int count, double Function(int) extent) {
    final result = <double>[0];
    for (var i = 0; i < count; i++) {
      result.add(result.last + extent(i));
    }
    return result;
  }

  @override
  Widget buildChildLayout(BuildContext context) =>
      DwoExtentSliver._(offsets, childrenDelegate);
}

// Flutter's default varied-extent sliver sums all preceding rows for every
// child it positions. Keep its layout and garbage collection, replace only
// the lookups with a binary search and direct reads of the prefix sums.
class _IndexedRows extends RenderSliverVariedExtentList {
  _IndexedRows(RenderSliverBoxChildManager manager, List<double> offsets)
    : _offsets = offsets,
      super(childManager: manager, itemExtentBuilder: _builder(offsets));

  List<double> _offsets;

  static ItemExtentBuilder _builder(List<double> offsets) {
    assert(offsets.first == 0);
    assert(
      Iterable<int>.generate(offsets.length - 1)
          .every((i) => offsets[i + 1] > offsets[i]),
    );
    return (index, _) =>
        index + 1 < offsets.length ? offsets[index + 1] - offsets[index] : null;
  }

  set offsets(List<double> next) {
    if (identical(_offsets, next)) return;
    _offsets = next;
    itemExtentBuilder = _builder(next);
  }

  // At an exact boundary Flutter includes the row ending at that offset.
  int _index(double pixels) {
    var low = 0;
    var high = _offsets.length - 2;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (_offsets[mid + 1] < pixels) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset, double itemExtent) =>
      _index(scrollOffset);
  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset, double itemExtent) =>
      _index(scrollOffset);
  @override
  double indexToLayoutOffset(double itemExtent, int index) =>
      _offsets[index.clamp(0, _offsets.length - 1)];
  @override
  double computeMaxScrollOffset(
    SliverConstraints constraints,
    double itemExtent,
  ) => _offsets.last;
  @override
  double estimateMaxScrollOffset(
    SliverConstraints constraints, {
    int? firstIndex,
    int? lastIndex,
    double? leadingScrollOffset,
    double? trailingScrollOffset,
  }) => _offsets.last;
}
