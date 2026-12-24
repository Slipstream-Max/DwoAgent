part of '../shell_sidebar.dart';

/// 侧栏列表：会话（项目 / 会话）和 inbox 两页之间渐隐渐显。
class _SessionList extends ConsumerWidget {
  const _SessionList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scope = ref.watch(shellControllerProvider.select((s) => s.scope));
    return AnimatedSwitcher(
      duration: DwoMetrics.shellScopeFadeDuration,
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      layoutBuilder: (currentChild, previousChildren) => Stack(
        fit: StackFit.expand,
        children: [...previousChildren, ?currentChild],
      ),
      transitionBuilder: (child, animation) =>
          FadeTransition(opacity: animation, child: child),
      child: KeyedSubtree(
        key: ValueKey(scope),
        child: switch (scope) {
          ShellScope.sessions => const _SessionsList(),
          ShellScope.inbox => const _InboxList(),
        },
      ),
    );
  }
}

/// `Sessions` 页：上面一组「项目」（项目 → 分区 → 会话，稿子 `01 Project` /
/// `06 Overview`），下面一组「会话」（没有项目归属的那些行）。
///
/// 两个分组标题行都能点：点一下整组收起 / 展开。标题行右边挂着这一组自己的
/// 动作 —— 「项目」那行是排序切换 + 新建项目，「会话」那行是新建无项目会话。
class _SessionsList extends ConsumerStatefulWidget {
  const _SessionsList();

  @override
  ConsumerState<_SessionsList> createState() => _SessionsListState();
}

class _SessionsListState extends ConsumerState<_SessionsList> {
  final _scrollController = ScrollController();

  /// 吸顶条现在吸的是哪一组（0 = 项目，1 = 会话）。
  final _pinnedGroup = ValueNotifier(0);

