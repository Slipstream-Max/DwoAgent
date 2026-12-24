import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/design/components/dwo_dialog.dart';
import 'package:dwo_desktop/design/components/dwo_icon_button.dart';
import 'package:dwo_desktop/design/components/dwo_scroll_fade.dart';
import 'package:dwo_desktop/design/components/dwo_step_spinner.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/design/tokens/dwo_typography.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/data/chat_file_opener.dart';
import 'package:dwo_desktop/features/shell/data/chat_presenter.dart';
import 'package:dwo_desktop/features/shell/data/chat_trajectory.dart';
import 'package:dwo_desktop/features/shell/data/workspace_opener.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:dwo_desktop/features/shell/widget/chat_thought_viewport.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';
import 'support/scripted_repository.dart';

class _Controller extends ShellController {
  _Controller() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    tabs: const [
      ShellTab(
        id: 'tab',
        kind: ShellTabKind.session,
        title: '会话',
        sessionId: 's',
        hasConversation: true,
      ),
    ],
    activeTabId: 'tab',
  );
}

class _FolderOpener extends WorkspaceOpener {
  final opened = <String>[];

  @override
  Future<void> open(String path) async => opened.add(path);
}

class _Opener extends ChatFileOpener {
  final opened = <String>[];

  @override
  Future<bool> open(String path, {String? directory}) async {
    opened.add(path);
    return true;
  }

  @override
  Future<List<String>?> readLines(String path, {String? directory}) async =>
      List.generate(
        320,
        (i) => i == 209 ? 'return query.trim();' : 'line ${i + 1}',
      );
}

const _start = 1700000000000;
const _reply = '我已经检查了搜索逻辑。\n当前输入没有做大小写转换。\n大小写不同就漏掉。\n建议做统一转换。\n回归结果为十二项通过。';
const _blocks = <ShellChatBlock>[
  ShellChatToolGroup([
    ShellChatRun(
      command: 'dart test',
      summary: '运行搜索回归',
      exitCode: 0,
      recordedAtMs: _start + 1200,
      output: [ShellChatOutputLine('tests passed')],
    ),
    ShellChatEdit(
      path: 'lib/search.dart',
      diff: [
        ShellChatDiffLine(
          ShellChatDiffKind.removed,
          'return query;',
          oldLine: 210,
        ),
        ShellChatDiffLine(
          ShellChatDiffKind.added,
          'return query.trim();',
          newLine: 210,
        ),
      ],
    ),
    ShellChatSessionMessageTool(
      ShellChatSessionMessage(
        direction: ShellSessionMessageDirection.sent,
        isSubagent: true,
        sessionId: 'a',
        title: '测试助手',
        text: '检查大小写。',
        recordedAtMs: _start + 2000,
      ),
    ),
    ShellChatSessionMessageTool(
      ShellChatSessionMessage(
        direction: ShellSessionMessageDirection.received,
        isSubagent: true,
        sessionId: 'a',
        title: '测试助手',
        text: _reply,
        recordedAtMs: _start + 3000,
      ),
    ),
    ShellChatSessionMessageTool(
      ShellChatSessionMessage(
        direction: ShellSessionMessageDirection.received,
        isSubagent: true,
        sessionId: 'a',
        title: '测试助手',
        text: '',
        kind: ShellSessionMessageKind.completed,
      ),
    ),
    ShellChatRun(
      command: 'dart format .',
      summary: '格式化改动',
      recordedAtMs: _start + 300000,
    ),
    ShellChatEdit(path: 'lib/search.dart', addedLines: 1),
  ]),
  ShellChatSessionMessage(
    direction: ShellSessionMessageDirection.sent,
    sessionId: 'b',
    title: '桌面联调',
    text: '会转换吗？',
    recordedAtMs: _start + 331000,
  ),
  ShellChatParagraph(
    '[结果](report.md) [网页](https://example.com/result.md)\n\n```\n[test](ignore.md)\n```',
  ),
  ShellChatUserMessage(
    id: 'steer',
    text: '也处理首尾空格',
    recordedAtMs: _start + 410000,
  ),
  ShellChatToolGroup([
    ShellChatRun(
      command: 'dart analyze',
      summary: '检查空格处理',
      recordedAtMs: _start + 411000,
    ),
    ShellChatEdit(path: 'result.png', verb: '新建'),
  ]),
  ShellChatParagraph('![截图](result.png)'),
];
const _turn = ShellChatTurn(
  id: 't',
  question: '搜索忽略大小写',
  startedAtMs: _start,
  completedAtMs: _start + 580000,
  blocks: _blocks,
);

final _toggle = find.byKey(const ValueKey('chat-trajectory-toggle'));
final _page = find.byKey(const ValueKey('chat-trajectory-page'));

