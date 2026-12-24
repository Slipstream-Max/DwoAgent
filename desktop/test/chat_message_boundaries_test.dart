import 'dart:convert';

import 'package:dwo_desktop/features/shell/data/chat_presenter.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/protocol/acp/acp_reducer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';
import 'support/session_messages.dart';

void message(
  AcpReducer reducer,
  String role,
  String id,
  String text, {
  String turnId = 'turn-1',
  Object? source,
  Object? relay,
  List<int>? image,
}) {
  reducer.apply('session', {
    'sessionUpdate': role,
    'messageId': id,
    'content': [
      if (text.isNotEmpty) {'type': 'text', 'text': text},
      if (image != null)
        {'type': 'image', 'mimeType': 'image/png', 'data': base64Encode(image)},
    ],
    '_meta': {
      'dwo': {'turnId': turnId, 'source': ?source, 'relay': ?relay},
    },
  });
}

Object event(String kind, Map<String, Object?> fields) => {
  'payload': {'kind': kind, 'turn_id': 'turn-1', ...fields},
};

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  test(
    'same-turn sends preserve order, IDs, labels and their own attachments',
    () {
      final reducer = AcpReducer();
      message(
        reducer,
        'user_message',
        'initial',
        'initial request',
        image: [1, 2],
      );
      message(reducer, 'agent_message', 'a0', 'working');
      reducer.apply('session', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'read',
        'title': 'file_read',
        'status': 'completed',
        'rawInput': {'path': 'lib/main.dart'},
      });
      message(
        reducer,
        'user_message',
        'steer1',
        'same text',
        source: 'questionnaire',
        image: [3, 4],
      );
      message(reducer, 'user_message', 'steer2', 'same text');
      message(reducer, 'agent_message', 'a1', 'answer');

      final turn = presentConversation(reducer.session('session')).single;
      expect(turn.id, 'turn-1');
      expect(turn.question, 'initial request');
      expect(turn.questionLabel, isNull);
      expect(turn.attachments.single.bytes, [1, 2]);
      expect(turn.blocks, [
        isA<ShellChatParagraph>().having((b) => b.text, 'text', 'working'),
        isA<ShellChatToolGroup>(),
        isA<ShellChatUserMessage>(),
        isA<ShellChatUserMessage>(),
        isA<ShellChatParagraph>().having((b) => b.text, 'text', 'answer'),
      ]);
      final sends = turn.blocks.whereType<ShellChatUserMessage>().toList();
      expect(sends.map((b) => b.id), ['steer1', 'steer2']);
      expect(sends.map((b) => b.text), ['same text', 'same text']);
      expect(sends.first.label, '问卷回答');
      expect(sends.first.attachments.single.bytes, [3, 4]);
      expect(sends.last.label, isNull);
      expect(sends.last.attachments, isEmpty);

      // Receiving the snapshot of an existing message updates only that bubble.
      message(reducer, 'user_message', 'steer2', 'updated text');
      final updated = presentConversation(reducer.session('session')).single;
      final updatedSends = updated.blocks
          .whereType<ShellChatUserMessage>()
          .toList();
      expect(updatedSends.map((b) => b.text), ['same text', 'updated text']);
      expect(updated.attachments, same(turn.attachments));
      expect(updatedSends.first.attachments, same(sends.first.attachments));
    },
  );

  test(
    'a new turn stays separate from steer messages in the preceding turn',
    () {
      final reducer = AcpReducer();
      message(reducer, 'user_message', 'initial', 'first request');
      message(reducer, 'user_message', 'steer', 'additional requirement');
      message(reducer, 'agent_message', 'a0', 'first answer');
      message(
        reducer,
        'user_message',
        'next',
        'next request',
        turnId: 'turn-2',
      );

      final turns = presentConversation(reducer.session('session'));
      expect(turns.map((t) => t.id), ['turn-1', 'turn-2']);
      expect(turns.map((t) => t.question), ['first request', 'next request']);
      expect(
        turns.first.blocks.whereType<ShellChatUserMessage>().single.text,
        'additional requirement',
      );
      expect(turns.last.blocks, isEmpty);
    },
  );

  test(
    'a prompt relayed by another session renders as a session message row',
    () {
      final reducer = AcpReducer();
      message(
        reducer,
        'user_message',
        'initial',
        'do the work',
        source: 'session',
        relay: {
          'session_id': 'session-parent',
          'title': '音频抖动排查',
          'kind': 'prompt',
        },
      );
      message(reducer, 'agent_message', 'a0', 'done');

      final turn = presentConversation(reducer.session('session')).single;
      expect(turn.question, isNull);
      final relayed = turn.blocks.sessionMessages.single;
      expect(relayed.direction, ShellSessionMessageDirection.received);
      expect(relayed.title, '音频抖动排查');
      expect(relayed.sessionId, 'session-parent');
      expect(relayed.text, 'do the work');
    },
  );

  test('a relay row without a title falls back to the session id', () {
    final reducer = AcpReducer();
    message(
      reducer,
      'user_message',
      'initial',
      'do the work',
      source: 'session',
      relay: {'session_id': 'session-parent', 'kind': 'prompt'},
    );

    final turn = presentConversation(reducer.session('session')).single;
    final relayed = turn.blocks.sessionMessages.single;
    expect(relayed.title, 'session-parent');
    expect(relayed.sessionId, 'session-parent');
  });

  test(
    'a result relayed by a child session renders as a session message row',
    () {
      final reducer = AcpReducer();
      message(reducer, 'user_message', 'initial', 'start');
      message(reducer, 'agent_message', 'a0', 'working');
      message(
        reducer,
        'user_message',
        'result',
        'child answer',
        source: 'session',
        relay: {
          'session_id': 'session-child',
          'title': '内存泄漏排查',
          'kind': 'result',
        },
      );
      message(reducer, 'agent_message', 'a1', 'done');

      final turn = presentConversation(reducer.session('session')).single;
      final relayed = turn.blocks.sessionMessages.single;
      expect(relayed.text, 'child answer');
      expect(relayed.title, '内存泄漏排查');
      expect(relayed.sessionId, 'session-child');
      expect(relayed.direction, ShellSessionMessageDirection.received);
    },
  );

  test(
    'system contact status is distinct from old prompt and result history',
    () {
      for (final kind in ['system_status', 'prompt', 'result']) {
        final reducer = AcpReducer();
        message(
          reducer,
          'user_message',
          'status',
          'Turn cancelled',
          source: 'session',
          relay: {'session_id': 'session-b', 'title': 'Worker B', 'kind': kind},
        );
        final live = presentConversation(reducer.session('session')).single;
        final history = presentTranscriptTurn(
          turnId: 'turn-1',
          events: [
            event('user_prompt_submitted', {
              'message_id': 'status',
              'content': [
                {'type': 'text', 'text': 'Turn cancelled'},
              ],
              'source': 'session',
              'relay': {
                'session_id': 'session-b',
                'title': 'Worker B',
                'kind': kind,
              },
            }),
          ],
        )!;
        final expected = switch (kind) {
          'system_status' => ShellChatUserSource.sessionSystemStatus,
          _ => null,
        };
        if (kind == 'system_status') {
          expect(live.blocks.sessionMessages, isEmpty);
          expect(history.blocks.sessionMessages, isEmpty);
          expect(live.questionLabelSource, expected);
          expect(history.questionLabelSource, expected);
          expect(live.relaySessionId, 'session-b');
          expect(history.relaySessionId, 'session-b');
          expect(live.questionLabel, history.questionLabel);
          expect(live.questionLabel, contains(' · Worker B'));
          expect(live.questionLabel, isNot('Worker B'));
        } else {
          final liveRow = live.blocks.sessionMessages.single;
          final historyRow = history.blocks.sessionMessages.single;
          expect(liveRow.sessionId, 'session-b');
          expect(liveRow.title, 'Worker B');
          expect(liveRow.text, 'Turn cancelled');
          expect(liveRow.isReply, kind == 'result');
          expect(historyRow.isReply, kind == 'result');
          expect(historyRow.sessionId, 'session-b');
          expect(historyRow.text, 'Turn cancelled');
        }
      }
    },
  );

  test('a native status wake merges as a notification about the session', () {
    final reducer = AcpReducer();
    message(reducer, 'user_message', 'q', 'original question');
    message(reducer, 'agent_message', 'a', 'first answer');
    message(
      reducer,
      'session_message',
      'status',
      'Turn cancelled',
      turnId: 'turn-2',
      relay: {'kind': 'system_status', 'about_session_id': 'session-b'},
    );

    final turn = presentConversation(reducer.session('session')).single;
    expect(turn.question, 'original question');
    expect(turn.mergedTurnIds, ['turn-2']);
    expect(turn.blocks.sessionMessages, isEmpty);
    final group = turn.blocks.whereType<ShellChatToolGroup>().single;
    final status = group.tools.single as ShellChatActivity;
    expect(status.title, '会话状态通知');
    expect(status.sessionId, 'session-b');
    expect(status.detail, 'Turn cancelled');
  });

  testWidgets('a status tag opens the subject and has no ask or reply suffix', (
    tester,
  ) async {
    final reducer = AcpReducer();
    message(reducer, 'user_message', 'q', 'Check progress');
    message(
      reducer,
      'session_message',
      'status',
      'Turn cancelled',
      relay: {
        'kind': 'system_status',
        'session_id': 'session-b',
        'title': 'Worker B',
      },
    );
    message(reducer, 'agent_message', 'a', 'Done');
    final opened = <String>[];
    await tester.pumpWidget(
      harness(
        ChatBody(
          conversation: presentConversation(reducer.session('session')),
          onOpenSession: (id) async => opened.add(id),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final tag = find.text('系统状态 · Worker B');
    expect(tag, findsOneWidget);
    expect(find.text('提问'), findsNothing);
    expect(find.text('回答'), findsNothing);
    await tester.tap(tag);
    await tester.pump();
    expect(opened, ['session-b']);
  });

  test('stored history keeps the session message row', () {
    final turn = presentTranscriptTurn(
      turnId: 'turn-1',
      events: [
        event('user_prompt_submitted', {
          'message_id': 'initial',
          'content': [
            {'type': 'text', 'text': 'do the work'},
          ],
          'source': 'session',
          'relay': {
            'session_id': 'session-parent',
            'title': '音频抖动排查',
            'kind': 'prompt',
          },
        }),
        event('assistant_completed', {'message_id': 'a0', 'content': 'done'}),
        event('turn_completed', {}),
      ],
    )!;
    expect(turn.question, isNull);
    final relayed = turn.blocks.sessionMessages.single;
    expect(relayed.title, '音频抖动排查');
    expect(relayed.sessionId, 'session-parent');
    expect(relayed.text, 'do the work');
  });

  test(
    'stored history preserves separate sends including an attachment-only send',
    () {
      final turn = presentTranscriptTurn(
        turnId: 'turn-1',
        events: [
          event('user_prompt_submitted', {
            'message_id': 'initial',
            'content': [
              {'type': 'text', 'text': 'initial request'},
            ],
          }),
          event('assistant_completed', {
            'message_id': 'a0',
            'content': 'working',
          }),
          event('user_prompt_submitted', {
            'message_id': 'steer1',
            'source': 'questionnaire',
            'content': [
              {'type': 'text', 'text': 'separate request'},
            ],
          }),
          event('user_prompt_submitted', {
            'message_id': 'steer2',
            'content': [
              {
                'type': 'image',
                'mimeType': 'image/png',
                'data': base64Encode([5, 6]),
              },
            ],
          }),
          event('assistant_completed', {
            'message_id': 'a1',
            'content': 'final answer',
          }),
          event('turn_completed', {}),
        ],
      )!;
      expect(turn.completed, isTrue);
      expect(turn.id, 'turn-1');
      expect(turn.question, 'initial request');
      expect(turn.blocks, [
        isA<ShellChatParagraph>(),
        isA<ShellChatUserMessage>(),
        isA<ShellChatUserMessage>(),
        isA<ShellChatParagraph>(),
      ]);
      final sends = turn.blocks.whereType<ShellChatUserMessage>().toList();
      expect(sends.map((b) => b.id), ['steer1', 'steer2']);
      expect(sends.first.text, 'separate request');
      expect(sends.first.label, '问卷回答');
      expect(sends.last.text, isEmpty);
      expect(sends.last.attachments.single.bytes, [5, 6]);
    },
  );

  testWidgets(
    'sends remain independent bubbles during execution and after history replay',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const first = '卧槽不用支持快捷键';
      const second = '然后记得编译release版本';
      final reducer = AcpReducer();
      message(reducer, 'user_message', 'initial', first);
      message(reducer, 'agent_message', 'a0', 'earlier work');
      message(reducer, 'agent_message', 'a1', 'before steer');
      message(reducer, 'user_message', 'steer1', second);
      message(reducer, 'agent_message', 'a2', 'after steer');
      final turns = ValueNotifier(
        presentConversation(reducer.session('session')),
      );
      addTearDown(turns.dispose);
      await tester.pumpWidget(
        harness(
          ValueListenableBuilder(
            valueListenable: turns,
            builder: (_, value, _) => ChatBody(conversation: value),
          ),
        ),
      );
      await tester.pumpAndSettle();

      void expectBubbles() {
        final initial = find.byKey(const ValueKey('turn-1:user'));
        final steer = find.byKey(const ValueKey('turn-1:user:steer1'));
        expect(initial, findsOneWidget);
        expect(steer, findsOneWidget);
        expect(
          find.descendant(of: initial, matching: find.text(first)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: steer, matching: find.text(second)),
          findsOneWidget,
        );
        expect(find.text('$first\n\n$second'), findsNothing);
        for (final bubble in [initial, steer]) {
          final align = find
              .descendant(of: bubble, matching: find.byType(Align))
              .first;
          expect(tester.widget<Align>(align).alignment, Alignment.centerRight);
          // The bubble has exactly one surface; the copy button underneath
          // (with its own tooltip container) is not a second bubble.
          expect(
            find.descendant(
              of: bubble,
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Container &&
                    widget.decoration is BoxDecoration &&
                    (widget.decoration! as BoxDecoration).borderRadius ==
                        BorderRadius.circular(DwoMetrics.shellChatBubbleRadius),
              ),
            ),
            findsOneWidget,
          );
        }
        expect(
          tester.getRect(initial).bottom,
          lessThan(tester.getRect(steer).top),
        );
        expect(tester.getRect(initial).right, tester.getRect(steer).right);
        expect(tester.takeException(), isNull);
      }

      expectBubbles();
      reducer.apply('session', {
        'sessionUpdate': 'state_update',
        'state': 'idle',
      });
      turns.value = presentConversation(reducer.session('session'));
      await tester.pumpAndSettle();
      expectBubbles();
      // One turn, one 工作过程 row: everything the agent wrote before the final
      // paragraph folds into it, the steering bubble stays readable above it,
      // and the closing answer stays below.
      expect(find.text('工作过程'), findsOneWidget);
      expect(find.text('earlier work'), findsNothing);
      expect(find.text('before steer'), findsNothing);
      expect(find.text('after steer'), findsOneWidget);

      await tester.tap(find.text('工作过程'));
      await tester.pumpAndSettle();
      expect(find.text('earlier work'), findsOneWidget);
      expect(find.text('before steer'), findsOneWidget);

      // Reopening the stored turn must produce the same visible bubbles without
      // requiring the user to expand the completed work disclosure.
      await tester.pumpWidget(const SizedBox.shrink());
      final replay = presentTranscriptTurn(
        turnId: 'turn-1',
        events: [
          event('user_prompt_submitted', {
            'message_id': 'initial',
            'content': [
              {'type': 'text', 'text': first},
            ],
          }),
          event('assistant_completed', {
            'message_id': 'a0',
            'content': 'earlier work',
          }),
          event('assistant_completed', {
            'message_id': 'a1',
            'content': 'before steer',
          }),
          event('user_prompt_submitted', {
            'message_id': 'steer1',
            'content': [
              {'type': 'text', 'text': second},
            ],
          }),
          event('assistant_completed', {
            'message_id': 'a2',
            'content': 'after steer',
          }),
          event('turn_completed', {}),
        ],
      )!;
      await tester.pumpWidget(harness(ChatBody(conversation: [replay])));
      await tester.pumpAndSettle();
      expectBubbles();
      // The replay folds the same narration and keeps the same answer.
      expect(find.text('工作过程'), findsOneWidget);
      expect(find.text('earlier work'), findsNothing);
      expect(find.text('before steer'), findsNothing);
      expect(find.text('after steer'), findsOneWidget);
    },
  );

  testWidgets('system notices stay after the answer and errors open a card', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final turn = ShellChatTurn(
      id: 'turn-1',
      question: 'run it',
      completed: true,
      blocks: const [
        ShellChatParagraph('final answer'),
        ShellChatNotice(
          id: 'retry',
          category: 'model_retrying',
          level: 'warning',
          data: {'retry': 1, 'maxRetries': 3},
        ),
        ShellChatNotice(
          id: 'failed',
          category: 'turn_failed',
          level: 'error',
          data: {
            'errorKind': 'rate_limited',
            'error': 'HTTP 429 rate limit exceeded',
          },
        ),
      ],
    );
    await tester.pumpWidget(harness(ChatBody(conversation: [turn])));
    await tester.pumpAndSettle();

    // The answer is still the answer even with notices after it.
    expect(find.text('final answer'), findsOneWidget);
    expect(find.text('模型请求失败，正在重试（1/3）'), findsOneWidget);
    expect(find.text('请求频率受限'), findsOneWidget);
    expect(find.text('HTTP 429 rate limit exceeded'), findsOneWidget);
    expect(find.bySemanticsLabel('复制错误信息'), findsOneWidget);
    // Only the error row can collapse; the retry notice is just a line.
    expect(find.byIcon(FLucideIcons.chevronRight), findsOneWidget);
  });

  for (final (source, detail) in [
    ('error_code', 'HTTP 403 Forbidden'),
    ('errorCode', 'HTTP 401 Unauthorized'),
    ('retry', 'Invalid credentials'),
    ('legacy', 'model provider authentication failed (HTTP 403): denied'),
  ]) {
    testWidgets('model authentication failure keeps its details ($source)', (
      tester,
    ) async {
      final turn = presentTranscriptTurn(
        turnId: 'turn-1',
        events: [
          event('user_prompt_submitted', {
            'message_id': 'u1',
            'content': [
              {'type': 'text', 'text': 'test'},
            ],
          }),
          if (source == 'retry')
            event('notification', {
              'message_id': 'n1',
              'category': 'model_retry_exhausted',
              'level': 'error',
              'data': {'errorKind': 'authentication', 'error': detail},
            }),
          event('turn_failed', {
            if (source != 'legacy' && source != 'retry') source: 'auth_failed',
            'error': detail,
          }),
        ],
      )!;
      await tester.pumpWidget(harness(ChatBody(conversation: [turn])));
      await tester.pumpAndSettle();

      expect(find.text('认证失败'), findsOneWidget);
      expect(find.text('请检查 API Key 和模型访问权限'), findsOneWidget);
      expect(find.text(detail), findsOneWidget);
      expect(find.bySemanticsLabel('复制错误信息'), findsOneWidget);
      expect(find.text('已停止'), findsNothing);
      await tester.tap(find.text('认证失败'));
      await tester.pumpAndSettle();
      expect(find.text('认证失败'), findsOneWidget);
      expect(find.text(detail), findsNothing);
    });
  }

  testWidgets('a relayed prompt renders its session tag above the bubble', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final turn = ShellChatTurn(
      id: 'turn-1',
      question: 'do the work',
      questionLabel: '音频抖动排查',
      questionLabelSource: ShellChatUserSource.sessionPrompt,
      relaySessionId: 'session-parent',
      blocks: const [ShellChatParagraph('done')],
    );

    final opened = <String>[];
    await tester.pumpWidget(
      harness(
        ChatBody(
          conversation: [turn],
          onOpenSession: (id) async => opened.add(id),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('音频抖动排查'), findsOneWidget);
    expect(find.text('提问'), findsOneWidget);
    expect(find.byIcon(FLucideIcons.messageSquare), findsOneWidget);
    await tester.tap(find.text('音频抖动排查'));
    await tester.pump();
    expect(opened, ['session-parent']);
    expect(tester.takeException(), isNull);
  });
}
