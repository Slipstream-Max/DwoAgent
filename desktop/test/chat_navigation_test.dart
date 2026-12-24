import 'package:dwo_desktop/features/shell/data/chat_presenter.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:dwo_desktop/protocol/acp/acp_reducer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dwo_desktop/features/shell/widget/chat_scroll_anchor.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets(
    'adjacent summary headings have blank lines in the thought view',
    (tester) async {
      final reducer = AcpReducer();
      reducer.apply('s', {
        'sessionUpdate': 'agent_thought',
        'messageId': 'summary',
        'content': [
          {
            'type': 'text',
            'text': '**Editing model****Refining chunks****Tuning UI**',
          },
        ],
      });
      await tester.pumpWidget(
        harness(
          ChatBody(conversation: presentConversation(reducer.session('s'))),
        ),
      );
      expect(find.text('思考'), findsOneWidget);
      await tester.tap(find.text('思考'));
      await tester.pumpAndSettle();
      expect(find.byType(ChatMarkdown), findsOneWidget);
      expect(
        find.textContaining('Editing model', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('Refining chunks', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('Tuning UI', findRichText: true),
        findsOneWidget,
      );
      // Markdown 标记不该再以纯文本形式露出来。
      expect(find.textContaining('**', findRichText: true), findsNothing);
    },
  );

  testWidgets(
    'one thought renders as Markdown, honors manual collapse, and closes on its own completion',
    (tester) async {
      final reducer = AcpReducer();
      reducer.apply('s', {'sessionUpdate': 'state_update', 'state': 'running'});
      final turns = ValueNotifier(<ShellChatTurn>[]);
      addTearDown(turns.dispose);
      void update(String type, String text) {
        reducer.apply('s', {
          'sessionUpdate': type,
          'messageId': 'thought',
          'content': type.endsWith('_chunk')
              ? {'type': 'text', 'text': text}
              : [
                  {'type': 'text', 'text': text},
                ],
        });
        turns.value = presentConversation(reducer.session('s'));
      }

      update('agent_thought_chunk', '**bold** and `code`');
      await tester.pumpWidget(
        harness(
          ValueListenableBuilder(
            valueListenable: turns,
            builder: (_, value, _) => ChatBody(conversation: value),
          ),
        ),
      );
      expect(find.text('思考 1 次'), findsNothing);
      await tester.pump();
      // 运行中的思考默认展开，并立刻按 Markdown 渲染。
      expect(find.byType(ChatMarkdown), findsOneWidget);
      expect(
        find.textContaining('bold and code', findRichText: true),
        findsWidgets,
      );
      expect(find.textContaining('**', findRichText: true), findsNothing);
      // 手动收起后不再建 Markdown 渲染树。
      await tester.tap(find.text('思考'));
      await tester.pumpAndSettle();
      expect(find.byType(ChatMarkdown), findsNothing);
      update('agent_thought_chunk', ' more');
      await tester.pumpAndSettle();
      expect(find.byType(ChatMarkdown), findsNothing);
      // 再展开仍是 Markdown：粗体 / 行内代码不露出原始标记。
      await tester.tap(find.text('思考'));
      await tester.pumpAndSettle();
      expect(find.byType(ChatMarkdown), findsOneWidget);
      expect(
        find.textContaining('bold and code more', findRichText: true),
        findsWidgets,
      );
      expect(find.textContaining('**', findRichText: true), findsNothing);
      update('agent_thought', '**completed**');
      await tester.pumpAndSettle();
      expect(reducer.session('s').state, 'running');
      expect(find.byType(ChatMarkdown), findsNothing);
      await tester.tap(find.text('思考'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('completed', findRichText: true),
        findsWidgets,
      );
      expect(find.textContaining('**', findRichText: true), findsNothing);
    },
  );

  testWidgets(
    'rail clicks align actual question starts across uneven lazy rows',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final turns = List.generate(
        25,
        (i) => ShellChatTurn(
          id: 'turn$i',
          question: 'question $i',
          blocks: [
            ShellChatParagraph(
              List.filled(i % 4 == 0 ? 30 : 2, 'answer $i').join('\n\n'),
            ),
          ],
        ),
      );
      await tester.pumpWidget(harness(ChatSurface(conversation: turns)));
      await tester.pumpAndSettle();
      final controller =
          tester.widget<ChatBody>(find.byType(ChatBody)).controller!
              as ChatScrollController;
      for (final index in [2, 19, 7, 0]) {
        await tester.tap(find.byKey(ValueKey('chat-rail-$index')));
        await tester.pumpAndSettle();
        expect(find.text('question $index'), findsOneWidget);
        final tag = controller.tagMap[index]!;
        final top = tester.getTopLeft(find.byWidget(tag.widget)).dy;
        final viewport = tester.getTopLeft(find.byType(ChatBody)).dy;
        expect(
          top,
          closeTo(viewport, 1),
          reason:
              'question $index must begin at the top, independent of prior answer lengths',
        );
      }
      expect(
        find.byType(ChatMarkdown).evaluate().length,
        lessThan(12),
        reason: 'Offscreen render trees are released',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'rail highlights the latest turn as soon as its question enters the viewport',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final turns = [
        ShellChatTurn(
          id: 'previous',
          question: 'previous question',
          blocks: [
            ShellChatParagraph(List.filled(30, 'long answer').join('\n\n')),
          ],
        ),
        const ShellChatTurn(
          id: 'latest',
          question: 'latest question',
          blocks: [ShellChatParagraph('latest answer')],
        ),
      ];
      await tester.pumpWidget(harness(ChatSurface(conversation: turns)));
      await tester.pumpAndSettle();

      Finder tick(int railIndex) => find.descendant(
        of: find.byKey(ValueKey('chat-rail-$railIndex')),
        matching: find.byType(Container),
      );
      final latestTop = tester.getTopLeft(find.text('latest question')).dy;
      final viewport = tester.getRect(find.byType(ChatBody));
      expect(latestTop, greaterThan(viewport.top + 2));
      expect(latestTop, lessThan(viewport.bottom));
      expect(
        tester.getSize(tick(0)).height,
        2,
        reason: 'the previous long answer must not retain the active marker',
      );
      expect(tester.getSize(tick(1)).height, 3);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'rail highlight follows turn identity when indexes are filtered',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final turns = List.generate(
        6,
        (i) => ShellChatTurn(
          id: 't$i',
          question: 'question $i',
          blocks: [
            ShellChatParagraph(List.filled(40, 'answer $i').join('\n\n')),
          ],
        ),
      );
      // Model a continuation omitted by the shared presentation: rail item 1
      // targets conversation item 2. Returning conversation index 2 as the rail
      // highlight incorrectly paints item 2 (t3) instead.
      final index = [
        for (final i in [0, 2, 3, 4, 5])
          ShellChatTurnIndexItem(
            id: 't$i',
            startedAtMs: i,
            userPreview: 'question $i',
          ),
      ];
      await tester.pumpWidget(
        harness(ChatSurface(conversation: turns, turnIndex: index)),
      );
      await tester.pumpAndSettle();

      Finder tick(int railIndex) => find.descendant(
        of: find.byKey(ValueKey('chat-rail-$railIndex')),
        matching: find.byType(Container),
      );
      await tester.tap(find.byKey(const ValueKey('chat-rail-1')));
      await tester.pumpAndSettle();

      expect(find.text('question 2'), findsOneWidget);
      expect(
        tester.getSize(tick(1)).height,
        3,
        reason: 'the clicked t2 rail item owns the active highlight',
      );
      expect(
        tester.getSize(tick(2)).height,
        2,
        reason: 't3 must not inherit t2\'s conversation-array index',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('rail loads the target and its two neighbors on either side', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final index = List.generate(
      50,
      (i) =>
          ShellChatTurnIndexItem(id: 't$i', startedAtMs: i, userPreview: 'q$i'),
    );
    var earliestLoaded = 40;
    List<ShellChatTurn> conversation() => [
      for (var i = 0; i < 50; i++)
        ShellChatTurn(
          id: 't$i',
          question: 'q$i',
          loaded: i >= earliestLoaded,
          blocks: [
            ShellChatParagraph(
              i >= earliestLoaded
                  ? List.filled(50, 'answer $i').join('\n\n')
                  : 'preview',
            ),
          ],
        ),
    ];
    final turns = ValueNotifier(conversation());
    addTearDown(turns.dispose);
    var pageLoads = 0;
    await tester.pumpWidget(
      harness(
        ValueListenableBuilder(
          valueListenable: turns,
          builder: (_, value, _) => ChatSurface(
            conversation: value,
            turnIndex: index,
            onLoadOlderSpine: () async {
              pageLoads++;
              earliestLoaded = (earliestLoaded - 15).clamp(0, 50);
              turns.value = conversation();
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final (target, expectedPages) in [(30, 1), (10, 2)]) {
      await tester.ensureVisible(find.byKey(ValueKey('chat-rail-$target')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('chat-rail-$target')));
      await tester.pumpAndSettle();
      expect(pageLoads, expectedPages);
      for (var attempt = 0; attempt < 80; attempt++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        if (find.text('q$target').evaluate().isNotEmpty) {
          break;
        }
      }
      expect(find.text('q$target'), findsOneWidget);
    }
    expect(earliestLoaded, 10);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'full session keeps visible rows stable and rail reaches older turns',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final turns = ValueNotifier(
        List.generate(
          20,
          (i) => ShellChatTurn(
            id: 'turn$i',
            question: 'question $i',
            blocks: [ShellChatParagraph('answer $i')],
          ),
        ),
      );
      addTearDown(turns.dispose);
      await tester.pumpWidget(
        harness(
          ValueListenableBuilder(
            valueListenable: turns,
            builder: (_, value, _) => ChatSurface(conversation: value),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('chat-rail-0')));
      await tester.pumpAndSettle();
      final before = tester.getRect(find.text('question 0'));
      turns.value = [
        ...turns.value.take(19),
        const ShellChatTurn(
          id: 'turn19',
          question: 'question 19',
          blocks: [ShellChatParagraph('answer 19 updated')],
        ),
      ];
      await tester.pump();
      expect(tester.getRect(find.text('question 0')), before);
      await tester.tap(find.byKey(const ValueKey('chat-rail-18')));
      await tester.pumpAndSettle();
      expect(find.text('question 0'), findsNothing);
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('chat-rail-0')));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        if (find.text('question 0').evaluate().isNotEmpty) {
          break;
        }
      }
      expect(find.text('question 0'), findsOneWidget);
      final controller =
          tester.widget<ChatBody>(find.byType(ChatBody)).controller!
              as ChatScrollController;
      expect(
        tester.getTopLeft(find.byWidget(controller.tagMap[0]!.widget)).dy,
        closeTo(tester.getTopLeft(find.byType(ChatBody)).dy, 1),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('terminal references do not offer a jump to their first run', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final turns = <ShellChatTurn>[
      for (var i = 0; i < 4; i++)
        ShellChatTurn(
          id: 'turn$i',
          question: 'question $i',
          blocks: [
            ShellChatParagraph(
              List.filled(i % 4 == 0 ? 30 : 3, 'answer $i').join('\n\n'),
            ),
          ],
        ),
      const ShellChatTurn(
        id: 'turn4',
        question: 'question 4',
        blocks: [
          ShellChatToolGroup([
            ShellChatRun(command: 'grep -rn Project lib', terminalId: 'term'),
          ]),
        ],
      ),
      for (var i = 5; i < 27; i++)
        ShellChatTurn(
          id: 'turn$i',
          question: 'question $i',
          blocks: [
            ShellChatParagraph(
              List.filled(i % 4 == 0 ? 24 : 8, 'answer $i').join('\n\n'),
            ),
          ],
        ),
      const ShellChatTurn(
        id: 'turn27',
        question: 'question 27',
        blocks: [
          ShellChatToolGroup([
            ShellChatTerminalRef(terminalId: '', verb: '列出终端'),
          ]),
          ShellChatToolGroup([
            ShellChatTerminalRef(
              terminalId: 'term',
              summary: 'Search Project',
              command: 'grep -rn Project lib',
            ),
          ]),
          ShellChatToolGroup([
            ShellChatTerminalRef(
              terminalId: 'term',
              summary: 'Interactive Confirm',
              command: 'y',
              output: [ShellChatOutputLine('Confirmed.')],
              verb: '交互终端',
            ),
          ]),
          ShellChatToolGroup([
            ShellChatTerminalRef(
              terminalId: 'term',
              summary: 'Search Project',
              command: 'grep -rn Project lib',
              verb: '杀死终端',
            ),
          ]),
        ],
      ),
    ];
    await tester.pumpWidget(harness(ChatSurface(conversation: turns)));
    await tester.pumpAndSettle();
    final controller =
        tester.widget<ChatBody>(find.byType(ChatBody)).controller!
            as ChatScrollController;
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    // 列出 / 查看 / 杀死终端无展开箭头，点击不触发跳转；交互终端可展开输入与输出且不滚走。
    for (final verb in ['列出终端', '查看终端', '杀死终端']) {
      final line = find.text(verb);
      expect(line, findsOneWidget);
      final row = find.ancestor(of: line, matching: find.byType(Row)).first;
      expect(
        find.descendant(of: row, matching: find.byType(Icon)),
        findsOneWidget,
      );
      final before = controller.offset;
      await tester.tap(line);
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(before, 1));
    }
    final interactiveLine = find.text('交互终端');
    expect(interactiveLine, findsOneWidget);
    await tester.tap(interactiveLine);
    await tester.pumpAndSettle();
    expect(find.text(r'$'), findsNothing);
    expect(find.text('y'), findsOneWidget);
    expect(find.text('Confirmed.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
