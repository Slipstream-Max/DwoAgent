import 'dart:ui';

import 'package:flutter/foundation.dart';

/// 一次拖拽落在工作区里的哪个吸附位。
///
/// 第一个会话拖进来时只看左右（上下两格等价）；已经有两个窗格之后
/// 才按四象限吸附，第三个会话会把命中的那一列从中间劈开，第四个
/// 会话补齐另一列。
enum ShellSplitSlot {
  leftTop,
  leftBottom,
  rightTop,
  rightBottom;

  bool get isLeft => this == leftTop || this == leftBottom;

  bool get isTop => this == leftTop || this == rightTop;
}

/// 窗格在分屏区域里的归一化位置（0~1，原点左上）。
@immutable
class ShellSplitPlacement {
  const ShellSplitPlacement({
    required this.tabId,
    required this.slot,
    required this.rect,
  });

  final String tabId;
  final ShellSplitSlot slot;
  final Rect rect;
}

/// 一个分屏分组。
///
/// 只表达这一轮设计稿要的 1 / 2 / 3 / 4 个会话：
///
/// - 1 个：铺满，等待拖入第二个；
/// - 2 个：左右二等分；
/// - 3 个：一列一个铺满，另一列上下两个（哪一列被劈开由拖入的象限决定）；
/// - 4 个：2×2 四等分。
///
/// 左右两列各自最多放两个 Tab，所以不需要通用的树形布局；这也让分割线
/// 的拖动只需要维护一个横向比例 + 一个纵向比例。
@immutable
class ShellSplitGroup {
  const ShellSplitGroup({
    required this.anchorTabId,
    required this.leftTabs,
    required this.rightTabs,
    this.columnRatio = 0.5,
    this.rowRatio = 0.5,
    this.locked = false,
  });

  /// 发起分屏的那张 Tab（只用于取消分组时找入口，不参与布局）。
  final String anchorTabId;

  /// 左列从上到下的 Tab id（最多两个）。
  final List<String> leftTabs;

  /// 右列从上到下的 Tab id（最多两个）。
  final List<String> rightTabs;

  /// 左右分割线的位置（左侧宽度占比）。
  final double columnRatio;

  /// 被劈开的那一列里，上格的高度占比。
  final double rowRatio;

  /// 拖完并按过分屏按钮之后为 true：紫色高亮收起，拖拽新增窗格停止，
  /// 分割线仍然可以调。
  final bool locked;

  factory ShellSplitGroup.single(String tabId) => ShellSplitGroup(
    anchorTabId: tabId,
    leftTabs: [tabId],
    rightTabs: const [],
  );

  int get paneCount => leftTabs.length + rightTabs.length;

  List<String> get tabIds => [...leftTabs, ...rightTabs];

  bool contains(String tabId) =>
      leftTabs.contains(tabId) || rightTabs.contains(tabId);

  ShellSplitSlot? slotOf(String tabId) {
    final left = leftTabs.indexOf(tabId);
    if (left >= 0) {
      return left == 0 ? ShellSplitSlot.leftTop : ShellSplitSlot.leftBottom;
    }
    final right = rightTabs.indexOf(tabId);
    if (right >= 0) {
      return right == 0 ? ShellSplitSlot.rightTop : ShellSplitSlot.rightBottom;
    }
    return null;
  }

  ShellSplitGroup copyWith({
    String? anchorTabId,
    List<String>? leftTabs,
    List<String>? rightTabs,
    double? columnRatio,
    double? rowRatio,
    bool? locked,
  }) => ShellSplitGroup(
    anchorTabId: anchorTabId ?? this.anchorTabId,
    leftTabs: leftTabs ?? this.leftTabs,
    rightTabs: rightTabs ?? this.rightTabs,
    columnRatio: columnRatio ?? this.columnRatio,
    rowRatio: rowRatio ?? this.rowRatio,
    locked: locked ?? this.locked,
  );

