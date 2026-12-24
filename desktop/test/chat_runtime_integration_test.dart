import 'dart:convert';

import 'package:dwo_desktop/app_shell/client_platform.dart';
import 'package:dwo_desktop/app_shell/toast.dart';
import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/composer_models.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/chat_search.dart';
import 'package:dwo_desktop/features/shell/state/chat_state.dart';
import 'package:dwo_desktop/features/shell/state/composer_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_gui_host.dart'
    show FakeGuiHost, eventually, guiTestTokens;

void main() {
  late FakeGuiHost host;
  late ProviderContainer container;
  late ShellController shell;
  late ChatRuntimeController runtime;

  Future<void> connect({FakeGuiHost? target}) async {
    await container
        .read(daemonControllerProvider.notifier)
        .connect((target ?? host).profile(), guiTestTokens);
    await eventually(
      () => container.read(chatRuntimeProvider).connected,
      'ACP connected',
    );
    await shell.refresh();
  }

  Future<void> open(String id) async {
    shell.openSessionById(id);
    expect(container.read(shellControllerProvider).activeTab?.sessionId, id);
    await runtime.ensureLoaded(id);
    await eventually(
      () =>
          container
              .read(chatRuntimeProvider)
              .sessions[id]
              ?.messages
              .isNotEmpty ==
          true,
      '$id replayed',
    );
  }

  setUp(() async {
    host = FakeGuiHost()..addSession('s1');
    await host.start();
    container = ProviderContainer();
    // Match a mounted GUI: Riverpod can pause dependencies of providers that
    // are only read. Keep the runtime and composer actively observed.
    container.listen(chatRuntimeProvider, (_, _) {});
    container.listen(composerProvider, (_, _) {});
    shell = container.read(shellControllerProvider.notifier);
    runtime = container.read(chatRuntimeProvider.notifier);
  });

  tearDown(() async {
    await container.read(daemonControllerProvider.notifier).disconnect();
    container.dispose();
    await host.stop();
    expect(
      host.unexpected,
      isEmpty,
      reason: 'GUI must not own daemon/session lifecycle',
    );
  });

  void setUpHistory({
    Set<int> incomplete = const {},
    Map<int, String> images = const {},
    List<String> sessions = const ['s1'],
  }) {
    final index = [
      for (var i = 0; i < 50; i++)
        {
          'turnId': 't$i',
          'startedAtMs': i,
          'userPreview': 'preview question $i',
          'answerPreview': 'preview answer $i',
        },
    ];
    final spine = <Map<String, Object?>>[
      for (var i = 0; i < 50; i++) ...[
        {
          'recorded_at_ms': i,
          'payload': {
            'kind': 'user_prompt_submitted',
            'turn_id': 't$i',
            'message_id': 'u$i',
            'content': [
              {'type': 'text', 'text': 'q$i'},
              if (images.containsKey(i))
                {
                  'type': 'image_ref',
                  'mimeType': 'image/png',
                  'byteLen': 2359296,
                },
            ],
          },
        },
        {
          'recorded_at_ms': i,
          'payload': {
            'kind': 'assistant_completed',
            'turn_id': 't$i',
            'message_id': 'a$i',
            'thought_message_id': 'th$i',
            'content': 'a$i',
            'reasoning': '…',
            'tool_calls': <Object>[],
          },
        },
        if (!incomplete.contains(i))
          {
            'recorded_at_ms': i,
            'payload': {'kind': 'turn_completed', 'turn_id': 't$i'},
          },
      ],
    ];
    for (final session in sessions) {
      host.turnIndexes[session] = index;
      host.turnSpines[session] = spine;
    }
    host.sessionHistory = (call) {
      final center = int.parse(
        (call.params['aroundTurnId'] as String).substring(1),
      );
      final radius = (call.params['radius'] as int?) ?? 0;
      return [
        for (
          var i = (center - radius).clamp(0, 49);
          i <= (center + radius).clamp(0, 49);
          i++
        ) ...[
          {
            'recorded_at_ms': i,
            'payload': {
              'kind': 'user_prompt_submitted',
              'turn_id': 't$i',
              'message_id': 'u$i',
              'content': [
                {'type': 'text', 'text': 'q$i'},
                if (images[i] case final data?)
                  {'type': 'image', 'data': data, 'mimeType': 'image/png'},
              ],
            },
          },
          {
            'recorded_at_ms': i,
            'payload': {
              'kind': 'assistant_completed',
              'turn_id': 't$i',
              'message_id': 'a$i',
              'thought_message_id': 'th$i',
              'content': 'a$i',
              'reasoning': 'full thought $i',
              'tool_calls': <Object>[],
            },
          },
          if (!incomplete.contains(i))
            {
              'recorded_at_ms': i,
              'payload': {'kind': 'turn_completed', 'turn_id': 't$i'},
            },
        ],
      ];
    };
  }

  test(
    'hydrateTurnDetail caches radius 0 details, evicts back to Spine under budget and ignores replies after close',
    () async {
      setUpHistory();
      await connect();
      await open('s1');
      final chat = container.listen(activeChatProvider, (_, _) {});
      addTearDown(chat.close);
      final spineTurn = chat.read()!.firstWhere((turn) => turn.id == 't10');
      expect(spineTurn.loaded, isTrue);
      expect(spineTurn.detailLoaded, isFalse);
      expect(spineTurn.question, 'q10');
      expect(
        container.read(chatRuntimeProvider).turnIndex['s1']![10].answerPreview,
        'preview answer 10',
      );

      await runtime.hydrateTurnDetail('s1', 't10');
      expect(container.read(chatRuntimeProvider).historyTurns['s1']!.keys, [
        't10',
      ]);
      final original = container
          .read(chatRuntimeProvider)
          .historyTurns['s1']!['t10'];
      await runtime.hydrateTurnDetail('s1', 't13');
      await runtime.hydrateTurnDetail('s1', 't30');
      await runtime.hydrateTurnDetail('s1', 't10');
      expect(host.turnCalls('history'), hasLength(3));
      expect(
        container.read(chatRuntimeProvider).historyTurns['s1']!['t10'],
        same(original),
      );
      expect(
        chat.read()!.firstWhere((turn) => turn.id == 't10').detailLoaded,
        isTrue,
      );

      for (var i = 0; i < ChatRuntimeController.retainedHistoryTurns + 5; i++) {
        await runtime.hydrateTurnDetail('s1', 't${(i + 15) % 50}');
      }
      expect(
        container.read(chatRuntimeProvider).historyTurns['s1']!.length,
        lessThanOrEqualTo(ChatRuntimeController.retainedHistoryTurns),
      );
      // Evicting L2 detail falls back to L1 Spine rather than an unloaded slot!
      final demoted = chat.read()!.firstWhere((turn) => turn.id == 't10');
      expect(demoted.loaded, isTrue);
      expect(demoted.detailLoaded, isFalse);
      expect(demoted.question, 'q10');

      final beforeCount = host.turnCalls('history').length;
      host.heldTurnKinds.add('history');
      final pending = runtime.hydrateTurnDetail('s1', 't10');
      await host.waitForTurn('history', count: beforeCount + 1);
      shell.closeTab(container.read(shellControllerProvider).activeTabId!);
      host.releaseTurn('history');
      await pending;
      expect(
        container.read(chatRuntimeProvider).historyTurns.containsKey('s1'),
        isFalse,
      );
      expect(
        container.read(chatRuntimeProvider).spineTurns.containsKey('s1'),
        isFalse,
      );
      expect(
        container.read(chatRuntimeProvider).sessions.containsKey('s1'),
        isFalse,
      );
    },
  );

  test(
    'concurrent hydrateTurnDetail requests deduplicate in-flight RPCs per turn',
    () async {
      setUpHistory();
      await connect();
      await open('s1');
      host.heldTurnKinds.add('history');
      final first = runtime.hydrateTurnDetail('s1', 't10');
      final second = runtime.hydrateTurnDetail('s1', 't10');
      await host.waitForTurn('history', count: 1);
      host.releaseTurn('history');
      await Future.wait([first, second]);
      expect(host.turnCalls('history'), hasLength(1));
      expect(
        container.read(chatRuntimeProvider).historyTurns['s1'],
        contains('t10'),
      );
    },
  );

  test('an incomplete history body is refreshed instead of reused', () async {
    final incomplete = {10};
    setUpHistory(incomplete: incomplete);
    await connect();
    await open('s1');
    await runtime.hydrateTurnDetail('s1', 't10');
    ShellChatTurn? cached() =>
        container.read(chatRuntimeProvider).historyTurns['s1']?['t10'];
    expect(cached()?.completed, isFalse);
    incomplete.clear();
    await runtime.hydrateTurnDetail('s1', 't10');
    expect(cached()?.completed, isTrue);
    await runtime.hydrateTurnDetail('s1', 't10');
    expect(host.turnCalls('history'), hasLength(2));
  });

  test(
    'switching tabs demotes L2 history while preserving Spine and live conversation',
    () async {
      host.addSession('s2');
      setUpHistory(sessions: ['s1', 's2']);
      await connect();
      await open('s1');
      for (final id in [10, 11, 12, 13, 14, 15, 20]) {
        await runtime.hydrateTurnDetail('s1', 't$id');
      }
      await open('s2');
      final snapshot = container.read(chatRuntimeProvider);
      expect(snapshot.historyTurns['s1']!.keys, [
        't12',
        't13',
        't14',
        't15',
        't20',
      ]);
      expect(snapshot.spineTurns['s1']!.length, 50);
      expect(snapshot.sessions['s1']!.messages, isNotEmpty);
      await open('s1');
      final requests = host.turnCalls('history').length;
      await runtime.hydrateTurnDetail('s1', 't20');
      expect(host.turnCalls('history'), hasLength(requests));
    },
  );

  test('heavy attachments load on demand and release after leaving the viewport', () async {
    // Valid base64 for a >8 MiB estimated payload, with no native image needed.
    setUpHistory(images: {10: 'AAAA' * (768 * 1024)});
    await connect();
    await open('s1');
    Map<String, ShellChatTurn> history() =>
        container.read(chatRuntimeProvider).historyTurns['s1'] ?? const {};
    runtime.updateHistoryViewport('s1', ['t10', 't11']);
    await runtime.hydrateTurnDetail('s1', 't10');
    expect(history()['t10']?.attachments.single.bytes, hasLength(2304 * 1024));
    // Once t10 scrolls out of the viewport, its >8 MiB L2 detail is evicted
    // while its lightweight L1 Spine entry stays intact.
    runtime.updateHistoryViewport('s1', ['t11']);
    expect(history(), isNot(contains('t10')));
    expect(
      container.read(chatRuntimeProvider).spineTurns['s1']?['t10']?.loaded,
      isTrue,
    );
  });

  test(
    'idle transcript cache evicts old tabs and replays them when selected',
    () async {
      for (var i = 0; i < 7; i++) {
        host.addSession('idle$i', phase: 'idle');
      }
      await connect();
      await open('s1');
      for (var i = 0; i < 7; i++) {
        await open('idle$i');
      }
      final sessions = container.read(chatRuntimeProvider).sessions;
      expect(
        sessions.containsKey('s1'),
        isTrue,
        reason: 'Running sessions remain subscribed',
      );
      expect(sessions.values.where((view) => view.state == 'idle').length, 4);
      expect(sessions.containsKey('idle0'), isFalse);
      final replays = host.calls('session.watch').length;
      await open('idle0');
      expect(host.calls('session.watch').length, replays + 1);
      expect(
        container.read(activeAcpSessionProvider)!.messages.isNotEmpty,
        isTrue,
      );
      expect(host.calls('session.cancel'), isEmpty);
      await eventually(
        () => host.calls('session.unwatch').length >= 4,
        'cache detach acknowledged',
      );
    },
  );

  test(
    'GUI connect/open replays a running session and can cancel immediately',
    () async {
      await connect();
      expect(host.handshakes.map((h) => (h.path, h.authorization)), [
        ('/', 'Bearer connection-test-token'),
      ]);
      expect(host.calls('dwo.capabilities'), hasLength(1));
      await open('s1');
      expect(host.calls('session.watch').single.params, {
        'sessionId': 's1',
        'turns': 3,
        'spineLimit': 100,
      });
      expect(
        container.read(activeAcpSessionProvider)!.messages['answer-s1']!.text,
        'host history',
      );
      expect(container.read(activeSessionRunningProvider), isTrue);
      await eventually(
        () => container
            .read(activeSlashCommandsProvider)
            .any((cmd) => cmd['name'] == 'review'),
        'skill slash command loaded',
      );
      expect(container.read(chatRuntimeProvider).loading, isEmpty);
      runtime.cancel('s1');
      final cancel = await host.waitFor('session.cancel');
      expect(cancel.params, {'sessionId': 's1', 'turnId': 'turn-s1'});
      expect(
        container.read(activeSessionRunningProvider),
        isTrue,
        reason: 'Wait for daemon state, not an optimistic idle',
      );
      host.update('s1', {'sessionUpdate': 'state_update', 'state': 'idle'});
      await eventually(
        () => !container.read(activeSessionRunningProvider),
        'authoritative idle',
      );
    },
  );

  test(
    'composer steers running session and forwards slash text without cancel',
    () async {
      // A prompt acknowledges steering; this fixture must not finish the turn.
      host.completePrompts = false;
      await connect();
      await open('s1');
      final composer = container.read(composerProvider.notifier);
      for (final text in ['change direction', '/skill review src', '/resume']) {
        composer.setText(text);
        await composer.submit();
        expect(container.read(composerProvider).isEmpty, isTrue);
        expect(container.read(composerProvider).sending, isFalse);
      }
      expect(
        host.calls('session.prompt').map((call) => call.params['message']),
        [
          [
            {'type': 'text', 'text': 'change direction'},
          ],
          [
            {'type': 'text', 'text': '/skill review src'},
          ],
        ],
      );
      expect(host.calls('session.resume'), hasLength(1));
      expect(host.calls('session.resume').single.params['sessionId'], 's1');
      expect(
        host
            .calls('session.prompt')
            .every((call) => call.params['sessionId'] == 's1'),
        isTrue,
      );
      expect(host.calls('session.cancel'), isEmpty);
      expect(host.calls('session.add'), isEmpty);
      expect(container.read(activeSessionRunningProvider), isTrue);
      expect(container.read(toastProvider), isNull);
    },
  );

  test(
    'Persistent follows a remote desktop prompt and a running turn',
    () async {
      host.sessionPersistent = true;
      host.completePrompts = false;
      await connect();
      shell.togglePersistent();
      final composer = container.read(composerProvider.notifier);
      composer.setText('first question');
      await composer.submit();
      final request = host.calls('session.prompt').single;
      expect(request.params['persistent'], isTrue);
      expect(host.calls('session.add'), isEmpty);
      expect(host.calls('session.set'), isEmpty);
      await shell.refresh();
      final state = container.read(shellControllerProvider);
      expect(state.activeTab?.sessionId, 'created-1');
      expect(state.persistent, isTrue);
      shell.togglePersistent();
      await shell.ensureActiveSession(title: 'existing');
      expect(host.calls('session.set').single.params, {
        'sessionId': 'created-1',
        'persistent': false,
      });
      expect(container.read(shellControllerProvider).persistent, isFalse);
      expect(host.calls('session.prompt'), hasLength(1));
      expect(host.calls('session.cancel'), isEmpty);
    },
  );

  test('first composer submit creates/configures one real session before ACP prompt', () async {
    await connect();
    final composer = container.read(composerProvider.notifier);
    composer.setText('first question');
    await composer.submit();
    expect(host.calls('session.add'), hasLength(1));
    // 不再带 title：交给 Host 的自动标题（模型生成后经事件推回来）。
    expect(
      host.calls('session.add').single.params.containsKey('title'),
      isFalse,
    );
    expect(host.calls('session.set').single.params['sessionId'], 'created-1');
    expect(
      host.calls('session.prompt').single.params['sessionId'],
      'created-1',
    );
    expect(
      host.requests.map((call) => call.method),
      containsAllInOrder(['session.add', 'session.set', 'session.prompt']),
    );
    expect(
      container.read(shellControllerProvider).activeTab?.sessionId,
      'created-1',
    );
    expect(container.read(composerProvider).isEmpty, isTrue);
    composer.setText('follow up');
    await composer.submit();
    expect(host.calls('session.add'), hasLength(1));
    expect(host.calls('session.prompt'), hasLength(2));
    expect(host.calls('session.cancel'), isEmpty);
    expect(container.read(toastProvider), isNull);
  });

  test(
    'failed session.add surfaces the real daemon error without overwriting toast',
    () async {
      await connect();
      host.rejectedMethods.add('session.add');
      final composer = container.read(composerProvider.notifier);
      composer.setText('hi');
      await composer.submit();

      final toast = container.read(toastProvider);
      expect(toast?.isError, isTrue);
      expect(toast?.text, contains('DwoRpcException'));
      expect(toast?.text, isNot(contains('无法创建会话')));
      expect(container.read(composerProvider).text, 'hi');
      expect(container.read(composerProvider).sending, isFalse);
      expect(container.read(shellControllerProvider).activeTab, isNull);
    },
  );

  test(
    'failed session.set keeps real error toast, migrates draft, and retries cleanly',
    () async {
      await connect();
      host.rejectedMethods.add('session.set');
      final composer = container.read(composerProvider.notifier);
      composer.setText('hi');
      await composer.submit();

      final toast = container.read(toastProvider);
      expect(toast?.isError, isTrue);
      expect(toast?.text, contains('DwoRpcException'));
      expect(toast?.text, isNot(contains('无法创建会话')));
      expect(
        container.read(shellControllerProvider).activeTab?.sessionId,
        'created-1',
      );
      expect(container.read(composerProvider).text, 'hi');
      expect(container.read(composerProvider).sending, isFalse);

      host.rejectedMethods.remove('session.set');
      await composer.submit();
      expect(host.calls('session.add'), hasLength(1));
      expect(host.calls('session.prompt'), hasLength(1));
      expect(container.read(composerProvider).isEmpty, isTrue);
    },
  );

  test(
    'config.changed removing selected draft model reconciles to remaining default and clears when empty',
    () async {
      host.settingsSnapshot = {
        'config': {
          'models': {
            'default': {
              'model': 'claude/claude-opus-4.8',
              'reasoning': null,
            },
          },
        },
        'availableModels': [
          {
            'id': 'claude/claude-opus-4.8',
            'name': 'Claude Opus 4.8',
            'provider': 'claude',
            'reasoning': [
              {'id': 'low', 'name': 'Low'},
              {'id': 'high', 'name': 'High'},
            ],
            'defaultReasoning': 'high',
          },
          {
            'id': 'deepseek/deepseek-v4-pro',
            'name': 'DeepSeek V4 Pro',
            'provider': 'deepseek',
            'reasoning': [
              {'id': 'low', 'name': 'Low'},
              {'id': 'max', 'name': 'Max'},
            ],
            'defaultReasoning': 'max',
          },
        ],
      };
      await connect();
      final shell = container.read(shellControllerProvider.notifier);
      await eventually(
        () =>
            container.read(shellControllerProvider).model ==
            'claude/claude-opus-4.8',
        'initial default adopted',
      );
      expect(container.read(shellControllerProvider).reasoning.name, 'high');

      // 选到 deepseek 后在设置里把它删掉：壳层和空态 Tab 自动同步回剩余默认模型与合法档位。
      shell.addTab();
      shell.selectModel('deepseek/deepseek-v4-pro');
      expect(
        container.read(shellControllerProvider).model,
        'deepseek/deepseek-v4-pro',
      );
      expect(container.read(shellControllerProvider).reasoning.name, 'max');

      host.event(
        2,
        name: 'config.changed',
        params: {
          'models': {
            'default': {
              'model': 'claude/claude-opus-4.8',
              'reasoning': null,
            },
          },
        },
      );
      host.event(
        3,
        name: 'provider.changed',
        params: {
          'availableModels': [
            {
              'id': 'claude/claude-opus-4.8',
              'name': 'Claude Opus 4.8',
              'provider': 'claude',
              'reasoning': [
                {'id': 'low', 'name': 'Low'},
                {'id': 'high', 'name': 'High'},
              ],
              'defaultReasoning': 'high',
            },
          ],
        },
      );
      await eventually(
        () =>
            container.read(shellControllerProvider).model ==
            'claude/claude-opus-4.8',
        'deleted model reconciled to valid default',
      );
      expect(container.read(shellControllerProvider).reasoning.name, 'high');
      expect(
        container.read(shellControllerProvider).activeTab?.model,
        'claude/claude-opus-4.8',
      );

      // 全部模型删光后，壳层与草稿清空，不残留已删除的模型。
      host.event(
        4,
        name: 'config.changed',
        params: {
          'models': {'default': null},
        },
      );
      host.event(
        5,
        name: 'provider.changed',
        params: {'availableModels': <Object>[]},
      );
      await eventually(
        () => container.read(shellControllerProvider).model.isEmpty,
        'empty catalog clears draft model',
      );
      expect(
        container.read(shellControllerProvider).reasoning,
        ShellReasoning.none,
      );
      expect(container.read(shellControllerProvider).activeTab?.model, isNull);
    },
  );

  test(
    'failed prompt retains the draft and does not cancel the active turn',
    () async {
      await connect();
      await open('s1');
      host.rejectedMethods.add('session.prompt');
      final composer = container.read(composerProvider.notifier);
      composer.setText('retry this');
      await composer.submit();
      expect(container.read(composerProvider).text, 'retry this');
      expect(container.read(composerProvider).sending, isFalse);
      expect(container.read(toastProvider)?.isError, isTrue);
      expect(host.calls('session.cancel'), isEmpty);
      expect(container.read(activeSessionRunningProvider), isTrue);
    },
  );

  test(
    'editing a steer sends session.prompt.edit and clears the edit draft',
    () async {
      await connect();
      await open('s1');
      final composer = container.read(composerProvider.notifier);
      composer.beginEdit(
        sessionId: 's1',
        turnId: 'turn-s1',
        messageId: 'user-0',
        text: 'old steer',
        attachments: const [],
        confirmRewind: true,
        laterTurnCount: 2,
      );
      composer.setText('edited steer');
      await composer.submit();

      final call = host.calls('session.prompt.edit').single;
      expect(call.params, {
        'sessionId': 's1',
        'turnId': 'turn-s1',
        'messageId': 'user-0',
        'message': [
          {'type': 'text', 'text': 'edited steer'},
        ],
        'confirmRewind': true,
      });
      expect(host.calls('session.prompt'), isEmpty);
      expect(container.read(composerProvider).text, isEmpty);
      expect(container.read(composerProvider).edit, isNull);
      expect(container.read(toastProvider), isNull);
    },
  );

  test(
    'edited prompt stays visible while replay is pending and updates in place',
    () async {
      host.phases['s1'] = 'idle';
      host.histories['s1'] = [
        {
          'sessionUpdate': 'user_message',
          'messageId': 'user-edit',
          '_meta': {
            'dwo': {'turnId': 'turn-edit'},
          },
          'content': [
            {'type': 'text', 'text': 'before'},
          ],
        },
      ];
      host.turnIndexes['s1'] = [
        {'turnId': 'turn-edit', 'startedAtMs': 1, 'userPreview': 'before'},
      ];
      host.onSessionEdit = (_) {
        host.histories['s1'] = [
          {
            'sessionUpdate': 'user_message',
            'messageId': 'user-edit',
            '_meta': {
              'dwo': {'turnId': 'turn-edit'},
            },
            'content': [
              {'type': 'text', 'text': 'after'},
            ],
          },
        ];
        host.turnIndexes['s1'] = [
          {'turnId': 'turn-edit', 'startedAtMs': 1, 'userPreview': 'after'},
        ];
      };
      await connect();
      await open('s1');
      final chat = container.listen(activeChatProvider, (_, _) {});
      addTearDown(chat.close);
      expect(chat.read()!.single.question, 'before');

      host.heldMethods.add('session.watch');
      final composer = container.read(composerProvider.notifier);
      composer.beginEdit(
        sessionId: 's1',
        turnId: 'turn-edit',
        messageId: 'user-edit',
        text: 'before',
        attachments: const [],
        confirmRewind: false,
        laterTurnCount: 0,
      );
      composer.setText('after');
      final sending = composer.submit();
      await host.waitFor('session.watch', count: 2);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(chat.read()!.single.question, 'before');
      expect(composer.state.sending, isTrue);

      host.release('session.watch');
      await sending;
      expect(chat.read()!.single.question, 'after');
      expect(container.read(composerProvider).edit, isNull);
      expect(container.read(toastProvider), isNull);
    },
  );

  for (final sameTurn in [false, true]) {
    test(
      'editing ${sameTurn ? 'a steer' : 'a later turn'} isolates live frames before replay',
      () async {
        final secondTurn = sameTurn ? 'turn-1' : 'turn-2';
        final editedTurn = sameTurn ? 'turn-1' : 'turn-3';
        Map<String, Object?> message(
          String role,
          String id,
          String turn,
          String text,
          int step,
        ) => {
          'sessionUpdate': role,
          'messageId': id,
          'content': [
            {'type': 'text', 'text': text},
          ],
          '_meta': {
            'dwo': {
              'turnId': turn,
              if (role == 'user_message')
                'beforeStep': step
              else
                'stepId': step,
            },
          },
        };

        final prefix = [
          message('user_message', 'user-1', 'turn-1', 'first prompt', 0),
          message('agent_message', 'answer-1', 'turn-1', 'first answer', 1),
          message(
            'user_message',
            'user-2',
            secondTurn,
            'second prompt',
            sameTurn ? 2 : 0,
          ),
          message(
            'agent_message',
            'answer-2',
            secondTurn,
            'second answer',
            sameTurn ? 2 : 1,
          ),
        ];
        final editedStep = sameTurn ? 3 : 0;
        final edited = message(
          'user_message',
          'user-edit',
          editedTurn,
          'after',
          editedStep,
        );
        host.phases['s1'] = 'idle';
        host.histories['s1'] = [
          ...prefix,
          message(
            'user_message',
            'user-edit',
            editedTurn,
            'before',
            editedStep,
          ),
          message(
            'agent_message',
            'answer-old',
            editedTurn,
            'old answer',
            sameTurn ? 3 : 1,
          ),
        ];
        host.turnIndexes['s1'] = [
          for (var i = 1; i <= (sameTurn ? 1 : 3); i++)
            {'turnId': 'turn-$i', 'startedAtMs': i},
        ];
        host.onSessionEdit = (_) {
          host.histories['s1'] = [...prefix, edited];
          host.phases['s1'] = 'running';
        };
        host.addSession('s2', phase: 'idle');
        await connect();
        await open('s2');
        await open('s1');
        final chat = container.listen(activeChatProvider, (_, _) {});
        addTearDown(chat.close);
        final before = chat.read();
        host.heldMethods.addAll({'session.unwatch', 'session.watch'});
        final composer = container.read(composerProvider.notifier);
        composer.beginEdit(
          sessionId: 's1',
          turnId: editedTurn,
          messageId: 'user-edit',
          text: 'before',
          attachments: const [],
          confirmRewind: false,
          laterTurnCount: 0,
        );
        composer.setText('after');
        final sending = composer.submit();
        try {
          await eventually(
            () =>
                host.calls('session.unwatch').isNotEmpty ||
                host.calls('session.watch').length > 2,
            'edit reached detach or replay',
          );
          host.update('s1', edited);
          host.update(
            's1',
            message(
              'agent_message',
              'early-answer',
              editedTurn,
              'stale observer answer',
              sameTurn ? 3 : 1,
            ),
          );
          host.update('s2', {
            'sessionUpdate': 'agent_message',
            'messageId': 'other-answer',
            'content': [
              {'type': 'text', 'text': 'other session still streams'},
            ],
          });
          await eventually(
            () =>
                container
                    .read(chatRuntimeProvider)
                    .sessions['s2']
                    ?.messages['other-answer']
                    ?.text ==
                'other session still streams',
            'other session remains attached',
          );
          expect(chat.read(), same(before));
          host.release('session.unwatch');
          await host.waitFor('session.watch', count: 3);
        } finally {
          host.release('session.unwatch');
          host.release('session.watch');
          await sending;
        }

        final turns = chat.read()!;
        expect(
          turns.map((turn) => turn.id),
          sameTurn ? ['turn-1'] : ['turn-1', 'turn-2', 'turn-3'],
        );
        if (sameTurn) {
          expect(turns.single.question, 'first prompt');
          expect(
            turns.single.blocks.whereType<ShellChatUserMessage>().map(
              (block) => block.text,
            ),
            ['second prompt', 'after'],
          );
        } else {
          expect(turns.map((turn) => turn.question), [
            'first prompt',
            'second prompt',
            'after',
          ]);
        }
        expect(
          container
              .read(activeAcpSessionProvider)!
              .messages
              .containsKey('early-answer'),
          isFalse,
        );
        host.update(
          's1',
          message(
            'agent_message',
            'answer-new',
            editedTurn,
            'new answer',
            sameTurn ? 3 : 1,
          ),
        );
        await eventually(
          () =>
              chat
                  .read()!
                  .last
                  .blocks
                  .whereType<ShellChatParagraph>()
                  .lastOrNull
                  ?.text ==
              'new answer',
          'new answer follows the edited prompt',
        );
        host.update('s1', {'sessionUpdate': 'state_update', 'state': 'idle'});
        await eventually(
          () => !container.read(activeSessionRunningProvider),
          'edited turn completes',
        );
        expect(host.calls('session.unwatch'), hasLength(1));
        expect(host.calls('session.cancel'), isEmpty);
        expect(container.read(composerProvider).edit, isNull);
        expect(container.read(toastProvider), isNull);
      },
    );
  }

  test(
    'closing a tab during edit detach does not restart its replay',
    () async {
      host.phases['s1'] = 'idle';
      await connect();
      await open('s1');
      host.heldMethods.addAll({'session.unwatch', 'session.watch'});
      final composer = container.read(composerProvider.notifier);
      composer.beginEdit(
        sessionId: 's1',
        turnId: 'turn-s1',
        messageId: 'user-edit',
        text: 'before',
        attachments: const [],
        confirmRewind: false,
        laterTurnCount: 0,
      );
      composer.setText('after');
      final sending = composer.submit();
      try {
        await eventually(
          () =>
              host.calls('session.unwatch').isNotEmpty ||
              host.calls('session.watch').length > 1,
          'edit reached detach or replay',
        );
        shell.closeTab(container.read(shellControllerProvider).activeTabId!);
        await host.waitFor('session.unwatch');
        host.release('session.unwatch');
      } finally {
        host.release('session.unwatch');
        host.release('session.watch');
        await sending;
      }
      expect(host.calls('session.watch'), hasLength(1));
      expect(container.read(chatRuntimeProvider).sessions, isEmpty);
      expect(host.calls('session.cancel'), isEmpty);
      expect(container.read(toastProvider), isNull);
    },
  );

  test('rejected edit preserves the message and the edit draft', () async {
    host.phases['s1'] = 'idle';
    host.histories['s1'] = [
      {
        'sessionUpdate': 'user_message',
        'messageId': 'user-edit',
        '_meta': {
          'dwo': {'turnId': 'turn-edit'},
        },
        'content': [
          {'type': 'text', 'text': 'before'},
        ],
      },
    ];
    await connect();
    await open('s1');
    final chat = container.listen(activeChatProvider, (_, _) {});
    addTearDown(chat.close);
    host.rejectedMethods.add('session.prompt.edit');

    final composer = container.read(composerProvider.notifier);
    composer.beginEdit(
      sessionId: 's1',
      turnId: 'turn-edit',
      messageId: 'user-edit',
      text: 'before',
      attachments: const [],
      confirmRewind: false,
      laterTurnCount: 0,
    );
    composer.setText('after');
    await composer.submit();

    expect(chat.read()!.single.question, 'before');
    expect(container.read(composerProvider).text, 'after');
    expect(container.read(composerProvider).edit?.messageId, 'user-edit');
    expect(container.read(toastProvider)?.isError, isTrue);
    expect(host.calls('session.unwatch'), isEmpty);
  });

  test('forking at a turn returns the daemon fork id', () async {
    await connect();
    await open('s1');

    final forked = await runtime.forkAt('s1', 'turn-s1');
    expect(forked, 'forked-1');
    expect(host.calls('session.add').single.params, {
      'fromSessionId': 's1',
      'turnId': 'turn-s1',
    });

    final fromPrompt = await runtime.forkAt(
      's1',
      'turn-s1',
      messageId: 'user-1',
    );
    expect(fromPrompt, 'forked-2');
    expect(host.calls('session.add').last.params, {
      'fromSessionId': 's1',
      'messageId': 'user-1',
    });
  });

  test(
    'fork opens after an in-flight inventory read missed the new session',
    () async {
      await connect();
      await open('s1');
      final count = host.calls('session.list').length;
      host.heldMethods.add('session.list');
      final stale = shell.refresh();
      await host.waitFor('session.list', count: count + 1);
      final forked = (await runtime.forkAt(
        's1',
        'turn-s1',
        messageId: 'user-1',
      ))!;
      var first = true;
      host.sessionList = (_) {
        if (!first) return null;
        first = false;
        return {
          'sessions': [
            {
              'sessionId': 's1',
              'title': 'host s1',
              'cwd': '/workspace/host/s1',
              'model': 'test-model',
              'reasoning': 'off',
              'policy': 'full_access',
              'status': 'running',
              'hasConversation': true,
            },
          ],
          'nextCursor': null,
        };
      };
      final opening = shell.openSessionByIdAfterRefresh(forked);
      host.heldMethods.remove('session.list');
      host.release('session.list');
      await stale;
      expect(await opening, isTrue);
      expect(
        container.read(shellControllerProvider).activeTab?.sessionId,
        forked,
      );
    },
  );

  test(
    'forked prompt stays visible when sending without reopening the tab',
    () async {
      await connect();
      await open('s1');
      final forked = (await runtime.forkAt(
        's1',
        'turn-s1',
        messageId: 'user-1',
      ))!;
      host.turnIndexes[forked] = [
        {
          'turnId': 'original',
          'startedAtMs': 1,
          'userPreview': 'original prompt',
        },
      ];
      host.histories[forked] = [
        {
          'sessionUpdate': 'user_message',
          'messageId': 'user-1',
          '_meta': {
            'dwo': {'turnId': 'original'},
          },
          'content': [
            {'type': 'text', 'text': 'original prompt'},
          ],
        },
      ];
      expect(await shell.openSessionByIdAfterRefresh(forked), isTrue);
      await runtime.ensureLoaded(forked);
      final chat = container.listen(activeChatProvider, (_, _) {});
      addTearDown(chat.close);
      expect(chat.read()!.single.question, 'original prompt');

      final composer = container.read(composerProvider.notifier);
      composer.setText('new branch prompt');
      await composer.submit();
      await eventually(
        () => chat.read()!.any((turn) => turn.question == 'new branch prompt'),
        'fork prompt visible without reopening',
      );
      await eventually(
        () =>
            container
                .read(chatRuntimeProvider)
                .turnIndex[forked]
                ?.any((turn) => turn.userPreview == 'new branch prompt') ==
            true,
        'fork turn index updated live',
      );
      expect(host.calls('session.prompt').single.params['sessionId'], forked);
      expect(container.read(composerProvider).text, isEmpty);
      expect(container.read(toastProvider), isNull);
    },
  );

  test('editing a prompt resends its attachments', () async {
    await connect();
    await open('s1');
    final composer = container.read(composerProvider.notifier);
    composer.beginEdit(
      sessionId: 's1',
      turnId: 'turn-s1',
      messageId: 'user-0',
      text: 'see',
      attachments: [
        ShellAttachment(
          id: 'attachment-1',
          kind: ShellAttachmentKind.file,
          name: 'note.txt',
          bytes: utf8.encode('hello'),
          size: 5,
        ),
      ],
      confirmRewind: true,
      laterTurnCount: 0,
    );
    await composer.submit();

    final message =
        host.calls('session.prompt.edit').single.params['message'] as List;
    expect(message, [
      {'type': 'text', 'text': 'see'},
      {
        'type': 'resource',
        'resource': {
          'uri': 'attachment://desktop/note.txt',
          'mimeType': 'text/plain',
          'text': 'hello',
        },
      },
    ]);
    expect(container.read(composerProvider).attachments, isEmpty);
  });

  test('closing and reopening a running tab detaches and replays without cancelling', () async {
    await connect();
    await open('s1');
    shell.closeTab(container.read(shellControllerProvider).activeTabId!);
    expect((await host.waitFor('session.unwatch')).params, {'sessionId': 's1'});
    expect(container.read(activeAcpSessionProvider), isNull);
    expect(
      container.read(chatRuntimeProvider).sessions.containsKey('s1'),
      isFalse,
    );
    expect(host.calls('session.cancel'), isEmpty);
    await open('s1');
    expect(host.calls('session.watch'), hasLength(2));
    expect(container.read(activeAcpSessionProvider)!.messages, hasLength(1));
    expect(container.read(activeSessionRunningProvider), isTrue);
    await container.read(daemonControllerProvider.notifier).disconnect();
    await eventually(
      () => host.closedSockets.length == 1,
      'both transports detached',
    );
    expect(container.read(chatRuntimeProvider).sessions, isEmpty);
    expect(container.read(chatRuntimeProvider).connected, isFalse);
    expect(host.calls('session.cancel'), isEmpty);
    expect(host.calls('session.unwatch'), hasLength(1));
  });

  test(
    'shared connection loss disables cancel, replays visible tab first and syncs hidden tab lazily',
    () async {
      host.addSession('s2', phase: 'idle');
      await connect();
      await open('s1');
      await open('s2');
      final management = container.read(daemonConnectionProvider);
      await host.drop('/acp');
      await eventually(
        () => !container.read(chatRuntimeProvider).connected,
        'ACP loss reported',
      );
      expect(container.read(chatRuntimeProvider).error, isNotNull);
      runtime.cancel('s1');
      expect(container.read(toastProvider)?.isError, isTrue);
      expect(host.calls('session.cancel'), isEmpty);
      await eventually(
        () =>
            host.calls('session.watch').length == 3 &&
            container.read(chatRuntimeProvider).loading.isEmpty &&
            container.read(chatRuntimeProvider).connected,
        'visible tab restored without background tab stampede',
      );
      expect(container.read(daemonConnectionProvider), isNot(same(management)));
      expect(host.calls('dwo.capabilities'), hasLength(2));
      expect(host.calls('dwo.capabilities'), hasLength(2));
      expect(
        host.calls('session.watch').map((call) => call.params['sessionId']),
        ['s1', 's2', 's2'],
      );
      // Hidden tab s1 preserves its pre-disconnect snapshot and catches up when selected.
      expect(
        container.read(chatRuntimeProvider).sessions['s1']!.messages,
        hasLength(1),
      );
      await open('s1');
      expect(
        host.calls('session.watch').map((call) => call.params['sessionId']),
        ['s1', 's2', 's2', 's1'],
      );
      expect(
        container.read(chatRuntimeProvider).sessions['s1']!.state,
        'running',
      );
      expect(container.read(chatRuntimeProvider).error, isNull);
      runtime.cancel('s1');
      await host.waitFor('session.cancel');
    },
  );

  test('management loss reconnects both transports and keeps the transcript visible', () async {
    await connect();
    await open('s1');
    final tab = container.read(shellControllerProvider).activeTabId;
    await host.drop('/dwo');
    await eventually(
      () => !container.read(chatRuntimeProvider).connected,
      'management loss pauses chat',
    );
    // The banner may say "reconnecting", but the last transcript stays on
    // screen instead of blanking until the replay comes back.
    final preserved = container.read(chatRuntimeProvider).sessions['s1'];
    expect(preserved, isNotNull);
    expect(preserved!.messages['answer-s1']?.text, 'host history');
    await host.waitFor('session.watch', count: 2);
    await eventually(
      () =>
          container.read(activeAcpSessionProvider)?.state == 'running' &&
          container.read(chatRuntimeProvider).loading.isEmpty,
      'replayed running state',
    );
    expect(container.read(shellControllerProvider).activeTabId, tab);
    expect(host.calls('dwo.capabilities'), hasLength(2));
    expect(host.calls('event.subscribe'), hasLength(2));
    expect(container.read(activeAcpSessionProvider)!.messages, hasLength(1));
    expect(host.calls('session.cancel'), isEmpty);
    expect(host.calls('session.prompt'), isEmpty);
  });

  group('mobile prompt delivery', () {
    setUp(() async {
      container.dispose();
      container = ProviderContainer(
        overrides: [mobileClientProvider.overrideWithValue(true)],
      );
      container.listen(chatRuntimeProvider, (_, _) {});
      container.listen(composerProvider, (_, _) {});
      shell = container.read(shellControllerProvider.notifier);
      runtime = container.read(chatRuntimeProvider.notifier);
      await connect();
    });

    test('a slow watch does not block a prompt or duplicate its echo', () async {
      host.heldMethods.add('session.watch');
      shell.openSessionById('s1');
      await host.waitFor('session.watch');
      try {
        await runtime.send('s1', 'send now').timeout(const Duration(seconds: 1));
        expect(host.calls('session.prompt'), hasLength(1));
        expect(container.read(chatRuntimeProvider).loading, contains('s1'));
      } finally {
        host.release('session.watch');
      }
      await runtime.ensureLoaded('s1');
      final view = container.read(activeAcpSessionProvider)!;
      expect(
        view.messages.values.where((m) => m.text == 'send now'),
        hasLength(1),
      );
      expect(view.messages['answer-s1']?.text, 'host history');
      expect(host.calls('session.watch'), hasLength(1));
    });

    test('a missing event after ack repairs the watch once', () async {
      await open('s1');
      host.heldMethods.add('session.prompt');
      final sending = runtime.send('s1', 'recover this');
      final prompt = await host.waitFor('session.prompt');
      host.histories['s1']!.add({
        'recorded_at_ms': 2,
        'payload': {
          'kind': 'user_prompt_submitted',
          'turn_id': 't2',
          'message_id': 'u2',
          'content': [
            {'type': 'text', 'text': 'recover this'},
          ],
        },
      });
      prompt.reply({'sessionId': 's1', 'turnId': 't2', 'messageId': 'u2'});
      await sending;
      await eventually(
        () =>
            container.read(activeAcpSessionProvider)?.messages['u2']?.text ==
            'recover this',
        'the host transcript was refreshed without reopening the session',
        timeout: const Duration(seconds: 2),
      );
      expect(host.calls('session.watch'), hasLength(2));
      expect(host.calls('session.prompt'), hasLength(1));
      expect(host.calls('session.unwatch'), isEmpty);
    });

    test('an echo after ack uses the live view without another watch', () async {
      await open('s1');
      host.heldMethods.add('session.prompt');
      final sending = runtime.send('s1', 'accepted');
      final prompt = await host.waitFor('session.prompt');
      prompt.reply({'sessionId': 's1', 'turnId': 't2', 'messageId': 'u2'});
      await sending;
      host.sessionEvent('s1', {
        'kind': 'user_prompt_submitted',
        'turn_id': 't2',
        'message_id': 'u2',
        'content': [
          {'type': 'text', 'text': 'accepted'},
        ],
      });
      await eventually(
        () =>
            container.read(activeAcpSessionProvider)?.messages['u2']?.text ==
            'accepted',
        'the live echo reached the visible session',
      );
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(host.calls('session.watch'), hasLength(1));
      expect(host.calls('session.prompt'), hasLength(1));
    });

    test('a missing echo cannot reopen a closed tab', () async {
      await open('s1');
      host.heldMethods.add('session.prompt');
      final sending = runtime.send('s1', 'old tab');
      final prompt = await host.waitFor('session.prompt');
      shell.closeTab(container.read(shellControllerProvider).activeTabId!);
      await host.waitFor('session.unwatch');
      prompt.reply({'sessionId': 's1', 'turnId': 't2', 'messageId': 'u2'});
      await sending;
      await Future<void>.delayed(const Duration(milliseconds: 450));
      expect(host.calls('session.watch'), hasLength(1));
      expect(container.read(chatRuntimeProvider).sessions, isEmpty);
    });
  });

  test('mobile reconnect replays only the visible tab', () async {
    host.addSession('s2');
    final mobile = ProviderContainer(
      overrides: [mobileClientProvider.overrideWithValue(true)],
    );
    addTearDown(() async {
      await mobile.read(daemonControllerProvider.notifier).disconnect();
      mobile.dispose();
    });
    mobile.listen(chatRuntimeProvider, (_, _) {});
    mobile.listen(composerProvider, (_, _) {});
    final mobileShell = mobile.read(shellControllerProvider.notifier);
    final mobileRuntime = mobile.read(chatRuntimeProvider.notifier);
    await mobile
        .read(daemonControllerProvider.notifier)
        .connect(host.profile(), guiTestTokens);
    await eventually(
      () => mobile.read(chatRuntimeProvider).connected,
      'mobile ACP connected',
    );
    await mobileShell.refresh();
    mobileShell.openSessionById('s1');
    await mobileRuntime.ensureLoaded('s1');
    mobileShell.openSessionById('s2');
    await mobileRuntime.ensureLoaded('s2');
    expect(mobile.read(shellControllerProvider).activeTab?.sessionId, 's2');
    final replays = host.calls('session.watch').length;
    await host.drop('/dwo');
    await eventually(
      () => !mobile.read(chatRuntimeProvider).connected,
      'mobile management loss observed',
    );
    await host.waitFor('session.watch', count: replays + 1);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(
      host.calls('session.watch'),
      hasLength(replays + 1),
      reason: 'Hidden phone tabs must not replay until they are selected',
    );
    expect(mobile.read(chatRuntimeProvider).sessions['s1'], isNotNull);
    expect(mobile.read(chatRuntimeProvider).sessions['s2'], isNotNull);
  });

  test('switching host isolates histories, commands and composer drafts for identical session IDs', () async {
    final other = FakeGuiHost(name: 'other')
      ..addSession('s1', text: 'other answer');
    await other.start();
    addTearDown(other.stop);
    await connect();
    await open('s1');
    final composer = container.read(composerProvider.notifier);
    composer.setText('host private draft');
    await connect(target: other);
    expect(container.read(shellControllerProvider).tabs, isEmpty);
    expect(container.read(chatRuntimeProvider).sessions, isEmpty);
    expect(container.read(activeSlashCommandsProvider), isEmpty);
    expect(container.read(composerProvider).text, isEmpty);
    await open('s1');
    expect(
      container.read(activeAcpSessionProvider)!.messages['answer-s1']!.text,
      'other answer',
    );
    await eventually(
      () => container.read(activeSlashCommandsProvider).any(
        (cmd) => cmd['name'] == 'review' && cmd['description'] == 'other command',
      ),
      'other host skill command loaded',
    );
    expect(container.read(composerProvider).text, isEmpty);
    composer.setText('other private draft');
    await composer.submit();
    expect(other.calls('session.prompt').single.params['message'], [
      {'type': 'text', 'text': 'other private draft'},
    ]);
    expect(host.calls('session.prompt'), isEmpty);
    expect(host.calls('session.cancel'), isEmpty);
    expect(other.unexpected, isEmpty);
  });

  test(
    'separate ProviderContainers cannot share session state or cancellation',
    () async {
      final other = FakeGuiHost(name: 'other')..addSession('s1', phase: 'idle');
      await other.start();
      final otherContainer = ProviderContainer();
      otherContainer.listen(chatRuntimeProvider, (_, _) {});
      addTearDown(() async {
        await otherContainer
            .read(daemonControllerProvider.notifier)
            .disconnect();
        otherContainer.dispose();
        await other.stop();
        expect(other.unexpected, isEmpty);
      });
      final otherShell = otherContainer.read(shellControllerProvider.notifier);
      final otherRuntime = otherContainer.read(chatRuntimeProvider.notifier);
      await connect();
      await open('s1');
      await otherContainer
          .read(daemonControllerProvider.notifier)
          .connect(other.profile(), guiTestTokens);
      await eventually(
        () => otherContainer.read(chatRuntimeProvider).connected,
        'second container connected',
      );
      await otherShell.refresh();
      otherShell.openSessionById('s1');
      await otherRuntime.ensureLoaded('s1');
      expect(
        otherContainer
            .read(activeAcpSessionProvider)!
            .messages['answer-s1']!
            .text,
        'other history',
      );
      expect(otherContainer.read(activeSessionRunningProvider), isFalse);
      expect(container.read(activeSessionRunningProvider), isTrue);
      runtime.cancel('s1');
      await host.waitFor('session.cancel');
      expect(other.calls('session.cancel'), isEmpty);
      await container.read(daemonControllerProvider.notifier).disconnect();
      expect(otherContainer.read(chatRuntimeProvider).connected, isTrue);
      await otherRuntime.send('s1', 'still connected');
      expect(other.calls('session.prompt'), hasLength(1));
    },
  );

  test('closing a tab during watch cannot attach it after the close', () async {
    await connect();
    host.heldMethods.add('session.watch');
    shell.openSessionById('s1');
    await host.waitFor('session.watch');
    final loaded = runtime
        .ensureLoaded('s1')
        .then<void>((_) {}, onError: (Object _) {});
    shell.closeTab(container.read(shellControllerProvider).activeTabId!);
    await host.waitFor('session.unwatch');
    host.release('session.watch');
    await loaded;
    await eventually(
      () => container.read(chatRuntimeProvider).loading.isEmpty,
      'closed tab watch completed',
    );
    expect(container.read(shellControllerProvider).tabs, isEmpty);
    expect(container.read(chatRuntimeProvider).sessions, isEmpty);
    expect(host.calls('session.cancel'), isEmpty);
  });

  test(
    'closing during ACP replay releases the view and ignores the late response',
    () async {
      await connect();
      host.heldMethods.add('session.watch');
      shell.openSessionById('s1');
      final loaded = runtime.ensureLoaded('s1');
      await host.waitFor('session.watch');
      shell.closeTab(container.read(shellControllerProvider).activeTabId!);
      await host.waitFor('session.unwatch');
      host.release('session.watch');
      await loaded.timeout(const Duration(seconds: 2));
      expect(container.read(chatRuntimeProvider).sessions, isEmpty);
      expect(container.read(chatRuntimeProvider).loading, isEmpty);
      expect(host.calls('session.unwatch'), hasLength(1));
      await open('s1');
      expect(container.read(activeSessionRunningProvider), isTrue);
      expect(host.calls('session.cancel'), isEmpty);
    },
  );

  test(
    'editing an endpoint under the same profile ID isolates unsent drafts',
    () async {
      final other = FakeGuiHost(name: 'other');
      await other.start();
      addTearDown(other.stop);
      final daemon = container.read(daemonControllerProvider.notifier);
      await daemon.connect(host.profile('shared-profile'), guiTestTokens);
      await eventually(
        () => container.read(chatRuntimeProvider).connected,
        'first endpoint connected',
      );
      container
          .read(composerProvider.notifier)
          .setText('private to first endpoint');
      await daemon.connect(other.profile('shared-profile'), guiTestTokens);
      await eventually(
        () => container.read(chatRuntimeProvider).connected,
        'replacement endpoint connected',
      );
      expect(
        container.read(composerProvider).text,
        isEmpty,
        reason: 'Changing a profile address must not carry a private draft to another daemon',
      );
      expect(host.calls('session.prompt'), isEmpty);
      expect(other.calls('session.prompt'), isEmpty);
    },
  );

  test(
    'searchSession sends single session.turn.list search RPC without fetching history',
    () async {
      host.sessionSearch = (call) {
        expect(call.params['sessionId'], 's1');
        expect(call.params['query'], 'needle');
        expect(call.params['matchCase'], isTrue);
        expect(call.params['wholeWord'], isTrue);
        expect(call.params['useRegex'], isFalse);
        return {
          'invalidRegex': false,
          'truncated': false,
          'totalMatches': 5,
          'turns': [
            {'turnId': 't0', 'matchCount': 2},
            {'turnId': 't14', 'matchCount': 3},
          ],
        };
      };

      await connect();
      await open('s1');

      final result = await runtime.searchSession(
        's1',
        const ChatSearchQuery(
          text: 'needle',
          matchCase: true,
          wholeWord: true,
        ),
      );

      expect(result.invalidRegex, isFalse);
      expect(result.truncated, isFalse);
      expect(result.totalMatches, 5);
      expect(result.turnMatchCounts, {'t0': 2, 't14': 3});
      expect(host.turnCalls('search'), hasLength(1));
      expect(host.turnCalls('history'), isEmpty);
      expect(container.read(chatRuntimeProvider).historyTurns['s1'], isEmpty);
    },
  );

  test('an update arriving during watch survives snapshot hydration', () async {
    await connect();
    host.onSessionWatch = (request) {
      for (final revision in [1, 2]) {
        host.sessionEvent('s1', {
          'kind': 'assistant_reasoning_delta',
          'turn_id': 't1',
          'step_id': 1,
          'revision': revision,
          'message_id': 'th',
          'delta': revision == 1 ? 'snapshot' : ' plus live',
        }, seq: 8);
      }
      request.reply({
        'seq': 8,
        'phase': 'running',
        'active_turn_id': 't1',
        'active_step': {
          'turnId': 't1',
          'stepId': 1,
          'revision': 1,
          'thoughtMessageId': 'th',
          'reasoning': 'snapshot',
        },
      });
    };
    await open('s1');
    final view = container.read(activeAcpSessionProvider)!;
    expect(view.activeThoughtKey, 'th');
    expect(view.messages['th']?.text, 'snapshot plus live');
  });

  test('the inbox and watch agree during an automatic compaction', () async {
    host.phases['s1'] = 'compacting';
    await connect();
    ShellSession session() =>
        container.read(shellControllerProvider).sessionById('s1')!;
    expect(session().compacting, isTrue);
    expect(host.calls('session.watch'), isEmpty);
    Map<String, Object?> notice(String category) => {
      'kind': 'notification',
      'category': category,
      'turn_id': 't1',
      'data': {'compactionId': 'cmp'},
    };
    host.sessionViewOverride = (_) => {
      'phase': 'running',
      'active_turn_id': 't1',
      'transcript': [
        {
          'kind': 'user_prompt_submitted',
          'message_id': 'u1',
          'turn_id': 't1',
          'content': [
            {'type': 'text', 'text': 'question'},
          ],
        },
        notice('compaction_started'),
      ],
    };
    await open('s1');
    expect(session().compacting, isTrue);
    expect(sessionCompacting(container.read(activeAcpSessionProvider)), isTrue);
    host.sessionEvent('s1', notice('compaction_completed'));
    await eventually(
      () => !session().compacting &&
          !sessionCompacting(container.read(activeAcpSessionProvider)),
      'the running turn leaves compaction without another model delta',
    );
    expect(session().running, isTrue);
  });

  test('a reopened watch shows a loaded tail ahead of the transcript', () async {
    Map<String, Object?> prompt(String id) => {
      'payload': {
        'kind': 'user_prompt_submitted',
        'turn_id': id,
        'message_id': 'user-$id',
        'content': [
          {'type': 'text', 'text': 'prompt $id'},
        ],
      },
    };
    host.sessionViewOverride = (_) => {
      'phase': 'running',
      'active_turn_id': 't1',
      'turns': [
        for (final id in ['t0', 't1', 't2'])
          {'turnId': id, 'userPreview': 'prompt $id'},
      ],
      'transcript': [prompt('t0')],
      'spine': [prompt('t0'), prompt('t1')],
    };
    await connect();
    await open('s1');
    final turns = container.read(activeChatProvider)!;
    expect(turns.map((turn) => turn.id), ['t0', 't1']);
    expect(turns.last.question, 'prompt t1');
    expect(turns.last.completed, isFalse);
    expect(turns.last.loaded, isTrue);
  });

  test('close and reopen restores activity before any new delta', () async {
    await connect();
    await open('s1');
    shell.closeTab(container.read(shellControllerProvider).activeTabId!);
    await host.waitFor('session.unwatch');
    host.sessionViewOverride = (_) => {
      'phase': 'running',
      'seq': 10,
      'active_turn_id': 't1',
      'turns': [
        {'turnId': 't1'},
      ],
      'transcript': [
        {
          'payload': {
            'kind': 'user_prompt_submitted',
            'turn_id': 't1',
            'message_id': 'user',
            'content': [
              {'type': 'text', 'text': 'hello'},
            ],
          },
        },
        {
          'payload': {
            'kind': 'tool_started',
            'turn_id': 't1',
            'step_id': 1,
            'call': {
              'tool_call_id': 'call',
              'tool_name': 'wait',
              'status': 'in_progress',
            },
          },
        },
      ],
      'active_step': {
        'turnId': 't1',
        'stepId': 2,
        'revision': 3,
        'thoughtMessageId': 'th',
        'messageId': 'a',
        'reasoning': 'partial thought',
        'response': 'partial reply',
      },
    };
    await open('s1');
    final view = container.read(activeAcpSessionProvider)!;
    expect(view.tools['call']?.status, 'in_progress');
    expect(view.messages['th']?.text, 'partial thought');
    expect(view.activeMessageKey, 'a');
    final turn = container.read(activeChatProvider)!.single;
    expect(turn.completed, isFalse);
    expect((turn.blocks.last as ShellChatParagraph).text, 'partial reply');
    for (final revision in [3, 4]) {
      host.sessionEvent('s1', {
        'kind': 'assistant_delta',
        'turn_id': 't1',
        'step_id': 2,
        'message_id': 'a',
        'revision': revision,
        'delta': revision == 3 ? 'duplicate' : ' continued',
      }, seq: 10);
    }
    await eventually(
      () => container.read(activeAcpSessionProvider)?.messages['a']?.text ==
          'partial reply continued',
      'only new deltas append to the restored answer',
    );
  });

  test(
    'session.view spine populates loaded turns immediately and hydrateTurnDetail fetches radius 0',
    () async {
      host.addSession('s1', phase: 'idle');
      host.turnIndexes['s1'] = [
        {
          'turnId': 't0',
          'startedAtMs': 1,
          'userPreview': 'old prompt',
          'answerPreview': 'old answer',
        },
        {
          'turnId': 't1',
          'startedAtMs': 2,
          'userPreview': 'latest prompt',
          'answerPreview': 'latest answer',
        },
      ];
      host.turnSpines['s1'] = [
        {
          'recorded_at_ms': 1,
          'payload': {
            'kind': 'user_prompt_submitted',
            'message_id': 'm0',
            'turn_id': 't0',
            'origin': 'ep',
            'content': [
              {'type': 'text', 'text': 'old prompt'},
            ],
            'before_step': 0,
          },
        },
        {
          'recorded_at_ms': 2,
          'payload': {
            'kind': 'assistant_completed',
            'message_id': 'a0',
            'thought_message_id': 'th0',
            'turn_id': 't0',
            'content': 'old full markdown answer',
            'reasoning': '…',
            'tool_calls': <Object>[],
            'step_id': 0,
          },
        },
        {
          'recorded_at_ms': 3,
          'payload': {'kind': 'turn_completed', 'turn_id': 't0'},
        },
      ];
      host.histories['s1'] = [
        {
          'sessionUpdate': 'user_message',
          'messageId': 'm1',
          'content': [
            {'type': 'text', 'text': 'latest prompt'},
          ],
          '_meta': {
            'dwo': {'turnId': 't1', 'beforeStep': 0},
          },
        },
        {
          'sessionUpdate': 'agent_message',
          'messageId': 'a1',
          'content': [
            {'type': 'text', 'text': 'latest answer'},
          ],
          '_meta': {
            'dwo': {'turnId': 't1', 'stepId': 0, 'forkable': true},
          },
        },
      ];
      host.sessionHistory = (call) {
        expect(call.params, {
          'sessionId': 's1',
          'aroundTurnId': 't0',
          'radius': 0,
        });
        return [
          {
            'recorded_at_ms': 1,
            'payload': {
              'kind': 'user_prompt_submitted',
              'message_id': 'm0',
              'turn_id': 't0',
              'origin': 'ep',
              'content': [
                {'type': 'text', 'text': 'old prompt'},
              ],
              'before_step': 0,
            },
          },
          {
            'recorded_at_ms': 2,
            'payload': {
              'kind': 'assistant_completed',
              'message_id': 'a0',
              'thought_message_id': 'th0',
              'turn_id': 't0',
              'content': 'old full markdown answer',
              'reasoning': 'full unstripped reasoning for t0',
              'tool_calls': <Object>[],
              'step_id': 0,
            },
          },
          {
            'recorded_at_ms': 3,
            'payload': {'kind': 'turn_completed', 'turn_id': 't0'},
          },
        ];
      };

      await connect();
      await open('s1');

      final beforeChat = container.read(activeChatProvider)!;
      expect(beforeChat, hasLength(2));
      expect(beforeChat[0].id, 't0');
      expect(beforeChat[0].loaded, isTrue);
      expect(beforeChat[0].detailLoaded, isFalse);
      expect(beforeChat[0].question, 'old prompt');
      expect(host.turnCalls('history'), isEmpty);

      await runtime.hydrateTurnDetail('s1', 't0');

      expect(host.turnCalls('history'), hasLength(1));
      final afterChat = container.read(activeChatProvider)!;
      expect(afterChat[0].detailLoaded, isTrue);
      final group = afterChat[0].blocks.first as ShellChatToolGroup;
      final think = group.tools.first as ShellChatThink;
      expect(think.body, 'full unstripped reasoning for t0');
    },
  );

  test(
    'session.spine auto-backfills older pages when has_more_spine is true',
    () async {
      host.addSession('s1', phase: 'idle');
      host.turnIndexes['s1'] = [
        for (var i = 0; i < 4; i++)
          {
            'turnId': 't$i',
            'startedAtMs': i + 1,
            'userPreview': 'q$i',
            'answerPreview': 'a$i',
          },
      ];
      List<Map<String, Object?>> spineRange(int start, int end) => [
        for (var i = start; i < end; i++) ...[
          {
            'recorded_at_ms': i + 1,
            'payload': {
              'kind': 'user_prompt_submitted',
              'message_id': 'm$i',
              'turn_id': 't$i',
              'content': [
                {'type': 'text', 'text': 'q$i'},
              ],
            },
          },
          {
            'recorded_at_ms': i + 1,
            'payload': {
              'kind': 'assistant_completed',
              'message_id': 'a$i',
              'thought_message_id': 'th$i',
              'turn_id': 't$i',
              'content': 'answer $i',
              'tool_calls': <Object>[],
            },
          },
          {
            'recorded_at_ms': i + 1,
            'payload': {'kind': 'turn_completed', 'turn_id': 't$i'},
          },
        ],
      ];
      host.turnSpines['s1'] = spineRange(2, 4);
      host.hasMoreSpine['s1'] = true;
      host.histories['s1'] = [
        {
          'sessionUpdate': 'user_message',
          'messageId': 'm3',
          'content': [
            {'type': 'text', 'text': 'q3'},
          ],
          '_meta': {
            'dwo': {'turnId': 't3'},
          },
        },
        {
          'sessionUpdate': 'agent_message',
          'messageId': 'a3',
          'content': [
            {'type': 'text', 'text': 'answer 3'},
          ],
          '_meta': {
            'dwo': {'turnId': 't3'},
          },
        },
      ];
      host.sessionSpine = (call) {
        expect(call.params['sessionId'], 's1');
        expect(call.params['mode'], 'spine');
        expect(call.params['beforeTurnId'], 't2');
        return {'spine': spineRange(0, 2), 'has_more': false};
      };

      await connect();
      await open('s1');
      await eventually(
        () =>
            container.read(chatRuntimeProvider).spineTurns['s1']?.length == 4,
        'older spine page auto-backfilled',
      );

      expect(host.turnCalls('spine'), hasLength(1));
      final turns = container.read(activeChatProvider)!;
      expect(turns.map((t) => t.id), ['t0', 't1', 't2', 't3']);
      expect(turns.every((t) => t.loaded), isTrue);
    },
  );

  test(
    'incremental reconnect keeps the turn cursor without filtering future rewinds by sequence',
    () async {
      host.addSession('s1', phase: 'idle');
      host.sessionSeqs['s1'] = 42;
      host.turnIndexes['s1'] = [
        {'turnId': 't0', 'startedAtMs': 1},
        {'turnId': 't1', 'startedAtMs': 2},
      ];
      host.turnSpines['s1'] = [
        {
          'recorded_at_ms': 1,
          'spine_truncated': true,
          'payload': {
            'kind': 'user_prompt_submitted',
            'message_id': 'm0',
            'turn_id': 't0',
            'content': [
              {'type': 'text', 'text': 'truncated spine prompt…'},
            ],
          },
        },
        {
          'recorded_at_ms': 1,
          'payload': {
            'kind': 'assistant_completed',
            'message_id': 'a0',
            'thought_message_id': 'th0',
            'turn_id': 't0',
            'content': 'answer 0',
            'tool_calls': <Object>[],
          },
        },
        {
          'recorded_at_ms': 1,
          'payload': {'kind': 'turn_completed', 'turn_id': 't0'},
        },
        {
          'recorded_at_ms': 2,
          'payload': {
            'kind': 'user_prompt_submitted',
            'message_id': 'm1',
            'turn_id': 't1',
            'content': [
              {'type': 'text', 'text': 'prompt 1'},
            ],
          },
        },
        {
          'recorded_at_ms': 2,
          'payload': {
            'kind': 'assistant_completed',
            'message_id': 'a1',
            'thought_message_id': 'th1',
            'turn_id': 't1',
            'content': 'answer 1',
            'tool_calls': <Object>[],
          },
        },
        {
          'recorded_at_ms': 2,
          'payload': {'kind': 'turn_completed', 'turn_id': 't1'},
        },
      ];
      host.histories['s1'] = [
        {
          'sessionUpdate': 'user_message',
          'messageId': 'm1',
          'content': [
            {'type': 'text', 'text': 'prompt 1'},
          ],
          '_meta': {
            'dwo': {'turnId': 't1'},
          },
        },
        {
          'sessionUpdate': 'agent_message',
          'messageId': 'a1',
          'content': [
            {'type': 'text', 'text': 'answer 1'},
          ],
          '_meta': {
            'dwo': {'turnId': 't1'},
          },
        },
      ];
      host.sessionHistory = (call) => [
        {
          'recorded_at_ms': 1,
          'payload': {
            'kind': 'user_prompt_submitted',
            'message_id': 'm0',
            'turn_id': 't0',
            'content': [
              {'type': 'text', 'text': 'full un-truncated prompt 0'},
            ],
          },
        },
        {
          'recorded_at_ms': 1,
          'payload': {
            'kind': 'assistant_completed',
            'message_id': 'a0',
            'thought_message_id': 'th0',
            'turn_id': 't0',
            'content': 'answer 0',
            'tool_calls': <Object>[],
          },
        },
        {
          'recorded_at_ms': 1,
          'payload': {'kind': 'turn_completed', 'turn_id': 't0'},
        },
      ];

      await connect();
      await open('s1');

      expect(container.read(activeChatProvider)![0].questionTruncated, isTrue);
      expect(container.read(activeChatProvider)![0].spineTruncated, isTrue);
      await runtime.hydrateTurnDetail('s1', 't0');
      expect(container.read(activeChatProvider)![0].detailLoaded, isTrue);
      expect(
        container.read(activeChatProvider)![0].question,
        'full un-truncated prompt 0',
      );

      // Simulate public WebSocket disconnect while session is idle at seq 42.
      await host.drop('/dwo');
      await eventually(
        () => !container.read(chatRuntimeProvider).connected,
        'disconnected',
      );
      await host.waitFor('session.watch', count: 2);
      await eventually(
        () =>
            container.read(chatRuntimeProvider).connected &&
            container.read(chatRuntimeProvider).loading.isEmpty,
        'reconnected incrementally',
      );

      final reconnectWatch = host.calls('session.watch').last;
      expect(reconnectWatch.params['afterTurnId'], 't1');
      expect(reconnectWatch.params['sinceSeq'], isNull);

      // Both L1 Spine and hydrated L2 detail for t0 survive reconnect intact!
      final restored = container.read(activeChatProvider)!;
      expect(restored, hasLength(2));
      expect(restored[0].detailLoaded, isTrue);
      expect(restored[0].question, 'full un-truncated prompt 0');
      expect(restored[1].question, 'prompt 1');
      expect(host.turnCalls('history'), hasLength(1));
    },
  );
}
