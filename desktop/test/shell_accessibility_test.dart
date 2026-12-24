import 'dart:ui' show SemanticsAction, Tristate;

import 'package:dwo_desktop/design/components/dwo_action.dart';
import 'package:dwo_desktop/design/components/dwo_button.dart';
import 'package:dwo_desktop/design/components/dwo_toast.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/shell_composer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart';

Future<void> pumpShell(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = DwoMetrics.shellSize;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(harness(const ShellPage()));
  await tester.pumpAndSettle();
}

Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('会话取得键盘焦点后保留状态并显示菜单，Shift+Tab 能返回会话', (tester) async {
    await pumpShell(tester);
    final session = find.semantics.byLabel('Prototype design review\n未读 已完成');
    bool focused() =>
        session
            .evaluate()
            .single
            .getSemanticsData()
            .flagsCollection
            .isFocused ==
        Tristate.isTrue;
    for (var i = 0; i < 40 && !focused(); i++) {
      await press(tester, LogicalKeyboardKey.tab);
    }
    expect(focused(), isTrue);
    await press(tester, LogicalKeyboardKey.tab);
    expect(
      find.semantics
          .byLabel('更多操作')
          .evaluate()
          .single
          .getSemanticsData()
          .flagsCollection
          .isFocused,
      Tristate.isTrue,
    );
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await press(tester, LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(focused(), isTrue);
  });

  testWidgets('Tab 跳过禁用按钮，Enter、空格和读屏各触发一次', (tester) async {
    var count = 0;
    await tester.pumpWidget(
      harness(
        Center(
          child: Row(
            children: [
              const DwoAction(onPressed: null, child: Text('禁用')),
              DwoAction(
                label: '执行',
                onPressed: () => count++,
                child: const Icon(Icons.play_arrow),
              ),
              DwoButton(label: '下一步', onPressed: () {}),
            ],
          ),
        ),
      ),
    );
    final disabled = find.semantics
        .byLabel('禁用')
        .evaluate()
        .single
        .getSemanticsData();
    expect(disabled.flagsCollection.isEnabled, Tristate.isFalse);
    expect(disabled.hasAction(SemanticsAction.tap), isFalse);

    await press(tester, LogicalKeyboardKey.tab);
    final run = find.semantics.byLabel('执行');
    final data = run.evaluate().single.getSemanticsData();
    expect(data.flagsCollection.isButton, isTrue);
    expect(data.flagsCollection.isFocused, Tristate.isTrue);
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    await press(tester, LogicalKeyboardKey.enter);
    expect(count, 1);
    await press(tester, LogicalKeyboardKey.space);
    expect(count, 2);
    tester.semantics.tap(run);
    await tester.pump();
    expect(count, 3);
    await press(tester, LogicalKeyboardKey.tab);
    expect(
      find.semantics
          .byLabel('下一步')
          .evaluate()
          .single
          .getSemanticsData()
          .flagsCollection
          .isFocused,
      Tristate.isTrue,
    );
  });

  testWidgets('收件箱读出实际未读数，项目可通过读屏收起展开，会话保留选中状态', (tester) async {
    await pumpShell(tester);
    expect(find.semantics.byLabel(RegExp('^收件箱')), findsOne);
    expect(find.semantics.byLabel('收件箱\n未读 1'), findsOne);
    expect(find.semantics.byLabel('Implement desktop shell\n运行中'), findsOne);
    expect(find.semantics.byLabel('Prototype design review\n未读 已完成'), findsOne);
    final projects = find.semantics.byLabel('项目');
    expect(
      projects.evaluate().single.getSemanticsData().flagsCollection.isExpanded,
      Tristate.isTrue,
    );
    tester.semantics.tap(projects);
    await tester.pumpAndSettle();
    expect(
      projects.evaluate().single.getSemanticsData().flagsCollection.isExpanded,
      Tristate.isFalse,
    );
    expect(find.semantics.byLabel('Verify board interactions'), findsNothing);
    tester.semantics.tap(projects);
    await tester.pumpAndSettle();
    final row = find.semantics.byLabel('Verify board interactions');
    expect(
      row.evaluate().single.getSemanticsData().flagsCollection.isSelected,
      Tristate.isFalse,
    );
    tester.semantics.tap(row);
    await tester.pumpAndSettle();
    expect(
      find.semantics
          .byLabel('Verify board interactions')
          .evaluate()
          .where(
            (node) =>
                node.getSemanticsData().flagsCollection.isSelected ==
                Tristate.isTrue,
          ),
      isNotEmpty,
    );
  });

  testWidgets('输入框有固定名称和独立的编辑值，Tab 进入听写并跳过禁用的发送', (tester) async {
    await pumpShell(tester);
    final send = find.semantics
        .byLabel('发送')
        .evaluate()
        .single
        .getSemanticsData();
    expect(send.flagsCollection.isButton, isTrue);
    expect(send.flagsCollection.isEnabled, Tristate.isFalse);
    expect(send.hasAction(SemanticsAction.tap), isFalse);
    final field = find.descendant(
      of: find.byType(ShellComposer),
      matching: find.byType(TextField),
    );
    await tester.enterText(field, '无障碍输入');
    await tester.pumpAndSettle();
    final editor = find.semantics
        .byLabel('消息输入框')
        .evaluate()
        .single
        .getSemanticsData();
    expect(editor.flagsCollection.isTextField, isTrue);
    expect(editor.value, '无障碍输入');
    expect(editor.hasAction(SemanticsAction.setText), isTrue);
    await tester.enterText(field, '');
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.tab);
    expect(
      find.semantics
          .byLabel('开始听写')
          .evaluate()
          .single
          .getSemanticsData()
          .flagsCollection
          .isFocused,
      Tristate.isTrue,
    );
    await press(tester, LogicalKeyboardKey.tab);
    expect(
      find.semantics
          .byLabel('发送')
          .evaluate()
          .single
          .getSemanticsData()
          .flagsCollection
          .isFocused,
      isNot(Tristate.isTrue),
    );
  });

  testWidgets('项目菜单能用键盘进入，Esc 关闭', (tester) async {
    await pumpShell(tester);
    tester.semantics.tap(find.semantics.byLabel('dwoagent 更多操作'));
    await tester.pumpAndSettle();
    expect(find.semantics.byLabel('搜索'), findsNothing);
    await press(tester, LogicalKeyboardKey.tab);
    final edit = find.semantics
        .byLabel('编辑')
        .evaluate()
        .single
        .getSemanticsData();
    expect(edit.flagsCollection.isButton, isTrue);
    expect(edit.flagsCollection.isFocused, Tristate.isTrue);
    await press(tester, LogicalKeyboardKey.escape);
    expect(find.semantics.byLabel('编辑'), findsNothing);
  });

  testWidgets('搜索时只读出浮层，清空和退出都能用读屏操作', (tester) async {
    await pumpShell(tester);
    tester.semantics.tap(find.semantics.byLabel('搜索'));
    await tester.pumpAndSettle();
    expect(find.semantics.byLabel('收起侧栏'), findsNothing);
    final search = find.descendant(
      of: find.byKey(const ValueKey('spotlight:panel')),
      matching: find.byType(TextField),
    );
    await tester.enterText(search, 'Verify');
    await tester.pumpAndSettle();
    final data = find.semantics
        .byLabel('搜索会话、项目和分区')
        .evaluate()
        .single
        .getSemanticsData();
    expect(data.flagsCollection.isTextField, isTrue);
    expect(data.value, 'Verify');
    tester.semantics.tap(find.semantics.byLabel('清空搜索'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller!.text, isEmpty);
    tester.semantics.performAction(
      find.semantics.byPredicate(
        (node) => node.getSemanticsData().hasAction(SemanticsAction.dismiss),
      ),
      SemanticsAction.dismiss,
    );
    await tester.pumpAndSettle();
    expect(find.semantics.byLabel('收起侧栏'), findsOne);
  });

  testWidgets('消息按发言人分组，正文只出现一次，辅助导航可以直接复制', (tester) async {
    await tester.pumpWidget(
      harness(
        const MediaQuery(
          data: MediaQueryData(accessibleNavigation: true),
          child: ChatBody(
            conversation: [
              ShellChatTurn(
                question: '测试问题',
                blocks: [ShellChatParagraph('测试回答')],
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final label in ['用户消息', '助手回复', '测试问题', '测试回答']) {
      expect(find.semantics.byLabel(label), findsOne);
    }
    final copy = find.semantics
        .byLabel('复制消息')
        .evaluate()
        .single
        .getSemanticsData();
    expect(copy.flagsCollection.isButton, isTrue);
    expect(copy.hasAction(SemanticsAction.tap), isTrue);
    expect(
      find.semantics
          .byLabel('测试回答')
          .evaluate()
          .single
          .getSemanticsData()
          .flagsCollection
          .isLiveRegion,
      isFalse,
    );
  });

  testWidgets('短暂提示对读屏声明为实时区域', (tester) async {
    await tester.pumpWidget(
      harness(const Center(child: DwoToast(message: '连接成功'))),
    );
    final toast = find.semantics
        .byLabel('连接成功')
        .evaluate()
        .single
        .getSemanticsData();
    expect(toast.flagsCollection.isLiveRegion, isTrue);
  });
}
