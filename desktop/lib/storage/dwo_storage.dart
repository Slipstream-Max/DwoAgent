import 'dart:convert';
import 'dart:io';

import 'app_paths.dart';

/// 前端持久化存储。
///
/// **只存这个客户端自己的东西**（连接表、主题、token 副本…），
/// 不碰 daemon 的 profile / runtime 配置——那些属于后端，由 daemon 自己管。
///
/// 数据形状是一个按 key 分区的 JSON 对象：`{"connections": [...], "settings": {...}}`，
/// 整体落在一个文件里，方便随时换成别的实现（凭据管理器、云同步…）。
abstract interface class DwoStorage {
  /// 读取 key 下的 JSON 值；不存在返回 null。
  Future<Object?> read(String key);

  /// 写入 key 下的 JSON 值（null 表示删除）。
  Future<void> write(String key, Object? value);

  /// 当前所有 key，用于排查。
  Future<Map<String, Object?>> snapshot();
}

/// 单文件 JSON 实现。
class JsonFileStorage implements DwoStorage {
  JsonFileStorage(this.file);

  final File file;
  Map<String, Object?> _cache = {};
  bool _loaded = false;
  Future<JsonFileStorage>? _loading;

  /// 所有落盘排成一条队列：`write` 是整份 JSON 覆盖写，两次并发写各自编码
  /// 不同时刻的 `_cache`，后完成的那次可能把前一次的新值写回去。
  Future<void> _writeTail = Future.value();

  /// 默认位置：应用支持目录下的 `dwo-desktop.json`。
  static Future<JsonFileStorage> openDefault() async {
    final paths = AppPaths.current ?? await AppPaths.initialize();
    final file = File(
      '${paths.clientPath}${Platform.pathSeparator}dwo-desktop.json',
    );
    return JsonFileStorage(file).load();
  }

  Future<JsonFileStorage> load() {
    if (_loaded) return Future.value(this);
    // 并发读只读一次：一个 load 还在等磁盘时，另一个 load 不能把期间写进
    // `_cache` 的新值再拿磁盘旧内容盖回去。
    final loading = _loading;
    if (loading != null) return loading;
    final future = _load();
    _loading = future;
    return future;
  }

  Future<JsonFileStorage> _load() async {
    try {
      if (await file.exists()) {
        final raw = await file.readAsString();
        if (raw.trim().isNotEmpty) {
          try {
            final decoded = jsonDecode(raw);
            if (decoded is Map<String, Object?>) {
              _cache = decoded;
            } else {
              await _backupCorrupt();
            }
          } on FormatException {
            await _backupCorrupt();
          }
        }
      }
      _loaded = true;
      return this;
    } finally {
      _loading = null;
    }
  }

  Future<void> _backupCorrupt() async {
    try {
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final backup = File('${file.path}.corrupt.$stamp');
      await file.copy(backup.path);
    } catch (_) {
      // Best-effort backup; never fall back to InMemoryStorage and lose Keychain.
    }
    _cache = {};
  }

  @override
  Future<Object?> read(String key) async {
    await load();
    return _cache[key];
  }

  @override
  Future<void> write(String key, Object? value) {
    final result = _writeTail.then((_) async {
      await load();
      if (value == null) {
        _cache.remove(key);
      } else {
        _cache[key] = value;
      }
      await _flush();
    });
    // 一次写失败不能把后面的写永远堵死。
    _writeTail = result.then((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  @override
  Future<Map<String, Object?>> snapshot() async {
    await load();
    return Map.unmodifiable(_cache);
  }

  Future<void> _flush() async {
    await file.parent.create(recursive: true);
    const encoder = JsonEncoder.withIndent('  ');
    final payload = encoder.convert(_cache);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(payload, flush: true);
    try {
      await tmp.rename(file.path);
    } on FileSystemException {
      // Windows rename can fail when target already exists on some filesystems.
      await tmp.copy(file.path);
      try {
        await tmp.delete();
      } catch (_) {}
    }
  }
}

/// 内存实现。
///
/// `main()` 在插件可用之前（或测试里）用它，UI 逻辑完全一致。
class InMemoryStorage implements DwoStorage {
  InMemoryStorage([Map<String, Object?>? seed]) : _cache = {...?seed};

  final Map<String, Object?> _cache;

  @override
  Future<Object?> read(String key) async => _cache[key];

  @override
  Future<void> write(String key, Object? value) async {
    if (value == null) {
      _cache.remove(key);
    } else {
      _cache[key] = value;
    }
  }

  @override
  Future<Map<String, Object?>> snapshot() async => Map.unmodifiable(_cache);
}

/// 存储分区 key。
abstract final class StorageKeys {
  static const connections = 'connections';
  static const settings = 'settings';

  /// 看板卡片顺序（`{sectionId: [sessionId, ...]}`，只记**根**会话）。
  ///
  /// daemon 不持久化分区内卡片顺序，这份偏好归客户端自己：拖拽后把顺序
  /// 落到这里；清单刷新合并时再套回去，别把用户排好的顺序弹走。
  ///
  /// 侧栏里同一父会话下面的子会话顺序也用同一个 key（以父会话 id 为 key），
  /// 另外 `work:sessions` 记没有项目归属的那串会话。
  static const boardOrder = 'boardOrder';

  /// 侧栏项目顺序（`[projectId, ...]`）。
  ///
  /// daemon 按创建时间返回项目；这里只改客户端的显示顺序，不写 daemon 数据。
  static const projectOrder = 'projectOrder';

  /// 置顶的会话（`[sessionId, ...]`，按置顶先后排）。
  ///
  /// daemon 的会话记录里还没有「置顶」字段，这份偏好先归客户端自己：
  /// 重启 / 重连后从这儿读回来；认不出的 id（已删除 / 别的设备上的）只是不画。
  static const pinnedSessions = 'pinnedSessions';
}
