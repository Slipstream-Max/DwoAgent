import 'dart:convert';

import 'package:dwo_desktop/design/components/dwo_action.dart';
import 'package:dwo_desktop/design/components/dwo_popup.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/data/chat_file_opener.dart';
import 'package:dwo_desktop/features/shell/data/chat_presenter.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/model/workspace.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/shell_titlebar.dart';
import 'package:dwo_desktop/features/shell/widget/shell_work_surface.dart';
import 'package:dwo_desktop/features/shell/widget/chat_read_image.dart';
import 'package:dwo_desktop/features/shell/widget/permission_card.dart';
import 'package:dwo_desktop/features/shell/widget/shell_composer.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';

class _RecordingFileOpener extends ChatFileOpener {
  final opened = <(String, String?)>[];

  @override
  Future<bool> open(String path, {String? directory}) async {
    opened.add((path, directory));
    return true;
  }
}

class _TestShellController extends ShellController {
  _TestShellController(this._patch) : super(fixtureMode: true);

  final ShellState Function(ShellState base) _patch;
  final openedSessionIds = <String>[];
  final regeneratedSessionIds = <String>[];
  final renames = <(String, String)>[];

  @override
  void renameSession(String sessionId, String title) {
    renames.add((sessionId, title));
  }

  @override
  ShellState build() => _patch(super.build());

  @override
  Future<bool> openSessionByIdAfterRefresh(String sessionId) async {
    openedSessionIds.add(sessionId);
    return true;
  }

  @override
  Future<void> regenerateSessionTitle(String sessionId) async {
    regeneratedSessionIds.add(sessionId);
  }
}

class _FakeChatRuntime extends ChatRuntimeController {
  _FakeChatRuntime(this._initial);

  final ChatRuntimeState _initial;
  final permissionResponses = <(Object, bool)>[];
  final forks = <(String, String)>[];

  @override
  Future<String?> forkAt(String id, String turnId, {String? messageId}) async {
    forks.add((id, turnId));
    return null;
  }

  @override
  ChatRuntimeState build() => _initial;

  @override
  Future<void> permission(AcpPermission permission, bool allow) async {
    permissionResponses.add((permission.id, allow));
  }
}

