import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';
import '../model/composer_models.dart';

/// 通过 daemon `workspace.list` 搜索当前会话工作区下的文件与文件夹。
///
/// 单独抽成可替换的 provider，单测里可以无痛注入假数据。
class WorkspacePathSearcher {
  const WorkspacePathSearcher(this._connection);

  final DaemonConnection? _connection;

  Future<WorkspacePathSearchResult> search({
    String? sessionId,
    String? cwd,
    required String query,
    int limit = 50,
  }) async {
    final connection = _connection;
    if (connection == null) {
      return const WorkspacePathSearchResult(supported: false);
    }
    if (!connection.supports('workspace.list')) {
      return const WorkspacePathSearchResult(supported: false);
    }
    final hasSession = sessionId != null && sessionId.isNotEmpty;
    final hasCwd = cwd != null && cwd.isNotEmpty;
    if (!hasSession && !hasCwd) {
      return const WorkspacePathSearchResult();
    }
    try {
      final raw = await connection.rpc.call(
        'workspace.list',
        params: {
          if (hasSession) 'sessionId': sessionId,
          if (!hasSession && hasCwd) 'cwd': cwd,
          'query': query,
          'limit': limit,
        },
      );
      final root = raw['root'] is String ? raw['root'] as String : '';
      final truncated = raw['truncated'] == true;
      final list = raw['entries'];
      final entries = <WorkspacePathEntry>[];
      if (list is List) {
        for (final item in list) {
          if (item is! Map) continue;
          final path = item['path']?.toString() ?? '';
          final relativePath = item['relativePath']?.toString() ?? '';
          final name = item['name']?.toString() ?? '';
          final uri = item['uri']?.toString() ?? '';
          if (path.isEmpty || name.isEmpty) continue;
          entries.add(
            WorkspacePathEntry(
              name: name,
              relativePath: relativePath.isEmpty ? name : relativePath,
              path: path,
              uri: uri,
              isDir: item['isDir'] == true,
              size: (item['size'] as num?)?.toInt() ?? 0,
            ),
          );
        }
      }
      return WorkspacePathSearchResult(
        root: root,
        entries: entries,
        truncated: truncated,
        supported: true,
      );
    } catch (_) {
      return const WorkspacePathSearchResult();
    }
  }
}

final workspacePathSearcherProvider = Provider<WorkspacePathSearcher>(
  (ref) => WorkspacePathSearcher(ref.watch(daemonConnectionProvider)),
);
