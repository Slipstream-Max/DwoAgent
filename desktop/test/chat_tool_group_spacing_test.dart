import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart' show harness;

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets('tool rows keep the same rhythm as the group-to-answer gap', (
    tester,
  ) async {
    final previous = DwoL10n.active;
    DwoL10n.active = DwoLanguage.zh;
    addTearDown(() => DwoL10n.active = previous);

    final conversation = [
      ShellChatTurn(
        completed: true,
        blocks: const [
          ShellChatToolGroup([
            ShellChatRead('a.dart'),
            ShellChatRead('b.dart'),
            ShellChatRead('c.dart'),
          ]),
          ShellChatParagraph('正文'),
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

    await tester.tap(find.text('工作过程'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('读取 3 个文件'));
    await tester.pumpAndSettle();

    final summary = tester.getRect(find.text('读取 3 个文件'));
    final rows = [
      for (var index = 0; index < 3; index++)
        tester.getRect(find.text('读取').at(index)),
    ];
    final answer = tester.getRect(find.text('正文'));

    // 摘要 → 第一条、条与条之间、最后一条 → 正文，全部用同一个节拍。
    expect(
      rows.first.top - summary.bottom,
      closeTo(DwoMetrics.shellChatGroupGap, 0.01),
    );
    expect(
      rows[1].top - rows[0].bottom,
      closeTo(DwoMetrics.shellChatGroupGap, 0.01),
    );
    expect(
      rows[2].top - rows[1].bottom,
      closeTo(DwoMetrics.shellChatGroupGap, 0.01),
    );
    expect(
      answer.top - rows.last.bottom,
      closeTo(DwoMetrics.shellChatGroupGap, 0.01),
    );
    expect(DwoMetrics.shellChatGroupGap, DwoMetrics.shellChatAssistantGap);
  });
}
