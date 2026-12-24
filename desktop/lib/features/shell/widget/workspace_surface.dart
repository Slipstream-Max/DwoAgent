import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../model/shell_models.dart';
import '../model/workspace.dart';
import '../state/chat_state.dart';
import '../state/shell_controller.dart';
import 'shell_split_surface.dart';
import 'workspace_tabs.dart';
import 'chat_body.dart' show WorkspaceView;

/// Flat keyed children preserve draft, scroll, and temporary conversations
/// even when the tree changes parenting or a divider disappears.
class WorkspaceSurface extends ConsumerWidget {
  const WorkspaceSurface({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shell = ref.watch(shellControllerProvider);
    final ctl = ref.read(shellControllerProvider.notifier);
    final byId = {for (final t in shell.tabs) t.id: t};
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, c) {
        final children = <Widget>[];
        final bars = <Widget>[];
        void visit(WorkspaceNode n, Rect bounds) {
          if (n is WorkspaceGroup) {
            final header = bounds.top > 0
                ? DwoMetrics.snapToPixel(DwoMetrics.shellTitlebarHeight, dpr)
                : 0.0;
            final rect = Rect.fromLTRB(
              bounds.left,
              bounds.top + header,
              bounds.right,
              bounds.bottom,
            );
            if (header > 0) {
              children.add(
                Positioned(
                  key: ValueKey('header-${n.id}'),
                  left: bounds.left,
                  top: bounds.top,
                  width: bounds.width,
                  height: header,
                  child: ClipRSuperellipse(
                    borderRadius: const BorderRadius.vertical(
                      top: DwoMetrics.shellFrameCorner,
                    ),
                    child: ColoredBox(
                      color: context.dwo.surface,
                      child: WorkspaceTabs(group: n),
                    ),
                  ),
                ),
              );
            }
            for (final id in n.tabs) {
              final tab = byId[id];
              if (tab == null) continue;
              final shown = n.selected == id;
              children.add(
                Positioned.fromRect(
                  key: ValueKey('page-$id'),
                  rect: rect,
                  child: Offstage(
                    offstage: !shown,
                    child: ExcludeFocus(
                      excluding: !shown,
                      child: TickerMode(
                        enabled: shown,
                        child: ClipRSuperellipse(
                          borderRadius: const BorderRadius.vertical(
                            bottom: DwoMetrics.shellFrameCorner,
                          ),
                          child: ColoredBox(
                            color: context.dwo.surface,
                            child: _Pane(group: n, tab: tab),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }
            return;
          }
          final s = n as WorkspaceSplit;
          final h = s.horizontal;
          final span = h ? bounds.width : bounds.height;
          final panes = workspaceSplitBounds(s, bounds, dpr);
          final x = bounds.left + (h ? panes.offset : 0);
          final y = bounds.top + (h ? 0 : panes.offset);
          visit(s.first, panes.first);
          visit(s.second, panes.second);
          bars.add(
            Positioned(
              key: ValueKey('divider-${s.id}'),
              left: h ? x - 3 : x,
              top: h ? y : y - 3,
              width: h ? 6 : bounds.width,
              height: h ? bounds.height : 6,
              child: MouseRegion(
                cursor: h
                    ? SystemMouseCursors.resizeColumn
                    : SystemMouseCursors.resizeRow,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onDoubleTap: () => ctl.resizePane(s.id, .5),
                  onPanUpdate: (e) {
                    final local = (context.findRenderObject() as RenderBox)
                        .globalToLocal(e.globalPosition);
                    if (span > 0) {
                      ctl.resizePane(
                        s.id,
                        (h ? local.dx - bounds.left : local.dy - bounds.top) /
                            span,
                      );
                    }
                  },
                  // Keep the transparent gutter draggable across its full length.
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          );
        }

        visit(shell.workspace, Offset.zero & c.biggest);
        return Stack(children: [...children, ...bars]);
      },
    );
  }
}

class _Pane extends ConsumerStatefulWidget {
  const _Pane({required this.group, required this.tab});
  final WorkspaceGroup group;
  final ShellTab tab;
  @override
  ConsumerState<_Pane> createState() => _PaneState();
}

class _PaneState extends ConsumerState<_Pane> {
  final storage = PageStorageBucket();
  bool _key(KeyEvent e) {
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.keyF) {
      return false;
    }
    final page = widget.tab.target?.page;
    if (page != WorkspacePage.terminal && page != WorkspacePage.timeline) {
      return false;
    }
    final state = ref.read(shellControllerProvider);
    if (state.activeTabId != widget.tab.id ||
        state.nav != null ||
        state.settingsSection != null) {
      return false;
    }
    final keys = HardwareKeyboard.instance;
    if (!keys.isControlPressed && !keys.isMetaPressed) return false;
    ref.read(chatFindRequestsProvider(widget.tab.id).notifier).open();
    return true;
  }

  Dock? zone;
  late final drag = ref.read(workspaceDragProvider);
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_key);
    drag.targets[this] = (p) {
      final box = context.findRenderObject() as RenderBox?;
      final group = widget.group;
      if (p == null ||
          group.selected != widget.tab.id ||
          box == null ||
          !box.attached ||
          !box.hasSize ||
          !(Offset.zero & box.size).contains(box.globalToLocal(p))) {
        mark(null);
        return null;
      }
      final side = where(p);
      final same = drag.source == group.id;
      if (same && (group.tabs.length == 1 || side == Dock.center)) {
        mark(null);
        return (
          group: group.id,
          side: Dock.center,
          index: group.tabs.indexOf(drag.tab!),
        );
      }
      mark(side);
      return (group: group.id, side: side, index: null);
    };
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    drag.targets.remove(this);
    super.dispose();
  }

  void mark(Dock? value) {
    if (zone != value) setState(() => zone = value);
  }

  Dock where(Offset global) {
    final box = context.findRenderObject() as RenderBox;
    final p = box.globalToLocal(global);
    final x = p.dx / box.size.width, y = p.dy / box.size.height;
    final scores = {
      Dock.center: .23,
      Dock.top: y,
      Dock.bottom: 1 - y,
      Dock.left: x,
      Dock.right: 1 - x,
    };
    return scores.entries.reduce((a, b) => a.value < b.value ? a : b).key;
  }

  @override
  Widget build(BuildContext context) {
    final tab = widget.tab;
    final d = context.dwo;
    final ctl = ref.read(shellControllerProvider.notifier);
    final body = tab.target == null
        ? ShellSplitPane(tab: tab, workspace: true)
        : WorkspaceView(tab: tab);
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) {
        if (ref.read(shellControllerProvider).activeTabId != tab.id) {
          ctl.selectTab(tab.id);
        }
      },
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            PageStorage(bucket: storage, child: body),
            if (zone != null)
              IgnorePointer(
                child: FractionallySizedBox(
                  alignment: switch (zone) {
                    Dock.left => Alignment.centerLeft,
                    Dock.right => Alignment.centerRight,
                    Dock.top => Alignment.topCenter,
                    Dock.bottom => Alignment.bottomCenter,
                    _ => Alignment.center,
                  },
                  widthFactor: zone == Dock.left || zone == Dock.right ? .5 : 1,
                  heightFactor: zone == Dock.top || zone == Dock.bottom
                      ? .5
                      : 1,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: d.accent.withValues(alpha: .12),
                      border: Border.all(color: d.accent),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
