import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/chat_models.dart';
import '../model/shell_models.dart';
import '../model/split_layout.dart';
import '../model/workspace.dart';
import '../../board/page/project_board_page.dart';
import '../state/chat_runtime.dart';
import '../state/chat_state.dart';
import '../state/composer_state.dart';
import '../state/shell_controller.dart';
import '../state/todo_state.dart';
import 'chat_body.dart';
import 'new_session_body.dart';
import 'shell_status_bar.dart';
import 'split_layout_preview.dart';

/// 工作区的多窗格视图。
///
/// 只在「当前 Tab 属于分屏分组」时出现。窗格本身仍然读各自的会话：
/// [chatForTabProvider] 负责对话，[ShellSplitSurface] 里的嵌套
/// `ProviderScope` 把 `activeAcpSessionProvider` 换成本窗格的会话，
/// 这样问卷 / 工具详情 / cwd 也不会串到别的窗格。
class ShellSplitSurface extends ConsumerStatefulWidget {
  const ShellSplitSurface({super.key, required this.group});

  final ShellSplitGroup group;

  @override
  ConsumerState<ShellSplitSurface> createState() => _ShellSplitSurfaceState();
}

class _ShellSplitSurfaceState extends ConsumerState<ShellSplitSurface> {
  final _surfaceKey = GlobalKey();
  String? _dragTabId;
  ShellSplitSlot? _hoverSlot;

