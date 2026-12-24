part of '../chat_body.dart';

Widget _downloadButton(BuildContext context, VoidCallback onPressed) {
  final label = context.tr('下载文件');
  return ChatTooltip(
    message: label,
    child: DwoIconButton.small(
      semanticLabel: label,
      icon: FLucideIcons.download,
      color: context.dwo.textSecondary,
      onPressed: onPressed,
    ),
  );
}

class _TurnFileChange {
  const _TurnFileChange({
    required this.path,
    required this.displayPath,
    required this.diff,
    required this.diffSectionStarts,
    required this.added,
    required this.removed,
    required this.verb,
    required this.count,
  });

  /// Target path (the right-hand side of a move).
  final String path;

  /// The label the edit card used, including `old → new` for moves.
  final String displayPath;
  final List<ShellChatDiffLine> diff;
  final List<int> diffSectionStarts;
  final int added;
  final int removed;
  final String verb;

  /// How many edits in this turn touched the same path.
  final int count;

  _TurnFileChange merge(ShellChatEdit edit, List<ShellChatDiffLine> lines) {
    final editAdded = edit.effectiveAddedLines;
    final editRemoved = edit.effectiveRemovedLines;
    return _TurnFileChange(
      path: path,
      displayPath: edit.path.isEmpty ? displayPath : edit.path,
      diff: [...diff, ...lines],
      diffSectionStarts: [
        ...diffSectionStarts,
        if (lines.isNotEmpty && diff.isNotEmpty) diff.length,
      ],
      added: added + editAdded,
      removed: removed + editRemoved,
      verb: edit.verb,
      count: count + 1,
    );
  }

  _TurnFileChange withDisplayPath(String value) => _TurnFileChange(
    path: path,
    displayPath: value,
    diff: diff,
    diffSectionStarts: diffSectionStarts,
    added: added,
    removed: removed,
    verb: verb,
    count: count,
  );

  /// Keep the target name even when the path prefix doesn't fit.
  String get fileName => _fileNameOf(displayPath);

  bool get downloadable => verb != '删除' && path.isNotEmpty;

  /// Directory that contains [fileName], or '' for a bare file name.
  String get directory => _directoryOf(displayPath);
}

String _displayPathFor(String displayPath, String? cwd) {
  if (cwd == null || cwd.isEmpty) return displayPath;
  final root = WorkspaceOpener.localPath(cwd)
      .replaceAll('\\', '/')
      .replaceAll(RegExp(r'/+$'), '');
  final windows = RegExp(r'^(?:[a-zA-Z]:|//)').hasMatch(root);
  final prefix = '${windows ? root.toLowerCase() : root}/';
  return displayPath
      .split(' → ')
      .map((part) {
        final path = WorkspaceOpener.localPath(part);
        final normalized = path.replaceAll('\\', '/');
        final comparable = windows ? normalized.toLowerCase() : normalized;
        final relative =
            comparable.startsWith(prefix) && comparable.length > prefix.length
            ? normalized.substring(prefix.length)
            : path;
        return windows ? relative.replaceAll('/', '\\') : relative;
      })
      .join(' → ');
}

/// The right-hand side of a `old → new` move label, or the path itself.
String _changeTarget(String displayPath) =>
    displayPath.split(' → ').last.trim();

String _fileNameOf(String displayPath) {
  final target = _changeTarget(displayPath);
  if (target.isEmpty) return displayPath;
  final name = target.split(RegExp(r'[/\\]+')).last;
  return name.isEmpty ? target : name;
}

String _directoryOf(String displayPath) {
  final target = _changeTarget(displayPath);
  final index = math.max(target.lastIndexOf('/'), target.lastIndexOf('\\'));
  return index <= 0 ? '' : target.substring(0, index);
}

