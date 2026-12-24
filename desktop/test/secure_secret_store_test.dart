import 'dart:async';
import 'dart:io';

import 'package:dwo_desktop/features/connection/data/connection_repository.dart';
import 'package:dwo_desktop/features/connection/model/connection_profile.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:dwo_desktop/storage/secret_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class ControlledKeychain extends FlutterSecureStorage {
  final values = <String, String>{};
  bool unavailable = false;
  bool failWrites = false;
  Completer<void>? barrier;

  @override
  Future<String?> read({
    required String key,
    dynamic iOptions,
    dynamic aOptions,
    dynamic lOptions,
    dynamic wOptions,
    dynamic webOptions,
    dynamic mOptions,
  }) async {
    if (unavailable) throw StateError('keychain unavailable');
    return values[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    dynamic iOptions,
    dynamic aOptions,
    dynamic lOptions,
    dynamic wOptions,
    dynamic webOptions,
    dynamic mOptions,
  }) async {
    if (unavailable) throw StateError('keychain unavailable');
    await barrier?.future;
    if (failWrites) throw StateError('keychain unavailable');
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    dynamic iOptions,
    dynamic aOptions,
    dynamic lOptions,
    dynamic wOptions,
    dynamic webOptions,
    dynamic mOptions,
  }) async {
    values.remove(key);
  }
}

void main() {
  test(
    'local IPC works without a keyring; remote credentials still require it',
    () async {
      const local = ConnectionProfile.local(id: 'local-preview');
      const remote = ConnectionProfile(id: 'remote', name: 'Remote');
      final storage = InMemoryStorage({
        'secret:connection/remote/token': 'legacy-remote',
      });
      final keychain = ControlledKeychain()..unavailable = true;
      final repository = ConnectionRepository(
        storage,
        SecureSecretStore(storage, secureStorage: keychain),
      );
      expect(await repository.load(), isNotEmpty);
      expect((await repository.tokensFor(local)).token, isNull);
      await repository.saveTokens(local, const ConnectionCredentials());
      expect(
        await storage.read('secret:connection/remote/token'),
        'legacy-remote',
      );
      await expectLater(repository.tokensFor(remote), throwsStateError);
      keychain.unavailable = false;
      expect((await repository.tokensFor(remote)).token, 'legacy-remote');
      expect(await storage.read('secret:connection/remote/token'), isNull);
    },
  );

  test(
    'migrates all persisted credentials before removing plaintext',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'dwo-secret-test-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/settings.json');
      final storage = JsonFileStorage(file);
      await storage.write('secret:connection/one/token', 'legacy-one');
      await storage.write('secret:connection/two/token', 'legacy-two');
      await storage.write('theme', 'dark');
      final keychain = ControlledKeychain();
      final secrets = SecureSecretStore(storage, secureStorage: keychain);
      await secrets.migrate();
      expect(await secrets.read('connection/one/token'), 'legacy-one');
      expect(await secrets.read('connection/two/token'), 'legacy-two');
      await secrets.write('connection/one/token', 'new-token');
      final persisted = await file.readAsString();
      expect(persisted, isNot(contains('legacy-')));
      expect(persisted, isNot(contains('new-token')));
      expect((await JsonFileStorage(file).snapshot())['theme'], 'dark');
    },
  );

  test('failed migration retains the only copy and retries without plaintext fallback', () async {
    final storage = InMemoryStorage({'secret:connection/a/token': 'old'});
    final keychain = ControlledKeychain()..failWrites = true;
    final secrets = SecureSecretStore(storage, secureStorage: keychain);
    await expectLater(
      secrets.write('connection/a/token', 'replacement'),
      throwsStateError,
    );
    expect(await storage.read('secret:connection/a/token'), 'old');
    keychain.failWrites = false;
    await secrets.write('connection/a/token', 'replacement');
    expect(await secrets.read('connection/a/token'), 'replacement');
    expect(await storage.read('secret:connection/a/token'), isNull);
  });

  test(
    'a delayed migration cannot resurrect a credential deleted concurrently',
    () async {
      final storage = InMemoryStorage({'secret:connection/a/token': 'old'});
      final barrier = Completer<void>();
      final keychain = ControlledKeychain()..barrier = barrier;
      final secrets = SecureSecretStore(storage, secureStorage: keychain);
      final migrating = secrets.migrate();
      final deleting = secrets.write('connection/a/token', null);
      barrier.complete();
      await Future.wait([migrating, deleting]);
      expect(await secrets.read('connection/a/token'), isNull);
      expect(keychain.values, isEmpty);
    },
  );
}
