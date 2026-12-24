import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/chat_thought_viewport.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart' show harness;

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  Future<void> pumpConversation(
    WidgetTester tester,
    List<ShellChatTurn> turns, {
    bool disableAnimations = false,
  }) => tester.pumpWidget(
    harness(
      MediaQuery(
        data: MediaQueryData(disableAnimations: disableAnimations),
        child: ChatBody(conversation: turns),
      ),
    ),
  );

  Finder drawerOf(Finder content) =>
      find.ancestor(of: content, matching: find.byType(SizeTransition)).first;

  Future<double> openAndMeasure(
    WidgetTester tester,
    Finder toggle,
    Finder content,
  ) async {
    await tester.tap(toggle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    final middle = tester.getSize(drawerOf(content)).height;
    expect(middle, greaterThan(0));
    await tester.pumpAndSettle();
    final opened = tester.getSize(drawerOf(content)).height;
    expect(middle, lessThan(opened));
    return opened;
  }

  Future<void> closeAndMeasure(
    WidgetTester tester,
    Finder toggle,
    Finder content,
    double opened,
  ) async {
    await tester.tap(toggle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final middle = tester.getSize(drawerOf(content)).height;
    expect(middle, greaterThan(0));
    expect(middle, lessThan(opened));
    await tester.pumpAndSettle();
    expect(content, findsNothing);
  }

  testWidgets('tool group and thought open and close as clipped drawers', (
    tester,
  ) async {
    await pumpConversation(tester, const [
      ShellChatTurn(
        completed: false,
        blocks: [
          ShellChatToolGroup([
            ShellChatThink(body: 'drawer thought body'),
            ShellChatRead('lib/drawer.dart'),
          ]),
        ],
      ),
    ]);
    await tester.pumpAndSettle();

    final groupContent = find.byKey(const ValueKey('tool-group-scroll-box'));
    await openAndMeasure(tester, find.textContaining('思考 1 次'), groupContent);

    final thoughtContent = find.byType(ChatThoughtViewport);
    final opened = await openAndMeasure(
      tester,
      find.text('思考'),
      thoughtContent,
    );
    await closeAndMeasure(tester, find.text('思考'), thoughtContent, opened);

    await tester.tap(find.textContaining('思考 1 次'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(groupContent, findsOneWidget);
    final closingHeight = tester.getSize(drawerOf(groupContent)).height;
    expect(closingHeight, greaterThan(0));
    await tester.pumpAndSettle();
    expect(groupContent, findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final thinking in [true, false]) {
    testWidgets(
      'group animates around a live ${thinking ? 'thought' : 'command'}',
      (tester) async {
        List<ShellChatTurn> turns(String text) => [
          ShellChatTurn(
            id: 'live',
            completed: false,
            blocks: [
              ShellChatToolGroup([
                const ShellChatRead('lib/history.dart'),
                const ShellChatRead('lib/other.dart'),
                if (thinking)
                  ShellChatThink(body: text, running: true)
                else
                  ShellChatRun(
                    command: 'flutter test',
                    running: true,
                    output: [ShellChatOutputLine(text)],
                  ),
              ]),
            ],
          ),
        ];
        await pumpConversation(tester, turns('first'));
        await tester.pumpAndSettle();
        final header = find.textContaining('读取 2 个文件');
        final preview = find.text(thinking ? '思考' : 'flutter test');
        final history = find.text('history.dart');
        final thought = find.byType(ChatThoughtViewport);
        final thoughtState = thinking ? tester.state(thought) : null;
        double offset() =>
            tester.getTopLeft(preview).dy - tester.getTopLeft(header).dy;
        final collapsed = offset();
        expect(history, findsNothing);

        await tester.tap(header);
        await tester.pump();
        expect(offset(), closeTo(collapsed, 0.1));
        await tester.pump(const Duration(milliseconds: 70));
        final opening = offset();
        expect(opening, greaterThan(collapsed));
        final update = thinking ? 'first\n\nsecond\n\nupdated' : 'updated';
        await pumpConversation(tester, turns(update));
        expect(offset(), closeTo(opening, 0.1));
        await tester.pumpAndSettle();
        final expanded = offset();
        expect(expanded, greaterThan(opening));
        expect(history, findsOneWidget);
        if (thinking) expect(tester.state(thought), same(thoughtState));

        await tester.tap(header);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(history, findsOneWidget);
        expect(offset(), greaterThan(collapsed));
        expect(offset(), lessThan(expanded));
        await tester.pump(const Duration(milliseconds: 90));
        final closing = tester.getSize(drawerOf(preview)).height;
        await tester.pumpAndSettle();
        // The viewport must close onto the latest, possibly taller preview.
        expect(
          closing,
          greaterThanOrEqualTo(tester.getSize(drawerOf(preview)).height - 0.1),
        );
        expect(offset(), closeTo(collapsed, 0.1));
        expect(history, findsNothing);
        expect(preview, findsOneWidget);
        if (thinking) {
          expect(tester.state(thought), same(thoughtState));
          expect(find.text('updated', findRichText: true), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'long live group animates its viewport and can reverse mid-open',
    (tester) async {
      await pumpConversation(tester, [
        ShellChatTurn(
          completed: false,
          blocks: [
            ShellChatToolGroup([
              for (var i = 0; i < 40; i++) ShellChatRead('lib/step$i.dart'),
              const ShellChatRun(command: 'flutter test', running: true),
            ]),
          ],
        ),
      ]);
      await tester.pumpAndSettle();
      final header = find.textContaining('读取 40 个文件');
      final box = find.byKey(const ValueKey('tool-group-scroll-box'));
      double height() => tester.getSize(box).height;
      await tester.tap(header);
      await tester.pump();
      final initial = height();
      await tester.pump(const Duration(milliseconds: 60));
      final opening = height();
      expect(opening, greaterThan(initial));
      await tester.tap(header);
      await tester.pump();
      expect(height(), closeTo(opening, 0.1));
      await tester.pump(const Duration(milliseconds: 40));
      expect(height(), lessThan(opening));
      await tester.pumpAndSettle();
      expect(box, findsNothing);
      expect(find.text('flutter test'), findsOneWidget);

      await tester.tap(header);
      await tester.pumpAndSettle();
      expect(height(), greaterThan(opening));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('reduced motion toggles history between live rows immediately', (
    tester,
  ) async {
    await pumpConversation(tester, const [
      ShellChatTurn(
        completed: false,
        blocks: [
          ShellChatToolGroup([
            ShellChatRun(command: 'flutter test', running: true),
            ShellChatRead('lib/history.dart'),
            ShellChatThink(body: 'live', running: true),
          ]),
        ],
      ),
    ], disableAnimations: true);
    await tester.pumpAndSettle();
    final header = find.textContaining('读取 1 个文件');
    final history = find.text('history.dart');
    final first = find.text('flutter test');
    final last = find.text('思考');
    double top(Finder row) => tester.getTopLeft(row).dy;
    final gap = top(last) - top(first);
    await tester.tap(header);
    await tester.pump();
    expect(top(history) - top(first), closeTo(gap, 0.1));
    expect(top(last) - top(history), closeTo(gap, 0.1));
    await tester.tap(header);
    await tester.pump();
    expect(history, findsNothing);
    expect(top(last) - top(first), closeTo(gap, 0.1));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'generic tool and activity details retain their closing content',
    (tester) async {
      await pumpConversation(tester, const [
        ShellChatTurn(
          completed: false,
          blocks: [
            ShellChatToolGroup([
              ShellChatGenericTool(
                title: '调用工具',
                status: 'completed',
                body: 'generic drawer payload',
              ),
            ]),
          ],
        ),
        ShellChatTurn(
          completed: false,
          blocks: [
            ShellChatToolGroup([
              ShellChatActivity(
                title: '模型分配了子会话',
                category: '分配子会话',
                detail: 'activity drawer payload',
              ),
            ]),
          ],
        ),
      ]);
      await tester.pumpAndSettle();

      final genericContent = find.text('generic drawer payload');
      final genericOpened = await openAndMeasure(
        tester,
        find.text('调用工具'),
        genericContent,
      );
      await closeAndMeasure(
        tester,
        find.text('调用工具'),
        genericContent,
        genericOpened,
      );

      final activityContent = find.text('activity drawer payload');
      final activityOpened = await openAndMeasure(
        tester,
        find.text('模型分配了子会话'),
        activityContent,
      );
      await closeAndMeasure(
        tester,
        find.text('模型分配了子会话'),
        activityContent,
        activityOpened,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'work process animates without losing its timeline while closing',
    (tester) async {
      await pumpConversation(tester, const [
        ShellChatTurn(
          blocks: [
            ShellChatToolGroup([ShellChatRead('lib/work_drawer.dart')]),
            ShellChatParagraph('work drawer timeline'),
            ShellChatParagraph('final answer'),
          ],
        ),
      ]);
      await tester.pumpAndSettle();

      final content = find.text('work drawer timeline', findRichText: true);
      expect(content, findsNothing);
      final opened = await openAndMeasure(tester, find.text('工作过程'), content);
      await closeAndMeasure(tester, find.text('工作过程'), content, opened);
      expect(find.text('final answer', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('reduced motion skips the drawer animation in both directions', (
    tester,
  ) async {
    await pumpConversation(tester, const [
      ShellChatTurn(
        completed: false,
        blocks: [
          ShellChatToolGroup([ShellChatThink(body: 'reduced motion thought')]),
        ],
      ),
    ], disableAnimations: true);
    await tester.pumpAndSettle();

    final content = find.byType(ChatThoughtViewport);
    await tester.tap(find.text('思考'));
    await tester.pump();
    expect(content, findsOneWidget);
    expect(tester.getSize(drawerOf(content)).height, greaterThan(0));

    await tester.tap(find.text('思考'));
    await tester.pump();
    expect(content, findsNothing);
    expect(tester.takeException(), isNull);
  });
}
