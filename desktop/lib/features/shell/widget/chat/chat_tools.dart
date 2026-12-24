part of '../chat_body.dart';

/// 过程组（稿子 `Tool Group`）：一行摘要 + 逐条列出的工具。
///
/// **默认收起** —— 正文之间只留那行摘要（`S3 Collapsed`），点它才铺开一层
/// （`S3 L1`），再点开某一条才是它自己的正文（`S3 Full`）。
class _ToolGroup extends StatefulWidget {
  const _ToolGroup({
    super.key,
    required this.turnIdentity,
    required this.blockIndex,
    required this.group,
    required this.completed,
    this.detailLoaded = true,
    this.onHydrate,
    this.onOpenSession,
  });

  final String turnIdentity;
  final int blockIndex;
  final ShellChatToolGroup group;
  final bool completed;
  final bool detailLoaded;
  final Future<void> Function()? onHydrate;
  final OpenSessionCallback? onOpenSession;

  @override
  State<_ToolGroup> createState() => _ToolGroupState();
}

class _ToolGroupState extends State<_ToolGroup> {
  /// 摘要行铺开了没有。仅静态 mock 里的无 requestKey 审批才默认铺开；
  /// 真实会话的审批以独立悬浮卡展示在输入条上方，折叠组保持收起。
  late var _expanded =
      !widget.completed &&
      widget.group.tools.any(
        (tool) => tool is ShellChatApproval && tool.requestKey == null,
      );
  late var _wasCompleted = widget.completed;
  final _autoOpen = <int>{};
  final _dismissed = <int>{};
  late final _liveRowsKey = GlobalKey();
  late final _previewHeights = <int, double>{};
  // The drawer switches between static rows and a live preview, replacing
  // the inner scroll view. Keep the reader's choice on the group itself.
  bool? _followSteps;

  /// 各条自己的展开态 —— 按它在本组里的位置记（读取没有展开态，不进这个集合）。
  final _open = <int>{};

  bool _hydrating = false;
  bool _restored = false;
  (ChatSearchQuery, int)? _lastSearchExpand;

  String get _groupId =>
      ChatSearchTargetIds.toolGroup(widget.turnIdentity, widget.blockIndex);

