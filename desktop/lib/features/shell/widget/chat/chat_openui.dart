part of '../chat_body.dart';

void _openUiPage(
  BuildContext context,
  WidgetRef ref, {
  required String session,
  required String id,
  required String title,
  required String? source,
  required bool mobile,
}) {
  final target = WorkspaceTarget(WorkspacePage.openui, session, object: id);
  if (mobile) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => Scaffold(
          backgroundColor: context.dwo.surface,
          body: SafeArea(child: _SessionUiPage(target: target, mobile: true)),
        ),
      ),
    );
  } else {
    ref
        .read(shellControllerProvider.notifier)
        .openView(target, source: source, title: title);
  }
}

OpenUiActionButton? _saveUiPage(
  OpenUiBook book,
  SessionViewEntry entry,
  ValueChanged<SessionViewEntry> open,
) {
  if (entry.isPage) return null;
  final saved = book.savedFor(entry);
  if (saved != null) {
    return OpenUiActionButton(
      icon: FLucideIcons.check,
      label: '查看已保存页面',
      onPressed: () => open(saved),
    );
  }
  if (!book.canSave) return null;
  final busy = book.saving(entry);
  return OpenUiActionButton(
    icon: FLucideIcons.save,
    label: busy ? '保存中…' : '保存到生成 UI',
    onPressed: busy ? null : () => unawaited(book.savePage(entry)),
  );
}

