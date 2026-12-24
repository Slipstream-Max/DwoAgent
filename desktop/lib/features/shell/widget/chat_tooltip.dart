import 'package:flutter/material.dart';

import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_typography.dart';

/// Chat details use the active surface palette, including on light themes.
/// Commands and paths wrap without changing or truncating their source.
class ChatTooltip extends StatefulWidget {
  const ChatTooltip({
    super.key,
    required this.message,
    required this.child,
    this.monospace = false,
  }) : richMessage = null;

  const ChatTooltip.rich({
    super.key,
    required InlineSpan this.richMessage,
    required this.child,
    this.monospace = false,
  }) : message = null;

  final String? message;
  final InlineSpan? richMessage;
  final Widget child;
  final bool monospace;

  @override
  State<ChatTooltip> createState() => _ChatTooltipState();
}

class _ChatTooltipState extends State<ChatTooltip> {
  Offset? _pointer;

  Offset _position(TooltipPositionContext details) {
    final local = _pointer;
    final target = local != null
        ? details.target + local - details.targetSize.center(Offset.zero)
        : details.target;
    return positionDependentBox(
      size: details.overlaySize,
      childSize: details.tooltipSize,
      target: target,
      verticalOffset: 12,
      preferBelow: false,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.message == '') return widget.child;
    final dwo = context.dwo;
    return MouseRegion(
      // Record the hover point without rebuilding the transcript on mouse moves.
      onEnter: (event) => _pointer = event.localPosition,
      onHover: (event) => _pointer = event.localPosition,
      child: Tooltip(
        message: widget.message,
        richMessage: widget.richMessage,
        // A colored command has no interactive spans. Let the pointer pass
        // through its overlay to the next tool row just like a plain hint.
        ignorePointer: true,
        preferBelow: false,
        positionDelegate: _position,
        waitDuration: const Duration(milliseconds: 400),
        showDuration: const Duration(seconds: 8),
        constraints: BoxConstraints(
          maxWidth: (MediaQuery.sizeOf(context).width - 32).clamp(0.0, 560.0),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        margin: const EdgeInsets.symmetric(horizontal: 16),
        decoration: BoxDecoration(
          color: dwo.menu,
          border: Border.all(color: dwo.menuBorder),
          borderRadius: BorderRadius.circular(8),
        ),
        textStyle:
            (widget.monospace ? DwoText.shellChatPath : DwoText.shellChatTool)
                .copyWith(color: dwo.textPrimary),
        child: widget.child,
      ),
    );
  }
}
