import 'package:flutter/material.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';

/// 行：左 label，右 340×38 输入框。`labelChevron` 是 `Override 参数` 那几行
/// 特有的（label 后跟一颗 chevron-down，点开 `Popup · Override` 换参数）。
class SettingsInputRow extends StatelessWidget {
  const SettingsInputRow({
    super.key,
    required this.label,
    required this.value,
    this.mono = false,
    this.obscure = false,
    this.trailIcon,
    this.onTrail,
    this.labelChevron = false,
    this.onLabelPressed,
    this.hint,
    this.faded = false,
    this.onChanged,
    this.onSubmitted,
    this.onRemove,
    this.leading,
    this.onReset,
    this.inputKey,
  });

  final String label;
  final String value;
  final String? hint;
  final bool mono;

  /// 遮成密码（`API Key` 那种，行尾配眼睛切换）。
  final bool obscure;

  /// label 走次要色（稿子里「选择参数」那一档）。
  final bool faded;

  /// 给了它就是**能输入的框**（`Override 参数` 那几行的值）；不给就只摆值。
  final ValueChanged<String>? onChanged;

  /// 回车提交回调（可选）。
  final ValueChanged<String>? onSubmitted;

  /// 给了它，框尾多一颗 ✕（这一行可以删掉）。
  final VoidCallback? onRemove;

  /// Optional control immediately before the input on the same row.
  final Widget? leading;

