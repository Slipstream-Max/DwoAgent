import 'package:dwo_desktop/app.dart';
import 'package:dwo_desktop/app_shell/client_platform.dart';
import 'package:dwo_desktop/design/components/dwo_scroll_fade.dart';
import 'package:dwo_desktop/features/connection/data/connection_probe.dart';
import 'package:dwo_desktop/features/connection/model/connection_profile.dart';
import 'package:dwo_desktop/features/connection/state/connection_controller.dart';
import 'package:dwo_desktop/features/mobile/mobile_requests.dart';
import 'package:dwo_desktop/features/mobile/mobile_sidebar.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/new_session_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart';

class _MobileConnections extends ConnectionController {
  static const host = ConnectionProfile(id: 'home', name: '家里的台式机');
  static const other = ConnectionProfile(id: 'studio', name: '工作室的电脑');

  @override
  Future<ConnectionState> build() async =>
      const ConnectionState(connections: [host, other]);

  @override
  Future<ProbeResult> connect(ConnectionProfile profile) async {
    state = AsyncData(state.requireValue.copyWith(activeId: profile.id));
    return const ProbeResult.success(Duration.zero);
  }
}

class _MobileSessions extends ShellController {
  _MobileSessions() : super(fixtureMode: true);

  (String, String)? renamed;
  String? archived;

  @override
  void renameSession(String sessionId, String title) {
    renamed = (sessionId, title);
  }

  @override
  void archiveSession(String sessionId) {
    archived = sessionId;
  }
}

class _EmptyHost extends ShellController {
  _EmptyHost() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(projects: const []);
}

class _HistoryHost extends ShellController {
  _HistoryHost() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    pinnedSessionIds: const ['old'],
    projects: const [
      ShellProject(
        id: 'main',
        name: '同名项目',
        expanded: false,
        sections: [
          ShellSection(
            id: 's',
            name: '默认',
            color: Colors.blue,
            expanded: false,
            sessions: [
              ShellSession(
                id: 'old',
                title: '已读历史',
                finishedAgo: Duration(days: 65),
                expanded: false,
                children: [
                  ShellSession(
                    id: 'recent',
                    title: '已读子会话',
                    finishedAgo: Duration(hours: 1),
                  ),
                ],
              ),
              ShellSession(id: 'run', title: '正在验证', running: true),
              ShellSession(id: 'ask', title: '选择方案'),
            ],
          ),
        ],
      ),
      ShellProject(
        id: 'second',
        name: '同名项目',
        sections: [
          ShellSection(
            id: 's2',
            name: '默认',
            color: Colors.blue,
            sessions: [ShellSession(id: 'new', title: '未启动会话')],
          ),
        ],
      ),
    ],
    workSessions: const [
      ShellWorkSession(id: 'work', title: '未分类', workspace: '/tmp'),
      ShellWorkSession(
        id: 'approve',
        title: '需要授权',
        workspace: '/tmp',
        waitingPermission: true,
      ),
    ],
  );
}

