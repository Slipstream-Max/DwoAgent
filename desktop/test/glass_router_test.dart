import 'dart:async';

import 'package:dwo_desktop/app.dart';
import 'package:dwo_desktop/app_shell/startup_window.dart';
import 'package:dwo_desktop/design/components/dwo_brand_mark.dart';
import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/design/components/dwo_button.dart';
import 'package:dwo_desktop/design/components/dwo_glass_window.dart';
import 'package:dwo_desktop/design/components/dwo_popup.dart';
import 'package:dwo_desktop/features/connection/data/connection_repository.dart';
import 'package:dwo_desktop/features/connection/dialog/connection_form_dialog.dart';
import 'package:dwo_desktop/features/connection/model/connection_profile.dart';
import 'package:dwo_desktop/features/connection/state/connection_controller.dart';
import 'package:dwo_desktop/features/connection/widget/local_connection_gate.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/popup/device_menu_popup.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/management_fixtures.dart';

class _FailingConnector extends DaemonConnector {
  _FailingConnector() : super(const LocalDaemonLauncher());
  final attempts = <ConnectionProfile>[];
  @override
  Future<DaemonConnection> open(
    ConnectionProfile profile,
    ConnectionCredentials tokens, {
    EventResume? resumeState,
  }) async {
    attempts.add(profile);
    throw StateError('Test backend unavailable');
  }
}

class _HoldingConnector extends DaemonConnector {
  _HoldingConnector() : super(const LocalDaemonLauncher());
  final attempts = <Completer<DaemonConnection>>[];

  @override
  Future<DaemonConnection> open(
    ConnectionProfile profile,
    ConnectionCredentials tokens, {
    EventResume? resumeState,
  }) {
    final attempt = Completer<DaemonConnection>();
    attempts.add(attempt);
    return attempt.future;
  }
}

double _gateOpacity(WidgetTester tester) => tester
    .widget<LocalConnectionGate>(find.byType(LocalConnectionGate))
    .opacity;