  void _save() => PageStorage.maybeOf(context)?.writeState(
    context,
    (
      _expanded,
      _wasCompleted,
      [..._open],
      [..._autoOpen],
      [for (final tool in widget.group.tools) _isLive(tool)],
      [..._dismissed],
    ),
    identifier: (widget.key, 'expanded'),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_restored) {
      _restored = true;
      final stored = PageStorage.maybeOf(context)
          ?.readState(context, identifier: (widget.key, 'expanded'));
      if (stored is (bool, bool, List<int>, List<int>, List<bool>, List<int>)) {
        _expanded = stored.$1;
        _wasCompleted = stored.$2;
        _open.addAll(stored.$3);
        _autoOpen
          ..clear()
          ..addAll(stored.$4);
        _dismissed.addAll(stored.$6);
        _sync(stored.$5);
        // _sync folds on completion. Recreating an already completed group after
        // scrolling away must retain the user's expansion.
      }
    }
    final scope = ChatSearchScope.maybeOf(context);
    final active = scope?.snapshot.activeMatch;
    if (scope != null && active != null && active.toolGroupId == _groupId) {
      final token = (scope.snapshot.query, active.globalIndex);
      if (_lastSearchExpand != token) {
        _lastSearchExpand = token;
        _followSteps = false;
        if (!_expanded) {
          _expanded = true;
          _save();
        }
      }
    }
  }

  void _toggleItem(int index) {
    if (_hydrating) return;
    final isOpen = _open.contains(index) || _autoOpen.contains(index);
    if (!isOpen && index < widget.group.tools.length - 1) {
      _followSteps = false;
    }
    if (!isOpen && !widget.detailLoaded && widget.onHydrate != null) {
      setState(() => _hydrating = true);
      unawaited(() async {
        try {
          await widget.onHydrate!();
        } catch (_) {}
        if (!mounted) return;
        setState(() {
          _hydrating = false;
          _open.add(index);
          _dismissed.remove(index);
          _save();
        });
      }());
      return;
    }
    setState(() {
      if (isOpen) {
        _open.remove(index);
        _autoOpen.remove(index);
        _dismissed.add(index);
      } else {
        _open.add(index);
        _dismissed.remove(index);
      }
      _save();
    });
  }

  @override
  void initState() {
    super.initState();
    _sync(const []);
  }

  @override
  void didUpdateWidget(covariant _ToolGroup oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync([for (final tool in oldWidget.group.tools) _isLive(tool)]);
  }

  void _sync(List<bool> previous) {
    if (widget.completed && !_wasCompleted) {
      _expanded = false;
      _autoOpen.clear();
      _open.clear();
      _wasCompleted = true;
      _save();
    }
    for (final (index, tool) in widget.group.tools.indexed) {
      final wasLive = index < previous.length && previous[index];
      if (!_isLive(tool) && wasLive) {
        _autoOpen.remove(index);
        _open.remove(index);
      }
    }
    // Only the latest live thought previews automatically. A user's collapse
    // remains effective for the rest of that thought's stream. Paged thought
    // bodies still build only rows near the viewport.
    _autoOpen.clear();
    final liveThought = widget.completed
        ? null
        : widget.group.tools.indexed
              .where((entry) => entry.$2 is ShellChatThink && _isLive(entry.$2))
              .lastOrNull
              ?.$1;
    if (liveThought != null && !_dismissed.contains(liveThought)) {
      _autoOpen.add(liveThought);
    }
    _wasCompleted = widget.completed;
  }

  bool _isLive(ShellChatTool tool) => switch (tool) {
    ShellChatThink(:final running) => running,
    ShellChatEdit(:final running) => running,
    ShellChatRun(:final foregroundRunning) => foregroundRunning,
    ShellChatGenericTool(:final status) => status == 'in_progress',
    ShellChatActivity(:final running) => running,
    _ => false,
  };

  void _toggleGroup() {
    if (_hydrating) return;
    if (!_expanded) _followSteps = null;
    if (!_expanded && !widget.detailLoaded && widget.onHydrate != null) {
      setState(() => _hydrating = true);
      unawaited(() async {
        try {
          await widget.onHydrate!();
        } catch (_) {}
        if (!mounted) return;
        setState(() {
          _hydrating = false;
          _expanded = true;
          _save();
        });
      }());
      return;
    }
    setState(() {
      _expanded = !_expanded;
      _save();
    });
  }

  @override
  Widget build(BuildContext context) {
    final group = widget.group;
    if (group.tools.isEmpty) return const SizedBox.shrink();
    if (group.tools.length == 1 &&
        group.tools.single is! ShellChatSessionMessageTool) {
      return _tool(0, group.tools.single);
    }
    // The collapsed collection still shows the current action. Finished work
    // stays behind its summary; command output remains an independent toggle.
    final liveThoughtIndex = group.tools.lastIndexWhere(
      (tool) => tool is ShellChatThink && tool.running,
    );
    final preview = {
      if (!widget.completed)
        for (final (index, tool) in group.tools.indexed)
          if (switch (tool) {
            ShellChatApproval(:final requestKey) => requestKey == null,
            ShellChatThink(:final running) =>
              running && index == liveThoughtIndex,
            ShellChatRun(:final foregroundRunning) => foregroundRunning,
            ShellChatActivity(:final running) => running,
            ShellChatNoticeTool(:final notice) =>
              notice.category == 'compaction_started',
            _ => false,
          })
            index,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _GroupHeader(
          summary: group.summary,
          running: !widget.completed && group.running,
          expanded: _expanded,
          onToggle: _toggleGroup,
        ),
        // 间距挂在盒子**里面**：调用方的 `Column` 不能写 `spacing` ——
        // 子项高度是 0 时 `spacing` 照样占一份，收起后会白留一道空档。
        _Collapse(
          expanded: _expanded || preview.isNotEmpty,
          gap: DwoMetrics.shellChatGroupGap,
          child: preview.isNotEmpty
              ? _liveItems(preview)
              : _expanded
              ? _scroll(_rows(0, group.tools.length))
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _scroll(Widget child, {double? maxHeight}) => _ToolGroupScroll(
    storageKey: widget.key,
    maxHeight: maxHeight ?? _expandedGroupMaxHeight(context),
    followLatest: () =>
        !widget.completed && (_followSteps ?? widget.group.running),
    onFollowChanged: (follow) => _followSteps = follow,
    child: child,
  );

  Widget _rows(int start, int end) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: DwoMetrics.shellChatGroupGap,
    children: [
      for (var i = start; i < end; i++)
        KeyedSubtree(key: ValueKey(i), child: _tool(i, widget.group.tools[i])),
    ],
  );

  // 有实时预览时外层抽屉始终打开。只过渡预览之间的历史记录，保留每条
  // 实时内容的位置顺序和交互状态，流式刷新时也不重启动画。
  Widget _liveItems(Set<int> preview) {
    const gap = DwoMetrics.shellChatGroupGap;
    final tools = widget.group.tools;
    final expanded = _expanded;
    final limit = _expandedGroupMaxHeight(context);
    _previewHeights.removeWhere((index, _) => !preview.contains(index));
    final live = {
      for (final i in preview)
        i: KeyedSubtree(
          key: ValueKey(i),
          child: _MeasureChatSize(
            onSize: (size) => _previewHeights[i] = size.height,
            child: Padding(
              padding: EdgeInsets.only(top: i == preview.first ? 0 : gap),
              child: _tool(i, tools[i]),
            ),
          ),
        ),
    };
    // 按连续区间构建一次，收起时不创建隐藏的工具，也不逐帧重建它们。
    final history = <int, Widget>{};
    Widget historyRows(int start, int end) => history[start] ??= IgnorePointer(
      ignoring: !expanded,
      child: ExcludeSemantics(
        excluding: !expanded,
        child: Padding(
          padding: start == 0
              ? const EdgeInsets.only(bottom: gap)
              : const EdgeInsets.only(top: gap),
          child: _rows(start, end),
        ),
      ),
    );

    Widget buildItems(double progress) {
      final showHistory = expanded || progress > 0;
      final children = <Widget>[];
      var start = 0;
      for (final end in [...preview, tools.length]) {
        if (showHistory && start < end) {
          children.add(
            ClipRect(
              key: ValueKey('history-$start'),
              child: Align(
                alignment: Alignment.topCenter,
                heightFactor: progress,
                child: Opacity(
                  opacity: progress,
                  child: historyRows(start, end),
                ),
              ),
            ),
          );
        }
        if (end < tools.length) children.add(live[end]!);
        start = end + 1;
      }
      // 滚动容器只在展开和过渡期间存在，移动同一列以保留预览的滚动位置。
      final rows = Column(
        key: _liveRowsKey,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      );
      if (!showHistory) return rows;
      // 长列表可能在第一帧就碰到高度上限。视口同步过渡，收起时以
      // 流式内容最新的高度为准，避免动画末尾突然跳回旧高度。
      final height = _previewHeights.values.fold(0.0, (a, b) => a + b);
      return _scroll(rows, maxHeight: height + (limit - height) * progress);
    }

    if (MediaQuery.disableAnimationsOf(context)) {
      return buildItems(expanded ? 1 : 0);
    }
    return TweenAnimationBuilder<double>(
      tween: Tween(end: expanded ? 1.0 : 0.0),
      duration: expanded
          ? DwoMetrics.shellChatDrawerDuration
          : DwoMetrics.shellChatDrawerReverseDuration,
      curve: Curves.easeOutCubic,
      builder: (_, progress, _) => buildItems(progress),
    );
  }

  Widget _tool(int index, ShellChatTool tool) {
    void toggle() => _toggleItem(index);

    return switch (tool) {
      ShellChatNoticeTool notice => _NoticeBlock(notice: notice.notice),
      ShellChatSessionMessageTool message => _SessionMessageRow(
        message: message.message,
        onOpenSession: widget.onOpenSession,
      ),
      ShellChatRead read => _ReadItem(
        read: read,
        expanded: _open.contains(index),
        onToggle: toggle,
      ),
      ShellChatTerminalRef ref => _TerminalRefItem(
        ref: ref,
        expanded: _open.contains(index),
        onToggle: toggle,
      ),
      ShellChatThink thought => _ThinkItem(
        thought: thought,
        running: !widget.completed && thought.running,
        expanded:
            !widget.completed && thought.running && _autoOpen.contains(index) ||
            _open.contains(index),
        onToggle: toggle,
      ),
      ShellChatEdit(:final path, :final diff) => _EditItem(
        verb: tool.name,
        running: tool.running,
        failed: tool.failed,
        path: path,
        diff: diff,
        addedLines: tool.addedLines,
        removedLines: tool.removedLines,
        expanded: _open.contains(index),
        onToggle: toggle,
      ),
      // Executing a command only reveals its header; output is opt-in.
      ShellChatRun run => _RunItem(
        key: PageStorageKey('${widget.key}:run:$index'),
        run: run,
        searchTargetId: ChatSearchTargetIds.terminalRun(
          widget.turnIdentity,
          widget.blockIndex,
          index,
        ),
        completed: widget.completed,
        expanded: _open.contains(index),
        onToggle: toggle,
      ),
      ShellChatApproval approval =>
        approval.requestKey == null
            ? _ApprovalCard(key: ValueKey(index), approval: approval)
            : _ToolLine(
                verb: '等待批准',
                path: approval.detail,
                icon: FLucideIcons.shieldAlert,
              ),
      ShellChatPlan plan => _ToolLine(verb: plan.name),
      ShellChatGenericTool generic => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ToolLine(
            verb: generic.title,
            path: generic.status,
            expanded: _autoOpen.contains(index) || _open.contains(index),
            onTap: toggle,
          ),
          _Collapse(
            expanded: _autoOpen.contains(index) || _open.contains(index),
            gap: DwoMetrics.shellChatItemGap,
            child: SelectableText(
              contextMenuBuilder: dwoEditableContextMenu,
              generic.body,
              style: DwoText.shellChatPath.copyWith(
                color: context.dwo.textSecondary,
              ),
            ),
          ),
        ],
      ),
      ShellChatActivity activity => _ActivityItem(
        activity: activity,
        completed: widget.completed,
        expanded: _open.contains(index),
        onToggle: toggle,
      ),
    };
  }
}

