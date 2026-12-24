import 'package:flutter_riverpod/flutter_riverpod.dart';

/// DWO 主窗口是否在前台。默认 true：启动第一帧不会因为还没收到焦点事件
/// 就把通知当成「未聚焦」全发一遍。
class WindowFocusController extends Notifier<bool> {
  @override
  bool build() => true;

  void set(bool focused) {
    if (state != focused) state = focused;
  }
}

final windowFocusProvider = NotifierProvider<WindowFocusController, bool>(
  WindowFocusController.new,
);
