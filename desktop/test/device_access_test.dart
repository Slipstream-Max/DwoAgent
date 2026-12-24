import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/connection/data/device_name.dart';
import 'package:dwo_desktop/features/connection/data/device_pairing.dart';
import 'package:dwo_desktop/features/connection/dialog/device_authorizations.dart';
import 'package:dwo_desktop/features/connection/model/connection_profile.dart';
import 'package:dwo_desktop/features/connection/state/connection_controller.dart'
    as connections;
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/page/settings_page.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/management_fixtures.dart';
import 'support/scripted_repository.dart';

class _Profiles extends connections.ConnectionController {
  @override
  Future<connections.ConnectionState> build() async =>
      const connections.ConnectionState(
        activeId: 'local',
        connections: [
          ConnectionProfile.local(),
          ConnectionProfile(id: 'mac', name: 'MacBook', pairingHostId: 'mac'),
        ],
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadDwoFonts);

  for (final (platform, label, model) in [
    (TargetPlatform.android, 'Android', 'Pixel 9 Pro'),
    (TargetPlatform.iOS, 'iOS', 'iPhone16,1'),
  ]) {
    test(
      '$label pairing prefers the device name, then model, then platform',
      () async {
        debugDefaultTargetPlatformOverride = platform;
        const channel = MethodChannel('com.dwoagent.mobile/pairing');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        addTearDown(() {
          debugDefaultTargetPlatformOverride = null;
          messenger.setMockMethodCallHandler(channel, null);
        });
        final info = <String, String?>{'name': ' 小明的手机 ', 'model': model};
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'deviceInfo');
          return info;
        });
        expect(await pairingDeviceName(), '小明的手机');
        for (final invalid in [
          null,
          '  ',
          'LOCALHOST',
          'localhost.localdomain',
          platform == TargetPlatform.iOS ? 'iPhone' : 'Android',
          '127.0.0.1',
          '::1',
        ]) {
          info['name'] = invalid;
          expect(await pairingDeviceName(), model);
        }
        info['model'] = 'unknown';
        expect(await pairingDeviceName(), label);
        info['name'] = '📱' * 65;
        expect(await pairingDeviceName(), '📱' * 64);
        messenger.setMockMethodCallHandler(channel, null);
        expect(await pairingDeviceName(), label);
      },
    );
  }

  Future<void> pumpPage(WidgetTester tester, {bool pending = false}) async {
    const id = '7f05ef4e-1b3b-4824-a4cd-c54ed4bf7c2a';
    final device = <String, Object?>{
      'id': id,
      'name': 'localhost',
      'lastUsedAt': 1797408000,
      'allowTerminal': false,
    };
    final devices = [if (!pending) device];
    final responses = <String, Object?>{
      'device.list': {'devices': devices},
      'device.invite.add': {
        'inviteLink': DeviceInvite(
          hostId: id,
          name: '本机',
          routes: [Uri.parse('wss://example.test/')],
          token: 'A' * 43,
          expires: DateTime.now().add(const Duration(minutes: 15)),
        ).link,
      },
      'websocket.get': {'enabled': true, 'mode': 'lan', 'port': 7878},
      'daemon.get': {
        'autostart': true,
        'powerPolicy': {'supported': true},
      },
      'device.pending.get': {'request': pending ? device : null},
      'device.pending.set': <String, Object?>{},
      'device.set': <String, Object?>{},
      'device.terminal.set': <String, Object?>{},
    };
    final repo = scriptedRepository(
      responses,
      local: true,
      methods: responses.keys.toList(),
      onRequest: (method, params) {
        if (method == 'device.pending.set') {
          expect(params, {'id': id, 'allow': true});
          devices.add(device);
        }
        if (method == 'device.set') {
          expect(params['id'], id);
          device['name'] = params['name'];
        }
        if (method == 'device.terminal.set') {
          expect(params['id'], id);
          expect(params['allow'], isA<bool>());
          device['allowTerminal'] = params['allow'];
        }
      },
    );
    tester.view.physicalSize = const Size(960, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...managementFixtureOverrides,
          connections.connectionControllerProvider.overrideWith(_Profiles.new),
          daemonConnectionProvider.overrideWithValue(repo.connection),
          localDeviceConnectionProvider.overrideWith(
            (ref) async => repo.connection,
          ),
          daemonEventsProvider.overrideWith((ref) => const Stream.empty()),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('zh'),
          supportedLocales: const [Locale('zh'), Locale('en')],
          localizationsDelegates: const [
            DwoL10n.delegate,
            ...AppLocalizations.localizationsDelegates,
          ],
          theme: dwoMaterialTheme(Brightness.light),
          home: const Scaffold(
            body: Stack(
              children: [
                SettingsPage(section: SettingsSection.connection),
                DeviceApprovalMonitor(),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('separate entry points go directly to receive and invite', (
    tester,
  ) async {
    await pumpPage(tester);
    for (final title in [
      '远程访问',
      '允许其他设备访问本机',
      '本机后台服务',
      '开机自启',
      '防止睡眠',
      '完全退出',
    ]) {
      expect(find.text(title), findsOneWidget);
    }
    await tester.tap(find.text('连接其他电脑'));
    await tester.pumpAndSettle();
    expect(find.text('粘贴链接'), findsOneWidget);
    expect(find.text('选择二维码图片'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('生成邀请'));
    await tester.pumpAndSettle();
    expect(find.text('复制邀请链接'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('legacy localhost is identifiable and can be renamed in place', (
    tester,
  ) async {
    await pumpPage(tester);
    expect(find.textContaining('localhost'), findsNothing);
    expect(find.text('未命名设备 · 7C2A'), findsOneWidget);
    await tester.tap(find.text('管理授权'));
    await tester.pumpAndSettle();
    expect(find.textContaining('上次使用'), findsOneWidget);
    await tester.tap(find.text('命名'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), '我的手机');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('confirm-rename-device')));
    await tester.pumpAndSettle();
    expect(find.text('我的手机'), findsWidgets);
    expect(find.textContaining('未命名设备'), findsNothing);
  });

  testWidgets('terminal access requires a separate, reversible confirmation', (
    tester,
  ) async {
    await pumpPage(tester);
    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.text('管理授权'));
    await tap(find.text('允许终端'));
    expect(find.textContaining('系统账户'), findsOneWidget);
    await tap(find.text('取消'));
    await tap(find.text('允许终端'));
    final confirm = find.byKey(const ValueKey('confirm-device-terminal'));
    await tap(confirm);
    await tap(find.text('关闭终端'));
    expect(find.textContaining('自动重连'), findsOneWidget);
    await tap(confirm);
    expect(find.text('允许终端'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('approval saves a local alias on the approved ID', (
    tester,
  ) async {
    await pumpPage(tester, pending: true);
    expect(find.text('允许新设备连接？'), findsOneWidget);
    expect(find.textContaining('localhost'), findsNothing);
    await tester.enterText(find.byType(EditableText), '旅行手机');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('confirm-approve-device')));
    await tester.pumpAndSettle();
    expect(find.text('旅行手机'), findsOneWidget);
  });
}