/// 等确认那条（`Confirm` 模式）：一张卡片 —— 工具 + 要执行的那行 + `拒绝` / `允许`。
class _ApprovalCard extends ConsumerStatefulWidget {
  const _ApprovalCard({super.key, required this.approval});

  final ShellChatApproval approval;

  @override
  ConsumerState<_ApprovalCard> createState() => _ApprovalCardState();
}

class _ApprovalCardState extends ConsumerState<_ApprovalCard> {
  bool? _allowed;
  bool _sending = false;
  String? _error;

  Future<void> _respond(bool allow) async {
    if (_sending) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.approval.onRespond?.call(allow);
      if (mounted) setState(() => _allowed = allow);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final approval = widget.approval;

    return DwoGlassCard(
      padding: DwoMetrics.shellChatApprovalPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: DwoMetrics.shellChatItemGap,
        children: [
          Row(
            spacing: DwoMetrics.shellChatRowGap,
            children: [
              Icon(
                FLucideIcons.shieldAlert,
                size: DwoMetrics.shellChatIcon,
                color: dwo.accent,
              ),
              Text(
                approval.toolName,
                style: DwoText.shellChatTool.copyWith(color: dwo.accent),
              ),
              Expanded(
                child: Text(
                  approval.detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.shellChatPath.copyWith(color: dwo.textPrimary),
                ),
              ),
            ],
          ),
          if (_allowed case final allowed?)
            Row(
              spacing: DwoMetrics.shellChatRowGap,
              children: [
                Icon(
                  allowed ? FLucideIcons.check : FLucideIcons.x,
                  size: DwoMetrics.shellChatIcon,
                  color: allowed ? dwo.accent : dwo.textSecondary,
                ),
                Text(
                  context.tr(allowed ? '已允许' : '已拒绝'),
                  style: DwoText.shellChatFoot.copyWith(
                    color: allowed ? dwo.accent : dwo.textSecondary,
                  ),
                ),
              ],
            )
          else if (ref.watch(mobileClientProvider))
            Row(
              spacing: 10,
              children: [
                Expanded(
                  child: DwoButton(
                    label: context.tr('拒绝'),
                    variant: DwoButtonVariant.glass,
                    size: DwoButtonSize.small,
                    onPressed: _sending ? null : () => _respond(false),
                  ),
                ),
                Expanded(
                  child: DwoButton(
                    label: context.tr('允许'),
                    variant: DwoButtonVariant.primary,
                    size: DwoButtonSize.small,
                    onPressed: _sending ? null : () => _respond(true),
                  ),
                ),
              ],
            )
          else
            Row(
              spacing: DwoMetrics.shellChatItemGap,
              children: [
                DwoButton(
                  label: context.tr('拒绝'),
                  variant: DwoButtonVariant.glass,
                  size: DwoButtonSize.small,
                  onPressed: _sending ? null : () => _respond(false),
                ),
                DwoButton(
                  label: context.tr('允许'),
                  variant: DwoButtonVariant.primary,
                  size: DwoButtonSize.small,
                  onPressed: _sending ? null : () => _respond(true),
                ),
              ],
            ),
          if (_error != null)
            Semantics(
              liveRegion: true,
              child: Text(_error!, style: TextStyle(color: dwo.danger)),
            ),
        ],
      ),
    );
  }
}

