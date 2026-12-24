import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../l10n/dwo_l10n.dart';
import '../../../app_shell/window_glass.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_action.dart';
import '../../../design/components/dwo_extent_sliver.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/components/dwo_outer_shadow.dart';
import 'session_activity.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../connection/state/connection_controller.dart';
import '../model/shell_models.dart';
import '../../../design/components/dwo_scroll_fade.dart';
import '../../settings/model/settings_models.dart';
import '../popup/shell_popup_trigger.dart';
import '../state/shell_controller.dart';
import '../state/inbox_buckets.dart';
import 'shell_titlebar.dart';

export 'session_activity.dart' show showsTurnDot, sessionUnreadDotKey;

part 'sidebar/sidebar_tree.dart';
part 'sidebar/sidebar_inbox_rows.dart';
part 'sidebar/sidebar_drag_footer.dart';

/// 行尾那颗点最终要不要画。
///
/// [showsTurnDot] 只回答「这一轮跑完还没看过」；但**正摆在眼前**的会话
/// （活动 Tab / 分屏窗格里的那条）不算没看过 —— 用户就在看它，点不该在自己
/// 眼皮底下亮着。顺手把它记成已读（下一帧，幂等），切到别的会话之后也不会
/// 再冒出来。
SessionActivity _rowStatus(WidgetRef ref, ShellSession session, bool onScreen) {
  final activity = watchSessionActivity(ref, session, onScreen: onScreen);
  final finishedAt = session.finishedAtMs;
  if (onScreen && finishedAt != null && showsTurnDot(session)) {
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => markSessionSeen(session),
    );
  }
  return activity;
}

// The menu replaces the visual status when focused. Keep the status in the
// row's accessible name while the menu button is available.
Widget? _rowTrailing(
  BuildContext context,
  String sessionId,
  SessionActivity activity,
  bool showMenu,
) {
  if (!showMenu && activity == SessionActivity.idle) return null;
  final label = switch (activity) {
    SessionActivity.idle => null,
    SessionActivity.running => context.tr('运行中'),
    SessionActivity.approval => context.tr('等待批准'),
    SessionActivity.completed => "${context.tr('未读')} ${context.tr('已完成')}",
    SessionActivity.failed => "${context.tr('未读')} ${context.tr('失败')}",
  };
  return Semantics(
    label: label,
    child: showMenu
        ? _SessionMenuAction(sessionId: sessionId)
        : ExcludeSemantics(
            child: ActivityIndicator(
              activity,
              dotKey: activity == SessionActivity.approval
                  ? ValueKey('sidebar-approval:$sessionId')
                  : sessionUnreadDotKey(sessionId),
            ),
          ),
  );
}

/// 侧栏：品牌 → 导航 → inbox 入口 → 会话列表 → 页脚（当前设备）。
class ShellSidebar extends ConsumerWidget {
  const ShellSidebar({super.key, required this.width});

  /// 当前宽度（拖拽把手会改它，见 `SidebarResizeHandle`）。
  final double width;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 设置模式（`04 Settings`）：导航换成那几块，底下留一颗 `Back to app`。
    final inSettings =
        ref.watch(shellControllerProvider.select((s) => s.settingsSection)) !=
        null;

    final showMacBrand = defaultTargetPlatform == TargetPlatform.macOS;
    return SizedBox(
      width: width,
      child: Column(
        children: [
          if (showMacBrand) const _MacSidebarBrand(),
          if (inSettings) ...[
            const _SettingsNav(),
            const Spacer(),
            const _BackToAppFooter(),
          ] else ...[
            const _Nav(),
            const _InboxEntry(),
            const _PinnedSessions(maxHeight: null),
            const SizedBox(height: DwoMetrics.shellInboxEntryGap),
            const Expanded(child: _SessionList()),
            const _SidebarFooter(),
          ],
        ],
      ),
    );
  }
}

/// macOS 顶栏左上角留给原生红绿灯，品牌字样移到侧栏首行。
class _MacSidebarBrand extends StatelessWidget {
  const _MacSidebarBrand();

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          DwoMetrics.shellGutter * 2,
          2,
          DwoMetrics.shellGutter * 2,
          8,
        ),
        child: Text(
          'DwoAgent',
          key: const ValueKey('mac-sidebar-brand'),
          maxLines: 1,
          overflow: TextOverflow.fade,
          softWrap: false,
          style: DwoText.shellBrand.copyWith(color: context.dwo.textPrimary),
          textScaler: TextScaler.noScaling,
        ),
      ),
    );
  }
}

/// 设置模式下的导航：稿子 `04 Settings` 侧栏那几项（**没有图标**，只有字）。
class _SettingsNav extends ConsumerWidget {
  const _SettingsNav();