  /// 把 [tabId] 放到 [slot] 对应的位置。
  ///
  /// 返回 `this` 表示拖不进来（已经满了 / 重复 / 已经在组里）。
  ShellSplitGroup addPane(String tabId, ShellSplitSlot slot) {
    if (contains(tabId) || paneCount >= 4) return this;

    // 只有一个窗格时，左右两侧都可以作为落点；新会话落在用户指的那一边，
    // 原来的会话自动让到另一边。
    if (paneCount == 1) {
      final existing = tabIds.single;
      return copyWith(
        leftTabs: slot.isLeft ? [tabId] : [existing],
        rightTabs: slot.isLeft ? [existing] : [tabId],
        columnRatio: 0.5,
        rowRatio: 0.5,
      );
    }

    // 已有两个窗格：命中哪一列，就把哪一列从中间劈开，凑成 1 + 2。
    if (paneCount == 2) {
      if (slot.isLeft) {
        final existing = leftTabs.isEmpty ? tabIds.first : leftTabs.single;
        return copyWith(
          leftTabs: slot.isTop ? [tabId, existing] : [existing, tabId],
          columnRatio: 0.5,
          rowRatio: 0.5,
        );
      }
      final existing = rightTabs.isEmpty ? tabIds.last : rightTabs.single;
      return copyWith(
        rightTabs: slot.isTop ? [tabId, existing] : [existing, tabId],
        columnRatio: 0.5,
        rowRatio: 0.5,
      );
    }

    // 已有三个窗格：只有一列还空着一格，第四个会话补进去就是 2×2。
    // 落点的上下决定它排在空列的上面还是下面。
    if (leftTabs.length == 1) {
      final existing = leftTabs.single;
      return copyWith(
        leftTabs: slot.isTop ? [tabId, existing] : [existing, tabId],
        columnRatio: 0.5,
        rowRatio: 0.5,
      );
    }
    if (rightTabs.length == 1) {
      final existing = rightTabs.single;
      return copyWith(
        rightTabs: slot.isTop ? [tabId, existing] : [existing, tabId],
        columnRatio: 0.5,
        rowRatio: 0.5,
      );
    }
    return this;
  }

  /// 某个 Tab 被关掉 / 清单刷新掉之后，把分组整理回合法形状。
  ///
  /// 少于两个会话时返回 null —— 这时已经没什么可分的了，壳层会把分组收掉。
  ShellSplitGroup? prune(Set<String> validTabIds) {
    final left = [
      for (final id in leftTabs)
        if (validTabIds.contains(id)) id,
    ];
    final right = [
      for (final id in rightTabs)
        if (validTabIds.contains(id)) id,
    ];
    // 清单刷新 / 关掉别的标签时列表没变，不能顺手把用户拖过的比例重置
    // 回 0.5。
    if (left.length == leftTabs.length && right.length == rightTabs.length) {
      return this;
    }
    final all = [...left, ...right];
    if (all.length <= 1) return null;

    final anchor = all.contains(anchorTabId) ? anchorTabId : all.first;
    if (all.length == 2) {
      return copyWith(
        anchorTabId: anchor,
        leftTabs: [all[0]],
        rightTabs: [all[1]],
        columnRatio: 0.5,
        rowRatio: 0.5,
      );
    }
    if (all.length == 3) {
      if (left.length == 2 && right.length == 1) {
        return copyWith(anchorTabId: anchor, leftTabs: left, rightTabs: right);
      }
      if (left.length == 1 && right.length == 2) {
        return copyWith(anchorTabId: anchor, leftTabs: left, rightTabs: right);
      }
      return copyWith(
        anchorTabId: anchor,
        leftTabs: [all[0]],
        rightTabs: [all[1], all[2]],
        columnRatio: 0.5,
        rowRatio: 0.5,
      );
    }
    return copyWith(
      anchorTabId: anchor,
      leftTabs: [all[0], all[1]],
      rightTabs: [all[2], all[3]],
      columnRatio: 0.5,
      rowRatio: 0.5,
    );
  }
}

