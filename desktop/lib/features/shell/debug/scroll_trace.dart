import 'dart:async';
import 'dart:io';

import 'package:flutter/scheduler.dart';

import '../widget/chat_body.dart';

/// 诊断开关：用 `DWO_SCROLL_TRACE=1` 启动应用时，把 [ChatSurface] 的手势/滚动
/// 时间线写进 `<临时目录>/dwo_scroll_trace.log`，用于复现「思维流式输出时
/// 滑动被顶住」类问题。不设置该环境变量时没有任何开销。
///
/// 写入策略：UI 线程只做内存缓冲，每 ~500ms 或积满 64KB 才批量落盘。
/// （每行 `flush: true` 的同步写会把采集本身变成 UI 线程上的卡顿源。）
void installScrollTrace() {
  if (Platform.environment['DWO_SCROLL_TRACE'] != '1') return;
  final path = '${Directory.systemTemp.path}/dwo_scroll_trace.log';
  try {
    File(path).writeAsStringSync('');
    final buffer = StringBuffer();
    Timer? flushTimer;

    void flush() {
      flushTimer?.cancel();
      flushTimer = null;
      if (buffer.isEmpty) return;
      final data = buffer.toString();
      buffer.clear();
      try {
        File(path).writeAsStringSync(data, mode: FileMode.append);
      } catch (_) {
        // 采集写入失败不影响应用本身。
      }
    }

    void emit(String line) {
      buffer
        ..write(line)
        ..write('\n');
      if (buffer.length >= 1 << 16) {
        flush();
      } else {
        flushTimer ??= Timer(const Duration(milliseconds: 500), flush);
      }
    }

    ChatSurface.debugTrace = (event, data) {
      final line = StringBuffer()
        ..write(DateTime.now().millisecondsSinceEpoch)
        ..write('  ')
        ..write(event);
      for (final entry in data.entries) {
        line
          ..write('  ')
          ..write(entry.key)
          ..write('=')
          ..write(entry.value);
      }
      emit(line.toString());
    };
    // 帧耗时也一起记：能看出"有思考"时是不是帧时间变长导致的手感变化。
    SchedulerBinding.instance.addTimingsCallback((timings) {
      for (final timing in timings) {
        emit(
          '${DateTime.now().millisecondsSinceEpoch}  frame'
          '  build=${timing.buildDuration.inMicroseconds}us'
          '  raster=${timing.rasterDuration.inMicroseconds}us'
          '  total=${timing.totalSpan.inMicroseconds}us',
        );
      }
    });
    // ignore: avoid_print
    print('[scroll-trace] 日志写入：$path');
  } catch (error) {
    // ignore: avoid_print
    print('[scroll-trace] 打不开日志文件：$error');
  }
}
