part of '../shell_titlebar.dart';

/// A workspace tab keeps its group selection when another pane has focus.
class ShellTabView extends ConsumerStatefulWidget {
  const ShellTabView({
    super.key,
    required this.tab,
    required this.active,
    required this.width,
    this.workspace = false,
    this.focused = true,
    this.leftFoot = DwoMetrics.shellTabFoot,
    this.first = false,
    this.onHoverChanged,
  });

  final ShellTab tab;
  final bool active;
  final double width;
  final bool workspace;
  final bool focused;

  /// 左脚（左反角）的半径：贴着侧栏时是 0，拉开以后长到 [DwoMetrics.shellTabFoot]。
  final double leftFoot;

  /// 是不是标签条里的第一条（含拖动中挪到左槽位的那条）。
  final bool first;

  /// 悬停状态变化（只有 [first] 那条会回调）。
  final ValueChanged<bool>? onHoverChanged;

  @override
  ConsumerState<ShellTabView> createState() => _ShellTabViewState();
}

class _ShellTabViewState extends ConsumerState<ShellTabView> {
  bool _hovered = false;
  bool _iconHovered = false;
  Timer? _previewTimer;
  OverlayEntry? _previewEntry;
  final _iconKey = GlobalKey();

  @override
  void didUpdateWidget(covariant ShellTabView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 贴边第一条的身份会变（侧栏收起 / 展开）：把悬停补色的状态跟上。
    if (oldWidget.first != widget.first && _hovered) {
      widget.onHoverChanged?.call(widget.first);
    }
  }

  @override
  void dispose() {
    _previewTimer?.cancel();
    _previewEntry?.remove();
    _previewEntry = null;
    if (_hovered && widget.first) widget.onHoverChanged?.call(false);
    super.dispose();
  }

  void _hidePreview() {
    _previewTimer?.cancel();
    _previewTimer = null;
    _previewEntry?.remove();
    _previewEntry = null;
  }

  void _schedulePreview() {
    _previewTimer?.cancel();
    _previewTimer = Timer(const Duration(milliseconds: 180), _showPreview);
  }

  void _showPreview({bool force = false}) {
    if (!mounted || (!_iconHovered && !force) || _previewEntry != null) {
      return;
    }
    final box = _iconKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final overlay = Overlay.of(context, rootOverlay: true);
    final state = ref.read(shellControllerProvider);
    final group = state.splitGroupFor(widget.tab.id);
    final started = group != null;
    final previewGroup = started
        ? group
        : ShellSplitGroup.single(widget.tab.id);
    final titles = {for (final tab in state.tabs) tab.id: tab.title};
    final rect = box.localToGlobal(Offset.zero) & box.size;
    final media = MediaQuery.sizeOf(context);
    const width = DwoMetrics.shellSplitPreviewWidth;
    final maxLeft = math.max(8.0, media.width - width - 8);
    final left = (rect.center.dx - width / 2).clamp(8.0, maxLeft);
    final top = rect.bottom + 8;

    _previewEntry = OverlayEntry(
      builder: (context) => Positioned(
        left: left,
        top: top,
        child: IgnorePointer(
          child: SplitLayoutPreview(
            group: previewGroup,
            titles: titles,
            activeTabId: started ? state.activeTabId : widget.tab.id,
          ),
        ),
      ),
    );
    overlay.insert(_previewEntry!);
  }

  void _toggleSplit() {
    _hidePreview();
    ref.read(shellControllerProvider.notifier).toggleSplit(widget.tab.id);
  }

  Future<void> _confirmUngroup() async {
    _hidePreview();
    final group = ref
        .read(shellControllerProvider)
        .splitGroupFor(widget.tab.id);
    if (group == null) return;
    final count = group.paneCount;

    final confirmed = await showDwoDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final dwo = dialogContext.dwo;
        final l10n = DwoL10n.of(dialogContext);
        return DwoDialogShell(
          title: l10n.t('取消分屏分组'),
          onClose: () => Navigator.of(dialogContext).pop(false),
          actions: [
            const Spacer(),
            DwoButton(
              label: l10n.t('取消'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
            ),
            DwoButton(
              label: l10n.t('取消分组'),
              variant: DwoButtonVariant.danger,
              onPressed: () => Navigator.of(dialogContext).pop(true),
            ),
          ],
          children: [
            Text(
              l10n.splitConfirm(count),
              style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
            ),
          ],
        );
      },
    );

