// `TextField` / `InputDecoration` 在 material 那边（自绘的外观照旧走 `Dwo*`）。
import 'package:flutter/material.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'dwo_scroll_behavior.dart';
import '../dwo_theme.dart';
import '../tokens/dwo_metrics.dart';
import '../tokens/dwo_typography.dart';
import 'dwo_popup.dart';
import 'dwo_selection_menu.dart';

/// 设置页 / 详情页里那种「label 左、值右」的一行（高 56；带说明的 60）。
///
/// 工具 / 频道 / 任务三页共用（稿子 `Row 任务名称` / `Row 绑定账号` /
/// `Row 重复` 都是这一档）。
class DwoRow extends StatelessWidget {
  const DwoRow({
    super.key,
    required this.label,
    required this.child,
    this.tall = false,
    this.description,
  });

  final String label;

  /// 右边那块（值、开关、选择器都行）。
  final Widget child;

  /// 值那块带说明时用高一点的那档（60）。
  final bool tall;

  /// label 下面那句小字（13 / `$text-2`）。
  final String? description;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    // 只给**下限**：带说明的那些行在窄容器里（详情弹窗）说明可能要折成两行，
    // 固定 60 会溢出 1px；让它按内容长高，宽的地方仍然是 56 / 60。
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: tall
            ? DwoMetrics.infoRowTallHeight
            : DwoMetrics.infoRowHeight,
      ),
      child: Row(
        spacing: DwoMetrics.infoRowGap,
        children: [
          if (description case final description?)
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                spacing: DwoMetrics.rowDescGap,
                children: [
                  Text(
                    label,
                    style: DwoText.rowLabel.copyWith(color: dwo.textPrimary),
                  ),
                  Text(
                    description,
                    style: DwoText.taskMeta.copyWith(color: dwo.textSecondary),
                  ),
                ],
              ),
            )
          else
            Expanded(
              child: Text(
                label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: DwoText.rowLabel.copyWith(color: dwo.textPrimary),
              ),
            ),
          child,
        ],
      ),
    );
  }
}

/// 行尾「值 + chevron」那种选择控件：点一下贴着它下面弹一列。
///
/// 用 `Overlay` + `CompositedTransformFollower` 自己挂，**不**借壳层那套浮层
/// （壳层的 `ShellPopupLayer` 只认 `ShellPopup` 枚举，页面 import 壳层就成环了）。
/// 点空白处收起。
class DwoChoice extends StatefulWidget {
  const DwoChoice({
    super.key,
    required this.options,
    required this.value,
    required this.onSelected,
    this.mono = false,
    this.width = 220,
    this.child,
  });

  final List<String> options;
  final String value;
  final ValueChanged<String> onSelected;

  /// 值是等宽的（时区 / 环境变量名那几行）。
  final bool mono;

  final double width;

  /// 自己那块触发控件（筛选那种「一段字 + 箭头」的胶囊）；不给就画
  /// [value] + chevron。
  final Widget? child;

  @override
  State<DwoChoice> createState() => _DwoChoiceState();
}

