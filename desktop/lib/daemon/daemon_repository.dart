import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'daemon_connection.dart';

/// Wire maps stop at repository/adaptor boundaries, not in widgets.
class DaemonRepository {
  const DaemonRepository(this.connection);
  final DaemonConnection connection;

  Future<JsonObject> object(String method, [JsonObject params = const {}]) =>
      connection.rpc.call(method, params: params);

  Future<Object?> value(String method, [JsonObject params = const {}]) =>
      connection.rpc.callValue(method, params: params);

  Future<List<JsonObject>> list(
    String method, [
    JsonObject params = const {},
  ]) async {
    final data = await value(method, params);
    if (data is! List) throw FormatException('$method 未返回列表');
    return data.map(jsonObject).toList(growable: false);
  }

  bool get supportsCompactSessions =>
      connection.supports('session.list.compact');

  Future<List<JsonObject>> sessions({
    bool archived = false,
    bool compact = false,
    Set<String>? sessionIds,
  }) async {
    final method = compact && supportsCompactSessions
        ? 'session.list.compact'
        : 'session.list';
    if (sessionIds != null &&
        (method == 'session.list' ||
            archived ||
            sessionIds.isEmpty ||
            sessionIds.length > 64)) {
      throw ArgumentError('Invalid session subset');
    }
    final result = <JsonObject>[];
    final seen = <int>{};
    int? cursor;
    do {
      final response = await value(method, {
        'all': true,
        if (sessionIds != null)
          'sessionIds': sessionIds.toList()
        else
          'limit': 200,
        if (archived) 'archived': true,
        'cursor': ?cursor,
      });
      if (response is List) return response.map(jsonObject).toList();
      final page = jsonObject(response);
      result.addAll((page['sessions'] as List).map(jsonObject));
      cursor = (page['nextCursor'] as num?)?.toInt();
      if (sessionIds != null && cursor != null) {
        throw const FormatException('Incomplete session subset');
      }
      if (cursor != null && !seen.add(cursor)) {
        throw const FormatException('session.list 返回重复分页游标');
      }
    } while (cursor != null);
    return result;
  }
}

JsonObject jsonObject(Object? value) {
  if (value is Map) return Map<String, Object?>.from(value);
  throw const FormatException('需要 JSON 对象');
}

final daemonRepositoryProvider = Provider<DaemonRepository>((ref) {
  final connection = ref.watch(daemonConnectionProvider);
  if (connection == null) throw StateError('尚未连接 daemon');
  return DaemonRepository(connection);
});
