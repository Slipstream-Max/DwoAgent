import 'package:dwo_desktop/app.dart';
import 'package:dwo_desktop/app_shell/client_platform.dart';
import 'package:dwo_desktop/design/components/dwo_scroll_fade.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_colors.dart';
import 'package:dwo_desktop/features/connection/data/connection_probe.dart';
import 'package:dwo_desktop/features/connection/data/device_pairing.dart';
import 'package:dwo_desktop/features/connection/model/connection_profile.dart';
import 'package:dwo_desktop/features/connection/state/connection_controller.dart';
import 'package:dwo_desktop/features/mobile/mobile_settings.dart';
import 'package:dwo_desktop/features/mobile/mobile_sidebar.dart';
import 'package:dwo_desktop/features/mobile/mobile_tokens.dart';
import 'package:dwo_desktop/features/settings/model/storage_models.dart';
import 'package:dwo_desktop/features/settings/model/usage_models.dart';
import 'package:dwo_desktop/features/settings/state/archived_sessions.dart';
import 'package:dwo_desktop/features/settings/state/storage_controller.dart';
import 'package:dwo_desktop/features/settings/state/usage_controller.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart';

class _EmptyConnections extends ConnectionController {
  @override
  Future<ConnectionState> build() async => const ConnectionState();
}

class _ConnectedHosts extends ConnectionController {
  static const host = ConnectionProfile(
    id: 'home',
    name: '家里的台式机',
    address: 'wss://192.168.1.12:8765',
  );
  static const studio = ConnectionProfile(
    id: 'studio',
    name: '工作室的电脑',
    address: 'wss://studio.example.com:8765',
  );

  @override
  Future<ConnectionState> build() async =>
      const ConnectionState(connections: [host, studio]);

  @override
  Future<ProbeResult> connect(ConnectionProfile profile) async {
    state = AsyncData(state.requireValue.copyWith(activeId: profile.id));
    return const ProbeResult.success(Duration.zero);
  }
}