  /// 「会话」组头在滚动内容里的顶边。滚过它，两条组头在视口顶端交接。
  double _sessionsHeaderTop = double.infinity;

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
    _pinnedGroup.dispose();
    super.dispose();
  }

  void _syncPinnedHeader() {
    if (!_scrollController.hasClients) return;
    final group = _scrollController.offset >= _sessionsHeaderTop ? 1 : 0;
    if (group != _pinnedGroup.value) _pinnedGroup.value = group;
  }

  @override
  Widget build(BuildContext context) {
    final projects = ref.watch(
      shellControllerProvider.select((s) => s.projects),
    );
    final workSessions = ref.watch(
      shellControllerProvider.select((s) => s.workSessions),
    );
    final selected = ref.watch(
      shellControllerProvider.select((s) => s.selectedSessionId),
    );
    final mode = ref.watch(shellControllerProvider.select((s) => s.listMode));
    final projectsExpanded = ref.watch(
      shellControllerProvider.select((s) => s.projectsExpanded),
    );
    final sessionsExpanded = ref.watch(
      shellControllerProvider.select((s) => s.sessionsExpanded),
    );
    // 置顶的会话已经挪到上面的置顶区：下面的项目树 / 会话组不再画。
    final pinnedIds = ref
        .watch(shellControllerProvider.select((s) => s.pinnedSessionIds))
        .toSet();
    final controller = ref.read(shellControllerProvider.notifier);
    final items = <_SidebarListItem>[];
    var itemSequence = 0;
    // 每项都是固定高（行 / gap 都有明确的高度），所以「会话」组头在滚动
    // 内容里的位置可以边搭列表边累加出来 —— 吸顶条什么时候交接就靠它。
    final offsets = <double>[0];
    void addItem(String key, WidgetBuilder builder, {required double extent}) {
      items.add(_SidebarListItem(key: key, builder: builder));
      offsets.add(offsets.last + extent);
    }

    void addGap(String key, double height) {
      addItem(
        'gap-$key-${itemSequence++}',
        (_) => SizedBox(height: height),
        extent: height,
      );
    }

    Widget projectDropTarget(
      ShellProject project,
      int projectIndex,
      Widget child, {
      required bool projectHeader,
    }) => _SidebarDropTarget<_ProjectDrag>(
      rowHeight: projectHeader ? DwoMetrics.shellRowHeight : 0,
      accepts: (drag) => drag.id != project.id,
      onDrop: (drag, after) => controller.moveProject(
        projectId: drag.id,
        before: projectIndex + (after ? 1 : 0),
      ),
      child: child,
    );

    void addSession(
      ShellSession session, {
      required ShellProject project,
      required ShellSection section,
      required int sessionIndex,
      required String? parentId,
      required List<_SessionDropSpec> ancestorTargets,
      required bool showLead,
      required bool includeChildren,
      required int projectIndex,
    }) {
      void addChildren(List<_SessionDropSpec> ancestors) {
        if (!includeChildren || !session.expanded) return;
        for (final (index, child) in session.children.indexed) {
          if (!_visibleBelowPin(child, pinnedIds)) continue;
          // 每个子会话前面都留 4（跟原来一样，第一颗也不贴父行）。
          addGap('child-${session.id}-$index', DwoMetrics.shellListGap);
          addSession(
            child,
            project: project,
            section: section,
            sessionIndex: index,
            parentId: session.id,
            ancestorTargets: ancestors,
            showLead: showLead,
            includeChildren: includeChildren,
            projectIndex: projectIndex,
          );
        }
      }

      // 置顶的会话本身从下面挪走；它要是父会话，子会话仍留在项目树里。
      if (pinnedIds.contains(session.id)) {
        addChildren(ancestorTargets);
        return;
      }
      final ownTarget = _SessionDropSpec(
        session: session,
        section: section,
        project: project,
        index: sessionIndex,
        parentId: parentId,
      );
      addItem('session-${session.id}', (context) {
        Widget row = _SidebarDragRow(
          data: _SessionDrag(
            id: session.id,
            title: session.title,
            projectId: project.id,
            sectionId: section.id,
            parentId: parentId,
          ),
          title: session.title,
          height: DwoMetrics.shellRowHeight,
          child: _SessionRow(
            session: session,
            selected: session.id == selected,
            showLead: showLead,
          ),
        );

        // In the tree view, a parent's drop area includes its expanded child
        // rows. Keep that behavior by layering each ancestor target over the
        // visible descendant row. Ancestor targets treat any point in a child
        // row as the end of the ancestor block.
        final targets = [...ancestorTargets, ownTarget];
        for (final target in targets.reversed) {
          row = _SidebarDropTarget<_SessionDrag>(
            rowHeight: identical(target, ownTarget)
                ? DwoMetrics.shellRowHeight
                : 0,
            accepts: (drag) =>
                drag.id != target.session.id &&
                drag.parentId == target.parentId &&
                (target.parentId != null
                    ? drag.sectionId == target.section.id
                    : drag.projectId == target.project.id),
            onDrop: (drag, after) {
              final before = target.index + (after ? 1 : 0);
              if (target.parentId == null) {
                controller.moveSession(
                  sessionId: drag.id,
                  sectionId: target.section.id,
                  before: before,
                );
              } else {
                controller.moveNestedSession(
                  sessionId: drag.id,
                  parentId: target.parentId!,
                  before: before,
                );
              }
            },
            child: row,
          );
        }
        row = projectDropTarget(
          project,
          projectIndex,
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: DwoMetrics.shellListRowInset,
            ),
            child: row,
          ),
          projectHeader: false,
        );
        return row;
      }, extent: DwoMetrics.shellRowHeight);

      addChildren([...ancestorTargets, ownTarget]);
    }

    Widget projectsHeaderRow() => Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: DwoMetrics.shellListRowInset,
      ),
      child: _GroupHeader(
        label: context.tr('项目'),
        expanded: projectsExpanded,
        onPressed: controller.toggleProjectsGroup,
        actions: [
          SquareIconButton(
            semanticLabel: context.tr(
              mode == ShellListMode.sections ? '切换到会话树' : '切换到分区视图',
            ),
            icon: mode == ShellListMode.sections
                ? FLucideIcons.listTree
                : FLucideIcons.list,
            onPressed: controller.toggleListMode,
            size: DwoMetrics.shellRowButton,
          ),
          SquareIconButton(
            semanticLabel: context.tr('新建项目'),
            icon: FLucideIcons.folderPlus,
            onPressed: () => controller.openDialog(ShellDialog.newProject),
            size: DwoMetrics.shellRowButton,
          ),
        ],
      ),
    );

    Widget sessionsHeaderRow() => Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: DwoMetrics.shellListRowInset,
      ),
      child: _GroupHeader(
        label: context.tr('会话'),
        expanded: sessionsExpanded,
        onPressed: controller.toggleSessionsGroup,
        actions: [
          SquareIconButton(
            semanticLabel: context.tr('新建会话'),
            icon: FLucideIcons.plus,
            onPressed: controller.startUnassignedSession,
            size: DwoMetrics.shellRowButton,
          ),
        ],
      ),
    );

    if (projectsExpanded) {
      if (projects.isNotEmpty) {
        addGap('first-project', DwoMetrics.shellListGap);
      }
      for (final (projectIndex, project) in projects.indexed) {
        if (projectIndex > 0) {
          addGap('project-$projectIndex', DwoMetrics.shellListGap);
        }
        addItem('project-${project.id}', (_) {
          final row = Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: DwoMetrics.shellListRowInset,
            ),
            child: _SidebarDragRow(
              data: _ProjectDrag(id: project.id, name: project.name),
              title: project.name,
              height: DwoMetrics.shellRowHeight,
              child: _ProjectRow(
                key: ValueKey('project-row-${project.id}'),
                project: project,
              ),
            ),
          );
          return projectDropTarget(
            project,
            projectIndex,
            row,
            projectHeader: true,
          );
        }, extent: DwoMetrics.shellRowHeight);

        if (!project.expanded) continue;
        addGap('project-content-${project.id}', DwoMetrics.shellListGap);
        for (final (sectionIndex, section) in project.sections.indexed) {
          if (sectionIndex > 0) {
            addGap('section-${section.id}', DwoMetrics.shellListGap);
          }
          if (mode == ShellListMode.sessions) {
            var firstVisible = true;
            for (final (index, session) in section.sessions.indexed) {
              if (!_visibleBelowPin(session, pinnedIds)) continue;
              if (!firstVisible) {
                addGap('session-${session.id}', DwoMetrics.shellListGap);
              }
              firstVisible = false;
              addSession(
                session,
                project: project,
                section: section,
                sessionIndex: index,
                parentId: null,
                ancestorTargets: const [],
                showLead: true,
                includeChildren: true,
                projectIndex: projectIndex,
              );
            }
          } else {
            addItem('section-${section.id}', (_) {
              final header = Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: DwoMetrics.shellListRowInset,
                ),
                child: _SectionHeader(section: section),
              );
              return projectDropTarget(
                project,
                projectIndex,
                header,
                projectHeader: false,
              );
            }, extent: DwoMetrics.shellRowHeight);
            if (section.expanded && section.sessions.isNotEmpty) {
              addGap('section-content-${section.id}', DwoMetrics.shellListGap);
              final slots = _sessionSlots(
                section.sessions,
                hiddenIds: pinnedIds,
              );
              var firstVisible = true;
              for (final slot in slots) {
                if (pinnedIds.contains(slot.session.id)) continue;
                if (!firstVisible) {
                  addGap(
                    'section-session-${slot.session.id}',
                    DwoMetrics.shellListGap,
                  );
                }
                firstVisible = false;
                addSession(
                  slot.session,
                  project: project,
                  section: section,
                  sessionIndex: slot.index,
                  parentId: slot.parentId,
                  ancestorTargets: const [],
                  showLead: false,
                  includeChildren: false,
                  projectIndex: projectIndex,
                );
              }
            }
          }
        }
      }
    }

    // 组头自带 `shellListTopInset` 的顶部留白，所以两组之间的 gap 要减掉
    // 这一截 —— 最后一行到「会话」标题、再到第一条未分类会话的间距，跟
    // 原来的 12 / 28 / 4 完全一致。
    addGap(
      'between-groups',
      DwoMetrics.shellListGap * 3 - DwoMetrics.shellListTopInset,
    );
    _sessionsHeaderTop = DwoMetrics.shellGroupHeaderExtent + offsets.last;
    addItem(
      'sessions-header',
      (_) => _SidebarGroupHeaderBox(child: sessionsHeaderRow()),
      extent: DwoMetrics.shellGroupHeaderExtent,
    );

    if (sessionsExpanded) {
      var firstVisible = true;
      void addWorkGap(String key) {
        if (firstVisible) {
          addGap('first-work-session', DwoMetrics.shellListGap);
          firstVisible = false;
        } else {
          addGap(key, DwoMetrics.shellListGap);
        }
      }

      void addWorkSession(
        ShellWorkSession session, {
        required int sessionIndex,
        required String? parentId,
        required List<_WorkDropSpec> ancestorTargets,
      }) {
        void addChildren(List<_WorkDropSpec> ancestors) {
          if (!session.expanded) return;
          for (final (childIndex, child) in session.children.indexed) {
            if (!_workVisibleBelowPin(child, pinnedIds)) continue;
            addWorkSession(
              child,
              sessionIndex: childIndex,
              parentId: session.id,
              ancestorTargets: ancestors,
            );
          }
        }

        // 置顶的父会话本身挪到上面的置顶区；它下面的子会话仍留在「会话」组树里。
        if (pinnedIds.contains(session.id)) {
          addChildren(ancestorTargets);
          return;
        }
        final ownTarget = _WorkDropSpec(
          session: session,
          index: sessionIndex,
          parentId: parentId,
        );
        addWorkGap('work-gap-${session.id}');
        addItem('work-${session.id}', (_) {
          Widget row = _SidebarDragRow(
            data: _WorkDrag(
              id: session.id,
              title: session.title,
              parentId: parentId,
            ),
            title: session.title,
            height: DwoMetrics.shellRowHeight,
            child: _WorkRow(session: session, selected: selected == session.id),
          );
          final targets = [...ancestorTargets, ownTarget];
          for (final target in targets.reversed) {
            row = _SidebarDropTarget<_WorkDrag>(
              rowHeight: identical(target, ownTarget)
                  ? DwoMetrics.shellRowHeight
                  : 0,
              accepts: (drag) =>
                  drag.id != target.session.id &&
                  drag.parentId == target.parentId,
              onDrop: (drag, after) {
                final before = target.index + (after ? 1 : 0);
                if (target.parentId == null) {
                  controller.moveWorkSession(
                    sessionId: drag.id,
                    before: before,
                  );
                } else {
                  controller.moveNestedSession(
                    sessionId: drag.id,
                    parentId: target.parentId!,
                    before: before,
                  );
                }
              },
              child: row,
            );
          }
          return Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: DwoMetrics.shellListRowInset,
            ),
            child: row,
          );
        }, extent: DwoMetrics.shellRowHeight);

        addChildren([...ancestorTargets, ownTarget]);
      }

      for (final (index, session) in workSessions.indexed) {
        if (!_workVisibleBelowPin(session, pinnedIds)) continue;
        addWorkSession(
          session,
          sessionIndex: index,
          parentId: null,
          ancestorTargets: const [],
        );
      }
    }

    // 列表长度 / 组头位置变了（收起项目、切列表模式…）之后重新对一次
    // 交接状态；滚动本身由 ScrollController 的监听管。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncPinnedHeader();
    });

    // 组头在渐隐层**外面**：列表只在自己的区域里滚，组头永远不会被淡掉。
    return Column(
      children: [
        _PinnedGroupHeader(
          storageKey: 'sidebar-pinned-header',
          index: _pinnedGroup,
          headers: [projectsHeaderRow(), sessionsHeaderRow()],
        ),
        Expanded(
          child: DwoScrollFade(
            fadeColor: DwoWindowGlass.fade(context),
            edgeFade: DwoMetrics.shellListEdgeFade,
            child: ClipRect(
              child: CustomScrollView(
                controller: _scrollController,
                // Keep a modest look-ahead for pointer hit testing and existing
                // sidebar interactions, while avoiding construction of the entire
                // session inventory.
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

class _SidebarListItem {
  const _SidebarListItem({required this.key, required this.builder});

  final String key;
  final WidgetBuilder builder;

  Widget build(BuildContext context) =>
      KeyedSubtree(key: ValueKey(key), child: builder(context));
}

/// 吸顶条：同一位置的一组组头按滚动先后交接 —— **任何时刻只显示一条**。
///
/// 会话页是 `项目 → 会话`，Inbox 是 `进行中 → 已完成 → 更久远`；两边都用它，
/// 只是 [headers] 不同。
///
/// 吸顶条本身**不铺底色**：它是透明的，直接透出侧栏的玻璃底。它在滚动
/// 列表**外面**，列表从它下缘开始滚，所以行永远不会跑到标题底下。
class _PinnedGroupHeader extends StatelessWidget {
  const _PinnedGroupHeader({
    required this.storageKey,
    required this.index,
    required this.headers,
  });

  /// 测试用的 Key（会话 / Inbox 两页交替时会同时挂在树上，Key 各自独立）。
  final String storageKey;

  /// 现在吸的是第几条组头（0 = 第一组）。
  final ValueNotifier<int> index;

  final List<Widget> headers;

  @override
  Widget build(BuildContext context) {
    final title = headers.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(top: DwoMetrics.shellListTopInset),
            child: ValueListenableBuilder<int>(
              valueListenable: index,
              builder: (context, value, _) =>
                  headers[value < headers.length ? value : headers.length - 1],
            ),
          );
    return SizedBox(
      key: ValueKey(storageKey),
      height: DwoMetrics.shellGroupHeaderExtent,
      child: title,
    );
  }
}

/// 列表里的「会话」组头：跟固定组头一样高（留白 + 28）。它滚到列表顶边
/// 时被固定组头接过去，文字不会跳一格。
class _SidebarGroupHeaderBox extends StatelessWidget {
  const _SidebarGroupHeaderBox({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: DwoMetrics.shellGroupHeaderExtent,
    child: Padding(
      padding: const EdgeInsets.only(top: DwoMetrics.shellListTopInset),
      child: child,
    ),
  );
}

class _SessionDropSpec {
  const _SessionDropSpec({
    required this.session,
    required this.section,
    required this.project,
    required this.index,
    required this.parentId,
  });

  final ShellSession session;
  final ShellSection section;
  final ShellProject project;
  final int index;
  final String? parentId;
}

class _WorkDropSpec {
  const _WorkDropSpec({
    required this.session,
    required this.index,
    required this.parentId,
  });

  final ShellWorkSession session;
  final int index;
  final String? parentId;
}

/// 列表里的分组标题行（`项目` / `会话`）：点标题收起 / 展开整组，右边挂这一组
/// 自己的动作按钮。
///
/// 字号 / 高度跟 Inbox 的组头同一档（`shellSectionHeader` 13.5 / 28 高）；
/// 不再画常驻箭头，点标题行仍可收起 / 展开。
///
/// 左端跟下面的项目图标 / 会话标题共用 16 的列：`shellListRowInset` 8 +
/// 行内 8。项目名和项目里的会话在 40，未分组会话在 16。
class _GroupHeader extends StatelessWidget {
  const _GroupHeader({
    required this.label,
    required this.expanded,
    required this.onPressed,
    this.actions = const [],
  });

  final String label;
  final bool expanded;
  final VoidCallback onPressed;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return SizedBox(
      height: DwoMetrics.shellWorkCaptionHeight,
      child: Padding(
        // 行尾留跟项目行一样的一圈 `shellGutter`，动作按钮才不贴着侧栏边。
        padding: const EdgeInsets.only(right: DwoMetrics.shellGutter),
        child: Row(
          spacing: DwoMetrics.shellListGap,
          children: [
            Expanded(
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: DwoAction(
                  expanded: expanded,
                  onPressed: onPressed,
                  child: Container(
                    height: DwoMetrics.shellRowHeight - 8,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        label,
                        style: DwoText.shellSectionHeader.copyWith(
                          color: dwo.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            ...actions,
          ],
        ),
      ),
    );
  }
}
