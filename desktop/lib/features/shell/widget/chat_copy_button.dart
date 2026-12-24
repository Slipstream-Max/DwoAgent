import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../app_shell/toast.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../l10n/dwo_l10n.dart';
import 'chat_tooltip.dart';

/// Copies the original source, preserving code indentation and math commands.
class ChatCopyButton extends StatefulWidget {
  const ChatCopyButton({super.key, required this.text, required this.label})
    : _loadText = null;

  const ChatCopyButton.lazy(this._loadText, {super.key, required this.label})
    : text = '';

  final String text;
  final String Function()? _loadText;
  final String label;

  @override
  State<ChatCopyButton> createState() => _ChatCopyButtonState();
}

class _ChatCopyButtonState extends State<ChatCopyButton> {
  Timer? _feedbackTimer;
  bool _copied = false;

  Future<void> _copy() async {
    try {
      await Clipboard.setData(
        ClipboardData(text: widget._loadText?.call() ?? widget.text),
      );
      if (!mounted) return;
      _feedbackTimer?.cancel();
      setState(() => _copied = true);
      _feedbackTimer = Timer(const Duration(milliseconds: 1500), () {
        if (mounted) setState(() => _copied = false);
      });
    } catch (_) {
      if (!mounted) return;
      showDwoToast(context, context.tr('复制失败，请重试'), isError: true);
    }
  }

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ChatTooltip(
    message: _copied ? context.tr('已复制') : widget.label,
    child: DwoIconButton(
      icon: _copied ? FLucideIcons.check : FLucideIcons.copy,
      variant: DwoIconButtonVariant.plain,
      size: 28,
      iconSize: 14,
      semanticLabel: widget.label,
      onPressed: _copy,
    ),
  );
}
