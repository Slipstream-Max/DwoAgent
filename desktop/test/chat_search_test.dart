import 'dart:async';

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_search.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:dwo_desktop/features/shell/widget/shell_titlebar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';

Future<void> _findShortcut(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

class _TestShellController extends ShellController {
  _TestShellController(this._patch) : super(fixtureMode: true);

  final ShellState Function(ShellState base) _patch;

  @override
  ShellState build() => _patch(super.build());
}

Widget _surfaceHarness({
  required List<ShellChatTurn> conversation,
  Brightness brightness = Brightness.light,
}) {
  final shellController = _TestShellController(
    (base) => base.copyWith(
      projects: const [],
      tabs: const [
        ShellTab(
          id: 'tab-search',
          kind: ShellTabKind.session,
          title: '会话搜索测试',
          sessionId: 'session-search',
          hasConversation: true,
        ),
      ],
      activeTabId: 'tab-search',
    ),
  );

  return ProviderScope(
    overrides: [
      ...guiFixtures(
        controller: () => shellController,
        conversation: conversation,
      ),
    ],
    child: MaterialApp(
      theme: dwoMaterialTheme(brightness)
          .copyWith(platform: TargetPlatform.windows),
      home: Scaffold(
        body: Column(
          children: [
            const ShellTitlebar(),
            Expanded(child: ChatSurface(conversation: conversation)),
          ],
        ),
      ),
      builder: (context, child) =>
          Material(type: MaterialType.transparency, child: child),
    ),
  );
}

int _countSpansWithBackground(WidgetTester tester, Color color) {
  var count = 0;
  void walk(InlineSpan span) {
    if (span is TextSpan) {
      if (span.style?.backgroundColor == color &&
          (span.text?.isNotEmpty ?? false)) {
        count++;
      }
      if (span.children case final children?) {
        for (final child in children) {
          walk(child);
        }
      }
    }
  }

  for (final rich in tester.widgetList<RichText>(find.byType(RichText))) {
    walk(rich.text);
  }
  return count;
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  group('buildChatSearchSnapshot', () {
    const sampleTurns = <ShellChatTurn>[
      ShellChatTurn(
        id: 'turn-1',
        question: '检查一下 DWO_TUNNEL_TARGET 和 tunnel 端口',
        blocks: [
          ShellChatToolGroup([
            ShellChatThink(body: '内部思考也提到 tunnel，但不应被搜到'),
            ShellChatRead('crates/dwo-tunnels/src/tunnel.rs'),
            ShellChatEdit(
              path: 'crates/dwo-tunnels/src/tunnel.rs',
              diff: [
                ShellChatDiffLine(
                  ShellChatDiffKind.added,
                  'fn tunnel_diff_line() {}',
                  newLine: 1,
                ),
              ],
            ),
            ShellChatRun(
              command: 'cargo test -p dwo-tunnels --ignored-command-token',
              summary: '验证 tunnel 端口转发',
              output: [
                ShellChatOutputLine('stdout also mentions tunnel output'),
              ],
            ),
            ShellChatActivity(
              title: '子会话',
              category: 'subagent',
              detail: 'activity tunnel detail',
            ),
          ]),
          ShellChatUserMessage(id: 'steer-1', text: '顺便看下 tunnel 超时'),
          ShellChatParagraph(
            '代理会通过 `DWO_TUNNEL_TARGET` 把公网 **tunnel** 请求转到本地：\n\n'
            '```rust\n'
            'let target = std::env::var("DWO_TUNNEL_TARGET")?;\n'
            'tunnel::serve_forward(listener, &target).await?;\n'
            '```',
          ),
        ],
      ),
      ShellChatTurn(
        id: 'turn-unloaded',
        question: '未加载轮次的 tunnel 不参与搜索',
        loaded: false,
      ),
    ];

    test(
      'searches prompts, steering prompts, agent answers, and terminal summaries only',
      () {
        final snapshot = buildChatSearchSnapshot(
          open: true,
          query: const ChatSearchQuery(text: 'tunnel'),
          conversation: sampleTurns,
          extractMarkdownSegments: extractChatMarkdownSearchSegments,
        );

        // Expected matches (case-insensitive):
        // 1-2: question ("DWO_TUNNEL_TARGET", "tunnel")
        // 3:   terminal run summary ("验证 tunnel 端口转发")
        // 4:   steering prompt ("顺便看下 tunnel 超时")
        // 5-8: answer paragraph ("DWO_TUNNEL_TARGET", "tunnel", code "DWO_TUNNEL_TARGET", code "tunnel")
        // Excluded: Think, Read, Edit diff, Run output, Run raw command (since summary exists), Activity, unloaded turn.
        expect(snapshot.matches.length, 8);
        expect(snapshot.matches[0].targetId, ChatSearchTargetIds.question('turn-1'));
        expect(snapshot.matches[1].targetId, ChatSearchTargetIds.question('turn-1'));
        expect(
          snapshot.matches[2].targetId,
          ChatSearchTargetIds.terminalRun('turn-1', 0, 3),
        );
        expect(snapshot.matches[2].inCompletedProcess, isTrue);
        expect(
          snapshot.matches[2].toolGroupId,
          ChatSearchTargetIds.toolGroup('turn-1', 0),
        );
        expect(
          snapshot.matches[3].targetId,
          ChatSearchTargetIds.userMessage('turn-1', 'steer-1', 1),
        );
        expect(snapshot.matches[3].inCompletedProcess, isFalse);
        expect(
          snapshot.matches[4].targetId,
          ChatSearchTargetIds.paragraph('turn-1', 2),
        );
        expect(snapshot.matches[4].inCompletedProcess, isFalse);
      },
    );

    test('respects case sensitivity, whole word (ASCII & CJK), and regex', () {
      final caseSensitive = buildChatSearchSnapshot(
        open: true,
        query: const ChatSearchQuery(text: 'TUNNEL', matchCase: true),
        conversation: sampleTurns,
        extractMarkdownSegments: extractChatMarkdownSearchSegments,
      );
      expect(caseSensitive.matches.length, 3);

      final wholeWord = buildChatSearchSnapshot(
        open: true,
        query: const ChatSearchQuery(text: 'tunnel', wholeWord: true),
        conversation: sampleTurns,
        extractMarkdownSegments: extractChatMarkdownSearchSegments,
      );
      // Matches standalone `tunnel` and `tunnel::serve_forward`, excludes `DWO_TUNNEL_TARGET`.
      expect(wholeWord.matches.length, 5);

      final cjkWholeWord = buildChatSearchSnapshot(
        open: true,
        query: const ChatSearchQuery(text: '端口', wholeWord: true),
        conversation: sampleTurns,
        extractMarkdownSegments: extractChatMarkdownSearchSegments,
      );
      expect(cjkWholeWord.matches.length, 2);

      final regex = buildChatSearchSnapshot(
        open: true,
        query: const ChatSearchQuery(
          text: r'DWO_[A-Z_]+',
          useRegex: true,
          matchCase: true,
        ),
        conversation: sampleTurns,
        extractMarkdownSegments: extractChatMarkdownSearchSegments,
      );
      expect(regex.matches.length, 3);

      final invalid = buildChatSearchSnapshot(
        open: true,
        query: const ChatSearchQuery(text: '[unclosed', useRegex: true),
        conversation: sampleTurns,
        extractMarkdownSegments: extractChatMarkdownSearchSegments,
      );
      expect(invalid.invalidRegex, isTrue);
      expect(invalid.matches, isEmpty);

      // Zero-length regex must not hang or produce empty hits.
      final zeroLength = buildChatSearchSnapshot(
        open: true,
        query: const ChatSearchQuery(text: '^', useRegex: true),
        conversation: sampleTurns,
        extractMarkdownSegments: extractChatMarkdownSearchSegments,
      );
      expect(zeroLength.invalidRegex, isFalse);
      expect(zeroLength.matches, isEmpty);
    });
  });

  testWidgets(
    'ChatMarkdown rendered highlight count matches AST segment indexer across rich GFM',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      const markdown = '''
# 标题里的 alpha

普通段落含 **alpha** 和行内 `alpha` 以及 [alpha 链接](https://example.com) 还有行内公式 \$x + 1\$ 与 alpha。

- 列表项 alpha
- 第二项

> 引用里的 alpha

| 列一 | 列二 |
| --- | --- |
| 表格 alpha | ok |

```dart
final alpha = 'alpha';
```
''';

      const turns = [
        ShellChatTurn(id: 't1', blocks: [ShellChatParagraph(markdown)]),
      ];

      final snapshot = buildChatSearchSnapshot(
        open: true,
        query: const ChatSearchQuery(text: 'alpha'),
        conversation: turns,
        extractMarkdownSegments: extractChatMarkdownSearchSegments,
      );
      // 1 heading + 4 in paragraph + 1 list + 1 blockquote + 1 table + 2 in fenced code = 10
      expect(snapshot.matches.length, 10);

      final activeKey = GlobalKey();
      final caret = ChatSearchActiveCaret();
      await tester.pumpWidget(
        MaterialApp(
          theme: dwoMaterialTheme(Brightness.light),
          home: Scaffold(
            body: ChatSearchScope(
                snapshot: snapshot.withActiveIndex(4),
                activeAnchorKey: activeKey,
                activeCaret: caret,
                child: SingleChildScrollView(
                  child: ChatMarkdown(
                    data: markdown,
                    searchTargetId: ChatSearchTargetIds.paragraph('t1', 0),
                  ),
                ),
              ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dwo = tester.element(find.byType(ChatMarkdown)).dwo;
      final normalCount = _countSpansWithBackground(
        tester,
        dwo.chatSearchMatch,
      );
      final activeCount = _countSpansWithBackground(
        tester,
        dwo.chatSearchActiveMatch,
      );
      expect(activeCount, 1);
      expect(normalCount + activeCount, snapshot.matches.length);
      expect(activeKey.currentContext, isNotNull);
    },
  );

  testWidgets('轨迹页从会话详情查找，Ctrl+F 可以从草稿框切回搜索', (tester) async {
    await tester.pumpWidget(
      _surfaceHarness(
        conversation: const [ShellChatTurn(id: 't1', question: 'hello')],
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-trajectory-toggle')));
    await tester.pumpAndSettle();
    final composer = find.descendant(
      of: find.byKey(const ValueKey('chat-shared-composer')),
      matching: find.byType(TextField),
    );
    await tester.enterText(composer, '草稿');
    final bubble = find.byKey(
      const ValueKey('session-details-button:tab-search'),
    );
    await tester.tap(bubble);
    await tester.pumpAndSettle();
    await tester.tap(find.text('会话内查找'));
    await tester.pumpAndSettle();
    final search = find.descendant(
      of: find.byKey(const ValueKey('chat-trajectory-page')),
      matching: find.byType(TextField),
    );
    expect(tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
    expect(find.byKey(const ValueKey('chat-find-bar')), findsNothing);
    await tester.enterText(search, 'hello');
    await tester.tap(composer);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).focusNode!.hasFocus, isFalse);
    await _findShortcut(tester);
    expect(tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(search, findsNothing);
    expect(tester.widget<TextField>(composer).controller!.text, '草稿');
  });

  testWidgets(
    'Session details, Ctrl+F, option toggles, navigation, and terminal summary auto-expand',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      const conversation = <ShellChatTurn>[
        ShellChatTurn(
          id: 'turn-1',
          question: '排查 Alpha 连接问题',
          blocks: [
            ShellChatToolGroup([
              ShellChatThink(body: '思考里的 Alpha 不该被搜索'),
              ShellChatRun(
                command: 'cargo test alpha',
                summary: '运行 Alpha 集成测试',
                output: [ShellChatOutputLine('Alpha terminal stdout line')],
              ),
            ]),
            ShellChatParagraph('已完成 alpha 诊断，并在 `alpha` 模块修复。'),
          ],
        ),
      ];

      await tester.pumpWidget(_surfaceHarness(conversation: conversation));
      await tester.pumpAndSettle();

      // Only activity remains below the trajectory button.
      final capsuleFinder = find.byKey(const ValueKey('chat-session-capsule'));
      expect(capsuleFinder, findsOneWidget);
      expect(find.byKey(const ValueKey('capsule-search-btn')), findsNothing);
      expect(find.byKey(const ValueKey('capsule-session-btn')), findsNothing);
      expect(
        find.byKey(const ValueKey('capsule-overview-btn')),
        findsOneWidget,
      );

      final capsuleContainer = tester.widget<Container>(capsuleFinder);
      final capsuleDeco = capsuleContainer.decoration! as BoxDecoration;
      expect(
        capsuleDeco.borderRadius,
        BorderRadius.circular(DwoMetrics.shellChatCapsuleWidth / 2),
      );

      // Initially Find bar is closed.
      expect(find.byKey(const ValueKey('chat-find-bar')), findsNothing);

      final bubble = find.byKey(
        const ValueKey('session-details-button:tab-search'),
      );
      await tester.tap(bubble);
      await tester.pumpAndSettle();
      await tester.tap(find.text('会话内查找'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('session-details-popover')),
        findsNothing,
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('chat-find-input')))
            .focusNode!
            .hasFocus,
        isTrue,
      );

      final findBarFinder = find.byKey(const ValueKey('chat-find-bar'));
      expect(findBarFinder, findsOneWidget);
      final findBarContainer = tester.widget<Container>(findBarFinder);
      final findBarDeco = findBarContainer.decoration! as BoxDecoration;
      expect(
        findBarDeco.borderRadius,
        BorderRadius.circular(DwoMetrics.shellPopupRadius),
      );

      // Type query `alpha`: 4 hits (1 prompt + 1 terminal summary + 2 answer).
      await tester.enterText(
        find.byKey(const ValueKey('chat-find-input')),
        'alpha',
      );
      await tester.pumpAndSettle();

      expect(find.text('1 / 4'), findsOneWidget);
      // Match 1 is in prompt -> 工作过程 stays collapsed initially.
      expect(find.text('运行 Alpha 集成测试', findRichText: true), findsNothing);

      // Next -> Match 2 is inside folded terminal summary -> auto-expands 工作过程 + _ToolGroup
      // while keeping terminal stdout collapsed!
      await tester.tap(find.byKey(const ValueKey('chat-find-next')));
      await tester.pumpAndSettle();
      expect(find.text('2 / 4'), findsOneWidget);
      expect(
        find.text('运行 Alpha 集成测试', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('Alpha terminal stdout line', findRichText: true),
        findsNothing,
      );

      // Toggle Match Case (`Aa`): lowercase `alpha` only matches the 2 occurrences in answer.
      await tester.tap(find.byKey(const ValueKey('chat-find-case')));
      await tester.pumpAndSettle();
      expect(find.text('1 / 2'), findsOneWidget);

      // Wrap backwards from 1 / 2 -> 2 / 2.
      await tester.tap(find.byKey(const ValueKey('chat-find-prev')));
      await tester.pumpAndSettle();
      expect(find.text('2 / 2'), findsOneWidget);

      // Invalid regex shows error state.
      await tester.tap(find.byKey(const ValueKey('chat-find-regex')));
      await tester.enterText(
        find.byKey(const ValueKey('chat-find-input')),
        '[broken',
      );
      await tester.pumpAndSettle();
      expect(find.text('无效正则'), findsOneWidget);

      // Non-matching valid query shows `无结果`.
      await tester.tap(find.byKey(const ValueKey('chat-find-regex')));
      await tester.enterText(
        find.byKey(const ValueKey('chat-find-input')),
        'nonexistent_xyz',
      );
      await tester.pumpAndSettle();
      expect(find.text('无结果'), findsOneWidget);

      // Close via × button.
      await tester.tap(find.byKey(const ValueKey('chat-find-close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-find-bar')), findsNothing);

      // Reopen via Ctrl+F shortcut.
      await _findShortcut(tester);
      expect(find.byKey(const ValueKey('chat-find-bar')), findsOneWidget);

      // Close via Esc.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('chat-find-bar')), findsNothing);
    },
  );

  testWidgets(
    'Enter / Shift+Enter steps matches and scrolls to offscreen turns in long sessions',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final conversation = <ShellChatTurn>[
        const ShellChatTurn(
          id: 'turn-0',
          question: '最早一轮里的 needle_token 问题',
          blocks: [ShellChatParagraph('首轮排查完成。')],
        ),
        for (var i = 1; i <= 18; i++)
          ShellChatTurn(
            id: 'turn-$i',
            question: '第 $i 轮常规对话',
            blocks: [
              ShellChatParagraph(
                '第 $i 轮详细说明内容。\n\n'
                '这是用于撑开滚动高度的一段普通回复，确保首尾两轮不会同时出现在同一个视口内。',
              ),
            ],
          ),
        const ShellChatTurn(
          id: 'turn-19',
          question: '最后一轮提问',
          blocks: [ShellChatParagraph('尾轮回复同样包含 needle_token 标记。')],
        ),
      ];

      await tester.pumpWidget(
        _surfaceHarness(
          conversation: conversation,
          brightness: Brightness.dark,
        ),
      );
      await tester.pumpAndSettle();

      // Open search via Ctrl+F and search `needle_token`.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('chat-find-input')),
        'needle_token',
      );
      await tester.pumpAndSettle();

      // Starts at 1 / 2 and scrolls up to the first turn.
      expect(find.text('1 / 2'), findsOneWidget);
      expect(
        find.textContaining('最早一轮里的', findRichText: true),
        findsOneWidget,
      );

      // Press Enter -> steps to 2 / 2 and scrolls down to the last turn.
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('2 / 2'), findsOneWidget);
      expect(
        find.textContaining('尾轮回复同样包含', findRichText: true),
        findsOneWidget,
      );

      // Press Shift+Enter -> steps back to 1 / 2.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(find.text('1 / 2'), findsOneWidget);
    },
  );

  group('full-session backend search across unloaded history', () {
    test(
      'merges remote unloaded turn hit counts with live loaded turns and folds omitted continuation turns',
      () {
        const rawIndex = [
          ShellChatTurnIndexItem(id: 't1', startedAtMs: 1),
          ShellChatTurnIndexItem(id: 't2', startedAtMs: 2),
          ShellChatTurnIndexItem(id: 't3', startedAtMs: 3),
        ];
        // t1 is an unloaded slot; t2 is an internal continuation omitted by chat_state.dart;
        // t3 is already loaded live.
        const conversation = [
          ShellChatTurn(id: 't1', loaded: false),
          ShellChatTurn(
            id: 't3',
            question: 'live token',
            blocks: [ShellChatParagraph('live reply')],
            loaded: true,
          ),
        ];
        const remote = ChatSessionSearchResult(
          totalMatches: 4,
          turnMatchCounts: {'t1': 1, 't2': 2, 't3': 99},
        );

        final snapshot = buildChatSearchSnapshot(
          open: true,
          query: const ChatSearchQuery(text: 'token'),
          conversation: conversation,
          extractMarkdownSegments: extractChatMarkdownSearchSegments,
          remoteResult: remote,
          rawTurnIndex: rawIndex,
        );

        // t1 gets 1 + 2 = 3 unloaded placeholders; loaded t3 uses its real live count (1), NOT remote's 99.
        expect(snapshot.matches.length, 4);
        expect(snapshot.matches.take(3).every((m) => m.unloaded && m.turnId == 't1'), isTrue);
        expect(snapshot.matches[0].turnMatchIndex, 0);
        expect(snapshot.matches[1].turnMatchIndex, 1);
        expect(snapshot.matches[2].turnMatchIndex, 2);
        expect(snapshot.matches[3].unloaded, isFalse);
        expect(snapshot.matches[3].turnId, 't3');
        expect(snapshot.matches[3].targetId, ChatSearchTargetIds.question('t3'));

        // When t1 hydrates into real matches, preserveMatch resolves placeholder #1 -> real match #1.
        final hydrated = buildChatSearchSnapshot(
          open: true,
          query: const ChatSearchQuery(text: 'token'),
          conversation: const [
            ShellChatTurn(
              id: 't1',
              mergedTurnIds: ['t2'],
              question: 'first token',
              blocks: [
                ShellChatToolGroup([
                  ShellChatRun(command: 'echo x', summary: 'second token run'),
                ]),
                ShellChatParagraph('third token reply'),
              ],
              loaded: true,
            ),
            ShellChatTurn(
              id: 't3',
              question: 'live token',
              blocks: [ShellChatParagraph('live reply')],
              loaded: true,
            ),
          ],
          extractMarkdownSegments: extractChatMarkdownSearchSegments,
          remoteResult: remote,
          rawTurnIndex: rawIndex,
          preserveMatch: snapshot.matches[1],
        );
        expect(hydrated.activeIndex, 1);
        expect(
          hydrated.activeMatch?.targetId,
          ChatSearchTargetIds.terminalRun('t1', 0, 0),
        );
      },
    );

    testWidgets(
      'queries backend session.search for unloaded turns, shows loading indicator, and hydrates target turn on demand',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 760);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final fullTurns = <String, ShellChatTurn>{
          'turn-0': const ShellChatTurn(
            id: 'turn-0',
            question: '最早一轮里的 global_needle 提问',
            blocks: [
              ShellChatToolGroup([
                ShellChatThink(body: '不该搜到的思考 global_needle'),
                ShellChatRun(
                  command: 'echo ignored',
                  summary: '执行 global_needle 历史命令',
                  output: [ShellChatOutputLine('历史终端 stdout global_needle')],
                ),
              ]),
              ShellChatParagraph('第一轮最终回复。'),
            ],
          ),
          for (var i = 1; i <= 18; i++)
            'turn-$i': ShellChatTurn(
              id: 'turn-$i',
              question: '第 $i 轮常规对话',
              blocks: [
                ShellChatParagraph(
                  '第 $i 轮普通答复内容，用于撑开列表高度，确保首尾轮次不在同一视口。',
                ),
              ],
            ),
          'turn-19': const ShellChatTurn(
            id: 'turn-19',
            question: '最后一轮提问',
            blocks: [ShellChatParagraph('最新回复也包含 global_needle 标记。')],
          ),
        };

        final rawIndex = [
          for (var i = 0; i < 20; i++)
            ShellChatTurnIndexItem(id: 'turn-$i', startedAtMs: i),
        ];

        final loadedIds = <String>{
          for (var i = 10; i < 20; i++) 'turn-$i',
        };
        final requestedLoads = <String>[];
        final searchCalls = <ChatSearchQuery>[];
        Completer<ChatSessionSearchResult>? pendingSearch;

        final shellController = _TestShellController(
          (base) => base.copyWith(
            projects: const [],
            tabs: const [
              ShellTab(
                id: 'tab-full-search',
                kind: ShellTabKind.session,
                title: '全会话搜索测试',
                sessionId: 'session-full-search',
                hasConversation: true,
              ),
            ],
            activeTabId: 'tab-full-search',
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [...guiFixtures(controller: () => shellController)],
            child: MaterialApp(
              theme: dwoMaterialTheme(
                Brightness.light,
              ).copyWith(platform: TargetPlatform.windows),
              builder: (context, child) => Material(type: MaterialType.transparency, child: child),
              home: Scaffold(
                body: StatefulBuilder(
                  builder: (context, setHostState) {
                    final conversation = [
                      for (var i = 0; i < 20; i++)
                        loadedIds.contains('turn-$i')
                            ? fullTurns['turn-$i']!
                            : ShellChatTurn(id: 'turn-$i', loaded: false),
                    ];
                    return ChatSurface(
                      conversation: conversation,
                      turnIndex: rawIndex,
                      rawTurnIndex: rawIndex,
                      onLoadOlderSpine: () async {
                        requestedLoads.add('older-spine');
                        setHostState(() {
                          for (var i = 0; i < 18; i++) {
                            loadedIds.add('turn-$i');
                          }
                        });
                      },
                      onSearchSession: (query) {
                        searchCalls.add(query);
                        final completer = Completer<ChatSessionSearchResult>();
                        pendingSearch = completer;
                        return completer.future;
                      },
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open the find bar while turns 0..17 are unloaded.
        await _findShortcut(tester);

        // Type a query that only exists in unloaded turn-0: should show `搜索中…`
        // (never `无结果`) while backend search is pending.
        await tester.enterText(
          find.byKey(const ValueKey('chat-find-input')),
          '历史命令',
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('搜索中…'), findsOneWidget);
        expect(find.text('无结果'), findsNothing);

        // Type `global_needle`: 1 live hit in loaded turn-19 -> shows `1 / 1…` while backend runs.
        await tester.enterText(
          find.byKey(const ValueKey('chat-find-input')),
          'global_needle',
        );
        await tester.pump(const Duration(milliseconds: 150));
        expect(find.text('1 / 1…'), findsOneWidget);
        expect(searchCalls.last.text, 'global_needle');

        // Backend `session.search` returns 2 hits in unloaded turn-0 + 1 hit in turn-19.
        pendingSearch!.complete(
          const ChatSessionSearchResult(
            totalMatches: 3,
            turnMatchCounts: {'turn-0': 2, 'turn-19': 1},
          ),
        );
        await tester.pumpAndSettle();

        // Preserves active match in turn-19 (now 3 / 3).
        expect(find.text('3 / 3'), findsOneWidget);

        // Step backwards to Match 2 (unloaded turn-0, placeholder #1 -> terminal summary).
        await tester.tap(find.byKey(const ValueKey('chat-find-prev')));
        await tester.pumpAndSettle();

        expect(requestedLoads, contains('older-spine'));
        expect(find.text('2 / 3'), findsOneWidget);
        expect(
          find.text('执行 global_needle 历史命令', findRichText: true),
          findsOneWidget,
        );
        // Terminal stdout remains collapsed!
        expect(
          find.textContaining('历史终端 stdout global_needle', findRichText: true),
          findsNothing,
        );

        // Step backwards to Match 1 (turn-0 user prompt).
        await tester.tap(find.byKey(const ValueKey('chat-find-prev')));
        await tester.pumpAndSettle();
        expect(find.text('1 / 3'), findsOneWidget);
        expect(
          find.textContaining('最早一轮里的', findRichText: true),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      '16KB spine-truncated turn merges remote overflow matches and hydrates radius 0 on jump',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 860);
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final hydratedTurns = <String>[];
        final searchCalls = <ChatSearchQuery>[];
        var hydrated = false;

        final shellController = _TestShellController(
          (base) => base.copyWith(
            projects: const [],
            tabs: const [
              ShellTab(
                id: 'tab-trunc-search',
                kind: ShellTabKind.session,
                title: '截断搜索会话',
                sessionId: 'session-trunc',
                hasConversation: true,
              ),
            ],
            activeTabId: 'tab-trunc-search',
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [...guiFixtures(controller: () => shellController)],
            child: MaterialApp(
              theme: dwoMaterialTheme(
                Brightness.light,
              ).copyWith(platform: TargetPlatform.windows),
              builder: (context, child) => Material(type: MaterialType.transparency, child: child),
              home: Scaffold(
                body: StatefulBuilder(
                  builder: (context, setHostState) {
                    final turn = ShellChatTurn(
                      id: 'turn-big',
                      loaded: true,
                      detailLoaded: hydrated,
                      spineTruncated: !hydrated,
                      question: '请输出完整报告',
                      blocks: [
                        ShellChatParagraph(
                          hydrated
                              ? '前段命中的 deep_token 内容。\n\n后段展开后的第二个 deep_token 详情。'
                              : '前段命中的 deep_token 内容。',
                          truncated: !hydrated,
                        ),
                      ],
                    );
                    return ChatSurface(
                      conversation: [turn],
                      turnIndex: const [
                        ShellChatTurnIndexItem(id: 'turn-big', startedAtMs: 1),
                      ],
                      rawTurnIndex: const [
                        ShellChatTurnIndexItem(id: 'turn-big', startedAtMs: 1),
                      ],
                      onHydrateTurn: (turnId, {extraTurnIds = const []}) async {
                        hydratedTurns.add(turnId);
                        setHostState(() => hydrated = true);
                      },
                      onSearchSession: (query) async {
                        searchCalls.add(query);
                        return const ChatSessionSearchResult(
                          totalMatches: 2,
                          turnMatchCounts: {'turn-big': 2},
                        );
                      },
                    );
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await _findShortcut(tester);

        await tester.enterText(
          find.byKey(const ValueKey('chat-find-input')),
          'deep_token',
        );
        await tester.pump(const Duration(milliseconds: 160));
        await tester.pumpAndSettle();

        expect(searchCalls, hasLength(1));
        expect(find.text('1 / 2'), findsOneWidget);
        expect(hydratedTurns, isEmpty);

        // Jumping to the 2nd match (beyond the 16KB prefix) hydrates turn-big on demand!
        await tester.tap(find.byKey(const ValueKey('chat-find-next')));
        await tester.pumpAndSettle();

        expect(hydratedTurns, ['turn-big']);
        expect(find.text('2 / 2'), findsOneWidget);
        expect(
          find.textContaining('后段展开后的第二个 deep_token', findRichText: true),
          findsOneWidget,
        );
      },
    );
  });
}
