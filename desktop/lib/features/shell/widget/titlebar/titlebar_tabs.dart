part of '../shell_titlebar.dart';

class _TabBarEntry {
  _TabBarEntry.tab(ShellTab tab) : tab = tab, group = null, members = [tab];

  _TabBarEntry.group(this.group, this.members) : tab = null;

  final ShellTab? tab;
  final ShellSplitGroup? group;
  final List<ShellTab> members;
}

/// 标签条里的最小单位：普通 Tab，或一个多窗格分屏组。
///
/// 组内成员即使在上面的 `tabs` 里不连续，也会在这里被收成同一个 item；
/// 拖动这个 item 时，[ReorderableListView] 看到的是整组，不会拆开。
List<_TabBarEntry> _tabBarEntries(
  List<ShellTab> tabs,
  List<ShellSplitGroup> groups,
) {
  final emitted = <String>{};
  final entries = <_TabBarEntry>[];
  for (final tab in tabs) {
    if (emitted.contains(tab.id)) continue;
    final group = groups
        .where((item) => item.paneCount > 1 && item.contains(tab.id))
        .firstOrNull;
    if (group == null) {
      entries.add(_TabBarEntry.tab(tab));
      emitted.add(tab.id);
      continue;
    }
    final byId = {for (final item in tabs) item.id: item};
    final members = [
      for (final id in group.tabIds)
        if (byId[id] != null) byId[id]!,
    ];
    if (members.length <= 1) {
      entries.add(_TabBarEntry.tab(tab));
      emitted.add(tab.id);
      continue;
    }
    entries.add(_TabBarEntry.group(group, members));
    emitted.addAll(members.map((item) => item.id));
  }
  return entries;
}

class GroupTabStrip extends ConsumerStatefulWidget {
  const GroupTabStrip({
    super.key,
    this.group,
    required this.gapKey,
    required this.onGeometryChanged,
    this.macTrafficInset = 0,
  });

  final Key? gapKey;
  final WorkspaceGroup? group;
  final VoidCallback onGeometryChanged;
  final double macTrafficInset;

  @override
  ConsumerState<GroupTabStrip> createState() => GroupTabStripState();
}

class GroupTabStripState extends ConsumerState<GroupTabStrip> {
  final _scroll = ScrollController();
  final _createMenu = GlobalKey<DwoAnchoredPopupState>();

  void _newTopic() {
    final controller = ref.read(shellControllerProvider.notifier);
    final group = widget.group;
    if (group != null && group.tabs.isNotEmpty) {
      controller.selectTab(group.selected);
    }
    controller.addTab();
  }

  void _openLauncher() {
    final selected = widget.group?.selected;
    final source = ref
        .read(shellControllerProvider)
        .tabs
        .where((tab) => tab.id == selected)
        .firstOrNull;
    ref
        .read(shellControllerProvider.notifier)
        .openView(
          WorkspaceTarget(WorkspacePage.launcher, source?.ownerId),
          source: source?.id,
        );
  }

