import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException;
import 'package:flutter/widgets.dart';

/// Publish the non-interactive parts of a title bar to the Windows runner.
/// The OS handles dragging, snapping and double-clicking via WM_NCHITTEST.
class DwoWindowDragRegions {
  static const _channel = MethodChannel('dwo/window_drag');
  List<double>? _last;
  bool _scheduled = false, _disposed = false;

  void report(BuildContext context, List<GlobalKey> keys) {
    if (_scheduled || _disposed) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (_disposed || !context.mounted) return;
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final rects = <double>[];
      for (final key in keys) {
        final box = key.currentContext?.findRenderObject();
        if (box is! RenderBox || !box.attached || !box.hasSize) continue;
        final rect = box.localToGlobal(Offset.zero) & box.size;
        if (rect.isEmpty || !rect.isFinite) continue;
        rects.addAll([
          rect.left * dpr,
          rect.top * dpr,
          rect.right * dpr,
          rect.bottom * dpr,
        ]);
      }
      if (listEquals(rects, _last)) return;
      _last = rects;
      unawaited(_send(rects));
    });
  }

  void dispose() {
    _disposed = true;
    if (_last?.isNotEmpty == true) unawaited(_send(const []));
  }

  Future<void> _send(List<double> rects) async {
    try {
      await _channel.invokeMethod<void>('setDragRects', rects);
    } on MissingPluginException {
      // Only the Windows runner registers this method.
    }
  }
}
