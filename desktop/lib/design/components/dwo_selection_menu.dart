import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../tokens/dwo_metrics.dart';
import 'dwo_popup.dart';

/// 文本选择菜单（`复制` / `粘贴` / `全选`…）的外观。
///
/// Material 的 `AdaptiveTextSelectionToolbar` 在桌面端是一颗 M3 胶囊：
/// 无图标、行高按平台走，跟壳层里那套浮层（会话菜单 / 项目菜单）都不是
/// 一个语言。这里把 `contextMenuButtonItems` 直接翻成
/// [DwoPopupPanel] + [DwoPopupItem]，圆角 / 描边 / 行高 / hover 底色
/// 都跟右键会话行弹出来的那张菜单一模一样，只额外负责按锚点摆位置。
///
/// 用法（见各 `TextField` / `SelectionArea` 的 `contextMenuBuilder`）：
/// ```dart
/// TextField(contextMenuBuilder: dwoEditableContextMenu)
/// SelectionArea(contextMenuBuilder: dwoSelectableContextMenu)
/// ```
class DwoSelectionMenu extends StatelessWidget {
  const DwoSelectionMenu({
    super.key,
    required this.items,
    required this.anchors,
    this.onDismiss,
  });

  /// 框架给出的按钮（带 label / onPressed）。
  final List<ContextMenuButtonItem> items;

  /// 锚点：选区上方 / 下方两个点；右键时只有 `primaryAnchor`（指针位置）。
  final TextSelectionToolbarAnchors anchors;

  /// 点完某一项之后收起菜单。
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();

    // 编辑那三项归一组，其余（全选 / 删除 / 查找…）归一组；
    // 两组都有时中间垫一条分隔带（跟会话菜单的分组一样）。
    final editing = <Widget>[];
    final others = <Widget>[];
    for (final item in items) {
      final row = DwoPopupItem(
        leading: _iconOf(item.type),
        title: _labelOf(context, item),
        onPressed: item.onPressed == null
            ? null
            : () {
                item.onPressed!();
                onDismiss?.call();
              },
      );
      switch (item.type) {
        case ContextMenuButtonType.cut:
        case ContextMenuButtonType.copy:
        case ContextMenuButtonType.paste:
          editing.add(row);
        case _:
          others.add(row);
      }
    }

    return CustomSingleChildLayout(
      delegate: _DwoSelectionMenuLayout(
        primaryAnchor: anchors.primaryAnchor,
        secondaryAnchor: anchors.secondaryAnchor,
      ),
      child: DwoPopupPanel(
        width: DwoMetrics.menuWidth,
        child: DwoPopupGroup(
          children: [
            ...editing,
            if (editing.isNotEmpty && others.isNotEmpty)
              const DwoPopupSeparator(inset: 0),
            ...others,
          ],
        ),
      ),
    );
  }

  /// 用框架的本地化文案（`复制` / `粘贴` / `全选`…），英文界面自动切。
  static String _labelOf(BuildContext context, ContextMenuButtonItem item) {
    return AdaptiveTextSelectionToolbar.getButtonLabel(context, item);
  }

  static IconData? _iconOf(ContextMenuButtonType type) => switch (type) {
    ContextMenuButtonType.cut => FLucideIcons.scissors,
    ContextMenuButtonType.copy => FLucideIcons.copy,
    ContextMenuButtonType.paste => FLucideIcons.clipboardPaste,
    ContextMenuButtonType.selectAll => FLucideIcons.textSelect,
    ContextMenuButtonType.delete => FLucideIcons.trash2,
    ContextMenuButtonType.lookUp => FLucideIcons.bookOpen,
    ContextMenuButtonType.searchWeb => FLucideIcons.search,
    ContextMenuButtonType.share => FLucideIcons.share,
    ContextMenuButtonType.liveTextInput => FLucideIcons.scanText,
    ContextMenuButtonType.custom => FLucideIcons.sparkles,
  };
}

/// 给 `EditableTextState`（`TextField` / `SelectableText`）用的 builder。
Widget dwoEditableContextMenu(
  BuildContext context,
  EditableTextState editableTextState,
) {
  return DwoSelectionMenu(
    items: editableTextState.contextMenuButtonItems,
    anchors: editableTextState.contextMenuAnchors,
    onDismiss: editableTextState.hideToolbar,
  );
}

/// 给 `SelectableRegionState`（`SelectionArea`）用的 builder。
Widget dwoSelectableContextMenu(
  BuildContext context,
  SelectableRegionState selectableRegionState,
) {
  return DwoSelectionMenu(
    items: selectableRegionState.contextMenuButtonItems,
    anchors: selectableRegionState.contextMenuAnchors,
    onDismiss: selectableRegionState.hideToolbar,
  );
}

/// 选区菜单的定位：优先贴在选区下沿居中，放不下翻到上沿；
/// 右键（只有指针锚点）时从指针右下方展开。四周留 8 的安全边。
class _DwoSelectionMenuLayout extends SingleChildLayoutDelegate {
  _DwoSelectionMenuLayout({
    required this.primaryAnchor,
    required this.secondaryAnchor,
  });

  final Offset primaryAnchor;
  final Offset? secondaryAnchor;

  static const double _screenPadding = 8;
  static const double _anchorGap = DwoMetrics.selectionMenuGap;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    return BoxConstraints(
      maxWidth: math.max(0, constraints.maxWidth - _screenPadding * 2),
      maxHeight: math.max(0, constraints.maxHeight - _screenPadding * 2),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final maxX = math.max(
      _screenPadding,
      size.width - childSize.width - _screenPadding,
    );
    final maxY = math.max(
      _screenPadding,
      size.height - childSize.height - _screenPadding,
    );

    double x;
    double y;
    if (secondaryAnchor case final secondary?) {
      x = secondary.dx - childSize.width / 2;
      y = secondary.dy + _anchorGap;
      // 选区下方放不下就翻到选区上方。
      if (y > maxY) y = primaryAnchor.dy - _anchorGap - childSize.height;
    } else {
      x = primaryAnchor.dx;
      y = primaryAnchor.dy + _anchorGap;
      if (y > maxY) y = primaryAnchor.dy - _anchorGap - childSize.height;
      // 上下都放不下（矮窗口）时贴着下边，别把菜单顶出屏幕。
      if (y < _screenPadding) {
        y = math.min(maxY, primaryAnchor.dy + _anchorGap);
      }
    }

    return Offset(
      x.clamp(_screenPadding, maxX),
      y.clamp(_screenPadding, maxY),
    );
  }

  @override
  bool shouldRelayout(_DwoSelectionMenuLayout oldDelegate) {
    return primaryAnchor != oldDelegate.primaryAnchor ||
        secondaryAnchor != oldDelegate.secondaryAnchor;
  }
}
