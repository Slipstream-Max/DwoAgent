part of 'notification_presenter.dart';

const _liveInboxId = 0x44574f;
const _progressLifetime = Duration(seconds: 100);
const topicCompletionLifetime = Duration(seconds: 15);
const _nativeAlerts = MethodChannel('com.dwoagent.mobile/live_updates');

enum InboxAction { showSession }

final inboxAction = ValueNotifier<InboxAction?>(null);

/// Separate taps on the same topic are independent requests.
class NotificationTarget {
  NotificationTarget({
    required this.profileId,
    required this.host,
    required this.sessionId,
    required this.stop,
    this.approvalId,
    this.allowOnce,
  });
  final String profileId;
  final String host;
  final String sessionId;
  final bool stop;
  final String? approvalId;
  final bool? allowOnce;
}

// Persist only opaque IDs in PendingIntents, never the address, command or text.
final notificationTarget = ValueNotifier<NotificationTarget?>(null);

String _payload(String profileId, String host, String id) =>
    jsonEncode({'dwo': 2, 'profile': profileId, 'host': host, 'topic': id});

int _tapSequence = 0;

// MainActivity is exported. Neither a payload nor an action name is sufficient
// to approve anything. Only the private record for a one-shot Android action
// can supply a request ID and a decision.
Future<void> _approvalTap(
  String key,
  String payload,
  NotificationTarget open,
  int sequence,
) async {
  try {
    final result = await _nativeAlerts.invokeMapMethod<String, Object?>(
      'consumeApproval',
      {'key': key, 'payload': payload},
    );
    if (_tapSequence != sequence) return;
    if (result case {'id': final String id, 'allow': final bool allow}) {
      notificationTarget.value = NotificationTarget(
        profileId: open.profileId,
        host: open.host,
        sessionId: open.sessionId,
        stop: false,
        approvalId: id,
        allowOnce: allow,
      );
      return;
    }
  } on PlatformException {
    // Open the topic for manual review.
  } on MissingPluginException {
    // Older builds can still open the topic.
  }
  if (_tapSequence == sequence) notificationTarget.value = open;
}

bool _handleInboxAction(NotificationResponse? response) =>
    _handleInboxPayload(response?.payload, response?.actionId);

bool _handleInboxPayload(String? payload, [String? actionId]) {
  if (payload == null || payload.length > 2048 || !payload.startsWith('{')) {
    return false;
  }
  try {
    if (jsonDecode(payload) case {
      'dwo': 2,
      'profile': final String profile,
      'host': final String host,
      'topic': final String id,
    }) {
      if (id.isEmpty || host.isEmpty || profile.isEmpty) return false;
      final sequence = ++_tapSequence;
      final open = NotificationTarget(
        profileId: profile,
        host: host,
        sessionId: id,
        stop: actionId == 'stopTracking',
      );
      final key = actionId;
      if (key != null && key.startsWith('dwo.approval.')) {
        unawaited(_approvalTap(key, payload, open, sequence));
      } else {
        notificationTarget.value = open;
      }
      return true;
    }
  } on FormatException {
    return false;
  }
  return false;
}

String _tr(String cn, String en) => DwoL10n.current.isEnglish ? en : cn;

/// Leave sound, focus, duplicate suppression and scheduling to the shared
/// dispatcher. On Android, use a heads-up event and a durable tap target.
class AndroidTopicPresenter implements NotificationPresenter {
  AndroidTopicPresenter(
    this.profileId,
    this.host,
    this.kind, {
    this.approvalId,
  });
  final String? approvalId;
  final String profileId;
  final String host;
  final String kind;

  @override
  bool get supported => Platform.isAndroid;