    if (confirmed != true || !mounted) return;
    final current = ref
        .read(shellControllerProvider)
        .splitGroupFor(widget.tab.id);
    if (current != null) {
      ref
          .read(shellControllerProvider.notifier)
          .ungroupSplit(current.anchorTabId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final controller = ref.read(shellControllerProvider.notifier);
    final split = ref.watch(
      shellControllerProvider.select(
        (state) => state.splitGroupFor(widget.tab.id),
      ),
    );
    final grouped = split != null;
    final splitEditing = split != null && !split.locked;
    final closable = widget.active || _hovered || grouped;
    final focused = widget.active && widget.focused;
    final fill = widget.active
        ? dwo.accent.withValues(
            alpha: focused
                ? (context.isDark ? .20 : .115)
                : (context.isDark ? .10 : .055),
          )
        : _hovered
        ? dwo.rowFill
        : const Color(0x00000000);
    final inset = widget.workspace
        ? DwoMetrics.workspaceTabInset
        : EdgeInsets.zero;

    // 拖起来那条的左反角跟着拖动距离长；列表里原位的那条拿不到这个
    // 作用域，还是按静态槽位算。
    final dragPeel = _TabDragPeelScope.maybeOf(context);
    final leftFoot = dragPeel == null
        ? widget.leftFoot
        : DwoMetrics.shellTabFoot * dragPeel;

    Widget withSessionStatus(Widget icon) {
      final sessionId = widget.tab.sessionId;
      if (sessionId == null || widget.tab.kind == ShellTabKind.board) {
        return icon;
      }
      final shellSession = ref.watch(
        shellControllerProvider.select((state) => state.sessionById(sessionId)),
      );
      if (shellSession == null) return icon;
      final status = watchSessionActivity(ref, shellSession);
      final waiting = status == SessionActivity.approval;
      final running = status == SessionActivity.running;
      final completed =
          status == SessionActivity.completed ||
          status == SessionActivity.failed;
      if (!running && !waiting && !completed) return icon;
      return Stack(
        clipBehavior: Clip.none,
        children: [
          icon,
          if (running)
            Positioned(
              right: -3,
              bottom: -3,
              child: DwoStepSpinner(size: 10, color: dwo.accent),
            ),
          if (waiting || completed)
            Positioned(
              right: -2,
              top: -2,
              child: Container(
                width: DwoMetrics.shellChatCapsuleDot,
                height: DwoMetrics.shellChatCapsuleDot,
                decoration: BoxDecoration(
                  color: waiting
                      ? (context.isDark
                            ? const Color(0xFFFFD454)
                            : const Color(0xFFE5AF00))
                      : dwo.accent,
                  shape: BoxShape.circle,
                ),
              ),
            ),
        ],
      );
    }

    final hasDetails =
        widget.tab.kind == ShellTabKind.session && widget.tab.sessionId != null;

    Widget buildIcon() {
      if (widget.tab.target case final target?) {
        return WorkspaceIcon(target.page, color: dwo.accent);
      }
      if (widget.tab.kind == ShellTabKind.board) {
        return Icon(
          FLucideIcons.squareKanban,
          size: DwoMetrics.shellTabIcon,
          color: widget.active ? dwo.accent : dwo.textSecondary,
        );
      }

      if (!grouped) {
        return withSessionStatus(
          Icon(
            FLucideIcons.messageSquare,
            size: DwoMetrics.shellTabIcon,
            color: widget.active ? dwo.accent : dwo.textSecondary,
          ),
        );
      }

      return MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) {
          setState(() => _iconHovered = true);
          _schedulePreview();
        },
        onExit: (_) {
          setState(() => _iconHovered = false);
          _hidePreview();
        },
        child: DwoAction(
          label: context.tr('分屏按钮'),
          onPressed: _toggleSplit,
          onSecondaryTapDown: (_) => _confirmUngroup(),
          child: SizedBox(
            key: _iconKey,
            width: DwoMetrics.shellTabIcon,
            height: DwoMetrics.shellTabHeight,
            child: Center(
              child: Icon(
                FLucideIcons.splitSquareHorizontal,
                size: DwoMetrics.shellTabIcon,
                color: dwo.textSecondary,
              ),
            ),
          ),
        ),
      );
    }

