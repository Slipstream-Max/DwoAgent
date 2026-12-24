import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:window_manager/window_manager.dart';

import '../design/tokens/dwo_metrics.dart';

/// Linux draws a Windows 11-sized outline and client-side resize handles.
/// GTK supplies alpha and native input shaping; the content remains opaque.
class DwoLinuxWindowFrame extends StatefulWidget {
  const DwoLinuxWindowFrame({super.key, required this.child});

  final Widget child;

  @override
  State<DwoLinuxWindowFrame> createState() => _DwoLinuxWindowFrameState();
}

class _DwoLinuxWindowFrameState extends State<DwoLinuxWindowFrame>
    with WindowListener {
  bool _maximized = false;
  bool _fullscreen = false;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    unawaited(_syncState());
  }

  Future<void> _syncState() async {
    final revision = _revision;
    try {
      final maximized = await windowManager.isMaximized();
      final fullscreen = await windowManager.isFullScreen();
      if (!mounted || revision != _revision) return;
      setState(() {
        _maximized = maximized;
        _fullscreen = fullscreen;
      });
    } catch (_) {
      // A window manager may not expose all state queries; events still work.
    }
  }

  void _update({bool? maximized, bool? fullscreen}) {
    if (!mounted) return;
    _revision++;
    setState(() {
      _maximized = maximized ?? _maximized;
      _fullscreen = fullscreen ?? _fullscreen;
    });
  }

  @override
  void onWindowMaximize() => _update(maximized: true);
  @override
  void onWindowUnmaximize() => _update(maximized: false);
  @override
  void onWindowEnterFullScreen() => _update(fullscreen: true);
  @override
  void onWindowLeaveFullScreen() => _update(fullscreen: false);

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Directionality(
    // This frame sits above MaterialApp. Resize edges use physical left/right;
    // the app supplies its own localized text direction inside the frame.
    textDirection: TextDirection.ltr,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(
        _maximized || _fullscreen ? 0 : DwoMetrics.linuxWindowCornerRadius,
      ),
      child: DragToResizeArea(
        resizeEdgeSize: 6,
        enableResizeEdges: _maximized || _fullscreen ? const [] : null,
        child: widget.child,
      ),
    ),
  );
}
