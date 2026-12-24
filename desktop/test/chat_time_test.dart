import 'package:dwo_desktop/design/components/dwo_action.dart';
import 'package:dwo_desktop/features/shell/data/chat_presenter.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/chat_copy_button.dart';
import 'package:dwo_desktop/features/shell/widget/chat_tooltip.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:flutter/gestures.dart';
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

  Finder copy(String text) =>
      find.byWidgetPredicate((w) => w is ChatCopyButton && w.text == text);

  testWidgets('耗时标题右侧箭头可展开收起，文字和工具组左对齐，追问保留自己的时间', (tester) async {
    final now = DateTime.now();
    final start = DateTime(
      now.year,
      now.month,
      now.day,
      11,
      20,
    ).millisecondsSinceEpoch;
    final turn = ShellChatTurn(
      id: 't',
      question: '请检查',
      startedAtMs: start,
      completedAtMs: start + 363000,
      blocks: [
        const ShellChatToolGroup([ShellChatRead('a'), ShellChatRead('b')]),
        ShellChatUserMessage(
          id: 'u2',
          text: '继续',
          recordedAtMs: start + 120000,
        ),
        const ShellChatParagraph('已完成'),
      ],
    );
    await tester.pumpWidget(harness(ChatBody(conversation: [turn])));
    await tester.pumpAndSettle();
    final label = find.text('工作了 6 分 3 秒');
    expect(label, findsOneWidget);
    final header = find
        .ancestor(of: label, matching: find.byType(DwoAction))
        .first;
    final arrow = find.descendant(
      of: header,
      matching: find.byIcon(FLucideIcons.chevronRight),
    );
    double turns() => tester
        .widget<AnimatedRotation>(
          find
              .ancestor(of: arrow, matching: find.byType(AnimatedRotation))
              .first,
        )
        .turns;
    expect(
      find.descendant(of: header, matching: find.byType(Icon)),
      findsOneWidget,
    );
    expect(
      tester.getRect(arrow).left,
      greaterThan(tester.getRect(label).right),
    );
    expect(turns(), 0);
    expect(
      tester.getRect(find.text('11:20')).right,
      lessThan(tester.getRect(copy('请检查')).left),
    );
    expect(
      tester.getRect(find.text('11:26')).left,
      greaterThan(tester.getRect(copy('已完成')).right),
    );
    expect(find.text('11:22'), findsOneWidget);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('请检查')));
    await tester.pumpAndSettle();
    expect(find.text('11:20').hitTestable(), findsOneWidget);
    await mouse.moveTo(tester.getCenter(copy('已完成')));
    await tester.pumpAndSettle();
    expect(find.text('11:26').hitTestable(), findsOneWidget);
    await tester.tap(arrow);
    await tester.pumpAndSettle();
    expect(turns(), 0.25);
    final group = find.textContaining('读取 2 个文件');
    expect(tester.getTopLeft(label).dx, tester.getTopLeft(group).dx);
    expect(find.text('11:22'), findsOneWidget);
    await tester.tap(label);
    await tester.pumpAndSettle();
    expect(group, findsNothing);
    expect(turns(), 0);
    expect(find.text('11:22'), findsOneWidget);
  });

  testWidgets('历史骨架从各条事件取本地时间，跨年保留日期，不把收尾时间当作回复时间', (tester) async {
    final previousYear = DateTime.now().year - 1;
    final start = DateTime(previousYear, 12, 10, 17, 16).millisecondsSinceEpoch;
    Map<String, Object?> event(
      int seconds,
      String kind, [
      Map<String, Object?> fields = const {},
    ]) => {
      'recorded_at_ms': start + seconds * 1000,
      'payload': {'kind': kind, 'turn_id': 't', ...fields},
    };
    final turn = presentTranscriptTurn(
      turnId: 't',
      detailLoaded: false,
      events: [
        event(0, 'user_prompt_submitted', {
          'message_id': 'q',
          'content': [
            {'type': 'text', 'text': '历史提问'},
          ],
        }),
        event(125, 'assistant_completed', {
          'message_id': 'a',
          'thought_message_id': 'r',
          'reasoning': '处理',
          'content': '历史回复',
          'tool_calls': <Object>[],
        }),
        event(180, 'turn_completed'),
      ],
    )!;
    await tester.pumpWidget(harness(ChatBody(conversation: [turn])));
    await tester.pumpAndSettle();
    expect(find.text('$previousYear-12-10 17:16'), findsOneWidget);
    expect(find.text('$previousYear-12-10 17:18'), findsOneWidget);
    expect(find.text('工作了 3 分钟'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) => w is ChatTooltip && w.message == '$previousYear-12-10 17:18:05',
      ),
      findsOneWidget,
    );
  });

  testWidgets('英文界面在近一周的提问前显示星期，今天的回复只显示时分', (tester) async {
    final today = DateTime.now();
    final recent = DateTime(today.year, today.month, today.day - 1, 17, 16);
    final weekday = const [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday',
    ][recent.weekday - 1];
    final turn = ShellChatTurn(
      question: 'Question',
      startedAtMs: recent.millisecondsSinceEpoch,
      completedAtMs: DateTime(
        today.year,
        today.month,
        today.day,
        11,
        26,
      ).millisecondsSinceEpoch,
      blocks: const [ShellChatParagraph('Reply')],
    );
    await tester.pumpWidget(
      harness(
        Builder(
          builder: (context) => Localizations.override(
            context: context,
            locale: const Locale('en'),
            delegates: const [DwoL10n.delegate],
            child: ChatBody(conversation: [turn]),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('$weekday 5:16 PM'), findsOneWidget);
    expect(find.text('11:26 AM'), findsOneWidget);
    expect(find.textContaining('Worked for'), findsNothing);
  });

  testWidgets('进行中的提问和追问单独显示时间，等结束再显示耗时和回复时间', (tester) async {
    final now = DateTime.now();
    final start = DateTime(
      now.year,
      now.month,
      now.day,
      8,
      25,
    ).millisecondsSinceEpoch;
    Widget body(bool done) => harness(
      ChatBody(
        conversation: [
          ShellChatTurn(
            id: 'stream',
            question: '先查原因',
            startedAtMs: start,
            completed: done,
            completedAtMs: done ? start + 128000 : null,
            blocks: [
              const ShellChatToolGroup([ShellChatRead('a')]),
              ShellChatUserMessage(
                id: 'next',
                text: '再修复',
                recordedAtMs: start + 60000,
              ),
              const ShellChatParagraph('处理结果'),
            ],
          ),
        ],
      ),
    );
    await tester.pumpWidget(body(false));
    await tester.pumpAndSettle();
    expect(find.text('08:25'), findsOneWidget);
    expect(find.text('08:26'), findsOneWidget);
    expect(find.text('08:27'), findsNothing);
    expect(find.textContaining('工作了'), findsNothing);
    await tester.pumpWidget(body(true));
    await tester.pumpAndSettle();
    expect(find.text('08:26'), findsOneWidget);
    expect(find.text('08:27'), findsOneWidget);
    expect(find.text('工作了 2 分 8 秒'), findsOneWidget);
  });

  testWidgets('旧记录缺失时间时保留文字入口，不显示伪造的时钟', (tester) async {
    await tester.pumpWidget(
      harness(
        const ChatBody(
          conversation: [
            ShellChatTurn(
              question: '旧提问',
              blocks: [
                ShellChatToolGroup([ShellChatRead('x')]),
                ShellChatParagraph('旧回答'),
              ],
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('工作过程'), findsOneWidget);
    expect(find.textContaining(RegExp(r'\d{1,2}:\d\d')), findsNothing);
  });
}
