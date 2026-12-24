import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import '../../../app_shell/startup_window.dart';
import '../../../app_shell/toast.dart';
import '../../../l10n/dwo_l10n.dart';

enum MiniMode { normal, compact, chat }

final miniWindowProvider = NotifierProvider<MiniWindowController, MiniMode>(
  MiniWindowController.new,
);

final miniWindowHostProvider = Provider<MiniWindowHost>(
  (_) => MiniWindowHost(),
);

/// 唯一允许改变原生窗口大小的入口。会话数据、字体和输入条不参与窗口尺寸计算。
class MiniWindowController extends Notifier<MiniMode> {
  Future<void> _pending = Future.value();
  late final MiniWindowHost _host;

  @override
  MiniMode build() {
    _host = ref.read(miniWindowHostProvider);
    ref.onDispose(() {
      unawaited(_pending.then((_) => _host.restore()));
    });
    return MiniMode.normal;
  }

  Future<void> show(MiniMode next) {
    // 原生窗口操作是异步的，连续点击或切换会话时必须先还原再继续。
    return _pending = _pending.then((_) async {
      if (!ref.mounted || next == state) return;
      try {
        if (next == MiniMode.normal) {
          await _host.restore();
          if (ref.mounted) state = next;
        } else {
          // 内容和原生窗口一起过渡，输入条始终贴住窗口下沿。
          state = next;
          await _host.resize(next);
        }
      } catch (error, trace) {
        debugPrint('Mini window: $error\n$trace');
        try {
          await _host.restore();
          if (ref.mounted) state = MiniMode.normal;
        } catch (restoreError) {
          debugPrint('Restore window: $restoreError');
        }
        if (ref.mounted) {
          ref.read(toastProvider.notifier).show(tr('窗口大小调整失败'), isError: true);
        }
      }
    });
  }
}

/// 复用主窗口和现有会话连接。还原时使用最大化前的普通窗口位置。
class MiniWindowHost {
  static const compactSize = Size(344, 208);
  static const chatSize = Size(344, 508);
  static const minChatSize = Size(300, 300);
  static const transitionDuration = Duration(milliseconds: 220);
  Size _expandedSize = chatSize;
  ({
    Rect bounds,
    bool maximized,
    bool fullscreen,
    bool pinned,
    bool resizable,
    bool maximizable,
  })?
  _saved;

  @protected
  Future<Rect> workArea() async {
    final origin = await calcWindowPosition(Size.zero, Alignment.topLeft);
    final end = await calcWindowPosition(Size.zero, Alignment.bottomRight);
    return Rect.fromPoints(origin, end);
  }

  Future<void> resize(MiniMode mode) async {
    final expanding = mode == MiniMode.chat;
    final area = await workArea();
    if (_saved == null) {
      final fullscreen = await windowManager.isFullScreen();
      final pinned = await windowManager.isAlwaysOnTop();
      final resizable = await windowManager.isResizable();
      final maximizable =
          Platform.isWindows && await windowManager.isMaximizable();
      if (fullscreen) await windowManager.setFullScreen(false);
      final maximized = await windowManager.isMaximized();
      if (maximized) await windowManager.unmaximize();
      _saved = (
        bounds: await windowManager.getBounds(),
        maximized: maximized,
        fullscreen: fullscreen,
        pinned: pinned,
        resizable: resizable,
        maximizable: maximizable,
      );
      await windowManager.setMinimumSize(Size.zero);
      await windowManager.setResizable(false);
      if (maximizable) await windowManager.setMaximizable(false);
      await windowManager.setAlwaysOnTop(true);
      final size = expanding ? _expandedSize : compactSize;
      await windowManager.setBounds(
        Offset(area.right - size.width - 16, area.top + 16) & size,
      );
    } else {
      final current = await windowManager.getBounds();
      if (!expanding) {
        // 只在收起时读取用户实际拉出的尺寸，流式消息不触碰窗口几何。
        _expandedSize = current.size;
        await windowManager.setMinimumSize(Size.zero);
        await windowManager.setResizable(false);
      }
      final target = expanding
          ? Size(
              math.min(area.width, _expandedSize.width),
              math.min(area.height, _expandedSize.height),
            )
          : compactSize;
      await _animateBounds(current, _fit(current, target, area));
    }
    if (expanding) {
      await windowManager.setMinimumSize(minChatSize);
      await windowManager.setResizable(true);
    }
  }

  // 固定靠近屏幕边缘的角。右上角的小窗向左、向下展开。
  Rect _fit(Rect current, Size size, Rect area) {
    double axis(
      double start,
      double end,
      double extent,
      double min,
      double max,
    ) {
      final origin = start - min <= max - end ? start : end - extent;
      return origin.clamp(min, math.max(min, max - extent)).toDouble();
    }

    return Offset(
          axis(current.left, current.right, size.width, area.left, area.right),
          axis(current.top, current.bottom, size.height, area.top, area.bottom),
        ) &
        size;
  }

  // Windows 的 setBounds 忽略 animate。每帧最多提交一次，等待上一帧
  // 的原生调用结束，慢帧直接跳到相应进度，避免堆积过期的窗口大小。
  Future<void> _animateBounds(Rect from, Rect to) async {
    final binding = WidgetsBinding.instance;
    if (from != to &&
        !binding.platformDispatcher.accessibilityFeatures.disableAnimations) {
      await binding.endOfFrame;
      final start = binding.currentSystemFrameTimeStamp;
      while (binding.framesEnabled) {
        await binding.endOfFrame;
        final elapsed = binding.currentSystemFrameTimeStamp - start;
        if (elapsed >= transitionDuration) break;
        final t = elapsed.inMicroseconds / transitionDuration.inMicroseconds;
        final frame = Rect.lerp(from, to, Curves.easeOutCubic.transform(t))!;
        await windowManager.setBounds(frame);
      }
    }
    await windowManager.setBounds(to);
  }

  Future<void> restore() async {
    final saved = _saved;
    if (saved == null) return;
    await windowManager.setAlwaysOnTop(saved.pinned);
    await windowManager.setResizable(saved.resizable);
    if (saved.maximizable) await windowManager.setMaximizable(true);
    await windowManager.setMinimumSize(minimumWindowSize());
    await windowManager.setBounds(saved.bounds);
    if (saved.maximized) await windowManager.maximize();
    if (saved.fullscreen) await windowManager.setFullScreen(true);
    _saved = null;
    _expandedSize = chatSize;
  }
}
