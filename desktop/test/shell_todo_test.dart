import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'package:dwo_desktop/design/components/dwo_step_spinner.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/state/chat_state.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/shell_composer.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';
import 'package:dwo_desktop/features/shell/widget/shell_todo.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';
import 'support/shell_fixtures.dart';

/// Desktop activity and plan progress share the row above the composer.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  Future<void> pumpShell(
    WidgetTester tester, {
    List<Override> overrides = const [],
  }) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [...guiFixtureOverrides, ...overrides],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const ShellPage(),
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 侧栏点那条有 mock 对话的会话 —— 对话页才出这块。
    await tester.tap(
      find.descendant(
        of: find.byType(ShellSidebar),
        matching: find.text('Implement desktop shell'),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// 跟 [pumpShell] 同一套页面，但 **不** 用 fixture 版 `shellTodoProvider`：
  /// 这条走真实的控制器（会跟着会话切换重建），用来验证关闭状态不被重置。
  Future<void> pumpShellRealTodo(
    WidgetTester tester, {
    List<Override> overrides = const [],
  }) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...shellFixtures(),
          ...guiModelFixtures(),
          chatConversationProvider.overrideWith(
            () => ChatConversation(initial: shellChatConversation),
          ),
          ...overrides,
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const ShellPage(),
          builder: (context, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(ShellSidebar),
        matching: find.text('Implement desktop shell'),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder inTodo(Finder matching) =>
      find.descendant(of: find.byType(ShellTodoStrips), matching: matching);

  Future<void> withPlan(WidgetTester tester) => pumpShell(
    tester,
    overrides: [
      acpSessionProvider('s-implement').overrideWithValue(
        const AcpSessionView(
          sessionId: 's-implement',
          plan: {
            'entries': [
              {'content': '已完成的目标', 'status': 'completed'},
              {'content': '当前步骤', 'status': 'in_progress'},
              {'content': '最后一步', 'status': 'pending'},
            ],
          },
        ),
      ),
      chatForSessionProvider('s-implement')
          .overrideWithValue(shellChatConversation),
    ],
  );

  testWidgets('活动详情和待办分别靠输入框左右两侧，聊天延伸到其后', (tester) async {
    await withPlan(tester);
    final composer = tester.getRect(find.byType(ShellComposer));
    final activity = tester.getRect(find.text('活动详情'));
    final tasks = tester.getRect(find.text('待办'));
    expect(composer.height, closeTo(46, .1));
    expect(activity.left, lessThan(composer.left + 50));
    expect(tasks.left, greaterThan(composer.center.dx));
    expect(activity.center.dy, closeTo(tasks.center.dy, 2));
    expect(activity.bottom, lessThan(composer.top));
    expect(
      tester.getRect(find.byType(ChatBody)).bottom,
      greaterThan(tasks.top),
    );
    expect(find.text('1/3'), findsOneWidget);
    expect(find.text('当前步骤'), findsNothing);
  });

  testWidgets('待办弹层显示正在推进的步骤，已完成项无删除线', (tester) async {
    await withPlan(tester);
    await tester.tap(find.text('待办'));
    await tester.pump();
    expect(find.text('当前步骤'), findsOneWidget);
    expect(find.text('最后一步'), findsOneWidget);
    expect(find.byIcon(FLucideIcons.circleCheck), findsWidgets);
    expect(find.byType(DwoStepSpinner), findsWidgets);
    expect(
      tester.widget<Text>(find.text('已完成的目标')).style!.decoration,
      TextDecoration.none,
    );
  });

  testWidgets('点击待办再次收起，不占用对话高度', (tester) async {
    await withPlan(tester);
    final rect = tester.getRect(find.byType(ShellComposer));
    await tester.tap(find.text('待办'));
    await tester.pump();
    expect(find.text('当前步骤'), findsOneWidget);
    await tester.tap(find.text('待办'));
    await tester.pump();
    expect(find.text('当前步骤'), findsNothing);
    expect(tester.getRect(find.byType(ShellComposer)), rect);
  });

  testWidgets('没有计划时只展示活动详情和输入条', (tester) async {
    await pumpShell(tester);
    expect(find.text('活动详情'), findsOneWidget);
    expect(find.text('待办'), findsNothing);
    expect(find.text('Dwo Anything'), findsOneWidget);
    expect(find.text('缓存什么时候失效？'), findsOneWidget);
  });

  testWidgets('状态通知单独关闭，保留活动入口', (tester) async {
    const statusEvent = AcpSystemEvent(
      id: 'status-1',
      category: 'status',
      level: 'info',
      data: {},
    );
    await pumpShell(
      tester,
      overrides: [
        acpSessionProvider('s-implement').overrideWithValue(
          const AcpSessionView(
            sessionId: 'session-123',
            state: 'running',
            info: {'cwd': r'\\?\C:\work\demo'},
            usage: {'used': 51041, 'size': 371000},
            timeline: [AcpTimelineEntry('system', 'status-1', 'status-1')],
            systemEvents: {'status-1': statusEvent},
          ),
        ),
      ],
    );

    expect(inTodo(find.text('状态')), findsOneWidget);
    expect(inTodo(find.text('会话 ID')), findsOneWidget);
    expect(inTodo(find.text('session-123')), findsOneWidget);
    expect(inTodo(find.text('工作区')), findsOneWidget);
    expect(inTodo(find.text(r'C:\work\demo')), findsOneWidget);
    expect(inTodo(find.text('当前状态')), findsOneWidget);
    expect(inTodo(find.text('运行中')), findsOneWidget);
    expect(inTodo(find.byIcon(FLucideIcons.arrowUpRight)), findsOneWidget);
    expect(inTodo(find.text('背景信息')), findsNothing);
    expect(inTodo(find.text('额度')), findsNothing);

    expect(
      tester.getTopLeft(inTodo(find.text('状态'))).dy,
      lessThan(tester.getTopLeft(find.text('活动详情')).dy),
    );
    final status = find.byKey(const ValueKey('status-block'));
    await tester.tap(
      find.descendant(of: status, matching: find.byIcon(FLucideIcons.x)),
    );
    await tester.pumpAndSettle();

    expect(find.text('状态'), findsNothing);
    expect(find.text('活动详情'), findsOneWidget);
  });

  testWidgets('状态卡从 status 快照读取工作区，并显示已停止', (tester) async {
    await pumpShell(
      tester,
      overrides: [
        acpSessionProvider('s-implement')
            .overrideWithValue(const AcpSessionView(sessionId: 'session-live')),
        activeSessionStatusProvider.overrideWithValue(
          const AcpSystemEvent(
            id: 'status-2',
            category: 'status',
            level: 'info',
            data: {
              'record': {
                'info': {
                  'id': 'session-from-status',
                  'cwd': r'\\?\C:\status\workspace',
                },
              },
              'phase': 'idle',
            },
          ),
        ),
      ],
    );

    expect(inTodo(find.text('工作区')), findsOneWidget);
    expect(inTodo(find.text(r'C:\status\workspace')), findsOneWidget);
    expect(inTodo(find.text('当前状态')), findsOneWidget);
    expect(inTodo(find.text('已停止')), findsOneWidget);
  });

  testWidgets('会话 ID 行尾的复制按钮：拷到剪贴板，图标短暂变对勾', (tester) async {
    String? clipboard;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await pumpShell(
      tester,
      overrides: [
        acpSessionProvider('s-implement')
            .overrideWithValue(const AcpSessionView(sessionId: 'session-123')),
        activeSessionStatusProvider.overrideWithValue(
          const AcpSystemEvent(
            id: 'status-copy',
            category: 'status',
            level: 'info',
            data: {},
          ),
        ),
      ],
    );

    expect(inTodo(find.text('会话 ID')), findsOneWidget);
    expect(inTodo(find.byTooltip('复制会话 ID')), findsOneWidget);
    expect(inTodo(find.byIcon(FLucideIcons.copy)), findsOneWidget);

    await tester.tap(find.byTooltip('复制会话 ID'));
    await tester.pump();

    expect(clipboard, 'session-123');
    expect(inTodo(find.byIcon(FLucideIcons.check)), findsOneWidget);
    expect(inTodo(find.byTooltip('已复制')), findsOneWidget);

    // 1.5 秒后自己变回复制图标。
    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pump();
    expect(inTodo(find.byIcon(FLucideIcons.copy)), findsOneWidget);
  });

  testWidgets('关掉的 status 卡片切到别的会话再回来不会复活', (tester) async {
    await pumpShellRealTodo(
      tester,
      overrides: [
        for (final id in ['s-implement', 's-verify'])
          acpSessionProvider(id)
              .overrideWithValue(AcpSessionView(sessionId: id)),
        activeSessionStatusProvider.overrideWithValue(
          const AcpSystemEvent(
            id: 'status-switch',
            category: 'status',
            level: 'info',
            data: {},
          ),
        ),
      ],
    );

    final status = find.byKey(const ValueKey('status-block'));
    expect(status, findsOneWidget);
    await tester.tap(
      find.descendant(of: status, matching: find.byIcon(FLucideIcons.x)),
    );
    await tester.pumpAndSettle();
    expect(status, findsNothing);

    // 切到另一条会话：真实的 Todo 控制器会跟着当前会话重建。
    await tester.tap(
      find.descendant(
        of: find.byType(ShellSidebar),
        matching: find.text('Verify board interactions'),
      ),
    );
    await tester.pumpAndSettle();
    expect(status, findsOneWidget);

    // 再切回来：A 会话那条 status 已经被关过，不该重新冒出来。
    await tester.tap(
      find.descendant(
        of: find.byType(ShellSidebar),
        matching: find.text('Implement desktop shell'),
      ),
    );
    await tester.pumpAndSettle();
    expect(status, findsNothing);
  });
}
