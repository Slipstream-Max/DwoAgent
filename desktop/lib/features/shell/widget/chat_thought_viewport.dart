import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../../app_shell/client_platform.dart' show isMobileClient;
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/components/dwo_scroll_fade.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import 'chat_markdown.dart';

/// A bounded, Markdown-rendered thought preview. Layout supplies the scroll
/// target, so wrapped lines, font scaling and the visible viewport always
/// share the same geometry. Follow new content immediately after layout,
/// without a buffer or animation.
class ChatThoughtViewport extends StatefulWidget {
  const ChatThoughtViewport({
    super.key,
    required this.text,
    required this.running,
    this.pageCount,
    this.pageBuilder,
    this.directory,
    this.textColor,
    this.previewStyle,
  });

  final String text;
  final bool running;
  final Color? textColor;

  /// A trajectory preview fills its panel and supplies its own frame.
  final TextStyle? previewStyle;

  /// Base directory for local images and file links in the thought text.
  final String? directory;

  /// Optional persistent pages let live thought streams keep completed text
  /// chunks shared and build only the rows near the scroll viewport.
  final int Function()? pageCount;
  final String Function(int index)? pageBuilder;

  @override
  State<ChatThoughtViewport> createState() => _ChatThoughtViewportState();
}

class _ChatThoughtViewportState extends State<ChatThoughtViewport> {
  static const _pageBatch = 24;

  /// 全部内容只有几页时，把每一页都排出来是廉价的，视窗就能**按文字实际
  /// 高度**收起来；再长的流仍旧只建滚动窗口附近的那几页，高度封在
  /// [DwoMetrics.shellChatThinkHeight]。
  static const _shrinkWrapPages = 8;

  final _scroll = ScrollController();
  late int _firstPage;
  bool _loadingOlder = false;
  bool _following = true;
  bool _positioning = false;
  bool _measureQueued = false;
  bool _initialLayout = true;
  bool _finalUpdate = false;
  final _pointers = <int>{};

  bool get _paged => widget.pageCount != null && widget.pageBuilder != null;

  @override
  void initState() {
    super.initState();
    final pages = widget.pageCount?.call() ?? 0;
    _firstPage = widget.running ? (pages - _pageBatch).clamp(0, pages) : 0;
    _queueMeasure();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _queueMeasure();
  }

