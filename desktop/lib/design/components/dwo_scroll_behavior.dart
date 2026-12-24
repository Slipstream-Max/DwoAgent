import 'package:flutter/material.dart';

/// Desktop inserts a scrollbar even when a panel already supplies one.
/// Match the controller so independent nested lists keep their own thumb.
class DwoScrollBehavior extends MaterialScrollBehavior {
  const DwoScrollBehavior();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    if (details.controller != null &&
        axisDirectionToAxis(details.direction) == Axis.vertical) {
      final outer = context.findAncestorStateOfType<RawScrollbarState>();
      if (identical(outer?.widget.controller, details.controller)) return child;
    }
    return super.buildScrollbar(context, child, details);
  }
}

/// Retain a panel's display list while its viewport moves. The scroll view
/// itself is already a repaint boundary, but its content normally is not.
/// Keep the original Scrollable, controller, keys and platform physics.
SingleChildScrollView dwoScrollView({
  Key? key,
  Axis scrollDirection = Axis.vertical,
  bool reverse = false,
  EdgeInsetsGeometry? padding,
  bool? primary,
  ScrollController? controller,
  required Widget child,
}) => SingleChildScrollView(
  key: key,
  scrollDirection: scrollDirection,
  reverse: reverse,
  padding: padding,
  primary: primary,
  controller: controller,
  child: RepaintBoundary(child: child),
);
