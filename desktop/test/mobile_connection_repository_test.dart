import 'package:dwo_desktop/features/connection/data/connection_repository.dart';
import 'package:dwo_desktop/features/connection/model/connection_profile.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:dwo_desktop/storage/secret_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'mobile connection storage does not seed or expose the local daemon',
    () async {
      final storage = InMemoryStorage({
        'connections': [
          const ConnectionProfile.local().toJson(),
          const ConnectionProfile(
            id: 'office',
            name: '办公室电脑',
            address: 'wss://office.example.test/ws',
            isDefault: true,
          ).toJson(),
        ],
      });
      final repository = ConnectionRepository(
        storage,
        StorageSecretStore(storage),
        allowLocal: false,
      );

      final connections = await repository.load();
      expect(connections, hasLength(1));
      expect(connections.single.id, 'office');
      expect(connections.single.isLocal, isFalse);
    },
  );

  test(
    'mobile connection storage starts empty without a host pairing',
    () async {
      final storage = InMemoryStorage();
      final repository = ConnectionRepository(
        storage,
        StorageSecretStore(storage),
        allowLocal: false,
      );

      expect(await repository.load(), isEmpty);
    },
  );
}
