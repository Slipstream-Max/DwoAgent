import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import 'src/decoder.dart';
import 'src/model_store.dart';

enum ModelPhase {
  unknown,
  missing,
  downloading,
  importing,
  installing,
  ready,
  removing,
  failed,
}

enum ModelIssue { download, archive, files, storage, removal }

enum DictationPhase { starting, listening, finishing }

enum SpeechError { permission, noMicrophone, microphone, recognition }

/// Device-wide owner. No dependency on an account, server or inference provider.
class LocalSpeech extends ChangeNotifier {
  LocalSpeech({Future<Directory> Function()? supportDirectory})
    : _supportDirectory = supportDirectory ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _supportDirectory;
  static Uri get downloadUrl => XAsrStore.url;
  static List<String> get fileNames =>
      XAsrStore.files.keys.toList(growable: false);
  String? get modelPath => _store?.directory.path;
  XAsrStore? _store;
  HttpClient? _download;
  XAsrDecoder? _decoder;
  Timer? _idle;
  Dictation? _active;
  bool _disposed = false;
  bool _cancelled = false;
  ModelPhase _phase = ModelPhase.unknown;
  ModelIssue? _issue;
  ModelIssue? get issue => _issue;
  int _received = 0;
  ModelPhase get phase => _phase;
  bool get busy => _active != null;
  double get progress => _received / XAsrStore.bytes;

  bool get canInstall =>
      !busy && (phase == ModelPhase.missing || phase == ModelPhase.failed);
  bool get _changing =>
      _download != null ||
      phase == ModelPhase.importing ||
      phase == ModelPhase.removing;

  void _set(ModelPhase phase, [ModelIssue? issue]) {
    _phase = phase;
    _issue = issue;
    if (!_disposed) notifyListeners();
  }

  Future<void> check() async {
    if (_disposed || busy || _changing) return;
    try {
      _store ??= XAsrStore(
        Directory(p.join((await _supportDirectory()).path, 'speech')),
      );
      final exists = await _store!.installed();
      if (!_changing) {
        _set(exists ? ModelPhase.ready : ModelPhase.missing);
      }
    } on Exception {
      if (!_changing) _set(ModelPhase.failed, ModelIssue.storage);
    }
  }

  Future<void> importFolder(Directory folder) => importModel([
    for (final name in fileNames) File(p.join(folder.path, name)),
  ], archive: false);

  Future<void> importModel(List<File> files, {required bool archive}) async {
    if (files.isEmpty) return;
    if (_store == null) await check();
    if (_disposed || _store == null || !canInstall || _changing) return;
    _set(ModelPhase.importing);
    try {
      await _store!.importLocal(files, archive: archive);
      _set(ModelPhase.ready);
    } on FormatException {
      _set(ModelPhase.failed, archive ? ModelIssue.archive : ModelIssue.files);
    } catch (_) {
      _set(ModelPhase.failed, ModelIssue.storage);
    }
  }

  Future<void> download() async {
    if (_store == null) await check();
    if (_disposed || _store == null || !canInstall || _changing) return;
    final client = _download = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    _cancelled = false;
    _received = 0;
    _set(ModelPhase.downloading);
    try {
      await _store!.install(
        client,
        progress: (count) {
          if (count - _received >= 256 * 1024 || count == XAsrStore.bytes) {
            _received = count;
            _set(ModelPhase.downloading);
          }
        },
        installing: () => _set(ModelPhase.installing),
        cancelled: () => _cancelled,
      );
      _set(_cancelled ? ModelPhase.missing : ModelPhase.ready);
    } catch (_) {
      _set(
        _cancelled ? ModelPhase.missing : ModelPhase.failed,
        _cancelled ? null : ModelIssue.download,
      );
    } finally {
      client.close(force: true);
      _download = null;
    }
  }

  void cancelDownload() {
    if (phase != ModelPhase.downloading) return;
    _cancelled = true;
    _download?.close(force: true);
  }

  Future<void> remove() async {
    if (_disposed || busy || phase != ModelPhase.ready) return;
    _release();
    _set(ModelPhase.removing);
    try {
      await _store!.remove();
      _set(ModelPhase.missing);
    } on FileSystemException {
      _set(ModelPhase.ready, ModelIssue.removal);
    }
  }

  Dictation? start() {
    if (_disposed || busy || phase != ModelPhase.ready) return null;
    _idle?.cancel();
    final decoder = _decoder ??= XAsrDecoder(_store!.directory.path);
    final session = _active = Dictation._();
    notifyListeners();
    unawaited(
      session._run(decoder).whenComplete(() {
        _active = null;
        if (_disposed || session.error == SpeechError.recognition) {
          _release();
        } else {
          _idle = Timer(const Duration(minutes: 1), _release);
        }
        if (!_disposed) notifyListeners();
      }),
    );
    return session;
  }

