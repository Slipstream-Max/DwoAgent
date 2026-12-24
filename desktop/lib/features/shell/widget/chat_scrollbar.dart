import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';

/// A pixel-based transcript scrollbar. The list retains measured row extents;
/// short and long answers therefore share one scale, including at turn edges.
class ChatScrollbar extends StatefulWidget {
  const ChatScrollbar({
    super.key,
    required this.controller,
    required this.child,
    required this.onSeekStart,
    required this.onSeekEnd,
  });

  final ScrollController controller;
  final Widget child;
  final VoidCallback onSeekStart;
  final VoidCallback onSeekEnd;

  @override
  State<ChatScrollbar> createState() => _ChatScrollbarState();
}

class _ChatScrollbarState extends State<ChatScrollbar> {
  final _position = ValueNotifier((fraction: 0.0, visible: 1.0));
  bool _queued = false;
  double? _drag;
  double _dragRange = 0;
  double _dragVisible = 1;
  double _grabOffset = 0;
  bool _dragging = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_measureAfterLayout);
    _measureAfterLayout();
  }

  @override
  void didUpdateWidget(covariant ChatScrollbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_measureAfterLayout);
      widget.controller.addListener(_measureAfterLayout);
    }
    _measureAfterLayout();
  }

  void _measureAfterLayout() {
    if (_queued) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!mounted || !widget.controller.hasClients) return;
      final metrics = widget.controller.position;
      if (!metrics.hasContentDimensions) return;
      final range = metrics.maxScrollExtent - metrics.minScrollExtent;
      _position.value = (
        fraction:
            _drag ??
            (range <= 0
                ? 0
                : ((metrics.pixels - metrics.minScrollExtent) / range).clamp(
                    0.0,
                    1.0,
                  )),
        visible: _drag != null
            ? _dragVisible
            : metrics.viewportDimension /
                  math.max(1, range + metrics.viewportDimension),
      );
    });
  }

  void _begin() {
    if (_drag != null || !widget.controller.hasClients) return;
    final metrics = widget.controller.position;
    _drag = _position.value.fraction;
    // Keep the pointer-to-pixel scale and thumb size fixed for this gesture.
    // Newly measured offscreen rows cannot accelerate a drag under the pointer.
    _dragRange = metrics.maxScrollExtent - metrics.minScrollExtent;
    _dragVisible = _position.value.visible;
    widget.onSeekStart();
  }

  void _seek(double fraction) {
    if (_drag == null || !widget.controller.hasClients) return;
    final next = fraction.clamp(0.0, 1.0);
    final delta = (next - _drag!) * _dragRange;
    _drag = next;
    final metrics = widget.controller.position;
    final target = next <= 0
        ? metrics.minScrollExtent
        : next >= 1
        ? metrics.maxScrollExtent
        : metrics.pixels + delta;
    // Direct pixel movement: no queued scrollToIndex animations or per-turn
    // interpolation. Delta-based movement also absorbs layout corrections.
    widget.controller.jumpTo(
      target.clamp(metrics.minScrollExtent, metrics.maxScrollExtent),
    );
    _position.value = (fraction: next, visible: _dragVisible);
  }

  void _end() {
    _dragging = false;
    if (_drag == null) return;
    _drag = null;
    widget.onSeekEnd();
    _measureAfterLayout();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_measureAfterLayout);
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        if (notification.depth == 0) _measureAfterLayout();
        return false;
      },
      child: Stack(
        children: [
          Positioned.fill(child: widget.child),
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: 14,
            // Isolate layout and painting for the narrow track. Rebuilding
            // its gesture targets must not repaint the surrounding shell.
            child: RepaintBoundary(child: LayoutBuilder(builder: _buildTrack)),
          ),
        ],
      ),
    );
  }

  Widget _buildTrack(BuildContext context, BoxConstraints constraints) {
    final height = constraints.maxHeight;
    return ValueListenableBuilder(
      valueListenable: _position,
      builder: (context, value, _) {
        if (value.visible >= 1) return const SizedBox.shrink();
        final thumb = (height * value.visible)
            .clamp(math.min(36.0, height), height)
            .toDouble();
        final travel = math.max(1.0, height - thumb);
        return Listener(
          onPointerSignal: (event) {
            if (event is PointerScrollEvent) {
              GestureBinding.instance.pointerSignalResolver.register(event, (
                _,
              ) {
                widget.controller.position.pointerScroll(event.scrollDelta.dy);
              });
            }
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onVerticalDragStart: (event) {
              _dragging = true;
              _grabOffset = event.localPosition.dy - value.fraction * travel;
              _begin();
            },
            onVerticalDragUpdate: (event) =>
                _seek((event.localPosition.dy - _grabOffset) / travel),
            onVerticalDragEnd: (_) => _end(),
            onVerticalDragCancel: _end,
            onTapDown: (event) {
              if (event.localPosition.dy >= value.fraction * travel &&
                  event.localPosition.dy <= value.fraction * travel + thumb) {
                return;
              }
              _begin();
              _seek((event.localPosition.dy - thumb / 2) / travel);
            },
            onTapUp: (_) => _end(),
            onTapCancel: () {
              if (!_dragging) _end();
            },
            child: Stack(
              children: [
                Positioned(
                  top: value.fraction * travel,
                  right: 0,
                  width: DwoMetrics.shellChatScrollbar,
                  height: thumb,
                  child: DecoratedBox(
                    key: const ValueKey('chat-scroll-thumb'),
                    decoration: BoxDecoration(
                      color: context.dwo.textDisabled,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