void main() {
  testWidgets(
    'inbox combines all projects and unassigned chats by status and recency',
    (tester) async {
      tester.view.physicalSize = const Size(390, 920);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = ProviderContainer(
        overrides: [
          ...guiFixtures(controller: _HistoryHost.new),
          mobileClientProvider.overrideWithValue(true),
          connectionControllerProvider.overrideWith(_MobileConnections.new),
          mobileRequestsProvider.overrideWithValue(const {
            'ask': (
              permission: null,
              question: AcpQuestionnaire('q1', 'ask', {
                'questions': [
                  {'question': '下一步怎么做？'},
                ],
              }),
            ),
          }),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(container: container, child: const DwoApp()),
      );
      await tester.pumpAndSettle();

      Finder key(String id) => find.byKey(ValueKey(id));
      Finder row(String id) => key('mobile-session-$id');
      final order = [
        find.text('待处理'),
        find.text('运行中'),
        row('run'),
        find.text('已完成'),
        row('recent'),
        row('old'),
      ];
      for (final finder in order) {
        expect(finder, findsOneWidget);
      }
      final offsets = order.map((f) => tester.getTopLeft(f).dy).toList();
      expect(offsets, orderedEquals([...offsets]..sort()));
      for (final id in ['ask', 'approve']) {
        expect(row(id), findsOneWidget);
        final y = tester.getTopLeft(row(id)).dy;
        expect(y, greaterThan(offsets.first));
        expect(y, lessThan(offsets[1]));
      }
      // Older, pinned and untimed rows all stay in the completed section.
      for (final id in ['new', 'work']) {
        expect(row(id), findsOneWidget);
        expect(tester.getTopLeft(row(id)).dy, greaterThan(offsets.last));
      }
      expect(find.text('等待批准'), findsOneWidget);
      expect(find.text('等待回答'), findsOneWidget);
      expect(
        find.descendant(of: row('ask'), matching: find.text('下一步怎么做？')),
        findsOneWidget,
      );
      expect(key('mobile-inbox-island'), findsNothing);
      expect(key('mobile-inbox-project-main'), findsNothing);
      expect(key('mobile-inbox-project-second'), findsNothing);
      expect(find.text('其他会话'), findsNothing);
      expect(find.text('置顶'), findsNothing);
      expect(find.text('更久远'), findsNothing);
      final inboxHeight = tester.getSize(row('recent')).height;

      await tester.tap(key('mobile-home-sessions'));
      await tester.pumpAndSettle();
      expect(row('work'), findsOneWidget);
      expect(row('approve'), findsOneWidget);
      final workHeight = tester.getSize(row('work')).height;
      expect(workHeight, lessThan(inboxHeight));
      expect(
        find.descendant(of: row('work'), matching: find.byType(Text)),
        findsOneWidget,
      );
      for (final label in ['今天', '更早', '置顶', '待处理', '运行中', '已完成']) {
        expect(find.text(label), findsNothing);
      }
      for (final id in ['ask', 'run', 'old', 'recent', 'new']) {
        expect(row(id), findsNothing);
      }
      await tester.tap(key('mobile-home-projects'));
      await tester.pumpAndSettle();
      expect(key('mobile-project-main'), findsOneWidget);
      expect(key('mobile-project-second'), findsOneWidget);
      expect(tester.getSize(row('new')).height, workHeight);
      expect(row('work'), findsNothing);
      expect(row('approve'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'phone home keeps drafts, supports pin and rename in details and archives across tabs',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final sessions = _MobileSessions();
      final container = ProviderContainer(
        overrides: [
          ...guiFixtures(controller: () => sessions),
          mobileClientProvider.overrideWithValue(true),
          connectionControllerProvider.overrideWith(_MobileConnections.new),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(container: container, child: const DwoApp()),
      );
      await tester.pumpAndSettle();

      Finder key(String id) => find.byKey(ValueKey(id));
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      expect(find.byType(TextField), findsNothing);
      expect(sessions.mobileHomeVisible, isTrue);
      expect(find.text('运行中'), findsOneWidget);
      expect(find.text('已完成'), findsOneWidget);
      expect(find.text('更久远'), findsNothing);
      expect(key('session-unread-dot:s-prototype'), findsOneWidget);
      final completed = [
        for (final id in ['s-prototype', 's-verify', 's-audit'])
          tester.getTopLeft(key('mobile-session-$id')).dy,
      ];
      expect(completed, orderedEquals([...completed]..sort()));
      expect(find.text('更早'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(MobileSidebar),
          matching: find.byType(DwoScrollFade),
        ),
        findsOneWidget,
      );

      final session = key('mobile-session-s-implement');
      final child = key('mobile-session-s-verify');
      final archive = key('mobile-archive-confirm');
      Future<void> cancelArchive() async {
        await tester.longPress(session);
        await tester.pumpAndSettle();
        expect(archive, findsOneWidget);
        expect(find.text('置顶'), findsNothing);
        await tap(find.text('取消'));
        expect(sessions.archived, isNull);
      }

      await cancelArchive();
      await tap(key('mobile-home-projects'));
      expect(child, findsOneWidget);
      await tap(find.byTooltip('收起子会话').first);
      expect(child, findsNothing);
      await tap(find.byTooltip('展开子会话').first);
      expect(child, findsOneWidget);
      await cancelArchive();
      await tap(session);
      expect(sessions.mobileHomeVisible, isFalse);
      expect(find.byType(MobileSidebar), findsNothing);
      final composer = find.byType(TextField).first;
      await tester.enterText(composer, 'draft');

      // Title editing and pinning now live in the conversation details.
      final details = key('mobile-session-details');
      await tap(details);
      await tap(find.byTooltip('修改标题'));
      await tester.enterText(key('mobile-title-editor'), '手机上的标题');
      await tap(find.byTooltip('保存'));
      expect(sessions.renamed, ('s-implement', '手机上的标题'));
      await tap(find.text('置顶'));
      await tap(key('mobile-chat-back'));
      expect(sessions.mobileHomeVisible, isTrue);
      await tap(key('mobile-home-sessions'));
      expect(session, findsNothing);
      expect(child, findsNothing);
      expect(container.read(shellControllerProvider).pinnedSessionIds, [
        's-implement',
      ]);
      await tap(key('mobile-home-inbox'));
      expect(find.text('置顶'), findsNothing);
      expect(session, findsOneWidget);
      await tap(session);
      expect(tester.widget<TextField>(composer).controller?.text, 'draft');
      await tap(details);
      await tap(find.text('取消置顶'));
      expect(container.read(shellControllerProvider).pinnedSessionIds, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(sessions.mobileHomeVisible, isTrue);
      expect(find.text('运行中'), findsOneWidget);

      await tester.longPress(session);
      await tester.pumpAndSettle();
      await tap(archive);
      expect(sessions.archived, 's-implement');
      expect(find.byType(MobileSidebar), findsOneWidget);
    },
  );

  testWidgets(
    'empty computer supports a temporary topic and adding a project from the dock',
    (tester) async {
      tester.view.physicalSize = const Size(350, 750);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = ProviderContainer(
        overrides: [
          ...guiFixtures(controller: _EmptyHost.new),
          mobileClientProvider.overrideWithValue(true),
          connectionControllerProvider.overrideWith(_MobileConnections.new),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(container: container, child: const DwoApp()),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String key) async {
        await tester.tap(find.byKey(ValueKey(key)));
        await tester.pumpAndSettle();
      }

      expect(find.text('暂无会话'), findsOneWidget);
      await tap('mobile-home-create');
      await tap('mobile-create-topic');
      expect(container.read(newSessionProjectProvider), isEmpty);
      expect(
        container.read(shellControllerProvider).activeTab?.kind,
        ShellTabKind.newSession,
      );
      await tap('mobile-chat-back');
      await tap('mobile-home-projects');
      expect(find.text('暂无项目'), findsOneWidget);
      await tap('mobile-home-create');
      await tap('mobile-create-project');
      expect(find.text('项目名称'), findsOneWidget);
      expect(find.text('电脑上的目录'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('暂无项目'), findsOneWidget);
      await tester.tap(find.byTooltip('新建项目'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(container.read(shellControllerProvider).dialog, isNull);
      await tap('mobile-home-create');
      await tap('mobile-create-project');
      await tester.enterText(find.byType(TextField).first, '手机工作区');
      tester.view.viewInsets = const FakeViewPadding(bottom: 328);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '/tmp/workspace');
      expect(tester.getBottomLeft(find.text('创建项目')).dy, lessThan(750 - 328));
      await tester.tap(find.text('创建项目'));
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      final project = container.read(shellControllerProvider).projects.single;
      expect(project.name, '手机工作区');
      expect(find.text(project.name), findsOneWidget);
      await tester.tap(find.byTooltip('新建话题').first);
      await tester.pumpAndSettle();
      expect(container.read(newSessionProjectProvider), project.name);
      expect(find.byKey(const ValueKey('mobile-chat-back')), findsOneWidget);
    },
  );

  testWidgets(
    'phone settings has one host entry and management lives in the switcher',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final container = ProviderContainer(
        overrides: [
          ...guiFixtureOverrides,
          mobileClientProvider.overrideWithValue(true),
          connectionControllerProvider.overrideWith(_MobileConnections.new),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(container: container, child: const DwoApp()),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('mobile-sidebar-host')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mobile-sidebar-settings')));
      await tester.pumpAndSettle();

      final current = find.byKey(
        const ValueKey('mobile-settings-current-device'),
      );
      expect(find.text('家里的台式机'), findsOneWidget);
      expect(find.text('管理电脑'), findsOneWidget);
      await tester.tap(current);
      await tester.pumpAndSettle();
      expect(find.text('切换电脑'), findsOneWidget);
      await tester.tap(find.text('管理电脑').last);
      await tester.pumpAndSettle();
      expect(find.text('添加电脑'), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      await tester.tap(current);
      await tester.pumpAndSettle();
      await tester.tap(find.text('工作室的电脑'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: current, matching: find.text('工作室的电脑')),
        findsOneWidget,
      );
    },
  );
}
