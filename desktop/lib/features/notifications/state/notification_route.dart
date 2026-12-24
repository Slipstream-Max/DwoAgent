import 'dart:async';

import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app_shell/toast.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../daemon/daemon_repository.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../connection/state/connection_controller.dart';
import '../../shell/state/shell_controller.dart';
import '../notification_presenter.dart';
import 'notification_prefs.dart';
import 'topic_tracking.dart';

/// MobileClient owns the initial handshake. Afterwards a tap must wait for
/// both a usable transport and the phone shell belonging to that computer.
final notificationRouteProvider = Provider.autoDispose<void>((ref) {
  NotificationTarget? pending;
  NotificationTarget? probing;
  NotificationTarget? submitted;
  DaemonConnection? opening;
  Timer? deadline;
  bool switching = false;

  bool current(NotificationTarget tap) =>
      ref.mounted && notificationTarget.value == tap;

  bool onTargetHost(NotificationTarget tap, DaemonConnection host) {
    if (!current(tap) ||
        !identical(ref.read(daemonConnectionProvider), host) ||
        host.profile.id != tap.profileId ||
        notificationHostId(host) != tap.host) {
      return false;
    }
    final devices = ref.read(connectionControllerProvider).asData?.value;
    return devices != null &&
        devices.pendingId == null &&
        devices.activeId == tap.profileId &&
        devices.connections.any(
          (entry) =>
              entry.id == tap.profileId &&
              !entry.disabled &&
              notificationProfileId(entry) == tap.host,
        );
  }

  // A cached inbox row can belong to a replaced permission. Re-read just this
  // topic, then send the notification's original ID on the same transport.
  // session.respond also checks that ID atomically at the daemon.
  Future<void> respondIfPending(
    NotificationTarget tap,
    DaemonConnection host,
  ) async {
    final id = tap.approvalId;
    final allow = tap.allowOnce;
    if (id == null ||
        id.isEmpty ||
        allow == null ||
        submitted == tap ||
        !host.supports('session.respond') ||
        !host.supports('session.list.compact') ||
        !onTargetHost(tap, host)) {
      return;
    }
    final en = DwoL10n.current.isEnglish;
    void notify(String message, {bool error = false}) {
      if (onTargetHost(tap, host)) {
        ref.read(toastProvider.notifier).show(message, isError: error);
      }
    }

    try {
      final rows = await DaemonRepository(host)
          .sessions(compact: true, sessionIds: {tap.sessionId})
          .timeout(const Duration(seconds: 5));
      if (!onTargetHost(tap, host) || submitted == tap) return;
      final row = rows.length == 1 ? rows.single : null;
      final approval = row?['pendingApproval'];
      if (row?['sessionId'] != tap.sessionId ||
          approval is! Map ||
          approval['id'] != id) {
        notify(en ? 'This request is no longer pending.' : '这条批准请求已失效。');
        return;
      }
      // Never resubmit an ambiguous write after a reconnect or timeout.
      submitted = tap;
      final result = await host.rpc
          .sessionRespondPermission(
            sessionId: tap.sessionId,
            endpointId: 'mobile-notification',
            requestId: id,
            allowed: allow,
          )
          .timeout(const Duration(seconds: 8));
      if (result['resolved'] == true) {
        notify(
          allow
              ? (en ? 'Allowed once' : '已允许本次操作')
              : (en ? 'Denied' : '已拒绝本次操作'),
        );
        return;
      }
    } catch (_) {
      // Let the user review the original topic, even on an older host.
    }
    notify(
      en ? 'Check the approval status in the topic.' : '请在话题中确认审批状态。',
      error: true,
    );
  }

  void finish(NotificationTarget tap, [String? cn, String? en]) {
    if (!current(tap)) return;
    notificationTarget.value = null;
    if (cn != null && en != null) {
      ref
          .read(toastProvider.notifier)
          .show(DwoL10n.current.isEnglish ? en : cn, isError: true);
    }
  }

  Future<void> drain() async {
    if (!ref.mounted || switching) return;
    final tap = notificationTarget.value;
    if (tap == null) return;
    final devices = ref.read(connectionControllerProvider).asData?.value;
    if (devices == null || devices.pendingId != null) return;
    final profile = devices.connections
        .where(
          (entry) =>
              entry.id == tap.profileId &&
              !entry.disabled &&
              notificationProfileId(entry) == tap.host,
        )
        .firstOrNull;
    if (profile == null) {
      finish(
        tap,
        '原电脑已移除，请重新连接。',
        'The original computer is no longer paired.',
      );
      return;
    }
    if (tap.stop) {
      finish(tap);
      await ref
          .read(notificationPrefsProvider.notifier)
          .setTrackedTopic(tap.host, null, ifCurrent: tap.sessionId);
      return;
    }
    if (devices.activeId != profile.id) {
      switching = true;
      try {
        final result = await ref
            .read(connectionControllerProvider.notifier)
            .connect(profile);
        if (!result.ok) {
          finish(
            tap,
            '无法连接话题所在的电脑。',
            'Unable to connect to the original computer.',
          );
        }
      } catch (_) {
        finish(
          tap,
          '无法连接话题所在的电脑。',
          'Unable to connect to the original computer.',
        );
      } finally {
        switching = false;
        if (ref.mounted && notificationTarget.value != null) {
          scheduleMicrotask(drain);
        }
      }
      return;
    }

    final daemon = ref.read(daemonControllerProvider);
    final host = daemon.connection;
    if (host == null) {
      // activeId survives background socket loss. Resume the existing
      // connection attempt once, without resetting its backoff on each event.
      if (probing != tap && daemon.phase != DaemonConnectionPhase.connecting) {
        probing = tap;
        ref.read(daemonControllerProvider.notifier).probeOrReconnect();
      }
      return;
    }
    if (notificationHostId(host) != tap.host || identical(opening, host)) {
      return;
    }
    opening = host;
    try {
      final shell = ref.read(shellControllerProvider.notifier);
      await shell.ensureSessionSummary(tap.sessionId);
      if (!current(tap) ||
          !identical(ref.read(daemonConnectionProvider), host)) {
        return;
      }
      // A switch changes MobileRevealShell's key. Do not let the outgoing
      // shell consume the tap before its replacement is mounted.
      await WidgetsBinding.instance.endOfFrame;
      if (!current(tap) ||
          !identical(ref.read(daemonConnectionProvider), host)) {
        return;
      }
      if (shell.sessionSummary(tap.sessionId) == null) {
        finish(tap, '话题已归档或暂时不可用。', 'This topic is archived or unavailable.');
        return;
      }
      if (tap.approvalId != null && tap.allowOnce != null) {
        await respondIfPending(tap, host);
        if (!onTargetHost(tap, host)) return;
      }
      shell.openSessionById(tap.sessionId);
      inboxAction.value = InboxAction.showSession;
      finish(tap);
    } catch (_) {
      if (current(tap) && identical(ref.read(daemonConnectionProvider), host)) {
        finish(tap, '暂时无法打开该话题。', 'Could not open this topic.');
      }
    } finally {
      if (pending == tap && identical(opening, host)) opening = null;
    }
  }

  void queue() {
    if (notificationTarget.value != null) scheduleMicrotask(drain);
  }

  void onTap() {
    final tap = pending = notificationTarget.value;
    opening = null;
    probing = null;
    submitted = null;
    deadline?.cancel();
    if (tap == null) return;
    deadline = Timer(const Duration(seconds: 30), () {
      finish(
        tap,
        '打开话题超时，请检查电脑连接后重试。',
        'Opening the topic timed out. Check the connection and retry.',
      );
    });
    queue();
  }

  notificationTarget.addListener(onTap);
  ref.onDispose(() {
    deadline?.cancel();
    notificationTarget.removeListener(onTap);
  });
  ref.listen(connectionControllerProvider, (previous, next) {
    final tap = notificationTarget.value;
    if (tap == null) return;
    final devices = next.asData?.value;
    // An explicit disconnect or a later manual device selection wins.
    if (devices != null &&
        previous?.value?.activeId == tap.profileId &&
        (devices.activeId == null ||
            (devices.pendingId != null &&
                devices.pendingId != tap.profileId))) {
      finish(tap);
      return;
    }
    queue();
  });
  ref.listen(daemonControllerProvider, (_, next) => queue());
  onTap();
});
