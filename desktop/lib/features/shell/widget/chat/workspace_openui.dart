part of '../chat_body.dart';

class _SessionUiPage extends ConsumerStatefulWidget {
  const _SessionUiPage({required this.target, this.tabId, this.mobile = false});
  final WorkspaceTarget target;
  final String? tabId;
  final bool mobile;
  @override
  ConsumerState<_SessionUiPage> createState() => _SessionUiPageState();
}

class _SessionUiPageState extends ConsumerState<_SessionUiPage> {
  bool source = false;
  String? selected;
  final _indexed = Expando<OpenUiBook>();
  Future<void> _rename(OpenUiBook book, SessionViewEntry entry) async {
    final name = await showDwoDialog<String>(
      context: context,
      builder: (context) => _PageTitleDialog(entry.title),
    );
    if (!mounted || name == null || name == entry.title) return;
    await book.renamePage(entry, name);
  }

  Future<void> _delete(OpenUiBook book, SessionViewEntry entry) async {
    final ok = await showDwoConfirmDialog(
      context: context,
      title: context.tr('删除页面'),
      message: context.tr('此页面将从当前会话的所有设备中移除，原聊天记录会保留。'),
      confirmLabel: context.tr('删除'),
    );
    if (!ok || !mounted || !await book.deletePage(entry) || !mounted) return;
    final next = book.pages.firstOrNull;
    if (widget.mobile) {
      setState(() {
        selected = next?.id;
        source = false;
      });
    } else if (widget.tabId != null && widget.target.object == entry.id) {
      ref
          .read(shellControllerProvider.notifier)
          .openView(
            WorkspaceTarget(
              WorkspacePage.openui,
              widget.target.owner,
              object: next?.id,
            ),
            source: widget.tabId,
            title: next?.title,
            replace: true,
          );
    }
  }

