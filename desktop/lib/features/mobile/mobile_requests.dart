import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../daemon/daemon_connection.dart';
import '../shell/state/chat_runtime.dart';
import '../shell/state/shell_controller.dart';

typedef MobileRequest = ({
  AcpPermission? permission,
  AcpQuestionnaire? question,
});

/// A newly opened tab can have an empty view before its snapshot arrives.
/// Keep the inventory request visible until there is a live one to display.
MobileRequest? mobileViewRequest(AcpSessionView? view) {
  final permission = view?.permissions.values.firstOrNull;
  final question = view?.questionnaires.values.firstOrNull;
  if (permission == null && question == null) return null;
  return (permission: permission, question: question);
}

// Reuse the paginated shell inventory. Opening the inbox must not load a
// transcript or create a session.watch subscription for every historical row.
final _summariesProvider = Provider.autoDispose((ref) {
  ref.watch(
    shellControllerProvider.select((s) => (s.projects, s.workSessions)),
  );
  return ref.read(shellControllerProvider.notifier).sessionSummaries.toList();
});

final mobileRequestsProvider = Provider.autoDispose<Map<String, MobileRequest>>(
  (ref) {
    final connection = ref.watch(daemonConnectionProvider);
    if (connection == null) return const {};
    final compact = connection.supports('session.list.compact');
    final legacy = compact ? null : ref.watch(_questionsProvider);
    final result = <String, MobileRequest>{};
    for (final session in ref.watch(_summariesProvider)) {
      final approval = session.pendingApproval;
      final qid = session.pendingQuestionnaireId;
      // The inventory needs only a stable action identity. Resolve the fields
      // when the user chooses to answer this particular request.
      final question = compact && qid != null && qid.isNotEmpty
          ? AcpQuestionnaire(qid, session.id, {'questionnaireId': qid})
          : legacy?[session.id];
      if (approval == null && question == null) continue;
      result[session.id] = (
        permission: approval == null
            ? null
            : AcpPermission.fromWire(approval.id, session.id, {
                'title': approval.title,
                'toolCall': {
                  'toolCallId': approval.toolCallId,
                  'title': approval.title,
                },
              }),
        question: question,
      );
    }
    return result;
  },
);

final _questionsProvider =
    NotifierProvider.autoDispose<_Questions, Map<String, AcpQuestionnaire>>(
      _Questions.new,
    );

Future<AcpQuestionnaire?> _loadQuestion(
  DaemonConnection connection,
  String id,
) async {
  final snapshot = await connection.rpc.sessionGet(id);
  if (snapshot['record']
      case {
        'pending_questionnaire': {
          'id': final String qid,
          'questions': final List questions,
        },
      }
      when qid.isNotEmpty && questions.isNotEmpty) {
    return AcpQuestionnaire.fromWire(qid, id, {
      'questionnaireId': qid,
      'questions': questions,
    });
  }
  return null;
}

typedef _QuestionKey = ({
  DaemonConnection connection,
  String sessionId,
  Object questionId,
});

// Only the explicit reply UI watches this provider. Reject responses from
// a replaced question and keep in-flight reads scoped to their host.
final mobileQuestionDetailProvider = FutureProvider.autoDispose
    .family<AcpQuestionnaire?, _QuestionKey>((ref, key) async {
      final question = await _loadQuestion(key.connection, key.sessionId);
      return question?.id == key.questionId ? question : null;
    });

class _Questions extends Notifier<Map<String, AcpQuestionnaire>> {
  @override
  Map<String, AcpQuestionnaire> build() {
    final connection = ref.watch(daemonConnectionProvider);
    if (connection == null || connection.supports('session.list.compact')) {
      return const {};
    }

    // Older lists have no questionnaire IDs. Keep their event-driven probes.
    final checking = <String>{};
    final again = <String>{};
    var disposed = false;
    ref.onDispose(() => disposed = true);

    Future<void> check(String id) async {
      if (disposed) return;
      if (!checking.add(id)) {
        again.add(id);
        return;
      }
      try {
        final question = await _loadQuestion(connection, id);
        if (disposed) return;
        if (question != null) {
          if (state[id]?.id != question.id) {
            state = {...state, id: question};
          }
        } else if (state.containsKey(id)) {
          state = {...state}..remove(id);
        }
      } catch (_) {
        // A transient status failure must not blank the inbox.
      } finally {
        checking.remove(id);
        if (again.remove(id)) unawaited(check(id));
      }
    }

    ref.listen(_summariesProvider, (previous, next) {
      final running = {
        for (final s in previous ?? const [])
          if (s.running) s.id,
      };
      for (final s in next) {
        if (s.running && !running.contains(s.id)) unawaited(check(s.id));
      }
    }, fireImmediately: true);
    ref.listen(daemonEventsProvider, (_, next) {
      final event = next.asData?.value;
      final id = event?.params['sessionId'];
      if (event == null || id is! String || id.isEmpty) return;
      // A questionnaire may outlive its turn. Only a fresh snapshot can
      // determine whether it was answered from another client.
      if ((event.name == 'session.notified' &&
              event.params['kind'] == 'questionnaire') ||
          (event.name == 'session.changed' &&
              (state.containsKey(id) || checking.contains(id)))) {
        unawaited(check(id));
      }
    });
    return const {};
  }
}
