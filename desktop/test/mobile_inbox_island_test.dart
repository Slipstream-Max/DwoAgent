import 'package:dwo_desktop/app_shell/client_platform.dart';
import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/mobile/mobile_requests.dart';
import 'package:dwo_desktop/features/mobile/mobile_reveal_shell.dart';
import 'package:dwo_desktop/features/notifications/model/notification_models.dart';
import 'package:dwo_desktop/features/notifications/notification_presenter.dart';
import 'package:dwo_desktop/features/notifications/state/notification_prefs.dart';
import 'package:dwo_desktop/features/notifications/state/topic_tracking.dart';
import 'package:dwo_desktop/features/shell/data/project_repository.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart';
import 'support/memory_daemon_transport.dart' show MemoryTransport, connection;

class _Host extends ShellController {
  _Host(this.requests) : super(fixtureMode: true);
  final Map<String, MobileRequest> requests;

  @override
  ProjectSession? sessionSummary(String id) {
    final request = requests[id];
    if (request == null) return null;
    return ProjectSession.fromList({
      'sessionId': id,
      'status': request.permission == null ? 'running' : 'waiting_permission',
      'policy': 'confirm',
      'pendingQuestionnaireId': request.question?.id,
    });
  }
}

class _Runtime extends ChatRuntimeController {
  @override
  ChatRuntimeState build() => const ChatRuntimeState(connected: true);

  (Object, bool)? approved;
  List<String>? answers;
  @override
  Future<void> permission(AcpPermission permission, bool allow) async {
    approved = (permission.id, allow);
  }

  @override
  Future<void> questionnaire(
    AcpQuestionnaire request, {
    List<String>? answers,
  }) async {
    this.answers = answers;
  }
}

