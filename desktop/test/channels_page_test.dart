import 'package:dwo_desktop/app_shell/toast.dart';
import 'package:dwo_desktop/daemon/daemon_repository.dart';
import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/design/components/dwo_switch.dart';
import 'package:dwo_desktop/design/components/dwo_step_spinner.dart';
import 'package:dwo_desktop/design/components/dwo_qr_code.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_colors.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/channels/model/channel_models.dart';
import 'package:dwo_desktop/features/channels/dialog/channel_detail_dialog.dart';
import 'package:dwo_desktop/features/channels/dialog/channel_account_name_dialog.dart';
import 'package:dwo_desktop/features/channels/page/channels_page.dart';
import 'package:dwo_desktop/features/channels/state/channels_controller.dart';
import 'package:dwo_desktop/features/settings/state/management_state.dart';
import 'package:dwo_desktop/features/channels/dialog/bind_channel_dialog.dart';
import 'package:dwo_desktop/design/components/dwo_dialog_shell.dart';
import 'package:dwo_desktop/features/channels/dialog/telegram_bind_dialog.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';
import 'package:zxing_lib/qrcode.dart' as zxing;

import 'support/dwo_fonts.dart';
import 'support/management_fixtures.dart';
import 'support/scripted_repository.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  late ProviderContainer container;
  addTearDownContainer() => addTearDown(container.dispose);

  Future<void> pumpShell(
    WidgetTester tester, {
    List<Override> extra = const [],
    ChannelsState? channels,
  }) async {
    container = ProviderContainer(
      overrides: [
        ...managementGuiFixtures(channels: channels),
        ...extra,
      ],
    );
    addTearDownContainer();

    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const ShellPage(),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// 侧栏那颗 `Channels`（页面上还有个 `Channels` 大标题，查找限定在侧栏里）。
  Finder navChannels() =>
      find.descendant(of: find.byType(ShellSidebar), matching: find.text('频道'));

  Future<void> openChannels(WidgetTester tester) async {
    await tester.tap(navChannels());
    await tester.pumpAndSettle();
  }

  /// 详情弹窗里的东西：列表还在底下，`绑定` 这类词会同时命中卡片。
  Finder inDetail(Finder matching) =>
      find.descendant(of: find.byType(ChannelDetailDialog), matching: matching);

  /// 关掉详情路由（点弹窗右上角 ✕）。
  Future<void> closeDetail(WidgetTester tester) async {
    await tester.tap(inDetail(find.byIcon(FLucideIcons.x)));
    await tester.pumpAndSettle();
  }

  ChannelsState state() => container.read(channelsControllerProvider);

  const allChannels = ChannelsState(
    entries: [
      ...channelsMock,
      ChannelEntry(kind: ChannelKind.discord, connected: false),
      ChannelEntry(kind: ChannelKind.wecom, connected: false),
    ],
  );

  testWidgets('频道页：侧栏点进来列出六个频道，列表卡不放总开关，未绑定显示「绑定」', (tester) async {
    await pumpShell(tester, channels: allChannels);
    await openChannels(tester);

    expect(find.byType(ChannelsPage), findsOneWidget);
    for (final kind in ChannelKind.values) {
      expect(find.text(kind.label), findsOneWidget);
    }

    // 渠道列表不再放总开关，改为状态指示（有任意账号启用即显示已启用）；未绑定三条显示绑定胶囊。
    expect(find.byType(DwoSwitch), findsNothing);
    expect(find.text('已启用'), findsNWidgets(2));
    expect(find.text('已暂停'), findsOneWidget);
    expect(find.text('绑定'), findsNWidgets(3));
  });

  testWidgets('Discord：私聊验证码向导及独立代理', (tester) async {
    await pumpShell(tester, channels: allChannels);
    await openChannels(tester);
    await tester.tap(find.text('Discord'));
    await tester.pumpAndSettle();
    expect(inDetail(find.text('流式回复')), findsOneWidget);
    expect(inDetail(find.text('代理')), findsOneWidget);
    await tester.tap(inDetail(find.text('添加账号')));
    await tester.pumpAndSettle();
    expect(find.text('绑定 Discord'), findsOneWidget);
    expect(find.textContaining('在 Discord 私聊'), findsOneWidget);
    final config = const ChannelConfig(tgProxy: 'http://telegram.local')
        .withProxy(ChannelKind.discord, 'http://discord.local');
    expect(
      config.toWire(ChannelKind.discord)['discordProxy'],
      'http://discord.local',
    );
    expect(config.toWire(ChannelKind.discord).containsKey('tgProxy'), isFalse);
    expect(
      config.toWire(ChannelKind.telegram)['tgProxy'],
      'http://telegram.local',
    );
  });

  testWidgets('企业微信：只提供扫码授权，不出现密钥输入', (tester) async {
    await pumpShell(tester, channels: allChannels);
    await openChannels(tester);
    await tester.tap(find.text('企业微信'));
    await tester.pumpAndSettle();
    expect(inDetail(find.text('流式回复')), findsOneWidget);
    await tester.tap(inDetail(find.text('添加账号')));
    await tester.pumpAndSettle();
    expect(find.byType(DwoQrCode), findsOneWidget);
    expect(find.text('/bind ff3ba39605f1'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('频道页：详情列出账号和只读会话，名称旁有编辑备注', (tester) async {
    await pumpShell(tester);
    await openChannels(tester);

    await tester.tap(find.text('微信'));
    await tester.pumpAndSettle();

    expect(find.byType(ChannelDetailDialog), findsOneWidget);
    // 底下那张卡 + 弹窗标题都用渠道中文名（`ChannelKind.label`）。
    expect(find.text('微信'), findsNWidgets(2));
    expect(inDetail(find.text('账号')), findsOneWidget);
    expect(inDetail(find.text('1')), findsOneWidget);
    expect(find.text('添加账号'), findsOneWidget);
    expect(find.text('解绑'), findsOneWidget);
    expect(find.text('demo-wechat-account-00000001@im.wechat'), findsOneWidget);
    expect(find.text('当前会话: session-implement-desktop-shell'), findsOneWidget);
    expect(find.text('绑定会话'), findsNothing);
    expect(find.byTooltip('编辑备注'), findsOneWidget);
  });

  testWidgets('频道页：编辑指定账号的备注，取消不保存，清空恢复 ID', (tester) async {
    final first = channelsMock
        .firstWhere((entry) => entry.kind == ChannelKind.weixin)
        .accounts
        .single;
    const second = ChannelAccount(
      id: 'second-account',
      userId: 'second-user',
      displayName: '工作号',
    );
    await pumpShell(
      tester,
      channels: ChannelsState(
        entries: [
          for (final entry in channelsMock)
            if (entry.kind == ChannelKind.weixin)
              entry.copyWith(accounts: [first, second])
            else
              entry,
        ],
      ),
    );
    await openChannels(tester);
    await tester.tap(find.text('微信'));
    await tester.pumpAndSettle();
    Future<void> editFirst() async {
      await tester.tap(
        find.descendant(
          of: find.byKey(ValueKey(first.id)),
          matching: find.byTooltip('编辑备注'),
        ),
      );
      await tester.pumpAndSettle();
    }

    await editFirst();
    await tester.enterText(find.byType(TextField), '不保存');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(state().selected!.accounts.first.displayName, isNull);
    await editFirst();
    await tester.enterText(find.byType(TextField), List.filled(65, '名').join());
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('备注最多 64 个字符，不能包含换行或控制字符。'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '  我的微信  ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(ChannelAccountNameDialog), findsNothing);
    expect(find.text('我的微信'), findsOneWidget);
    expect(find.text('工作号'), findsOneWidget);
    expect(
      state().selected!.accounts.first.selectedSessionId,
      first.selectedSessionId,
    );
    expect(state().selected!.accounts.last.displayName, '工作号');
    await editFirst();
    await tester.enterText(find.byType(TextField), '');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text(first.userId), findsOneWidget);
    expect(state().selected!.accounts.first.displayName, isNull);
    expect(state().selected!.accounts.last.displayName, '工作号');
  });

  testWidgets('频道页：Telegram 没有会话选择器', (tester) async {
    await pumpShell(tester);
    await openChannels(tester);
    await tester.tap(find.text('Telegram'));
    await tester.pumpAndSettle();

    expect(find.text('绑定会话'), findsNothing);
    expect(find.text('渠道收到的消息会转发到该会话；在对话里用 /session 指。'), findsNothing);
  });

  testWidgets('频道页：解绑之后回到「绑定」那一档', (tester) async {
    await pumpShell(tester);
    await openChannels(tester);
    await tester.tap(find.text('微信'));
    await tester.pumpAndSettle();
    expect(inDetail(find.text('账号')), findsOneWidget);
    expect(inDetail(find.text('1')), findsOneWidget);
    expect(find.text('解绑'), findsOneWidget);

    await tester.tap(find.text('解绑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑').last);
    await tester.pumpAndSettle();

    // 最后一个账号解绑后回到空列表，仍可以添加账号。
    expect(inDetail(find.text('添加账号')), findsOneWidget);
    expect(find.text('未绑定'), findsOneWidget);
    expect(
      inDetail(find.byKey(const ValueKey('channel-enabled'))),
      findsNothing,
    );
    expect(state().selected!.connected, isFalse);
    expect(state().selected!.enabled, isFalse);

    // 回列表：微信那张卡也换成胶囊，列表页无总开关。
    await closeDetail(tester);
    expect(find.text('绑定'), findsNWidgets(2));
    expect(find.byType(DwoSwitch), findsNothing);
  });

  testWidgets('频道页：添加第二个账号保留第一个，解绑只移除指定行', (tester) async {
    final original = channelsMock
        .firstWhere((entry) => entry.kind == ChannelKind.weixin)
        .accounts
        .single;
    const added = ChannelAccount(
      id: 'a28f6ec8-9412-4b30-9bdf-478c3ef04535',
      userId: 'second-weixin-user',
      selectedSessionId: 'session-implement-desktop-shell',
    );
    await pumpShell(
      tester,
      extra: [
        daemonRepositoryProvider.overrideWithValue(
          scriptedRepository({
            'channel.bind.poll': confirmedChannelBind(
              ChannelKind.weixin,
              accounts: [original, added],
            ),
          }),
        ),
      ],
    );
    await openChannels(tester);
    await tester.tap(find.text('微信'));
    await tester.pumpAndSettle();
    await tester.tap(inDetail(find.text('添加账号')));
    await tester.pumpAndSettle();
    expect(state().selected!.accounts.single.id, original.id);
    expect(state().selected!.enabled, isTrue);
    await container.read(channelsControllerProvider.notifier).pollBind();
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(inDetail(find.text('账号')), findsOneWidget);
    expect(inDetail(find.text('2')), findsOneWidget);
    expect(
      find.text('当前会话: session-implement-desktop-shell'),
      findsNWidgets(2),
    );
    expect(find.text('解绑'), findsNWidgets(2));
    expect(find.text('选择会话'), findsNothing);
    await tester.tap(
      find.descendant(
        of: find.byKey(ValueKey(original.id)),
        matching: find.text('解绑'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑').last);
    await tester.pumpAndSettle();
    expect(state().selected!.accounts.single.id, added.id);
    expect(state().selected!.enabled, isTrue);
    expect(find.text(original.userId), findsNothing);
    expect(find.text(added.userId), findsOneWidget);
    expect(inDetail(find.text('账号')), findsOneWidget);
    expect(inDetail(find.text('1')), findsOneWidget);
  });

  testWidgets('频道页：给 Telegram 添加账号时要求新的机器人凭据', (tester) async {
    await pumpShell(tester);
    await openChannels(tester);
    await tester.tap(find.text('Telegram'));
    await tester.pumpAndSettle();
    final existing = state().selected!.accounts.single.id;
    await tester.tap(inDetail(find.text('添加账号')));
    await tester.pumpAndSettle();
    expect(find.text('第 1 步 · 创建机器人'), findsOneWidget);
    expect(find.text('/bind DWO-7F3K'), findsNothing);
    expect(state().selected!.accounts.single.id, existing);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(state().selected!.accounts.single.id, existing);
  });

  testWidgets('频道页：飞书新增账号从新应用凭据开始，不覆盖旧绑定', (tester) async {
    const existing = ChannelAccount(
      id: 'existing-feishu',
      userId: 'original-openid',
    );
    await pumpShell(
      tester,
      channels: ChannelsState(
        entries: [
          for (final entry in channelsMock)
            if (entry.kind == ChannelKind.feishu)
              entry.copyWith(
                connected: true,
                accounts: [existing],
              )
            else
              entry,
        ],
      ),
    );
    await openChannels(tester);
    await tester.tap(find.text('飞书'));
    await tester.pumpAndSettle();
    await tester.tap(inDetail(find.text('添加账号')));
    await tester.pumpAndSettle();
    expect(find.text('第 1 步 · 应用凭据'), findsOneWidget);
    expect(state().selected!.accounts.single.id, existing.id);
    expect(state().selected!.enabled, isTrue);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(state().selected!.accounts.single.id, existing.id);
  });

  test('频道：生产解绑请求带账号 ID，刷新后保留另一个账号和开关', () async {
    const first = ChannelAccount(
      id: 'first',
      userId: 'first-user',
      selectedSessionId: 'session-shared',
    );
    const second = ChannelAccount(
      id: 'second',
      userId: 'second-user',
      selectedSessionId: 'session-shared',
    );
    final before = confirmedChannelBind(
      ChannelKind.qq,
      accounts: [first, second],
    )['channel'];
    final after = confirmedChannelBind(
      ChannelKind.qq,
      accounts: [second],
    )['channel'];
    final responses = <String, Object?>{
      'channel.list': [before],
      'channel.get': after,
      'channel.account.del': {'unbound': true},
    };
    final requests = <ManagementCommandCall>[];
    final repo = scriptedRepository(
      responses,
      methods: ['channel.list', 'channel.get', 'channel.account.del'],
      onRequest: (method, params) =>
          requests.add(ManagementCommandCall(method, params)),
    );
    container = ProviderContainer(
      overrides: [
        daemonRepositoryProvider.overrideWithValue(repo),
        daemonConnectionProvider.overrideWithValue(repo.connection),
      ],
    );
    addTearDownContainer();
    final controller = container.read(channelsControllerProvider.notifier);
    await controller.refresh();
    expect(await controller.unbindAccount(ChannelKind.qq, first.id), isTrue);
    final request = requests.singleWhere(
      (call) => call.method == 'channel.account.del',
    );
    expect(request.params, {'channel': 'qq', 'accountId': first.id});
    final entry = state().entries.singleWhere(
      (entry) => entry.kind == ChannelKind.qq,
    );
    expect(entry.accounts.single.id, second.id);
    expect(entry.accounts.single.selectedSessionId, 'session-shared');
    expect(entry.enabled, isTrue);
    expect(requests.any((call) => call.method == 'channel.qq.unbind'), isFalse);
  });

  test('频道：备注请求带指定账号 ID，服务端结果更新列表且保留会话', () async {
    const first = ChannelAccount(
      id: 'first',
      userId: 'first-user',
      selectedSessionId: 'session-shared',
    );
    const second = ChannelAccount(
      id: 'second',
      userId: 'second-user',
      selectedSessionId: 'session-shared',
    );
    final requests = <ManagementCommandCall>[];
    final repo = scriptedRepository(
      {
        'channel.list': [
          confirmedChannelBind(
            ChannelKind.qq,
            accounts: [first, second],
          )['channel'],
        ],
        'channel.account.set': {},
        'channel.get': confirmedChannelBind(
          ChannelKind.qq,
          accounts: [first.withDisplayName('我的 QQ'), second],
        )['channel'],
      },
      methods: ['channel.list', 'channel.account.set', 'channel.get'],
      onRequest: (method, params) =>
          requests.add(ManagementCommandCall(method, params)),
    );
    container = ProviderContainer(
      overrides: [
        daemonRepositoryProvider.overrideWithValue(repo),
        daemonConnectionProvider.overrideWithValue(repo.connection),
      ],
    );
    addTearDownContainer();
    final controller = container.read(channelsControllerProvider.notifier);
    await controller.refresh();
    expect(
      await controller.renameAccount(ChannelKind.qq, first.id, '  我的 QQ  '),
      isTrue,
    );
    expect(
      requests
          .singleWhere((call) => call.method == 'channel.account.set')
          .params,
      {'channel': 'qq', 'accountId': first.id, 'name': '我的 QQ'},
    );
    final entry = state().entries.singleWhere(
      (entry) => entry.kind == ChannelKind.qq,
    );
    expect(entry.accounts.first.label, '我的 QQ');
    expect(entry.accounts.last.displayName, isNull);
    expect(
      entry.accounts.every(
        (account) => account.selectedSessionId == 'session-shared',
      ),
      isTrue,
    );
    expect(entry.enabled, isTrue);
  });

  test('频道：取消新增绑定通知后端，已有账号不受影响', () async {
    const existing = ChannelAccount(id: 'existing', userId: 'original-user');
    final requests = <ManagementCommandCall>[];
    final repo = scriptedRepository(
      {
        'channel.list': [
          confirmedChannelBind(
            ChannelKind.qq,
            accounts: [existing],
          )['channel'],
        ],
        'channel.bind.begin': {'binding_id': 'new-binding', 'qrcode': 'new-qr'},
        'channel.bind.cancel': {'cancelled': true},
      },
      methods: ['channel.list', 'channel.bind.begin', 'channel.bind.poll', 'channel.bind.cancel'],
      onRequest: (method, params) =>
          requests.add(ManagementCommandCall(method, params)),
    );
    container = ProviderContainer(
      overrides: [
        daemonRepositoryProvider.overrideWithValue(repo),
        daemonConnectionProvider.overrideWithValue(repo.connection),
      ],
    );
    addTearDownContainer();
    final controller = container.read(channelsControllerProvider.notifier);
    await controller.refresh();
    expect(await controller.beginBind(ChannelKind.qq), isTrue);
    controller.cancelBind();
    await Future<void>.delayed(Duration.zero);
    expect(
      requests.singleWhere((call) => call.method == 'channel.bind.cancel').params,
      {'channel': 'qq', 'bindingId': 'new-binding'},
    );
    expect(
      state().entries
          .singleWhere((entry) => entry.kind == ChannelKind.qq)
          .accounts
          .single
          .id,
      existing.id,
    );
    expect(state().bind, isNull);
  });

  test('频道：单账号启停决定渠道激活态；begin 回来的载荷对上后端那几家', () async {
    container = ProviderContainer(overrides: managementGuiFixtureOverrides);
    addTearDownContainer();
    final controller = container.read(channelsControllerProvider.notifier);

    final wxAccount = container
        .read(channelsControllerProvider)
        .entries
        .firstWhere((entry) => entry.kind == ChannelKind.weixin)
        .accounts
        .single;
    expect(
      container
          .read(channelsControllerProvider)
          .entries
          .firstWhere((entry) => entry.kind == ChannelKind.weixin)
          .enabled,
      isTrue,
    );
    await controller.setAccountEnabled(ChannelKind.weixin, wxAccount.id, false);
    expect(
      container
          .read(channelsControllerProvider)
          .entries
          .firstWhere((entry) => entry.kind == ChannelKind.weixin)
          .enabled,
      isFalse,
    );
    await controller.setAccountEnabled(ChannelKind.weixin, wxAccount.id, true);
    expect(
      container
          .read(channelsControllerProvider)
          .entries
          .firstWhere((entry) => entry.kind == ChannelKind.weixin)
          .enabled,
      isTrue,
    );

    // `channel.<id>.begin`：飞书拿到的是**口令**（要发给机器人），不是二维码。
    controller.beginBind(ChannelKind.feishu);
    final session = container.read(channelsControllerProvider).bind!;
    expect(session.kind, ChannelKind.feishu);
    expect(session.method, ChannelBindMethod.message);
    expect(session.code, channelMockBinds[ChannelKind.feishu]!.code);
    expect(session.status, ChannelBindStatus.waiting);

    // 没在等验证码的时候交验证码是空操作。
    controller.submitVerifyCode('0000');
    expect(
      container.read(channelsControllerProvider).bind!.status,
      ChannelBindStatus.waiting,
    );

    controller.cancelBind();
    expect(container.read(channelsControllerProvider).bind, isNull);
  });

  test('频道：poll 确认绑定后新账号直接激活，无需额外发 channel.set enabled', () async {
    final calls = <String>[];
    final repo = scriptedRepository(
      {
        'channel.list': const <Object>[],
        'channel.bind.begin': const {
          'binding_id': 'binding-weixin',
          'qrcode': 'qr-data',
        },
        'channel.bind.poll': confirmedChannelBind(
          ChannelKind.weixin,
          enabled: true,
        ),
      },
      methods: const [
        'channel.list',
        'channel.bind.begin',
        'channel.bind.poll',
        'channel.account.set',
      ],
    );
    container = ProviderContainer(
      overrides: [
        daemonRepositoryProvider.overrideWithValue(repo),
        daemonConnectionProvider.overrideWithValue(repo.connection),
        managementFixtureProvider.overrideWithValue(
          ManagementFixture(
            methods: const {
              'channel.bind.begin',
              'channel.bind.poll',
              'channel.account.set',
            },
            execute: (method, params) async {
              calls.add(method);
              return true;
            },
          ),
        ),
      ],
    );
    addTearDownContainer();

    final controller = container.read(channelsControllerProvider.notifier);
    await controller.refresh();
    await controller.beginBind(ChannelKind.weixin);
    await controller.pollBind();

    expect(calls, isEmpty);
    final entry = container
        .read(channelsControllerProvider)
        .entries
        .firstWhere((entry) => entry.kind == ChannelKind.weixin);
    expect(entry.connected, isTrue);
    expect(entry.enabled, isTrue);
    expect(entry.accounts.single.enabled, isTrue);
  });

  test('频道：向导开局「凭据没设置」不发错误 toast（这是正常起点）', () async {
    final repo = scriptedRepository(
      {
        'channel.list': const <Object>[],
        'channel.bind.begin': const ScriptedError(
          'feishu App ID / Secret are not set —— 在飞书绑定向导第 2 步填入后再试',
        ),
      },
      methods: const [
        'channel.list',
        'channel.bind.begin',
        'channel.bind.poll',
      ],
    );
    container = ProviderContainer(
      overrides: [
        daemonRepositoryProvider.overrideWithValue(repo),
        daemonConnectionProvider.overrideWithValue(repo.connection),
      ],
    );
    addTearDownContainer();

    final controller = container.read(channelsControllerProvider.notifier);
    // 列表先正常落下来（不然初始 load 自己就会飘「渠道管理不可用」）。
    await controller.refresh();
    final ok = await controller.beginBind(ChannelKind.feishu);

    // 失败消息进 `bind`（向导据此分流回第 1 步），但窗口不飘红字。
    expect(ok, isFalse);
    expect(state().bind!.status, ChannelBindStatus.failed);
    final toast = container.read(toastProvider);
    expect(toast, isNull, reason: 'toast=${toast?.text}');
  });

  test('频道：绑定真失败时照旧飘错误 toast', () async {
    final repo = scriptedRepository(
      {
        'channel.list': const <Object>[],
        'channel.bind.begin': const ScriptedError(
          '飞书校验没过：App ID 或 App Secret 不对',
        ),
      },
      methods: const [
        'channel.list',
        'channel.bind.begin',
        'channel.bind.poll',
      ],
    );
    container = ProviderContainer(
      overrides: [
        daemonRepositoryProvider.overrideWithValue(repo),
        daemonConnectionProvider.overrideWithValue(repo.connection),
      ],
    );
    addTearDownContainer();

    final controller = container.read(channelsControllerProvider.notifier);
    await controller.refresh();
    final ok = await controller.beginBind(ChannelKind.feishu);

    expect(ok, isFalse);
    expect(container.read(toastProvider)?.isError, isTrue);
  });

  test('频道：设置整条写回（config 就是后端那份 *ChannelConfig）', () {
    container = ProviderContainer(overrides: managementGuiFixtureOverrides);
    addTearDownContainer();
    final controller = container.read(channelsControllerProvider.notifier);

    final before = container
        .read(channelsControllerProvider)
        .entries
        .firstWhere((entry) => entry.kind == ChannelKind.weixin)
        .config;
    expect(before.replayTurns, 5);

    controller.saveConfig(
      ChannelKind.weixin,
      before.copyWith(replayTurns: 10, clearProxy: true),
    );
    final after = container
        .read(channelsControllerProvider)
        .entries
        .firstWhere((entry) => entry.kind == ChannelKind.weixin)
        .config;
    expect(after.replayTurns, channelReplayTurnsMax);
    expect(after.tgProxy, isNull);
    expect(
      container
          .read(channelsControllerProvider)
          .entries
          .firstWhere((entry) => entry.kind == ChannelKind.weixin)
          .enabled,
      isTrue,
    );
  });

  testWidgets('频道页：扫码绑定由 fixture 创建会话，轮询交给 RPC transport', (tester) async {
    await pumpShell(tester);
    await openChannels(tester);
    await tester.tap(find.text('微信'));
    await tester.pumpAndSettle();

    // 绑着的时候那颗是 `解绑`；先解掉，行里才会长出 `绑定`。
    await tester.tap(find.text('解绑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑').last);
    await tester.pumpAndSettle();

    // 行里那颗 `绑定` 开的是壳层模态（`Popup · Bind Weixin`）。
    await tester.tap(inDetail(find.text('添加账号')));
    await tester.pump();
    await tester.pump();
    expect(find.text('绑定微信'), findsOneWidget);
    expect(find.text('使用微信扫描二维码完成绑定。'), findsOneWidget);
    expect(find.text('等待扫描…'), findsOneWidget);
    expect(find.byType(DwoQrCode), findsOneWidget);
    // 扫码渠道从头到尾只有扫码版式：不可能出现「绑定码」/ 飞书那套文案。
    expect(find.text('绑定码'), findsNothing);
    expect(find.textContaining('在飞书'), findsNothing);

    expect(state().bind, isNotNull);
    expect(state().bind!.status, ChannelBindStatus.waiting);
    expect(
      managementCommandCalls.any((call) => call.method.endsWith('.poll')),
      isFalse,
    );
  });

  testWidgets('QQ：流式开关和输出模式可独立修改', (tester) async {
    await pumpShell(tester);
    await openChannels(tester);
    await tester.tap(find.text('QQ'));
    await tester.pumpAndSettle();

    final streaming = inDetail(find.byKey(const ValueKey('channel-streaming')));
    expect(tester.widget<DwoSwitch>(streaming).value, isFalse);
    expect(inDetail(find.text('最终回答')), findsOneWidget);

    await tester.tap(streaming);
    await tester.pumpAndSettle();
    expect(state().selected!.config.streaming, isTrue);
    expect(state().selected!.config.outputMode, ChannelOutputMode.last);
    expect(inDetail(find.text('输出模式')), findsOneWidget);

    await tester.tap(inDetail(find.text('最终回答')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('逐步回答'));
    await tester.pumpAndSettle();
    expect(state().selected!.config.outputMode, ChannelOutputMode.immediate);
    expect(tester.widget<DwoSwitch>(streaming).value, isTrue);

    await tester.tap(streaming);
    await tester.pumpAndSettle();
    expect(state().selected!.config.streaming, isFalse);
    expect(state().selected!.config.outputMode, ChannelOutputMode.immediate);
  });

  /// 版式由渠道决定：结果还没回来的第一帧就必须是扫码版 ——
  /// 以前会先摆「绑定码」+「在飞书中…」，等结果回来才切成二维码。
  testWidgets('频道页：微信弹窗第一帧就是扫码版式，不会闪出绑定码', (tester) async {
    await pumpShell(tester);
    await openChannels(tester);
    await tester.tap(find.text('微信'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑').last);
    await tester.pumpAndSettle();

    await tester.tap(inDetail(find.text('添加账号')));
    await tester.pump(); // 只推一帧：`begin` 还没回来
    expect(find.text('使用微信扫描二维码完成绑定。'), findsOneWidget);
    expect(find.text('正在生成二维码…'), findsOneWidget);
    // 生成中摆的是转圈，不是一块空盒子。
    expect(
      find.descendant(
        of: find.byType(ChannelBindDialog),
        matching: find.byType(DwoStepSpinner),
      ),
      findsOneWidget,
    );
    expect(find.text('绑定码'), findsNothing);
    expect(find.textContaining('在飞书'), findsNothing);

    await tester.pump();
    await tester.pump();
    expect(find.byType(DwoQrCode), findsOneWidget);
  });

  /// 扫完手机那头一确认：以前会话被清掉、模态又没关，界面变成一块**空的**
  /// 二维码 +「正在生成二维码…」；现在留 `confirmed` 那格画打勾，
  /// 按「完成」再收模态。高度全程不变。
  testWidgets('频道页：扫码确认后中间出打勾、按完成收模态', (tester) async {
    await pumpShell(
      tester,
      extra: [
        daemonRepositoryProvider.overrideWithValue(
          scriptedRepository({
            'channel.bind.poll': confirmedChannelBind(ChannelKind.weixin),
          }),
        ),
      ],
    );
    await openChannels(tester);
    await tester.tap(find.text('微信'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑').last);
    await tester.pumpAndSettle();
    await tester.tap(inDetail(find.text('添加账号')));
    await tester.pumpAndSettle();
    expect(find.byType(DwoQrCode), findsOneWidget);
    expect(state().selected!.connected, isFalse);
    final waitingHeight = tester.getSize(find.byType(ShellDialogPanel));

    // 下一拍 poll 回来就是 `confirmed`（真流程里由定时器打）。
    await container.read(channelsControllerProvider.notifier).pollBind();
    await tester.pumpAndSettle();

    expect(state().bind, isNotNull);
    expect(state().bind!.status, ChannelBindStatus.confirmed);
    expect(state().selected!.connected, isTrue);
    // 绑完新账号自动启用，账号行上的独立开关直接亮起。
    expect(state().selected!.enabled, isTrue);
    final boundAccountId = state().selected!.accounts.single.id;
    expect(
      tester
          .widget<DwoSwitch>(
            inDetail(find.byKey(ValueKey('channel-account-enabled-$boundAccountId'))),
          )
          .value,
      isTrue,
    );
    // 成功态弹窗高度不变：勾占着原来二维码那块，字幕那行只是藏起来。
    expect(tester.getSize(find.byType(ShellDialogPanel)), waitingHeight);
    final dialog = find.byType(ChannelBindDialog);
    final check = tester.widget<Icon>(
      find.descendant(of: dialog, matching: find.byIcon(FLucideIcons.check)),
    );
    // 绿勾（`statusOk`），不是 accent 那颗蓝的。
    expect(check.color, DwoColors.dark.statusOk);
    expect(find.text('绑定成功'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
    expect(find.text('取消'), findsNothing);
    expect(find.byType(DwoQrCode), findsNothing);
    // 字幕还在树上，只是没画（占着高度）。
    expect(
      tester
          .widget<Visibility>(
            find
                .ancestor(
                  of: find.text('使用微信扫描二维码完成绑定。'),
                  matching: find.byType(Visibility),
                )
                .first,
          )
          .visible,
      isFalse,
    );

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('绑定微信'), findsNothing);
    expect(state().bind, isNull);
  });

  /// 微信 / QQ 的码数据长短不同（模块数不同）。码本身按模块数取整铺进
  /// 156 那一格、居中；外框这一层必须一样，弹窗高度才不跟着载荷跳。
  testWidgets('频道页：微信 / QQ 的二维码画出来一样大', (tester) async {
    await pumpShell(tester);
    await openChannels(tester);

    Future<Rect> openBind(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      await tester.tap(find.text('解绑'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('解绑').last);
      await tester.pumpAndSettle();
      await tester.tap(inDetail(find.text('添加账号')));
      await tester.pumpAndSettle();
      final rect = tester.getRect(find.byType(DwoQrCode));
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await closeDetail(tester);
      return rect;
    }

    final weixin = await openBind('微信');
    final qq = await openBind('QQ');

    // 前提：两条 mock 载荷的模块数本来就不同，不然这条测试没意义。
    int modules(ChannelKind kind) => zxing.Encoder.encode(
      channelMockBinds[kind]!.qrcode!,
      zxing.ErrorCorrectionLevel.L,
    ).matrix!.width;
    expect(modules(ChannelKind.weixin), isNot(modules(ChannelKind.qq)));

    expect(qq.size, weixin.size);
    expect(weixin.width, DwoMetrics.bindDialogQrImage);
  });

  /// Telegram 走的不是那条一拍的模态，而是三步向导：打开先按现状探一次
  /// （fixture 里 begin 直接成功）—— 落第 3 步，给 `/bind` 码。
  testWidgets('频道页：Telegram 绑定开的是三步向导，末步给 /bind 码', (tester) async {
    await pumpShell(tester);
    await openChannels(tester);

    await tester.tap(find.text('Telegram'));
    await tester.pumpAndSettle();
    // 绑着的时候那颗是 `解绑`；先解掉，行里才会长出 `绑定`。
    await tester.tap(find.text('解绑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑').last);
    await tester.pumpAndSettle();
    await tester.tap(inDetail(find.text('添加账号')));
    await tester.pumpAndSettle();

    expect(find.text('绑定 Telegram'), findsOneWidget);
    expect(find.text('第 3 步 · 发消息完成绑定'), findsOneWidget);
    expect(find.text('绑定码'), findsOneWidget);
    // 框里直接给整句 `/bind <code>`（不是光秃秃的码）。
    expect(find.text('/bind DWO-7F3K'), findsOneWidget);
    expect(
      find.textContaining('@dwo_agent_bot 发送 /bind DWO-7F3K'),
      findsOneWidget,
    );
    expect(find.text('等待你的消息…'), findsOneWidget);
    expect(find.byType(DwoQrCode), findsNothing);

    // 复制键：点它复制整句 `/bind DWO-7F3K`，图标当场变绿勾。
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map<Object?, Object?>)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final copyIcon = find.descendant(
      of: find.byType(TelegramBindDialog),
      matching: find.byIcon(FLucideIcons.copy),
    );
    await tester.tap(copyIcon);
    await tester.pump();
    expect(copied, '/bind DWO-7F3K');
    final copiedIcon = tester.widget<Icon>(
      find.descendant(
        of: find.byType(TelegramBindDialog),
        matching: find.byIcon(FLucideIcons.check),
      ),
    );
    expect(copiedIcon.color, DwoColors.dark.statusOk);
    // 1.2 秒后换回复制图标。
    await tester.pump(const Duration(milliseconds: 1300));
    expect(copyIcon, findsOneWidget);
    // 把 toast 的计时器收掉（不然测试结束会被判「Timer still pending」）。
    container.read(toastProvider.notifier).hide();

    // 「取消」收模态，会话一起清。
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('绑定 Telegram'), findsNothing);
    expect(state().bind, isNull);
  });

  /// 向导第一步：daemon 回「token 没存」（带 `is not set` 标记）→ 停在第 1 步
  /// 给指引；填 token 保存（`channel.telegram.env`）后立刻测连接，通了进第 3 步。
  testWidgets('频道页：Telegram 向导没 token 停第 1 步，存完直接给码', (tester) async {
    channelMockBindFailures[ChannelKind.telegram] =
        'resolve channels.telegram.TELEGRAM_BOT_TOKEN: environment variable '
        'TELEGRAM_BOT_TOKEN is not set';
    addTearDown(channelMockBindFailures.clear);
    await pumpShell(tester);
    await openChannels(tester);
    await tester.tap(find.text('Telegram'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑').last);
    await tester.pumpAndSettle();
    await tester.tap(inDetail(find.text('添加账号')));
    await tester.pumpAndSettle();

    expect(find.text('第 1 步 · 创建机器人'), findsOneWidget);
    expect(find.textContaining('@BotFather'), findsWidgets);
    expect(find.textContaining('https://t.me/BotFather'), findsOneWidget);
    expect(find.textContaining('/newbot'), findsOneWidget);
    expect(find.text('Bot Token'), findsOneWidget);
    // 全流程同宽同高：记下第 1 步的框，走到第 3 步再比一次。
    final stepOneSize = tester.getSize(find.byType(ShellDialogPanel));

    // 存 token：走 `channel.telegram.token`（recorder 记一条）；这次 begin 放行。
    channelMockBindFailures.remove(ChannelKind.telegram);
    await tester.enterText(
      find.descendant(
        of: find.byType(TelegramBindDialog),
        matching: find.byType(TextField),
      ),
      '123456:ABC',
    );
    await tester.tap(find.text('保存并测试连接'));
    await tester.pumpAndSettle();

    // token 存进渠道目录（`channel.telegram.token`）——绑定流程的一部分，
    // profile 里没有它的任何字段。
    expect(
      managementCommandCalls.any(
        (call) =>
            call.method == 'channel.set' &&
            call.params['channel'] == 'telegram' &&
            (call.params['credentials'] as Map?)?['token'] == '123456:ABC',
      ),
      isTrue,
    );
    expect(find.text('第 3 步 · 发消息完成绑定'), findsOneWidget);
    expect(find.text('/bind DWO-7F3K'), findsOneWidget);
    expect(tester.getSize(find.byType(ShellDialogPanel)), stepOneSize);
  });

  /// 向导第二步：连不上（非 token 缺失）→ 代理输入 + daemon 的人话错误；
  /// 填代理当场重测（写回 `channel.telegram.config`），通了给码。
  testWidgets('频道页：Telegram 向导连不通给代理输入，通了给码', (tester) async {
    channelMockBindFailures[ChannelKind.telegram] =
        '当前未设置代理（直连）：连接被拒绝——检查代理软件是否开着、地址端口是否填对。';
    addTearDown(channelMockBindFailures.clear);
    await pumpShell(tester);
    await openChannels(tester);
    await tester.tap(find.text('Telegram'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑').last);
    await tester.pumpAndSettle();
    await tester.tap(inDetail(find.text('添加账号')));
    await tester.pumpAndSettle();

    expect(find.text('第 2 步 · 连接测试'), findsOneWidget);
    expect(find.textContaining('连接被拒绝'), findsOneWidget);
    // 同宽同高：记下第 2 步的框，走到第 3 步再比一次。
    final stepTwoSize = tester.getSize(find.byType(ShellDialogPanel));
    // 代理那格预填当前设置（fixture 里是 7890）。
    final field = tester.widget<TextField>(
      find.descendant(
        of: find.byType(TelegramBindDialog),
        matching: find.byType(TextField),
      ),
    );
    expect(field.controller!.text, 'http://127.0.0.1:7890');

    channelMockBindFailures.remove(ChannelKind.telegram);
    await tester.enterText(
      find.descendant(
        of: find.byType(TelegramBindDialog),
        matching: find.byType(TextField),
      ),
      'http://127.0.0.1:7897',
    );
    await tester.tap(find.text('测试连接'));
    await tester.pumpAndSettle();

    final entry = state().entries.firstWhere(
      (entry) => entry.kind == ChannelKind.telegram,
    );
    expect(entry.config.tgProxy, 'http://127.0.0.1:7897');
    expect(find.text('第 3 步 · 发消息完成绑定'), findsOneWidget);
    expect(find.text('/bind DWO-7F3K'), findsOneWidget);
    expect(tester.getSize(find.byType(ShellDialogPanel)), stepTwoSize);
  });

  /// 成功那格不套盒子（和微信 / QQ 一个口径：无框绿勾）；按「完成」收模态。
  testWidgets('频道页：Telegram 向导确认后出无框勾、按完成收模态', (tester) async {
    await pumpShell(
      tester,
      extra: [
        daemonRepositoryProvider.overrideWithValue(
          scriptedRepository({
            'channel.bind.poll': confirmedChannelBind(ChannelKind.telegram),
          }),
        ),
      ],
    );
    await openChannels(tester);
    await tester.tap(find.text('Telegram'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑').last);
    await tester.pumpAndSettle();
    await tester.tap(inDetail(find.text('添加账号')));
    await tester.pumpAndSettle();
    await container.read(channelsControllerProvider.notifier).pollBind();
    await tester.pumpAndSettle();

    expect(state().bind!.status, ChannelBindStatus.confirmed);
    final tgEntry = state().entries.firstWhere(
      (entry) => entry.kind == ChannelKind.telegram,
    );
    expect(tgEntry.enabled, isTrue);
    expect(
      tester
          .widget<DwoSwitch>(
            inDetail(
              find.byKey(
                ValueKey('channel-account-enabled-${tgEntry.accounts.single.id}'),
              ),
            ),
          )
          .value,
      isTrue,
    );
    expect(find.text('绑定成功'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
    expect(find.text('取消'), findsNothing);
    // 勾就是勾：`statusOk` 的绿、`telegramWizardCheck` 那个尺寸，外面不套盒子。
    final check = tester.widget<Icon>(
      find.descendant(
        of: find.byType(TelegramBindDialog),
        matching: find.byIcon(FLucideIcons.check),
      ),
    );
    expect(check.color, DwoColors.dark.statusOk);
    expect(check.size, DwoMetrics.telegramWizardCheck);

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('绑定 Telegram'), findsNothing);
    expect(state().bind, isNull);
  });

  testWidgets('频道页：Telegram 页头无总开关，启停与解绑在各自账号行里', (tester) async {
    await pumpShell(tester);
    await openChannels(tester);
    await tester.tap(find.text('Telegram'));
    await tester.pumpAndSettle();

    expect(find.text('重新绑定'), findsNothing);
    expect(
      inDetail(find.byKey(const ValueKey('channel-enabled'))),
      findsNothing,
    );
    final tgAccount = state().entries
        .firstWhere((e) => e.kind == ChannelKind.telegram)
        .accounts
        .single;
    final accountSwitch = inDetail(
      find.byKey(ValueKey('channel-account-enabled-${tgAccount.id}')),
    );
    expect(accountSwitch, findsOneWidget);
    expect(tester.widget<DwoSwitch>(accountSwitch).value, isFalse);
    // 拨开账号独立开关 → 渠道自动激活。
    await tester.tap(accountSwitch);
    await tester.pumpAndSettle();
    expect(
      state().entries
          .firstWhere((e) => e.kind == ChannelKind.telegram)
          .enabled,
      isTrue,
    );
    expect(inDetail(find.text('账号')), findsOneWidget);
    expect(inDetail(find.text('1')), findsOneWidget);
    expect(find.text('解绑'), findsOneWidget);
    expect(find.text('绑定会话'), findsNothing);
  });

  testWidgets('频道页：飞书对齐全家 —— 页头无总开关、连接卡一行', (tester) async {
    await pumpShell(tester);
    await openChannels(tester);
    await tester.tap(find.text('飞书'));
    await tester.pumpAndSettle();

    expect(
      inDetail(find.byKey(const ValueKey('channel-enabled'))),
      findsNothing,
    );
    expect(find.text('平台'), findsNothing);
    expect(inDetail(find.text('账号')), findsOneWidget);
    expect(inDetail(find.text('0')), findsOneWidget);
    expect(find.text('未绑定'), findsOneWidget);
    expect(inDetail(find.text('添加账号')), findsOneWidget);
    expect(find.text('绑定会话'), findsNothing);
  });

  testWidgets('频道页：飞书绑完后账号行自带启停开关，绑定 / 解绑都在连接卡里', (tester) async {
    await pumpShell(
      tester,
      extra: [
        daemonRepositoryProvider.overrideWithValue(
          scriptedRepository({
            'channel.bind.poll': confirmedChannelBind(ChannelKind.feishu),
          }),
        ),
      ],
    );
    await openChannels(tester);
    await tester.tap(find.text('飞书'));
    await tester.pumpAndSettle();

    // 通过向导走一遍绑定（fixture 的 begin + 脚本化的确认）。
    await tester.tap(inDetail(find.text('添加账号')));
    await tester.pumpAndSettle();
    await container.read(channelsControllerProvider.notifier).pollBind();
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    expect(
      inDetail(find.byKey(const ValueKey('channel-enabled'))),
      findsNothing,
    );
    final feishu = state().entries.firstWhere(
      (entry) => entry.kind == ChannelKind.feishu,
    );
    expect(feishu.enabled, isTrue);
    expect(
      tester
          .widget<DwoSwitch>(
            inDetail(
              find.byKey(
                ValueKey('channel-account-enabled-${feishu.accounts.single.id}'),
              ),
            ),
          )
          .value,
      isTrue,
    );
    expect(inDetail(find.text('账号')), findsOneWidget);
    expect(inDetail(find.text('1')), findsOneWidget);
    expect(find.text('解绑'), findsOneWidget);
    expect(find.text('重新绑定'), findsNothing);
  });

  testWidgets('频道页：按取消关掉模态，绑定会话一起收掉', (tester) async {
    await pumpShell(tester);
    await openChannels(tester);
    await tester.tap(find.text('微信'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑').last);
    await tester.pumpAndSettle();
    await tester.tap(inDetail(find.text('添加账号')));
    await tester.pumpAndSettle();
    expect(state().bind, isNotNull);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('绑定微信'), findsNothing);
    expect(state().bind, isNull);
  });

  /// 路由自己把绑定弹窗收掉（`dispose` 那条路）：原来在 `dispose` 里
  /// `cancelBind()` 会撞上「Tried to modify a provider while the widget tree
  /// was building」；现在只停轮询，state 不动。
  testWidgets('频道页：关掉绑定弹窗只停轮询，不再改动 provider', (tester) async {
    await pumpShell(tester);
    await openChannels(tester);
    await tester.tap(find.text('微信'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑').last);
    await tester.pumpAndSettle();
    await tester.tap(inDetail(find.text('添加账号')));
    await tester.pumpAndSettle();

    // 直接 pop 路由（不走 `取消` 那条 `cancelBind`），模拟系统返回 / 遮罩
    // 关掉时 `dispose` 的那条路。
    Navigator.of(tester.element(find.byType(ChannelBindDialog))).pop();
    await tester.pumpAndSettle();
    expect(find.text('绑定微信'), findsNothing);

    // 那一拍定时器已经撤了：再走 2.4s 也不会从「等待扫码」往前推。
    await tester.pump(const Duration(milliseconds: 2400));
    expect(state().bind!.status, ChannelBindStatus.waiting);
  });
}