    final icon = buildIcon();
    final tabBody = _tabAction(
      context,
      tab: widget.tab,
      selected: widget.active,
      focused: widget.focused,
      bubble: grouped ? null : icon,
      onSelect: () {
        final sessionId = widget.tab.sessionId;
        if (sessionId != null) {
          final session = ref
              .read(shellControllerProvider)
              .sessionById(sessionId);
          if (session != null) markSessionSeen(session);
        }
        controller.selectTab(widget.tab.id);
      },
      body: (details) => Container(
        width: widget.width - inset.horizontal,
        height: widget.workspace
            ? DwoMetrics.workspaceTabHeight
            : DwoMetrics.shellTabHeight,
        margin: inset,
        // The bubble's 24px hit target borrows 4px on either side without
        // moving the 16px icon or the title.
        padding: hasDetails && !grouped
            ? DwoMetrics.shellTabPadding.copyWith(left: 2)
            : DwoMetrics.shellTabPadding,
        decoration: ShapeDecoration(
          shape: widget.workspace
              ? const RoundedRectangleBorder(
                  borderRadius: BorderRadius.all(
                    Radius.circular(DwoMetrics.shellTabRadius),
                  ),
                )
              : _ChromeTabBorder(
                  topRadius: DwoMetrics.shellTabRadius,
                  foot: DwoMetrics.shellTabFoot,
                  leftFoot: leftFoot,
                ),
          color: fill,
        ),
        child: Row(
          children: [
            if (grouped || details == null) icon,
            ?details,
            SizedBox(width: hasDetails ? 2 : DwoMetrics.shellTabGap),
            Expanded(
              child: Text(
                widget.tab.title,
                style: DwoText.shellTab.copyWith(
                  color: focused || _hovered
                      ? dwo.textPrimary
                      : dwo.chatToolText,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (closable) const SizedBox(width: DwoMetrics.shellTabGap),
            if (closable)
              TabCloseButton(
                onPressed: () => controller.closeTab(widget.tab.id),
              ),
          ],
        ),
      ),
    );

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        setState(() => _hovered = true);
        if (widget.first) widget.onHoverChanged?.call(true);
      },
      onExit: (_) {
        setState(() => _hovered = false);
        if (widget.first) widget.onHoverChanged?.call(false);
      },
      child: CustomPaint(
        foregroundPainter: splitEditing && widget.active
            ? _TabSplitOutlinePainter(
                color: dwo.splitAccent,
                width: 1.6,
                leftFoot: leftFoot,
              )
            : null,
        child: tabBody,
      ),
    );
  }
}

/// 每个窗格都有选中项。另一窗格的标题先聚焦，当前会话的标题再点才开详情。
Widget _tabAction(
  BuildContext context, {
  required ShellTab tab,
  required bool selected,
  bool focused = true,
  required VoidCallback onSelect,
  required Widget Function(Widget? details) body,
  Widget? bubble,
}) {
  if (tab.kind != ShellTabKind.session || tab.sessionId == null) {
    return DwoAction(
      selected: selected,
      onPressed: onSelect,
      child: body(null),
    );
  }
  final active = selected && focused;
  return SessionTabDetailsButton(
    tabId: tab.id,
    active: active,
    tabBuilder: (button, toggle, open) => DwoAction(
      selected: selected,
      expanded: active ? open : null,
      onPressed: active ? toggle : onSelect,
      child: body(button),
    ),
    child:
        bubble ??
        Icon(
          FLucideIcons.messageSquare,
          size: DwoMetrics.shellTabIcon,
          color: active && context.isDark
              ? context.dwo.accent
              : context.dwo.textSecondary,
        ),
  );
}

/// 一个多窗格分屏组在标签条里的整体形态：
/// `[分屏图标] title1 × | title2 × | …`，整块作为一个 item 拖动。
class ShellSplitTabView extends ConsumerStatefulWidget {
  const ShellSplitTabView({
    super.key,
    required this.group,
    required this.members,
    required this.tabWidth,
    required this.active,
    required this.editing,
    required this.reorderIndex,
    this.leftFoot = DwoMetrics.shellTabFoot,
  });

  final ShellSplitGroup group;
  final List<ShellTab> members;
  final double tabWidth;
  final bool active;
  final bool editing;
  final int reorderIndex;

  /// 左脚（左反角）的半径：贴着侧栏时是 0，拉开以后长到 [DwoMetrics.shellTabFoot]。
  final double leftFoot;

  @override
  ConsumerState<ShellSplitTabView> createState() => _ShellSplitTabViewState();
}

class _ShellSplitTabViewState extends ConsumerState<ShellSplitTabView> {
  bool _hovered = false;
  bool _iconHovered = false;
  Timer? _previewTimer;
  OverlayEntry? _previewEntry;
  final _iconKey = GlobalKey();

