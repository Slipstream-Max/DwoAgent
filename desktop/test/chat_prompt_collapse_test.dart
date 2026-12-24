import 'package:dwo_desktop/design/tokens/dwo_colors.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';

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

  testWidgets('short user prompt stays unchanged without collapse controls', (
    tester,
  ) async {
    configure(tester);
    await tester.pumpWidget(
      harness(
        const ChatBody(
          conversation: [
            ShellChatTurn(
              id: 'short',
              question: '帮我看一下 12 月 3 日那条锁竞争的日志，重点是 WAL 重放阶段。',
              completed: true,
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    expect(find.text('展开全文'), findsNothing);
    expect(find.text('收起'), findsNothing);
    expect(find.byType(RawScrollbar), findsNothing);
  });

  testWidgets('long user prompt collapses to three lines and toggles', (
    tester,
  ) async {
    configure(tester);
    final text = List.generate(5, (i) => '第 $i 行：这是一段比较长的用户提示内容。').join('\n');
    await tester.pumpWidget(
      harness(
        ChatBody(
          conversation: [
            ShellChatTurn(id: 'long', question: text, completed: true),
          ],
        ),
      ),
    );
    await tester.pump();

    final prompt = find.text(text);
    expect(prompt, findsOneWidget);
    expect(tester.widget<Text>(prompt).maxLines, 3);
    expect(find.text('展开全文'), findsOneWidget);
    expect(find.text('共 5 行'), findsOneWidget);
    expect(find.byType(RawScrollbar), findsNothing);

    await tester.tap(find.text('展开全文'));
    await tester.pump();
    expect(tester.widget<Text>(find.text(text)).maxLines, isNull);
    expect(find.text('收起'), findsOneWidget);

    await tester.tap(find.text('收起'));
    await tester.pump();
    expect(tester.widget<Text>(find.text(text)).maxLines, 3);
    expect(find.text('展开全文'), findsOneWidget);
  });

  testWidgets(
    'very long user prompt scrolls inside the bubble with a thought-style scrollbar',
    (tester) async {
      configure(tester);
      final text = List.generate(
        14,
        (i) => '第 $i 行：这段日志比较长，展开之后应该在气泡内部滚动，而不是把整页撑高。',
      ).join('\n');
      await tester.pumpWidget(
        harness(
          ChatBody(
            conversation: [
              ShellChatTurn(id: 'very-long', question: text, completed: true),
            ],
          ),
        ),
      );
      await tester.pump();

      expect(find.text('展开全文'), findsOneWidget);
      await tester.tap(find.text('展开全文'));
      await tester.pump();

      final scroll = find.byType(SingleChildScrollView);
      expect(scroll, findsOneWidget);
      final scrollbar = tester.widget<RawScrollbar>(find.byType(RawScrollbar));
      expect(scrollbar.thumbVisibility, isTrue);
      expect(scrollbar.interactive, isTrue);
      expect(scrollbar.thickness, DwoMetrics.shellChatScrollbar);
      expect(scrollbar.radius, const Radius.circular(3));
      expect(scrollbar.thumbColor, DwoColors.dark.textDisabled);
      expect(
        tester.getSize(find.byType(RawScrollbar)).height,
        lessThanOrEqualTo(DwoMetrics.shellChatBubbleScrollMaxHeight),
      );
      expect(
        tester
            .widget<SingleChildScrollView>(scroll)
            .controller!
            .position
            .maxScrollExtent,
        greaterThan(0),
      );

      await tester.tap(find.text('收起'));
      await tester.pump();
      expect(find.byType(SingleChildScrollView), findsNothing);
      expect(tester.widget<Text>(find.text(text)).maxLines, 3);
    },
  );

  testWidgets(
    'hydrated truncated prompt expands once without duplicate controls',
    (tester) async {
      configure(tester);
      final fullText = List.generate(
        16,
        (i) => '第 $i 行：补全后的长提问应该直接展开并进入气泡内滚动。',
      ).join('\n');
      final hydrated = <String>[];
      var loaded = false;
      ShellChatTurn buildTurn() => ShellChatTurn(
        id: 'hydrate-long',
        loaded: true,
        detailLoaded: loaded,
        questionTruncated: !loaded,
        spineTruncated: !loaded,
        question: loaded ? fullText : '截断提问前缀…',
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
                loaded = true;
                turns.value = [buildTurn()];
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('内容较长，点击展开全文'), findsOneWidget);
      expect(find.text('展开全文'), findsNothing);
      expect(find.text('收起'), findsNothing);
      expect(find.byType(RawScrollbar), findsNothing);

      await tester.tap(find.text('内容较长，点击展开全文'));
      await tester.pumpAndSettle();

      expect(hydrated, ['hydrate-long']);
      expect(find.text('内容较长，点击展开全文'), findsNothing);
      expect(find.text('收起'), findsOneWidget);
      expect(tester.widget<Text>(find.text(fullText)).maxLines, isNull);
      expect(find.byType(RawScrollbar), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