/// 摘要行：`思考 2 次，读取 2 个文件，编辑 2 个文件，运行 1 条命令 ›`。
///
/// 运行中不再在行首插 spinner（避免运行态切换时整行左右跳动），而是给
/// 摘要文字本身叠一层柔和的周期性扫光。
class _GroupHeader extends StatelessWidget {
  const _GroupHeader({
    required this.summary,
    required this.running,
    required this.expanded,
    required this.onToggle,
  });

  final String summary;
  final bool running;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return DwoAction(
      expanded: expanded,
      onPressed: onToggle,
      child: Row(
        spacing: DwoMetrics.shellChatRowGap,
        children: [
          Flexible(
            child: DwoTextShimmer(
              active: running,
              baseColor: _shimmerBaseColor(context),
              highlightColor: dwo.textPrimary,
              child: Text(
                summary,
                style: DwoText.shellChatToolSummary.copyWith(
                  color: dwo.chatToolText,
                ),
              ),
            ),
          ),
          _Chevron(expanded: expanded, color: dwo.chatToolText),
        ],
      ),
    );
  }
}

/// 展开后的过程组滚动容器：内容不超视口上限时按实际高度收缩，超出时封顶并
/// 挂右侧常显滚动条与两端渐隐，避免大量步骤把整段对话拉得过长。
class _ToolGroupScroll extends StatefulWidget {
  const _ToolGroupScroll({
    required this.storageKey,
    required this.maxHeight,
    required this.child,
    this.followLatest,
    this.onFollowChanged,
    this.reverse = false,
  });

  final bool Function()? followLatest;
  final ValueChanged<bool>? onFollowChanged;
  final bool reverse;
  final Key? storageKey;
  final double maxHeight;
  final Widget child;

  @override
  State<_ToolGroupScroll> createState() => _ToolGroupScrollState();
}

class _ToolGroupScrollState extends State<_ToolGroupScroll> {
  final _controller = ScrollController();
  final _gesture = _ChatTailGesture();
  final _pointers = <int>{};
  bool _scrolling = false;
  bool _queued = false;

