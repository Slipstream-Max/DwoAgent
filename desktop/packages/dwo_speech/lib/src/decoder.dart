import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:sherpa_onnx/sherpa_onnx.dart' as onnx;

const sampleRate = 16000;

/// One worker per local model, one stream per utterance. The worker accepts
/// PCM even while loading the model. Calls to decode must be serialized.
class XAsrDecoder {
  XAsrDecoder(this.directory);
  final String directory;
  late final _replies = ReceivePort();
  late final _events = StreamIterator<dynamic>(_replies);
  SendPort? _worker;
  bool _cancelled = false;
  bool _closed = false;

  void cancel() {
    _cancelled = true;
    _worker?.send(false);
  }

  void close() {
    _closed = true;
    _worker?.send(null);
    if (_worker != null) _replies.close();
  }

  Future<String> decode(
    Stream<Uint8List> pcm, {
    required void Function() onSpeech,
  }) async {
    _cancelled = false;
    StreamSubscription<Uint8List>? subscription;
    try {
      if (_worker == null) {
        await Isolate.spawn(
          _recognize,
          (directory, _replies.sendPort),
          onError: _replies.sendPort,
          onExit: _replies.sendPort,
          debugName: 'X-ASR 480ms',
        );
        if (!await _events.moveNext() || _events.current is! SendPort) {
          throw StateError('X-ASR failed to start');
        }
        _worker = _events.current as SendPort;
        if (_closed) {
          close();
          return '';
        }
        if (_cancelled) _worker!.send(false);
      }
      if (!_cancelled) {
        subscription = pcm.listen(
          (data) {
            if (!_cancelled) _worker!.send(data);
          },
          onDone: () {
            if (!_cancelled) _worker!.send(true);
          },
        );
      }
      while (await _events.moveNext()) {
        final event = _events.current;
        if (event == true) {
          if (!_cancelled) onSpeech();
        } else if (event is String) {
          return _cancelled ? '' : event;
        } else {
          throw StateError('X-ASR worker stopped: $event');
        }
      }
      if (_closed) return '';
      throw StateError('X-ASR worker stopped');
    } catch (_) {
      close();
      _replies.close();
      rethrow;
    } finally {
      await subscription?.cancel();
    }
  }
}

Future<void> _recognize((String, SendPort) message) async {
  final (dir, reply) = message;
  final audio = ReceivePort();
  reply.send(audio.sendPort);
  if (Platform.isWindows) {
    // Windows also ships an older onnxruntime.dll in System32. Loading it
    // through the C API's implicit dependencies can crash before Dart regains
    // control. Pin both DLLs to the same package/application directory.
    final bundled = p.dirname(Platform.resolvedExecutable);
    final native = File(p.join(bundled, 'sherpa-onnx-c-api.dll')).existsSync()
        ? bundled
        : onnx.resolveSherpaOnnxPathSync() ?? bundled;
    DynamicLibrary.open(p.join(native, 'onnxruntime.dll'));
    onnx.initBindings(native);
  } else {
    onnx.initBindings();
  }
  final model = onnx.OnlineModelConfig(
    transducer: onnx.OnlineTransducerModelConfig(
      encoder: p.join(dir, 'encoder.int8.onnx'),
      decoder: p.join(dir, 'decoder.onnx'),
      joiner: p.join(dir, 'joiner.int8.onnx'),
    ),
    tokens: p.join(dir, 'tokens.txt'),
    numThreads: 1,
    provider: 'cpu',
    debug: false,
    modelType: 'zipformer2',
  );
  final recognizer = onnx.OnlineRecognizer(
    onnx.OnlineRecognizerConfig(model: model, enableEndpoint: false),
  );
  onnx.OnlineStream? stream;
  try {
    var detected = false;
    int? trailingByte;
    await for (final packet in audio) {
      if (packet == null) break;
      if (packet == false) {
        stream?.free();
        stream = null;
        detected = false;
        trailingByte = null;
        reply.send('');
        continue;
      }
      stream ??= recognizer.createStream();
      if (packet == true) {
        // Flush the encoder's right context, especially for short final words.
        stream.acceptWaveform(
          samples: Float32List(sampleRate),
          sampleRate: sampleRate,
        );
        stream.inputFinished();
      } else {
        final data = packet as Uint8List;
        if (data.isEmpty) continue;
        final bytes = ByteData.sublistView(data);
        final samples = Float32List(
          (data.length + (trailingByte == null ? 0 : 1)) ~/ 2,
        );
        var offset = 0;
        var i = 0;
        if (trailingByte != null) {
          samples[i++] = ((data[0] << 8) | trailingByte).toSigned(16) / 32768;
          offset++;
        }
        for (; i < samples.length; i++, offset += 2) {
          samples[i] = bytes.getInt16(offset, Endian.little) / 32768;
        }
        trailingByte = offset == data.length ? null : data[offset];
        if (samples.isEmpty) continue;
        stream.acceptWaveform(samples: samples, sampleRate: sampleRate);
      }
      while (recognizer.isReady(stream)) {
        recognizer.decode(stream);
        if (!detected && recognizer.getResult(stream).text.trim().isNotEmpty) {
          detected = true;
          reply.send(true);
        }
      }
      if (packet == true) {
        reply.send(recognizer.getResult(stream).text.trim());
        stream.free();
        stream = null;
        detected = false;
        trailingByte = null;
      }
    }
  } finally {
    audio.close();
    stream?.free();
    recognizer.free();
  }
}