  /// 设置页的导航图标：跟主侧栏那三项同一套 Lucide 线性图标、同一档 16。
  static const _icons = <SettingsSection, IconData>{
    SettingsSection.general: FLucideIcons.settings2,
    SettingsSection.speech: FLucideIcons.mic,
    SettingsSection.providers: FLucideIcons.boxes,
    SettingsSection.connection: FLucideIcons.plug,
    SettingsSection.usage: FLucideIcons.chartColumn,
    SettingsSection.archived: FLucideIcons.hardDrive,
    SettingsSection.about: FLucideIcons.info,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(
      shellControllerProvider.select((s) => s.settingsSection),
    );
    final controller = ref.read(shellControllerProvider.notifier);

    return Padding(
      padding: DwoMetrics.shellNavPadding,
      child: Column(
        spacing: DwoMetrics.shellNavGap,
        children: [
          for (final section in SettingsSection.values)
            _NavItem(
              icon: _icons[section]!,
              label: context.tr(section.label),
              selected: section == active,
              onPressed: () => controller.selectSettingsSection(section),
            ),
        ],
      ),
    );
  }
}

/// 设置模式下的页脚：`Back to app`。
class _BackToAppFooter extends ConsumerWidget {
  const _BackToAppFooter();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SizedBox(
    height: DwoMetrics.shellFooterHeight,
    child: Padding(
      padding: DwoMetrics.shellSearchAreaPadding,
      child: Row(
        children: [
          Expanded(
            child: _BackToAppItem(
              onPressed: () =>
                  ref.read(shellControllerProvider.notifier).closeSettings(),
            ),
          ),
        ],
      ),
    ),
  );
}

class _Nav extends ConsumerWidget {
  const _Nav();

  /// 三项导航，三项都接到了页：`Tools`（`Tools Skills QxWvW` /
  /// `Skill Detail U6AWgS` / `Popup · Add Skill ZEa5e`）、`Scheduled`
  /// （`Tasks IvmHA` / `Task Editor aoz2Q` / `Task Detail FvNBs` —— 后端那套
  /// `schedule.*` 就是这一页，所以导航上直接叫 `Scheduled`）、
  /// `Channels`（`Channels SeO3T` / `Channel Detail q8I5E`）。
  static const _items = [
    (FLucideIcons.slidersHorizontal, '定制', ShellNav.tools),
    (FLucideIcons.clock3, '规划任务', ShellNav.tasks),
    (FLucideIcons.hash, '频道', ShellNav.channels),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(shellControllerProvider.select((s) => s.nav));
    final controller = ref.read(shellControllerProvider.notifier);

    return Padding(
      padding: DwoMetrics.shellNavPadding,
      child: Column(
        spacing: DwoMetrics.shellNavGap,
        children: [
          for (final (icon, label, nav) in _items)
            _NavItem(
              icon: icon,
              label: label,
              selected: active == nav,
              onPressed: () => controller.toggleNav(nav),
            ),
        ],
      ),
    );
  }
}

class _NavItem extends StatefulWidget {
  const _NavItem({
    required this.icon,
    required this.label,
    this.selected = false,
    this.onPressed,
  });

  final IconData icon;
  final String label;

  /// 这一项就是当前打开的那页 —— 选中态跟侧栏的会话行同一套
  /// （`$selected` 底 + 外阴影）。
  final bool selected;