/// 分屏区域里每个窗格的归一化矩形。
///
/// 1 个窗格时铺满；2 个时左右对半；3 个时一列上下两个、另一列铺满；
/// 4 个时 2×2。返回顺序保持「左列从上到下，右列从上到下」。
List<ShellSplitPlacement> splitPlacementsFor(ShellSplitGroup group) {
  final column = _ratio(group.columnRatio);
  final row = _ratio(group.rowRatio);
  final left = group.leftTabs;
  final right = group.rightTabs;
  final placements = <ShellSplitPlacement>[];

  void add(String tabId, ShellSplitSlot slot, Rect rect) {
    placements.add(ShellSplitPlacement(tabId: tabId, slot: slot, rect: rect));
  }

  if (left.isEmpty && right.isEmpty) return const [];
  if (left.isEmpty) {
    if (right.length == 1) {
      add(right[0], ShellSplitSlot.rightTop, const Rect.fromLTWH(0, 0, 1, 1));
    } else {
      add(right[0], ShellSplitSlot.rightTop, Rect.fromLTWH(0, 0, 1, row));
      add(
        right[1],
        ShellSplitSlot.rightBottom,
        Rect.fromLTWH(0, row, 1, 1 - row),
      );
    }
    return placements;
  }
  if (right.isEmpty) {
    if (left.length == 1) {
      add(left[0], ShellSplitSlot.leftTop, const Rect.fromLTWH(0, 0, 1, 1));
    } else {
      add(left[0], ShellSplitSlot.leftTop, Rect.fromLTWH(0, 0, 1, row));
      add(
        left[1],
        ShellSplitSlot.leftBottom,
        Rect.fromLTWH(0, row, 1, 1 - row),
      );
    }
    return placements;
  }

  if (left.length == 1 && right.length == 1) {
    add(left[0], ShellSplitSlot.leftTop, Rect.fromLTWH(0, 0, column, 1));
    add(
      right[0],
      ShellSplitSlot.rightTop,
      Rect.fromLTWH(column, 0, 1 - column, 1),
    );
    return placements;
  }

  if (left.length == 2 && right.length == 1) {
    add(left[0], ShellSplitSlot.leftTop, Rect.fromLTWH(0, 0, column, row));
    add(
      left[1],
      ShellSplitSlot.leftBottom,
      Rect.fromLTWH(0, row, column, 1 - row),
    );
    add(
      right[0],
      ShellSplitSlot.rightTop,
      Rect.fromLTWH(column, 0, 1 - column, 1),
    );
    return placements;
  }

  if (left.length == 1 && right.length == 2) {
    add(left[0], ShellSplitSlot.leftTop, Rect.fromLTWH(0, 0, column, 1));
    add(
      right[0],
      ShellSplitSlot.rightTop,
      Rect.fromLTWH(column, 0, 1 - column, row),
    );
    add(
      right[1],
      ShellSplitSlot.rightBottom,
      Rect.fromLTWH(column, row, 1 - column, 1 - row),
    );
    return placements;
  }

  add(left[0], ShellSplitSlot.leftTop, Rect.fromLTWH(0, 0, column, row));
  add(
    left[1],
    ShellSplitSlot.leftBottom,
    Rect.fromLTWH(0, row, column, 1 - row),
  );
  add(
    right[0],
    ShellSplitSlot.rightTop,
    Rect.fromLTWH(column, 0, 1 - column, row),
  );
  add(
    right[1],
    ShellSplitSlot.rightBottom,
    Rect.fromLTWH(column, row, 1 - column, 1 - row),
  );
  return placements;
}

/// 拖拽指针落在哪个吸附位。一个窗格时只看左右。
ShellSplitSlot splitSlotForPoint(
  Offset point,
  Size size,
  ShellSplitGroup group,
) {
  final left = point.dx < size.width / 2;
  if (group.paneCount <= 1) {
    return left ? ShellSplitSlot.leftTop : ShellSplitSlot.rightTop;
  }
  final top = point.dy < size.height / 2;
  if (left) return top ? ShellSplitSlot.leftTop : ShellSplitSlot.leftBottom;
  return top ? ShellSplitSlot.rightTop : ShellSplitSlot.rightBottom;
}

double _ratio(double value) => value.clamp(0.16, 0.84).toDouble();
