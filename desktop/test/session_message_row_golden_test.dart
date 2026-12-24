@Tags(['golden'])
library;

import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  for (final brightness in Brightness.values) {
    testWidgets('session message rows ${brightness.name}', (tester) async {
      tester.view.physicalSize = const Size(960, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final conversation = [
        ShellChatTurn(
          question: '看一下这两个话题之间的消息。',
          completed: true,
          blocks: const [
            ShellChatSessionMessage(
              direction: ShellSessionMessageDirection.sent,
              sessionId: 'sess-a',
              title: '并发写入排查',
              text: '帮我看一下 12 月 3 日那条锁竞争的日志，重点是 WAL 重放阶段。',
              settings: {'model': 'gpt-6.2-sol', 'reasoning': 'high'},
            ),
            ShellChatSessionMessage(
              direction: ShellSessionMessageDirection.received,
              sessionId: 'sess-b',
              title: '音频抖动排查',
              text: '结论：buffer underrun，和采样率切换有关。',
              settings: {'model': 'deepseek-v4.1-flash', 'reasoning': 'medium'},
            ),
            ShellChatParagraph('两边结论已对齐，这里只是展示新的消息行。'),
          ],
        ),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: guiFixtureOverrides,
          child: RepaintBoundary(
            key: const ValueKey('session-message-preview'),
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: dwoMaterialTheme(brightness),
              builder: (context, child) => Material(child: child),
              home: Builder(
                builder: (context) => ColoredBox(
                  color: context.dwo.surface,
                  child: ChatBody(conversation: conversation),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      // 展开「发出」那一行，顺便看看 prompt 和模型设置的样子。
      await tester.tap(find.text('Agent 向 '));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byKey(const ValueKey('session-message-preview')),
        matchesGoldenFile('goldens/session_message_row_${brightness.name}.png'),
      );
    });
  }
}
