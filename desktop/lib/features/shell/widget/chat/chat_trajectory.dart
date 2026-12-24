part of '../chat_body.dart';

class _TrajectoryButton extends StatelessWidget {
  const _TrajectoryButton({required this.active, required this.onPressed});

  final bool active;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final label = active ? context.tr('返回会话') : context.tr('会话轨迹');
    return ChatTooltip(
      message: label,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: active ? dwo.accent.withValues(alpha: .12) : null,
          shape: BoxShape.circle,
        ),
        child: DwoIconButton(
          key: const ValueKey('chat-trajectory-toggle'),
          icon: FLucideIcons.route,
          size: DwoMetrics.shellChatCapsuleButton,
          iconSize: DwoMetrics.shellChatCapsuleButtonIcon,
          radius: DwoMetrics.shellChatCapsuleButton / 2,
          color: active ? dwo.accent : dwo.textSecondary,
          variant: DwoIconButtonVariant.plain,
          semanticLabel: label,
          onPressed: onPressed,
        ),
      ),
    );
  }
}

class _TrajectoryPage extends StatefulWidget {
  const _TrajectoryPage({
    this.workspaceTab,
    required this.conversation,
    required this.turnIndex,
    required this.onLoadOlderSpine,
    required this.onHydrateTurn,
    required this.onHistoryViewport,
    required this.search,
    required this.searchFocus,
    required this.closeSearch,
    required this.composerFootprint,
  });

  final ShellTab? workspaceTab;
  final List<ShellChatTurn> conversation;
  final List<ShellChatTurnIndexItem> turnIndex;
  final LoadOlderSpineCallback? onLoadOlderSpine;
  final HydrateTurnCallback? onHydrateTurn;
  final ValueChanged<List<String>>? onHistoryViewport;
  final bool search;
  final FocusNode searchFocus;
  final VoidCallback closeSearch;
  final double composerFootprint;

  @override
  State<_TrajectoryPage> createState() => _TrajectoryPageState();
}

class _TrajectoryPageState extends State<_TrajectoryPage> {
  final _scroll = ScrollController();
  static const _minHeight = 144.0;
  static const _autoLimit = 504.0;
  static const _minPreviewHeight = 276.0;
  double get _fadeHeight => widget.workspaceTab != null
      ? 0
      : math.max(
          widget.composerFootprint,
          DwoMetrics.shellComposerHeight + DwoMetrics.shellComposerWrapBottom,
        );
  // Leave the status and resize handle above the composer shadow. The fade
  // itself still starts at the composer's top edge.
  double get _bottomClearance => widget.workspaceTab != null
      ? DwoMetrics.shellChatGap
      : _fadeHeight +
            (widget.composerFootprint > 0 ? DwoMetrics.shellChatGap : 0);
  static const _foldedHeight = 46.0;
  static const _olderHeight = 48.0;
  static const _railInset = 44.0;
  final _pointer = ValueNotifier<Offset?>(null);
  final _cache = <int, List<TrajectorySection>>{};
  final _autoHeights = <int, double>{};
  final _manualHeights = <String, double>{};
  late TrajectoryThreads _threads;
  final _folds = <(String, String), bool>{};
  final _previews = <String, _TrajectorySelection>{};
  late List<int> _railIndices;
  double _listTop = 0;
  int _navigation = 0;
  int? _selectedPosition;
  final _hydrating = <String>{};
  final _requested = <String>{};
  String _searchText = '';
  String get _query => _searchText.trim().toLowerCase();
  bool _loading = false;
  bool _queued = false;
  bool _jumpToTail = true;
  late List<int> _indices;
  late List<double> _offsets;
  late Map<String, ShellChatTurnIndexItem> _byId;

  @override
  void initState() {
    super.initState();
    _threads = TrajectoryThreads(widget.conversation);
    _scroll.addListener(_onScroll);
  }

  @override
  void didUpdateWidget(_TrajectoryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 多行草稿、附件和新消息只在原本就位于末尾时带动轨迹滚动。
    if ((oldWidget.composerFootprint != widget.composerFootprint ||
            oldWidget.conversation.length != widget.conversation.length) &&
        _scroll.hasClients &&
        _scroll.position.extentAfter < 1) {
      _jumpToTail = true;
    }
    if (oldWidget.conversation != widget.conversation) {
      _threads = TrajectoryThreads(widget.conversation);
      _cache.clear();
      _autoHeights.clear();
    }
    if (oldWidget.search && !widget.search) {
      _cancelNavigation();
      _searchText = '';
    }
  }

  @override
  void dispose() {
    _pointer.dispose();
    _scroll.dispose();
    super.dispose();
  }

  List<TrajectorySection> _sections(int index) {
    final turn = widget.conversation[index];
    final start = _byId[turn.id]?.startedAtMs;
    final cached = _cache[index];
    if (cached != null &&
        cached.first.startedAtMs == (turn.startedAtMs ?? start)) {
      return cached;
    }
    return _cache[index] = trajectorySections(
      turn,
      indexedStart: start,
      index: index,
      threads: _threads,
      includeEdits: widget.workspaceTab != null,
    );
  }

  void _onScroll() {
    _selectedPosition = null;
    _queueViewport();
  }

  // Estimate from the history spine only. Measuring every off-screen turn
  // must not load terminal output, merge diffs or parse Markdown.
  double _overviewHeight(int index) {
    final turn = widget.conversation[index];
    final files = <String>{};
    var steps = turn.backgroundRuns.length;
    var steers = 0;
    for (final block in turn.blocks) {
      if (block is ShellChatParagraph) {
        if (block.text.isNotEmpty) steps++;
      } else if (block is ShellChatUserMessage && block.labelSource == null) {
        steers++;
      } else if (block is ShellChatToolGroup) {
        for (final tool in block.tools) {
          if (tool is ShellChatStep && tool is! ShellChatEdit) steps++;
          if (tool is ShellChatEdit && !tool.failed && tool.path.isNotEmpty) {
            files.add(_changeTarget(tool.path));
          }
          if (steps >= 14 || files.length >= 13) return _autoLimit;
        }
      }
    }

    // Each thread has a header and a separately scrolling message viewport.
    final threads = <String, double>{};
    for (final message in _threads.messagesFor(index)) {
      final id = message.sessionId.isEmpty ? message.title : message.sessionId;
      final long = message.text.length > 36 || message.text.contains('\n');
      threads[id] = math.min(168, (threads[id] ?? 0) + (long ? 100 : 46));
    }
    final messages = threads.values.fold(0.0, (sum, h) => sum + 48 + h);
    final process = steps * _ChatPreviewRow.height + steers * 46.0;
    final changes = files.isEmpty
        ? 0.0
        : _TurnChanges.headerExtent + files.length * _ChatPreviewRow.height;
    final body = math.max(process, math.max(changes, messages));
    return (body + 84).clamp(_minHeight, _autoLimit);
  }