  @override
  void didUpdateWidget(covariant ShellSplitSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.group.locked != widget.group.locked ||
        oldWidget.group.paneCount != widget.group.paneCount) {
      _dragTabId = null;
      _hoverSlot = null;
    }
  }

  bool _accepts(String tabId) {
    final state = ref.read(shellControllerProvider);
    final group = state.splitGroups
        .where((item) => item.anchorTabId == widget.group.anchorTabId)
        .firstOrNull;
    if (group == null || group.locked) return false;
    final tab = state.tabs.where((item) => item.id == tabId).firstOrNull;
    if (tab == null || tab.kind == ShellTabKind.board) return false;
    if (group.contains(tabId)) return true;
    if (group.paneCount >= 4) return false;
    return !state.splitGroups.any((item) => item.contains(tabId));
  }

  ShellSplitSlot _slotAt(Offset global) {
    final box = _surfaceKey.currentContext?.findRenderObject() as RenderBox?;
    final group =
        ref
            .read(shellControllerProvider)
            .splitGroups
            .where((item) => item.anchorTabId == widget.group.anchorTabId)
            .firstOrNull ??
        widget.group;
    if (box == null || !box.hasSize) {
      return splitSlotForPoint(global, const Size(1, 1), group);
    }
    return splitSlotForPoint(box.globalToLocal(global), box.size, group);
  }

  /// 槽位对应的窗格 Tab；一列只有一个窗格时，上下两个落点都算它。
  String? _targetTabAt(ShellSplitGroup group, ShellSplitSlot slot) {
    final list = slot.isLeft ? group.leftTabs : group.rightTabs;
    if (list.isEmpty) return null;
    if (list.length == 1) return list.first;
    return slot.isTop ? list.first : list.last;
  }

  ShellSplitGroup _swapPreview(ShellSplitGroup group, String a, String b) {
    final left = [...group.leftTabs];
    final right = [...group.rightTabs];
    final la = left.indexOf(a);
    final lb = left.indexOf(b);
    final ra = right.indexOf(a);
    final rb = right.indexOf(b);
    if (la >= 0 && lb >= 0) {
      left[la] = b;
      left[lb] = a;
    } else if (ra >= 0 && rb >= 0) {
      right[ra] = b;
      right[rb] = a;
    } else if (la >= 0 && rb >= 0) {
      left[la] = b;
      right[rb] = a;
    } else if (ra >= 0 && lb >= 0) {
      right[ra] = b;
      left[lb] = a;
    }
    return group.copyWith(leftTabs: left, rightTabs: right);
  }

  ShellSplitGroup? _previewFor(
    ShellSplitGroup group,
    String tabId,
    ShellSplitSlot slot,
  ) {
    if (!group.contains(tabId)) {
      final next = group.addPane(tabId, slot);
      return identical(next, group) ? null : next;
    }
    final target = _targetTabAt(group, slot);
    if (target == null || target == tabId) return group;
    return _swapPreview(group, tabId, target);
  }

  void _move(DragTargetDetails<String> details) {
    if (!_accepts(details.data)) return;
    final slot = _slotAt(details.offset);
    if (slot == _hoverSlot && details.data == _dragTabId) return;
    setState(() {
      _dragTabId = details.data;
      _hoverSlot = slot;
    });
  }

  void _clearDrag() {
    if (_dragTabId == null && _hoverSlot == null) return;
    setState(() {
      _dragTabId = null;
      _hoverSlot = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tabs = ref.watch(shellControllerProvider.select((s) => s.tabs));
    final group = widget.group;
    final editing = !group.locked;
    final titles = {for (final tab in tabs) tab.id: tab.title};

    Widget layout = LayoutBuilder(
      key: _surfaceKey,
      builder: (context, constraints) => _SplitLayout(
        group: group,
        surfaceWidth: constraints.maxWidth,
        surfaceHeight: constraints.maxHeight,
      ),
    );

    if (!editing) return layout;

    return DragTarget<String>(
      onWillAcceptWithDetails: (details) => _accepts(details.data),
      onMove: _move,
      onLeave: (_) => _clearDrag(),
      onAcceptWithDetails: (details) {
        final slot = _hoverSlot ?? _slotAt(details.offset);
        final tabId = details.data;
        _clearDrag();
        if (_accepts(tabId)) {
          final controller = ref.read(shellControllerProvider.notifier);
          final target = _targetTabAt(group, slot);
          if (group.contains(tabId)) {
            if (target != null) {
              controller.swapSplitTabs(group.anchorTabId, tabId, target);
            }
          } else {
            controller.addTabToSplit(tabId, slot, groupId: group.anchorTabId);
          }
        }
      },
      builder: (context, _, _) {
        final dragged = _dragTabId;
        final slot = _hoverSlot;
        ShellSplitGroup? preview;
        if (dragged != null && slot != null) {
          preview = _previewFor(group, dragged, slot);
        }
        return Stack(
          fit: StackFit.expand,
          children: [
            layout,
            if (preview != null)
              SplitDropOverlay(
                group: preview,
                highlightedTabId: dragged!,
                titles: titles,
              ),
          ],
        );
      },
    );
  }
}

class _SplitLayout extends ConsumerWidget {
  const _SplitLayout({
    required this.group,
    required this.surfaceWidth,
    required this.surfaceHeight,
  });

  final ShellSplitGroup group;
  final double surfaceWidth;
  final double surfaceHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tabs = ref.watch(shellControllerProvider.select((s) => s.tabs));
    final placements = splitPlacementsFor(group);
    final column = group.columnRatio
        .clamp(DwoMetrics.shellSplitMinRatio, DwoMetrics.shellSplitMaxRatio)
        .toDouble();
    final row = group.rowRatio
        .clamp(DwoMetrics.shellSplitMinRatio, DwoMetrics.shellSplitMaxRatio)
        .toDouble();
    final hasVertical = group.leftTabs.isNotEmpty && group.rightTabs.isNotEmpty;
    final hasHorizontal = group.paneCount >= 3;
    final dividerX = column * surfaceWidth;
    final dividerY = row * surfaceHeight;
    final dividerLeft = group.paneCount >= 4 || group.leftTabs.length == 2
        ? 0.0
        : dividerX;
    final dividerRight = group.paneCount >= 4 || group.rightTabs.length == 2
        ? surfaceWidth
        : dividerX;

    return Stack(
      children: [
        for (final placement in placements)
          Positioned(
            key: ValueKey('split-slot:${placement.tabId}'),
            left: placement.rect.left * surfaceWidth,
            top: placement.rect.top * surfaceHeight,
            width: placement.rect.width * surfaceWidth,
            height: placement.rect.height * surfaceHeight,
            child: ShellSplitPane(
              key: ValueKey('split-pane:${placement.tabId}'),
              tab: tabs.where((tab) => tab.id == placement.tabId).firstOrNull,
            ),
          ),
        if (hasVertical)
          Positioned(
            left: dividerX - DwoMetrics.shellSplitHandle / 2,
            top: 0,
            width: DwoMetrics.shellSplitHandle,
            height: surfaceHeight,
            child: _SplitDivider(
              key: const ValueKey('split-divider-column'),
              axis: Axis.horizontal,
              onUpdate: (delta) => ref
                  .read(shellControllerProvider.notifier)
                  .setSplitRatios(
                    groupId: group.anchorTabId,
                    columnRatio: group.columnRatio + delta / surfaceWidth,
                  ),
            ),
          ),
        if (hasHorizontal)
          Positioned(
            left: dividerLeft,
            top: dividerY - DwoMetrics.shellSplitHandle / 2,
            width: dividerRight - dividerLeft,
            height: DwoMetrics.shellSplitHandle,
            child: _SplitDivider(
              key: const ValueKey('split-divider-row'),
              axis: Axis.vertical,
              onUpdate: (delta) => ref
                  .read(shellControllerProvider.notifier)
                  .setSplitRatios(
                    groupId: group.anchorTabId,
                    rowRatio: group.rowRatio + delta / surfaceHeight,
                  ),
            ),
          ),
      ],
    );
  }
}

