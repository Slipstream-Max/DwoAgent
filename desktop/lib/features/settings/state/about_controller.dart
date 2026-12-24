import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app_shell/android_update.dart';
import '../../../storage/app_paths.dart';
import '../../../storage/dwo_storage.dart';
import '../../../storage/storage_providers.dart';
import '../data/about_cloud.dart';
import '../data/diagnostic_slice.dart';
import '../data/update_installer.dart';

typedef UpdateDownloader = Future<File> Function(
  UpdateResult release, {
  required String platform,
  required String arch,
  required String dataPath,
  required void Function(int received, int total) onProgress,
});

typedef UpdateLauncher = Future<UpdateLaunchOutcome> Function(
  File package,
  AppPaths paths,
);

typedef UpdateCleaner = Future<void> Function({
  required String dataPath,
  String? installedVersion,
  String? keepVersion,
});

final aboutControllerProvider = Provider<AboutController>((ref) {
  final storage = ref.watch(storageProvider);
  final profile = AppPaths.current?.profilePath;
  final controller = AboutController(
    storage: storage,
    cloud: AboutCloud.installed(),
    logDirectory: profile == null
        ? null
        : Directory('$profile${Platform.pathSeparator}logs'),
    durablePreferences: storage is! InMemoryStorage,
  );
  ref.onDispose(controller.dispose);
  return controller;
});

enum UpdateFrequency {
  onLaunch(Duration.zero),
  daily(Duration(days: 1)),
  weekly(Duration(days: 7)),
  monthly(Duration(days: 30));

  const UpdateFrequency(this.interval);
  final Duration interval;
}

enum AutoUpdateStage {
  idle,
  downloading,
  waitingForIdle,
  countdown,
  installing,
  deferred,
}

class AboutController extends ChangeNotifier {
  AboutController({
    required this.storage,
    required this.cloud,
    this.logDirectory,
    this.durablePreferences = true,
    DateTime Function()? clock,
    AppPaths? Function()? resolvePaths,
    UpdateDownloader? downloadUpdate,
    UpdateLauncher? launchUpdate,
    UpdateCleaner? cleanupUpdates,
    Future<bool> Function()? isUnmetered,
    void Function(int code)? exitProcess,
    this.autoInstallGracePeriod = const Duration(seconds: 5),
  }) : _clock = clock ?? DateTime.now,
       _resolvePaths = resolvePaths ?? (() => AppPaths.current),
       _downloadUpdate = downloadUpdate ?? UpdateInstaller.download,
       _launchUpdate = launchUpdate ?? UpdateInstaller.launch,
       _cleanupUpdates = cleanupUpdates ?? UpdateInstaller.cleanupStalePackages,
       _isUnmetered = isUnmetered ?? AndroidUpdate.unmetered,
       _exitProcess = exitProcess ?? exit;

  static const Duration _autoUpdateRetryCooldown = Duration(hours: 6);

  final DwoStorage storage;
  final AboutCloud cloud;
  final Directory? logDirectory;
  final bool durablePreferences;
  final DateTime Function() _clock;
  final AppPaths? Function() _resolvePaths;
  final UpdateDownloader _downloadUpdate;
  final UpdateLauncher _launchUpdate;
  final UpdateCleaner _cleanupUpdates;
  final Future<bool> Function() _isUnmetered;
  final void Function(int code) _exitProcess;
  final Duration autoInstallGracePeriod;

  Future<void>? _loadFuture;
  Future<void>? _startFuture;
  Timer? _countdownTimer;
  bool _closed = false;
  bool ready = false;
  bool saving = false;
  bool persistenceError = false;
  bool autoCheck = true;
  bool autoUpdate = true;
  UpdateFrequency frequency = UpdateFrequency.weekly;
  DateTime? _lastAttempt;
  String? _installationId;
  DateTime? _enabledSince;
  String? _lastAutoUpdateAttemptVersion;
  DateTime? _lastAutoUpdateAttemptAt;
  bool get diagnosticsEnabled => _enabledSince != null;
  UpdateResult update = const UpdateResult(CloudStatus.idle);
  AutoUpdateStage autoUpdateStage = AutoUpdateStage.idle;
  File? stagedPackage;
  String? stagedVersion;
  String? _stagedChecksum;
  int countdownSeconds = 0;
  bool _busy = false;
  String? _deferredVersion;
  bool _announceAndroidUpdate = false;
  bool _waitingForNetwork = false;
  final Set<String> _autoAttemptedInSession = <String>{};
  int updateBytesReceived = 0;
  int updateBytesTotal = 0;
  DiagnosticSlice? pending;
  String? _reportId;
  bool sending = false;
  bool sendFailed = false;