  @override
  Future<void> show(
    NotificationContent content, {
    required String sessionId,
    required VoidCallback onTap,
  }) async {
    if (!_initialized) await initializeDwoNotifications();
    final payload = _payload(profileId, host, sessionId);
    final label = switch (kind) {
      'permission' => _tr('待批准', 'Approve'),
      'questionnaire' => _tr('待回答', 'Question'),
      'automation' => _tr('已启动', 'Started'),
      'failed' => _tr('执行失败', 'Failed'),
      _ => _tr('已完成', 'Done'),
    };
    final body = switch (kind) {
      'permission' => _tr('查看请求，核对后再批准', 'Review the request'),
      'questionnaire' => _tr('打开话题回答问题', 'Open the question'),
      'automation' => _tr('查看本次执行', 'View run'),
      _ => _tr('查看执行结果', 'View result'),
    };
    // Replace the previous alert for this topic, even after a cold start.
    final id =
        0x10000000 |
        int.parse(
          sha256.convert(utf8.encode(payload)).toString().substring(0, 7),
          radix: 16,
        );
    final title = String.fromCharCodes(
      content.title.replaceAll(RegExp(r'\s+'), ' ').runes.take(88),
    );
    final channel = _tr('话题提醒', 'Topic alerts');
    try {
      final posted = await _nativeAlerts.invokeMethod<bool>('publish', {
        'kind': kind,
        'id': id,
        'title': title,
        'body': body,
        'payload': payload,
        'shortText': label,
        if (kind == 'permission') ..._approvalLabels(approvalId),
        'channelName': channel,
        'openLabel': _tr('查看话题', 'Open topic'),
      });
      if (posted == true) return;
    } on MissingPluginException {
      // A build without the native template adapter still gets a regular alert.
    } on PlatformException {
      // A system can reject a template after accepting the channel.
    }
    await _plugin.show(
      id: id,
      title: title,
      body: body,
      payload: payload,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'dwo_session_events_v2',
          channel,
          icon: 'ic_dwo_notification',
          playSound: false,
          visibility: NotificationVisibility.private,
          importance: Importance.high,
          priority: Priority.high,
        ),
      ),
    );
  }
}

Map<String, Object?> _approvalLabels(String? id) => {
  if (id != null && id.isNotEmpty) ...{
    'approvalId': id,
    'allowLabel': _tr('允许一次', 'Allow once'),
    'denyLabel': _tr('拒绝', 'Deny'),
  },
};

typedef TopicProgress = ({
  String profileId,
  String host,
  String sessionId,
  String title,
  String body,
  String? approvalId,
  bool finished,
  int? done,
  int? total,
});

typedef _LiveCard = ({TopicProgress content, int running, bool tracked});

final inboxLiveUpdatesProvider = Provider<InboxLiveUpdates?>((ref) {
  if (!Platform.isAndroid && !Platform.isIOS) return null;
  final service = InboxLiveUpdates();
  if (Platform.isIOS) {
    final lifecycle = AppLifecycleListener(onResume: service.refresh);
    ref.onDispose(lifecycle.dispose);
  }
  ref.onDispose(service._dispose);
  return service;
});

final inboxCanPromoteProvider = FutureProvider.autoDispose<bool>((ref) async {
  final service = ref.watch(inboxLiveUpdatesProvider);
  if (service == null) return false;
  final listener = AppLifecycleListener(onResume: ref.invalidateSelf);
  ref.onDispose(listener.dispose);
  return service.canPromote();
});

/// One ongoing notification, strictly opt-in. The native presenter and the
/// fallback share an id, so a change in promotion never adds a second card.
class InboxLiveUpdates {
  final ValueNotifier<int> revision = ValueNotifier(0);
  TopicProgress? _tracking;
  TopicProgress? _inventory;
  bool _pending = false;
  int _running = 0;
  _LiveCard? _current;
  bool get showingInventory => _current?.tracked == false;
  Future<void> _writes = Future.value();
  ({_LiveCard topic, bool promoted})? _posted;
  bool _dirty = true;
  bool _dismissed = false;
  bool _disposed = false;
  final _age = Stopwatch();

  void _dispose() {
    _inventory = null;
    update(null);
    _disposed = true;
    revision.dispose();
  }

  Future<bool> canPromote() async {
    try {
      if (Platform.isIOS) {
        final status = await _nativeAlerts.invokeMapMethod<String, Object?>(
          'status',
        );
        return status?['allowed'] == true;
      }
      return await _plugin
              .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin
              >()
              ?.canPostPromotedNotifications() ==
          true;
    } catch (_) {
      return false;
    }
  }

  void update(TopicProgress? next, {bool renew = false}) {
    _tracking = next;
    _compose(renew);
  }

  void inventory(
    TopicProgress? next, {
    required int running,
    required bool pending,
    bool renew = false,
  }) {
    _inventory = next;
    _pending = pending;
    _running = running;
    _compose(renew);
  }

  void _compose(bool renew) {
    final content = _pending ? _inventory : _tracking ?? _inventory;
    final next = content == null
        ? null
        : (
            content: content,
            running: _running,
            tracked: !_pending && _tracking != null,
          );
    if (!_dirty &&
        _current == next &&
        !(renew &&
            next != null &&
            _age.elapsed >= const Duration(seconds: 35))) {
      return;
    }
    if (_current?.content.sessionId != next?.content.sessionId ||
        _current?.content.host != next?.content.host ||
        _current?.content.approvalId != next?.content.approvalId) {
      _dismissed = false;
      _posted = null;
    }
    _current = next;
    _enqueue(next);
  }

