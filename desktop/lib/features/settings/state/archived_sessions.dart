import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../daemon/daemon_repository.dart';

/// 一条归档会话 —— 设置 · 归档 页里那几行（标题 + 最后活动时间）。
@immutable
class ArchivedSessionEntry {
  const ArchivedSessionEntry({
    required this.id,
    required this.title,
    required this.updatedAtMs,
  });

  factory ArchivedSessionEntry.fromJson(Map<String, Object?> item) =>
      ArchivedSessionEntry(
        id: item['sessionId'] as String? ?? '',
        title: item['title'] as String? ?? '',
        updatedAtMs: (item['updatedAt'] as num?)?.toInt() ?? 0,
      );

  final String id;
  final String title;

  /// 最后一次活动的毫秒时间戳（`session.list` 的 `updatedAt`）。
  final int updatedAtMs;
}

/// 归档过的会话清单（`session.list` 带 `archived: true`），新的在前。
///
/// 没连 daemon 时给空列表 —— 设置页不因为断线炸掉；测试直接 override 这个
/// provider。
final archivedSessionsProvider =
    FutureProvider.autoDispose<List<ArchivedSessionEntry>>((ref) async {
      final connection = ref.watch(daemonConnectionProvider);
      if (connection == null) return const <ArchivedSessionEntry>[];
      final sessions = await DaemonRepository(connection)
          .sessions(archived: true);
      final entries = [
        for (final item in sessions) ArchivedSessionEntry.fromJson(item),
      ]..sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
      return entries;
    });
