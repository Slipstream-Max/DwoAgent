import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'dwo_storage.dart';
import 'secret_store.dart';
import 'settings_repository.dart';

/// 前端存储。`main()` 里用落盘实现覆盖默认的内存实现。
///
/// 放在 storage 层是为了让各 feature 都依赖它、而 feature 之间互不依赖。
final storageProvider = Provider<DwoStorage>((ref) => InMemoryStorage());

final secretStoreProvider = Provider<SecretStore>((ref) {
  final storage = ref.watch(storageProvider);
  return storage is InMemoryStorage
      ? StorageSecretStore(storage)
      : SecureSecretStore(storage);
});

final settingsRepositoryProvider = Provider<SettingsRepository>(
  (ref) => SettingsRepository(ref.watch(storageProvider)),
);