  void _release() {
    _idle?.cancel();
    _decoder?.close();
    _decoder = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelled = true;
    _download?.close(force: true);
    _active?.cancel();
    if (!busy) _release();
    super.dispose();
  }
}

/// A single microphone take. PCM goes straight to the decoder, never to disk.
class Dictation extends ChangeNotifier {
  Dictation._();

  final _stop = Completer<void>();
  final _result = Completer<String>();
  final _elapsed = Stopwatch();
  final _levels = <double>[];
  DictationPhase _phase = DictationPhase.starting;
  SpeechError? _error;
  bool _cancelled = false;
  bool _hasSpeech = false;

  DictationPhase get phase => _phase;
  SpeechError? get error => _error;
  bool get hasSpeech => _hasSpeech;
  bool get cancelled => _cancelled;
  Duration get elapsed => _elapsed.elapsed;
  List<double> get levels => _levels;
  Future<String> get result => _result.future;

  void finish() {
    if (_stop.isCompleted) return;
    _stop.complete();
    _phase = DictationPhase.finishing;
    _elapsed.stop();
    notifyListeners();
  }

  void cancel() {
    _cancelled = true;
    finish();
  }

  double _peak = 0;
  void _measure(Uint8List data) {
    final view = ByteData.sublistView(data);
    for (var i = 0; i + 1 < data.length; i += 2) {
      _peak = math.max(_peak, view.getInt16(i, Endian.little).abs() / 32768);
    }
  }

  void _tick(Timer _) {
    if (_stop.isCompleted) return;
    if (_levels.length >= 200) _levels.removeAt(0);
    _levels.add(math.sqrt(_peak).clamp(0, 1));
    _peak = 0;
    notifyListeners();
  }

  // Only enumerate after an open failure. Some platforms return an empty
  // device list before permission is granted or the audio session is active.
  Future<SpeechError> _openFailure(AudioRecorder mic, Object error) async {
    if (error is PlatformException) {
      // record_windows reports HRESULTs in details, including E_ACCESSDENIED
      // and ERROR_NOT_FOUND when no default capture endpoint is available.
      if (error.details == '0x80070005') return SpeechError.permission;
      if (error.code == 'no_input_device' || error.details == '0x80070490') {
        return SpeechError.noMicrophone;
      }
    }
    try {
      final devices = await mic.listInputDevices().timeout(
        const Duration(seconds: 2),
      );
      if (devices.isEmpty) return SpeechError.noMicrophone;
    } on Exception {
      // An unavailable device list does not mean the microphone is missing.
    }
    return SpeechError.microphone;
  }

  Future<void> _run(XAsrDecoder decoder) async {
    AudioRecorder? mic;
    Timer? timer;
    StreamSubscription<Uint8List>? subscription;
    var text = '';
    try {
      mic = AudioRecorder();
      if (!await mic.hasPermission()) {
        _error = SpeechError.permission;
        return;
      }
      if (_cancelled) return;
      final Stream<Uint8List> data;
      try {
        // Leave device unset so every take uses the current system default.
        data = await mic.startStream(
          const RecordConfig(
            encoder: AudioEncoder.pcm16bits,
            sampleRate: sampleRate,
            numChannels: 1,
          ),
        );
      } catch (error) {
        if (!_cancelled) _error = await _openFailure(mic, error);
        return;
      }
      if (_cancelled) return;
      final pcm = StreamController<Uint8List>();
      final drained = Completer<void>();
      final decoded = decoder
          .decode(
            pcm.stream,
            onSpeech: () {
              _hasSpeech = true;
            },
          )
          .catchError((Object _) {
            _error = SpeechError.recognition;
            finish();
            return '';
          });
      subscription = data.listen(
        (chunk) {
          _measure(chunk);
          pcm.add(chunk);
        },
        onError: (Object _) {
          _error = SpeechError.microphone;
          finish();
        },
        onDone: () {
          drained.complete();
          if (!_stop.isCompleted) finish();
        },
      );
      _phase = DictationPhase.listening;
      _elapsed.start();
      timer = Timer.periodic(const Duration(milliseconds: 60), _tick);
      notifyListeners();
      try {
        await _stop.future.timeout(
          const Duration(minutes: 5),
          onTimeout: finish,
        );
        timer.cancel();
        await mic.stop();
        await drained.future.timeout(const Duration(seconds: 2));
      } catch (_) {
        _error ??= SpeechError.microphone;
      } finally {
        await subscription.cancel();
        if (_cancelled || _error != null) decoder.cancel();
        unawaited(pcm.close());
      }
      text = await decoded;
    } catch (_) {
      _error ??= SpeechError.microphone;
    } finally {
      timer?.cancel();
      _elapsed.stop();
      try {
        await subscription?.cancel();
        await mic?.dispose();
      } catch (_) {
        _error ??= SpeechError.microphone;
      }
      _result.complete(_cancelled || _error != null ? '' : text);
    }
  }
}