class _Prefs extends NotificationPrefsController {
  @override
  Future<NotificationPreferences> build() async =>
      const NotificationPreferences();
}

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  Map<String, MobileRequest> requests = const {},
  String? launchSession,
  double width = 360,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 780);
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      ...guiFixtures(controller: () => _Host(requests)),
      if (requests.isNotEmpty)
        daemonConnectionProvider.overrideWithValue(
          connection(MemoryTransport(), methods: ['session.list.compact']),
        ),
      notificationPrefsProvider.overrideWith(_Prefs.new),
      mobileClientProvider.overrideWithValue(true),
      mobileRequestsProvider.overrideWithValue(requests),
      chatRuntimeProvider.overrideWith(_Runtime.new),
    ],
  );
  addTearDown(container.dispose);
  addTearDown(() => inboxAction.value = null);
  if (launchSession != null) _showSession(container, launchSession);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: dwoMaterialTheme(Brightness.light, touch: true),
        home: const MobileRevealShell(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Finder _key(String name) => find.byKey(ValueKey(name));

// The notification host resolves the computer and opens the target first.
void _showSession(ProviderContainer container, String id) {
  final session = container.read(shellControllerProvider).sessionById(id)!;
  container.read(shellControllerProvider.notifier).openSession(session);
  inboxAction.value = InboxAction.showSession;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  test(
    'disabling progress preserves all four alert choices and tracked topics',
    () {
      const original = NotificationPreferences(
        sound: false,
        permission: NotificationTrigger.always,
        completed: NotificationTrigger.never,
        questionnaire: NotificationTrigger.unfocused,
        automation: NotificationTrigger.always,
        trackedTopics: {'home': 'one', 'work': 'two'},
      );
      final saved = original.copyWith(liveUpdates: false);
      final loaded = NotificationPreferences.fromJson(saved.toJson());
      expect(loaded.liveUpdates, isFalse);
      expect(loaded.permission, original.permission);
      expect(loaded.questionnaire, original.questionnaire);
      expect(loaded.completed, original.completed);
      expect(loaded.automation, original.automation);
      expect(loaded.trackedTopics, original.trackedTopics);
      expect(loaded.sound, isFalse);
    },
  );

  TopicProgress? card(Map<String, Object?> frame) => topicProgressCard(
    profileId: 'home',
    host: 'computer',
    sessionId: 's-implement',
    title: 'Implement desktop shell',
    frame: frame,
    en: false,
  );

  test('progress describes the tracked topic and omits invalid counters', () {
    final live = card({
      'action': 'editing',
      'todo': {'current': 3, 'done': 2, 'total': 4},
      'contextPercent': 31,
    })!;
    expect(live.host, 'computer');
    expect(live.sessionId, 's-implement');
    expect((live.done, live.total, live.finished), (2, 4, false));
    expect(live.body, contains('正在修改文件'));
    expect(live.body, contains('31%'));
    final invalid = card({
      'action': 'approval',
      'todo': {'done': 3, 'total': 1},
      'contextPercent': 999,
    })!;
    expect(invalid.total, isNull);
    expect(invalid.done, isNull);
    expect(invalid.body, contains('等待批准'));
    expect(invalid.body, isNot(contains('999%')));
    expect(card({'action': 'question'})!.body, contains('等待回答'));
    final finished = card({
      'action': 'completed',
      'todo': {'current': 3, 'done': 2, 'total': 3, 'label': '运行测试'},
    })!;
    expect((finished.done, finished.total, finished.finished), (2, 3, true));
    expect(finished.body, contains('已完成'));
    expect(finished.body, contains('Todo 2/3'));
    expect(finished.body, isNot(contains('运行测试')));
    for (final action in ['thinking', 'completed']) {
      final noPlan = card({'action': action, 'contextPercent': 78})!;
      expect((noPlan.done, noPlan.total), (null, null));
    }
    for (final action in ['idle', 'failed', 'cancelled', 'removed']) {
      expect(card({'action': action}), isNull);
    }
  });

  for (final cold in [true, false]) {
    testWidgets(
      'notification opens the selected thread directly, cold = $cold',
      (tester) async {
        final container = await _pump(
          tester,
          launchSession: cold ? 's-prototype' : null,
        );
        if (!cold) {
          expect(_key('mobile-chat-back'), findsNothing);
          _showSession(container, 's-prototype');
          await tester.pumpAndSettle();
        }
        expect(inboxAction.value, isNull);
        expect(_key('mobile-chat-back'), findsOneWidget);
        expect(
          container.read(shellControllerProvider).activeTab?.sessionId,
          's-prototype',
        );
        _showSession(container, 's-implement');
        await tester.pumpAndSettle();
        expect(inboxAction.value, isNull);
        expect(
          container.read(shellControllerProvider).activeTab?.sessionId,
          's-implement',
        );
        expect(_key('mobile-chat-back'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final allow in [false, true]) {
    testWidgets('inbox forwards approval $allow with matching request id', (
      tester,
    ) async {
      final container = await _pump(
        tester,
        width: 320,
        requests: const {
          's-audit': (
            permission: AcpPermission('req', 's-audit', {
              'title': '运行单元测试',
              'toolCall': {
                'rawInput': {'command': 'flutter test test/sample.dart'},
              },
            }),
            question: null,
          ),
        },
      );
      await _tap(tester, _key('mobile-answer-s-audit'));
      final card = _key('mobile-permission-req');
      expect(
        find.descendant(
          of: card,
          matching: find.text('flutter test test/sample.dart'),
        ),
        findsOneWidget,
      );
      await _tap(
        tester,
        find.descendant(
          of: card,
          matching: find.byTooltip(allow ? '允许' : '拒绝'),
        ),
      );
      expect(
        (container.read(chatRuntimeProvider.notifier) as _Runtime).approved,
        ('req', allow),
      );
      expect(card, findsNothing);
      expect(_key('mobile-chat-back'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'inbox submits questionnaire options without opening a session first',
    (tester) async {
      final container = await _pump(
        tester,
        width: 320,
        requests: const {
          's-audit': (
            permission: null,
            question: AcpQuestionnaire('qid', 's-audit', {
              'questions': [
                {
                  'question': '保留哪一项？',
                  'options': ['扫码', '链接'],
                },
                {
                  'question': '验证哪一项？',
                  'options': ['启动', '切换'],
                },
              ],
            }),
          ),
        },
      );
      await _tap(tester, _key('mobile-answer-s-audit'));
      final card = _key('mobile-question-qid');
      for (final label in ['扫码', '下一问', '切换', '发送']) {
        await _tap(
          tester,
          find.descendant(of: card, matching: find.text(label)),
        );
      }
      expect(
        (container.read(chatRuntimeProvider.notifier) as _Runtime).answers,
        ['扫码', '切换'],
      );
      expect(card, findsNothing);
      expect(_key('mobile-chat-back'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
