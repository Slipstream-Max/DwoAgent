import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../model/chat_models.dart';
import 'chat_scroll_anchor.dart';

/// 对话**左边**那条信息条：一条消息一根短横。
///
/// - 当前看到的那根是黑的、粗一点（跟着滚动跑）；
/// - 悬浮出一张预览卡（那条的标题 + 摘要）；
/// - 点一下就滚到那条；
/// - 消息多了会**封顶**（[DwoMetrics.shellChatRailMaxHeight]）：窗口只露
///   一段、跟着当前那条走；甩到窗口外的格子既不参与 hover 也不参与点击，
///   上下空处没有点击手势，窄窗下也不会把它们“探”出来。
class ShellChatRail extends StatefulWidget {
  const ShellChatRail({
    super.key,
    required this.conversation,
    this.turnIndex = const [],
    required this.controller,
    required this.pointer,
    required this.onSelect,
    this.activeIndex,
    this.overlayMode = false,
  });

  final List<ShellChatTurn> conversation;
  final List<ShellChatTurnIndexItem> turnIndex;
  final ScrollController controller;
  final ValueChanged<int> onSelect;

  /// Fixed-height views can locate the active turn without chat anchors.
  final int Function()? activeIndex;

  /// 鼠标在对话区里的位置（null = 不在对话区里）。
  final ValueListenable<Offset?> pointer;

  /// 窄窗模式：默认收起，指针凑到**条子这一截**附近再从左侧滑出来 ——
  /// 不然会压字；出了这一截的上下空处它一直收起。
  final bool overlayMode;

  List<ShellChatTurnIndexItem> get _items => turnIndex.isNotEmpty
      ? turnIndex
      : [
          for (final (index, turn) in conversation.indexed)
            ShellChatTurnIndexItem(
              id: turn.id ?? '$index',
              startedAtMs: 0,
              userPreview: turn.question,
            ),
        ];

  @override
  State<ShellChatRail> createState() => _ShellChatRailState();
}

class _ShellChatRailState extends State<ShellChatRail> {
  OverlayEntry? _preview;
  int? _previewIndex;

  late List<ShellChatTurnIndexItem> _items = widget._items;
  Offset _origin = Offset.zero;
  int _currentActive = 0;
  // Only the active tick and those within the pointer's wave need new
  // widgets when the marker moves. Bound reuse even on very long threads.
  final _idleTicks = <int, Widget>{};
  int? _lastConversationIndex;
  int _lastRailIndex = 0;
  bool _activeQueued = false;
  bool _measureQueued = false;
  bool _scrollable = false;

  /// 封顶之后条子**自己**那层滚动 —— 跟对话的滚动是两码事。
  final _railScroll = ScrollController();

