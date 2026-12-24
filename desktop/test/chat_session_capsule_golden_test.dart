@Tags(['golden'])
library;

import 'dart:convert';

import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/data/chat_file_opener.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/shell_titlebar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';
import 'support/scripted_repository.dart';

class _PreviewShellController extends ShellController {
  _PreviewShellController(this._patch) : super(fixtureMode: true);

  final ShellState Function(ShellState base) _patch;

  @override
  ShellState build() => _patch(super.build());

  @override
  Future<bool> openSessionByIdAfterRefresh(String sessionId) async => true;

  @override
  Future<void> regenerateSessionTitle(String sessionId) async {}
}

class _PreviewChatRuntime extends ChatRuntimeController {
  _PreviewChatRuntime(this._initial);

  final ChatRuntimeState _initial;

  @override
  ChatRuntimeState build() => _initial;
}

class _PreviewFileOpener extends ChatFileOpener {
  @override
  Future<bool> open(String path, {String? directory}) async => true;
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  for (final brightness in Brightness.values) {
    testWidgets('capsule session & overview popovers ${brightness.name}', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      // 测试环境默认 `debugDisableShadows = true`，会把浮层阴影画成硬边灰条。
      // 预览要按真机效果看，临时打开真实阴影（结束时恢复，避免测试不变量报错）。
      final previousShadows = debugDisableShadows;
      debugDisableShadows = false;
      try {
        const mainSessionId = 'session-baff1603-5a7e-4f2b-9c1d-000000000000';
        const childSession = ShellWorkSession(
          id: 'session-child',
          title: '子会话：清理构建缓存',
          workspace: 'runtime/workspaces/session-child',
          agent: true,
          running: true,
          hasConversation: true,
        );
        const peerSession = ShellWorkSession(
          id: 'session-peer',
          title: '同级会话：接口评审',
          workspace: 'runtime/workspaces/session-peer',
          hasConversation: true,
        );
        const mainSession = ShellWorkSession(
          id: mainSessionId,
          title: '磁盘空间不足排查',
          workspace: 'runtime/workspaces/disk',
          children: [childSession],
          hasConversation: true,
        );

        final shellController = _PreviewShellController(
          (base) => base.copyWith(
            projects: const [],
            workSessions: const [mainSession, peerSession],
            tabs: const [
              ShellTab(
                id: 'tab-disk',
                kind: ShellTabKind.session,
                title: '磁盘空间不足排查',
                sessionId: mainSessionId,
                hasConversation: true,
              ),
            ],
            activeTabId: 'tab-disk',
          ),
        );

        final reducer = AcpReducer();
        reducer.apply(mainSessionId, {
          'sessionUpdate': 'session_info_update',
          'cwd': r'C:\work\dwo',
        });
        reducer.apply(mainSessionId, {
          'sessionUpdate': 'terminal_update',
          'terminalId': 'task-bg-1',
          'command': 'cargo test --workspace',
          'summary': '全量回归测试',
          'detachedBackground': true,
          'output': {
            'data': base64Encode(utf8.encode('running 97 tests\ntest ok\n')),
          },
        });
        reducer.apply(mainSessionId, {
          'sessionUpdate': 'tool_call_update',
          'toolCallId': 'run-1',
          'title': 'run_task',
          'status': 'completed',
          'rawInput': {
            'command': 'cargo test --workspace',
            'summary': '全量回归测试',
          },
          'rawOutput': {'task_id': 'task-bg-1', 'status': 'running'},
        });
        reducer.apply(mainSessionId, {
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
            question: '磁盘空间不足排查',
            blocks: [
              ShellChatToolGroup([
                ShellChatEdit(
                  path: r'C:\work\dwo\lib\cache.dart',
                  diff: [
                    ShellChatDiffLine(
                      ShellChatDiffKind.added,
                      'final cleaned = true;',
                      newLine: 1,
                    ),
                    ShellChatDiffLine(
                      ShellChatDiffKind.removed,
                      'final cached = true;',
                      oldLine: 1,
                    ),
                  ],
                ),
                ShellChatEdit(
                  path: r'C:\work\dwo\lib\ui.dart',
                  diff: [
                    ShellChatDiffLine(
                      ShellChatDiffKind.added,
                      'final compact = true;',
                      newLine: 1,
                    ),
                  ],
                ),
              ]),
              ShellChatParagraph('已完成磁盘空间排查。'),
            ],
          ),
        ];

        final runtime = _PreviewChatRuntime(
          ChatRuntimeState(
            sessions: {mainSessionId: reducer.session(mainSessionId)},
            connected: true,
          ),
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              ...guiFixtures(
                controller: () => shellController,
                conversation: conversation,
              ),
              daemonConnectionProvider.overrideWithValue(
                scriptedRepository({}, local: true).connection,
              ),
              chatRuntimeProvider.overrideWith(() => runtime),
              chatFileOpenerProvider.overrideWithValue(_PreviewFileOpener()),
            ],
            child: RepaintBoundary(
              key: const ValueKey('capsule-preview'),
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: dwoMaterialTheme(brightness)
                    .copyWith(platform: TargetPlatform.windows),
                home: const Scaffold(
                  body: Column(
                    children: [
                      ShellTitlebar(),
                      Expanded(child: ChatSurface(conversation: conversation)),
                    ],
                  ),
                ),
                builder: (context, child) =>
                    Material(type: MaterialType.transparency, child: child),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // The whole selected tab opens the menu. The bubble stays unfilled.
        await tester.tap(
          find.descendant(
            of: find.byType(ShellTabView),
            matching: find.text(mainSession.title),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('session-details-popover')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await expectLater(
          find.byKey(const ValueKey('capsule-preview')),
          matchesGoldenFile(
            'goldens/capsule_session_popover_${brightness.name}.png',
          ),
        );

        await tester.tap(
          find.byKey(const ValueKey('session-details-button:tab-disk')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('capsule-overview-btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));
        expect(
          find.byKey(const ValueKey('capsule-overview-popover')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await expectLater(
          find.byKey(const ValueKey('capsule-preview')),
          matchesGoldenFile(
            'goldens/capsule_overview_popover_${brightness.name}.png',
          ),
        );

        // 从标签页的会话详情打开查找条。
        await tester.tap(
          find.byKey(const ValueKey('session-details-button:tab-disk')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('会话内查找'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byKey(const ValueKey('chat-find-bar')), findsOneWidget);
        expect(tester.takeException(), isNull);
        await expectLater(
          find.byKey(const ValueKey('capsule-preview')),
          matchesGoldenFile('goldens/capsule_find_bar_${brightness.name}.png'),
        );
        await tester.tap(find.byKey(const ValueKey('chat-trajectory-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            const ValueKey(r'turn-change-open:C:\work\dwo\lib\cache.dart'),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('trajectory-detail')), findsOneWidget);
        expect(find.byType(TextField).hitTestable(), findsOneWidget);
        await expectLater(
          find.byKey(const ValueKey('capsule-preview')),
          matchesGoldenFile(
            'goldens/trajectory_composer_${brightness.name}.png',
          ),
        );
      } finally {
        debugDisableShadows = previousShadows;
      }
    });
  }
}