class _DwoChoiceState extends State<DwoChoice>
    with SingleTickerProviderStateMixin {
  final LayerLink _link = LayerLink();
  late final DwoAnimatedPopupEntry _popup = DwoAnimatedPopupEntry(vsync: this);

  @override
  void dispose() {
    _popup.dispose();
    super.dispose();
  }

  void _close() {
    _popup.hide();
    if (mounted) setState(() {});
  }

  void _toggle() {
    if (_popup.isOpen) {
      _close();
      return;
    }
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;
    final placement = DwoPopupPlacement(
      context: context,
      overlay: overlay,
      anchor: context.findRenderObject()! as RenderBox,
      height: 12 + widget.options.length * 38,
      width: widget.width,
    );

    _popup.show(
      overlay,
      (context) => Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              ignoring: !_popup.isOpen,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _close,
              ),
            ),
          ),
          CompositedTransformFollower(
            link: _link,
            showWhenUnlinked: false,
            targetAnchor: placement.targetAnchor,
            followerAnchor: placement.followerAnchor,
            offset: placement.offset,
            child: DwoPopupTransition(
              animation: _popup.animation,
              slideOffset: Offset(0, placement.openAbove ? 6 : -6),
              child: DwoPopupPanel(
                width: placement.popupWidth,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: placement.maxHeight),
                  child: dwoScrollView(
                    child: DwoPopupGroup(
                      children: [
                        for (final option in widget.options)
                          DwoPopupItem(
                            title: option,
                            selected: option == widget.value,
                            trailing: option == widget.value
                                ? FLucideIcons.check
                                : null,
                            onPressed: () {
                              _close();
                              widget.onSelected(option);
                            },
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final open = _popup.isOpen;

    return CompositedTransformTarget(
      link: _link,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggle,
          child:
              widget.child ??
              Row(
                spacing: DwoMetrics.taskChipGap,
                children: [
                  Text(
                    widget.value,
                    style:
                        (widget.mono ? DwoText.rowValueMono : DwoText.rowValue)
                            .copyWith(color: dwo.textPrimary),
                  ),
                  Icon(
                    open ? FLucideIcons.chevronUp : FLucideIcons.chevronDown,
                    size: DwoMetrics.editorValueChevron,
                    color: dwo.textSecondary,
                  ),
                ],
              ),
        ),
      ),
    );
  }
}

/// 设置里那种小输入框：高 38 / 圆角 10 / `$glass-inset` 底 + `$border-soft` 描边、
/// 内边距 `[0,12]`。
///
/// 文字**居中**（`Align` 兜一道）：`isDense` + `contentPadding: zero` 的
/// `TextField` 自己只有一行高，直接当 `Container` 的孩子会被拉满、字贴在顶上。
class DwoInput extends StatefulWidget {
  const DwoInput({
    super.key,
    required this.initial,
    this.onChanged,
    this.onSubmitted,
    this.onFocusLost,
    this.width = DwoMetrics.editorInputWidth,
    this.mono = false,
    this.center = false,
    this.hint,
  });

  final String initial;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  /// 失焦时把当前文本交回来（没按回车的编辑靠它兜底；不给就不管）。
  final ValueChanged<String>? onFocusLost;

  final double width;

  /// 值是等宽的（时间 / 时区 / 环境变量名那种）。
  final bool mono;

  /// 文字居中（`时间` 那两个小格）。
  final bool center;
  final String? hint;

  @override
  State<DwoInput> createState() => _DwoInputState();
}

class _DwoInputState extends State<DwoInput> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );
  final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocusChanged);
  }

  void _onFocusChanged() {
    if (!_focus.hasFocus) widget.onFocusLost?.call(_controller.text);
  }

  @override
  void didUpdateWidget(covariant DwoInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 光标还在里面就别动它 —— 外面按数值补零（`9` → `09`）的时候，
    // 光标不该被顶到末尾。
    if (widget.initial != _controller.text && !_focus.hasFocus) {
      _controller.value = TextEditingValue(
        text: widget.initial,
        selection: TextSelection.collapsed(offset: widget.initial.length),
      );
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocusChanged);
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return Container(
      width: widget.width,
      height: DwoMetrics.editorInputHeight,
      padding: DwoMetrics.editorInputPadding,
      decoration: BoxDecoration(
        color: dwo.glassInset,
        borderRadius: BorderRadius.circular(DwoMetrics.editorInputRadius),
        border: Border.all(
          color: dwo.borderSoft,
          width: DwoMetrics.hairlineOf(context),
        ),
      ),
      child: Align(
        alignment: widget.center ? Alignment.center : Alignment.centerLeft,
        child: TextField(
          contextMenuBuilder: dwoEditableContextMenu,
          controller: _controller,
          focusNode: _focus,
          onChanged: widget.onChanged,
          onSubmitted: widget.onSubmitted,
          cursorColor: dwo.accent,
          cursorWidth: 1.4,
          textAlign: widget.center ? TextAlign.center : TextAlign.start,
          style: (widget.mono ? DwoText.rowValueMono : DwoText.rowValue)
              .copyWith(color: dwo.textPrimary),
          decoration: InputDecoration(
            isDense: true,
            border: InputBorder.none,
            contentPadding: EdgeInsets.zero,
            hintText: widget.hint,
            hintStyle: DwoText.rowValue.copyWith(color: dwo.textSecondary),
          ),
        ),
      ),
    );
  }
}
