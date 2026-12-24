part of '../chat_body.dart';

/// 对话区：顶部留白 18、底部间距 12，浮动计划条按实际高度避让。
///
/// 内容列**和下面那条输入条同宽**（[DwoMetrics.shellChatColumnWidth]）、
/// 一起居中 —— 两块的左右边界永远对齐。
class ChatBody extends StatefulWidget {
  const ChatBody({
    super.key,
    required this.conversation,
    this.readOnly = false,
    this.onHydrateTurn,
    this.onEditMessage,
    this.onForkMessage,
    this.onOpenSession,
    this.controller,
    this.listController,
    this.bottomClearance = 0,
    this.positioningAtTail = false,
    this.tailViewportHeight = 0,
  });

  final List<ShellChatTurn> conversation;
  final bool readOnly;
  final HydrateTurnCallback? onHydrateTurn;
  final EditUserMessageCallback? onEditMessage;
  final ForkUserMessageCallback? onForkMessage;
  final OpenSessionCallback? onOpenSession;

  /// 外面的滚动控制器（左边那条信息条也要看它）；单测里可以不给。
  final ScrollController? controller;
  final ListController? listController;

  /// 底部额外留白：浮在上面的那两条 Todo 得能滚过去（见 `ChatSurface`）。
  final double bottomClearance;

  /// While jumping to the tail, intermediate viewports are never displayed.
  /// Avoid building their offscreen rows and decoding their images.
  final bool positioningAtTail;

  /// 当前对话区（扣除输入条与 Todo 后）的可用可视高度，用于驱动末尾轮次的
  /// 动态吸收缓冲槽：任何进度下都保持下方留白，且吸收思考/终端展开收起零跳动。
  final double tailViewportHeight;

  @override
  State<ChatBody> createState() => _ChatBodyState();
}

class _ChatBodyState extends State<ChatBody> {
  // Keep only geometry, not the offscreen Markdown/selection trees. Evicting a
  // backend history window must not turn a previously tall answer into a tiny
  // placeholder and pull several topics under the user's pointer.
  final _heights = <String, double>{};
  Expando<double> _estimatedHeights = Expando<double>(
    'chatTurnEstimatedHeight',
  );
  final _disclosures = PageStorageBucket();
  final _markdown = ChatMarkdownCache();
  ChatScrollAnchorData? _anchor;
  double? _contentWidth;
  TextScaler? _textScaler;

  double _cachedEstimateTurnHeight(
    ShellChatTurn turn,
    double itemWidth,
    TextScaler scaler,
  ) {
    final canonicalWidth = _contentWidth;
    if (canonicalWidth != null && (itemWidth - canonicalWidth).abs() > 0.5) {
      return _estimateTurnHeight(turn, itemWidth, scaler);
    }
    final cached = _estimatedHeights[turn];
    if (cached != null) return cached;
    final computed = _estimateTurnHeight(turn, itemWidth, scaler);
    _estimatedHeights[turn] = computed;
    return computed;
  }

