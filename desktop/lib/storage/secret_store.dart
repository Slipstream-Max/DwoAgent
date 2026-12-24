import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'dwo_storage.dart';

/// 密码级数据（token）的存取口子。
///
/// Production credentials use the operating system's secure storage.
abstract interface class SecretStore {
  Future<String?> read(String reference);
  Future<void> write(String reference, String? value);
}

/// For in-memory fixtures only. Never use with persistent storage.
class StorageSecretStore implements SecretStore {
  const StorageSecretStore(this._storage);

  static const _prefix = 'secret:';

  final DwoStorage _storage;

  @override
  Future<String?> read(String reference) async {
    final value = await _storage.read('$_prefix$reference');
    return value is String ? value : null;
  }

  @override
  Future<void> write(String reference, String? value) =>
      _storage.write('$_prefix$reference', value);
}

/// OS keychain storage with one-way migration from the old JSON keys.
/// Migration and edits are serialized so a delayed read cannot restore a
/// deleted or replaced credential. A failed keychain write retains the legacy
/// copy for retry; it never falls back to writing new plaintext credentials.
class SecureSecretStore implements SecretStore {
  SecureSecretStore(this._legacy, {FlutterSecureStorage? secureStorage})
    : _secure =
          secureStorage ??
          const FlutterSecureStorage(
            // Developer ID distribution uses the user's login Keychain
            // without a provisioning profile for Keychain Sharing.
            mOptions: MacOsOptions(usesDataProtectionKeychain: false),
            wOptions: WindowsOptions(useBackwardCompatibility: false),
          );

  final DwoStorage _legacy;
  final FlutterSecureStorage _secure;
  Future<void> _tail = Future.value();
  bool _migrated = false;

  Future<T> _serialized<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  String _key(String reference) => 'dwo-desktop:$reference';

  Future<void> _migrate() async {
    if (_migrated) return;
    final entries = await _legacy.snapshot();
    for (final entry in entries.entries) {
      if (!entry.key.startsWith('secret:') || entry.value is! String) continue;
      final reference = entry.key.substring('secret:'.length);
      final key = _key(reference);
      if (await _secure.read(key: key) == null) {
        await _secure.write(key: key, value: entry.value! as String);
      }
      await _legacy.write(entry.key, null);
    }
    _migrated = true;
  }

  Future<void> migrate() => _serialized(_migrate);

  @override
  Future<String?> read(String reference) => _serialized(() async {
    await _migrate();
    return _secure.read(key: _key(reference));
  });

  @override
  Future<void> write(String reference, String? value) => _serialized(() async {
    await _migrate();
    if (value == null) {
      await _secure.delete(key: _key(reference));
    } else {
      await _secure.write(key: _key(reference), value: value);
    }
  });
}
