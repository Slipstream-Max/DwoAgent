import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:flutter/gestures.dart';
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

  testWidgets('opening a running topic reaches the tail without a new frame of data', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 800);
    addTearDown(tester.view.reset);
    final transcript = [
      for (var i = 0; i < 100; i++)
        ShellChatTurn(
          id: 't$i',
          question: 'prompt $i',
          blocks: [ShellChatParagraph(List.filled(8, 'answer $i').join('\n\n'))],
        ),
      const ShellChatTurn(
        id: 'active',
        question: 'current prompt',
        completed: false,
        blocks: [
          ShellChatToolGroup([
            ShellChatRead('file.txt'),
            ShellChatNoticeTool(
              ShellChatNotice(id: 'cmp', category: 'compaction_started', level: 'info'),
            ),
          ]),
        ],
      ),
    ];
    await tester.pumpWidget(harness(ChatSurface(conversation: transcript)));
    final body = find.byType(ChatBody);
    double? cacheExtent() => tester
        .widget<CustomScrollView>(
          find.descendant(of: body, matching: find.byType(CustomScrollView)).first,
        )
        .scrollCacheExtent?.value;
    expect(cacheExtent(), 0);
    await tester.pumpAndSettle();
    expect(cacheExtent(), DwoMetrics.shellChatLazyCacheExtent);
    final scroll = tester.widget<ChatBody>(body).controller!;
    expect(scroll.position.extentAfter, closeTo(0, 2));
    final status = find.text('正在压缩上下文');
    expect(status, findsOneWidget);
    expect(tester.getRect(body).contains(tester.getCenter(status)), isTrue);
    expect(
      tester.widgetList<Opacity>(find.ancestor(of: body, matching: find.byType(Opacity)))
          .every((w) => w.opacity > 0),
      isTrue,
    );
  });

  testWidgets(
    'fork prompt arriving during a click remains visible at the tail',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 800);
      addTearDown(tester.view.reset);
      final turns = ValueNotifier([
        for (var i = 0; i < 12; i++)
          ShellChatTurn(
            id: 'fork-$i',
            question: 'fork history $i',
            blocks: [
              ShellChatParagraph(List.filled(6, 'answer $i').join('\n\n')),
            ],
          ),
      ]);
      addTearDown(turns.dispose);
      await tester.pumpWidget(
        harness(
          ValueListenableBuilder(
            valueListenable: turns,
            builder: (_, value, _) => ChatSurface(
              key: const ValueKey('forked-session'),
              conversation: value,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final controller = tester
          .widget<ChatBody>(find.byType(ChatBody))
          .controller!;
      expect(controller.position.extentAfter, closeTo(0, 2));

      final gesture = await tester.startGesture(
        tester.getCenter(find.byType(ChatBody)),
      );
      turns.value = [
        ...turns.value,
        ShellChatTurn(id: 'new-turn', question: 'new branch prompt'),
      ];
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(controller.position.extentAfter, closeTo(0, 2));
      expect(find.text('new branch prompt'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'history reflow preserves visible content and active touchpad drag',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 800);
      addTearDown(tester.view.reset);
      var expanded = false;
      var evicted = false;
      List<ShellChatTurn> transcript() => List.generate(
        20,
        (i) => ShellChatTurn(
          id: 't$i',
          question: 'q$i',
          loaded: !(evicted && i < 5),
          completed: false,
          blocks: [
            ShellChatParagraph(
              List.filled(
                expanded && i == 3 ? 70 : 12,
                'paragraph $i',
              ).join('\n\n'),
            ),
            const ShellChatToolGroup([ShellChatRead('file.txt')]),
            const ShellChatParagraph('more text'),
          ],
        ),
      );
      final turns = ValueNotifier(transcript());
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
      await tester.tap(find.byKey(const ValueKey('chat-rail-5')));
      await tester.pumpAndSettle();
      final body = find.byType(ChatBody);
      final controller =
          tester.widget<ChatBody>(body).controller! as ChatScrollController;
      double top() =>
          tester.getTopLeft(find.byWidget(controller.tagMap[5]!.widget)).dy;
      final gesture = await tester.createGesture(
        kind: PointerDeviceKind.trackpad,
      );
      final pointer = tester.getCenter(body);
      await gesture.panZoomStart(pointer);
      await gesture.panZoomUpdate(pointer, pan: const Offset(0, -26));
      await tester.pump(const Duration(milliseconds: 16));
      final beforeLoad = top();
      expanded = true;
      turns.value = transcript();
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        top(),
        closeTo(beforeLoad, .1),
        reason: 'Earlier history cannot pull the viewport',
      );
      expect(controller.position.isScrollingNotifier.value, isTrue);
      await gesture.panZoomUpdate(pointer, pan: const Offset(0, -52));
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        top(),
        closeTo(beforeLoad - 26, .1),
        reason: 'The existing touchpad gesture must continue',
      );
      final beforeEviction = top();
      final range = controller.position.maxScrollExtent;
      evicted = true;
      turns.value = transcript();
      await tester.pump(const Duration(milliseconds: 16));
      expect(top(), closeTo(beforeEviction, .1));
      expect(
        controller.position.maxScrollExtent,
        closeTo(range, .1),
        reason: 'Unloaded placeholders retain their measured height',
      );
      await gesture.panZoomUpdate(pointer, pan: const Offset(0, -78));
      await tester.pump(const Duration(milliseconds: 16));
      expect(top(), closeTo(beforeEviction - 26, .1));
      await gesture.panZoomEnd();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('work disclosure stays expanded after lazy row recreation', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 800);
    addTearDown(tester.view.reset);
    final turns = List.generate(
      25,
      (i) => ShellChatTurn(
        id: 't$i',
        question: 'q$i',
        blocks: [
          if (i == 0)
            const ShellChatToolGroup([ShellChatThink(body: 'folding fixture')]),
          if (i == 0) const ShellChatParagraph('unique work detail'),
          ShellChatParagraph(List.filled(12, 'answer $i').join('\n\n')),
        ],
      ),
    );
    await tester.pumpWidget(harness(ChatSurface(conversation: turns)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-rail-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('工作过程'));
    await tester.pumpAndSettle();
    expect(find.text('unique work detail', findRichText: true), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chat-rail-24')));
    await tester.pumpAndSettle();
    expect(
      find.text('unique work detail', findRichText: true, skipOffstage: false),
      findsNothing,
      reason: 'The original render tree must be disposed',
    );
    await tester.tap(find.byKey(const ValueKey('chat-rail-0')));
    await tester.pumpAndSettle();
    expect(find.text('unique work detail', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('nested work details retain their height after lazy recreation', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 800);
    addTearDown(tester.view.reset);
    final command =
        'flutter test ${List.filled(6, 'test/long_test_name.dart').join(' ')}';
    final turns = List.generate(
      25,
      (i) => ShellChatTurn(
        id: 't$i',
        question: 'q$i',
        blocks: [
          if (i == 0)
            ShellChatToolGroup([
              const ShellChatThink(body: 'restored thought detail'),
              ShellChatRun(
                command: command,
                output: const [ShellChatOutputLine('restored command output')],
                exitCode: 0,
              ),
            ]),
          ShellChatParagraph(
            List.filled(i == 0 ? 1 : 12, 'answer $i').join('\n\n'),
          ),
        ],
      ),
    );
    await tester.pumpWidget(harness(ChatSurface(conversation: turns)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat-rail-0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('工作过程'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('思考 1 次'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('思考'));
    await tester.pumpAndSettle();
    final fullCommandText = find.descendant(
      of: find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.label == '完整命令',
      ),
      matching: find.text(command),
    );
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.label == '命令输出',
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(fullCommandText);
    await tester.pumpAndSettle();
    final controller =
        tester.widget<ChatBody>(find.byType(ChatBody)).controller!
            as ChatScrollController;
    double height() =>
        tester.getSize(find.byWidget(controller.tagMap[0]!.widget)).height;
    final before = height();
    expect(find.text('restored thought detail'), findsOneWidget);
    expect(find.text('restored command output'), findsOneWidget);
    expect(tester.widget<Text>(fullCommandText).maxLines, isNull);
    await tester.tap(find.byKey(const ValueKey('chat-rail-24')));
    await tester.pumpAndSettle();
    expect(find.text(command, skipOffstage: false), findsNothing);
    await tester.tap(find.byKey(const ValueKey('chat-rail-0')));
    await tester.pumpAndSettle();
    expect(find.text('restored thought detail'), findsOneWidget);
    expect(find.text('restored command output'), findsOneWidget);
    expect(tester.widget<Text>(fullCommandText).maxLines, isNull);
    expect(height(), closeTo(before, .1));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'massive expansion above viewport keeps anchor locked even when SuperSliverList GC detaches target',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 800);
      addTearDown(tester.view.reset);
      var hydrated = false;
      List<ShellChatTurn> buildTurns() => [
        for (var i = 0; i < 6; i++)
          ShellChatTurn(
            id: 't$i',
            question: 'question $i',
            loaded: hydrated || i == 5,
            blocks: [
              ShellChatParagraph(
                List.filled(i < 5 ? 36 : 8, 'long paragraph $i').join('\n\n'),
              ),
            ],
          ),
      ];
      final turns = ValueNotifier(buildTurns());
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

      final body = find.byType(ChatBody);
      final controller =
          tester.widget<ChatBody>(body).controller! as ChatScrollController;
      // Scroll slightly off the bottom so _followTail is paused while turn 5
      // remains visible, and turns 0..4 above are still 360px placeholders.
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(body),
          scrollDelta: const Offset(0, -40),
        ),
      );
      await tester.pumpAndSettle();
      final beforeTop = tester
          .getTopLeft(find.byWidget(controller.tagMap[5]!.widget))
          .dy;

      hydrated = true;
      turns.value = buildTurns();
      await tester.pumpAndSettle();

      final afterTop = tester
          .getTopLeft(find.byWidget(controller.tagMap[5]!.widget))
          .dy;
      expect(afterTop, closeTo(beforeTop, 1.0));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'unloaded placeholder peeking at top of viewport never hijacks scroll anchor from visible loaded turn',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 800);
      addTearDown(tester.view.reset);
      var t2Loaded = false;
      List<ShellChatTurn> buildTurns() => [
        for (var i = 0; i < 6; i++)
          ShellChatTurn(
            id: 't$i',
            question: 'question $i',
            loaded: i >= 3 || (i == 2 && t2Loaded),
            blocks: [
              ShellChatParagraph(
                List.filled(i == 2 ? 28 : 10, 'answer block $i').join('\n\n'),
              ),
            ],
          ),
      ];
      final turns = ValueNotifier(buildTurns());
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

      final body = find.byType(ChatBody);
      final controller =
          tester.widget<ChatBody>(body).controller! as ChatScrollController;
      // Scroll up until unloaded t2 peeks into the top ~50px of the viewport
      // right above loaded t3.
      await tester.tap(find.byKey(const ValueKey('chat-rail-3')));
      await tester.pumpAndSettle();
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(body),
          scrollDelta: const Offset(0, -55),
        ),
      );
      await tester.pumpAndSettle();
      expect(controller.tagMap[2], isNotNull);
      expect(controller.tagMap[3], isNotNull);
      final beforeT3Top = tester
          .getTopLeft(find.byWidget(controller.tagMap[3]!.widget))
          .dy;

      t2Loaded = true;
      turns.value = buildTurns();
      await tester.pumpAndSettle();

      final afterT3Top = tester
          .getTopLeft(find.byWidget(controller.tagMap[3]!.widget))
          .dy;
      expect(afterT3Top, closeTo(beforeT3Top, 1.0));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'spine turns scroll end-to-end with zero placeholders and hydrate single turn on click',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 800);
      addTearDown(tester.view.reset);
      final loadCalls = <String>[];
      final hydrateCalls = <(String, List<String>)>[];
      final hydratedIds = <String>{};

      List<ShellChatTurn> buildTurns() => [
        for (var i = 0; i < 8; i++)
          ShellChatTurn(
            id: 't$i',
            mergedTurnIds: i == 1 ? const ['t1-cont'] : const [],
            question: 'spine question $i',
            loaded: true,
            detailLoaded: i >= 5 || hydratedIds.contains('t$i'),
            blocks: [
              ShellChatToolGroup([
                ShellChatThink(
                  body: hydratedIds.contains('t$i') || i >= 5
                      ? 'detailed thought body $i'
                      : '…',
                ),
                ShellChatRun(
                  command: 'cargo test -p crate_$i',
                  summary: 'Run crate $i tests',
                  output: hydratedIds.contains('t$i') || i >= 5
                      ? [ShellChatOutputLine('test crate_$i ... ok', dim: false)]
                      : const [],
                  exitCode: 0,
                ),
              ]),
              ShellChatParagraph(
                List.filled(6, 'spine final answer $i').join('\n\n'),
              ),
            ],
          ),
      ];

      final turns = ValueNotifier(buildTurns());
      addTearDown(turns.dispose);
      await tester.pumpWidget(
        harness(
          ValueListenableBuilder(
            valueListenable: turns,
            builder: (_, value, _) => ChatSurface(
              conversation: value,
              onLoadOlderSpine: () async => loadCalls.add('older-spine'),
              onHydrateTurn: (id, {extraTurnIds = const []}) async {
                hydrateCalls.add((id, extraTurnIds));
                hydratedIds.add(id);
                turns.value = buildTurns();
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final body = find.byType(ChatBody);
      expect(find.text('正在加载历史消息'), findsNothing);

      // Scroll all the way to the top and jump via rail: zero lazy loads!
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: tester.getCenter(body),
          scrollDelta: const Offset(0, -100000),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('正在加载历史消息'), findsNothing);
      expect(find.text('spine question 0'), findsOneWidget);
      expect(loadCalls, isEmpty);
      expect(hydrateCalls, isEmpty);

      // Jump to turn 1 via rail — still zero RPCs!
      await tester.tap(find.byKey(const ValueKey('chat-rail-1')));
      await tester.pumpAndSettle();
      expect(loadCalls, isEmpty);
      expect(hydrateCalls, isEmpty);

      // Click 工作过程 on turn 1 -> hydrates only turn 1 (+ mergedTurnIds) on demand!
      final turn1 = find.byKey(const ValueKey('t1'));
      await tester.tap(
        find.descendant(of: turn1, matching: find.text('工作过程')),
      );
      await tester.pumpAndSettle();
      expect(hydrateCalls, [('t1', const ['t1-cont'])]);
      expect(loadCalls, isEmpty);

      await tester.tap(
        find.descendant(of: turn1, matching: find.textContaining('思考 1 次')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: turn1, matching: find.text('思考')),
      );
      await tester.pumpAndSettle();
      expect(find.text('detailed thought body 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
