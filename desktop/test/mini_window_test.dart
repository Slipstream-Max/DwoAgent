import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/popup/model_popup.dart';
import 'package:dwo_desktop/features/shell/popup/shell_popup_trigger.dart';
import 'package:dwo_desktop/features/shell/state/chat_state.dart';
import 'package:dwo_desktop/features/shell/state/mini_window.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/shell_composer.dart';
import 'package:dwo_desktop/features/shell/widget/shell_status_bar.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';
import 'package:window_manager/window_manager.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';

class _Controller extends ShellController {
  _Controller() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    pinnedSessionIds: const ['pinned'],
    projects: const [
      ShellProject(
        id: 'work',
        name: '财务',
        sections: [
          ShellSection(
            id: 'daily',
            name: '日常',
            color: Colors.blue,
            sessions: [
              ShellSession(
                id: 's',
                title: '整理差旅报销表',
                hasConversation: true,
                finishedAgo: Duration(minutes: 5),
              ),
              ShellSession(
                id: 'invoice',
                title: '发票归档',
                hasConversation: true,
                finishedAgo: Duration(minutes: 1),
                children: [
                  ShellSession(
                    id: 'agent',
                    title: '检查重复发票',
                    agent: true,
                    hasConversation: true,
                    running: true,
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
      ShellProject(
        id: 'dwo',
        name: 'DwoDesktop',
        sections: [
          ShellSection(
            id: 'dev',
            name: '开发',
            color: Colors.blue,
            sessions: [
              ShellSession(
                id: 'pinned',
                title: '会话搜索优化',
                hasConversation: true,
              ),
              ShellSession(
                id: 'ui',
                title: '调整小窗布局',
                hasConversation: true,
                finishedAgo: Duration(days: 80),
              ),
            ],
          ),
        ],
      ),
    ],
    workSessions: const [
      ShellWorkSession(
        id: 'free',
        title: '整理会议记录',
        workspace: 'work',
        hasConversation: true,
        finishedAgo: Duration(hours: 1),
      ),
    ],
    tabs: const [
      ShellTab(
        id: 'tab',
        kind: ShellTabKind.session,
        title: '整理差旅报销表',
        sessionId: 's',
        hasConversation: true,
      ),
    ],
    activeTabId: 'tab',
  );
}

class _DesktopHost extends MiniWindowHost {
  @override
  Future<Rect> workArea() async => const Rect.fromLTWH(0, 0, 1440, 900);
}

class _Host extends MiniWindowHost {
  _Host(this.tester);
  final WidgetTester tester;
  final modes = <MiniMode>[];
  static const full = Size(1100, 800);

  @override
  Future<void> resize(MiniMode mode) async {
    modes.add(mode);
    tester.view.physicalSize = mode == MiniMode.chat
        ? MiniWindowHost.chatSize
        : MiniWindowHost.compactSize;
  }

  @override
  Future<void> restore() async {
    modes.add(MiniMode.normal);
    tester.view.physicalSize = full;
  }
}

const _turn = ShellChatTurn(
  id: 'first',
  question: '帮我补全 12 月报销表的费用类别，其他列保持原样。',
  blocks: [ShellChatParagraph('我会核对每笔费用，只填空着的类别。')],
);

const _running = ShellChatTurn(
  id: 'running',
  completed: false,
  blocks: [
    ShellChatToolGroup([
      ShellChatRun(command: 'secret0', summary: '准备检查', running: true),
      ShellChatRun(command: 'secret1', summary: '核对酒店账单中的早餐费', running: true),
      ShellChatRun(command: 'secret2', summary: '检查是否有重复报销的票据', running: true),
    ]),
  ],
);

Future<ProviderContainer> _enter(
  WidgetTester tester,
  MiniWindowHost host, {
  Brightness brightness = Brightness.light,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = _Host.full;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      ...guiFixtures(controller: _Controller.new, conversation: const [_turn]),
      miniWindowHostProvider.overrideWithValue(host),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: RepaintBoundary(
        key: const ValueKey('preview'),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(brightness)
              .copyWith(platform: TargetPlatform.windows),
          home: const Scaffold(body: ShellPage()),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('session-details-button:tab')));
  await tester.pumpAndSettle();
  expect(
    tester.getTopLeft(find.text('小窗')).dy,
    greaterThan(tester.getTopLeft(find.text('分支')).dy),
  );
  await tester.tap(find.text('小窗'));
  await tester.pumpAndSettle();
  expect(find.byType(ShellStatusBar), findsNothing);
  expect(find.byType(ShellComposer), findsOneWidget);
  return container;
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets('小窗进度切换固定高度，多行草稿向上长且底边不动', (tester) async {
    final host = _Host(tester);
    final container = await _enter(tester, host);
    final chat = container.read(chatConversationProvider.notifier);
    final composer = find.byType(ShellComposer);
    final bounds = tester.getRect(composer);
    expect(
      tester.getSize(find.byType(MiniSessionWindow)),
      const Size(344, 208),
    );
    expect(bounds.bottom, 198);
    expect(bounds.height, 46);
    expect(find.text('我会核对每笔费用，只填空着的类别。'), findsOneWidget);
    chat.append(
      const ShellChatTurn(
        id: 'single',
        completed: false,
        blocks: [
          ShellChatToolGroup([
            ShellChatRun(command: 'secret', summary: '核对发票', running: true),
          ]),
        ],
      ),
    );
    await tester.pump();
    expect(find.byIcon(FLucideIcons.squareTerminal), findsOneWidget);
    expect(tester.getRect(composer), bounds);
    chat.append(
      const ShellChatTurn(
        id: 'interim',
        completed: false,
        blocks: [ShellChatParagraph('发票金额已核对。')],
      ),
    );
    await tester.pump();
    expect(find.text('发票金额已核对。'), findsOneWidget);
    expect(tester.getRect(composer), bounds);
    chat.append(_running);
    await tester.pump();
    expect(find.textContaining('secret'), findsNothing);
    expect(find.text('准备检查'), findsNothing);
    expect(find.byIcon(FLucideIcons.squareTerminal), findsNWidgets(2));
    expect(find.text('检查是否有重复报销的票据'), findsOneWidget);
    expect(tester.getRect(composer), bounds);

    const message = '已核对酒店账单。\n早餐费单独列入了餐饮。\n住宿费用已填好。';
    chat.append(
      const ShellChatTurn(id: 'done', blocks: [ShellChatParagraph(message)]),
    );
    await tester.pump();
    expect(tester.widget<Text>(find.text(message)).maxLines, 2);
    expect(tester.getRect(composer), bounds);
    const draft = '补充一下\n请保留原件\n附带发票';
    await tester.enterText(find.byType(TextField), draft);
    await tester.pump();
    final draftRect = tester.getRect(composer);
    expect(draftRect.height, greaterThan(bounds.height));
    expect(draftRect.bottom, bounds.bottom);
    expect(host.modes, [MiniMode.compact]);
    await tester.tap(find.text(message));
    await tester.pumpAndSettle();
    expect(find.byType(ChatSurface), findsOneWidget);
    expect(find.byKey(const ValueKey('capsule-overview-btn')), findsNothing);
    expect(find.byType(ShellStatusBar), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      draft,
    );
    await tester.tap(find.byIcon(FLucideIcons.chevronUp).first);
    await tester.pumpAndSettle();
    expect(tester.getRect(composer), draftRect);
    await tester.tap(find.byIcon(FLucideIcons.maximize2));
    await tester.pumpAndSettle();
    expect(find.byType(ShellStatusBar), findsOneWidget);
    expect(find.byKey(const ValueKey('capsule-overview-btn')), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      draft,
    );
    expect(host.modes, [
      MiniMode.compact,
      MiniMode.chat,
      MiniMode.compact,
      MiniMode.normal,
    ]);
  });

  testWidgets('小窗输入默认一行，四行封顶，多出的正文能在框内滚动', (tester) async {
    final host = _Host(tester);
    final container = await _enter(tester, host);
    container.read(chatConversationProvider.notifier).append(_running);
    await tester.pump();
    for (final expanded in [false, true]) {
      if (expanded) {
        await tester.tap(find.byIcon(FLucideIcons.chevronDown).first);
        await tester.pumpAndSettle();
      }
      final field = find.byType(TextField);
      expect(tester.widget<TextField>(field).minLines, 1);
      final viewport = find.byKey(const ValueKey('composer-viewport'));
      final composer = find.byType(ShellComposer);
      final bottom = tester.getBottomLeft(composer).dy;
      final heights = <double>[];
      for (final n in [1, 2, 3, 4, 9]) {
        await tester.enterText(
          field,
          List.generate(n, (i) => '第${i + 1}行').join('\n'),
        );
        await tester.pumpAndSettle();
        heights.add(tester.getSize(composer).height);
        expect(tester.getBottomLeft(composer).dy, bottom);
      }
      for (var i = 1; i < 4; i++) {
        expect(heights[i], greaterThan(heights[i - 1]));
      }
      expect(heights[4], heights[3]);
      final scroll = tester.state<ScrollableState>(
        find.descendant(of: viewport, matching: find.byType(Scrollable)).first,
      );
      expect(scroll.position.maxScrollExtent, greaterThan(0));
      scroll.position.jumpTo(0);
      await tester.pump();
      expect(scroll.position.pixels, 0);
      await tester.enterText(field, '');
      await tester.pumpAndSettle();
      expect(tester.getSize(composer).height, 46);
    }
  });

  testWidgets('小窗清除主窗原生拖动区，右上角话题按钮在收起和拉宽后都可点击', (tester) async {
    const channel = MethodChannel('dwo/window_drag');
    final messenger = tester.binding.defaultBinaryMessenger;
    final reports = <List<double>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setDragRects') {
        reports.add((call.arguments as List).cast<double>());
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await _enter(tester, _Host(tester));
    expect(reports.first, isNotEmpty);
    expect(reports.last, isEmpty, reason: 'Windows 仍会把旧标题栏范围内的点击当成拖动');

    final search = find.byKey(const ValueKey('mini-topic-switch'));
    final restore = find.byIcon(FLucideIcons.maximize2);
    final panel = find.byKey(const ValueKey('spotlight:panel'));
    for (final expanded in [false, true]) {
      if (expanded) {
        await tester.tap(find.byIcon(FLucideIcons.chevronDown).first);
        await tester.pumpAndSettle();
        tester.view.physicalSize = const Size(560, 640);
        await tester.pumpAndSettle();
      }
      final arrow = find
          .byIcon(expanded ? FLucideIcons.chevronUp : FLucideIcons.chevronDown)
          .first;
      final title = find.text('整理差旅报销表').first;
      expect(
        tester.getTopLeft(title).dx,
        lessThan(tester.getTopLeft(search).dx),
      );
      expect(tester.getCenter(search).dx, tester.getCenter(arrow).dx - 32);
      expect(tester.getCenter(arrow).dx, tester.getCenter(restore).dx - 32);
      expect(reports.last, isEmpty);
      await tester.tap(search, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(panel, findsOneWidget);
      expect(tester.getRect(panel).right, tester.view.physicalSize.width - 8);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
    }
    await tester.tap(restore);
    await tester.pumpAndSettle();
    expect(reports.last, isNotEmpty);
  });

  testWidgets('小窗按收件箱排序，项目筛选和搜索切换话题，草稿按会话保留', (tester) async {
    final host = _Host(tester);
    final container = await _enter(tester, host);
    final panel = find.byKey(const ValueKey('spotlight:panel'));
    final search = find.descendant(of: panel, matching: find.byType(TextField));
    final button = find.byKey(const ValueKey('mini-topic-switch'));
    Finder row(String id) => find.byKey(ValueKey('spotlight:session:$id'));
    await tester.enterText(find.byType(TextField), '原来的草稿');
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(panel, findsOneWidget);
    expect(tester.getRect(panel).bottom, lessThan(208));
    expect(
      tester.getTopLeft(row('pinned')).dy,
      lessThan(tester.getTopLeft(row('agent')).dy),
    );
    expect(row('pinned'), findsOneWidget);
    await tester.drag(
      find.descendant(of: panel, matching: find.bySubtype<ListView>()),
      const Offset(0, -95),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(row('invoice')).dy,
      lessThan(tester.getTopLeft(row('s')).dy),
    );
    await tester.enterText(search, '重复');
    await tester.pumpAndSettle();
    expect(row('agent'), findsOneWidget);
    expect(row('invoice'), findsNothing);
    await tester.tap(row('agent'));
    await tester.pumpAndSettle();
    expect(
      container.read(shellControllerProvider).activeTab?.sessionId,
      'agent',
    );
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '',
    );
    expect(host.modes, [MiniMode.compact]);
    await tester.tap(find.byIcon(FLucideIcons.chevronDown).first);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mini-project-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('spotlight:project:work')));
    await tester.pumpAndSettle();
    expect(row('pinned'), findsNothing);
    expect(row('free'), findsNothing);
    expect(row('s'), findsOneWidget);
    await tester.enterText(search, '差旅');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(container.read(shellControllerProvider).activeTab?.sessionId, 's');
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '原来的草稿',
    );
    expect(host.modes, [MiniMode.compact, MiniMode.chat]);
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.enterText(search, 'dwodesktop');
    await tester.pumpAndSettle();
    expect(row('ui'), findsOneWidget);
    expect(row('s'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(host.modes, [MiniMode.compact, MiniMode.chat]);
  });

  testWidgets('思考只读取尾页，随会话更新立即替换正文', (tester) async {
    final host = _Host(tester);
    final container = await _enter(tester, host);
    var tail = '早餐有单独的付款记录。\n这笔算餐饮，两晚房费仍算住宿。';
    final first = tail;
    container
        .read(chatConversationProvider.notifier)
        .append(
          ShellChatTurn(
            id: 'thinking',
            completed: false,
            blocks: [
              ShellChatToolGroup([
                ShellChatThink.paged(
                  () => throw StateError('不能读取全文'),
                  pageCount: () => 100,
                  pageAt: (i) {
                    expect(i, 99);
                    return tail;
                  },
                  running: true,
                ),
              ]),
            ],
          ),
        );
    await tester.pump();
    expect(find.text('思考'), findsOneWidget);
    final color = tester.element(find.text(first)).dwo.chatToolText;
    expect(tester.widget<Text>(find.text('思考')).style?.color, color);
    expect(tester.widget<Text>(find.text(first)).style?.color, color);
    tail = '检查报销总额。';
    // 同一轮思考继续输出，重建后首帧即显示新的尾页。
    tester.element(find.byType(MiniSessionWindow)).markNeedsBuild();
    await tester.pump();
    expect(find.text(first), findsNothing);
    expect(find.text(tail), findsOneWidget);
    expect(
      find.ancestor(of: find.text(tail), matching: find.byType(ImageFiltered)),
      findsNothing,
    );
    expect(host.modes, [MiniMode.compact]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('小窗中的模型和命令菜单可直接打开', (tester) async {
    final host = _Host(tester);
    final container = await _enter(tester, host);
    // Windows 隐藏的原生边框占掉一圈客户区。
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(672, 407);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(ShellPopupTrigger));
    await tester.pumpAndSettle();
    expect(find.byType(ModelPopup), findsOneWidget);
    for (final label in ['自动', '关闭', 'High', 'Max', '持续执行']) {
      expect(find.text(label).hitTestable(), findsOneWidget);
    }
    await tester.tap(find.text('持续执行'));
    await tester.pumpAndSettle();
    expect(container.read(shellControllerProvider).persistent, isTrue);
    await tester.tap(
      find
          .descendant(
            of: find.byType(ModelPopup),
            matching: find.text('GPT 5.6 Sol'),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(2));
    container.read(shellControllerProvider.notifier).closePopup();
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '/');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(host.modes, [MiniMode.compact]);
  });

  testWidgets('小窗收起和展开的话题切换、四行草稿', (tester) async {
    await _enter(tester, _Host(tester));
    final preview = find.byKey(const ValueKey('preview'));
    final trigger = find.byKey(const ValueKey('mini-topic-switch'));
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await expectLater(
      preview,
      matchesGoldenFile('goldens/mini_topics_compact.png'),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(FLucideIcons.chevronDown).first);
    await tester.pumpAndSettle();
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await expectLater(preview, matchesGoldenFile('goldens/mini_topics.png'));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField),
      '请再确认一下酒店的发票\n核对两晚房费\n把早餐单独列出来\n最后汇总金额',
    );
    await tester.pumpAndSettle();
    await expectLater(preview, matchesGoldenFile('goldens/mini_composer.png'));
  }, tags: 'golden');

  testWidgets('小窗思考、展开会话与菜单', (tester) async {
    final container = await _enter(tester, _Host(tester));
    final preview = find.byKey(const ValueKey('preview'));
    final chat = container.read(chatConversationProvider.notifier);
    chat.append(
      const ShellChatTurn(
        id: 'thinking',
        completed: false,
        blocks: [
          ShellChatToolGroup([
            ShellChatRead('差旅报销明细.xlsx'),
            ShellChatThink(body: '早餐有单独的付款记录。\n这笔算餐饮，两晚房费仍算住宿。', running: true),
          ]),
        ],
      ),
    );
    await tester.pump();
    await expectLater(preview, matchesGoldenFile('goldens/mini_thought.png'));
    await tester.tap(find.byType(ShellPopupTrigger));
    await tester.pumpAndSettle();
    await expectLater(preview, matchesGoldenFile('goldens/mini_model.png'));
    container.read(shellControllerProvider.notifier).closePopup();
    await tester.pumpAndSettle();
    await tester.tap(find.text('思考'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 750));
    await expectLater(preview, matchesGoldenFile('goldens/mini_chat.png'));
    await tester.pumpWidget(const SizedBox.shrink());
  }, tags: 'golden');

  testWidgets('深色小窗并行命令', (tester) async {
    final container = await _enter(
      tester,
      _Host(tester),
      brightness: Brightness.dark,
    );
    container.read(chatConversationProvider.notifier).append(_running);
    await tester.pump();
    await expectLater(
      find.byKey(const ValueKey('preview')),
      matchesGoldenFile('goldens/mini_terminals.png'),
    );
  }, tags: 'golden');

  testWidgets('展开和收起逐帧改变尺寸，展开可拖边，收起复位，再展开保留手调宽高', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('window_manager');
    const full = Rect.fromLTWH(50, 40, 1100, 800);
    var bounds = full;
    var resizable = true;
    var minimum = Size.zero;
    String? edge;
    final frames = <Rect>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map?;
      switch (call.method) {
        case 'getBounds':
          return {
            'x': bounds.left,
            'y': bounds.top,
            'width': bounds.width,
            'height': bounds.height,
          };
        case 'setBounds':
          bounds = Rect.fromLTWH(
            args!['x'],
            args['y'],
            args['width'],
            args['height'],
          );
          tester.view.physicalSize = bounds.size;
          frames.add(bounds);
        case 'isResizable':
          return resizable;
        case 'setResizable':
          resizable = args!['isResizable'] as bool;
        case 'setMinimumSize':
          minimum = Size(args!['width'], args['height']);
        case 'startResizing':
          edge = args!['resizeEdge'] as String;
          return true;
        default:
          return false;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await _enter(tester, _DesktopHost());
    final compact = bounds;
    expect(compact.size, MiniWindowHost.compactSize);
    expect(resizable, isFalse);
    expect(find.byType(DragToResizeArea), findsNothing);

    Future<void> toggle(IconData icon) async {
      frames.clear();
      await tester.tap(find.byIcon(icon).first);
      await tester.pumpAndSettle(const Duration(milliseconds: 16));
      expect(frames.length, greaterThan(2));
    }

    await toggle(FLucideIcons.chevronDown);
    expect(bounds.size, MiniWindowHost.chatSize);
    expect(frames.first.height, inExclusiveRange(208, 508));
    expect(resizable, isTrue);
    expect(minimum, MiniWindowHost.minChatSize);
    expect(find.byType(DragToResizeArea), findsOneWidget);
    await tester.dragFrom(const Offset(2, 2), const Offset(35, 35));
    await tester.pumpAndSettle();
    expect(edge, 'topLeft');

    final manual = Rect.fromLTWH(bounds.right - 560, bounds.top, 560, 640);
    bounds = manual;
    tester.view.physicalSize = manual.size;
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(MiniSessionWindow)), manual.size);
    await toggle(FLucideIcons.chevronUp);
    expect(frames.first.width, inExclusiveRange(344, 560));
    expect(frames.first.height, inExclusiveRange(208, 640));
    expect(bounds, compact);
    expect(resizable, isFalse);
    await toggle(FLucideIcons.chevronDown);
    expect(bounds, manual);
    expect(resizable, isTrue);
    await tester.tap(find.byIcon(FLucideIcons.maximize2));
    await tester.pumpAndSettle();
    expect(bounds, full);
    expect(resizable, isTrue);
  });

  testWidgets('从小窗切到其他标签时恢复主窗口', (tester) async {
    final host = _Host(tester);
    final container = await _enter(tester, host);
    container.read(shellControllerProvider.notifier).addTab();
    await tester.pumpAndSettle();
    expect(host.modes, [MiniMode.compact, MiniMode.normal]);
    expect(find.byType(MiniSessionWindow), findsNothing);
    expect(find.byType(ShellStatusBar), findsOneWidget);
  });
}
