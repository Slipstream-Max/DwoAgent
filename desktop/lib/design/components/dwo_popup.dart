import 'dart:math' as math;

import 'package:flutter/material.dart' show Material, MaterialType;
import 'package:flutter/widgets.dart';

import '../dwo_theme.dart';
import '../tokens/dwo_metrics.dart';
import '../tokens/dwo_typography.dart';
import 'dwo_action.dart';
import 'dwo_marquee_text.dart';

/// Measure against the actual overlay, including keyboard and safe-area insets.
/// Both single- and multi-select menus use the same placement and scroll limit.
class DwoPopupPlacement {
  DwoPopupPlacement({
    required BuildContext context,
    required OverlayState overlay,
    required RenderBox anchor,
    required double height,
    required double width,
    this.alignLeft = false,
  }) {
    final overlayBox = overlay.context.findRenderObject()! as RenderBox;
    final origin = overlayBox.localToGlobal(Offset.zero);
    final topLeft = anchor.localToGlobal(Offset.zero) - origin;
    final media = MediaQuery.of(context);
    final safeTop = math.max(12.0, media.padding.top - origin.dy);
    final safeBottom = math.min(
      overlayBox.size.height - 12,
      media.size.height -
          math.max(media.padding.bottom, media.viewInsets.bottom) -
          origin.dy -
          12,
    );
    final above = math.max(0.0, topLeft.dy - safeTop - 6);
    final below = math.max(
      0.0,
      safeBottom - topLeft.dy - anchor.size.height - 6,
    );
    openAbove = height > below && above > below;
    maxHeight = openAbove ? above : below;
    popupWidth = math.min(width, math.max(0.0, overlayBox.size.width - 24));
    final desiredLeft = alignLeft
        ? topLeft.dx
        : topLeft.dx + anchor.size.width - popupWidth;
    horizontalOffset =
        desiredLeft.clamp(
          12.0,
          math.max(12.0, overlayBox.size.width - popupWidth - 12),
        ) -
        desiredLeft;
  }

  final bool alignLeft;
  late final bool openAbove;
  late final double maxHeight;
  late final double popupWidth;
  late final double horizontalOffset;

  Alignment get targetAnchor =>
      Alignment(alignLeft ? -1 : 1, openAbove ? -1 : 1);
  Alignment get followerAnchor =>
      Alignment(alignLeft ? -1 : 1, openAbove ? 1 : -1);
  Offset get offset => Offset(horizontalOffset, openAbove ? -6 : 6);
}

/// 管理单个 `OverlayEntry` 浮层的统一 30ms 淡入 / 90ms 淡出生命周期。
class DwoAnimatedPopupEntry {
  DwoAnimatedPopupEntry({required TickerProvider vsync})
    : animation = AnimationController(
        vsync: vsync,
        duration: DwoMetrics.shellPopupInDuration,
        reverseDuration: DwoMetrics.shellPopupOutDuration,
      );

  final AnimationController animation;
  OverlayEntry? _entry;
  bool _open = false;

  bool get isOpen => _open;
  bool get isMounted => _entry != null;

  void show(OverlayState overlay, WidgetBuilder builder) {
    _open = true;
    _entry?.remove();
    final entry = OverlayEntry(builder: builder);
    _entry = entry;
    overlay.insert(entry);
    animation.forward(from: 0);
  }

  void markNeedsBuild() => _entry?.markNeedsBuild();

  void hide({VoidCallback? onClosed}) {
    if (!_open) return;
    _open = false;
    animation.reverse().whenComplete(() {
      if (_open) return;
      _entry?.remove();
      _entry = null;
      onClosed?.call();
    });
  }

  void removeImmediate() {
    _open = false;
    _entry?.remove();
    _entry = null;
  }

  void dispose() {
    removeImmediate();
    animation.dispose();
  }
}

/// 浮层统一的进出场过渡：30ms 淡入（配轻微位移），90ms 淡出。
///
/// 淡出期间自动屏蔽点击事件，避免正在消失的浮层误吃交互。
class DwoPopupTransition extends StatelessWidget {
  const DwoPopupTransition({
    super.key,
    required this.animation,
    required this.child,
    this.slideOffset = const Offset(0, 6),
  });

  final Animation<double> animation;
  final Widget child;
  final Offset slideOffset;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) {
        final value = animation.value.clamp(0.0, 1.0);
        final curved = Curves.easeOutCubic.transform(value);
        return IgnorePointer(
          ignoring: animation.status == AnimationStatus.reverse,
          child: Opacity(
            opacity: value,
            child: Transform.translate(
              offset: slideOffset * (1 - curved),
              child: child,
            ),
          ),
        );
      },
      child: child,
    );
  }
}

