import 'dart:async';
import 'dart:convert';

import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/data/chat_presenter.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/todo_models.dart';
import 'package:dwo_desktop/features/shell/state/todo_state.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/chat_markdown.dart';
import 'package:dwo_desktop/daemon/native_session_store.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';
import 'support/image_fixtures.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets(
    'long commands wrap on click while the output arrow stays independent',
    (tester) async {
      final command =
          'pwsh -Command "${List.filled(12, 'long argument').join(' ')}"\n${'x' * 120}';
      List<ShellChatTurn> transcript(String output) => [
        ShellChatTurn(
          blocks: [
            ShellChatToolGroup([
              ShellChatRun(
                command: command,
                output: [ShellChatOutputLine(output)],
                exitCode: 0,
              ),
            ]),
          ],
        ),
      ];
      final value = ValueNotifier(transcript('first output'));
      addTearDown(value.dispose);
      await tester.pumpWidget(
        harness(
          Center(
            child: SizedBox(
              width: 340,
              child: ValueListenableBuilder(
                valueListenable: value,
                builder: (_, turns, _) => ChatBody(conversation: turns),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final arrow = find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == '命令输出',
      );
      expect(find.text(command), findsNothing);
      expect(find.text('first output'), findsNothing);
      await tester.tap(arrow);
      await tester.pumpAndSettle();
      final text = find.text(command);
      final collapsedHeight = tester.getSize(text).height;
      expect(tester.widget<Text>(text).maxLines, 1);
      expect(find.text('first output'), findsOneWidget);
      await tester.tap(text);
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(text).maxLines, isNull);
      expect(tester.getSize(text).height, greaterThan(collapsedHeight * 2));
      expect(find.text('first output'), findsOneWidget);
      expect(tester.takeException(), isNull);
      value.value = transcript('updated output');
      await tester.pump();
      expect(tester.widget<Text>(text).maxLines, isNull);
      expect(find.text('updated output'), findsOneWidget);
      await tester.tap(text);
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(text).maxLines, 1);
      expect(find.text('updated output'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '300 thought updates keep one bounded decoded thumbnail without flicker',
    (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1600, 1200);
      addTearDown(tester.view.reset);
      final cache = PaintingBinding.instance.imageCache;
      cache.clear();
      cache.clearLiveImages();
      final reducer = AcpReducer();
      reducer.apply('s1', {
        'sessionUpdate': 'user_message',
        'messageId': 'u1',
        'content': [
          {
            'type': 'image',
            'mimeType': 'image/bmp',
            'data': base64Encode(bitmapFixture(1600, 900)),
          },
        ],
      });
      final value = ValueNotifier(presentConversation(reducer.session('s1')));
      addTearDown(value.dispose);
      await tester.pumpWidget(
        harness(
          ValueListenableBuilder(
            valueListenable: value,
            builder: (_, turns, _) => ChatBody(conversation: turns),
          ),
        ),
      );
      final provider = tester.widget<Image>(find.byType(Image)).image;
      await tester.runAsync(() async {
        final ready = Completer<void>();
        final stream = provider.resolve(ImageConfiguration.empty);
        final listener = ImageStreamListener(
          (info, _) {
            info.dispose();
            ready.complete();
          },
          onError: (Object error, StackTrace? stack) =>
              ready.completeError(error, stack),
        );
        stream.addListener(listener);
        try {
          await ready.future;
        } finally {
          stream.removeListener(listener);
        }
      });
      await tester.pump();
      final decoded = tester.widget<RawImage>(find.byType(RawImage)).image!;
      expect(decoded.width, lessThanOrEqualTo(DwoMetrics.shellAttachThumb * 2));
      expect(
        decoded.height,
        lessThanOrEqualTo(DwoMetrics.shellAttachThumb * 2),
      );
      final initialBytes = cache.currentSizeBytes;
      expect(initialBytes, greaterThan(0));
      for (var i = 0; i < 300; i++) {
        reducer.apply('s1', {
          'sessionUpdate': 'agent_thought_chunk',
          'messageId': 'a1',
          'content': {'type': 'text', 'text': 'thinking $i '},
        });
        value.value = presentConversation(reducer.session('s1'));
        await tester.pump();
        expect(
          tester.widget<RawImage>(find.byType(RawImage)).image,
          same(decoded),
          reason: 'Never replace the visible image with a loading frame',
        );
      }
      expect(cache.currentSize, 1);
      expect(cache.currentSizeBytes, initialBytes);
      expect(cache.pendingImageCount, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(cache.liveImageCount, 0);
      cache.clear();
    },
  );

  testWidgets(
    'turn completion folds earlier paragraphs and keeps the final result open',
    (tester) async {
      final value = ValueNotifier([
        const ShellChatTurn(
          completed: false,
          blocks: [
            ShellChatParagraph('过程中的正文 A'),
            ShellChatToolGroup([
              ShellChatThink(body: 'thinking'),
              ShellChatRun(command: 'cargo test'),
            ]),
            ShellChatParagraph('最终正文 B'),
          ],
        ),
      ]);
      addTearDown(value.dispose);
      await tester.pumpWidget(
        harness(
          ValueListenableBuilder(
            valueListenable: value,
            builder: (_, turns, _) => ChatBody(conversation: turns),
          ),
        ),
      );
      expect(find.text('过程中的正文 A'), findsOneWidget);
      expect(find.text('最终正文 B'), findsOneWidget);

      value.value = [
        const ShellChatTurn(
          completed: true,
          blocks: [
            ShellChatParagraph('过程中的正文 A'),
            ShellChatToolGroup([
              ShellChatThink(body: 'thinking'),
              ShellChatRun(command: 'cargo test'),
            ]),
            ShellChatParagraph('最终正文 B'),
          ],
        ),
      ];
      await tester.pumpAndSettle();
      // Only a prompt's last paragraph is its answer. The narration before it
      // is work, so it folds away with the tool run instead of reading as a
      // second answer with a 工作过程 line wedged under it.
      expect(find.byType(ChatMarkdown), findsOneWidget);
      expect(find.text('过程中的正文 A'), findsNothing);
      expect(find.text('最终正文 B'), findsOneWidget);
      expect(find.text('工作过程'), findsOneWidget);
      expect(find.text('思考'), findsNothing);
      await tester.tap(find.text('工作过程'));
      await tester.pumpAndSettle();
      expect(find.text('过程中的正文 A'), findsOneWidget);
      expect(find.textContaining('思考 1 次'), findsOneWidget);
      await tester.tap(find.textContaining('思考 1 次'));
      await tester.pumpAndSettle();
      expect(find.text('思考'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'streaming follows the bottom but never cancels a scrollbar drag',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 760);
      addTearDown(tester.view.reset);
      List<ShellChatTurn> transcript(int chunks) => [
        ShellChatTurn(
          question: 'question',
          blocks: [
            ShellChatParagraph(List.filled(18, 'earlier answer').join('\n\n')),
            ShellChatToolGroup([
              ShellChatThink(body: List.filled(chunks, 'thinking').join('\n')),
            ]),
          ],
        ),
      ];
      final value = ValueNotifier(transcript(3));
      addTearDown(value.dispose);
      await tester.pumpWidget(
        harness(
          ValueListenableBuilder(
            valueListenable: value,
            builder: (_, turns, _) => ChatSurface(conversation: turns),
          ),
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatSurface)),
      );
      container.read(shellTodoProvider.notifier).state = const ShellTodoView(
        todo: ShellTodo(),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('思考'));
      await tester.pumpAndSettle();
      final body = find.byType(ChatBody);
      final controller = tester.widget<ChatBody>(body).controller!;
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      value.value = transcript(6);
      await tester.pumpAndSettle();
      expect(controller.position.extentAfter, closeTo(0, 2));

      // The desktop scrollbar overlays ChatBody at the right edge.
      final bounds = tester.getRect(body);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(
        location: Offset(bounds.right - 5, bounds.bottom - 15),
      );
      await mouse.moveTo(Offset(bounds.right - 5, bounds.bottom - 16));
      await tester.pump(const Duration(milliseconds: 200));
      await mouse.down(Offset(bounds.right - 5, bounds.bottom - 15));
      await mouse.moveBy(const Offset(0, -24));
      await mouse.moveBy(const Offset(0, -8));
      await tester.pump();
      final held = controller.offset;
      expect(
        controller.position.extentAfter,
        greaterThan(0),
        reason: 'The real thumb must move',
      );
      expect(
        controller.position.extentAfter,
        lessThan(100),
        reason: 'Reproduce the old near-bottom jump',
      );
      for (var i = 7; i < 16; i++) {
        value.value = transcript(i);
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          controller.offset,
          closeTo(held, .1),
          reason: 'Incoming thoughts must not move the held scrollbar',
        );
      }
      await mouse.moveBy(const Offset(0, -45));
      await tester.pump();
      expect(
        controller.offset,
        lessThan(held),
        reason: 'Drag remains active after updates',
      );
      await mouse.up();
      await mouse.removePointer();
      await tester.pumpAndSettle();
      final reading = controller.offset;
      value.value = transcript(20);
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(reading, .1));
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      value.value = transcript(24);
      await tester.pumpAndSettle();
      expect(
        controller.position.extentAfter,
        closeTo(0, 2),
        reason: 'Returning to the bottom resumes follow',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'sticky bottom survives single commands, grouped commands and automatic thought folding',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 760);
      addTearDown(tester.view.reset);
      final value = ValueNotifier(<ShellChatTurn>[]);
      addTearDown(value.dispose);
      void update(List<ShellChatTool> tools, {String? answer}) {
        value.value = [
          ShellChatTurn(
            id: 'old',
            question: 'old question',
            blocks: [
              ShellChatParagraph(
                List.filled(25, 'earlier answer').join('\n\n'),
              ),
            ],
          ),
          ShellChatTurn(
            id: 'current',
            question: 'current question',
            blocks: [
              ShellChatToolGroup(tools),
              if (answer != null) ShellChatParagraph(answer),
            ],
          ),
        ];
      }

      update([const ShellChatThink(body: 'thinking', running: true)]);
      await tester.pumpWidget(
        harness(
          ValueListenableBuilder(
            valueListenable: value,
            builder: (_, turns, _) => ChatSurface(conversation: turns),
          ),
        ),
      );
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ChatSurface)),
      );
      container.read(shellTodoProvider.notifier).state = const ShellTodoView(
        todo: ShellTodo(),
      );
      await tester.pumpAndSettle();
      final controller = tester
          .widget<ChatBody>(find.byType(ChatBody))
          .controller!;
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      for (var i = 0; i < 8; i++) {
        update([
          const ShellChatThink(body: 'done'),
          for (var j = 0; j <= i; j++)
            ShellChatRun(command: 'command $j', running: j == i),
        ]);
        await tester.pumpAndSettle();
        expect(
          controller.position.extentAfter,
          closeTo(0, 2),
          reason: 'new command $i must keep following',
        );
        update([
          const ShellChatThink(body: 'done'),
          for (var j = 0; j <= i; j++)
            ShellChatRun(command: 'command $j', exitCode: 0),
        ]);
        await tester.pumpAndSettle();
        expect(
          controller.position.extentAfter,
          closeTo(0, 2),
          reason: 'completion folds without losing follow',
        );
      }
      update([const ShellChatRun(command: 'single command', running: true)]);
      await tester.pumpAndSettle();
      expect(controller.position.extentAfter, closeTo(0, 2));
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == '命令输出',
        ),
      );
      await tester.pumpAndSettle();
      for (var i = 1; i < 10; i++) {
        update([
          ShellChatRun(
            command: 'single command',
            running: true,
            output: [
              for (var j = 0; j < i; j++) ShellChatOutputLine('output $j'),
            ],
          ),
        ]);
        await tester.pumpAndSettle();
        expect(
          controller.position.extentAfter,
          closeTo(0, 2),
          reason: 'manual output expansion follows as content grows',
        );
      }
      final input = tester.widget<EditableText>(
        find.byType(EditableText).first,
      );
      input.focusNode.requestFocus();
      await tester.pump();
      // Match the backend transition: tool group closes while answer chunks
      // arrive every frame, including Markdown blocks that change their height.
      for (var i = 1; i < 25; i++) {
        update(
          [
            const ShellChatThink(body: 'done'),
            const ShellChatRun(command: 'single command', exitCode: 0),
          ],
          answer:
              '# Summary\n\n${List.generate(i, (n) => '- answer paragraph $n\n\ncode: `sample`').join('\n\n')}',
        );
        await tester.pump(const Duration(milliseconds: 16));
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          controller.position.extentAfter,
          closeTo(0, 2),
          reason: 'answer chunk $i must stay attached to the bottom',
        );
        expect(
          input.focusNode.hasFocus,
          isTrue,
          reason: 'streaming must preserve composer focus',
        );
      }
      await tester.pumpAndSettle();
      expect(controller.position.extentAfter, closeTo(0, 2));
      final viewportCenter = tester.getCenter(find.byType(ChatBody));
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: viewportCenter,
          scrollDelta: const Offset(0, -140),
        ),
      );
      await tester.pumpAndSettle();
      final readingOffset = controller.offset;
      expect(controller.position.extentAfter, greaterThan(0));
      update(
        [
          const ShellChatThink(body: 'done'),
          const ShellChatRun(command: 'single command', exitCode: 0),
        ],
        answer:
            '# Summary\n\n${List.generate(40, (n) => '- answer paragraph $n\n\ncode: `sample`').join('\n\n')}',
      );
      await tester.pumpAndSettle();
      expect(
        controller.offset,
        closeTo(readingOffset, 1),
        reason: 'a real wheel scroll pauses tail following',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'live group previews current thought and command, manual collapse wins',
    (tester) async {
      final live = ValueNotifier(<ShellChatTurn>[
        const ShellChatTurn(
          completed: false,
          blocks: [
            ShellChatToolGroup([
              ShellChatRun(command: 'old command', exitCode: 0),
              ShellChatRead('old/path.dart'),
              ShellChatThink(body: '正在分析第一步。\n正在分析第二步。', running: true),
              ShellChatRun(
                command: 'cargo test --workspace',
                output: [ShellChatOutputLine('running tests')],
                running: true,
              ),
            ]),
          ],
        ),
      ]);
      addTearDown(live.dispose);
      await tester.pumpWidget(
        harness(
          ValueListenableBuilder(
            valueListenable: live,
            builder: (_, conversation, _) =>
                ChatBody(conversation: conversation),
          ),
        ),
      );
      expect(find.text('running tests'), findsNothing);
      expect(find.text('cargo test --workspace'), findsOneWidget);
      expect(find.text('old command'), findsNothing);
      expect(find.text('path.dart'), findsNothing);
      expect(
        find.textContaining('正在分析第一步。', findRichText: true),
        findsOneWidget,
      );
      await tester.tap(find.textContaining('思考 1 次'));
      await tester.pump();
      expect(find.text('cargo test --workspace'), findsOneWidget);
      expect(find.text('old command'), findsOneWidget);
      expect(find.text('path.dart'), findsOneWidget);
      expect(find.text('思考'), findsOneWidget);
      expect(
        find.textContaining('正在分析第一步。', findRichText: true),
        findsOneWidget,
      );

      // A user's fold choice stays effective during later stream snapshots.
      await tester.tap(find.text('思考'));
      await tester.pumpAndSettle();
      expect(find.text('running tests'), findsNothing);
      live.value = [
        const ShellChatTurn(
          blocks: [
            ShellChatToolGroup([
              ShellChatRun(command: 'old command', exitCode: 0),
              ShellChatRead('old/path.dart'),
              ShellChatThink(body: '已完成思考。', running: false),
              ShellChatRun(
                command: 'cargo test --workspace',
                output: [ShellChatOutputLine('finished')],
                running: false,
                exitCode: 0,
              ),
            ]),
          ],
        ),
      ];
      await tester.pumpAndSettle();
      expect(find.text('finished'), findsNothing);
      expect(find.text('old command'), findsNothing);
      expect(find.text('cargo test --workspace'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('long edit paths and diff lines stay inside the editor card', (
    tester,
  ) async {
    const path =
        r'\\?\C:\Users\alice\Documents\GitHub\dwo_desktop\lib\features\settings\widget\settings_detail.dart';
    const longLine =
        'diff --git a/lib/features/settings/widget/settings_detail.dart '
        'b/lib/features/settings/widget/settings_detail.dart';
    final conversation = <ShellChatTurn>[
      ShellChatTurn(
        blocks: [
          ShellChatToolGroup([
            ShellChatEdit(
              path: path,
              diff: [
                ShellChatDiffLine(ShellChatDiffKind.context, longLine),
                ShellChatDiffLine(ShellChatDiffKind.removed, longLine),
                ShellChatDiffLine(ShellChatDiffKind.added, longLine),
              ],
            ),
          ]),
        ],
      ),
    ];
    await tester.pumpWidget(harness(ChatBody(conversation: conversation)));
    expect(find.text('settings_detail.dart'), findsOneWidget);
    expect(find.text(path), findsNothing);
    await tester.tap(find.text('已编辑').first);
    await tester.pumpAndSettle();
    expect(find.byTooltip(path), findsOneWidget);
    expect(find.text('已编辑的文件'), findsOneWidget);
    expect(
      find.text(longLine),
      findsNWidgets(2),
      reason: 'Only added and removed lines appear in the diff card',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('reopening shows active compaction in a collapsed group', (
    tester,
  ) async {
    final reducer = AcpReducer();
    Map<String, Object?> notice(String category) => {
      'kind': 'notification',
      'category': category,
      'turn_id': 't1',
      'data': {'compactionId': 'cmp'},
    };
    final view = applyNativeSessionView(reducer, 's', {
      'phase': 'running',
      'active_turn_id': 't1',
      'transcript': [
        {
          'kind': 'assistant_completed',
          'turn_id': 't1',
          'thought_message_id': 'th',
          'reasoning': 'earlier thought',
        },
        notice('compaction_started'),
      ],
    });
    expect(view.isCompacting, isTrue);
    await tester.pumpWidget(
      harness(ChatBody(conversation: presentConversation(view))),
    );
    expect(find.text('正在压缩上下文'), findsOneWidget);
    applyNativeEvent(reducer, 's', notice('compaction_completed'));
    final next = reducer.session('s');
    expect(next.isCompacting, isFalse);
    expect(next.state, 'running');
    expect(next.systemEvents.length, 1);
    await tester.pumpWidget(
      harness(ChatBody(conversation: presentConversation(next))),
    );
    await tester.pumpAndSettle();
    expect(find.text('正在压缩上下文'), findsNothing);
  });

  testWidgets('folded notices wait inside the work disclosure', (tester) async {
    final turns = [
      ShellChatTurn(
        blocks: [
          ShellChatToolGroup([
            const ShellChatNoticeTool(
              ShellChatNotice(
                id: 'n1',
                category: 'compaction_started',
                level: 'info',
              ),
            ),
            const ShellChatThink(body: 'thinking'),
          ]),
          const ShellChatParagraph('answer'),
        ],
      ),
    ];
    await tester.pumpWidget(harness(ChatBody(conversation: turns)));
    expect(find.text('工作过程'), findsOneWidget);
    expect(find.text('正在压缩上下文'), findsNothing);
    await tester.tap(find.text('工作过程'));
    await tester.pumpAndSettle();
    expect(find.text('正在压缩上下文'), findsNothing);
    await tester.tap(find.textContaining('思考 1 次'));
    await tester.pumpAndSettle();
    expect(find.text('正在压缩上下文'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