  Widget _createActions(BuildContext context, WorkspaceGroup? group) {
    final plus = SquareIconButton(
      semanticLabel: context.tr('新建话题'),
      icon: FLucideIcons.plus,
      color: context.dwo.textSecondary,
      onPressed: _newTopic,
    );
    if (group == null) return plus;
    final label = context.tr('新建选项');
    return DwoAnchoredPopup(
      key: _createMenu,
      alignLeft: true,
      estimatedHeight:
          DwoMetrics.shellPopupGroupPadding * 2 +
          DwoMetrics.shellPopupItemHeight * 2 +
          DwoMetrics.shellPopupGroupGap,
      popupBuilder: (context, close) => DwoPopupPanel(
        width: DwoMetrics.menuWidth,
        child: DwoPopupGroup(
          children: [
            DwoPopupItem(
              title: context.tr('新建话题'),
              leading: FLucideIcons.messageSquare,
              onPressed: () {
                close();
                _newTopic();
              },
            ),
            DwoPopupItem(
              title: context.tr('打开自由窗'),
              leadingWidget: const WorkspaceIcon(WorkspacePage.launcher),
              onPressed: () {
                close();
                _openLauncher();
              },
            ),
          ],
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          plus,
          Tooltip(
            message: label,
            child: SizedBox(
              width: DwoMetrics.shellTabMenuWidth,
              child: SquareIconButton(
                key: ValueKey('tab-create-menu-${group.id}'),
                semanticLabel: label,
                icon: FLucideIcons.chevronDown,
                iconSize: DwoMetrics.shellTabCloseIcon,
                color: context.dwo.textSecondary,
                onPressed: () => _createMenu.currentState?.toggle(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  late final drag = ref.read(workspaceDragProvider);
  bool skipReorder = false;
  double? insertion;
  @override
  void initState() {
    super.initState();
    drag.targets[this] = (p) {
      final box = context.findRenderObject() as RenderBox?;
      final pos = box != null && box.attached && box.hasSize && p != null
          ? box.globalToLocal(p)
          : null;
      final group = widget.group;
      final inside =
          group != null &&
          pos != null &&
          drag.source != group.id &&
          (Offset.zero & box!.size).contains(pos);
      final offset = _scroll.hasClients ? _scroll.offset : 0;
      var index = 0;
      if (inside) {
        final pointer = pos.dx + offset;
        while (index + 1 < _tabEdges.length &&
            pointer >= (_tabEdges[index] + _tabEdges[index + 1]) / 2) {
          index++;
        }
      }
      final x = inside ? math.max(0.0, _tabEdges[index] - offset) : null;
      if (mounted && x != insertion) setState(() => insertion = x);
      return inside ? (group: group.id, side: Dock.center, index: index) : null;
    };
  }

  Offset? _pointer;

  void _startDrag(String group, ShellTab tab, bool split) {
    final box = context.findRenderObject() as RenderBox;
    final bounds = box.localToGlobal(Offset.zero) & box.size;
    final color = context.dwo.splitAccent;
    final target = tab.target;
    drag.start(
      group,
      tab.id,
      overlay: Overlay.of(context, rootOverlay: true),
      strip: split ? null : bounds,
      feedback: SplitTabDragFeedback(
        key: const ValueKey('workspace-tab-feedback'),
        title: tab.title,
        width: _captionWidth(context, tab.title, DwoMetrics.shellTabMaxWidth),
        leading: target != null
            ? WorkspaceIcon(target.page, color: color)
            : Icon(
                tab.kind == ShellTabKind.board
                    ? FLucideIcons.squareKanban
                    : FLucideIcons.messageSquare,
                size: DwoMetrics.shellTabIcon,
                color: color,
              ),
      ),
    );
    // The move that exceeded the drag threshold reached the listener first.
    if (_pointer != null) drag.move(_pointer);
  }

  void _release(PointerEvent e) {
    if (drag.source != widget.group?.id || drag.source == null) return;
    final dest = drag.drop;
    final tab = drag.tab!;
    skipReorder = dest != null || e is PointerCancelEvent;
    drag.finish();
    if (dest != null && e is PointerUpEvent) {
      ref
          .read(shellControllerProvider.notifier)
          .dockTab(tab, dest.group, dest.side, index: dest.index);
    }
  }

  final _listKey = GlobalKey();

  /// 标签条左沿比内容区左沿靠右多少（侧栏收起时是折叠区那 44 的余量）。
  double _contentInset = 0;

  /// 左边槽位的剥离进度（0 = 贴死侧栏，1 = 完全脱开）。
  double _slotPeel = 0;

  /// 拖影离左边槽位多远折算出来的进度。
  double _dragPeel = 0;

  /// 拖影离内容区左沿的原始距离（像素）。
  double _dragOffset = 0;
  bool _dragging = false;
  int? _dragIndex;

  /// 被拖的那条里是不是活动 Tab —— 决定内容区左上角要不要跟着它揭开。
  bool _dragActive = false;

  /// 拖走第一条时「顶上左边槽位」的那条里，是不是活动 Tab。
  bool _dragNextActive = false;

  /// 活动 Tab 是不是左边第一条 —— 这个角到底有没有被盖住。
  bool _activeTabIsFirst = false;

  /// 鼠标正悬在贴着内容区左沿的第一条上（并且它不是选中项）。
  bool _firstHovered = false;

  void _setFirstHovered(bool hovered) {
    if (_firstHovered == hovered) return;
    _firstHovered = hovered;
    _syncPeel();
  }

  /// 一条 Tab 的宽度（拖影到哪儿算「占了左边槽位」的判据）。
  double _tabWidth = 0;

  // Horizontal drop locations follow the actual captions in each pane.
  List<double> _tabEdges = const [0];

  double _captionWidth(BuildContext context, String title, double limit) {
    const controls =
        DwoMetrics.shellTabIcon +
        DwoMetrics.shellTabGap * 2 +
        DwoMetrics.shellTabClose;
    final padding =
        DwoMetrics.shellTabPadding.horizontal +
        DwoMetrics.workspaceTabInset.horizontal;
    final caption = TextPainter.computeWidth(
      text: TextSpan(text: title, style: DwoText.shellTab),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
      maxWidth: limit,
    );
    return (caption.ceilToDouble() + padding + controls).clamp(
      DwoMetrics.shellTabMinWidth,
      limit,
    );
  }

  /// 拖动时空位落在第几个槽位（≈ 拖影离左边几个 Tab 宽）。
  int _gapIndex = 0;
  int _pendingGap = 0;
  int _entryCount = 0;

  /// 上一帧是不是在拖 —— 拖起 / 拖完都要重建一次，反角才按新的槽位重算。
  bool _slotRefresh = false;
  bool _peelSyncQueued = false;

  @override
  void dispose() {
    drag.targets.remove(this);
    if (drag.source == widget.group?.id) drag.finish();
    _scroll.dispose();
    super.dispose();
  }

  /// 拖影每画一帧就报一次「离左边槽位多远」（`_RenderTabProxyClamp` 里量的）。
  void _onProxyOffset(double offset) {
    _dragOffset = _contentInset + offset;
    _dragPeel = (_dragOffset / DwoMetrics.shellTabPeelSpan).clamp(0.0, 1.0);
    _dragging = true;
    _pendingGap = _tabWidth <= 0
        ? 0
        : (_dragOffset / _tabWidth).round().clamp(
            0,
            math.max(0, _entryCount - 1),
          );
    _syncPeel();
  }

  /// 拖影拆掉了（回位动画也跑完了）：两个进度都回到静态值。
  void _onProxyGone() {
    _dragging = false;
    _dragIndex = null;
    _dragNextActive = false;
    _dragPeel = 0;
    _pendingGap = 0;
    _syncPeel();
  }

  /// 拖动中某条 Tab 眼下摆在哪个槽位。
  ///
  /// 松手之前 `state.tabs` 不会变，只有视觉上的空位在挪 —— 反角要跟的是
  /// 「它现在在第几槽」，不是模型下标，否则补位那条会一路带着反角、
  /// 让位那条又一路不带。
  int _visualSlot(int index) {
    final dragIndex = _dragIndex;
    if (!_dragging || dragIndex == null) return index;
    if (index == dragIndex) return _gapIndex;
    if (_gapIndex > dragIndex && index > dragIndex && index <= _gapIndex) {
      return index - 1;
    }
    if (_gapIndex < dragIndex && index >= _gapIndex && index < dragIndex) {
      return index + 1;
    }
    return index;
  }

  /// 把进度发给左边槽位 / 拖影。绘制阶段不能直接改 notifier（会标记别人
  /// 重建），统一推到 post-frame 里，最多晚一帧。
  void _syncPeel() {
    if (_peelSyncQueued) return;
    _peelSyncQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _peelSyncQueued = false;
      if (!mounted) return;
      final peel = ref.read(shellTabPeelProvider);
      if (_gapIndex != _pendingGap || _slotRefresh != _dragging) {
        setState(() {
          _gapIndex = _pendingGap;
          _slotRefresh = _dragging;
        });
      }
      final drag = _dragging ? _dragPeel : 0.0;
      // 这个角归谁（按**眼下摆在左边槽位上的那条**算，不是按模型顺序）：
      // - 没在拖：活动 Tab 是不是第一条；
      // - 拖影已经压到左边槽位：就是拖影本身 —— 拖的是活动 Tab 就跟着它
      //   长 / 合，拖的是别的（透明的）那条就照常退回 14；
      // - 拖影在别处：槽位让给了顶上来的那条（拖走第一条时是原来的第二
      //   条，拖别的条时还是原来第一条），看它是不是活动 Tab。
      // 拖影压在左边槽位上（没越过半条宽）才算它占着这个角；拖走第一条、
      // 已经过线的话，槽位由顶上来的那条接手。
      final ownsLeft = _dragOffset < _tabWidth / 2;
      final resting = _activeTabIsFirst ? _slotPeel : 1.0;
      final leftOccupantActive = _dragIndex == 0
          ? _dragNextActive
          : _activeTabIsFirst;
      final surface = !_dragging
          ? resting
          : ownsLeft
          ? (_dragActive ? _dragPeel : 1.0)
          : (leftOccupantActive ? _slotPeel : 1.0);
      if (widget.gapKey == null) return;
      if ((peel.drag.value - drag).abs() > 0.001) peel.drag.value = drag;
      if ((peel.surface.value - surface).abs() > 0.001) {
        peel.surface.value = surface;
      }
      // 悬停补色：拖起来的时候不补（那会儿角是被拖动拉开的，补色反而怪）。
      final firstHovered = _firstHovered && !_dragging;
      if (peel.firstHovered.value != firstHovered) {
        peel.firstHovered.value = firstHovered;
      }
    });
  }

  /// 新加的 / 刚切过去的那条都在末尾，滚到底就等于把它带进视野。
  void _revealLast() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: DwoMetrics.shellSidebarAnimDuration,
        curve: Curves.easeOutCubic,
      );
    });
  }

  /// 鼠标滚轮默认只有纵向的 `dy`，而 Tab 条是横向滚动 —— 把 `dy` 映射成
  /// 横向位移。触控板横向滑动带 `dx` 时优先用 `dx`；能处理的 `Scrollable`
  /// 会先注册 pointer signal，这里的注册会被忽略，不会滚两遍。
  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scroll.hasClients) return;
    final delta = event.scrollDelta.dx != 0
        ? event.scrollDelta.dx
        : event.scrollDelta.dy;
    if (delta == 0) return;

    final position = _scroll.position;
    final target = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (target == position.pixels) return;

    GestureBinding.instance.pointerSignalResolver.register(event, (event) {
      position.pointerScroll(delta);
      (event as PointerScrollEvent).respond(allowPlatformDefault: false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final all = ref.watch(shellControllerProvider.select((s) => s.tabs));
    final g = widget.group;
    final byId = {for (final t in all) t.id: t};
    final tabs = g == null
        ? all
        : [
            for (final id in g.tabs)
              if (byId[id] != null) byId[id]!,
          ];
    // 左边不留固定空白：第一条 Tab 贴边时直接坐在内容区左沿上，反角 0。
    // 侧栏收起时标签条左沿（44 的折叠区）比内容区左沿（x=0）靠右，这段
    // 差也折算成「拉开距离」，收起态才拿得到反角和内容区左上圆角。
    final collapsed = widget.gapKey == null
        ? 0.0
        : ShellSidebarScope.of(context);
    final contentInset =
        (DwoMetrics.shellSidebarToggleWidth(collapsed) +
            widget.macTrafficInset) *
        collapsed;
    // 标签条左沿和内容区左沿重合的时候（侧栏展开），左边那条 Tab 把内容区
    // 左上角整个盖住；侧栏一收起，两条边就分开了 —— 这个角按分开的距离
    // 长回 14（和拖动共用同一个 20 的尺度）。
    final slotPeel = (contentInset / DwoMetrics.shellTabPeelSpan).clamp(
      0.0,
      1.0,
    );
    // 收起时给第一条 Tab 让出左脚的位置（展开 / 贴边时是 0：Tab 直接坐在
    // 侧栏右沿上，没有脚）。
    final slotPad = DwoMetrics.shellTabFoot * collapsed;
    _contentInset = contentInset;
    _slotPeel = slotPeel;
    _syncPeel();
    final peel = ref.watch(shellTabPeelProvider);
    // 分屏编辑中，标签自己改用 Draggable 拖进工作区；固定之后恢复普通排序。
    final splitGroups = ref.watch(
      shellControllerProvider.select((s) => s.splitGroups),
    );
    final activeSplitGroup = ref.watch(
      shellControllerProvider.select((s) => s.splitGroup),
    );
    final splitEditing = activeSplitGroup != null && !activeSplitGroup.locked;
    final focusedId = ref.watch(
      shellControllerProvider.select((s) => s.activeTabId),
    );
    final activeId = g?.selected ?? focusedId;
    final splitWorkspace =
        g != null &&
        ref.watch(
          shellControllerProvider.select((s) => s.workspace is WorkspaceSplit),
        );
    final settings = ref.watch(
      shellControllerProvider.select((s) => s.settingsSection),
    );
    // 侧栏导航那种**额外页**（工具 / 任务 / 频道…）和**设置模式**都不属于任何
    // 会话：Tab 照旧都在那儿，但**一条都不选中**（那页不是它们中的任何一个）。
    // 点任一条 Tab 就切回那个会话、顺便退出这一页（`selectTab` 里清设置）。
    final nav = ref.watch(shellControllerProvider.select((s) => s.nav));
    // 内容区左上角归不归第一条：活动 Tab 在第一个标签项里，且没有压着导航 /
    // 设置页。多窗格组整体算一个标签项：组里选中的是右边那个窗格时，组的
    // 左沿仍然贴着内容区，不能因为 activeId 不是 tabs.first 就把这个角掰圆。
    final firstGroup = tabs.isEmpty
        ? null
        : splitGroups
              .where(
                (group) => group.paneCount > 1 && group.contains(tabs.first.id),
              )
              .firstOrNull;
    _activeTabIsFirst =
        nav == null &&
        settings == null &&
        tabs.isNotEmpty &&
        activeId != null &&
        (firstGroup?.contains(activeId) ?? tabs.first.id == activeId);
    // 标签变多了就把它滚进视野（够放的时候 maxScrollExtent 是 0，等于没动）。
    ref.listen(
      shellControllerProvider.select((s) => s.tabs.length),
      (_, _) => _revealLast(),
    );

    return Stack(
      fit: StackFit.passthrough,
      children: [
        SizedBox(
          height: DwoMetrics.shellTitlebarHeight,
          child: Padding(
            padding: DwoMetrics.shellTabBarPadding,
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Tab 增删 / 分屏组变化 / 窗口缩放都会改变 `+` 右侧空白的起点。
                // 这里必须重报原生拖动区，否则启动时「没有 Tab」那段旧矩形
                // 会盖住后来出现的 Tab，点 Tab 就被 Windows 当成拖窗口。
                widget.onGeometryChanged();
                // `+` 跟在标签条后面走：Tab 少时紧贴着最后一条，Tab 多到把
                // `maxListWidth` 占满后才停在窗口按钮左边。它始终在滚动区外，
                // 拖动 Tab 时不会跟着滚。
                // 空标签栏让加号的左侧留白与上下相同。有标签时沿用标签间距。
                final plusGap = tabs.isEmpty
                    ? (constraints.maxHeight - DwoMetrics.shellSmallButton) / 2
                    : g == null
                    ? DwoMetrics.shellTabBarGap
                    : DwoMetrics.workspaceTabInset.left;
                // 只有分屏组的反角会画出标签边界，需要额外预留右脚。
                const foot = DwoMetrics.shellTabFoot;
                final endPad = g == null ? foot : 0.0;
                final showMenu =
                    g != null &&
                    constraints.maxWidth >=
                        DwoMetrics.shellSmallButton +
                            DwoMetrics.shellTabMenuWidth +
                            plusGap;
                final maxListWidth = math.max(
                  0.0,
                  constraints.maxWidth -
                      DwoMetrics.shellSmallButton -
                      plusGap -
                      (showMenu ? DwoMetrics.shellTabMenuWidth : 0),
                );
                // 1–2 条时铺到最大宽度；条数多了按可用宽度均分，收到最小
                // 宽度以后再横向滚。宽度变化只跟条数有关，拖拽过程中不变。
                final rawTabWidth = tabs.isEmpty
                    ? 0.0
                    : math.max(0.0, maxListWidth - slotPad - endPad) /
                          tabs.length;
                // 有分屏组时把标签收成标准宽度，不再把 4 条摊满整条标题栏。
                final maxWidth = splitGroups.isEmpty
                    ? DwoMetrics.shellTabMaxWidth
                    : DwoMetrics.shellTabStandardWidth;
                final tabWidth = tabs.isEmpty
                    ? 0.0
                    : rawTabWidth.clamp(DwoMetrics.shellTabMinWidth, maxWidth);
                _tabWidth = tabWidth;
                final barEntries = _tabBarEntries(tabs, splitGroups);
                _entryCount = barEntries.length;
                final widths = [
                  for (final tab in tabs)
                    if (splitWorkspace)
                      _captionWidth(context, tab.title, tabWidth)
                    else
                      tabWidth,
                ];
                _tabEdges = [slotPad];
                for (final width in widths) {
                  _tabEdges.add(_tabEdges.last + width);
                }
                final contentWidth = tabs.isEmpty
                    ? 0.0
                    : _tabEdges.last + endPad;
                final listWidth = math.min(contentWidth, maxListWidth);
                /*
             * 左侧是标签条本身，`+` 紧跟在它后面 —— 标签少时贴着最后一条，
             * 标签铺满 `maxListWidth` 后就被宽度卡住、停在窗口按钮左边。
             * 右边空出来的那截留给标题栏拖动。
             */
                return Row(
                  children: [
                    if (tabs.isNotEmpty)
                      SizedBox(
                        width: listWidth,
                        height: DwoMetrics.shellTitlebarHeight,
                        // **横向可滚**：装不下时在这一段里滚，不会顶出
                        // `RenderFlex overflow`。
                        child: Padding(
                          padding: EdgeInsets.only(
                            top: g == null ? DwoMetrics.shellTabBarTop : 0,
                          ),
                          child: DwoScrollFade(
                            axis: Axis.horizontal,
                            fadeColor: context.dwo.surface,
                            edgeFade: DwoMetrics.shellTabBarEdgeFade,
                            child: Listener(
                              key: _listKey,
                              onPointerSignal: _handlePointerSignal,
                              onPointerMove: (e) {
                                _pointer = e.position;
                                if (drag.source != null &&
                                    drag.source == g?.id) {
                                  drag.move(e.position);
                                }
                              },
                              onPointerUp: _release,
                              onPointerCancel: _release,
                              // 拖拽 Proxy 默认可以跟着指针跑到任何地方；用下面的
                              // `dragBoundaryProvider` 限制在标签条视口内，拖到
                              // 最左 / 最右都不会压到搜索区或 `+` 上。
                              child: ReorderableListView.builder(
                                scrollController: _scroll,
                                scrollDirection: Axis.horizontal,
                                buildDefaultDragHandles: false,
                                padding: EdgeInsets.only(
                                  left: slotPad,
                                  right: endPad,
                                ),
                                itemCount: barEntries.length,
                                onReorderStart: (index) {
                                  skipReorder = false;
                                  if (g != null) {
                                    _startDrag(
                                      g.id,
                                      tabs[index],
                                      splitWorkspace,
                                    );
                                  }
                                  _dragIndex = index;
                                  _dragActive = index < barEntries.length
                                      ? barEntries[index].members.any(
                                          (member) => member.id == activeId,
                                        )
                                      : false;
                                  _dragNextActive =
                                      index + 1 < barEntries.length &&
                                      barEntries[index + 1].members.any(
                                        (member) => member.id == activeId,
                                      );
                                  _syncPeel();
                                },
                                onReorderItem: (oldIndex, newIndex) {
                                  if (skipReorder || drag.dismissed) return;
                                  if (g != null &&
                                      ref
                                              .read(shellControllerProvider)
                                              .workspace
                                          is WorkspaceSplit) {
                                    ref
                                        .read(shellControllerProvider.notifier)
                                        .dockTab(
                                          g.tabs[oldIndex],
                                          g.id,
                                          Dock.center,
                                          index: newIndex > oldIndex
                                              ? newIndex + 1
                                              : newIndex,
                                        );
                                    return;
                                  }
                                  final next = [...barEntries];
                                  if (oldIndex < 0 || oldIndex >= next.length) {
                                    return;
                                  }
                                  final moving = next.removeAt(oldIndex);
                                  next.insert(
                                    newIndex.clamp(0, next.length),
                                    moving,
                                  );
                                  ref
                                      .read(shellControllerProvider.notifier)
                                      .reorderTabs([
                                        for (final entry in next)
                                          for (final tab in entry.members)
                                            tab.id,
                                      ]);
                                },
                                // 单栏排序保持标签原样；工作区拖出胶囊时隐藏栏内的拖影，
                                // 避免同一个标签同时出现在两个地方。
                                proxyDecorator: (child, index, _) {
                                  final entry = barEntries[index];
                                  final editingGroup =
                                      splitEditing &&
                                      entry.group != null &&
                                      activeId != null &&
                                      entry.group!.contains(activeId);
                                  final proxy = !editingGroup
                                      ? child
                                      : SplitTabDragFeedback(
                                          title: entry.members.first.title,
                                          width: tabWidth,
                                        );
                                  final clamped = _TabProxyClamp(
                                    key: const ValueKey('tab-drag-proxy'),
                                    viewportKey: _listKey,
                                    insetLeft: slotPad,
                                    insetRight: endPad,
                                    onOffset: _onProxyOffset,
                                    onGone: _onProxyGone,
                                    child: ValueListenableBuilder<double>(
                                      valueListenable: peel.drag,
                                      builder: (context, dragPeel, child) =>
                                          _TabDragPeelScope(
                                            peel: dragPeel,
                                            child: child!,
                                          ),
                                      child: proxy,
                                    ),
                                  );
                                  if (g == null) return clamped;
                                  return ValueListenableBuilder<bool>(
                                    valueListenable: drag.floating,
                                    child: clamped,
                                    builder: (_, floating, child) => Offstage(
                                      offstage: floating,
                                      child: child,
                                    ),
                                  );
                                },
                                itemBuilder: (context, index) {
                                  final entry = barEntries[index];
                                  final group = entry.group;
                                  if (group != null) {
                                    final active =
                                        nav == null &&
                                        settings == null &&
                                        activeId != null &&
                                        group.contains(activeId);
                                    final editing = active && splitEditing;
                                    final groupView = ShellSplitTabView(
                                      group: group,
                                      members: entry.members,
                                      tabWidth: tabWidth,
                                      active: active,
                                      editing: editing,
                                      reorderIndex: index,
                                      leftFoot: _visualSlot(index) == 0
                                          ? slotPad
                                          : foot,
                                    );
                                    final child = editing
                                        ? groupView
                                        : ReorderableDragStartListener(
                                            index: index,
                                            child: groupView,
                                          );
                                    return KeyedSubtree(
                                      key: ValueKey(
                                        'split-group-tab:${group.anchorTabId}',
                                      ),
                                      child: child,
                                    );
                                  }

                                  final tab = entry.tab!;
                                  final tabGroup = splitGroups
                                      .where((group) => group.contains(tab.id))
                                      .firstOrNull;
                                  final tabView = ShellTabView(
                                    workspace: g != null,
                                    focused: tab.id == focusedId,
                                    width: widths[index],
                                    tab: tab,
                                    active:
                                        nav == null &&
                                        settings == null &&
                                        tab.id == activeId,
                                    leftFoot: _visualSlot(index) == 0
                                        ? slotPad
                                        : foot,
                                    // 只有贴着内容区左沿的第一条才有那块月牙：
                                    // 侧栏收起时 Tab 已经右移，悬停色别补到窗口角上。
                                    first:
                                        _visualSlot(index) == 0 && slotPad == 0,
                                    onHoverChanged: (hovered) =>
                                        _setFirstHovered(
                                          hovered && tab.id != activeId,
                                        ),
                                  );
                                  final Widget child;
                                  if (splitEditing) {
                                    // 只有分组外面的会话 Tab 能往分屏里拖；已经在
                                    // 组里的 Tab 和看板 Tab 保持原样，避免拖起来
                                    // 又落不进去。
                                    final draggable =
                                        tab.kind != ShellTabKind.board &&
                                        tabGroup == null;
                                    child = draggable
                                        ? Draggable<String>(
                                            data: tab.id,
                                            rootOverlay: true,
                                            dragAnchorStrategy:
                                                childDragAnchorStrategy,
                                            feedback: SplitTabDragFeedback(
                                              title: tab.title,
                                              width: tabWidth,
                                            ),
                                            childWhenDragging: Opacity(
                                              opacity: 0.42,
                                              child: tabView,
                                            ),
                                            child: tabView,
                                          )
                                        : tabView;
                                  } else {
                                    child = ReorderableDragStartListener(
                                      index: index,
                                      child: tabView,
                                    );
                                  }
                                  return KeyedSubtree(
                                    key: ValueKey(tab.id),
                                    child: child,
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                      ),
                    SizedBox(width: plusGap),
                    _createActions(context, showMenu ? g : null),
                    // Only the space beyond both buttons is draggable.
                    Expanded(child: SizedBox.expand(key: widget.gapKey)),
                  ],
                );
              },
            ),
          ),
        ),
        if (insertion != null)
          Positioned(
            left: insertion,
            top: 5,
            bottom: 3,
            width: 2,
            child: ColoredBox(color: context.dwo.accent),
          ),
      ],
    );
  }
}

/// 只夹住拖拽 Proxy 的**绘制位置**，不改它的逻辑位置。
///
/// 逻辑位置还在视口外时，`ReorderableListView` 会继续自动滚动，把后面的
/// Tab 翻出来；但视觉上 Proxy 已经停在标签条边缘，不会压到搜索区 / `+`。
class _TabProxyClamp extends SingleChildRenderObjectWidget {
  const _TabProxyClamp({
    super.key,
    required this.viewportKey,
    required this.insetLeft,
    required this.insetRight,
    required this.onOffset,
    required this.onGone,
    required super.child,
  });

  final GlobalKey viewportKey;

  /// 视口左边留出多少（收起时那一只左脚的位置）。
  final double insetLeft;

  /// 视口右边留出多少（最后一条 Tab 的右脚，别被裁掉）。
  final double insetRight;

  /// 拖影画到哪儿了：离左边槽位多远（逻辑像素，≥ 0）。
  final ValueChanged<double> onOffset;

  /// 拖影拆掉了：拖拽结束、回位动画也跑完。
  final VoidCallback onGone;

  @override
  _RenderTabProxyClamp createRenderObject(BuildContext context) =>
      _RenderTabProxyClamp(
        viewportKey: viewportKey,
        insetLeft: insetLeft,
        insetRight: insetRight,
        onOffset: onOffset,
        onGone: onGone,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTabProxyClamp renderObject,
  ) {
    renderObject
      ..viewportKey = viewportKey
      ..insetLeft = insetLeft
      ..insetRight = insetRight
      ..onOffset = onOffset
      ..onGone = onGone;
  }
}

class _RenderTabProxyClamp extends RenderProxyBox {
  _RenderTabProxyClamp({
    required this.viewportKey,
    required this.insetLeft,
    required this.insetRight,
    required this.onOffset,
    required this.onGone,
  });

  GlobalKey viewportKey;
  double insetLeft;
  double insetRight;
  ValueChanged<double> onOffset;
  VoidCallback onGone;

  double _detach = 0;

  /// 测试用：最近一帧把 Proxy 往右推了多少（逻辑像素）。
  double debugPaintDx = 0;

  /// 测试用：最近一帧拖影离左边槽位多远（逻辑像素）。
  double get debugDetach => _detach;

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) return;
    final viewportBox =
        viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (viewportBox == null || !viewportBox.hasSize || !hasSize) {
      super.paint(context, offset);
      return;
    }

    final viewport = viewportBox.localToGlobal(Offset.zero) & viewportBox.size;
    final proxy = localToGlobal(Offset.zero) & size;
    // 第一条 Tab 已经贴到标签条左沿（或它自己的槽位）：拖动时也只推到那儿。
    final minLeft = viewport.left + insetLeft;
    final maxRight = viewport.right - insetRight;
    var dx = 0.0;
    if (proxy.left < minLeft) {
      dx = minLeft - proxy.left;
    } else if (proxy.right > maxRight) {
      dx = maxRight - proxy.right;
    }
    debugPaintDx = dx;
    // 拖影离左边槽位多远：内容区左上圆角和 Tab 左反角都按这个距离长。
    // 在 paint 里量最准（自动滚动、左右夹取都算进去了），值推到 post-frame
    // 再发出去，免得绘制阶段标记别人重建。
    final detach = math.max(0.0, proxy.left + dx - minLeft);
    if ((detach - _detach).abs() > 0.25) {
      _detach = detach;
      onOffset(detach);
    }
    context.paintChild(child, offset + Offset(dx, 0));
  }

  @override
  void dispose() {
    onGone();
    super.dispose();
  }
}

/// 拖影专用：把「拉开进度」透给被拖的那条 Tab，让它的左反角跟着拖多远长多大。
///
/// 只挂在 `proxyDecorator` 里，所以只有拖影里那条 Tab 看得到；列表里原位
/// 的那条（以及别的 Tab）拿不到这个作用域，反角还是按静态槽位算。
class _TabDragPeelScope extends InheritedWidget {
  const _TabDragPeelScope({required this.peel, required super.child});

  final double peel;

  static double? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_TabDragPeelScope>()?.peel;

  @override
  bool updateShouldNotify(_TabDragPeelScope oldWidget) =>
      oldWidget.peel != peel;
}
