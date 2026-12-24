import 'dart:io';

import 'package:dwo_desktop/app_shell/client_platform.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/settings/data/about_cloud.dart';
import 'package:dwo_desktop/features/settings/data/update_installer.dart';
import 'package:dwo_desktop/features/settings/state/about_controller.dart';
import 'package:dwo_desktop/features/settings/widget/settings_about.dart';
import 'package:dwo_desktop/features/settings/widget/update_prompt.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:dwo_desktop/storage/app_paths.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Release extends AboutCloud {
  _Release({super.platform = 'android'})
    : super(
        arch: 'arm64',
        productVersion: '1.0.19',
        updateEndpoint: 'https://updates.example.org/api/v1/releases/latest',
        diagnosticsEndpoint: '',
      );

  int checks = 0;

  @override
  Future<UpdateResult> check({String? installationId}) async {
    checks++;
    return UpdateResult(
      CloudStatus.update,
      version: '1.0.20',
      download: Uri.https(
        'updates.example.org',
        '/releases/DwoAgent-1.0.20-android-arm64.apk',
      ),
      sha256: 'a' * 64,
      size: 59970158,
    );
  }
}

void main() {
  late _Release cloud;
  late AboutController controller;
  late int downloads;
  late int installs;

  Future<void> mount(
    WidgetTester tester, {
    required Widget child,
    bool auto = true,
    String language = 'zh',
    String platform = 'android',
    double width = 375,
    double textScale = 1,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 780);
    addTearDown(tester.view.reset);
    downloads = 0;
    installs = 0;
    cloud = _Release(platform: platform);
    controller = AboutController(
      storage: InMemoryStorage({'about.autoUpdate': auto}),
      cloud: cloud,
      resolvePaths: () => const AppPaths(
        installPath: '',
        dataPath: '',
        clientPath: '',
        profilePath: '',
        backendPath: '',
        launcherPath: '',
        installed: false,
        productVersion: '1.0.19',
      ),
      isUnmetered: () async => true,
      cleanupUpdates: ({
        required dataPath,
        installedVersion,
        keepVersion,
      }) async {},
      downloadUpdate:
          (
            release, {
            required platform,
            required arch,
            required dataPath,
            required onProgress,
          }) async {
            downloads++;
            onProgress(release.size!, release.size!);
            return File('pubspec.yaml');
          },
      launchUpdate: (package, paths) async {
        installs++;
        return UpdateLaunchOutcome.handedOff;
      },
      exitProcess: (_) =>
          fail('The installer must not terminate the mobile client.'),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mobileClientProvider.overrideWithValue(true),
          aboutControllerProvider.overrideWithValue(controller),
        ],
        child: MaterialApp(
          locale: Locale(language),
          supportedLocales: const [Locale('en'), Locale('zh')],
          localizationsDelegates: dwoLocalizationDelegates,
          theme: dwoMaterialTheme(Brightness.light, touch: true),
          builder: (context, root) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: root!,
          ),
          home: Material(child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'a pre-pairing update can be deferred without discarding the verified file',
    (tester) async {
      await mount(tester, child: const AndroidUpdateBanner());
      expect(find.text('新版本 1.0.20 已就绪'), findsOneWidget);
      expect(downloads, 1);
      expect(installs, 0);
      await tester.tap(find.text('稍后'));
      await tester.pumpAndSettle();
      expect(find.text('立即安装'), findsNothing);
      expect(controller.hasStagedUpdate, isTrue);
      expect(controller.canInstallUpdate, isTrue);
      expect(installs, 0);
    },
  );

  testWidgets(
    'opening the installer from the banner is explicit and dismisses the prompt',
    (tester) async {
      await mount(tester, child: const AndroidUpdateBanner(), width: 320);
      expect(controller.hasStagedUpdate, isTrue);
      await tester.tap(find.text('立即安装'));
      await tester.pumpAndSettle();
      expect(installs, 1);
      expect(downloads, 1);
      expect(find.text('稍后'), findsNothing);
    },
  );

  testWidgets('manual download banner fits a narrow English mobile screen', (
    tester,
  ) async {
    await mount(
      tester,
      child: const AndroidUpdateBanner(),
      auto: false,
      language: 'en',
      textScale: 1.25,
      width: 320,
    );
    expect(tester.takeException(), isNull);
    expect(find.textContaining('57.2 MB'), findsOneWidget);
    expect(downloads, 0);
    await tester.tap(find.text('Download and install'));
    await tester.pumpAndSettle();
    expect(downloads, 1);
    expect(installs, 1);
  });

  testWidgets('Android About allows manual checks without a paired desktop', (
    tester,
  ) async {
    await mount(
      tester,
      child: const SingleChildScrollView(child: SettingsAbout()),
      width: 320,
    );
    expect(find.text('自动下载更新'), findsOneWidget);
    expect(find.text('静默自动更新'), findsNothing);
    expect(find.text('隐私与诊断'), findsNothing);
    await tester.tap(find.text('立即检查更新'));
    await tester.pumpAndSettle();
    expect(cloud.checks, 1);
    expect(find.text('立即安装'), findsOneWidget);
    expect(installs, 0);
    await tester.tap(find.text('立即安装'));
    await tester.pumpAndSettle();
    expect(installs, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('large English labels in About remain usable on small phones', (
    tester,
  ) async {
    await mount(
      tester,
      child: const SingleChildScrollView(child: SettingsAbout()),
      width: 320,
      language: 'en',
      textScale: 1.25,
      auto: false,
    );
    await controller.check();
    await tester.pumpAndSettle();
    expect(find.text('Download and install'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('iOS About keeps its existing distribution path', (tester) async {
    await mount(
      tester,
      child: const SingleChildScrollView(child: SettingsAbout()),
      platform: 'ios',
    );
    expect(find.text('连接信息'), findsOneWidget);
    expect(find.text('立即检查更新'), findsNothing);
    expect(find.text('自动下载更新'), findsNothing);
    expect(cloud.checks, 0);
  });
}