  @override
  void didUpdateWidget(covariant ChatThoughtViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.running && !widget.running) _finalUpdate = true;
    if (_firstPage > 0 && _firstPage >= (widget.pageCount?.call() ?? 0)) {
      _firstPage = 0;
    }
    _queueMeasure();
  }

  void _pause() {
    _following = false;
  }

  void _jump(double offset) {
    if (_scroll.position.pixels == offset) return;
    _positioning = true;
    try {
      _scroll.jumpTo(offset);
    } finally {
      _positioning = false;
    }
  }

  void _queueMeasure() {
    if (_measureQueued) return;
    _measureQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureQueued = false;
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      if (!position.hasContentDimensions) return;
      if (_initialLayout) {
        _initialLayout = false;
        // Reopening a running thought starts at its current tail. Reopening
        // finished work starts at the beginning for reading the full text.
        if (widget.running && _following) _jump(position.maxScrollExtent);
        return;
      }
      final follow = widget.running || _finalUpdate;
      _finalUpdate = false;
      if (!follow || !_following || _pointers.isNotEmpty) return;
      _jump(position.maxScrollExtent);
    });
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 || _positioning) return false;
    if (_paged &&
        _firstPage > 0 &&
        !_loadingOlder &&
        notification.metrics.extentBefore < 120) {
      _loadOlder();
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _pause();
    }
    if (notification is ScrollEndNotification &&
        _pointers.isEmpty &&
        !_following &&
        _scroll.position.extentAfter <= 2) {
      _following = true;
      _queueMeasure();
    }
    return false;
  }

  void _loadOlder() {
    if (!_scroll.hasClients) return;
    _loadingOlder = true;
    final oldOffset = _scroll.offset;
    final firstVisible = _firstPage;
    final anchor = _pageKeys[firstVisible]?.currentContext;
    final viewport = context.findRenderObject() as RenderBox?;
    final oldY = anchor == null || viewport == null
        ? null
        : (anchor.findRenderObject() as RenderBox?)
              ?.localToGlobal(Offset.zero, ancestor: viewport)
              .dy;
    setState(() => _firstPage = (_firstPage - _pageBatch).clamp(0, _firstPage));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadingOlder = false;
      if (!mounted || !_scroll.hasClients) return;
      final anchor = _pageKeys[firstVisible]?.currentContext;
      if (anchor == null || oldY == null) return;
      final box = anchor.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      final viewport = context.findRenderObject() as RenderBox?;
      if (viewport == null) return;
      final displacement = box
          .localToGlobal(Offset.zero, ancestor: viewport)
          .dy;
      _jump(oldOffset + displacement - oldY);
    });
  }

  final _pageKeys = <int, GlobalKey>{};

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.dwo;
    final paged = _paged;
    final pages = widget.pageCount?.call() ?? 0;
    final bodyStyle =
        widget.previewStyle ??
        DwoText.shellChatThink.copyWith(
          color: widget.textColor ?? colors.textPrimary,
        );
    // 短思考不该占满整个视窗：没这么多行时就只留文字那么高（长到超过
    // 上限后 ConstrainedBox 再把它封住）。
    final shrinkWrap = paged && pages <= _shrinkWrapPages;
    final Widget textViewport = paged
        ? SelectionArea(
            contextMenuBuilder: dwoSelectableContextMenu,
            child: ListView.builder(
              controller: _scroll,
              primary: false,
              shrinkWrap: shrinkWrap,
              padding: const EdgeInsets.only(right: 14),
              scrollCacheExtent: const ScrollCacheExtent.pixels(240),
              itemCount: pages - _firstPage,
              addAutomaticKeepAlives: false,
              findChildIndexCallback: (key) {
                if (key is! ValueKey<int>) return null;
                final index = key.value - _firstPage;
                return index >= 0 && index < pages - _firstPage ? index : null;
              },
              itemBuilder: (context, index) {
                final page = index + _firstPage;
                return KeyedSubtree(
                  key: ValueKey(page),
                  child: KeyedSubtree(
                    key: _pageKeys.putIfAbsent(page, GlobalKey.new),
                    child: ChatMarkdown(
                      data: widget.pageBuilder!(page),
                      directory: widget.directory,
                      bodyStyle: bodyStyle,
                      selectable: false,
                      softLineBreak: true,
                    ),
                  ),
                );
              },
            ),
          )
        : dwoScrollView(
            controller: _scroll,
            primary: false,
            padding: const EdgeInsets.only(right: 14),
            child: SelectionArea(
              contextMenuBuilder: dwoSelectableContextMenu,
              child: ChatMarkdown(
                data: widget.text,
                streaming: widget.running,
                directory: widget.directory,
                bodyStyle: bodyStyle,
                selectable: false,
                softLineBreak: true,
              ),
            ),
          );
    return RepaintBoundary(
      child: ConstrainedBox(
        key: const ValueKey('chat-think-box'),
        constraints: widget.previewStyle != null
            ? const BoxConstraints.expand()
            : const BoxConstraints(maxHeight: DwoMetrics.shellChatThinkHeight),
        child: Listener(
          onPointerDown: (event) {
            _pointers.add(event.pointer);
            _pause();
          },
          onPointerUp: (event) {
            _pointers.remove(event.pointer);
            if (_pointers.isEmpty &&
                _scroll.hasClients &&
                _scroll.position.extentAfter <= 2) {
              _following = true;
              _queueMeasure();
            }
          },
          onPointerCancel: (event) => _pointers.remove(event.pointer),
          onPointerSignal: (event) {
            if (event is PointerScrollEvent) _pause();
          },
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: widget.previewStyle != null
                  ? null
                  : Border(
                      left: BorderSide(
                        width: DwoMetrics.shellChatThinkBar,
                        color: colors.chatThinkBar,
                      ),
                    ),
            ),
            child: Padding(
              padding: widget.previewStyle != null
                  ? EdgeInsets.zero
                  : const EdgeInsets.only(
                      left:
                          DwoMetrics.shellChatThinkBar +
                          DwoMetrics.shellChatThinkGap,
                    ),
              child: NotificationListener<ScrollMetricsNotification>(
                onNotification: (_) {
                  _queueMeasure();
                  return false;
                },
                child: NotificationListener<ScrollNotification>(
                  onNotification: _onScroll,
                  child: RawScrollbar(
                    controller: _scroll,
                    thumbVisibility: !isMobileClient,
                    interactive: true,
                    thickness: DwoMetrics.shellChatScrollbar,
                    radius: const Radius.circular(3),
                    thumbColor: colors.textDisabled,
                    child: DwoScrollFade(
                      fadeColor: colors.surface,
                      edgeFade: DwoMetrics.shellChatCodeEdgeFade,
                      child: textViewport,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