  bool get installingUpdate =>
      autoUpdateStage == AutoUpdateStage.downloading ||
      autoUpdateStage == AutoUpdateStage.installing;

  bool get hasStagedUpdate =>
      stagedPackage != null &&
      stagedVersion != null &&
      stagedVersion == update.version;

  // AppPaths.installed denotes a bundled desktop daemon. Mobile clients
  // deliberately don't have one, even when installed from a signed APK.
  bool _supportsInstallation(AppPaths paths) => cloud.isAndroid
      ? cloud.arch == 'arm64' && cloud.productVersion != null
      : paths.installed &&
            (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  bool get canInstallUpdate {
    final paths = _resolvePaths();
    return !installingUpdate &&
        paths != null &&
        _supportsInstallation(paths) &&
        cloud.arch != null &&
        (!cloud.isAndroid || update.status == CloudStatus.update) &&
        update.download != null &&
        update.sha256 != null &&
        update.size != null;
  }

  bool get showAndroidUpdate =>
      cloud.isAndroid &&
      _announceAndroidUpdate &&
      _deferredVersion != update.version &&
      canInstallUpdate;

  /// Updates whether active agent sessions are running. Silent installation
  /// pauses while busy and automatically resumes once all sessions go idle.
  void setWorkloadBusy(bool busy) {
    if (_closed || _busy == busy) return;
    _busy = busy;
    if (busy) {
      if (autoUpdateStage == AutoUpdateStage.countdown) {
        _cancelCountdown();
        autoUpdateStage = AutoUpdateStage.waitingForIdle;
        _notify();
      }
      return;
    }
    if (autoUpdateStage == AutoUpdateStage.waitingForIdle) {
      _advanceAutoInstall();
    }
  }

  /// Defers automatic installation for the current target version while
  /// keeping the verified package staged for instant manual installation.
  void deferAutoUpdate() {
    if (_closed) return;
    _cancelCountdown();
    final version = stagedVersion ?? update.version;
    if (version != null) {
      _deferredVersion = version;
    }
    if (cloud.isAndroid ||
        autoUpdateStage == AutoUpdateStage.countdown ||
        autoUpdateStage == AutoUpdateStage.waitingForIdle) {
      autoUpdateStage = AutoUpdateStage.deferred;
      _notify();
    }
  }

  Future<void> installUpdate() async {
    final paths = _resolvePaths();
    if (!canInstallUpdate || paths == null) {
      throw StateError('A verified update is not available for installation.');
    }
    _cancelCountdown();
    _deferredVersion = null;
    _waitingForNetwork = false;
    final targetVersion = update.version;
    final cached = stagedPackage;
    if (cached != null &&
        stagedVersion == targetVersion &&
        cached.existsSync()) {
      await _applyStagedUpdate(automatic: false);
      return;
    }

    autoUpdateStage = AutoUpdateStage.downloading;
    updateBytesReceived = 0;
    updateBytesTotal = update.size!;
    _notify();
    try {
      final package = await _downloadUpdate(
        update,
        platform: cloud.platform,
        arch: cloud.arch!,
        dataPath: paths.dataPath,
        onProgress: (received, total) {
          if (_closed) return;
          updateBytesReceived = received;
          updateBytesTotal = total;
          _notify();
        },
      );
      if (_closed) return;
      stagedPackage = package;
      stagedVersion = targetVersion;
      _stagedChecksum = update.sha256;
    } catch (_) {
      autoUpdateStage = AutoUpdateStage.idle;
      updateBytesReceived = 0;
      updateBytesTotal = 0;
      _notify();
      rethrow;
    }
    await _applyStagedUpdate(automatic: false);
  }

  Future<void> load() => _loadFuture ??= _load();

  Future<void> _load() async {
    try {
      autoCheck = await storage.read('about.autoCheck') != false;
      autoUpdate = await storage.read('about.autoUpdate') != false;
      frequency =
          UpdateFrequency.values.asNameMap()[await storage.read(
            'about.frequency',
          )] ??
          (cloud.isAndroid ? UpdateFrequency.onLaunch : UpdateFrequency.weekly);
      _lastAttempt = _date(await storage.read('about.lastCheck'));
      final attempt = await storage.read('about.autoUpdateAttempt');
      if (attempt is Map) {
        final version = attempt['version'];
        final at = _date(attempt['at']);
        if (version is String && at != null) {
          _lastAutoUpdateAttemptVersion = version;
          _lastAutoUpdateAttemptAt = at;
        }
      }
      if (durablePreferences) {
        final id = await storage.read('about.installationId');
        _installationId = isOpaqueId(id) ? id as String : null;
        _enabledSince = _date(await storage.read('about.diagnosticsSince'));
      }
    } catch (_) {
      _enabledSince = null;
      persistenceError = true;
    }
    ready = true;
    _notify();
  }

  /// Once per process. Network and disk scanning never gate startup.
  Future<void> start() => _startFuture ??= _start();

  Future<void> _start() async {
    final launchedAt = _clock();
    await load();
    if (_closed) return;
    final paths = _resolvePaths();
    if (paths != null && _supportsInstallation(paths)) {
      // Finish removing stale .part files before starting a fresh download.
      await _cleanupUpdates(
        dataPath: paths.dataPath,
        installedVersion: cloud.productVersion,
        keepVersion: stagedVersion,
      );
    }
    if (cloud.isAndroid) return check(manual: false);
    await Future.wait([check(manual: false), _prepareReport(launchedAt)]);
  }

  /// A resume can come from an installer or permission screen. Don't nag on
  /// every foreground event. Also pick up a switch back to unmetered data.
  Future<void> onAndroidResume() async {
    if (!cloud.isAndroid) return;
    await start();
    if (_closed || !autoCheck || installingUpdate) return;
    final last = _lastAttempt;
    final now = _clock();
    if (last == null ||
        last.isAfter(now) ||
        now.difference(last) >= _autoUpdateRetryCooldown) {
      await check(manual: false);
    } else if (_waitingForNetwork && await _isUnmetered()) {
      _maybeStartSilentUpdate();
    }
  }

  Future<void> check({bool manual = true}) async {
    await load();
    if (_closed || installingUpdate || update.status == CloudStatus.checking) {
      return;
    }
    final now = _clock();
    final last = _lastAttempt;
    if (!manual &&
        (!autoCheck ||
            (frequency != UpdateFrequency.onLaunch &&
                last != null &&
                !last.isAfter(now) &&
                now.difference(last) < frequency.interval))) {
      return;
    }
    update = const UpdateResult(CloudStatus.checking);
    _notify();
    if (cloud.canCheck) {
      _lastAttempt = now;
      // Persist attempts rather than successes, so failed requests aren't
      // retried by every rapid restart. Manual checks still work if disk fails.
      if (!await _write('about.lastCheck', now.millisecondsSinceEpoch) &&
          !manual) {
        update = const UpdateResult(CloudStatus.failed);
        _notify();
        return;
      }
      if (!cloud.isAndroid && durablePreferences && _installationId == null) {
        try {
          final id = randomLocalId();
          if (await _write('about.installationId', id)) _installationId = id;
        } catch (_) {
          // If secure randomness is unavailable, check without an ID.
        }
      }
    }
    if (_closed) return;
    final result = await cloud.check(installationId: _installationId);
    if (_closed) return;
    if (cloud.isAndroid) {
      _announceAndroidUpdate = !manual;
      _waitingForNetwork = false;
      if (stagedVersion != result.version ||
          result.status != CloudStatus.update ||
          _stagedChecksum != result.sha256) {
        stagedPackage = null;
        stagedVersion = null;
        _stagedChecksum = null;
        autoUpdateStage = AutoUpdateStage.idle;
      }
    }
    update = result;
    _notify();
    _maybeStartSilentUpdate();
  }

  Future<void> setAutoCheck(bool value) => _save(() async {
    if (await _write('about.autoCheck', value)) autoCheck = value;
  });

  Future<void> setAutoUpdate(bool value) => _save(() async {
    if (await _write('about.autoUpdate', value)) {
      autoUpdate = value;
      if (!value) {
        _cancelCountdown();
        if (autoUpdateStage == AutoUpdateStage.countdown ||
            autoUpdateStage == AutoUpdateStage.waitingForIdle) {
          autoUpdateStage = hasStagedUpdate
              ? AutoUpdateStage.deferred
              : AutoUpdateStage.idle;
        }
      } else {
        _deferredVersion = null;
        if (hasStagedUpdate) {
          _advanceAutoInstall();
        } else {
          _maybeStartSilentUpdate();
        }
      }
    }
  });

  Future<void> setFrequency(UpdateFrequency value) => _save(() async {
    if (await _write('about.frequency', value.name)) frequency = value;
  });

  Future<void> setDiagnostics(bool value) => _save(() async {
    if (sending || !durablePreferences) return;
    final since = value ? _clock() : null;
    if (!value) {
      _enabledSince = null;
      pending = null;
      sendFailed = false;
    }
    if (await _write('about.diagnosticsSince', since?.millisecondsSinceEpoch)) {
      _enabledSince = since;
    }
  });

  bool _wasRecentlyAutoAttempted(String version) {
    final at = _lastAutoUpdateAttemptAt;
    if (_lastAutoUpdateAttemptVersion != version || at == null) return false;
    final now = _clock();
    return !at.isAfter(now) && now.difference(at) < _autoUpdateRetryCooldown;
  }

  void _maybeStartSilentUpdate() {
    final paths = _resolvePaths();
    final version = update.version;
    if (_closed ||
        !autoUpdate ||
        update.status != CloudStatus.update ||
        version == null ||
        paths == null ||
        !canInstallUpdate ||
        hasStagedUpdate) {
      return;
    }
    if (_deferredVersion == version ||
        _autoAttemptedInSession.contains(version) ||
        _wasRecentlyAutoAttempted(version)) {
      return;
    }
    if (!cloud.isAndroid) _autoAttemptedInSession.add(version);
    unawaited(_stageAndAutoInstall(update, paths));
  }

  Future<void> _stageAndAutoInstall(
    UpdateResult release,
    AppPaths paths,
  ) async {
    autoUpdateStage = AutoUpdateStage.downloading;
    updateBytesReceived = 0;
    updateBytesTotal = release.size!;
    _notify();
    try {
      File? cached;
      if (cloud.isAndroid) {
        final allowed = await _isUnmetered();
        if (_closed) return;
        if (!allowed) {
          cached = await UpdateInstaller.cachedApk(release, paths.dataPath);
          if (_closed) return;
        }
        _waitingForNetwork = !allowed && cached == null;
        if (_waitingForNetwork || !autoUpdate) {
          autoUpdateStage = AutoUpdateStage.idle;
          _notify();
          return;
        }
      }
      final package =
          cached ??
          await _downloadUpdate(
            release,
            platform: cloud.platform,
            arch: cloud.arch!,
            dataPath: paths.dataPath,
            onProgress: (received, total) {
              if (_closed) return;
              updateBytesReceived = received;
              updateBytesTotal = total;
              _notify();
            },
          );
      if (_closed) return;
      stagedPackage = package;
      stagedVersion = release.version;
      _stagedChecksum = release.sha256;
      if (!autoUpdate || _deferredVersion == release.version) {
        autoUpdateStage = AutoUpdateStage.deferred;
        _notify();
        return;
      }
      _advanceAutoInstall();
    } catch (_) {
      if (_closed) return;
      if (cloud.isAndroid) _announceAndroidUpdate = false;
      autoUpdateStage = AutoUpdateStage.idle;
      updateBytesReceived = 0;
      updateBytesTotal = 0;
      _notify();
    }
  }

  void _advanceAutoInstall() {
    if (_closed ||
        !autoUpdate ||
        stagedPackage == null ||
        stagedVersion == null ||
        _deferredVersion == stagedVersion ||
        autoUpdateStage == AutoUpdateStage.installing) {
      return;
    }
    if (cloud.isAndroid) {
      // Never bring up a permission screen or the installer without a tap.
      autoUpdateStage = AutoUpdateStage.deferred;
      _notify();
      return;
    }
    if (_busy) {
      _cancelCountdown();
      autoUpdateStage = AutoUpdateStage.waitingForIdle;
      _notify();
      return;
    }
    final graceSeconds = autoInstallGracePeriod.inSeconds;
    if (graceSeconds <= 0) {
      unawaited(_applyStagedUpdate(automatic: true));
      return;
    }
    _cancelCountdown();
    countdownSeconds = graceSeconds;
    autoUpdateStage = AutoUpdateStage.countdown;
    _notify();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_closed || !autoUpdate || _deferredVersion == stagedVersion) {
        _cancelCountdown();
        return;
      }
      if (_busy) {
        _cancelCountdown();
        autoUpdateStage = AutoUpdateStage.waitingForIdle;
        _notify();
        return;
      }
      countdownSeconds -= 1;
      if (countdownSeconds <= 0) {
        _cancelCountdown();
        unawaited(_applyStagedUpdate(automatic: true));
      } else {
        _notify();
      }
    });
  }

  Future<void> _applyStagedUpdate({required bool automatic}) async {
    final paths = _resolvePaths();
    final package = stagedPackage;
    final version = stagedVersion;
    if (_closed ||
        paths == null ||
        package == null ||
        version == null ||
        autoUpdateStage == AutoUpdateStage.installing) {
      return;
    }
    if (automatic && _busy) {
      autoUpdateStage = AutoUpdateStage.waitingForIdle;
      _notify();
      return;
    }
    _cancelCountdown();
    autoUpdateStage = AutoUpdateStage.installing;
    _notify();
    if (automatic) {
      final now = _clock();
      _lastAutoUpdateAttemptVersion = version;
      _lastAutoUpdateAttemptAt = now;
      await _write('about.autoUpdateAttempt', {
        'version': version,
        'at': now.millisecondsSinceEpoch,
      });
    }
    try {
      final outcome = await _launchUpdate(package, paths);
      if (_closed) return;
      if (!cloud.isAndroid && outcome == UpdateLaunchOutcome.launched) {
        _exitProcess(0);
        return;
      }
      _deferredVersion = version;
      autoUpdateStage = AutoUpdateStage.deferred;
      _notify();
    } catch (_) {
      if (_closed) return;
      autoUpdateStage = AutoUpdateStage.deferred;
      _notify();
      if (!automatic) rethrow;
    }
  }

  void _cancelCountdown() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    countdownSeconds = 0;
  }

  Future<void> _save(Future<void> Function() save) async {
    await load();
    if (_closed || saving) return;
    saving = true;
    persistenceError = false;
    _notify();
    try {
      await save();
    } finally {
      saving = false;
      _notify();
    }
  }

  Future<void> _prepareReport(DateTime at) async {
    final enabled = _enabledSince;
    final directory = logDirectory;
    if (enabled == null || directory == null) return;
    try {
      final handled =
          _date(await storage.read('about.diagnosticHandled')) ??
          DateTime.fromMillisecondsSinceEpoch(0);
      final slice = await readDiagnosticSlice(
        directory,
        now: at,
        enabledSince: enabled,
        handledThrough: handled,
      );
      if (_closed || _enabledSince != enabled || slice == null) return;
      final previous = await storage.read('about.diagnosticKey');
      final incident = slice.incidentAt.millisecondsSinceEpoch;
      final id =
          previous is Map &&
              previous['at'] == incident &&
              isOpaqueId(previous['id'])
          ? previous['id'] as String
          : randomLocalId();
      if (!await _write('about.diagnosticKey', {'at': incident, 'id': id})) {
        return;
      }
      if (_closed || _enabledSince != enabled) return;
      _reportId = id;
      pending = slice;
      _notify();
    } catch (_) {
      // Unavailable local diagnostics must not interrupt the app.
    }
  }

  Map<String, Object?>? diagnosticPreview() {
    final report = pending;
    final id = _reportId;
    return diagnosticsEnabled && report != null && id != null
        ? report.report(id)
        : null;
  }

  Future<void> submitDiagnostic() async {
    final id = _reportId;
    final report = pending;
    if (_closed ||
        !diagnosticsEnabled ||
        id == null ||
        report == null ||
        sending ||
        saving ||
        !cloud.canSendDiagnostics) {
      return;
    }
    if (_clock().difference(report.incidentAt) > const Duration(hours: 24)) {
      await discardDiagnostic();
      return;
    }
    sending = true;
    sendFailed = false;
    _notify();
    try {
      if (await cloud.sendDiagnostic(report, id)) {
        await _consume(report);
      } else {
        sendFailed = true;
      }
    } finally {
      sending = false;
      _notify();
    }
  }

  Future<void> discardDiagnostic() async {
    final report = pending;
    if (report == null || sending) return;
    await _consume(report);
  }

  Future<void> _consume(DiagnosticSlice report) async {
    pending = null;
    sendFailed = false;
    await _write(
      'about.diagnosticHandled',
      report.incidentAt.millisecondsSinceEpoch,
    );
    _notify();
  }

  Future<bool> _write(String key, Object? value) async {
    try {
      await storage.write(key, value);
      return true;
    } catch (_) {
      persistenceError = true;
      _notify();
      return false;
    }
  }

  DateTime? _date(Object? value) =>
      value is int && value >= 0 && value < 8640000000000000
      ? DateTime.fromMillisecondsSinceEpoch(value, isUtc: true)
      : null;

  void _notify() {
    if (!_closed) notifyListeners();
  }

  @override
  void dispose() {
    _cancelCountdown();
    _closed = true;
    super.dispose();
  }
}