  @override
  void didUpdateWidget(covariant ChatBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.conversation != widget.conversation) {
      final controller = widget.controller;
      final oldConversation = oldWidget.conversation;
      final newConversation = widget.conversation;
      _anchor = controller is ChatScrollController
          ? ChatScrollAnchorData.capture(
              controller,
              preferIndex: (index) =>
                  index >= 0 &&
                  index < oldConversation.length &&
                  oldConversation[index].loaded,
              resolveTargetIndex: (oldIndex) {
                if (oldIndex < 0 || oldIndex >= oldConversation.length) {
                  return null;
                }
                final oldId = oldConversation[oldIndex].id;
                if (oldId == null) {
                  return oldIndex < newConversation.length ? oldIndex : null;
                }
                final mapped = newConversation.indexWhere(
                  (turn) => turn.ownsTurnId(oldId),
                );
                return mapped >= 0 ? mapped : null;
              },
            )
          : null;
      final ids = {
        for (final (i, turn) in widget.conversation.indexed) turn.id ?? '$i',
      };
      _heights.removeWhere((id, _) => !ids.contains(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final conversation = widget.conversation;
    final controller = widget.controller;
    // Editing rewinds the source; forking only reads a durable message prefix.
    final canEdit = conversation.isEmpty || conversation.last.completed;
    final indexes = <String, int>{
      for (final (index, turn) in conversation.indexed)
        turn.id ?? '$index': index,
    };
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final visibleHeight = constraints.maxHeight.isFinite
            ? math.max(0.0, constraints.maxHeight - widget.bottomClearance)
            : MediaQuery.sizeOf(context).height;
        final scaler = MediaQuery.textScalerOf(context);
        if (width != _contentWidth || scaler != _textScaler) {
          _heights.clear();
          _estimatedHeights = Expando<double>('chatTurnEstimatedHeight');
          _contentWidth = width;
          _textScaler = scaler;
        }
        return _ChatViewportScope(
          readOnly: widget.readOnly,
          height: visibleHeight,
          markdown: _markdown,
          child: PageStorage(
            bucket: _disclosures,
            child: CustomScrollView(
              primary: false,
              controller: controller,
              scrollCacheExtent: ScrollCacheExtent.pixels(
                widget.positioningAtTail
                    ? 0
                    : DwoMetrics.shellChatLazyCacheExtent,
              ),
              // 左右跟输入条对齐：窄窗时输入条先收进 `shellComposerSideInset`，
              // 对话列跟着它，两块的左右边界永远对上。
              slivers: [
                SliverPadding(
                  padding: DwoMetrics.shellChatVerticalPadding.add(
                    EdgeInsets.only(
                      bottom: widget.bottomClearance,
                      left: DwoMetrics.shellComposerSideInset,
                      right: DwoMetrics.shellComposerSideInset,
                    ),
                  ),
                  sliver: ChatScrollAnchor(
                    anchor: _anchor,
                    itemCount: conversation.length,
                    estimateItemExtent: (index, itemWidth) {
                      final turn = conversation[index];
                      final base =
                          _heights[turn.id ?? '$index'] ??
                          _cachedEstimateTurnHeight(turn, itemWidth, scaler);
                      if (index == conversation.length - 1 &&
                          _needsRunningTailSlot(turn) &&
                          widget.tailViewportHeight > 0 &&
                          !_heights.containsKey(turn.id ?? '$index')) {
                        return base +
                            _runningTailSlotHeight(widget.tailViewportHeight);
                      }
                      return base;
                    },
                    child: SuperSliverList.builder(
                      listController: widget.listController,
                      // Per-row extents survive disposal. The regular SliverList instead
                      // extrapolates the currently mounted rows across all unseen history.
                      delayPopulatingCacheArea: false,
                      extentEstimation: (index, width) {
                        if (index == null) return 0;
                        final turn = conversation[index];
                        final base =
                            _heights[turn.id ?? '$index'] ??
                            _cachedEstimateTurnHeight(turn, width, scaler);
                        if (index == conversation.length - 1 &&
                            _needsRunningTailSlot(turn) &&
                            widget.tailViewportHeight > 0 &&
                            !_heights.containsKey(turn.id ?? '$index')) {
                          return base +
                              _runningTailSlotHeight(widget.tailViewportHeight);
                        }
                        return base;
                      },
                      addAutomaticKeepAlives: false,
                      itemCount: conversation.length,
                      findChildIndexCallback: (key) =>
                          key is ValueKey<String> ? indexes[key.value] : null,
                      itemBuilder: (context, index) {
                        final turn = conversation[index];
                        final id = turn.id ?? '$index';
                        final isLast = index == conversation.length - 1;
                        Widget buildTurn() {
                          Widget body = _TranscriptTurn(
                            key: ValueKey(id),
                            turn: turn,
                            identity: id,
                            turnId: turn.id,
                            isCurrentTurn: isLast,
                            laterTurnCount: conversation.length - index - 1,
                            onHydrateTurn: widget.onHydrateTurn,
                            onEditMessage: canEdit
                                ? widget.onEditMessage
                                : null,
                            onForkMessage: widget.onForkMessage,
                            onOpenSession: widget.onOpenSession,
                            gap: isLast ? 0 : DwoMetrics.shellChatGap,
                          );
                          if (isLast) {
                            body = _AbsorbingTailBox(
                              turnKey: id,
                              slotActive: _needsRunningTailSlot(turn),
                              viewportHeight: widget.tailViewportHeight,
                              child: body,
                            );
                          }
                          return ChatHistoryRow(
                            onSize: (size) => _heights[id] = size.height,
                            child: body,
                          );
                        }

                        final row = turn.loaded
                            ? buildTurn()
                            : _HistoryTurnPlaceholder(
                                key: ValueKey('chat-history-loading:$id'),
                                height:
                                    _heights[id] ?? _unloadedTurnHeight(scaler),
                              );
                        return controller is ChatScrollController
                            ? ChatScrollTag(
                                key: ValueKey(turn.id ?? '$index'),
                                controller: controller,
                                index: index,
                                child: row,
                              )
                            : row;
                      },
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

class _ChatViewportScope extends InheritedWidget {
  const _ChatViewportScope({
    required this.readOnly,
    required this.height,
    required this.markdown,
    required super.child,
  });

  final double height;
  final ChatMarkdownCache markdown;
  final bool readOnly;

  static double? maybeHeightOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ChatViewportScope>()?.height;

  @override
  bool updateShouldNotify(covariant _ChatViewportScope oldWidget) =>
      readOnly != oldWidget.readOnly || (height - oldWidget.height).abs() > 1;
}

double _expandedGroupMaxHeight(BuildContext context) {
  final viewport = _ChatViewportScope.maybeHeightOf(context);
  if (viewport != null && viewport.isFinite && viewport > 0) {
    return math.min(viewport, math.max(240.0, viewport * 0.60));
  }
  final screen = MediaQuery.sizeOf(context).height;
  return math.min(screen, math.max(240.0, screen * 0.60));
}

String? _resolveSessionCwd(WidgetRef ref, {bool watch = false}) {
  final acpCwd = watch
      ? ref.watch(
          activeAcpSessionProvider.select((s) => s?.info['cwd'] as String?),
        )
      : ref.read(activeAcpSessionProvider)?.info['cwd'] as String?;
  if (acpCwd != null && acpCwd.trim().isNotEmpty) return acpCwd;
  final fallback = watch
      ? ref.watch(activeSessionCwdProvider)
      : ref.read(activeSessionCwdProvider);
  return fallback != null && fallback.trim().isNotEmpty ? fallback : null;
}

Color _shimmerBaseColor(BuildContext context, {Color? base}) {
  final dwo = context.dwo;
  return Color.lerp(
    base ?? dwo.chatToolText,
    dwo.surface,
    context.isDark ? 0.12 : 0.18,
  )!;
}

// Unknown history has no frontend geometry yet. Keep a stable loading slot
// until it is measured; summaries must not determine or impersonate its body.
double _unloadedTurnHeight(TextScaler scaler) => 360 * scaler.scale(15) / 15;

/// 末尾轮次里活跃卡片（思考框、实时终端卡、折叠组下挂的运行中步骤）的
/// 高度登记簿：供 [_RenderAbsorbingTailBox] 在**同一帧 performLayout** 中读取。
class _TailAbsorberMetrics {
  final Set<_RenderTailAbsorbedSlot> slots = {};
  _RenderAbsorbingTailBox? host;

  void notifySlotTopologyChanged() {
    final target = host;
    if (target != null && target.attached) {
      target.markNeedsLayout();
    }
  }
}

class _TailAbsorberScope extends InheritedWidget {
  const _TailAbsorberScope({required this.metrics, required super.child});

  final _TailAbsorberMetrics? metrics;

  static _TailAbsorberMetrics? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_TailAbsorberScope>()?.metrics;

  @override
  bool updateShouldNotify(_TailAbsorberScope oldWidget) =>
      metrics != oldWidget.metrics;
}

/// 标记末尾轮次中可展开/收起的活跃卡片区域。其高度会在同一帧被吸收进
/// 底部 40% 常驻缓冲槽；同时向子树屏蔽 [_TailAbsorberScope] 防止嵌套重复计数。
class _TailAbsorbedSlot extends StatelessWidget {
  const _TailAbsorbedSlot({required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    final metrics = _TailAbsorberScope.maybeOf(context);
    if (metrics == null) return child;
    return _TailAbsorbedSlotBox(
      metrics: metrics,
      child: _TailAbsorberScope(metrics: null, child: child),
    );
  }
}

class _TailAbsorbedSlotBox extends SingleChildRenderObjectWidget {
  const _TailAbsorbedSlotBox({required this.metrics, required super.child});

  final _TailAbsorberMetrics metrics;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTailAbsorbedSlot(metrics);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderTailAbsorbedSlot renderObject,
  ) {
    renderObject.metrics = metrics;
  }
}

class _RenderTailAbsorbedSlot extends RenderProxyBox {
  _RenderTailAbsorbedSlot(this._metrics);

  _TailAbsorberMetrics _metrics;
  double measuredHeight = 0.0;

  set metrics(_TailAbsorberMetrics value) {
    if (_metrics == value) return;
    if (attached) {
      _metrics.slots.remove(this);
      _metrics.notifySlotTopologyChanged();
    }
    _metrics = value;
    if (attached) {
      _metrics.slots.add(this);
      _metrics.notifySlotTopologyChanged();
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _metrics.slots.add(this);
    _metrics.notifySlotTopologyChanged();
  }

  @override
  void detach() {
    _metrics.slots.remove(this);
    _metrics.notifySlotTopologyChanged();
    super.detach();
  }

  @override
  void performLayout() {
    super.performLayout();
    measuredHeight = size.height;
  }
}

/// 判断当前末尾轮次是否需要「执行过程展示槽」：
/// 仅在运行中且末尾处于等待执行（刚发 prompt / steer）或执行中（思考 / 工具 / 终端）时保留；
/// 一旦开始输出正文回答、或本轮完成/取消（Cancel），立刻收起间隔。
bool _needsRunningTailSlot(ShellChatTurn turn) {
  if (turn.completed) return false;
  if (turn.blocks.isEmpty) return true;
  return switch (turn.blocks.last) {
    ShellChatUserMessage() => true,
    ShellChatSessionMessage() => false,
    ShellChatToolGroup() => true,
    ShellChatPageLink() => false,
    ShellChatParagraph() => false,
    ShellChatNotice() => false,
  };
}

/// 运行中末尾轮次的固定缓冲槽高度：恰好装下「段间距 + 一行折叠组 + 思考标题 + 思考框」。
/// 矮窗里封顶到可用可视区的 45%，避免撑爆小窗。
double _runningTailSlotHeight(double viewportHeight) {
  const ideal =
      DwoMetrics.shellChatGap +
      22.0 +
      DwoMetrics.shellChatGroupGap +
      22.0 +
      DwoMetrics.shellChatItemGap +
      DwoMetrics.shellChatThinkHeight;
  return math.min(ideal, viewportHeight * 0.45);
}

/// 末尾轮次的「执行过程展示槽」吸收器（同帧 layout，状态切换 220ms 顺滑过渡）。
///
/// - 仅在 [_needsRunningTailSlot] 为 true（刚发 prompt / steer / 执行块）时保留
///   `思考 + 一行折叠组` 槽高；思考展开/收起/换终端全在槽内吸收，上方 0px 跳动；
/// - 切换到正文回答、或从正文再次进入执行块、或 Cancel/结束时，从当前真实渲染高度
///   用 `Curves.easeOutCubic` 顺滑过渡（零 widget 重建，零先上弹再回落抖动）。
class _AbsorbingTailBox extends StatefulWidget {
  const _AbsorbingTailBox({
    required this.turnKey,
    required this.slotActive,
    required this.viewportHeight,
    required this.child,
  });

  final String turnKey;
  final bool slotActive;
  final double viewportHeight;
  final Widget child;

  @override
  State<_AbsorbingTailBox> createState() => _AbsorbingTailBoxState();
}

class _AbsorbingTailBoxState extends State<_AbsorbingTailBox>
    with SingleTickerProviderStateMixin {
  static const _transitionDuration = Duration(milliseconds: 220);

  final _metrics = _TailAbsorberMetrics();
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _transitionDuration,
    value: 1.0,
  );

  @override
  void didUpdateWidget(covariant _AbsorbingTailBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.turnKey != widget.turnKey) {
      _controller.value = 1.0;
    } else if (oldWidget.slotActive != widget.slotActive) {
      _controller.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _AbsorbingTailRenderWidget(
    turnKey: widget.turnKey,
    slotActive: widget.slotActive,
    viewportHeight: widget.viewportHeight,
    animation: _controller,
    metrics: _metrics,
    child: _TailAbsorberScope(metrics: _metrics, child: widget.child),
  );
}

class _AbsorbingTailRenderWidget extends SingleChildRenderObjectWidget {
  const _AbsorbingTailRenderWidget({
    required this.turnKey,
    required this.slotActive,
    required this.viewportHeight,
    required this.animation,
    required this.metrics,
    required super.child,
  });

  final String turnKey;
  final bool slotActive;
  final double viewportHeight;
  final Animation<double> animation;
  final _TailAbsorberMetrics metrics;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderAbsorbingTailBox(
        turnKey,
        slotActive,
        viewportHeight,
        animation,
        metrics,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderAbsorbingTailBox renderObject,
  ) {
    renderObject
      ..turnKey = turnKey
      ..slotActive = slotActive
      ..viewportHeight = viewportHeight
      ..animation = animation
      ..metrics = metrics;
  }
}

class _RenderAbsorbingTailBox extends RenderShiftedBox {
  _RenderAbsorbingTailBox(
    this._turnKey,
    this._slotActive,
    this._viewportHeight,
    this._animation,
    this._metrics,
  ) : super(null);

  String _turnKey;
  bool _slotActive;
  double _viewportHeight;
  Animation<double> _animation;
  _TailAbsorberMetrics _metrics;
  double? _lastRenderedHeight;
  double? _startFloor;

  set turnKey(String value) {
    if (_turnKey == value) return;
    _turnKey = value;
    _lastRenderedHeight = null;
    _startFloor = null;
    markNeedsLayout();
  }

  set slotActive(bool value) {
    if (_slotActive == value) return;
    _slotActive = value;
    _startFloor = _lastRenderedHeight;
    markNeedsLayout();
  }

  set viewportHeight(double value) {
    if (_viewportHeight == value) return;
    _viewportHeight = value;
    markNeedsLayout();
  }

  set animation(Animation<double> value) {
    if (_animation == value) return;
    if (attached) _animation.removeListener(_onTick);
    _animation = value;
    if (attached) _animation.addListener(_onTick);
    markNeedsLayout();
  }

  set metrics(_TailAbsorberMetrics value) {
    if (_metrics == value) return;
    if (_metrics.host == this) _metrics.host = null;
    _metrics = value;
    if (attached) _metrics.host = this;
    markNeedsLayout();
  }

  void _onTick() {
    if (attached) markNeedsLayout();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _metrics.host = this;
    _animation.addListener(_onTick);
  }

  @override
  void detach() {
    _animation.removeListener(_onTick);
    if (_metrics.host == this) _metrics.host = null;
    super.detach();
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints, parentUsesSize: true);
    final childHeight = child.size.height;
    (child.parentData! as BoxParentData).offset = Offset.zero;

    var ephemeralHeight = 0.0;
    for (final slot in _metrics.slots) {
      if (slot.attached) {
        ephemeralHeight += slot.measuredHeight;
      }
    }
    ephemeralHeight = ephemeralHeight.clamp(0.0, childHeight);

    final slotHeight = _slotActive && _viewportHeight > 0
        ? _runningTailSlotHeight(_viewportHeight)
        : 0.0;
    final stableHeight = (childHeight - ephemeralHeight).clamp(
      0.0,
      childHeight,
    );
    final desiredHeight = slotHeight > 0
        ? math.max(stableHeight + slotHeight, childHeight)
        : childHeight;

    final progress = _animation.value;
    final double targetHeight;
    if (progress < 1.0 && _startFloor != null) {
      final eased = Curves.easeOutCubic.transform(progress);
      final lerped = _startFloor! + (desiredHeight - _startFloor!) * eased;
      targetHeight = math.max(childHeight, lerped);
    } else {
      _startFloor = null;
      targetHeight = desiredHeight;
    }

    _lastRenderedHeight = targetHeight;
    size = constraints.constrain(Size(child.size.width, targetHeight));
  }
}
