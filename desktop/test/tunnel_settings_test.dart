import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/connection/data/device_pairing.dart';
import 'package:dwo_desktop/features/connection/dialog/device_authorizations.dart';
import 'package:dwo_desktop/features/settings/dialog/tunnel_settings_dialog.dart';
import 'package:dwo_desktop/features/settings/widget/device_connections_section.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/scripted_repository.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  Future<void> pumpIncoming(
    WidgetTester tester, {
    required Map<String, Object?> responses,
    required List<({String method, Map<String, Object?> params})> calls,
  }) async {
    final repo = scriptedRepository(
      responses,
      local: true,
      methods: const [
        'device.invite.add',
        'websocket.get',
        'websocket.set',
        'tunnel.list',
        'tunnel.set',
        'tunnel.trust',
        'tunnel.test',
      ],
      onRequest: (m, p) {
        calls.add((method: m, params: p));
        if (m == 'tunnel.set' && responses['tunnel.list'] is Map) {
          final list = responses['tunnel.list']! as Map<String, Object?>;
          if (p['enabled'] is bool) list['enabled'] = p['enabled'];
          if (p['channels'] is List) list['activeChannels'] = p['channels'];
        }
      },
    );
    final container = ProviderContainer(
      overrides: [
        localDeviceConnectionProvider.overrideWith(
          (ref) async => repo.connection,
        ),
        daemonEventsProvider.overrideWith((ref) => const Stream.empty()),
        authorizedDevicesProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(container.dispose);
    tester.view.physicalSize = const Size(900, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('zh'),
          localizationsDelegates: const [
            DwoL10n.delegate,
            // ignore: deprecated_member_use
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            // ignore: deprecated_member_use
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('zh'), Locale('en')],
          theme: dwoMaterialTheme(Brightness.dark),
          builder: (context, child) => child!,
          home: const Scaffold(
            body: Padding(
              padding: EdgeInsets.all(24),
              child: IncomingDeviceSettings(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('三个内置渠道单独开关且无需脚本授权', (tester) async {
    final calls = <({String method, Map<String, Object?> params})>[];
    const names = ['Iroh', 'EasyTier', 'OpenTunnel'];
    await pumpIncoming(
      tester,
      calls: calls,
      responses: {
        'websocket.get': {
          'enabled': false,
          'public': {'enabled': false},
        },
        'tunnel.list': {
          'enabled': false,
          'plugins': [
            {'id': 'cloudflare', 'name': 'Cloudflare Tunnel'},
            {'id': 'opentunnel', 'name': 'OpenTunnel'},
          ],
          'builtins': [
            for (final name in names)
              {
                'id': 'builtin-${name.toLowerCase()}',
                'name': name,
                'runtimeAvailable': true,
              },
          ],
        },
        'tunnel.set': <String, Object?>{},
      },
    );
    await tester.tap(find.text('跨网络连接'));
    await tester.pumpAndSettle();
    expect(find.byType(TunnelSettingsDialog), findsOneWidget);
    expect(find.byKey(const ValueKey('tunnel-open-dir')), findsNothing);
    expect(find.text('Cloudflare Tunnel'), findsNothing);
    expect(find.text('OpenTunnel'), findsOneWidget);
    final ids = <String>[];
    for (final name in names) {
      final id = 'builtin-${name.toLowerCase()}';
      ids.add(id);
      await tester.tap(find.byKey(ValueKey('tunnel-switch-$id')));
      await tester.pumpAndSettle();
      expect(calls.where((c) => c.method == 'tunnel.set').last.params, {
        'channels': List.of(ids),
        'enabled': true,
      });
    }
    for (final id in ids.reversed) {
      await tester.tap(find.byKey(ValueKey('tunnel-switch-$id')));
      await tester.pumpAndSettle();
    }
    expect(calls.where((c) => c.method == 'tunnel.set').last.params, {
      'channels': <String>[],
      'enabled': false,
    });
    expect(
      calls.where(
        (c) => c.method == 'tunnel.trust' || c.method == 'tunnel.test',
      ),
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('显示跨网络连接状态，缺少内置组件时仍可关闭已选渠道', (tester) async {
    final calls = <({String method, Map<String, Object?> params})>[];
    await pumpIncoming(
      tester,
      calls: calls,
      responses: {
        'websocket.get': {
          'enabled': true,
          'public': {
            'enabled': true,
            'channels': ['builtin-iroh'],
          },
          'publicEndpoints': ['iroh://test/'],
        },
        'tunnel.list': {
          'enabled': true,
          'activeChannels': ['builtin-iroh'],
          'builtins': [
            {'id': 'builtin-iroh', 'name': 'Iroh', 'runtimeAvailable': false},
            {
              'id': 'builtin-easytier',
              'name': 'EasyTier',
              'runtimeAvailable': false,
            },
          ],
        },
        'tunnel.set': <String, Object?>{},
      },
    );
    expect(find.text('1 条已连接'), findsOneWidget);
    await tester.tap(find.text('跨网络连接'));
    await tester.pumpAndSettle();
    expect(find.text('未找到内置连接组件，请更新桌面端'), findsNWidgets(2));
    await tester.tap(
      find.byKey(const ValueKey('tunnel-switch-builtin-easytier')),
    );
    await tester.pumpAndSettle();
    expect(calls.where((c) => c.method == 'tunnel.set'), isEmpty);
    await tester.tap(find.byKey(const ValueKey('tunnel-switch-builtin-iroh')));
    await tester.pumpAndSettle();
    expect(
      calls.where((c) => c.method == 'tunnel.set').single.params['enabled'],
      isFalse,
    );
  });
}