Widget _capsuleHarness({
  required Widget child,
  List<Override> extraOverrides = const [],
  ShellController Function()? controller,
  List<ShellChatTurn> conversation = shellChatConversation,
}) {
  return ProviderScope(
    overrides: [
      ...guiFixtures(controller: controller, conversation: conversation),
      ...extraOverrides,
    ],
    child: MaterialApp(
      theme: dwoMaterialTheme(Brightness.dark)
          .copyWith(platform: TargetPlatform.windows),
      home: Scaffold(body: child),
      builder: (context, child) =>
          Material(type: MaterialType.transparency, child: child),
    ),
  );
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets('标题切换，气泡打开对应会话，分屏菜单按各自的会话操作', (tester) async {
    tester.view.physicalSize = const Size(1360, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = _TestShellController(
      (base) => base.copyWith(
        tabs: const [
          ShellTab(
            id: 'a',
            kind: ShellTabKind.session,
            title: 'First tab',
            sessionId: 'one',
            hasConversation: true,
          ),
          ShellTab(
            id: 'b',
            kind: ShellTabKind.session,
            title: 'Second tab',
            sessionId: 'two',
            hasConversation: true,
          ),
        ],
        activeTabId: 'a',
      ),
    );
    final runtime = _FakeChatRuntime(const ChatRuntimeState());
    await tester.pumpWidget(
      _capsuleHarness(
        controller: () => controller,
        extraOverrides: [chatRuntimeProvider.overrideWith(() => runtime)],
        conversation: const [
          ShellChatTurn(id: 'old'),
          ShellChatTurn(id: 'last'),
        ],
        child: const Column(
          children: [
            ShellTitlebar(),
            Expanded(child: ShellWorkSurface()),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    final panel = find.byKey(const ValueKey('session-details-popover'));
    Finder button(String id) =>
        find.byKey(ValueKey('session-details-button:$id'));
    Future<void> tap(Finder target) async {
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    Finder caption(String name) => find.descendant(
      of: find.byType(ShellTabView),
      matching: find.byWidgetPredicate(
        (w) => w is Text && w.data == name && w.maxLines == 1,
      ),
    );
    void checkShortcut(String id, {required bool enabled}) {
      final tab = find.byWidgetPredicate(
        (w) => w is ShellTabView && w.tab.id == id,
      );
      final expected = enabled ? findsOneWidget : findsNothing;
      expect(
        find.descendant(of: tab, matching: find.byTooltip('会话详情')),
        expected,
      );
      expect(
        find.descendant(
          of: tab,
          matching: find.byWidgetPredicate(
            (w) => w is DwoAction && w.label == '会话详情',
          ),
        ),
        expected,
      );
    }

    await tap(caption('Second tab'));
    expect(panel, findsNothing);
    checkShortcut('a', enabled: true);
    checkShortcut('b', enabled: false);
    await tap(caption('Second tab'));
    expect(find.text('ID: two'), findsOneWidget);
    checkShortcut('b', enabled: false);
    final fromTitle = tester.getRect(panel);
    await tap(caption('Second tab'));
    expect(panel, findsNothing);
    await tap(button('b'));
    expect(tester.getRect(panel), fromTitle);
    await tap(caption('Second tab'));
    expect(panel, findsNothing);
    await tap(button('a'));
    expect(find.text('ID: one'), findsOneWidget);
    checkShortcut('a', enabled: false);
    checkShortcut('b', enabled: true);
    await tap(button('b'));
    expect(find.text('ID: two'), findsOneWidget);
    expect(panel, findsOneWidget);
    await tap(button('b'));
    expect(panel, findsNothing);
    await tap(button('a'));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    await tap(button('a'));
    expect(find.text('分屏'), findsNothing);
    await tap(button('a'));
    controller.dockTab('b', 'root', Dock.right);
    await tester.pumpAndSettle();
    expect(find.byType(ShellTabView), findsNWidgets(2));
    // Both panes have a selected tab. Focus the other pane before opening it.
    await tap(caption('First tab'));
    expect(panel, findsNothing);
    await tap(caption('First tab'));
    expect(find.text('ID: one'), findsOneWidget);
    await tap(caption('Second tab'));
    expect(panel, findsNothing);
    await tap(caption('Second tab'));
    expect(find.text('ID: two'), findsOneWidget);
    await tap(button('b'));
    expect(panel, findsNothing);
    await tap(button('b'));
    expect(find.text('ID: two'), findsOneWidget);
    await tap(find.text('改名字'));
    await tester.enterText(
      find.descendant(of: panel, matching: find.byType(TextField)),
      '更新后的标题',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(controller.renames, [('two', '更新后的标题')]);
    await tap(button('a'));
    await tap(find.text('分支'));
    expect(runtime.forks, [('one', 'last')]);
    expect(panel, findsNothing);
    await tap(button('a'));
    controller.selectTab('b');
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    final findBar = find.byKey(const ValueKey('chat-find-bar'));
    await tap(button('a'));
    await tap(find.text('会话内查找'));
    expect(panel, findsNothing);
    expect(findBar, findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('split-pane-frame:a')),
        matching: findBar,
      ),
      findsOneWidget,
    );
    await tap(button('b'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(findBar, findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄窗口最后一个气泡的详情向左避让，菜单可以滚动', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(520, 260);
    addTearDown(tester.view.reset);
    const tab = ShellTab(
      id: 'end',
      kind: ShellTabKind.session,
      title: 'Right',
      sessionId: 'right',
    );
    await tester.pumpWidget(
      _capsuleHarness(
        controller: () => _TestShellController(
          (base) => base.copyWith(tabs: const [tab], activeTabId: 'end'),
        ),
        child: const Align(
          alignment: Alignment.topRight,
          child: ShellTabView(tab: tab, active: true, width: 120),
        ),
      ),
    );
    await tester.tap(find.byIcon(FLucideIcons.messageSquare));
    await tester.pumpAndSettle();
    final panel = find.byKey(const ValueKey('session-details-popover'));
    expect(tester.getRect(panel).right, lessThanOrEqualTo(512));
    expect(tester.getRect(panel).bottom, lessThanOrEqualTo(252));
    await tester.drag(panel, const Offset(0, -210));
    await tester.pumpAndSettle();
    expect(find.text('归档').hitTestable(), findsOneWidget);
    await tester.tapAt(const Offset(20, 60));
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'tab opens session details and the activity button shows running tasks',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final fileOpener = _RecordingFileOpener();
      const childSession = ShellWorkSession(
        id: 'session-child',
        title: '子会话：审计模块',
        workspace: 'runtime/workspaces/session-child',
        agent: true,
        running: true,
        hasConversation: true,
      );
      const parentSession = ShellWorkSession(
        id: 'session-parent',
        title: '父会话：架构重构',
        workspace: 'runtime/workspaces/session-parent',
        children: [childSession],
        hasConversation: true,
      );
      const peerSession = ShellWorkSession(
        id: 'session-peer',
        title: '同级会话：接口评审',
        workspace: 'runtime/workspaces/session-peer',
        hasConversation: true,
      );

      final shellController = _TestShellController(
        (base) => base.copyWith(
          projects: const [],
          workSessions: const [parentSession, peerSession],
          tabs: const [
            ShellTab(
              id: 'tab-child',
              kind: ShellTabKind.session,
              title: '子会话：审计模块',
              sessionId: 'session-child',
              hasConversation: true,
            ),
          ],
          activeTabId: 'tab-child',
        ),
      );

      final reducer = AcpReducer();
      reducer.apply('session-child', {
        'sessionUpdate': 'session_info_update',
        'cwd': r'C:\work\dwo',
      });
      // Active detached background task with output lines.
      reducer.apply('session-child', {
        'sessionUpdate': 'terminal_update',
        'terminalId': 'task-bg-1',
        'command': 'cargo test --workspace',
        'summary': '全量回归测试',
        'detachedBackground': true,
        'output': {
          'data': base64Encode(utf8.encode('running 97 tests\ntest ok\n')),
        },
      });
      reducer.apply('session-child', {
        'sessionUpdate': 'tool_call_update',
        'toolCallId': 'run-1',
        'title': 'run_task',
        'status': 'completed',
        'rawInput': {'command': 'cargo test --workspace', 'summary': '全量回归测试'},
        'rawOutput': {'task_id': 'task-bg-1', 'status': 'running'},
      });
      // Inbound session message awaiting reply (`待回复`).
      reducer.apply('session-child', {
        'sessionUpdate': 'user_message',
        'messageId': 'm-in',
        'role': 'session_message',
        'senderSessionId': 'session-peer',
        'content': [
          {'type': 'text', 'text': '请确认返回码格式'},
        ],
        '_meta': {
          'dwo': {
            'source': 'session',
            'relay': {
              'session_id': 'session-peer',
              'title': '同级会话：接口评审',
              'kind': 'prompt',
            },
          },
        },
      });

      const conversation = [
        ShellChatTurn(
          id: 'turn-1',
          question: '检查代码改动',
          blocks: [
            ShellChatToolGroup([
              ShellChatEdit(
                path: 'lib/main.dart',
                diff: [
                  ShellChatDiffLine(
                    ShellChatDiffKind.added,
                    'final ready = true;',
                    newLine: 1,
                  ),
                  ShellChatDiffLine(
                    ShellChatDiffKind.removed,
                    'final ready = false;',
                    oldLine: 1,
                  ),
                ],
              ),
            ]),
            ShellChatParagraph('已完成检查。'),
          ],
        ),
      ];

      final runtime = _FakeChatRuntime(
        ChatRuntimeState(
          sessions: {'session-child': reducer.session('session-child')},
          connected: true,
        ),
      );

      await tester.pumpWidget(
        _capsuleHarness(
          controller: () => shellController,
          conversation: conversation,
          extraOverrides: [
            chatRuntimeProvider.overrideWith(() => runtime),
            chatFileOpenerProvider.overrideWithValue(fileOpener),
          ],
          child: const Column(
            children: [
              ShellTitlebar(),
              Expanded(child: ChatSurface(conversation: conversation)),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The detached task is still running.
      expect(
        find.byKey(const ValueKey('chat-session-capsule')),
        findsOneWidget,
      );
      // 轨迹和活动详情共用一个胶囊。
      final capsule = find.byKey(const ValueKey('chat-session-capsule'));
      expect(tester.getSize(capsule), const Size(42, 82));
      expect(
        find.descendant(
          of: capsule,
          matching: find.byIcon(FLucideIcons.squareTerminal),
        ),
        findsNothing,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('capsule-overview-btn'))),
        const Size(32, 32),
      );
      final overviewBtnRect = tester.getRect(
        find.byKey(const ValueKey('capsule-overview-btn')),
      );
      final spinnerRect = tester.getRect(
        find.byKey(const ValueKey('capsule-overview-spinner')),
      );
      expect(spinnerRect.center.dx, greaterThan(overviewBtnRect.center.dx));
      expect(spinnerRect.center.dy, greaterThan(overviewBtnRect.center.dy));

      expect(find.byKey(const ValueKey('capsule-session-btn')), findsNothing);
      expect(find.byKey(const ValueKey('capsule-search-btn')), findsNothing);
      for (final icon in [FLucideIcons.route, FLucideIcons.squareMenu]) {
        final glyph = find
            .descendant(of: capsule, matching: find.byIcon(icon))
            .first;
        expect(tester.widget<Icon>(glyph).size, DwoMetrics.shellRowIcon);
      }
      final bubble = find.byKey(
        const ValueKey('session-details-button:tab-child'),
      );
      expect(tester.getSize(bubble), const Size.square(24));
      await tester.tap(bubble);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('session-details-popover')),
        findsOneWidget,
      );
      final panel = find.byKey(const ValueKey('session-details-popover'));
      expect(
        tester.getTopLeft(panel).dy,
        greaterThan(tester.getBottomLeft(bubble).dy),
      );
      expect(
        tester.getTopLeft(panel).dx,
        closeTo(tester.getTopLeft(bubble).dx, .1),
      );
      expect(
        find.descendant(of: panel, matching: find.text('子会话：审计模块')),
        findsOneWidget,
      );
      expect(find.text('父会话：父会话：架构重构'), findsOneWidget);
      expect(find.text('会话内查找'), findsOneWidget);
      expect(find.text('Ctrl+F'), findsOneWidget);
      expect(find.text('改名字'), findsOneWidget);
      expect(find.byTooltip('重新生成标题'), findsOneWidget);
      expect(find.text('置顶'), findsOneWidget);
      expect(find.text('分支'), findsOneWidget);
      expect(find.text('分屏'), findsNothing);
      expect(find.text('小窗'), findsOneWidget);
      expect(find.text('归档'), findsOneWidget);
      expect(find.text('工作区'), findsOneWidget);
      expect(
        find.descendant(of: panel, matching: find.text('dwo')),
        findsOneWidget,
      );
      // 会话详情浮层走共享的 DwoPopupPanel / Group / Item / Separator。
      expect(find.byType(DwoPopupPanel), findsOneWidget);
      expect(find.byType(DwoPopupGroup), findsOneWidget);
      expect(find.byType(DwoPopupItem), findsNWidgets(7));
      expect(find.byType(DwoPopupSeparator), findsOneWidget);
      expect(
        tester
            .getSize(find.byKey(const ValueKey('session-details-popover')))
            .width,
        DwoMetrics.shellChatCapsulePopoverWidth,
      );

      // Click `父会话` row jumps back to parent session.
      await tester.tap(find.text('父会话：父会话：架构重构'));
      await tester.pumpAndSettle();
      expect(shellController.openedSessionIds, ['session-parent']);

      // Open right button (`▤` 活动详情).
      await tester.tap(find.byKey(const ValueKey('capsule-overview-btn')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final overview = find.byKey(const ValueKey('capsule-overview-popover'));
      Finder inOverview(String text) =>
          find.descendant(of: overview, matching: find.text(text));
      expect(overview, findsOneWidget);
      expect(
        tester.getTopRight(overview).dy,
        closeTo(tester.getTopLeft(capsule).dy, .1),
      );
      expect(
        tester.getTopRight(overview).dx,
        closeTo(tester.getTopLeft(capsule).dx - 8, .1),
      );
      expect(find.text('本轮修改'), findsOneWidget);
      expect(inOverview('+1'), findsOneWidget);
      expect(inOverview('-1'), findsOneWidget);
      expect(find.text('工作区'), findsNothing);
      expect(find.text('后台任务'), findsOneWidget);
      expect(find.text('全量回归测试'), findsOneWidget);
      expect(find.text('会话留言'), findsOneWidget);
      expect(find.text('同级会话：接口评审'), findsOneWidget);
      expect(find.text('待回复'), findsOneWidget);
      expect(
        tester
            .getSize(find.byKey(const ValueKey('capsule-overview-popover')))
            .width,
        DwoMetrics.shellChatCapsulePopoverWidth,
      );

      // Click background task to toggle live tail output (use pump because spinner animates).
      await tester.tap(find.text('全量回归测试'));
      await tester.pump();
      final command = tester.widget<Text>(find.text('cargo test --workspace'));
      expect(
        command.textSpan!
            .getSpanForPosition(const TextPosition(offset: 0))
            ?.style
            ?.color,
        tester.element(find.text('全量回归测试')).dwo.codeFunction,
      );
      expect(find.textContaining('running 97 tests'), findsOneWidget);

      // Expand `本轮修改` and click filename to open file.
      await tester.tap(find.text('本轮修改'));
      await tester.pump();
      expect(inOverview('main.dart'), findsOneWidget);
      await tester.tap(inOverview('main.dart'));
      await tester.pumpAndSettle();
      expect(fileOpener.opened, [('lib/main.dart', r'C:\work\dwo')]);
    },
  );

  testWidgets(
    'live permission request renders as a detached floating card above composer',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final shellController = _TestShellController(
        (base) => base.copyWith(
          projects: const [],
          // The overview dot reads the session summary, the card reads the live request.
          workSessions: const [
            ShellWorkSession(
              id: 'session-perm',
              title: '权限测试会话',
              workspace: 'runtime/workspaces/session-perm',
              waitingPermission: true,
            ),
          ],
          tabs: const [
            ShellTab(
              id: 'tab-1',
              kind: ShellTabKind.session,
              title: '权限测试会话',
              sessionId: 'session-perm',
              hasConversation: true,
            ),
          ],
          activeTabId: 'tab-1',
        ),
      );

      final reducer = AcpReducer();
      reducer.addPermission(
        AcpPermission.fromWire('req-42', 'session-perm', const {
          'title': '允许执行 rm -rf build',
          'options': [
            {'optionId': 'allow', 'kind': 'allow_once'},
            {'optionId': 'deny', 'kind': 'reject_once'},
          ],
        }),
      );

      final runtime = _FakeChatRuntime(
        ChatRuntimeState(
          sessions: {'session-perm': reducer.session('session-perm')},
          connected: true,
        ),
      );

      const conversation = [
        ShellChatTurn(
          id: 't1',
          question: '清理构建缓存',
          completed: false,
          blocks: [
            ShellChatToolGroup([
              ShellChatApproval(
                toolName: '批准执行',
                detail: '允许执行 rm -rf build',
                requestKey: 'req-42',
              ),
            ]),
          ],
        ),
      ];

      await tester.pumpWidget(
        _capsuleHarness(
          controller: () => shellController,
          conversation: conversation,
          extraOverrides: [chatRuntimeProvider.overrideWith(() => runtime)],
          child: const ChatSurface(conversation: conversation),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(ChatPermissionCard), findsOneWidget);
      final overviewBtnRect = tester.getRect(
        find.byKey(const ValueKey('capsule-overview-btn')),
      );
      final dotRect = tester.getRect(
        find.byKey(const ValueKey('capsule-overview-dot')),
      );
      expect(dotRect.center.dx, greaterThan(overviewBtnRect.center.dx));
      expect(dotRect.center.dy, lessThan(overviewBtnRect.center.dy));
      final cardRect = tester.getRect(find.byType(ChatPermissionCard));
      final composerRect = tester.getRect(find.byType(ShellComposer));
      // Detached above the composer with a clear gap (not glued).
      expect(cardRect.bottom, lessThanOrEqualTo(composerRect.top - 6));

      await tester.tap(find.text('允许'));
      await tester.pump();
      expect(runtime.permissionResponses, [('req-42', true)]);
    },
  );

  testWidgets(
    'read_file row opens file on filename tap while image read toggles preview on verb tap',
    (tester) async {
      final fileOpener = _RecordingFileOpener();
      final reducer = AcpReducer();
      reducer.apply('s', {
        'sessionUpdate': 'session_info_update',
        'cwd': r'C:\repo',
      });

      final shellController = _TestShellController(
        (base) => base.copyWith(
          projects: const [],
          tabs: const [
            ShellTab(
              id: 'tab-1',
              kind: ShellTabKind.session,
              title: '读取测试',
              sessionId: 's',
              hasConversation: true,
            ),
          ],
          activeTabId: 'tab-1',
        ),
      );
      final runtime = _FakeChatRuntime(
        ChatRuntimeState(
          sessions: {'s': reducer.session('s')},
          connected: true,
        ),
      );

      await tester.pumpWidget(
        _capsuleHarness(
          controller: () => shellController,
          extraOverrides: [
            chatRuntimeProvider.overrideWith(() => runtime),
            chatFileOpenerProvider.overrideWithValue(fileOpener),
          ],
          child: const ChatBody(
            conversation: [
              ShellChatTurn(
                completed: false,
                blocks: [
                  ShellChatToolGroup([
                    ShellChatRead('src/config.rs'),
                    ShellChatRead('assets/logo.png', mimeType: 'image/png'),
                  ]),
                ],
              ),
            ],
          ),
        ),
      );
      await tester.pump();

      // Expand the multi-item work group first so individual read rows are visible.
      await tester.tap(find.textContaining('读取 2 个文件'));
      await tester.pumpAndSettle();

      // Normal file read has no expand arrow and opens file when filename is tapped.
      await tester.tap(find.text('config.rs'));
      await tester.pump();
      expect(fileOpener.opened, [('src/config.rs', r'C:\repo')]);
      expect(find.byType(ChatReadImage), findsNothing);

      // Image file read also opens file when filename is tapped, without toggling preview.
      await tester.tap(find.text('logo.png'));
      await tester.pump();
      expect(fileOpener.opened.last, ('assets/logo.png', r'C:\repo'));
      expect(find.byType(ChatReadImage), findsNothing);

      // Tapping the second `读取` label (for the image row) toggles the thumbnail preview.
      await tester.tap(find.text('读取').last);
      await tester.pump();
      expect(find.byType(ChatReadImage), findsOneWidget);
      expect(fileOpener.opened.length, 2);
    },
  );

  test('mergeContinuationTurns stitches async background wakeup turns into one user turn', () {
    const rawInProgress = [
      ShellChatTurn(
        id: 'turn-u1',
        question: '跑后台测试并在结束后汇报',
        blocks: [
          ShellChatToolGroup([
            ShellChatRun(
              command: 'cargo test',
              summary: '跑全量单测',
              terminalId: 'task-1',
            ),
          ]),
          ShellChatParagraph('已启动后台测试，稍等。'),
        ],
      ),
      ShellChatTurn(
        id: 'turn-wakeup-1',
        completed: false,
        blocks: [
          ShellChatToolGroup([
            ShellChatNoticeTool(
              ShellChatNotice(
                id: 'n-1',
                category: 'background_task_exited',
                level: 'info',
                data: {'summary': '跑全量单测', 'exit_code': 0},
              ),
            ),
            ShellChatThink(body: '查看输出后总结结果'),
          ]),
          ShellChatParagraph('正在汇总单测输出…'),
        ],
      ),
    ];

    final mergedLive = mergeContinuationTurns(rawInProgress);
    expect(mergedLive, hasLength(1));
    expect(mergedLive.single.id, 'turn-u1');
    expect(mergedLive.single.completed, isFalse);
    expect(mergedLive.single.ownsTurnId('turn-u1'), isTrue);
    expect(mergedLive.single.ownsTurnId('turn-wakeup-1'), isTrue);
    expect(mergedLive.single.blocks, hasLength(4));
    expect(mergedLive.single.blocks[0], isA<ShellChatToolGroup>());
    expect(mergedLive.single.blocks[1], isA<ShellChatParagraph>());
    expect(mergedLive.single.blocks[2], isA<ShellChatToolGroup>());
    expect(mergedLive.single.blocks[3], isA<ShellChatParagraph>());

    // Adjacent tool groups across continuation boundaries also coalesce cleanly.
    final coalesced = mergeContinuationTurns([
      const ShellChatTurn(
        id: 'turn-u2',
        question: '跑后台测试',
        blocks: [
          ShellChatParagraph('已启动。'),
          ShellChatToolGroup([
            ShellChatRun(command: 'cargo test', summary: '跑全量单测'),
          ]),
        ],
      ),
      const ShellChatTurn(
        id: 'turn-wakeup-2',
        completed: true,
        blocks: [
          ShellChatToolGroup([ShellChatThink(body: '分析结果')]),
          ShellChatParagraph('全部单测通过！'),
        ],
      ),
    ]);
    expect(coalesced, hasLength(1));
    expect(coalesced.single.blocks, hasLength(3));
    expect(coalesced.single.blocks[0], isA<ShellChatParagraph>());
    expect(coalesced.single.blocks[1], isA<ShellChatToolGroup>());
    expect(coalesced.single.blocks[2], isA<ShellChatParagraph>());
  });
}