  /// 条子可见窗口在 rail 里的范围。窗口外缓存的格子不参与悬停。
  final _viewportKey = GlobalKey();
  double? _windowTop;
  double? _windowBottom;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onScroll);
    widget.pointer.addListener(_onPointer);
    _railScroll.addListener(_onRailScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _idleTicks.clear();
  }

  @override
  void didUpdateWidget(covariant ShellChatRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.conversation != widget.conversation ||
        oldWidget.turnIndex != widget.turnIndex) {
      final previousCount = _items.length;
      _items = widget._items;
      _lastConversationIndex = null;
      if (_items.length < previousCount) {
        _idleTicks.removeWhere((i, _) => i >= _items.length);
      }
      final preview = _previewIndex;
      if (preview != null && preview >= _items.length) _removePreview();
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onScroll);
      widget.controller.addListener(_onScroll);
    }
    if (oldWidget.pointer != widget.pointer) {
      oldWidget.pointer.removeListener(_onPointer);
      widget.pointer.addListener(_onPointer);
    }
  }

  @override
  void dispose() {
    widget.pointer.removeListener(_onPointer);
    widget.controller.removeListener(_onScroll);
    _railScroll.removeListener(_onRailScroll);
    _railScroll.dispose();
    _removePreview();
    super.dispose();
  }

  /// 鼠标一动：算好“现在指着哪一格”，那一根最强、按距离依次变短。
  void _onPointer() {
    final pointer = widget.pointer.value; // 全局坐标
    final count = _items.length;
    if (pointer == null || count == 0) {
      _setPreview(null);
      return;
    }

    // 指针离开可见窗口时，不能命中上下两端缓存的刻度。
    final windowTop = _windowTop;
    final windowBottom = _windowBottom;
    final localDy = pointer.dy - _origin.dy;
    if (windowTop != null &&
        windowBottom != null &&
        (localDy < windowTop || localDy >= windowBottom)) {
      _setPreview(null);
      return;
    }

    // Rows have an exact fixed pitch. Measure the viewport once, then hit-test
    // arithmetically instead of walking every tick's render tree on mouse move.
    final onRail =
        pointer.dx <=
        _origin.dx +
            DwoMetrics.shellChatRailStretch +
            DwoMetrics.shellChatRailPreviewGap +
            12;
    if (windowTop != null && onRail) {
      final offset = _scrollable && _railScroll.hasClients
          ? _railScroll.offset
          : 0.0;
      final padding = _scrollable ? _pitch / 2 : 0.0;
      final index = ((localDy - windowTop + offset - padding) / _pitch).floor();
      if (index >= 0 && index < count) {
        _setPreview(index, centerY: _origin.dy + _center(index));
        return;
      }
    }
    _setPreview(null);
  }

  void _setPreview(int? index, {double centerY = 0}) {
    if (_previewIndex == index && (_preview != null || index == null)) return;
    _previewIndex = index;
    _preview?.remove();
    _preview = null;
    if (index == null) return;
    final entry = OverlayEntry(
      builder: (context) => Positioned(
        // 从**最长那一档**（接应伸到头）再让开一个 gap 起，不然贴脸。
        left:
            _origin.dx +
            DwoMetrics.shellChatRailStretch +
            DwoMetrics.shellChatRailPreviewGap,
        top: centerY,
        // 卡片**正对那一格**（竖向居中），且绝不抢鼠标 ——
        // 不然它一盖上来 hover 就断了，来回抽。
        child: IgnorePointer(
          child: FractionalTranslation(
            translation: const Offset(0, -0.5),
            child: KeyedSubtree(
              key: const ValueKey('chat-rail-preview'),
              child: _PreviewCard(
                item: _items[index],
                turn: widget.turnIndex.isEmpty
                    ? widget.conversation[index]
                    : widget.conversation
                          .where((turn) => turn.id == _items[index].id)
                          .firstOrNull,
              ),
            ),
          ),
        ),
      ),
    );
    _preview = entry;
    Overlay.of(context).insert(entry);
  }

  void _queueMeasure() {
    if (_measureQueued) return;
    _measureQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _measureQueued = false;
      _measure();
    });
  }

  double _center(int index) {
    final offset = _scrollable && _railScroll.hasClients
        ? _railScroll.offset
        : 0.0;
    return (_windowTop ?? 0) +
        _pitch * (index + (_scrollable ? 1 : .5)) -
        offset;
  }

  /// Only the viewport needs measuring; tick positions share its fixed pitch.
  void _measure() {
    if (!mounted) return;
    final rail = context.findRenderObject() as RenderBox?;
    if (rail == null || !rail.hasSize) return;
    _origin = rail.localToGlobal(Offset.zero);
    final window =
        _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (window != null && window.attached && window.hasSize) {
      final local = rail.globalToLocal(window.localToGlobal(Offset.zero));
      _windowTop = local.dy;
      _windowBottom = local.dy + window.size.height;
    }
    _updateActive();
  }

  void _removePreview() {
    _previewIndex = null;
    _preview?.remove();
    _preview = null;
  }

  /// 一格占多高（含上下留白）。位置估算和卡片锚点都用它 —— 必须和布局
  /// 严格一致，不然就会出现“动画偏了一截”。
  double get _pitch =>
      DwoMetrics.shellChatRailItemPadding.vertical +
      DwoMetrics.shellChatRailRowHeight;

  void _onScroll() {
    if (!mounted || _activeQueued) return;
    _activeQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _activeQueued = false;
      if (mounted) _updateActive();
    });
  }

  /// Scrolling the rail moves its render objects directly. Rebuilding all
  /// ticks on every animation frame adds work to the main transcript's scroll.
  void _onRailScroll() {
    if (!mounted) return;
    // Only the hover wave depends on the rail's changing pixel offset.
    if (_nearRail(widget.pointer.value)) setState(() {});
    _queueMeasure();
  }

  void _updateActive() {
    // Sliver padding may be invalidated during build. Read anchor geometry
    // only after layout has resolved the new command/thought heights.
    final next = _findActive();
    if (next != _currentActive) {
      setState(() => _currentActive = next);
      _followActive();
    }
  }

  /// 条子封顶之后：让“当前那条”始终留在窗口里 —— 读哪，窗口跟到哪。
  void _followActive() {
    if (!_railScroll.hasClients) return;
    final position = _railScroll.position;
    if (!position.hasContentDimensions || position.maxScrollExtent <= 0) {
      return;
    }
    // 内容上下各留半格“空气”（见 build 里的 Padding），所以第 i 根的中心
    // 在内容坐标系里是 `pitch * (i + 1)`；尽量把它摆到窗口中间，贴边就夹住。
    final center = _pitch * (_active + 1);
    final target = (center - position.viewportDimension / 2)
        .clamp(0.0, position.maxScrollExtent)
        .toDouble();
    if ((target - position.pixels).abs() < 0.5) return;
    _railScroll.animateTo(
      target,
      duration: DwoMetrics.shellChatRailFollow,
      curve: Curves.easeOutCubic,
    );
  }

  int get _active => _currentActive;

  int _railIndexForConversation(int conversationIndex) {
    if (widget.turnIndex.isEmpty) return conversationIndex;
    if (_lastConversationIndex == conversationIndex) return _lastRailIndex;
    _lastConversationIndex = conversationIndex;
    final last = math.min(conversationIndex, widget.conversation.length - 1);
    for (var i = last; i >= 0; i--) {
      final turn = widget.conversation[i];
      final index = _items.indexWhere((item) => turn.ownsTurnId(item.id));
      if (index >= 0) return _lastRailIndex = index;
    }
    return _lastRailIndex = 0;
  }

  /// 高亮视口内最新出现的问题。上一轮的长回复仍占据上方时，新一轮
  /// 不必先顶到视口上沿才接管高亮；缓存中尚未进入视口的轮次不算。
  int _findActive() {
    final count = _items.length;
    if (count <= 1) return 0;
    // 还没接上滚动视图、或者是首帧还没布局 —— 这时候 position 不能问。
    if (!widget.controller.hasClients ||
        !widget.controller.position.hasContentDimensions) {
      return 0;
    }
    final controller = widget.controller;
    if (widget.activeIndex case final resolve?) {
      return resolve().clamp(0, count - 1);
    }
    if (controller is ChatScrollController) {
      if (controller.visibleRange case (_, final last)) {
        return _railIndexForConversation(last);
      }
      final top = controller.offset;
      final bottom = top + controller.position.viewportDimension;
      int? active;
      double closest = double.negativeInfinity;
      for (final entry in controller.tagMap.entries) {
        final render = entry.value.context.findRenderObject();
        if (render is! RenderBox || !render.attached || !render.hasSize) {
          continue;
        }
        final viewport = RenderAbstractViewport.maybeOf(render);
        if (viewport == null) continue;
        final start = viewport.getOffsetToReveal(render, 0).offset;
        final end = start + render.size.height;
        if (start < bottom && end > top && start > closest) {
          closest = start;
          active = entry.key;
        }
      }
      final conversationIndex =
          active ?? (controller.tagMap.keys.toList()..sort()).firstOrNull ?? 0;
      return _railIndexForConversation(conversationIndex);
    }
    return 0;
  }

  void _jumpTo(int index) => widget.onSelect(index);

  /// 指针是不是落在条子“这一截”的纵向范围附近（上下各留一点凑近的余量）。
  /// 封顶之后窗口就是一截；上下空处不该有任何反应。
  bool _inRailSpan(Offset? pointer) {
    if (pointer == null) return false;
    final top = _windowTop;
    final bottom = _windowBottom;
    if (top == null || bottom == null) return true; // 还没量出来：先不拦
    final localDy = pointer.dy - _origin.dy;
    return localDy >= top - DwoMetrics.shellChatRailNearbyGap &&
        localDy <= bottom + DwoMetrics.shellChatRailNearbyGap;
  }

  /// 凑近工作区左缘 **且** 贴着那一截 —— 滑出、点击手势都看它。
  bool _nearRail(Offset? pointer) {
    if (pointer == null || !_inRailSpan(pointer)) return false;
    return pointer.dx <=
        _origin.dx +
            DwoMetrics.shellChatRailWidth +
            DwoMetrics.shellChatRailNearbyGap;
  }

  @override
  Widget build(BuildContext context) {
    final count = _items.length;
    if (count == 0) {
      return const SizedBox(width: DwoMetrics.shellChatRailWidth);
    }

    return SizedBox(
      width: DwoMetrics.shellChatRailWidth,
      child: ValueListenableBuilder<Offset?>(
        valueListenable: widget.pointer,
        builder: (context, pointer, _) {
          // 窄窗：默认收起，指针凑近工作区左缘再滑出来。
          final revealed = !widget.overlayMode || _nearRail(pointer);
          return IgnorePointer(
            ignoring: !revealed,
            child: MouseRegion(
              // 只在贴着那一截时才是点击手势；上下空处恢复普通指针。
              cursor: _nearRail(pointer)
                  ? SystemMouseCursors.click
                  : MouseCursor.defer,
              // 别把鼠标事件挡掉 —— 对话区那边还要靠 hover 算“接应”，
              // 挡了就会：伸长 → 鼠标被挡出去 → 缩回 → 又伸长，来回抽搐。
              opaque: false,
              child: AnimatedSlide(
                duration: DwoMetrics.shellChatRailReveal,
                curve: Curves.easeOutCubic,
                offset: revealed ? Offset.zero : const Offset(-1.8, 0),
                child: AnimatedOpacity(
                  duration: DwoMetrics.shellChatRailReveal,
                  opacity: revealed ? 1 : 0,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      // 一格固定 16 高；太长就封顶，条子内部自己滚 —— 不然
                      // 一列消息全铺满上下，从最下面到最上面哪都能点。
                      final pitch = _pitch;
                      final content = pitch * count;
                      final cap = math.min(
                        DwoMetrics.shellChatRailMaxHeight,
                        constraints.maxHeight,
                      );
                      final viewport = math.min(content, cap);
                      final scrollable = content > cap;
                      _scrollable = scrollable;
                      // 整列居中：先算出每根的中心在哪个 y，好量鼠标离谁近。
                      final top = (constraints.maxHeight - viewport) / 2;
                      final active = _active;
                      // 指针不在那一截附近（上下空处）：不接应、不波动。
                      final local = pointer == null || !_inRailSpan(pointer)
                          ? null
                          : pointer - _origin;
                      final offset = scrollable && _railScroll.hasClients
                          ? _railScroll.offset
                          : 0.0;
                      _queueMeasure();
                      Widget tick(int i) => _tick(
                        i,
                        active,
                        local,
                        scrollable
                            ? top + pitch * (i + 1) - offset
                            : top + pitch * (i + 0.5),
                      );
                      return Align(
                        // 竖向居中 + 贴左：伸长往右长，左缘不动。
                        alignment: Alignment.centerLeft,
                        child: SizedBox(
                          key: _viewportKey,
                          width: DwoMetrics.shellChatRailWidth,
                          height: viewport,
                          child: _buildTicks(context, count, viewport, tick),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildTicks(
    BuildContext context,
    int count,
    double viewport,
    Widget Function(int) tick,
  ) {
    Widget column() => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: List.generate(count, tick),
    );
    if (!_scrollable) return column();
    final pitch = _pitch;
    final padding = EdgeInsets.symmetric(vertical: pitch / 2);
    // 超过两屏时只挂载视口附近的刻度，避免跟随动画每帧移动数百个点击区。
    // 两种布局都在上下各留半格，保持悬停、点击和跟随的坐标一致。
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: count * pitch > 2 * viewport
          ? ListView.builder(
              controller: _railScroll,
              padding: padding,
              itemExtent: pitch,
              itemCount: count,
              addAutomaticKeepAlives: false,
              addRepaintBoundaries: false,
              scrollCacheExtent: ScrollCacheExtent.pixels(pitch * 4),
              itemBuilder: (_, i) =>
                  Align(alignment: Alignment.centerLeft, child: tick(i)),
            )
          : SingleChildScrollView(
              controller: _railScroll,
              padding: padding,
              child: RepaintBoundary(child: column()),
            ),
    );
  }

  /// 一根短横：长度只跟鼠标的**距离**有关 —— 指针所在那一格伸出去接，
  /// 上下按距离依次变短；没有鼠标就回到常规长度。
  Widget _tick(int i, int active, Offset? pointer, double center) {
    final isActive = i == active;
    final base = isActive
        ? DwoMetrics.shellChatRailTickActive
        : DwoMetrics.shellChatRailTickIdle;

    var near = 0.0;
    var env = 0.0;
    if (pointer != null) {
      // 横向：离条子（本坐标系里从 0 开始那一列）越近越“接应”。
      final dx = pointer.dx.clamp(0.0, DwoMetrics.shellChatRailReach);
      near = 1 - dx / DwoMetrics.shellChatRailReach;
      // 纵向：按距离线性衰减（相邻的次之、再远就没有了）。
      final falloff =
          1 - (pointer.dy - center).abs() / DwoMetrics.shellChatRailFalloff;
      env = near * falloff.clamp(0.0, 1.0);
    }

    final idle = !isActive && env == 0;
    if (idle) {
      final cached = _idleTicks[i];
      if (cached != null) return cached;
    }
    final dwo = context.dwo;
    final len = base + (DwoMetrics.shellChatRailStretch - base) * env;

    final tick = SizedBox(
      // 格子高度固定：变高会带着整列一起挪，鼠标一凑近就“错位 + 抖”。
      height: DwoMetrics.shellChatRailRowHeight,
      child: Align(
        alignment: Alignment.centerLeft,
        // widthFactor：格子只占这一根自己的宽，别把整条泳道撑满
        // （不然点击区和量出来的宽度都变成 52 了）。
        widthFactor: 1,
        child: Container(
          width: len.clamp(4, DwoMetrics.shellChatRailStretch),
          height: (isActive ? 3.0 : 2.0) + 2 * env,
          decoration: _RailTickDecoration(
            isActive
                ? dwo.textPrimary
                : Color.lerp(dwo.borderSoft, dwo.textPrimary, env)!,
          ),
        ),
      ),
    );
    final row = GestureDetector(
      key: ValueKey('chat-rail-$i'),
      behavior: HitTestBehavior.translucent,
      onTap: () => _jumpTo(i),
      child: SizedBox(height: _pitch, child: tick),
    );
    if (idle) {
      if (_idleTicks.length >= 96) _idleTicks.remove(_idleTicks.keys.first);
      _idleTicks[i] = row;
    }
    return row;
  }
}

class _RailTickDecoration extends Decoration {
  const _RailTickDecoration(this.color);

  final Color color;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _RailTickPainter(color);
}

class _RailTickPainter extends BoxPainter {
  _RailTickPainter(Color color) : _paint = Paint()..color = color;

  final Paint _paint;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size!;
    final radius = Radius.circular(size.height / 2);
    // 2、3 高的刻度居中时落在整格或半格上，静止时直接画即可。
    if (offset.dy % 0.5 == 0) {
      canvas.drawRRect(RRect.fromRectAndRadius(offset & size, radius), _paint);
      return;
    }
    // Windows ARM64 上，跟随动画的小数偏移直接参与圆角计算会触发光栅化长帧。
    // 让画布处理平移，保留精确位置和固定的圆角轮廓。
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, radius),
      _paint,
    );
    canvas.restore();
  }
}

/// 悬浮那张小卡：那条的标题（用户问的）+ 摘要（助手答的那段）。
class _PreviewCard extends StatelessWidget {
  const _PreviewCard({required this.item, this.turn});

  final ShellChatTurnIndexItem item;
  final ShellChatTurn? turn;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final title = (item.userPreview ?? turn?.question ?? '')
        .trim()
        .split('\n')
        .first;
    final body =
        item.answerPreview ??
        turn?.blocks
            .whereType<ShellChatParagraph>()
            .map((block) => block.text.trim())
            .where((text) => text.isNotEmpty)
            .join(' ') ??
        '';

    return IgnorePointer(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Container(
          padding: DwoMetrics.shellChatRailPreviewPadding,
          decoration: BoxDecoration(
            color: dwo.menu,
            borderRadius: BorderRadius.circular(
              DwoMetrics.shellChatBubbleRadius,
            ),
            border: Border.all(color: dwo.menuBorder),
            boxShadow: [
              BoxShadow(
                color: dwo.scrim,
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (title.isNotEmpty)
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.shellChatBody.copyWith(
                    color: dwo.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              if (title.isNotEmpty && body.isNotEmpty)
                const SizedBox(height: 6),
              if (body.isNotEmpty)
                Text(
                  body,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.shellChatBody.copyWith(
                    color: dwo.textSecondary,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
