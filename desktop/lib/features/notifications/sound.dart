import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';

typedef _MessageBeepNative = Int32 Function(Uint32 type);
typedef _MessageBeepDart = int Function(int type);

_MessageBeepDart? _messageBeep() {
  if (!Platform.isWindows) return null;
  try {
    return DynamicLibrary.open('user32.dll')
        .lookupFunction<_MessageBeepNative, _MessageBeepDart>('MessageBeep');
  } catch (_) {
    return null;
  }
}

final _beep = _messageBeep();

/// 播放一次系统提示音；关闭时静默。
///
/// 暂时只提供一个声音，所以直接走 `MessageBeep`，不再区分音色。
Future<void> playNotificationSound(bool enabled) async {
  if (!enabled) return;
  final beep = _beep;
  if (beep != null) {
    // MB_ICONASTERISK
    beep(0x00000040);
    return;
  }
  await SystemSound.play(SystemSoundType.alert);
}
