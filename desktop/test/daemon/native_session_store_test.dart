import 'dart:async';
import 'dart:convert';

import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/daemon/native_session_store.dart';
import 'package:dwo_desktop/features/connection/model/connection_profile.dart';
import 'package:dwo_desktop/features/shell/data/chat_presenter.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/context_budget.dart';
import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('manual compaction has the same lifecycle live and on reattach', () {
    final reducer = AcpReducer();
    Map<String, Object?> notice(String category) => {
      'kind': 'notification',
      'category': category,
      'data': {'trigger': 'manual', 'compactionId': 'cmp'},
    };
    for (final phase in ['idle', 'compacting', 'cancelling']) {
      applyNativeSessionView(reducer, 's', {
        'phase': phase,
        if (phase != 'idle') 'transcript': [notice('compaction_started')],
      });
      if (phase == 'idle') {
        applyNativeEvent(reducer, 's', notice('compaction_started'));
      }
      final view = reducer.session('s');
      expect(view.isRunning, isTrue);
      expect(view.isCompacting, isTrue);
      expect(presentConversation(view).single.completed, isFalse);
      applyNativeEvent(reducer, 's', notice('compaction_cancelled'));
      expect(reducer.session('s').state, 'idle');
      expect(reducer.session('s').isCompacting, isFalse);
      expect(reducer.session('s').systemEvents.length, 1);
    }
    // A previous daemon may only include the phase, with no notification.
    final older = applyNativeSessionView(reducer, 's', {'phase': 'compacting'});
    expect(older.isCompacting, isTrue);
    final group =
        presentConversation(older).single.blocks.single as ShellChatToolGroup;
    expect(
      (group.tools.single as ShellChatNoticeTool).notice.category,
      'compaction_started',
    );
    applyNativeEvent(reducer, 's', notice('compaction_completed'));
    expect(reducer.session('s').state, 'idle');
    expect(reducer.session('s').isCompacting, isFalse);
  });

  test('watch hydrates native SessionView and streams live SessionEvent frames', () async {
    final incoming = StreamController<JsonObject>();
    final sent = <JsonObject>[];
    final transport = DwoConnection.fromMessages(
      incoming.stream,
      (frame) async {
        sent.add(frame);
        final id = frame['id'];
        switch (frame['method']) {
          case 'session.watch':
            incoming.add({
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'record': {
                  'info': {
                    'id': 's1',
                    'title': 'Native Session',
                    'cwd': '/work',
                    'mode': 'confirm',
                  },
                },
                'turns': [
                  {'turnId': 't1', 'startedAtMs': 1, 'terminalStatus': 'completed'},
                ],
                'transcript': [
                  {
                    'recorded_at_ms': 1,
                    'payload': {
                      'kind': 'user_prompt_submitted',
                      'message_id': 'u1',
                      'turn_id': 't1',
                      'origin': 'test',
                      'content': [
                        {'type': 'text', 'text': 'hi native'},
                      ],
                    },
                  },
                ],
                'usage': {
                  'used': 4000,
                  'size': 128000,
                  'compactSoftTokens': 69600,
                },
                'phase': 'running',
                'active_turn_id': 't1',
                'seq': 10,
              },
            });
          case 'skill.list':
            incoming.add({
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'skills': [
                  {
                    'name': 'deploy',
                    'description': 'Deploy app',
                    'managed': true,
                    'enabled': true,
                  },
                ],
                'disabled': <String>[],
              },
            });
          case 'session.respond':
          case 'session.unwatch':
            incoming.add({'jsonrpc': '2.0', 'id': id, 'result': {'ok': true}});
        }
      },
      () async {},
    );
    final connection = DaemonConnection(
      profile: const ConnectionProfile.local(),
      rpc: DwoRpcClient(transport),
      capabilities: const DwoCapabilities(
        protocolVersion: 4,
        requestIds: true,
        structuredErrors: true,
        eventCursor: true,
        methods: ['session.watch', 'session.unwatch', 'session.respond', 'skill.list'],
        methodSpecs: [],
        events: ['session.event'],
      ),
    );
    final store = NativeSessionStore(connection);
    addTearDown(() async {
      await store.dispose();
      await connection.close();
      await incoming.close();
    });

    await store.watch('s1');
    expect(store.session('s1').info['title'], 'Native Session');
    expect(store.session('s1').state, 'running');
    expect(store.session('s1').usage?['compactSoftTokens'], 69600);

    // Live base64 terminal output + file_changed with server addedLines/removedLines + turn_failed errorCode
    incoming.add({
      'jsonrpc': '2.0',
      'method': 'session.event',
      'params': {
        'session_id': 's1',
        'seq': 11,
        'payload': {
          'kind': 'assistant_delta',
          'message_id': 'a1',
          'turn_id': 't1',
          'step_id': 0,
          'revision': 1,
          'delta': 'Working...',
        },
      },
    });
    incoming.add({
      'jsonrpc': '2.0',
      'method': 'session.event',
      'params': {
        'session_id': 's1',
        'seq': 12,
        'payload': {
          'kind': 'terminal_opened',
          'turn_id': 't1',
          'tool_call_id': 'call-1',
          'terminal_id': 'term-1',
          'command': 'echo ok',
          'cwd': '/work',
        },
      },
    });
    incoming.add({
      'jsonrpc': '2.0',
      'method': 'session.event',
      'params': {
        'session_id': 's1',
        'seq': 13,
        'payload': {
          'kind': 'terminal_output',
          'turn_id': 't1',
          'terminal_id': 'term-1',
          'data': base64Encode(utf8.encode('hello base64\n')),
        },
      },
    });
    incoming.add({
      'jsonrpc': '2.0',
      'method': 'session.event',
      'params': {
        'session_id': 's1',
        'seq': 14,
        'payload': {
          'kind': 'file_changed',
          'turn_id': 't1',
          'tool_call_id': 'edit-1',
          'patch': 'diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1,2 @@\n old\n+new\n',
          'changes': [
            {'path': 'a.txt', 'kind': 'update', 'addedLines': 5, 'removedLines': 2},
          ],
        },
      },
    });
    incoming.add({
      'jsonrpc': '2.0',
      'method': 'session.event',
      'params': {
        'session_id': 's1',
        'seq': 15,
        'payload': {
          'kind': 'permission_requested',
          'turn_id': 't1',
          'permission': {
            'request_id': 'perm-1',
            'tool_call_id': 'call-1',
            'tool_name': 'run_task',
          },
        },
      },
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final live = store.session('s1');
    expect(live.messages['a1']?.text, 'Working...');
    expect(live.terminals['term-1']?.text, contains('hello base64'));
    expect(live.tools['edit-1']?.files.single.raw['addedLines'], 5);
    expect(live.tools['edit-1']?.files.single.raw['removedLines'], 2);
    expect(live.permissions['perm-1'], isNotNull);

    await store.respondPermission(live.permissions['perm-1']!, allow: true);
    expect(
      sent.any(
        (m) =>
            m['method'] == 'session.respond' &&
            (m['params'] as Map)['kind'] == 'permission' &&
            (m['params'] as Map)['allowed'] == true,
      ),
      isTrue,
    );

    incoming.add({
      'jsonrpc': '2.0',
      'method': 'session.event',
      'params': {
        'session_id': 's1',
        'seq': 16,
        'payload': {
          'kind': 'turn_failed',
          'turn_id': 't1',
          'error': '429 rate limited',
          'errorCode': 'rate_limit',
        },
      },
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(store.session('s1').state, 'idle');
    expect(
      store.session('s1').systemEvents['turn-failed:t1']?.data['errorCode'],
      'rate_limit',
    );

    // Verify presentTranscriptTurn uses the exact same native reducer path
    final turn = presentTranscriptTurn(
      turnId: 't1',
      events: [
        {
          'recorded_at_ms': 1,
          'payload': {
            'kind': 'user_prompt_submitted',
            'message_id': 'u1',
            'turn_id': 't1',
            'origin': 'test',
            'content': [
              {'type': 'text', 'text': 'hello'},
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
            'content': 'world',
            'reasoning': null,
            'tool_calls': <Object>[],
            'step_id': 0,
          },
        },
        {
          'recorded_at_ms': 3,
          'payload': {'kind': 'turn_completed', 'turn_id': 't1'},
        },
      ],
    );
    expect(turn?.question, 'hello');
    expect(turn?.blocks.whereType<ShellChatParagraph>().single.text, 'world');

    // Verify ContextBudget honors server compactSoftTokens
    final budget = contextBudgetFor(
      settings: null,
      usage: store.session('s1').usage,
      modelId: 'test/model',
    );
    expect(budget.windowTokens, 128000);

    await store.unwatch('s1');
    expect(sent.any((m) => m['method'] == 'session.unwatch'), isTrue);
  });

  test('streams live events with seq == last durable watermark without dropping', () async {
    final incoming = StreamController<JsonObject>();
    final transport = DwoConnection.fromMessages(
      incoming.stream,
      (frame) async {
        final id = frame['id'];
        switch (frame['method']) {
          case 'session.watch':
            incoming.add({
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'record': {
                  'info': {'id': 's-live', 'title': 'Live', 'cwd': '/work'},
                },
                'turns': const <Object>[],
                'transcript': const <Object>[],
                'phase': 'idle',
                'seq': 0,
              },
            });
          case 'session.unwatch':
            incoming.add({'jsonrpc': '2.0', 'id': id, 'result': {'ok': true}});
        }
      },
      () async {},
    );
    final connection = DaemonConnection(
      profile: const ConnectionProfile.local(),
      rpc: DwoRpcClient(transport),
      capabilities: const DwoCapabilities(
        protocolVersion: 4,
        requestIds: true,
        structuredErrors: true,
        eventCursor: true,
        methods: ['session.watch', 'session.unwatch'],
        methodSpecs: [],
        events: ['session.event'],
      ),
    );
    final store = NativeSessionStore(connection);
    addTearDown(() async {
      await store.dispose();
      await connection.close();
      await incoming.close();
    });

    await store.watch('s-live');

    // Durable user_prompt_submitted (seq 1) + turn_started (seq 2)
    incoming.add({
      'jsonrpc': '2.0',
      'method': 'session.event',
      'params': {
        'session_id': 's-live',
        'seq': 1,
        'payload': {
          'kind': 'user_prompt_submitted',
          'message_id': 'u1',
          'turn_id': 't1',
          'origin': 'test',
          'content': [
            {'type': 'text', 'text': 'check repo'},
          ],
        },
      },
    });
    incoming.add({
      'jsonrpc': '2.0',
      'method': 'session.event',
      'params': {
        'session_id': 's-live',
        'seq': 2,
        'payload': {'kind': 'turn_started', 'turn_id': 't1'},
      },
    });
    // Live reasoning deltas reuse seq == 2 (SessionEventHub::publish_live)
    incoming.add({
      'jsonrpc': '2.0',
      'method': 'session.event',
      'params': {
        'session_id': 's-live',
        'seq': 2,
        'payload': {
          'kind': 'assistant_reasoning_delta',
          'message_id': 'th1',
          'turn_id': 't1',
          'step_id': 0,
          'revision': 1,
          'delta': 'First thought. ',
        },
      },
    });
    incoming.add({
      'jsonrpc': '2.0',
      'method': 'session.event',
      'params': {
        'session_id': 's-live',
        'seq': 2,
        'payload': {
          'kind': 'assistant_reasoning_delta',
          'message_id': 'th1',
          'turn_id': 't1',
          'step_id': 0,
          'revision': 2,
          'delta': 'Second thought.',
        },
      },
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));

    var view = store.session('s-live');
    expect(view.state, 'running');
    expect(view.activeThoughtKey, isNotNull);
    expect(view.messages['th1']?.text, 'First thought. Second thought.');
    var turns = presentConversation(view);
    expect(turns.single.completed, isFalse);
    final think = turns.single.blocks
        .whereType<ShellChatToolGroup>()
        .single
        .tools
        .whereType<ShellChatThink>()
        .single;
    expect(think.running, isTrue);

    // Durable assistant_completed (seq 3) with tool_calls, then live tool_started (seq 3)
    incoming.add({
      'jsonrpc': '2.0',
      'method': 'session.event',
      'params': {
        'session_id': 's-live',
        'seq': 3,
        'payload': {
          'kind': 'assistant_completed',
          'message_id': 'a1',
          'thought_message_id': 'th1',
          'turn_id': 't1',
          'content': '',
          'reasoning': 'First thought. Second thought.',
          'tool_calls': [
            {
              'tool_call_id': 'call-1',
              'tool_name': 'run_task',
              'status': 'pending',
              'raw_input': {'cmd': 'git status', 'summary': '检查仓库状态'},
            },
          ],
          'step_id': 0,
        },
      },
    });
    incoming.add({
      'jsonrpc': '2.0',
      'method': 'session.event',
      'params': {
        'session_id': 's-live',
        'seq': 3,
        'payload': {
          'kind': 'tool_started',
          'turn_id': 't1',
          'step_id': 0,
          'call': {
            'tool_call_id': 'call-1',
            'tool_name': 'run_task',
            'status': 'in_progress',
            'raw_input': {'cmd': 'git status', 'summary': '检查仓库状态'},
          },
        },
      },
    });
    incoming.add({
      'jsonrpc': '2.0',
      'method': 'session.event',
      'params': {
        'session_id': 's-live',
        'seq': 4,
        'payload': {
          'kind': 'terminal_opened',
          'turn_id': 't1',
          'tool_call_id': 'call-1',
          'terminal_id': 'term-1',
          'summary': '检查仓库状态',
          'command': 'git status',
          'cwd': '/work',
        },
      },
    });
    // Live terminal_output reuses seq == 4
    incoming.add({
      'jsonrpc': '2.0',
      'method': 'session.event',
      'params': {
        'session_id': 's-live',
        'seq': 4,
        'payload': {
          'kind': 'terminal_output',
          'turn_id': 't1',
          'terminal_id': 'term-1',
          'data': base64Encode(utf8.encode('On branch main\n')),
        },
      },
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));

    view = store.session('s-live');
    expect(view.tools['call-1']?.status, 'in_progress');
    expect(view.terminals['term-1']?.summary, '检查仓库状态');
    expect(view.terminals['term-1']?.text, contains('On branch main'));
    turns = presentConversation(view);
    final run = turns.single.blocks
        .whereType<ShellChatToolGroup>()
        .single
        .tools
        .whereType<ShellChatRun>()
        .single;
    expect(run.foregroundRunning, isTrue);
    expect(run.displayTitle, '检查仓库状态');

    // Live assistant_delta (seq == 4) + live usage_changed with snake_case last_request (seq == 4)
    incoming.add({
      'jsonrpc': '2.0',
      'method': 'session.event',
      'params': {
        'session_id': 's-live',
        'seq': 4,
        'payload': {
          'kind': 'assistant_delta',
          'message_id': 'a2',
          'turn_id': 't1',
          'step_id': 1,
          'revision': 1,
          'delta': 'All ',
        },
      },
    });
    incoming.add({
      'jsonrpc': '2.0',
      'method': 'session.event',
      'params': {
        'session_id': 's-live',
        'seq': 4,
        'payload': {
          'kind': 'assistant_delta',
          'message_id': 'a2',
          'turn_id': 't1',
          'step_id': 1,
          'revision': 2,
          'delta': 'clean.',
        },
      },
    });
    incoming.add({
      'jsonrpc': '2.0',
      'method': 'session.event',
      'params': {
        'session_id': 's-live',
        'seq': 4,
        'payload': {
          'kind': 'usage_changed',
          'used': 8000,
          'size': 128000,
          'last_request': {
            'input_tokens': 8000,
            'cached_tokens': 6000,
            'output_tokens': 200,
            'duration_ms': 1000,
          },
        },
      },
    });
    await Future<void>.delayed(const Duration(milliseconds: 20));

    view = store.session('s-live');
    expect(view.messages['a2']?.text, 'All clean.');
    final lastReq = lastRequestUsageOf(view.usage);
    expect(lastReq?.inputTokens, 8000);
    expect(lastReq?.cachedTokens, 6000);
    expect(lastReq?.outputTokens, 200);
    expect(lastReq?.durationMs, 1000);
  });
}
