part of '../chat_body.dart';

class _TimelineView extends ConsumerStatefulWidget {
  const _TimelineView({
    required this.tab,
    required this.title,
    required this.turns,
  });
  final ShellTab tab;
  final String title;
  final List<ShellChatTurn> turns;
  @override
  ConsumerState<_TimelineView> createState() => _TimelineViewState();
}

class _TimelineViewState extends ConsumerState<_TimelineView> {
  bool find = false;
  final focus = FocusNode();
  @override
  void dispose() {
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.tab.ownerId!;
    final runtime = ref.read(chatRuntimeProvider.notifier);
    void search() {
      setState(() => find = true);
      focus.requestFocus();
    }

    ref.listen(chatFindRequestsProvider(widget.tab.id), (_, _) => search());
    return Column(
      children: [
        _WorkspaceBar(
          title: _WorkspaceTitle(
            icon: WorkspaceIcon(
              WorkspacePage.timeline,
              color: context.dwo.accent,
            ),
            title: widget.title,
            chevron: false,
          ),
          actions: [_action(context, FLucideIcons.search, '搜索', search)],
        ),
        Expanded(
          child: _TrajectoryPage(
            workspaceTab: widget.tab,
            conversation: widget.turns,
            turnIndex: ref.watch(effectiveTurnIndexProvider(id)),
            onLoadOlderSpine: () => runtime.loadOlderSpinePage(id),
            onHydrateTurn: (turn, {extraTurnIds = const []}) =>
                runtime.hydrateTurnDetail(id, turn, extraTurnIds: extraTurnIds),
            onHistoryViewport: (ids) =>
                runtime.updatePaneViewport(widget.tab.id, id, ids),
            search: find,
            searchFocus: focus,
            closeSearch: () => setState(() => find = false),
            composerFootprint: 0,
          ),
        ),
      ],
    );
  }
}

class _TurnLinks extends ConsumerWidget {
  const _TurnLinks({required this.tab, required this.turn});
  final ShellTab tab;
  final ShellChatTurn turn;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final changes = _collectTurnChanges(turn.blocks).length;
    final outputs = chatArtifactPaths(turn.blocks).length;
    if (changes == 0 && outputs == 0) {
      return const SizedBox.shrink();
    }
    Widget link(WorkspacePage page, String title, int count) => DwoAction(
      onPressed: () => ref
          .read(shellControllerProvider.notifier)
          .openView(
            WorkspaceTarget(
              page,
              tab.ownerId,
              object: turn.id ?? turn.questionId,
            ),
            source: tab.id,
          ),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Row(
          children: [
            WorkspaceIcon(page, size: 14),
            const SizedBox(width: 4),
            Text(
              '${context.tr(title)} $count',
              style: TextStyle(fontSize: 12, color: context.dwo.textSecondary),
            ),
          ],
        ),
      ),
    );
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (changes > 0) link(WorkspacePage.changes, '修改', changes),
          if (outputs > 0) link(WorkspacePage.outputs, '产物', outputs),
        ],
      ),
    );
  }
}

Widget _counts(BuildContext context, int add, int del) => Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    Text(
      '+$add',
      style: TextStyle(color: context.dwo.chatDiffAddText, fontSize: 12),
    ),
    const SizedBox(width: 5),
    Text(
      '−$del',
      style: TextStyle(color: context.dwo.chatDiffDelText, fontSize: 12),
    ),
  ],
);

class _Review extends ConsumerStatefulWidget {
  const _Review({required this.tab, required this.turns});
  final ShellTab tab;
  final List<ShellChatTurn> turns;
  @override
  ConsumerState<_Review> createState() => _ReviewState();
}