  Future<void> refresh() {
    if (!_dirty && _current == null) return _writes;
    return _enqueue(_current);
  }

  Future<void> _enqueue(_LiveCard? next) {
    _dirty = false;
    _writes = _writes.then((_) => _publish(next)).catchError((Object error) {
      if (_current == next) _dirty = true;
      debugPrint('DwoAgent live notification unavailable: $error');
    });
    return _writes;
  }

  Future<void> _publish(_LiveCard? next) async {
    if (!_initialized) await initializeDwoNotifications();
    if (next == null) {
      await cancelTopicProgress();
      _posted = null;
      if (!_disposed) revision.value++;
      return;
    }
    if (_disposed || _dismissed || _current != next) return;
    if (Platform.isIOS) {
      if (await _show(next, true)) {
        _age
          ..reset()
          ..start();
      } else if (_current == next) {
        _dirty = true;
      }
      if (!_disposed) revision.value++;
      return;
    }
    final android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    if (await android?.areNotificationsEnabled() != true) {
      _posted = null;
      if (_current == next) _dirty = true;
      return;
    }
    final promote = await canPromote();
    final posted = _posted;
    if (posted != null) {
      final active = await _plugin.getActiveNotifications();
      if (_disposed || _current != next) return;
      if (!active.any((n) => n.id == _liveInboxId) &&
          _age.elapsed <
              (posted.topic.content.finished
                  ? topicCompletionLifetime
                  : _progressLifetime)) {
        _dismissed = true;
        _posted = null;
        revision.value++;
        return;
      }
      if (_posted == (topic: next, promoted: promote) &&
          _age.elapsed < const Duration(seconds: 35)) {
        return;
      }
    }
    if (_disposed || _current != next) return;
    if (await _show(next, promote)) {
      _age
        ..reset()
        ..start();
      _posted = (topic: next, promoted: promote);
    } else {
      _posted = null;
      _dirty = true;
    }
    if (!_disposed) revision.value++;
  }

  Future<bool> _show(_LiveCard surface, bool promote) async {
    final next = surface.content;
    final lifetime = next.finished
        ? topicCompletionLifetime
        : _progressLifetime;
    final payload = _payload(next.profileId, next.host, next.sessionId);
    final stop = _tr('停止跟踪', 'Stop tracking');
    final channel = _tr('话题进度', 'Topic progress');
    try {
      return await _nativeAlerts.invokeMethod<bool>('publish', {
            'kind': 'progress',
            if (Platform.isIOS) ...{
              'finished': next.finished,
              'english': DwoL10n.current.isEnglish,
            },
            'timeoutMs': lifetime.inMilliseconds,
            'id': _liveInboxId,
            'title': next.title,
            'body': next.body,
            'shortText': surface.running.toString(),
            ..._approvalLabels(next.approvalId),
            'progress': next.done,
            'max': next.total,
            'promote': promote,
            'payload': payload,
            'channelName': channel,
            if (surface.tracked) 'stopLabel': stop,
            'openLabel': _tr('查看话题', 'Open topic'),
          }) ==
          true;
    } on MissingPluginException {
      // Use standard Android progress on builds without the native adapter.
    } on PlatformException {
      // Vendor template unavailable.
    }
    if (Platform.isIOS || _disposed || _current != surface) return false;
    await _plugin.show(
      id: _liveInboxId,
      title: next.title,
      body: next.body,
      payload: payload,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'dwo_inbox_live',
          channel,
          icon: 'ic_dwo_notification',
          ongoing: true,
          autoCancel: false,
          showProgress: next.total != null && next.done != null,
          maxProgress: next.total ?? 0,
          progress: next.done ?? 0,
          onlyAlertOnce: true,
          playSound: false,
          enableVibration: false,
          visibility: NotificationVisibility.private,
          category: AndroidNotificationCategory.progress,
          timeoutAfter: lifetime.inMilliseconds,
          actions: [
            if (surface.tracked)
              AndroidNotificationAction(
                'stopTracking',
                stop,
                showsUserInterface: true,
              ),
          ],
        ),
      ),
    );
    return true;
  }
}

Future<void> cancelTopicProgress() async {
  try {
    if (await _nativeAlerts.invokeMethod<bool>('cancel') != true) {
      await _plugin.cancel(id: _liveInboxId);
    }
  } on MissingPluginException {
    await _plugin.cancel(id: _liveInboxId);
  } on PlatformException {
    await _plugin.cancel(id: _liveInboxId);
  }
}
