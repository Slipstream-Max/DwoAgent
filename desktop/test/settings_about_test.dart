import 'dart:convert';
import 'dart:io';

import 'package:dwo_desktop/app_shell/startup_window.dart';
import 'package:dwo_desktop/design/components/dwo_button.dart';
import 'package:dwo_desktop/design/components/dwo_brand_mark.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/settings/data/about_cloud.dart';
import 'package:dwo_desktop/features/settings/data/update_installer.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/page/settings_page.dart';
import 'package:dwo_desktop/features/settings/state/about_controller.dart';
import 'package:dwo_desktop/features/settings/widget/about_diagnostics_prompt.dart';
import 'package:dwo_desktop/features/settings/widget/auto_update_banner.dart';
import 'package:dwo_desktop/storage/app_paths.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('startup opens a safe preview and discard consumes it', (
    tester,
  ) async {
    final now = DateTime.utc(2026, 11, 21, 8);
    final store = InMemoryStorage({
      'about.autoCheck': false,
      'about.diagnosticsSince': now
          .subtract(const Duration(hours: 1))
          .millisecondsSinceEpoch,
    });
    final controller = (await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('about_prompt_test_');
      addTearDown(() => dir.delete(recursive: true));
      await File('${dir.path}/dwo.2026-11-21.jsonl').writeAsString(
        '${jsonEncode({'timestamp': now.subtract(const Duration(minutes: 1)).toIso8601String(), 'target': 'dwo', 'level': 'ERROR', 'event': 'daemon.failed', 'message': 'sensitive data'})}\n',
      );
      final review = AboutController(
        storage: store,
        cloud: AboutCloud(
          updateEndpoint: '',
          diagnosticsEndpoint: '',
          productVersion: null,
          platform: 'windows',
          arch: 'arm64',
        ),
        logDirectory: dir,
        clock: () => now,
      );
      await review.start();
      return review;
    }))!;
    addTearDown(controller.dispose);
    final container = ProviderContainer(
      overrides: [aboutControllerProvider.overrideWithValue(controller)],
    );
    addTearDown(container.dispose);
    final visible = container.read(startupWindowVisibleProvider.notifier);
    visible.setVisible(false);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          builder: (context, child) =>
              child!,
          home: const AboutDiagnosticsPrompt(
            child: Material(child: Text('home')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('崩溃报告预览'), findsNothing);
    visible.setVisible(true);
    await tester.pumpAndSettle();
    expect(find.text('崩溃报告预览'), findsOneWidget);
    expect(
      find.textContaining('daemon.failed', findRichText: true),
      findsOneWidget,
    );
    expect(
      find.textContaining('sensitive data', findRichText: true),
      findsNothing,
    );
    final send = tester.widget<DwoButton>(
      find.ancestor(of: find.text('确认发送'), matching: find.byType(DwoButton)),
    );
    expect(send.onPressed, isNull);
    await tester.tap(find.text('不发送'));
    await tester.pumpAndSettle();
    expect(controller.pending, isNull);
    expect(find.text('崩溃报告预览'), findsNothing);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'About identity order and settings fit a narrow $brightness view',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(375, 755);
        addTearDown(tester.view.reset);
        final controller = AboutController(
          storage: InMemoryStorage(),
          cloud: AboutCloud(
            updateEndpoint: '',
            diagnosticsEndpoint: '',
            productVersion: '8.3.1',
            platform: 'windows',
            arch: 'arm64',
          ),
        );
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [aboutControllerProvider.overrideWithValue(controller)],
            child: MaterialApp(
              theme: dwoMaterialTheme(brightness),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(1.25),
                  disableAnimations: true,
                ),
                child: Material(child: child),
              ),
              home: const SettingsPage(section: SettingsSection.about),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final identity = [
          find.byType(DwoBrandMark),
          find.text('8.3.1'),
          find.text('赤铎'),
          find.text('DwoAgent'),
        ];
        for (var i = 0; i < identity.length; i++) {
          final center = tester.getCenter(identity[i]);
          expect(center.dx, closeTo(375 / 2, 1));
          if (i != 0) {
            expect(
              center.dy,
              greaterThan(tester.getCenter(identity[i - 1]).dy),
            );
          }
        }
        expect(find.text('每周'), findsOneWidget);
        expect(find.text('更新服务未配置。'), findsOneWidget);
        expect(find.text('立即检查更新'), findsOneWidget);
        await tester.ensureVisible(find.text('发送崩溃报告'));
        await tester.pumpAndSettle();
        expect(find.text('分享安装统计'), findsNothing);
        expect(controller.diagnosticsEnabled, isFalse);
        expect(find.text('发送崩溃报告'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'SettingsAbout exposes silent auto-update toggle and AutoUpdateBanner supports defer',
    (tester) async {
      final setup = (await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('about_banner_test_');
        addTearDown(() => dir.delete(recursive: true));
        final staged = File('${dir.path}${Platform.pathSeparator}pkg.exe');
        await staged.writeAsString('ok');
        return (dir: dir, staged: staged);
      }))!;

      final paths = AppPaths(
        installPath: '${setup.dir.path}${Platform.pathSeparator}app',
        dataPath: '${setup.dir.path}${Platform.pathSeparator}data',
        clientPath: '${setup.dir.path}${Platform.pathSeparator}client',
        profilePath: '${setup.dir.path}${Platform.pathSeparator}profile',
        backendPath: '${setup.dir.path}${Platform.pathSeparator}backend',
        launcherPath: '${setup.dir.path}${Platform.pathSeparator}launcher',
        installed: true,
        productVersion: '1.0.5',
      );
      final controller = AboutController(
        storage: InMemoryStorage(),
        cloud: AboutCloud(
          updateEndpoint: '',
          diagnosticsEndpoint: '',
          productVersion: '1.0.5',
          platform: Platform.operatingSystem,
          arch: 'arm64',
        ),
        resolvePaths: () => paths,
        cleanupUpdates: ({
          required dataPath,
          installedVersion,
          keepVersion,
        }) async {},
        downloadUpdate: (_, {
          required platform,
          required arch,
          required dataPath,
          required onProgress,
        }) async => setup.staged,
        launchUpdate: (_, _) async => UpdateLaunchOutcome.cancelled,
        exitProcess: (_) {},
        autoInstallGracePeriod: const Duration(seconds: 5),
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [aboutControllerProvider.overrideWithValue(controller)],
          child: MaterialApp(
            theme: dwoMaterialTheme(Brightness.light),
            builder: (context, child) => Material(child: child),
            home: const Stack(
              fit: StackFit.expand,
              children: [
                SettingsPage(section: SettingsSection.about),
                AutoUpdateBanner(),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('静默自动更新'), findsOneWidget);
      expect(controller.autoUpdate, isTrue);

      controller.update = UpdateResult(
        CloudStatus.update,
        version: '1.0.6',
        download: Uri.parse('https://example.invalid/pkg.exe'),
        sha256: 'a' * 64,
        size: 2,
      );
      controller.stagedPackage = setup.staged;
      controller.stagedVersion = '1.0.6';
      await controller.setAutoUpdate(true);
      await tester.pump();

      expect(find.textContaining('新版本 1.0.6 已就绪'), findsOneWidget);
      expect(find.text('立即更新'), findsOneWidget);
      expect(find.text('稍后'), findsOneWidget);

      await tester.tap(find.text('稍后'));
      await tester.pump();
      expect(controller.autoUpdateStage, AutoUpdateStage.deferred);
      expect(find.textContaining('新版本 1.0.6 已就绪'), findsNothing);
    },
  );
}