List<_TurnFileChange> _collectTurnChanges(
  Iterable<ShellChatBlock> blocks, {
  bool includeContext = false,
}) {
  final byPath = <String, _TurnFileChange>{};
  for (final block in blocks) {
    if (block is! ShellChatToolGroup) continue;
    for (final tool in block.tools) {
      if (tool is! ShellChatEdit || tool.failed || tool.path.isEmpty) continue;
      final path = tool.path.split(' → ').last;
      final existing = byPath[path];
      final lines = includeContext ? tool.reviewDiff ?? tool.diff : tool.diff;
      if (existing != null) {
        byPath[path] = existing.merge(tool, lines);
        continue;
      }
      byPath[path] = _TurnFileChange(
        path: path,
        displayPath: tool.path,
        diff: lines,
        diffSectionStarts: const [],
        added: tool.effectiveAddedLines,
        removed: tool.effectiveRemovedLines,
        verb: tool.verb,
        count: 1,
      );
    }
  }
  return byPath.values.toList(growable: false);
}

/// A compact review card for the latest turn: one row per changed file, with
/// the latest diff available on demand. It deliberately lives outside the
/// completed-work disclosure so it survives the turn folding.
class _TurnChanges extends ConsumerStatefulWidget {
  // Two header lines, divider and vertical list insets.
  static const headerExtent = 80.0;

  const _TurnChanges({
    required this.identity,
    required this.changes,
    this.footer,
    this.onReview,
    this.reviewPath,
    this.detailLoaded = true,
    this.onHydrate,
  });

  final String identity;
  final List<_TurnFileChange> changes;
  final Widget? footer;
  final ValueChanged<_TurnFileChange>? onReview;
  final String? reviewPath;
  final bool detailLoaded;
  final Future<void> Function()? onHydrate;

  @override
  ConsumerState<_TurnChanges> createState() => _TurnChangesState();
}

