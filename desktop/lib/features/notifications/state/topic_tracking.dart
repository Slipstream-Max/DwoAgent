import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../connection/model/connection_profile.dart';
import '../../shell/state/shell_controller.dart';
import '../model/notification_models.dart';
import '../notification_presenter.dart';
import 'notification_prefs.dart';

String notificationHostId(DaemonConnection connection) =>
    notificationProfileId(connection.profile);

String notificationProfileId(ConnectionProfile profile) {
  return sha256
      .convert(
        utf8.encode(
          jsonEncode([
            profile.id,
            profile.pairingHostId ?? profile.endpoint.toString(),
          ]),
        ),
      )
      .toString();
}

class TopicTracking extends Notifier<String?> {
  @override
  String? build() {
    final connection = ref.watch(daemonConnectionProvider);
    if (connection == null) return null;
    final host = notificationHostId(connection);
    return ref.watch(
      notificationPrefsProvider.select((s) {
        final p = s.value;
        return p != null && p.liveUpdates ? p.trackedTopics[host] : null;
      }),
    );
  }

  Future<void> track(String sessionId) async {
    final connection = ref.read(daemonConnectionProvider);
    if (connection == null || sessionId.isEmpty) return;
    await ref
        .read(notificationPrefsProvider.notifier)
        .setTrackedTopic(notificationHostId(connection), sessionId);
  }

  Future<void> untrack() async {
    final connection = ref.read(daemonConnectionProvider);
    if (connection == null) return;
    await ref
        .read(notificationPrefsProvider.notifier)
        .setTrackedTopic(
          notificationHostId(connection),
          null,
          ifCurrent: state,
        );
  }
}

final topicTrackingProvider = NotifierProvider<TopicTracking, String?>(
  TopicTracking.new,
);
final trackedSessionIdProvider = Provider<String?>(
  (ref) => ref.watch(topicTrackingProvider),
);

String _activity(String? action, bool en) => switch (action) {
  'completed' => en ? 'Completed' : '已完成',
  'thinking' => en ? 'Thinking' : '思考中',
  'answering' => en ? 'Replying' : '正在回答',
  'reading' => en ? 'Reading files' : '正在读取文件',
  'editing' => en ? 'Editing files' : '正在修改文件',
  'planning' => en ? 'Planning' : '正在规划',
  'delegating' => en ? 'Delegating' : '正在分配任务',
  'compacting' => en ? 'Compacting' : '正在压缩上下文',
  'approval' => en ? 'Needs approval' : '等待批准',
  'question' => en ? 'Needs an answer' : '等待回答',
  _ => en ? 'Running' : '运行中',
};

int? _number(Object? value) => value is int && value >= 0 ? value : null;

TopicProgress? topicProgressCard({
  required String profileId,
  required String host,
  required String sessionId,
  required String title,
  required Map<String, Object?> frame,
  String? approvalId,
  required bool en,
}) {
  final action = frame['action'];
  if (const {'idle', 'failed', 'cancelled', 'removed'}.contains(action)) {
    return null;
  }
  final todo = frame['todo'];
  final count = _number(todo is Map ? todo['total'] : null);
  final completed = _number(todo is Map ? todo['done'] : null);
  final total =
      count != null &&
          count > 0 &&
          count <= 100000 &&
          completed != null &&
          completed <= count
      ? count
      : null;
  final done = total == null ? null : completed;
  final current = _number(todo is Map ? todo['current'] : null);
  final label = todo is Map ? todo['label'] : null;
  final context = _number(frame['contextPercent']);
  final status = _activity(action is String ? action : null, en);
  final topic = String.fromCharCodes(
    title.replaceAll(RegExp(r'\s+'), ' ').trim().runes.take(52),
  );
  final pending = action == 'approval' || action == 'question';
  final finished = action == 'completed';
  final step =
      !pending &&
          total != null &&
          current != null &&
          current > 0 &&
          current <= total
      ? (en ? 'Step $current' : '第 $current 项')
      : null;
  final hint =
      !en &&
          !pending &&
          label is String &&
          label.trim().isNotEmpty &&
          label.length <= 22 &&
          !status.contains(label)
      ? label
      : step;
  final body = [
    if (!finished && hint != null) hint,
    status,
    if (total != null) 'Todo $done/$total',
    if (context != null && context <= 100)
      en ? 'Context $context%' : '上下文 $context%',
  ].join('  ');
  return (
    profileId: profileId,
    host: host,
    sessionId: sessionId,
    title: topic.isEmpty ? 'DwoAgent' : topic,
    body: body,
    finished: finished,
    done: done,
    total: total,
    approvalId: action == 'approval' ? approvalId : null,
  );
}

