part of '../chat_body.dart';

typedef _Resource = ({
  WorkspaceTarget target,
  String title,
  String detail,
  String status,
});
typedef _LauncherEntry = ({_Resource row, int time, bool active});

// Keep the main launcher short without hiding a live job. The full set is
// still available to search and to the individual resource pages.
List<_LauncherEntry> _recentActivity(List<_LauncherEntry> entries) {
  final ordered = entries.indexed.toList()
    ..sort((left, right) {
      final (i, a) = left;
      final (j, b) = right;
      if (a.active != b.active) return a.active ? -1 : 1;
      final byTime = b.time.compareTo(a.time);
      return byTime != 0 ? byTime : i.compareTo(j);
    });
  return [for (final (_, entry) in ordered) entry];
}

String _agentStatus(SessionActivity activity) => switch (activity) {
  SessionActivity.approval => '待确认',
  SessionActivity.running => '运行中',
  SessionActivity.completed => '已完成',
  SessionActivity.failed => '失败',
  SessionActivity.idle => '空闲',
};

typedef _WorkspaceRun = ({ShellChatRun run, int time});

List<_WorkspaceRun> _workspaceRuns(
  WidgetRef ref,
  String id,
  List<ShellChatTurn> turns,
) {
  final session = ref.watch(acpSessionProvider(id));
  final runs = <String, _WorkspaceRun>{};
  void add(ShellChatRun run, [int? turnTime]) {
    final key = run.terminalId;
    if (key == null || key.isEmpty) return;
    runs[key] = (
      run: run,
      time: run.recordedAtMs ?? runs[key]?.time ?? turnTime ?? 0,
    );
  }

  for (final turn in turns) {
    for (final group in turn.blocks.whereType<ShellChatToolGroup>()) {
      for (final run in group.tools.whereType<ShellChatRun>()) {
        add(run, turn.startedAtMs);
      }
    }
    for (final run in turn.backgroundRuns) {
      add(run, turn.startedAtMs);
    }
  }
  if (session != null) {
    for (final run in collectBackgroundTasks(session)) {
      add(run);
    }
  }
  return runs.values.toList().reversed.toList();
}