  void _queueLatest() {
    if (_queued ||
        _scrolling ||
        _pointers.isNotEmpty ||
        widget.followLatest?.call() != true) {
      return;
    }
    _queued = true;
    WidgetsBinding.instance.ensureVisualUpdate();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!mounted ||
          !_controller.hasClients ||
          _scrolling ||
          _pointers.isNotEmpty ||
          widget.followLatest?.call() != true) {
        return;
      }
      final position = _controller.position;
      if (position.hasContentDimensions &&
          !position.isScrollingNotifier.value &&
          position.extentAfter > 1) {
        _controller.jumpTo(position.maxScrollExtent);
      }
    });
  }

  bool _onScroll(ScrollNotification event) {
    // Thought and terminal previews have independent scroll positions.
    if (event.depth != 0 || event.metrics.axis != Axis.vertical) return false;
    _gesture.observe(event);
    if ((event is ScrollStartNotification && event.dragDetails != null) ||
        (event is UserScrollNotification &&
            event.direction != ScrollDirection.idle)) {
      _scrolling = true;
      widget.onFollowChanged?.call(false);
    } else if (event is ScrollEndNotification) {
      if (_scrolling) {
        _scrolling = false;
        widget.onFollowChanged?.call(_gesture.end(event.metrics));
      }
      if (event.metrics.extentAfter > 1) _queueLatest();
    }
    return false;
  }

  void _release(PointerEvent event) {
    _pointers.remove(event.pointer);
    _queueLatest();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final viewport = DwoScrollFade(
      // Conversation bubbles have two fills. Fade their actual pixels so
      // neither side gets a hard rectangular edge against the chat surface.
      fadeColor: widget.reverse ? null : context.dwo.surface,
      edgeFade: widget.reverse
          ? DwoMetrics.shellChatBubbleScrollFade
          : DwoMetrics.shellChatCodeEdgeFade,
      child: dwoScrollView(
        reverse: widget.reverse,
        key: widget.storageKey == null
            ? null
            : PageStorageKey('${widget.storageKey}:group-scroll'),
        controller: _controller,
        primary: false,
        padding: EdgeInsets.only(
          right: widget.reverse
              ? 14
              : DwoMetrics.shellChatScrollbar + DwoMetrics.shellChatRowGap,
        ),
        child: widget.child,
      ),
    );
    return ConstrainedBox(
      key: const ValueKey('tool-group-scroll-box'),
      constraints: BoxConstraints(maxHeight: widget.maxHeight),
      child: widget.reverse
          ? RawScrollbar(
              controller: _controller,
              thumbVisibility: !isMobileClient,
              interactive: true,
              thickness: DwoMetrics.shellChatScrollbar,
              radius: const Radius.circular(3),
              thumbColor: context.dwo.textDisabled,
              child: viewport,
            )
          : Listener(
              onPointerDown: (event) => _pointers.add(event.pointer),
              onPointerUp: _release,
              onPointerCancel: _release,
              child: NotificationListener<ScrollNotification>(
                onNotification: _onScroll,
                child: NotificationListener<ScrollMetricsNotification>(
                  onNotification: (event) {
                    if (event.depth == 0) _queueLatest();
                    return false;
                  },
                  child: Scrollbar(
                    controller: _controller,
                    thumbVisibility: !isMobileClient,
                    child: viewport,
                  ),
                ),
              ),
            ),
    );
  }
}

/// 一行工具：`思考 ›` / `读取 crates/…/replay.rs` / `编辑 crates/… ›`。
///
/// [expanded] 为空表示这一条**不能展开**（读取就是这种：直接可见，没有 chevron）。
///
/// 路径/文件名跟着动词走、末尾那颗 chevron 也**紧紧跟在内容后面**，不推到
/// 行尾 —— 和「思考」那一行一个做派（短路径时箭头就贴在字后面，长路径被
/// 挤到行尾时才是例外）。
class _ToolLine extends StatelessWidget {
  const _ToolLine({
    required this.verb,
    this.path,
    this.expanded,
    this.onTap,
    this.onPathTap,
    this.icon,
    this.color,
    this.spinning = false,
    this.shimmer = false,
  });

