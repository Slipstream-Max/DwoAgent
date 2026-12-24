import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import '../../app_shell/client_platform.dart';
import '../../app_shell/toast.dart';
import '../../daemon/daemon_connection.dart';
import '../../l10n/dwo_l10n.dart';
import '../shell/state/shell_controller.dart';
import '../tasks/state/tasks_controller.dart';
import 'model/notification_models.dart';
import 'notification_dispatch.dart';
import 'notification_presenter.dart';
import 'sound.dart';
import 'state/notification_prefs.dart';
import 'state/topic_tracking.dart';
import 'window_focus.dart';

/// 去重表是进程级的：同一批事件在断线重连时会重放一遍。
final NotificationDedupe _dedupe = NotificationDedupe();

/// 接收会话事件、周期任务启动和本机「立即运行」的最终结果，转成系统通知。
///
/// 事件本身由后端统一判断「值得叫人」的时机（回合结束 / 权限 / 问卷），
/// 这里只负责按本地三档开关、窗口焦点和提示音决定要不要出声。
///
/// 判定规则在 [NotificationDispatcher] 里，本组件只做「事件 → 依赖」的接线，
/// 这样那些规则不依赖 widget 也能测。
class DwoNotificationHost extends ConsumerWidget {
  const DwoNotificationHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (Platform.isAndroid || Platform.isIOS) {
      ref.watch(inboxSummaryHostProvider);
      ref.watch(topicProgressHostProvider);
    }
    ref.listen(manualRunResultsProvider, (_, result) {
      if (result == null) return;
      unawaited(
        _notifyTask(
          ref,
          manualRunContent(result),
          sessionId: result.run?.sessionId ?? '',
          isError: !result.succeeded,
        ),
      );
    });
    ref.listen(daemonEventsProvider, (_, next) {
      final event = next.asData?.value;
      if (event == null) return;
      if (event.name == 'schedule.run_recorded') {
        // 重连补发的任务可能已经结束，启动提醒只消费实时事件。
        if (!event.isReplay) _onTaskStart(ref, event.params);
        return;
      }
      if (event.name != 'session.notified' || event.isReplay) return;
      final kind = event.params['kind'];
      if ((kind == NotificationKind.completed ||
              kind == NotificationKind.failed) &&
          ref
              .read(manualRunResultsProvider.notifier)
              .coversTurn(
                event.params['turnId'] as String?,
                event.params['sessionId'] as String?,
              )) {
        return;
      }
      unawaited(_dispatch(ref, event.params));
    });
    return child;
  }

  void _onTaskStart(WidgetRef ref, Map<String, Object?> params) {
    if (params case {
      'scheduled': true,
      'status': 'running',
      'runId': String runId,
      'name': String name,
      'sessionId': String sessionId,
    }) {
      if (runId.isEmpty || name.isEmpty || sessionId.isEmpty) return;
      if (!_dedupe.admit('task-start|$runId')) return;
      unawaited(
        _notifyTask(
          ref,
          NotificationContent(
            title: DwoL10n.current.isEnglish
                ? 'Automation started · $name'
                : '自动化已启动 · $name',
            body: DwoL10n.translate('点击查看本次执行'),
          ),
          sessionId: sessionId,
          automatic: true,
        ),
      );
    }
  }

  NotificationDispatcher _dispatcher(
    WidgetRef ref,
    NotificationPreferences prefs,
    String kind, {
    String? approvalId,
  }) {
    final connection = ref.read(daemonConnectionProvider);
    final host = taskRunHostKey(connection);
    final presenter = ref.read(notificationPresenterProvider);
    return NotificationDispatcher(
      presenter:
          Platform.isAndroid &&
              connection != null &&
              presenter is LocalNotificationPresenter
          ? AndroidTopicPresenter(
              connection.profile.id,
              notificationHostId(connection),
              kind,
              approvalId: approvalId,
            )
          : presenter,
      preferences: prefs,
      windowFocused: ref.read(windowFocusProvider),
      dedupe: _dedupe,
      playSound: playNotificationSound,
      openSession: (sessionId) {
        if (ref.context.mounted &&
            taskRunHostKey(ref.read(daemonConnectionProvider)) == host) {
          unawaited(_openSession(ref, sessionId));
        }
      },
    );
  }

  Future<void> _notifyTask(
    WidgetRef ref,
    NotificationContent content, {
    required String sessionId,
    bool isError = false,
    bool automatic = false,
  }) async {
    final host = taskRunHostKey(ref.read(daemonConnectionProvider));
    void showResult() {
      if (!ref.context.mounted) return;
      ref
          .read(toastProvider.notifier)
          .show('${content.title}\n${content.body}', isError: isError);
    }

    final prefs = await ref
        .read(notificationPrefsProvider.future)
        .catchError((Object _) => const NotificationPreferences());
    if (!ref.context.mounted ||
        taskRunHostKey(ref.read(daemonConnectionProvider)) != host) {
      return;
    }
    final kind = automatic ? 'automation' : (isError ? 'failed' : 'completed');
    final outcome = await _dispatcher(ref, prefs, kind).dispatchTask(
      content,
      automatic: automatic,
      sessionId: sessionId,
      onTap: () async {
        await _focusWindow();
        if (!ref.context.mounted) return;
        if (sessionId.isEmpty ||
            taskRunHostKey(ref.read(daemonConnectionProvider)) != host) {
          showResult();
          return;
        }
        await _showSession(ref, sessionId);
      },
    );
    if (automatic &&
        (outcome == NotificationOutcome.muted ||
            outcome == NotificationOutcome.suppressedByFocus)) {
      return;
    }
    if (outcome != NotificationOutcome.shown) showResult();
  }

  Future<void> _dispatch(WidgetRef ref, Map<String, Object?> params) async {
    // The first session event can arrive before settings have ever been opened.
    // Wait for the user's actual preferences and discard events from a previous host.
    final host = ref.read(daemonConnectionProvider);
    final NotificationPreferences preferences;
    try {
      preferences = await ref.read(notificationPrefsProvider.future);
    } catch (error) {
      debugPrint('无法读取通知偏好：$error');
      return;
    }
    if (!ref.context.mounted || ref.read(daemonConnectionProvider) != host) {
      return;
    }
    final kind = params['kind'] as String? ?? '';
    final approval = params['pendingApproval'];
    final outcome = await _dispatcher(
      ref,
      preferences,
      kind,
      approvalId: approval is Map && approval['id'] is String
          ? approval['id'] as String
          : null,
    ).dispatch(params);
    if (outcome == NotificationOutcome.failed) {
      // 通知没送达（例如 Linux 上没有 notification daemon）：提示音已经响过，
      // 这里只留一条可诊断的日志。
      debugPrint('系统通知未送达（${params['kind']}），已降级为只响提示音');
    }
  }

  Future<void> _focusWindow() async {
    try {
      await windowManager.show();
      await windowManager.focus();
    } catch (_) {
      // 非桌面平台（或窗口还未初始化）只打开会话。
    }
  }

  Future<void> _openSession(WidgetRef ref, String sessionId) async {
    await _focusWindow();
    if (!ref.context.mounted) return;
    await _showSession(ref, sessionId);
  }

  Future<void> _showSession(WidgetRef ref, String sessionId) async {
    final opened = await ref
        .read(shellControllerProvider.notifier)
        .openSessionByIdAfterRefresh(sessionId);
    if (opened && ref.context.mounted && ref.read(mobileClientProvider)) {
      inboxAction.value = InboxAction.showSession;
    }
  }
}
