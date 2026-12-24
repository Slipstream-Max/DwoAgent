import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';

import 'chat_file_transfer.dart' show downloadFileName;

const _downloads = MethodChannel('com.dwoagent.mobile/downloads');

/// Exports a completed download from the app's temporary directory.
///
/// The caller owns [source] and can remove it once this future completes.
/// Cancellation returns false. Picker and copy errors propagate to the caller.
Future<bool> saveDownloadedFile(
  File source,
  String fileName, {
  String? mimeType,
}) async {
  if (!await source.exists()) {
    throw FileSystemException('Download is no longer available', source.path);
  }
  final name = downloadFileName(fileName, mimeType: mimeType);
  if (Platform.isAndroid || Platform.isIOS) {
    final saved = await _downloads.invokeMethod<bool>('save', {
      'path': source.absolute.path,
      'name': name,
      'mimeType': mimeType?.split(';').first.trim().toLowerCase(),
    });
    if (saved == null) throw StateError('Missing document picker result');
    return saved;
  }
  final destination = await getSaveLocation(suggestedName: name);
  if (destination == null) return false;
  if (await File(destination.path).exists() &&
      await FileSystemEntity.identical(source.path, destination.path)) {
    throw FileSystemException('Choose a location outside the temporary file');
  }
  await source.copy(destination.path);
  return true;
}
