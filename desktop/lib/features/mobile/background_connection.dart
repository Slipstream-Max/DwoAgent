import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../daemon/daemon_connection.dart';
import '../notifications/state/notification_prefs.dart';

const _channel = MethodChannel('com.dwoagent.mobile/background_connection');

typedef BackgroundConnectionState = ({bool running, bool exempt});

Future<bool> _request(String action) async {
  if (!Platform.isAndroid) return false;
  try {
    return await _channel.invokeMethod<bool>(action) == true;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}

Future<bool> openBatterySettings() => _request('openBatterySettings');

Future<void> stopBackgroundConnection() async {
  await _request('stop');
}

/// One visible service for the phone's existing RPC connection. A transient
/// network loss must leave the service running so the normal retry can finish.
final backgroundConnectionProvider =
    FutureProvider.autoDispose<BackgroundConnectionState?>((ref) async {
      if (!Platform.isAndroid) return null;
      final lifecycle = AppLifecycleListener(onResume: ref.invalidateSelf);
      ref.onDispose(lifecycle.dispose);
      final enabled = ref.watch(
        notificationPrefsProvider.select((s) => s.value?.backgroundConnection),
      );
      final paired = ref.watch(
        daemonControllerProvider.select(
          (s) =>
              s.connection != null ||
              s.phase == DaemonConnectionPhase.reconnecting,
        ),
      );
      final visible =
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
      if (enabled == false || !paired) {
        // Also cancels a start request still waiting for Android.
        await stopBackgroundConnection();
      } else if (enabled == true && visible) {
        // The native side checks the actual channel and notification permission.
        // Restoring a saved preference must never trigger a permission dialog.
        await _request('start');
      }
      if (!ref.mounted) return null;
      try {
        final status = await _channel.invokeMapMethod<String, Object?>(
          'status',
        );
        if (status == null) return null;
        return (
          running: status['running'] == true,
          exempt: status['exempt'] == true,
        );
      } on MissingPluginException {
        return null;
      } on PlatformException {
        return null;
      }
    });
