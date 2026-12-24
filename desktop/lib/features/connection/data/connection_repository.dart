import '../../../storage/dwo_storage.dart';
import '../../../storage/secret_store.dart';
import '../model/connection_profile.dart';

/// Remote access credential; local IPC relies on OS permissions.
class ConnectionCredentials {
  const ConnectionCredentials({this.token});
  final String? token;
  bool get isComplete => token?.trim().isNotEmpty ?? false;
}

/// 连接表的读写（前端本地数据，不含任何 daemon 侧配置）。
class ConnectionRepository {
  const ConnectionRepository(
    this._storage,
    this._secrets, {
    this.allowLocal = true,
  });

  final DwoStorage _storage;
  final SecretStore _secrets;
  final bool allowLocal;

  Future<List<ConnectionProfile>> load() async {
    // Loading device metadata must work without a keyring. SecureSecretStore
    // migrates legacy credentials on the first remote credential read/write.
    final raw = await _storage.read(StorageKeys.connections);
    if (raw is! List) {
      final seeded = [if (allowLocal) const ConnectionProfile.local()];
      await save(seeded);
      return seeded;
    }
    final profiles = [
      for (final entry in raw)
        if (entry is Map<String, Object?>)
          ConnectionProfile.fromJson(entry)
        else if (entry is Map)
          ConnectionProfile.fromJson(entry.cast<String, Object?>()),
    ];
    return [
      if (allowLocal && !profiles.any((item) => item.isLocal))
        const ConnectionProfile.local(),
      for (final profile in profiles)
        if (allowLocal || !profile.isLocal) profile,
    ];
  }

  Future<void> save(List<ConnectionProfile> connections) => _storage.write(
    StorageKeys.connections,
    [for (final connection in connections) connection.toJson()],
  );

  Future<ConnectionCredentials> tokensFor(ConnectionProfile profile) async =>
      profile.isLocal
      ? const ConnectionCredentials()
      : ConnectionCredentials(
          token: await _secrets.read(_tokenRef(profile.id)),
        );

  Future<void> saveTokens(
    ConnectionProfile profile,
    ConnectionCredentials tokens,
  ) async {
    if (profile.isLocal) return;
    await _secrets.write(_tokenRef(profile.id), tokens.token);
  }

  Future<void> deleteTokens(String id) async {
    await _secrets.write(_tokenRef(id), null);
  }

  String _tokenRef(String id) => 'connection/$id/token';
}