class _ReviewState extends ConsumerState<_Review> {
  late String? selected = widget.tab.target!.path;
  final collapsed = <String>{};
  final keys = <String, GlobalKey>{};
  String searchText = '';
  String get filter => searchText.toLowerCase();
  String? requested;
  String? pinnedTurn;
  bool pending = false;
  bool jump = true;
  void reveal(String path) {
    setState(() {
      selected = path;
      collapsed.remove(path);
      jump = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final d = context.dwo;
    final t = widget.tab.target!;
    final owner = t.owner!;
    final ctl = ref.read(shellControllerProvider.notifier);
    final runtime = ref.read(chatRuntimeProvider.notifier);
    final turns = widget.turns;
    final turn = t.object == null
        ? turns.lastOrNull
        : turns
              .where(
                (x) =>
                    x.id == t.object ||
                    x.questionId == t.object ||
                    x.mergedTurnIds.contains(t.object),
              )
              .firstOrNull;
    final turnId = turn?.id ?? t.object;
    if (pinnedTurn != turnId && turn != null) {
      pinnedTurn = turnId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && pinnedTurn == turnId) {
          runtime.updatePaneViewport(widget.tab.id, owner, [
            ?turnId,
            ...turn.mergedTurnIds,
          ]);
        }
      });
    }
    if (turnId != null &&
        turn != null &&
        !turn.detailLoaded &&
        requested != turnId) {
      requested = turnId;
      pending = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        try {
          await runtime.hydrateTurnDetail(
            owner,
            turnId,
            extraTurnIds: turn.mergedTurnIds,
          );
        } finally {
          if (mounted && requested == turnId) setState(() => pending = false);
        }
      });
    }
    final changes = _collectTurnChanges(
      turn?.blocks ?? const [],
      includeContext: true,
    );
    final artifacts = t.page == WorkspacePage.outputs && t.object == null
        ? ref.watch(sessionArtifactsProvider(owner)).asData?.value.paths ??
              chatArtifactPaths(turn?.blocks ?? const [])
        : chatArtifactPaths(turn?.blocks ?? const []);
    final turnList = <_Resource>[
      (
        target: WorkspaceTarget(WorkspacePage.changes, owner),
        title: context.tr('本轮'),
        detail: '',
        status: '',
      ),
      for (final (i, x) in turns.indexed.toList().reversed)
        if (x.id != null || x.questionId != null)
          (
            target: WorkspaceTarget(
              WorkspacePage.changes,
              owner,
              object: x.id ?? x.questionId,
            ),
            title: '第 ${i + 1} 轮  ${x.question ?? ''}',
            detail: '',
            status: '',
          ),
    ];
    void view(String path, {bool folder = false}) {
      final dir = _directoryOf(path);
      if (folder &&
          ref.read(daemonConnectionProvider)?.profile.isLocal == true) {
        unawaited(_openLocal(context, ref, owner, dir.isEmpty ? '.' : dir));
        return;
      }
      ctl.openView(
        WorkspaceTarget(
          folder ? WorkspacePage.folder : WorkspacePage.file,
          owner,
          path: folder ? (dir.isEmpty ? '.' : dir) : path,
        ),
        source: widget.tab.id,
        title: folder
            ? (dir.isEmpty ? context.tr('工作目录') : _fileNameOf(dir))
            : _fileNameOf(path),
      );
    }

    final outputs = t.page == WorkspacePage.outputs;
    final file = outputs ? selected ?? artifacts.firstOrNull : null;
    final rows = <Widget>[];
    for (final c in changes) {
      if (!c.path.toLowerCase().contains(filter)) continue;
      rows.add(
        _InboxRow(
          row: (
            title: c.fileName,
            detail: c.directory,
            status: '',
            target: WorkspaceTarget(WorkspacePage.file, owner, path: c.path),
          ),
          selected: file == null && (selected ?? changes.first.path) == c.path,
          trailing: _counts(context, c.added, c.removed),
          onTap: () {
            if (outputs) {
              ctl.openView(
                WorkspaceTarget(
                  WorkspacePage.changes,
                  owner,
                  object: turn?.id,
                  path: c.path,
                ),
                source: widget.tab.id,
                replace: true,
              );
            }
            reveal(c.path);
          },
        ),
      );
    }
    if (artifacts.isNotEmpty) {
      rows.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 14, 0, 6),
          child: Text(
            context.tr('产物'),
            style: TextStyle(color: d.textSecondary, fontSize: 12),
          ),
        ),
      );
      for (final path in artifacts.where(
        (p) => p.toLowerCase().contains(filter),
      )) {
        rows.add(
          _InboxRow(
            row: (
              title: _fileNameOf(path),
              detail: _directoryOf(path),
              status: '',
              target: WorkspaceTarget(WorkspacePage.outputs, owner, path: path),
            ),
            selected: file == path,
            onTap: () {
              ctl.openView(
                WorkspaceTarget(
                  WorkspacePage.outputs,
                  owner,
                  object: t.object ?? turn?.id,
                  path: path,
                ),
                source: widget.tab.id,
                replace: true,
              );
              setState(() => selected = path);
            },
          ),
        );
      }
    }
    if (jump &&
        selected != null &&
        !outputs &&
        changes.any((c) => c.path == selected)) {
      jump = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final anchor = keys[selected]?.currentContext;
        if (mounted && anchor != null) {
          Scrollable.ensureVisible(
            anchor,
            duration: const Duration(milliseconds: 180),
          );
        }
      });
    }
    final title = t.object == null
        ? (outputs ? context.tr('产物') : context.tr('本轮'))
        : turn == null
        ? context.tr('历史轮次')
        : '第 ${turns.indexOf(turn) + 1} 轮';
    return _ResourceFrame(
      target: widget.tab.target!,
      title: title,
      rows: turnList,
      choose: (r) {
        setState(() {
          selected = null;
          collapsed.clear();
          jump = false;
          requested = null;
          pending = false;
        });
        ctl.openView(r.target, source: widget.tab.id, replace: true);
      },
      actions: [
        if (!outputs)
          _counts(
            context,
            changes.fold(0, (v, c) => v + c.added),
            changes.fold(0, (v, c) => v + c.removed),
          ),
      ],
      side: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(10),
            child: DwoSearchField(
              value: searchText,
              hint: context.tr('筛选文件'),
              width: null,
              onChanged: (s) => setState(() => searchText = s),
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              children: rows,
            ),
          ),
        ],
      ),
      child: outputs
          ? file == null
                ? _empty(context, '暂无产物')
                : _FileContent(
                    key: ValueKey(file),
                    owner: owner,
                    path: file,
                    openFolder: () => view(file, folder: true),
                  )
          : changes.isEmpty
          ? _empty(
              context,
              pending
                  ? '加载中…'
                  : turn == null && t.object != null
                  ? '找不到此轮记录'
                  : '本轮没有文件修改',
            )
          : SingleChildScrollView(
              child: SelectionArea(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final c in changes) ...[
                      Container(
                        key: keys.putIfAbsent(c.path, () => GlobalKey()),
                        height: 43,
                        padding: const EdgeInsets.only(left: 12, right: 6),
                        decoration: BoxDecoration(
                          color: d.hover,
                          border: Border(bottom: BorderSide(color: d.border)),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              FLucideIcons.fileCode,
                              size: 16,
                              color: d.accent,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Builder(
                                builder: (context) {
                                  final target = _changeTarget(
                                    _displayPathFor(
                                      c.displayPath,
                                      ctl.cwdForSession(owner),
                                    ),
                                  );
                                  return ChatTooltip(
                                    message: target,
                                    child: _ChangePath(
                                      prefix: target.endsWith(c.fileName)
                                          ? target.substring(
                                              0,
                                              target.length - c.fileName.length,
                                            )
                                          : '',
                                      name: DwoAction(
                                        onPressed: c.downloadable
                                            ? () => view(c.path)
                                            : null,
                                        child: Text(
                                          c.fileName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: DwoText.shellChatTool.copyWith(
                                            fontSize: 13.5,
                                            color: c.downloadable
                                                ? d.accent
                                                : d.textPrimary,
                                            decoration: c.downloadable
                                                ? TextDecoration.underline
                                                : null,
                                            decorationColor: d.accent,
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                            const SizedBox(width: 8),
                            _counts(context, c.added, c.removed),
                            _action(
                              context,
                              FLucideIcons.folderOpen,
                              '打开文件夹',
                              () => view(c.path, folder: true),
                            ),
                            _action(
                              context,
                              collapsed.contains(c.path)
                                  ? FLucideIcons.chevronRight
                                  : FLucideIcons.chevronDown,
                              '展开或收起',
                              () => setState(() {
                                if (!collapsed.add(c.path)) {
                                  collapsed.remove(c.path);
                                }
                              }),
                            ),
                          ],
                        ),
                      ),
                      if (!collapsed.contains(c.path)) ...[
                        if (c.diff.isEmpty)
                          Padding(
                            padding: const EdgeInsets.all(16),
                            child: _empty(context, '暂无差异内容'),
                          ),
                        for (final (i, line) in c.diff.indexed) ...[
                          if (c.diffSectionStarts.contains(i))
                            const DwoPopupSeparator(inset: 0),
                          _TurnDiffLine(
                            line: line,
                            language: chatCodeLanguageForPath(c.path),
                          ),
                        ],
                      ],
                    ],
                  ],
                ),
              ),
            ),
    );
  }
}