class WorkspaceView extends ConsumerWidget {
  const WorkspaceView({super.key, required this.tab});
  final ShellTab tab;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final target = tab.target!;
    if (target.page == WorkspacePage.openui) {
      if (target.owner == null) return _empty(context, '请先打开会话');
      return _SessionUiPage(target: target, tabId: tab.id);
    }
    final id = target.owner;
    final shell = ref.watch(shellControllerProvider);
    final ctl = ref.read(shellControllerProvider.notifier);
    final turns = id == null
        ? const <ShellChatTurn>[]
        : ref.watch(chatForSessionProvider(id)) ?? const <ShellChatTurn>[];
    final parent = id == null ? null : shell.sessionById(id);
    final agents = <_Resource>[];
    final activity = <_LauncherEntry>[];
    for (final a in parent?.children ?? const <ShellSession>[]) {
      final info = ctl.sessionSummary(a.id);
      final state = watchSessionActivity(ref, a, overview: true);
      final row = (
        target: WorkspaceTarget(WorkspacePage.agent, id, object: a.id),
        title: a.title,
        detail: info?.model ?? '',
        status: _agentStatus(state),
      );
      agents.add(row);
      if (target.page == WorkspacePage.launcher) {
        activity.add((
          row: row,
          time: info?.updatedAtMs ?? a.finishedAtMs ?? info?.createdAtMs ?? 0,
          active:
              state == SessionActivity.approval ||
              state == SessionActivity.running,
        ));
      }
    }
    final runs =
        id != null &&
            (target.page == WorkspacePage.terminal ||
                target.page == WorkspacePage.launcher)
        ? _workspaceRuns(ref, id, turns)
        : const <_WorkspaceRun>[];
    final terminals = <_Resource>[
      for (final (:run, time: _) in runs)
        (
          target: WorkspaceTarget(
            WorkspacePage.terminal,
            id,
            object: run.terminalId,
          ),
          title: run.displayTitle,
          detail:
              (run.summary?.trim().isEmpty ?? true) ||
                  run.displayTitle == run.command
              ? ''
              : run.command.replaceAll(RegExp(r'\s+'), ' ').trim(),
          status: run.status,
        ),
    ];
    void choose(_Resource row, {bool split = false}) => ctl.openView(
      row.target,
      source: tab.id,
      title: row.title,
      replace: !split,
    );
    if (target.page == WorkspacePage.launcher) {
      final artifacts = id == null
          ? const <String>[]
          : ref.watch(sessionArtifactsProvider(id)).asData?.value.paths ??
                const <String>[];
      final latest = turns.lastOrNull;
      final latestTime = latest?.completedAtMs ?? latest?.startedAtMs ?? 0;
      final recentPaths = artifacts.isEmpty || latest == null
          ? const <String>{}
          : chatArtifactPaths(latest.blocks).toSet();
      for (final (i, item) in runs.indexed) {
        activity.add((
          row: terminals[i],
          active: item.run.running,
          time: item.time,
        ));
      }
      for (final path in artifacts) {
        activity.add((
          row: (
            target: WorkspaceTarget(WorkspacePage.file, id, path: path),
            title: _fileNameOf(path),
            detail: _directoryOf(path),
            status: '产物',
          ),
          time: recentPaths.contains(path) ? latestTime : 0,
          active: false,
        ));
      }
      if (latest != null) {
        for (final change in _collectTurnChanges(latest.blocks)) {
          activity.add((
            row: (
              target: WorkspaceTarget(
                WorkspacePage.changes,
                id,
                object: latest.id,
                path: change.path,
              ),
              title: change.fileName,
              detail: change.directory,
              status: '+${change.added} −${change.removed}',
            ),
            time: latestTime,
            active: false,
          ));
        }
      }
      Widget launcher(List<_LauncherEntry> entries) => _Launcher(
        tab: tab,
        choose: choose,
        session: parent?.title,
        resources: _recentActivity(entries),
      );
      if (id == null) return launcher(activity);
      final book = ref.watch(openUiBookProvider(id));
      return ListenableBuilder(
        listenable: book,
        builder: (context, _) => launcher([
          ...activity,
          for (final item in book.pages)
            (
              row: (
                target: WorkspaceTarget(
                  WorkspacePage.openui,
                  id,
                  object: item.id,
                ),
                title: item.title,
                detail: context.tr(WorkspacePage.openui.label),
                status: '',
              ),
              time: item.time,
              active: false,
            ),
        ]),
      );
    }
    if (id == null) return const SizedBox.shrink();
    if (target.page == WorkspacePage.agent ||
        target.page == WorkspacePage.terminal) {
      final agent = target.page == WorkspacePage.agent;
      final rows = agent ? agents : terminals;
      final chosen = rows
          .where((r) => r.target.object == target.object)
          .firstOrNull;
      if (target.object == null && rows.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted &&
              ref.read(shellControllerProvider).activeTab?.target == target) {
            choose(rows.first);
          }
        });
      }
      final run = runs
          .where((r) => r.run.terminalId == target.object)
          .firstOrNull
          ?.run;
      if (!agent) {
        return _TerminalView(tab: tab, rows: rows, run: run, choose: choose);
      }
      return _ResourceFrame(
        target: target,
        title: chosen?.title ?? tab.title,
        rows: rows,
        choose: choose,
        child: target.object == null
            ? _empty(context, '暂无子 Agent')
            : ShellSplitPane(key: ValueKey(target.object), tab: tab),
      );
    }
    return switch (target.page) {
      WorkspacePage.timeline => _TimelineView(
        tab: tab,
        turns: turns,
        title: parent?.title ?? tab.title,
      ),
      WorkspacePage.btw => _Btw(tab: tab, turns: turns),
      WorkspacePage.file || WorkspacePage.folder => _FilePage(tab: tab),
      _ => _Review(tab: tab, turns: turns),
    };
  }
}

Widget _empty(BuildContext context, String label) => Center(
  child: Text(
    context.tr(label),
    style: TextStyle(fontSize: 13, color: context.dwo.textSecondary),
  ),
);

Widget _action(
  BuildContext context,
  IconData icon,
  String label,
  VoidCallback? onPressed, {
  Color? color,
}) => Tooltip(
  message: context.tr(label),
  child: DwoIconButton(
    semanticLabel: context.tr(label),
    icon: icon,
    size: 30,
    iconSize: 16,
    radius: DwoMetrics.shellPillRadius,
    variant: DwoIconButtonVariant.plain,
    color: color ?? context.dwo.textSecondary,
    onPressed: onPressed,
  ),
);

class _ResourceFrame extends StatefulWidget {
  const _ResourceFrame({
    required this.target,
    this.leading,
    required this.title,
    required this.rows,
    required this.choose,
    required this.child,
    this.actions = const [],
    this.side,
    this.header,
  });
  final WorkspaceTarget target;
  final Widget? leading;
  final String title;
  final List<_Resource> rows;
  final ValueChanged<_Resource> choose;
  final Widget child;
  final List<Widget> actions;
  final Widget? side, header;
  @override
  State<_ResourceFrame> createState() => _ResourceFrameState();
}