  @override
  void dispose() {
    _previewTimer?.cancel();
    _previewEntry?.remove();
    super.dispose();
  }

  void _schedulePreview() {
    _previewTimer?.cancel();
    _previewTimer = Timer(const Duration(milliseconds: 180), _showPreview);
  }

  void _showPreview({bool force = false}) {
    if (!mounted || (!_iconHovered && !force) || _previewEntry != null) {
      return;
    }
    final box = _iconKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final overlay = Overlay.of(context, rootOverlay: true);
    final state = ref.read(shellControllerProvider);
    final group = state.splitGroupFor(widget.group.anchorTabId);
    if (group == null) return;
    final titles = {for (final tab in state.tabs) tab.id: tab.title};
    final rect = box.localToGlobal(Offset.zero) & box.size;
    final media = MediaQuery.sizeOf(context);
    const width = DwoMetrics.shellSplitPreviewWidth;
    final maxLeft = math.max(8.0, media.width - width - 8);
    final left = (rect.center.dx - width / 2).clamp(8.0, maxLeft);
    final top = rect.bottom + 8;
    _previewEntry = OverlayEntry(
      builder: (context) => Positioned(
        left: left,
        top: top,
        child: IgnorePointer(
          child: SplitLayoutPreview(
            group: group,
            titles: titles,
            activeTabId: state.activeTabId,
          ),
        ),
      ),
    );
    overlay.insert(_previewEntry!);
  }

  void _hidePreview() {
    _previewTimer?.cancel();
    _previewTimer = null;
    _previewEntry?.remove();
    _previewEntry = null;
  }

  void _toggleSplit() {
    _hidePreview();
    ref
        .read(shellControllerProvider.notifier)
        .toggleSplit(widget.members.first.id);
  }