/// 浮层面板（设计稿 popup 里的 `$menu` 卡片）。
///
/// 圆角 12、`$menu` 底、`$menu-border` **内描边** 1px、阴影 `#0000006b` (0,10,blur36)。
/// 设计稿的描边画在内容之上、不吃布局，所以这里用 `Stack` 叠一条边，
/// 而不是 `BoxDecoration(border:)`（那会把内容挤窄 2px）。
class DwoPopupPanel extends StatelessWidget {
  const DwoPopupPanel({
    super.key,
    required this.width,
    required this.child,
    this.radius = DwoMetrics.shellPopupRadius,
  });

  final double width;
  final Widget child;

  /// 面板圆角；浮层是 12，壳层那两张对话框（`Popup · New Project` /
  /// `Popup · New Section`）是 16。
  final double radius;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final radius = BorderRadius.circular(this.radius);

    return Container(
      width: width,
      decoration: BoxDecoration(
        color: dwo.menu,
        borderRadius: radius,
        boxShadow: DwoMetrics.shellPopupShadow,
      ),
      child: Stack(
        children: [
          ClipRRect(borderRadius: radius, child: child),
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(
                    color: dwo.menuBorder,
                    width: DwoMetrics.hairlineOf(context),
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

/// 面板里的一个分组：默认 padding 5、gap 2。
class DwoPopupGroup extends StatelessWidget {
  const DwoPopupGroup({
    super.key,
    required this.children,
    this.padding = const EdgeInsets.all(DwoMetrics.shellPopupGroupPadding),
  });

  final List<Widget> children;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: DwoMetrics.shellPopupGroupGap,
      children: children,
    ),
  );
}

/// 分组之间的分隔带：整条高 8，中间一条 1px `$border-soft`，左右留白不贴边。
class DwoPopupSeparator extends StatelessWidget {
  const DwoPopupSeparator({
    super.key,
    this.inset = DwoMetrics.shellPopupGroupPadding,
  });

  /// 左右留白；已在 [DwoPopupGroup] 内（自带 5px 边距）时可传 `0` 避免重复缩进。
  final double inset;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: DwoMetrics.shellPopupSeparatorHeight,
    child: Padding(
      padding: EdgeInsets.symmetric(horizontal: inset),
      child: Center(
        child: SizedBox(
          height: 1,
          width: double.infinity,
          child: ColoredBox(color: context.dwo.borderSoft),
        ),
      ),
    ),
  );
}

/// 面板里的一行。
///
/// [description] 非空时是「标题 + 说明」两行（策略菜单那种 60 高的项），
/// 否则就是一行 32 高。[meta] 会紧跟标题、用 `$text-2` 的小号字。
class DwoPopupItem extends StatefulWidget {
  const DwoPopupItem({
    super.key,
    required this.title,
    this.description,
    this.meta,
    this.leading,
    this.trailing,
    this.leadingWidget,
    this.trailingWidget,
    this.underTitle,
    this.onPressed,
    this.enabled = true,
    this.selected = false,
    this.toggled,
    this.height,
    this.leadingSize = DwoMetrics.shellPopupItemIcon,
    this.trailingSize,
    this.foreground,
    this.leadingColor,
    this.marquee = false,
    this.hoverShadow = false,
  });

  final String title;
  final String? description;
  final String? meta;
  final IconData? leading;
  final IconData? trailing;

  /// 自定义前置控件（优先于 [leading] 图标），用于状态圆点 / 加载指示器等。
  final Widget? leadingWidget;

  /// 自定义尾部控件（优先于 [trailing] 图标），用于行内统计文字 / 小按钮。
  final Widget? trailingWidget;

  /// Optional second line beneath the title, within the same menu row.
  final Widget? underTitle;

  final VoidCallback? onPressed;
  final bool enabled;

  /// 悬停高亮（设计稿里选中项直接画成 `$menu-hover` 底）。
  final bool selected;

  /// Exposes an independent on/off state without painting a selection.
  final bool? toggled;

  final double? height;
  final double leadingSize;

  /// 尾部图标的尺寸；默认跟 [leadingSize] 一致。
  final double? trailingSize;

  /// 标题颜色；默认 `$text`，禁用时 `$text-disabled`。
  final Color? foreground;

  /// 图标颜色；默认跟随 [foreground]，但禁用时统一 `$text-disabled`。
  final Color? leadingColor;

  /// 标题过长时悬停滚动而不是省略号。
  final bool marquee;

  /// 可选的行悬停阴影。
  final bool hoverShadow;

  @override
  State<DwoPopupItem> createState() => _DwoPopupItemState();
}

class _DwoPopupItemState extends State<DwoPopupItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final enabled = widget.enabled && widget.onPressed != null;
    final foreground =
        widget.foreground ??
        (widget.enabled ? dwo.textPrimary : dwo.textDisabled);
    final iconColor =
        widget.leadingColor ??
        (widget.enabled ? dwo.textPrimary : dwo.textDisabled);

    var leadingContent = widget.leadingWidget;
    if (leadingContent == null && widget.leading != null) {
      leadingContent = Icon(
        widget.leading,
        size: widget.leadingSize,
        color: iconColor,
      );
    }
    var trailingContent = widget.trailingWidget;
    if (trailingContent == null && widget.trailing != null) {
      trailingContent = Icon(
        widget.trailing,
        size: widget.trailingSize ?? widget.leadingSize,
        color: foreground,
      );
    }

    final title = Text(
      widget.title,
      style: DwoText.shellMenuItem.copyWith(color: foreground),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );

    final content = widget.underTitle != null
        ? Row(
            spacing: DwoMetrics.shellPopupItemGap,
            children: [
              ?leadingContent,
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [title, widget.underTitle!],
                ),
              ),
              ?trailingContent,
            ],
          )
        : widget.description == null
        ? Row(
            spacing: DwoMetrics.shellPopupItemGap,
            children: [
              ?leadingContent,
              Expanded(
                child: widget.marquee && enabled
                    ? DwoMarqueeText(
                        text: widget.title,
                        style: DwoText.shellMenuItem.copyWith(
                          color: foreground,
                        ),
                      )
                    : title,
              ),
              if (widget.meta case final meta?)
                Text(
                  meta,
                  style: DwoText.shellMenuMeta.copyWith(
                    color: dwo.textSecondary,
                  ),
                ),
              ?trailingContent,
            ],
          )
        : Row(
            spacing: DwoMetrics.shellPopupItemGap,
            children: [
              ?leadingContent,
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    title,
                    Text(
                      widget.description!,
                      style: DwoText.shellMenuDesc.copyWith(
                        color: dwo.textSecondary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              ?trailingContent,
            ],
          );

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: DwoAction(
        selected: widget.selected ? true : null,
        toggled: widget.toggled,
        radius: DwoMetrics.shellPopupItemRadius,
        onPressed: enabled ? widget.onPressed : null,
        child: Container(
          height: widget.height ?? DwoMetrics.shellPopupItemHeight,
          padding: DwoMetrics.shellPopupItemPadding,
          decoration: BoxDecoration(
            color: (widget.selected || (_hovered && enabled))
                ? dwo.menuHover
                : null,
            borderRadius: BorderRadius.circular(
              DwoMetrics.shellPopupItemRadius,
            ),
            boxShadow: widget.hoverShadow && _hovered && enabled
                ? [dwo.selectedShadow]
                : null,
          ),
          child: Center(child: content),
        ),
      ),
    );
  }
}

