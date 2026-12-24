import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/chat_thought_viewport.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart' show harness;

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets('subagent and a2a session messages stay inside the tool group', (
    tester,
  ) async {
    final previous = DwoL10n.active;
    DwoL10n.active = DwoLanguage.zh;
    addTearDown(() => DwoL10n.active = previous);

    final conversation = [
      ShellChatTurn(
        completed: true,
        blocks: [
          ShellChatToolGroup([
            ShellChatSessionMessageTool(
              const ShellChatSessionMessage(
                direction: ShellSessionMessageDirection.sent,
                kind: ShellSessionMessageKind.spawn,
                sessionId: 'sess-child',
                title: 'C盘只读清理盘点',
                text: 'inspect disk usage',
              ),
            ),
            ShellChatSessionMessageTool(
              const ShellChatSessionMessage(
                direction: ShellSessionMessageDirection.sent,
                sessionId: 'sess-peer',
                title: '并发写入排查',
                text: 'check the lock trace',
              ),
            ),
          ]),
        ],
      ),
    ];

    await tester.pumpWidget(
      harness(
        MediaQuery(
          data: const MediaQueryData(),
          child: ChatBody(conversation: conversation),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('分配子会话 1 次，会话消息 1 条'), findsOneWidget);
    expect(find.textContaining('Agent 分配子会话'), findsNothing);
    expect(find.textContaining('Agent 向 '), findsNothing);

    await tester.tap(find.text('分配子会话 1 次，会话消息 1 条'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Agent 分配子会话'), findsOneWidget);
    expect(find.textContaining('Agent 向 '), findsOneWidget);
    final verb = tester.widget<Text>(find.textContaining('Agent 分配子会话'));
    final child = tester.widget<Text>(find.text('C盘只读清理盘点'));
    expect(child.style?.color, verb.style?.color);
    expect(child.style?.decoration, TextDecoration.underline);
    expect(find.byIcon(FLucideIcons.bot), findsOneWidget);
    expect(find.byIcon(FLucideIcons.userRoundPlus), findsNothing);
    expect(find.byIcon(FLucideIcons.send), findsOneWidget);

    await tester.tap(find.textContaining('Agent 分配子会话'));
    await tester.pumpAndSettle();
    expect(find.byType(ChatThoughtViewport), findsOneWidget);
    expect(find.text('inspect disk usage'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'completed subagent count folds while completion and answer rows expand',
    (tester) async {
      final previous = DwoL10n.active;
      DwoL10n.active = DwoLanguage.zh;
      addTearDown(() => DwoL10n.active = previous);

      final conversation = [
        ShellChatTurn(
          completed: true,
          blocks: [
            ShellChatToolGroup([
              const ShellChatSessionMessageTool(
                ShellChatSessionMessage(
                  direction: ShellSessionMessageDirection.sent,
                  kind: ShellSessionMessageKind.spawn,
                  sessionId: 'sess-ping',
                  title: 'Ping Agent',
                  text: 'Reply with pong only.',
                  isSubagent: true,
                ),
              ),
              const ShellChatSessionMessageTool(
                ShellChatSessionMessage(
                  direction: ShellSessionMessageDirection.received,
                  kind: ShellSessionMessageKind.completed,
                  sessionId: 'sess-ping',
                  title: 'Ping Agent',
                  text: '',
                  isSubagent: true,
                ),
              ),
              const ShellChatSessionMessageTool(
                ShellChatSessionMessage(
                  direction: ShellSessionMessageDirection.received,
                  sessionId: 'sess-ping',
                  title: 'Ping Agent',
                  text: 'pong',
                  isSubagent: true,
                ),
              ),
            ]),
          ],
        ),
      ];

      await tester.pumpWidget(
        harness(
          MediaQuery(
            data: const MediaQueryData(),
            child: ChatBody(conversation: conversation),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('分配子会话 1 次，子会话完成 1 次，会话消息 1 条'), findsOneWidget);
      expect(find.text('子会话完成 '), findsNothing);
      expect(find.textContaining('Agent 收到'), findsNothing);
      await tester.tap(find.text('分配子会话 1 次，子会话完成 1 次，会话消息 1 条'));
      await tester.pumpAndSettle();
      expect(find.text('子会话完成 '), findsOneWidget);
      expect(find.textContaining('Agent 收到'), findsOneWidget);
      expect(find.text('pong'), findsNothing);
      await tester.tap(find.textContaining('Agent 收到'));
      await tester.pumpAndSettle();
      expect(find.text('pong'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'view-subagent row keeps the clickable underlined session title',
    (tester) async {
      final previous = DwoL10n.active;
      DwoL10n.active = DwoLanguage.zh;
      addTearDown(() => DwoL10n.active = previous);

      final conversation = [
        ShellChatTurn(
          completed: true,
          blocks: [
            ShellChatToolGroup([
              const ShellChatActivity(
                title: '查看子会话',
                category: '子会话',
                target: 'C盘只读清理盘点',
                sessionId: 'sess-child',
              ),
              const ShellChatActivity(title: '列出子会话', category: '子会话'),
            ]),
          ],
        ),
      ];

      await tester.pumpWidget(
        harness(
          MediaQuery(
            data: const MediaQueryData(),
            child: ChatBody(conversation: conversation),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('子会话 2 次'), findsOneWidget);
      await tester.tap(find.text('子会话 2 次'));
      await tester.pumpAndSettle();

      final title = tester.widget<Text>(find.text('C盘只读清理盘点'));
      expect(title.style?.decoration, TextDecoration.underline);
      expect(tester.takeException(), isNull);
    },
  );
}