void main() {
  testWidgets(
    'instant success keeps logo for 600ms then fades over shell for 1s',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...managementGuiFixtureOverrides,
            localStartupProvider.overrideWith((ref) async {}),
          ],
          child: const DwoApp(),
        ),
      );
      await tester.pump();
      expect(find.byType(DwoBrandMark), findsOneWidget);
      expect(
        tester.widget<DwoBrandMark>(find.byType(DwoBrandMark)).spinning,
        isTrue,
      );
      expect(find.text('重试'), findsNothing);
      expect(find.text('日志'), findsNothing);
      final logo = tester.element(find.byType(DwoBrandMark));
      final shell = find.byType(ShellPage, skipOffstage: false);
      final mountedShell = tester.element(shell);
      expect(find.byType(ShellPage), findsNothing);
      await tester.pump(const Duration(milliseconds: 599));
      expect(_gateOpacity(tester), 1);
      expect(find.byType(ShellPage), findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      expect(_gateOpacity(tester), 1);
      expect(tester.element(find.byType(ShellPage)), same(mountedShell));
      await tester.pump(const Duration(milliseconds: 500));
      expect(tester.element(find.byType(DwoBrandMark)), same(logo));
      expect(
        _gateOpacity(tester),
        closeTo(1 - Curves.easeOut.transform(0.5), 0.001),
      );
      for (final layer in [shell, find.byType(LocalConnectionGate)]) {
        expect(
          find.ancestor(of: layer, matching: find.byType(AnimatedOpacity)),
          findsNothing,
        );
      }
      await tester.pump(const Duration(milliseconds: 501));
      expect(find.byType(LocalConnectionGate), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('reduced motion enters shell after minimum without a fade', (
    tester,
  ) async {
    tester.binding.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
      tester.binding.platformDispatcher.clearAccessibilityFeaturesTestValue,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...managementGuiFixtureOverrides,
          localStartupProvider.overrideWith((ref) async {}),
        ],
        child: const DwoApp(),
      ),
    );
    await tester.pump();
    expect(find.byType(DwoBrandMark), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(find.byType(LocalConnectionGate), findsNothing);
    expect(find.byType(ShellPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a new connection attempt interrupts the fade without resetting the shell',
    (tester) async {
      final retry = Completer<void>();
      var attempts = 0;
      final container = ProviderContainer(
        overrides: [
          ...managementGuiFixtureOverrides,
          localStartupProvider.overrideWith(
            (ref) => ++attempts == 1 ? Future<void>.value() : retry.future,
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(container: container, child: const DwoApp()),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 300));
      final shell = tester.element(find.byType(ShellPage));
      expect(_gateOpacity(tester), lessThan(1));
      container.invalidate(localStartupProvider);
      await tester.pump();
      expect(find.byType(ShellPage), findsNothing);
      expect(_gateOpacity(tester), 1);
      retry.complete();
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 599));
      expect(find.byType(ShellPage), findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      expect(_gateOpacity(tester), 1);
      expect(tester.element(find.byType(ShellPage)), same(shell));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(LocalConnectionGate), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('connection readiness starts a fresh complete 600ms logo hold', (
    tester,
  ) async {
    final ready = Completer<void>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...managementGuiFixtureOverrides,
          localStartupProvider.overrideWith((ref) => ready.future),
        ],
        child: const DwoApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(_gateOpacity(tester), 1);
    expect(find.byType(ShellPage), findsNothing);
    ready.complete();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 599));
    expect(_gateOpacity(tester), 1);
    expect(find.byType(ShellPage), findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.byType(ShellPage), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1001));
    expect(find.byType(LocalConnectionGate), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hidden acrylic preparation does not consume the logo hold', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        ...managementGuiFixtureOverrides,
        localStartupProvider.overrideWith((ref) async {}),
      ],
    );
    addTearDown(container.dispose);
    container.read(startupWindowVisibleProvider.notifier).setVisible(false);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const DwoApp()),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(_gateOpacity(tester), 1);
    expect(find.byType(ShellPage), findsNothing);
    container.read(startupWindowVisibleProvider.notifier).setVisible(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 599));
    expect(_gateOpacity(tester), 1);
    expect(find.byType(ShellPage), findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.byType(ShellPage), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1001));
    expect(find.byType(LocalConnectionGate), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    '10s deadline clears pending attempt and retry rejects stale error',
    (tester) async {
      final connector = _HoldingConnector();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...managementGuiFixtureOverrides,
            daemonConnectorProvider.overrideWithValue(connector),
          ],
          child: const DwoApp(),
        ),
      );
      await tester.pump();
      expect(connector.attempts, hasLength(1));
      final container = ProviderScope.containerOf(
        tester.element(find.byType(DwoApp)),
      );
      await tester.pump(const Duration(milliseconds: 9999));
      expect(find.text('本机后端连接超时'), findsNothing);
      expect(find.text('重试'), findsNothing);
      expect(find.byType(DwoBrandMark), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(find.text('本机后端连接超时'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('日志'), findsOneWidget);
      expect(
        container.read(connectionControllerProvider).requireValue.pendingId,
        isNull,
      );
      await tester.tap(find.byKey(const ValueKey('reconnect-local')));
      await tester.pump();
      await tester.pump();
      expect(connector.attempts, hasLength(2));
      expect(find.text('本机后端连接超时'), findsNothing);
      expect(find.text('重试'), findsNothing);
      connector.attempts.first.completeError(StateError('stale attempt'));
      await tester.pump();
      expect(find.text('本机后端连接失败'), findsNothing);
      expect(
        container.read(connectionControllerProvider).requireValue.pendingId,
        isNotNull,
      );
      connector.attempts.last.completeError(
        StateError('current attempt failed'),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('本机后端连接失败'), findsOneWidget);
      expect(find.textContaining('current attempt failed'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('disposing while connecting cancels the startup deadline', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...managementGuiFixtureOverrides,
          daemonConnectorProvider.overrideWithValue(_HoldingConnector()),
        ],
        child: const DwoApp(),
      ),
    );
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'local-first startup and retry use settings glass, not chat content',
    (tester) async {
      tester.view.physicalSize = const Size(1192, 755);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final connector = _FailingConnector();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...managementGuiFixtureOverrides,
            daemonConnectorProvider.overrideWithValue(connector),
          ],
          child: const DwoApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(connector.attempts, hasLength(1));
      expect(connector.attempts.single.isLocal, isTrue);
      expect(find.byType(LocalConnectionGate), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(LocalConnectionGate),
          matching: find.byType(DwoPopupPanel),
        ),
        findsNothing,
      );
      expect(find.byType(ShellPage), findsNothing);
      expect(find.byType(DwoGlassBackdrop), findsNothing);
      expect(find.text('本机后端连接失败'), findsOneWidget);
      expect(find.text('日志'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('reconnect-local')));
      await tester.pumpAndSettle();
      expect(connector.attempts, hasLength(2));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'successful startup opens shell without an outer connection page',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...managementGuiFixtureOverrides,
            localStartupProvider.overrideWith((ref) async {}),
          ],
          child: const DwoApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ShellPage), findsOneWidget);
      expect(find.byType(LocalConnectionGate), findsNothing);
      expect(find.text('退出登录'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('device popup keeps failed remote entry retryable', (
    tester,
  ) async {
    final connector = _FailingConnector();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...managementGuiFixtureOverrides,
          daemonConnectorProvider.overrideWithValue(connector),
        ],
        child: const MaterialApp(home: Material(child: DeviceMenuPopup())),
      ),
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(DeviceMenuPopup));
    final container = ProviderScope.containerOf(context);
    final controller = container.read(connectionControllerProvider.notifier);
    await controller.addConnection(
      name: 'Office',
      address: 'ws://127.0.0.1:12345',
      tokens: const ConnectionCredentials(token: 'test-token'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('device-menu-toggle')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Office'));
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsOneWidget);
    expect(find.byType(LocalConnectionGate), findsNothing);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(connector.attempts.where((item) => !item.isLocal), hasLength(2));
    expect(find.text('退出登录'), findsNothing);
    expect(find.text('设置'), findsOneWidget);
  });

  testWidgets('adding a device no longer exposes default-device settings', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: managementGuiFixtureOverrides,
        child: const MaterialApp(
          home: Material(
            child: ConnectionFormDialog(mode: ConnectionFormMode.create),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('添加设备'), findsOneWidget);
    expect(find.text('设为默认连接'), findsNothing);
    expect(find.byType(TextField), findsNWidgets(3));
    expect(find.byType(DwoButton), findsNWidgets(3));
    expect(tester.takeException(), isNull);
  });
}