class _TurnChangesState extends ConsumerState<_TurnChanges>
    with SingleTickerProviderStateMixin {
  static const _limit = 5;

  bool _showAll = false;
  bool _hydrating = false;
  String? _previewPath;
  String? _pinnedPath;
  late final DwoAnimatedPopupEntry _previewPopup = DwoAnimatedPopupEntry(
    vsync: this,
  );
  Timer? _hideTimer;
  Timer? _hoverTimer;
  final _anchors = <String, GlobalKey>{};

  int get _added => widget.changes.fold(0, (sum, change) => sum + change.added);
  int get _removed =>
      widget.changes.fold(0, (sum, change) => sum + change.removed);

  bool _canPreview(_TurnFileChange change) =>
      change.diff.isNotEmpty ||
      (!widget.detailLoaded &&
          widget.onHydrate != null &&
          (change.added > 0 || change.removed > 0 || change.verb != '移动'));

  Future<void> _hydrateAndShowPreview(String path, {required bool pin}) async {
    if (_hydrating || widget.onHydrate == null) return;
    _hydrating = true;
    try {
      await widget.onHydrate!();
    } catch (_) {}
    if (!mounted) return;
    _hydrating = false;
    final updated = widget.changes
        .where((item) => item.path == path)
        .firstOrNull;
    if (updated != null && updated.diff.isNotEmpty) {
      _showPreview(updated, pin: pin);
    }
  }

  Future<void> _openWorkspace(String cwd) async {
    if (ref.read(_localChatHost) != true) return;
    try {
      await ref.read(workspaceOpenerProvider).open(cwd);
    } catch (error) {
      if (mounted) showDwoToast(context, error.toString(), isError: true);
    }
  }

  Future<void> _openFile(_TurnFileChange change) async {
    if (ref.read(_localChatHost) != true) return;
    final cwd = _resolveSessionCwd(ref);
    final resolved = ChatFileOpener.resolve(change.path, directory: cwd);
    try {
      if (resolved != null) {
        await ref.read(workspaceOpenerProvider).reveal(resolved.toFilePath());
        return;
      }
    } catch (_) {
      if (!mounted) return;
    }
    if (!mounted) return;
    ref
        .read(toastProvider.notifier)
        .show('${context.tr('无法打开文件夹')}：${change.path}', isError: true);
  }

  void _download(_TurnFileChange change) {
    _hidePreview();
    _downloadToolFile(context, ref, change.path);
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _hoverTimer?.cancel();
    _previewPopup.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant _TurnChanges oldWidget) {
    super.didUpdateWidget(oldWidget);
    final path = _previewPath;
    if (path == null) return;
    if (!widget.changes.any((change) => change.path == path)) {
      _removePreview();
    } else {
      _previewPopup.markNeedsBuild();
    }
  }

  GlobalKey _anchorFor(String path) =>
      _anchors.putIfAbsent(path, GlobalKey.new);

  void _cancelHide() {
    _hideTimer?.cancel();
    _hideTimer = null;
  }

  void _cancelHoverTimer() {
    _hoverTimer?.cancel();
    _hoverTimer = null;
  }

  void _scheduleHide() {
    _cancelHide();
    _cancelHoverTimer();
    // Leave enough time to travel from a lower file row up into the floating
    // preview. The preview can be several rows tall, so a short tooltip-style
    // delay made it disappear before the pointer reached the scroll area.
    _hideTimer = Timer(const Duration(milliseconds: 450), () {
      if (_pinnedPath == null) _hidePreview();
    });
  }

  void _hidePreview() {
    _cancelHide();
    _cancelHoverTimer();
    if (!_previewPopup.isOpen) return;
    setState(() {
      _previewPath = null;
      _pinnedPath = null;
    });
    _previewPopup.hide();
  }

  void _removePreview() {
    _cancelHoverTimer();
    _previewPopup.removeImmediate();
    _previewPath = null;
    _pinnedPath = null;
  }

  /// Show the preview only after the pointer has settled on a row. This keeps
  /// quick mouse travel across the file list from flashing a panel for every
  /// row it crosses; an intentional hover still opens it after 450ms.
  void _requestPreview(_TurnFileChange change) {
    if (!_canPreview(change)) return;
    _cancelHide();
    if (_previewPath == change.path) {
      _cancelHoverTimer();
      _previewPopup.markNeedsBuild();
      return;
    }
    _cancelHoverTimer();
    _hoverTimer = Timer(const Duration(milliseconds: 450), () {
      _hoverTimer = null;
      if (!mounted || _previewPath == change.path) return;
      if (change.diff.isEmpty &&
          !widget.detailLoaded &&
          widget.onHydrate != null) {
        unawaited(_hydrateAndShowPreview(change.path, pin: false));
      } else {
        _showPreview(change);
      }
    });
  }

  void _showPreview(_TurnFileChange change, {bool pin = false}) {
    if (change.diff.isEmpty) return;
    _cancelHide();
    _cancelHoverTimer();
    if (_previewPath == change.path) {
      if (pin) setState(() => _pinnedPath = change.path);
      _previewPopup.markNeedsBuild();
      return;
    }
    _removePreview();
    final anchor =
        _anchorFor(change.path).currentContext?.findRenderObject()
            as RenderBox?;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (anchor == null || overlay == null) return;
    final overlayBox = overlay.context.findRenderObject()! as RenderBox;
    final origin = overlayBox.localToGlobal(Offset.zero);
    final anchorTopLeft = anchor.localToGlobal(Offset.zero) - origin;
    final popupWidth = math.min(760.0, overlayBox.size.width - 24);
    final estimatedHeight = 52.0 + change.diff.length * 24.0;
    final availableAbove = (anchorTopLeft.dy - 18)
        .clamp(140.0, overlayBox.size.height - 24)
        .toDouble();
    final panelHeight = math.min(estimatedHeight, availableAbove);
    final left = anchorTopLeft.dx
        .clamp(12.0, overlayBox.size.width - popupWidth - 12)
        .toDouble();
    final idealTop = anchorTopLeft.dy - panelHeight - 6;
    final top = idealTop
        .clamp(12.0, overlayBox.size.height - panelHeight - 12)
        .toDouble();
    _previewPath = change.path;
    _pinnedPath = pin ? change.path : null;
    final download = ref.read(_localChatHost) == false && change.downloadable;
    _previewPopup.show(
      overlay,
      (_) => Stack(
        children: [
          if (_pinnedPath != null)
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _hidePreview,
              ),
            ),
          Positioned(
            left: left,
            top: top,
            width: popupWidth,
            child: DwoPopupTransition(
              animation: _previewPopup.animation,
              slideOffset: const Offset(0, 6),
              child: Material(
                type: MaterialType.transparency,
                child: DwoPopupPanel(
                  width: popupWidth,
                  child: MouseRegion(
                    onEnter: (_) {
                      _cancelHide();
                      _cancelHoverTimer();
                    },
                    onExit: (_) => _scheduleHide(),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: panelHeight),
                      child: _TurnDiffPreview(
                        key: ValueKey('turn-change-preview:${change.path}'),
                        change: change,
                        onDownload: download ? () => _download(change) : null,
                        onClose: _pinnedPath == null ? null : _hidePreview,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    setState(() {});
  }

  void _togglePreview(_TurnFileChange change) {
    if (!_canPreview(change)) return;
    if (_previewPath == change.path) {
      _hidePreview();
    } else if (change.diff.isEmpty &&
        !widget.detailLoaded &&
        widget.onHydrate != null) {
      unawaited(_hydrateAndShowPreview(change.path, pin: true));
    } else {
      _showPreview(change, pin: true);
    }
  }

  Widget _fileRow(
    _TurnFileChange change, {
    required bool local,
    required bool remote,
  }) {
    final dwo = context.dwo;
    final review = widget.onReview;
    final path = change.path;
    final rowKey = ValueKey('turn-change-row:$path');
    final openKey = ValueKey('turn-change-open:$path');
    final tooltip = change.displayPath == change.fileName
        ? ''
        : change.displayPath;

    // Only the name reveals a local file. The prefix and remaining space
    // keep the same diff interaction as the rest of the row.
    Widget fileLink(Widget label) {
      final target = _changeTarget(change.displayPath);
      return Align(
        alignment: Alignment.centerLeft,
        child: ChatTooltip(
          message: tooltip,
          child: _ChangePath(
            prefix: target.endsWith(change.fileName)
                ? target.substring(0, target.length - change.fileName.length)
                : '',
            name: local
                ? DwoAction(
                    key: openKey,
                    onPressed: () => _openFile(change),
                    child: label,
                  )
                : label,
          ),
        ),
      );
    }

    final row = _ChatPreviewRow(
      key: review == null ? _anchorFor(path) : openKey,
      icon: FLucideIcons.fileText,
      label: change.fileName,
      labelStyle: DwoText.shellChatTool.copyWith(
        color: dwo.textPrimary,
        fontSize: 14,
      ),
      wrapLabel: review == null ? fileLink : null,
      selected: (review == null ? _previewPath : widget.reviewPath) == path,
      onTap: review != null
          ? () => review(change)
          : _canPreview(change)
          ? () => _togglePreview(change)
          : null,
      trailing: [
        if (change.count > 1)
          Text(
            '×${change.count}',
            style: DwoText.shellWorkCaption.copyWith(color: dwo.textSecondary),
          ),
        if (change.added > 0)
          Text(
            '+${change.added}',
            style: DwoText.shellWorkCaption.copyWith(
              color: dwo.chatDiffAddText,
            ),
          ),
        if (change.removed > 0)
          Text(
            '-${change.removed}',
            style: DwoText.shellWorkCaption.copyWith(
              color: dwo.chatDiffDelText,
            ),
          ),
        if (remote && change.downloadable)
          _downloadButton(context, () => _download(change)),
      ],
    );
    if (review != null) {
      return ChatTooltip(
        key: rowKey,
        message: tooltip,
        monospace: true,
        child: row,
      );
    }
    return MouseRegion(
      key: rowKey,
      onEnter: (_) => _requestPreview(change),
      onExit: (_) => _scheduleHide(),
      child: row,
    );
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final local = ref.watch(_localChatHost);
    final directory = _resolveSessionCwd(ref, watch: true);
    final cwd = directory == null ? null : WorkspaceOpener.localPath(directory);
    // A provisional managed path is relative to the daemon profile. Never
    // try to open it relative to the desktop process's own directory.
    final canOpen =
        local == true &&
        cwd != null &&
        RegExp(r'^(?:[a-zA-Z]:[\\/]|\\\\|/)').hasMatch(cwd);
    final changes = cwd == null
        ? widget.changes
        : [
            for (final change in widget.changes)
              change.withDisplayPath(_displayPathFor(change.displayPath, cwd)),
          ];
    // Trajectory review already has its own bounded, scrollable column.
    final visible = _showAll || widget.onReview != null
        ? changes
        : changes.take(_limit).toList(growable: false);
    final hidden = changes.length - visible.length;

    return Container(
      key: ValueKey('turn-changes:${widget.identity}'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: dwo.chatCodeSurface,
        border: Border.all(
          color: dwo.chatFrameBorder,
          width: DwoMetrics.hairlineOf(context),
        ),
        borderRadius: BorderRadius.circular(DwoMetrics.shellChatCodeRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (changes.isNotEmpty) ...[
            _TurnChangesHeader(
              count: changes.length,
              added: _added,
              removed: _removed,
              cwd: cwd,
              remote: local == false,
              open: canOpen ? () => _openWorkspace(cwd) : null,
            ),
            Divider(
              height: 1,
              thickness: DwoMetrics.hairlineOf(context),
              color: dwo.chatFrameBorder,
            ),
            const SizedBox(height: 4),
            for (final change in visible)
              _fileRow(
                change,
                local: local == true && (cwd == null || canOpen),
                remote: local == false,
              ),
            const SizedBox(height: 4),
          ],
          if (hidden > 0)
            GestureDetector(
              key: ValueKey('turn-changes-show-more:${widget.identity}'),
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _showAll = true),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: [
                    Text(
                      context.tr('再显示 # 个文件').replaceFirst('#', '$hidden'),
                      style: DwoText.shellChatTool.copyWith(
                        color: dwo.chatToolText,
                      ),
                    ),
                    Icon(
                      FLucideIcons.chevronDown,
                      size: DwoMetrics.shellChatIcon,
                      color: dwo.chatToolText,
                    ),
                  ],
                ),
              ),
            ),
          if (widget.footer case final footer?) ...[
            if (changes.isNotEmpty)
              Divider(
                height: 1,
                thickness: DwoMetrics.hairlineOf(context),
                color: dwo.chatFrameBorder,
              ),
            footer,
          ],
        ],
      ),
    );
  }
}

/// Hover/click preview for one changed file. The panel is an overlay rather
/// than an inline disclosure so the file list keeps its full height.
class _TurnDiffPreview extends StatelessWidget {
  const _TurnDiffPreview({
    super.key,
    required this.change,
    this.onDownload,
    this.onClose,
  });

  final _TurnFileChange change;
  final VoidCallback? onDownload;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final style = DwoText.shellChatPath.copyWith(color: dwo.textPrimary);
    final caption = DwoText.shellWorkCaption.copyWith(color: dwo.textSecondary);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: onClose == null
              ? const EdgeInsets.fromLTRB(14, 10, 14, 9)
              : const EdgeInsets.fromLTRB(14, 6, 6, 7),
          child: Row(
            spacing: 8,
            children: [
              Expanded(
                child: ChatTooltip(
                  message: change.displayPath == change.fileName
                      ? ''
                      : change.displayPath,
                  monospace: true,
                  child: Row(
                    spacing: 8,
                    children: [
                      Flexible(
                        child: Text(
                          change.fileName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: style,
                        ),
                      ),
                      if (change.directory.isNotEmpty)
                        Expanded(
                          child: Text(
                            change.directory,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: caption,
                          ),
                        ),
                    ],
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
              if (onDownload != null) _downloadButton(context, onDownload!),
              if (onClose != null)
                DwoIconButton.small(
                  key: const ValueKey('turn-change-preview-close'),
                  icon: FLucideIcons.x,
                  semanticLabel: context.tr('关闭预览'),
                  color: dwo.textSecondary,
                  onPressed: onClose,
                ),
            ],
          ),
        ),
        Divider(height: 1, thickness: 1, color: dwo.borderSoft),
        Flexible(
          child: dwoScrollView(
            child: SelectionArea(
              contextMenuBuilder: dwoSelectableContextMenu,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < change.diff.length; i++) ...[
                    if (change.diffSectionStarts.contains(i))
                      const SizedBox(height: 5),
                    _TurnDiffLine(
                      line: change.diff[i],
                      language: chatCodeLanguageForPath(change.path),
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

class _TurnDiffLine extends StatelessWidget {
  const _TurnDiffLine({required this.line, required this.language});

  final ShellChatDiffLine line;
  final String language;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final background = switch (line.kind) {
      ShellChatDiffKind.context => null,
      ShellChatDiffKind.added => dwo.chatDiffAddSurface,
      ShellChatDiffKind.removed => dwo.chatDiffDelSurface,
    };
    final number = line.newLine ?? line.oldLine;
    final code = DwoText.shellChatCode;

    return Container(
      color: background,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 38,
            child: Text(
              number?.toString() ?? '',
              textAlign: TextAlign.right,
              style: code.copyWith(color: dwo.textSecondary),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: ChatCodeText(
              line.text,
              language: language,
              style: code.copyWith(color: dwo.textPrimary),
            ),
          ),
        ],
      ),
    );
  }
}

/// Edited-file disclosure: a filename and line counts; its expanded filename
/// opens the file, with the full path available as a tooltip.
class _EditItem extends ConsumerWidget {
  const _EditItem({
    required this.verb,
    required this.running,
    required this.failed,
    required this.path,
    required this.diff,
    this.addedLines,
    this.removedLines,
    required this.expanded,
    required this.onToggle,
  });

  final String verb;
  final bool running;
  final bool failed;
  final String path;
  final List<ShellChatDiffLine> diff;
  final int? addedLines;
  final int? removedLines;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final target = path.split(' → ').last;
    final filename = target.split(RegExp(r'[/\\]+')).last;
    final added =
        addedLines ??
        diff.where((line) => line.kind == ShellChatDiffKind.added).length;
    final removed =
        removedLines ??
        diff.where((line) => line.kind == ShellChatDiffKind.removed).length;
    final label = failed
        ? context.tr('$verb失败')
        : running
        ? context.tr('正在$verb')
        : expanded
        ? context.tr('已$verb的文件')
        : context.tr('已$verb');
    final style = DwoText.shellChatTool.copyWith(color: dwo.chatToolText);

    Widget counts() => Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: [
        Text('+$added', style: style.copyWith(color: dwo.chatDiffAddText)),
        Text('-$removed', style: style.copyWith(color: dwo.chatDiffDelText)),
      ],
    );

    final remote = ref.watch(_localChatHost) == false;
    final available =
        !remote || (!running && verb != '删除' && target.isNotEmpty);
    void openFile() => unawaited(_openChatToolFile(context, ref, target));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: !failed,
          expanded: failed ? null : expanded,
          label: failed ? label : '$label $filename',
          child: MouseRegion(
            cursor: failed ? MouseCursor.defer : SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: failed ? null : onToggle,
              child: Row(
                spacing: DwoMetrics.shellChatRowGap,
                children: [
                  Icon(
                    FLucideIcons.pencil,
                    size: DwoMetrics.shellChatIcon,
                    color: dwo.chatToolText,
                  ),
                  Text(label, style: style),
                  if (!expanded && !failed) ...[
                    Flexible(
                      child: ChatTooltip(
                        message: path,
                        monospace: true,
                        child: Text(
                          filename,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: style.copyWith(
                            decoration: TextDecoration.underline,
                          ),
                        ),
                      ),
                    ),
                    counts(),
                  ],
                  if (!failed)
                    _Chevron(expanded: expanded, color: dwo.chatToolText),
                ],
              ),
            ),
          ),
        ),
        if (!failed)
          _Collapse(
            expanded: expanded,
            gap: DwoMetrics.shellChatItemGap,
            child: Container(
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: dwo.chatCodeSurface,
                border: Border.all(
                  color: dwo.chatFrameBorder,
                  width: DwoMetrics.hairlineOf(context),
                ),
                borderRadius: BorderRadius.circular(
                  DwoMetrics.shellChatCodeRadius,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    child: Row(
                      spacing: DwoMetrics.shellChatRowGap,
                      children: [
                        Expanded(
                          child: Row(
                            spacing: DwoMetrics.shellChatRowGap,
                            children: [
                              Flexible(
                                child: ChatTooltip(
                                  message: path,
                                  monospace: true,
                                  child: !available
                                      ? Text(
                                          filename,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: style,
                                        )
                                      : DwoAction(
                                          label:
                                              '${context.tr(remote ? '下载文件' : '打开文件')} $filename',
                                          onPressed: openFile,
                                          child: Text(
                                            filename,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: style.copyWith(
                                              decoration:
                                                  TextDecoration.underline,
                                            ),
                                          ),
                                        ),
                                ),
                              ),
                              counts(),
                            ],
                          ),
                        ),
                        if (remote && available)
                          _downloadButton(context, openFile),
                        if (diff.isNotEmpty)
                          ChatCopyButton(
                            text: diff
                                .map((line) => '${line.sign}${line.text}')
                                .join('\n'),
                            label: context.tr('复制修改内容'),
                          ),
                      ],
                    ),
                  ),
                  if (diff.isNotEmpty) ...[
                    SizedBox(
                      height: 1,
                      child: ColoredBox(color: dwo.borderSoft),
                    ),
                    _Diff(
                      lines: diff,
                      language: chatCodeLanguageForPath(target),
                    ),
                  ],
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// diff 框：`#1a222d` 底、圆角 10，不描边，里面一行一行铺 ——
/// 删行 `#3b2529` 底、增行 `#1e3529` 底（行首不挂 `-`/`+`，增删只看底色），
/// 上下文行不填底。
class _Diff extends StatelessWidget {
  const _Diff({required this.lines, required this.language});
  final String language;

  final List<ShellChatDiffLine> lines;

  @override
  Widget build(BuildContext context) {
    return SelectionArea(
      contextMenuBuilder: dwoSelectableContextMenu,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _CodeScroll(
            // diff 的每一行都要铺底色：不能像终端那样只在外面留一条 12 的
            // 滑块空档，否则亮色主题下会漏出一条白缝。底色铺到框边，行内
            // 自己让出滑块的位置（见 [_DiffRow]）。
            padding: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final line in lines)
                  if (line.kind != ShellChatDiffKind.context)
                    _DiffRow(line: line, language: language),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DiffRow extends StatelessWidget {
  const _DiffRow({required this.line, required this.language});
  final String language;

  final ShellChatDiffLine line;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final background = switch (line.kind) {
      ShellChatDiffKind.context => null,
      ShellChatDiffKind.added => dwo.chatDiffAddSurface,
      ShellChatDiffKind.removed => dwo.chatDiffDelSurface,
    };

    return Container(
      padding: DwoMetrics.shellChatDiffRowPadding,
      color: background,
      child: Padding(
        // 外面不再留空档：这一条把滑块的位置让出来，底色才能一直铺到框边。
        padding: const EdgeInsets.only(
          right: DwoMetrics.shellChatScrollbar + DwoMetrics.shellChatRowGap,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: DwoMetrics.shellChatRowGap,
          children: [
            if (line.oldLine != null || line.newLine != null)
              SizedBox(
                width: 42,
                child: Text(
                  '${line.oldLine ?? line.newLine}',
                  textAlign: TextAlign.right,
                  style: DwoText.shellChatCode.copyWith(
                    color: dwo.textSecondary,
                  ),
                ),
              ),
            Expanded(
              child: ChatCodeText(
                line.text,
                language: language,
                overflow: TextOverflow.clip,
                style: DwoText.shellChatCode.copyWith(color: dwo.textPrimary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
