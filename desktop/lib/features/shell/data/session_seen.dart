import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

/// 记住每条会话"最后一次被看到时，它的回合结束时间"。
///
/// 侧栏行尾的状态点只在 `lastTurnFinishedAtMs > seenAt` 时亮：
/// 完成 → 蓝点，失败 → 红点；下一轮开始（running）时不显示。
/// 打开会话即视为已读，把 seenAt 推到当前回合的结束时间；已经摆在眼前的会话
/// （活动 Tab / 分屏窗格）同样算已读 —— 点不该在自己眼皮底下亮着。
class SessionSeen {
  static const _fileName = 'session_seen.json';
  // 会话 ID 不允许包含 $，因此可以沿用旧版的扁平时间表。
  static const _floorKey = r'$floorMs';
  static final Map<String, int> _seen = <String, int>{};
  static File? _file;
  static Future<void>? _saving;
  static bool _dirty = false;

  static int seenAt(String sessionId) =>
      math.max(_seen[sessionId] ?? 0, _seen[_floorKey] ?? 0);

  /// 首次启动就保存已读下限，即使没有打开会话，也能保留离线期间的新提醒。
  static Future<void> load(String directory) async {
    await _saving;
    _seen.clear();
    final file = File('$directory${Platform.pathSeparator}$_fileName');
    _file = file;
    try {
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is! Map) return;
        for (final entry in decoded.entries) {
          final value = entry.value;
          if (value is num) _seen['${entry.key}'] = value.toInt();
        }
        // 旧文件没有首次启动时间，保留逐条记录，避免把真正的未读清掉。
        if (_seen.isNotEmpty) return;
      }
      _seen[_floorKey] = DateTime.now().millisecondsSinceEpoch;
      await _save(file);
    } catch (_) {
      // 已读标记只是体验优化，读失败不影响任何功能。
    }
  }

  static void mark(String sessionId, int finishedAtMs) {
    if (finishedAtMs <= seenAt(sessionId)) return;
    _seen[sessionId] = finishedAtMs;
    final file = _file;
    if (file != null) _save(file);
  }

  static Future<void> _save(File file) {
    _dirty = true;
    return _saving ??= _flush(file);
  }

  static Future<void> _flush(File file) async {
    try {
      await file.parent.create(recursive: true);
      final temp = File('${file.path}.$pid.tmp');
      while (_dirty) {
        _dirty = false;
        await temp.writeAsString(jsonEncode(_seen), flush: true);
        await temp.rename(file.path);
      }
    } catch (_) {
      // 保留上一次的完整文件，下一次标记时再尝试写入。
    } finally {
      _saving = null;
    }
  }
}
