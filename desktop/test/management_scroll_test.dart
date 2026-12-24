import 'package:dwo_desktop/design/components/dwo_model_menu_list.dart';
import 'package:dwo_desktop/design/components/dwo_popup.dart';
import 'package:dwo_desktop/design/components/dwo_scroll_page.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/board/widget/board_sessions.dart';
import 'package:dwo_desktop/features/channels/dialog/channel_detail_dialog.dart';
import 'package:dwo_desktop/features/channels/model/channel_models.dart';
import 'package:dwo_desktop/features/channels/state/channels_controller.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/page/settings_page.dart';
import 'package:dwo_desktop/features/settings/state/management_state.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/shell_work_surface.dart';
import 'package:dwo_desktop/features/tasks/page/tasks_page.dart';
import 'package:dwo_desktop/features/tasks/state/tasks_controller.dart';
import 'package:dwo_desktop/features/tools/model/hooks_models.dart';
import 'package:dwo_desktop/features/tools/model/tools_models.dart';
import 'package:dwo_desktop/features/tools/page/tools_page.dart';
import 'package:dwo_desktop/features/tools/state/tools_controller.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/management_fixtures.dart';
import 'support/shell_fixtures.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  const count = 500;
  Future<void> mount(
    WidgetTester tester,
    Widget page,
    List<Override> overrides,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1100, 740);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.light),
          home: Material(child: page),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('管理页不订阅后台对话，回到聊天时恢复读取', (tester) async {
    var reads = 0;
    final container = ProviderContainer(
      overrides: [
        ...managementGuiFixtureOverrides,
        activeChatProvider.overrideWith((ref) {
          reads++;
          return null;
        }),
      ],
    );
    addTearDown(container.dispose);
    final shell = container.read(shellControllerProvider.notifier);
    shell.toggleNav(ShellNav.channels);
    await mount(
      tester,
      UncontrolledProviderScope(
        container: container,
        child: const ShellWorkSurface(),
      ),
      const [],
    );
    for (final nav in [ShellNav.tools, ShellNav.tasks, ShellNav.channels]) {
      shell.toggleNav(nav);
      await tester.pumpAndSettle();
      container.invalidate(activeChatProvider);
      await tester.pumpAndSettle();
      expect(reads, 0);
    }
    shell.toggleNav(ShellNav.channels);
    await tester.pumpAndSettle();
    expect(reads, greaterThan(0));
    shell.openSettings(SettingsSection.providers);
    await tester.pumpAndSettle();
    final previous = reads;
    container.invalidate(activeChatProvider);
    await tester.pumpAndSettle();
    expect(reads, previous);
  });

  testWidgets('模型菜单直接滚到远处的当前项，支持顶部操作和重新选择', (tester) async {
    String? chosen;
    final menu = DwoModelMenuList(
      groups: [
        (
          label: 'Models',
          entries: List.generate(count, (i) => ('id-$i', 'row-$i')),
        ),
      ],
      selected: 'id-420',
      onSelect: (id) => chosen = id,
      empty: const DwoPopupItem(title: 'empty'),
      actions: const [
        [DwoPopupItem(title: 'custom'), DwoPopupItem(title: 'preset')],
      ],
    );
    await mount(
      tester,
      Center(child: SizedBox(width: 240, height: 190, child: menu)),
      const [],
    );
    final current = find.text('row-420');
    expect(
      tester.getCenter(current).dy,
      closeTo(tester.getCenter(find.byType(DwoModelMenuList)).dy, 2),
    );
    expect(
      find.byType(DwoPopupItem, skipOffstage: false).evaluate().length,
      lessThan(30),
    );
    await tester.tap(find.text('row-421'));
    expect(chosen, 'id-421');
    Scrollable.of(tester.element(current)).position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.text('custom').hitTestable(), findsOneWidget);
    expect(find.text('row-0').hitTestable(), findsOneWidget);
  });

  // Count mounted rows including offscreen ones. A visibility-only check also
  // passes if a giant Column is mounted behind a viewport clip.
  Future<void> checkWindow(WidgetTester tester) async {
    final mounted = find.textContaining(
      RegExp(r'^row-\d+$'),
      skipOffstage: false,
    );
    expect(find.text('row-0'), findsOneWidget);
    final position = Scrollable.of(tester.element(find.text('row-0'))).position;
    final initial = mounted.evaluate().length;
    expect(initial, inInclusiveRange(1, 30));
    expect(position.maxScrollExtent, greaterThan(20000));
    // The mouse crosses different hover targets even when it stays still.
    final point = tester.getCenter(find.text('row-2'));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: point);
    await mouse.moveTo(point);
    for (var i = 0; i < 6; i++) {
      await tester.sendEventToBinding(
        PointerScrollEvent(position: point, scrollDelta: const Offset(0, 64)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    await mouse.removePointer();
    await tester.pumpAndSettle();
    expect(position.pixels, 6 * 64);
    expect(mounted.evaluate().length, inInclusiveRange(1, 30));
    position.jumpTo(position.maxScrollExtent / 2);
    await tester.pumpAndSettle();
    expect(mounted.evaluate().length, inInclusiveRange(1, 30));
    expect(find.text('row-0', skipOffstage: false), findsNothing);
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('row-499'), findsOneWidget);
    expect(mounted.evaluate().length, inInclusiveRange(1, 30));
    position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.text('row-0'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }

  testWidgets('定制 · 技能按视口创建，折叠和搜索后仍可滚到末尾', (tester) async {
    final tools = ToolsState(
      skills: List.generate(
        count,
        (i) => ToolsSkill(name: 'row-$i', description: 'desc', content: ''),
      ),
      query: '',
      selectedName: null,
    );
    await mount(
      tester,
      ToolsPage(onAddSkill: () {}),
      managementGuiFixtures(tools: tools),
    );
    await checkWindow(tester);
    await tester.tap(find.text('已安装'));
    await tester.pumpAndSettle();
    expect(find.text('row-0', skipOffstage: false), findsNothing);
    await tester.tap(find.text('已安装'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'ROW-499');
    await tester.pumpAndSettle();
    expect(find.text('row-499'), findsOneWidget);
    expect(find.text('row-0'), findsNothing);
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    await checkWindow(tester);
  });

  testWidgets('定制 · Hooks 长分组只挂载视口和缓存中的行', (tester) async {
    final hooks = HooksState(
      hooks: List.generate(
        count,
        (i) => HookItem(
          id: 'id-$i',
          event: 'PreToolUse',
          scope: 'global',
          sourcePath: 'hooks.json',
          handlerType: 'command',
          summary: 'row-$i',
          timeoutSecs: 60,
          isAsync: false,
          enabled: true,
          trustStatus: 'trusted',
        ),
      ),
    );
    await mount(
      tester,
      ToolsPage(onAddSkill: () {}, initialTab: CustomizationTab.hooks),
      managementGuiFixtures(hooks: hooks),
    );
    await checkWindow(tester);
  });

  testWidgets('设置 · 供应商长列表支持跳转和过滤', (tester) async {
    final snapshot = SettingsSnapshot(
      providers: List.generate(
        count,
        (i) => ProviderEntry(
          id: 'p-$i',
          label: 'row-$i',
          baseUrl: 'https://example.org',
          modelCount: 0,
        ),
      ),
    );
    await mount(
      tester,
      const SettingsPage(section: SettingsSection.providers),
      managementGuiFixtures(
        settings: () => FixtureSettingsController(fixture: snapshot),
      ),
    );
    await checkWindow(tester);
    await tester.enterText(
      find.byKey(const ValueKey('providers-search')),
      'ROW-499',
    );
    await tester.pumpAndSettle();
    expect(find.text('row-499'), findsOneWidget);
    expect(find.text('row-0'), findsNothing);
  });

  testWidgets('频道 · 多账号详情可滚到最后一个账号和设置区', (tester) async {
    final channels = ChannelsState(
      entries: [
        ChannelEntry(
          kind: ChannelKind.weixin,
          connected: true,
          accounts: List.generate(
            count,
            (i) => ChannelAccount(id: 'id-$i', userId: 'row-$i'),
          ),
        ),
      ],
    );
    await mount(
      tester,
      Center(
        child: ChannelDetailDialog(
          kind: ChannelKind.weixin,
          onBind: () {},
          onClose: () {},
        ),
      ),
      managementGuiFixtures(channels: channels),
    );
    await checkWindow(tester);
  });

  testWidgets('项目 · 会话列表跳转后释放屏幕外的行', (tester) async {
    final project = ShellProject(
      id: 'p',
      name: 'Project',
      sections: [
        ShellSection(
          id: 's',
          name: 'Section',
          color: Colors.blue,
          sessions: List.generate(
            count,
            (i) => ShellSession(
              id: 'id-$i',
              title: 'row-$i',
              finishedAgo: const Duration(minutes: 3),
            ),
          ),
        ),
      ],
    );
    await mount(
      tester,
      DwoScrollPage(slivers: [BoardSessions(project: project, asSliver: true)]),
      shellFixtureOverrides,
    );
    await checkWindow(tester);
  });

  testWidgets('任务 · 同一项目的大量任务按需挂载', (tester) async {
    final job = managementTasksFixture.jobs.first;
    final tasks = managementTasksFixture.copyWith(
      jobs: List.generate(count, (i) => job.copyWith(name: 'row-$i')),
      runs: const [],
    );
    await mount(tester, const TasksPage(), [
      ...shellFixtureOverrides,
      tasksControllerProvider.overrideWith(
        () => TasksController(fixture: tasks),
      ),
      managementFixtureProvider.overrideWithValue(managementCommandFixture),
    ]);
    await checkWindow(tester);
  });
}
