part of '../chat_body.dart';

/// Shares the transcript's streaming Markdown, selection and scroll-follow
/// behavior. A paged thought stays lazy until the user asks to copy it.
class _TrajectoryTextPreview extends ConsumerWidget {
  const _TrajectoryTextPreview({
    super.key,
    required this.step,
    required this.onClose,
  });

  final _TrajectoryStep step;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final event = step.event;
    final thought = event is ShellChatThink ? event : null;
    final paged = thought?.hasPagedBody == true;
    String text() =>
        event is ShellChatParagraph ? event.text : thought?.body ?? '';
    final title = thought == null ? context.tr('输出') : context.tr('思考');
    return _TrajectoryPreviewFrame(
      icon: step.icon,
      title: title,
      onClose: onClose,
      action: ChatCopyButton.lazy(text, label: context.tr('复制')),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 5, 8),
        child: ChatThoughtViewport(
          text: paged ? '' : text(),
          running: step.running,
          pageCount: thought?.pageCount,
          pageBuilder: thought?.pageAt,
          directory: _resolveSessionCwd(ref, watch: true),
          previewStyle: DwoText.shellChatBody.copyWith(color: dwo.textPrimary),
        ),
      ),
    );
  }
}

class _TrajectoryPreviewFrame extends StatelessWidget {
  const _TrajectoryPreviewFrame({
    required this.icon,
    required this.title,
    required this.onClose,
    required this.child,
    this.action,
    this.closeKey,
  });

