import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../l10n/dwo_l10n.dart';
import '../tasks/model/task_models.dart';
import '../tasks/state/tasks_controller.dart';
import 'model/notification_models.dart';
import 'notification_presenter.dart';

/// 后端 `session.notify` 的 `kind` 取值。
abstract final class NotificationKind {
  static const String completed = 'completed';
  static const String failed = 'failed';
  static const String permission = 'permission';
  static const String questionnaire = 'questionnaire';
}

/// 重放窗口：断线重连会把旧事件补发一遍，超过这个时长的就不再打扰。
const Duration notificationReplayWindow = Duration(minutes: 2);

/// 去重表容量。
const int notificationDedupeCapacity = 200;

/// 这条事件属于哪一档开关；未知 kind 返回 null（不弹）。
NotificationTrigger? notificationTriggerFor(
  String kind,
  NotificationPreferences preferences,
) => switch (kind) {
  NotificationKind.completed ||
  NotificationKind.failed => preferences.completed,
  NotificationKind.permission => preferences.permission,
  NotificationKind.questionnaire => preferences.questionnaire,
  _ => null,
};

/// 开关 + 窗口焦点决定要不要弹。
bool notificationAllows(
  NotificationTrigger trigger, {
  required bool windowFocused,
}) => switch (trigger) {
  NotificationTrigger.never => false,
  NotificationTrigger.always => true,
  NotificationTrigger.unfocused => !windowFocused,
};

/// 事件是否太旧（`at == 0` 表示后端没给时间戳，按「不过期」处理）。
bool notificationIsStale({
  required int at,
  required int now,
  Duration window = notificationReplayWindow,
}) => at > 0 && now - at > window.inMilliseconds;

/// 通知标题前缀。
String notificationLabel(String kind) => switch (kind) {
  NotificationKind.completed => DwoL10n.translate('会话完成'),
  NotificationKind.failed => DwoL10n.translate('执行失败'),
  NotificationKind.permission => DwoL10n.translate('需要你的批准'),
  NotificationKind.questionnaire => DwoL10n.translate('等待你的回答'),
  _ => 'DWO',
};

/// 去重：`会话 + 类型 + 时间` 视为同一条，超过 [capacity] 丢最早的。
class NotificationDedupe {
  NotificationDedupe({this.capacity = notificationDedupeCapacity});

  final int capacity;
  final Set<String> _seen = <String>{};

  /// 第一次见到这个 key 返回 true。
  bool admit(String key) {
    if (!_seen.add(key)) return false;
    if (_seen.length > capacity) _seen.remove(_seen.first);
    return true;
  }

  /// 当前记住的条数（测试用）。
  int get length => _seen.length;
}

/// 一次分发的结果，用来回答「为什么没弹」。
enum NotificationOutcome {
  shown,
  ignoredKind,
  muted,
  suppressedByFocus,
  stale,
  duplicate,
  invalid,
  unsupported,
  failed,
}

/// 把一条 `session.notify` 事件变成系统通知。
///
/// 判定顺序与历史行为一致：类型开关 → 窗口焦点 → 重放窗口 → 参数 → 去重 →
/// 提示音 → 系统通知。提示音和通知互不牵连：响不出来也要把通知弹出去。
class NotificationDispatcher {
  NotificationDispatcher({
    required this.presenter,
    required this.preferences,
    required this.windowFocused,
    required this.openSession,
    required this.playSound,
    NotificationDedupe? dedupe,
    DateTime Function()? clock,
  }) : dedupe = dedupe ?? NotificationDedupe(),
       _clock = clock ?? DateTime.now;

  final NotificationPresenter presenter;
  final NotificationPreferences preferences;
  final bool windowFocused;

  /// 用户点击通知后回到哪个会话。
  final void Function(String sessionId) openSession;

  /// 播提示音（`sound.dart`）；测试可替换。
  final Future<void> Function(bool enabled) playSound;

  final NotificationDedupe dedupe;
  final DateTime Function() _clock;

  Future<NotificationOutcome> dispatch(Map<String, Object?> params) async {
    final kind = params['kind'] as String? ?? '';
    final trigger = notificationTriggerFor(kind, preferences);
    if (trigger == null) return NotificationOutcome.ignoredKind;
    if (!notificationAllows(trigger, windowFocused: windowFocused)) {
      return trigger == NotificationTrigger.never
          ? NotificationOutcome.muted
          : NotificationOutcome.suppressedByFocus;
    }

    final at = (params['at'] as num?)?.toInt() ?? 0;
    if (notificationIsStale(at: at, now: _clock().millisecondsSinceEpoch)) {
      return NotificationOutcome.stale;
    }

    final sessionId = params['sessionId'] as String? ?? '';
    if (sessionId.isEmpty) return NotificationOutcome.invalid;
    if (!dedupe.admit('$sessionId|$kind|$at')) {
      return NotificationOutcome.duplicate;
    }

    final title = params['title'] as String? ?? '';
    final detail = (params['detail'] as String? ?? '').trim();
    final content = NotificationContent(
      title: '${notificationLabel(kind)} · $title',
      body: detail,
    );

    return _show(content, sessionId, () => openSession(sessionId));
  }

