part of '../chat_body.dart';

typedef SearchSessionCallback = Future<ChatSessionSearchResult> Function(
  ChatSearchQuery query,
);

bool _needsHistoryImage(ShellAttachment item) =>
    item.kind == ShellAttachmentKind.image &&
    item.path == null &&
    (item.bytes == null || item.bytes!.isEmpty);

bool _turnNeedsHistoryImages(ShellChatTurn turn) {
  if (turn.detailLoaded) return false;
  if (turn.attachments.any(_needsHistoryImage)) return true;
  return turn.blocks.any(
    (block) =>
        block is ShellChatUserMessage &&
        block.attachments.any(_needsHistoryImage),
  );
}

/// 会话那一片工作区：上面是对话，下面是同一个 `Composer`（稿子 `Session Chat`
/// 的 `Chat Body` + `Composer Wrap`；空态那条输入条也是它）。
///
/// 对话超出可视区就滚 —— 稿子只有一轮、正好放得下，真实会话会长。
class ChatSurface extends ConsumerStatefulWidget {
  const ChatSurface({
    super.key,
    required this.conversation,
    this.turnIndex = const [],
    this.rawTurnIndex = const [],
    this.onLoadOlderSpine,
    this.onHydrateTurn,
    this.onSearchSession,
    this.onHistoryViewport,
    this.onEditMessage,
    this.onForkMessage,
    this.onOpenSession,
    this.workspace = false,
    this.readOnly = false,
    this.showComposer = true,
    this.showOverlays = true,
    this.mini = false,
  });

  final List<ShellChatTurn> conversation;
  final List<ShellChatTurnIndexItem> turnIndex;
  final List<ShellChatTurnIndexItem> rawTurnIndex;
  final LoadOlderSpineCallback? onLoadOlderSpine;
  final HydrateTurnCallback? onHydrateTurn;
  final SearchSessionCallback? onSearchSession;
  final ValueChanged<List<String>>? onHistoryViewport;
  final EditUserMessageCallback? onEditMessage;
  final ForkUserMessageCallback? onForkMessage;
  final OpenSessionCallback? onOpenSession;

  /// 分屏里只有当前聚焦的窗格显示输入条；其余窗格留出更多正文空间，
  /// 点一下窗格就会切过去。
  final bool workspace;
  final bool readOnly;
  final bool showComposer;

  /// Todo / 问卷这类会话浮层只在聚焦窗格里画，避免每个窗格重复一份。
  final bool showOverlays;

  /// 小窗保留会话本身与交互卡片，省略两侧导航和任务条。
  final bool mini;

  static const mobileContentWidth = .95;

  /// Match the phone's opaque header and safe areas exactly at both edges.
  static Color mobileBackground(BuildContext context) =>
      context.isDark ? context.dwo.surface : Colors.white;

  /// 诊断用：滚动/手势时间线回调（null 时零开销）。测试与
  /// `debug/scroll_trace.dart` 用它复现「思维流式输出时滑动被顶住」类问题。
  static void Function(String event, Map<String, Object?> data)? debugTrace;

  @override
  ConsumerState<ChatSurface> createState() => _ChatSurfaceState();
}

/// The list can grow between a downward flick reaching the end and ScrollEnd.
/// Remember that landing, but revoke it as soon as the reader turns back.
class _ChatTailGesture {
  ScrollDirection _direction = ScrollDirection.idle;
  bool _landed = false;

  void observe(ScrollNotification event) {
    if (event is UserScrollNotification &&
        event.direction != ScrollDirection.idle) {
      _direction = event.direction;
      _landed = false;
    }
    if (_direction == ScrollDirection.reverse &&
        event is ScrollUpdateNotification &&
        event.metrics.extentAfter <= 2) {
      _landed = true;
    }
  }

  bool end(ScrollMetrics metrics) {
    // Only a gesture towards newer content gets a one-line tolerance.
    final follow =
        _landed ||
        metrics.extentAfter <= (_direction == ScrollDirection.reverse ? 32 : 2);
    _direction = ScrollDirection.idle;
    _landed = false;
    return follow;
  }
}

