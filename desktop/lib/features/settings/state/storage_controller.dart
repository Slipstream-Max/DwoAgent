import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../daemon/daemon_repository.dart';
import '../model/storage_models.dart';

/// 调用 `storage.*` RPC 的薄封装；单测可通过覆写该 provider 录制和断言调用。
typedef StorageRpcCaller = Future<Map<String, Object?>> Function(
  String method, [
  Map<String, Object?> params,
]);

final storageRpcCallerProvider = Provider<StorageRpcCaller?>((ref) {
  final connection = ref.watch(daemonConnectionProvider);
  if (connection == null) return null;
  final repo = DaemonRepository(connection);
  return (method, [params = const {}]) => repo.object(method, params);
});

/// Profile 存储占用快照（`storage.get`）。
/// 保留缓存，避免切换设置子页时重复全量扫描；点击「刷新」或执行清理后由 UI 主动 invalidate。
final storageSummaryProvider = FutureProvider<StorageSummary?>((ref) async {
  final call = ref.watch(storageRpcCallerProvider);
  if (call == null) return null;
  final data = await call('storage.get');
  return StorageSummary.fromJson(data);
});

/// 逐会话数据库体积（`storage.session.list`）。
///
/// `storage.get` 为了首屏速度不再扫描文档/分块表，这里在页面出现后
/// 单独加载体积明细；会话清理弹窗会等它完成再打开。
final storageSessionSizesProvider = FutureProvider<Map<String, int>?>((
  ref,
) async {
  final call = ref.watch(storageRpcCallerProvider);
  if (call == null) return null;
  final data = await call('storage.session.list');
  return {
    for (final item in (data['sessions'] as List? ?? const []))
      if (item is Map && item['sessionId'] is String)
        item['sessionId'] as String: (item['dbBytes'] as num?)?.toInt() ?? 0,
  };
});