  /// 自动化启动和完成分别使用自己的开关。手动执行保留原有反馈。
  Future<NotificationOutcome> dispatchTask(
    NotificationContent content, {
    required String sessionId,
    required VoidCallback onTap,
    bool automatic = false,
  }) async {
    final trigger = automatic ? preferences.automation : preferences.completed;
    if (trigger == NotificationTrigger.never) {
      return NotificationOutcome.muted;
    }
    if (automatic &&
        !notificationAllows(trigger, windowFocused: windowFocused)) {
      return NotificationOutcome.suppressedByFocus;
    }
    return _show(content, sessionId, onTap);
  }

  Future<NotificationOutcome> _show(
    NotificationContent content,
    String sessionId,
    VoidCallback onTap,
  ) async {
    try {
      await playSound(preferences.sound);
    } catch (error) {
      debugPrint('通知提示音播放失败：$error');
    }

    if (!presenter.supported) return NotificationOutcome.unsupported;
    try {
      await presenter.show(content, sessionId: sessionId, onTap: onTap);
      return NotificationOutcome.shown;
    } catch (error) {
      debugPrint('系统通知发送失败：$error');
      return NotificationOutcome.failed;
    }
  }
}

NotificationContent manualRunContent(ManualRunResult result) {
  final run = result.run;
  final label = switch (run?.status) {
    TaskRunStatus.completed => '定时任务已完成',
    TaskRunStatus.cancelled => '定时任务已取消',
    TaskRunStatus.skipped || TaskRunStatus.missed => '定时任务未执行',
    null => '定时任务提交失败',
    _ => '定时任务执行失败',
  };
  return NotificationContent(
    title: '${DwoL10n.translate(label)} · ${result.name}',
    body: _taskPreview(_manualRunDetail(result)),
  );
}

String _manualRunDetail(ManualRunResult result) {
  final run = result.run;
  if (result.succeeded) {
    final response = run!.response.trim();
    return response.isEmpty
        ? DwoL10n.translate('任务执行成功，可在执行历史中查看结果')
        : response;
  }
  final error = (result.submissionError ?? run?.error ?? '').trim();
  final reason = switch (run?.finishReason) {
    'target_unavailable' => '目标会话不可用，请检查任务设置',
    'timeout' => '任务执行超时',
    _ when run?.status == TaskRunStatus.cancelled => '本次执行已取消',
    _ => null,
  };
  if (reason != null) {
    return [DwoL10n.translate(reason), if (error.isNotEmpty) error].join(' · ');
  }
  if (error.isEmpty) return DwoL10n.translate('未返回具体原因，请查看执行历史');
  // Model providers often return a JSON error envelope after the HTTP status.
  const auth = 'model provider authentication failed';
  if (!error.startsWith('$auth (HTTP ')) return error;
  final localized = error.replaceFirst(auth, DwoL10n.translate('认证失败'));
  final start = localized.indexOf('{');
  if (start < 0) return localized;
  try {
    if (jsonDecode(localized.substring(start)) case {
      'error': {'message': String message},
    }) {
      if (message.trim().isNotEmpty) {
        return '${localized.substring(0, start)}$message';
      }
    }
  } on FormatException {
    // Some providers return a truncated body. Keep the readable part.
  }
  return localized;
}

// A provider may echo credentials in its response. Keep raw diagnostics in
// run history and keep the lock-screen preview short.
String _taskPreview(String value) {
  final preview = value
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceAll(
        RegExp(r'\bBearer\s+[^\s",}]+', caseSensitive: false),
        'Bearer ***',
      )
      .replaceAll(RegExp(r'\bsk-[a-zA-Z0-9_-]{8,}'), '***')
      .replaceAllMapped(
        RegExp(
          r'(\b(?:api[_-]?key|access[_-]?token|token)"?\s*[:=]\s*"?)[^\s"&,}]+',
          caseSensitive: false,
        ),
        (match) => '${match[1]}***',
      );
  if (preview.length <= 220) return preview;
  return '${String.fromCharCodes(preview.runes.take(220))}…';
}
