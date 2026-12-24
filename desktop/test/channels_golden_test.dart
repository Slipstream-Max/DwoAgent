@Tags(['golden'])
library;

import 'dart:async';

import 'package:dwo_desktop/daemon/daemon_repository.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/channels/model/channel_models.dart';
import 'package:dwo_desktop/features/channels/dialog/channel_detail_dialog.dart';
import 'package:dwo_desktop/features/channels/page/channels_page.dart';
import 'package:dwo_desktop/features/channels/state/channels_controller.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/management_fixtures.dart';
import 'support/scripted_repository.dart';

/// 频道页的黄金图（`flutter test --update-goldens` 生成/更新）。
///
/// 两种取景：
/// - `shell_channels*.png`：整窗 1192×755 —— 侧栏点开 `Channels` 之后的样子；
/// - `channels_*.png` / `channel_detail.png`：**只画工作区里那一页**（940×673、
///   1x）—— 尺寸和稿子 `Channels SeO3T` / `Channel Detail q8I5E` 的帧一样，
///   能直接叠着比。
///
/// 数据走 `managementGuiFixtureOverrides`（跟工具页那份黄金图一套）。
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  /// 飞书那颗是官方彩色位图（他们没出单色 SVG），解码是异步的：不先塞进
  /// `ImageCache`，黄金图里会拍到一张空白方块。
  Future<void> warmChannelGlyphs(WidgetTester tester) async {
    await tester.runAsync(() async {
      for (final kind in ChannelKind.values) {
        if (!kind.glyph.endsWith('.png')) continue;
        final completer = Completer<void>();
        final stream = AssetImage(kind.glyph).resolve(ImageConfiguration.empty);
        late ImageStreamListener listener;
        void done() {
          stream.removeListener(listener);
          if (!completer.isCompleted) completer.complete();
        }

        listener = ImageStreamListener(
          (_, _) => done(),
          onError: (_, _) => done(),
        );
        stream.addListener(listener);
        await completer.future;
      }
    });
  }

  late ProviderContainer container;

  Future<void> pumpShell(
    WidgetTester tester, {
    Brightness brightness = Brightness.dark,
    List<Override> extra = const [],
  }) async {
    container = ProviderContainer(
      overrides: [...managementGuiFixtureOverrides, ...extra],
    );
    addTearDown(container.dispose);
    await warmChannelGlyphs(tester);

    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(brightness),
          home: const ShellPage(),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pumpPage(
    WidgetTester tester, {
    Brightness brightness = Brightness.dark,
    ChannelsState? channels,
  }) async {
    container = ProviderContainer(
      overrides: managementGuiFixtures(channels: channels),
    );
    addTearDown(container.dispose);
    await warmChannelGlyphs(tester);

    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(940, 673);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(brightness),
          home: Builder(
            builder: (context) => ColoredBox(
              color: context.dwo.surface,
              child: ClipRect(child: ChannelsPage(onBind: () {})),
            ),
          ),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder navChannels() =>
      find.descendant(of: find.byType(ShellSidebar), matching: find.text('频道'));

  /// 详情弹窗里的 `绑定`（列表卡上飞书那颗也叫 `绑定`）。
  Finder bindButton() => find.descendant(
    of: find.byType(ChannelDetailDialog),
    matching: find.text('添加账号'),
  );

  testWidgets('Channels（暗色）', (tester) async {
    await pumpShell(tester);
    await tester.tap(navChannels());
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_channels.png'),
    );
  });

  testWidgets('Channels（亮色）', (tester) async {
    await pumpShell(tester, brightness: Brightness.light);
    await tester.tap(navChannels());
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ShellPage),
      matchesGoldenFile('goldens/shell_channels_light.png'),
    );
  });

  testWidgets('Channels：工作区那一页（940×673）', (tester) async {
    await pumpPage(tester);
    await expectLater(
      find.byType(ChannelsPage),
      matchesGoldenFile('goldens/channels_list.png'),
    );
  });

  testWidgets('Channels：工作区那一页（亮色）', (tester) async {
    await pumpPage(tester, brightness: Brightness.light);
    await expectLater(
      find.byType(ChannelsPage),
      matchesGoldenFile('goldens/channels_list_light.png'),
    );
  });

  testWidgets('Channel Detail：微信', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('微信'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/channel_detail.png'),
    );
  });

  for (final brightness in Brightness.values) {
    testWidgets('Channel Detail：多个微信账号 ${brightness.name}', (tester) async {
      await pumpPage(
        tester,
        brightness: brightness,
        channels: ChannelsState(
          entries: [
            for (final entry in channelsMock)
              if (entry.kind == ChannelKind.weixin)
                entry.copyWith(
                  accounts: [
                    for (final account in entry.accounts)
                      account.withDisplayName('我的微信'),
                    const ChannelAccount(
                      id: 'second-account',
                      userId: 'wx_second_account@im.wechat',
                      displayName: '工作号',
                      selectedSessionId: 'session-implement-desktop-shell',
                    ),
                    const ChannelAccount(
                      id: 'third-account',
                      userId: 'wx_third_account@im.wechat',
                      selectedSessionId: 'session-write-documentation',
                    ),
                  ],
                )
              else
                entry,
          ],
        ),
      );
      await tester.tap(find.text('微信'));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile(
          brightness == Brightness.dark
              ? 'goldens/channel_detail_multiple_accounts.png'
              : 'goldens/channel_detail_multiple_accounts_light.png',
        ),
      );
    });
  }

  testWidgets('Channel Detail：没绑定的飞书', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('飞书'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/channel_detail_unbound.png'),
    );
  });

  testWidgets('Channel Detail：QQ', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('QQ'));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/channel_detail_qq.png'),
    );
  });

  testWidgets('Channel Detail：绑定中（扫码 · 微信）', (tester) async {
    await pumpShell(tester);
    await tester.tap(navChannels());
    await tester.pumpAndSettle();
    await tester.tap(find.text('微信'));
    await tester.pumpAndSettle();
    // 绑着的时候那颗是 `解绑`；先解掉，行里才会长出 `绑定`。
    await tester.tap(find.text('解绑'));
    await tester.pumpAndSettle();
    await tester.tap(bindButton());
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_dialog_bind_weixin.png'),
    );
    container.read(channelsControllerProvider.notifier).cancelBind();
    await tester.pump();
  });

  Future<void> openTelegramWizard(
    WidgetTester tester, {
    List<Override> extra = const [],
  }) async {
    await pumpShell(tester, extra: extra);
    await tester.tap(navChannels());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Telegram'));
    await tester.pumpAndSettle();
    // 绑着的时候那颗是 `解绑`；先解掉，行里才会长出 `绑定`。
    await tester.tap(find.text('解绑'));
    await tester.pumpAndSettle();
    await tester.tap(bindButton());
    await tester.pumpAndSettle();
  }

  Future<void> openFeishuWizard(
    WidgetTester tester, {
    List<Override> extra = const [],
  }) async {
    await pumpShell(tester, extra: extra);
    await tester.tap(navChannels());
    await tester.pumpAndSettle();
    await tester.tap(find.text('飞书'));
    await tester.pumpAndSettle();
    // 没绑定的飞书：页头那颗就是 `绑定`，点了直接进向导。
    await tester.tap(bindButton());
    await tester.pumpAndSettle();
  }

  testWidgets('Telegram 向导：第 1 步 · 填 Token', (tester) async {
    channelMockBindFailures[ChannelKind.telegram] =
        'environment variable TELEGRAM_BOT_TOKEN is not set';
    addTearDown(channelMockBindFailures.clear);
    await openTelegramWizard(tester);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_dialog_bind_telegram_token.png'),
    );
    container.read(channelsControllerProvider.notifier).cancelBind();
    await tester.pump();
  });

  testWidgets('Telegram 向导：第 2 步 · 配代理', (tester) async {
    channelMockBindFailures[ChannelKind.telegram] =
        '当前未设置代理（直连）：连接被拒绝——检查代理软件是否开着、地址端口是否填对；'
        '如果本来就是直连，说明当前网络直连不通，需要配代理。';
    addTearDown(channelMockBindFailures.clear);
    await openTelegramWizard(tester);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_dialog_bind_telegram_proxy.png'),
    );
    container.read(channelsControllerProvider.notifier).cancelBind();
    await tester.pump();
  });

  testWidgets('Telegram 向导：第 3 步 · 等待 /bind', (tester) async {
    await openTelegramWizard(tester);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_dialog_bind_telegram.png'),
    );
    container.read(channelsControllerProvider.notifier).cancelBind();
    await tester.pump();
  });

  testWidgets('Telegram 向导：第 3 步 · 成功（无框勾）', (tester) async {
    await openTelegramWizard(
      tester,
      extra: [
        daemonRepositoryProvider.overrideWithValue(
          scriptedRepository({
            'channel.bind.poll': confirmedChannelBind(ChannelKind.telegram),
          }),
        ),
      ],
    );
    await container.read(channelsControllerProvider.notifier).pollBind();
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_dialog_bind_telegram_confirmed.png'),
    );
  });

  testWidgets('飞书向导：第 1 步 · 填凭据', (tester) async {
    channelMockBindFailures[ChannelKind.feishu] =
        '飞书校验没过：App ID 或 App Secret 不对 —— 回开发者后台核对后再填一次。';
    addTearDown(channelMockBindFailures.clear);
    await openFeishuWizard(tester);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_dialog_bind_feishu_credentials.png'),
    );
    container.read(channelsControllerProvider.notifier).cancelBind();
    await tester.pump();
  });

  testWidgets('飞书向导：第 2 步 · 等待 /bind', (tester) async {
    await openFeishuWizard(tester);
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_dialog_bind_feishu.png'),
    );
    container.read(channelsControllerProvider.notifier).cancelBind();
    await tester.pump();
  });

  testWidgets('飞书向导：第 2 步 · 成功（无框勾）', (tester) async {
    await openFeishuWizard(
      tester,
      extra: [
        daemonRepositoryProvider.overrideWithValue(
          scriptedRepository({
            'channel.bind.poll': confirmedChannelBind(ChannelKind.feishu),
          }),
        ),
      ],
    );
    await container.read(channelsControllerProvider.notifier).pollBind();
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_dialog_bind_feishu_confirmed.png'),
    );
  });

  testWidgets('Channel Detail：绑定中（扫码 · QQ）', (tester) async {
    await pumpShell(tester);
    await tester.tap(navChannels());
    await tester.pumpAndSettle();
    await tester.tap(find.text('QQ'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑'));
    await tester.pumpAndSettle();
    await tester.tap(bindButton());
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_dialog_bind_qq.png'),
    );
    container.read(channelsControllerProvider.notifier).cancelBind();
    await tester.pump();
  });

  testWidgets('Channel Detail：绑定完成（扫码 · 微信，打勾）', (tester) async {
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
    await tester.tap(navChannels());
    await tester.pumpAndSettle();
    await tester.tap(find.text('微信'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('解绑'));
    await tester.pumpAndSettle();
    await tester.tap(bindButton());
    await tester.pumpAndSettle();
    await container.read(channelsControllerProvider.notifier).pollBind();
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/shell_dialog_bind_confirmed.png'),
    );
  });
}