class _FilePage extends ConsumerWidget {
  const _FilePage({required this.tab});
  final ShellTab tab;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = tab.target!;
    final owner = t.owner!, path = t.path!;
    final ctl = ref.read(shellControllerProvider.notifier);
    void open(String p, bool folder) {
      if (folder &&
          ref.read(daemonConnectionProvider)?.profile.isLocal == true) {
        unawaited(_openLocal(context, ref, owner, p));
        return;
      }
      ctl.openView(
        WorkspaceTarget(
          folder ? WorkspacePage.folder : WorkspacePage.file,
          owner,
          path: p,
        ),
        source: tab.id,
        title: _fileNameOf(p),
      );
    }

    if (t.page == WorkspacePage.file) {
      return _FileContent(
        key: ValueKey(path),
        owner: owner,
        path: path,
        openFolder: () =>
            open(_directoryOf(path).isEmpty ? '.' : _directoryOf(path), true),
      );
    }
    return _Folder(owner: owner, path: path, open: open);
  }
}

class _Folder extends ConsumerStatefulWidget {
  const _Folder({required this.owner, required this.path, required this.open});
  final String owner, path;
  final void Function(String, bool) open;
  @override
  ConsumerState<_Folder> createState() => _FolderState();
}

class _FolderState extends ConsumerState<_Folder> {
  late final future = ref
      .read(workspacePathSearcherProvider)
      .search(
        sessionId: widget.owner,
        query: widget.path == '.'
            ? ''
            : _displayPathFor(
                widget.path,
                ref
                    .read(shellControllerProvider.notifier)
                    .cwdForSession(widget.owner),
              ),
        limit: 200,
      );
  @override
  Widget build(BuildContext context) {
    final local = ref.watch(daemonConnectionProvider)?.profile.isLocal == true;
    return Column(
      children: [
        _WorkspaceBar(
          title: _WorkspaceTitle(
            icon: WorkspaceIcon(
              WorkspacePage.folder,
              color: context.dwo.accent,
            ),
            title: widget.path,
            chevron: false,
          ),
          actions: [
            if (local)
              _action(
                context,
                FLucideIcons.folderOpen,
                '打开文件夹',
                () => _openLocal(context, ref, widget.owner, widget.path),
              ),
          ],
        ),
        Expanded(
          child: FutureBuilder(
            future: future,
            builder: (context, s) {
              if (s.connectionState != ConnectionState.done) {
                return _empty(context, '加载中…');
              }
              final entries = s.data?.entries ?? const [];
              if (entries.isEmpty) return _empty(context, '没有可显示的文件');
              return ListView.builder(
                itemCount: entries.length,
                itemBuilder: (_, i) {
                  final e = entries[i];
                  return DwoPopupItem(
                    leading: e.isDir
                        ? FLucideIcons.folder
                        : FLucideIcons.fileText,
                    leadingColor: context.dwo.accent,
                    title: e.relativePath,
                    onPressed: () => widget.open(e.path, e.isDir),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

Future<void> _openLocal(
  BuildContext context,
  WidgetRef ref,
  String owner,
  String path,
) async {
  if (ref.read(daemonConnectionProvider)?.profile.isLocal != true) return;
  final cwd = ref.read(shellControllerProvider.notifier).cwdForSession(owner);
  try {
    if (await ref.read(chatFileOpenerProvider).open(path, directory: cwd)) {
      return;
    }
  } catch (_) {}
  if (context.mounted) {
    ref.read(toastProvider.notifier).show(context.tr('无法打开文件'), isError: true);
  }
}

class _FileContent extends ConsumerStatefulWidget {
  const _FileContent({
    super.key,
    required this.owner,
    required this.path,
    required this.openFolder,
  });
  final String owner, path;
  final VoidCallback openFolder;
  @override
  ConsumerState<_FileContent> createState() => _FileContentState();
}

class _FileContentState extends ConsumerState<_FileContent> {
  late final content = load();
  late final cwd = ref
      .read(shellControllerProvider.notifier)
      .cwdForSession(widget.owner);
  bool get image => RegExp(
    r'\.(png|jpg|jpeg|webp|gif|svg)$',
    caseSensitive: false,
  ).hasMatch(widget.path);
  Future<Object?> load() async {
    final host = ref.read(daemonConnectionProvider);
    if (host == null) return null;
    if (host.profile.isLocal) {
      return (await ref
              .read(chatFileOpenerProvider)
              .readLines(widget.path, directory: cwd))
          ?.join('\n');
    }
    final bytes = BytesBuilder(copy: false);
    await RemoteChatFile(
      host,
      widget.owner,
      widget.path,
    ).transfer(write: bytes.add, cancelled: () => !mounted, maxBytes: 4194304);
    final data = bytes.takeBytes();
    return image ? data : utf8.decode(data);
  }

  @override
  Widget build(BuildContext context) {
    final local = ref.watch(daemonConnectionProvider)?.profile.isLocal == true;
    return Column(
      children: [
        _WorkspaceBar(
          title: _WorkspaceTitle(
            icon: WorkspaceIcon(WorkspacePage.file, color: context.dwo.accent),
            title: widget.path,
            chevron: false,
          ),
          actions: [
            if (local)
              _action(
                context,
                FLucideIcons.arrowUpRight,
                '打开文件',
                () => _openLocal(context, ref, widget.owner, widget.path),
              )
            else
              _action(
                context,
                FLucideIcons.download,
                '下载文件',
                () => downloadChatFile(
                  context,
                  ref,
                  widget.path,
                  directory: cwd,
                  sessionId: widget.owner,
                ),
              ),
            _action(
              context,
              FLucideIcons.folderOpen,
              '打开文件夹',
              widget.openFolder,
            ),
          ],
        ),
        Expanded(
          child: local && image
              ? Center(
                  child: ChatReadImage(path: widget.path, directory: cwd),
                )
              : FutureBuilder(
                  future: content,
                  builder: (context, s) {
                    if (s.connectionState != ConnectionState.done) {
                      return _empty(context, '加载中…');
                    }
                    final data = s.data;
                    if (data is Uint8List) {
                      return InteractiveViewer(
                        child: Image.memory(
                          data,
                          fit: BoxFit.contain,
                          errorBuilder: (_, _, _) => _empty(context, '无法预览图片'),
                        ),
                      );
                    }
                    if (data is! String || data.contains('\u0000')) {
                      return _empty(context, '无法预览此文件');
                    }
                    return SingleChildScrollView(
                      padding: const EdgeInsets.all(18),
                      child: widget.path.endsWith('.md') && local
                          ? ChatMarkdown(data: data, directory: cwd)
                          : SelectableText(
                              data,
                              style: DwoText.shellChatCode.copyWith(
                                color: context.dwo.textPrimary,
                              ),
                            ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
