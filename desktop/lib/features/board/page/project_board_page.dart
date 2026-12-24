import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_scroll_page.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../shell/model/shell_models.dart';
import '../../shell/state/shell_controller.dart';
import '../widget/board_kanban.dart';
import '../widget/board_rules.dart';
import '../widget/board_sessions.dart';

/// 项目看板页：看板 / 会话 / 规则。
///
/// **一张 Tab**（`ShellTabKind.board`）：侧栏项目行中间那颗 `square-kanban`
/// 开的就是它（见 `ShellController.openBoard`），Tab 上记着是哪个项目
/// （`ShellTab.projectId`），工作区把 [project] 传进来。
///
/// 一页三屏，由页内导航切（`ShellState.boardSection`）：看板 / 会话 / 规则；
/// 最右那颗 `规划任务` 带 `↗`，它**不属于这一页** —— 点它跳去壳层
/// 已有的规划任务页。
///
/// 页面骨架三屏共用：页头 → 页内导航 → 这一屏的内容。
class ProjectBoardPage extends ConsumerWidget {
  const ProjectBoardPage({super.key, required this.project});

  final ShellProject project;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(shellControllerProvider.notifier);
    final section = ref.watch(
      shellControllerProvider.select((state) => state.boardSection),
    );

    // 三屏共用页头和页内导航；看板 Tab 通过标签栏关闭。
    final head = <Widget>[
      _Head(project: project, section: section),
      const SizedBox(height: DwoMetrics.boardNavTopGap),
      _Nav(
        section: section,
        onSelected: controller.selectBoardSection,
        // `规划任务` 那颗：跳去壳层已有的任务页（`↗` 就是「跳到别处」的意思）。
        onSchedule: () => controller.toggleNav(ShellNav.tasks),
      ),
      const SizedBox(height: DwoMetrics.boardBodyTopGap),
    ];

    return DwoScrollPage(
      slivers: [
        dwoSliverBox(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: head,
          ),
        ),
        switch (section) {
          ShellBoardSection.board => BoardKanban.sliver(project: project),
          ShellBoardSection.sessions => BoardSessions(
            project: project,
            asSliver: true,
          ),
          ShellBoardSection.rules => dwoSliverBox(BoardRules(project: project)),
        },
      ],
    );
  }
}

/// 页头：左边这一屏的标题，右边那颗动作。
///
/// 标题四屏各不一样：看板那屏是**项目名**（等宽 26/700）、会话 / 规则两屏是
/// 中文标题（26/700）。
class _Head extends ConsumerWidget {
  const _Head({required this.project, required this.section});

  final ShellProject project;
  final ShellBoardSection section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final controller = ref.read(shellControllerProvider.notifier);
    final first = project.sections.firstOrNull;

    final title = switch (section) {
      ShellBoardSection.board => Text(
        project.name,
        style: DwoText.detailTitleMono.copyWith(color: dwo.textPrimary),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      ShellBoardSection.sessions => Text(
        context.tr('会话'),
        style: DwoText.detailTitle.copyWith(color: dwo.textPrimary),
      ),
      ShellBoardSection.rules => Text(
        context.tr('规则'),
        style: DwoText.detailTitle.copyWith(color: dwo.textPrimary),
      ),
    };

    final action = switch (section) {
      // 看板那屏那颗 `+ 新建 ▾`：菜单里两个口子（会话 / 分区）。
      ShellBoardSection.board => _NewMenu(project: project),
      ShellBoardSection.sessions => BoardAction(
        label: context.tr('新建会话'),
        icon: FLucideIcons.messageSquarePlus,
        onPressed: first == null
            ? null
            : () => controller.newSessionInSection(
                projectId: project.id,
                sectionId: first.id,
              ),
      ),
      // 规则那屏稿子里没有动作按钮（正文右上角那颗 `编辑` 在小节头里）。
      ShellBoardSection.rules => const SizedBox.shrink(),
    };

    return Row(
      spacing: DwoMetrics.sectionHeadGap,
      children: [
        Expanded(child: title),
        action,
      ],
    );
  }
}

