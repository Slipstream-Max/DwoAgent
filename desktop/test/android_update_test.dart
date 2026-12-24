import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dwo_desktop/app_shell/android_update.dart';
import 'package:dwo_desktop/features/settings/data/about_cloud.dart';
import 'package:dwo_desktop/features/settings/data/update_installer.dart';
import 'package:dwo_desktop/features/settings/state/about_controller.dart';
import 'package:dwo_desktop/storage/app_paths.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const name = 'DwoAgent-1.0.20-android-arm64.apk';
  final payload = utf8.encode('signed-apk-test');
  final digest = sha256.convert(payload).toString();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory temp;
  late HttpServer server;
  late DateTime now;
  late String origin;
  late Map<String, Object> manifest;
  late List<int> bytes;
  late bool trusted;
  late bool metered;
  late bool grant;
  late int downloads;
  late List<Uri> checks;
  late List<MethodCall> native;
  late List<int> exits;

  setUp(() async {
    final overrides = HttpOverrides.current;
    // Use a real loopback server in place of Flutter's test HTTP stub.
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = overrides);
    temp = await Directory.systemTemp.createTemp('dwo_android_update_');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    origin = Uri(scheme: 'http', host: '127.0.0.1', port: server.port).origin;
    manifest = {
      'platform': 'android',
      'arch': 'arm64',
      'channel': 'stable',
      'version': '1.0.20',
      'download_url': '$origin/releases/$name',
      'size': payload.length,
      'sha256': digest,
    };
    bytes = payload;
    trusted = true;
    metered = false;
    grant = true;
    downloads = 0;
    checks = [];
    exits = [];
    native = [];
    now = DateTime.utc(2026, 12, 24);
    messenger.setMockMethodCallHandler(AndroidUpdate.channel, (call) async {
      native.add(call);
      switch (call.method) {
        case 'versionName':
          return '1.0.19';
        case 'unmetered':
          return !metered;
        case 'verify':
          expect(call.arguments, name);
          if (!trusted) throw PlatformException(code: 'invalid_apk');
          return true;
        case 'install':
          expect(call.arguments, name);
          return grant;
        default:
          throw MissingPluginException();
      }
    });
    server.listen((req) async {
      if (req.uri.path == '/api/v1/releases/latest') {
        checks.add(req.uri);
        expect(req.headers.value('x-dwo-installation-id'), isNull);
        expect(req.headers.value('x-dwo-installed-version'), isNull);
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(manifest));
      } else if (req.uri.path == '/releases/$name') {
        downloads++;
        req.response.add(bytes);
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(AndroidUpdate.channel, null);
      await server.close(force: true);
      await temp.delete(recursive: true);
    });
  });

  AboutCloud cloud({String? installed = '1.0.19', String? arch = 'arm64'}) =>
      AboutCloud(
        updateEndpoint: '$origin/api/v1/releases/latest',
        diagnosticsEndpoint: '',
        productVersion: installed,
        platform: 'android',
        arch: arch,
      );

  AboutController client({DwoStorage? storage}) {
    final controller = AboutController(
      storage: storage ?? InMemoryStorage(),
      cloud: cloud(),
      resolvePaths: () => AppPaths(
        installPath: '',
        dataPath: temp.path,
        clientPath: temp.path,
        profilePath: temp.path,
        backendPath: '',
        launcherPath: '',
        installed: false,
        productVersion: '1.0.19',
      ),
      clock: () => now,
      autoInstallGracePeriod: Duration.zero,
      launchUpdate: (file, _) async => await AndroidUpdate.install(file)
          ? UpdateLaunchOutcome.handedOff
          : UpdateLaunchOutcome.cancelled,
      exitProcess: exits.add,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  Future<void> settled(AboutController controller) async {
    if (!controller.installingUpdate) return;
    final done = Completer<void>();
    void complete() {
      if (!controller.installingUpdate && !done.isCompleted) done.complete();
    }

    controller.addListener(complete);
    try {
      await done.future.timeout(const Duration(seconds: 5));
    } finally {
      controller.removeListener(complete);
    }
  }

  test('requests stable ARM64 without desktop identifiers and compares the actual APK version', () async {
    final version = await AndroidUpdate.installedVersion();
    expect(version, '1.0.19');
    final result = await cloud(installed: version)
        .check(installationId: '0' * 32);
    expect(result.status, CloudStatus.update);
    expect(checks.single.queryParameters, {
      'platform': 'android',
      'arch': 'arm64',
      'channel': 'stable',
    });
    expect(
      (await cloud(installed: '1.0.20').check()).status,
      CloudStatus.current,
    );
    expect(
      (await cloud(installed: '1.1.0').check()).status,
      CloudStatus.current,
    );
    expect(
      (await cloud(installed: null).check()).status,
      CloudStatus.unknownVersion,
    );
    expect(cloud(arch: 'x64').canCheck, isFalse);
    expect((await cloud(arch: 'x64').check()).status, CloudStatus.failed);
    expect(checks, hasLength(4));
    expect(downloads, 0);
  });

  test('rejects mismatched records, external origins, bad hashes and unreasonable sizes', () async {
    final baseline = manifest;
    for (final change in <Map<String, Object>>[
      {'platform': 'windows'},
      {'arch': 'x64'},
      {'channel': 'beta'},
      {'version': '1.0.21'},
      {'download_url': 'https://elsewhere.invalid/releases/$name'},
      {'download_url': '$origin/releases/$name?preview=true'},
      {'download_url': '$origin/releases/other.apk'},
      {'size': 0},
      {'size': maxAndroidUpdateBytes + 1},
      {'sha256': 'x' * 64},
    ]) {
      manifest = {...baseline, ...change};
      expect(
        (await cloud().check()).status,
        CloudStatus.failed,
        reason: change.toString(),
      );
    }
    expect(downloads, 0);
  });

  test('auto-download verifies first and waits for a tap without a desktop restart', () async {
    final c = client();
    await Future.wait([c.start(), c.start()]);
    await settled(c);
    expect(checks, hasLength(1));
    expect(downloads, 1);
    expect(c.hasStagedUpdate, isTrue);
    expect(c.showAndroidUpdate, isTrue);
    expect(c.updateBytesReceived, payload.length);
    expect(c.stagedPackage!.readAsBytesSync(), payload);
    expect(native.map((c) => c.method), ['unmetered', 'verify']);
    c.setWorkloadBusy(true);
    c.setWorkloadBusy(false);
    c.deferAutoUpdate();
    expect(c.showAndroidUpdate, isFalse);
    expect(c.canInstallUpdate, isTrue);
    await c.installUpdate();
    expect(native.last.method, 'install');
    expect(c.installingUpdate, isFalse);
    expect(downloads, 1);
    expect(exits, isEmpty);
  });

  test('metered downloads require a tap, denying permission leaves the package ready', () async {
    metered = true;
    grant = false;
    final c = client();
    await c.start();
    await settled(c);
    expect(downloads, 0);
    expect(c.showAndroidUpdate, isTrue);
    await c.installUpdate();
    expect(downloads, 1);
    expect(native.last.method, 'install');
    expect(c.hasStagedUpdate, isTrue);
    expect(c.showAndroidUpdate, isFalse);
    await c.onAndroidResume();
    expect(checks, hasLength(1));
    grant = true;
    await c.installUpdate();
    expect(native.where((call) => call.method == 'install'), hasLength(2));
    expect(downloads, 1);
    expect(exits, isEmpty);
  });

  test(
    'a resume can pick up Wi-Fi and rate-limits repeat release checks',
    () async {
      metered = true;
      final c = client();
      await c.start();
      await settled(c);
      await c.onAndroidResume();
      expect(downloads, 0);
      metered = false;
      await c.onAndroidResume();
      await settled(c);
      expect(downloads, 1);
      expect(checks, hasLength(1));
      now = now.add(const Duration(hours: 6));
      await c.onAndroidResume();
      expect(checks, hasLength(2));
      expect(downloads, 1);
      expect(c.showAndroidUpdate, isTrue);
      expect(native.where((call) => call.method == 'install'), isEmpty);
    },
  );

  test('a restart on metered data verifies the cached APK without downloading again', () async {
    final store = InMemoryStorage();
    final first = client(storage: store);
    await first.start();
    await settled(first);
    first.deferAutoUpdate();
    metered = true;
    final second = client(storage: store);
    await second.start();
    await settled(second);
    expect(second.hasStagedUpdate, isTrue);
    expect(downloads, 1);
    expect(native.where((call) => call.method == 'verify'), hasLength(2));
    await UpdateInstaller.cleanupStalePackages(
      dataPath: temp.path,
      installedVersion: '1.0.20',
    );
    expect(second.stagedPackage!.existsSync(), isFalse);
  });

  test(
    'disabled automatic checks and downloads still allow manual use',
    () async {
      final store = InMemoryStorage({
        'about.autoCheck': false,
        'about.autoUpdate': false,
      });
      final c = client(storage: store);
      await c.start();
      await c.onAndroidResume();
      expect(checks, isEmpty);
      await c.check();
      expect(downloads, 0);
      expect(c.canInstallUpdate, isTrue);
      expect(c.showAndroidUpdate, isFalse);
      await c.installUpdate();
      expect(downloads, 1);
      expect(exits, isEmpty);
    },
  );

  test('tampered bytes or an invalid native signer are never offered for installation', () async {
    bytes = List.of(payload)..[0] ^= 1;
    final c = client();
    await c.start();
    await settled(c);
    expect(c.stagedPackage, isNull);
    expect(c.showAndroidUpdate, isFalse);
    expect(native.where((call) => call.method == 'verify'), isEmpty);
    bytes = payload;
    trusted = false;
    await expectLater(c.installUpdate(), throwsA(isA<PlatformException>()));
    expect(c.stagedPackage, isNull);
    expect(native.where((call) => call.method == 'install'), isEmpty);
    expect(Directory.fromUri(temp.uri.resolve('updates/')).listSync(), isEmpty);
    expect(exits, isEmpty);
  });
}
