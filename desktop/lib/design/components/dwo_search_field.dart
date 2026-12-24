import 'package:flutter/material.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../dwo_theme.dart';
import '../tokens/dwo_metrics.dart';
import '../tokens/dwo_typography.dart';
import 'dwo_selection_menu.dart';

/// Compact single-line search input aligned to small toolbar buttons.
class DwoSearchField extends StatefulWidget {
  const DwoSearchField({
    super.key,
    required this.value,
    required this.hint,
    required this.onChanged,
    this.inputKey,
    this.focusNode,
    this.onSubmitted,
    this.autofocus = false,
    this.width = 170,
  });

  final String value;
  final String hint;
  final ValueChanged<String> onChanged;
  final Key? inputKey;
  final FocusNode? focusNode;
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;
  final double? width;

  @override
  State<DwoSearchField> createState() => _DwoSearchFieldState();
}

class _DwoSearchFieldState extends State<DwoSearchField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.value,
  );

  @override
  void didUpdateWidget(covariant DwoSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != _controller.text) {
      _controller.text = widget.value;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Container(
      width: widget.width,
      height: DwoMetrics.buttonSmallHeight,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: dwo.glassInset,
        borderRadius: BorderRadius.circular(DwoMetrics.buttonSmallRadius),
        border: Border.all(color: dwo.borderSoft),
      ),
      child: Row(
        spacing: 6,
        children: [
          Icon(FLucideIcons.search, size: 13.5, color: dwo.textSecondary),
          Expanded(
            child: TextField(
              key: widget.inputKey,
              focusNode: widget.focusNode,
              autofocus: widget.autofocus,
              onSubmitted: widget.onSubmitted,
              contextMenuBuilder: dwoEditableContextMenu,
              controller: _controller,
              onChanged: widget.onChanged,
              cursorColor: dwo.accent,
              style: DwoText.bodySmall.copyWith(color: dwo.textPrimary),
              decoration: InputDecoration.collapsed(
                hintText: widget.hint,
                hintStyle: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
              ),
            ),
          ),
          if (_controller.text.isNotEmpty)
            GestureDetector(
              onTap: () {
                _controller.clear();
                widget.onChanged('');
              },
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: Icon(
                  FLucideIcons.x,
                  size: 12.5,
                  color: dwo.textSecondary,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
