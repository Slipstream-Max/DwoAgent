import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'windows_proxy.dart';

/// Only [install] accesses the network. Local imports never open a client.
class XAsrStore {
  XAsrStore(this.root);

  static const name =
      'sherpa-onnx-x-asr-480ms-streaming-zipformer-transducer-zh-en-punct-int8-2026-06-05';
  static final url = Uri.https(
    'github.com',
    '/k2-fsa/sherpa-onnx/releases/download/asr-models/$name.tar.bz2',
  );
  static const bytes = 133895136;
  static const checksum =
      'fa5f63d618e5a01526e275a358bb7772e403f84808a4769fba52cffd8160bf74';
  static const files = {
    'encoder.int8.onnx': 155278641,
    'decoder.onnx': 11309084,
    'joiner.int8.onnx': 2581422,
    'tokens.txt': 58806,
  };
  // Digests of the four members of the same pinned release. The archive's
  // checksum alone cannot protect imports of already extracted files.
  static const _digests = {
    'encoder.int8.onnx':
        '908596dcc137a73b95be908ca55e88caa1b3dbbe8027c171615f4b0609c5eb1e',
    'decoder.onnx':
        'a1cbc9eac2d5e3fb6617a218c67ad6daaa7f4e0fd225f08b2c22ab0413c8c257',
    'joiner.int8.onnx':
        'aedb7fa697b2ab43f20499826fff7c997eea7d67db77be97769aeeeb726e63b3',
    'tokens.txt':
        'b818a60878b9aae978cbb8ad594acbd403d76d1af2e31ef4197c84e2dbdba27c',
  };

  final Directory root;
  Directory get directory =>
      Directory(p.join(root.path, 'x-asr-480ms-20260605'));

  Future<bool> installed() async {
    for (final entry in files.entries) {
      final file = File(p.join(directory.path, entry.key));
      if (!await file.exists() || await file.length() != entry.value) {
        return false;
      }
    }
    return true;
  }

  Future<void> remove() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  }

  /// Never move or unpack over a selected file. The model only becomes
  /// visible to the recognizer after the complete staged copy has passed.
  Future<void> importLocal(List<File> selected, {required bool archive}) async {
    await root.create(recursive: true);
    final temp = await root.createTemp('import-');
    try {
      if (archive) {
        if (selected.length != 1 || await selected.single.length() != bytes) {
          throw const FormatException('Invalid X-ASR archive');
        }
        await installFrom(
          selected.single.openRead(),
          temp,
          progress: (_) {},
          installing: () {},
          cancelled: () => false,
        );
        return;
      }
      final sources = {
        for (final file in selected) p.basename(file.path): file,
      };
      if (selected.length != files.length ||
          !sources.keys.toSet().containsAll(files.keys)) {
        throw const FormatException('Missing X-ASR files');
      }
      final staged = await Directory(p.join(temp.path, 'model')).create();
      for (final entry in files.entries) {
        final source = sources[entry.key]!;
        if (!await source.exists() || await source.length() != entry.value) {
          throw FormatException('Invalid X-ASR file ${entry.key}');
        }
        await source.copy(p.join(staged.path, entry.key));
      }
      await _verifyFiles(staged.path);
      await _commit(staged);
    } finally {
      await temp.delete(recursive: true);
    }
  }

  static Future<void> _verifyFiles(String directory) => Isolate.run(() async {
    for (final entry in _digests.entries) {
      final file = File(p.join(directory, entry.key));
      if ((await sha256.bind(file.openRead()).first).toString() !=
          entry.value) {
        throw FormatException('Invalid X-ASR file ${entry.key}');
      }
    }
  });

  Future<void> install(
    HttpClient client, {
    required void Function(int) progress,
    required void Function() installing,
    required bool Function() cancelled,
  }) async {
    await root.create(recursive: true);
    final temp = await root.createTemp('install-');
    try {
      const timeout = Duration(seconds: 45);
      if (Platform.isWindows) configureWindowsProxy(client);
      final request = await client.getUrl(url).timeout(timeout);
      final response = await request.close().timeout(timeout);
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException('HTTP ${response.statusCode}');
      }
      await installFrom(
        response.timeout(timeout),
        temp,
        progress: progress,
        installing: installing,
        cancelled: cancelled,
      );
    } finally {
      await temp.delete(recursive: true);
    }
  }

  Future<void> installFrom(
    Stream<List<int>> data,
    Directory temp, {
    required void Function(int) progress,
    required void Function() installing,
    required bool Function() cancelled,
  }) async {
    final archive = File(p.join(temp.path, 'model.tar.bz2'));
    var count = 0;
    final sink = archive.openWrite();
    try {
      await sink.addStream(
        data.map((block) {
          count += block.length;
          if (count > bytes || cancelled()) throw const FormatException();
          progress(count);
          return block;
        }),
      );
    } finally {
      await sink.close();
    }
    if (count != bytes) throw const FormatException();
    if (cancelled()) return;
    installing();
    final staged = Directory(p.join(temp.path, 'model'));
    await _verifyAndUnpack(archive.path, staged.path);
    if (!cancelled()) await _commit(staged);
  }

  Future<void> _commit(Directory staged) async {
    if (await installed()) return;
    await remove();
    await staged.rename(directory.path);
  }
}

// Pass paths only. Capturing the client or progress callbacks would send
// unsendable UI state into the isolate.
Future<void> _verifyAndUnpack(String path, String destination) => Isolate.run(
  () async {
    final file = File(path);
    if ((await sha256.bind(file.openRead()).first).toString() !=
        XAsrStore.checksum) {
      throw const FormatException('Invalid X-ASR archive');
    }
    // Use a file-backed tar so the 155 MB encoder never sits in the Dart heap.
    final tarPath = '$path.tar';
    final input = InputFileStream(path);
    final output = OutputFileStream(tarPath);
    try {
      BZip2Decoder().decodeStream(input, output, throwOnError: true);
    } finally {
      output.closeSync();
      input.closeSync();
    }
    await file.delete();
    final tar = InputFileStream(tarPath);
    try {
      final contents = TarDecoder().decodeStream(tar, verify: true);
      Directory(destination).createSync();
      for (final entry in XAsrStore.files.entries) {
        final member = contents.findFile('${XAsrStore.name}/${entry.key}');
        if (member == null ||
            !member.isFile ||
            member.isSymbolicLink ||
            member.size != entry.value) {
          throw const FormatException('Invalid X-ASR file');
        }
        final target = File(p.join(destination, entry.key));
        final out = OutputFileStream(target.path);
        try {
          member.writeContent(out);
        } finally {
          out.closeSync();
        }
        if (target.lengthSync() != entry.value) throw const FormatException();
      }
    } finally {
      tar.closeSync();
    }
  },
);
