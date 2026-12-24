import 'dart:convert';

import 'package:dwo_desktop/app_shell/client_platform.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/notifications/window_focus.dart';
import 'package:dwo_desktop/features/openui/book.dart';
import 'package:dwo_desktop/features/openui/session.dart';
import 'package:dwo_desktop/features/openui/view.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/chat_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart';
import 'support/genui_store.dart';
import 'support/dwo_fonts.dart';

void main() {
  setUpAll(loadDwoFonts);
  Future<ProviderContainer> mountMobile(
    WidgetTester tester,
    OpenUiBook book,
    List<ShellChatTurn> turns,
  ) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final item = shellProjects.first.sections.first.sessions.first;
    final container = ProviderContainer(
      overrides: [
        ...guiFixtures(conversation: turns),
        mobileClientProvider.overrideWithValue(true),
        openUiBookProvider(item.id).overrideWithValue(book),
        chatForSessionProvider(item.id).overrideWithValue(turns),
        acpSessionProvider(item.id)
            .overrideWithValue(AcpSessionView(sessionId: item.id)),
      ],
    );
    addTearDown(container.dispose);
    container.read(shellControllerProvider.notifier).openSession(item);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.light)
              .copyWith(platform: TargetPlatform.android),
          home: Scaffold(
            body: ChatSurface(
              conversation: turns,
              showComposer: false,
              showOverlays: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    return container;
  }

  testWidgets(
    'a phone saves a chat view and opens the current page without changing the answer',
    (tester) async {
      const src = 'root=Col([Title("会话看板"),Text("来自聊天")])\n';
      final server = TestPages([chatView(src)]);
      final book = OpenUiBook(
        storage: InMemoryStorage(),
        key: 'phone',
        send: (_) async => fail('unexpected send'),
        notify: (s) => fail(s),
        sources: {},
      );
      addTearDown(book.dispose);
      await book.connect(server.call, pages: true);
      await mountMobile(tester, book, const [
        ShellChatTurn(
          id: 't',
          question: '看板',
          blocks: [ShellChatParagraph('~~~openui\n$src~~~', id: 'm')],
        ),
      ]);
      await tester.tap(find.byTooltip('放大查看'));
      await tester.pumpAndSettle();
      expect(book.pages, isEmpty);
      await tester.tap(find.byTooltip('保存到生成 UI'));
      await tester.pumpAndSettle();
      final id = book.pages.single.id;
      server.revise(id, src.replaceAll('来自聊天', '来自更新'));
      book.invalidate({'pageId': id, 'revision': 2});
      await tester.pumpAndSettle();
      expect(find.text('来自聊天'), findsOneWidget);
      await tester.tap(find.byTooltip('查看已保存页面'));
      await tester.pumpAndSettle();
      expect(find.text('来自更新'), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.text('来自聊天'), findsOneWidget);
      expect(find.text('来自更新'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'phone opens the real travel form fullscreen, scrolls a wide table and submits',
    (tester) async {
      const turns = [
        ShellChatTurn(
          id: 'mobile',
          question: '去深圳玩',
          blocks: [
            ShellChatParagraph(r'''~~~openui
root = Stack([grid, date, submit], "亲子行程")
$tripDate = ""
grid = Table(["日期","地点","交通","费用","备注"],[["第一天","博物馆","地铁","免费","需预约"]])
date = Input("出行日期", "tripdate", $tripDate, "填日期")
submit = Button("按日期精修行程", @ToAssistant("shenzhen-refine"))
~~~''', id: 'mobile-response'),
          ],
        ),
      ];
      final sends = <String>[];
      final book = OpenUiBook(
        storage: InMemoryStorage(),
        key: 'test',
        send: (t) async {
          sends.add(t);
        },
        notify: (_) {},
        sources: {},
      );
      addTearDown(book.dispose);
      await mountMobile(tester, book, turns);
      await tester.tap(find.byTooltip('放大查看'));
      await tester.pumpAndSettle();
      expect(find.text('亲子行程'), findsOneWidget);
      final table = find.descendant(
        of: find.byType(OpenUiView),
        matching: find.byWidgetPredicate(
          (w) =>
              w is SingleChildScrollView &&
              w.scrollDirection == Axis.horizontal,
        ),
      );
      expect(table, findsOneWidget);
      final before = tester.getTopLeft(find.text('需预约'));
      await tester.drag(table, const Offset(-120, 0));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('需预约')).dx, lessThan(before.dx));
      await tester.enterText(find.byType(TextField), '2027-01-20 至 01-23');
      await tester.pumpAndSettle();
      await tester.tap(find.text('按日期精修行程'));
      await tester.pumpAndSettle();
      expect(
        jsonDecode(sends.single.substring(uiMessagePrefix.length))['values'],
        {'tripdate': '2027-01-20 至 01-23'},
      );
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.text('已发送到会话'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'phone fullscreen opens on demand and stays paused after backgrounding',
    (tester) async {
      var reads = 0;
      final book = OpenUiBook(
        storage: InMemoryStorage(),
        key: 'phone-live',
        send: (_) async {},
        notify: (message) => fail(message),
        readTool: (_, _) async => {'title': '读取${++reads}'},
        sources: {},
      );
      addTearDown(book.dispose);
      final container = await mountMobile(tester, book, const [
        ShellChatTurn(
          id: 'phone-turn',
          question: '查看',
          blocks: [
            ShellChatParagraph(r'''~~~openui
root=Stack([CardHeader("仪表盘"), TextContent(q.title)])
q=Query("session_status",{},{title:"等待"},2)
~~~''', id: 'phone-live'),
          ],
        ),
      ]);
      expect(reads, 0);
      expect(find.byTooltip('开始刷新'), findsOneWidget);
      await tester.tap(find.byTooltip('放大查看'));
      await tester.pumpAndSettle();
      expect(reads, 1);
      container.read(windowFocusProvider.notifier).set(false);
      await tester.pump(const Duration(seconds: 5));
      container.read(windowFocusProvider.notifier).set(true);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      expect(reads, 1);
      expect(find.byTooltip('继续刷新'), findsOneWidget);
      await tester.tap(find.byTooltip('继续刷新'));
      await tester.pumpAndSettle();
      expect(reads, 2);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      expect(reads, 2);
      expect(find.byTooltip('继续刷新'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