  final String verb;
  final String? path;
  final bool? expanded;
  final VoidCallback? onTap;
  final VoidCallback? onPathTap;
  final IconData? icon;
  final Color? color;
  final bool spinning;
  final bool shimmer;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final lineColor = color ?? dwo.chatToolText;
    final lineIcon =
        icon ??
        switch (verb) {
          '思考' => FLucideIcons.brain,
          '读取' => FLucideIcons.fileText,
          '列出终端' ||
          '查看终端' ||
          '交互终端' ||
          '杀死终端' ||
          '输入终端' ||
          '杀掉终端' ||
          '操作终端失败' => FLucideIcons.squareTerminal,
          _ when verb.contains('等待') => FLucideIcons.clock,
          _ when verb.contains('计划') => FLucideIcons.listTodo,
          _ when verb.contains('提问') => FLucideIcons.circleHelp,
          _
              when verb.contains('发消息') ||
                  verb.contains('活跃会话') ||
                  verb.contains('会话回复') ||
                  verb.contains('会话状态') ||
                  verb.contains('与会话交流') =>
            FLucideIcons.messageSquare,
          _ when verb.contains('页面') => FLucideIcons.blocks,
          _ when verb.contains('远端调用') => FLucideIcons.globe,
          _ when verb.contains('分叉') => FLucideIcons.gitFork,
          _ when verb.contains('子会话') => FLucideIcons.bot,
          _ => FLucideIcons.wrench,
        };
    final shimmerBase = _shimmerBaseColor(context, base: lineColor);
    final line = Row(
      spacing: DwoMetrics.shellChatRowGap,
      children: [
        if (spinning)
          DwoStepSpinner(size: DwoMetrics.shellChatIcon, color: dwo.accent)
        else
          Icon(lineIcon, size: DwoMetrics.shellChatIcon, color: lineColor),
        DwoTextShimmer(
          active: shimmer,
          baseColor: shimmerBase,
          highlightColor: dwo.textPrimary,
          child: Text(
            context.tr(verb),
            style: DwoText.shellChatTool.copyWith(color: lineColor),
          ),
        ),
        if (path case final path?)
          Flexible(
            child: onPathTap == null
                ? _pathText(
                    context,
                    path,
                    lineColor,
                    shimmer,
                    shimmerBase,
                    dwo.textPrimary,
                  )
                : MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: onPathTap,
                      child: _pathText(
                        context,
                        path,
                        lineColor,
                        shimmer,
                        shimmerBase,
                        dwo.textPrimary,
                        underline: true,
                        decorationColor: dwo.textDisabled,
                      ),
                    ),
                  ),
          ),
        if (expanded case final expanded?)
          _Chevron(expanded: expanded, color: lineColor),
      ],
    );
    if (onTap == null) return line;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: line,
      ),
    );
  }

  Widget _pathText(
    BuildContext context,
    String path,
    Color color,
    bool shimmer,
    Color shimmerBase,
    Color highlight, {
    bool underline = false,
    Color? decorationColor,
  }) => DwoTextShimmer(
    active: shimmer,
    baseColor: shimmerBase,
    highlightColor: highlight,
    child: Text(
      path,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: DwoText.shellChatPath.copyWith(
        color: color,
        decoration: underline ? TextDecoration.underline : null,
        decorationColor: decorationColor,
      ),
    ),
  );
}

void _downloadToolFile(BuildContext context, WidgetRef ref, String path) {
  if (ref.read(_localChatHost) != false) return;
  unawaited(
    downloadChatFile(context, ref, path, directory: _resolveSessionCwd(ref)),
  );
}

/// Paths in tool results belong to the session host. Never fall back to opening
/// a same-named file on this device if a transfer fails or a socket is lost.
Future<void> _openChatToolFile(
  BuildContext context,
  WidgetRef ref,
  String path,
) async {
  final local = ref.read(_localChatHost);
  if (local == false) {
    _downloadToolFile(context, ref, path);
    return;
  }
  if (local == null &&
      !ref.read(shellControllerProvider.notifier).fixtureMode) {
    return;
  }
  final directory = _resolveSessionCwd(ref);
  try {
    if (await ref
        .read(chatFileOpenerProvider)
        .open(path, directory: directory)) {
      return;
    }
  } catch (_) {
    // Failed launches share the same feedback as missing local files.
  }
  if (!context.mounted) return;
  final en = DwoL10n.of(context).isEnglish;
  ref
      .read(toastProvider.notifier)
      .show(en ? 'Could not open file: $path' : '无法打开文件：$path', isError: true);
}

class _ReadItem extends ConsumerWidget {
  const _ReadItem({
    required this.read,
    required this.expanded,
    required this.onToggle,
  });

  final ShellChatRead read;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final filename = read.path.split(RegExp(r'[/\\]+')).last;
    final style = DwoText.shellChatTool.copyWith(color: dwo.chatToolText);
    final directory = _resolveSessionCwd(ref, watch: true);

    final remote = ref.watch(_localChatHost) == false;
    void openFile() => unawaited(_openChatToolFile(context, ref, read.path));

    final fileLink = Semantics(
      link: true,
      label: '${context.tr(remote ? '下载文件' : '打开文件')} $filename',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: openFile,
          child: Text(
            filename,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DwoText.shellChatPath.copyWith(
              color: dwo.chatToolText,
              decoration: TextDecoration.underline,
            ),
          ),
        ),
      ),
    );

    final row = ChatTooltip(
      message: read.path,
      monospace: true,
      child: Row(
        spacing: DwoMetrics.shellChatRowGap,
        children: [
          Icon(
            read.isImage ? FLucideIcons.image : FLucideIcons.fileText,
            size: DwoMetrics.shellChatIcon,
            color: dwo.chatToolText,
          ),
          if (read.isImage)
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onToggle,
                child: Text(context.tr(read.name), style: style),
              ),
            )
          else
            Text(context.tr(read.name), style: style),
          Flexible(child: fileLink),
          if (remote) _downloadButton(context, openFile),
          if (read.isImage)
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onToggle,
                child: _Chevron(expanded: expanded, color: dwo.chatToolText),
              ),
            ),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        if (read.isImage)
          _Collapse(
            expanded: expanded,
            gap: DwoMetrics.shellChatItemGap,
            child: ChatReadImage(
              path: read.path,
              mimeType: read.mimeType,
              directory: directory,
            ),
          ),
      ],
    );
  }
}

/// 管理任务行：`列出终端` / `查看终端` / `杀死终端` 无展开；`交互终端` 可展开显示输入与输出。
class _TerminalRefItem extends StatelessWidget {
  const _TerminalRefItem({
    required this.ref,
    required this.expanded,
    required this.onToggle,
  });