class _SplitDivider extends StatefulWidget {
  const _SplitDivider({super.key, required this.axis, required this.onUpdate});

  /// `Axis.horizontal` = 竖线（左右拖），`Axis.vertical` = 横线（上下拖）。
  final Axis axis;
  final ValueChanged<double> onUpdate;

  @override
  State<_SplitDivider> createState() => _SplitDividerState();
}

class _SplitDividerState extends State<_SplitDivider> {
  bool _hovered = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final active = _hovered || _dragging;
    final line = active
        ? DwoMetrics.shellSplitLineHover
        : DwoMetrics.shellSplitLine;

    return MouseRegion(
      cursor: widget.axis == Axis.horizontal
          ? SystemMouseCursors.resizeLeftRight
          : SystemMouseCursors.resizeUpDown,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragStart: widget.axis == Axis.horizontal
            ? (_) => setState(() => _dragging = true)
            : null,
        onHorizontalDragUpdate: widget.axis == Axis.horizontal
            ? (details) => widget.onUpdate(details.delta.dx)
            : null,
        onHorizontalDragEnd: widget.axis == Axis.horizontal
            ? (_) => setState(() => _dragging = false)
            : null,
        onHorizontalDragCancel: widget.axis == Axis.horizontal
            ? () => setState(() => _dragging = false)
            : null,
        onVerticalDragStart: widget.axis == Axis.vertical
            ? (_) => setState(() => _dragging = true)
            : null,
        onVerticalDragUpdate: widget.axis == Axis.vertical
            ? (details) => widget.onUpdate(details.delta.dy)
            : null,
        onVerticalDragEnd: widget.axis == Axis.vertical
            ? (_) => setState(() => _dragging = false)
            : null,
        onVerticalDragCancel: widget.axis == Axis.vertical
            ? () => setState(() => _dragging = false)
            : null,
        child: SizedBox.expand(
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 90),
              curve: Curves.easeOut,
              width: widget.axis == Axis.horizontal ? line : double.infinity,
              height: widget.axis == Axis.vertical ? line : double.infinity,
              // 静止时线宽是 0，颜色也保持全透明，避免动画尾部闪一条白线；
              // 只有鼠标压上来 / 拖动时才显出抓手。
              color: active ? dwo.border : const Color(0x00000000),
            ),
          ),
        ),
      ),
    );
  }
}

/// 一个分屏窗格：自己的标题胶囊 + 自己的会话 + 自己的输入条 / 状态栏。
class ShellSplitPane extends ConsumerWidget {
  const ShellSplitPane({super.key, required this.tab, this.workspace = false});
  final bool workspace;

  final ShellTab? tab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final current = tab;
    if (current == null) return const SizedBox.shrink();