  bool _folded(int index) {
    final id = trajectoryTurnId(widget.conversation[index], index);
    return _folds[(_query, id)] ??
        (widget.workspaceTab != null &&
            _query.isEmpty &&
            index != widget.conversation.length - 1);
  }

  double _turnHeight(int index) {
    final id = trajectoryTurnId(widget.conversation[index], index);
    if (_folded(index)) return _foldedHeight;
    if (widget.workspaceTab != null) return 316;
    final manual = _manualHeights[id];
    if (_previews.containsKey(id)) {
      return math.max(_minPreviewHeight, manual ?? _autoLimit);
    }
    return manual ??
        _autoHeights.putIfAbsent(index, () => _overviewHeight(index));
  }

  void _resize(int index, double? delta) {
    final id = trajectoryTurnId(widget.conversation[index], index);
    setState(() {
      if (delta == null) {
        _manualHeights.remove(id);
      } else {
        final min = _previews.containsKey(id) ? _minPreviewHeight : _minHeight;
        _manualHeights[id] = math.max(min, _turnHeight(index) + delta);
      }
    });
  }

  // The list, history loader and rail must all use the same turn boundaries.
  double _height(int row) => _offsets[row + 1] - _offsets[row];

  int _rowAt(double offset) {
    var low = 0;
    var high = _indices.length;
    while (low + 1 < high) {
      final middle = (low + high) ~/ 2;
      if (_offsets[middle] <= offset) {
        low = middle;
      } else {
        high = middle;
      }
    }
    return low;
  }

  int _activeTick() {
    if (_indices.isEmpty) return 0;
    final position = _scroll.position;
    final top = position.pixels - _listTop;
    final first = _rowAt(top);
    final row =
        _selectedPosition ??
        (position.extentAfter < 1
            ? _indices.length - 1
            : top >= _offsets[first] + _height(first) / 2
            ? first + 1
            : first);
    final current = row.clamp(0, _indices.length - 1);
    return _railIndices == _indices ? current : _indices[current];
  }

  (int, int)? _lastWindow;

