import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../model/settings_models.dart';
import '../state/settings_controller.dart';

/// 「界面字号」的倍率：15 是设计稿基准，对应 1.0。
double dwoUiFontScale(int fontSize) =>
    _fontScale(fontSize, SettingsSnapshot.fontScaleBase);

/// 「聊天字号」与界面字号共用 15 的倍率基准，但设置值彼此独立。
double dwoChatFontScale(int fontSize) =>
    _fontScale(fontSize, SettingsSnapshot.fontScaleBase);

double _fontScale(int fontSize, int base) {
  final clamped = fontSize.clamp(
    SettingsSnapshot.minFontSize,
    SettingsSnapshot.maxFontSize,
  );
  return clamped / base;
}

/// 界面字号：套在应用根上，让整棵树的文字都跟着设置走。
///
/// 倍率是相对设计稿的（15 → 1.0），所以默认设置不会改变任何一帧的外观。
class DwoUiFontScale extends ConsumerWidget {
  const DwoUiFontScale({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final fontSize = ref.watch(
      settingsControllerProvider.select(
        (state) =>
            // `value` keeps the previous snapshot while the controller
            // refreshes after a connection change. `asData` drops it, which
            // makes the whole UI briefly jump back to the default 15.
            state.value?.uiFontSize ?? SettingsSnapshot.defaultUiFontSize,
      ),
    );
    final base = MediaQuery.textScalerOf(context);
    final scale = dwoUiFontScale(fontSize);

    return DwoFontScaleScope(
      baseScaler: base,
      uiScale: scale,
      child: MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: DwoScaledTextScaler(base, scale)),
        child: child,
      ),
    );
  }
}

/// 聊天字号：只包住聊天区，并**覆盖**界面字号（而不是乘在它上面）。
///
/// 这样「界面字号」只管侧栏 / 设置 / 标题栏这些壳层，「聊天字号」只管
/// 对话正文和输入条；两个滑杆互不干扰。
class DwoChatFontScale extends ConsumerWidget {
  const DwoChatFontScale({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final fontSize = ref.watch(
      settingsControllerProvider.select(
        (state) =>
            state.value?.chatFontSize ?? SettingsSnapshot.defaultChatFontSize,
      ),
    );
    // 根上的 [DwoUiFontScale] 会把自己的基准系统缩放带下来；没有它时
    // （比如单独 pump 一个聊天页的单测）就直接从当前 MediaQuery 取。
    final scope = DwoFontScaleScope.maybeOf(context);
    final base = scope?.baseScaler ?? MediaQuery.textScalerOf(context);

    return MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: DwoScaledTextScaler(base, dwoChatFontScale(fontSize)),
      ),
      child: child,
    );
  }
}

/// 在聊天树内部把某个纯 UI 控件切回界面字号倍率。
class DwoUiFontScaleOverride extends StatelessWidget {
  const DwoUiFontScaleOverride({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scope = DwoFontScaleScope.maybeOf(context);
    if (scope == null) return child;
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: DwoScaledTextScaler(scope.baseScaler, scope.uiScale),
      ),
      child: child,
    );
  }
}

/// 记录「界面字号」已经套用过的倍率与系统基准，供聊天区覆盖时复用。
class DwoFontScaleScope extends InheritedWidget {
  const DwoFontScaleScope({
    super.key,
    required this.baseScaler,
    required this.uiScale,
    required super.child,
  });

  /// 套界面字号**之前**的系统缩放（无障碍字号）。
  final TextScaler baseScaler;

  /// 界面字号自己的倍率（默认 1.0）。
  final double uiScale;

  static DwoFontScaleScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DwoFontScaleScope>();

  @override
  bool updateShouldNotify(DwoFontScaleScope oldWidget) =>
      baseScaler != oldWidget.baseScaler || uiScale != oldWidget.uiScale;
}

/// 在系统缩放上再乘一个固定倍率，保留平台的无障碍字号。
@immutable
class DwoScaledTextScaler extends TextScaler {
  const DwoScaledTextScaler(this.base, this.factor) : assert(factor >= 0);

  final TextScaler base;
  final double factor;

  @override
  double scale(double fontSize) => base.scale(fontSize * factor);

  @override
  double get textScaleFactor => base.scale(1.0) * factor;

  @override
  bool operator ==(Object other) =>
      other is DwoScaledTextScaler &&
      other.base == base &&
      other.factor == factor;

  @override
  int get hashCode => Object.hash(base, factor);

  @override
  String toString() => 'DwoScaledTextScaler($base, ${factor}x)';
}