class _UiPageCard extends ConsumerWidget {
  const _UiPageCard(this.page);
  final ShellChatPageLink page;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final book = ref.watch(openUiBookProvider(page.session));
    final source = ref.watch(composerTargetTabProvider);
    final mobile = ref.watch(mobileClientProvider);
    final d = context.dwo;
    return ListenableBuilder(
      listenable: book,
      builder: (context, _) {
        final entry = book[page.id];
        final title = entry?.title ?? page.title;
        final deleted =
            page.action == 'delete' || (book.listedPages && entry == null);
        final action = context.tr(switch (deleted ? 'delete' : page.action) {
          'create' => '已创建页面',
          'update' => '已更新页面',
          'delete' => '已删除页面',
          _ => '页面未变化',
        });
        return DwoAction(
          label: deleted ? null : context.tr('查看生成 UI 页面'),
          radius: DwoMetrics.cardRadius,
          onPressed: deleted
              ? null
              : () => _openUiPage(
                  context,
                  ref,
                  session: page.session,
                  id: page.id,
                  title: title,
                  source: source,
                  mobile: mobile,
                ),
          child: DwoGlassCard(
            fill: d.inputFill,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              spacing: 10,
              children: [
                Icon(
                  FLucideIcons.blocks,
                  size: 18,
                  color: deleted ? d.textSecondary : d.accent,
                ),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.shellChatTool.copyWith(color: d.textPrimary),
                  ),
                ),
                Text(
                  action,
                  style: DwoText.hint.copyWith(color: d.textSecondary),
                ),
                if (!deleted)
                  Icon(
                    FLucideIcons.arrowUpRight,
                    size: 15,
                    color: d.textSecondary,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Bind to the pane that rendered the assistant message, not global focus.
class _InlineOpenUi extends ConsumerWidget {
  const _InlineOpenUi({
    super.key,
    required this.part,
    required this.message,
    required this.recordedAtMs,
    required this.fallback,
  });
  final UiBlock part;
  final String message;
  final int? recordedAtMs;
  final Widget fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final source = ref.watch(composerTargetTabProvider);
    final session =
        ref.watch(activeAcpSessionProvider.select((s) => s?.sessionId)) ??
        ref.watch(
          shellControllerProvider.select(
            (s) => s.tabs.where((t) => t.id == source).firstOrNull?.sessionId,
          ),
        );
    if (session == null) return fallback;
    final book = ref.watch(liveUiBookProvider(session));
    if (!part.complete) {
      return _StreamingUi(
        source: part.source!,
        sources: book.sources,
        fallback: fallback,
      );
    }
    final mobile = ref.watch(mobileClientProvider);
    return ListenableBuilder(
      listenable: book,
      builder: (context, _) {
        if (!book.ready) return const Center(child: DwoStepSpinner(size: 16));
        final entry = book.register(part, message, recordedAtMs: recordedAtMs);
        if (entry == null) return fallback;
        void open(SessionViewEntry current) => _openUiPage(
          context,
          ref,
          session: session,
          id: current.id,
          title: current.title,
          source: source,
          mobile: mobile,
        );

        return _BoundUi(
          key: ObjectKey(entry),
          book: book,
          entry: entry,
          expand: () => open(entry),
          save: _saveUiPage(book, entry, open),
          openWindow: mobile
              ? null
              : () =>
                    ref.read(openUiWindowsProvider).open(session, book, entry),
        );
      },
    );
  }
}

class _StreamingUi extends StatefulWidget {
  const _StreamingUi({
    required this.source,
    required this.sources,
    required this.fallback,
  });
  final String source;
  final UiValues sources;
  final Widget fallback;
  @override
  State<_StreamingUi> createState() => _StreamingUiState();
}

class _StreamingUiState extends State<_StreamingUi> {
  late OpenUiDocument doc;
  @override
  void initState() {
    super.initState();
    doc = OpenUiDocument(sources: widget.sources)..push(widget.source);
  }

  @override
  void didUpdateWidget(_StreamingUi old) {
    super.didUpdateWidget(old);
    if (widget.source == old.source) return;
    if (widget.source.startsWith(old.source)) {
      doc.push(widget.source.substring(old.source.length));
    } else {
      doc.dispose();
      doc = OpenUiDocument(sources: widget.sources)..push(widget.source);
    }
  }

  @override
  void dispose() {
    doc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      doc.failed ? widget.fallback : OpenUiView(document: doc);
}

class _BoundUi extends ConsumerStatefulWidget {
  const _BoundUi({
    super.key,
    required this.book,
    required this.entry,
    this.expand,
    this.save,
    this.openWindow,
    this.builder,
  });
  final OpenUiBook book;
  final SessionViewEntry entry;
  final VoidCallback? expand, openWindow;
  final OpenUiActionButton? save;
  final Widget Function(OpenUiDocument)? builder;
  @override
  ConsumerState<_BoundUi> createState() => _BoundUiState();
}

class _BoundUiState extends ConsumerState<_BoundUi> {
  late final OpenUiDocument doc;
  @override
  void initState() {
    super.initState();
    doc = widget.book.attach(widget.entry);
  }

  @override
  void dispose() {
    widget.book.detach(widget.entry);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.builder case final builder?) return builder(doc);
    final inline = widget.expand != null;
    if (inline && (doc.live || doc.standard?.hasTimer == true)) {
      // Focus belongs to the conversation, not to an individual form field.
      // Re-entering this pane never grants a new play gesture.
      final tab = ref.watch(composerTargetTabProvider);
      ref.listen(windowFocusProvider, (_, focused) {
        if (!focused) doc.unfocusChat(this);
      });
      ref.listen(shellControllerProvider.select((s) => s.activeTabId), (_, id) {
        if (id != tab) doc.unfocusChat(this);
      });
    }
    final d = context.dwo;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        OpenUiView(document: doc, inlineClient: inline ? this : null),
        if (widget.expand != null || widget.entry.changes.isNotEmpty)
          LayoutBuilder(
            builder: (context, size) => Row(
              children: [
                Expanded(
                  child: Text(
                    widget.entry.changes.isEmpty
                        ? ''
                        : context.tr('更改将随下一条消息发送'),
                    style: DwoText.hint.copyWith(color: d.textSecondary),
                  ),
                ),
                if (widget.expand != null)
                  OpenUiActions(
                    document: doc,
                    onPause: (pause) => doc.setPaused(pause, inline: this),
                    openWindow: widget.openWindow,
                    save: widget.save,
                    compact:
                        size.maxWidth < 165 ||
                        (widget.entry.changes.isNotEmpty &&
                            size.maxWidth < 315),
                    trailing: OpenUiActionButton(
                      icon: FLucideIcons.maximize2,
                      label: '放大查看',
                      onPressed: widget.expand,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