/// 页头上那种 32 高的玻璃底按钮（`+ 新建` / `新建会话`）。
class BoardAction extends StatefulWidget {
  const BoardAction({
    super.key,
    required this.label,
    required this.icon,
    this.caret = false,
    this.onPressed,
  });

  final String label;
  final IconData icon;

  /// 后面跟不跟那颗小箭头（只有看板那屏的 `新建` 要弹菜单）。
  final bool caret;

  final VoidCallback? onPressed;

  @override
  State<BoardAction> createState() => _BoardActionState();
}

class _BoardActionState extends State<BoardAction> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final enabled = widget.onPressed != null;

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        // hover / 不可用都只走透明度（和 `DwoButton` 那颗玻璃底小按钮一个路子）：
        // 底就是 `$glass-track`，再叠一层 hover 会跟它混成另一种灰。
        child: AnimatedOpacity(
          duration: const Duration(milliseconds: 90),
          opacity: enabled ? (_hovered ? 0.88 : 1) : 0.5,
          child: Container(
            height: DwoMetrics.boardActionHeight,
            padding: DwoMetrics.boardActionPadding,
            decoration: BoxDecoration(
              color: dwo.glassTrack,
              borderRadius: BorderRadius.circular(DwoMetrics.boardActionRadius),
            ),
            child: Row(
              spacing: DwoMetrics.boardActionGap,
              children: [
                Icon(
                  widget.icon,
                  size: DwoMetrics.boardActionIcon,
                  color: enabled ? dwo.textPrimary : dwo.textDisabled,
                ),
                Text(
                  widget.label,
                  style: DwoText.buttonSmall.copyWith(
                    color: enabled ? dwo.textPrimary : dwo.textDisabled,
                  ),
                ),
                if (widget.caret)
                  Icon(
                    FLucideIcons.chevronDown,
                    size: DwoMetrics.boardActionCaret,
                    color: dwo.textSecondary,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 看板页头那颗 `+ 新建 ▾`：点一下在它**下面**弹一个小菜单。
class _NewMenu extends ConsumerStatefulWidget {
  const _NewMenu({required this.project});

  final ShellProject project;

  @override
  ConsumerState<_NewMenu> createState() => _NewMenuState();
}

class _NewMenuState extends ConsumerState<_NewMenu>
    with SingleTickerProviderStateMixin {
  final _link = LayerLink();
  late final DwoAnimatedPopupEntry _popup = DwoAnimatedPopupEntry(vsync: this);

  @override
  void dispose() {
    _popup.dispose();
    super.dispose();
  }

  void _close() {
    _popup.hide();
    if (mounted) setState(() {});
  }

  void _toggle() {
    if (_popup.isOpen) {
      _close();
      return;
    }
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;

    _popup.show(
      overlay,
      (context) => Stack(
        children: [
          // 点别处先吃掉这一次点击再收起（标准菜单行为）。
          Positioned.fill(
            child: IgnorePointer(
              ignoring: !_popup.isOpen,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _close,
              ),
            ),
          ),
          CompositedTransformFollower(
            link: _link,
            targetAnchor: Alignment.bottomRight,
            followerAnchor: Alignment.topRight,
            offset: const Offset(0, 6),
            child: DwoPopupTransition(
              animation: _popup.animation,
              slideOffset: const Offset(0, -6),
              child: DwoPopupPanel(
                width: DwoMetrics.menuWidth,
                child: DwoPopupGroup(
                  children: [
                    DwoPopupItem(
                      title: context.tr('新建会话'),
                      leading: FLucideIcons.messageSquarePlus,
                      onPressed: () {
                        _close();
                        _newSession();
                      },
                    ),
                    DwoPopupItem(
                      title: context.tr('新建分区'),
                      leading: FLucideIcons.folderPlus,
                      onPressed: () {
                        _close();
                        _newSection();
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
    setState(() {});
  }

  /// 「新建会话」落在项目第一个分区（列尾那颗 `+ 新建会话` 才是「就在这一列里
  /// 建」；页头这颗是「随便给我开一条」）。
  void _newSession() {
    final first = widget.project.sections.firstOrNull;
    if (first == null) return;
    ref
        .read(shellControllerProvider.notifier)
        .newSessionInSection(projectId: widget.project.id, sectionId: first.id);
  }

  /// 「新建分区」：弹层按 hero 里那个项目落位（`NewSectionDialog` 就是从
  /// `newSessionProjectProvider` 取的），所以先把 hero 切到这个项目 ——
  /// `selectNewSessionProject` 会把分区一起带到它名下。
  void _newSection() {
    final controller = ref.read(shellControllerProvider.notifier);
    controller.selectNewSessionProject(widget.project.name);
    controller.openDialog(ShellDialog.newSection);
  }

  @override
  Widget build(BuildContext context) => CompositedTransformTarget(
    link: _link,
    child: BoardAction(
      label: context.tr('新建'),
      icon: FLucideIcons.plus,
      caret: true,
      onPressed: _toggle,
    ),
  );
}

/// 页内导航那一排（`看板 / 会话 / 规则 / 规划任务`）。
class _Nav extends StatelessWidget {
  const _Nav({
    required this.section,
    required this.onSelected,
    required this.onSchedule,
  });

  final ShellBoardSection section;
  final ValueChanged<ShellBoardSection> onSelected;
  final VoidCallback onSchedule;

  @override
  Widget build(BuildContext context) => Row(
    spacing: DwoMetrics.boardNavItemGap,
    children: [
      for (final (item, icon, label) in const [
        (ShellBoardSection.board, FLucideIcons.columns3, '看板'),
        (ShellBoardSection.sessions, FLucideIcons.messageSquare, '会话'),
        (ShellBoardSection.rules, FLucideIcons.fileText, '规则'),
      ])
        _NavItem(
          label: context.tr(label),
          icon: icon,
          active: item == section,
          onPressed: () => onSelected(item),
        ),
      _NavItem(
        label: context.tr('规划任务'),
        icon: FLucideIcons.zap,
        out: true,
        active: false,
        onPressed: onSchedule,
      ),
    ],
  );
}

class _NavItem extends StatefulWidget {
  const _NavItem({
    required this.label,
    required this.icon,
    required this.active,
    required this.onPressed,
    this.out = false,
  });

  final String label;
  final IconData icon;
  final bool active;

  /// 后面跟不跟那颗 `↗`（只有 `规划任务`）。
  final bool out;

  final VoidCallback onPressed;

  @override
  State<_NavItem> createState() => _NavItemState();
}

class _NavItemState extends State<_NavItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final foreground = widget.active ? dwo.textPrimary : dwo.textSecondary;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: Container(
          height: DwoMetrics.boardNavHeight,
          padding: DwoMetrics.boardNavPadding,
          decoration: BoxDecoration(
            // 选中那颗是**没有轨道的裸胶囊**：底色单独一个 token
            // （`boardNavSelected`）—— 亮色下 `$selected` 在近白的面上看不出形状。
            color: widget.active
                ? dwo.boardNavSelected
                : (_hovered ? dwo.hover : null),
            borderRadius: BorderRadius.circular(DwoMetrics.boardNavRadius),
          ),
          child: Row(
            spacing: DwoMetrics.boardNavIconGap,
            children: [
              Icon(
                widget.icon,
                size: DwoMetrics.boardNavIcon,
                color: foreground,
              ),
              Text(
                widget.label,
                style:
                    (widget.active
                            ? DwoText.boardNavLabelActive
                            : DwoText.boardNavLabel)
                        .copyWith(color: foreground),
              ),
              if (widget.out)
                Icon(
                  FLucideIcons.arrowUpRight,
                  size: DwoMetrics.boardNavOut,
                  color: foreground,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