// The compact surface always describes this computer's entire inbox. The
// expanded card may instead show a particular tracked topic or pending request.
final inboxSummaryHostProvider = Provider<void>((ref) {
  final live = ref.watch(inboxLiveUpdatesProvider);
  if (live == null) return;
  final connection = ref.watch(daemonConnectionProvider);
  final prefs = ref.watch(notificationPrefsProvider).value;
  final granted = ref.watch(notificationAccessGrantedProvider).value;
  if (connection == null ||
      prefs == null ||
      !prefs.liveUpdates ||
      granted != true) {
    live.inventory(null, running: 0, pending: false);
    return;
  }
  void update({bool renew = false}) {
    final rows = ref.read(shellControllerProvider.notifier).sessionSummaries;
    int running = 0;
    final newest = rows.where((r) {
      if (r.waitingPermission || r.pendingApproval != null) {
        return prefs.permission != NotificationTrigger.never;
      }
      if (r.pendingQuestionnaireId?.isNotEmpty == true) {
        return prefs.questionnaire != NotificationTrigger.never;
      }
      if (r.running) running++;
      return r.running;
    }).toList();
    int priority(bool approval, bool question) => approval
        ? 2
        : question
        ? 1
        : 0;
    newest.sort((a, b) {
      final p = priority(b.waitingPermission, b.pendingQuestionnaireId != null)
          .compareTo(
            priority(a.waitingPermission, a.pendingQuestionnaireId != null),
          );
      return p != 0 ? p : (b.updatedAtMs ?? 0).compareTo(a.updatedAtMs ?? 0);
    });
    final row = newest.firstOrNull;
    final approval = row?.pendingApproval;
    final pending =
        row?.waitingPermission == true || row?.pendingQuestionnaireId != null;
    final en = DwoL10n.current.isEnglish;
    final summary = row == null
        ? null
        : topicProgressCard(
            profileId: connection.profile.id,
            host: notificationHostId(connection),
            sessionId: row.id,
            title: row.title,
            approvalId: approval?.id,
            frame: {
              'action': row.waitingPermission
                  ? 'approval'
                  : pending
                  ? 'question'
                  : 'running',
            },
            en: en,
          );
    live.inventory(summary, running: running, pending: pending, renew: renew);
  }

  update();
  ref.listen(
    shellControllerProvider.select((s) => (s.projects, s.workSessions)),
    (_, _) => update(),
  );
  // Refresh only the local OS timeout. Never fetch transcripts for the count.
  final timer = Timer.periodic(const Duration(seconds: 42), (_) {
    if (ref.mounted && live.showingInventory) update(renew: true);
  });
  ref.onDispose(timer.cancel);
});