  final IconData icon;
  final String title;
  final VoidCallback onClose;
  final Widget child;
  final Widget? action;
  final Key? closeKey;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: dwo.surface,
        border: Border.all(
          color: dwo.chatFrameBorder,
          width: DwoMetrics.hairlineOf(context),
        ),
        borderRadius: BorderRadius.circular(DwoMetrics.shellChatCodeRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ColoredBox(
            color: dwo.chatCodeSurface,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
              child: Row(
                spacing: 8,
                children: [
                  Icon(
                    icon,
                    size: DwoMetrics.shellChatIcon,
                    color: dwo.chatToolText,
                  ),
                  Text(
                    title,
                    style: DwoText.shellChatTool.copyWith(
                      color: dwo.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  ?action,
                  DwoIconButton(
                    key: closeKey,
                    icon: FLucideIcons.x,
                    variant: DwoIconButtonVariant.plain,
                    size: 28,
                    iconSize: 14,
                    semanticLabel: context.tr('关闭预览'),
                    onPressed: onClose,
                  ),
                ],
              ),
            ),
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}

Future<void> _openTrajectoryFile(
  BuildContext context,
  WidgetRef ref,
  String path,
) async {
  if (ref.read(_localChatHost) != true) return;
  try {
    final directory = _resolveSessionCwd(ref);
    if (await ref
        .read(chatFileOpenerProvider)
        .open(path, directory: directory)) {
      return;
    }
  } catch (_) {
    // Missing files and unavailable external handlers share the same feedback.
  }
  if (!context.mounted) return;
  ref
      .read(toastProvider.notifier)
      .show('${context.tr('无法打开文件')}：$path', isError: true);
}

class _TrajectoryArtifacts extends ConsumerWidget {
  const _TrajectoryArtifacts({
    required this.paths,
    required this.selected,
    required this.onPreview,
  });

  final List<String> paths;
  final String? selected;
  final ValueChanged<String> onPreview;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final local = ref.watch(_localChatHost);
    void download(String path) => _downloadToolFile(context, ref, path);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            spacing: DwoMetrics.shellChatRowGap,
            children: [
              Icon(
                FLucideIcons.package,
                size: DwoMetrics.shellChatIcon,
                color: dwo.chatToolText,
              ),
              Expanded(
                child: Text(
                  context.tr('本轮产物 # 个').replaceFirst('#', '${paths.length}'),
                  style: DwoText.shellChatTool.copyWith(
                    color: dwo.chatToolText,
                  ),
                ),
              ),
            ],
          ),
        ),
        for (final path in paths)
          ChatTooltip(
            message: path,
            monospace: true,
            child: _ChatPreviewRow(
              icon: FLucideIcons.fileText,
              label: _fileNameOf(
                Uri.tryParse(path)?.pathSegments.lastOrNull ?? path,
              ),
              selected: path == selected,
              onTap: switch (local) {
                true => () => onPreview(path),
                false => () => download(path),
                null => null,
              },
              trailing: [
                if (local == false)
                  _downloadButton(context, () => download(path)),
                if (local == true)
                  DwoIconButton.small(
                    key: ValueKey('trajectory-open:$path'),
                    semanticLabel: context.tr('打开文件'),
                    icon: FLucideIcons.arrowUpRight,
                    color: dwo.textSecondary,
                    onPressed: () => _openTrajectoryFile(context, ref, path),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _TrajectoryArtifactPreview extends ConsumerStatefulWidget {
  const _TrajectoryArtifactPreview({
    super.key,
    required this.path,
    required this.onClose,
  });

  final String path;
  final VoidCallback onClose;

  @override
  ConsumerState<_TrajectoryArtifactPreview> createState() =>
      _TrajectoryArtifactPreviewState();
}

class _TrajectoryArtifactPreviewState
    extends ConsumerState<_TrajectoryArtifactPreview> {
  late final _directory = _resolveSessionCwd(ref);
  late final _lines = ref
      .read(chatFileOpenerProvider)
      .readLines(widget.path, directory: _directory);

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final path = widget.path;
    final image = RegExp(
      r'\.(png|jpe?g|gif|webp|svg)$',
      caseSensitive: false,
    ).hasMatch(path);
    final text = RegExp(
      r'\.(md|txt|csv|tsv|html?)$',
      caseSensitive: false,
    ).hasMatch(path);
    Widget unavailable() => Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            context.tr('无法预览此文件'),
            style: DwoText.shellChatTool.copyWith(color: dwo.textSecondary),
          ),
          TextButton.icon(
            icon: const Icon(FLucideIcons.arrowUpRight, size: 14),
            label: Text(context.tr('打开文件')),
            onPressed: () => _openTrajectoryFile(context, ref, path),
          ),
        ],
      ),
    );
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        border: Border.all(
          color: dwo.chatFrameBorder,
          width: DwoMetrics.hairlineOf(context),
        ),
        borderRadius: BorderRadius.circular(DwoMetrics.shellChatCodeRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ColoredBox(
            color: dwo.chatCodeSurface,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                spacing: 8,
                children: [
                  Icon(
                    FLucideIcons.package,
                    size: DwoMetrics.shellChatIcon,
                    color: dwo.chatToolText,
                  ),
                  Expanded(
                    child: ChatTooltip(
                      message: path,
                      child: InkWell(
                        onTap: () => _openTrajectoryFile(context, ref, path),
                        child: Text(
                          _displayPathFor(path, _directory),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.shellChatPath.copyWith(
                            color: dwo.textPrimary,
                            decoration: TextDecoration.underline,
                          ),
                        ),
                      ),
                    ),
                  ),
                  DwoIconButton.small(
                    icon: FLucideIcons.x,
                    semanticLabel: context.tr('关闭预览'),
                    onPressed: widget.onClose,
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: image
                ? ChatReadImage(path: path, directory: _directory)
                : !text
                ? unavailable()
                : FutureBuilder<List<String>?>(
                    future: _lines,
                    builder: (context, snapshot) {
                      if (snapshot.connectionState != ConnectionState.done) {
                        return Center(
                          child: DwoStepSpinner(size: 14, color: dwo.accent),
                        );
                      }
                      final lines = snapshot.data;
                      if (lines == null) return unavailable();
                      if (lines.isEmpty) {
                        return Center(child: Text(context.tr('文件为空')));
                      }
                      return SelectionArea(
                        contextMenuBuilder: dwoSelectableContextMenu,
                        child: ListView.builder(
                          primary: false,
                          padding: const EdgeInsets.all(12),
                          itemCount: lines.length,
                          itemBuilder: (_, i) => Text(
                            lines[i],
                            style: DwoText.shellChatCode.copyWith(
                              color: dwo.textPrimary,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}

class _TrajectoryDiff extends ConsumerWidget {
  const _TrajectoryDiff({
    super.key,
    required this.change,
    required this.loading,
    required this.onClose,
  });

  final _TurnFileChange change;
  final bool loading;
  final VoidCallback onClose;

  Future<void> _locate(BuildContext context, WidgetRef ref, int index) async {
    final target = change.diff[index];
    final line = target.newLine;
    final lines = line == null || ref.read(_localChatHost) != true
        ? null
        : await ref
              .read(chatFileOpenerProvider)
              .readLines(change.path, directory: _resolveSessionCwd(ref));
    if (!context.mounted) return;
    // Historical line numbers may have moved. Never point at unrelated code.
    final matches =
        line != null &&
        lines != null &&
        line > 0 &&
        line <= lines.length &&
        lines[line - 1] == target.text;
    final note = matches
        ? null
        : line == null
        ? context.tr('已删除的行')
        : lines == null
        ? context.tr('无法读取当前文件，显示当时的变更')
        : context.tr('当前文件与记录不一致，显示当时的变更');
    await showDwoDialog<void>(
      context: context,
      builder: (dialog) => DwoDialogShell(
        title: '${change.fileName}:${line ?? target.oldLine}',
        children: [
          if (note != null)
            Text(
              note,
              style: DwoText.shellChatFoot.copyWith(
                color: dialog.dwo.textSecondary,
              ),
            ),
          Flexible(
            child: _TrajectorySource(
              language: chatCodeLanguageForPath(change.path),
              focusIndex: matches ? line - 1 : index,
              count: matches ? lines.length : change.diff.length,
              lineAt: (i) => matches
                  ? ShellChatDiffLine(
                      ShellChatDiffKind.context,
                      lines[i],
                      newLine: i + 1,
                    )
                  : change.diff[i],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final caption = DwoText.shellWorkCaption;
    final local = ref.watch(_localChatHost);
    final path = _displayPathFor(
      change.path,
      _resolveSessionCwd(ref, watch: true),
    );
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        border: Border.all(
          color: dwo.chatFrameBorder,
          width: DwoMetrics.hairlineOf(context),
        ),
        borderRadius: BorderRadius.circular(DwoMetrics.shellChatCodeRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ColoredBox(
            color: dwo.chatCodeSurface,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                spacing: 8,
                children: [
                  Icon(
                    FLucideIcons.fileCode,
                    size: DwoMetrics.shellChatIcon,
                    color: dwo.chatToolText,
                  ),
                  Expanded(
                    child: ChatTooltip(
                      message: change.path,
                      child: InkWell(
                        key: ValueKey('trajectory-file:${change.path}'),
                        onTap: local == true
                            ? () =>
                                  _openTrajectoryFile(context, ref, change.path)
                            : null,
                        child: Text(
                          path,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.shellChatPath.copyWith(
                            color: dwo.textPrimary,
                            decoration: local == true
                                ? TextDecoration.underline
                                : null,
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (change.added > 0)
                    Text(
                      '+${change.added}',
                      style: caption.copyWith(color: dwo.chatDiffAddText),
                    ),
                  if (change.removed > 0)
                    Text(
                      '-${change.removed}',
                      style: caption.copyWith(color: dwo.chatDiffDelText),
                    ),
                  if (local == false && change.downloadable)
                    _downloadButton(
                      context,
                      () => _downloadToolFile(context, ref, change.path),
                    ),
                  DwoIconButton.small(
                    icon: FLucideIcons.x,
                    semanticLabel: context.tr('关闭变更预览'),
                    onPressed: onClose,
                  ),
                ],
              ),
            ),
          ),
          if (change.diff.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                loading ? context.tr('正在加载') : context.tr('暂无变更内容'),
                style: caption.copyWith(color: dwo.textSecondary),
              ),
            )
          else
            Expanded(
              child: SelectionArea(
                contextMenuBuilder: dwoSelectableContextMenu,
                child: DwoScrollFade(
                  edgeFade: DwoMetrics.shellChatCodeEdgeFade,
                  fadeColor: dwo.surface,
                  child: ListView.builder(
                    primary: false,
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    itemCount: change.diff.length,
                    itemBuilder: (context, index) {
                      final line = change.diff[index];
                      final number = line.newLine ?? line.oldLine;
                      final row = _TurnDiffLine(
                        line: line,
                        language: chatCodeLanguageForPath(change.path),
                      );
                      if (number == null) return row;
                      return Padding(
                        padding: EdgeInsets.only(
                          top: change.diffSectionStarts.contains(index) ? 8 : 0,
                        ),
                        child: ChatTooltip(
                          message: context
                              .tr('定位到第 # 行')
                              .replaceFirst('#', '$number'),
                          child: InkWell(
                            key: ValueKey('trajectory-line:$index'),
                            onTap: () => _locate(context, ref, index),
                            child: row,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A local source view can jump to a line even if the system file handler
/// does not support editor-specific line and column arguments.
class _TrajectorySource extends StatefulWidget {
  const _TrajectorySource({
    required this.language,
    required this.focusIndex,
    required this.count,
    required this.lineAt,
  });

  final String language;
  final int focusIndex;
  final int count;
  final ShellChatDiffLine Function(int) lineAt;

  @override
  State<_TrajectorySource> createState() => _TrajectorySourceState();
}

class _TrajectorySourceState extends State<_TrajectorySource> {
  final _scroll = ScrollController();
  final _list = ListController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_list.isAttached) return;
      _list.jumpToItem(
        index: widget.focusIndex,
        scrollController: _scroll,
        alignment: .5,
      );
    });
  }

  @override
  void dispose() {
    _list.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return SelectionArea(
      contextMenuBuilder: dwoSelectableContextMenu,
      child: DwoScrollFade(
        edgeFade: DwoMetrics.shellChatCodeEdgeFade,
        child: CustomScrollView(
          controller: _scroll,
          slivers: [
            SuperSliverList.builder(
              listController: _list,
              itemCount: widget.count,
              itemBuilder: (context, i) {
                final row = _TurnDiffLine(
                  line: widget.lineAt(i),
                  language: widget.language,
                );
                if (i != widget.focusIndex) return row;
                return Container(
                  key: ValueKey('trajectory-focus:${i + 1}'),
                  decoration: BoxDecoration(
                    color: dwo.accent.withValues(alpha: .12),
                    border: Border(
                      left: BorderSide(color: dwo.accent, width: 3),
                    ),
                  ),
                  child: row,
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