    final sessionId = current.sessionId;
    if (current.kind == ShellTabKind.board) {
      final project = ref
          .watch(shellControllerProvider)
          .projects
          .where((p) => p.id == current.projectId)
          .firstOrNull;
      if (project != null) return ProjectBoardPage(project: project);
    }
    final conversation = ref.watch(chatForTabProvider(current.id));
    final loading = ref.watch(
      chatRuntimeProvider.select(
        (runtime) => runtime.loading.contains(sessionId),
      ),
    );
    final turnIndex = ref.watch(effectiveTurnIndexProvider(sessionId));
    final rawTurnIndex = ref.watch(
      chatRuntimeProvider.select(
        (runtime) => sessionId == null
            ? const <ShellChatTurnIndexItem>[]
            : runtime.turnIndex[sessionId] ?? const <ShellChatTurnIndexItem>[],
      ),
    );
    Widget body;
    if (conversation != null) {
      body = ChatSurface(
        key: ValueKey('split-chat:${current.id}'),
        conversation: conversation,
        workspace: workspace || current.target != null,
        readOnly: current.target != null,
        turnIndex: turnIndex,
        rawTurnIndex: rawTurnIndex,
        showComposer: current.target?.page != WorkspacePage.agent,
        // 每个窗格都画自己的 Todo / 问卷浮层：分屏时两格各有各的 plan 和
        // 子 Agent，谁也别替谁藏着。
        showOverlays: true,
        onLoadOlderSpine: sessionId == null
            ? null
            : () => ref
                  .read(chatRuntimeProvider.notifier)
                  .loadOlderSpinePage(sessionId),
        onHydrateTurn: sessionId == null
            ? null
            : (turnId, {extraTurnIds = const []}) => ref
                  .read(chatRuntimeProvider.notifier)
                  .hydrateTurnDetail(
                    sessionId,
                    turnId,
                    extraTurnIds: extraTurnIds,
                  ),
        onSearchSession: sessionId == null
            ? null
            : (query) => ref
                  .read(chatRuntimeProvider.notifier)
                  .searchSession(sessionId, query),
        onHistoryViewport: sessionId == null
            ? null
            : (turnIds) => ref
                  .read(chatRuntimeProvider.notifier)
                  .updatePaneViewport(current.id,sessionId, turnIds),
      );
    } else if (current.target?.page == WorkspacePage.agent) {
      body = Center(
        child: Text(
          context.tr(loading ? '正在恢复会话…' : '还没有消息'),
          style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
        ),
      );
    } else if (loading) {
      body = Center(
        child: Text(
          context.tr('正在恢复会话…'),
          style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
        ),
      );
    } else if (current.kind == ShellTabKind.board) {
      body = _EmptySplitPane(tab: current);
    } else {
      // 每个窗格都保留自己的 Dwo Anything，不聚焦也有输入条。
      body = const NewSessionBody();
    }

    final pane = Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) {
        if (ref.read(shellControllerProvider).activeTabId != current.id) {
          ref.read(shellControllerProvider.notifier).selectTab(current.id);
        }
      },
      child: Container(
        key: ValueKey('split-pane-frame:${current.id}'),
        color: dwo.surface,
        // 窗格自己不再画聚焦描边：分屏时那条 1px 的浅蓝亮边正好压在分割线
        // 上，看上去就是一道多余的边框；聚焦状态交给标签条上的 Tab 表达。
        child: ProviderScope(
          overrides: [
            // Never use the focused pane's directory when this pane has no
            // runtime cwd yet (e.g. while restoring history).
            activeSessionCwdProvider.overrideWith((ref) {
              ref.watch(
                shellControllerProvider.select(
                  (s) => (s.projects, s.workSessions),
                ),
              );
              return ref
                  .read(shellControllerProvider.notifier)
                  .cwdForSession(sessionId);
            }),
            // Todo 条也一份一格：它跟着本窗格的 `activeAcpSessionProvider`
            // 取 plan / 子 Agent，两个窗格各显示自己的那两段。
            shellTodoProvider.overrideWith(ShellTodoController.new),
            if (sessionId != null)
              activeAcpSessionProvider.overrideWith(
                (ref) => ref.watch(acpSessionProvider(sessionId)),
              )
            else
              activeAcpSessionProvider.overrideWithValue(null),
          ],
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: body),
              if (current.target == null)
                ShellStatusBar(
                  key: ValueKey('split-status-bar:${current.id}'),
                  tabId: current.id,
                ),
            ],
          ),
        ),
      ),
    );
    return UncontrolledProviderScope(
      key: ValueKey(current.id),
      container: ref.watch(tabComposerScopeProvider(current.id)),
      child: pane,
    );
  }
}

class _EmptySplitPane extends StatelessWidget {
  const _EmptySplitPane({required this.tab});

  final ShellTab tab;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              tab.kind == ShellTabKind.board
                  ? FLucideIcons.squareKanban
                  : FLucideIcons.messageSquare,
              size: 22,
              color: dwo.textSecondary,
            ),
            const SizedBox(height: 8),
            Text(
              tab.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DwoText.rowTitle.copyWith(
                color: dwo.textPrimary,
                fontSize: 12.5,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              context.tr('点击这个窗格继续对话'),
              style: DwoText.bodySmall.copyWith(
                color: dwo.textSecondary,
                fontSize: 11,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