void main() {
  test('dwoMaterialTheme binds DwoColors to ColorScheme without M3 purple', () {
    for (final (brightness, dwo) in const [
      (Brightness.light, DwoColors.light),
      (Brightness.dark, DwoColors.dark),
    ]) {
      final theme = dwoMaterialTheme(brightness);
      expect(theme.colorScheme.primary, dwo.composerActionActive);
      expect(theme.colorScheme.secondary, dwo.accent);
      expect(theme.colorScheme.surface, dwo.surface);
      expect(theme.colorScheme.surfaceTint, Colors.transparent);
      expect(theme.colorScheme.primary, isNot(const Color(0xFF6750A4)));
    }
  });

  testWidgets(
    'first-time mobile onboarding opens direct link pairing sheet without intermediate form',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final container = ProviderContainer(
        overrides: [
          ...guiFixtureOverrides,
          mobileClientProvider.overrideWithValue(true),
          connectionControllerProvider.overrideWith(_EmptyConnections.new),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(container: container, child: const DwoApp()),
      );
      await tester.pumpAndSettle();

      expect(find.text('DwoAgent'), findsNothing);
      expect(find.text('连接你的电脑'), findsOneWidget);
      expect(find.text('扫描配对二维码'), findsOneWidget);
      expect(find.text('从相册识别'), findsOneWidget);
      expect(find.text('粘贴邀请链接'), findsOneWidget);

      // Tapping "粘贴邀请链接" opens the rounded bottom sheet directly — never the old full-screen "连接设备" form
      await tester.tap(find.byKey(const ValueKey('mobile-onboarding-link')));
      await tester.pumpAndSettle();

      expect(find.text('连接设备'), findsNothing);
      expect(
        find.byKey(const ValueKey('mobile-pairing-link-input')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('mobile-pairing-submit')),
        findsOneWidget,
      );

      // Pasting/entering a valid invite shows live host preview & enables submit
      final invite = DeviceInvite(
        hostId: '12345678-1234-1234-1234-1234567890ab',
        name: '家里的台式机',
        token: 'a' * 43,
        routes: [Uri.parse('wss://studio.example.com:8765/')],
        expires: DateTime.now().add(const Duration(minutes: 5)),
      );
      await tester.enterText(
        find.byKey(const ValueKey('mobile-pairing-link-input')),
        invite.link,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('家里的台式机'), findsOneWidget);
      expect(find.textContaining('邀请有效'), findsOneWidget);

      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mobile composer combines model and effort while keeping policy separate',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final container = ProviderContainer(
        overrides: [
          ...guiFixtureOverrides,
          mobileClientProvider.overrideWithValue(true),
          connectionControllerProvider.overrideWith(_ConnectedHosts.new),
          activeSlashCommandsProvider.overrideWithValue([
            {'name': 'status', 'description': 'Current status'},
            {'name': 'skill review', 'description': 'Review source'},
          ]),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(container: container, child: const DwoApp()),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('mobile-session-s-implement')),
      );
      await tester.pumpAndSettle();
      final policyFinder = find.byKey(const ValueKey('mobile-composer-policy'));
      final micFinder = find.byKey(const ValueKey('composer-mic'));
      final attachFinder = find.byKey(const ValueKey('mobile-composer-attach'));

      expect(policyFinder, findsOneWidget);
      expect(micFinder, findsOneWidget);
      expect(attachFinder, findsOneWidget);

      final policyY = tester.getCenter(policyFinder).dy;
      final micX = tester.getCenter(micFinder).dx;
      final attachX = tester.getCenter(attachFinder).dx;
      expect(policyY, greaterThan(tester.getCenter(micFinder).dy));
      expect(attachX, lessThan(micX));

      // Tapping Policy opens native bottom sheet and switches policy
      await tester.tap(policyFinder);
      await tester.pumpAndSettle();
      expect(find.text('权限策略'), findsOneWidget);
      await tester.tap(find.text('确认').last);
      await tester.pumpAndSettle();
      expect(
        container.read(shellControllerProvider).policy,
        ShellPolicy.confirm,
      );

      // Slash commands share the attachment menu.
      await tester.tap(attachFinder);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer-add-file')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('composer-slash')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField).first).controller?.text,
        contains('/'),
      );
      expect(find.text('引用'), findsOneWidget);
      expect(find.text('状态'), findsOneWidget);
      expect(find.text('技能'), findsOneWidget);
      await tester.tap(find.text('技能'));
      await tester.pumpAndSettle();
      expect(find.text('review'), findsOneWidget);

      // Model and effort stay in one draft until Done. Policy stays separate.
      await tester.enterText(find.byType(TextField).first, '');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('mobile-composer-effort')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('mobile-chat-model-trigger')));
      await tester.pumpAndSettle();
      expect(find.text('模型与推理'), findsOneWidget);
      expect(find.text('权限策略'), findsNothing);
      expect(find.text('推理强度'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'DeepSeek');
      await tester.pumpAndSettle();
      await tester.tap(find.text('DeepSeek V4 Pro'));
      await tester.pumpAndSettle();
      expect(find.text('推理强度'), findsOneWidget);
      expect(find.text('权限策略'), findsNothing);
      await tester.tap(find.text('High').last);
      await tester.pumpAndSettle();
      expect(container.read(shellControllerProvider).model, 'GPT 5.6 Sol');
      await tester.tap(find.byKey(const ValueKey('mobile-model-apply')));
      await tester.pumpAndSettle();
      expect(container.read(shellControllerProvider).model, 'DeepSeek V4 Pro');
      expect(
        container.read(shellControllerProvider).reasoning,
        ShellReasoning.high,
      );
      expect(
        container.read(shellControllerProvider).policy,
        ShellPolicy.confirm,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mobile home supports dock drag, project search, host settings and feature pages',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final container = ProviderContainer(
        overrides: [
          ...guiFixtureOverrides,
          mobileClientProvider.overrideWithValue(true),
          connectionControllerProvider.overrideWith(_ConnectedHosts.new),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(container: container, child: const DwoApp()),
      );
      await tester.pumpAndSettle();

      Finder key(String id) => find.byKey(ValueKey(id));
      Future<void> tap(Finder f) async {
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      // The strip can be dragged in either direction without changing host.
      expect(key('mobile-home-inbox'), findsOneWidget);
      await tester.drag(key('mobile-home-inbox'), const Offset(188, 0));
      await tester.pumpAndSettle();
      expect(find.text('暂无会话'), findsOneWidget);
      expect(key('mobile-session-s-implement'), findsNothing);
      expect(key('mobile-session-s-prototype'), findsNothing);
      await tap(key('mobile-home-inbox'));
      expect(find.text('运行中'), findsOneWidget);
      expect(find.text('已完成'), findsOneWidget);
      expect(find.text('更久远'), findsNothing);
      expect(key('mobile-session-s-prototype'), findsOneWidget);

      // Search only the current computer's projects, then reveal a selected tree.
      await tap(key('mobile-sidebar-search'));
      expect(find.text('搜索项目'), findsOneWidget);
      expect(find.text('快捷操作'), findsNothing);
      await tester.enterText(find.byType(TextField), 'Implement desktop shell');
      await tester.pumpAndSettle();
      expect(find.text('没有找到项目'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'DWOAGENT');
      await tester.pumpAndSettle();
      await tap(find.text('dwoagent').last);
      expect(key('mobile-project-dwoagent'), findsOneWidget);
      expect(key('mobile-session-s-implement'), findsOneWidget);

      await tap(key('mobile-sidebar-host'));
      expect(find.text('切换电脑'), findsOneWidget);
      expect(find.text('全部设备'), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byType(MobilePrimaryButton), findsOneWidget);
      await tap(key('mobile-sidebar-settings'));

      // Feature pages are grouped under the current computer in settings.
      for (final (entry, heading) in [
        ('定制', '搜索技能…'),
        ('频道', '频道'),
        ('规划任务', '规划任务'),
      ]) {
        await tap(find.text(entry));
        expect(find.text(heading), findsOneWidget);
        await tap(find.byTooltip('返回'));
      }
      await tap(find.byTooltip('返回'));
      await tap(find.byTooltip('看板').first);
      expect(find.text('看板'), findsOneWidget);
      expect(find.text('规则'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mobile layered settings renders usage and Liquid Glass storage without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      const mockStorage = StorageSummary(
        profileRoot: '/home/user/.dwo',
        totalBytes: 1280 * 1024 * 1024,
        categories: StorageCategories(
          sessionsBytes: 612 * 1024 * 1024,
          workspacesBytes: 418 * 1024 * 1024,
          skillsBytes: 124 * 1024 * 1024,
          attachmentsBytes: 84 * 1024 * 1024,
          logsBytes: 42 * 1024 * 1024,
        ),
        database: StorageDatabaseInfo(
          bytes: 612 * 1024 * 1024,
          freelistBytes: 94 * 1024 * 1024,
          pageSize: 4096,
          pageCount: 156672,
          freelistCount: 24064,
        ),
        logs: StorageLogsInfo(fileCount: 12, bytes: 42 * 1024 * 1024),
        sessions: [],
        workspaces: [],
        skills: [],
      );

      final container = ProviderContainer(
        overrides: [
          ...guiFixtureOverrides,
          mobileClientProvider.overrideWithValue(true),
          connectionControllerProvider.overrideWith(_ConnectedHosts.new),
          storageSummaryProvider.overrideWith((_) async => mockStorage),
          archivedSessionsProvider.overrideWith((_) async => const []),
          usageOverviewProvider.overrideWith(
            (_) async => const UsageSummary(
              range: UsageRange.year1,
              fromDate: '2026-11-01',
              toDate: '2026-11-24',
              selectedDate: null,
              totals: UsageTotals(
                inputTokens: 9800000,
                outputTokens: 2600000,
                cachedTokens: 6700000,
                totalTokens: 12400000,
                requestCount: 1284,
                activeDays: 42,
                streakDays: 18,
              ),
              daily: [
                DailyUsagePoint(
                  date: '2026-11-23',
                  inputTokens: 400000,
                  outputTokens: 120000,
                  cachedTokens: 250000,
                  totalTokens: 520000,
                  requestCount: 42,
                ),
                DailyUsagePoint(
                  date: '2026-11-24',
                  inputTokens: 620000,
                  outputTokens: 180000,
                  cachedTokens: 410000,
                  totalTokens: 800000,
                  requestCount: 58,
                ),
              ],
              dailyModels: [],
              models: [],
              sessions: [],
            ),
          ),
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

      // 设置页列表滑到标题栏下面那一刻在 26px 里溶进页面底色。
      expect(
        find.descendant(
          of: find.byType(MobileSettings),
          matching: find.byType(DwoScrollFade),
        ),
        findsOneWidget,
      );

      expect(find.text('当前电脑'), findsOneWidget);
      expect(find.text('常规'), findsOneWidget);
      expect(find.text('这台手机'), findsNothing);
      expect(find.text('12.4M Tokens'), findsOneWidget);
      expect(find.text('1.25 GB'), findsOneWidget);

      // The current host card opens the same computer picker as home.
      await tester.tap(
        find.byKey(const ValueKey('mobile-settings-current-device')),
      );
      await tester.pumpAndSettle();
      expect(find.text('切换电脑'), findsOneWidget);
      expect(find.byType(OutlinedButton), findsNothing);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byType(MobilePrimaryButton), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();

      // Navigate into Storage Management (Liquid Glass)
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('mobile-settings-storage')),
        200,
      );
      await tester.tap(find.byKey(const ValueKey('mobile-settings-storage')));
      await tester.pumpAndSettle();
      expect(find.text('空间占用'), findsOneWidget);
      expect(find.text('空间维护'), findsOneWidget);
      // Desktop-only Open Profile Dir is hidden on mobile
      expect(find.text('打开 Profile 目录'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();

      // Navigate into Model Usage
      await tester.tap(find.byKey(const ValueKey('mobile-settings-usage')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('usage-refresh')), findsOneWidget);
      expect(find.text('总 Token 消耗'), findsOneWidget);
      expect(find.text('使用热力图'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('tablet viewport (>=720px) keeps sidebar persistently visible', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final container = ProviderContainer(
      overrides: [
        ...guiFixtureOverrides,
        mobileClientProvider.overrideWithValue(true),
        connectionControllerProvider.overrideWith(_ConnectedHosts.new),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const DwoApp()),
    );
    await tester.pumpAndSettle();

    expect(find.byType(MobileSidebar), findsOneWidget);
    expect(find.byKey(const ValueKey('mobile-home-inbox')), findsOneWidget);
    expect(find.byKey(const ValueKey('mobile-chat-back')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('mobile-session-s-implement')));
    await tester.pumpAndSettle();
    expect(find.byType(MobileSidebar), findsOneWidget);
    expect(
      find.byKey(const ValueKey('mobile-session-details')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
