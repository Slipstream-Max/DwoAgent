import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/widgets.dart';
import 'package:forui_lucide/forui_lucide.dart';
import 'package:window_manager/window_manager.dart';

import '../dwo_theme.dart';
import '../tokens/dwo_metrics.dart';

/// 无边框窗口的最小化 / 最大化 / 关闭。
///
/// 设计稿里这三个按钮长在主应用壳层的 Titlebar 上（`Settings Light` 的
/// `Window Controls`）。玻璃窗口（登录页 / 连接设置页）没有 Titlebar，
/// 但窗口是无边框的，不给按钮就没法关——所以先把同一套规格放到右上角。
class DwoWindowControls extends StatefulWidget {
  const DwoWindowControls({super.key});

  @override
  State<DwoWindowControls> createState() => _DwoWindowControlsState();
}

class _DwoWindowControlsState extends State<DwoWindowControls>
    with WindowListener {
  bool _maximized = false;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    _syncMaximized();
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  void onWindowMaximize() => _setMaximized(true);

  @override
  void onWindowUnmaximize() => _setMaximized(false);

  void _setMaximized(bool value) {
    if (mounted) setState(() => _maximized = value);
  }

  Future<void> _syncMaximized() async {
    try {
      _setMaximized(await windowManager.isMaximized());
    } catch (_) {
      // 测试环境或窗口未就绪时没有平台实现，保持默认值。
    }
  }

  Future<void> _toggleMaximize() async {
    try {
      if (await windowManager.isMaximized()) {
        await windowManager.unmaximize();
      } else {
        await windowManager.maximize();
      }
    } catch (_) {
      // 同上。
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      // 同上。
    }
  }

  @override
  Widget build(BuildContext context) {
    // macOS 使用窗口左上原生红绿灯，不在右上重复绘制 Windows 风格三键。
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      return const SizedBox.shrink();
    }
    return SizedBox(
      height: DwoMetrics.windowControlHeight,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _WindowControlButton(
            icon: FLucideIcons.minus,
            onPressed: () => _run(windowManager.minimize),
          ),
          _WindowControlButton(
            // 最大化 / 还原。
            icon: _maximized ? FLucideIcons.copy : FLucideIcons.square,
            onPressed: _toggleMaximize,
          ),
          _WindowControlButton(
            icon: FLucideIcons.x,
            danger: true,
            onPressed: () => _run(windowManager.close),
          ),
        ],
      ),
    );
  }
}

class _WindowControlButton extends StatefulWidget {
  const _WindowControlButton({
    required this.icon,
    required this.onPressed,
    this.danger = false,
  });

  final IconData icon;
  final VoidCallback onPressed;

  /// 关闭按钮 hover 用危险色实底（Windows 习惯）。设计稿没规定，
  /// 这里取本项目的 danger token，和“删除”保持同一套语义色。
  final bool danger;

  @override
  State<_WindowControlButton> createState() => _WindowControlButtonState();
}

class _WindowControlButtonState extends State<_WindowControlButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final background = _hovered
        ? (widget.danger ? dwo.dangerAction : dwo.hover)
        : const Color(0x00000000);
    final foreground = widget.danger && _hovered
        ? dwo.onAccent
        : dwo.textPrimary;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 90),
          width: DwoMetrics.windowControlWidth,
          height: DwoMetrics.windowControlHeight,
          color: background,
          child: Center(
            child: Icon(
              widget.icon,
              size: DwoMetrics.windowControlIcon,
              color: foreground,
            ),
          ),
        ),
      ),
    );
  }
}
