part of '../chat_session_capsule.dart';

extension _InlineActivity on _ChatSessionCapsuleState {
  Widget _activityRow(List<Map> plan, String sessionId, bool active) {
    final d = context.dwo;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        DwoMetrics.shellComposerSideInset,
        2,
        DwoMetrics.shellComposerSideInset,
        6,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: DwoMetrics.shellComposerWidth,
          ),
          child: Row(
            children: [
              CompositedTransformTarget(
                link: _link,
                child: TapRegion(
                  groupId: _tapGroupId,
                  child: Material(
                    color: _overview.isOpen ? d.hover : d.surface,
                    borderRadius: BorderRadius.circular(8),
                    child: DwoAction(
                      key: const ValueKey('capsule-overview-btn'),
                      onPressed: () => _toggleOverview(sessionId),
                      radius: 8,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 6,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 6,
                          children: [
                            Stack(
                              clipBehavior: Clip.none,
                              children: [
                                Icon(
                                  FLucideIcons.squareMenu,
                                  size: 15,
                                  color: d.textPrimary,
                                ),
                                if (active)
                                  Positioned(
                                    right: -2,
                                    bottom: -2,
                                    child: _capsuleStatusDot(d.accent),
                                  ),
                              ],
                            ),
                            Text(
                              context.tr('活动详情'),
                              style: DwoText.shellMenuMeta.copyWith(
                                color: d.textPrimary,
                              ),
                            ),
                            Icon(
                              _overview.isOpen
                                  ? FLucideIcons.chevronDown
                                  : FLucideIcons.chevronUp,
                              size: 13,
                              color: d.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const Spacer(),
              if (plan.isNotEmpty)
                Flexible(
                  flex: 6,
                  child: _TaskProgress(key: ValueKey(sessionId), entries: plan),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _workspaceMenu() {
    final d = context.dwo;
    final shell = ref.read(shellControllerProvider);
    final ctl = ref.read(shellControllerProvider.notifier);
    final source = _resolveTabId(shell);
    final tab = shell.tabs.where((t) => t.id == source).firstOrNull;
    final id = tab?.sessionId;
    if (id == null) return const SizedBox.shrink();
    final session = ref.read(activeAcpSessionProvider);
    final book = ref.read(openUiBookProvider(id));
    final changes = _collectLatestChanges();
    final children = shell.sessionById(id)?.children ?? const <ShellSession>[];
    final tasks = session == null
        ? const <ShellChatRun>[]
        : collectBackgroundTasks(session);
    final messages = _fetchedA2aSessionId == id && _fetchedA2a != null
        ? _fetchedA2a!
        : _deriveLiveA2a(session, shell);
    void open(
      WorkspacePage page, {
      String? object,
      String? path,
      String? title,
    }) {
      _removeOverlay();
      ctl.openView(
        WorkspaceTarget(page, id, object: object, path: path),
        source: source,
        title: title,
      );
    }

    Widget section(
      IconData icon,
      String label,
      int count,
      bool expanded,
      VoidCallback toggle,
      VoidCallback onTap,
      List<Widget> items,
    ) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: _capsulePopupItem(
                  leading: icon,
                  title: context.tr(label),
                  onPressed: onTap,
                  trailingWidget: _CapsuleCountBadge(label: '$count'),
                ),
              ),
              DwoIconButton(
                icon: expanded
                    ? FLucideIcons.chevronDown
                    : FLucideIcons.chevronRight,
                iconSize: 13,
                size: 28,
                radius: DwoMetrics.shellPillRadius,
                color: d.textSecondary,
                variant: DwoIconButtonVariant.plain,
                semanticLabel: context.tr(expanded ? '收起' : '展开'),
                onPressed: () {
                  toggle();
                  _overview.markNeedsBuild();
                },
              ),
            ],
          ),
          if (expanded)
            for (final item in items)
              Padding(padding: const EdgeInsets.only(left: 13), child: item),
        ],
      );
    }

    Widget status(String value, {bool running = false}) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (running) ...[
          _capsuleStatusDot(const Color(0xFF28AE70)),
          const SizedBox(width: 5),
        ],
        Text(
          context.tr(value),
          style: DwoText.shellMenuMeta.copyWith(color: d.textSecondary),
        ),
      ],
    );
    final box = context.findRenderObject() as RenderBox?;
    final y = box?.localToGlobal(Offset.zero).dy ?? 430;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: (y - 16).clamp(100, 460)),
      child: DwoPopupPanel(
        key: const ValueKey('capsule-overview-popover'),
        width: 282,
        child: dwoScrollView(
          child: DwoPopupGroup(
            children: [
              _capsulePopupItem(
                title: context.tr('会话时间线'),
                leading: FLucideIcons.route,
                onPressed: () => open(WorkspacePage.timeline),
              ),
              ListenableBuilder(
                listenable: book,
                builder: (context, _) {
                  final views = book.pages;
                  if (views.isEmpty) return const SizedBox.shrink();
                  Widget shortcut(int i) => _capsulePopupItem(
                    title: views[i].title,
                    leading: FLucideIcons.blocks,
                    onPressed: () => open(
                      WorkspacePage.openui,
                      object: views[i].id,
                      title: views[i].title,
                    ),
                  );
                  return views.length == 1
                      ? shortcut(0)
                      : section(
                          FLucideIcons.blocks,
                          context.tr(WorkspacePage.openui.label),
                          views.length,
                          _viewsExpanded,
                          () => _viewsExpanded = !_viewsExpanded,
                          () => open(WorkspacePage.openui),
                          [
                            if (_viewsExpanded)
                              for (var i = 0; i < views.length; i++)
                                shortcut(i),
                          ],
                        );
                },
              ),
              _capsulePopupItem(
                title: context.tr('本轮修改'),
                leading: FLucideIcons.fileDiff,
                onPressed: () => open(WorkspacePage.changes),
                trailingWidget: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 5,
                  children: [
                    Text(
                      '+${changes.fold<int>(0, (n, f) => n + f.added)}',
                      style: DwoText.shellMenuMeta.copyWith(
                        color: d.chatDiffAddText,
                      ),
                    ),
                    Text(
                      '−${changes.fold<int>(0, (n, f) => n + f.removed)}',
                      style: DwoText.shellMenuMeta.copyWith(
                        color: d.chatDiffDelText,
                      ),
                    ),
                  ],
                ),
              ),
              Consumer(
                builder: (context, ref, _) {
                  final files = ref
                      .watch(sessionArtifactsProvider(id))
                      .asData
                      ?.value;
                  return section(
                    FLucideIcons.packageOpen,
                    '产物',
                    files?.paths.length ?? 0,
                    _changesExpanded,
                    () => _changesExpanded = !_changesExpanded,
                    () => open(WorkspacePage.outputs),
                    [
                      if (files != null)
                        for (final (i, path) in files.paths.indexed)
                          _capsulePopupItem(
                            title: files.labels[i],
                            leading: FLucideIcons.fileText,
                            onPressed: () => open(
                              WorkspacePage.file,
                              path: path,
                              title: files.labels[i],
                            ),
                          ),
                    ],
                  );
                },
              ),
              if (session != null &&
                  (session.questionnaires.isNotEmpty ||
                      session.permissions.isNotEmpty))
                _capsulePopupItem(
                  title: context.tr(
                    session.permissions.isNotEmpty ? '等待确认' : '等待回答',
                  ),
                  leading: FLucideIcons.messageCircleQuestionMark,
                  onPressed: () =>
                      open(WorkspacePage.agent, object: id, title: tab!.title),
                ),
              if (children.isNotEmpty) ...[
                const DwoPopupSeparator(inset: 0),
                section(
                  FLucideIcons.bot,
                  '子 Agent',
                  children.length,
                  _subagentsExpanded,
                  () => _subagentsExpanded = !_subagentsExpanded,
                  () => open(
                    WorkspacePage.agent,
                    object: children.first.id,
                    title: children.first.title,
                  ),
                  [
                    for (final a in children)
                      Builder(
                        builder: (_) {
                          final state = sessionSummaryActivity(
                            a,
                            summary: ctl.sessionSummary(a.id),
                            overview: true,
                          );
                          final waiting = messages.any(
                            (m) => m.peerId == a.id && m.inbound,
                          );
                          return _capsulePopupItem(
                            leading: FLucideIcons.bot,
                            title: a.title,
                            onPressed: () => open(
                              WorkspacePage.agent,
                              object: a.id,
                              title: a.title,
                            ),
                            trailingWidget: status(
                              waiting
                                  ? '等待 Agent 回复'
                                  : switch (state) {
                                      SessionActivity.approval => '待确认',
                                      SessionActivity.running => '运行中',
                                      SessionActivity.failed => '失败',
                                      _ => '已完成',
                                    },
                              running: state == SessionActivity.running,
                            ),
                          );
                        },
                      ),
                  ],
                ),
              ],
              if (tasks.isNotEmpty) ...[
                const DwoPopupSeparator(inset: 0),
                section(
                  FLucideIcons.squareTerminal,
                  '后台终端',
                  tasks.length,
                  _bgTasksExpanded,
                  () => _bgTasksExpanded = !_bgTasksExpanded,
                  () => open(
                    WorkspacePage.terminal,
                    object: tasks.first.terminalId,
                    title: tasks.first.displayTitle,
                  ),
                  [
                    for (final run in tasks)
                      _capsulePopupItem(
                        leading: FLucideIcons.terminal,
                        title: run.displayTitle,
                        trailingWidget: status(
                          run.running ? '运行中' : run.status,
                          running: run.running,
                        ),
                        onPressed: () => open(
                          WorkspacePage.terminal,
                          object: run.terminalId,
                          title: run.displayTitle,
                        ),
                      ),
                  ],
                ),
              ],
              if (messages.isNotEmpty) ...[
                const DwoPopupSeparator(inset: 0),
                for (final m in messages)
                  _capsulePopupItem(
                    title: m.peerTitle,
                    leading: m.inbound
                        ? FLucideIcons.arrowDownLeft
                        : FLucideIcons.arrowUpRight,
                    trailingWidget: status(
                      m.inbound ? '等待 Agent 回复' : '等待对方回复',
                    ),
                    onPressed: () => open(
                      WorkspacePage.agent,
                      object: m.peerId,
                      title: m.peerTitle,
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _TaskProgress extends StatefulWidget {
  const _TaskProgress({super.key, required this.entries});
  final List<Map> entries;
  @override
  State<_TaskProgress> createState() => _TaskProgressState();
}

class _TaskProgressState extends State<_TaskProgress> {
  final portal = OverlayPortalController();
  final link = LayerLink();
  final tapGroup = Object();
  @override
  Widget build(BuildContext context) {
    final d = context.dwo;
    final done = widget.entries.where((e) => e['status'] == 'completed').length;
    final total = widget.entries.length;
    return Align(
      alignment: Alignment.centerRight,
      child: OverlayPortal(
        controller: portal,
        overlayChildBuilder: (_) {
          final box = context.findRenderObject() as RenderBox;
          final y = box.localToGlobal(Offset.zero).dy;
          return Stack(
            children: [
              CompositedTransformFollower(
                link: link,
                targetAnchor: Alignment.topRight,
                followerAnchor: Alignment.bottomRight,
                offset: const Offset(0, -6),
                showWhenUnlinked: false,
                child: TapRegion(
                  groupId: tapGroup,
                  onTapOutside: (_) => portal.hide(),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: (y - 16).clamp(96, 400),
                    ),
                    child: DwoPopupPanel(
                      width: math.min(
                        310,
                        MediaQuery.sizeOf(context).width - 24,
                      ),
                      child: Material(
                        color: Colors.transparent,
                        child: dwoScrollView(
                          primary: false,
                          padding: const EdgeInsets.symmetric(vertical: 5),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final entry in widget.entries)
                                _OverviewPlanRow(
                                  content: entry['content']?.toString() ?? '',
                                  status:
                                      entry['status']?.toString() ?? 'pending',
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
        child: CompositedTransformTarget(
          link: link,
          child: TapRegion(
            groupId: tapGroup,
            child: Material(
              color: d.surface,
              borderRadius: BorderRadius.circular(8),
              child: DwoAction(
                onPressed: portal.toggle,
                radius: 8,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 6,
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 7,
                      children: [
                        Text(
                          context.tr('待办'),
                          style: DwoText.shellMenuMeta.copyWith(
                            color: d.textPrimary,
                          ),
                        ),
                        SizedBox(
                          width: 60,
                          child: LinearProgressIndicator(
                            value: done / total,
                            minHeight: 4,
                            borderRadius: BorderRadius.circular(4),
                            color: d.accent,
                            backgroundColor: d.border,
                          ),
                        ),
                        Text(
                          '$done/$total',
                          style: DwoText.shellMenuMeta.copyWith(
                            color: d.textSecondary,
                          ),
                        ),
                        Icon(
                          FLucideIcons.chevronUp,
                          size: 13,
                          color: d.textSecondary,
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
    );
  }
}
