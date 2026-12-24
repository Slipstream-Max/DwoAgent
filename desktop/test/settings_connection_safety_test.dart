import 'dart:async';

import 'package:dwo_desktop/design/components/dwo_button.dart';
import 'package:dwo_desktop/design/components/dwo_icon_button.dart';
import 'package:dwo_desktop/design/components/dwo_switch.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/daemon/daemon_repository.dart';
import 'package:dwo_desktop/features/settings/dialog/lan_mode_dialog.dart';
import 'package:dwo_desktop/features/settings/dialog/websocket_toggle_dialog.dart';
import 'package:dwo_desktop/features/settings/dialog/reset_websocket_token_dialog.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/page/settings_page.dart';
import 'package:dwo_desktop/features/settings/state/management_state.dart';
import 'package:dwo_desktop/features/settings/state/settings_controller.dart';
import 'package:dwo_desktop/features/settings/state/websocket_addresses.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'support/dwo_fonts.dart';
import 'support/management_fixtures.dart';
import 'support/scripted_repository.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  late ProviderContainer container;

  Future<void> pumpSettings(
    WidgetTester tester, {
    WebsocketMode mode = WebsocketMode.local,
    bool enabled = true,
    Brightness brightness = Brightness.dark,
    String language = 'zh',
    List<String> addresses = const [],
    double width = 1192,
    bool powerPolicy = false,
    bool useManagementFixture = true,
    List<Override> extraOverrides = const [],
  }) async {
    resetManagementCommandCalls();
    container = ProviderContainer(
      overrides: [
        ...managementGuiFixtures(
          settings: () => FixtureSettingsController(
            fixture: managementSettingsFixture.copyWith(
              wsEnabled: enabled,
              wsMode: mode,
              powerPolicySupported: powerPolicy,
            ),
          ),
        ).where(
          (override) =>
              useManagementFixture ||
              override.origin != managementFixtureProvider,
        ),
        websocketAddressesProvider.overrideWith((ref) async => addresses),
        ...extraOverrides,
      ],
    );
    addTearDown(container.dispose);
    tester.view.physicalSize = Size(width, 755);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: Locale(language),
          localizationsDelegates: const [
            DwoL10n.delegate,
            // Same compatibility imports as the application root.
            // ignore: deprecated_member_use
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            // ignore: deprecated_member_use
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('zh'), Locale('en')],
          theme: dwoMaterialTheme(brightness),
          builder: (context, child) =>
              child!,
          home: const Scaffold(
            body: SettingsPage(section: SettingsSection.connection),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('电源计划开关拨完跟着 daemon 状态走', (tester) async {
    final repo = scriptedRepository(
      {
        'daemon.set': {
          'healthy': true,
          'autostart': false,
          'powerPolicy': {
            'enabled': true,
            'supported': true,
            'platform': 'windows',
          },
        },
        'daemon.get': {
          'healthy': true,
          'autostart': false,
          'powerPolicy': {
            'enabled': true,
            'supported': true,
            'platform': 'windows',
          },
        },
      },
      methods: ['daemon.get', 'daemon.set'],
      local: true,
    );
    await pumpSettings(
      tester,
      powerPolicy: true,
      extraOverrides: [
        daemonRepositoryProvider.overrideWithValue(repo),
        daemonConnectionProvider.overrideWithValue(repo.connection),
      ],
    );
    DwoSwitch powerSwitch() =>
        tester.widget<DwoSwitch>(find.byType(DwoSwitch).at(1));
    expect(powerSwitch().value, isFalse);
    expect(powerSwitch().onChanged, isNotNull);

    await tester.tap(find.byType(DwoSwitch).at(1));
    await tester.pumpAndSettle();

    expect(managementCommandCalls.last.method, 'daemon.set');
    expect(managementCommandCalls.last.params, {'powerPolicy': true});
    expect(powerSwitch().value, isTrue);
  });

  const windowChannel = MethodChannel('window_manager');

  Future<void> confirmShutdown(WidgetTester tester) async {
    final quit = find.byKey(const ValueKey('daemon-stop-button'));
    await tester.tap(quit);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-daemon-shutdown')));
    await tester.pumpAndSettle();
  }

  testWidgets('完全退出先等本机 IPC 释放，再走正常关窗', (tester) async {
    final calls = <String>[];
    final released = Completer<void>();
    final repo = scriptedRepository(
      {
        'daemon.stop': {'stopping': true},
      },
      local: true,
      methods: ['daemon.stop'],
      onRequest: (method, _) => calls.add(method),
      onClose: () {
        calls.add('ipc.close');
        return released.future;
      },
    );
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(windowChannel, (call) async {
      calls.add('window.${call.method}');
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(windowChannel, null));

    await pumpSettings(
      tester,
      useManagementFixture: false,
      extraOverrides: [
        daemonConnectionProvider.overrideWithValue(repo.connection),
        daemonRepositoryProvider.overrideWithValue(repo),
      ],
    );
    await confirmShutdown(tester);
    expect(calls, ['daemon.stop', 'ipc.close']);

    // No duplicate shutdown requests while native I/O is still draining.
    await tester.tap(find.byKey(const ValueKey('daemon-stop-button')));
    await tester.pumpAndSettle();
    expect(calls, ['daemon.stop', 'ipc.close']);

    released.complete();
    await tester.pumpAndSettle();
    expect(calls, ['daemon.stop', 'ipc.close', 'window.close']);
  });

  testWidgets('后端拒绝退出时不关闭桌面', (tester) async {
    final calls = <String>[];
    final repo = scriptedRepository(
      {'daemon.stop': const ScriptedError('Shutdown rejected')},
      local: true,
      methods: ['daemon.stop'],
      onRequest: (method, _) => calls.add(method),
      onClose: () async => calls.add('ipc.close'),
    );
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(windowChannel, (call) async {
      calls.add('window.${call.method}');
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(windowChannel, null));

    await pumpSettings(
      tester,
      useManagementFixture: false,
      extraOverrides: [
        daemonConnectionProvider.overrideWithValue(repo.connection),
        daemonRepositoryProvider.overrideWithValue(repo),
      ],
    );
    await confirmShutdown(tester);
    expect(calls, ['daemon.stop']);
    expect(
      container.read(managementStatusProvider('settings')).error,
      contains('Shutdown rejected'),
    );
    await tester.pump(const Duration(seconds: 3)); // Dismiss the error toast.
  });

  Finder getConfirm() => find.byKey(const ValueKey('confirm-lan-mode'));
  DwoButton confirmButton(WidgetTester tester) =>
      tester.widget<DwoButton>(getConfirm());
  final websocketToggle = find.byKey(const ValueKey('toggle-websocket'));
  final copyBoth = find.byKey(const ValueKey('copy-websocket-connection'));

  testWidgets('desktop pairs fields and copy both uses the selected URL', (
    tester,
  ) async {
    const first = 'ws://192.0.2.10:7878';
    const second = 'wss://example.test/dwo';
    final copied = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await pumpSettings(tester, addresses: [first, second]);
    double y(String name) => tester.getCenter(find.text(name)).dy;
    expect(y('IP 模式'), closeTo(y('端口'), 0.1));
    expect(y('WS 地址'), closeTo(y('Token'), 0.1));
    expect(find.text(second), findsNothing);
    await tester.tap(find.byKey(const ValueKey('select-websocket-address')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(second));
    await tester.pumpAndSettle();
    expect(find.text(first), findsNothing);
    expect(find.text('connection-token-fixture'), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('copy-websocket-address-$second')),
    );
    await tester.tap(copyBoth);
    await tester.pumpAndSettle();
    expect(copied, [second, 'WS 地址: $second\nToken: connection-token-fixture']);
    expect(find.text('connection-token-fixture'), findsNothing);
    await tester.pump(const Duration(milliseconds: 1200));
  });

  testWidgets('narrow pane stacks fields and disables incomplete copy', (
    tester,
  ) async {
    await pumpSettings(tester, width: 480, language: 'en');
    double y(String name) => tester.getCenter(find.text(name)).dy;
    expect(y('IP mode'), lessThan(y('Port')));
    expect(y('WebSocket URL'), lessThan(y('Token')));
    expect(tester.widget<DwoButton>(copyBoth).onPressed, isNull);
    expect(
      tester
          .widget<DwoIconButton>(find.byKey(const ValueKey('copy-Token')))
          .onPressed,
      isNotNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'LAN requires five seconds and confirmation before sending a write',
    (tester) async {
      await pumpSettings(tester);
      await tester.tap(find.byIcon(FLucideIcons.network));
      await tester.pumpAndSettle();
      expect(find.byType(LanModeDialog), findsOneWidget);
      expect(confirmButton(tester).label, '确定 (5s)');
      expect(confirmButton(tester).onPressed, isNull);
      await tester.tap(getConfirm());
      expect(managementCommandCalls, isEmpty);
      await tester.pump(const Duration(seconds: 4));
      expect(confirmButton(tester).onPressed, isNull);
      expect(confirmButton(tester).label, '确定 (1s)');
      await tester.pump(const Duration(seconds: 1));
      expect(confirmButton(tester).onPressed, isNotNull);
      await tester.tap(getConfirm());
      await tester.pumpAndSettle();
      expect(managementCommandCalls.single.method, 'websocket.set');
      expect(managementCommandCalls.single.params, {'mode': 'lan'});
      expect(
        container.read(settingsControllerProvider).requireValue.wsMode,
        WebsocketMode.lan,
      );
    },
  );

  testWidgets('cancelling LAN does not write and reopening starts at five', (
    tester,
  ) async {
    await pumpSettings(tester);
    await tester.tap(find.byIcon(FLucideIcons.network));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(managementCommandCalls, isEmpty);
    expect(
      container.read(settingsControllerProvider).requireValue.wsMode,
      WebsocketMode.local,
    );
    await tester.tap(find.byIcon(FLucideIcons.network));
    await tester.pumpAndSettle();
    expect(confirmButton(tester).label, '确定 (5s)');
    expect(confirmButton(tester).onPressed, isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  testWidgets('enabling a saved LAN configuration also requires confirmation', (
    tester,
  ) async {
    await pumpSettings(tester, mode: WebsocketMode.lan, enabled: false);
    await tester.tap(websocketToggle);
    await tester.pumpAndSettle();
    expect(find.byType(WebsocketToggleDialog), findsOneWidget);
    expect(managementCommandCalls, isEmpty);
    await tester.pump(const Duration(seconds: 5));
    await tester.tap(find.byKey(const ValueKey('confirm-websocket-toggle')));
    await tester.pumpAndSettle();
    expect(managementCommandCalls.single.method, 'websocket.set');
    expect(managementCommandCalls.single.params, {'enabled': true});
  });

  testWidgets('switching to local has no countdown', (tester) async {
    await pumpSettings(tester, mode: WebsocketMode.lan);
    await tester.tap(find.byIcon(FLucideIcons.monitor));
    await tester.pumpAndSettle();
    expect(find.byType(LanModeDialog), findsNothing);
    expect(managementCommandCalls.single.method, 'websocket.set');
    expect(managementCommandCalls.single.params, {'mode': 'local'});
  });

  for (final enabled in [false, true]) {
    testWidgets(
      'WebSocket toggle from $enabled waits five seconds and can cancel',
      (tester) async {
        await pumpSettings(tester, enabled: enabled);
        await tester.tap(websocketToggle);
        await tester.pumpAndSettle();
        final confirm = find.byKey(const ValueKey('confirm-websocket-toggle'));
        expect(tester.widget<DwoButton>(confirm).onPressed, isNull);
        await tester.tap(confirm);
        expect(managementCommandCalls, isEmpty);
        await tester.pump(const Duration(seconds: 4));
        expect(tester.widget<DwoButton>(confirm).onPressed, isNull);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(managementCommandCalls, isEmpty);
        expect(
          container.read(settingsControllerProvider).requireValue.wsEnabled,
          enabled,
        );
        await tester.tap(websocketToggle);
        await tester.pumpAndSettle();
        expect(tester.widget<DwoButton>(confirm).label, contains('(5s)'));
        await tester.pump(const Duration(seconds: 5));
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        expect(managementCommandCalls.single.method, 'websocket.set');
        expect(managementCommandCalls.single.params, {'enabled': !enabled});
      },
    );
  }

  testWidgets('token reset requires confirmation and sends the reset RPC', (
    tester,
  ) async {
    await pumpSettings(tester);
    final reset = find.byKey(const ValueKey('reset-websocket-token'));
    await tester.tap(reset);
    await tester.pumpAndSettle();
    expect(find.byType(ResetWebsocketTokenDialog), findsOneWidget);
    expect(managementCommandCalls, isEmpty);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(managementCommandCalls, isEmpty);
    await tester.tap(reset);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('confirm-reset-websocket-token')),
    );
    await tester.pumpAndSettle();
    expect(managementCommandCalls.single.method, 'websocket.token.reset');
    expect(managementCommandCalls.single.params, isEmpty);
    expect(find.byType(ResetWebsocketTokenDialog), findsNothing);
  });

  for (final brightness in Brightness.values) {
    testWidgets('LAN dialog ${brightness.name} matches the app dialogs', (
      tester,
    ) async {
      await pumpSettings(tester, brightness: brightness);
      await tester.tap(find.byIcon(FLucideIcons.network));
      await tester.pumpAndSettle();
      expect(find.textContaining('点击「生成邀请」'), findsOneWidget);
      await expectLater(
        find.byType(LanModeDialog),
        matchesGoldenFile('goldens/lan_confirmation_${brightness.name}.png'),
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    }, tags: 'golden');
  }

  testWidgets('token reset English dialog fits the shared shell', (
    tester,
  ) async {
    await pumpSettings(tester, language: 'en');
    await tester.tap(find.byKey(const ValueKey('reset-websocket-token')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(ResetWebsocketTokenDialog),
      matchesGoldenFile('goldens/reset_websocket_token_en.png'),
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  }, tags: 'golden');
}
