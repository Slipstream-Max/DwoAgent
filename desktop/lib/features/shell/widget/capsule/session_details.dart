part of '../chat_session_capsule.dart';

/// Tab-specific so a background tab or a split member never acts on the
/// previous pane's session. The portal follows the tab as the strip scrolls.
class SessionTabDetailsButton extends ConsumerStatefulWidget {
  const SessionTabDetailsButton({
    super.key,
    required this.tabId,
    required this.active,
    required this.child,
    required this.tabBuilder,
  });

  final String tabId;
  final bool active;
  final Widget child;
  final Widget Function(Widget button, VoidCallback toggle, bool open)
  tabBuilder;

  @override
  ConsumerState<SessionTabDetailsButton> createState() =>
      _SessionTabDetailsButtonState();
}

class _SessionTabDetailsButtonState
    extends ConsumerState<SessionTabDetailsButton>
    with SingleTickerProviderStateMixin {
  final _portal = OverlayPortalController();
  final _tapGroup = Object();
  late final _animation = AnimationController(
    vsync: this,
    duration: DwoMetrics.shellPopupInDuration,
  );
  bool _hovered = false;

  @override
  void didUpdateWidget(SessionTabDetailsButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active || oldWidget.tabId != widget.tabId) _hovered = false;
    if (_portal.isShowing &&
        (oldWidget.tabId != widget.tabId ||
            (oldWidget.active && !widget.active))) {
      // A tab switch can also come from a shortcut or a split pane.
      // OverlayPortal cannot change its visibility during the build phase.
      WidgetsBinding.instance.addPostFrameCallback((_) => _close());
    }
  }

  @override
  void dispose() {
    _animation.dispose();
    super.dispose();
  }

  void _close() {
    if (!mounted || !_portal.isShowing) return;
    setState(_portal.hide);
  }

  void _toggle() {
    if (_portal.isShowing) return _close();
    if (!widget.active) {
      ref.read(shellControllerProvider.notifier).selectTab(widget.tabId);
    }
    setState(_portal.show);
    _animation.forward(from: 0);
  }

  Future<void> _forkLatest(String sessionId) async {
    final latestTurnId = ref
        .read(chatForTabProvider(widget.tabId))
        ?.lastOrNull
        ?.id;
    _close();
    if (latestTurnId == null) {
      ref
          .read(toastProvider.notifier)
          .show(context.tr('当前还没有可分支的对话轮次'), isError: true);
      return;
    }
    try {
      final forked = await ref
          .read(chatRuntimeProvider.notifier)
          .forkAt(sessionId, latestTurnId);
      if (!mounted || forked == null) return;
      await ref
          .read(shellControllerProvider.notifier)
          .openSessionByIdAfterRefresh(forked);
    } catch (error) {
      if (mounted) {
        ref.read(toastProvider.notifier).show(error.toString(), isError: true);
      }
    }
  }

  Widget _popup(BuildContext context, OverlayChildLayoutInfo info) {
    final anchor = MatrixUtils.transformRect(
      info.childPaintTransform,
      Offset.zero & info.childSize,
    );
    const margin = 8.0;
    final width = math.min(
      DwoMetrics.shellChatCapsulePopoverWidth,
      math.max(0.0, info.overlaySize.width - 2 * margin),
    );
    final left = anchor.left.clamp(
      margin,
      math.max(margin, info.overlaySize.width - width - margin),
    );
    final top = anchor.bottom + 10;
    return Positioned(
      left: left.toDouble(),
      top: top,
      width: width,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: math.max(0.0, info.overlaySize.height - top - margin),
        ),
        child: TapRegion(
          groupId: _tapGroup,
          onTapOutside: (_) => _close(),
          child: DwoPopupTransition(
            animation: _animation,
            slideOffset: const Offset(0, -4),
            child: Material(
              type: MaterialType.transparency,
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.escape): _close,
                },
                child: Focus(
                  autofocus: true,
                  child: _SessionDetailsMenu(
                    tabId: widget.tabId,
                    close: _close,
                    forkLatest: _forkLatest,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _shortcut(Widget icon) {
    final label = context.tr('会话详情');
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Tooltip(
        message: label,
        waitDuration: const Duration(milliseconds: 450),
        child: DwoAction(
          label: label,
          onPressed: _toggle,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: _hovered ? context.dwo.hover : null,
              borderRadius: BorderRadius.circular(6),
            ),
            child: icon,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final open = _portal.isShowing;
    final icon = SizedBox.square(
      key: ValueKey('session-details-button:${widget.tabId}'),
      dimension: 24,
      child: Center(child: widget.child),
    );
    final button = OverlayPortal.overlayChildLayoutBuilder(
      controller: _portal,
      overlayLocation: OverlayChildLocation.rootOverlay,
      overlayChildBuilder: _popup,
      // 当前会话由整枚标签开关详情。只有其他会话需要独立的气泡快捷入口。
      child: widget.active || open ? icon : _shortcut(icon),
    );
    // 标题和气泡共享同一个点击区域，浮层仍然锚定在气泡上。
    return TapRegion(
      groupId: _tapGroup,
      child: widget.tabBuilder(button, _toggle, open),
    );
  }
}

class _SessionDetailsMenu extends ConsumerStatefulWidget {
  const _SessionDetailsMenu({
    required this.tabId,
    required this.close,
    required this.forkLatest,
  });

  final String tabId;
  final VoidCallback close;
  final Future<void> Function(String sessionId) forkLatest;

  @override
  ConsumerState<_SessionDetailsMenu> createState() =>
      _SessionDetailsMenuState();
}

class _SessionDetailsMenuState extends ConsumerState<_SessionDetailsMenu> {
  bool _renaming = false;
  final _titleController = TextEditingController();

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final shell = ref.watch(shellControllerProvider);
    final controller = ref.read(shellControllerProvider.notifier);
    final tab = shell.tabs.where((t) => t.id == widget.tabId).firstOrNull;
    final sessionId = tab?.sessionId;
    if (tab == null || sessionId == null) return const SizedBox.shrink();

    final title = shell.sessionById(sessionId)?.title ?? tab.title;
    final canFind = ref.watch(
      chatForTabProvider(tab.id).select((turns) => turns != null),
    );
    final findRequests = chatFindRequestsProvider(tab.id);
    ref.listen(findRequests, (_, _) => widget.close());
    final pinned = shell.pinnedSessionIds.contains(sessionId);
    final acpSession = ref.watch(acpSessionProvider(sessionId));
    final cwd =
        (acpSession?.info['cwd'] as String?) ??
        controller.cwdForSession(sessionId);
    final cwdName = cwd == null || cwd.isEmpty
        ? null
        : cwd.replaceAll(RegExp(r'[/\\]+$'), '').split(RegExp(r'[/\\]+')).last;
    final infoParentId =
        (acpSession?.info['parent_session_id'] ??
                acpSession?.info['forked_from_session_id'])
            as String?;
    final parentSession =
        shell.parentSessionOf(sessionId) ??
        (infoParentId != null && infoParentId.isNotEmpty
            ? (shell.sessionById(infoParentId) ??
                  ShellSession(id: infoParentId, title: infoParentId))
            : null);

    final shortId = sessionId.length > 18
        ? '${sessionId.substring(0, 15)}…'
        : sessionId;

    Future<void> openWorkspace() async {
      if (cwd == null || cwd.isEmpty) return;
      widget.close();
      final connection = ref.read(daemonConnectionProvider);
      final toast = ref.read(toastProvider.notifier);
      if (connection == null || !connection.profile.isLocal) {
        toast.show(context.tr('远程连接无法打开本机文件浏览器'));
        return;
      }
      try {
        await ref.read(workspaceOpenerProvider).open(cwd);
      } catch (error) {
        toast.show(error.toString(), isError: true);
      }
    }

    void submitRename() {
      final next = _titleController.text.trim();
      if (next.isNotEmpty && next != title) {
        controller.renameSession(sessionId, next);
      }
      setState(() => _renaming = false);
    }

    return DwoPopupPanel(
      key: const ValueKey('session-details-popover'),
      width: DwoMetrics.shellChatCapsulePopoverWidth,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 5,
                children: [
                  if (!_renaming)
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.rowTitle.copyWith(
                        color: dwo.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    )
                  else
                    Row(
                      spacing: 6,
                      children: [
                        Expanded(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: dwo.surface,
                              borderRadius: BorderRadius.circular(
                                DwoMetrics.shellPopupItemRadius,
                              ),
                              border: Border.all(color: dwo.accent),
                            ),
                            child: TextField(
                              contextMenuBuilder: dwoEditableContextMenu,
                              controller: _titleController,
                              autofocus: true,
                              onSubmitted: (_) => submitRename(),
                              cursorColor: dwo.accent,
                              style: DwoText.shellRow.copyWith(
                                color: dwo.textPrimary,
                              ),
                              decoration: const InputDecoration(
                                isDense: true,
                                border: InputBorder.none,
                                contentPadding: EdgeInsets.zero,
                              ),
                            ),
                          ),
                        ),
                        _PopoverMiniAction(
                          icon: FLucideIcons.check,
                          tooltip: context.tr('保存'),
                          onTap: submitRename,
                        ),
                      ],
                    ),
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        unawaited(
                          Clipboard.setData(ClipboardData(text: sessionId)),
                        );
                        ref
                            .read(toastProvider.notifier)
                            .show(context.tr('已复制到剪贴板'));
                      },
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 5,
                        children: [
                          Flexible(
                            child: Text(
                              'ID: $shortId',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: DwoText.shellChatFoot.copyWith(
                                color: dwo.textSecondary,
                              ),
                            ),
                          ),
                          Icon(
                            FLucideIcons.copy,
                            size: 11.5,
                            color: dwo.textSecondary,
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (parentSession != null)
                    MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          widget.close();
                          unawaited(
                            controller.openSessionByIdAfterRefresh(
                              parentSession.id,
                            ),
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Row(
                            spacing: 4,
                            children: [
                              Flexible(
                                child: Text(
                                  '${context.tr('父会话')}：${parentSession.title}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: DwoText.shellChatFoot.copyWith(
                                    color: dwo.accent,
                                  ),
                                ),
                              ),
                              Icon(
                                FLucideIcons.arrowUpRight,
                                size: 12,
                                color: dwo.accent,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            DwoPopupGroup(
              children: [
                _capsulePopupItem(
                  leading: FLucideIcons.search,
                  title: context.tr('会话内查找'),
                  trailingWidget: Text(
                    defaultTargetPlatform == TargetPlatform.macOS
                        ? '⌘F'
                        : 'Ctrl+F',
                    style: DwoText.shellMenuMeta.copyWith(
                      color: canFind ? dwo.textSecondary : dwo.textDisabled,
                    ),
                  ),
                  onPressed: canFind
                      ? () => ref.read(findRequests.notifier).open()
                      : null,
                ),
                _capsulePopupItem(
                  leading: FLucideIcons.folder,
                  title: context.tr('工作区'),
                  trailingWidget: cwdName == null
                      ? null
                      : ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 110),
                          child: Text(
                            cwdName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DwoText.shellMenuMeta.copyWith(
                              color: dwo.textSecondary,
                            ),
                          ),
                        ),
                  onPressed: cwd == null
                      ? null
                      : () => unawaited(openWorkspace()),
                ),
                _capsulePopupItem(
                  leading: FLucideIcons.pencil,
                  title: context.tr('改名字'),
                  trailingWidget: _PopoverMiniAction(
                    icon: FLucideIcons.sparkles,
                    tooltip: context.tr('重新生成标题'),
                    onTap: () {
                      controller.regenerateSessionTitle(sessionId);
                      widget.close();
                    },
                  ),
                  onPressed: () {
                    _titleController.text = title;
                    _titleController.selection = TextSelection(
                      baseOffset: 0,
                      extentOffset: title.length,
                    );
                    setState(() => _renaming = true);
                  },
                ),
                _capsulePopupItem(
                  leading: FLucideIcons.pin,
                  title: DwoL10n.of(context).pinAction(pinned),
                  onPressed: () {
                    controller.togglePinnedSession(sessionId);
                    widget.close();
                  },
                ),
                _capsulePopupItem(
                  leading: FLucideIcons.gitFork,
                  title: context.tr('分支'),
                  onPressed: () => unawaited(widget.forkLatest(sessionId)),
                ),
                _capsulePopupItem(
                  leading: FLucideIcons.pictureInPicture2,
                  title: context.tr('小窗'),
                  onPressed: () {
                    // 窗口即将缩小，旧菜单不能留在 Overlay 里播放退出动画。
                    widget.close();
                    if (shell.activeTabId != tab.id) {
                      controller.selectTab(tab.id);
                    }
                    unawaited(
                      ref
                          .read(miniWindowProvider.notifier)
                          .show(MiniMode.compact),
                    );
                  },
                ),
                const DwoPopupSeparator(inset: 0),
                _capsulePopupItem(
                  leading: FLucideIcons.archive,
                  title: context.tr('归档'),
                  foreground: dwo.dangerAction,
                  leadingColor: dwo.dangerAction,
                  onPressed: () {
                    controller.archiveSession(sessionId);
                    widget.close();
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
