import 'dart:convert';
import 'dart:typed_data';

import 'package:dwo_desktop/features/shell/data/chat_presenter.dart';
import 'package:dwo_desktop/features/shell/data/prompt_blocks.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/composer_models.dart';
import 'package:dwo_desktop/daemon/native_session_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/session_messages.dart';

void main() {
  for (final withTerminal in [false, true]) {
    test(
      'completed live terminal keeps more than ten lines (terminal=$withTerminal)',
      () {
        final reducer = AcpReducer();
        final text = List.generate(60, (i) => 'output $i').join('\n');
        reducer.apply('live', {
          'sessionUpdate': 'tool_call_update',
          'toolCallId': 'run',
          'title': 'run_task',
          'status': 'completed',
          'rawInput': {'cmd': 'test'},
          'rawOutput': {'output': text, 'exit_code': 0},
          if (withTerminal)
            'content': [
              {'type': 'terminal', 'terminalId': 'term'},
            ],
        });
        if (withTerminal) {
          reducer.apply('live', {
            'sessionUpdate': 'terminal_update',
            'terminalId': 'term',
            'output': {'data': base64Encode(utf8.encode(text))},
            'exitStatus': {'exitCode': 0},
          });
        }
        ShellChatRun run({bool historical = false}) =>
            presentConversation(reducer.session('live'), historical: historical)
                .expand((turn) => turn.blocks)
                .whereType<ShellChatToolGroup>()
                .expand((group) => group.tools)
                .whereType<ShellChatRun>()
                .single;
        expect(run().output, hasLength(60));
        expect(run().output.first.text, 'output 0');
        expect(run(historical: true).output, hasLength(10));
        expect(run(historical: true).output.first.text, 'output 50');
        expect(
          run().output,
          hasLength(60),
          reason: 'History mode must not poison the live cache',
        );
      },
    );
  }

  test('terminal carriage-return progress keeps only the last frame', () {
    final reducer = AcpReducer();
    reducer.apply('s', {
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'run',
      'title': 'run_task',
      'status': 'in_progress',
      'rawInput': {'cmd': 'download'},
      'content': [
        {'type': 'terminal', 'terminalId': 'term'},
      ],
    });
    reducer.apply('s', {
      'sessionUpdate': 'terminal_update',
      'terminalId': 'term',
      'output': {
        'data': base64Encode(utf8.encode('10%\r20%\r30%\r\nnext line')),
      },
    });
    final run = presentConversation(reducer.session('s'))
        .expand((turn) => turn.blocks)
        .whereType<ShellChatToolGroup>()
        .expand((group) => group.tools)
        .whereType<ShellChatRun>()
        .single;
    expect(run.output.map((line) => line.text), ['30%', 'next line']);
    expect(run.output.any((line) => line.text.contains('\r')), isFalse);
  });

  test(
    'finished snapshot replay stays compact but running replay is complete',
    () {
      final reducer = AcpReducer();
      final text = List.generate(60, (i) => 'output $i').join('\n');
      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'run',
        'title': 'run_task',
        'status': 'in_progress',
        'content': [
          {'type': 'terminal', 'terminalId': 'term'},
        ],
        'rawInput': {'cmd': 'test'},
      });
      reducer.apply('s', {
        'sessionUpdate': 'terminal_update',
        'terminalId': 'term',
        'output': {
          'data': base64Encode(utf8.encode(text)),
          '_meta': {
            'dwo': {'snapshotSeq': 42},
          },
        },
      });
      ShellChatRun run() =>
          presentConversation(reducer.session('s'))
              .expand((turn) => turn.blocks)
              .whereType<ShellChatToolGroup>()
              .expand((group) => group.tools)
              .whereType<ShellChatRun>()
              .single;
      expect(run().output, hasLength(60));
      reducer.apply('s', {
        'sessionUpdate': 'terminal_update',
        'terminalId': 'term',
        'exitStatus': {'exitCode': 0},
      });
      expect(run().output, hasLength(10));
      // A fresh full exit snapshot is live data, not a reconnect tail.
      reducer.apply('s', {
        'sessionUpdate': 'terminal_update',
        'terminalId': 'term',
        'output': {'data': base64Encode(utf8.encode(text))},
      });
      expect(run().output, hasLength(60));
    },
  );

  test('read_file presents image metadata and prefers its absolute path', () {
    final reducer = AcpReducer();
    for (final (id, fields) in <(String, Map<String, Object?>)>[
      (
        'metadata',
        {
          'rawInput': {'path': 'image.blob'},
          'rawOutput': {
            'image': {
              'path': '/resolved/work/image.blob',
              'mime_type': 'image/webp',
            },
          },
        },
      ),
      (
        'content',
        {
          'rawInput': {'path': r'\\?\C:\work\image.png'},
          'content': [
            {
              'type': 'content',
              'content': {
                'type': 'image',
                'mimeType': 'image/png',
                'data': 'aGVsbG8=',
              },
            },
          ],
        },
      ),
      (
        'text',
        {
          'rawInput': {'path': '/work/readme.md'},
        },
      ),
    ]) {
      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': id,
        'title': 'read_file',
        'status': 'completed',
        ...fields,
      });
    }
    final tools =
        (presentConversation(reducer.session('s')).single.blocks.single
                as ShellChatToolGroup)
            .tools
            .cast<ShellChatRead>();
    expect(tools.first.isImage, isTrue);
    expect(tools.first.path, '/resolved/work/image.blob');
    expect(tools.elementAt(1).path, r'C:\work\image.png');
    expect(tools.elementAt(1).mimeType, isNull);
    expect(tools.last.isImage, isFalse);
  });

  test(
    'read_file expands multi-file batch calls into individual read items',
    () {
      final reducer = AcpReducer();
      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'batch-in-progress',
        'title': 'read_file',
        'status': 'in_progress',
        'rawInput': {
          'files': [
            {'path': 'src/a.rs'},
            {'path': 'src/b.rs', 'cursor': 120, 'line_count': 80},
          ],
        },
      });
      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'batch-done',
        'title': 'read_file',
        'status': 'completed',
        'rawInput': {
          'files': [
            {'path': 'src/c.rs'},
            {'path': 'assets/shot.png'},
          ],
        },
        'rawOutput': {
          'status': 'completed',
          'files': [
            {'path': 'src/c.rs', 'status': 'completed'},
            {
              'path': 'assets/shot.png',
              'status': 'completed',
              'image': {
                'path': '/resolved/work/assets/shot.png',
                'mime_type': 'image/webp',
              },
            },
          ],
        },
      });
      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'single-new-image',
        'title': 'read_file',
        'status': 'completed',
        'rawInput': {
          'files': [
            {'path': 'only.blob'},
          ],
        },
        'rawOutput': {
          'status': 'completed',
          'image': {
            'path': '/resolved/work/only.blob',
            'mime_type': 'image/webp',
          },
        },
      });

      final tools =
          (presentConversation(reducer.session('s')).single.blocks.single
                  as ShellChatToolGroup)
              .tools
              .cast<ShellChatRead>();
      expect(tools, hasLength(5));
      expect(tools[0].path, 'src/a.rs');
      expect(tools[1].path, 'src/b.rs');
      expect(tools[2].path, 'src/c.rs');
      expect(tools[2].isImage, isFalse);
      expect(tools[3].path, '/resolved/work/assets/shot.png');
      expect(tools[3].isImage, isTrue);
      expect(tools[3].mimeType, 'image/webp');
      expect(tools[4].path, '/resolved/work/only.blob');
      expect(tools[4].isImage, isTrue);
    },
  );

  test('questionnaire and plan have labels; unresolved subagent is hidden', () {
    final reducer = AcpReducer();
    void tool(String id, String name, Map<String, Object?> input) {
      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': id,
        'title': name,
        'status': 'completed',
        'rawInput': input,
      });
    }

    tool('ask', 'questionnaire', {
      'questions': [
        {'question': 'Which model?'},
      ],
    });
    tool('plan1', 'todo', {'action': 'update', 'entries': []});
    tool('plan2', 'todo', {'action': 'update', 'entries': []});
    tool('delegate', 'run_subagent', {
      'prompt': 'review the diff',
      'title': 'Diff reviewer',
    });
    tool('ordinary', 'run_task', {'cmd': 'echo "dwo session prompt example"'});
    final tools =
        (presentConversation(reducer.session('s')).single.blocks.single
                as ShellChatToolGroup)
            .tools;
    expect(
      tools[0],
      isA<ShellChatActivity>()
          .having((a) => a.title, 'title', '模型向你提问')
          .having((a) => a.detail, 'question', 'Which model?'),
    );
    expect(tools[1].name, '模型写计划');
    expect(tools[2].name, '模型编辑了计划');
    expect(tools, hasLength(4));
    expect(tools[3], isA<ShellChatRun>());
  });

  test(
    'adjacent summary headings get separate lines without altering raw prose',
    () {
      expect(
        formatThoughtSummary(
          '**Editing model****Refining chunks****Tuning UI**',
        ),
        '**Editing model**\n\n**Refining chunks**\n\n**Tuning UI**',
      );
      expect(formatThoughtSummary('**One**\n\n**Two**'), '**One**\n\n**Two**');
      expect(
        formatThoughtSummary('ordinary **bold** prose'),
        'ordinary **bold** prose',
      );
      expect(
        formatThoughtSummary('raw **one****two** text'),
        'raw **one****two** text',
      );
    },
  );

  test('status notifications are UI state, not transcript paragraphs', () {
    final reducer = AcpReducer();
    reducer.apply('s', {
      'sessionUpdate': 'agent_message',
      'messageId': 'status-1',
      'content': [
        {'type': 'text', 'text': 'Session: demo\nID: session-123'},
      ],
      '_meta': {
        'dwo': {
          'kind': 'system_notification',
          'category': 'status',
          'level': 'info',
          'data': <String, Object?>{},
        },
      },
    });
    final view = reducer.session('s');

    expect(latestSessionStatusId(view), 'status-1');
    expect(presentConversation(view), isEmpty);
  });

  test('repeated notifications with one message id refresh a single line', () {
    final reducer = AcpReducer();
    void notify(String messageId, String category, Map<String, Object?> data) {
      reducer.apply('s', {
        'sessionUpdate': '_dwo_system_notification',
        'messageId': messageId,
        'category': category,
        'level': 'warning',
        'data': data,
      });
    }

    notify('retry-line', 'model_retrying', {'retry': 1, 'maxRetries': 5});
    notify('retry-line', 'model_retrying', {'retry': 2, 'maxRetries': 5});
    var view = reducer.session('s');
    expect(view.systemEvents.length, 1);
    expect(view.systemEvents['retry-line']?.data['retry'], 2);
    expect(view.timeline.where((entry) => entry.kind == 'system').length, 1);

    notify('compaction-line', 'compaction_started', {'compactionId': 'cmp-1'});
    notify('compaction-line', 'compaction_completed', {
      'compactionId': 'cmp-1',
      'compacted': true,
    });
    view = reducer.session('s');
    expect(view.systemEvents.length, 2);
    expect(
      view.systemEvents['compaction-line']?.category,
      'compaction_completed',
    );
    expect(view.systemEvents['retry-line']?.category, 'model_retrying');
    expect(view.timeline.where((entry) => entry.kind == 'system').length, 2);
  });

  test('v2 system notifications stay out of messages and become notices', () {
    final reducer = AcpReducer();
    reducer.apply('s', {
      'sessionUpdate': 'user_message',
      'messageId': 'u1',
      'content': [
        {'type': 'text', 'text': 'run it'},
      ],
      '_meta': {
        'dwo': {'turnId': 'turn-1'},
      },
    });
    reducer.apply('s', {
      'sessionUpdate': 'agent_message',
      'messageId': 'a1',
      'content': [
        {'type': 'text', 'text': 'final answer'},
      ],
      '_meta': {
        'dwo': {'turnId': 'turn-1'},
      },
    });
    reducer.apply('s', {
      'sessionUpdate': '_dwo_system_notification',
      'messageId': 'n1',
      'turnId': 'turn-1',
      'category': 'compaction_completed',
      'level': 'success',
      'text': 'Context compacted.',
      'data': {'compacted': true},
    });
    reducer.apply('s', {
      'sessionUpdate': '_dwo_system_notification',
      'messageId': 'n2',
      'turnId': 'turn-1',
      'category': 'model_retrying',
      'level': 'warning',
      'text': 'Retrying.',
      'data': {'retry': 1, 'maxRetries': 3},
    });
    // ACP v2 also sends the compatibility text update. It must merge into the
    // typed event by messageId instead of producing a second transcript row.
    reducer.apply('s', {
      'sessionUpdate': 'agent_message',
      'messageId': 'n1',
      'content': [
        {'type': 'text', 'text': 'Context compacted.'},
      ],
      '_meta': {
        'dwo': {
          'kind': 'system_notification',
          'category': 'compaction_completed',
          'level': 'success',
          'turnId': 'turn-1',
          'data': {'compacted': true},
        },
      },
    });
    final view = reducer.session('s');

    expect(view.messages.keys, ['u1', 'a1']);
    expect(view.systemEvents.keys, ['n1', 'n2']);
    expect(view.timeline.map((entry) => entry.kind), [
      'message',
      'message',
      'system',
      'system',
    ]);
    final turn = presentConversation(view).single;
    expect(turn.question, 'run it');
    expect(turn.questionId, 'u1');
    expect(turn.blocks, [
      isA<ShellChatParagraph>().having((b) => b.text, 'text', 'final answer'),
      isA<ShellChatToolGroup>().having((g) => g.tools, 'tools', [
        isA<ShellChatNoticeTool>().having(
          (n) => n.notice.category,
          'category',
          'compaction_completed',
        ),
        isA<ShellChatNoticeTool>().having(
          (n) => n.notice.category,
          'category',
          'model_retrying',
        ),
      ]),
    ]);
  });

  test('v2 status updates drive the strip without entering the transcript', () {
    final reducer = AcpReducer();
    reducer.apply('s', {
      'sessionUpdate': '_dwo_system_notification',
      'messageId': 'status-2',
      'category': 'status',
      'level': 'info',
      'text': 'Session: demo',
      'data': {'phase': 'idle'},
    });
    final view = reducer.session('s');

    expect(view.messages, isEmpty);
    expect(view.systemEvents['status-2']?.category, 'status');
    expect(latestSessionStatusId(view), 'status-2');
    expect(presentConversation(view), isEmpty);
  });

  test(
    'closing the status strip drops transient status notifications only',
    () {
      final reducer = AcpReducer();
      for (final id in ['status-1', 'status-2']) {
        reducer.apply('s', {
          'sessionUpdate': '_dwo_system_notification',
          'messageId': id,
          'category': 'status',
          'level': 'info',
          'text': 'Session: demo',
          'data': {'phase': 'idle'},
        });
      }
      reducer.apply('s', {
        'sessionUpdate': '_dwo_system_notification',
        'messageId': 'notice-1',
        'category': 'compaction_completed',
        'level': 'success',
        'text': 'Context compacted.',
        'data': {'compacted': true},
      });

      final view = reducer.dismissStatuses('s');

      expect(view.systemEvents.keys, ['notice-1']);
      expect(view.timeline.map((entry) => entry.id), ['notice-1']);
      expect(latestSessionStatusId(view), isNull);
    },
  );

  test('system notices keep their place between assistant paragraphs', () {
    final reducer = AcpReducer();
    for (final update in [
      {
        'sessionUpdate': 'user_message',
        'messageId': 'u1',
        'content': [
          {'type': 'text', 'text': 'run it'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1'},
        },
      },
      {
        'sessionUpdate': 'agent_message',
        'messageId': 'a0',
        'content': [
          {'type': 'text', 'text': 'before compaction'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1'},
        },
      },
      {
        'sessionUpdate': '_dwo_system_notification',
        'messageId': 'n1',
        'turnId': 'turn-1',
        'category': 'compaction_started',
        'level': 'info',
        'data': {'compactionId': 'cmp_1'},
      },
      {
        'sessionUpdate': 'agent_message',
        'messageId': 'a1',
        'content': [
          {'type': 'text', 'text': 'final answer'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1'},
        },
      },
    ]) {
      reducer.apply('s', update);
    }

    final turn = presentConversation(reducer.session('s')).single;
    expect(turn.blocks, [
      isA<ShellChatParagraph>().having(
        (b) => b.text,
        'text',
        'before compaction',
      ),
      isA<ShellChatToolGroup>().having((g) => g.tools, 'tools', [
        isA<ShellChatNoticeTool>().having(
          (n) => n.notice.category,
          'category',
          'compaction_started',
        ),
      ]),
      isA<ShellChatParagraph>().having((b) => b.text, 'text', 'final answer'),
    ]);
  });

  test('notices before the next process step fold into its work group', () {
    final reducer = AcpReducer();
    for (final update in [
      {
        'sessionUpdate': 'user_message',
        'messageId': 'u1',
        'content': [
          {'type': 'text', 'text': 'run it'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1'},
        },
      },
      {
        'sessionUpdate': 'agent_message',
        'messageId': 'a0',
        'content': [
          {'type': 'text', 'text': 'before compaction'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1'},
        },
      },
      {
        'sessionUpdate': '_dwo_system_notification',
        'messageId': 'n1',
        'turnId': 'turn-1',
        'category': 'compaction_started',
        'level': 'info',
      },
      {
        'sessionUpdate': '_dwo_system_notification',
        'messageId': 'n2',
        'turnId': 'turn-1',
        'category': 'compaction_completed',
        'level': 'success',
        'data': {'compacted': true},
      },
      {
        'sessionUpdate': 'agent_thought',
        'messageId': 't1',
        'content': [
          {'type': 'text', 'text': 'after compaction'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1', 'stepId': 1},
        },
      },
      {
        'sessionUpdate': 'agent_message',
        'messageId': 'a1',
        'content': [
          {'type': 'text', 'text': 'final answer'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1', 'stepId': 1},
        },
      },
    ]) {
      reducer.apply('s', update);
    }

    final blocks = presentConversation(reducer.session('s')).single.blocks;
    expect(blocks, hasLength(3));
    expect((blocks[0] as ShellChatParagraph).text, 'before compaction');
    final group = blocks[1] as ShellChatToolGroup;
    expect(group.tools, [
      isA<ShellChatNoticeTool>().having(
        (n) => n.notice.category,
        'category',
        'compaction_started',
      ),
      isA<ShellChatNoticeTool>().having(
        (n) => n.notice.category,
        'category',
        'compaction_completed',
      ),
      isA<ShellChatThink>(),
    ]);
    expect(group.summary, '思考 1 次');
    expect((blocks[2] as ShellChatParagraph).text, 'final answer');
  });

  test('a notice between process steps joins the surrounding group', () {
    final reducer = AcpReducer();
    for (final update in [
      {
        'sessionUpdate': 'user_message',
        'messageId': 'u1',
        'content': [
          {'type': 'text', 'text': 'run it'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1'},
        },
      },
      {
        'sessionUpdate': 'agent_thought',
        'messageId': 't0',
        'content': [
          {'type': 'text', 'text': 'first'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1', 'stepId': 0},
        },
      },
      {
        'sessionUpdate': '_dwo_system_notification',
        'messageId': 'n1',
        'turnId': 'turn-1',
        'category': 'model_retrying',
        'level': 'warning',
        'data': {'retry': 1, 'maxRetries': 3},
      },
      {
        'sessionUpdate': 'agent_thought',
        'messageId': 't1',
        'content': [
          {'type': 'text', 'text': 'second'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1', 'stepId': 1},
        },
      },
      {
        'sessionUpdate': 'agent_message',
        'messageId': 'a1',
        'content': [
          {'type': 'text', 'text': 'final answer'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1', 'stepId': 1},
        },
      },
    ]) {
      reducer.apply('s', update);
    }

    final blocks = presentConversation(reducer.session('s')).single.blocks;
    expect(blocks, hasLength(2));
    final group = blocks.first as ShellChatToolGroup;
    expect(group.tools, [
      isA<ShellChatThink>(),
      isA<ShellChatNoticeTool>().having(
        (n) => n.notice.category,
        'category',
        'model_retrying',
      ),
      isA<ShellChatThink>(),
    ]);
    expect((blocks.last as ShellChatParagraph).text, 'final answer');
  });

  test('a terminal notice after a process group stays visible', () {
    final reducer = AcpReducer();
    for (final update in [
      {
        'sessionUpdate': 'user_message',
        'messageId': 'u1',
        'content': [
          {'type': 'text', 'text': 'run it'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1'},
        },
      },
      {
        'sessionUpdate': 'agent_thought',
        'messageId': 't0',
        'content': [
          {'type': 'text', 'text': 'working'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1', 'stepId': 0},
        },
      },
      {
        'sessionUpdate': '_dwo_system_notification',
        'messageId': 'n1',
        'turnId': 'turn-1',
        'category': 'model_retry_exhausted',
        'level': 'error',
        'data': {'errorKind': 'rate_limited', 'error': 'HTTP 429'},
      },
    ]) {
      reducer.apply('s', update);
    }

    final blocks = presentConversation(reducer.session('s')).single.blocks;
    expect(blocks, hasLength(2));
    expect((blocks.first as ShellChatToolGroup).tools, [isA<ShellChatThink>()]);
    expect(blocks.last, isA<ShellChatNotice>());
  });

  test('turn_failed does not duplicate an earlier terminal error', () {
    final turn = presentTranscriptTurn(
      turnId: 'turn-1',
      events: [
        {
          'payload': {
            'kind': 'user_prompt_submitted',
            'turn_id': 'turn-1',
            'message_id': 'u1',
            'content': [
              {'type': 'text', 'text': 'run it'},
            ],
          },
        },
        {
          'payload': {
            'kind': 'assistant_completed',
            'turn_id': 'turn-1',
            'message_id': 'a1',
            'thought_message_id': 't1',
            'content': 'answer',
          },
        },
        {
          'payload': {
            'kind': 'notification',
            'turn_id': 'turn-1',
            'message_id': 'n1',
            'category': 'model_retry_exhausted',
            'level': 'error',
            'data': {
              'errorKind': 'rate_limited',
              'error': 'HTTP 429 rate limit exceeded',
            },
          },
        },
        {
          'payload': {
            'kind': 'turn_failed',
            'turn_id': 'turn-1',
            'error': 'HTTP 429 rate limit exceeded',
          },
        },
      ],
    );
    expect(turn!.blocks.whereType<ShellChatNotice>().map((n) => n.category), [
      'model_retry_exhausted',
    ]);
  });

  test('stored notifications and turn failures become notices, not prose', () {
    final turn = presentTranscriptTurn(
      turnId: 'turn-1',
      events: [
        {
          'payload': {
            'kind': 'user_prompt_submitted',
            'turn_id': 'turn-1',
            'message_id': 'u1',
            'content': [
              {'type': 'text', 'text': 'run it'},
            ],
          },
        },
        {
          'payload': {
            'kind': 'assistant_completed',
            'turn_id': 'turn-1',
            'message_id': 'a1',
            'thought_message_id': 't1',
            'content': 'partial answer',
          },
        },
        {
          'payload': {
            'kind': 'turn_failed',
            'turn_id': 'turn-1',
            'error': 'HTTP 429 rate limit exceeded',
          },
        },
      ],
    )!;

    expect(turn.completed, isTrue);
    expect(turn.blocks, [
      isA<ShellChatParagraph>().having((b) => b.text, 'text', 'partial answer'),
      isA<ShellChatNotice>()
          .having((n) => n.category, 'category', 'turn_failed')
          .having((n) => n.isError, 'isError', true),
    ]);
  });

  test(
    'file operations, skip, failures, plan and Windows paths are classified',
    () {
      final reducer = AcpReducer();
      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'files',
        'title': 'file_edit',
        'status': 'completed',
        '_meta': {
          'dwo': {'recordedAtMs': 123456},
        },
        'content': [
          {
            'type': 'diff',
            'changes': [
              {'operation': 'modify', 'path': r'\\?\C:\source\a.dart'},
              {'operation': 'add', 'path': 'b.dart'},
              {
                'operation': 'move',
                'oldPath': r'\\?\C:\old.dart',
                'path': r'\\?\C:\new.dart',
              },
              {'operation': 'delete', 'path': 'c.dart', 'status': 'failed'},
              {
                'operation': 'modify',
                'path': 'ignored.dart',
                'status': 'skipped',
              },
            ],
          },
        ],
      });
      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'plan1',
        'title': 'todo',
        'status': 'completed',
        'rawInput': {'action': 'update', 'entries': []},
      });
      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'plan2',
        'title': 'todo',
        'status': 'failed',
        'rawInput': {'action': 'get'},
      });
      final group =
          presentConversation(reducer.session('s')).single.blocks.single
              as ShellChatToolGroup;
      final edits = group.tools.whereType<ShellChatEdit>().toList();
      expect(edits.map((edit) => edit.recordedAtMs), everyElement(123456));
      expect(edits.map((edit) => (edit.name, edit.path, edit.failed)), [
        ('编辑', r'C:\source\a.dart', false),
        ('新建', 'b.dart', false),
        ('移动', r'C:\old.dart → C:\new.dart', false),
        ('删除', 'c.dart', true),
      ]);
      expect(group.tools.whereType<ShellChatPlan>().map((plan) => plan.name), [
        '模型写计划',
        '模型查看了计划',
      ]);
    },
  );

  test(
    'tool timeline stays unique when a live update follows a pruned map',
    () {
      final reducer = AcpReducer();
      reducer.seed(
        's',
        const AcpSessionView(
          sessionId: 's',
          timeline: [AcpTimelineEntry('tool', 'same-tool', 'same-tool')],
        ),
      );
      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'same-tool',
        'name': 'run_task',
        'status': 'completed',
      });

      final view = reducer.session('s');
      expect(view.tools['same-tool']?.status, 'completed');
      expect(
        view.timeline.where((entry) => entry.id == 'same-tool'),
        hasLength(1),
      );
    },
  );

  test(
    'file edit stays hidden until file changes or a failure is available',
    () {
      final reducer = AcpReducer();
      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'edit-pending',
        'name': 'file_edit',
        'status': 'in_progress',
        'rawInput': {'patch': 'pending multi-file patch'},
      });
      expect(presentConversation(reducer.session('s')), isEmpty);

      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'edit-pending',
        'name': 'file_edit',
        'status': 'completed',
        'content': [
          {
            'type': 'diff',
            'changes': [
              {'operation': 'add', 'path': 'created.dart'},
            ],
          },
        ],
      });
      final edits = presentConversation(reducer.session('s')).single.blocks
          .whereType<ShellChatToolGroup>()
          .single
          .tools
          .whereType<ShellChatEdit>();
      expect(edits.single.path, 'created.dart');
    },
  );

  test(
    'partial file edit keeps applied changes and only labels failed operation',
    () {
      final reducer = AcpReducer();
      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'partial',
        'title': 'file_edit',
        'status': 'failed',
        'rawOutput': {
          'status': 'partial',
          'failed': {
            'step': 2,
            'operation': r'Update File: \\?\C:\missing.dart',
          },
          'skipped': ['Delete File: skipped.dart'],
        },
        'content': [
          {
            'type': 'diff',
            'changes': [
              {'operation': 'add', 'path': 'created.dart'},
            ],
          },
        ],
      });
      final edits =
          (presentConversation(reducer.session('s')).single.blocks.single
                  as ShellChatToolGroup)
              .tools
              .whereType<ShellChatEdit>()
              .toList();
      expect(edits.map((edit) => (edit.name, edit.path, edit.failed)), [
        ('新建', 'created.dart', false),
        ('编辑', r'C:\missing.dart', true),
      ]);
    },
  );

  test('thought chunks reuse image bytes; replacement and other sessions stay isolated', () {
    final reducer = AcpReducer();
    Map<String, Object?> userImage(List<int> bytes) => {
      'sessionUpdate': 'user_message',
      'messageId': 'u1',
      'content': [
        {'type': 'image', 'mimeType': 'image/png', 'data': base64Encode(bytes)},
      ],
    };
    reducer.apply('s1', userImage([1, 2, 3]));
    final first = presentConversation(reducer.session('s1'))
        .single
        .attachments
        .single;
    for (var i = 0; i < 1000; i++) {
      reducer.apply('s1', {
        'sessionUpdate': 'agent_thought_chunk',
        'messageId': 'a1',
        'content': {'type': 'text', 'text': 'thinking '},
      });
      final next = presentConversation(reducer.session('s1'))
          .single
          .attachments
          .single;
      expect(next.bytes, same(first.bytes));
    }
    reducer.apply('s2', userImage([4, 5, 6]));
    expect(
      presentConversation(reducer.session('s2'))
          .single
          .attachments
          .single
          .bytes,
      [4, 5, 6],
    );
    reducer.apply('s1', userImage([7, 8, 9]));
    expect(
      presentConversation(reducer.session('s1'))
          .single
          .attachments
          .single
          .bytes,
      [7, 8, 9],
    );
  });

  test(
    'ordered transcript preserves thought, answer, files and live terminal',
    () {
      final reducer = AcpReducer();
      void update(Map<String, Object?> value) => reducer.apply('s1', value);
      update({
        'sessionUpdate': 'user_message',
        'messageId': 'u1',
        'content': [
          {'type': 'text', 'text': '做这件事'},
        ],
      });
      update({
        'sessionUpdate': 'agent_thought_chunk',
        'messageId': 'a1',
        'content': {'type': 'text', 'text': '考虑修改'},
      });
      update({
        'sessionUpdate': 'agent_message_chunk',
        'messageId': 'a1',
        'content': {'type': 'text', 'text': '开始修改'},
      });
      update({
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'edit',
        'title': 'file_edit',
        'content': [
          {
            'type': 'diff',
            'changes': [
              {'operation': 'modify', 'path': 'a.dart'},
              {'operation': 'add', 'path': 'b.dart'},
            ],
            'patch': {
              'format': 'git_patch',
              'text':
                  'diff --git a/a.dart b/a.dart\n--- a/a.dart\n+++ b/a.dart\n-old\n+new\n'
                  'diff --git a/b.dart b/b.dart\n--- /dev/null\n+++ b/b.dart\n+created\n',
            },
          },
        ],
      });
      update({
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'run',
        'title': 'run_task',
        'status': 'in_progress',
        'content': [
          {'type': 'terminal', 'terminalId': 'term'},
        ],
      });
      update({
        'sessionUpdate': 'terminal_update',
        'terminalId': 'term',
        'command': 'build',
      });
      update({
        'sessionUpdate': 'terminal_output_chunk',
        'terminalId': 'term',
        'data': base64Encode(utf8.encode('first\n')),
      });
      final first = presentConversation(reducer.session('s1'));
      expect(first.single.question, '做这件事');
      expect(
        (first.single.blocks.first as ShellChatToolGroup).tools.single,
        isA<ShellChatThink>(),
      );
      expect((first.single.blocks[1] as ShellChatParagraph).text, '开始修改');
      final tools = (first.single.blocks.last as ShellChatToolGroup).tools;
      expect(tools.whereType<ShellChatEdit>().map((f) => f.path), [
        'a.dart',
        'b.dart',
      ]);
      expect(
        tools.whereType<ShellChatEdit>().first.diff.map((l) => l.text),
        isNot(contains('created')),
      );
      expect(tools.whereType<ShellChatRun>().single.running, true);
      update({
        'sessionUpdate': 'terminal_output_chunk',
        'terminalId': 'term',
        'data': base64Encode(utf8.encode('second\n')),
      });
      update({
        'sessionUpdate': 'terminal_update',
        'terminalId': 'term',
        'exitStatus': {'exitCode': 0},
      });
      final finalTools =
          (presentConversation(reducer.session('s1')).single.blocks.last
                  as ShellChatToolGroup)
              .tools;
      final run = finalTools.whereType<ShellChatRun>().single;
      expect(run.output.map((line) => line.text), ['first', 'second']);
      expect(run.running, false);
      expect(run.exitCode, 0);
    },
  );

  test(
    'completed live terminal retains output while history keeps ten lines',
    () {
      final reducer = AcpReducer();
      void update(Map<String, Object?> value) => reducer.apply('s', value);
      update({
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'run',
        'title': 'run_task',
        'status': 'in_progress',
        'rawInput': {'cmd': 'seq 15'},
        'content': [
          {'type': 'terminal', 'terminalId': 'term'},
        ],
      });
      update({
        'sessionUpdate': 'terminal_update',
        'terminalId': 'term',
        'command': 'seq 15',
      });
      update({
        'sessionUpdate': 'terminal_output_chunk',
        'terminalId': 'term',
        'data': base64Encode(
          utf8.encode([for (var i = 1; i <= 15; i++) 'line $i'].join('\n')),
        ),
      });
      final live =
          (presentConversation(reducer.session('s')).single.blocks.single
                  as ShellChatToolGroup)
              .tools
              .whereType<ShellChatRun>()
              .single;
      expect(live.running, true);
      expect(live.output, hasLength(15));

      update({
        'sessionUpdate': 'terminal_update',
        'terminalId': 'term',
        'exitStatus': {'exitCode': 0},
      });
      final completed =
          (presentConversation(reducer.session('s')).single.blocks.single
                  as ShellChatToolGroup)
              .tools
              .whereType<ShellChatRun>()
              .single;
      expect(completed.running, false);
      expect(completed.output.map((line) => line.text), [
        for (var i = 1; i <= 15; i++) 'line $i',
      ]);
      final historical =
          (presentConversation(
                    reducer.session('s'),
                    historical: true,
                  ).single.blocks.single
                  as ShellChatToolGroup)
              .tools
              .whereType<ShellChatRun>()
              .single;
      expect(historical.output.map((line) => line.text), [
        for (var i = 6; i <= 15; i++) 'line $i',
      ]);
    },
  );

  test('diff shows only changed code with hunk line numbers and exact file matching', () {
    final reducer = AcpReducer();
    reducer.apply('s', {
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'edit',
      'status': 'completed',
      'content': [
        {
          'type': 'diff',
          'changes': [
            {'path': 'src/b/same.dart'},
            {'path': 'src/a/same.dart'},
          ],
          'patch': {
            'text':
                'diff --git a/src/a/same.dart b/src/a/same.dart\n'
                'index 111..222 100644\n--- a/src/a/same.dart\n+++ b/src/a/same.dart\n'
                '@@ -10,3 +20,3 @@ function header\n context\n-old\n+new\n tail\n'
                'diff --git a/src/b/same.dart b/src/b/same.dart\n'
                '--- a/src/b/same.dart\n+++ b/src/b/same.dart\n'
                '@@ -1,2 +1,2 @@\n--- literal code\n+++ literal code\n context\n'
                '\\ No newline at end of file\n',
          },
        },
      ],
    });
    final edits =
        (presentConversation(reducer.session('s')).single.blocks.single
                as ShellChatToolGroup)
            .tools
            .cast<ShellChatEdit>();
    expect(edits.first.diff.map((line) => line.text), [
      '-- literal code',
      '++ literal code',
    ]);
    expect(edits.last.diff.map((line) => line.text), ['old', 'new']);
    expect(edits.last.diff.map((line) => (line.oldLine, line.newLine)), [
      (11, null),
      (null, 21),
    ]);
    expect(
      edits
          .expand((edit) => edit.diff)
          .any((line) => line.kind == ShellChatDiffKind.context),
      isFalse,
    );
  });

  group('step ordering', () {
    void apply(AcpReducer reducer, Map<String, Object?> update) =>
        reducer.apply('s', update);

    Map<String, Object?> message(
      String role,
      String id,
      String text, {
      required int step,
    }) => {
      'sessionUpdate': role,
      'messageId': id,
      'content': [
        {'type': 'text', 'text': text},
      ],
      '_meta': {
        'dwo': {'turnId': 'turn-1', 'stepId': step},
      },
    };

    test('a thought that arrives after its answer still renders above it', () {
      final reducer = AcpReducer();
      apply(reducer, {'sessionUpdate': 'state_update', 'state': 'running'});
      apply(reducer, {
        'sessionUpdate': 'user_message',
        'messageId': 'q',
        'content': [
          {'type': 'text', 'text': 'hello'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1'},
        },
      });
      // An attached client receives the step snapshot answer-first; the block
      // order must not depend on which frame happened to arrive first.
      apply(reducer, message('agent_message', 'a0', '在的', step: 0));
      apply(reducer, message('agent_thought', 't0', 'thinking', step: 0));

      final blocks = presentConversation(reducer.session('s')).single.blocks;
      expect(blocks.first, isA<ShellChatToolGroup>());
      expect(
        (blocks.first as ShellChatToolGroup).tools.single,
        isA<ShellChatThink>(),
      );
      expect((blocks.last as ShellChatParagraph).text, '在的');
    });

    test('hosted search renders before the answer it informed', () {
      final reducer = AcpReducer();
      apply(reducer, {'sessionUpdate': 'state_update', 'state': 'running'});
      apply(reducer, {
        'sessionUpdate': 'user_message',
        'messageId': 'q',
        'content': [
          {'type': 'text', 'text': 'hello'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1'},
        },
      });
      // The answer arrives first in this snapshot; the hosted call and its
      // thought must still be placed before it.
      apply(reducer, message('agent_message', 'a0', 'answer', step: 0));
      apply(reducer, {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'ws0',
        'title': 'web_search',
        'status': 'completed',
        'rawInput': {'type': 'web_search_call', 'id': 'ws0'},
        '_meta': {
          'dwo': {'turnId': 'turn-1', 'stepId': 0},
        },
      });
      apply(reducer, message('agent_thought', 't0', 'searching', step: 0));

      final blocks = presentConversation(reducer.session('s')).single.blocks;
      expect(blocks, hasLength(2));
      final work = blocks.first as ShellChatToolGroup;
      expect(work.tools, hasLength(2));
      expect(work.tools.first, isA<ShellChatThink>());
      expect(
        work.tools.last,
        isA<ShellChatActivity>().having((a) => a.title, 'title', '远端调用'),
      );
      expect((blocks.last as ShellChatParagraph).text, 'answer');
    });

    test('replayed hosted search stays before its answer', () {
      final turn = presentTranscriptTurn(
        turnId: 'turn-1',
        events: [
          {
            'payload': {
              'kind': 'user_prompt_submitted',
              'turn_id': 'turn-1',
              'message_id': 'q',
              'content': [
                {'type': 'text', 'text': 'hello'},
              ],
            },
          },
          {
            'payload': {
              'kind': 'assistant_completed',
              'turn_id': 'turn-1',
              'message_id': 'a0',
              'thought_message_id': 't0',
              'content': 'answer',
              'reasoning': 'searching',
              'step_id': 0,
              'tool_calls': [
                {
                  'tool_call_id': 'ws0',
                  'tool_name': 'web_search',
                  'status': 'completed',
                  'raw_input': {'type': 'web_search_call', 'id': 'ws0'},
                },
              ],
            },
          },
          {
            'payload': {
              'kind': 'tool_completed',
              'turn_id': 'turn-1',
              'step_id': 0,
              'result': {
                'tool_call_id': 'ws0',
                'output': {'status': 'completed'},
              },
            },
          },
          {
            'payload': {'kind': 'turn_completed', 'turn_id': 'turn-1'},
          },
        ],
      )!;

      expect(turn.blocks, hasLength(2));
      final work = turn.blocks.first as ShellChatToolGroup;
      expect(work.tools, hasLength(2));
      expect(work.tools.first, isA<ShellChatThink>());
      expect(
        work.tools.last,
        isA<ShellChatActivity>().having((a) => a.title, 'title', '远端调用'),
      );
      expect((turn.blocks.last as ShellChatParagraph).text, 'answer');
    });

    test('steps without an answer stay in one work group', () {
      final reducer = AcpReducer();
      apply(reducer, {'sessionUpdate': 'state_update', 'state': 'running'});
      apply(reducer, {
        'sessionUpdate': 'user_message',
        'messageId': 'q',
        'content': [
          {'type': 'text', 'text': 'hello'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1'},
        },
      });
      for (final (step, id) in [(0, 'ws0'), (1, 'ws1')]) {
        apply(
          reducer,
          message('agent_thought', 't$step', 'step $step', step: step),
        );
        apply(reducer, {
          'sessionUpdate': 'tool_call_update',
          'toolCallId': id,
          'title': 'web_search',
          'status': 'completed',
          'rawInput': {'type': 'web_search_call', 'id': id},
          '_meta': {
            'dwo': {'turnId': 'turn-1', 'stepId': step},
          },
        });
      }

      final blocks = presentConversation(reducer.session('s')).single.blocks;
      expect(blocks, hasLength(1));
      final work = blocks.single as ShellChatToolGroup;
      expect(work.tools, hasLength(4));
      expect((work.tools[0] as ShellChatThink).body, 'step 0');
      expect(work.tools[1], isA<ShellChatActivity>());
      expect((work.tools[2] as ShellChatThink).body, 'step 1');
      expect(work.tools[3], isA<ShellChatActivity>());
    });

    for (final replay in [false, true]) {
      test('hosted searches retain their text positions (replay=$replay)', () {
        final calls = [
          for (final (id, offset) in [('ws1', 4), ('ws2', 4), ('ws3', 6)])
            {
              'tool_call_id': id,
              'tool_name': 'web_search',
              'status': 'completed',
              'raw_input': {
                'type': 'web_search_call',
                'id': id,
                '_dwo_text_offset': offset,
              },
            },
        ];
        late ShellChatTurn turn;
        if (replay) {
          turn = presentTranscriptTurn(
            turnId: 'turn-1',
            events: [
              {
                'payload': {
                  'kind': 'assistant_completed',
                  'turn_id': 'turn-1',
                  'message_id': 'a0',
                  'content': '先查🔎再查结论',
                  'step_id': 0,
                  'tool_calls': calls,
                },
              },
            ],
          )!;
        } else {
          final reducer = AcpReducer();
          apply(reducer, message('agent_message', 'a0', '先查🔎再查结论', step: 0));
          for (final call in calls) {
            apply(reducer, {
              'sessionUpdate': 'tool_call_update',
              'toolCallId': call['tool_call_id'],
              'title': call['tool_name'],
              'status': 'completed',
              'rawInput': call['raw_input'],
              '_meta': {
                'dwo': {'turnId': 'turn-1', 'stepId': 0},
              },
            });
          }
          turn = presentConversation(reducer.session('s')).single;
        }
        expect(turn.blocks, hasLength(5));
        expect((turn.blocks[0] as ShellChatParagraph).text, '先查🔎');
        expect((turn.blocks[1] as ShellChatToolGroup).tools, hasLength(2));
        expect((turn.blocks[2] as ShellChatParagraph).text, '再查');
        expect((turn.blocks[3] as ShellChatToolGroup).tools, hasLength(1));
        expect((turn.blocks[4] as ShellChatParagraph).text, '结论');
        expect((turn.blocks[0] as ShellChatParagraph).forkable, isFalse);
      });
    }

    for (final replay in [false, true]) {
      test(
        'hosted searches interleave inside reasoning by _dwo_reasoning_offset (replay=$replay)',
        () {
          const fullReasoning = '第一段思考🔎\n\n第二段思考\n\n第三段思考';
          final calls = [
            {
              'tool_call_id': 'ws1',
              'tool_name': 'deepseek_web_search',
              'status': 'completed',
              'raw_input': {
                'type': 'web_search_call',
                'id': 'ws1',
                'kind': 'deep_search',
                'action': {
                  'type': 'search',
                  'queries': ['DeepSeek V4'],
                },
                '_dwo_text_offset': 0,
                '_dwo_reasoning_offset': 7,
              },
            },
            {
              'tool_call_id': 'ws2',
              'tool_name': 'deepseek_read_url',
              'status': 'completed',
              'raw_input': {
                'type': 'web_search_call',
                'id': 'ws2',
                'kind': 'read_link',
                'action': {
                  'type': 'read_link',
                  'url': 'https://api-docs.deepseek.com',
                },
                '_dwo_text_offset': 0,
                '_dwo_reasoning_offset': 14,
              },
            },
          ];
          late ShellChatTurn turn;
          if (replay) {
            turn = presentTranscriptTurn(
              turnId: 'turn-1',
              events: [
                {
                  'payload': {
                    'kind': 'assistant_completed',
                    'turn_id': 'turn-1',
                    'message_id': 'a0',
                    'thought_message_id': 't0',
                    'reasoning': fullReasoning,
                    'content': '最终结论',
                    'step_id': 0,
                    'tool_calls': calls,
                  },
                },
              ],
            )!;
          } else {
            final reducer = AcpReducer();
            apply(
              reducer,
              message('agent_thought', 't0', fullReasoning, step: 0),
            );
            for (final call in calls) {
              apply(reducer, {
                'sessionUpdate': 'tool_call_update',
                'toolCallId': call['tool_call_id'],
                'name': call['tool_name'],
                'title': call['tool_name'],
                'status': call['status'],
                'rawInput': call['raw_input'],
                '_meta': {
                  'dwo': {'turnId': 'turn-1', 'stepId': 0},
                },
              });
            }
            apply(reducer, message('agent_message', 'a0', '最终结论', step: 0));
            turn = presentConversation(reducer.session('s')).single;
          }
          expect(turn.blocks, hasLength(2));
          final work = turn.blocks[0] as ShellChatToolGroup;
          expect(work.tools, hasLength(5));
          expect((work.tools[0] as ShellChatThink).body, '第一段思考🔎');
          expect(
            (work.tools[1] as ShellChatActivity).target,
            'deepseek_web_search',
          );
          expect((work.tools[2] as ShellChatThink).body, '第二段思考');
          expect(
            (work.tools[3] as ShellChatActivity).target,
            'deepseek_read_url',
          );
          expect((work.tools[4] as ShellChatThink).body, '第三段思考');
          expect((turn.blocks[1] as ShellChatParagraph).text, '最终结论');
        },
      );
    }

    test('streaming hosted search before second thought keeps only tail thinking live', () {
      final reducer = AcpReducer();
      apply(reducer, {'sessionUpdate': 'state_update', 'state': 'running'});
      apply(reducer, {
        'sessionUpdate': 'agent_thought_chunk',
        'messageId': 't0',
        'content': {'type': 'text', 'text': '先想一下'},
        '_meta': {
          'dwo': {'turnId': 'turn-1', 'stepId': 0},
        },
      });
      apply(reducer, {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'ws1',
        'name': 'deepseek_web_search',
        'title': 'deepseek_web_search',
        'status': 'completed',
        'rawInput': {
          'type': 'web_search_call',
          'id': 'ws1',
          '_dwo_text_offset': 0,
          '_dwo_reasoning_offset': 4,
        },
        '_meta': {
          'dwo': {'turnId': 'turn-1', 'stepId': 0},
        },
      });
      apply(reducer, {
        'sessionUpdate': 'agent_thought_chunk',
        'messageId': 't0',
        'content': {'type': 'text', 'text': '\n\n搜完继续想'},
        '_meta': {
          'dwo': {'turnId': 'turn-1', 'stepId': 0},
        },
      });
      final work =
          presentConversation(reducer.session('s')).single.blocks.single
              as ShellChatToolGroup;
      expect(work.tools, hasLength(3));
      final first = work.tools[0] as ShellChatThink;
      final tail = work.tools[2] as ShellChatThink;
      expect(first.body, '先想一下');
      expect(first.running, isFalse);
      expect(work.tools[1], isA<ShellChatActivity>());
      expect(tail.body, '搜完继续想');
      expect(tail.running, isTrue);
    });

    test(
      'hosted search with _dwo_reasoning_offset 0 precedes initial thought',
      () {
        final reducer = AcpReducer();
        apply(reducer, message('agent_thought', 't0', '看结果再想', step: 0));
        apply(reducer, {
          'sessionUpdate': 'tool_call_update',
          'toolCallId': 'ws0',
          'name': 'deepseek_web_search',
          'title': 'deepseek_web_search',
          'status': 'completed',
          'rawInput': {
            'type': 'web_search_call',
            'id': 'ws0',
            '_dwo_text_offset': 0,
            '_dwo_reasoning_offset': 0,
          },
          '_meta': {
            'dwo': {'turnId': 'turn-1', 'stepId': 0},
          },
        });
        final work =
            presentConversation(reducer.session('s')).single.blocks.single
                as ShellChatToolGroup;
        expect(work.tools, hasLength(2));
        expect(work.tools[0], isA<ShellChatActivity>());
        expect((work.tools[1] as ShellChatThink).body, '看结果再想');
      },
    );

    test('a local plan tool follows the text that requested it on replay', () {
      final turn = presentTranscriptTurn(
        turnId: 'turn-1',
        events: [
          {
            'payload': {
              'kind': 'assistant_completed',
              'turn_id': 'turn-1',
              'message_id': 'a0',
              'thought_message_id': 't0',
              'content': '我按这个流程改。',
              'step_id': 0,
            },
          },
          {
            'payload': {
              'kind': 'tool_started',
              'turn_id': 'turn-1',
              'step_id': 0,
              'call': {
                'tool_call_id': 'plan0',
                'tool_name': 'todo',
                'status': 'in_progress',
                'raw_input': {'action': 'update'},
              },
            },
          },
        ],
      )!;

      expect(turn.blocks, hasLength(2));
      expect((turn.blocks.first as ShellChatParagraph).text, '我按这个流程改。');
      final plan = (turn.blocks.last as ShellChatToolGroup).tools.single;
      expect(plan, isA<ShellChatPlan>());
    });

    test(
      'a live plan update stays after its text and before the next reply',
      () {
        final reducer = AcpReducer();
        apply(reducer, message('agent_message', 'a1', '我按这个流程改。', step: 1));
        apply(reducer, message('agent_message', 'a2', '已完成。', step: 2));
        apply(reducer, {
          'sessionUpdate': 'tool_call_update',
          'toolCallId': 'plan1',
          'title': 'todo',
          'status': 'completed',
          'rawInput': {'action': 'update'},
          '_meta': {
            'dwo': {'turnId': 'turn-1', 'stepId': 1},
          },
        });

        final blocks = presentConversation(reducer.session('s')).single.blocks;
        expect(blocks, hasLength(3));
        expect((blocks[0] as ShellChatParagraph).text, '我按这个流程改。');
        expect(
          (blocks[1] as ShellChatToolGroup).tools.single,
          isA<ShellChatPlan>(),
        );
        expect((blocks[2] as ShellChatParagraph).text, '已完成。');
      },
    );

    test('invisible answer markers do not split consecutive work groups', () {
      final reducer = AcpReducer();
      apply(reducer, {'sessionUpdate': 'state_update', 'state': 'running'});
      apply(reducer, {
        'sessionUpdate': 'user_message',
        'messageId': 'q',
        'content': [
          {'type': 'text', 'text': 'hello'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1'},
        },
      });
      for (final (step, id) in [(0, 'run0'), (1, 'run1')]) {
        apply(
          reducer,
          message('agent_thought', 't$step', 'step $step', step: step),
        );
        apply(reducer, {
          'sessionUpdate': 'tool_call_update',
          'toolCallId': id,
          'title': 'run_task',
          'status': 'completed',
          'rawInput': {'cmd': 'echo $step'},
          'rawOutput': {'exit_code': 0},
          '_meta': {
            'dwo': {'turnId': 'turn-1', 'stepId': step},
          },
        });
        if (step == 0) {
          apply(
            reducer,
            message('agent_message', 'marker', '\u200B', step: step),
          );
        }
      }

      final blocks = presentConversation(reducer.session('s')).single.blocks;
      expect(blocks, hasLength(1));
      final work = blocks.single as ShellChatToolGroup;
      expect(work.tools.whereType<ShellChatThink>(), hasLength(2));
      expect(work.tools.whereType<ShellChatRun>(), hasLength(2));
    });

    test('each step keeps its thinking above its own answer', () {
      final reducer = AcpReducer();
      apply(reducer, {'sessionUpdate': 'state_update', 'state': 'running'});
      apply(reducer, {
        'sessionUpdate': 'user_message',
        'messageId': 'q',
        'content': [
          {'type': 'text', 'text': 'hello'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1'},
        },
      });
      apply(reducer, message('agent_thought', 't0', 'first thought', step: 0));
      apply(reducer, message('agent_message', 'a0', 'first answer', step: 0));
      // Steering lands before the step it steers into.
      apply(reducer, {
        'sessionUpdate': 'user_message',
        'messageId': 'steer',
        'content': [
          {'type': 'text', 'text': 'remember these rules'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1', 'beforeStep': 1},
        },
      });
      apply(reducer, message('agent_message', 'a1', 'second answer', step: 1));
      apply(reducer, message('agent_thought', 't1', 'second thought', step: 1));

      final blocks = presentConversation(reducer.session('s')).single.blocks;
      expect(blocks, hasLength(5));
      expect(
        ((blocks[0] as ShellChatToolGroup).tools.single as ShellChatThink).body,
        'first thought',
      );
      expect((blocks[1] as ShellChatParagraph).text, 'first answer');
      expect((blocks[2] as ShellChatUserMessage).text, 'remember these rules');
      expect(
        ((blocks[3] as ShellChatToolGroup).tools.single as ShellChatThink).body,
        'second thought',
      );
      expect((blocks[4] as ShellChatParagraph).text, 'second answer');
    });

    test('a late interrupted notice keeps its original step', () {
      final reducer = AcpReducer();
      apply(reducer, {'sessionUpdate': 'state_update', 'state': 'running'});
      apply(reducer, {
        'sessionUpdate': 'user_message',
        'messageId': 'q',
        'content': [
          {'type': 'text', 'text': 'hello'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1'},
        },
      });
      apply(reducer, message('agent_thought', 't0', 'first thought', step: 0));
      apply(reducer, message('agent_thought', 't1', 'second thought', step: 1));

      // A replayed interruption may arrive after a later step, but still
      // belongs beside the thought from the step it interrupted.
      apply(reducer, {
        'sessionUpdate': 'agent_message',
        'messageId': 'interrupted',
        'content': [
          {'type': 'text', 'text': 'interrupted response'},
        ],
        '_meta': {
          'dwo': {
            'kind': 'system_notification',
            'category': 'interrupted_attempt',
            'level': 'warning',
            'turnId': 'turn-1',
            'stepId': 0,
          },
        },
      });

      final view = reducer.session('s');
      expect(view.systemEvents['interrupted']?.step, 0);
      final blocks = presentConversation(view).single.blocks;
      expect(blocks, hasLength(1));
      final tools = (blocks.single as ShellChatToolGroup).tools;
      expect(tools, [
        isA<ShellChatThink>().having(
          (think) => think.body,
          'body',
          'first thought',
        ),
        isA<ShellChatNoticeTool>().having(
          (notice) => notice.notice.category,
          'category',
          'interrupted_attempt',
        ),
        isA<ShellChatThink>().having(
          (think) => think.body,
          'body',
          'second thought',
        ),
      ]);
    });

    test('replayed turns stamp steps so old windows keep their pairing', () {
      final turn = presentTranscriptTurn(
        turnId: 'turn-1',
        events: [
          {
            'payload': {
              'kind': 'user_prompt_submitted',
              'turn_id': 'turn-1',
              'message_id': 'q',
              'content': [
                {'type': 'text', 'text': 'hello'},
              ],
            },
          },
          {
            'payload': {
              'kind': 'assistant_completed',
              'turn_id': 'turn-1',
              'message_id': 'a0',
              'thought_message_id': 't0',
              'content': 'first answer',
              'reasoning': 'first thought',
              'tool_calls': const [],
            },
          },
          {
            'payload': {
              'kind': 'assistant_completed',
              'turn_id': 'turn-1',
              'message_id': 'a1',
              'thought_message_id': 't1',
              'content': 'second answer',
              'reasoning': 'second thought',
              'tool_calls': const [],
            },
          },
          {
            'payload': {'kind': 'turn_completed', 'turn_id': 'turn-1'},
          },
        ],
      )!;
      expect(turn.blocks, hasLength(4));
      expect(
        ((turn.blocks[0] as ShellChatToolGroup).tools.single as ShellChatThink)
            .body,
        'first thought',
      );
      expect((turn.blocks[1] as ShellChatParagraph).text, 'first answer');
      expect(
        ((turn.blocks[2] as ShellChatToolGroup).tools.single as ShellChatThink)
            .body,
        'second thought',
      );
      expect((turn.blocks[3] as ShellChatParagraph).text, 'second answer');
    });
  });

  test('thought snapshot ends the preview while session remains running', () {
    final reducer = AcpReducer();
    reducer.apply('s', {'sessionUpdate': 'state_update', 'state': 'running'});
    ShellChatThink thought() =>
        (presentConversation(reducer.session('s')).single.blocks.first
                    as ShellChatToolGroup)
                .tools
                .first
            as ShellChatThink;
    reducer.apply('s', {
      'sessionUpdate': 'agent_thought_chunk',
      'messageId': 'a',
      'content': {'type': 'text', 'text': '**thinking**'},
    });
    expect(thought().running, isTrue);
    reducer.apply('s', {
      'sessionUpdate': 'agent_thought',
      'messageId': 'a',
      'content': [
        {'type': 'text', 'text': '**done**'},
      ],
    });
    expect(reducer.session('s').state, 'running');
    expect(thought().running, isFalse);
    expect(thought().body, '**done**');
    reducer.apply('s', {
      'sessionUpdate': 'agent_thought_chunk',
      'messageId': 'b',
      'content': {'type': 'text', 'text': 'next'},
    });
    reducer.apply('s', {
      'sessionUpdate': 'agent_message_chunk',
      'messageId': 'b',
      'content': {'type': 'text', 'text': 'answer'},
    });
    expect(reducer.session('s').activeThoughtKey, isNull);
  });

  test('streamed thoughts are retained as reusable pages', () {
    final reducer = AcpReducer();
    final expected = StringBuffer();
    for (var i = 0; i < 100; i++) {
      final delta = 'reasoning $i ${'detail ' * 12}\n';
      expected.write(delta);
      reducer.apply('s', {
        'sessionUpdate': 'agent_thought_chunk',
        'messageId': 'thought',
        'content': {'type': 'text', 'text': delta},
      });
    }

    final message = reducer.session('s').messages.values.single;
    final document = message.thoughtDocument!;
    expect(
      message.content,
      isEmpty,
      reason: 'the page store owns thought text',
    );
    expect(document.pageCount, greaterThan(1));
    expect(
      [for (var i = 0; i < document.pageCount; i++) document.pageAt(i)].join(),
      expected.toString(),
    );

    final thought =
        (presentConversation(reducer.session('s')).single.blocks
                .whereType<ShellChatToolGroup>()
                .single
                .tools
                .single)
            as ShellChatThink;
    expect(thought.hasPagedBody, isTrue);
    expect(thought.bodyPageCount, document.pageCount);
    expect(thought.bodyPageAt(0), document.pageAt(0));
  });

  test('a stale active thought behind a later answer is not live', () {
    AcpSessionView view(String activeThoughtKey, {bool withAnswer = true}) =>
        AcpSessionView(
          sessionId: 's',
          state: 'running',
          activeThoughtKey: activeThoughtKey,
          timeline: [
            const AcpTimelineEntry('message', 'u', 'u'),
            const AcpTimelineEntry('message', 'thought', 'thought'),
            if (withAnswer)
              const AcpTimelineEntry('message', 'answer', 'answer'),
          ],
          messages: {
            'u': const AcpMessage('u', 'user_message', [
              {'type': 'text', 'text': 'question'},
            ], {}),
            'thought': const AcpMessage('thought', 'agent_thought', [
              {'type': 'text', 'text': 'thinking'},
            ], {}),
            if (withAnswer)
              'answer': const AcpMessage('answer', 'agent_message', [
                {'type': 'text', 'text': 'answer'},
              ], {}),
          },
        );

    ShellChatThink thought(AcpSessionView value) =>
        (presentConversation(value).single.blocks.first as ShellChatToolGroup)
            .tools
            .whereType<ShellChatThink>()
            .single;

    expect(thought(view('thought')).running, isFalse);
    expect(
      thought(view('thought', withAnswer: false)).running,
      isTrue,
      reason: 'a thought that is still the last non-user item is live',
    );
  });

  test('late thought chunk cannot reopen a preview after the answer', () {
    final reducer = AcpReducer();
    reducer.apply('s', {'sessionUpdate': 'state_update', 'state': 'running'});
    reducer.apply('s', {
      'sessionUpdate': 'user_message',
      'messageId': 'question',
      'content': [
        {'type': 'text', 'text': 'question'},
      ],
    });
    reducer.apply('s', {
      'sessionUpdate': 'agent_thought_chunk',
      'messageId': 'thought',
      'content': {'type': 'text', 'text': 'thinking'},
    });
    reducer.apply('s', {
      'sessionUpdate': 'agent_message',
      'messageId': 'answer',
      'content': [
        {'type': 'text', 'text': 'visible answer'},
      ],
    });

    // A late streamed frame can set the reducer marker again after a restored
    // snapshot already contains the answer. Timeline order must win over it.
    reducer.apply('s', {
      'sessionUpdate': 'agent_thought_chunk',
      'messageId': 'thought',
      'content': {'type': 'text', 'text': ' late frame'},
    });

    final view = reducer.session('s');
    expect(view.activeThoughtKey, isNotNull);
    final turns = presentConversation(view);
    final thought = turns.single.blocks
        .whereType<ShellChatToolGroup>()
        .expand((group) => group.tools)
        .whereType<ShellChatThink>()
        .single;

    expect(
      turns.single.blocks.whereType<ShellChatParagraph>().single.text,
      'visible answer',
    );
    expect(thought.running, isFalse);
  });

  test('remote attachments embed text and reject binary instead of leaking local paths', () async {
    final result = await promptBlocks('/skill review', [
      ShellAttachment(
        id: 'a',
        kind: ShellAttachmentKind.file,
        name: 'note.txt',
        bytes: Uint8List.fromList(utf8.encode('test note')),
      ),
    ], remote: true);
    expect(result.first['text'], '/skill review');
    expect((result[1]['resource'] as Map)['text'], 'test note');
    await expectLater(
      promptBlocks('', [
        ShellAttachment(
          id: 'b',
          kind: ShellAttachmentKind.file,
          name: 'binary',
          bytes: Uint8List.fromList([0, 255]),
        ),
      ], remote: true),
      throwsStateError,
    );
  });

  test(
    'pending permission callback uses server request, not local-only status',
    () async {
      final reducer = AcpReducer();
      final permission = AcpPermission.fromWire('permission-1', 's1', {
        'title': 'write a file',
        'options': [
          {'kind': 'allow_once', 'optionId': 'once'},
        ],
      });
      reducer.addPermission(permission);
      bool? allowed;
      final turns = presentConversation(
        reducer.session('s1'),
        onPermission: (request, allow) async {
          expect(request.id, 'permission-1');
          allowed = allow;
        },
      );
      final approval =
          (turns.single.blocks.single as ShellChatToolGroup).tools.single
              as ShellChatApproval;
      await approval.onRespond!(true);
      expect(allowed, true);
    },
  );

  test('each terminal poll keeps its chronological reference without a second run', () {
    final reducer = AcpReducer();
    void update(Map<String, Object?> value) => reducer.apply('s1', value);
    update({
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'run',
      'title': 'run_task',
      'status': 'completed',
      'content': [
        {'type': 'terminal', 'terminalId': 'term'},
      ],
      'rawInput': {'cmd': 'grep -rn Project lib'},
      'rawOutput': {
        'task_id': 'term',
        'terminal_id': 'term',
        'status': 'running',
      },
    });
    update({
      'sessionUpdate': 'terminal_update',
      'terminalId': 'term',
      'command': 'grep -rn Project lib',
    });
    for (final poll in ['poll1', 'poll2', 'poll3']) {
      update({
        'sessionUpdate': 'tool_call_update',
        'toolCallId': poll,
        'title': 'manage_task',
        'status': 'completed',
        'content': [
          {'type': 'terminal', 'terminalId': 'term'},
        ],
        'rawInput': {'action': 'check', 'task_id': 'term', 'wait_sec': 10},
        'rawOutput': {
          'task_id': 'term',
          'terminal_id': 'term',
          'status': 'running',
        },
      });
    }
    final group =
        presentConversation(reducer.session('s1')).single.blocks.single
            as ShellChatToolGroup;
    final runs = group.tools.whereType<ShellChatRun>().toList();
    expect(runs, hasLength(1));
    expect(runs.single.terminalId, 'term');
    expect(runs.single.running, true);
    expect(group.tools.whereType<ShellChatTerminalRef>(), hasLength(3));
    // 摘要只认真实命令一次，同时把反复查看记清楚。
    expect(group.summary, '运行 1 条命令，查看终端 3 次');
    update({
      'sessionUpdate': 'terminal_update',
      'terminalId': 'term',
      'exitStatus': {'exitCode': 0},
    });
    final settled =
        (presentConversation(reducer.session('s1')).single.blocks.single
                as ShellChatToolGroup)
            .tools;
    expect(settled.whereType<ShellChatRun>().single.running, false);
    expect(settled.whereType<ShellChatTerminalRef>(), hasLength(3));
    final oldReferences = group.tools
        .whereType<ShellChatTerminalRef>()
        .toList();
    final nextReferences = settled.whereType<ShellChatTerminalRef>().toList();
    for (var i = 0; i < oldReferences.length; i++) {
      expect(
        nextReferences[i],
        same(oldReferences[i]),
        reason:
            'Changing terminal output/status does not rebuild historical polls',
      );
    }
  });

  test('replay keeps poll / input / kill verbs from assistant tool_calls', () {
    Map<String, Object?> event(String kind, Map<String, Object?> payload) => {
      'payload': {'kind': kind, 'turn_id': 'turn-1', ...payload},
    };
    Map<String, Object?> call(
      String id,
      String name,
      Map<String, Object?> rawInput,
    ) => {
      'tool_call_id': id,
      'tool_name': name,
      'status': 'pending',
      'raw_input': rawInput,
    };
    Map<String, Object?> completed(String id, String name, String status) =>
        event('tool_completed', {
          'result': {
            'tool_call_id': id,
            'tool_name': name,
            'output': {
              'task_id': 'term',
              'terminal_id': 'term',
              'command': 'flutter build windows --release',
              'status': status,
            },
          },
        });
    final events = [
      event('assistant_completed', {
        'tool_calls': [
          call('run', 'run_task', {
            'cmd': 'flutter build windows --release',
            'wait_sec': 240,
          }),
        ],
      }),
      event('terminal_opened', {
        'tool_call_id': 'run',
        'terminal_id': 'term',
        'command': 'flutter build windows --release',
      }),
      completed('run', 'run_task', 'running'),
      event('assistant_completed', {
        'tool_calls': [
          call('poll', 'manage_task', {
            'action': 'check',
            'task_id': 'term',
            'wait_sec': 240,
          }),
        ],
      }),
      completed('poll', 'manage_task', 'running'),
      event('assistant_completed', {
        'tool_calls': [
          call('input', 'manage_task', {
            'action': 'input',
            'task_id': 'term',
            'input': 'y\n',
          }),
        ],
      }),
      completed('input', 'manage_task', 'running'),
      event('assistant_completed', {
        'tool_calls': [
          call('kill', 'manage_task', {'action': 'kill', 'task_id': 'term'}),
        ],
      }),
      completed('kill', 'manage_task', 'completed'),
    ];

    final turn = presentTranscriptTurn(turnId: 'turn-1', events: events)!;
    final tools = turn.blocks
        .whereType<ShellChatToolGroup>()
        .expand((group) => group.tools)
        .toList();
    expect(tools.whereType<ShellChatRun>(), hasLength(1));
    expect(tools.whereType<ShellChatTerminalRef>().map((ref) => ref.verb), [
      '查看终端',
      '交互终端',
      '杀死终端',
    ]);
  });

  test('terminal input and kill calls keep their own verbs', () {
    final reducer = AcpReducer();
    void update(Map<String, Object?> value) => reducer.apply('s', value);
    update({
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'kill',
      'title': 'manage_task',
      'status': 'completed',
      'content': [
        {'type': 'terminal', 'terminalId': 'term'},
      ],
      'rawInput': {'action': 'kill', 'task_id': 'term'},
      'rawOutput': {'task_id': 'term', 'terminal_id': 'term', 'status': 'ok'},
    });
    update({
      'sessionUpdate': 'terminal_update',
      'terminalId': 'term',
      'command': 'npm run dev',
    });
    update({
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'input',
      'title': 'manage_task',
      'status': 'completed',
      'content': [
        {'type': 'terminal', 'terminalId': 'term'},
      ],
      'rawInput': {'action': 'input', 'task_id': 'term', 'input': 'y\n'},
      'rawOutput': {'task_id': 'term', 'terminal_id': 'term', 'status': 'ok'},
    });
    final refs =
        (presentConversation(reducer.session('s')).single.blocks.single
                as ShellChatToolGroup)
            .tools
            .whereType<ShellChatTerminalRef>()
            .toList();
    expect(refs.map((ref) => ref.verb), ['杀死终端', '交互终端']);
    expect(refs.first.command, 'npm run dev');
    expect(refs.last.command, 'y\n');
  });

  test('empty terminal ids from content/output are ignored', () {
    final reducer = AcpReducer();
    reducer.apply('s', {
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'run',
      'title': 'run_task',
      'status': 'completed',
      'content': [
        {'type': 'terminal', 'terminalId': ''},
      ],
      'rawInput': {'cmd': 'ls'},
      'rawOutput': {
        'task_id': '',
        'terminal_id': '',
        'status': 'completed',
        'output': 'ok',
      },
    });
    final group =
        presentConversation(reducer.session('s')).single.blocks.single
            as ShellChatToolGroup;

    expect(group.tools.whereType<ShellChatRun>().single.terminalId, isNull);
  });

  test('an empty terminal_update id does not create a terminal', () {
    final reducer = AcpReducer();
    reducer.apply('s', {
      'sessionUpdate': 'terminal_update',
      'terminalId': '',
      'command': 'ls',
    });

    expect(reducer.session('s').terminals, isEmpty);
  });

  test('a failed terminal call without a terminal shows the failure', () {
    final reducer = AcpReducer();
    reducer.apply('s', {
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'failed',
      'title': 'manage_task',
      'status': 'failed',
      'rawInput': {'action': 'kill', 'task_id': ''},
      'rawOutput': {
        'status': 'error',
        'error': 'task_id is required when action is kill.',
      },
    });
    final group =
        presentConversation(reducer.session('s')).single.blocks.single
            as ShellChatToolGroup;

    final failure = group.tools.whereType<ShellChatActivity>().single;
    expect(failure.title, '操作终端失败');
    expect(failure.detail, 'task_id is required when action is kill.');
    expect(group.tools.whereType<ShellChatRun>(), isEmpty);
    expect(group.summary, '操作终端失败 1 次');
  });

  test('terminal checks after a paragraph keep the original output unique', () {
    final reducer = AcpReducer();
    void update(Map<String, Object?> value) => reducer.apply('s', value);
    update({
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'run',
      'title': 'run_task',
      'status': 'completed',
      'content': [
        {'type': 'terminal', 'terminalId': 'term'},
      ],
      'rawInput': {'cmd': 'cargo test'},
      'rawOutput': {
        'task_id': 'term',
        'terminal_id': 'term',
        'status': 'running',
      },
    });
    update({
      'sessionUpdate': 'terminal_update',
      'terminalId': 'term',
      'command': 'cargo test',
    });
    update({
      'sessionUpdate': 'agent_message',
      'messageId': 'answer',
      'content': [
        {'type': 'text', 'text': '正文 A'},
      ],
    });
    for (final id in ['poll1', 'poll2']) {
      update({
        'sessionUpdate': 'tool_call_update',
        'toolCallId': id,
        'title': 'manage_task',
        'status': 'completed',
        'content': [
          {'type': 'terminal', 'terminalId': 'term'},
        ],
        'rawInput': {'action': 'check', 'task_id': 'term', 'wait_sec': 1},
        'rawOutput': {
          'task_id': 'term',
          'terminal_id': 'term',
          'status': 'running',
        },
      });
    }
    final turn = presentConversation(reducer.session('s')).single;
    final first = turn.blocks.first as ShellChatToolGroup;
    final second = turn.blocks.last as ShellChatToolGroup;
    expect(first.tools.whereType<ShellChatRun>(), hasLength(1));
    expect(second.tools.whereType<ShellChatRun>(), isEmpty);
    expect(second.tools.whereType<ShellChatTerminalRef>(), hasLength(2));
    expect(second.summary, '查看终端 2 次');
  });

  test('a run without a tracked terminal never keeps spinning', () {
    final reducer = AcpReducer();
    reducer.apply('s', {
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'run',
      'title': 'run_task',
      'status': 'completed',
      'content': [
        {'type': 'terminal', 'terminalId': 'lost'},
      ],
      'rawInput': {'cmd': 'cat file'},
      'rawOutput': {
        'task_id': 'lost',
        'terminal_id': 'lost',
        'status': 'running',
      },
    });
    final run =
        (presentConversation(reducer.session('s')).single.blocks.single
                as ShellChatToolGroup)
            .tools
            .whereType<ShellChatRun>()
            .single;
    expect(run.terminalId, 'lost');
    expect(run.running, false);
  });

  test(
    'background terminal notice starts a new turn cleanly and stays standalone',
    () {
      final reducer = AcpReducer();
      reducer.apply('s', {
        'sessionUpdate': 'user_message',
        'messageId': 'u-1',
        'content': [
          {'type': 'text', 'text': 'run build'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1'},
        },
      });
      reducer.apply('s', {
        'sessionUpdate': 'agent_message',
        'messageId': 'a-1',
        'content': [
          {'type': 'text', 'text': 'started in background'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-1', 'stepId': 1},
        },
      });
      reducer.apply('s', {
        'sessionUpdate': '_dwo_system_notification',
        'messageId': 'notification:background_terminal:term-1',
        'turnId': 'turn-2',
        'category': 'background_terminal_exited',
        'level': 'info',
        'text': 'Background terminal completed (term-1, exit 0): cargo build',
        'data': {
          'terminalId': 'term-1',
          'command': 'cargo build',
          'status': 'completed',
          'exitCode': 0,
          'timedOut': false,
        },
      });
      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'call-2',
        'title': 'read_file',
        'status': 'completed',
        'rawInput': {'path': 'README.md'},
        '_meta': {
          'dwo': {'turnId': 'turn-2', 'stepId': 1},
        },
      });
      reducer.apply('s', {
        'sessionUpdate': 'agent_message',
        'messageId': 'a-2',
        'content': [
          {'type': 'text', 'text': 'build succeeded, next step done'},
        ],
        '_meta': {
          'dwo': {'turnId': 'turn-2', 'stepId': 2},
        },
      });

      final turns = presentConversation(reducer.session('s'));
      expect(turns, hasLength(1));
      final merged = turns.single;
      expect(merged.id, 'turn-1');
      expect(merged.mergedTurnIds, ['turn-2']);
      expect(merged.blocks.whereType<ShellChatNotice>(), isEmpty);
      final secondGroup = merged.blocks.whereType<ShellChatToolGroup>().last;
      final noticeTool = secondGroup.tools
          .whereType<ShellChatNoticeTool>()
          .single;
      expect(noticeTool.notice.category, 'background_terminal_exited');
      expect(noticeTool.notice.isError, false);
      expect(
        (merged.blocks.last as ShellChatParagraph).text,
        'build succeeded, next step done',
      );
    },
  );

  test(
    'background terminal replay strips modelContext and marks timed_out failed',
    () {
      final turn = presentTranscriptTurn(
        turnId: 'turn-2',
        events: [
          {
            'payload': {'kind': 'turn_started', 'turn_id': 'turn-2'},
          },
          {
            'payload': {
              'kind': 'notification',
              'message_id': 'notification:background_terminal:term-9',
              'turn_id': 'turn-2',
              'category': 'background_terminal_exited',
              'level': 'warning',
              'text': 'Background terminal timed out (term-9): cargo test',
              'data': {
                'terminalId': 'term-9',
                'command': 'cargo test',
                'status': 'timed_out',
                'exitCode': null,
                'timedOut': true,
                'modelContext': '<background_terminal_exited>...</background_terminal_exited>',
              },
            },
          },
          {
            'payload': {
              'kind': 'assistant_completed',
              'turn_id': 'turn-2',
              'message_id': 'a-2',
              'content': 'handling timeout',
              'tool_calls': [
                {
                  'tool_call_id': 'call-1',
                  'tool_name': 'run_task',
                  'status': 'in_progress',
                  'raw_input': {'cmd': 'sleep 30'},
                },
              ],
            },
          },
          {
            'payload': {
              'kind': 'tool_completed',
              'turn_id': 'turn-2',
              'result': {
                'tool_call_id': 'call-1',
                'tool_name': 'run_task',
                'output': {
                  'status': 'timed_out',
                  'task_id': 'term-10',
                  'terminal_id': 'term-10',
                  'output': '',
                },
              },
            },
          },
          {
            'payload': {'kind': 'turn_completed', 'turn_id': 'turn-2'},
          },
        ],
      )!;

      final notice = turn.blocks
          .whereType<ShellChatToolGroup>()
          .expand((g) => g.tools)
          .whereType<ShellChatNoticeTool>()
          .single
          .notice;
      expect(notice.category, 'background_terminal_exited');
      expect(notice.isError, false);
      expect(notice.data.containsKey('modelContext'), false);
      expect(notice.data['timedOut'], true);
    },
  );

  test(
    'run_task, manage_task actions and background_task_exited present cleanly',
    () {
      final reducer = AcpReducer();
      for (final update in [
        {
          'sessionUpdate': 'tool_call_update',
          'toolCallId': 'run-1',
          'title': 'run_task',
          'status': 'completed',
          'rawInput': {'cmd': 'cargo test', 'summary': 'Run tests'},
          'rawOutput': {
            'task_id': 'task-1',
            'status': 'running',
            'output': 'ok',
          },
          'content': [
            {'type': 'terminal', 'terminalId': 'task-1'},
          ],
        },
        {
          'sessionUpdate': 'terminal_update',
          'terminalId': 'task-1',
          'command': 'cargo test',
        },
        {
          'sessionUpdate': 'tool_call_update',
          'toolCallId': 'list-1',
          'title': 'manage_task',
          'status': 'completed',
          'rawInput': {'action': 'list'},
        },
        {
          'sessionUpdate': 'tool_call_update',
          'toolCallId': 'check-1',
          'title': 'manage_task',
          'status': 'completed',
          'rawInput': {'action': 'check', 'task_id': 'task-1'},
        },
        {
          'sessionUpdate': 'tool_call_update',
          'toolCallId': 'in-1',
          'title': 'manage_task',
          'status': 'completed',
          'rawInput': {'action': 'input', 'task_id': 'task-1', 'input': 'y'},
        },
        {
          'sessionUpdate': 'tool_call_update',
          'toolCallId': 'kill-1',
          'title': 'manage_task',
          'status': 'completed',
          'rawInput': {'action': 'kill', 'task_id': 'task-1'},
        },
        {
          'sessionUpdate': '_dwo_system_notification',
          'messageId': 'notification:background_task:task-1',
          'category': 'background_task_exited',
          'level': 'info',
          'data': {
            'taskId': 'task-1',
            'summary': 'Run tests',
            'status': 'completed',
            'exitCode': 0,
            'timedOut': false,
          },
        },
      ]) {
        reducer.apply('s', update);
      }

      final blocks = presentConversation(reducer.session('s')).single.blocks;
      expect(blocks, hasLength(1));
      final group = blocks.single as ShellChatToolGroup;
      expect(group.tools, hasLength(6));
      expect((group.tools[0] as ShellChatRun).command, 'cargo test');
      expect(
        group.tools
            .skip(1)
            .take(4)
            .cast<ShellChatTerminalRef>()
            .map((r) => (r.verb, r.terminalId, r.command)),
        [
          ('列出终端', '', ''),
          ('查看终端', 'task-1', 'cargo test'),
          ('交互终端', 'task-1', 'y'),
          ('杀死终端', 'task-1', 'cargo test'),
        ],
      );
      expect(
        (group.tools.last as ShellChatNoticeTool).notice.category,
        'background_task_exited',
      );
    },
  );

  test('run_subagent, manage_subagent, a2a, and wait map to localized activity cards', () {
    final reducer = AcpReducer();
    for (final update in [
      {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'sub-1',
        'title': 'run_subagent',
        'status': 'completed',
        'rawInput': {
          'prompt': 'audit auth',
          'title': 'Auth Audit',
          'model': 'claude-sonnet-4-6',
          'readonly': true,
        },
        'rawOutput': {'agent_id': 'sess-sub-1', 'status': 'completed'},
      },
      {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'sub-2',
        'title': 'manage_subagent',
        'status': 'completed',
        'rawInput': {'action': 'close', 'agent_id': 'sess-sub-1'},
      },
      {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'a2a-1',
        'title': 'a2a',
        'status': 'completed',
        'rawInput': {
          'action': 'send',
          'to': 'sess-peer',
          'message': 'check api',
        },
        'rawOutput': {'round_id': 'round-1', 'status': 'completed'},
      },
      {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'wait-1',
        'title': 'wait',
        'status': 'in_progress',
        'rawInput': {
          'rounds': ['round-1'],
          'seconds': 30,
        },
      },
    ]) {
      reducer.apply('s', update);
    }

    final turn = presentConversation(reducer.session('s')).single;
    final rows = turn.blocks.sessionMessages.toList();
    expect(rows, hasLength(4));
    expect(rows[1].kind, ShellSessionMessageKind.completed);
    expect(rows[1].sessionId, 'sess-sub-1');
    expect(rows[2].direction, ShellSessionMessageDirection.received);
    expect(rows[2].sessionId, 'sess-sub-1');
    expect(rows[2].text, isEmpty);
    final spawned = rows.firstWhere(
      (row) => row.kind == ShellSessionMessageKind.spawn,
    );
    expect(spawned.direction, ShellSessionMessageDirection.sent);
    expect(spawned.sessionId, 'sess-sub-1');
    expect(spawned.title, 'Auth Audit');
    expect(spawned.text, 'audit auth');
    expect(spawned.settings['model'], 'claude-sonnet-4-6');
    expect(spawned.settings['readonly'], 'true');
    final sent = rows.firstWhere(
      (row) => row.kind == ShellSessionMessageKind.send &&
          row.direction == ShellSessionMessageDirection.sent,
    );
    expect(sent.direction, ShellSessionMessageDirection.sent);
    expect(sent.sessionId, 'sess-peer');
    expect(sent.title, 'sess-peer');
    expect(sent.text, 'check api');
    final groups = turn.blocks.whereType<ShellChatToolGroup>().toList();
    expect(groups, hasLength(1));
    final activities = groups.single.tools
        .whereType<ShellChatActivity>()
        .toList();
    expect(activities, hasLength(2));
    final closed = activities.firstWhere((a) => a.title == '关闭子会话');
    expect(closed.target, 'Auth Audit');
    expect(closed.canExpand, isFalse);
    final waiting = activities.firstWhere((a) => a.title == '等待任务或会话');
    expect(waiting.title, '等待任务或会话');
    expect(waiting.canExpand, isFalse);
    expect(waiting.running, isTrue);
  });

  test('batch run_subagent expands into per-agent cards and resolves wait/manage labels', () {
    final reducer = AcpReducer();
    reducer.apply('s', {
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'sub-batch',
      'title': 'run_subagent',
      'status': 'completed',
      'rawInput': {
        'agents': [
          {
            'title': 'Backend Check',
            'prompt': 'audit rust crate',
            'readonly': true,
          },
          {
            'title': 'Frontend Check',
            'prompt': 'audit flutter ui',
            'fork': true,
          },
        ],
        'wait_sec': 60,
        'wait_mode': 'all',
      },
      'rawOutput': {
        'tool': 'run_subagent',
        'status': 'partial',
        'agents': [
          {
            'agent_id': 'sess-be',
            'title': 'Backend Check',
            'readonly': true,
            'status': 'completed',
          },
          {
            'title': 'Frontend Check',
            'status': 'error',
            'error': 'model not found',
          },
        ],
      },
    });
    reducer.apply('s', {
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'wait-be',
      'title': 'wait',
      'status': 'in_progress',
      'rawInput': {
        'agents': ['sess-be'],
        'seconds': 30,
      },
    });
    reducer.apply('s', {
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'input-be',
      'title': 'manage_subagent',
      'status': 'completed',
      'rawInput': {
        'action': 'input',
        'agent_id': 'sess-be',
        'message': 'follow up',
      },
    });

    final blocks = presentConversation(reducer.session('s')).single.blocks;
    final rows = blocks.sessionMessages.toList();
    expect(rows, hasLength(4));
    final spawn = rows[0];
    expect(spawn.kind, ShellSessionMessageKind.spawn);
    expect(spawn.sessionId, 'sess-be');
    expect(spawn.title, 'Backend Check');
    expect(spawn.text, 'audit rust crate');
    expect(spawn.settings['readonly'], 'true');
    expect(rows[1].kind, ShellSessionMessageKind.completed);
    expect(rows[1].sessionId, 'sess-be');
    expect(rows[2].direction, ShellSessionMessageDirection.received);
    expect(rows[2].sessionId, 'sess-be');
    expect(rows[2].text, isEmpty);
    final followUp = rows[3];
    expect(followUp.kind, ShellSessionMessageKind.send);
    expect(followUp.sessionId, 'sess-be');
    expect(followUp.text, 'follow up');
    final activities = blocks
        .whereType<ShellChatToolGroup>()
        .expand((group) => group.tools)
        .whereType<ShellChatActivity>()
        .toList();
    expect(activities, hasLength(2));
    final failed = activities.firstWhere((a) => a.title == '分配子会话失败');
    expect(failed.target, 'Frontend Check');
    expect(failed.sessionId, isNull);
    expect(failed.settings['fork'], 'true');
    final waiting = activities.firstWhere((a) => a.title == '等待任务或会话');
    expect(waiting.canExpand, isFalse);
  });

  test('native ACP v2 subagent_update, session_message, compaction_update, notice, and tool name render cleanly', () {
    final reducer = AcpReducer();
    reducer.apply('s', {
      'sessionUpdate': 'subagent_update',
      'sessionId': 'sess-child',
      'title': 'Code Reviewer',
    });
    reducer.apply('s', {
      'sessionUpdate': 'session_message',
      'messageId': 'relay-1',
      'senderSessionId': 'sess-child',
      'recipientSessionId': 's',
      'content': [
        {'type': 'text', 'text': 'Review complete'},
      ],
      '_meta': {
        'dwo': {
          'turnId': 'turn-1',
          'source': 'session',
          'relay': {
            'session_id': 'sess-child',
            'kind': 'result',
            'title': 'Code Reviewer',
            'model': 'gpt-6-astra',
            'reasoning': 'high',
          },
        },
      },
    });
    reducer.apply('s', {
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'call-sub',
      'name': 'run_subagent',
      'title': 'Custom Display Title',
      'status': 'completed',
      'rawInput': {'prompt': 'review diff'},
      'content': [
        {'type': 'session', 'sessionId': 'sess-child'},
      ],
      '_meta': {
        'dwo': {'turnId': 'turn-1', 'stepId': 0},
      },
    });
    reducer.apply('s', {
      'sessionUpdate': 'compaction_update',
      'compactionId': 'cmp-9',
      'status': 'in_progress',
      '_meta': {
        'dwo': {'turnId': 'turn-1'},
      },
    });
    reducer.apply('s', {
      'sessionUpdate': 'compaction_update',
      'compactionId': 'cmp-9',
      'status': 'completed',
      'summary': [
        {'type': 'text', 'text': 'Compacted history'},
      ],
      '_meta': {
        'dwo': {'turnId': 'turn-1'},
      },
    });
    reducer.apply('s', {
      'sessionUpdate': 'notice',
      'severity': 'info',
      'title': 'Session status',
      'description': 'Session: s',
      '_meta': {
        'dwo': {
          'messageId': 'status-native-1',
          'category': 'status',
          'level': 'info',
          'text': 'Session: s',
        },
      },
    });

    final view = reducer.session('s');
    expect(latestSessionStatusId(view), 'status-native-1');
    final turn = presentConversation(view).single;
    expect(turn.question, isNull);
    expect(turn.blocks, hasLength(1));
    final rows = turn.blocks.sessionMessages.toList();
    expect(rows, hasLength(2));
    final relayRow = rows[0];
    expect(relayRow.direction, ShellSessionMessageDirection.received);
    expect(relayRow.title, 'Code Reviewer');
    expect(relayRow.sessionId, 'sess-child');
    expect(relayRow.text, 'Review complete');
    expect(relayRow.settings, {'model': 'gpt-6-astra', 'reasoning': 'high'});
    final spawned = rows[1];
    expect(spawned.kind, ShellSessionMessageKind.spawn);
    expect(spawned.direction, ShellSessionMessageDirection.sent);
    expect(spawned.sessionId, 'sess-child');
    expect(spawned.title, 'Code Reviewer');
    expect(spawned.text, 'review diff');
    final toolGroup = turn.blocks.whereType<ShellChatToolGroup>().single;
    expect(toolGroup.tools, hasLength(3));
    final noticeTool = toolGroup.tools.whereType<ShellChatNoticeTool>().single;
    expect(noticeTool.notice.category, 'compaction_completed');
  });

  test('a2a send renders as a session message row with model settings', () {
    final reducer = AcpReducer();
    reducer.apply('s', {
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'call-a2a',
      'name': 'a2a',
      'title': 'a2a',
      'status': 'completed',
      'rawInput': {'action': 'send', 'to': 'sess-peer', 'message': '请看一下这个问题'},
      'rawOutput': {
        'title': '并发写入排查',
        'model': 'deepseek-v4.1',
        'reasoning': 'medium',
      },
      '_meta': {
        'dwo': {'turnId': 'turn-1', 'stepId': 0},
      },
    });

    final turn = presentConversation(reducer.session('s')).single;
    final group = turn.blocks.whereType<ShellChatToolGroup>().single;
    expect(group.tools.single, isA<ShellChatSessionMessageTool>());
    final row = turn.blocks.sessionMessages.single;
    expect(row.direction, ShellSessionMessageDirection.sent);
    expect(row.sessionId, 'sess-peer');
    expect(row.title, '并发写入排查');
    expect(row.text, '请看一下这个问题');
    expect(row.settings, {'model': 'deepseek-v4.1', 'reasoning': 'medium'});
  });

  test(
    'subagent spawn stays hidden until its linked session id is available',
    () {
      final reducer = AcpReducer();
      const input = {
        'agents': [
          {'title': 'Cache profile', 'prompt': 'prepare the artifact cache'},
        ],
      };
      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'spawn-subagent',
        'name': 'run_subagent',
        'status': 'in_progress',
        'rawInput': input,
        '_meta': {
          'dwo': {'turnId': 'turn-1', 'stepId': 0},
        },
      });
      expect(presentConversation(reducer.session('s')), isEmpty);

      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'spawn-subagent',
        'name': 'run_subagent',
        'status': 'completed',
        'rawInput': input,
        'rawOutput': {
          'agents': [
            {
              'agent_id': 'sess-cache',
              'title': 'Cache profile',
              'status': 'running',
            },
          ],
        },
        '_meta': {
          'dwo': {'turnId': 'turn-1', 'stepId': 0},
        },
      });

      final turn = presentConversation(reducer.session('s')).single;
      final group = turn.blocks.whereType<ShellChatToolGroup>().single;
      final spawns = group.tools
          .whereType<ShellChatSessionMessageTool>()
          .toList();
      expect(spawns, hasLength(1));
      expect(spawns.single.message.sessionId, 'sess-cache');
      expect(
        group.tools.whereType<ShellChatActivity>().where(
          (activity) => activity.category == '分配子会话',
        ),
        isEmpty,
      );
    },
  );

  test(
    'subagent completion renders as a received row with the bare answer',
    () {
      final reducer = AcpReducer();
      reducer.apply('s', {
        'sessionUpdate': 'session_message',
        'messageId': 'sub-done-1',
        'senderSessionId': 'sess-child',
        'recipientSessionId': 's',
        'content': [
          {
            'type': 'text',
            'text':
                '<subagent_completed>\n'
                'agent_id: sess-child\n'
                'title: 后端排查\n'
                'status: completed\n'
                'answer:\n'
                '结论：锁竞争在 WAL 重放阶段。\n'
                '</subagent_completed>',
          },
        ],
        '_meta': {
          'dwo': {
            'turnId': 'turn-1',
            'source': 'session',
            'relay': {
              'session_id': 'sess-child',
              'kind': 'result',
              'title': '后端排查',
              'model': 'gpt-6.2-sol',
              'reasoning': 'high',
            },
          },
        },
      });

      final rows = presentConversation(reducer.session('s'))
          .single
          .blocks
          .sessionMessages
          .toList();
      expect(rows, hasLength(2));
      expect(rows.first.kind, ShellSessionMessageKind.completed);
      expect(rows.first.sessionId, 'sess-child');
      final row = rows.last;
      expect(row.direction, ShellSessionMessageDirection.received);
      expect(row.sessionId, 'sess-child');
      expect(row.title, '后端排查');
      expect(row.text, '结论：锁竞争在 WAL 重放阶段。');
      expect(row.isSubagent, isTrue);
      expect(row.settings, {'model': 'gpt-6.2-sol', 'reasoning': 'high'});
    },
  );

  test(
    'completed run_subagent output renders spawn, completion, and reply rows',
    () {
      final reducer = AcpReducer();
      reducer.apply('s', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'ping-agent',
        'title': 'run_subagent',
        'status': 'completed',
        'rawInput': {'prompt': 'Reply with pong only.', 'title': 'Ping Agent'},
        'rawOutput': {
          'agent_id': 'sess-ping',
          'title': 'Ping Agent',
          'status': 'completed',
          'answer': 'pong',
          'model': 'test-model',
        },
      });

      final turn = presentConversation(reducer.session('s')).single;
      final group = turn.blocks.whereType<ShellChatToolGroup>().single;
      final messages = group.tools
          .whereType<ShellChatSessionMessageTool>()
          .toList();
      expect(messages, hasLength(3));
      expect(messages[0].message.kind, ShellSessionMessageKind.spawn);
      expect(messages[1].message.kind, ShellSessionMessageKind.completed);
      expect(
        messages[2].message.direction,
        ShellSessionMessageDirection.received,
      );
      expect(messages[2].message.title, 'Ping Agent');
      expect(messages[2].message.text, 'pong');
      expect(group.summary, contains('子会话完成 1 次'));
    },
  );

  test(
    'session messages without relay metadata never become a user prompt',
    () {
      final reducer = AcpReducer();
      reducer.apply('s', {
        'sessionUpdate': 'session_message',
        'messageId': 'relay-minimal',
        'content': [
          {'type': 'text', 'text': 'initial child prompt'},
        ],
      });

      final turn = presentConversation(reducer.session('s')).single;
      expect(turn.question, isNull);
      final row = turn.blocks.sessionMessages.single;
      expect(row.text, 'initial child prompt');
      expect(row.title, '会话');
    },
  );

  test('terminal summary, detached background runs, and wait target resolution follow agent activity', () {
    final reducer = AcpReducer();
    void apply(Map<String, Object?> update) => reducer.apply('s', update);

    apply({
      'sessionUpdate': 'state_update',
      'state': 'running',
      '_meta': {
        'dwo': {'turnId': 'turn-1'},
      },
    });
    apply({
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'run-1',
      'name': 'run_task',
      'status': 'in_progress',
      'content': [
        {'type': 'terminal', 'terminalId': 'term-bg'},
      ],
      'rawInput': {
        'cmd': 'cargo build --release',
        'summary': 'Build release binary',
      },
    });
    apply({
      'sessionUpdate': 'terminal_update',
      'terminalId': 'term-bg',
      'command': 'cargo build --release',
      '_meta': {
        'dwo': {'summary': 'Build release binary'},
      },
    });

    // 1. Foreground execution: foregroundRunning is true, backgroundRuns is empty.
    var turn = presentConversation(reducer.session('s')).single;
    var group = turn.blocks.single as ShellChatToolGroup;
    var run = group.tools.single as ShellChatRun;
    expect(run.summary, 'Build release binary');
    expect(run.displayTitle, 'Build release binary');
    expect(run.running, isTrue);
    expect(run.foregroundRunning, isTrue);
    expect(group.running, isTrue);
    expect(turn.backgroundRuns, isEmpty);

    // 2. Detaches to background (`status: running`), while agent thinks -> hidden from backgroundRuns.
    apply({
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'run-1',
      'name': 'run_task',
      'status': 'completed',
      'rawOutput': {
        'task_id': 'term-bg',
        'terminal_id': 'term-bg',
        'status': 'running',
      },
    });
    apply({
      'sessionUpdate': 'agent_thought_chunk',
      'messageId': 'th-1',
      'content': {'type': 'text', 'text': 'Checking next step'},
    });
    turn = presentConversation(reducer.session('s')).single;
    group = turn.blocks.single as ShellChatToolGroup;
    run = group.tools.whereType<ShellChatRun>().single;
    expect(run.running, isTrue);
    expect(run.foregroundRunning, isFalse);
    expect(turn.backgroundRuns, isEmpty);

    // 3. Thought finishes and agent calls `rest` on `term-bg` -> rest resolves target summary, backgroundRuns stays empty.
    apply({
      'sessionUpdate': 'agent_thought',
      'messageId': 'th-1',
      'content': [
        {'type': 'text', 'text': 'Checking next step'},
      ],
    });
    apply({
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'rest-1',
      'name': 'rest',
      'status': 'in_progress',
      'rawInput': {
        'tasks': ['term-bg'],
        'seconds': 60,
      },
    });
    turn = presentConversation(reducer.session('s')).single;
    group = turn.blocks.single as ShellChatToolGroup;
    final waitActivity = group.tools.whereType<ShellChatActivity>().single;
    expect(waitActivity.running, isTrue);
    expect(waitActivity.target, 'Build release binary');
    expect(turn.backgroundRuns, isEmpty);

    // 4. `rest` finishes and turn goes idle while `term-bg` is still running -> `backgroundRuns` surfaces!
    apply({
      'sessionUpdate': 'tool_call_update',
      'toolCallId': 'rest-1',
      'name': 'rest',
      'status': 'completed',
      'rawOutput': {'status': 'completed'},
    });
    apply({'sessionUpdate': 'state_update', 'state': 'idle'});
    turn = presentConversation(reducer.session('s')).single;
    expect(turn.backgroundRuns, hasLength(1));
    expect(turn.backgroundRuns.single.displayTitle, 'Build release binary');

    // 5. Background terminal exits -> `backgroundRuns` clears immediately.
    apply({
      'sessionUpdate': 'terminal_update',
      'terminalId': 'term-bg',
      'exitStatus': {'exitCode': 0},
    });
    turn = presentConversation(reducer.session('s')).single;
    expect(turn.backgroundRuns, isEmpty);
  });

  test(
    'prompt-less continuation turns stay merged for restored transcripts',
    () {
      final turns = [
        const ShellChatTurn(
          id: 'first',
          question: 'do the task',
          blocks: [ShellChatParagraph('first part')],
          completed: true,
        ),
        const ShellChatTurn(
          id: 'wake',
          blocks: [ShellChatParagraph('final part')],
          completed: true,
        ),
      ];
      final merged = mergeContinuationTurns(turns);
      expect(merged, hasLength(1));
      expect(merged.single.id, 'first');
      expect(merged.single.mergedTurnIds, contains('wake'));
      expect(merged.single.blocks, hasLength(2));
      expect(merged.single.completed, isTrue);
    },
  );
}
