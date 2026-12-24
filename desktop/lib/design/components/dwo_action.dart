import 'package:flutter/widgets.dart';

import '../dwo_theme.dart';

/// A custom button with the same action for pointer, keyboard and screen reader.
/// Text children supply the accessible name. Icon-only controls need [label].
class DwoAction extends StatefulWidget {
  const DwoAction({
    super.key,
    required this.onPressed,
    required this.child,
    this.label,
    this.selected,
    this.toggled,
    this.expanded,
    this.radius = 6,
    this.onSecondaryTapDown,
    this.onTapDown,
    this.onTapUp,
    this.onTapCancel,
  });

  final VoidCallback? onPressed;
  final Widget child;
  final String? label;
  final bool? selected;
  final bool? toggled;
  final bool? expanded;
  final double radius;
  final GestureTapDownCallback? onSecondaryTapDown;
  final GestureTapDownCallback? onTapDown;
  final GestureTapUpCallback? onTapUp;
  final GestureTapCancelCallback? onTapCancel;

  @override
  State<DwoAction> createState() => _DwoActionState();
}

class _DwoActionState extends State<DwoAction> {
  bool _highlight = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    return Semantics(
      container: true,
      button: true,
      label: widget.label,
      enabled: enabled,
      selected: widget.selected,
      toggled: widget.toggled,
      expanded: widget.expanded,
      onTap: widget.onPressed,
      child: FocusableActionDetector(
        enabled: enabled,
        mouseCursor: enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onShowFocusHighlight: (value) => setState(() => _highlight = value),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onPressed?.call();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: widget.onPressed,
          onTapDown: widget.onTapDown,
          onTapUp: widget.onTapUp,
          onTapCancel: widget.onTapCancel,
          onSecondaryTapDown: widget.onSecondaryTapDown,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(widget.radius),
              border: enabled && _highlight
                  ? Border.all(color: context.dwo.accent, width: 2)
                  : null,
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
