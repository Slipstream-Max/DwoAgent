part of '../shell_composer.dart';

RenderEditable? _findRenderEditable(RenderObject? root) {
  if (root is RenderEditable) return root;
  RenderEditable? found;
  root?.visitChildren((child) => found ??= _findRenderEditable(child));
  return found;
}

/// 桌面端由外层视口负责滚动。正文和末尾留白一起滚动，操作按钮固定在右下角。
class _ComposerInputLayout extends StatelessWidget {
  const _ComposerInputLayout({
    required this.child,
    required this.scroll,
    required this.actions,
    required this.mini,
    required this.lineHeight,
    required this.heightLimit,
  });

  final Widget child;
  final ScrollController scroll;
  final Widget? actions;
  final bool mini;
  final double lineHeight;
  final double heightLimit;

  @override
  Widget build(BuildContext context) {
    final tools = actions;
    if (tools == null) return child;

    const button = DwoMetrics.shellComposerActionSize;
    const baseWidth =
        DwoMetrics.shellComposerToolSize +
        DwoMetrics.shellComposerActionsGap +
        button;
    final toolsWidth =
        baseWidth +
        (mini ? _MiniModelPicker.width + DwoMetrics.shellComposerTextGap : 0);
    final padding = math.max(0.0, button - lineHeight);
    final maxRows = mini ? 4 : DwoMetrics.shellComposerMaxLines;

    return Stack(
      alignment: Alignment.bottomRight,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: math.min(heightLimit, maxRows * lineHeight + padding),
          ),
          child: ScrollConfiguration(
            behavior: ScrollConfiguration.of(context)
                .copyWith(scrollbars: false),
            child: RawScrollbar(
              controller: scroll,
              thickness: 3,
              radius: const Radius.circular(3),
              thumbColor: context.dwo.textDisabled,
              padding: const EdgeInsets.only(bottom: button),
              child: dwoScrollView(
                key: const ValueKey('composer-viewport'),
                controller: scroll,
                child: _ComposerDraft(toolsWidth: toolsWidth, child: child),
              ),
            ),
          ),
        ),
        Positioned(
          right: 0,
          bottom: 0,
          child: ColoredBox(color: context.dwo.composerFill, child: tools),
        ),
      ],
    );
  }
}

/// 留白属于滚动内容，不往草稿里插入换行符，保持组字、选区和发送内容不变。
class _ComposerDraft extends SingleChildRenderObjectWidget {
  const _ComposerDraft({required this.toolsWidth, required super.child});

  final double toolsWidth;

  @override
  _RenderComposerDraft createRenderObject(BuildContext context) =>
      _RenderComposerDraft(toolsWidth);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderComposerDraft renderObject,
  ) {
    renderObject.toolsWidth = toolsWidth;
  }
}

class _RenderComposerDraft extends RenderShiftedBox {
  _RenderComposerDraft(this._toolsWidth) : super(null);

  double _toolsWidth;
  set toolsWidth(double value) {
    if (value == _toolsWidth) return;
    _toolsWidth = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final field = child!..layout(constraints, parentUsesSize: true);
    final editable = _findRenderEditable(field)!;
    final text = editable.plainText;
    final line = editable.preferredLineHeight;
    const button = DwoMetrics.shellComposerActionSize;
    final padding = math.max(0.0, button - line);

    // 任一行伸入按钮区后，后续短行也保留文末空行。按实际排版判断，
    // 包括中英文混排、自动换行、附件和补全。滚动不会改变布局。
    final available =
        field.size.width -
        _toolsWidth -
        DwoMetrics.shellComposerTextGap -
        editable.cursorWidth;
    final reserve =
        text.isNotEmpty &&
        editable
            .getBoxesForSelection(
              TextSelection(baseOffset: 0, extentOffset: text.length),
            )
            .any((box) => box.right > available);
    final extra = text.isEmpty ? 0.0 : padding + (reserve ? line : 0);
    final height = math.max(button, field.size.height + extra);
    size = constraints.constrain(Size(field.size.width, height));
    final space = size.height - field.size.height;
    final top = text.isEmpty ? space : (reserve ? 0.0 : space / 2);
    (field.parentData! as BoxParentData).offset = Offset(0, top);
  }
}