Future<void> _pump(
  WidgetTester tester, {
  double width = 1200,
  bool showComposer = false,
  List<ShellChatTurn> turns = const [_turn],
  _Opener? opener,
  _FolderOpener? folder,
  bool local = true,
  HydrateTurnCallback? hydrate,
}) async {
  tester.view.physicalSize = Size(width, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...guiFixtures(controller: _Controller.new, conversation: turns),
        if (opener != null || folder != null)
          daemonConnectionProvider.overrideWithValue(
            scriptedRepository({}, local: local).connection,
          ),
        if (folder != null) ...[
          workspaceOpenerProvider.overrideWithValue(folder),
          activeSessionCwdProvider.overrideWithValue('/home/dev/dwo'),
        ],
        chatFileOpenerProvider.overrideWithValue(opener ?? _Opener()),
      ],
      child: MaterialApp(
        theme: dwoMaterialTheme(Brightness.dark)
            .copyWith(platform: TargetPlatform.windows),
        home: Scaffold(
          body: ChatSurface(
            conversation: turns,
            showComposer: showComposer,
            onHydrateTurn: hydrate,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  test('streamed thought and answer keep their time and order without loading terminal output', () {
    final reducer = AcpReducer();
    void event(int offset, String kind, String id, String text) {
      applyNativeEvent(reducer, 's', {
        'recorded_at_ms': _start + offset,
        'payload': {
          'kind': kind,
          'turn_id': 't',
          'message_id': id,
          'step_id': 1,
          'delta': text,
          'content': [
            {'type': 'text', 'text': text},
          ],
        },
      });
    }

    event(0, 'user_prompt_submitted', 'u', '检查构建');
    event(1, 'turn_started', 't', '');
    event(300001, 'assistant_reasoning_delta', 'r', 'plan');
    event(300050, 'assistant_reasoning_delta', 'r', ' now');
    event(610000, 'assistant_delta', 'a', 'response');
    final turn = presentConversation(reducer.session('s')).single;
    final section = trajectorySections(turn).single;
    expect(section.slices.map((slice) => slice.startedAtMs), [
      _start + 300000,
      _start + 600000,
    ]);
    final thought = section.slices.first.steps.single as ShellChatThink;
    expect(thought.id, 'r');
    expect(thought.body, 'plan now');
    expect(section.slices.last.steps.single, isA<ShellChatParagraph>());
    expect(section.matches('plan'), isTrue);
    expect(section.matches('response'), isTrue);
  });

  test('thought excerpts load just the first page when available', () {
    final lazy = ShellChatThink.lazy(() => 'Lazy body');
    expect(lazy.previewText, 'Lazy body');
    final paged = ShellChatThink.paged(
      () => fail('An excerpt should not load the full transcript'),
      pageCount: () => 12,
      pageAt: (index) {
        expect(index, 0);
        return 'First page';
      },
    );
    expect(paged.previewText, 'First page');
  });

  testWidgets(
    'live thought and output stay selected and follow only while reading at the end',
    (tester) async {
      tester.view.physicalSize = const Size(1180, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final controller = _Controller();
      final data = ValueNotifier<String>('initial');
      addTearDown(data.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: guiFixtures(controller: () => controller),
          child: MaterialApp(
            theme: dwoMaterialTheme(Brightness.light),
            home: Scaffold(
              body: ValueListenableBuilder<String>(
                valueListenable: data,
                builder: (_, text, _) => ChatSurface(
                  showComposer: false,
                  conversation: [
                    ShellChatTurn(
                      id: 'live',
                      question: 'Build',
                      startedAtMs: _start,
                      completed: false,
                      blocks: [
                        ShellChatToolGroup([
                          ShellChatThink(
                            id: 'plan',
                            body: 'Thinking $text',
                            running: true,
                          ),
                          const ShellChatRun(
                            command: 'analyze',
                            summary: 'Run analyzer',
                          ),
                        ]),
                        ShellChatParagraph('Reply $text', id: 'answer'),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tap(tester, _toggle);
      final thought = find.byKey(const ValueKey('live:thought:plan'));
      final output = find.byKey(const ValueKey('live:output:answer'));
      final command = find.text('Run analyzer');
      for (final (row, label) in [
        (thought, 'Thinking initial'),
        (output, 'Reply initial'),
      ]) {
        final text = find.descendant(of: row, matching: find.byType(Text));
        expect(
          find.descendant(of: row, matching: find.byType(Icon)),
          findsOneWidget,
        );
        expect(tester.widget<Text>(text).data, label);
        expect(
          tester.widget<Text>(text).style,
          tester.widget<Text>(command).style,
        );
        expect(tester.getTopLeft(text).dx, tester.getTopLeft(command).dx);
      }
      expect(
        tester.getCenter(thought).dy,
        lessThan(tester.getCenter(command).dy),
      );
      expect(
        tester.getCenter(command).dy,
        lessThan(tester.getCenter(output).dy),
      );
      expect(find.text('工作中'), findsOneWidget);
      await _tap(tester, thought);
      final preview = find.byKey(const ValueKey('trajectory-detail'));
      final progress = find.descendant(
        of: preview,
        matching: find.byType(DwoStepSpinner),
      );
      expect(progress, findsNothing);
      final viewport = find.descendant(
        of: preview,
        matching: find.byType(ChatThoughtViewport),
      );
      final left = tester.getRect(
        find.byKey(const ValueKey('trajectory-left')),
      );
      expect(tester.getRect(preview).left, greaterThan(left.right));
      expect(tester.getSize(preview).width, greaterThan(left.width));
      expect(tester.getSize(preview).height, left.height);
      Offset titlePosition(String title) => tester.getTopLeft(
        find.descendant(of: preview, matching: find.text(title)),
      );
      final title = titlePosition('思考');
      expect(
        tester.widget<ChatThoughtViewport>(viewport).text,
        'Thinking initial',
      );
      data.value = 'continued';
      await tester.pumpAndSettle();
      expect(
        tester.widget<ChatThoughtViewport>(viewport).text,
        'Thinking continued',
      );
      await _tap(tester, output);
      expect(progress, findsNothing);
      expect(titlePosition('输出'), title);
      expect(
        tester.widget<ChatThoughtViewport>(viewport).text,
        'Reply continued',
      );
      data.value = List.generate(90, (i) => 'Row $i').join('\n');
      await tester.pumpAndSettle();
      final scroll = find
          .descendant(of: viewport, matching: find.byType(Scrollable))
          .first;
      final position = tester.state<ScrollableState>(scroll).position;
      expect(position.maxScrollExtent, greaterThan(0));
      expect(position.extentAfter, lessThan(2));
      await tester.drag(viewport, const Offset(0, 220));
      await tester.pumpAndSettle();
      final paused = position.pixels;
      expect(position.extentAfter, greaterThan(100));
      data.value += '\nAnother line';
      await tester.pumpAndSettle();
      expect(position.pixels, closeTo(paused, 1));
      await _tap(tester, output);
      expect(preview, findsNothing);
      await _tap(tester, command);
      expect(titlePosition('终端'), title);
      final close = find.byKey(const ValueKey('trajectory-terminal-close'));
      expect(tester.getCenter(close).dy, tester.getCenter(find.text('终端')).dy);
      expect(
        tester.getTopLeft(find.text('analyze')).dy,
        greaterThan(tester.getBottomLeft(close).dy),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'trajectory footer follows live session status even before the next block arrives',
    (tester) async {
      final controller = _Controller();
      final overrides = guiFixtures(controller: () => controller);
      Future<void> update(String state, String? stop, String expected) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              ...overrides,
              activeAcpSessionProvider.overrideWithValue(
                AcpSessionView(sessionId: 's', state: state, stopReason: stop),
              ),
            ],
            child: MaterialApp(
              theme: dwoMaterialTheme(Brightness.dark),
              home: const Scaffold(
                body: ChatSurface(conversation: [_turn], showComposer: false),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (_page.evaluate().isEmpty) await _tap(tester, _toggle);
        final status = find.byKey(const ValueKey('trajectory-status'));
        expect(tester.widget<Text>(status).data, expected);
      }

      await update('running', null, '工作中');
      await update('requires_action', null, '等待确认');
      await update('idle', 'cancelled', '已暂停');
      await update('running', null, '工作中');
      await update('idle', 'error', '失败');
      await update('idle', 'end_turn', '已完成');
    },
  );

  test('history preserves the first terminal timestamp, relay, steer and turn stop', () {
    Map<String, Object?> event(
      int offset,
      String kind,
      Map<String, Object?> fields,
    ) => {
      'recorded_at_ms': _start + offset,
      'payload': {'turn_id': 't', 'kind': kind, ...fields},
    };
    Map<String, Object?> prompt(String id) => {
      'message_id': id,
      'content': [
        {'type': 'text', 'text': id},
      ],
    };
    final turn = presentTranscriptTurn(
      turnId: 't',
      events: [
        event(0, 'user_prompt_submitted', prompt('question')),
        event(1200, 'tool_started', {
          'call': {
            'tool_call_id': 'run',
            'tool_name': 'run_task',
            'raw_input': {'cmd': 'ls'},
          },
        }),
        event(1800, 'terminal_opened', {
          'terminal_id': 'term',
          'tool_call_id': 'run',
          'command': 'ls',
        }),
        event(330000, 'tool_completed', {
          'result': {
            'tool_call_id': 'run',
            'tool_name': 'run_task',
            'output': {'terminal_id': 'term', 'status': 'completed'},
          },
        }),
        event(360000, 'user_prompt_submitted', {
          ...prompt('reply'),
          'source': 'session',
          'relay': {'session_id': 'other', 'title': 'Reviewer'},
        }),
        event(390000, 'user_prompt_submitted', prompt('steer')),
        event(410000, 'turn_completed', {}),
      ],
    )!;
    expect(turn.startedAtMs, _start);
    expect(turn.completedAtMs, _start + 410000);
    final sections = trajectorySections(turn);
    expect(sections, hasLength(2));
    expect(sections.first.slices, hasLength(2));
    expect(
      (sections.first.slices.first.steps.single as ShellChatRun).recordedAtMs,
      _start + 1200,
    );
    expect(
      sections.first.slices.last.threads['other']!.single.recordedAtMs,
      _start + 360000,
    );
    expect(sections.last.startedAtMs, _start + 390000);
  });

  test('workspace edits respect five-minute slices and legacy edit times', () {
    const turn = ShellChatTurn(
      id: 'files',
      startedAtMs: _start,
      blocks: [
        ShellChatToolGroup([
          ShellChatRun(command: 'ls', recordedAtMs: _start + 100),
          ShellChatEdit(path: 'a.dart', recordedAtMs: _start + 300000),
          ShellChatEdit(path: 'b.dart'),
          ShellChatEdit(path: 'failed.dart', failed: true),
        ]),
      ],
    );
    final slices = trajectorySections(turn, includeEdits: true).single.slices;
    expect(slices.first.steps.single, isA<ShellChatRun>());
    expect(slices.last.startedAtMs, _start + 300000);
    expect(slices.last.steps.cast<ShellChatEdit>().map((edit) => edit.path), [
      'a.dart',
      'b.dart',
    ]);
    final legacy = trajectorySections(turn).single.slices;
    expect(legacy.single.steps.single, isA<ShellChatRun>());
  });

  test('only activity is bucketed, files deduplicate per prompt, hidden links are ignored', () {
    final sections = trajectorySections(_turn);
    expect(sections.map((s) => s.prompt), ['搜索忽略大小写', '也处理首尾空格']);
    expect(sections.first.slices.map((s) => s.startedAtMs), [
      _start,
      _start + 300000,
    ]);
    expect(sections.first.slices.first.threads['a'], hasLength(2));
    expect(sections.first.slices.last.threads['b'], hasLength(1));
    expect(sections.first.artifacts, ['report.md']);
    expect(sections.last.artifacts, ['result.png']);
    expect(sections.last.slices.single.startedAtMs, _start + 410000);
  });

  test(
    'unpaired incoming messages keep their own timestamps around a steer',
    () {
      ShellChatSessionMessageTool reply(int offset) =>
          ShellChatSessionMessageTool(
            ShellChatSessionMessage(
              direction: ShellSessionMessageDirection.received,
              sessionId: 'peer',
              title: 'Peer',
              text: 'reply $offset',
              recordedAtMs: _start + offset,
            ),
          );
      final sections = trajectorySections(
        ShellChatTurn(
          id: 't',
          startedAtMs: _start,
          blocks: [
            ShellChatToolGroup([reply(7000)]),
            const ShellChatUserMessage(
              id: 's',
              text: 'steer',
              recordedAtMs: _start + 5000,
            ),
            ShellChatToolGroup([reply(6000)]),
          ],
        ),
      );
      expect(sections.first.slices, isEmpty);
      expect(sections.last.slices.single.threads['peer']!.map((m) => m.text), [
        'reply 6000',
        'reply 7000',
      ]);
    },
  );

  test('check and wait return results to the original request across buckets, steers and turns', () {
    List<Object?> event(
      String id,
      String tool,
      Map<String, Object?> input,
      Map<String, Object?> output,
      int at,
    ) => [
      {
        'recorded_at_ms': at,
        'payload': {
          'kind': 'assistant_completed',
          'turn_id': id,
          'message_id': 'm$at',
          'step_id': at - _start,
          'content': '',
          'tool_calls': [
            {'tool_name': tool, 'tool_call_id': 'c$at', 'raw_input': input},
          ],
        },
      },
      {
        'recorded_at_ms': at + 1,
        'payload': {
          'kind': 'tool_completed',
          'turn_id': id,
          'step_id': at - _start,
          'result': {
            'tool_call_id': 'c$at',
            'tool_name': tool,
            'output': {'tool': tool, ...output},
          },
        },
      },
    ];
    Map<String, Object?> prompt(String id, String text, int time) => {
      'recorded_at_ms': time,
      'payload': {
        'kind': 'user_prompt_submitted',
        'message_id': text,
        'turn_id': id,
        'before_step': text == 'Steer' ? 101 : 0,
        'content': [
          {'type': 'text', 'text': text},
        ],
      },
    };
    final launch = presentTranscriptTurn(
      turnId: 'one',
      events: [
        prompt('one', 'Start', _start),
        ...event(
          'one',
          'run_subagent',
          {
            'agents': [
              {'title': 'Backend', 'prompt': 'Check backend'},
              {'title': 'UI', 'prompt': 'Check UI'},
            ],
          },
          {
            'status': 'running',
            'agents': [
              {'agent_id': 'a', 'title': 'Backend', 'status': 'running'},
              {'agent_id': 'b', 'title': 'UI', 'status': 'running'},
            ],
          },
          _start + 100,
        ),
        prompt('one', 'Steer', _start + 120000),
        ...event(
          'one',
          'manage_subagent',
          {'action': 'check', 'agent_id': 'b'},
          {'status': 'error', 'error': 'lookup failed'},
          _start + 125000,
        ),
        ...event(
          'one',
          'manage_subagent',
          {'action': 'check', 'agent_id': 'a'},
          {
            'agent_id': 'a',
            'action': 'check',
            'status': 'completed',
            'answer': 'Backend OK',
          },
          _start + 1100000,
        ),
      ],
    )!;
    final later = presentTranscriptTurn(
      turnId: 'two',
      events: [
        prompt('two', 'Second turn', _start + 1200000),
        ...event(
          'two',
          'wait',
          {
            'agents': ['a', 'b'],
          },
          {
            'status': 'completed',
            'agents': [
              {'agent_id': 'a', 'status': 'completed', 'answer': 'Backend OK'},
              {'agent_id': 'b', 'status': 'completed', 'answer': 'UI OK'},
            ],
          },
          _start + 1250000,
        ),
      ],
    )!;
    final threads = TrajectoryThreads([launch, later]);
    final groups = trajectorySections(launch, threads: threads);
    expect(groups, hasLength(2));
    final first = groups.first.slices.single;
    expect(first.threads['a']!.map((m) => m.text), [
      'Check backend',
      'Backend OK',
    ]);
    expect(first.threads['b']!.map((m) => m.text), ['Check UI', 'UI OK']);
    expect(first.threads['b']!.last.recordedAtMs, _start + 1250001);
    expect(groups.last.slices, isEmpty);
    expect(
      trajectorySections(later, index: 1, threads: threads).single.slices,
      isEmpty,
    );
  });

  test('independent A2A rounds can finish in the opposite order', () {
    ShellChatSessionMessage send(String round) => ShellChatSessionMessage(
      sessionId: 'peer',
      title: 'Peer',
      text: 'send $round',
      roundId: round,
      direction: ShellSessionMessageDirection.sent,
    );
    ShellChatSessionMessage reply(String round) => ShellChatSessionMessage(
      sessionId: 'peer',
      title: 'Peer',
      text: 'reply $round',
      roundId: round,
      direction: ShellSessionMessageDirection.received,
      isReply: true,
    );
    final turns = [
      ShellChatTurn(id: 'old', blocks: [send('a')]),
      ShellChatTurn(id: 'new', blocks: [send('b'), reply('b'), reply('a')]),
    ];
    final threads = TrajectoryThreads(turns);
    for (final (i, id) in ['a', 'b'].indexed) {
      final group = trajectorySections(
        turns[i],
        index: i,
        threads: threads,
      ).single;
      expect(group.slices.single.threads['peer']!.map((m) => m.text), [
        'send $id',
        'reply $id',
      ]);
    }
  });

  testWidgets(
    'opening a request loads the full later receipt even when the spine omits the answer',
    (tester) async {
      final calls = <String>[];
      await _pump(
        tester,
        turns: const [
          ShellChatTurn(
            id: 'origin',
            question: 'Question',
            blocks: [
              ShellChatSessionMessage(
                sessionId: 'peer',
                title: 'Agent',
                text: 'Go',
                isSubagent: true,
                direction: ShellSessionMessageDirection.sent,
              ),
            ],
          ),
          ShellChatTurn(
            id: 'later',
            question: 'Another',
            detailLoaded: false,
            blocks: [
              ShellChatToolGroup([
                ShellChatActivity(
                  title: '等待',
                  category: '等待',
                  replies: [
                    ShellChatSessionMessage(
                      sessionId: 'peer',
                      title: 'Agent',
                      text: '',
                      isSubagent: true,
                      isReply: true,
                      direction: ShellSessionMessageDirection.received,
                    ),
                  ],
                ),
              ]),
            ],
          ),
        ],
        hydrate: (id, {extraTurnIds = const []}) async {
          calls.add(id);
        },
      );
      await _tap(tester, _toggle);
      expect(calls, ['later']);
      expect(find.text('Agent'), findsOneWidget);
    },
  );

  testWidgets(
    'one shared capsule keeps both actions available in either view',
    (tester) async {
      await _pump(tester);
      final position = tester.getCenter(_toggle);
      final controls = [
        for (final key in ['chat-session-capsule', 'capsule-overview-btn'])
          find.byKey(ValueKey(key)),
      ];
      final overview = find.byKey(const ValueKey('capsule-overview-btn'));
      final popover = find.byKey(const ValueKey('capsule-overview-popover'));
      await _tap(tester, overview);
      expect(popover, findsOneWidget);
      await _tap(tester, _toggle);
      expect(tester.getCenter(_toggle), position);
      expect(popover, findsNothing);
      for (final control in controls) {
        expect(control, findsOneWidget);
      }
      await _tap(tester, overview);
      expect(popover, findsOneWidget);
      await _tap(tester, _toggle);
      expect(tester.getCenter(_toggle), position);
      expect(popover, findsNothing);
      for (final control in controls) {
        expect(control, findsOneWidget);
      }
      await _tap(tester, overview);
      expect(popover, findsOneWidget);
    },
  );

  testWidgets(
    'start stays left, elapsed time and number stay right when folded',
    (tester) async {
      await _pump(tester, width: 500);
      await _tap(tester, _toggle);
      final number = find.text('#1');
      final elapsed = find.text('工作了 9 分 40 秒');
      final local = DateTime.fromMillisecondsSinceEpoch(_start);
      final start = find.text(local.toIso8601String().substring(11, 16));
      final title = find.text('搜索忽略大小写');
      final axis = tester
          .getCenter(find.byKey(const ValueKey('trajectory-track:t')))
          .dx;
      final tag = tester.getRect(number);
      final time = tester.getRect(elapsed);
      final clock = tester.getRect(start);
      final turn = find.byKey(const ValueKey('trajectory-turn:t'));
      expect(clock.right, lessThan(axis));
      expect(time.left, greaterThan(tester.getTopRight(title).dx));
      expect(time.right, lessThan(tag.left));
      expect(tag.right, closeTo(tester.getTopRight(turn).dx, .1));
      expect(tag.center.dy, closeTo(clock.center.dy, .5));
      expect(tag.center.dy, closeTo(time.center.dy, .5));
      expect(tester.getTopLeft(title).dx, greaterThan(axis));
      expect(find.textContaining('Turn '), findsNothing);
      expect(find.textContaining(RegExp(r'\d{4}-\d{2}-\d{2}')), findsNothing);
      await _tap(tester, title);
      expect(tester.getRect(start), clock);
      expect(tester.getRect(number), tag);
      expect(tester.getRect(elapsed), time);
      expect(tester.getSize(turn).height, 46);
    },
  );

  testWidgets('elapsed labels omit empty units and unknown durations', (
    tester,
  ) async {
    await _pump(
      tester,
      turns: [
        for (final seconds in [8, 120, 3723, null])
          ShellChatTurn(
            id: 'time-$seconds',
            question: 'Elapsed $seconds',
            startedAtMs: _start,
            completedAtMs: seconds == null ? null : _start + seconds * 1000,
          ),
      ],
    );
    tester.view.physicalSize = const Size(1200, 1500);
    await tester.pumpAndSettle();
    await _tap(tester, _toggle);
    expect(find.text('工作了 8 秒'), findsOneWidget);
    expect(find.text('工作了 2 分钟'), findsOneWidget);
    expect(find.text('工作了 1 小时 2 分 3 秒'), findsOneWidget);
    expect(find.text('#4'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('trajectory-turn:time-null')),
        matching: find.textContaining('工作了'),
      ),
      findsNothing,
    );
  });

  testWidgets(
    'wide trajectory centers all three columns and keeps chat width independent',
    (tester) async {
      await _pump(tester, width: 2100, showComposer: true);
      await _tap(tester, _toggle);
      final turn = find.byKey(const ValueKey('trajectory-turn:t'));
      final frame = tester.getRect(turn);
      expect(frame.center.dx, tester.getCenter(_page).dx);
      expect(frame.width, DwoMetrics.shellTrajectoryMaxWidth);
      expect(frame.width, greaterThan(DwoMetrics.shellChatColumnWidth));
      expect(
        tester.getSize(find.byKey(const ValueKey('trajectory-right'))).width,
        greaterThan(360),
      );
      tester.view.physicalSize = const Size(1200, 1000);
      await tester.pumpAndSettle();
      expect(tester.getSize(turn).width, lessThan(frame.width));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'compact workspace link opens the actual folder, file rows stay inline',
    (tester) async {
      final folder = _FolderOpener();
      await _pump(tester, folder: folder);
      await _tap(tester, _toggle);
      expect(find.text('lib/'), findsNothing);
      await _tap(tester, find.text('打开 dwo 文件夹'));
      await _tap(tester, find.byKey(const ValueKey('turn-changes-folder')));
      expect(folder.opened, ['/home/dev/dwo', '/home/dev/dwo']);
      await _tap(tester, find.text('search.dart'));
      expect(find.text('return query.trim();'), findsOneWidget);
      for (final width in [940.0, 840.0, 500.0]) {
        tester.view.physicalSize = Size(width, 1000);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'remote trajectory reviews recorded changes without a local open action',
    (tester) async {
      final folder = _FolderOpener();
      final opener = _Opener();
      await _pump(tester, folder: folder, opener: opener, local: false);
      await _tap(tester, _toggle);
      expect(find.text('远程'), findsOneWidget);
      expect(find.byKey(const ValueKey('turn-changes-folder')), findsNothing);
      expect(
        find.byKey(const ValueKey('trajectory-open:report.md')),
        findsNothing,
      );
      await _tap(tester, find.text('search.dart'));
      expect(find.text('return query.trim();'), findsOneWidget);
      final link = find.byKey(
        const ValueKey('trajectory-file:lib/search.dart'),
      );
      expect(tester.widget<InkWell>(link).onTap, isNull);
      await _tap(tester, find.byKey(const ValueKey('trajectory-line:1')));
      expect(find.text('无法读取当前文件，显示当时的变更'), findsOneWidget);
      expect(opener.opened, isEmpty);
      expect(folder.opened, isEmpty);
    },
  );

  testWidgets('activity, changes and artifacts share a neutral selection', (
    tester,
  ) async {
    await _pump(tester, opener: _Opener());
    await _tap(tester, _toggle);
    final theme = tester.element(_page).dwo;
    final fill = Color.alphaBlend(theme.glassTrack, theme.chatCodeSurface);
    for (final (column, label) in [
      ('left', '运行搜索回归'),
      ('right', 'search.dart'),
      ('right', 'report.md'),
    ]) {
      final text = find.descendant(
        of: find.byKey(ValueKey('trajectory-$column')),
        matching: find.text(label),
      );
      final background = find
          .ancestor(of: text, matching: find.byType(Material))
          .first;
      final initial = tester.getRect(background);
      expect(tester.widget<Material>(background).color, Colors.transparent);
      await _tap(tester, text);
      expect(tester.getRect(background), initial);
      expect(initial.height, 28);
      final material = tester.widget<Material>(background);
      expect(material.borderRadius, BorderRadius.circular(8));
      expect(material.color, fill);
      expect(tester.widget<Text>(text).style?.color, theme.textPrimary);
      final icon = find
          .descendant(of: background, matching: find.byType(Icon))
          .first;
      expect(tester.widget<Icon>(icon).color, theme.textPrimary);
      await _tap(tester, text);
      expect(tester.widget<Material>(background).color, Colors.transparent);
    }
  });

  testWidgets('trajectory uses Harmony except inside the terminal', (
    tester,
  ) async {
    await _pump(tester);
    await _tap(tester, _toggle);
    String? family(String text) =>
        tester.widget<Text>(find.text(text)).style?.fontFamily;
    for (final text in [
      '搜索忽略大小写',
      '#1',
      '工作了 9 分 40 秒',
      'Steer',
      'A2A',
      '×2',
      'report.md',
    ]) {
      expect(family(text), DwoFonts.ui, reason: text);
    }
    await _tap(tester, find.text('运行搜索回归'));
    expect(family('终端'), DwoFonts.ui);
    expect(find.text(r'$'), findsNothing);
    for (final text in ['dart test', 'tests passed', 'exit 0']) {
      expect(family(text), DwoFonts.mono, reason: text);
    }
    expect(family('工作了 9 分 40 秒'), DwoFonts.ui);
  });

  testWidgets(
    'single toggle preserves chat, terminal expansion, reply preview, fold and search',
    (tester) async {
      await _pump(tester);
      final at = tester.getCenter(_toggle);
      final capsule = find.byKey(const ValueKey('chat-session-capsule'));
      final rail = tester.widget<Container>(capsule);
      final radius = tester.getSize(capsule).width / 2;
      for (final style in [rail.decoration, rail.foregroundDecoration]) {
        expect(
          (style as BoxDecoration).borderRadius,
          BorderRadius.circular(radius),
        );
      }
      expect(tester.widget<DwoIconButton>(_toggle).radius, 16);
      expect(tester.getSize(capsule), const Size(42, 82));
      expect(tester.getCenter(capsule).dx, at.dx);
      expect(
        tester
                .getTopLeft(find.byKey(const ValueKey('capsule-overview-btn')))
                .dy -
            tester.getBottomLeft(_toggle).dy,
        8,
      );
      expect(_page, findsNothing);
      expect(find.text('查看轨迹'), findsNothing);
      await _tap(tester, _toggle);
      expect(tester.getCenter(_toggle), at);
      expect(tester.widget<DwoIconButton>(_toggle).radius, 16);
      expect(_page, findsOneWidget);
      final bottomFade = find.descendant(
        of: _page,
        matching: find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).gradient is LinearGradient &&
              ((w.decoration as BoxDecoration).gradient as LinearGradient)
                      .stops
                      ?.length ==
                  3,
        ),
      );
      expect(bottomFade, findsOneWidget);
      expect(
        tester.getBottomLeft(bottomFade).dy,
        tester.getBottomLeft(_page).dy,
      );
      expect(find.text('Steer'), findsOneWidget);
      expect(find.text('A2A'), findsOneWidget);
      expect(find.text('report.md'), findsOneWidget);
      expect(find.text('本轮修改 2 个文件'), findsOneWidget);
      expect(find.text('本轮产物 2 个'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('turn-changes:trajectory:t:steer')),
        findsNothing,
      );
      expect(find.text('tests passed', findRichText: true), findsNothing);
      final turn = find.byKey(const ValueKey('trajectory-turn:t'));
      final frame = tester.getRect(turn);
      final left = find.byKey(const ValueKey('trajectory-left'));
      final center = find.byKey(const ValueKey('trajectory-center'));
      final right = find.byKey(const ValueKey('trajectory-right'));
      final list = tester.getRect(left);
      final twoColumns = tester
          .getRect(center)
          .expandToInclude(tester.getRect(right));
      await _tap(tester, find.text('运行搜索回归', findRichText: true).first);
      expect(find.text('exit 0'), findsOneWidget);
      expect(find.text('tests passed'), findsOneWidget);
      final opened = tester.getRect(turn);
      final growth = opened.height - frame.height;
      expect(growth, greaterThan(0));
      expect(opened.topLeft, frame.topLeft);
      final expandedList = tester.getRect(left);
      expect(
        expandedList,
        Rect.fromLTRB(list.left, list.top, list.right, list.bottom + growth),
      );
      expect(
        tester.getRect(find.byKey(const ValueKey('trajectory-detail'))),
        Rect.fromLTRB(
          twoColumns.left,
          twoColumns.top,
          twoColumns.right,
          expandedList.bottom,
        ),
      );
      expect(
        tester.getBottomLeft(find.text('exit 0')).dy,
        closeTo(expandedList.bottom, 16),
      );
      expect(center, findsNothing);
      expect(right, findsNothing);
      await _tap(tester, find.text('格式化改动'));
      expect(find.text('exit 0'), findsNothing);
      expect(tester.getRect(left), expandedList);
      await _tap(
        tester,
        find.byKey(const ValueKey('trajectory-terminal-close')),
      );
      expect(tester.getRect(turn), frame);
      await _tap(tester, find.text('查看完整回复'));
      final thread = find.byKey(const ValueKey('trajectory-thread:a'));
      expect(thread, findsOneWidget);
      expect(
        find.descendant(of: thread, matching: find.byType(ChatMarkdown)),
        findsNWidgets(2),
      );
      Navigator.of(tester.element(find.byType(DwoFormDialog))).pop();
      await tester.pumpAndSettle();
      await _tap(tester, find.text('测试助手'));
      expect(thread, findsOneWidget);
      expect(
        find.descendant(
          of: thread,
          matching: find.textContaining('回归结果为十二项通过', findRichText: true),
        ),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(thread, findsNothing);
      expect(tester.getRect(turn), frame);
      await _tap(tester, find.text('搜索忽略大小写'));
      expect(find.text('report.md'), findsNothing);
      expect(find.text('搜索忽略大小写'), findsOneWidget);
      expect(tester.getSize(turn).height, 46);
      expect(find.text('已完成'), findsNothing);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '空格');
      await tester.pumpAndSettle();
      expect(find.text('搜索忽略大小写'), findsNothing);
      expect(find.text('也处理首尾空格'), findsOneWidget);
      expect(find.text('工作了 9 分 40 秒'), findsOneWidget);
      await _tap(tester, _toggle);
      expect(_page, findsNothing);
      expect(tester.getCenter(_toggle), at);
      expect(find.text('查看轨迹'), findsNothing);
    },
  );

  testWidgets('steers share one file card, counts and full diff history', (
    tester,
  ) async {
    await _pump(
      tester,
      turns: const [
        ShellChatTurn(
          id: 'review',
          question: 'Review',
          blocks: [
            ShellChatToolGroup([
              ShellChatEdit(
                path: 'lib/a.dart',
                diff: [
                  ShellChatDiffLine(
                    ShellChatDiffKind.added,
                    'first edit',
                    newLine: 1,
                  ),
                ],
              ),
              ShellChatEdit(path: 'lib/b.dart', addedLines: 2),
            ]),
            ShellChatParagraph('[Summary](report.md)'),
            ShellChatUserMessage(id: 'steer', text: 'Again'),
            ShellChatToolGroup([
              ShellChatEdit(
                path: 'lib/a.dart',
                diff: [
                  ShellChatDiffLine(
                    ShellChatDiffKind.removed,
                    'later edit',
                    oldLine: 1,
                  ),
                ],
              ),
              ShellChatEdit(path: 'lib/c.dart', addedLines: 3),
            ]),
            ShellChatParagraph('[Updated](report.md)'),
          ],
        ),
      ],
    );
    await _tap(tester, _toggle);
    final card = find.byKey(const ValueKey('turn-changes:trajectory:review'));
    expect(find.text('本轮修改 3 个文件'), findsOneWidget);
    expect(find.textContaining('本轮修改'), findsOneWidget);
    expect(find.text('a.dart'), findsOneWidget);
    expect(find.text('×2'), findsOneWidget);
    expect(find.text('+6'), findsOneWidget);
    expect(
      find.descendant(of: card, matching: find.text('report.md')),
      findsOneWidget,
    );
    expect(find.text('本轮产物 1 个'), findsOneWidget);
    await _tap(
      tester,
      find.byKey(const ValueKey('turn-change-open:lib/a.dart')),
    );
    expect(
      tester.getTopLeft(find.text('first edit')).dy,
      lessThan(tester.getTopLeft(find.text('later edit')).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'drag resizes only this turn, survives folding and resets on double click',
    (tester) async {
      await _pump(
        tester,
        turns: [
          _turn,
          const ShellChatTurn(id: 'next', question: 'Next'),
        ],
      );
      await _tap(tester, _toggle);
      final turn = find.byKey(const ValueKey('trajectory-turn:t'));
      final next = find.byKey(const ValueKey('trajectory-turn:next'));
      final handle = find.byKey(const ValueKey('trajectory-resize:t'));
      final detail = find.byKey(const ValueKey('trajectory-detail'));
      final other = tester.getSize(next);
      final overview = tester.getRect(turn);
      await _tap(
        tester,
        find.byKey(const ValueKey('turn-change-open:lib/search.dart')),
      );
      final preview = tester.getRect(detail);
      final before = tester.getRect(turn);
      final mouse = await tester.startGesture(
        tester.getCenter(handle),
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(0, 60));
      await tester.pump();
      await mouse.moveBy(const Offset(0, 72));
      await mouse.up();
      await tester.pumpAndSettle();
      final manual = tester.getRect(turn);
      expect(manual.top, before.top);
      expect(manual.height, closeTo(before.height + 132, 1));
      expect(tester.getRect(detail).height, closeTo(preview.height + 132, 1));
      expect(tester.getTopLeft(next).dy, manual.bottom);
      expect(tester.getSize(next), other);
      await _tap(tester, find.text('搜索忽略大小写'));
      expect(handle, findsNothing);
      expect(tester.getSize(turn).height, 46);
      await _tap(tester, find.text('搜索忽略大小写'));
      expect(tester.getRect(turn), manual);
      await _tap(
        tester,
        find.byKey(const ValueKey('turn-change-open:lib/search.dart')),
      );
      expect(tester.getRect(turn), manual);
      await _tap(tester, find.text('运行搜索回归'));
      expect(tester.getRect(turn), manual);
      expect(tester.getSize(detail).height, closeTo(preview.height + 132, 1));
      await _tap(
        tester,
        find.byKey(const ValueKey('trajectory-terminal-close')),
      );
      await tester.tap(handle);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tap(handle);
      await tester.pumpAndSettle();
      expect(tester.getRect(turn), overview);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'long output fills the preview and scrolls between the command and footer',
    (tester) async {
      var loaded = false;
      final command = List.generate(40, (i) => 'echo $i').join('\n');
      await _pump(
        tester,
        width: 500,
        turns: [
          ShellChatTurn(
            id: 'log',
            question: 'Log',
            blocks: [
              ShellChatToolGroup([
                ShellChatRun(
                  command: command,
                  summary: 'Read logs',
                  exitCode: 0,
                  loadOutput: () {
                    loaded = true;
                    return List.generate(
                      100,
                      (i) => ShellChatOutputLine('row $i'),
                    );
                  },
                ),
              ]),
            ],
          ),
        ],
      );
      await _tap(tester, _toggle);
      expect(loaded, isFalse);
      await _tap(tester, find.text('Read logs'));
      final detail = find.byKey(const ValueKey('trajectory-detail'));
      final output = find.descendant(
        of: detail,
        matching: find.byType(ListView),
      );
      final handle = find.byKey(const ValueKey('trajectory-resize:log'));
      final card = tester.getRect(detail);
      final original = tester.getRect(output);
      final fade = find.descendant(
        of: detail,
        matching: find.byType(DwoScrollFade),
      );
      expect(
        tester.widget<DwoScrollFade>(fade).fadeColor,
        tester.element(detail).dwo.surface,
      );
      expect(original.height, greaterThan(DwoMetrics.shellChatCodeHeight));
      expect(original.bottom, closeTo(card.bottom - 40, 12));
      expect(find.text('row 99').hitTestable(), findsOneWidget);
      await tester.drag(handle, const Offset(0, 110));
      await tester.pumpAndSettle();
      expect(tester.getSize(output).height, closeTo(original.height + 110, 1));
      await tester.drag(handle, const Offset(0, -90));
      await tester.pumpAndSettle();
      expect(find.text('row 99').hitTestable(), findsOneWidget);
      final footer = tester.getRect(find.text('exit 0'));
      await tester.drag(output, const Offset(0, 450));
      await tester.pumpAndSettle();
      expect(tester.getRect(find.text('exit 0')), footer);
      expect(find.text('row 99').hitTestable(), findsNothing);
      // The center of a 40-line command is outside its scroll viewport.
      final commandText = find.text(command, findRichText: true).first;
      await tester.tapAt(tester.getTopLeft(commandText) + const Offset(12, 10));
      await tester.pumpAndSettle();
      expect(tester.getSize(output).height, greaterThan(original.height + 20));
      expect(tester.getRect(find.text('exit 0')), footer);
      await tester.drag(handle, const Offset(0, -500));
      await tester.pumpAndSettle();
      await _tap(tester, commandText);
      expect(tester.getSize(output).height, greaterThan(0));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('opening the last short turn keeps the larger preview in view', (
    tester,
  ) async {
    final turns = [
      for (var i = 0; i < 12; i++)
        ShellChatTurn(
          id: 'row-$i',
          question: 'Question $i',
          blocks: [
            ShellChatToolGroup([
              ShellChatRun(command: 'echo $i', summary: 'Print $i'),
            ]),
          ],
        ),
    ];
    await _pump(tester, turns: turns, showComposer: true);
    await _tap(tester, _toggle);
    await _tap(tester, find.text('Print 11'));
    final page = tester.getRect(_page);
    final last = tester.getRect(
      find.byKey(const ValueKey('trajectory-turn:row-11')),
    );
    expect(last.top, greaterThanOrEqualTo(page.top));
    final composer = find.byKey(const ValueKey('chat-shared-composer'));
    expect(
      tester.getTopLeft(composer).dy - last.bottom,
      closeTo(DwoMetrics.shellChatGap, .1),
    );
    expect(
      find.byKey(const ValueKey('trajectory-resize:row-11')).hitTestable(),
      findsOneWidget,
    );
  });

  testWidgets('folding removes the body and rail jumps respect compact rows', (
    tester,
  ) async {
    final turns = List.generate(
      20,
      (i) => ShellChatTurn(
        id: 'fold-$i',
        question: 'Question $i',
        blocks: [ShellChatParagraph('Reply $i')],
      ),
    );
    await _pump(tester, turns: turns);
    await _tap(tester, _toggle);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(600, 500));
    addTearDown(mouse.removePointer);
    Future<void> jump(int i) async {
      await mouse.moveTo(const Offset(4, 500));
      await tester.pumpAndSettle();
      await _tap(tester, find.byKey(ValueKey('chat-rail-$i')));
      await mouse.moveTo(const Offset(600, 500));
      await tester.pumpAndSettle();
    }

    Finder turn(int i) => find.byKey(ValueKey('trajectory-turn:fold-$i'));
    double top(int i) => tester.getTopLeft(turn(i)).dy;
    await jump(1);
    final first = top(1);
    final compact = top(2) - first;
    expect(compact, inExclusiveRange(46, 336));
    await _tap(tester, find.text('Question 1'));
    expect(top(2) - first, 46);
    expect(find.text('Question 1'), findsOneWidget);
    expect(find.text('Reply 1'), findsNothing);
    await _tap(tester, find.text('Question 2'));
    expect(top(3) - first, 92);
    await jump(19);
    expect(find.text('Question 19').hitTestable(), findsOneWidget);
    await jump(7);
    expect(top(7), closeTo(first, .1));
    await jump(1);
    expect(top(2) - top(1), 46);
    await _tap(tester, find.text('Question 1'));
    expect(top(2) - top(1), compact);
    expect(top(3) - top(2), 46);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'review opens inline, filename opens editor and source jumps to the matching line',
    (tester) async {
      final opener = _Opener();
      await _pump(tester, opener: opener);
      await _tap(tester, _toggle);
      final right = find.byKey(const ValueKey('trajectory-right'));
      final files = tester.getRect(right);
      final left = tester.getRect(
        find.byKey(const ValueKey('trajectory-left')),
      );
      final center = tester.getRect(
        find.byKey(const ValueKey('trajectory-center')),
      );
      final track = find.byKey(const ValueKey('trajectory-track:t'));
      final axis = tester.getRect(track);
      await _tap(
        tester,
        find.byKey(const ValueKey('turn-change-open:lib/search.dart')),
      );
      expect(find.text('返回轨迹'), findsNothing);
      final preview = tester.getRect(
        find.byKey(const ValueKey('trajectory-detail')),
      );
      expect(preview.left, greaterThan(axis.right));
      expect(preview.left, lessThan(left.center.dx));
      expect(preview.right, closeTo(center.right, .01));
      final expandedFiles = tester.getRect(right);
      expect(expandedFiles.topLeft, files.topLeft);
      expect(expandedFiles.height, greaterThan(files.height));
      expect(preview.bottom, expandedFiles.bottom);
      expect(tester.getRect(track).topLeft, axis.topLeft);
      expect(find.text('运行搜索回归'), findsNothing);
      expect(find.text('return query.trim();'), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.text('return query.trim();'))
            .style
            ?.fontFamily,
        DwoFonts.ui,
      );
      expect(
        find.ancestor(
          of: find.text('return query.trim();'),
          matching: find.byType(DwoScrollFade),
        ),
        findsOneWidget,
      );
      expect(find.text('测试助手'), findsNothing);
      expect(opener.opened, isEmpty);
      await _tap(
        tester,
        find.byKey(const ValueKey('trajectory-file:lib/search.dart')),
      );
      expect(opener.opened, ['lib/search.dart']);
      await _tap(tester, find.byKey(const ValueKey('trajectory-line:1')));
      final focus = find.byKey(const ValueKey('trajectory-focus:210'));
      expect(focus, findsOneWidget);
      expect(tester.getCenter(focus).dy, closeTo(500, 100));
      Navigator.of(tester.element(focus)).pop();
      await tester.pumpAndSettle();
      await _tap(tester, find.byKey(const ValueKey('trajectory-line:0')));
      expect(find.text('已删除的行'), findsOneWidget);
      Navigator.of(tester.element(find.byType(DwoDialogShell))).pop();
      await tester.pumpAndSettle();
      await _tap(tester, find.text('report.md'));
      expect(
        find.byKey(const ValueKey('trajectory-artifact:report.md')),
        findsOneWidget,
      );
      expect(find.text('line 1'), findsOneWidget);
      expect(tester.getRect(right), expandedFiles);
      expect(opener.opened, ['lib/search.dart']);
      await _tap(
        tester,
        find.byKey(const ValueKey('trajectory-open:report.md')),
      );
      expect(opener.opened, ['lib/search.dart', 'report.md']);
    },
  );

  testWidgets('only markers move with the terminal list in a tall turn', (
    tester,
  ) async {
    final turns = [
      const ShellChatTurn(id: 'small', question: 'Short turn'),
      ShellChatTurn(
        id: 'busy',
        question: 'Long turn',
        startedAtMs: _start,
        completedAtMs: _start + 7200000,
        blocks: [
          ShellChatToolGroup([
            for (var i = 0; i < 20; i++)
              ShellChatRun(
                command: 'run $i',
                summary: 'Command $i',
                recordedAtMs: _start + 60000 * i,
                output: [ShellChatOutputLine('Output $i')],
              ),
            const ShellChatEdit(path: 'lib/search.dart', addedLines: 1),
          ]),
          const ShellChatSessionMessage(
            direction: ShellSessionMessageDirection.sent,
            sessionId: 'peer',
            title: '测试助手',
            text: '检查大小写。',
          ),
          const ShellChatParagraph('[结果](report.md)'),
        ],
      ),
      const ShellChatTurn(id: 'last', question: 'Last turn'),
    ];
    await _pump(tester, turns: turns);
    await _tap(tester, _toggle);
    final busy = find.byKey(const ValueKey('trajectory-turn:busy'));
    final axis = find.byKey(const ValueKey('trajectory-track:busy'));
    final command = find.text('Command 5');
    final marker = find.byKey(
      const ValueKey('trajectory-time:busy:${_start + 300000}:run:0'),
    );
    final line = tester.getRect(axis);
    final fixed = [
      busy,
      axis,
      find.byKey(const ValueKey('trajectory-rail')),
      find.text('Long turn'),
      find.text('Last turn'),
      find.text('测试助手'),
      find.text('report.md'),
      find.text('已完成'),
    ];
    final rects = fixed.map(tester.getRect).toList();
    expect(line.height, greaterThan(240));
    expect(tester.getSize(busy).height, 504);
    for (final id in ['small', 'last']) {
      expect(
        tester.getSize(find.byKey(ValueKey('trajectory-turn:$id'))).height,
        lessThan(336),
      );
    }
    final dot = find.byKey(
      const ValueKey('trajectory-dot:busy:${_start + 300000}:run:0'),
    );
    expect(
      find.byKey(const ValueKey('trajectory-dot:busy:$_start:run:1')),
      findsNothing,
    );
    expect(tester.getCenter(dot).dx, closeTo(line.center.dx, .01));
    final before = tester.getCenter(command);
    expect(tester.getCenter(marker).dy, closeTo(before.dy, 1));
    await tester.sendEventToBinding(
      PointerScrollEvent(position: before, scrollDelta: const Offset(0, 96)),
    );
    await tester.pumpAndSettle();
    expect(tester.getCenter(command).dy, closeTo(before.dy - 96, 1));
    expect(tester.getCenter(marker).dy, closeTo(before.dy - 96, 1));
    expect(tester.getCenter(dot).dy, closeTo(before.dy - 96, 1));
    expect(fixed.map(tester.getRect), rects);
    await _tap(tester, command);
    expect(find.text('Output 5'), findsOneWidget);
    expect(tester.getRect(axis), line);
    final output = tester.getRect(find.text('Output 5'));
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(command),
        scrollDelta: const Offset(0, 32),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.getCenter(marker).dy, closeTo(before.dy - 128, 1));
    expect(tester.getRect(find.text('Output 5')), output);
    await _tap(tester, command);
    expect(fixed.map(tester.getRect), rects);
    await _tap(
      tester,
      find.byKey(const ValueKey('turn-change-open:lib/search.dart')),
    );
    expect(tester.getRect(axis), line);
    expect(tester.getCenter(marker).dy, closeTo(before.dy - 128, 1));
    await _tap(
      tester,
      find.byKey(const ValueKey('turn-change-open:lib/search.dart')),
    );
    expect(tester.getCenter(command).dy, closeTo(before.dy - 128, 1));
    expect(fixed.map(tester.getRect), rects);
    await tester.sendEventToBinding(
      PointerScrollEvent(position: before, scrollDelta: const Offset(0, 128)),
    );
    await tester.pumpAndSettle();
    expect(marker.hitTestable(), findsNothing);
    expect(command.hitTestable(), findsNothing);
    expect(fixed.map(tester.getRect), rects);
    await tester.sendEventToBinding(
      PointerScrollEvent(position: before, scrollDelta: const Offset(0, -256)),
    );
    await tester.pumpAndSettle();
    expect(tester.getCenter(command), before);
    expect(tester.getCenter(dot).dy, closeTo(before.dy, 1));
    expect(tester.getCenter(marker).dy, closeTo(before.dy, 1));
    expect(fixed.map(tester.getRect), rects);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the trajectory rail previews turns and jumps within the filtered results',
    (tester) async {
      final turns = List.generate(
        24,
        (i) => ShellChatTurn(
          id: 'q$i',
          question: i.isEven ? 'Match $i' : 'Other $i',
          blocks: [ShellChatParagraph('Answer $i')],
        ),
      );
      await _pump(tester, turns: turns);
      await _tap(tester, _toggle);
      final tick = find.byKey(const ValueKey('chat-rail-1'));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(600, 600));
      await mouse.moveTo(const Offset(4, 500));
      await tester.pumpAndSettle();
      await mouse.moveTo(tester.getCenter(tick));
      await tester.pumpAndSettle();
      final card = find.byKey(const ValueKey('chat-rail-preview'));
      expect(
        find.descendant(of: card, matching: find.text('Other 1')),
        findsOneWidget,
      );
      await _tap(tester, tick);
      await mouse.moveTo(const Offset(500, 500));
      await tester.pumpAndSettle();
      expect(find.text('Other 1').hitTestable(), findsOneWidget);
      expect(tester.getSize(tick).width, DwoMetrics.shellChatRailTickActive);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Match');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-rail-12')), findsNothing);
      await mouse.moveTo(const Offset(4, 500));
      await tester.pumpAndSettle();
      await _tap(tester, find.byKey(const ValueKey('chat-rail-4')));
      await mouse.removePointer();
      await tester.pumpAndSettle();
      expect(find.text('Match 8').hitTestable(), findsOneWidget);
      expect(find.text('Match 0').hitTestable(), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'jumping to an unloaded turn follows its id over multiple pages',
    (tester) async {
      final index = List.generate(
        18,
        (i) => ShellChatTurnIndexItem(
          id: 't$i',
          userPreview: 'Preview $i',
          startedAtMs: _start + i * 60000,
        ),
      );
      final first = ValueNotifier(6);
      addTearDown(first.dispose);
      var pages = 0;
      tester.view.physicalSize = const Size(1200, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: guiFixtures(controller: _Controller.new),
          child: MaterialApp(
            theme: dwoMaterialTheme(Brightness.dark)
                .copyWith(platform: TargetPlatform.windows),
            home: Scaffold(
              body: ValueListenableBuilder<int>(
                valueListenable: first,
                builder: (context, loadedFrom, _) => ChatSurface(
                  conversation: [
                    for (final (i, item) in index.indexed)
                      ShellChatTurn(
                        id: item.id,
                        loaded: i >= loadedFrom,
                        question: i >= loadedFrom ? 'Question $i' : null,
                        // Keep the normal transcript's prefetch window away
                        // from the unloaded rows until the rail is clicked.
                        blocks: [
                          if (i >= loadedFrom)
                            ShellChatParagraph(
                              List.filled(14, 'Answer $i').join('\n\n'),
                            ),
                        ],
                      ),
                  ],
                  turnIndex: index,
                  showComposer: false,
                  onLoadOlderSpine: () async {
                    pages++;
                    first.value -= 3;
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _tap(tester, _toggle);
      expect(pages, 0);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(600, 500));
      await mouse.moveTo(const Offset(5, 500));
      await tester.pumpAndSettle();
      await _tap(tester, find.byKey(const ValueKey('chat-rail-1')));
      await mouse.removePointer();
      await tester.pumpAndSettle();
      expect(pages, 2);
      expect(find.text('Question 1').hitTestable(), findsOneWidget);
      expect(find.text('Question 17').hitTestable(), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'trajectory shares the composer and leaves room for multiline drafts',
    (tester) async {
      final turns = List.generate(
        65,
        (i) => ShellChatTurn(
          id: 'turn-$i',
          question: 'Question $i',
          startedAtMs: _start + 60000 * i,
          blocks: const [
            ShellChatToolGroup([ShellChatRun(command: 'hidden_command')]),
          ],
        ),
      );
      await _pump(tester, turns: turns, showComposer: true);
      final composer = find.byType(EditableText).first;
      await tester.enterText(composer, 'draft stays here');
      await tester.pumpAndSettle();
      final oldInput = tester.state<EditableTextState>(composer);
      await _tap(tester, _toggle);
      expect(find.text('Question 64').hitTestable(), findsOneWidget);
      expect(composer.hitTestable(), findsOneWidget);
      expect(tester.state<EditableTextState>(composer), same(oldInput));
      expect(oldInput.widget.controller.text, 'draft stays here');
      final wrap = find.byKey(const ValueKey('chat-shared-composer'));
      final last = find.byKey(const ValueKey('trajectory-turn:turn-64'));
      double clearance() =>
          tester.getTopLeft(wrap).dy - tester.getBottomLeft(last).dy;
      expect(clearance(), closeTo(DwoMetrics.shellChatGap, .1));
      final initialTop = tester.getTopLeft(wrap).dy;
      const draft = '在轨迹中继续写\n第二行\n第三行\n第四行';
      await tester.enterText(composer, draft);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(wrap).dy, lessThan(initialTop));
      expect(clearance(), closeTo(DwoMetrics.shellChatGap, .1));
      expect(find.text('hidden_command', findRichText: true), findsNothing);
      await tester.drag(
        find.byType(CustomScrollView).first,
        const Offset(0, 950),
      );
      await tester.pumpAndSettle();
      expect(find.text('Question 64').hitTestable(), findsNothing);
      await tester.enterText(composer, 'still reading history');
      await tester.pumpAndSettle();
      expect(find.text('Question 64').hitTestable(), findsNothing);
      await _tap(tester, _toggle);
      expect(tester.state<EditableTextState>(composer), same(oldInput));
      expect(oldInput.widget.controller.text, 'still reading history');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'full message and reply open the thread at the start of the selected bubble',
    (tester) async {
      final messages = List.generate(
        4,
        (i) => ShellChatSessionMessage(
          direction: i.isEven
              ? ShellSessionMessageDirection.sent
              : ShellSessionMessageDirection.received,
          sessionId: 'agent',
          title: 'Agent',
          text: List.generate(
            56,
            (line) => 'Message $i line $line',
          ).join('\n\n'),
          isSubagent: true,
        ),
      );
      await _pump(
        tester,
        turns: [ShellChatTurn(id: 't', question: 'Question', blocks: messages)],
      );
      await _tap(tester, _toggle);
      final thread = find.byKey(const ValueKey('trajectory-thread:agent'));
      final bubbles = find.descendant(
        of: thread,
        matching: find.byType(ChatMarkdown),
      );
      for (final (link, index) in [('查看完整回复', 3), ('查看完整消息', 2)]) {
        final trigger = find.text(link).last;
        await tester.ensureVisible(trigger);
        await tester.pumpAndSettle();
        final before = tester.getRect(trigger);
        await _tap(tester, trigger);
        expect(thread, findsOneWidget);
        expect(
          tester.widgetList<ChatMarkdown>(bubbles).map((w) => w.data),
          messages.map((m) => m.text),
        );
        final frame = tester.getRect(thread);
        expect(
          tester.getTopLeft(bubbles.at(index)).dy,
          inInclusiveRange(frame.top + 40, frame.center.dy),
        );
        expect(
          tester.getTopLeft(bubbles.at(index - 1)).dy,
          lessThan(frame.top),
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(tester.getRect(trigger), before);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('each conversation scrolls independently within a 168 px group', (
    tester,
  ) async {
    final messages = List.generate(
      16,
      (i) => ShellChatSessionMessage(
        direction: i.isEven
            ? ShellSessionMessageDirection.sent
            : ShellSessionMessageDirection.received,
        sessionId: 'child',
        title: 'Test',
        text: 'Bubble $i',
        isSubagent: true,
      ),
    );
    await _pump(
      tester,
      turns: [
        ShellChatTurn(id: 'demo', question: 'Question', blocks: messages),
      ],
    );
    await _tap(tester, _toggle);
    final box = find.byKey(const ValueKey('tool-group-scroll-box'));
    expect(tester.getSize(box).height, 168);
    final fade = tester.widget<DwoScrollFade>(
      find.descendant(of: box, matching: find.byType(DwoScrollFade)),
    );
    expect(fade.edgeFade, DwoMetrics.shellChatBubbleScrollFade);
    expect(fade.fadeColor, isNull);
    expect(find.text('Bubble 15').hitTestable(), findsOneWidget);
    expect(find.text('Bubble 0').hitTestable(), findsNothing);
    final header = tester.getTopLeft(find.text('Question'));
    await tester.drag(box, const Offset(0, 800));
    await tester.pumpAndSettle();
    expect(find.text('Bubble 0').hitTestable(), findsOneWidget);
    expect(tester.getTopLeft(find.text('Question')), header);
  });

  testWidgets('narrow view hydrates history on demand and does not overflow', (
    tester,
  ) async {
    final calls = <String>[];
    await _pump(
      tester,
      width: 500,
      turns: const [
        ShellChatTurn(
          id: 't',
          question: '搜索忽略大小写',
          blocks: _blocks,
          startedAtMs: _start,
          detailLoaded: false,
          mergedTurnIds: ['extra'],
        ),
      ],
      hydrate: (id, {extraTurnIds = const []}) async {
        calls.addAll([id, ...extraTurnIds]);
      },
    );
    await _tap(tester, _toggle);
    expect(tester.takeException(), isNull);
    expect(calls, isEmpty);
    await _tap(tester, find.text('运行搜索回归', findRichText: true).first);
    expect(calls, ['t', 'extra']);
    expect(find.text('tests passed'), findsOneWidget);
    final frame = find.byKey(const ValueKey('trajectory-turn:t'));
    final initial = tester.getRect(frame);
    await _tap(tester, find.byKey(const ValueKey('trajectory-tab:1')));
    expect(find.text('测试助手'), findsOneWidget);
    expect(find.text('tests passed'), findsNothing);
    await _tap(tester, find.byKey(const ValueKey('trajectory-tab:2')));
    await _tap(
      tester,
      find.byKey(const ValueKey('turn-change-open:lib/search.dart')),
    );
    expect(find.text('return query.trim();'), findsOneWidget);
    expect(tester.getRect(frame), initial);
    await _tap(tester, find.byKey(const ValueKey('trajectory-tab:0')));
    expect(find.text('运行搜索回归'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
