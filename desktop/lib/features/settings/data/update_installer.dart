import 'dart:io';

import 'package:crypto/crypto.dart';

import '../../../app_shell/android_update.dart';
import '../../../storage/app_paths.dart';
import 'about_cloud.dart';

enum UpdateLaunchOutcome { launched, cancelled, handedOff }

class UpdateInstaller {
  /// Inno Setup flags for unattended upgrade + automatic relaunch.
  static const windowsInstallArgs = <String>[
    '/VERYSILENT',
    '/SUPPRESSMSGBOXES',
    '/NORESTART',
    '/CLOSEAPPLICATIONS',
    '/RESTARTAPPLICATIONS',
    '/DWORELAUNCH',
  ];

  static final RegExp _packageFilePattern = RegExp(
    r'^DwoAgent-([0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9})-(?:(?:windows|linux|macos)-(?:x64|arm64)\.(?:exe|deb|dmg)|android-arm64\.apk)$',
  );

  static int compareProductVersions(String left, String right) {
    final a = left.split('.').map(int.parse).toList();
    final b = right.split('.').map(int.parse).toList();
    for (var i = 0; i < 3; i++) {
      if (a[i] != b[i]) return a[i].compareTo(b[i]);
    }
    return 0;
  }

  static Future<File> download(
    UpdateResult release, {
    required String platform,
    required String arch,
    required String dataPath,
    required void Function(int received, int total) onProgress,
  }) async {
    final url = release.download;
    final checksum = release.sha256;
    final size = release.size;
    if (url == null ||
        checksum == null ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(checksum) ||
        size == null ||
        size <= 0 ||
        size > 2 * 1024 * 1024 * 1024) {
      throw const FormatException('Update package metadata is invalid.');
    }
    if (url.scheme != 'https' &&
        !(url.scheme == 'http' && isAllowedCloudHttpHost(url))) {
      throw const FormatException('Update package URL is not secure.');
    }
    final extension = switch (platform) {
      'android' when arch == 'arm64' && size <= maxAndroidUpdateBytes => 'apk',
      'windows' => 'exe',
      'linux' => 'deb',
      'macos' => 'dmg',
      _ => throw const FormatException('Unsupported update platform.'),
    };
    final version = release.version;
    if (version == null || AppPaths.parseProductVersion(version) != version) {
      throw const FormatException('Update version is invalid.');
    }
    if (platform == 'android' &&
        (release.status != CloudStatus.update ||
            url.path != '/releases/DwoAgent-$version-android-arm64.apk' ||
            url.userInfo.isNotEmpty ||
            url.hasQuery ||
            url.hasFragment)) {
      throw const FormatException('Unexpected Android package URL.');
    }

    final directory = Directory('$dataPath${Platform.pathSeparator}updates');
    await directory.create(recursive: true);
    final package = File(
      '${directory.path}${Platform.pathSeparator}'
      'DwoAgent-$version-$platform-$arch.$extension',
    );
    if (await _matchesVerifiedPackage(
      package,
      size: size,
      checksum: checksum,
    )) {
      if (platform == 'android') await _verifyApk(package);
      onProgress(size, size);
      return package;
    }

    final part = File('${package.path}.part');
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    if (url.scheme == 'http') client.findProxy = (_) => 'DIRECT';
    IOSink? sink;
    try {
      final request = await client.getUrl(url);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'application/octet-stream');
      final response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      if (response.statusCode != HttpStatus.ok ||
          (response.contentLength >= 0 && response.contentLength != size)) {
        throw const HttpException('Update package download failed.');
      }

      sink = part.openWrite();
      var received = 0;
      var lastProgress = DateTime.fromMillisecondsSinceEpoch(0);
      await for (final chunk in response.timeout(const Duration(minutes: 2))) {
        received += chunk.length;
        if (received > size) {
          throw const HttpException('Update package is larger than expected.');
        }
        sink.add(chunk);
        final now = DateTime.now();
        if (now.difference(lastProgress) >= const Duration(milliseconds: 100) ||
            received == size) {
          onProgress(received, size);
          lastProgress = now;
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (received != size) {
        throw const HttpException('Update package size does not match.');
      }
      final actual = (await sha256.bind(part.openRead()).first).toString();
      if (actual != checksum) {
        throw const FormatException('Update package checksum does not match.');
      }
      if (await package.exists()) {
        await package.delete();
      }
      await part.rename(package.path);
      if (platform == 'android') await _verifyApk(package);
      return package;
    } catch (_) {
      await sink?.close();
      if (await part.exists()) {
        try {
          await part.delete();
        } catch (_) {}
      }
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  static Future<void> _verifyApk(File package) async {
    try {
      await AndroidUpdate.verify(package);
    } catch (_) {
      try {
        await package.delete();
      } on FileSystemException {
        // It will be verified again if the file is still there next time.
      }
      rethrow;
    }
  }

  // A cached APK can be offered again after a restart even on a metered
  // connection. This path must never initiate a network request.
  static Future<File?> cachedApk(UpdateResult release, String dataPath) async {
    final version = release.version;
    if (version == null ||
        AppPaths.parseProductVersion(version) != version ||
        release.size == null ||
        release.sha256 == null) {
      return null;
    }
    final file = File(
      '$dataPath${Platform.pathSeparator}updates${Platform.pathSeparator}'
      'DwoAgent-$version-android-arm64.apk',
    );
    if (!await _matchesVerifiedPackage(
      file,
      size: release.size!,
      checksum: release.sha256!,
    )) {
      return null;
    }
    await _verifyApk(file);
    return file;
  }

  /// Removes completed installers, partial downloads, and helper scripts from
  /// `<dataPath>/updates` once superseded by [installedVersion].
  static Future<void> cleanupStalePackages({
    required String dataPath,
    String? installedVersion,
    String? keepVersion,
  }) async {
    final directory = Directory('$dataPath${Platform.pathSeparator}updates');
    try {
      if (!await directory.exists()) return;
      final installed = AppPaths.parseProductVersion(installedVersion);
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.isEmpty
            ? ''
            : entity.uri.pathSegments.last;
        final isTempArtifact =
            name.endsWith('.part') ||
            name.startsWith('install-update') ||
            name.startsWith('relaunch-update');
        var shouldDelete = isTempArtifact;
        if (!shouldDelete) {
          final match = _packageFilePattern.firstMatch(name);
          if (match != null) {
            final version = match.group(1)!;
            if (version != keepVersion &&
                (installed == null ||
                    compareProductVersions(version, installed) <= 0)) {
              shouldDelete = true;
            }
          }
        }
        if (shouldDelete) {
          try {
            await entity.delete();
          } catch (_) {}
        }
      }
    } catch (_) {
      // Stale installer cleanup is best-effort and must not disrupt startup.
    }
  }

  static Future<UpdateLaunchOutcome> launch(
    File package,
    AppPaths paths,
  ) async {
    if (Platform.isAndroid) {
      return await AndroidUpdate.install(package)
          ? UpdateLaunchOutcome.handedOff
          : UpdateLaunchOutcome.cancelled;
    }
    if (!paths.installed) {
      throw StateError('Updates can only be installed over a packaged app.');
    }
    if (Platform.isWindows) {
      await Process.start(
        package.path,
        windowsInstallArgs,
        mode: ProcessStartMode.detached,
      );
      return UpdateLaunchOutcome.launched;
    }
    if (Platform.isLinux) {
      return _launchLinuxInstaller(package, paths);
    }
    if (Platform.isMacOS) {
      return _launchMacInstaller(package, paths);
    }
    throw UnsupportedError('Updates are not supported on this platform.');
  }

  static String buildMacStageScript({
    required String dmgPath,
    required String stagedAppPath,
    String? detachedSwapScriptPath,
  }) {
    final launchSwap = detachedSwapScriptPath == null
        ? ''
        : '/usr/bin/nohup /bin/bash ${_shellQuote(detachedSwapScriptPath)} >/dev/null 2>&1 </dev/null &\n';
    return r'''#!/bin/bash
set -euo pipefail
dmg=@DWO_DMG@
stage=@DWO_STAGE@
mount=$(/usr/bin/mktemp -d /tmp/dwo-update.XXXXXX)
mounted=0
staged=0
cleanup() {
  if (( mounted )); then /usr/bin/hdiutil detach "$mount" -quiet || true; fi
  if (( ! staged )); then /bin/rm -rf "$stage" || true; fi
  /bin/rm -rf "$mount" || true
}
trap cleanup EXIT
/usr/bin/hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$dmg" >/dev/null
mounted=1
[[ -d "$mount/DwoAgent.app" ]]
/bin/rm -rf "$stage"
/usr/bin/ditto "$mount/DwoAgent.app" "$stage"
/usr/bin/xattr -dr com.apple.quarantine "$stage" 2>/dev/null || true
[[ -d "$stage/Contents/MacOS" ]]
/usr/bin/hdiutil detach "$mount" -quiet
mounted=0
staged=1
@DWO_LAUNCH_SWAP@'''
        .replaceAll('@DWO_DMG@', _shellQuote(dmgPath))
        .replaceAll('@DWO_STAGE@', _shellQuote(stagedAppPath))
        .replaceAll('@DWO_LAUNCH_SWAP@', launchSwap);
  }

  static String buildMacSwapScript({
    required String stagedAppPath,
    required String targetAppPath,
    required String dmgPath,
    required int parentPid,
    String? relaunchUid,
    String? cleanupScriptPath,
  }) {
    final relaunchCommand = relaunchUid == null
        ? '/usr/bin/open -n "\$target"'
        : '/bin/launchctl asuser ${_shellQuote(relaunchUid)} '
              '/usr/bin/sudo -u ${_shellQuote('#$relaunchUid')} '
              '/usr/bin/open -n "\$target"';
    final extraCleanup = cleanupScriptPath == null
        ? ''
        : ' ${_shellQuote(cleanupScriptPath)}';
    return r'''#!/bin/bash
set -euo pipefail
stage=@DWO_STAGE@
target=@DWO_TARGET@
dmg=@DWO_DMG@
parent_pid=@DWO_PID@
backup="${target}.backup.${parent_pid}"
committed=0
cleanup() {
  if (( ! committed )); then
    if [[ -d "$backup" && ! -e "$target" ]]; then
      /bin/mv "$backup" "$target" || true
    fi
    /bin/rm -rf "$stage" || true
  fi
}
trap cleanup EXIT
for ((attempt=0; attempt<120; attempt++)); do
  /bin/kill -0 "$parent_pid" 2>/dev/null || break
  /bin/sleep 0.5
done
/bin/kill -0 "$parent_pid" 2>/dev/null && exit 1
/bin/mv "$target" "$backup"
/bin/mv "$stage" "$target"
committed=1
/bin/sleep 0.3
@DWO_RELAUNCH@
/bin/rm -rf "$backup"
/bin/rm -f "$dmg" "$0"@DWO_EXTRA_CLEANUP@
'''
        .replaceAll('@DWO_STAGE@', _shellQuote(stagedAppPath))
        .replaceAll('@DWO_TARGET@', _shellQuote(targetAppPath))
        .replaceAll('@DWO_DMG@', _shellQuote(dmgPath))
        .replaceAll('@DWO_PID@', '$parentPid')
        .replaceAll('@DWO_RELAUNCH@', relaunchCommand)
        .replaceAll('@DWO_EXTRA_CLEANUP@', extraCleanup);
  }

  static String buildLinuxRelaunchScript({
    required int parentPid,
    required String daemonPath,
    required String profilePath,
    required String appPath,
    required String debPath,
  }) {
    return r'''#!/usr/bin/env bash
set -euo pipefail
parent_pid=@DWO_PID@
daemon_bin=@DWO_DAEMON@
profile_path=@DWO_PROFILE@
app_bin=@DWO_APP@
deb=@DWO_DEB@
for ((attempt=0; attempt<120; attempt++)); do
  kill -0 "$parent_pid" 2>/dev/null || break
  sleep 0.5
done
if [[ -x "$daemon_bin" ]]; then
  "$daemon_bin" --path "$profile_path" daemon stop >/dev/null 2>&1 || true
fi
rm -f "$deb" "$0"
exec "$app_bin" >/dev/null 2>&1 </dev/null
'''
        .replaceAll('@DWO_PID@', '$parentPid')
        .replaceAll('@DWO_DAEMON@', _shellQuote(daemonPath))
        .replaceAll('@DWO_PROFILE@', _shellQuote(profilePath))
        .replaceAll('@DWO_APP@', _shellQuote(appPath))
        .replaceAll('@DWO_DEB@', _shellQuote(debPath));
  }

  static Future<UpdateLaunchOutcome> _launchLinuxInstaller(
    File package,
    AppPaths paths,
  ) async {
    final installResult = await Process.run('/usr/bin/pkexec', [
      '/usr/bin/apt-get',
      'install',
      '-y',
      package.path,
    ]);
    if (installResult.exitCode == 126 || installResult.exitCode == 127) {
      return UpdateLaunchOutcome.cancelled;
    }
    if (installResult.exitCode != 0) {
      throw ProcessException(
        '/usr/bin/pkexec',
        ['/usr/bin/apt-get', 'install', '-y', package.path],
        '${installResult.stderr}'.trim(),
        installResult.exitCode,
      );
    }

    final resolved = Platform.resolvedExecutable;
    final appPath = await File(resolved).exists()
        ? resolved
        : '${paths.installPath}${Platform.pathSeparator}dwo_desktop';
    final script = File(
      '${package.parent.path}${Platform.pathSeparator}relaunch-update.sh',
    );
    await script.writeAsString(
      buildLinuxRelaunchScript(
        parentPid: pid,
        daemonPath: paths.daemonPath,
        profilePath: paths.profilePath,
        appPath: appPath,
        debPath: package.path,
      ),
    );
    await Process.start('/bin/bash', [
      script.path,
    ], mode: ProcessStartMode.detached);
    return UpdateLaunchOutcome.launched;
  }

  static Future<UpdateLaunchOutcome> _launchMacInstaller(
    File package,
    AppPaths paths,
  ) async {
    final targetAppPath = paths.installPath;
    final stagedAppPath = '$targetAppPath.update.$pid';
    final stageScript = File(
      '${package.parent.path}${Platform.pathSeparator}install-update-stage.sh',
    );
    final swapScript = File(
      '${package.parent.path}${Platform.pathSeparator}install-update-swap.sh',
    );

    if (await _isMacTargetWritable(targetAppPath)) {
      await stageScript.writeAsString(
        buildMacStageScript(
          dmgPath: package.path,
          stagedAppPath: stagedAppPath,
        ),
      );
      try {
        final stageResult = await Process.run('/bin/bash', [stageScript.path]);
        if (stageResult.exitCode != 0) {
          throw ProcessException(
            '/bin/bash',
            [stageScript.path],
            '${stageResult.stderr}'.trim(),
            stageResult.exitCode,
          );
        }
      } finally {
        if (await stageScript.exists()) {
          try {
            await stageScript.delete();
          } catch (_) {}
        }
      }
      await swapScript.writeAsString(
        buildMacSwapScript(
          stagedAppPath: stagedAppPath,
          targetAppPath: targetAppPath,
          dmgPath: package.path,
          parentPid: pid,
        ),
      );
      await Process.start('/bin/bash', [
        swapScript.path,
      ], mode: ProcessStartMode.detached);
      return UpdateLaunchOutcome.launched;
    }

    final uidResult = await Process.run('/usr/bin/id', const ['-u']);
    if (uidResult.exitCode != 0) {
      throw const ProcessException('/usr/bin/id', ['-u']);
    }
    final uid = (uidResult.stdout as String).trim();
    if (!RegExp(r'^[0-9]+$').hasMatch(uid)) {
      throw const FormatException('Could not identify the logged-in user.');
    }

    await swapScript.writeAsString(
      buildMacSwapScript(
        stagedAppPath: stagedAppPath,
        targetAppPath: targetAppPath,
        dmgPath: package.path,
        parentPid: pid,
        relaunchUid: uid,
        cleanupScriptPath: stageScript.path,
      ),
    );
    await stageScript.writeAsString(
      buildMacStageScript(
        dmgPath: package.path,
        stagedAppPath: stagedAppPath,
        detachedSwapScriptPath: swapScript.path,
      ),
    );
    final command = '/bin/bash ${_shellQuote(stageScript.path)}';
    final appleScript =
        'do shell script ${_appleScriptQuote(command)} with administrator privileges';
    final result = await Process.run('/usr/bin/osascript', ['-e', appleScript]);
    if (result.exitCode != 0) {
      for (final file in [stageScript, swapScript]) {
        if (await file.exists()) {
          try {
            await file.delete();
          } catch (_) {}
        }
      }
      final stderr = '${result.stderr}'.toLowerCase();
      if (stderr.contains('user canceled') || stderr.contains('-128')) {
        return UpdateLaunchOutcome.cancelled;
      }
      throw ProcessException(
        '/usr/bin/osascript',
        ['-e', appleScript],
        '${result.stderr}'.trim(),
        result.exitCode,
      );
    }
    return UpdateLaunchOutcome.launched;
  }

  static Future<bool> _isMacTargetWritable(String targetAppPath) async {
    final targetDir = Directory(targetAppPath);
    final parentDir = targetDir.parent;
    final contentsDir = Directory(
      '$targetAppPath${Platform.pathSeparator}Contents',
    );
    return await _canWriteDirectory(parentDir) &&
        await _canWriteDirectory(
          await contentsDir.exists() ? contentsDir : targetDir,
        );
  }

  static Future<bool> _canWriteDirectory(Directory directory) async {
    final probe = File(
      '${directory.path}${Platform.pathSeparator}.dwo-update-probe-$pid',
    );
    try {
      await probe.writeAsBytes(const [], flush: true);
      await probe.delete();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  static Future<bool> _matchesVerifiedPackage(
    File package, {
    required int size,
    required String checksum,
  }) async {
    try {
      if (!await package.exists()) return false;
      if (await package.length() != size) return false;
      final actual = (await sha256.bind(package.openRead()).first).toString();
      return actual == checksum;
    } on FileSystemException {
      return false;
    }
  }

  static String _shellQuote(String value) =>
      "'${value.replaceAll("'", "'\\''")}'";

  static String _appleScriptQuote(String value) =>
      '"${value.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';
}
