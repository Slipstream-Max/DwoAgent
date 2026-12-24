import 'dart:io';

import 'package:dwo_speech/dwo_speech.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

final speechModelPickerProvider = Provider((_) => const SpeechModelPicker());

class SpeechModelPicker {
  const SpeechModelPicker();

  Future<void> pick(
    LocalSpeech speech, {
    required bool archive,
    required bool mobile,
  }) async {
    if (Platform.isAndroid) {
      await _pickAndroid(speech, archive);
    } else if (archive) {
      final file = await openFile();
      if (file != null) {
        await speech.importModel([File(file.path)], archive: true);
      }
    } else if (mobile) {
      final files = await openFiles();
      await speech.importModel([
        for (final file in files) File(file.path),
      ], archive: false);
    } else {
      final path = await getDirectoryPath();
      if (path != null) await speech.importFolder(Directory(path));
    }
  }

  // file_selector_android returns entire files over the platform channel.
  // Stream these large documents into a private temporary directory instead.
  Future<void> _pickAndroid(LocalSpeech speech, bool archive) async {
    const picker = MethodChannel('com.dwoagent.mobile/speech_import');
    final temp = await (await getTemporaryDirectory()).createTemp(
      'speech-import-',
    );
    try {
      final picked = await picker.invokeMethod<bool>('pick', {
        'directory': temp.path,
        'files': archive ? ['model.tar.bz2'] : LocalSpeech.fileNames,
      });
      if (picked != true) return;
      if (archive) {
        await speech.importModel([
          File('${temp.path}/model.tar.bz2'),
        ], archive: true);
      } else {
        await speech.importFolder(temp);
      }
    } on PlatformException catch (error) {
      if (error.code == 'invalid_model') throw const FormatException();
      rethrow;
    } finally {
      await temp.delete(recursive: true);
    }
  }
}
