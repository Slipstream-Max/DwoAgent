part of 'mobile_sidebar.dart';

typedef _HomeEntry = ({ShellSession session, ShellProject? project});
typedef _HomeActivity = ({SessionActivity status, bool question, String? hint});

Iterable<_HomeEntry> _homeSessions(ShellState shell) sync* {
  final seen = <String>{};
  Iterable<_HomeEntry> visit(ShellSession item, ShellProject? project) sync* {
    if (!seen.add(item.id)) return;
    yield (session: item, project: project);
    for (final child in item.children) {
      yield* visit(child, project);
    }
  }

  for (final project in shell.projects) {
    for (final section in project.sections) {
      for (final session in section.sessions) {
        yield* visit(session, project);
      }
    }
  }
  for (final work in shell.workSessions) {
    yield* visit(work.toShell(), null);
  }
}

// All three lists use the host's lightweight inventory.
final _homeActivityReader = Provider.autoDispose((ref) {
  ref.watch(
    shellControllerProvider.select((s) => (s.projects, s.workSessions)),
  );
  final controller = ref.read(shellControllerProvider.notifier);
  final connection = ref.watch(daemonConnectionProvider);
  // Older hosts report questions via events instead of a summary ID.
  final legacy =
      connection != null && !connection.supports('session.list.compact')
      ? ref.watch(mobileRequestsProvider)
      : const <String, MobileRequest>{};
  return (ShellSession session) {
    final summary = controller.sessionSummary(session.id);
    final approval = summary?.pendingApproval;
    final oldQuestion = legacy[session.id]?.question;
    final question =
        approval == null &&
        (summary?.pendingQuestionnaireId?.isNotEmpty == true ||
            oldQuestion != null);
    return (
      status: question
          ? SessionActivity.approval
          : sessionSummaryActivity(session, summary: summary),
      question: question,
      hint: approval?.title ?? oldQuestion?.fields.firstOrNull?.question,
    );
  };
});

typedef _FeedItem = ({
  ShellSession session,
  _HomeActivity live,
  String? project,
  int timestamp,
  int order,
});

typedef _InboxGroups = ({
  List<_FeedItem> pending,
  List<_FeedItem> running,
  List<_FeedItem> done,
});

// A new turn on an old thread is ordered by its latest activity.
final _inboxGroups = Provider.autoDispose<_InboxGroups>((ref) {
  final shell = ref.watch(shellControllerProvider);
  final read = ref.watch(_homeActivityReader);
  final summaries = {
    for (final s in ref.read(shellControllerProvider.notifier).sessionSummaries)
      s.id: s,
  };
  final now = DateTime.now().millisecondsSinceEpoch;
  final pending = <_FeedItem>[], running = <_FeedItem>[], done = <_FeedItem>[];
  for (final (index, entry) in _homeSessions(shell).indexed) {
    final session = entry.session;
    final live = read(session);
    final bucket = switch (live.status) {
      SessionActivity.approval => pending,
      SessionActivity.running => running,
      _ => done,
    };
    final summary = summaries[session.id];
    final finished = session.finishedAtMs;
    final updated = summary?.updatedAtMs;
    final age = session.finishedAgo;
    final timestamp =
        (bucket == done ? finished : updated) ??
        finished ??
        updated ??
        (age == null ? null : now - age.inMilliseconds) ??
        summary?.createdAtMs ??
        0;
    bucket.add((
      session: session,
      live: live,
      project: entry.project?.name,
      timestamp: timestamp,
      order: index,
    ));
  }
  for (final group in [pending, running, done]) {
    group.sort((a, b) {
      final time = b.timestamp.compareTo(a.timestamp);
      return time == 0 ? a.order.compareTo(b.order) : time;
    });
  }
  return (pending: pending, running: running, done: done);
});

Iterable<_SessionTile> _sessionTree(
  Iterable<ShellSession> sessions, {
  required _HomeActivity Function(ShellSession) read,
  required ValueChanged<ShellSession> onOpen,
  required String? selected,
  required bool grouped,
  int level = 0,
}) sync* {
  for (final session in sessions) {
    yield _SessionTile(
      session: session,
      activity: read(session),
      onOpen: onOpen,
      selected: session.id == selected,
      level: level,
      grouped: grouped,
    );
    if (session.expanded && session.children.isNotEmpty) {
      yield* _sessionTree(
        session.children,
        read: read,
        onOpen: onOpen,
        selected: selected,
        grouped: grouped,
        level: level + 1,
      );
    }
  }
}