  final ShellChatTerminalRef ref;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    if (!ref.isInteractive) {
      final line = _ToolLine(verb: ref.verb, path: ref.displayTarget);
      if (ref.command.isEmpty) return line;
      return ChatTooltip.rich(
        richMessage: chatCodeSpan(ref.command, 'shell', context.dwo),
        monospace: true,
        child: line,
      );
    }
    final dwo = context.dwo;
    final codeStyle = DwoText.shellChatTerminal.copyWith(
      color: dwo.chatToolText,
    );
    final output = ref.output;
    final outputText = output.map((l) => l.text).join('\n');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ToolLine(
          verb: ref.verb,
          path: ref.displayTarget,
          expanded: expanded,
          onTap: onToggle,
        ),
        _Collapse(
          expanded: expanded,
          gap: DwoMetrics.shellChatItemGap,
          child: Container(
            padding: DwoMetrics.shellChatTerminalPadding,
            decoration: BoxDecoration(
              color: dwo.chatCodeSurface,
              border: Border.all(
                color: dwo.chatFrameBorder,
                width: DwoMetrics.hairlineOf(context),
              ),
              borderRadius: BorderRadius.circular(
                DwoMetrics.shellChatCodeRadius,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: DwoMetrics.shellChatTerminalGap,
              children: [
                Padding(
                  padding: DwoMetrics.shellChatTerminalInset,
                  child: Row(
                    spacing: DwoMetrics.shellChatRowGap,
                    children: [
                      Expanded(
                        child: SelectionArea(
                          contextMenuBuilder: dwoSelectableContextMenu,
                          child: ChatCodeText(
                            ref.command,
                            language: 'shell',
                            style: codeStyle,
                          ),
                        ),
                      ),
                      if (ref.command.isNotEmpty)
                        ChatCopyButton(
                          text: ref.command,
                          label: context.tr('复制输入'),
                        ),
                    ],
                  ),
                ),
                if (output.isNotEmpty) ...[
                  _TerminalOutput(lines: output),
                  Padding(
                    padding: DwoMetrics.shellChatTerminalInset,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: ChatCopyButton(
                        text: outputText,
                        label: context.tr('复制输出'),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ActivityItem extends ConsumerWidget {
  const _ActivityItem({
    required this.activity,
    required this.completed,
    required this.expanded,
    required this.onToggle,
  });

  final ShellChatActivity activity;
  final bool completed;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final sessionId = activity.sessionId;
    final liveTitle = sessionId == null
        ? null
        : ref.watch(
            shellControllerProvider.select(
              (s) => s.sessionById(sessionId)?.title,
            ),
          );
    final resolvedTarget = (liveTitle != null && liveTitle.trim().isNotEmpty)
        ? liveTitle
        : activity.target;
    final canExpand = activity.canExpand;
    final isSubagent =
        activity.category == '子会话' || activity.category == '分配子会话';

    final isWaiting = activity.category == '等待';
    final isRunning = !completed && activity.running;
    final openSession = sessionId == null
        ? null
        : () => unawaited(
            ref
                .read(shellControllerProvider.notifier)
                .openSessionByIdAfterRefresh(sessionId),
          );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ToolLine(
          verb: isWaiting && isRunning && (resolvedTarget?.isNotEmpty ?? false)
              ? '正在等待'
              : activity.title,
          path: resolvedTarget,
          spinning: isRunning && !isWaiting,
          shimmer: isRunning && isWaiting,
          expanded: canExpand ? expanded : null,
          onTap: canExpand ? onToggle : null,
          onPathTap: openSession,
        ),
        if (canExpand)
          _Collapse(
            expanded: expanded,
            gap: DwoMetrics.shellChatItemGap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: dwo.chatCodeSurface,
                border: Border.all(
                  color: dwo.chatFrameBorder,
                  width: DwoMetrics.hairlineOf(context),
                ),
                borderRadius: BorderRadius.circular(
                  DwoMetrics.shellChatCodeRadius,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 6,
                children: [
                  if (activity.settings.isNotEmpty || sessionId != null)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              for (final entry in activity.settings.entries)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: dwo.rowFill,
                                    borderRadius: BorderRadius.circular(5),
                                  ),
                                  child: Text(
                                    '${entry.key}: ${entry.value}',
                                    style: DwoText.shellChatFoot.copyWith(
                                      color: dwo.textSecondary,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (sessionId != null)
                          MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => unawaited(
                                ref
                                    .read(shellControllerProvider.notifier)
                                    .openSessionByIdAfterRefresh(sessionId),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.only(left: 8),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  spacing: 3,
                                  children: [
                                    Text(
                                      context.tr(isSubagent ? '打开子会话' : '打开会话'),
                                      style: DwoText.shellChatFoot.copyWith(
                                        color: dwo.accent,
                                      ),
                                    ),
                                    Icon(
                                      FLucideIcons.arrowUpRight,
                                      size: 12,
                                      color: dwo.accent,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  if (activity.detail.isNotEmpty)
                    _CodeScroll(
                      child: SelectionArea(
                        contextMenuBuilder: dwoSelectableContextMenu,
                        child: Text(
                          activity.detail,
                          style: DwoText.shellChatPath.copyWith(
                            color: dwo.textPrimary,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// 思考：展开是思考全文，左边压一条 2 宽的竖线。
class _ThinkItem extends ConsumerWidget {
  const _ThinkItem({
    required this.thought,
    required this.running,
    required this.expanded,
    required this.onToggle,
  });

  /// 还没有内容（流式中）时为 null —— 这条就没得展开，也不出 chevron。
  final ShellChatThink thought;
  final bool running;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final paged = thought.hasPagedBody;
    final body = !paged ? thought.body : null;
    final directory = ref.watch(
      activeAcpSessionProvider.select(
        (session) => session?.info['cwd'] as String?,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ToolLine(
          verb: '思考',
          shimmer: running,
          expanded: thought.hasBody ? expanded : null,
          onTap: thought.hasBody ? onToggle : null,
        ),
        if (thought.hasBody)
          _Collapse(
            expanded: expanded,
            gap: DwoMetrics.shellChatItemGap,
            child: ChatThoughtViewport(
              text: body ?? '',
              textColor: ref.watch(miniWindowProvider) != MiniMode.normal
                  ? context.dwo.chatToolText
                  : null,
              running: thought.running,
              pageCount: paged ? () => thought.bodyPageCount : null,
              pageBuilder: paged ? thought.bodyPageAt : null,
              directory: directory,
            ),
          ),
      ],
    );
  }
}

/// 一条会话之间的消息：`Agent 向 <话题> 发送消息` / `Agent 收到 <话题> 的消息`。
///
/// 和工具行同一档；话题名带下划线，点开跳到那个会话。展开看到这条消息的
/// prompt，以及对面会话当时的模型设置。
class _SessionMessageRow extends ConsumerStatefulWidget {
  const _SessionMessageRow({
    super.key,
    required this.message,
    this.onOpenSession,
  });

  final ShellChatSessionMessage message;
  final OpenSessionCallback? onOpenSession;

  @override
  ConsumerState<_SessionMessageRow> createState() => _SessionMessageRowState();
}

class _SessionMessageRowState extends ConsumerState<_SessionMessageRow> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final isEnglish = DwoL10n.of(context).isEnglish;
    final directory = ref.watch(
      activeAcpSessionProvider.select(
        (session) => session?.info['cwd'] as String?,
      ),
    );
    final message = widget.message;
    final sent = message.direction == ShellSessionMessageDirection.sent;
    final color = dwo.chatToolText;
    final completed = message.kind == ShellSessionMessageKind.completed;
    final canExpand =
        !completed &&
        (message.text.trim().isNotEmpty || message.settings.isNotEmpty);
    final open = widget.onOpenSession;
    final settings = [
      ?message.settings['model'],
      ?message.settings['reasoning'],
      if (message.settings['readonly'] == 'true')
        isEnglish ? 'read-only' : '只读',
    ].join(' · ');
    final spawn = message.kind == ShellSessionMessageKind.spawn;
    final subagent = spawn || completed || message.isSubagent;
    final verb = completed
        ? (isEnglish ? 'Subagent completed ' : '子会话完成 ')
        : spawn
        ? (isEnglish ? 'Agent spawned ' : 'Agent 分配子会话 ')
        : sent
        ? (isEnglish ? 'Agent sent a message to ' : 'Agent 向 ')
        : (isEnglish ? 'Agent received a message from ' : 'Agent 收到 ');

    final heading = Row(
      spacing: DwoMetrics.shellChatRowGap,
      children: [
        Icon(
          subagent
              ? FLucideIcons.bot
              : sent
              ? FLucideIcons.send
              : FLucideIcons.messageCircle,
          size: DwoMetrics.shellChatIcon,
          color: color,
        ),
        Text(verb, style: DwoText.shellChatTool.copyWith(color: color)),
        Flexible(
          child: MouseRegion(
            cursor: open == null ? MouseCursor.defer : SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: open == null ? null : () => open(message.sessionId),
              child: Text(
                message.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DwoText.shellChatPath.copyWith(
                  color: color,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ),
        ),
        if (completed)
          _Chevron(expanded: false, color: color)
        else if (canExpand)
          _Chevron(expanded: _expanded, color: color),
      ],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: canExpand
              ? () => setState(() => _expanded = !_expanded)
              : null,
          child: heading,
        ),
        if (canExpand)
          _Collapse(
            expanded: _expanded,
            gap: DwoMetrics.shellChatItemGap,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 6,
              children: [
                if (settings.isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(
                        left:
                            DwoMetrics.shellChatThinkBar +
                            DwoMetrics.shellChatThinkGap,
                      ),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: dwo.rowFill,
                          borderRadius: BorderRadius.circular(5),
                        ),
                        child: Text(
                          settings,
                          style: DwoText.shellChatFoot.copyWith(
                            color: dwo.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (message.text.trim().isNotEmpty)
                  ChatThoughtViewport(
                    text: message.text,
                    running: false,
                    directory: directory,
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