// Keep this subscription independent of widget paints, tab selection, and
// the lifetime of a heavy session.watch. No polling on older hosts.
final topicProgressHostProvider = Provider<void>((ref) {
  final live = ref.watch(inboxLiveUpdatesProvider);
  if (live == null) return;
  final connection = ref.watch(daemonConnectionProvider);
  final id = ref.watch(trackedSessionIdProvider);
  if (id == null ||
      connection == null ||
      !ref.watch(
        notificationAccessGrantedProvider.select(
          (value) => value.value == true,
        ),
      )) {
    live.update(null);
    return;
  }
  final host = notificationHostId(connection);
  final supports = connection.supports('session.progress.watch');
  final prefs = ref.read(notificationPrefsProvider.notifier);
  bool active = true;
  Timer? retry;
  Timer? recheck;
  Timer? dismiss;
  int request = 0;
  int changes = 0;
  StreamSubscription<Map<String, Object?>>? events;
  Map<String, Object?>? frame;
  bool ended = false;
  bool wasActive = false;
  bool seenRow = false;
  ({String phase, int? finished})? inventory;
  bool current() =>
      active &&
      ref.mounted &&
      identical(ref.read(daemonConnectionProvider), connection) &&
      ref.read(trackedSessionIdProvider) == id;

  void finish(Object? result, [Map<String, Object?>? snapshot]) {
    ended = true;
    recheck?.cancel();
    retry?.cancel();
    // A session summary can arrive before the final progress snapshot.
    // Only the latter carries the actual Todo counts (including a cleared plan).
    if (wasActive && result == 'completed') {
      if (snapshot != null) frame = snapshot;
      live.update(
        topicProgressCard(
          profileId: connection.profile.id,
          host: host,
          sessionId: id,
          title:
              ref
                  .read(shellControllerProvider.notifier)
                  .sessionSummary(id)
                  ?.title ??
              '',
          frame: {...?frame, 'action': 'completed'},
          en: DwoL10n.current.isEnglish,
        ),
      );
      dismiss ??= Timer(topicCompletionLifetime, () {
        if (!current() || !ended) return;
        wasActive = false;
        frame = null;
        dismiss = null;
        live.update(null);
      });
      return;
    }
    if (result == null || result == 'idle') {
      if (dismiss != null) return;
    } else {
      dismiss?.cancel();
      dismiss = null;
      wasActive = false;
    }
    frame = null;
    live.update(null);
  }

  late final Future<void> Function({bool retryOnce}) subscribe;

  void render({bool confirmed = false}) {
    if (!current()) return;
    final row = ref.read(shellControllerProvider.notifier).sessionSummary(id);
    if (row == null && seenRow) {
      finish('removed');
      inventory = null;
      return;
    }
    if (row != null) {
      seenRow = true;
      final phase = row.pendingQuestionnaireId != null
          ? 'question'
          : row.waitingPermission
          ? 'approval'
          : row.compacting
          ? 'compacting'
          : row.running
          ? 'running'
          : 'idle';
      final next = (phase: phase, finished: row.finishedAtMs);
      if (next != inventory) {
        final previous = inventory;
        inventory = next;
        if (phase == 'idle') {
          finish(row.turnResult?.name);
          return;
        }
        // A new active turn or a resolved request invalidates the previous
        // progress. Unrelated changes in the list must never revive it.
        if (ended) {
          frame = null;
          dismiss?.cancel();
          dismiss = null;
        } else if (previous != null && previous.phase != 'running') {
          // Resolving a prompt changes the activity, not the Todo list.
          frame = {...?frame, 'action': phase};
        }
        ended = false;
      }
    }
    if (ended || inventory?.phase == 'idle') return;
    final phase = inventory?.phase;
    final data = frame;
    final action = phase != null && phase != 'running'
        ? phase
        : data?['action'] ?? phase ?? 'idle';
    final card = topicProgressCard(
      profileId: connection.profile.id,
      host: host,
      sessionId: id,
      title: row?.title ?? '',
      frame: {...?data, 'action': action},
      approvalId: row?.pendingApproval?.id,
      en: DwoL10n.current.isEnglish,
    );
    if (card != null) wasActive = true;
    live.update(card, renew: confirmed);
    if (card != null && supports && (confirmed || recheck?.isActive != true)) {
      // Refresh only the one tracked snapshot after a silent interval. There
      // is no history read or periodic traffic for idle/untracked sessions.
      recheck?.cancel();
      recheck = Timer(const Duration(seconds: 40), () {
        if (current() && !ended) unawaited(subscribe());
      });
    }
  }

  void accept(Map<String, Object?> update) {
    if (!current() ||
        update['sessionId'] != id ||
        update['action'] is! String) {
      return;
    }
    changes++;
    final action = update['action'];
    if (const {
      'idle',
      'completed',
      'failed',
      'cancelled',
      'removed',
    }.contains(action)) {
      finish(action, update);
      if (action == 'removed') {
        unawaited(prefs.setTrackedTopic(host, null, ifCurrent: id));
      }
      return;
    }
    // Until the compact list confirms a new run, a queued action from the
    // previous turn cannot bring a finished notification back.
    if (ended) return;
    frame = update;
    render(confirmed: true);
  }

  subscribe = ({bool retryOnce = true}) async {
    if (!current()) return;
    final attempt = ++request;
    final before = changes;
    retry?.cancel();
    try {
      final first = await connection.rpc
          .watchSessionProgress(id)
          .timeout(const Duration(seconds: 8));
      if (!current() || attempt != request || changes != before) return;
      accept(first);
    } catch (_) {
      if (!current() || attempt != request || changes != before) return;
      if (retryOnce) {
        retry = Timer(
          const Duration(seconds: 3),
          () => unawaited(subscribe(retryOnce: false)),
        );
      } else {
        // Don't keep extending an unverified activity after network loss.
        live.update(null);
        if (!ended) {
          retry = Timer(
            const Duration(seconds: 40),
            () => unawaited(subscribe()),
          );
        }
      }
    }
  };

  ref.listen(daemonEventsProvider, (_, next) {
    final event = next.asData?.value;
    if (!current() || event == null) return;
    if (event.name == 'session.resync') {
      if (supports) unawaited(subscribe());
      return;
    }
    if (event.params['sessionId'] != id) return;
    // Finish even when the user muted completion alerts, a final progress
    // frame was missed, or the app has no visible chat to rebuild.
    if (event.name == 'session.notified' &&
        !event.isReplay &&
        const {
          'completed',
          'failed',
          'cancelled',
        }.contains(event.params['kind'])) {
      changes++;
      finish(event.params['kind']);
    }
    if (event.name == 'session.changed') {
      if (event.params['removed'] == true) {
        changes++;
        finish('removed');
        unawaited(prefs.setTrackedTopic(host, null, ifCurrent: id));
      } else if (event.params['session']
          case {'status': 'idle', 'sessionId': final String changedId}
          when changedId == id) {
        final summary = event.params['session'] as Map;
        if (summary['pendingQuestionnaireId'] == null &&
            summary['pendingApproval'] == null) {
          changes++;
          finish(summary['lastTurnStatus']);
        }
      }
    }
  });
  ref.listen(
    shellControllerProvider.select((s) => (s.projects, s.workSessions)),
    (_, next) => render(),
  );
  final lifecycle = AppLifecycleListener(
    onResume: () {
      if (!current()) return;
      if (supports) {
        unawaited(subscribe());
      } else {
        render();
      }
    },
  );
  ref.onDispose(() {
    active = false;
    lifecycle.dispose();
    dismiss?.cancel();
    retry?.cancel();
    recheck?.cancel();
    unawaited(events?.cancel());
    if (supports) {
      unawaited(
        connection.rpc.unwatchSessionProgress().catchError((Object _) {}),
      );
    }
    live.update(null);
  });
  render();
  if (supports) {
    events = connection.transport.sessionProgress.listen(accept);
    unawaited(subscribe());
  }
});