  /// Reset only the editor when switching between distinct input drafts.
  final Key? inputKey;
  final VoidCallback? onReset;
  final IconData? trailIcon;
  final VoidCallback? onTrail;
  final bool labelChevron;
  final VoidCallback? onLabelPressed;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return SettingsDetailRow(
      Row(
        spacing: DwoMetrics.settingsDetailRowGap,
        children: [
          SettingsRowLabel(
            label,
            chevron: labelChevron,
            faded: faded,
            onPressed: onLabelPressed,
          ),
          ?leading,
          if (onReset != null)
            SettingsResetButton(
              key: ValueKey('reset-parameter-$label'),
              onPressed: onReset!,
            ),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: DwoMetrics.settingsDetailInputWidth,
                ),
                child: Container(
                  width: double.infinity,
                  height: DwoMetrics.settingsDetailInputHeight,
                  padding: const EdgeInsets.symmetric(
                    horizontal: DwoMetrics.settingsDetailInputPadding,
                  ),
                  decoration: BoxDecoration(
                    color: dwo.glassInset,
                    borderRadius: BorderRadius.circular(
                      DwoMetrics.settingsDetailInputRadius,
                    ),
                    border: Border.all(
                      color: dwo.borderSoft,
                      width: DwoMetrics.hairlineOf(context),
                    ),
                  ),
                  child: Row(
                    spacing: 8,
                    children: [
                      Expanded(
                        child: onChanged == null
                            ? Text(
                                // 空值就是稿子里那种 `输入值` 的占位（`$text-2`）。
                                value.isEmpty ? (hint ?? '') : value,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style:
                                    (mono
                                            ? DwoText.rowValueMono
                                            : DwoText.rowValue)
                                        .copyWith(
                                          color: value.isEmpty
                                              ? dwo.textSecondary
                                              : dwo.textPrimary,
                                        ),
                              )
                            : _EditableValue(
                                key: inputKey,
                                initial: value,
                                hint: hint,
                                mono: mono,
                                obscure: obscure,
                                onChanged: onChanged!,
                                onSubmitted: onSubmitted,
                              ),
                      ),
                      if (trailIcon case final icon?)
                        GestureDetector(
                          onTap: onTrail,
                          child: Icon(icon, size: 15, color: dwo.textSecondary),
                        ),
                      if (onRemove != null)
                        _BareIconButton(
                          icon: FLucideIcons.x,
                          onPressed: onRemove!,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class SettingsResetButton extends StatelessWidget {
  const SettingsResetButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: context.tr('恢复默认'),
    child: DwoIconButton(
      icon: FLucideIcons.rotateCcw,
      variant: DwoIconButtonVariant.plain,
      size: 28,
      iconSize: 14,
      onPressed: onPressed,
    ),
  );
}

/// 详情页里一行：左右内缩 18、高 56。
class SettingsDetailRow extends StatelessWidget {
  const SettingsDetailRow(this.child, {super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: DwoMetrics.settingsRowInset,
    ),
    child: SizedBox(height: DwoMetrics.settingsDetailRowHeight, child: child),
  );
}

/// 行左边那个 label；`chevron` 是 Override 那几行特有的那颗 chevron-down。
class SettingsRowLabel extends StatelessWidget {
  const SettingsRowLabel(
    this.text, {
    super.key,
    this.chevron = false,
    this.faded = false,
    this.onPressed,
  });

  final String text;
  final bool chevron;
  final bool faded;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onPressed,
      child: Row(
        spacing: 6,
        children: [
          Text(
            text,
            style: DwoText.rowLabel.copyWith(
              color: faded ? dwo.textSecondary : dwo.textPrimary,
            ),
          ),
          if (chevron)
            Icon(FLucideIcons.chevronDown, size: 16, color: dwo.textSecondary),
        ],
      ),
    );
  }
}

/// 一块里**一行都没有**时占位：跟别的行一样高 56、左内缩 18，字走 `$text-2`。
///
/// 之前空列表就画一张空卡片，看着像没加载出来（截过图那两屏就是「模型 0」下
/// 面一片灰）。
class SettingsPlaceholderRow extends StatelessWidget {
  const SettingsPlaceholderRow({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => SettingsDetailRow(
    Align(
      alignment: Alignment.centerLeft,
      child: Text(
        text,
        style: DwoText.rowValue.copyWith(color: context.dwo.textSecondary),
      ),
    ),
  );
}

/// 输入框里那个**能打字**的值（`Override 参数` 那几行的框）。
///
/// 用 `TextField` 而不是 `Text`，但外面那层 340×38 的框 / 字号 / 内边距跟只读时
/// 一模一样 —— 免得点进去跳一下（这仓库为这个返工过）。
class _EditableValue extends StatefulWidget {
  const _EditableValue({
    super.key,
    required this.initial,
    required this.hint,
    required this.mono,
    required this.obscure,
    required this.onChanged,
    this.onSubmitted,
  });

  final String initial;
  final String? hint;
  final bool mono;
  final ValueChanged<String> onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool obscure;

  @override
  State<_EditableValue> createState() => _EditableValueState();
}

class _EditableValueState extends State<_EditableValue> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );
  final FocusNode _focus = FocusNode();
  bool _dirty = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_syncConfirmedValue);
  }

  void _syncConfirmedValue() {
    if (!_focus.hasFocus && !_dirty && _controller.text != widget.initial) {
      _controller.text = widget.initial;
    }
  }

  @override
  void didUpdateWidget(covariant _EditableValue oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_controller.text == widget.initial) _dirty = false;
    _syncConfirmedValue();
  }

  @override
  void dispose() {
    _focus.removeListener(_syncConfirmedValue);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final style = widget.mono ? DwoText.rowValueMono : DwoText.rowValue;
    final textStyle = widget.obscure
        ? style.copyWith(
            fontFamily: DwoFonts.mono,
            fontFamilyFallback: DwoFonts.monoFallback,
            letterSpacing: -1.5,
            color: dwo.textPrimary,
          )
        : style.copyWith(color: dwo.textPrimary);

    return TextField(
      contextMenuBuilder: dwoEditableContextMenu,
      controller: _controller,
      focusNode: _focus,
      onChanged: (value) {
        _dirty = true;
        widget.onChanged(value);
      },
      onSubmitted: widget.onSubmitted,
      obscureText: widget.obscure,
      obscuringCharacter: '•',
      cursorColor: dwo.accent,
      style: textStyle,
      decoration: InputDecoration(
        isDense: true,
        border: InputBorder.none,
        contentPadding: EdgeInsets.zero,
        hintText: widget.hint,
        hintStyle: style.copyWith(
          fontFamily: DwoFonts.cjk,
          letterSpacing: 0,
          color: dwo.textSecondary,
        ),
      ),
    );
  }
}

/// 一颗**光的**图标按钮（没有底、没有描边），hover 才从次要色变主色 ——
/// 行尾那颗能删这行的 ✕ 用它。
class _BareIconButton extends StatefulWidget {
  const _BareIconButton({required this.icon, required this.onPressed});

  final IconData icon;
  final VoidCallback onPressed;

  @override
  State<_BareIconButton> createState() => _BareIconButtonState();
}

class _BareIconButtonState extends State<_BareIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onPressed,
        child: SizedBox(
          width: 20,
          height: 20,
          child: Center(
            child: Icon(
              widget.icon,
              size: 15,
              color: _hover ? dwo.textPrimary : dwo.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}