/// 锚定在触发控件上的统一浮层菜单宿主。
///
/// 使用 [DwoPopupPlacement] + [DwoAnimatedPopupEntry] + [DwoPopupTransition]，
/// 默认向下展开、接近视口底边时自动翻向上方，点击别处收起。
class DwoAnchoredPopup extends StatefulWidget {
  const DwoAnchoredPopup({
    super.key,
    required this.child,
    required this.popupBuilder,
    this.width = DwoMetrics.menuWidth,
    this.estimatedHeight = 160,
    this.enabled = true,
    this.alignLeft = false,
    this.onOpenChanged,
  });

  final Widget child;
  final Widget Function(BuildContext context, VoidCallback close) popupBuilder;
  final double width;
  final double estimatedHeight;
  final bool alignLeft;
  final bool enabled;
  final ValueChanged<bool>? onOpenChanged;

  @override
  State<DwoAnchoredPopup> createState() => DwoAnchoredPopupState();
}

class DwoAnchoredPopupState extends State<DwoAnchoredPopup>
    with SingleTickerProviderStateMixin {
  final _anchorKey = GlobalKey();
  final _link = LayerLink();
  late final DwoAnimatedPopupEntry _popup = DwoAnimatedPopupEntry(vsync: this);

  bool get isOpen => _popup.isOpen;

  @override
  void dispose() {
    _popup.dispose();
    super.dispose();
  }

  void toggle() {
    if (!widget.enabled) return;
    if (_popup.isOpen) {
      close();
    } else {
      open();
    }
  }

  void open() {
    if (!widget.enabled || _popup.isOpen) return;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    final anchor = _anchorKey.currentContext?.findRenderObject() as RenderBox?;
    if (overlay == null || anchor == null || !anchor.hasSize) return;

    final placement = DwoPopupPlacement(
      context: context,
      overlay: overlay,
      anchor: anchor,
      height: widget.estimatedHeight,
      width: widget.width,
      alignLeft: widget.alignLeft,
    );

    widget.onOpenChanged?.call(true);
    _popup.show(
      overlay,
      (popupContext) => Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              ignoring: !_popup.isOpen,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: close,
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
              child: Material(
                type: MaterialType.transparency,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: placement.maxHeight,
                    maxWidth: placement.popupWidth,
                  ),
                  child: widget.popupBuilder(popupContext, close),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void close() {
    if (!_popup.isOpen) return;
    widget.onOpenChanged?.call(false);
    _popup.hide();
  }

  @override
  Widget build(BuildContext context) {
    return CompositedTransformTarget(
      link: _link,
      child: KeyedSubtree(
        key: _anchorKey,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: toggle,
          child: widget.child,
        ),
      ),
    );
  }
}