class _HomeFeed extends ConsumerWidget {
  const _HomeFeed({
    required this.tab,
    required this.onOpen,
    required this.onCreate,
  });
  final _HomeTab tab;
  final ValueChanged<ShellSession> onOpen;
  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shell = ref.watch(shellControllerProvider);
    final key = PageStorageKey('mobile-feed-${tab.name}');
    if (tab == _HomeTab.sessions) {
      if (shell.workSessions.isEmpty) {
        return _EmptyHome(tab: tab, onCreate: onCreate);
      }
      final rows = _sessionTree(
        shell.workSessions.map((work) => work.toShell()),
        read: ref.watch(_homeActivityReader),
        onOpen: onOpen,
        selected: shell.selectedSessionId,
        grouped: shell.listMode == ShellListMode.sections,
      ).toList();
      return ListView.builder(
        key: key,
        padding: const EdgeInsets.fromLTRB(10, 0, 10, 104),
        itemCount: rows.length,
        itemBuilder: (context, i) => rows[i],
      );
    }
    final groups = ref.watch(_inboxGroups);
    final slivers = <Widget>[];
    for (final (name, title, items) in [
      ('pending', '待处理', groups.pending),
      ('running', '运行中', groups.running),
      ('done', '已完成', groups.done),
    ]) {
      if (items.isEmpty) continue;
      slivers.add(
        SliverMainAxisGroup(
          slivers: [
            // Keep the sidebar artwork continuous through a pinned heading.
            // Clip scrolling rows at its edge instead of painting over them.
            PinnedHeaderSliver(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 7),
                child: Row(
                  children: [
                    Text(
                      context.tr(title),
                      key: ValueKey('mobile-inbox-$name'),
                      style: DwoText.shellSectionHeader.copyWith(
                        color: context.dwo.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '${items.length}',
                      style: DwoText.bodySmall.copyWith(
                        color: context.dwo.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SliverClipRect(
              sliver: SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                sliver: SliverList.builder(
                  itemCount: items.length,
                  itemBuilder: (context, i) => _tile(context, items[i]),
                ),
              ),
            ),
          ],
        ),
      );
    }
    if (slivers.isEmpty) return _EmptyHome(tab: tab, onCreate: onCreate);
    return CustomScrollView(
      key: key,
      slivers: [
        ...slivers,
        const SliverToBoxAdapter(child: SizedBox(height: 104)),
      ],
    );
  }

  Widget _tile(BuildContext context, _FeedItem item) {
    final session = item.session;
    final live = item.live;
    final pending = live.status == SessionActivity.approval;
    final hint = live.hint?.trim();
    final age = item.timestamp <= 0
        ? null
        : Duration(
            milliseconds: math.max(
              0,
              DateTime.now().millisecondsSinceEpoch - item.timestamp,
            ),
          );
    final detail = [
      if (item.project != null) item.project!,
      if (session.compacting)
        context.tr('正在压缩上下文')
      else if (live.status == SessionActivity.failed ||
          (live.status == SessionActivity.idle &&
              session.turnResult == ShellTurnResult.failed))
        context.tr('失败')
      else if (live.status == SessionActivity.idle &&
          session.turnResult == ShellTurnResult.cancelled)
        context.tr('已取消'),
      if (age != null) inboxTimeLabel(age),
    ];
    return _SessionTile(
      session: session,
      activity: live,
      onOpen: onOpen,
      pendingLabel: pending,
      subtitle: pending && hint != null && hint.isNotEmpty
          ? hint
          : detail.isEmpty
          ? context.tr('临时会话')
          : detail.join(' · '),
    );
  }
}

class _EmptyHome extends StatelessWidget {
  const _EmptyHome({required this.tab, required this.onCreate});
  final _HomeTab tab;
  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    final title = switch (tab) {
      _HomeTab.projects => '暂无项目',
      _HomeTab.inbox || _HomeTab.sessions => '暂无会话',
    };
    return Center(
      child: dwoScrollView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(tab.icon, color: context.dwo.textSecondary, size: 30),
            const SizedBox(height: 10),
            Text(
              context.tr(title),
              style: DwoText.body.copyWith(color: context.dwo.textSecondary),
            ),
            TextButton(
              onPressed: onCreate,
              child: Text(
                context.tr(tab == _HomeTab.projects ? '新建项目' : '新建话题'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProjectTreeSection extends ConsumerWidget {
  const _ProjectTreeSection({
    super.key,
    required this.project,
    required this.listMode,
    required this.selected,
    required this.onBoard,
    required this.onOpen,
    required this.onTopic,
  });
  final ShellProject project;
  final ShellListMode listMode;
  final String? selected;
  final VoidCallback onBoard;
  final ValueChanged<ShellSession> onOpen;
  final VoidCallback onTopic;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final controller = ref.read(shellControllerProvider.notifier);
    final grouped = listMode == ShellListMode.sections;
    final read = ref.watch(_homeActivityReader);
    final count = project.sections.fold<int>(0, (n, s) => n + s.count);
    void actions() => showMobileProjectActionsSheet(
      context,
      project: project,
      onOpenBoard: onBoard,
    );

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: ValueKey('mobile-project-${project.id}'),
            onTap: () => controller.toggleProject(project.id),
            onLongPress: actions,
            borderRadius: BorderRadius.circular(12),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Row(
                children: [
                  const SizedBox(width: 10),
                  Icon(
                    project.expanded
                        ? FLucideIcons.folderOpen
                        : FLucideIcons.folder,
                    size: 18,
                    color: dwo.textPrimary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            project.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DwoText.rowTitle.copyWith(
                              color: dwo.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (!project.expanded)
                          Padding(
                            padding: const EdgeInsets.only(left: 7),
                            child: Text(
                              '$count',
                              style: DwoText.bodySmall.copyWith(
                                color: dwo.textSecondary,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  _HomeIcon(
                    icon: FLucideIcons.ellipsis,
                    tooltip: context.tr('项目操作'),
                    onPressed: actions,
                  ),
                  _HomeIcon(
                    icon: FLucideIcons.squareKanban,
                    tooltip: context.tr('看板'),
                    onPressed: onBoard,
                  ),
                  _HomeIcon(
                    icon: FLucideIcons.plus,
                    tooltip: context.tr('新建话题'),
                    onPressed: onTopic,
                  ),
                ],
              ),
            ),
          ),
          if (project.expanded)
            for (final section in project.sections) ...[
              if (grouped)
                InkWell(
                  onTap: () => controller.toggleSection(section.id),
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(18, 0, 2, 0),
                    child: Row(
                      children: [
                        Icon(
                          section.expanded
                              ? FLucideIcons.chevronDown
                              : FLucideIcons.chevronRight,
                          size: 14,
                          color: dwo.textSecondary,
                        ),
                        const SizedBox(width: 8),
                        Icon(Icons.circle, size: 9, color: section.color),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            section.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DwoText.rowTitle.copyWith(
                              color: dwo.textSecondary,
                            ),
                          ),
                        ),
                        Text(
                          '${section.count}',
                          style: DwoText.bodySmall.copyWith(
                            color: dwo.textSecondary,
                          ),
                        ),
                        _HomeIcon(
                          icon: FLucideIcons.plus,
                          tooltip: context.tr('新建话题'),
                          onPressed: () {
                            controller.newSessionInSection(
                              projectId: project.id,
                              sectionId: section.id,
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              if (!grouped || section.expanded)
                ..._sessionTree(
                  section.sessions,
                  read: read,
                  onOpen: onOpen,
                  selected: selected,
                  grouped: grouped,
                ),
            ],
        ],
      ),
    );
  }
}

// The inbox can answer a request without subscribing to its transcript.
Widget _requestCard(MobileRequest request, VoidCallback onSubmitted) =>
    Consumer(
      builder: (context, ref, _) {
        ref.watch(chatRuntimeProvider.select((runtime) => runtime.connected));
        if (request.permission case final permission?) {
          return ChatPermissionCard(
            key: ValueKey('mobile-permission-${permission.id}'),
            request: permission,
            compactActions: true,
            onSubmitted: onSubmitted,
          );
        }
        final summary = request.question!;
        Widget card(AcpQuestionnaire question) => ChatQuestionnaireCard(
          key: ValueKey('mobile-question-${question.id}'),
          request: question,
          onSubmitted: onSubmitted,
        );
        if (summary.fields.isNotEmpty) return card(summary);
        final connection = ref.watch(daemonConnectionProvider);
        if (connection == null) return const SizedBox.shrink();
        final detail = mobileQuestionDetailProvider((
          connection: connection,
          sessionId: summary.sessionId,
          questionId: summary.id,
        ));
        return ref
            .watch(detail)
            .when(
              skipLoadingOnReload: false,
              data: (question) => question == null
                  ? Text(context.tr('暂无待处理事项'))
                  : card(question),
              loading: () => const Padding(
                padding: EdgeInsets.all(12),
                child: Center(child: CircularProgressIndicator.adaptive()),
              ),
              error: (_, _) => TextButton(
                onPressed: () => ref.invalidate(detail),
                child: Text(context.tr('重试')),
              ),
            );
      },
    );

class _SessionTile extends ConsumerWidget {
  const _SessionTile({
    required this.session,
    required this.activity,
    required this.onOpen,
    this.subtitle,
    this.pendingLabel = false,
    this.selected = false,
    this.level = 0,
    this.grouped = false,
  });
  final ShellSession session;
  final _HomeActivity activity;
  final ValueChanged<ShellSession> onOpen;
  final String? subtitle;
  final bool pendingLabel;
  final bool selected;
  final int level;
  final bool grouped;

  Future<void> _archive(BuildContext context, WidgetRef ref) async {
    final yes = await showMobileBottomSheet<bool>(
      context: context,
      builder: (sheet) => dwoScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            MobileSheetHeader(title: sheet.tr('归档话题')),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    session.title,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.rowTitle,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    sheet.tr('归档后，可在设置中查看和恢复。'),
                    style: DwoText.body.copyWith(
                      color: sheet.dwo.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: TextButton(
                          onPressed: () => Navigator.pop(sheet, false),
                          child: Text(sheet.tr('取消')),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton(
                          key: const ValueKey('mobile-archive-confirm'),
                          onPressed: () => Navigator.pop(sheet, true),
                          child: Text(sheet.tr('归档')),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (yes == true && context.mounted) {
      ref.read(shellControllerProvider.notifier).archiveSession(session.id);
    }
  }

  Future<void> _respond(BuildContext context, WidgetRef ref) async {
    final host = ref.read(daemonConnectionProvider)?.profile.id;
    final id = session.id;
    final request = ref.read(mobileRequestsProvider)[id];
    if (host == null || request == null) {
      onOpen(session);
      return;
    }
    await showMobileBottomSheet<void>(
      context: context,
      builder: (sheet) => Consumer(
        builder: (context, ref, _) {
          void close() {
            if (sheet.mounted && ModalRoute.of(sheet)?.isCurrent == true) {
              Navigator.pop(sheet);
            }
          }

          final current = ref.watch(mobileRequestsProvider)[id];
          // Never substitute a newer request beneath a finger about to approve.
          if (ref.watch(daemonConnectionProvider)?.profile.id != host ||
              current == null ||
              current.permission?.id != request.permission?.id ||
              current.question?.id != request.question?.id) {
            WidgetsBinding.instance.addPostFrameCallback((_) => close());
            return const SizedBox.shrink();
          }
          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                MobileSheetHeader(title: session.title),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: _requestCard(current, close),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final tree = subtitle == null;
    final status = activity.status;
    final trailing = pendingLabel
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                activity.question
                    ? FLucideIcons.circleHelp
                    : FLucideIcons.shieldAlert,
                color: dwo.warning,
                size: 15,
              ),
              const SizedBox(width: 5),
              Text(
                context.tr(activity.question ? '等待回答' : '等待批准'),
                style: DwoText.bodySmall.copyWith(color: dwo.warning),
              ),
            ],
          )
        : SizedBox.square(
            dimension: 20,
            child: Center(
              child: ActivityIndicator(
                status,
                size: 17,
                dotKey: sessionUnreadDotKey(session.id),
              ),
            ),
          );
    return Material(
      color: selected ? dwo.rowFill : Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        key: ValueKey('mobile-session-${session.id}'),
        onTap: () => onOpen(session),
        onLongPress: () => _archive(context, ref),
        onSecondaryTap: () => _archive(context, ref),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          constraints: BoxConstraints(minHeight: tree ? 44 : 58),
          padding: EdgeInsets.only(
            right: tree ? 10 : 0,
            left: grouped ? math.min(level + 1, 4) * 10.0 : 0,
          ),
          child: Row(
            children: [
              if (tree)
                SizedBox(
                  width: 38,
                  child: session.children.isNotEmpty
                      ? _HomeIcon(
                          icon: session.expanded
                              ? FLucideIcons.chevronUp
                              : FLucideIcons.chevronRight,
                          tooltip: context.tr(
                            session.expanded ? '收起子会话' : '展开子会话',
                          ),
                          onPressed: () => ref
                              .read(shellControllerProvider.notifier)
                              .toggleSession(session.id),
                        )
                      : session.agent || level > 0
                      ? Icon(
                          FLucideIcons.bot,
                          size: 15,
                          color: dwo.textSecondary,
                        )
                      : null,
                ),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      session.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.shellSessionTitle.copyWith(
                        color: dwo.textPrimary,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                    if (subtitle?.isNotEmpty == true) ...[
                      const SizedBox(height: 4),
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DwoText.bodySmall.copyWith(
                          color: dwo.textSecondary,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (pendingLabel)
                InkWell(
                  key: ValueKey('mobile-answer-${session.id}'),
                  onTap: () => _respond(context, ref),
                  borderRadius: BorderRadius.circular(12),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 44),
                    child: trailing,
                  ),
                )
              else
                trailing,
            ],
          ),
        ),
      ),
    );
  }
}
