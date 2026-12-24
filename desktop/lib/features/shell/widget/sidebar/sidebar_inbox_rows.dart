part of '../shell_sidebar.dart';

/// Inbox 那一支：Inbox 式的列表 —— `进行中 / 已完成 / 更久远` 三组，组内按时间
/// 倒序，每行右端挂一个相对时间标签（`now / just now / 1d …`）。
///
/// 这里列的是**所有会话**：项目树里的那些，加上 `Work` 里没有项目归属的
/// 未分类会话 —— 少了后一半，正在 Work 里跑的话题就不会出现在「进行中」。
///
/// 分桶与时间标签都在 `inbox_buckets.dart`（阈值只写在那儿），这里只管画。
/// 行点开跟项目里的会话行同一个动作（`openSession`）。
class _InboxList extends ConsumerStatefulWidget {
  const _InboxList();

  @override
  ConsumerState<_InboxList> createState() => _InboxListState();
}

class _InboxListState extends ConsumerState<_InboxList> {
  final _scrollController = ScrollController();

  /// 吸顶条现在吸的是第几组（`进行中 / 已完成 / 更久远`）。
  final _pinnedSection = ValueNotifier(0);

  /// 第二组起，每组组头贴到吸顶条那一格时的滚动偏移。
  ///
  /// 第一组没有自己的组头（吸顶条就是它），所以这里只记后面的。
  final _sectionSwitches = <double>[];

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_syncPinnedHeader);
  }

  @override
  void dispose() {
    _scrollController
      ..removeListener(_syncPinnedHeader)
      ..dispose();
    _pinnedSection.dispose();
    super.dispose();
  }

  void _syncPinnedHeader() {
    if (!_scrollController.hasClients) return;
    final offset = _scrollController.offset;
    var section = 0;
    for (final (index, switchAt) in _sectionSwitches.indexed) {
      if (offset >= switchAt) section = index + 1;
    }
    if (section != _pinnedSection.value) _pinnedSection.value = section;
  }

  @override
  Widget build(BuildContext context) {
    final pinnedIds = ref
        .watch(shellControllerProvider.select((s) => s.pinnedSessionIds))
        .toSet();
    final sections = inboxSections(
      ref.watch(
        shellControllerProvider.select(
          (s) => [
            for (final project in s.projects)
              for (final section in project.sections) ...section.sessions,
            for (final work in s.workSessions) work.toShell(),
          ],
        ),
      ),
      // 置顶的会话在收件箱里也留在上面的置顶区，不重复进三段列表。
      hiddenIds: pinnedIds,
    );
    final selected = ref.watch(
      shellControllerProvider.select((s) => s.selectedSessionId),
    );
    final items = <_SidebarListItem>[];
    var itemSequence = 0;
    final offsets = <double>[0];
    _sectionSwitches.clear();

    void addItem(String key, WidgetBuilder builder, {required double extent}) {
      items.add(_SidebarListItem(key: key, builder: builder));
      offsets.add(offsets.last + extent);
    }

    void addGap(String key) {
      addItem(
        'inbox-gap-$key-${itemSequence++}',
        (_) => const SizedBox(height: DwoMetrics.shellListGap),
        extent: DwoMetrics.shellListGap,
      );
    }

    for (final (sectionIndex, section) in sections.indexed) {
      if (sectionIndex > 0) {
        addGap('section-${section.group.name}');
        // 这一组的组头是 28 高的行、吸顶条里那格也在同一个高度上：滚到
        // 「组头顶边 = 吸顶条里那行的顶边」时换字，两块矩形完全重合。
        _sectionSwitches.add(DwoMetrics.shellWorkCaptionHeight + offsets.last);
        // 组头固定在列表外面，这里只留等高空档。
        addItem(
          'inbox-header-${section.group.name}',
          (_) => _InboxGroupHeader(label: section.label),
          extent: DwoMetrics.shellWorkCaptionHeight,
        );
      }
      for (final row in section.rows) {
        addGap('row-${row.session.id}');
        addItem(
          'inbox-row-${row.session.id}',
          (_) => Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: DwoMetrics.shellListRowInset,
            ),
            child: _InboxRow(row: row, selected: selected == row.session.id),
          ),
          extent: DwoMetrics.shellInboxRowHeight,
        );
      }
    }

    // 分桶变了（新会话进来 / 状态切换）之后重新对一次吸顶的是哪一组。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncPinnedHeader();
    });

    // 组头在渐隐层**外面**：列表只在自己的区域里滚，组头永远不会被淡掉。
    return Column(
      children: [
        if (sections.isNotEmpty)
          _PinnedGroupHeader(
            storageKey: 'inbox-pinned-header',
            index: _pinnedSection,
            headers: [
              for (final section in sections)
                _InboxGroupHeader(label: section.label),
            ],
          ),
        Expanded(
          child: DwoScrollFade(
            fadeColor: DwoWindowGlass.fade(context),
            edgeFade: DwoMetrics.shellListEdgeFade,
            child: ClipRect(
              child: CustomScrollView(
                controller: _scrollController,
                scrollCacheExtent: const ScrollCacheExtent.pixels(500),
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.only(
                      bottom: DwoMetrics.shellListPadding.bottom,
                    ),
                    sliver: DwoExtentSliver(
                      offsets: offsets,
                      addAutomaticKeepAlives: false,
                      itemBuilder: (context, index) =>
                          items[index].build(context),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Inbox 的组头（`进行中` / `已完成` / `更久远`）：28 高的纯文字行，没有动作。
///
/// 内容里的那一份和吸顶条里的那一份用**同一个** widget —— 交接时字的位置
/// 一点都不差。
class _InboxGroupHeader extends StatelessWidget {
  const _InboxGroupHeader({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: DwoMetrics.shellListRowInset,
      ),
      child: SizedBox(
        height: DwoMetrics.shellWorkCaptionHeight,
        child: Padding(
          padding: DwoMetrics.shellRowPadding,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              context.tr(label),
              style: DwoText.shellSectionHeader.copyWith(
                color: dwo.textPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 右键菜单的锚点 = **指针**（零宽矩形），不是整行。
///
/// 菜单顶边就落在点击位置下面 `shellPopupGap`（4px）的位置，不会再跑到
/// 行上方去"悬空"。
Rect _contextAnchor(TapDownDetails details) =>
    Rect.fromLTWH(details.globalPosition.dx, details.globalPosition.dy, 0, 0);

class _SessionRowGesture extends ConsumerWidget {
  const _SessionRowGesture({
    required this.sessionId,
    required this.selected,
    required this.onOpen,
    required this.child,
  });

  final String sessionId;
  final bool selected;
  final VoidCallback onOpen;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(shellControllerProvider.notifier);
    return DwoAction(
      selected: selected,
      onPressed: onOpen,
      onSecondaryTapDown: (details) =>
          controller.openSessionMenu(sessionId, _contextAnchor(details)),
      child: child,
    );
  }
}

/// Inbox 里的一行 —— Inbox 那种两行排法：
///
/// ```text
/// 会话名字
/// 完成时间              跑着的转圈
/// ```
///
/// 时间放第二行、转圈靠右；没在跑的、从没跑过的都不画状态图标（跑完就给个勾之类
/// 的「完成」标记是多余的，那个时间本身就在说它跑完了）。没看过的会话在最右端
/// 再挂一颗 `$accent` 圆点。
class _InboxRow extends ConsumerWidget {
  const _InboxRow({required this.row, required this.selected});

  final ShellInboxRow row;
  final bool selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final session = row.session;
    // 正摆在眼前（活动 Tab / 分屏窗格）的会话不点未读点。
    final onScreen = ref.watch(
      shellControllerProvider.select((s) => s.isSessionVisible(session.id)),
    );
    final status = _rowStatus(ref, session, onScreen);
    return _HoverRegion(
      builder: (context, hovered) {
        return _SessionRowGesture(
          sessionId: session.id,
          selected: selected,
          onOpen: () =>
              ref.read(shellControllerProvider.notifier).openSession(session),
          child: DwoOuterShadow(
            borderRadius: BorderRadius.circular(DwoMetrics.shellRowRadius),
            color: selected
                ? dwo.selectedShadow.color
                : const Color(0x00000000),
            blurRadius: dwo.selectedShadow.blurRadius,
            offset: dwo.selectedShadow.offset,
            child: Container(
              height: DwoMetrics.shellInboxRowHeight,
              padding: DwoMetrics.shellRowPadding,
              decoration: BoxDecoration(
                color: selected ? dwo.selected : (hovered ? dwo.hover : null),
                borderRadius: BorderRadius.circular(DwoMetrics.shellRowRadius),
              ),
              // 转圈 / 未读圆点跟整行**垂直居中**，不再挂在第二行（时间）上：
              // 两行布局里贴着第二行会显得快掉到行底了，也跟单行的会话行对不齐。
              child: Row(
                spacing: DwoMetrics.shellSegmentItemGap,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          session.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.shellSessionTitle.copyWith(
                            color: dwo.textPrimary,
                          ),
                        ),
                        if (row.time.isNotEmpty) ...[
                          const SizedBox(height: DwoMetrics.shellListGap),
                          Text(
                            row.time,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DwoText.shellWorkCaption.copyWith(
                              color: dwo.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  // 行尾统一只有一格：平时是状态，悬浮换成三个点。
                  ?_rowTrailing(context, session.id, status, hovered),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 一条未分类会话。
///
/// 跟项目里的会话行同一个动作：点一下把它开成标签；选中时给同一颗底
/// （`$selected` + 外阴影），跟会话行对得上。右端**只在跑着时**挂一颗转圈
/// —— 跟项目里的会话行、Inbox 的行同一档。
class _WorkRow extends ConsumerWidget {
  const _WorkRow({required this.session, required this.selected});

  final ShellWorkSession session;
  final bool selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final onScreen = ref.watch(
      shellControllerProvider.select((s) => s.isSessionVisible(session.id)),
    );
    // 有子会话 → chevron（可点收起 / 展开：展开指上、收起指右，与项目会话树一致）；
    // 子会话自己 → `bot`；独立单条未分类会话没有 lead，标题保持在 16 列。
    final hasChildren = session.children.isNotEmpty;
    final IconData? lead;
    if (hasChildren) {
      lead = session.expanded
          ? FLucideIcons.chevronUp
          : FLucideIcons.chevronRight;
    } else {
      lead = session.agent ? FLucideIcons.bot : null;
    }
    final shellSession = session.toShell();

    final status = _rowStatus(ref, shellSession, onScreen);
    return _HoverRegion(
      builder: (context, hovered) {
        return _SessionRowGesture(
          sessionId: session.id,
          selected: selected,
          onOpen: () => ref
              .read(shellControllerProvider.notifier)
              .openSessionById(session.id),
          child: DwoOuterShadow(
            borderRadius: BorderRadius.circular(DwoMetrics.shellRowRadius),
            color: selected
                ? dwo.selectedShadow.color
                : const Color(0x00000000),
            blurRadius: dwo.selectedShadow.blurRadius,
            offset: dwo.selectedShadow.offset,
            child: Container(
              height: DwoMetrics.shellRowHeight,
              // 独立未分类会话没有 lead 图标：左右各 8，标题落在 16；
              // 带父子关系的树节点（父 chevron / 子 bot）走 `4 + 24 + 4` 的 lead 槽，
              // 图标左缘压在 16、标题对齐在 40，与项目会话树完全一致。
              padding: lead != null
                  ? const EdgeInsets.only(
                      left: 4,
                      right: DwoMetrics.shellGutter,
                    )
                  : const EdgeInsets.symmetric(
                      horizontal: DwoMetrics.shellGutter,
                    ),
              decoration: BoxDecoration(
                color: selected ? dwo.selected : (hovered ? dwo.hover : null),
                borderRadius: BorderRadius.circular(DwoMetrics.shellRowRadius),
              ),
              child: Row(
                spacing: DwoMetrics.shellListGap,
                children: [
                  if (lead != null)
                    LeadSlot(
                      child: hasChildren
                          ? MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: DwoAction(
                                expanded: session.expanded,
                                label: context.tr(
                                  session.expanded ? '收起子会话' : '展开子会话',
                                ),
                                onPressed: () => ref
                                    .read(shellControllerProvider.notifier)
                                    .toggleSession(session.id),
                                child: Icon(
                                  lead,
                                  size: DwoMetrics.shellRowIcon,
                                  color: dwo.textPrimary,
                                ),
                              ),
                            )
                          : Icon(
                              lead,
                              size: DwoMetrics.shellRowIcon,
                              color: dwo.textSecondary,
                            ),
                    ),
                  Expanded(
                    child: Text(
                      session.title,
                      style: DwoText.shellSessionTitle.copyWith(
                        color: dwo.textPrimary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  // 行尾统一只有一格：平时是状态，悬浮换成三个点。
                  ?_rowTrailing(context, session.id, status, hovered),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ProjectRow extends ConsumerStatefulWidget {
  const _ProjectRow({super.key, required this.project});

  final ShellProject project;

  @override
  ConsumerState<_ProjectRow> createState() => _ProjectRowState();
}

class _ProjectRowState extends ConsumerState<_ProjectRow> {
  /// `⋯` 自己的位置：`openProjectMenu` 要拿它在窗口坐标系里的矩形当锚点
  /// （跟 `ShellPopupTrigger` 一个路子，浮层由壳层那层统一画）。
  final _menuAnchorKey = GlobalKey();

  /// 整行的位置：菜单右缘要对齐项目行（侧栏内容右缘），不按 `⋯` 自己的
  /// 右缘 —— 它右边还有看板 / 新建两颗按钮。
  final _rowAnchorKey = GlobalKey();

  /// 行尾那颗 `+`：**在这个项目里新建会话** —— 先把「新会话挂在哪个项目」
  /// 选成它，再开一个还没开口的新会话 Tab（`addTab`）。
  void _newSession() {
    // 先把这个项目选成 hero 的当前项目（`selectNewSessionProject` 会把分区
    // 也带到它名下），再开一张还没开口的新会话 Tab。
    final controller = ref.read(shellControllerProvider.notifier);
    controller.selectNewSessionProject(widget.project.name);
    controller.addTab();
  }

  /// `⋯`：弹出「编辑（改名）/ 删除」那张菜单。
  void _openMenu() {
    final box = _menuAnchorKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final rowBox =
        _rowAnchorKey.currentContext?.findRenderObject() as RenderBox?;
    final alignRight = rowBox != null && rowBox.hasSize
        ? rowBox.localToGlobal(Offset(rowBox.size.width, 0)).dx
        : null;

    ref
        .read(shellControllerProvider.notifier)
        .openProjectMenu(
          widget.project.id,
          box.localToGlobal(Offset.zero) & box.size,
          alignEnd: true,
          alignRight: alignRight,
        );
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final project = widget.project;

    return SizedBox(
      key: _rowAnchorKey,
      height: DwoMetrics.shellRowHeight,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // 整行右键 = `⋯` 那张菜单；菜单从**右键位置**往下展开。
        onSecondaryTapDown: (details) => ref
            .read(shellControllerProvider.notifier)
            .openProjectMenu(project.id, _contextAnchor(details)),
        child: Padding(
          padding: const EdgeInsets.only(right: DwoMetrics.shellGutter),
          child: Row(
            spacing: DwoMetrics.shellListGap,
            children: [
              // 项目行**没有箭头**（稿子也没有，有了还跟会话行的 chevron 对不齐）：
              // 点「文件夹 + 名字」这一整块，就把项目下面的分区 / 会话收起 / 展开。
              Expanded(
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: DwoAction(
                    expanded: project.expanded,
                    onPressed: () => ref
                        .read(shellControllerProvider.notifier)
                        .toggleProject(project.id),
                    child: Row(
                      spacing: DwoMetrics.shellListGap,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: LeadSlot(
                            child: Icon(
                              FLucideIcons.folderOpen,
                              size: DwoMetrics.shellRowIcon,
                              color: dwo.textPrimary,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            project.name,
                            style: DwoText.shellRow.copyWith(
                              color: dwo.textPrimary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              // `⋯`：编辑改名 / 删掉这个项目（`ProjectMenuPopup`）；
              // 旁边那颗 `squareKanban` 开这个项目的看板。
              RowAction(
                key: _menuAnchorKey,
                semanticLabel: "${project.name} ${context.tr('更多操作')}",
                icon: FLucideIcons.ellipsis,
                onPressed: _openMenu,
              ),
              RowAction(
                semanticLabel: "${project.name} ${context.tr('打开项目看板')}",
                icon: FLucideIcons.squareKanban,
                onPressed: () => ref
                    .read(shellControllerProvider.notifier)
                    .openBoard(project.id),
              ),
              RowAction(
                semanticLabel: "${project.name} ${context.tr('在项目中新建会话')}",
                icon: FLucideIcons.plus,
                onPressed: _newSession,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
