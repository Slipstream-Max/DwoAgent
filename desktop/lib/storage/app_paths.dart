import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../app_shell/android_update.dart';
import 'platform_paths.dart';

/// Installed and per-user locations used by the desktop client.
class AppPaths {
  const AppPaths({
    required this.installPath,
    required this.dataPath,
    required this.clientPath,
    required this.profilePath,
    required this.backendPath,
    required this.launcherPath,
    required this.installed,
    this.productVersion,
  });

  final String installPath;
  final String dataPath;
  final String clientPath;
  final String profilePath;
  final String backendPath;
  final String launcherPath;
  final bool installed;
  final String? productVersion;

  /// Packaging uses a numeric release version, with an optional macOS build.
  static String? parseProductVersion(Object? value) {
    if (value is! String) return null;
    return RegExp(r'^([0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9})(?:\+[0-9]+)?$')
        .firstMatch(value)
        ?.group(1);
  }

  String get launcherLogPath => _join(profilePath, 'logs', 'launcher.log');
  String get daemonPath =>
      _join(backendPath, Platform.isWindows ? 'dwo.exe' : 'dwo');

  static AppPaths? _current;
  static AppPaths? get current => _current;

  static Future<AppPaths> initialize() async {
    final supportPath = (await getApplicationSupportDirectory()).path;
    final executablePath = Platform.resolvedExecutable;
    final appPath = File(executablePath).parent.path;
    if (Platform.isAndroid || Platform.isIOS) {
      final apkVersion = Platform.isAndroid
          ? parseProductVersion(await AndroidUpdate.installedVersion())
          : null;
      return _current = AppPaths(
        installPath: appPath,
        dataPath: supportPath,
        clientPath: supportPath,
        profilePath: _join(supportPath, 'profile'),
        backendPath: appPath,
        launcherPath: '',
        installed: false,
        productVersion:
            apkVersion ??
            parseProductVersion(
              const String.fromEnvironment('DWO_APP_VERSION'),
            ),
      );
    }
    if (Platform.isMacOS) {
      final contents = Directory(appPath).parent.path;
      final marker = File(_join(contents, 'Resources', 'dwo-release'));
      if (await marker.exists()) {
        final profile = _resolveProfilePath();
        final helpers = _join(contents, 'Helpers');
        String? version;
        try {
          version = parseProductVersion(
            (await marker.readAsString()).trim().split(RegExp(r'\s+')).first,
          );
        } on FileSystemException {
          // An unreadable release marker is not a substitute for a version.
        }
        final paths = AppPaths(
          installPath: Directory(contents).parent.path,
          dataPath: Directory(profile).parent.path,
          clientPath: supportPath,
          profilePath: profile,
          backendPath: helpers,
          launcherPath: _join(helpers, 'dwo-launcher'),
          installed: true,
          productVersion: version,
        );
        _current = paths;
        return paths;
      }
    }
    final manifestFile = File(_join(appPath, 'install.json'));
    if (await manifestFile.exists()) {
      final decoded = jsonDecode(await manifestFile.readAsString());
      if (decoded is Map<String, Object?>) {
        final paths = AppPaths._fromManifest(decoded, installPath: appPath);
        _current = paths;
        return paths;
      }
    }

    final profilePath = _resolveProfilePath();
    final dataPath = Directory(profilePath).parent.path;
    final paths = AppPaths(
      installPath: appPath,
      dataPath: dataPath,
      clientPath: supportPath,
      profilePath: profilePath,
      backendPath: _join(appPath, 'backend'),
      launcherPath: _join(
        appPath,
        'backend',
        Platform.isWindows ? 'dwo-launcher.exe' : 'dwo-launcher',
      ),
      installed: false,
      productVersion: parseProductVersion(
        const String.fromEnvironment('DWO_APP_VERSION'),
      ),
    );
    _current = paths;
    return paths;
  }

  static String _resolveProfilePath({Map<String, String>? environment}) {
    final override = (environment ?? Platform.environment)['DWO_PROFILE']
        ?.trim();
    if (override != null && override.isNotEmpty) return override;
    return defaultProfilePath(environment: environment);
  }

  /// Build paths for an installed bundle. `install.json` only supplies install
  /// metadata (`version`, `launcher`); profile location always follows
  /// `DWO_PROFILE` -> platform default, ignoring any legacy path keys.
  static AppPaths fromManifest(
    Map<String, Object?> manifest, {
    required String installPath,
    Map<String, String>? environment,
  }) => _fromManifest(
    manifest,
    installPath: installPath,
    environment: environment,
  );

  static AppPaths _fromManifest(
    Map<String, Object?> manifest, {
    required String installPath,
    Map<String, String>? environment,
  }) {
    final profilePath = _resolveProfilePath(environment: environment);
    final dataPath = Directory(profilePath).parent.path;
    final backendPath = _join(installPath, 'backend');
    return AppPaths(
      installPath: installPath,
      dataPath: dataPath,
      clientPath: _join(dataPath, 'client'),
      profilePath: profilePath,
      backendPath: backendPath,
      launcherPath: _resolvePath(
        installPath,
        (manifest['launcher'] as String?) ??
            _join(
              'backend',
              Platform.isWindows ? 'dwo-launcher.exe' : 'dwo-launcher',
            ),
      ),
      installed: true,
      productVersion: parseProductVersion(manifest['version']),
    );
  }

  static String _resolvePath(String base, String value) {
    if (File(value).isAbsolute || Directory(value).isAbsolute) return value;
    return _join(base, value);
  }

  static String _join(
    String first, [
    String? second,
    String? third,
    String? fourth,
  ]) => [first, ?second, ?third, ?fourth]
      .where((part) => part.isNotEmpty)
      .fold<String>('', (path, part) {
        if (path.isEmpty) return part;
        final separator = Platform.pathSeparator;
        return path.endsWith('/') || path.endsWith('\\')
            ? '$path$part'
            : '$path$separator$part';
      });
}
