import 'dart:async';

import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/composer_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';
import 'support/image_fixtures.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  void configure(WidgetTester tester) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 800);
    addTearDown(tester.view.reset);
  }

  final index = List.generate(
    30,
    (i) => ShellChatTurnIndexItem(
      id: 't$i',
      startedAtMs: i,
      userPreview: 'preview question $i',
      answerPreview: 'preview answer $i',
    ),
  );

  List<ShellChatTurn> transcript(Set<int> loaded) => [
    for (var i = 0; i < 30; i++)
      ShellChatTurn(
        id: 't$i',
        loaded: loaded.contains(i),
        // Deliberately supply preview payloads: an unloaded row must never
        // render these, even if an older caller still passes them through.
        question: loaded.contains(i)
            ? 'full question $i'
            : 'preview question $i',
        blocks: [
          if (loaded.contains(i))
            ShellChatToolGroup([ShellChatThink(body: 'full thought $i')]),
          ShellChatParagraph(
            loaded.contains(i)
                ? '# Full answer $i\n\n${List.filled(8, 'complete paragraph $i').join('\n\n')}'
                : 'preview answer $i',
          ),
        ],
        attachments: loaded.contains(i)
            ? [
                ShellAttachment(
                  id: 'image$i',
                  kind: ShellAttachmentKind.image,
                  name: 'image$i.bmp',
                  bytes: bitmapFixture(16, 16),
                ),
              ]
            : const [],
      ),
  ];

  testWidgets('index summaries appear only in the topic hover preview', (
    tester,
  ) async {
    configure(tester);
    await tester.pumpWidget(
      harness(
        ChatSurface(conversation: transcript({27, 28, 29}), turnIndex: index),
      ),
    );
    await tester.pumpAndSettle();
    final body = find.byType(ChatBody);
    final controller = tester.widget<ChatBody>(body).controller!;
    await tester.sendEventToBinding(
      PointerScrollEvent(
        position: tester.getCenter(body),
        scrollDelta: const Offset(0, -1000000),
      ),
    );
    await tester.pumpAndSettle();
    expect(controller.offset, closeTo(0, 1));
    expect(find.text('正在加载历史消息'), findsWidgets);
    expect(find.textContaining('preview question'), findsNothing);
    expect(find.textContaining('preview answer'), findsNothing);
    expect(find.byType(ChatMarkdown), findsNothing);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(body));
    await mouse.moveTo(
      tester.getCenter(find.byKey(const ValueKey('chat-rail-0'))),
    );
    await tester.pumpAndSettle();
    final preview = find.byKey(const ValueKey('chat-rail-preview'));
    expect(preview, findsOneWidget);
    expect(
      find.descendant(of: preview, matching: find.text('preview question 0')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: preview, matching: find.text('preview answer 0')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: body, matching: find.textContaining('preview')),
      findsNothing,
    );
    await mouse.removePointer();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('scrollbar pages older spine before the pointer is released', (
    tester,
  ) async {
    configure(tester);
    var earliestLoaded = 27;
    final turns = ValueNotifier(
      transcript({for (var i = earliestLoaded; i < 30; i++) i}),
    );
    addTearDown(turns.dispose);
    final response = Completer<void>();
    var pageCalls = 0;
    await tester.pumpWidget(
      harness(
        ValueListenableBuilder(
          valueListenable: turns,
          builder: (_, value, _) => ChatSurface(
            conversation: value,
            turnIndex: index,
            onLoadOlderSpine: () async {
              pageCalls++;
              if (pageCalls == 1) await response.future;
              earliestLoaded = (earliestLoaded - 20).clamp(0, 30);
              turns.value = transcript({
                for (var i = earliestLoaded; i < 30; i++) i,
              });
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final body = find.byType(ChatBody);
    final bounds = tester.getRect(body);
    final mouse = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('chat-scroll-thumb'))),
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveBy(const Offset(0, -20));
    await tester.pump();
    await mouse.moveTo(
      Offset(bounds.right - 3, bounds.top + bounds.height * .35),
    );
    await tester.pumpAndSettle();
    expect(pageCalls, 1, reason: 'Request while mouse is held down');
    expect(find.text('正在加载历史消息'), findsWidgets);
    expect(find.textContaining('preview'), findsNothing);
    response.complete();
    await tester.pumpAndSettle();
    expect(find.text('工作过程'), findsWidgets);
    expect(find.byType(Image), findsWidgets);

    final controller = tester.widget<ChatBody>(body).controller!;
    final before = controller.offset;
    await mouse.moveBy(const Offset(0, 8));
    await tester.pump();
    expect(
      controller.offset,
      greaterThan(before),
      reason: 'Same drag continues after older spine page arrives',
    );
    await mouse.up();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'upward wheel lookahead pages older spine within 5 turns of unloaded boundary',
    (tester) async {
      configure(tester);
      var pageCalls = 0;
      final demand = Completer<void>();
      await tester.pumpWidget(
        harness(
          ChatSurface(
            conversation: transcript({for (var i = 15; i < 30; i++) i}),
            turnIndex: index,
            onLoadOlderSpine: () {
              pageCalls++;
              return demand.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final body = find.byType(ChatBody);
      expect(pageCalls, 0, reason: 'Do not page older spine when far at tail');

      for (var i = 0; i < 120 && pageCalls == 0; i++) {
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: tester.getCenter(body),
            scrollDelta: const Offset(0, -40),
          ),
        );
        await tester.pumpAndSettle();
      }
      expect(pageCalls, 1, reason: 'Lookahead triggers near unloaded boundary');
      demand.complete();
      await tester.pumpAndSettle();
      expect(pageCalls, 1, reason: 'Do not retry in a loop on idle');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('visible spine images automatically hydrate missing bytes', (
    tester,
  ) async {
    configure(tester);
    final hydrated = <String>[];
    ShellChatTurn buildTurn(bool detailLoaded) => ShellChatTurn(
      id: 't-image',
      question: 'look at this image',
      detailLoaded: detailLoaded,
      attachments: [
        ShellAttachment(
          id: 'image',
          kind: ShellAttachmentKind.image,
          name: 'image.bmp',
          bytes: detailLoaded
              ? bitmapFixture(16, 16)
              : bitmapFixture(1, 1).sublist(0, 0),
        ),
      ],
      blocks: const [ShellChatParagraph('image answer')],
    );
    final turn = ValueNotifier(buildTurn(false));
    addTearDown(turn.dispose);
    await tester.pumpWidget(
      harness(
        ValueListenableBuilder(
          valueListenable: turn,
          builder: (_, value, _) => ChatSurface(
            conversation: [value],
            onHydrateTurn: (id, {extraTurnIds = const []}) async {
              hydrated.add(id);
              turn.value = buildTurn(true);
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(hydrated, ['t-image']);
    expect(turn.value.detailLoaded, isTrue);
    expect(turn.value.attachments.single.bytes, isNotEmpty);
    expect(find.byType(Image), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'truncated 16KB prose renders expand action and hydrates full text on tap',
    (tester) async {
      configure(tester);
      final hydrated = <String>[];
      var detailLoaded = false;
      ShellChatTurn buildTurn() => ShellChatTurn(
        id: 't-trunc',
        loaded: true,
        detailLoaded: detailLoaded,
        questionTruncated: !detailLoaded,
        spineTruncated: !detailLoaded,
        question: detailLoaded ? '完整超长提问全文' : '截断提问前缀…',
        blocks: [
          ShellChatParagraph(
            detailLoaded ? '完整超长回答全文内容' : '截断回答前缀…',
            truncated: !detailLoaded,
          ),
        ],
      );
      final turns = ValueNotifier([buildTurn()]);
      addTearDown(turns.dispose);

      await tester.pumpWidget(
        harness(
          ValueListenableBuilder(
            valueListenable: turns,
            builder: (_, value, _) => ChatSurface(
              conversation: value,
              onHydrateTurn: (id, {extraTurnIds = const []}) async {
                hydrated.add(id);
                detailLoaded = true;
                turns.value = [buildTurn()];
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('内容较长，点击展开全文'), findsNWidgets(2));
      await tester.tap(find.text('内容较长，点击展开全文').last);
      await tester.pumpAndSettle();

      expect(hydrated, ['t-trunc']);
      expect(find.text('内容较长，点击展开全文'), findsNothing);
      expect(find.text('完整超长提问全文'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is ChatMarkdown && w.data == '完整超长回答全文内容',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'pending older-spine requests coalesce and do not retry in a loop on empty page',
    (tester) async {
      configure(tester);
      final requests = <Completer<void>>[];
      await tester.pumpWidget(
        harness(
          ChatSurface(
            conversation: transcript({27, 28, 29}),
            turnIndex: index,
            onLoadOlderSpine: () {
              final done = Completer<void>();
              requests.add(done);
              return done.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final body = find.byType(ChatBody);
      final bounds = tester.getRect(body);
      final mouse = await tester.startGesture(
        tester.getCenter(find.byKey(const ValueKey('chat-scroll-thumb'))),
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(0, -20));
      await tester.pump();
      await mouse.moveTo(
        Offset(bounds.right - 3, bounds.top + bounds.height * .5),
      );
      await tester.pumpAndSettle();
      expect(requests, hasLength(1));
      for (final fraction in [.4, .3, .2, .1]) {
        await mouse.moveTo(
          Offset(bounds.right - 3, bounds.top + bounds.height * fraction),
        );
        await tester.pump();
      }
      expect(
        requests,
        hasLength(1),
        reason: 'Do not queue concurrent older-spine requests while dragging',
      );
      requests.first.complete();
      await tester.pumpAndSettle();
      expect(requests, hasLength(2));
      // An empty response that makes zero progress must not keep retrying while
      // the pointer stays still.
      requests.last.complete();
      await tester.pumpAndSettle();
      await mouse.up();
      await tester.pumpAndSettle();
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(requests, hasLength(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'opening a session loads visible placeholders without scrolling',
    (tester) async {
      configure(tester);
      final requests = <Completer<void>>[];
      var loadedStart = 30;
      final turns = ValueNotifier(<ShellChatTurn>[
        for (var i = 0; i < 30; i++)
          ShellChatTurn(id: 't$i', loaded: i >= loadedStart),
      ]);
      addTearDown(turns.dispose);
      await tester.pumpWidget(
        harness(
          ValueListenableBuilder(
            valueListenable: turns,
            builder: (_, value, _) => ChatSurface(
              conversation: value,
              turnIndex: index,
              onLoadOlderSpine: () {
                final done = Completer<void>();
                requests.add(done);
                return done.future;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(requests, isNotEmpty, reason: '打开会话就该去取视口里的占位轮次，不该等用户滚动');
      for (var round = 0; round < 5; round++) {
        if (!requests.any((r) => !r.isCompleted)) break;
        final done = requests.firstWhere((r) => !r.isCompleted);
        loadedStart = (loadedStart - 15).clamp(0, 30);
        turns.value = [
          for (var i = 0; i < 30; i++)
            ShellChatTurn(id: 't$i', loaded: i >= loadedStart),
        ];
        done.complete();
        await tester.pumpAndSettle();
      }
      expect(find.textContaining('正在加载历史消息'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
