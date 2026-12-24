import 'package:flutter/widgets.dart';

import '../dwo_theme.dart';
import '../tokens/dwo_metrics.dart';
import 'dwo_extent_sliver.dart';
import 'dwo_surface.dart';

/// One viewport for a page's heading, controls and lazy row groups.
class DwoScrollPage extends StatelessWidget {
  const DwoScrollPage({
    super.key,
    this.padding = DwoMetrics.pagePadding,
    this.maxWidth = double.infinity,
    this.shrinkWrap = false,
    required this.slivers,
  });

  final EdgeInsets padding;
  final double maxWidth;
  final bool shrinkWrap;
  final List<Widget> slivers;

  @override
  Widget build(BuildContext context) {
    final body = SliverMainAxisGroup(slivers: slivers);
    Widget viewport(EdgeInsets insets) => CustomScrollView(
      shrinkWrap: shrinkWrap,
      slivers: [SliverPadding(padding: insets, sliver: body)],
    );
    if (!maxWidth.isFinite) return viewport(padding);
    return LayoutBuilder(
      builder: (context, constraints) {
        final extra =
            (constraints.maxWidth - padding.horizontal - maxWidth) / 2;
        return viewport(
          extra > 0
              ? padding + EdgeInsets.symmetric(horizontal: extra)
              : padding,
        );
      },
    );
  }
}

Widget dwoSliverBox(Widget child) =>
    SliverToBoxAdapter(child: RepaintBoundary(child: child));

/// Small groups keep the ordinary glass card. Long groups share the page's
/// viewport and mount only rows within the scroll cache. Extents exclude the
/// divider, and must be omitted for rows that can wrap or grow with text size.
class DwoSliverCard extends StatelessWidget {
  const DwoSliverCard({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.itemExtent,
    this.extentForIndex,
    this.divider = true,
  }) : assert(itemExtent == null || extentForIndex == null);

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double? itemExtent;
  final double Function(int)? extentForIndex;
  final bool divider;

  // A small group fits in roughly one desktop viewport plus scroll cache.
  static const eagerLimit = 12;

  static const _line = DwoDivider(
    indent: DwoMetrics.cardInset,
    endIndent: DwoMetrics.cardInset,
  );

  /// Also used when the host already has a box scroll view (mobile).
  Widget buildBox(BuildContext context) => DwoGlassCard(
    padding: EdgeInsets.zero,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < itemCount; i++) ...[
          if (divider && i > 0) _line,
          itemBuilder(context, i),
        ],
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (itemCount <= eagerLimit) return dwoSliverBox(buildBox(context));

    const corner = Radius.circular(DwoMetrics.cardRadius);
    Widget buildRow(BuildContext context, int index) {
      final row = itemBuilder(context, index);
      Widget result = divider && index > 0
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _line,
                itemExtent == null ? row : Expanded(child: row),
              ],
            )
          : row;
      if (index == 0 || index == itemCount - 1) {
        result = ClipRRect(
          borderRadius: BorderRadius.vertical(
            top: index == 0 ? corner : Radius.zero,
            bottom: index == itemCount - 1 ? corner : Radius.zero,
          ),
          child: result,
        );
      }
      return result;
    }

    final Widget list;
    if (itemExtent == null && extentForIndex == null) {
      list = SliverList.builder(itemCount: itemCount, itemBuilder: buildRow);
    } else if (!divider && itemExtent != null) {
      list = SliverFixedExtentList.builder(
        itemCount: itemCount,
        itemExtent: itemExtent!,
        itemBuilder: buildRow,
      );
    } else {
      // Only the first row has no separator. Use exact offsets for thumb jumps.
      final offsets = <double>[0];
      for (var i = 0; i < itemCount; i++) {
        final height = itemExtent ?? extentForIndex!(i);
        offsets.add(offsets.last + height + (divider && i > 0 ? 1 : 0));
      }
      list = DwoExtentSliver(offsets: offsets, itemBuilder: buildRow);
    }

    const radius = BorderRadius.all(corner);
    return DecoratedSliver(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(
          color: context.dwo.borderSoft,
          width: DwoMetrics.hairlineOf(context),
        ),
      ),
      sliver: DecoratedSliver(
        decoration: BoxDecoration(
          color: context.dwo.glassFill,
          borderRadius: radius,
        ),
        sliver: list,
      ),
    );
  }
}

/// The pointer crosses many rows during a wheel scroll. Reuse the content
/// when only the background color changes.
class DwoHoverFill extends StatefulWidget {
  const DwoHoverFill({
    super.key,
    required this.color,
    required this.child,
    this.cursor = SystemMouseCursors.click,
  });
  final MouseCursor cursor;
  final Color color;
  final Widget child;

  @override
  State<DwoHoverFill> createState() => _DwoHoverFillState();
}

class _DwoHoverFillState extends State<DwoHoverFill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: widget.cursor,
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: ColoredBox(
      color: _hovered ? widget.color : const Color(0x00000000),
      child: widget.child,
    ),
  );
}
