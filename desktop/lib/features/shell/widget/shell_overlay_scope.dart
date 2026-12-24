import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// The shell paints overlays in a Stack instead of pushing a modal route.
/// Keep traversal inside the top overlay and hide the background from readers.
class ShellOverlayScope extends StatefulWidget {
  const ShellOverlayScope({
    super.key,
    required this.onDismiss,
    this.onKeyEvent,
    required this.child,
  });

  final VoidCallback onDismiss;
  final FocusOnKeyEventCallback? onKeyEvent;
  final Widget child;

  @override
  State<ShellOverlayScope> createState() => _ShellOverlayScopeState();
}

class _ShellOverlayScopeState extends State<ShellOverlayScope> {
  final _scope = FocusScopeNode();

  @override
  void initState() {
    super.initState();
    // A scope's autofocus alone is ignored if the page already has focus.
    // Let text fields with autofocus take priority.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_scope.hasFocus) _scope.requestFocus();
    });
  }

  @override
  void dispose() {
    _scope.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BlockSemantics(
    child: FocusScope(
      node: _scope,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          widget.onDismiss();
          return KeyEventResult.handled;
        }
        return widget.onKeyEvent?.call(node, event) ?? KeyEventResult.ignored;
      },
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        onDismiss: widget.onDismiss,
        child: widget.child,
      ),
    ),
  );
}