class _ChatSurfaceState extends ConsumerState<ChatSurface>
    with SingleTickerProviderStateMixin {
  final _list = ListController();
  late final _scroll = ChatScrollController(listController: _list);
  bool _followTail = true;
  final _tailGesture = _ChatTailGesture();
  // Preserve tail-follow if a new prompt arrives between a click and pointer-up.
  bool _followAfterTap = false;
  int _navigation = 0;
  bool _navigating = false;
  bool _loadingOlder = false;
  bool _historyLoadQueued = false;
  final _attachmentHydrationRequests = <String>{};
  int _historyViewportRevision = 0;
  (int, int)? _olderSpineAttempt;
  bool _following = false;
  bool _userScrolling = false;
  bool _followQueued = false;
  bool _openingTail = true;

  int _openingRetries = 0;
  int _scrollIntent = 0;
  final _pointers = <int>{};
  final _todoHeight = ValueNotifier(0.0);
  double _measuredTodoHeight = 0;
  bool _todoMeasureQueued = false;

  /// 输入条那一块的实际占地（含底下那 10 的留白）—— 对话要能滚过它，
  /// Todo 条 / 问卷卡片 / 渐隐层都贴着它的上沿；初值是空着时的高度，
  /// 正文换成多行时跟着涨。
  late final ValueNotifier<double> _composerFootprint;
  double _measuredComposerFootprint = 0;
  bool _composerMeasureQueued = false;

  /// 鼠标在对话区里的位置（null = 不在）—— 左边那条信息条靠它“接应”。
  final _pointer = ValueNotifier<Offset?>(null);

  // ── 会话内搜索 ────────────────────────────────────────────────────────
  final _findController = TextEditingController();
  final _findFocus = FocusNode();
  final _trajectoryFindFocus = FocusNode();
  late final AnimationController _findAnimation = AnimationController(
    vsync: this,
    duration: DwoMetrics.shellPopupInDuration,
    reverseDuration: DwoMetrics.shellPopupOutDuration,
  );
  bool _findOpen = false;
  bool _trajectoryOpen = false;
  bool _trajectorySearch = false;
  bool _findBarVisible = false;
  ChatSearchQuery _searchQuery = const ChatSearchQuery();
  ChatSearchSnapshot _searchSnapshot = ChatSearchSnapshot.closed;
  ChatSessionSearchResult? _remoteSearchResult;
  ChatSearchQuery? _remoteSearchQuery;
  bool _searchLoading = false;
  int _searchRequestVersion = 0;
  Timer? _searchDebounce;
  final _activeMatchKey = GlobalKey(debugLabel: 'chat-active-search-match');
  final _activeCaret = ChatSearchActiveCaret();
  int _searchNavigation = 0;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleGlobalKey);
    _composerFootprint = ValueNotifier<double>(
      widget.showComposer
          ? DwoMetrics.shellComposerHeight + DwoMetrics.shellComposerWrapBottom
          : 0,
    );
    _queueFollow();
    // 打开一条会话：视野里可能已经摆着几行占位（重放只带回最近几轮）。
    // 首帧排一次，别等用户滚。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadVisibleHistory();
    });
  }

  @override
  void didUpdateWidget(covariant ChatSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.showComposer != widget.showComposer) {
      _composerFootprint.value = widget.showComposer
          ? DwoMetrics.shellComposerHeight + DwoMetrics.shellComposerWrapBottom
          : 0;
    }
    if (widget.conversation.length > oldWidget.conversation.length &&
        oldWidget.conversation.isNotEmpty &&
        !widget.conversation.last.completed &&
        widget.conversation.last.id != oldWidget.conversation.last.id) {
      _followTail = true;
    }
    if (_findOpen && oldWidget.conversation != widget.conversation) {
      _searchSnapshot = _computeSearchSnapshot(
        open: true,
        query: _searchQuery,
        preserveMatch: _searchSnapshot.activeMatch,
      );
      final hadRemoteGap = oldWidget.conversation.any(
        (t) => !t.loaded || (t.spineTruncated && !t.detailLoaded),
      );
      final hasRemoteGap = _needsRemoteSearch();
      if (hasRemoteGap &&
          (!hadRemoteGap || _remoteSearchQuery != _searchQuery) &&
          !_searchLoading) {
        _scheduleRemoteSearch(immediate: true, notify: false);
      }
    }
    if (_followTail) {
      _queueFollow();
    }
    // 新内容到了，视口里那几行如果还是占位（「正在加载历史消息」），
    // 立刻去要 —— 不能等用户滚一下才触发。
    _loadVisibleHistory();
  }

  void _pauseFollow([String reason = 'unspecified']) {
    if (reason != 'pointerDown') _followAfterTap = false;
    _scrollIntent++;
    _followTail = false;
    if (_openingTail && mounted) setState(() => _openingTail = false);
    ChatSurface.debugTrace?.call('follow.pause', {'reason': reason});
  }

  void _resumeAtBottom({bool scrollEnded = false}) {
    final wasFollowing = _followTail;
    if (_pointers.isEmpty &&
        !_navigating &&
        _scroll.hasClients &&
        (scrollEnded || !_scroll.position.isScrollingNotifier.value)) {
      _followTail = _tailGesture.end(_scroll.position);
      if (_followTail) _queueFollow();
    }
    if (wasFollowing != _followTail) {
      ChatSurface.debugTrace?.call('follow.resume', {
        'scrollEnded': scrollEnded,
        'after': _scroll.hasClients
            ? _scroll.position.extentAfter.toStringAsFixed(1)
            : '-',
        'followTail': _followTail,
      });
    }
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 ||
        _following ||
        !_scroll.hasClients ||
        Scrollable.maybeOf(notification.context!)?.position !=
            _scroll.position) {
      return false;
    }
    ChatSurface.debugTrace?.call('scroll', {
      'type': notification.runtimeType.toString(),
      'pixels': notification.metrics.pixels.toStringAsFixed(1),
      'after': notification.metrics.extentAfter.toStringAsFixed(1),
      'drag': switch (notification) {
        ScrollStartNotification(:final dragDetails) => dragDetails != null,
        ScrollUpdateNotification(:final dragDetails) => dragDetails != null,
        ScrollEndNotification(:final dragDetails) => dragDetails != null,
        _ => false,
      },
    });
    // Layout corrections and folding animations also start scroll activities.
    // Only a user gesture can revoke the sticky-bottom intent.
    _tailGesture.observe(notification);
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _userScrolling = true;
      _pauseFollow('dragStart');
      if (ref.read(mobileClientProvider)) {
        FocusManager.instance.primaryFocus?.unfocus();
      }
    }
    if ((notification is ScrollUpdateNotification ||
            notification is ScrollEndNotification) &&
        !_navigating &&
        (widget.onHistoryViewport != null ||
            widget.onLoadOlderSpine != null ||
            widget.onHydrateTurn != null)) {
      if (notification is ScrollUpdateNotification) {
        _historyViewportRevision++;
      }
      _loadVisibleHistory();
    }
    if (notification is UserScrollNotification &&
        notification.direction != ScrollDirection.idle) {
      _userScrolling = true;
      _pauseFollow('userScroll');
    }
    // ScrollEnd is dispatched before isScrollingNotifier flips back to false.
    if (notification is ScrollEndNotification) {
      if (_userScrolling) {
        _userScrolling = false;
        _resumeAtBottom(scrollEnded: true);
      } else if (_followTail) {
        _queueFollow();
      } else if (!_findOpen && notification.metrics.extentAfter <= 2) {
        // A programmatic return to the end emits no UserScrollNotification.
        _resumeAtBottom(scrollEnded: true);
      }
    }
    return false;
  }

  void _queueFollow() {
    if (!_followTail || _followQueued || _pointers.isNotEmpty || _navigating) {
      ChatSurface.debugTrace?.call('follow.skip', {
        'notFollowing': !_followTail,
        'queued': _followQueued,
        'pointers': _pointers.length,
        'navigating': _navigating,
      });
      return;
    }
    _followQueued = true;
    final intent = _scrollIntent;
    // Metrics notifications can arrive after the last frame of a drawer
    // animation. A post-frame callback alone won't request the next frame.
    WidgetsBinding.instance.ensureVisualUpdate();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _followQueued = false;
      // A wheel/rail/scrollbar gesture can start after this callback is queued.
      // Never cancel that gesture with jumpTo, even within the old 100px margin.
      if (!mounted ||
          !_scroll.hasClients ||
          !_followTail ||
          _navigating ||
          intent != _scrollIntent ||
          _pointers.isNotEmpty ||
          _scroll.position.isScrollingNotifier.value) {
        ChatSurface.debugTrace?.call('follow.cancel', {
          'intentChanged': intent != _scrollIntent,
          'notFollowing': !_followTail,
          'pointers': _pointers.length,
          'scrolling': _scroll.hasClients
              ? _scroll.position.isScrollingNotifier.value
              : false,
        });
        // 第一次定位还没完成就放弃 = 整页空白（见 [_openingRetries] 的注释）。
        // 只要用户没在动、意图也没变，就再等一帧接着试。
        if (mounted && intent != _scrollIntent && _followTail) {
          // A completed tap or drag resumed following while this older
          // callback was pending. Don't lose the newer request.
          _queueFollow();
        } else if (_openingTail &&
            _followTail &&
            _pointers.isEmpty &&
            intent == _scrollIntent &&
            _openingRetries < 30) {
          _openingRetries++;
          WidgetsBinding.instance.scheduleFrame();
          _queueFollow();
        } else if (_openingTail) {
          // 试够了还是没到位：宁可位置差一点，也不能一直把内容藏着。
          if (mounted) setState(() => _openingTail = false);
        }
        return;
      }
      _following = true;
      try {
        final from = _scroll.position.pixels;
        final atTail = _scroll.position.extentAfter <= 1;
        final lastLaidOut =
            widget.conversation.isEmpty ||
            _scroll.tagMap.containsKey(widget.conversation.length - 1);
        if (atTail && lastLaidOut) {
          if (_openingTail && widget.conversation.isNotEmpty) {
            setState(() => _openingTail = false);
            _loadVisibleHistory();
          }
          _openingRetries = 0;
          return;
        }
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
        ChatSurface.debugTrace?.call('follow.jump', {
          'from': from.toStringAsFixed(1),
          'to': _scroll.position.pixels.toStringAsFixed(1),
        });
      } finally {
        _following = false;
      }
      // Finish positioning before exposing the transcript. New dimensions from
      // lazy rows can require another correction after the first jump.
      if (_openingTail) {
        if (_openingRetries >= 30) {
          // A missing final row tag must not keep the transcript hidden.
          setState(() => _openingTail = false);
          return;
        }
        _openingRetries++;
        _queueFollow();
        WidgetsBinding.instance.scheduleFrame();
      }
    });
  }

  double? _turnOffset(int index) {
    final render = _scroll.tagMap[index]?.context.findRenderObject();
    if (render is! RenderBox || !render.attached || !render.hasSize) {
      return null;
    }
    return RenderAbstractViewport.maybeOf(render)
        ?.getOffsetToReveal(render, 0)
        .offset;
  }

  void _loadVisibleHistory() {
    if (_historyLoadQueued ||
        (widget.onHistoryViewport == null &&
            widget.onLoadOlderSpine == null &&
            widget.onHydrateTurn == null)) {
      return;
    }
    _historyLoadQueued = true;
    // A jump/drag notification can arrive before the lazy list has laid out
    // its destination. Coalesce the frame and inspect the resulting viewport.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _historyLoadQueued = false;
      if (mounted) _requestVisibleHistory();
    });
  }

  void _requestVisibleHistory() {
    // Before the initial jump, the sliver may briefly report row zero.
    // Do not treat that as a request to download the entire history.
    if ((_openingTail &&
            useOnDemandChat(
              ref.read(daemonConnectionProvider),
              mobile: ref.read(mobileClientProvider),
            )) ||
        _trajectoryOpen ||
        !_scroll.hasClients ||
        _navigating ||
        (widget.onHistoryViewport == null &&
            widget.onLoadOlderSpine == null &&
            widget.onHydrateTurn == null)) {
      return;
    }
    // The sliver has already resolved this range during layout. In particular,
    // don't walk every cached row and transform it to viewport coordinates.
    final range = _scroll.visibleRange;
    final visible = [
      if (range != null)
        for (
          var i = range.$1;
          i <= range.$2 && i < widget.conversation.length;
          i++
        )
          i,
    ];
    widget.onHistoryViewport?.call([
      for (final i in visible) ?widget.conversation[i].id,
    ]);
    final hydrate = widget.onHydrateTurn;
    if (hydrate != null) {
      for (final i in visible) {
        final turn = widget.conversation[i];
        final id = turn.id;
        if (id == null ||
            _attachmentHydrationRequests.contains(id) ||
            !_turnNeedsHistoryImages(turn)) {
          continue;
        }
        _attachmentHydrationRequests.add(id);
        unawaited(() async {
          try {
            await hydrate(id, extraTurnIds: turn.mergedTurnIds);
          } catch (_) {
            // A later viewport change may retry. Automatic image recovery must
            // not surface an unhandled asynchronous error or a toast storm.
            if (mounted) _attachmentHydrationRequests.remove(id);
          }
        }());
      }
    }
    final loadOlder = widget.onLoadOlderSpine;
    if (loadOlder == null || _loadingOlder || visible.isEmpty) return;
    final checkStart = math.max(0, visible.first - 5);
    final checkEnd = visible.last;
    var needsOlderSpine = false;
    for (var i = checkStart; i <= checkEnd; i++) {
      if (!widget.conversation[i].loaded) {
        needsOlderSpine = true;
        break;
      }
    }
    if (!needsOlderSpine) return;
    final unloadedCount = widget.conversation
        .where((turn) => !turn.loaded)
        .length;
    if (unloadedCount == 0) return;
    final revision = _historyViewportRevision;
    if (_olderSpineAttempt == (revision, unloadedCount)) return;
    _olderSpineAttempt = (revision, unloadedCount);
    _loadingOlder = true;
    unawaited(() async {
      try {
        await loadOlder();
        await WidgetsBinding.instance.endOfFrame;
      } catch (_) {
        if (mounted) {
          ref
              .read(toastProvider.notifier)
              .show(context.tr('历史消息加载失败，请重试'), isError: true);
        }
      } finally {
        if (mounted) {
          _loadingOlder = false;
          final nextUnloaded = widget.conversation
              .where((turn) => !turn.loaded)
              .length;
          if (revision != _historyViewportRevision ||
              nextUnloaded < unloadedCount) {
            _loadVisibleHistory();
            WidgetsBinding.instance.scheduleFrame();
          }
        }
      }
    }());
  }

  Future<void> _jumpToQuestion(int index) async {
    final count = widget.turnIndex.isEmpty
        ? widget.conversation.length
        : widget.turnIndex.length;
    if (index < 0 || index >= count) return;
    final id = widget.turnIndex.isEmpty
        ? widget.conversation[index].id
        : widget.turnIndex[index].id;
    final request = ++_navigation;
    _pauseFollow('jumpToTurn');
    _navigating = true;
    try {
      var existingIndex = id == null
          ? index
          : widget.conversation.indexWhere((turn) => turn.ownsTurnId(id));
      var alreadyLoaded =
          existingIndex >= 0 &&
          existingIndex < widget.conversation.length &&
          widget.conversation[existingIndex].loaded;
      if (id != null && !alreadyLoaded && widget.onLoadOlderSpine != null) {
        var prevUnloaded = widget.conversation
            .where((turn) => !turn.loaded)
            .length;
        while (mounted &&
            request == _navigation &&
            !alreadyLoaded &&
            prevUnloaded > 0) {
          await widget.onLoadOlderSpine!();
          if (!mounted || request != _navigation) return;
          final nextUnloaded = widget.conversation
              .where((turn) => !turn.loaded)
              .length;
          existingIndex = widget.conversation.indexWhere(
            (turn) => turn.ownsTurnId(id),
          );
          alreadyLoaded =
              existingIndex >= 0 &&
              existingIndex < widget.conversation.length &&
              widget.conversation[existingIndex].loaded;
          if (nextUnloaded >= prevUnloaded) break;
          prevUnloaded = nextUnloaded;
        }
      }
      if (!mounted || request != _navigation) return;
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || request != _navigation) return;
      final target = id == null
          ? index
          : widget.conversation.indexWhere((turn) => turn.ownsTurnId(id));
      if (target < 0) return;
      // Expanding a previously unloaded window changes lazy row estimates.
      // Recheck the actual target after layout before accepting the jump.
      for (var attempt = 0; attempt < 3; attempt++) {
        if (!_list.isAttached) return;
        _list.jumpToItem(
          index: target,
          scrollController: _scroll,
          alignment: 0,
        );
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || request != _navigation) return;
        final offset = _turnOffset(target);
        if (offset == null) continue;
        final desired = offset.clamp(
          _scroll.position.minScrollExtent,
          _scroll.position.maxScrollExtent,
        );
        if ((desired - _scroll.offset).abs() < 2) return;
      }
      throw StateError('Turn anchor did not reach the viewport');
    } catch (error) {
      ChatSurface.debugTrace?.call('navigation.error', {
        'error': error.toString(),
      });
      if (mounted) {
        ref
            .read(toastProvider.notifier)
            .show(context.tr('无法定位这条消息，请重试'), isError: true);
      }
    } finally {
      if (request == _navigation) {
        _navigating = false;
        if (mounted) _resumeAtBottom();
      }
    }
  }

  Future<void> _handleEditMessage({
    required String turnId,
    required String messageId,
    required String text,
    required List<ShellAttachment> attachments,
    required bool isCurrentTurn,
    required int laterTurnCount,
  }) async {
    final sessionId = _targetSessionId();
    if (sessionId == null) return;
    var confirmRewind = false;
    if (!isCurrentTurn) {
      final choice = await showEditRewindDialog(
        context,
        laterTurnCount: laterTurnCount,
        allowBranch: true,
      );
      if (!mounted || choice == null || _targetSessionId() != sessionId) return;
      if (choice == EditRewindChoice.branch) {
        await _forkMessage(sessionId, turnId, messageId);
        return;
      }
      confirmRewind = true;
    }
    var resolvedText = text;
    var resolvedAttachments = attachments;
    final owner = widget.conversation
        .where((turn) => turn.ownsTurnId(turnId))
        .firstOrNull;
    final needsAttachmentHydration = attachments.any(
      (item) =>
          item.isImage &&
          (item.bytes == null || item.bytes!.isEmpty) &&
          item.path == null,
    );
    final needsTextHydration =
        owner != null && !owner.detailLoaded && owner.spineTruncated;
    if ((needsAttachmentHydration || needsTextHydration) &&
        widget.onHydrateTurn != null) {
      try {
        await widget.onHydrateTurn!(
          owner?.id ?? turnId,
          extraTurnIds: owner?.mergedTurnIds ?? const [],
        );
      } catch (_) {}
      if (!mounted || _targetSessionId() != sessionId) return;
      final updated = widget.conversation
          .where((turn) => turn.ownsTurnId(turnId))
          .firstOrNull;
      if (updated != null) {
        if (updated.questionId == messageId) {
          resolvedText = updated.question ?? resolvedText;
          resolvedAttachments = updated.attachments;
        } else {
          for (final block in updated.blocks) {
            if (block is ShellChatUserMessage && block.id == messageId) {
              resolvedText = block.text;
              resolvedAttachments = block.attachments;
              break;
            }
          }
        }
      }
    }
    ref
        .read(composerProvider.notifier)
        .beginEdit(
          sessionId: sessionId,
          turnId: turnId,
          messageId: messageId,
          text: resolvedText,
          attachments: resolvedAttachments,
          confirmRewind: confirmRewind,
          laterTurnCount: laterTurnCount,
        );
  }

  Future<void> _handleForkMessage({
    required String turnId,
    required String messageId,
  }) async {
    final sessionId = _targetSessionId();
    if (sessionId == null) return;
    await _forkMessage(sessionId, turnId, messageId);
  }

  Future<void> _handleOpenSession(String sessionId) async {
    try {
      final opened = await ref
          .read(shellControllerProvider.notifier)
          .openSessionByIdAfterRefresh(sessionId);
      if (!opened && mounted) {
        ref
            .read(toastProvider.notifier)
            .show(context.tr('无法打开这条会话'), isError: true);
      }
    } catch (error) {
      if (mounted) {
        ref.read(toastProvider.notifier).show(error.toString(), isError: true);
      }
    }
  }

  /// 分屏里每个窗格都覆盖了 [composerTargetTabProvider]；编辑 / 分支必须
  /// 落在这一格的会话上，不能跟着全局 activeTab 跑到另一个窗格。
  String? _targetSessionId() {
    final shell = ref.read(shellControllerProvider);
    final target = ref.read(composerTargetTabProvider);
    final tab = shell.tabs.where((tab) => tab.id == target).firstOrNull;
    return tab?.sessionId ?? shell.activeTab?.sessionId;
  }

  Future<void> _forkMessage(
    String sessionId,
    String turnId,
    String messageId,
  ) async {
    try {
      final forked = await ref
          .read(chatRuntimeProvider.notifier)
          .forkAt(sessionId, turnId, messageId: messageId);
      if (!mounted) return;
      if (forked == null) {
        throw StateError(context.tr('分支创建失败'));
      }
      final opened = await ref
          .read(shellControllerProvider.notifier)
          .openSessionByIdAfterRefresh(forked);
      if (!mounted) return;
      if (!opened) throw StateError(context.tr('分支创建成功，但无法打开新会话'));
      ref.read(toastProvider.notifier).show(context.tr('已创建分支，请在新分支继续提问'));
    } catch (error) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(error.toString(), isError: true);
    }
  }

  void _measureTodo(Size size) {
    _measuredTodoHeight = size.height;
    if (_todoMeasureQueued || _todoHeight.value == size.height) return;
    _todoMeasureQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _todoMeasureQueued = false;
      if (mounted) _todoHeight.value = _measuredTodoHeight;
    });
  }

  void _measureComposer(Size size) {
    _measuredComposerFootprint = size.height;
    if (!widget.showComposer) return;
    if (_composerMeasureQueued || _composerFootprint.value == size.height) {
      return;
    }
    _composerMeasureQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _composerMeasureQueued = false;
      if (mounted && widget.showComposer) {
        _composerFootprint.value = _measuredComposerFootprint;
      }
    });
  }

  bool _canHandleFindShortcut() {
    if (!mounted ||
        widget.mini ||
        !widget.showOverlays ||
        ref.read(mobileClientProvider)) {
      return false;
    }
    if (ModalRoute.of(context)?.isCurrent == false) return false;
    final shell = ref.read(shellControllerProvider);
    if (shell.searchOpen || shell.dialog != null) return false;
    if (shell.nav != null || shell.settingsSection != null) return false;
    final targetTab = ref.read(composerTargetTabProvider);
    if (targetTab != null && shell.activeTabId != targetTab) return false;
    return true;
  }

  bool _handleGlobalKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final hardware = HardwareKeyboard.instance;
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    final isFindShortcut =
        event.logicalKey == LogicalKeyboardKey.keyF &&
        !hardware.isAltPressed &&
        (isMac
            ? hardware.isMetaPressed && !hardware.isControlPressed
            : hardware.isControlPressed && !hardware.isMetaPressed);
    if (isFindShortcut && _canHandleFindShortcut()) {
      final tabId = ref.read(shellControllerProvider).activeTabId;
      ref.read(chatFindRequestsProvider(tabId).notifier).open();
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape &&
        _trajectoryOpen &&
        _trajectorySearch &&
        _canHandleFindShortcut()) {
      setState(() => _trajectorySearch = false);
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape &&
        _findOpen &&
        _canHandleFindShortcut()) {
      _closeFindBar();
      return true;
    }
    return false;
  }

  bool _needsRemoteSearch() => widget.conversation.any(
    (turn) => !turn.loaded || (turn.spineTruncated && !turn.detailLoaded),
  );

  ChatSearchSnapshot _computeSearchSnapshot({
    required bool open,
    required ChatSearchQuery query,
    int preferredActiveIndex = 0,
    ChatSearchMatch? preserveMatch,
  }) => buildChatSearchSnapshot(
    open: open,
    query: query,
    conversation: widget.conversation,
    extractMarkdownSegments: extractChatMarkdownSearchSegments,
    remoteResult: _remoteSearchQuery == query ? _remoteSearchResult : null,
    rawTurnIndex: widget.rawTurnIndex.isNotEmpty
        ? widget.rawTurnIndex
        : widget.turnIndex,
    indexing: _searchLoading,
    preferredActiveIndex: preferredActiveIndex,
    preserveMatch: preserveMatch,
  );

  void _scheduleRemoteSearch({bool immediate = false, bool notify = true}) {
    _searchDebounce?.cancel();
    _searchDebounce = null;
    final searcher = widget.onSearchSession;
    final query = _searchQuery;
    final (_, localInvalidRegex) = query.compile();
    if (!_findOpen ||
        searcher == null ||
        !_needsRemoteSearch() ||
        query.isEmpty ||
        localInvalidRegex) {
      _searchRequestVersion++;
      if (_searchLoading) {
        if (notify) {
          setState(() {
            _searchLoading = false;
            _searchSnapshot = _computeSearchSnapshot(
              open: _findOpen,
              query: query,
              preserveMatch: _searchSnapshot.activeMatch,
            );
          });
        } else {
          _searchLoading = false;
          _searchSnapshot = _computeSearchSnapshot(
            open: _findOpen,
            query: query,
            preserveMatch: _searchSnapshot.activeMatch,
          );
        }
      }
      return;
    }

    final version = ++_searchRequestVersion;
    void markLoading() {
      _searchLoading = true;
      _searchSnapshot = _computeSearchSnapshot(
        open: _findOpen,
        query: query,
        preserveMatch: _searchSnapshot.activeMatch,
      );
    }

    if (notify) {
      setState(markLoading);
    } else {
      markLoading();
    }

    Future<void> runSearch() async {
      try {
        final result = await searcher(query);
        if (!mounted || version != _searchRequestVersion || !_findOpen) return;
        final prevActive = _searchSnapshot.activeMatch;
        _remoteSearchQuery = query;
        _remoteSearchResult = result;
        _searchLoading = false;
        final nextSnapshot = _computeSearchSnapshot(
          open: true,
          query: query,
          preserveMatch: prevActive,
        );
        setState(() {
          _searchSnapshot = nextSnapshot;
        });
        if (prevActive == null && nextSnapshot.activeMatch != null) {
          unawaited(_scrollToActiveMatch());
        }
      } catch (_) {
        if (!mounted || version != _searchRequestVersion) return;
        if (_searchLoading) {
          setState(() {
            _searchLoading = false;
            _searchSnapshot = _computeSearchSnapshot(
              open: _findOpen,
              query: _searchQuery,
              preserveMatch: _searchSnapshot.activeMatch,
            );
          });
        }
      }
    }

    if (immediate) {
      unawaited(runSearch());
    } else {
      _searchDebounce = Timer(const Duration(milliseconds: 120), () {
        _searchDebounce = null;
        if (!mounted || version != _searchRequestVersion || !_findOpen) return;
        unawaited(runSearch());
      });
    }
  }

  void _openFindBar() {
    _findOpen = true;
    _findBarVisible = true;
    final snapshot = _computeSearchSnapshot(
      open: true,
      query: _searchQuery,
      preferredActiveIndex: _searchSnapshot.activeIndex < 0
          ? 0
          : _searchSnapshot.activeIndex,
    );
    setState(() {
      _searchSnapshot = snapshot;
    });
    _scheduleRemoteSearch(immediate: true);
    _findAnimation.forward(from: _findAnimation.value == 0 ? 0 : null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_findOpen) return;
      _findFocus.requestFocus();
      if (_findController.text.isNotEmpty) {
        _findController.selection = TextSelection(
          baseOffset: 0,
          extentOffset: _findController.text.length,
        );
      }
    });
    if (snapshot.activeMatch != null) {
      unawaited(_scrollToActiveMatch());
    }
  }

  void _closeFindBar() {
    if (!_findOpen) return;
    _findFocus.unfocus();
    _activeCaret.reset();
    _searchNavigation++;
    _searchRequestVersion++;
    _searchDebounce?.cancel();
    _searchDebounce = null;
    setState(() {
      _findOpen = false;
      _searchLoading = false;
      _searchSnapshot = ChatSearchSnapshot.closed;
    });
    _findAnimation.reverse().whenComplete(() {
      if (mounted && !_findOpen) {
        setState(() => _findBarVisible = false);
      }
    });
  }

  void _toggleTrajectory() {
    _closeFindBar();
    FocusScope.of(context).unfocus();
    setState(() {
      _trajectoryOpen = !_trajectoryOpen;
      _trajectorySearch = false;
    });
    if (!_trajectoryOpen) _loadVisibleHistory();
  }

  void _updateSearchQuery(ChatSearchQuery next) {
    final textChanged = next.text != _searchQuery.text;
    _searchQuery = next;
    if (_remoteSearchQuery != next) {
      _remoteSearchResult = null;
      _remoteSearchQuery = null;
    }
    final snapshot = _computeSearchSnapshot(
      open: _findOpen,
      query: next,
      preferredActiveIndex: 0,
    );
    _activeCaret.reset();
    setState(() {
      _searchSnapshot = snapshot;
    });
    _scheduleRemoteSearch(immediate: !textChanged);
    if (snapshot.activeMatch != null) {
      unawaited(_scrollToActiveMatch());
    }
  }

  void _stepSearchMatch(int delta) {
    if (_searchSnapshot.matches.isEmpty) return;
    _activeCaret.reset();
    setState(() {
      _searchSnapshot = _searchSnapshot.withActiveIndex(
        _searchSnapshot.activeIndex + delta,
      );
    });
    unawaited(_scrollToActiveMatch());
  }

  RenderAbstractViewport? _findOuterViewport(RenderObject start) {
    RenderObject? node = start.parent;
    while (node != null) {
      if (node is RenderViewportBase && node.offset == _scroll.position) {
        return node;
      }
      node = node.parent;
    }
    return RenderAbstractViewport.maybeOf(start);
  }

  RenderParagraph? _findRenderParagraph(RenderObject root) {
    if (root is RenderParagraph) return root;
    RenderParagraph? found;
    void visit(RenderObject child) {
      if (found != null) return;
      if (child is RenderParagraph) {
        found = child;
        return;
      }
      child.visitChildren(visit);
    }

    root.visitChildren(visit);
    return found;
  }

  Future<void> _scrollToActiveMatch() async {
    final match = _searchSnapshot.activeMatch;
    if (match == null || !mounted) return;
    final request = ++_searchNavigation;
    _pauseFollow('searchMatch');

    // Wait for the setState frame that updated `_searchSnapshot` so
    // `_activeMatchKey` detaches from the previous match and attaches only if
    // the new target turn is already mounted.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || request != _searchNavigation) return;

    final turnId = match.turnId;
    var targetTurn = turnId == null
        ? match.turnIndex
        : widget.conversation.indexWhere((turn) => turn.ownsTurnId(turnId));
    if (targetTurn < 0) targetTurn = match.turnIndex;

    // If the matching turn is an unloaded history placeholder (>500-turn
    // session), page older Spine chunks until it mounts cleanly.
    if (targetTurn >= 0 &&
        targetTurn < widget.conversation.length &&
        !widget.conversation[targetTurn].loaded &&
        turnId != null &&
        widget.onLoadOlderSpine != null) {
      _navigating = true;
      try {
        var prevUnloaded = widget.conversation
            .where((turn) => !turn.loaded)
            .length;
        while (mounted && request == _searchNavigation && prevUnloaded > 0) {
          await widget.onLoadOlderSpine!();
          if (!mounted || request != _searchNavigation) return;
          final resolved = widget.conversation.indexWhere(
            (turn) => turn.ownsTurnId(turnId),
          );
          if (resolved >= 0 && widget.conversation[resolved].loaded) {
            targetTurn = resolved;
            break;
          }
          final nextUnloaded = widget.conversation
              .where((turn) => !turn.loaded)
              .length;
          if (nextUnloaded >= prevUnloaded) break;
          prevUnloaded = nextUnloaded;
        }
      } catch (_) {
        if (mounted && request == _searchNavigation) {
          ref
              .read(toastProvider.notifier)
              .show(context.tr('历史消息加载失败，请重试'), isError: true);
        }
        return;
      } finally {
        if (request == _searchNavigation) _navigating = false;
      }
      if (!mounted || request != _searchNavigation) return;
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || request != _searchNavigation) return;
      final resolved = widget.conversation.indexWhere(
        (turn) => turn.ownsTurnId(turnId),
      );
      if (resolved >= 0) targetTurn = resolved;
    }

    final currentMatch = _searchSnapshot.activeMatch ?? match;
    if (targetTurn >= 0 &&
        targetTurn < widget.conversation.length &&
        (currentMatch.inCompletedProcess || currentMatch.truncatedOverflow) &&
        !widget.conversation[targetTurn].detailLoaded &&
        widget.onHydrateTurn != null) {
      final owner = widget.conversation[targetTurn];
      final ownerId = owner.id ?? turnId;
      if (ownerId != null) {
        try {
          await widget.onHydrateTurn!(
            ownerId,
            extraTurnIds: owner.mergedTurnIds,
          );
        } catch (_) {}
        if (!mounted || request != _searchNavigation) return;
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || request != _searchNavigation) return;
      }
    }

    for (var attempt = 0; attempt < 3; attempt++) {
      if (_activeMatchKey.currentContext != null) break;
      if (targetTurn < 0 ||
          targetTurn >= widget.conversation.length ||
          !_list.isAttached) {
        break;
      }
      _list.jumpToItem(
        index: targetTurn,
        scrollController: _scroll,
        alignment: 0.25,
      );
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || request != _searchNavigation) return;
    }

    // One extra frame if auto-expanding `工作过程` / `_ToolGroup` just mounted
    // its children on the frame that brought the turn into view.
    if (_activeMatchKey.currentContext == null) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || request != _searchNavigation) return;
    }

    final anchorContext = _activeMatchKey.currentContext;
    if (anchorContext == null || !anchorContext.mounted) return;

    final render = anchorContext.findRenderObject();
    if (render is! RenderBox || !render.attached || !render.hasSize) return;

    // Reveal inside an inner vertical scrollable (e.g. expanded _ToolGroupScroll)
    // before positioning the outer chat scroll view.
    final innerScrollable = Scrollable.maybeOf(anchorContext);
    if (innerScrollable != null &&
        innerScrollable.position != _scroll.position &&
        innerScrollable.axisDirection != AxisDirection.right &&
        innerScrollable.axisDirection != AxisDirection.left) {
      await innerScrollable.position.ensureVisible(
        render,
        alignment: 0.35,
        duration: Duration.zero,
      );
      if (!mounted || request != _searchNavigation) return;
    }

    if (!_scroll.hasClients) return;
    final outerViewport = _findOuterViewport(render);
    if (outerViewport == null) return;

    var caretDy = 0.0;
    final paragraph = _findRenderParagraph(render);
    final charOffset = _activeCaret.charOffset;
    if (paragraph != null && charOffset != null) {
      final maxOffset = _activeCaret.plainLength ?? charOffset;
      final caret = paragraph.getOffsetForCaret(
        TextPosition(offset: charOffset.clamp(0, maxOffset)),
        Rect.zero,
      );
      caretDy = caret.dy;
      if (innerScrollable != null &&
          (innerScrollable.axisDirection == AxisDirection.right ||
              innerScrollable.axisDirection == AxisDirection.left)) {
        final hPos = innerScrollable.position;
        final targetX = (caret.dx - hPos.viewportDimension * 0.25).clamp(
          hPos.minScrollExtent,
          hPos.maxScrollExtent,
        );
        if ((targetX - hPos.pixels).abs() > 24) {
          hPos.jumpTo(targetX);
        }
      }
    }

    final reveal = outerViewport.getOffsetToReveal(render, 0).offset + caretDy;
    final viewportHeight = _scroll.position.viewportDimension;
    final topClearance = math.max(76.0, viewportHeight * 0.26);
    final desired = (reveal - topClearance).clamp(
      _scroll.position.minScrollExtent,
      _scroll.position.maxScrollExtent,
    );
    if ((desired - _scroll.offset).abs() < 2) return;
    if ((desired - _scroll.offset).abs() > viewportHeight * 1.5) {
      _scroll.jumpTo(desired);
    } else {
      await _scroll.animateTo(
        desired,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleGlobalKey);
    _searchDebounce?.cancel();
    _findAnimation.dispose();
    _findFocus.dispose();
    _trajectoryFindFocus.dispose();
    _findController.dispose();
    _pointer.dispose();
    _todoHeight.dispose();
    _composerFootprint.dispose();
    _list.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Widget _desktopScrollbar({required bool mobile, required Widget child}) {
    if (mobile) return child;
    return ChatScrollbar(
      controller: _scroll,
      onSeekStart: () {
        _pauseFollow('scrollbar');
        _navigation++;
        _navigating = false;
        _historyViewportRevision++;
      },
      onSeekEnd: () {
        _loadVisibleHistory();
        _resumeAtBottom();
      },
      child: child,
    );
  }

  bool _mobileScrollNotification(ScrollNotification event) {
    if (event.depth != 0 ||
        event.metrics.axis != Axis.vertical ||
        event.context == null ||
        !_scroll.hasClients ||
        Scrollable.maybeOf(event.context!)?.position != _scroll.position) {
      return false;
    }
    // The inner listener clears _userScrolling before ScrollEnd bubbles here.
    // Ignore jumps from streaming output so they cannot keep the thumb awake.
    return !_following &&
        !_openingTail &&
        (_userScrolling || event is ScrollEndNotification);
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = ref.watch(mobileClientProvider);
    final tracing = _trajectoryOpen && !isMobile;
    if (widget.showOverlays && !widget.mini) {
      final tabId =
          ref.watch(composerTargetTabProvider) ??
          ref.watch(shellControllerProvider.select((s) => s.activeTabId));
      if (tabId != null) {
        ref.listen(chatTurnRequestsProvider(tabId), (_, request) {
          final index = widget.conversation.indexWhere(
            (turn) => turn.ownsTurnId(request.$2),
          );
          if (index < 0) return;
          if (_trajectoryOpen) _toggleTrajectory();
          unawaited(_jumpToQuestion(index));
        });
      }
      ref.listen(chatFindRequestsProvider(tabId), (_, _) {
        if (tracing) {
          setState(() => _trajectorySearch = true);
          _trajectoryFindFocus.requestFocus();
        } else {
          _openFindBar();
        }
      });
    }
    final questionnaire = ref.watch(
      activeAcpSessionProvider.select(
        (session) => session?.questionnaires.values.firstOrNull,
      ),
    );
    final permission = ref.watch(
      activeAcpSessionProvider.select(
        (session) => session?.permissions.values.firstOrNull,
      ),
    );
    final chat = DwoChatFontScale(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 只隐藏正文，保留滚动位置。轨迹与正文共用下方的输入框。
          Visibility(
            visible: !tracing,
            maintainState: true,
            child: Listener(
              onPointerDown: (event) {
                if (_pointers.isEmpty) _followAfterTap = _followTail;
                _pointers.add(event.pointer);
                ChatSurface.debugTrace?.call('pointer.down', {
                  'id': event.pointer,
                  'kind': event.kind.name,
                  'pointers': _pointers.length,
                });
                _pauseFollow('pointerDown');
              },
              onPointerUp: (event) {
                _pointers.remove(event.pointer);
                ChatSurface.debugTrace?.call('pointer.up', {
                  'id': event.pointer,
                  'kind': event.kind.name,
                  'pointers': _pointers.length,
                });
                if (_pointers.isEmpty && _followAfterTap) {
                  _followAfterTap = false;
                  _followTail = true;
                  _queueFollow();
                } else {
                  _resumeAtBottom();
                }
              },
              onPointerCancel: (event) {
                _pointers.remove(event.pointer);
                _followAfterTap = false;
                ChatSurface.debugTrace?.call('pointer.cancel', {
                  'id': event.pointer,
                  'kind': event.kind.name,
                  'pointers': _pointers.length,
                });
                _resumeAtBottom();
              },
              onPointerSignal: (event) {
                if (event is PointerScrollEvent) {
                  ChatSurface.debugTrace?.call('wheel', {
                    'dx': event.scrollDelta.dx.toStringAsFixed(1),
                    'dy': event.scrollDelta.dy.toStringAsFixed(1),
                  });
                }
              },
              onPointerMove: (event) => ChatSurface.debugTrace?.call(
                'pointer.move',
                {
                  'id': event.pointer,
                  'kind': event.kind.name,
                  'delta':
                      '${event.delta.dx.toStringAsFixed(1)},${event.delta.dy.toStringAsFixed(1)}',
                },
              ),
              onPointerPanZoomStart: (event) => ChatSurface.debugTrace?.call(
                'panzoom.start',
                {'id': event.pointer},
              ),
              onPointerPanZoomUpdate: (event) => ChatSurface.debugTrace?.call(
                'panzoom.update',
                {
                  'id': event.pointer,
                  'pan':
                      '${event.pan.dx.toStringAsFixed(1)},${event.pan.dy.toStringAsFixed(1)}',
                  'delta':
                      '${event.panDelta.dx.toStringAsFixed(1)},${event.panDelta.dy.toStringAsFixed(1)}',
                },
              ),
              onPointerPanZoomEnd: (event) => ChatSurface.debugTrace?.call(
                'panzoom.end',
                {'id': event.pointer},
              ),
              child: NotificationListener<ScrollNotification>(
                onNotification: _onScroll,
                child: NotificationListener<ScrollMetricsNotification>(
                  onNotification: (event) {
                    if (event.depth == 0 &&
                        _scroll.hasClients &&
                        Scrollable.maybeOf(event.context)?.position ==
                            _scroll.position) {
                      ChatSurface.debugTrace?.call('metrics', {
                        'pixels': event.metrics.pixels.toStringAsFixed(1),
                        'max': event.metrics.maxScrollExtent.toStringAsFixed(1),
                      });
                      _queueFollow();
                    }
                    return false;
                  },
                  child: LayoutBuilder(
                    // 窄窗时信息条改「默认收起、凑近滑出」——这里拿工作区宽度定档。
                    builder: (context, constraints) => Stack(
                      children: [
                        Positioned.fill(
                          child: MouseRegion(
                            // 只是探鼠标，别抢消息自己的 hover。
                            opaque: false,
                            onExit: (_) => _pointer.value = null,
                            child: Listener(
                              behavior: HitTestBehavior.translucent,
                              // 记全局坐标（条子那边要拿它和真实矩形对，省得再换算）。
                              onPointerHover: (event) =>
                                  _pointer.value = event.position,
                              child: Stack(
                                children: [
                                  Positioned.fill(
                                    child: _desktopScrollbar(
                                      mobile: isMobile,
                                      child: ScrollConfiguration(
                                        behavior: ScrollConfiguration.of(
                                          context,
                                        ).copyWith(scrollbars: false),
                                        child: ValueListenableBuilder<double>(
                                          valueListenable: _composerFootprint,
                                          builder: (_, footprint, _) => ValueListenableBuilder<double>(
                                            valueListenable: _todoHeight,
                                            builder: (_, height, _) => Opacity(
                                              opacity: _openingTail ? 0 : 1,
                                              child: TickerMode(
                                                enabled: !_openingTail,
                                                child: ChatSearchScope(
                                                  snapshot: _searchSnapshot,
                                                  activeAnchorKey:
                                                      _activeMatchKey,
                                                  activeCaret: _activeCaret,
                                                  child: ChatBody(
                                                    readOnly: widget.readOnly,
                                                    positioningAtTail:
                                                        _openingTail,
                                                    conversation:
                                                        widget.conversation,
                                                    onHydrateTurn:
                                                        widget.onHydrateTurn,
                                                    onOpenSession:
                                                        widget.onOpenSession ??
                                                        _handleOpenSession,
                                                    onEditMessage:
                                                        widget.readOnly
                                                        ? null
                                                        : widget.onEditMessage ??
                                                              _handleEditMessage,
                                                    onForkMessage:
                                                        widget.readOnly
                                                        ? null
                                                        : widget.onForkMessage ??
                                                              _handleForkMessage,
                                                    controller: _scroll,
                                                    listController: _list,
                                                    bottomClearance:
                                                        footprint + height,
                                                    tailViewportHeight:
                                                        widget
                                                            .conversation
                                                            .isNotEmpty
                                                        ? math.max(
                                                            0.0,
                                                            constraints
                                                                    .maxHeight -
                                                                footprint -
                                                                height -
                                                                DwoMetrics
                                                                    .shellChatVerticalPadding
                                                                    .vertical,
                                                          )
                                                        : 0,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (isMobile)
                                    Positioned.fill(
                                      child: _MobileChatEdges(
                                        composer: _composerFootprint,
                                        todo: _todoHeight,
                                      ),
                                    ),
                                  // Todo 那两段**浮**在输入条顶沿（比输入条窄一圈、居中），
                                  // 不截断对话 —— 输入条是浮层，它们跟着它的顶边走。
                                  if (widget.showOverlays && !widget.mini)
                                    Positioned(
                                      bottom: 0,
                                      left: 0,
                                      right: 0,
                                      child: ValueListenableBuilder<double>(
                                        valueListenable: _composerFootprint,
                                        builder: (_, footprint, _) => Padding(
                                          padding: EdgeInsets.only(
                                            bottom: footprint,
                                          ),
                                          child: _MeasureChatSize(
                                            onSize: _measureTodo,
                                            child: Column(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                ShellTodoStrips(
                                                  showPlan: !widget.workspace,
                                                ),
                                                if (widget.workspace &&
                                                    widget.showComposer &&
                                                    !isMobile)
                                                  ChatSessionCapsule(
                                                    conversation:
                                                        widget.conversation,
                                                    inline: true,
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  // 批准卡片与问卷卡片**独立悬浮**在对话下沿（Todo 条之上，
                                  // 留有间隙，不与输入条粘连）：纯浮层，不占对话布局。
                                  if (widget.showOverlays &&
                                      (permission != null ||
                                          questionnaire != null))
                                    Positioned(
                                      bottom: 0,
                                      left: 0,
                                      right: 0,
                                      child: ValueListenableBuilder<double>(
                                        valueListenable: _composerFootprint,
                                        builder: (_, footprint, _) =>
                                            ValueListenableBuilder<double>(
                                              valueListenable: _todoHeight,
                                              builder: (context, todoHeight, _) => Padding(
                                                padding: EdgeInsets.only(
                                                  left: DwoMetrics
                                                      .shellComposerSideInset,
                                                  right: DwoMetrics
                                                      .shellComposerSideInset,
                                                  bottom:
                                                      footprint +
                                                      todoHeight +
                                                      DwoMetrics
                                                          .shellChatItemGap,
                                                ),
                                                child: Align(
                                                  alignment:
                                                      Alignment.bottomCenter,
                                                  child: ConstrainedBox(
                                                    constraints: BoxConstraints(
                                                      maxWidth: DwoMetrics
                                                          .shellChatColumnWidth,
                                                      maxHeight:
                                                          (constraints.maxHeight -
                                                                  footprint -
                                                                  todoHeight -
                                                                  DwoMetrics
                                                                      .shellChatItemGap -
                                                                  12)
                                                              .clamp(
                                                                160.0,
                                                                double.infinity,
                                                              ),
                                                    ),
                                                    child: dwoScrollView(
                                                      child: Column(
                                                        mainAxisSize:
                                                            MainAxisSize.min,
                                                        crossAxisAlignment:
                                                            CrossAxisAlignment
                                                                .stretch,
                                                        spacing: DwoMetrics
                                                            .shellChatItemGap,
                                                        children: [
                                                          if (permission !=
                                                              null)
                                                            ChatPermissionCard(
                                                              key: ValueKey(
                                                                'permission:${permission.id}',
                                                              ),
                                                              request:
                                                                  permission,
                                                            ),
                                                          if (questionnaire !=
                                                              null)
                                                            ChatQuestionnaireCard(
                                                              key: ValueKey(
                                                                'questionnaire:${questionnaire.id}',
                                                              ),
                                                              request:
                                                                  questionnaire,
                                                            ),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                      ),
                                    ),
                                  if (widget.showOverlays && _findBarVisible)
                                    Positioned(
                                      top: DwoMetrics.shellChatFindTopOffset,
                                      right:
                                          DwoMetrics.shellChatFindRightOffset,
                                      child: AnimatedChatFindBar(
                                        animation: _findAnimation,
                                        child: ChatFindBar(
                                          controller: _findController,
                                          focusNode: _findFocus,
                                          snapshot: _searchSnapshot,
                                          maxWidth: math.max(
                                            220.0,
                                            constraints.maxWidth -
                                                DwoMetrics
                                                    .shellChatFindRightOffset -
                                                12,
                                          ),
                                          onQueryChanged: (value) =>
                                              _updateSearchQuery(
                                                _searchQuery.copyWith(
                                                  text: value,
                                                ),
                                              ),
                                          onToggleCase: () =>
                                              _updateSearchQuery(
                                                _searchQuery.copyWith(
                                                  matchCase:
                                                      !_searchQuery.matchCase,
                                                ),
                                              ),
                                          onToggleWholeWord: () =>
                                              _updateSearchQuery(
                                                _searchQuery.copyWith(
                                                  wholeWord:
                                                      !_searchQuery.wholeWord,
                                                ),
                                              ),
                                          onToggleRegex: () =>
                                              _updateSearchQuery(
                                                _searchQuery.copyWith(
                                                  useRegex:
                                                      !_searchQuery.useRegex,
                                                ),
                                              ),
                                          onPrevious: () =>
                                              _stepSearchMatch(-1),
                                          onNext: () => _stepSearchMatch(1),
                                          onClose: _closeFindBar,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        // 对话左边那条信息条（一条消息一根，点了滚过去）—— 贴在工作区
                        // 左边的空边上，不动对话列自己的居中。移动端隐藏以腾出触控空间。
                        if (!isMobile && !widget.mini)
                          Positioned(
                            left: DwoMetrics.shellChatRailInset,
                            top: 0,
                            bottom: 0,
                            width: DwoMetrics.shellChatRailWidth,
                            child: ShellChatRail(
                              conversation: widget.conversation,
                              turnIndex: widget.turnIndex,
                              controller: _scroll,
                              pointer: _pointer,
                              onSelect: _jumpToQuestion,
                              overlayMode:
                                  constraints.maxWidth <
                                  DwoMetrics.shellChatRailOverlayBelow,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (tracing)
            ValueListenableBuilder<double>(
              valueListenable: _composerFootprint,
              builder: (_, footprint, _) => _TrajectoryPage(
                conversation: widget.conversation,
                turnIndex: widget.turnIndex,
                onLoadOlderSpine: widget.onLoadOlderSpine,
                onHydrateTurn: widget.onHydrateTurn,
                onHistoryViewport: widget.onHistoryViewport,
                search: _trajectorySearch,
                searchFocus: _trajectoryFindFocus,
                closeSearch: () => setState(() => _trajectorySearch = false),
                composerFootprint: footprint,
              ),
            ),
          // 输入条那一条线往下的**渐隐**：对话滚到输入条底下、以及输入条和
          // 状态栏之间那条缝里，正文一路淡回底色（白 / 黑）。
          //
          // 只盖**正文那一列**的宽度 —— 右边那根滚动条在列外，不会被淡掉
          // （模糊也不在这层：输入条本身是实底，见 `ShellComposer`）。
          if (!isMobile && widget.showComposer && !tracing)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: ValueListenableBuilder<double>(
                valueListenable: _composerFootprint,
                builder: (_, footprint, _) => IgnorePointer(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: DwoMetrics.shellComposerSideInset,
                    ),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: DwoMetrics.shellChatColumnWidth,
                        ),
                        child: SizedBox(
                          height: footprint,
                          width: double.infinity,
                          child: _ComposerFade(zone: footprint),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          // 输入条本身**浮**在最上面：贴着对话区底边、底下让出那 10 的留白。
          if (widget.showComposer)
            Positioned(
              key: const ValueKey('chat-shared-composer'),
              left: 0,
              right: 0,
              bottom: 0,
              child: _MeasureChatSize(
                onSize: _measureComposer,
                child: const ShellComposerWrap(),
              ),
            ),
        ],
      ),
    );
    if (isMobile) {
      // Keep the thumb on the viewport edge, outside the content gutters.
      return RawScrollbar(
        controller: _scroll,
        notificationPredicate: _mobileScrollNotification,
        scrollbarOrientation: ScrollbarOrientation.right,
        interactive: false,
        thumbVisibility: false,
        padding: EdgeInsets.zero,
        thickness: 3,
        radius: const Radius.circular(2),
        crossAxisMargin: 2,
        mainAxisMargin: 4,
        thumbColor: context.dwo.textSecondary.withValues(alpha: .54),
        timeToFade: const Duration(milliseconds: 350),
        fadeDuration: const Duration(milliseconds: 160),
        child: FractionallySizedBox(
          widthFactor: ChatSurface.mobileContentWidth,
          child: chat,
        ),
      );
    }
    final trajectoryButton = _TrajectoryButton(
      active: tracing,
      onPressed: _toggleTrajectory,
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        chat,
        if (widget.showOverlays && !widget.mini && !widget.workspace)
          Positioned(
            top: DwoMetrics.shellChatFindTopOffset,
            right: 12,
            child: ChatSessionCapsule(
              conversation: widget.conversation,
              above: trajectoryButton,
            ),
          ),
      ],
    );
  }
}

/// Fade only the transcript, below the search, todo and permission controls.
/// The phone's model and permission toolbar extends below the text field, so
/// its entire footprint, including the margins, needs an opaque background.
class _MobileChatEdges extends StatelessWidget {
  const _MobileChatEdges({required this.composer, required this.todo});

  final ValueNotifier<double> composer;
  final ValueNotifier<double> todo;

  @override
  Widget build(BuildContext context) {
    final surface = ChatSurface.mobileBackground(context);
    BoxDecoration fade({required bool top}) => BoxDecoration(
      gradient: LinearGradient(
        begin: top ? Alignment.topCenter : Alignment.bottomCenter,
        end: top ? Alignment.bottomCenter : Alignment.topCenter,
        colors: [
          surface,
          surface.withValues(alpha: .83),
          surface.withValues(alpha: .17),
          surface.withValues(alpha: 0),
        ],
        stops: const [0, .25, .75, 1],
      ),
    );
    return IgnorePointer(
      child: Stack(
        children: [
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: DwoMetrics.shellChatVerticalPadding.top,
            child: DecoratedBox(
              key: const ValueKey('mobile-chat-top-fade'),
              decoration: fade(top: true),
            ),
          ),
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: ListenableBuilder(
              listenable: Listenable.merge([composer, todo]),
              builder: (context, child) => Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  child!,
                  SizedBox(
                    height: composer.value + todo.value,
                    child: ColoredBox(
                      key: const ValueKey('mobile-chat-toolbar-backdrop'),
                      color: surface,
                    ),
                  ),
                ],
              ),
              child: SizedBox(
                height: 28,
                child: DecoratedBox(
                  key: const ValueKey('mobile-chat-bottom-fade'),
                  decoration: fade(top: false),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
