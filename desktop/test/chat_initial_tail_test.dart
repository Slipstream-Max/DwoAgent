import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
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

  for (final delayed in [false, true]) {
    testWidgets('first visible session frame is at tail (delayed=$delayed)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1100, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final conversation = List.generate(
        45,
        (i) => ShellChatTurn(
          id: 'turn-$i',
          question: 'question $i',
          blocks: [
            ShellChatParagraph(
              List.filled(
                i % 3 == 0 ? 25 : 2,
                'answer $i — uneven history height.',
              ).join('\n\n'),
            ),
          ],
        ),
      );
      final turns = ValueNotifier(delayed ? <ShellChatTurn>[] : conversation);
      addTearDown(turns.dispose);
      await tester.pumpWidget(
        harness(
          ValueListenableBuilder(
            valueListenable: turns,
            builder: (_, value, _) => ChatSurface(
              key: const ValueKey('session-one'),
              conversation: value,
            ),
          ),
        ),
      );
      if (delayed) {
        await tester.pumpAndSettle();
        turns.value = conversation;
        await tester.pump();
      }
      var revealed = false;
      for (var frame = 0; frame < 100; frame++) {
        final body = find.byType(ChatBody);
        final opacity = tester.widget<Opacity>(
          find.ancestor(of: body, matching: find.byType(Opacity)).first,
        );
        final controller =
            tester.widget<ChatBody>(body).controller! as ChatScrollController;
        if (opacity.opacity > 0) {
          expect(controller.position.extentAfter, closeTo(0, 1));
          expect(
            controller.tagMap.containsKey(conversation.length - 1),
            isTrue,
          );
          revealed = true;
          break;
        }
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(revealed, isTrue, reason: 'Initial positioning must finish');
      expect(tester.takeException(), isNull);
    });
  }
}