  void _queueViewport() {
    if (_queued) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!mounted || !_scroll.hasClients || _indices.isEmpty) return;
      final position = _scroll.position;
      if (_jumpToTail) {
        _jumpToTail = false;
        if (_query.isEmpty) _scroll.jumpTo(position.maxScrollExtent);
      }
      final top = position.pixels - _listTop;
      final bottom = top + position.viewportDimension;
      final first = _rowAt(top);
      var end = first;
      while (end < _indices.length && _offsets[end] < bottom) {
        end++;
      }
      if (_lastWindow == (first, end)) return;
      _lastWindow = (first, end);
      final visible = _indices
          .getRange(first, end)
          .where((i) => !_folded(i))
          .toSet();
      final sources = {for (final index in visible) ..._threads.sources(index)};
      final protected = {...visible, ...sources};
      widget.onHistoryViewport?.call([
        for (final index in protected) ?widget.conversation[index].id,
      ]);
      _requested.retainAll({
        for (final index in protected) ?widget.conversation[index].id,
      });
      for (final index in protected) {
        final turn = widget.conversation[index];
        if ((turn.spineTruncated || sources.contains(index)) &&
            !turn.detailLoaded &&
            turn.id != null &&
            _requested.add(turn.id!)) {
          unawaited(_hydrate(turn));
        }
      }
    });
  }

  Future<void> _hydrate(ShellChatTurn turn) async {
    final id = turn.id;
    final callback = widget.onHydrateTurn;
    if (id == null ||
        callback == null ||
        turn.detailLoaded ||
        !_hydrating.add(id)) {
      return;
    }
    setState(() {});
    try {
      await callback(id, extraTurnIds: turn.mergedTurnIds);
    } catch (_) {
      if (mounted) _historyError();
    } finally {
      if (mounted) setState(() => _hydrating.remove(id));
    }
  }

  void _historyError() {
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(context.tr('历史消息加载失败，请重试'))));
  }

  void _jump(int position) {
    if (!_scroll.hasClients || position < 0 || position >= _indices.length) {
      return;
    }
    final target = _listTop + _offsets[position];
    _scroll.jumpTo(math.min(target, _scroll.position.maxScrollExtent));
    // Several of the last turns can share the same clamped scroll offset.
    setState(() => _selectedPosition = position);
  }

  // Expanding a short turn near the bottom would otherwise leave the output
  // and its resize handle below the viewport. Only move as far as needed.
  void _revealPreview(String id) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || !_previews.containsKey(id)) return;
      final row = _indices.indexWhere(
        (i) => trajectoryTurnId(widget.conversation[i], i) == id,
      );
      if (row < 0) return;
      final position = _scroll.position;
      final top = _listTop + _offsets[row];
      final bottom = _listTop + _offsets[row + 1] + _bottomClearance;
      final target = math.min(top, bottom - position.viewportDimension);
      if (target > position.pixels) {
        _scroll.jumpTo(math.min(target, position.maxScrollExtent));
      }
    });
  }

  void _select(int tick) {
    final index = _railIndices[tick];
    final turn = widget.conversation[index];
    if (turn.loaded) {
      _cancelNavigation();
      _jump(_indices.indexOf(index));
    } else if (turn.id case final id?) {
      unawaited(_older(target: id));
    }
  }

  Future<void> _older({String? target}) async {
    final request = ++_navigation;
    final first = widget.conversation
        .where((turn) => turn.loaded)
        .firstOrNull
        ?.id;
    setState(() => _loading = true);
    try {
      var remaining = widget.conversation.where((turn) => !turn.loaded).length;
      while (remaining > 0) {
        await widget.onLoadOlderSpine!();
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || request != _navigation) return;
        if (target == null) {
          final index = _indices.indexWhere(
            (i) => widget.conversation[i].id == first,
          );
          _jump(math.max(0, index - 1));
          return;
        }
        final position = _indices.indexWhere(
          (i) => widget.conversation[i].ownsTurnId(target),
        );
        if (position >= 0) {
          if (widget.conversation[_indices[position]].loaded) {
            _jump(position);
            return;
          }
        }
        final next = widget.conversation.where((turn) => !turn.loaded).length;
        if (next >= remaining) break;
        remaining = next;
      }
      if (target != null) _historyError();
    } catch (_) {
      if (mounted && request == _navigation) _historyError();
    } finally {
      if (mounted && request == _navigation) setState(() => _loading = false);
    }
  }

  void _cancelNavigation() {
    _navigation++;
    _loading = false;
    _selectedPosition = null;
  }

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, size) => _page(context, size.maxWidth));

  Widget _page(BuildContext context, double width) {
    final dwo = context.dwo;
    // Keep the scrollbar and quick navigation at the pane edges. Only the
    // search field and timeline share the centered, three-column width.
    final margin = (width - DwoMetrics.shellTrajectoryMaxWidth) / 2;
    final left = widget.workspaceTab != null
        ? 12.0
        : math.max(_railInset, margin);
    final right = widget.workspaceTab != null ? 12.0 : math.max(70.0, margin);
    _byId = {for (final item in widget.turnIndex) item.id: item};
    final turns = widget.conversation;
    final query = _query;
    _indices = [];
    _offsets = [0];
    for (var i = 0; i < turns.length; i++) {
      if (!turns[i].loaded) continue;
      if (query.isNotEmpty && !_sections(i).any((s) => s.matches(query))) {
        continue;
      }
      _indices.add(i);
      _offsets.add(_offsets.last + _turnHeight(i));
    }
    final older =
        widget.onLoadOlderSpine != null && turns.any((turn) => !turn.loaded);
    const top = 22.0;
    _listTop = top + (older ? _olderHeight : 0);
    _railIndices = older && _query.isEmpty
        ? List.generate(turns.length, (i) => i)
        : _indices;
    _lastWindow = null;
    _queueViewport();
    return Column(
      key: const ValueKey('chat-trajectory-page'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.search)
          Padding(
            padding: EdgeInsets.fromLTRB(left, 12, right, 0),
            child: Row(
              spacing: 4,
              children: [
                Expanded(
                  child: DwoSearchField(
                    width: null,
                    focusNode: widget.searchFocus,
                    value: _searchText,
                    hint: context.tr(
                      widget.workspaceTab == null ? '搜索轨迹' : '搜索轮次',
                    ),
                    onChanged: (value) {
                      _cancelNavigation();
                      setState(() => _searchText = value);
                      if (_scroll.hasClients) _scroll.jumpTo(0);
                    },
                  ),
                ),
                _action(context, FLucideIcons.x, '关闭', widget.closeSearch),
              ],
            ),
          ),
        Expanded(
          child: MouseRegion(
            onExit: (_) => _pointer.value = null,
            onHover: (event) => _pointer.value =
                event.localPosition.dx <= _railInset ? event.position : null,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Scrollbar(
                  controller: _scroll,
                  child: CustomScrollView(
                    controller: _scroll,
                    slivers: [
                      if (older)
                        SliverToBoxAdapter(
                          child: SizedBox(
                            height: _olderHeight,
                            child: Center(
                              child: DwoButton(
                                size: DwoButtonSize.compact,
                                onPressed: _loading ? null : _older,
                                label: _loading
                                    ? context.tr('正在加载历史消息')
                                    : context.tr('加载更早的轨迹'),
                              ),
                            ),
                          ),
                        ),
                      if (_indices.isEmpty)
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: Center(
                            child: Text(
                              _query.isEmpty
                                  ? context.tr('暂无会话轨迹')
                                  : context.tr('无结果'),
                              style: DwoText.shellChatTool.copyWith(
                                color: dwo.textSecondary,
                              ),
                            ),
                          ),
                        )
                      else
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            left,
                            top,
                            right,
                            _bottomClearance,
                          ),
                          sliver: DwoExtentSliver(
                            offsets: _offsets,
                            itemBuilder: (_, position) =>
                                _turn(_indices[position]),
                          ),
                        ),
                    ],
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: _fadeHeight,
                  child: IgnorePointer(child: _ComposerFade(zone: _fadeHeight)),
                ),
                if (widget.workspaceTab == null && _railIndices.length > 1)
                  Positioned(
                    left: 6,
                    top: 0,
                    bottom: 0,
                    width: DwoMetrics.shellChatRailWidth,
                    child: ShellChatRail(
                      key: const ValueKey('trajectory-rail'),
                      conversation: [for (final i in _railIndices) turns[i]],
                      turnIndex: [
                        for (final i in _railIndices)
                          _byId[turns[i].id] ??
                              ShellChatTurnIndexItem(
                                id: turns[i].id ?? 'turn-$i',
                                startedAtMs: turns[i].startedAtMs ?? 0,
                                userPreview: turns[i].question,
                              ),
                      ],
                      controller: _scroll,
                      overlayMode: true,
                      activeIndex: _activeTick,
                      pointer: _pointer,
                      onSelect: _select,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _turn(int index) {
    final turn = widget.conversation[index];
    final sections = _sections(index);
    final id = sections.first.id;
    return _TrajectoryTurn(
      workspaceTab: widget.workspaceTab,
      key: ValueKey('trajectory-turn:$id'),
      turn: turn,
      startedAtMs: sections.first.startedAtMs,
      sections: _query.isEmpty
          ? sections
          : sections.where((s) => s.matches(_query)).toList(),
      number: index + 1,
      last: index == widget.conversation.length - 1 && _query.isEmpty,
      collapsed: _folded(index),
      loading:
          _hydrating.contains(turn.id) ||
          _threads
              .sources(index)
              .any(
                (source) => _hydrating.contains(widget.conversation[source].id),
              ),
      preview: _previews[id],
      onResize: (delta) => _resize(index, delta),
      onFold: () => setState(() {
        _selectedPosition = null;
        _folds[(_query, id)] = !_folded(index);
      }),
      onPreview: (selection) {
        final before = _turnHeight(index);
        final close = selection == null || selection == _previews[id];
        setState(() {
          if (close) {
            _previews.remove(id);
          } else {
            _previews[id] = selection;
          }
        });
        if (!close) {
          if (_turnHeight(index) > before) _revealPreview(id);
          unawaited(_hydrate(turn));
        }
      },
    );
  }
}

String _trajectoryTime(int? ms) {
  if (ms == null || ms <= 0) return '—';
  final local = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(local.hour)}:${two(local.minute)}';
}

enum _TrajectoryKind { process, change, artifact }

enum _TrajectoryStatus {
  working,
  compacting,
  approval,
  question,
  paused,
  failed,
  completed;

  bool get ended => this == paused || this == failed || this == completed;
}

typedef _TrajectorySelection = ({_TrajectoryKind kind, String id});

class _TrajectoryTurn extends ConsumerStatefulWidget {
  const _TrajectoryTurn({
    this.workspaceTab,
    super.key,
    required this.turn,
    required this.startedAtMs,
    required this.sections,
    required this.number,
    required this.last,
    required this.collapsed,
    required this.loading,
    required this.preview,
    required this.onResize,
    required this.onFold,
    required this.onPreview,
  });

  final ShellTab? workspaceTab;
  final ShellChatTurn turn;
  // A search may only show a later steer. Keep the whole turn's start time.
  final int? startedAtMs;
  final List<TrajectorySection> sections;
  final int number;
  final bool last;
  final bool collapsed;
  final bool loading;
  final _TrajectorySelection? preview;
  final ValueChanged<double?> onResize;
  final VoidCallback onFold;
  final ValueChanged<_TrajectorySelection?> onPreview;

  @override
  ConsumerState<_TrajectoryTurn> createState() => _TrajectoryTurnState();
}

class _TrajectoryTurnState extends ConsumerState<_TrajectoryTurn> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final turn = widget.turn;
    final first = widget.sections.first;
    if (widget.collapsed) {
      return _frame(
        context,
        Align(
          alignment: Alignment.topLeft,
          child: LayoutBuilder(
            builder: (_, size) => _header(context, size.maxWidth),
          ),
        ),
      );
    }
    final preview = widget.preview;
    final steps = <_TrajectoryStep>[];
    final threads = <Widget>[];
    Widget? detail;

    for (final section in widget.sections) {
      if (section != first) steps.add(_TrajectoryStep.steer(section));
      for (final slice in section.slices) {
        final id = '${section.id}:${slice.startedAtMs}';
        final sliceStart = steps.length;
        var commandIndex = 0;
        for (var i = 0; i < slice.steps.length; i++) {
          final step = _TrajectoryStep.event(
            section,
            slice,
            i,
            turn,
            commandIndex,
          );
          steps.add(step);
          if (step.event is ShellChatEdit) continue;
          if (!step.isText) commandIndex++;
          if (step.selection != preview) continue;
          void close() => widget.onPreview(null);
          detail = step.isText
              ? _TrajectoryTextPreview(
                  key: ValueKey('trajectory-text:${step.id}'),
                  step: step,
                  onClose: close,
                )
              : _TerminalCard(
                  key: ValueKey('trajectory-terminal:${step.id}'),
                  storageKey: ValueKey(step.id),
                  run: step.run,
                  completed: turn.completed,
                  onClose: close,
                );
        }
        for (final entry in slice.threads.entries) {
          final thread = _TrajectoryThread(
            key: ValueKey('$id:thread:${entry.key}'),
            messages: entry.value,
            sliceStart: slice.startedAtMs,
            loading: widget.loading,
          );
          if (widget.workspaceTab == null) {
            threads.add(thread);
            continue;
          }
          // A workspace has only one lane. Keep a conversation next to the
          // command or message that started it, even in slices with tool calls.
          final step = _TrajectoryStep.thread(section, slice, thread);
          final at = entry.value.first.recordedAtMs;
          var position = steps.length;
          if (at != null) {
            while (position > sliceStart &&
                (steps[position - 1].time ?? at) > at) {
              position--;
            }
          }
          steps.insert(position, step);
        }
      }
    }

    if (widget.workspaceTab case final tab?) {
      return _frame(
        context,
        LayoutBuilder(
          builder: (context, size) => Column(
            children: [
              _header(context, size.maxWidth),
              const SizedBox(height: 12),
              Expanded(
                child:
                    detail ??
                    (steps.isEmpty
                        ? _lane('activity', [_summary(context)])
                        : _TrajectoryTerminals(
                            steps: steps,
                            workspace: true,
                            markersOnly: false,
                            selected: preview,
                            onPreview: (selection) {
                              final step = steps.firstWhere(
                                (step) => step.id == selection.id,
                              );
                              if (step.event case ShellChatEdit(:final path)) {
                                ref
                                    .read(shellControllerProvider.notifier)
                                    .openView(
                                      WorkspaceTarget(
                                        WorkspacePage.changes,
                                        tab.ownerId,
                                        object: turn.id ?? turn.questionId,
                                        path: _changeTarget(path),
                                      ),
                                      source: tab.id,
                                    );
                                return;
                              }
                              if (step.isText) {
                                widget.onPreview(selection);
                                return;
                              }
                              final run = step.run;
                              final terminal = run.terminalId;
                              if (terminal == null) {
                                widget.onPreview(selection);
                                return;
                              }
                              ref
                                  .read(shellControllerProvider.notifier)
                                  .openView(
                                    WorkspaceTarget(
                                      WorkspacePage.terminal,
                                      tab.ownerId,
                                      object: terminal,
                                    ),
                                    source: tab.id,
                                    title: run.displayTitle,
                                  );
                            },
                          )),
              ),
              if (widget.last) _end(context) else const SizedBox(height: 28),
            ],
          ),
        ),
      );
    }
    // A steer only splits the chronology. Count and review a path once across
    // all sections in this turn, retaining every recorded diff in order.
    final changes = _collectTurnChanges(
      widget.sections.expand((section) => section.blocks),
      includeContext: true,
    );
    final artifacts = {
      for (final section in widget.sections) ...section.artifacts,
    };
    final review = preview?.kind == _TrajectoryKind.change ? preview?.id : null;
    final artifact = preview?.kind == _TrajectoryKind.artifact
        ? preview?.id
        : null;
    final change = changes.where((file) => file.path == review).firstOrNull;
    if (change != null) {
      detail = _TrajectoryDiff(
        key: ValueKey('trajectory-diff:${change.path}'),
        change: change,
        loading: widget.loading,
        onClose: () => widget.onPreview(null),
      );
    } else if (artifact != null &&
        artifacts.contains(artifact) &&
        ref.watch(_localChatHost) == true) {
      detail = _TrajectoryArtifactPreview(
        key: ValueKey('trajectory-artifact:$artifact'),
        path: artifact,
        onClose: () => widget.onPreview(null),
      );
    }
    final results = [
      if (changes.isNotEmpty || artifacts.isNotEmpty)
        _TurnChanges(
          identity: 'trajectory:${first.id}',
          changes: changes,
          reviewPath: review,
          onReview: (file) =>
              widget.onPreview((kind: _TrajectoryKind.change, id: file.path)),
          footer: artifacts.isEmpty
              ? null
              : _TrajectoryArtifacts(
                  paths: artifacts.toList(growable: false),
                  selected: artifact,
                  onPreview: (path) => widget.onPreview((
                    kind: _TrajectoryKind.artifact,
                    id: path,
                  )),
                ),
        ),
    ];

    final tabs = [
      if (steps.isNotEmpty) 0,
      if (threads.isNotEmpty) 1,
      if (results.isNotEmpty) 2,
    ];
    final tab = tabs.contains(_tab) ? _tab : tabs.firstOrNull;
    final selected = detail == null
        ? tab
        : preview?.kind == _TrajectoryKind.process
        ? 0
        : 2;
    return _frame(
      context,
      LayoutBuilder(
        builder: (context, size) {
          final narrow = size.maxWidth < 720;
          final showTerminals = narrow
              ? detail == null && tab == 0
              : detail == null || selected == 0;
          final width = (size.maxWidth - _trajectoryGutter - 32) / 3;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(context, size.maxWidth),
              if (narrow && tabs.length > 1)
                _tabButtons(context, tabs, selected),
              const SizedBox(height: 12),
              Expanded(
                child: tabs.isEmpty
                    ? _summary(context)
                    : Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            key: const ValueKey('trajectory-left'),
                            width: !showTerminals
                                ? _trajectoryGutter
                                : narrow
                                ? size.maxWidth
                                : _trajectoryGutter + width,
                            child: _TrajectoryTerminals(
                              steps: steps,
                              markersOnly: !showTerminals,
                              selected: preview,
                              onPreview: widget.onPreview,
                            ),
                          ),
                          if (showTerminals && !narrow)
                            const SizedBox(width: 16),
                          if (detail != null)
                            Expanded(
                              key: const ValueKey('trajectory-detail'),
                              child: detail,
                            )
                          else if (!narrow || tab == 1)
                            Expanded(
                              key: const ValueKey('trajectory-center'),
                              child: _lane('messages', threads),
                            ),
                          if (!narrow && (detail == null || selected == 2)) ...[
                            const SizedBox(width: 16),
                            SizedBox(
                              width: width,
                              key: const ValueKey('trajectory-right'),
                              child: _lane('results', results),
                            ),
                          ] else if (narrow && detail == null && tab == 2)
                            Expanded(child: _lane('results', results)),
                        ],
                      ),
              ),
              if (widget.last) _end(context) else const SizedBox(height: 28),
            ],
          );
        },
      ),
    );
  }

  // Only the five-minute markers scroll with the commands.
  Widget _frame(BuildContext context, Widget content) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (!widget.last || !widget.collapsed)
          Positioned(
            key: ValueKey('trajectory-track:${widget.sections.first.id}'),
            left: _trajectoryTimeWidth + _trajectoryTrackWidth / 2 - .5,
            top: 31,
            bottom: widget.last ? 32 : 4,
            width: 1,
            child: ColoredBox(color: context.dwo.border),
          ),
        content,
        if (widget.workspaceTab == null && !widget.collapsed)
          Positioned(
            left: _trajectoryGutter,
            right: 0,
            bottom: 0,
            height: 28,
            child: Center(
              child: _TrajectoryResizeHandle(
                key: ValueKey('trajectory-resize:${widget.sections.first.id}'),
                onResize: widget.onResize,
              ),
            ),
          ),
      ],
    );
  }

  Widget _lane(String name, List<Widget> children) {
    return DwoScrollFade(
      edgeFade: 16,
      fadeColor: context.dwo.surface,
      child: dwoScrollView(
        key: PageStorageKey('trajectory-$name:${widget.sections.first.id}'),
        primary: false,
        padding: const EdgeInsets.only(right: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: children,
        ),
      ),
    );
  }

  _TrajectoryStatus _status() {
    // Split panes override this provider. The session can be running before
    // its new turn has arrived, with a completed turn still on screen.
    final owner = widget.workspaceTab?.ownerId;
    final session = owner != null
        ? ref.watch(acpSessionProvider(owner))
        : ref.watch(activeAcpSessionProvider);
    if (session != null) {
      if (session.permissions.isNotEmpty) return _TrajectoryStatus.approval;
      if (session.questionnaires.isNotEmpty) return _TrajectoryStatus.question;
      if (session.state == 'requires_action') return _TrajectoryStatus.approval;
      if (session.isCompacting) return _TrajectoryStatus.compacting;
      if (session.isRunning) return _TrajectoryStatus.working;
      if (session.state == 'paused' || session.stopReason == 'cancelled') {
        return _TrajectoryStatus.paused;
      }
      if (session.state == 'failed' || session.stopReason == 'error') {
        return _TrajectoryStatus.failed;
      }
      if (session.stopReason == 'end_turn') return _TrajectoryStatus.completed;
    }
    if (session?.state == null) {
      final target =
          widget.workspaceTab?.id ?? ref.watch(composerTargetTabProvider);
      final summary = ref.watch(
        shellControllerProvider.select((shell) {
          final tab = target == null
              ? shell.activeTab
              : shell.tabs.where((tab) => tab.id == target).firstOrNull;
          final id = tab?.sessionId;
          return id == null ? null : shell.sessionById(id);
        }),
      );
      if (summary?.waitingPermission == true) return _TrajectoryStatus.approval;
      if (summary?.running == true) return _TrajectoryStatus.working;
      if (summary?.turnResult == ShellTurnResult.cancelled) {
        return _TrajectoryStatus.paused;
      }
      if (summary?.turnResult == ShellTurnResult.failed) {
        return _TrajectoryStatus.failed;
      }
    }
    for (final item
        in widget.turn.blocks.reversed.whereType<ShellChatNotice>()) {
      if (item.category == 'turn_cancelled') return _TrajectoryStatus.paused;
      if (item.isError) return _TrajectoryStatus.failed;
    }
    return widget.turn.completed
        ? _TrajectoryStatus.completed
        : _TrajectoryStatus.working;
  }

  Widget _end(BuildContext context) {
    final dwo = context.dwo;
    final turn = widget.turn;
    final status = _status();
    final (icon, color, label) = switch (status) {
      _TrajectoryStatus.working => (null, dwo.accent, '工作中'),
      _TrajectoryStatus.compacting => (null, dwo.accent, '正在压缩上下文'),
      _TrajectoryStatus.approval => (
        FLucideIcons.shieldCheck,
        approvalDotColor(context),
        '等待确认',
      ),
      _TrajectoryStatus.question => (
        FLucideIcons.messageSquare,
        dwo.accent,
        '等待回答',
      ),
      _TrajectoryStatus.paused => (
        FLucideIcons.pause,
        dwo.textSecondary,
        '已暂停',
      ),
      _TrajectoryStatus.failed => (FLucideIcons.x, dwo.danger, '失败'),
      _TrajectoryStatus.completed => (FLucideIcons.check, dwo.statusOk, '已完成'),
    };
    final style = DwoText.shellChatFoot.copyWith(color: dwo.textSecondary);
    return SizedBox(
      height: 28,
      child: Row(
        children: [
          SizedBox(
            width: _trajectoryTimeWidth,
            child: Text(
              status.ended ? _trajectoryTime(turn.completedAtMs) : '',
              textAlign: TextAlign.right,
              style: style,
            ),
          ),
          SizedBox(
            width: _trajectoryTrackWidth,
            child: Center(
              child: CircleAvatar(
                radius: 13.5,
                backgroundColor: color.withValues(alpha: .14),
                child: icon == null
                    ? DwoStepSpinner(size: 15, color: color)
                    : Icon(icon, size: 15, color: color),
              ),
            ),
          ),
          Text(
            context.tr(label),
            key: const ValueKey('trajectory-status'),
            style: style,
          ),
        ],
      ),
    );
  }

  void _goToMessage(String sessionId, String turnId) {
    final provider = ProviderScope.containerOf(context, listen: false);
    final owner = provider.read(shellControllerProvider).sessionById(sessionId);
    if (owner == null) return;
    provider.read(shellControllerProvider.notifier).openSession(owner);
    final tab = provider.read(shellControllerProvider).activeTab;
    if (tab == null ||
        tab.kind != ShellTabKind.session ||
        tab.sessionId != sessionId) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      provider.read(chatTurnRequestsProvider(tab.id).notifier).jump(turnId);
    });
  }

  Widget _header(BuildContext context, double width) {
    final dwo = context.dwo;
    final first = widget.sections.first;
    final title = first.prompt.trim().isEmpty
        ? context.tr('会话消息')
        : first.prompt;
    final markerColor = widget.workspaceTab == null
        ? dwo.textPrimary
        : dwo.accent;
    final marker = CircleAvatar(
      radius: widget.workspaceTab == null ? 13.5 : 12,
      backgroundColor: markerColor.withValues(alpha: .14),
      child: Icon(
        first.isSteer ? FLucideIcons.cornerDownRight : FLucideIcons.userRound,
        size: 15,
        color: markerColor,
      ),
    );
    final owner = widget.workspaceTab?.ownerId;
    final turnId = widget.turn.id;
    return Row(
      children: [
        SizedBox(
          width: _trajectoryTimeWidth,
          child: Text(
            _trajectoryTime(widget.startedAtMs),
            textAlign: TextAlign.right,
            maxLines: 1,
            style: DwoText.shellChatFoot.copyWith(color: dwo.textSecondary),
          ),
        ),
        SizedBox(
          width: _trajectoryTrackWidth,
          height: 28,
          child: Center(
            child: owner == null || turnId == null
                ? marker
                : ChatTooltip(
                    message: context.tr('定位到原对话'),
                    child: DwoAction(
                      key: ValueKey('trajectory-source:$turnId'),
                      radius: 14,
                      onPressed: () => _goToMessage(owner, turnId),
                      child: marker,
                    ),
                  ),
          ),
        ),
        Expanded(
          child: DwoAction(
            key: ValueKey('trajectory-header:${first.id}'),
            onPressed: widget.onFold,
            child: Row(
              spacing: 8,
              children: [
                Flexible(
                  child: ChatTooltip(
                    message: title,
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.shellChatBody.copyWith(
                        color: dwo.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                _Chevron(expanded: !widget.collapsed, color: dwo.textSecondary),
              ],
            ),
          ),
        ),
        if (widget.loading) DwoStepSpinner(size: 14, color: dwo.accent),
        const SizedBox(width: 10),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: math.max(0, (width - _trajectoryGutter) / 2),
          ),
          child: widget.workspaceTab == null
              ? _turnInfo(context)
              : _TurnLinks(tab: widget.workspaceTab!, turn: widget.turn),
        ),
      ],
    );
  }

  Widget _turnInfo(BuildContext context) {
    final start = widget.startedAtMs;
    final end = widget.turn.completedAtMs;
    final worked = _workDurationLabel(context, start, end);
    final caption = DwoText.shellChatFoot.copyWith(
      color: context.dwo.textSecondary,
      height: 1.2,
    );
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerRight,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 12,
        children: [
          if (worked != null)
            ChatTooltip(
              message: '${_trajectoryTime(start)} – ${_trajectoryTime(end)}',
              child: Text(worked, style: caption),
            ),
          Text(
            '#${widget.number}',
            style: caption.copyWith(fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }

  Widget _tabButtons(BuildContext context, List<int> tabs, int? tab) {
    final dwo = context.dwo;
    return Padding(
      padding: const EdgeInsets.only(left: _trajectoryGutter, top: 4),
      child: Row(
        children: [
          for (final i in tabs)
            DwoIconButton.small(
              key: ValueKey('trajectory-tab:$i'),
              semanticLabel: context.tr(const ['工作过程', '会话消息', '文件与产物'][i]),
              icon: const [
                FLucideIcons.squareTerminal,
                FLucideIcons.messagesSquare,
                FLucideIcons.files,
              ][i],
              color: i == tab ? dwo.accent : dwo.textSecondary,
              onPressed: () {
                widget.onPreview(null);
                setState(() => _tab = i);
              },
            ),
        ],
      ),
    );
  }

  Widget _summary(BuildContext context) {
    return dwoScrollView(
      primary: false,
      padding: const EdgeInsets.only(
        left: _trajectoryTimeWidth + _trajectoryTrackWidth,
      ),
      child: SelectableText(
        context.tr('暂无会话轨迹'),
        style: DwoText.shellChatTool.copyWith(color: context.dwo.textSecondary),
      ),
    );
  }
}

class _TrajectoryResizeHandle extends StatefulWidget {
  const _TrajectoryResizeHandle({super.key, required this.onResize});

  final ValueChanged<double?> onResize;

  @override
  State<_TrajectoryResizeHandle> createState() =>
      _TrajectoryResizeHandleState();
}

class _TrajectoryResizeHandleState extends State<_TrajectoryResizeHandle> {
  bool _hovered = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final active = _hovered || _dragging;
    final dwo = context.dwo;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeUpDown,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: ChatTooltip(
        message: context.tr('拖动调整高度，双击恢复自动高度'),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onVerticalDragStart: (_) => setState(() => _dragging = true),
          onVerticalDragUpdate: (event) => widget.onResize(event.delta.dy),
          onVerticalDragEnd: (_) => setState(() => _dragging = false),
          onVerticalDragCancel: () => setState(() => _dragging = false),
          onDoubleTap: () => widget.onResize(null),
          child: SizedBox(
            width: 112,
            height: 24,
            child: Center(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                width: active ? 60 : 38,
                height: 3,
                decoration: BoxDecoration(
                  color: active ? dwo.accent : dwo.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

const _trajectoryTimeWidth = 46.0;
const _trajectoryTrackWidth = 43.0;

const _trajectoryGutter = _trajectoryTimeWidth + _trajectoryTrackWidth;

class _TrajectoryStep {
  _TrajectoryStep.steer(this.section)
    : thread = null,
      slice = null,
      index = -1,
      commandIndex = -1,
      liveOutput = false;
  _TrajectoryStep.thread(this.section, this.slice, this.thread)
    : index = -1,
      commandIndex = -1,
      liveOutput = false;
  _TrajectoryStep.event(
    this.section,
    TrajectorySlice group,
    this.index,
    ShellChatTurn turn,
    this.commandIndex,
  ) : slice = group,
      thread = null,
      liveOutput =
          !turn.completed &&
          identical(group.steps[index], turn.blocks.lastOrNull);

  final TrajectorySection section;
  final TrajectorySlice? slice;
  final int index;
  final int commandIndex;
  final bool liveOutput;

  final _TrajectoryThread? thread;
  ShellChatStep? get event => index < 0 ? null : slice?.steps[index];
  int? get time => thread?.messages.first.recordedAtMs ?? event?.recordedAtMs;
  bool get isText => event is ShellChatThink || event is ShellChatParagraph;
  IconData get icon => switch (event) {
    ShellChatThink() => FLucideIcons.brain,
    ShellChatParagraph() => FLucideIcons.messageSquareText,
    _ => FLucideIcons.squareTerminal,
  };

  // Text can move to another five-minute bucket when the final snapshot
  // arrives. Keep the selection tied to the message, never to its body.
  String get id => switch (event) {
    null when thread != null =>
      '${section.id}:${slice?.startedAtMs}:thread:${thread!.messages.first.sessionId}',
    null => section.id,
    ShellChatEdit() => '${section.id}:edit:$_slot',
    ShellChatThink(:final id) => '${section.id}:thought:${id ?? _slot}',
    ShellChatParagraph(:final id) => '${section.id}:output:${id ?? _slot}',
    _ => '${section.id}:${slice!.startedAtMs}:run:$commandIndex',
  };

  String get _slot => '${slice!.startedAtMs}:$index';

  bool get marker =>
      slice == null ||
      (index == 0 && slice!.startedAtMs != section.startedAtMs);

  _TrajectorySelection get selection => (kind: _TrajectoryKind.process, id: id);

  bool get running => switch (event) {
    ShellChatThink(:final running) || ShellChatRun(:final running) => running,
    ShellChatParagraph() => liveOutput,
    _ => false,
  };

  ShellChatRun get run {
    final tool = event;
    if (tool is ShellChatRun) return tool;
    final target = tool as ShellChatTerminalRef;
    return ShellChatRun(
      summary: [tr(target.verb), ?target.displayTarget].join(' '),
      terminalId: target.terminalId,
      command: target.command,
      loadOutput: () => target.output,
    );
  }
}

class _TrajectoryTerminals extends StatelessWidget {
  const _TrajectoryTerminals({
    this.workspace = false,
    required this.markersOnly,
    required this.steps,
    required this.selected,
    required this.onPreview,
  });

  final bool workspace;
  final bool markersOnly;
  final List<_TrajectoryStep> steps;
  final _TrajectorySelection? selected;
  final ValueChanged<_TrajectorySelection> onPreview;

  @override
  Widget build(BuildContext context) {
    if (steps.isEmpty) return const SizedBox.shrink();
    bool markerAt(int index) {
      final step = steps[index];
      if (!workspace) return step.marker;
      return step.slice == null ||
          ((index == 0 || steps[index - 1].slice != step.slice) &&
              step.slice!.startedAtMs != step.section.startedAtMs);
    }

    return DwoScrollFade(
      edgeFade: 12,
      child: DwoExtentList(
        key: PageStorageKey('trajectory-runs:${steps.first.section.id}'),
        primary: false,
        padding: EdgeInsets.only(right: markersOnly ? 0 : 8),
        extent: (index) =>
            _ChatPreviewRow.height + (markerAt(index) && index > 0 ? 14 : 0),
        itemCount: steps.length,
        itemBuilder: (context, i) {
          final step = steps[i];
          final dwo = context.dwo;
          final steer = step.slice == null;
          final time = step.slice?.startedAtMs ?? step.section.startedAtMs;
          final marker = markerAt(i);
          final tint = steer ? dwo.accent : dwo.textSecondary;
          return Padding(
            padding: EdgeInsets.only(top: marker && i > 0 ? 14 : 0),
            child: Row(
              children: [
                SizedBox(
                  width: _trajectoryTimeWidth,
                  child: marker && time != null
                      ? Text(
                          _trajectoryTime(time),
                          key: ValueKey('trajectory-time:${step.id}'),
                          textAlign: TextAlign.right,
                          maxLines: 1,
                          style: DwoText.shellChatFoot.copyWith(color: tint),
                        )
                      : null,
                ),
                SizedBox(
                  width: _trajectoryTrackWidth,
                  child: !marker
                      ? null
                      : Center(
                          child: steer
                              ? ColoredBox(
                                  color: dwo.surface,
                                  child: Icon(
                                    FLucideIcons.cornerDownRight,
                                    size: 14,
                                    color: tint,
                                  ),
                                )
                              : Container(
                                  key: ValueKey('trajectory-dot:${step.id}'),
                                  width: 9,
                                  height: 9,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: dwo.surface,
                                    border: Border.all(color: tint),
                                  ),
                                ),
                        ),
                ),
                if (!markersOnly)
                  Expanded(
                    child: steer
                        ? _steer(context, step)
                        : _eventRow(context, step),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _steer(BuildContext context, _TrajectoryStep step) {
    final dwo = context.dwo;
    return Row(
      spacing: 6,
      children: [
        Text(
          'Steer',
          style: DwoText.shellChatFoot.copyWith(
            color: dwo.accent,
            fontWeight: FontWeight.w600,
          ),
        ),
        Expanded(
          child: ChatTooltip(
            message: step.section.prompt,
            child: Text(
              step.section.prompt,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DwoText.shellChatTool.copyWith(color: dwo.textPrimary),
            ),
          ),
        ),
      ],
    );
  }

  Widget _eventRow(BuildContext context, _TrajectoryStep step) {
    final dwo = context.dwo;
    if (step.thread case final thread?) {
      final message = thread.messages.first;
      final agent =
          message.isSubagent || message.kind == ShellSessionMessageKind.spawn;
      return _ChatPreviewRow(
        key: ValueKey(step.id),
        icon: agent ? FLucideIcons.bot : FLucideIcons.messagesSquare,
        iconColor: dwo.textPrimary,
        iconLabel: agent ? context.tr('子 Agent') : 'A2A',
        labelStyle: DwoText.shellChatTool.copyWith(color: dwo.textPrimary),
        label: message.title.isEmpty ? message.sessionId : message.title,
        selected: false,
        onTap: () => thread._open(context),
      );
    }
    if (step.event case final ShellChatEdit edit) {
      return _ChatPreviewRow(
        key: ValueKey(step.id),
        icon: FLucideIcons.filePenLine,
        iconLabel: context.tr('修改'),
        iconColor: dwo.textSecondary,
        label: _fileNameOf(edit.path),
        wrapLabel: (label) =>
            ChatTooltip(message: edit.path, monospace: true, child: label),
        trailing: [
          _counts(
            context,
            edit.effectiveAddedLines,
            edit.effectiveRemovedLines,
          ),
        ],
        running: edit.running,
        selected: false,
        onTap: () => onPreview(step.selection),
      );
    }
    final category = switch (step.event) {
      ShellChatThink() => context.tr('思考'),
      ShellChatParagraph() => workspace ? 'Agent' : context.tr('输出'),
      _ => workspace ? context.tr('终端') : null,
    };
    final source = switch (step.event) {
      ShellChatThink thought => thought.previewText,
      ShellChatParagraph(:final text) => text,
      _ => null,
    };
    final label = !step.isText
        ? (workspace ? step.run.displayTitle : step.run.summary?.trim())
        : source
              ?.substring(0, math.min(source.length, 100))
              .trimLeft()
              .replaceFirst(RegExp(r'^#{1,6}\s+'), '')
              .split('\n')
              .first
              .trimRight();
    return _ChatPreviewRow(
      key: ValueKey(step.id),
      icon: step.icon,
      iconLabel: category,
      iconColor: !workspace
          ? null
          : step.event is ShellChatParagraph
          ? dwo.textPrimary
          : dwo.textSecondary,
      labelStyle: workspace
          ? DwoText.shellChatTool.copyWith(
              color: step.event is ShellChatParagraph
                  ? dwo.textPrimary
                  : dwo.chatToolText,
              fontSize: 14,
            )
          : null,
      label: label == null || label.isEmpty
          ? (step.isText ? '…' : context.tr('运行命令'))
          : label,
      running: step.running,
      selected: step.selection == selected,
      onTap: () => onPreview(step.selection),
    );
  }
}

class _TrajectoryThread extends StatelessWidget {
  const _TrajectoryThread({
    super.key,
    required this.messages,
    required this.sliceStart,
    required this.loading,
  });

  final List<ShellChatSessionMessage> messages;
  final int? sliceStart;
  final bool loading;

  void _open(BuildContext context, {int? focusIndex}) {
    final first = messages.first;
    final anchor = GlobalKey();
    showDwoDialog<void>(
      context: context,
      builder: (dialog) => DwoFormDialog(
        key: ValueKey('trajectory-thread:${first.sessionId}'),
        title: first.title.isEmpty ? first.sessionId : first.title,
        width: 680,
        onClose: () => Navigator.of(dialog).pop(),
        actions: const [],
        child: DwoScrollToSelected(
          selectedKey: anchor,
          selected: focusIndex,
          alignment: .18,
          child: Column(
            children: [
              for (final (index, message) in messages.indexed) ...[
                if (index > 0) const SizedBox(height: 12),
                // Anchor the start, even if the reply is taller than the dialog.
                if (index == focusIndex) SizedBox.shrink(key: anchor),
                _TrajectoryBubble(
                  message: message,
                  sliceStart: sliceStart,
                  loading: false,
                  focused: index == focusIndex,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final subagent = messages.any(
      (item) => item.isSubagent || item.kind == ShellSessionMessageKind.spawn,
    );
    final tint = subagent ? dwo.accent : dwo.statusOk;
    final caption = DwoText.shellChatFoot.copyWith(color: dwo.textSecondary);
    return Column(
      spacing: 8,
      children: [
        InkWell(
          onTap: () => _open(context),
          child: SizedBox(
            height: 28,
            child: Row(
              spacing: 6,
              children: [
                CircleAvatar(
                  radius: 11,
                  backgroundColor: tint.withValues(alpha: .14),
                  child: Icon(
                    subagent ? FLucideIcons.bot : FLucideIcons.messagesSquare,
                    size: 15,
                    color: tint,
                  ),
                ),
                Expanded(
                  child: Row(
                    spacing: 6,
                    children: [
                      Flexible(
                        child: Text(
                          messages.first.title.isEmpty
                              ? messages.first.sessionId
                              : messages.first.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.shellChatTool.copyWith(
                            color: dwo.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Text(
                        subagent ? context.tr('子会话') : 'A2A',
                        style: caption,
                      ),
                    ],
                  ),
                ),
                Text(
                  context.tr('# 条').replaceFirst('#', '${messages.length}'),
                  style: caption,
                ),
                Icon(FLucideIcons.expand, size: 14, color: dwo.textSecondary),
              ],
            ),
          ),
        ),
        _ToolGroupScroll(
          storageKey: key,
          reverse: true,
          maxHeight: 168,
          child: Column(
            spacing: 7,
            children: [
              for (final (index, message) in messages.indexed)
                _TrajectoryBubble(
                  message: message,
                  sliceStart: sliceStart,
                  loading: loading,
                  onOpen: () => _open(context, focusIndex: index),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _TrajectoryBubble extends ConsumerWidget {
  const _TrajectoryBubble({
    required this.message,
    required this.sliceStart,
    required this.loading,
    this.onOpen,
    this.focused = false,
  });

  final ShellChatSessionMessage message;
  final VoidCallback? onOpen;
  final bool focused;
  final int? sliceStart;
  final bool loading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final sent = message.direction == ShellSessionMessageDirection.sent;
    final lateReply =
        !sent &&
        sliceStart != null &&
        message.recordedAtMs != null &&
        message.recordedAtMs! - sliceStart! >=
            const Duration(minutes: 5).inMilliseconds;
    final style = DwoText.shellChatTool.copyWith(
      color: dwo.textPrimary,
      height: 1.5,
    );
    final text = message.text.trim();
    final full = onOpen == null;
    return Align(
      alignment: sent ? Alignment.centerRight : Alignment.centerLeft,
      child: LayoutBuilder(
        builder: (context, size) {
          final width = size.maxWidth * .94;
          var truncated = false;
          if (!full) {
            final painter = TextPainter(
              text: TextSpan(text: text, style: style),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
              maxLines: 3,
            )..layout(maxWidth: math.max(0, width - 22));
            truncated = painter.didExceedMaxLines;
            painter.dispose();
          }
          final bubble = Container(
            constraints: BoxConstraints(maxWidth: width),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
            decoration: BoxDecoration(
              border: focused
                  ? Border.all(color: dwo.accent.withValues(alpha: .55))
                  : null,
              color: sent
                  ? Color.alphaBlend(
                      dwo.accent.withValues(alpha: .1),
                      dwo.userBubbleFill,
                    )
                  : dwo.chatCodeSurface,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(14),
                topRight: const Radius.circular(14),
                bottomLeft: Radius.circular(sent ? 14 : 4),
                bottomRight: Radius.circular(sent ? 4 : 14),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 4,
              children: [
                if (lateReply)
                  Text(
                    context
                        .tr('回复于 #')
                        .replaceFirst(
                          '#',
                          _trajectoryTime(message.recordedAtMs),
                        ),
                    style: DwoText.shellChatFoot.copyWith(
                      color: dwo.textSecondary,
                    ),
                  ),
                if (full)
                  ChatMarkdown(data: text, directory: _resolveSessionCwd(ref))
                else
                  Text(
                    text,
                    style: style,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                if (truncated && loading)
                  Text(
                    context.tr('正在加载全文…'),
                    style: DwoText.shellChatFoot.copyWith(
                      color: dwo.textSecondary,
                    ),
                  )
                else if (truncated)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 4,
                    children: [
                      Flexible(
                        child: Text(
                          sent ? context.tr('查看完整消息') : context.tr('查看完整回复'),
                          style: DwoText.shellChatFoot.copyWith(
                            color: dwo.accent,
                          ),
                        ),
                      ),
                      Icon(
                        FLucideIcons.arrowUpRight,
                        color: dwo.accent,
                        size: 13,
                      ),
                    ],
                  ),
              ],
            ),
          );
          if (full || loading) return bubble;
          return InkWell(onTap: onOpen, child: bubble);
        },
      ),
    );
  }
}