  Widget _buildSplitHandle() {
    final dwo = context.dwo;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        setState(() => _iconHovered = true);
        _schedulePreview();
      },
      onExit: (_) {
        setState(() => _iconHovered = false);
        _hidePreview();
      },
      child: DwoAction(
        label: context.tr('分屏按钮 / 拖动分屏组'),
        onPressed: _toggleSplit,
        onSecondaryTapDown: (_) => _confirmUngroup(),
        child: SizedBox(
          key: _iconKey,
          width: DwoMetrics.shellTabIcon,
          height: DwoMetrics.shellTabHeight,
          child: Center(
            child: Icon(
              FLucideIcons.splitSquareHorizontal,
              size: DwoMetrics.shellTabIcon,
              color: dwo.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _confirmUngroup() async {
    _hidePreview();
    final count = widget.members.length;
    final confirmed = await showDwoDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final dwo = dialogContext.dwo;
        final l10n = DwoL10n.of(dialogContext);
        return DwoDialogShell(
          title: l10n.t('取消分屏分组'),
          onClose: () => Navigator.of(dialogContext).pop(false),
          actions: [
            const Spacer(),
            DwoButton(
              label: l10n.t('取消'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
            ),
            DwoButton(
              label: l10n.t('取消分组'),
              variant: DwoButtonVariant.danger,
              onPressed: () => Navigator.of(dialogContext).pop(true),
            ),
          ],
          children: [
            Text(
              l10n.splitConfirm(count),
              style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
            ),
          ],
        );
      },
    );
    if (!mounted || confirmed != true) return;
    ref
        .read(shellControllerProvider.notifier)
        .ungroupSplit(widget.group.anchorTabId);
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final controller = ref.read(shellControllerProvider.notifier);
    final activeId = ref.watch(
      shellControllerProvider.select((state) => state.activeTabId),
    );
    final fill = widget.active
        ? dwo.accent.withValues(alpha: context.isDark ? .20 : .115)
        : _hovered
        ? dwo.rowFill
        : const Color(0x00000000);

    final dragPeel = _TabDragPeelScope.maybeOf(context);
    final leftFoot = dragPeel == null
        ? widget.leftFoot
        : DwoMetrics.shellTabFoot * dragPeel;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: CustomPaint(
        foregroundPainter: widget.active && widget.editing
            ? _TabSplitOutlinePainter(
                color: dwo.splitAccent,
                width: 1.6,
                leftFoot: leftFoot,
              )
            : null,
        child: Container(
          width: widget.tabWidth * widget.members.length,
          height: DwoMetrics.shellTabHeight,
          decoration: ShapeDecoration(
            shape: _ChromeTabBorder(
              topRadius: DwoMetrics.shellTabRadius,
              foot: DwoMetrics.shellTabFoot,
              leftFoot: leftFoot,
            ),
            color: fill,
          ),
          child: Row(
            children: [
              for (var i = 0; i < widget.members.length; i++)
                SizedBox(
                  width: widget.tabWidth,
                  height: DwoMetrics.shellTabHeight,
                  child: DragTarget<String>(
                    onWillAcceptWithDetails: (details) =>
                        details.data != widget.members[i].id &&
                        widget.members.any((item) => item.id == details.data),
                    onAcceptWithDetails: (details) => controller.swapSplitTabs(
                      widget.group.anchorTabId,
                      details.data,
                      widget.members[i].id,
                    ),
                    builder: (context, candidate, _) => DecoratedBox(
                      decoration: BoxDecoration(
                        color: candidate.isNotEmpty
                            ? dwo.splitAccent.withValues(alpha: 0.10)
                            : null,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: _tabAction(
                              context,
                              tab: widget.members[i],
                              selected:
                                  widget.active &&
                                  widget.members[i].id == activeId,
                              onSelect: () =>
                                  controller.selectTab(widget.members[i].id),
                              body: (details) => Padding(
                                padding: DwoMetrics.shellTabPadding,
                                child: Row(
                                  spacing: DwoMetrics.shellTabGap,
                                  children: [
                                    if (i == 0)
                                      widget.editing
                                          ? ReorderableDragStartListener(
                                              index: widget.reorderIndex,
                                              child: _buildSplitHandle(),
                                            )
                                          : _buildSplitHandle(),
                                    ?details,
                                    Expanded(
                                      child: Builder(
                                        builder: (context) {
                                          final member = widget.members[i];
                                          final selected =
                                              widget.active &&
                                              member.id == activeId;
                                          final memberSession = ref.watch(
                                            shellControllerProvider.select(
                                              (state) =>
                                                  member.sessionId == null
                                                  ? null
                                                  : state.sessionById(
                                                      member.sessionId!,
                                                    ),
                                            ),
                                          );
                                          final activity = memberSession == null
                                              ? SessionActivity.idle
                                              : watchSessionActivity(
                                                  ref,
                                                  memberSession,
                                                  overview: true,
                                                );
                                          final title = Text(
                                            member.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: DwoText.shellTab.copyWith(
                                              color: selected
                                                  ? dwo.textPrimary
                                                  : dwo.textSecondary,
                                              fontWeight: selected
                                                  ? FontWeight.w600
                                                  : FontWeight.w400,
                                            ),
                                          );
                                          final statusTitle = Row(
                                            children: [
                                              if (activity !=
                                                  SessionActivity.idle) ...[
                                                ActivityIndicator(
                                                  activity,
                                                  size: 10,
                                                ),
                                                const SizedBox(width: 4),
                                              ],
                                              Expanded(child: title),
                                            ],
                                          );
                                          if (!widget.editing) {
                                            return statusTitle;
                                          }
                                          return Draggable<String>(
                                            data: member.id,
                                            rootOverlay: true,
                                            dragAnchorStrategy:
                                                childDragAnchorStrategy,
                                            feedback: SplitTabDragFeedback(
                                              title: member.title,
                                              width: widget.tabWidth,
                                            ),
                                            onDragStarted: _hidePreview,
                                            onDragEnd: (_) {
                                              if (_iconHovered) {
                                                _schedulePreview();
                                              }
                                            },
                                            childWhenDragging: Opacity(
                                              opacity: 0.4,
                                              child: Text(
                                                member.title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: DwoText.shellTab
                                                    .copyWith(
                                                      color: dwo.textSecondary,
                                                    ),
                                              ),
                                            ),
                                            child: statusTitle,
                                          );
                                        },
                                      ),
                                    ),
                                    TabCloseButton(
                                      onPressed: () => controller.closeTab(
                                        widget.members[i].id,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          if (i < widget.members.length - 1)
                            Positioned(
                              top: 7,
                              bottom: 7,
                              right: 0,
                              child: Container(
                                key: ValueKey(
                                  'split-group-separator:${widget.members[i].id}',
                                ),
                                width: 1,
                                color: dwo.divider,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 分屏编辑时套在活动 Tab / 活动分屏组外圈的高亮。
class _TabSplitOutlinePainter extends CustomPainter {
  const _TabSplitOutlinePainter({
    required this.color,
    required this.width,
    required this.leftFoot,
  });

  final Color color;
  final double width;
  final double leftFoot;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final r = math.min(DwoMetrics.shellTabRadius, rect.height / 2);
    final f = math.min(DwoMetrics.shellTabFoot, rect.width / 2);
    final lf = math.min(leftFoot, rect.width / 2);
    // 只描 Tab 的顶边、两侧和两只脚，不描底部那条横线：
    // 那是 Tab 和内容区的接缝，描出来就是一条突兀的黑线。
    final path = Path()
      ..moveTo(rect.left + r, rect.top)
      ..lineTo(rect.right - r, rect.top)
      ..arcToPoint(Offset(rect.right, rect.top + r), radius: Radius.circular(r))
      ..lineTo(rect.right, rect.bottom - f)
      ..quadraticBezierTo(rect.right, rect.bottom, rect.right + f, rect.bottom);
    if (lf > 0) {
      path
        ..moveTo(rect.left - lf, rect.bottom)
        ..quadraticBezierTo(
          rect.left,
          rect.bottom,
          rect.left,
          rect.bottom - lf,
        );
    } else {
      path.moveTo(rect.left, rect.bottom);
    }
    path
      ..lineTo(rect.left, rect.top + r)
      ..arcToPoint(Offset(rect.left + r, rect.top), radius: Radius.circular(r));
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..color = color,
    );
  }

  @override
  bool shouldRepaint(_TabSplitOutlinePainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.width != width ||
      oldDelegate.leftFoot != leftFoot;
}

/// Chrome Tab 的轮廓：顶部两只小圆角，底部两只向外翻的反向圆角。
///
/// 底部的“脚”画在 [Rect] 外面（左/右各 [foot]），所以调用方必须给列表
/// 左右留出同样的空间，否则最后一条的脚会被视口裁掉。
/// 贴边那条的左脚为 0：左边直接是一条竖直的边，白面像从侧栏边上长出来。
class _ChromeTabBorder extends ShapeBorder {
  const _ChromeTabBorder({
    required this.topRadius,
    required this.foot,
    this.leftFoot,
  });

  final double topRadius;

  /// 右脚：恒为满值，接在右边那条 Tab / 留白上。
  final double foot;

  /// 左脚：贴边时 0，拉开以后从 0 长到 [foot]；`null` = 跟右脚一样。
  final double? leftFoot;

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect, textDirection: textDirection);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    final r = math.min(topRadius, rect.height / 2);
    final f = math.min(foot, rect.width / 2);
    final lf = math.min(leftFoot ?? foot, rect.width / 2);
    final path = Path()
      ..moveTo(rect.left + r, rect.top)
      ..lineTo(rect.right - r, rect.top)
      ..arcToPoint(Offset(rect.right, rect.top + r), radius: Radius.circular(r))
      ..lineTo(rect.right, rect.bottom - f)
      // 右脚的凹弧：往右下方翻出去，和内容区顶边接上。
      ..quadraticBezierTo(rect.right, rect.bottom, rect.right + f, rect.bottom);
    if (lf > 0) {
      // 左脚同理；贴边（lf = 0）时不画，直接竖直落到底边。
      path
        ..lineTo(rect.left - lf, rect.bottom)
        ..quadraticBezierTo(
          rect.left,
          rect.bottom,
          rect.left,
          rect.bottom - lf,
        );
    } else {
      path.lineTo(rect.left, rect.bottom);
    }
    path
      ..lineTo(rect.left, rect.top + r)
      ..arcToPoint(Offset(rect.left + r, rect.top), radius: Radius.circular(r))
      ..close();
    return path;
  }

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}

  @override
  ShapeBorder scale(double t) => _ChromeTabBorder(
    topRadius: topRadius * t,
    foot: foot * t,
    leftFoot: leftFoot == null ? null : leftFoot! * t,
  );
}

class TabCloseButton extends StatefulWidget {
  const TabCloseButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  State<TabCloseButton> createState() => _TabCloseButtonState();
}

class _TabCloseButtonState extends State<TabCloseButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: DwoAction(
        label: context.tr('关闭标签页'),
        onPressed: widget.onPressed,
        child: Container(
          width: DwoMetrics.shellTabClose,
          height: DwoMetrics.shellTabClose,
          decoration: BoxDecoration(
            color: _hovered ? dwo.glassTrack : null,
            borderRadius: BorderRadius.circular(
              DwoMetrics.shellSmallButtonRadius,
            ),
          ),
          child: Center(
            child: Icon(
              FLucideIcons.x,
              size: DwoMetrics.shellTabCloseIcon,
              color: dwo.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// 拖拽区：无边框窗口靠它挪窗口。