  @override
  void didUpdateWidget(_SessionUiPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.target.object != widget.target.object ||
        oldWidget.target.owner != widget.target.owner) {
      source = false;
      selected = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final owner = widget.target.owner!;
    final book = ref.watch(liveUiBookProvider(owner));
    if (widget.mobile) {
      // A phone's full-screen page has no persistent desktop monitor.
      ref.listen(windowFocusProvider, (_, focused) {
        if (focused) return;
        final id = selected ?? widget.target.object;
        if (id != null) book[id]?.document?.setPaused(true);
      });
    }
    final targetId = widget.target.object;
    final turns = targetId == null || targetId.startsWith('pg_')
        ? const <ShellChatTurn>[]
        : ref.watch(chatForSessionProvider(owner)) ?? const <ShellChatTurn>[];
    final d = context.dwo;
    return ListenableBuilder(
      listenable: book,
      builder: (context, _) {
        if (!book.ready) return const Center(child: DwoStepSpinner(size: 16));
        // Only a restored temporary tab needs to recover its original block.
        // Opening the library must never promote chat history to saved pages.
        if (targetId != null && book[targetId] == null) {
          for (final turn in turns) {
            if (!turn.completed) continue;
            for (final message in turn.blocks.whereType<ShellChatParagraph>()) {
              final id = message.id;
              if (id == null ||
                  message.truncated ||
                  _indexed[message] == book) {
                continue;
              }
              _indexed[message] = book;
              final parts = splitOpenUi(message.text);
              if (parts == null) continue;
              for (final part in parts) {
                if (part.source != null && part.keyFor(id) == targetId) {
                  book.register(
                    part,
                    id,
                    recordedAtMs:
                        message.recordedAtMs ??
                        turn.completedAtMs ??
                        turn.startedAtMs,
                  );
                }
              }
            }
          }
        }
        final items = book.pages;
        if (selected != null && book[selected!] == null) selected = null;
        final focus = widget.mobile
            ? selected ?? targetId
            : targetId ?? selected;
        if (focus == null && items.isNotEmpty && !book.syncing) {
          selected = items.first.id;
        }
        final entry = focus == null ? items.firstOrNull : book[focus];
        if (entry == null && book.syncing) {
          return const Center(child: DwoStepSpinner(size: 16));
        }
        if (entry != null &&
            entry.isPage &&
            entry.id == targetId &&
            !widget.mobile) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || book[entry.id] != entry) return;
            ref
                .read(shellControllerProvider.notifier)
                .syncPageTitle(owner, entry.id, entry.title);
          });
        }
        final rows = <_Resource>[
          for (final item in items)
            (
              target: WorkspaceTarget(
                WorkspacePage.openui,
                owner,
                object: item.id,
              ),
              title: item.title,
              detail: _trajectoryTime(item.time),
              status: item.submitted != null
                  ? '已提交'
                  : item.edits.isNotEmpty
                  ? '已更新'
                  : '',
            ),
        ];
        void choose(_Resource row) {
          if (widget.mobile) {
            setState(() {
              selected = row.target.object;
              source = false;
            });
          } else {
            ref
                .read(shellControllerProvider.notifier)
                .openView(
                  row.target,
                  source: widget.tabId,
                  title: row.title,
                  replace: true,
                );
          }
        }

        final codeButton = OpenUiActionButton(
          icon: FLucideIcons.codeXml,
          label: source ? '返回视图' : '查看生成 UI 源码',
          onPressed: () => setState(() => source = !source),
        );
        return LayoutBuilder(
          builder: (context, constraints) => _ResourceFrame(
            target: WorkspaceTarget(
              WorkspacePage.openui,
              owner,
              object: entry?.id,
            ),
            title: entry?.title ?? context.tr('生成 UI'),
            rows: rows,
            choose: choose,
            leading: widget.mobile
                ? _action(
                    context,
                    FLucideIcons.chevronLeft,
                    '返回',
                    () => Navigator.of(context).pop(),
                  )
                : null,
            actions: [
              if (entry != null)
                if (source)
                  codeButton
                else
                  _BoundUi(
                    key: ObjectKey(entry),
                    book: book,
                    entry: entry,
                    builder: (document) => OpenUiActions(
                      document: document,
                      openWindow: widget.mobile
                          ? null
                          : () => ref
                                .read(openUiWindowsProvider)
                                .open(owner, book, entry),
                      save: _saveUiPage(
                        book,
                        entry,
                        (saved) => choose(
                          rows.firstWhere(
                            (row) => row.target.object == saved.id,
                          ),
                        ),
                      ),
                      compact: constraints.maxWidth < 320,
                      trailing: entry.isPage && book.canSave
                          ? null
                          : codeButton,
                      menu: [
                        if (entry.isPage && book.canSave) ...[
                          codeButton,
                          OpenUiActionButton(
                            icon: FLucideIcons.pencil,
                            label: '重命名',
                            onPressed: () => _rename(book, entry),
                          ),
                          OpenUiActionButton(
                            icon: FLucideIcons.trash2,
                            label: '删除页面',
                            onPressed: () => _delete(book, entry),
                          ),
                        ],
                      ],
                    ),
                  ),
            ],
            child: entry == null
                ? _empty(context, focus == null ? '当前会话还没有已保存的页面' : '此视图暂不可用')
                : SingleChildScrollView(
                    key: ValueKey((entry.id, source)),
                    primary: false,
                    padding: const EdgeInsets.all(16),
                    child: source
                        ? SelectionArea(
                            contextMenuBuilder: dwoSelectableContextMenu,
                            child: ChatCodeText(
                              entry.source,
                              language: 'javascript',
                              style: DwoText.shellChatCode.copyWith(
                                color: d.textPrimary,
                              ),
                            ),
                          )
                        : Center(
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 800),
                              child: _BoundUi(
                                key: ObjectKey(entry),
                                book: book,
                                entry: entry,
                              ),
                            ),
                          ),
                  ),
          ),
        );
      },
    );
  }
}

class _PageTitleDialog extends StatefulWidget {
  const _PageTitleDialog(this.title);
  final String title;
  @override
  State<_PageTitleDialog> createState() => _PageTitleDialogState();
}

class _PageTitleDialogState extends State<_PageTitleDialog> {
  late final _title = TextEditingController(text: widget.title);
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _title.selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.title.length,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    _title.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final name = _title.text.trim();
    final valid = name.isNotEmpty && name.runes.length <= 120;
    void save() {
      if (valid) Navigator.of(context).pop(name);
    }

    return DwoDialogShell(
      title: context.tr('重命名'),
      onClose: () => Navigator.of(context).pop(),
      actions: [
        const Spacer(),
        DwoButton(
          label: context.tr('取消'),
          variant: DwoButtonVariant.secondary,
          onPressed: () => Navigator.of(context).pop(),
        ),
        DwoButton(label: context.tr('保存'), onPressed: valid ? save : null),
      ],
      children: [
        Material(
          type: MaterialType.transparency,
          child: DwoInput(
            controller: _title,
            focusNode: _focus,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => save(),
          ),
        ),
        if (name.runes.length > 120)
          Text(
            context.tr('页面名称最多 120 个字符'),
            style: DwoText.hint.copyWith(color: context.dwo.textSecondary),
          ),
      ],
    );
  }
}
