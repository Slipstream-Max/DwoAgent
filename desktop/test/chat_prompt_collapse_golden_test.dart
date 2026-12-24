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
    testWidgets('user prompt collapse states ${brightness.name}', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(960, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      const medium =
          '这个可以从 summary 改成 description 吧？另外我注意到用户的 prompt 一多就会占比较多：发送之后如果很长，能不能默认收起，给一个 Show more / Show less？如果特别长的话，比如整段贴了日志或者一整篇文档，展开后也别无限撑高，在气泡里面滚动就好。';
      final veryLong = List.generate(
        14,
        (i) => '第 $i 行：顺便帮我排查下面这段 WAL 重放阶段的日志，看看锁竞争是不是和 checkpoint 线程有关。',
      ).join('\n');

      final conversation = [
        const ShellChatTurn(
          id: 'short',
          question: '帮我看一下 12 月 3 日那条锁竞争的日志，重点是 WAL 重放阶段。',
          completed: true,
        ),
        const ShellChatTurn(id: 'collapsed', question: medium, completed: true),
        const ShellChatTurn(id: 'expanded', question: medium, completed: true),
        ShellChatTurn(id: 'scroll', question: veryLong, completed: true),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: guiFixtureOverrides,
          child: RepaintBoundary(
            key: const ValueKey('prompt-collapse-preview'),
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
      await tester.pump();

      // Expand the second medium prompt and the very long prompt; leave the
      // first medium prompt collapsed so one frame shows every state.
      final toggles = find.text('展开全文');
      expect(toggles, findsNWidgets(3));
      await tester.tap(toggles.at(1));
      await tester.pump();
      await tester.tap(find.text('展开全文').at(1));
      await tester.pump();

      final scroll = tester
          .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .controller!;
      scroll.jumpTo(scroll.position.maxScrollExtent * 0.34);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);

      await expectLater(
        find.byKey(const ValueKey('prompt-collapse-preview')),
        matchesGoldenFile(
          'goldens/user_prompt_collapse_${brightness.name}.png',
        ),
      );
    });
  }
}
