import 'dart:async';

import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/features/mobile/mobile_requests.dart';
import 'package:dwo_desktop/features/shell/data/project_repository.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/memory_daemon_transport.dart' show drain, linkProvider;
import 'support/scripted_repository.dart';

ProjectSession session(String id, {String? approval, bool running = false}) =>
    ProjectSession.fromList({
      'sessionId': id,
      'status': approval != null
          ? 'waiting_permission'
          : running
          ? 'running'
          : 'idle',
      'policy': 'confirm',
      if (approval != null)
        'pendingApproval': {
          'id': approval,
          'title': 'run_task',
          'toolCallId': 'tool-42',
        },
    });

class _Host extends ShellController {
  _Host() : super(fixtureMode: true);

  @override
  List<ProjectSession> sessionSummaries = [
    session('active', running: true),
    session('approval', approval: 'perm1'),
    for (var i = 0; i < 320; i++) session('old-$i'),
  ];

  void replace(ProjectSession summary) {
    sessionSummaries[sessionSummaries.indexWhere((s) => s.id == summary.id)] =
        summary;
    state = state.copyWith(projects: [...state.projects]);
  }
}

void main() {
  test('an empty live view does not hide a request from the inventory', () {
    expect(mobileViewRequest(null), isNull);
    const empty = AcpSessionView(sessionId: 's');
    expect(mobileViewRequest(empty), isNull);
    const permission = AcpPermission('p', 's', {});
    const question = AcpQuestionnaire('q', 's', {});
    final live = empty.copy(
      permissions: const {'p': permission},
      questionnaires: const {'q': question},
    );
    expect(mobileViewRequest(live), (
      permission: permission,
      question: question,
    ));
  });

  test('lightweight mobile requests follow current-host approvals and questionnaires without fetching history', () async {
    final events = StreamController<DwoEvent>();
    addTearDown(events.close);
    final sessions = _Host();
    final checks = <String>[];
    final responses = <String, Object?>{};
    final answers = <String, String>{'active': 'q1'};
    final connection = scriptedRepository(
      responses,
      onRequest: (name, args) {
        final id = args['sessionId'] as String;
        checks.add(id);
        responses[name] = {
          'record': {
            if (answers[id] case final questionId?)
              'pending_questionnaire': {
                'id': questionId,
                'questions': [
                  {
                    'question': 'Continue?',
                    'options': ['Yes', 'No'],
                  },
                ],
              },
          },
        };
      },
    ).connection;
    final container = ProviderContainer(
      overrides: [
        shellControllerProvider.overrideWith(() => sessions),
        daemonConnectionProvider.overrideWith((ref) => ref.watch(linkProvider)),
        daemonEventsProvider.overrideWith((_) => events.stream),
      ],
    );
    addTearDown(container.dispose);
    container.read(linkProvider.notifier).set(connection);
    container.listen(mobileRequestsProvider, (_, _) {});
    Map<String, MobileRequest> requests() =>
        container.read(mobileRequestsProvider);
    await drain();
    expect(checks, ['active', 'approval']);
    expect(requests()['active']?.question?.fields.single.options, [
      'Yes',
      'No',
    ]);
    expect(requests()['approval']?.permission?.id, 'perm1');
    expect(requests()['approval']?.permission?.params['toolCall'], {
      'toolCallId': 'tool-42',
      'title': 'run_task',
    });
    sessions.replace(session('approval', approval: 'perm2'));
    await drain();
    expect(requests()['approval']?.permission?.id, 'perm2');
    sessions.replace(session('approval'));
    await drain();
    expect(requests().containsKey('approval'), isFalse);
    expect(checks, hasLength(2));

    answers['old-10'] = 'q2';
    events.add(
      const DwoEvent(
        seq: 1,
        name: 'session.notified',
        params: {'sessionId': 'old-10', 'kind': 'questionnaire'},
      ),
    );
    await drain();
    expect(checks.last, 'old-10');
    expect(requests()['old-10']?.question?.id, 'q2');
    answers.remove('old-10');
    events.add(
      const DwoEvent(
        seq: 2,
        name: 'session.changed',
        params: {'sessionId': 'old-10'},
      ),
    );
    await drain();
    expect(requests().keys, ['active']);
    container.read(linkProvider.notifier).set(null);
    await drain();
    expect(requests(), isEmpty);
  });
}
