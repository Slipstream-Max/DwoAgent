import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/dwo_l10n.dart';

part 'inbox_live_updates.dart';

/// Visible title and body of a system notification.
@immutable
class NotificationContent {
  const NotificationContent({required this.title, required this.body});

  final String title;
  final String body;

  @override
  bool operator ==(Object other) =>
      other is NotificationContent &&
      other.title == title &&
      other.body == body;

  @override
  int get hashCode => Object.hash(title, body);

  @override
  String toString() => 'NotificationContent($title, $body)';
}

/// Captured payload dispatched to the platform notification backend.
@immutable
class LocalNotificationRequest {
  const LocalNotificationRequest({
    required this.id,
    required this.title,
    required this.body,
    required this.details,
    required this.payload,
  });

  final int id;
  final String title;
  final String body;
  final NotificationDetails details;
  final String payload;
}

/// Whether the current platform supports OS notifications (desktop + mobile).
bool get hostSupportsSystemNotification =>
    Platform.isWindows ||
    Platform.isMacOS ||
    Platform.isLinux ||
    Platform.isAndroid ||
    Platform.isIOS;

/// Dispatches a notification to the OS notification center.
abstract interface class NotificationPresenter {
  bool get supported;

  Future<void> show(
    NotificationContent content, {
    required String sessionId,
    required VoidCallback onTap,
  });
}

final FlutterLocalNotificationsPlugin _plugin =
    FlutterLocalNotificationsPlugin();

/// Reading authorization is safe at startup. Requesting it belongs exclusively
/// to a user gesture in the Android settings screen.
typedef AndroidNotificationAccess = ({
  Future<bool?> Function() check,
  Future<bool?> Function() request,
});

final androidNotificationAccessProvider = Provider<AndroidNotificationAccess?>((
  ref,
) {
  if (!Platform.isAndroid) return null;
  final android = _plugin
      .resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin
      >();
  return (
    check: () async => android?.areNotificationsEnabled(),
    request: () async => android?.requestNotificationsPermission(),
  );
});

final notificationAccessGrantedProvider = FutureProvider.autoDispose<bool>((
  ref,
) async {
  final access = ref.watch(androidNotificationAccessProvider);
  if (access == null) return true;
  final lifecycle = AppLifecycleListener(onResume: ref.invalidateSelf);
  ref.onDispose(lifecycle.dispose);
  return await access.check() == true;
});

final LinkedHashMap<String, VoidCallback> _tapHandlers =
    LinkedHashMap<String, VoidCallback>();
const int _maxTrackedTapHandlers = 24;
int _nextNotificationId = 1;
bool _initialized = false;

/// Initializes cross-platform system notifications (Windows, macOS, Linux,
/// Android, iOS) and routes notification taps back to the active session.
Future<void> initializeDwoNotifications() async {
  if (_initialized || !hostSupportsSystemNotification) return;
  const settings = InitializationSettings(
    android: AndroidInitializationSettings('ic_dwo_notification'),
    iOS: DarwinInitializationSettings(
      requestAlertPermission: true,
      requestSoundPermission: false,
      requestBadgePermission: false,
    ),
    macOS: DarwinInitializationSettings(
      requestAlertPermission: true,
      requestSoundPermission: false,
      requestBadgePermission: false,
    ),
    linux: LinuxInitializationSettings(
      defaultActionName: 'Open',
      defaultSuppressSound: true,
    ),
    windows: WindowsInitializationSettings(
      appName: 'DwoAgent',
      appUserModelId: 'DwoAgent.Desktop',
      guid: 'd8f9e4c2-7b31-4a5d-9c21-8e6f4a1b3c90',
    ),
  );
  await _plugin.initialize(
    settings: settings,
    onDidReceiveNotificationResponse: (response) {
      if (_handleInboxAction(response)) return;
      final payload = response.payload;
      if (payload == null) return;
      _tapHandlers[payload]?.call();
    },
  );
  _initialized = true;
  if (Platform.isIOS) {
    _nativeAlerts.setMethodCallHandler((call) async {
      if (call.method == 'tap') _handleInboxPayload(call.arguments as String?);
    });
    _handleInboxPayload(
      await _nativeAlerts.invokeMethod<String>('takePendingTap'),
    );
  }
  if (Platform.isAndroid) {
    final launch = await _plugin.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp == true) {
      _handleInboxAction(launch?.notificationResponse);
    }
    // A previous process may have been stopped without detaching its host.
    await cancelTopicProgress();
  }
}

/// Cross-platform presenter backed by `flutter_local_notifications`.
///
/// System sound is always disabled across all five platforms because DWO plays
/// its own configurable notification chime in `sound.dart`.
class LocalNotificationPresenter implements NotificationPresenter {
  LocalNotificationPresenter({this.sender});

  /// Test hook replacing the actual plugin `.show(...)` call.
  final Future<void> Function(LocalNotificationRequest request)? sender;

  @override
  bool get supported => hostSupportsSystemNotification;

  /// Invokes the registered tap callback for [payload] (used by plugin
  /// response handling and unit tests).
  static void dispatchTap(String payload) => _tapHandlers[payload]?.call();

  static NotificationDetails buildSilentDetails() => NotificationDetails(
    android: const AndroidNotificationDetails(
      'dwo_sessions',
      'DWO Sessions',
      playSound: false,
      importance: Importance.defaultImportance,
      priority: Priority.defaultPriority,
    ),
    iOS: const DarwinNotificationDetails(presentSound: false),
    macOS: const DarwinNotificationDetails(presentSound: false),
    linux: const LinuxNotificationDetails(suppressSound: true),
    windows: WindowsNotificationDetails(
      audio: WindowsNotificationAudio.silent(),
    ),
  );

  @override
  Future<void> show(
    NotificationContent content, {
    required String sessionId,
    required VoidCallback onTap,
  }) async {
    final id = _nextNotificationId++;
    final payload = '$id:$sessionId';
    _track(payload, onTap);
    final request = LocalNotificationRequest(
      id: id,
      title: content.title,
      body: content.body,
      details: buildSilentDetails(),
      payload: payload,
    );
    await (sender ?? _send)(request);
  }

  static Future<void> _send(LocalNotificationRequest request) async {
    if (!_initialized) {
      await initializeDwoNotifications();
    }
    await _plugin.show(
      id: request.id,
      title: request.title,
      body: request.body,
      notificationDetails: request.details,
      payload: request.payload,
    );
  }

  void _track(String payload, VoidCallback onTap) {
    _tapHandlers.remove(payload);
    _tapHandlers[payload] = onTap;
    while (_tapHandlers.length > _maxTrackedTapHandlers) {
      _tapHandlers.remove(_tapHandlers.keys.first);
    }
  }
}

final notificationPresenterProvider = Provider<NotificationPresenter>(
  (ref) => LocalNotificationPresenter(),
);
