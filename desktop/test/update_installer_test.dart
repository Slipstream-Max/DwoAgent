import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dwo_desktop/features/settings/data/about_cloud.dart';
import 'package:dwo_desktop/features/settings/data/update_installer.dart';
import 'package:dwo_desktop/features/settings/state/about_controller.dart';
import 'package:dwo_desktop/storage/app_paths.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  AppPaths installedPaths(Directory root) => AppPaths(
    installPath: '${root.path}${Platform.pathSeparator}app',
    dataPath: '${root.path}${Platform.pathSeparator}data',
    clientPath:
        '${root.path}${Platform.pathSeparator}data${Platform.pathSeparator}client',
    profilePath:
        '${root.path}${Platform.pathSeparator}data${Platform.pathSeparator}profile',
    backendPath:
        '${root.path}${Platform.pathSeparator}app${Platform.pathSeparator}backend',
    launcherPath:
        '${root.path}${Platform.pathSeparator}app${Platform.pathSeparator}backend${Platform.pathSeparator}dwo-launcher',
    installed: true,
    productVersion: '1.0.5',
  );

  group('UpdateInstaller platform scripts & packaging', () {
    test('Windows install args request silent unattended relaunch', () {
      expect(
        UpdateInstaller.windowsInstallArgs,
        containsAll([
          '/VERYSILENT',
          '/SUPPRESSMSGBOXES',
          '/NORESTART',
          '/CLOSEAPPLICATIONS',
          '/RESTARTAPPLICATIONS',
          '/DWORELAUNCH',
        ]),
      );
      final iss = File(
        '..${Platform.pathSeparator}installer${Platform.pathSeparator}windows${Platform.pathSeparator}dwo.iss',
      );
      expect(iss.existsSync(), isTrue);
      final text = iss.readAsStringSync();
      expect(text, contains('Check: ShouldRelaunchAfterSilent'));
      expect(text, contains('skipifnotsilent'));
      expect(text, contains("HasParamFlag('/RESTARTAPPLICATIONS')"));
      expect(text, contains("HasParamFlag('/DWORELAUNCH')"));
      expect(
        text,
        contains("if (RuntimeWarning <> '') and not WizardSilent then"),
      );
    });

    test(
      'macOS scripts support passwordless user swap and elevated fallback',
      () {
        final stage = UpdateInstaller.buildMacStageScript(
          dmgPath: '/tmp/DwoAgent-1.0.6.dmg',
          stagedAppPath: '/Applications/DwoAgent.app.update.123',
          detachedSwapScriptPath: '/tmp/install-update-swap.sh',
        );
        expect(stage, contains('/usr/bin/hdiutil attach -readonly -nobrowse'));
        expect(
          stage,
          contains('/usr/bin/ditto "\$mount/DwoAgent.app" "\$stage"'),
        );
        expect(
          stage,
          contains('/usr/bin/xattr -dr com.apple.quarantine "\$stage"'),
        );
        expect(
          stage,
          contains(
            "/usr/bin/nohup /bin/bash '/tmp/install-update-swap.sh' >/dev/null 2>&1 </dev/null &",
          ),
        );

        final userSwap = UpdateInstaller.buildMacSwapScript(
          stagedAppPath: '/Applications/DwoAgent.app.update.123',
          targetAppPath: '/Applications/DwoAgent.app',
          dmgPath: '/tmp/DwoAgent-1.0.6.dmg',
          parentPid: 123,
        );
        expect(userSwap, contains('/usr/bin/open -n "\$target"'));
        expect(userSwap, isNot(contains('launchctl asuser')));
        expect(userSwap, isNot(contains('/usr/bin/sudo')));

        final elevatedSwap = UpdateInstaller.buildMacSwapScript(
          stagedAppPath: '/Applications/DwoAgent.app.update.123',
          targetAppPath: '/Applications/DwoAgent.app',
          dmgPath: '/tmp/DwoAgent-1.0.6.dmg',
          parentPid: 123,
          relaunchUid: '501',
          cleanupScriptPath: '/tmp/install-update-stage.sh',
        );
        expect(
          elevatedSwap,
          contains(
            "/bin/launchctl asuser '501' /usr/bin/sudo -u '#501' /usr/bin/open -n \"\$target\"",
          ),
        );
        expect(elevatedSwap, contains("'/tmp/install-update-stage.sh'"));
      },
    );

    test(
      'Linux relaunch script waits for exit, stops old daemon, cleans up, and execs app',
      () {
        final script = UpdateInstaller.buildLinuxRelaunchScript(
          parentPid: 456,
          daemonPath: '/opt/dwo/backend/dwo',
          profilePath: '/home/user/.dwoagent/profile',
          appPath: '/opt/dwo/dwo_desktop',
          debPath: '/home/user/.dwoagent/updates/DwoAgent-1.0.6-linux-x64.deb',
        );
        expect(script, contains('parent_pid=456'));
        expect(
          script,
          contains('"\$daemon_bin" --path "\$profile_path" daemon stop'),
        );
        expect(script, contains('rm -f "\$deb" "\$0"'));
        expect(script, contains('exec "\$app_bin" >/dev/null 2>&1 </dev/null'));
      },
    );

    test(
      'atomic download verifies sha256, reuses verified package, and cleans stale files',
      () async {
        final temp = await Directory.systemTemp.createTemp('dwo_update_dl_');
        addTearDown(() => temp.delete(recursive: true));

        final payload = utf8.encode('fake-installer-binary-content-1.0.6');
        final digest = sha256.convert(payload).toString();
        var downloads = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) async {
          downloads += 1;
          request.response.statusCode = HttpStatus.ok;
          request.response.contentLength = payload.length;
          request.response.add(payload);
          await request.response.close();
        });

        final release = UpdateResult(
          CloudStatus.update,
          version: '1.0.6',
          download: Uri.parse('http://127.0.0.1:${server.port}/DwoAgent.exe'),
          sha256: digest,
          size: payload.length,
        );

        final progress = <(int, int)>[];
        final first = await UpdateInstaller.download(
          release,
          platform: 'windows',
          arch: 'arm64',
          dataPath: temp.path,
          onProgress: (r, t) => progress.add((r, t)),
        );
        expect(downloads, 1);
        expect(await first.exists(), isTrue);
        expect(await File('${first.path}.part').exists(), isFalse);
        expect(progress.last, (payload.length, payload.length));

        // Second call reuses the already-verified file without hitting HTTP.
        final second = await UpdateInstaller.download(
          release,
          platform: 'windows',
          arch: 'arm64',
          dataPath: temp.path,
          onProgress: (_, _) {},
        );
        expect(second.path, first.path);
        expect(downloads, 1);

        // Create stale artifacts alongside the newer staged package.
        final updatesDir = Directory(
          '${temp.path}${Platform.pathSeparator}updates',
        );
        final oldPkg = File(
          '${updatesDir.path}${Platform.pathSeparator}DwoAgent-1.0.5-windows-arm64.exe',
        );
        final partFile = File(
          '${updatesDir.path}${Platform.pathSeparator}DwoAgent-1.0.7-windows-arm64.exe.part',
        );
        final scriptFile = File(
          '${updatesDir.path}${Platform.pathSeparator}install-update-swap.sh',
        );
        await oldPkg.writeAsString('old');
        await partFile.writeAsString('partial');
        await scriptFile.writeAsString('#!/bin/bash');

        await UpdateInstaller.cleanupStalePackages(
          dataPath: temp.path,
          installedVersion: '1.0.5',
          keepVersion: '1.0.6',
        );
        expect(await oldPkg.exists(), isFalse);
        expect(await partFile.exists(), isFalse);
        expect(await scriptFile.exists(), isFalse);
        expect(await first.exists(), isTrue);
      },
    );
  });

  group('AboutController silent auto-update orchestration', () {
    late Directory temp;
    late HttpServer server;
    late DateTime now;
    late String digest;
    late List<int> payload;
    late int checkCount;
    late int downloadCalls;
    late int launchCalls;
    late List<int> exitCodes;
    late UpdateLaunchOutcome nextLaunchOutcome;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('dwo_auto_update_ctrl_');
      now = DateTime.utc(2026, 12, 6, 0, 30);
      payload = utf8.encode('dwo-1.0.6-installer');
      digest = sha256.convert(payload).toString();
      checkCount = 0;
      downloadCalls = 0;
      launchCalls = 0;
      exitCodes = [];
      nextLaunchOutcome = UpdateLaunchOutcome.launched;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        checkCount += 1;
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'version': '1.0.6',
            'platform': Platform.operatingSystem,
            'arch': 'arm64',
            'channel': 'stable',
            'download_url': 'http://127.0.0.1:${server.port}/pkg',
            'sha256': digest,
            'size': payload.length,
          }),
        );
        await request.response.close();
      });
      addTearDown(() async {
        await server.close(force: true);
        await temp.delete(recursive: true);
      });
    });

    AboutController createController({
      DwoStorage? storage,
      Duration gracePeriod = Duration.zero,
    }) {
      final paths = installedPaths(temp);
      final controller = AboutController(
        storage: storage ?? InMemoryStorage(),
        cloud: AboutCloud(
          updateEndpoint:
              'http://127.0.0.1:${server.port}/api/v1/releases/latest',
          diagnosticsEndpoint: '',
          productVersion: '1.0.5',
          platform: Platform.operatingSystem,
          arch: 'arm64',
        ),
        clock: () => now,
        resolvePaths: () => paths,
        cleanupUpdates: ({
          required dataPath,
          installedVersion,
          keepVersion,
        }) async {},
        downloadUpdate: (
          release, {
          required platform,
          required arch,
          required dataPath,
          required onProgress,
        }) async {
          downloadCalls += 1;
          onProgress(payload.length, payload.length);
          final file = File(
            '${temp.path}${Platform.pathSeparator}staged-${release.version}.bin',
          );
          await file.writeAsBytes(payload);
          return file;
        },
        launchUpdate: (package, paths) async {
          launchCalls += 1;
          return nextLaunchOutcome;
        },
        exitProcess: (code) => exitCodes.add(code),
        autoInstallGracePeriod: gracePeriod,
      );
      addTearDown(controller.dispose);
      return controller;
    }

    Future<void> flushMicrotasks() async {
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    test(
      'pauses while sessions are busy and auto-installs once idle',
      () async {
        final controller = createController();
        controller.setWorkloadBusy(true);
        await controller.start();
        await flushMicrotasks();

        expect(downloadCalls, 1);
        expect(controller.autoUpdateStage, AutoUpdateStage.waitingForIdle);
        expect(launchCalls, 0);
        expect(exitCodes, isEmpty);

        controller.setWorkloadBusy(false);
        await flushMicrotasks();

        expect(launchCalls, 1);
        expect(exitCodes, [0]);
      },
    );

    test(
      'deferAutoUpdate cancels countdown and manual install reuses staged file',
      () async {
        final controller = createController(
          gracePeriod: const Duration(seconds: 5),
        );
        await controller.start();
        await flushMicrotasks();

        expect(controller.autoUpdateStage, AutoUpdateStage.countdown);
        expect(controller.countdownSeconds, 5);
        expect(launchCalls, 0);

        controller.deferAutoUpdate();
        expect(controller.autoUpdateStage, AutoUpdateStage.deferred);
        expect(controller.hasStagedUpdate, isTrue);

        await controller.installUpdate();
        expect(downloadCalls, 1);
        expect(launchCalls, 1);
        expect(exitCodes, [0]);
      },
    );

    test('cancelled OS elevation keeps app open and defers version', () async {
      nextLaunchOutcome = UpdateLaunchOutcome.cancelled;
      final controller = createController();
      await controller.start();
      await flushMicrotasks();

      expect(launchCalls, 1);
      expect(exitCodes, isEmpty);
      expect(controller.autoUpdateStage, AutoUpdateStage.deferred);
    });

    test(
      'loop guard skips recent failed auto-update attempt but allows manual install',
      () async {
        final storage = InMemoryStorage({
          'about.autoUpdateAttempt': {
            'version': '1.0.6',
            'at': now
                .subtract(const Duration(minutes: 30))
                .millisecondsSinceEpoch,
          },
        });
        final controller = createController(storage: storage);
        await controller.start();
        await flushMicrotasks();

        expect(controller.update.status, CloudStatus.update);
        expect(downloadCalls, 0);
        expect(launchCalls, 0);

        await controller.installUpdate();
        expect(downloadCalls, 1);
        expect(launchCalls, 1);
        expect(exitCodes, [0]);
      },
    );

    test(
      'autoUpdate opt-out prevents automatic download; onLaunch checks every start',
      () async {
        final storage = InMemoryStorage({
          'about.autoUpdate': false,
          'about.frequency': UpdateFrequency.onLaunch.name,
        });
        final first = createController(storage: storage);
        await first.start();
        await flushMicrotasks();
        expect(checkCount, 1);
        expect(downloadCalls, 0);
        expect(launchCalls, 0);

        final second = createController(storage: storage);
        await second.start();
        await flushMicrotasks();
        expect(checkCount, 2);
        expect(downloadCalls, 0);
      },
    );
  });
}
