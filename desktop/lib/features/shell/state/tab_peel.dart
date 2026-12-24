import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Tab「贴边 → 脱开」的剥离进度（0 = 贴死侧栏，1 = 完全拉开）。
///
/// 两个值分开是因为它们跟着的对象不同：
/// - [drag]：被拖起来那条自己的进度，拖影的左反角按它长；
/// - [surface]：**左边槽位**的进度，内容区左上角的圆角按它长。
///
/// 拖一条不是活动项的 Tab 时，反角该长（[drag] 涨），但内容区左上角还盖在
/// 别的 Tab 底下没被揭开，圆角得保持 14 —— 所以两个值不能合成一个。
///
/// 只有标题栏里的标签条会写（只有它在量拖影画到哪了）；工作区用
/// `ValueListenableBuilder` 读，不会把整棵 ChatSurface 拖着重建。
class ShellTabPeel {
  final ValueNotifier<double> drag = ValueNotifier<double>(0);

  /// 初值是 1（圆角满值）：没有标题栏量的时候（单独挂工作区的测试），
  /// 内容区该保持原来那个 14 的左上角，而不是被收成直角。
  final ValueNotifier<double> surface = ValueNotifier<double>(1);

  /// 左边第一条正被悬停（且它不是选中项）。
  ///
  /// 悬停底色只铺到 Tab 自己的底边，内容区左上角那块圆角又是挖空的 ——
  /// 两段之间会露出一条背景色的月牙。工作区读这个值，把挖空的那块补成
  /// 同一个悬停色；圆角形状不动，选中态也不受影响。
  final ValueNotifier<bool> firstHovered = ValueNotifier<bool>(false);
}

final shellTabPeelProvider = Provider<ShellTabPeel>((ref) {
  final peel = ShellTabPeel();
  ref.onDispose(peel.drag.dispose);
  ref.onDispose(peel.surface.dispose);
  ref.onDispose(peel.firstHovered.dispose);
  return peel;
});
