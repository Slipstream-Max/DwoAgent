import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/todo_models.dart';
import 'package:dwo_desktop/features/shell/state/todo_state.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/data/chat_presenter.dart';
import 'package:dwo_desktop/protocol/acp/acp_reducer.dart';

import 'support/gui_fixtures.dart' show harness;
import 'support/dwo_fonts.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets('实时思考预览独立滚动，完成后收起并能展开全文', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    List<ShellChatTurn> transcript({required bool running, int lines = 60}) => [
      ShellChatTurn(
        id: 't0',
        question: 'old question',
        blocks: [
          ShellChatParagraph(List.filled(30, 'Earlier answer.').join('\n\n')),
        ],
      ),
      ShellChatTurn(
        id: 'live',
        completed: false,
        question: 'current question',
        blocks: [
          ShellChatToolGroup([
            ShellChatThink(
              body: [
                for (var i = 0; i < lines; i++)
                  '思考 line $i —— 检查布局与滚动行为，确认光标下的滚动目标。',
              ].join('\n'),
              running: running,
            ),
          ]),
        ],
      ),
    ];

    final turns = ValueNotifier(transcript(running: true));
    addTearDown(turns.dispose);
    await tester.pumpWidget(
      harness(
        ValueListenableBuilder(
          valueListenable: turns,
          builder: (_, conversation, _) =>
              ChatSurface(conversation: conversation),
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

    final body = find.byType(ChatBody);
    final outer = tester.widget<ChatBody>(body).controller!;
    outer.jumpTo(outer.position.maxScrollExtent);
    await tester.pumpAndSettle();

    Finder box() => find.byKey(const ValueKey('chat-think-box')).last;
    Future<void> wheel(Offset at, double dy) async {
      await tester.sendEventToBinding(
        PointerScrollEvent(position: at, scrollDelta: Offset(0, dy)),
      );
      await tester.pump();
    }

    expect(find.byKey(const ValueKey('chat-think-box')), findsOneWidget);
    final scrollable = find
        .descendant(of: box(), matching: find.byType(Scrollable))
        .first;
    final inner = tester.state<ScrollableState>(scrollable).position;
    expect(
      tester.getSize(box()).height,
      lessThanOrEqualTo(DwoMetrics.shellChatThinkHeight),
    );
    expect(inner.maxScrollExtent, greaterThan(0));
    expect(find.textContaining('思考 line 0'), findsOneWidget);
    final outerBefore = outer.offset;
    await wheel(tester.getRect(box()).center, -120);
    expect(inner.extentAfter, greaterThan(0));
    expect(outer.offset, closeTo(outerBefore, 1));
    final reading = inner.pixels;
    turns.value = transcript(running: true, lines: 80);
    await tester.pump(const Duration(milliseconds: 33));
    expect(inner.pixels, reading);
    expect(
      tester.getSize(box()).height,
      lessThanOrEqualTo(DwoMetrics.shellChatThinkHeight),
    );

    turns.value = transcript(running: false);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('chat-think-box')), findsNothing);
    await tester.tap(find.text('思考'));
    await tester.pumpAndSettle();
    expect(find.textContaining('思考 line 0'), findsOneWidget);
    expect(
      tester.getSize(box()).height,
      lessThanOrEqualTo(DwoMetrics.shellChatThinkHeight),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('短思考只占文字高度，长高时外层跟着贴底', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final reducer = AcpReducer();
    final turns = ValueNotifier(<ShellChatTurn>[]);
    addTearDown(turns.dispose);
    void message(String role, String id, String text) {
      reducer.apply('s', {
        'sessionUpdate': role,
        'messageId': id,
        'content': role.endsWith('_chunk')
            ? {'type': 'text', 'text': text}
            : [
                {'type': 'text', 'text': text},
              ],
      });
      turns.value = presentConversation(reducer.session('s'));
    }

    message('user_message', 'u0', 'current question');
    message('agent_message', 'a0', 'Earlier answer.');
    message('agent_thought_chunk', 't1', 'Preview files are tracked.');

    await tester.pumpWidget(
      harness(
        ValueListenableBuilder(
          valueListenable: turns,
          builder: (_, conversation, _) =>
              ChatSurface(conversation: conversation),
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

    final outer = tester.widget<ChatBody>(find.byType(ChatBody)).controller!;
    Finder box() => find.byKey(const ValueKey('chat-think-box')).last;
    double boxHeight() => tester.getSize(box()).height;

    // 一行字：框只有文字那么高，不预留整个思考视窗。
    expect(boxHeight(), lessThan(DwoMetrics.shellChatThinkHeight));
    expect(outer.position.extentAfter, closeTo(0, 1));

    var last = boxHeight();
    for (var i = 1; i <= 3; i++) {
      message('agent_thought_chunk', 't1', '\nline $i 检查布局和滚动。');
      await tester.pump();
      await tester.pump();
      expect(boxHeight(), greaterThan(last));
      expect(outer.position.extentAfter, closeTo(0, 1));
      last = boxHeight();
    }

    // 长过上限：高度封在视窗，多出来的内容在框里滚。
    for (var i = 4; i <= 40; i++) {
      message('agent_thought_chunk', 't1', '\nline $i 检查布局和滚动。');
    }
    await tester.pump();
    await tester.pump();
    expect(boxHeight(), DwoMetrics.shellChatThinkHeight);
    expect(outer.position.extentAfter, closeTo(0, 1));
    expect(tester.takeException(), isNull);
  });
}