  /// 还没接页的那两项是 null：点了不换页。
  final VoidCallback? onPressed;

  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: DwoAction(
        selected: widget.selected,
        onPressed: widget.onPressed,
        child: DwoOuterShadow(
          borderRadius: BorderRadius.circular(DwoMetrics.shellRowRadius),
          color: widget.selected
              ? dwo.selectedShadow.color
              : const Color(0x00000000),
          blurRadius: dwo.selectedShadow.blurRadius,
          offset: dwo.selectedShadow.offset,
          child: Container(
            height: DwoMetrics.shellRowHeight,
            padding: DwoMetrics.shellRowPadding,
            decoration: BoxDecoration(
              color: widget.selected
                  ? dwo.selected
                  : (_hovered ? dwo.hover : null),
              borderRadius: BorderRadius.circular(DwoMetrics.shellRowRadius),
            ),
            child: Row(
              spacing: DwoMetrics.shellPillInnerGap,
              children: [
                Icon(
                  widget.icon,
                  size: DwoMetrics.shellRowIcon,
                  color: dwo.textPrimary,
                ),
                Expanded(
                  child: Text(
                    context.tr(widget.label),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.shellRow.copyWith(color: dwo.textPrimary),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Inbox 入口：列表上方一行，左边「收件箱」，右边 count + inbox。
///
/// count 是「已完成但还没看过」的会话数（[showsTurnDot]），不是 inbox 总数；
/// 没有未读就不画 count / 点。点标题区（含 count 槽）或图标 = 在 会话 / inbox
/// 两页之间切换；
/// inbox 激活时只把图标转 accent，不铺底。
class _InboxEntry extends ConsumerWidget {
  const _InboxEntry();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final active = ref.watch(
      shellControllerProvider.select((s) => s.scope == ShellScope.inbox),
    );
    final count = ref.watch(
      shellControllerProvider.select((s) {
        final sections = inboxSections([
          for (final project in s.projects)
            for (final section in project.sections) ...section.sessions,
          for (final work in s.workSessions) work.toShell(),
        ]);
        var count = 0;
        for (final section in sections) {
          for (final row in section.rows) {
            // 摆在眼前的那条不算未读：计数跟行尾那颗点同一口径。
            if (showsTurnDot(row.session) &&
                !s.isSessionVisible(row.session.id)) {
              count++;
            }
          }
        }
        return count;
      }),
    );

    void toggle() => ref
        .read(shellControllerProvider.notifier)
        .setScope(active ? ShellScope.sessions : ShellScope.inbox);

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: DwoMetrics.shellListRowInset,
      ),
      child: SizedBox(
        height: DwoMetrics.shellWorkCaptionHeight,
        child: Padding(
          padding: const EdgeInsets.only(right: DwoMetrics.shellGutter),
          child: Row(
            // 跟「项目 / 会话」组头的 Row spacing 一样：标题区在动作按钮前留 4。
            spacing: DwoMetrics.shellListGap,
            children: [
              // 标题 + count 是同一个点击区：右端跟「会话」组头的标题一样停在
              // 动作按钮前，不会因为 count 占了一格就短一截。
              Expanded(
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: DwoAction(
                    selected: active,
                    onPressed: toggle,
                    child: SizedBox(
                      height: DwoMetrics.shellRowHeight - 8,
                      child: Row(
                        children: [
                          // 标题跟「项目 / 会话」组头同一档：13.5 / w500，左端都在 16。
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  context.tr('收件箱'),
                                  style: DwoText.shellSectionHeader.copyWith(
                                    color: dwo.textPrimary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          // count 也占 24 的槽，中心才跟下面的「排列方式」压在同一条线上。
                          SizedBox(
                            width: DwoMetrics.shellRowButton,
                            height: DwoMetrics.shellRowButton,
                            child: count == 0
                                ? null
                                : Center(
                                    child: Container(
                                      width: DwoMetrics.shellInboxCountSize,
                                      height: DwoMetrics.shellInboxCountSize,
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        color: dwo.accent.withValues(
                                          alpha: .14,
                                        ),
                                        shape: BoxShape.circle,
                                      ),
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(
                                          count > 99 ? '99+' : '$count',
                                          semanticsLabel:
                                              "${context.tr('未读')} $count",
                                          style: DwoText.shellRow.copyWith(
                                            fontSize: DwoMetrics
                                                .shellInboxCountFontSize,
                                            fontWeight: FontWeight.w600,
                                            letterSpacing: 0,
                                            color: dwo.accent,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Stack(
                clipBehavior: Clip.none,
                children: [
                  // 右侧图标和左侧标题执行同一个动作，只保留一个读屏和键盘入口。
                  ExcludeFocus(
                    child: ExcludeSemantics(
                      child: SquareIconButton(
                        semanticLabel: context.tr('收件箱'),
                        icon: FLucideIcons.inbox,
                        size: DwoMetrics.shellRowButton,
                        iconSize: DwoMetrics.shellRowIcon,
                        radius: DwoMetrics.shellSmallButtonRadius,
                        color: active ? dwo.accent : dwo.textPrimary,
                        onPressed: toggle,
                      ),
                    ),
                  ),
                  if (count > 0)
                    Positioned(
                      top: 0,
                      right: 0,
                      child: IgnorePointer(
                        child: Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: dwo.accent,
                            shape: BoxShape.circle,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 置顶会话直接接在收件箱下方。手机上限制可见高度，剩余条目可滚动。
class _PinnedSessions extends ConsumerWidget {
  const _PinnedSessions({this.maxHeight});

  final double? maxHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pinned = ref.watch(
      shellControllerProvider.select((s) => s.pinnedSessions),
    );
    if (pinned.isEmpty) return const SizedBox.shrink();
    final list = Padding(
      padding: const EdgeInsets.only(top: DwoMetrics.shellListGap),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (index, session) in pinned.indexed) ...[
            if (index > 0) const SizedBox(height: DwoMetrics.shellListGap),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: DwoMetrics.shellListRowInset,
              ),
              child: _PinnedRow(
                key: ValueKey('pinned-session-${session.id}'),
                session: session,
              ),
            ),
          ],
        ],
      ),
    );
    final limit = maxHeight;
    if (limit == null) return list;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: limit),
      child: dwoScrollView(primary: false, child: list),
    );
  }
}

/// 鼠标悬浮或键盘聚焦在行内时，显示行尾操作和高亮底色。
class _HoverRegion extends StatefulWidget {
  const _HoverRegion({required this.builder});

  final Widget Function(BuildContext context, bool hovered) builder;

  @override
  State<_HoverRegion> createState() => _HoverRegionState();
}

class _HoverRegionState extends State<_HoverRegion> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.click,
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: Focus(
      canRequestFocus: false,
      includeSemantics: false,
      onFocusChange: (value) => setState(() => _focused = value),
      child: widget.builder(context, _hovered || _focused),
    ),
  );
}

/// 置顶行左侧那颗实心 pin：点它取消置顶。
///
/// 置顶只在这一处表达；下面列表里的行尾统一只画三个点。
class _PinnedRowPin extends ConsumerWidget {
  const _PinnedRowPin({required this.sessionId});

  final String sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) => RowAction(
    semanticLabel: DwoL10n.of(context).pinAction(true),
    icon: FLucideIcons.pin,
    iconSize: 17,
    rotation: math.pi / 4,
    color: context.dwo.textSecondary,
    onPressed: () => ref
        .read(shellControllerProvider.notifier)
        .togglePinnedSession(sessionId),
  );
}

/// 会话行尾的三个点：和右键同一张菜单，锚点贴着按钮右缘。
class _SessionMenuAction extends ConsumerStatefulWidget {
  const _SessionMenuAction({required this.sessionId});

  final String sessionId;

  @override
  ConsumerState<_SessionMenuAction> createState() => _SessionMenuActionState();
}

class _SessionMenuActionState extends ConsumerState<_SessionMenuAction> {
  final _anchorKey = GlobalKey();

  void _open() {
    final box = _anchorKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    ref
        .read(shellControllerProvider.notifier)
        .openSessionMenu(
          widget.sessionId,
          rect,
          alignEnd: true,
          alignRight: rect.right,
        );
  }

  @override
  Widget build(BuildContext context) => RowAction(
    key: _anchorKey,
    semanticLabel: context.tr('更多操作'),
    icon: FLucideIcons.ellipsis,
    color: context.dwo.textSecondary,
    onPressed: _open,
  );
}

/// 一条置顶会话：`pin + 标题 + 状态 + ⋯`。
///
/// pin 放在标题左边（点它取消置顶）：标题因此跟下面项目里的会话标题
/// 对齐；行尾只留状态 / `⋯`，不再画 pin。
/// 点行打开会话；右键和行尾 `⋯` 都能开同一张会话菜单（`SessionMenuPopup`）。
class _PinnedRow extends ConsumerStatefulWidget {
  const _PinnedRow({super.key, required this.session});

  final ShellSession session;

  @override
  ConsumerState<_PinnedRow> createState() => _PinnedRowState();
}

class _PinnedRowState extends ConsumerState<_PinnedRow> {
  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final session = widget.session;
    final selected = ref.watch(
      shellControllerProvider.select((s) => s.selectedSessionId == session.id),
    );
    // 正摆在眼前（活动 Tab / 分屏窗格）的会话不点亮未读点。
    final onScreen = ref.watch(
      shellControllerProvider.select((s) => s.isSessionVisible(session.id)),
    );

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
                ? dwo.selectedShadow.color
                : const Color(0x00000000),
            blurRadius: dwo.selectedShadow.blurRadius,
            offset: dwo.selectedShadow.offset,
            child: Container(
              height: DwoMetrics.shellRowHeight,
              // 跟项目 / 会话行同一套左边距：4 + 24 的 pin 槽 + 4 的间距，
              // 标题落在 40，跟项目名、会话标题对齐。
              padding: const EdgeInsets.only(
                left: 4,
                right: DwoMetrics.shellGutter,
              ),
              decoration: BoxDecoration(
                color: selected ? dwo.selected : (hovered ? dwo.hover : null),
                borderRadius: BorderRadius.circular(DwoMetrics.shellRowRadius),
              ),
              child: Row(
                spacing: DwoMetrics.shellListGap,
                children: [
                  _PinnedRowPin(sessionId: session.id),
                  Expanded(
                    child: Text(
                      session.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.shellSessionTitle.copyWith(
                        color: dwo.textPrimary,
                      ),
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