class _ResourceFrameState extends State<_ResourceFrame> {
  bool? open;
  @override
  Widget build(BuildContext context) {
    final d = context.dwo;
    final target = widget.target;
    return LayoutBuilder(
      builder: (context, c) {
        final narrow = c.maxWidth < 490;
        final hasList =
            target.page != WorkspacePage.openui ||
            widget.rows.length > 1 ||
            (widget.rows.isNotEmpty &&
                widget.rows.first.target.object != target.object);
        final show = hasList && (open ?? !narrow);
        void choose(_Resource row) {
          widget.choose(row);
          if (narrow) setState(() => open = false);
        }

        final list = Container(
          width: narrow
              ? math.min(275.0, c.maxWidth * .83)
              : (c.maxWidth * .33).clamp(212.0, 275.0),
          decoration: BoxDecoration(
            color: d.surface,
            border: Border(left: BorderSide(color: d.border)),
          ),
          child:
              widget.side ??
              ListView(
                padding: const EdgeInsets.all(8),
                children: [
                  for (final row in widget.rows)
                    _InboxRow(
                      row: row,
                      selected: target.object == row.target.object,
                      onTap: () => choose(row),
                    ),
                ],
              ),
        );
        return Column(
          children: [
            _WorkspaceBar(
              title: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ?widget.leading,
                  Flexible(
                    child: _WorkspaceMenu(
                      label: context.tr('切换'),
                      width: math.min(340, c.maxWidth - 20),
                      alignLeft: true,
                      enabled: hasList && widget.rows.isNotEmpty,
                      choices: () => [
                        for (final row in widget.rows)
                          (
                            label: row.title,
                            selected:
                                target.object == row.target.object &&
                                target.page == row.target.page,
                            select: () => choose(row),
                          ),
                      ],
                      child: _WorkspaceTitle(
                        icon: WorkspaceIcon(target.page, color: d.accent),
                        title: widget.title,
                        chevron: hasList && widget.rows.isNotEmpty,
                      ),
                    ),
                  ),
                  ...widget.actions,
                ],
              ),
              actions: [
                if (hasList)
                  _action(
                    context,
                    FLucideIcons.panelRight,
                    show ? '收起列表' : '展开列表',
                    () => setState(() => open = !show),
                    color: show ? d.accent : null,
                  ),
              ],
            ),
            ?widget.header,
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: widget.child),
                      if (show && !narrow) list,
                    ],
                  ),
                  if (show && narrow) ...[
                    GestureDetector(
                      onTap: () => setState(() => open = false),
                      child: ColoredBox(color: d.scrim.withValues(alpha: .14)),
                    ),
                    Align(alignment: Alignment.centerRight, child: list),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _InboxRow extends StatefulWidget {
  const _InboxRow({
    required this.row,
    required this.selected,
    required this.onTap,
    this.split,
    this.active = false,
    this.trailing,
  });
  final _Resource row;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? split;
  final bool active;
  final Widget? trailing;
  @override
  State<_InboxRow> createState() => _InboxRowState();
}

class _InboxRowState extends State<_InboxRow> {
  bool hover = false;
  @override
  Widget build(BuildContext context) {
    final d = context.dwo;
    final row = widget.row;
    return MouseRegion(
      onEnter: (_) => setState(() => hover = true),
      onExit: (_) => setState(() => hover = false),
      child: Material(
        color: widget.selected
            ? d.accent.withValues(alpha: .16)
            : hover
            ? d.hover
            : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: DwoAction(
          radius: 8,
          onPressed: widget.onTap,
          child: Container(
            height: 52,
            padding: const EdgeInsets.symmetric(horizontal: 9),
            child: Row(
              children: [
                WorkspaceIcon(
                  row.target.page,
                  color: widget.split == null ? d.accent : d.textSecondary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        row.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: widget.selected ? d.accent : d.textPrimary,
                          fontWeight: widget.selected
                              ? FontWeight.w600
                              : FontWeight.w500,
                          fontSize: 13.5,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          row.detail,
                          if (row.status.isNotEmpty) context.tr(row.status),
                        ].where((e) => e.isNotEmpty).join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: d.textSecondary),
                      ),
                    ],
                  ),
                ),
                if (widget.active)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Icon(
                      row.status == '待确认'
                          ? FLucideIcons.clock
                          : FLucideIcons.activity,
                      size: 14,
                      color: row.status == '待确认' ? d.warning : d.accent,
                    ),
                  ),
                ?widget.trailing,
                if (hover && widget.split != null)
                  _action(
                    context,
                    FLucideIcons.columns2,
                    '在右侧打开',
                    widget.split,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Launcher extends ConsumerStatefulWidget {
  const _Launcher({
    required this.tab,
    required this.resources,
    required this.choose,
    this.session,
  });
  final ShellTab tab;
  final List<_LauncherEntry> resources;
  final String? session;
  final void Function(_Resource row, {bool split}) choose;
  @override
  ConsumerState<_Launcher> createState() => _LauncherState();
}

class _LauncherState extends ConsumerState<_Launcher> {
  static const choices = [
    WorkspacePage.timeline,
    WorkspacePage.changes,
    WorkspacePage.agent,
    WorkspacePage.terminal,
    WorkspacePage.btw,
    WorkspacePage.openui,
  ];
  final pinned = choices.toSet();
  String query = '', filter = '';
  final picker = GlobalKey<_WorkspaceMenuState>();
  (WorkspacePage, bool)? pending;
  WorkspacePage? hover;
  @override
  void initState() {
    super.initState();
    _readPins();
  }

  Future<void> _readPins() async {
    try {
      final saved = await ref.read(storageProvider).read('workspace.pins');
      if (mounted && saved is List) {
        setState(() => pinned.removeWhere((p) => !saved.contains(p.name)));
      }
    } catch (_) {}
  }

  List<_MenuChoice> _sessions() {
    final shell = ref.read(shellControllerProvider);
    final sessions = <String, String>{
      for (final tab in shell.tabs)
        if (tab.kind == ShellTabKind.session && tab.sessionId != null)
          tab.sessionId!: tab.title,
      for (final project in shell.projects)
        for (final section in project.sections)
          for (final s in section.sessions) s.id: s.title,
      for (final work in shell.workSessions) work.id: work.title,
    };
    return [
      for (final entry in sessions.entries)
        (
          label: entry.value,
          selected: entry.key == widget.tab.ownerId,
          select: () {
            if (entry.key == widget.tab.ownerId) return;
            final ctl = ref.read(shellControllerProvider.notifier);
            final request = pending;
            setState(() {
              query = '';
              filter = '';
              hover = null;
            });
            if (request == null || request.$2) {
              ctl.openView(
                WorkspaceTarget(WorkspacePage.launcher, entry.key),
                source: widget.tab.id,
                replace: true,
              );
            }
            if (request != null) {
              _open(request.$1, entry.key, split: request.$2);
            }
          },
        ),
    ];
  }

  void _open(WorkspacePage page, String? owner, {bool split = false}) {
    if (owner == null) {
      pending = (page, split);
      picker.currentState?.show();
      return;
    }
    widget.choose((
      target: WorkspaceTarget(page, owner),
      title: context.tr(page.label),
      status: '',
      detail: '',
    ), split: split);
  }

  @override
  Widget build(BuildContext context) {
    final d = context.dwo;
    final owner = widget.tab.ownerId;
    final needle = query.trim().toLowerCase();
    final pages = widget.resources.map((e) => e.row.target.page).toSet();
    final activeFilter = pages.any((p) => p.name == filter) ? filter : '';
    final rows = <_LauncherEntry>[];
    for (final entry in widget.resources) {
      if (needle.isEmpty && rows.length >= 10 && !entry.active) break;
      final r = entry.row;
      if (activeFilter.isNotEmpty && r.target.page.name != activeFilter) {
        continue;
      }
      if (needle.isNotEmpty &&
          !'${r.title} ${r.detail}'.toLowerCase().contains(needle)) {
        continue;
      }
      rows.add(entry);
    }
    final title =
        widget.session ??
        (owner == null
            ? context.tr('选择会话')
            : ref.watch(
                    shellControllerProvider.select(
                      (s) => s.tabs
                          .where(
                            (t) =>
                                t.kind == ShellTabKind.session &&
                                t.sessionId == owner,
                          )
                          .firstOrNull
                          ?.title,
                    ),
                  ) ??
                  context.tr('当前会话'));
    return Column(
      children: [
        _WorkspaceBar(
          title: LayoutBuilder(
            builder: (_, size) => _WorkspaceMenu(
              key: picker,
              label: context.tr('选择会话'),
              alignLeft: true,
              width: math.min(DwoMetrics.shellPopupPickerWidth, size.maxWidth),
              searchHint: context.tr('搜索会话'),
              emptyLabel: '请先打开会话',
              choices: _sessions,
              onClose: () => pending = null,
              child: _WorkspaceTitle(
                icon: Icon(
                  FLucideIcons.messageSquare,
                  size: 16,
                  color: d.accent,
                ),
                title: title,
              ),
            ),
          ),
        ),
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: ListView(
                key: ValueKey(owner),
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(
                  horizontal: 22,
                  vertical: 18,
                ),
                children: [
                  Row(
                    children: [
                      Text(
                        context.tr('打开'),
                        style: DwoText.shellMenuItem.copyWith(
                          color: d.textSecondary,
                        ),
                      ),
                      const Spacer(),
                      _WorkspaceMenu(
                        label: context.tr('自定义'),
                        choices: () => [
                          for (final p in choices)
                            (
                              label: context.tr(p.label),
                              selected: pinned.contains(p),
                              select: () {
                                setState(() {
                                  if (!pinned.add(p)) pinned.remove(p);
                                });
                                unawaited(
                                  ref
                                      .read(storageProvider)
                                      .write(
                                        'workspace.pins',
                                        pinned.map((p) => p.name).toList(),
                                      ),
                                );
                              },
                            ),
                        ],
                        child: SizedBox.square(
                          dimension: 30,
                          child: Icon(
                            FLucideIcons.ellipsis,
                            size: 17,
                            color: d.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  LayoutBuilder(
                    builder: (context, c) {
                      final columns = c.maxWidth < 320 ? 2 : 3;
                      return Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          for (final p in choices.where(pinned.contains))
                            Builder(
                              builder: (context) {
                                return MouseRegion(
                                  onEnter: (_) => setState(() => hover = p),
                                  onExit: (_) => setState(() => hover = null),
                                  child: Material(
                                    color: Color.alphaBlend(
                                      d.textPrimary.withValues(
                                        alpha: hover == p ? .10 : .06,
                                      ),
                                      d.surface,
                                    ),
                                    borderRadius: BorderRadius.circular(12),
                                    child: DwoAction(
                                      onPressed: () => _open(p, owner),
                                      radius: 12,
                                      child: Container(
                                        width:
                                            (c.maxWidth - 10 * (columns - 1)) /
                                            columns,
                                        height: 84,
                                        padding: const EdgeInsets.all(12),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisAlignment:
                                              MainAxisAlignment.spaceBetween,
                                          children: [
                                            SizedBox(
                                              height: 26,
                                              child: Row(
                                                children: [
                                                  WorkspaceIcon(
                                                    p,
                                                    color: d.accent,
                                                    size: 19,
                                                  ),
                                                  const Spacer(),
                                                  if (hover == p)
                                                    _action(
                                                      context,
                                                      FLucideIcons.columns2,
                                                      '在右侧打开',
                                                      () => _open(
                                                        p,
                                                        owner,
                                                        split: true,
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ),
                                            Text(
                                              context.tr(p.label),
                                              style: TextStyle(
                                                fontSize: 13.5,
                                                fontWeight: FontWeight.w500,
                                                color: d.textPrimary,
                                              ),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                        ],
                      );
                    },
                  ),
                  if (owner != null) ...[
                    const SizedBox(height: 22),
                    Row(
                      spacing: 6,
                      children: [
                        Expanded(
                          child: DwoSearchField(
                            hint: context.tr('搜索会话内容'),
                            value: query,
                            width: null,
                            onChanged: (value) => setState(() => query = value),
                          ),
                        ),
                        _WorkspaceMenu(
                          label: context.tr('筛选'),
                          choices: () => [
                            (
                              label: context.tr('全部'),
                              selected: activeFilter.isEmpty,
                              select: () => setState(() => filter = ''),
                            ),
                            for (final page in pages)
                              (
                                label: context.tr(
                                  page == WorkspacePage.file
                                      ? '产物'
                                      : page.label,
                                ),
                                selected: activeFilter == page.name,
                                select: () =>
                                    setState(() => filter = page.name),
                              ),
                          ],
                          child: SizedBox.square(
                            dimension: 30,
                            child: Icon(
                              FLucideIcons.listFilter,
                              size: 16,
                              color: activeFilter.isEmpty
                                  ? d.textSecondary
                                  : d.accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    for (final entry in rows)
                      _InboxRow(
                        row: entry.row,
                        selected: false,
                        active: entry.active,
                        onTap: () => widget.choose(entry.row),
                        split: () => widget.choose(entry.row, split: true),
                      ),
                    if (rows.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: _empty(
                          context,
                          needle.isEmpty ? '暂无活动' : '无匹配结果',
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
