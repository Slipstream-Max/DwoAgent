import 'package:flutter/widgets.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/dwo_theme.dart';
import '../model/shell_models.dart';

/// 策略的图标。
///
/// 颜色与图标都**跟着模式走**，不跟"选中"走：`Full Access` 永远是橙色，
/// `Confirm` 永远是正常文字色；状态栏那个按钮显示的就是当前模式。
IconData shellPolicyIcon(ShellPolicy policy) => switch (policy) {
  ShellPolicy.fullAccess => FLucideIcons.shieldAlert,
  ShellPolicy.confirm => FLucideIcons.shieldCheck,
};

Color shellPolicyColor(BuildContext context, ShellPolicy policy) =>
    policy == ShellPolicy.fullAccess
    ? context.dwo.warning
    : context.dwo.textPrimary;
