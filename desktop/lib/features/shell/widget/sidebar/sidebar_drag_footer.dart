part of '../shell_sidebar.dart';

// ── 侧栏排序：拖动行 + 落点（插入线）────────────────────────────────────

/// 拖起那一行时指针在行内的位置。
///
/// `DragTargetDetails.offset` 给的是**拖拽影子左上角**（指针减去
/// `dragStartPoint`），不是指针；换顺序得按指针落在行的上半 / 下半格算，
/// 所以拖拽数据里带上按下时的行内坐标，用 `offset + anchor` 还原指针。
class _DragAnchor {
  Offset value = Offset.zero;
}

/// 侧栏拖拽数据的共同部分（项目 / 会话 / 未分类会话）。
abstract class _SidebarDrag {
  final _DragAnchor anchor = _DragAnchor();
}

/// 拖动中的项目行。
class _ProjectDrag extends _SidebarDrag {
  _ProjectDrag({required this.id, required this.name});

  final String id;
  final String name;
}

/// 拖动中的会话行。
///
/// [parentId] 是它挂在哪条父会话下面（根会话为 null）；换顺序只在自己这一组
/// 兄弟之间做 —— daemon 没有改 parent 的 RPC。
class _SessionDrag extends _SidebarDrag {
  _SessionDrag({
    required this.id,
    required this.title,
    required this.projectId,
    required this.sectionId,
    required this.parentId,
  });

  final String id;
  final String title;
  final String projectId;
  final String sectionId;
  final String? parentId;
}

/// 拖动中的「会话」组行（没有项目归属）。
class _WorkDrag extends _SidebarDrag {
  _WorkDrag({required this.id, required this.title, required this.parentId});

  final String id;
  final String title;
  final String? parentId;
}

/// 一行外面套的可拖拽壳：拖起来是一枚跟行等宽的胶囊影子，原行淡下去。
///
/// 用**长按再拖**，不是按下去一动就拖：触控板 / 触摸屏上直接上下滑是
/// 滚动列表，不能一碰就变成排序。标签条是横向的，没有这个冲突，仍用即时拖。
class _SidebarDragRow extends StatelessWidget {
  const _SidebarDragRow({
    required this.data,
    required this.title,
    required this.height,
    required this.child,
  });

  final _SidebarDrag data;
  final String title;
  final double height;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : DwoMetrics.shellSidebarWidth - DwoMetrics.shellListRowInset * 2;
        return Listener(
          onPointerDown: (event) => data.anchor.value = event.localPosition,
          child: LongPressDraggable<Object>(
            data: data,
            axis: Axis.vertical,
            rootOverlay: true,
            // 300ms：短到不会觉得拖不动，长到足够让触控板的滑动手势先赢。
            delay: const Duration(milliseconds: 300),
            feedback: _SidebarDragFeedback(
              width: width,
              height: height,
              title: title,
            ),
            childWhenDragging: Opacity(opacity: 0.35, child: child),
            child: child,
          ),
        );
      },
    );
  }
}

/// 拖拽时跟着指针走的那一枚：跟侧栏行同宽，描一圈 `$accent`。
class _SidebarDragFeedback extends StatelessWidget {
  const _SidebarDragFeedback({
    required this.width,
    required this.height,
    required this.title,
  });

  final double width;
  final double height;
  final String title;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Material(
      type: MaterialType.transparency,
      child: Container(
        width: width,
        height: height,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: dwo.surface,
          borderRadius: BorderRadius.circular(DwoMetrics.shellRowRadius),
          border: Border.all(
            color: dwo.accent.withValues(alpha: 0.65),
            width: 1.2,
          ),
          boxShadow: [
            BoxShadow(
              color: dwo.accent.withValues(alpha: 0.18),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
            BoxShadow(
              color: dwo.scrim.withValues(alpha: 0.12),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DwoText.shellRow.copyWith(color: dwo.textPrimary),
          ),
        ),
      ),
    );
  }
}

/// 侧栏里一块可放置的区域：只接收同一组里的拖动，按指针在行的上半 / 下半格
/// 画一条插入线。包的是**整块**（项目行 + 展开内容；或会话 + 它的子会话），
/// 所以指针落在展开后的内容里也算落在这块之前 / 之后。
class _SidebarDropTarget<T extends _SidebarDrag> extends StatefulWidget {
  const _SidebarDropTarget({
    required this.accepts,
    required this.onDrop,
    required this.rowHeight,
    required this.child,
  });

  final bool Function(T data) accepts;
  final void Function(T data, bool after) onDrop;

