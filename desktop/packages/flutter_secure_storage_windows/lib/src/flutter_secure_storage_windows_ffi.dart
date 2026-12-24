import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show debugPrint, visibleForTesting;
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:win32/win32.dart';

String? _configuredDataDirectory;

@visibleForTesting
const String encryptedJsonFileName = 'flutter_secure_storage.dat';

class _AsyncLock {
  Future<void> _last = Future.value();

  Future<T> run<T>(Future<T> Function() fn) {
    final next = _last.then((_) => fn());
    _last = next.then<void>((_) {}, onError: (_) {});
    return next;
  }
}

/// Pure-Dart Windows DPAPI implementation of [FlutterSecureStoragePlatform].
///
/// Avoids the upstream native C++ ATL plugin while keeping per-user DPAPI
/// encryption (`CryptProtectData` / `CryptUnprotectData`) and atomic file writes.
class FlutterSecureStorageWindows extends FlutterSecureStoragePlatform {
  FlutterSecureStorageWindows();

  static void configureDataDirectory(String directoryPath) {
    _configuredDataDirectory = directoryPath;
  }

  static void registerWith() {
    FlutterSecureStoragePlatform.instance = FlutterSecureStorageWindows();
  }

  final _lock = _AsyncLock();

  Future<File> _storeFile() async {
    final dir =
        _configuredDataDirectory ??
        (await getApplicationSupportDirectory()).path;
    return File(path.canonicalize(path.join(dir, encryptedJsonFileName)));
  }

  Future<Map<String, String>> _load() async {
    final file = await _storeFile();
    if (!file.existsSync()) return {};
    final Uint8List encrypted;
    try {
      encrypted = await file.readAsBytes();
    } on FileSystemException {
      return {};
    }
    if (encrypted.isEmpty) return {};

    final String plainText;
    try {
      plainText = _dpapiUnprotect(encrypted);
    } catch (e) {
      debugPrint('DPAPI decrypt failed, removing corrupt store ${file.path}: $e');
      await _safeDelete(file);
      rethrow;
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(plainText);
    } on FormatException catch (e) {
      debugPrint('DPAPI JSON parse failed, removing corrupt store ${file.path}: $e');
      await _safeDelete(file);
      rethrow;
    }
    if (decoded is! Map) {
      await _safeDelete(file);
      throw const FormatException('DPAPI store JSON is not an object.');
    }
    return {
      for (final e in decoded.entries)
        if (e.key is String && e.value is String)
          e.key as String: e.value as String,
    };
  }

  Future<void> _save(Map<String, String> data) async {
    final file = await _storeFile();
    final encrypted = _dpapiProtect(utf8.encode(jsonEncode(data)));
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsBytes(encrypted, flush: true);
    await tmp.rename(file.path);
  }

  Future<void> _safeDelete(File file) async {
    try {
      if (file.existsSync()) await file.delete();
    } on FileSystemException {
      // Ignore concurrent deletion.
    }
  }

  @override
  Future<bool> containsKey({
    required String key,
    required Map<String, String> options,
  }) => _lock.run(() async => (await _load()).containsKey(key));

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) => _lock.run(() async => (await _load())[key]);

  @override
  Future<Map<String, String>> readAll({
    required Map<String, String> options,
  }) => _lock.run(_load);

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) => _lock.run(() async {
    final map = await _load();
    map[key] = value;
    await _save(map);
  });

  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) => _lock.run(() async {
    final map = await _load();
    if (map.remove(key) != null) await _save(map);
  });

  @override
  Future<void> deleteAll({required Map<String, String> options}) =>
      _lock.run(() async => _safeDelete(await _storeFile()));
}

String _dpapiUnprotect(Uint8List encrypted) => using((alloc) {
  final pIn = alloc<Uint8>(encrypted.length);
  pIn.asTypedList(encrypted.length).setAll(0, encrypted);
  final inBlob = alloc.allocate<CRYPT_INTEGER_BLOB>(sizeOf<CRYPT_INTEGER_BLOB>())
    ..ref.cbData = encrypted.length
    ..ref.pbData = pIn;
  final outBlob = alloc.allocate<CRYPT_INTEGER_BLOB>(sizeOf<CRYPT_INTEGER_BLOB>());

  final Win32Result(value: ok, error: err) = CryptUnprotectData(
    inBlob,
    null,
    null,
    null,
    0,
    outBlob,
  );
  if (!ok || outBlob.ref.pbData.address == NULL) {
    throw WindowsException(
      (ok ? ERROR_OUTOFMEMORY : err).toHRESULT(),
      message: 'CryptUnprotectData failed',
    );
  }
  try {
    return utf8.decoder.convert(
      outBlob.ref.pbData.asTypedList(outBlob.ref.cbData),
    );
  } finally {
    LocalFree(HLOCAL(outBlob.ref.pbData.cast()));
  }
});

Uint8List _dpapiProtect(List<int> plainBytes) => using((alloc) {
  final pIn = alloc<Uint8>(plainBytes.length);
  pIn.asTypedList(plainBytes.length).setAll(0, plainBytes);
  final inBlob = alloc.allocate<CRYPT_INTEGER_BLOB>(sizeOf<CRYPT_INTEGER_BLOB>())
    ..ref.cbData = plainBytes.length
    ..ref.pbData = pIn;
  final outBlob = alloc.allocate<CRYPT_INTEGER_BLOB>(sizeOf<CRYPT_INTEGER_BLOB>());

  final Win32Result(value: ok, error: err) = CryptProtectData(
    inBlob,
    null,
    null,
    null,
    0,
    outBlob,
  );
  if (!ok || outBlob.ref.pbData.address == NULL) {
    throw WindowsException(
      (ok ? ERROR_OUTOFMEMORY : err).toHRESULT(),
      message: 'CryptProtectData failed',
    );
  }
  try {
    return Uint8List.fromList(
      outBlob.ref.pbData.asTypedList(outBlob.ref.cbData),
    );
  } finally {
    LocalFree(HLOCAL(outBlob.ref.pbData.cast()));
  }
});
