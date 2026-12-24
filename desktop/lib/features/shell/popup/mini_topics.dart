part of 'spotlight_palette.dart';

/// 小窗沿用 Spotlight 的输入、焦点、键盘选择和打开会话行为。
/// 这里只改变结果来源和布局，项目行用来筛选，不会打开看板。
class _MiniTopics {
  _MiniTopics({
    required bool compact,
    required String query,
    required List<ShellProject> projects,
    required List<ShellWorkSession> workSessions,
    required List<String> pinned,
    required String? active,
    required bool choosingProject,
    required String? projectId,
    required ValueChanged<String?> chooseProject,
    required ValueChanged<ShellSession> openSession,
  }) {
    final names = <String, String>{
      for (final project in projects) project.id: project.name,
      if (workSessions.isNotEmpty) '': tr('未分类'),
    };
    filterLabel = names[projectId];
    if (choosingProject) {
      final entries = <_SpotlightEntry>[];
      void project(String? id, String label) {
        if (_matchScore(label, query) < 0) return;
        entries.add(
          _SpotlightEntry(
            id: 'project:${id ?? 'all'}',
            title: label,
            meta: '',
            icon: id == projectId ? FLucideIcons.check : FLucideIcons.folder,
            searchText: label,
            onActivate: () => chooseProject(id),
          ),
        );
      }

      project(null, tr('全部项目'));
      names.forEach(project);
      view = _SpotlightView(
        groups: [_SpotlightGroup(label: '', entries: entries)],
        hasMatch: entries.isNotEmpty,
      );
      return;
    }

    // 先按收件箱规则分桶，再筛选。这样父会话不匹配时，命中的子会话仍可见。
    final roots = <ShellSession>[];
    final owners = <String, String>{};
    final byId = <String, ShellSession>{};
    void add(String id, List<ShellSession> sessions) {
      if (filterLabel != null && projectId != id) return;
      roots.addAll(sessions);
      for (final session in _flattenSessions(sessions)) {
        byId[session.id] = session;
        owners[session.id] = names[id]!;
      }
    }

    for (final project in projects) {
      for (final section in project.sections) {
        add(project.id, section.sessions);
      }
    }
    add('', [for (final work in workSessions) work.toShell()]);

    final groups = <_SpotlightGroup>[];
    var count = 0;
    void group(String label, Iterable<ShellSession> sessions) {
      final entries = <_SpotlightEntry>[];
      for (final session in sessions) {
        final owner = owners[session.id]!;
        final text = '${session.title} $owner';
        if (query.isNotEmpty && _matchScore(text, query) < 0) continue;
        entries.add(
          _SpotlightEntry(
            id: 'session:${session.id}',
            title: session.title,
            meta: filterLabel == null ? owner : '',
            searchText: text,
            icon: session.id == active
                ? FLucideIcons.check
                : compact && label == '置顶'
                ? FLucideIcons.pin
                : session.agent
                ? FLucideIcons.bot
                : FLucideIcons.messageSquare,
            running: session.running,
            onActivate: () => openSession(session),
          ),
        );
      }
      if (entries.isEmpty) return;
      if (!compact) _headers[count] = label;
      count += entries.length;
      groups.add(_SpotlightGroup(label: label, entries: entries));
    }

    group('置顶', pinned.map((id) => byId[id]).nonNulls);
    for (final section in inboxSections(roots, hiddenIds: pinned.toSet())) {
      group(section.label, section.rows.map((row) => row.session));
    }
    view = _SpotlightView(groups: groups, hasMatch: count > 0);
  }

  late final _SpotlightView view;
  late final String? filterLabel;
  final _headers = <int, String>{};
  static const rowHeight = 34.0;
  static const _headerHeight = 24.0;

  double get panelHeight {
    final items = view.groups.fold<int>(
      0,
      (n, group) => n + group.entries.length,
    );
    final results = rowHeight * items + _headerHeight * _headers.length;
    return (42 + DwoMetrics.shellPopupSeparatorHeight + results + 5)
        .clamp(130.0, 448.0)
        .toDouble();
  }

  void reveal(ScrollController scroll, int index) {
    if (!scroll.hasClients) return;
    final top =
        rowHeight * index +
        _headerHeight * _headers.keys.where((i) => i <= index).length;
    final viewport = scroll.position;
    final bottom = top + rowHeight;
    if (top < viewport.pixels) {
      scroll.jumpTo(top - (_headers.containsKey(index) ? _headerHeight : 0));
    } else if (bottom > viewport.pixels + viewport.viewportDimension) {
      scroll.jumpTo(bottom - viewport.viewportDimension);
    }
  }

  Widget list(
    BuildContext context,
    ScrollController scroll,
    Widget Function(int) row,
  ) {
    return Scrollbar(
      controller: scroll,
      child: DwoExtentList(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(5, 0, 5, 5),
        itemCount: view.groups.fold<int>(
          0,
          (count, group) => count + group.entries.length,
        ),
        extent: (i) =>
            rowHeight + (_headers.containsKey(i) ? _headerHeight : 0),
        itemBuilder: (context, i) {
          final label = _headers[i];
          if (label == null) return row(i);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: _headerHeight,
                child: _SpotlightGroupHead(label: context.tr(label)),
              ),
              row(i),
            ],
          );
        },
      ),
    );
  }
}

class _MiniProjectButton extends StatelessWidget {
  const _MiniProjectButton({required this.label, required this.onPressed});
  final String? label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final color = label == null
        ? context.dwo.textSecondary
        : context.dwo.accent;
    return DwoAction(
      key: const ValueKey('mini-project-filter'),
      label: context.tr('按项目筛选'),
      onPressed: onPressed,
      child: SizedBox(
        height: 30,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 4,
          children: [
            Icon(FLucideIcons.folder, size: 14, color: color),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 72),
              child: Text(
                label ?? context.tr('项目'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DwoText.shellSpotlightMeta.copyWith(color: color),
              ),
            ),
            Icon(FLucideIcons.chevronDown, size: 12, color: color),
          ],
        ),
      ),
    );
  }
}