  /// 行本身的高度：指针落在下半截 = 插到这块后面；落在下面展开的内容里也
  /// 按「后面」算。
  final double rowHeight;

  final Widget child;

  @override
  State<_SidebarDropTarget<T>> createState() => _SidebarDropTargetState<T>();
}

class _SidebarDropTargetState<T extends _SidebarDrag>
    extends State<_SidebarDropTarget<T>> {
  /// 当前这一块是不是被这次拖动接受了 —— `onMove` 也会发给拒绝的 target，
  /// 不挡一下的话里层拒绝时也会冒出一条插入线。
  bool _accepting = false;

  /// 插在这块后面（false = 前面）。
  bool _after = false;

  void _reset() {
    if (!_accepting && !_after) return;
    setState(() {
      _accepting = false;
      _after = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return DragTarget<T>(
      onWillAcceptWithDetails: (details) {
        final accepts = widget.accepts(details.data);
        if (accepts != _accepting) {
          setState(() => _accepting = accepts);
        }
        return accepts;
      },
      onMove: (details) {
        if (!_accepting) return;
        final box = context.findRenderObject();
        if (box is! RenderBox || !box.hasSize) return;
        final local = box.globalToLocal(
          details.offset + details.data.anchor.value,
        );
        final after = local.dy > widget.rowHeight / 2;
        if (after == _after) return;
        setState(() => _after = after);
      },
      onLeave: (_) => _reset(),
      onAcceptWithDetails: (details) {
        final after = _after;
        _reset();
        widget.onDrop(details.data, after);
      },
      builder: (context, _, _) => Stack(
        // 插入线压在上下两格的缝上，超出这 1px 也不裁。
        clipBehavior: Clip.none,
        children: [
          widget.child,
          if (_accepting)
            Positioned(
              left: 2,
              right: 2,
              top: _after ? null : -1,
              bottom: _after ? -1 : null,
              child: IgnorePointer(
                child: Container(
                  key: const ValueKey('sidebar-drop-line'),
                  height: 2,
                  decoration: BoxDecoration(
                    color: dwo.accent,
                    borderRadius: BorderRadius.circular(1),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 分区视图里摊平的一行：会话 + 它挂在哪一层（[parentId]）+ 在那一层里的第几格。
///
/// 分区视图不画 chevron，所有层级直接铺出来；拖拽时还得知道它属于哪一组，
/// 才能只在自己兄弟之间换位（子会话不能因此换父会话）。
class _SessionSlot {
  const _SessionSlot({
    required this.session,
    required this.parentId,
    required this.index,
  });

  final ShellSession session;
  final String? parentId;
  final int index;
}

List<_SessionSlot> _sessionSlots(
  List<ShellSession> sessions, {
  String? parentId,
  Set<String> hiddenIds = const {},
}) => [
  for (final (index, session) in sessions.indexed) ...[
    if (!hiddenIds.contains(session.id))
      _SessionSlot(session: session, parentId: parentId, index: index),
    ..._sessionSlots(
      session.children,
      parentId: session.id,
      hiddenIds: hiddenIds,
    ),
  ],
];

/// 这条会话在下面的列表里还有没有东西可画：自己没被置顶，或者子树里还有
/// 没置顶的会话。
///
/// 置顶的是父会话时，父行挪到顶部，子会话仍应留在项目树里，不能整段消失。
bool _visibleBelowPin(ShellSession session, Set<String> pinnedIds) =>
    !pinnedIds.contains(session.id) ||
    session.children.any((child) => _visibleBelowPin(child, pinnedIds));

bool _workVisibleBelowPin(ShellWorkSession session, Set<String> pinnedIds) =>
    !pinnedIds.contains(session.id) ||
    session.children.any((child) => _workVisibleBelowPin(child, pinnedIds));

class _SectionHeader extends ConsumerWidget {
  const _SectionHeader({required this.section});

  final ShellSection section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: DwoAction(
        expanded: section.expanded,
        onPressed: () => ref
            .read(shellControllerProvider.notifier)
            .toggleSection(section.id),
        child: SizedBox(
          height: DwoMetrics.shellRowHeight,
          child: Row(
            spacing: DwoMetrics.shellListGap,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: SizedBox(
                  width: DwoMetrics.shellLeadSlot,
                  height: DwoMetrics.shellRowHeight,
                  child: Center(
                    child: Container(
                      width: DwoMetrics.shellSecDot,
                      height: DwoMetrics.shellSecDot,
                      decoration: BoxDecoration(
                        color: section.color,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  section.name,
                  style: DwoText.shellSectionName.copyWith(
                    color: dwo.textPrimary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: DwoMetrics.shellGutter),
                child: SizedBox(
                  width: DwoMetrics.shellSpinner,
                  child: OverflowBox(
                    minWidth: 0,
                    maxWidth: double.infinity,
                    alignment: Alignment.center,
                    child: Text(
                      '${section.count}',
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.visible,
                      style: DwoText.shellSectionCount.copyWith(
                        color: dwo.textSecondary,
                      ),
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

class _SessionRow extends ConsumerWidget {
  const _SessionRow({
    required this.session,
    required this.selected,
    this.showLead = false,
  });

  final ShellSession session;
  final bool selected;

  /// 会话视图才画左边那个 24×24 的 lead 槽；分区视图里是缩进 37、没有 lead。
  final bool showLead;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    // 正摆在眼前（活动 Tab / 分屏窗格）的会话不点未读点。
    final onScreen = ref.watch(
      shellControllerProvider.select((s) => s.isSessionVisible(session.id)),
    );
    // 有子会话 → chevron（可点，收起 / 展开）：**展开指上、收起指右**；
    // 子会话自己 → `bot`。（分区行那颗是 `chevron-down` / `chevron-right`，别混。）
    final hasChildren = session.children.isNotEmpty;
    final IconData? lead;
    if (hasChildren) {
      lead = session.expanded
          ? FLucideIcons.chevronUp
          : FLucideIcons.chevronRight;
    } else {
      lead = session.agent ? FLucideIcons.bot : null;
    }

    final status = _rowStatus(ref, session, onScreen);
    return _HoverRegion(
      builder: (context, hovered) {
        return _SessionRowGesture(
          sessionId: session.id,
          selected: selected,
          onOpen: () =>
              ref.read(shellControllerProvider.notifier).openSession(session),
          child: DwoOuterShadow(
            borderRadius: BorderRadius.circular(DwoMetrics.shellRowRadius),
            color: selected
                ? context.dwo.selectedShadow.color
                : const Color(0x00000000),
            blurRadius: context.dwo.selectedShadow.blurRadius,
            offset: context.dwo.selectedShadow.offset,
            child: Container(
              height: DwoMetrics.shellRowHeight,
              // 分区视图按稿子是 `padding [0,8,0,37]`（缩进挂在分区下面）；
              // 会话视图就是普通行内边距 + 左边那个 lead 槽。
              padding: showLead
                  ? const EdgeInsets.only(
                      left: 4,
                      right: DwoMetrics.shellGutter,
                    )
                  : const EdgeInsets.fromLTRB(
                      DwoMetrics.shellSessionIndent,
                      0,
                      DwoMetrics.shellGutter,
                      0,
                    ),
              decoration: BoxDecoration(
                color: selected ? dwo.selected : (hovered ? dwo.hover : null),
                borderRadius: BorderRadius.circular(DwoMetrics.shellRowRadius),
              ),
              child: Row(
                spacing: DwoMetrics.shellListGap,
                children: [
                  if (showLead)
                    LeadSlot(
                      child: lead == null
                          ? null
                          : hasChildren
                          ? MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: DwoAction(
                                expanded: session.expanded,
                                label: context.tr(
                                  session.expanded ? '收起子会话' : '展开子会话',
                                ),
                                onPressed: () => ref
                                    .read(shellControllerProvider.notifier)
                                    .toggleSession(session.id),
                                child: Icon(
                                  lead,
                                  size: DwoMetrics.shellRowIcon,
                                  color: dwo.textPrimary,
                                ),
                              ),
                            )
                          : Icon(
                              lead,
                              size: DwoMetrics.shellRowIcon,
                              color: dwo.textSecondary,
                            ),
                    ),
                  Expanded(
                    child: Text(
                      session.title,
                      style: DwoText.shellSessionTitle.copyWith(
                        color: dwo.textPrimary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  // 行尾统一只有一格：平时是状态，悬浮换成三个点。
                  ?_rowTrailing(context, session.id, status, hovered),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 会话行左侧固定 24×24 的图标槽（没有图标也占位）。
class LeadSlot extends StatelessWidget {
  const LeadSlot({super.key, this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: DwoMetrics.shellLeadSlot,
    height: DwoMetrics.shellLeadSlot,
    child: Center(child: child),
  );
}

/// 项目行右侧的 24×24 动作（⋯ / 看板 / 新建会话）。
class RowAction extends StatefulWidget {
  const RowAction({
    super.key,
    required this.icon,
    required this.semanticLabel,
    this.onPressed,
    this.color,
    this.iconSize = DwoMetrics.shellRowIcon,
    this.rotation = 0,
  });

  final IconData icon;
  final String semanticLabel;
  final VoidCallback? onPressed;

  /// 默认 `textPrimary`；分区行尾那颗 `+` 在稿子里是 `$text-2`。
  final Color? color;

  final double iconSize;

  /// 图标绕中心旋转（图钉转到截图里那种斜角）。
  final double rotation;

  @override
  State<RowAction> createState() => _RowActionState();
}

class _RowActionState extends State<RowAction> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: DwoAction(
        label: widget.semanticLabel,
        radius: DwoMetrics.shellSmallButtonRadius,
        onPressed: widget.onPressed,
        child: Container(
          width: DwoMetrics.shellLeadSlot,
          height: DwoMetrics.shellLeadSlot,
          decoration: BoxDecoration(
            color: _hovered ? dwo.hover : null,
            borderRadius: BorderRadius.circular(
              DwoMetrics.shellSmallButtonRadius,
            ),
          ),
          child: Center(
            child: Transform.rotate(
              angle: widget.rotation,
              child: Icon(
                widget.icon,
                size: widget.iconSize,
                color: widget.color ?? dwo.textPrimary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarFooter extends ConsumerWidget {
  const _SidebarFooter();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SizedBox(
    height: DwoMetrics.shellFooterHeight,
    child: Padding(
      padding: DwoMetrics.shellSearchAreaPadding,
      child: Row(
        children: [
          Expanded(
            child: ShellPopupTrigger(
              popup: ShellPopup.userMenu,
              builder: (context, state) => _FooterHostItem(state: state),
            ),
          ),
        ],
      ),
    ),
  );
}

/// 左下角的「本机」——点它就是 `Popup · User Menu`。
class _FooterHostItem extends ConsumerWidget {
  const _FooterHostItem({required this.state});

  final ShellTriggerState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;

    final connections = ref.watch(connectionControllerProvider).asData?.value;
    final active =
        ref.watch(daemonConnectionProvider)?.profile ??
        connections?.connections
            .where((item) => item.id == connections.activeId)
            .firstOrNull;

    // 菜单打开时跟导航选中行同一套：`$selected` 底 + 外阴影。
    // 之前 open 也铺 `$hover`，在浅色壳层上是一片淡蓝，看着像「只是被
    // 光标扫到」，而不是「这一格的菜单正开着」。
    return DwoOuterShadow(
      borderRadius: BorderRadius.circular(DwoMetrics.shellRowRadius),
      color: state.open ? dwo.selectedShadow.color : const Color(0x00000000),
      blurRadius: dwo.selectedShadow.blurRadius,
      offset: dwo.selectedShadow.offset,
      child: Container(
        key: const ValueKey('sidebar-current-device'),
        height: DwoMetrics.shellRowHeight,
        padding: DwoMetrics.shellRowPadding,
        decoration: BoxDecoration(
          color: state.open ? dwo.selected : (state.hovered ? dwo.hover : null),
          borderRadius: BorderRadius.circular(DwoMetrics.shellRowRadius),
        ),
        child: Row(
          spacing: DwoMetrics.shellPillInnerGap,
          children: [
            Icon(
              active == null || active.isLocal
                  ? FLucideIcons.monitor
                  : FLucideIcons.server,
              size: DwoMetrics.shellRowIcon,
              color: dwo.textPrimary,
            ),
            Expanded(
              child: Text(
                active == null || active.isLocal
                    ? context.tr('本机')
                    : active.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DwoText.shellRow.copyWith(color: dwo.textPrimary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// `Back to app`：跟导航行 / 「本机」同款的 hover 铺底。
///
/// 之前它是裸 `GestureDetector` + 一个没装饰的 `Container`，所以光标压上去
/// 一点反应都没有 —— 侧栏里就它跟别行不一致。
class _BackToAppItem extends StatefulWidget {
  const _BackToAppItem({required this.onPressed});

  final VoidCallback onPressed;

  @override
  State<_BackToAppItem> createState() => _BackToAppItemState();
}

class _BackToAppItemState extends State<_BackToAppItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: DwoAction(
        onPressed: widget.onPressed,
        child: Container(
          height: DwoMetrics.shellRowHeight,
          padding: DwoMetrics.shellRowPadding,
          alignment: Alignment.centerLeft,
          decoration: BoxDecoration(
            color: _hovered ? dwo.hover : null,
            borderRadius: BorderRadius.circular(DwoMetrics.shellRowRadius),
          ),
          child: Text(
            context.tr('返回应用'),
            style: DwoText.shellRow.copyWith(color: dwo.textPrimary),
          ),
        ),
      ),
    );
  }
}
