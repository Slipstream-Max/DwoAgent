import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../dwo_theme.dart';
import '../tokens/dwo_metrics.dart';
import '../tokens/dwo_typography.dart';
import 'dwo_selection_menu.dart';

/// `Label` + 输入框，间距 7（设计稿 `Field 名称` 等）。
class DwoField extends StatelessWidget {
  const DwoField({
    super.key,
    required this.label,
    required this.child,
    this.isRequired = false,
    this.hint,
    this.error,
  });

  final String label;
  final bool isRequired;
  final Widget child;

  /// Label 下方的说明/错误文案。
  final String? hint;

  /// 校验失败时的红色文案，优先于 [hint]。
  final String? error;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: DwoMetrics.fieldGap,
      children: [
        Text(
          isRequired ? '$label *' : label,
          style: DwoText.fieldLabel.copyWith(color: dwo.textPrimary),
        ),
        child,
        if (error case final error?)
          Text(error, style: DwoText.hint.copyWith(color: dwo.danger))
        else if (hint case final hint?)
          Text(hint, style: DwoText.hint.copyWith(color: dwo.textSecondary)),
      ],
    );
  }
}

/// 高 40、圆角 9 的输入框（设计稿 `Input xxx`）。
///
/// 尾部 `Acts`（显示/复制）通过 [actions] 传入；等宽文案传 [mono]。
class DwoInput extends StatefulWidget {
  const DwoInput({
    super.key,
    this.controller,
    this.hint,
    this.textStyle,
    this.actions = const [],
    this.onChanged,
    this.onSubmitted,
    this.obscureText = false,
    this.lines = 1,
    this.keyboardType,
    this.readOnly = false,
    this.focusNode,
    this.padding = DwoMetrics.fieldPadding,
  });

  final TextEditingController? controller;
  final String? hint;
  final TextStyle? textStyle;
  final List<Widget> actions;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool obscureText;
  final int lines;
  final TextInputType? keyboardType;
  final bool readOnly;
  final FocusNode? focusNode;
  final EdgeInsetsGeometry padding;

  @override
  State<DwoInput> createState() => _DwoInputState();
}

class _DwoInputState extends State<DwoInput> {
  late final FocusNode _focusNode = widget.focusNode ?? FocusNode();
  bool _ownsFocusNode = false;
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _ownsFocusNode = widget.focusNode == null;
    _focusNode.addListener(_onFocus);
  }

  void _onFocus() => setState(() => _focused = _focusNode.hasFocus);

  @override
  void dispose() {
    _focusNode.removeListener(_onFocus);
    if (_ownsFocusNode) _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final style =
        widget.textStyle ?? DwoText.body.copyWith(color: dwo.textPrimary);

    return Container(
      height: DwoMetrics.fieldHeight + (widget.lines - 1) * 22,
      padding: widget.padding,
      decoration: BoxDecoration(
        color: dwo.inputFill,
        borderRadius: BorderRadius.circular(DwoMetrics.fieldRadius),
        border: Border.all(
          color: _focused ? dwo.accent : dwo.borderSoft,
          width: 1,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              contextMenuBuilder: dwoEditableContextMenu,
              controller: widget.controller,
              focusNode: _focusNode,
              obscureText: widget.obscureText,
              minLines: widget.lines,
              maxLines: widget.lines,
              keyboardType: widget.keyboardType,
              readOnly: widget.readOnly,
              onChanged: widget.onChanged,
              onSubmitted: widget.onSubmitted,
              cursorColor: dwo.accent,
              cursorWidth: 1.4,
              style: style,
              decoration: InputDecoration.collapsed(
                hintText: widget.hint,
                hintStyle: style.copyWith(color: dwo.textSecondary),
              ),
            ),
          ),
          if (widget.actions.isNotEmpty) ...[
            const SizedBox(width: 8),
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 8,
              children: widget.actions,
            ),
          ],
        ],
      ),
    );
  }
}

/// 输入框尾部的小动作按钮（显示/隐藏、复制）。
class DwoInputAction extends StatefulWidget {
  const DwoInputAction({
    super.key,
    required this.icon,
    required this.onPressed,
    this.color,
  });

  final IconData icon;
  final VoidCallback onPressed;
  final Color? color;

  @override
  State<DwoInputAction> createState() => _DwoInputActionState();
}

class _DwoInputActionState extends State<DwoInputAction> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onPressed,
        child: Icon(
          widget.icon,
          size: 14,
          color: _hovered ? dwo.textPrimary : widget.color ?? dwo.textSecondary,
        ),
      ),
    );
  }
}

/// 复制到剪贴板，供输入框尾部动作复用。
Future<void> copyToClipboard(String value) =>
    Clipboard.setData(ClipboardData(text: value));
