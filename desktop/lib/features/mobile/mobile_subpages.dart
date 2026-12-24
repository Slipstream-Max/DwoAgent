import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../daemon/daemon_connection.dart';
import '../../design/components/dwo_dialog.dart';
import '../../design/components/dwo_scroll_fade.dart';
import '../../design/components/dwo_step_spinner.dart';
import '../../design/components/dwo_surface.dart';
import '../../design/components/dwo_switch.dart';
import '../../design/components/dwo_scroll_behavior.dart';
import '../../design/dwo_theme.dart';
import '../../design/tokens/dwo_metrics.dart';
import '../../design/tokens/dwo_typography.dart';
import '../../l10n/dwo_l10n.dart';
import '../board/widget/board_rules.dart';
import '../board/widget/board_sessions.dart';
import '../channels/dialog/channel_bind_widgets.dart';
import '../channels/page/channels_page.dart';
import '../channels/state/channels_controller.dart';
import '../settings/state/management_state.dart';
import '../shell/model/shell_models.dart';
import '../shell/state/inbox_buckets.dart';
import '../shell/state/shell_controller.dart';
import '../shell/widget/shell_sidebar.dart' show showsTurnDot;
import '../tasks/dialog/task_dialog.dart';
import '../tasks/model/task_models.dart';
import '../tasks/model/task_schedule.dart';
import '../tasks/state/tasks_controller.dart';
import '../tasks/widget/task_widgets.dart';
import '../tools/dialog/skill_detail_dialog.dart';
import '../tools/model/tools_models.dart';
import '../tools/state/hooks_controller.dart';
import '../tools/state/tools_controller.dart';
import '../tools/widget/customization_hooks_tab.dart';
import '../tools/widget/customization_prompts_tab.dart';
import 'mobile_sheets.dart';
import 'mobile_tokens.dart';

/// Shared header for remote settings and their shortcut destinations.
class MobileSubpageHeader extends ConsumerWidget {
  const MobileSubpageHeader({
    super.key,
    required this.title,
    this.trailing,
    this.showHost = false,
  });

  final String title;
  final Widget? trailing;
  final bool showHost;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final computer = showHost
        ? ref.watch(
            daemonControllerProvider.select((s) => s.connection?.profile.name),
          )
        : null;
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: computer == null ? 54 : 63),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: Row(
          spacing: 10,
          children: [
            if (Navigator.canPop(context))
              MobileCircleButton(
                icon: FLucideIcons.chevronLeft,
                tooltip: context.tr('返回'),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.pageTitleLarge.copyWith(
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                      color: dwo.textPrimary,
                    ),
                  ),
                  if (computer != null)
                    Row(
                      spacing: 5,
                      children: [
                        Icon(
                          FLucideIcons.monitor,
                          size: 12,
                          color: dwo.textSecondary,
                        ),
                        Flexible(
                          child: Text(
                            computer,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DwoText.hint.copyWith(
                              color: dwo.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

/// Unified mobile full-screen subpage scaffold with a compact top bar.
class MobileSubpageScaffold extends ConsumerWidget {
  const MobileSubpageScaffold({
    super.key,
    required this.title,
    this.trailing,
    this.showHost = false,
    required this.body,
  });

  final String title;
  final Widget? trailing;
  final bool showHost;
  final Widget body;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final hasDialog = ref.watch(
      shellControllerProvider.select((s) => s.dialog != null),
    );
    return PopScope(
      canPop: !hasDialog,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && hasDialog) {
          ref.read(shellControllerProvider.notifier).closeDialog();
        }
      },
      child: Scaffold(
        backgroundColor: dwo.surface,
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              MobileSubpageHeader(
                title: title,
                trailing: trailing,
                showHost: showHost,
              ),
              Expanded(child: body),
            ],
          ),
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// 1. Mobile Project Board (Board 03 · Screen 07)
//    Single-column swipeable Kanban PageView (86% viewportFraction) + Sessions + Rules
// ═════════════════════════════════════════════════════════════════════════════

class MobileBoardPage extends ConsumerStatefulWidget {
  const MobileBoardPage({
    super.key,
    required this.projectId,
    this.onSessionOpened,
  });

  final String projectId;
  final VoidCallback? onSessionOpened;

  @override
  ConsumerState<MobileBoardPage> createState() => _MobileBoardPageState();
}

class _MobileBoardPageState extends ConsumerState<MobileBoardPage> {
  final _pageController = PageController(viewportFraction: 0.86);
  ShellBoardSection _section = ShellBoardSection.board;
  int _activeColumn = 0;

  void _sessionOpened() {
    if (!mounted) return;
    Navigator.of(context).pop();
    widget.onSessionOpened?.call();
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _openCreateMenu(ShellProject project) {
    final controller = ref.read(shellControllerProvider.notifier);
    showMobileBottomSheet<void>(
      context: context,
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MobileSheetHeader(title: project.name),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
            child: Column(
              spacing: 8,
              children: [
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  leading: Icon(
                    FLucideIcons.messageSquarePlus,
                    size: 19,
                    color: context.dwo.accent,
                  ),
                  title: Text(context.tr('新建会话')),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    final targetSection = project.sections.isNotEmpty
                        ? project.sections[_activeColumn.clamp(
                            0,
                            project.sections.length - 1,
                          )]
                        : null;
                    if (targetSection != null) {
                      controller.newSessionInSection(
                        projectId: project.id,
                        sectionId: targetSection.id,
                      );
                    } else {
                      controller.selectNewSessionProject(project.name);
                      controller.addTab();
                    }
                    _sessionOpened();
                  },
                ),
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  leading: Icon(
                    FLucideIcons.folderPlus,
                    size: 19,
                    color: context.dwo.textPrimary,
                  ),
                  title: Text(context.tr('新建分区')),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    controller.selectNewSessionProject(project.name);
                    controller.openDialog(ShellDialog.newSection);
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final project = ref.watch(
      shellControllerProvider.select(
        (s) => s.projects.where((p) => p.id == widget.projectId).firstOrNull,
      ),
    );
    if (project == null) {
      return MobileSubpageScaffold(
        title: context.tr('项目'),
        body: Center(
          child: Text(
            context.tr('项目不存在或已被删除'),
            style: DwoText.body.copyWith(color: dwo.textSecondary),
          ),
        ),
      );
    }

    return MobileSubpageScaffold(
      title: project.name,
      trailing: Material(
        color: dwo.rowFill,
        borderRadius: BorderRadius.circular(999),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openCreateMenu(project),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 4,
              children: [
                Icon(FLucideIcons.plus, size: 15, color: dwo.textPrimary),
                Text(
                  context.tr('新建'),
                  style: DwoText.rowTitle.copyWith(
                    fontSize: 13,
                    color: dwo.textPrimary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Section switch pills: Board / Sessions / Rules
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: Row(
              spacing: 8,
              children: [
                for (final (tab, icon, label) in const [
                  (ShellBoardSection.board, FLucideIcons.columns3, '看板'),
                  (
                    ShellBoardSection.sessions,
                    FLucideIcons.messageSquare,
                    '会话',
                  ),
                  (ShellBoardSection.rules, FLucideIcons.fileText, '规则'),
                ])
                  _MobilePillTab(
                    icon: icon,
                    label: context.tr(label),
                    active: _section == tab,
                    onTap: () => setState(() => _section = tab),
                  ),
              ],
            ),
          ),
          Expanded(
            // 分区切换胶囊下面才开始渐隐：吸顶的胶囊条不跟着淡。
            child: DwoScrollFade(
              fadeColor: dwo.surface,
              edgeFade: DwoMetrics.mobileListEdgeFade,
              child: switch (_section) {
                ShellBoardSection.board => _buildKanban(project),
                ShellBoardSection.sessions => dwoScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  child: BoardSessions(
                    project: project,
                    onSessionOpened: _sessionOpened,
                  ),
                ),
                ShellBoardSection.rules => dwoScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  child: BoardRules(project: project),
                ),
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildKanban(ShellProject project) {
    final dwo = context.dwo;
    final sections = project.sections;
    if (sections.isEmpty) {
      return Center(
        child: Text(
          context.tr('这个项目还没有分区'),
          style: DwoText.body.copyWith(color: dwo.textSecondary),
        ),
      );
    }
    final activeIdx = _activeColumn.clamp(0, sections.length - 1);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Horizontal column jumper chips
        SizedBox(
          height: 36,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: sections.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (context, index) {
              final sec = sections[index];
              final selected = index == activeIdx;
              return GestureDetector(
                onTap: () {
                  setState(() => _activeColumn = index);
                  if (_pageController.hasClients) {
                    _pageController.animateToPage(
                      index,
                      duration: const Duration(milliseconds: 240),
                      curve: Curves.easeOutCubic,
                    );
                  }
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11),
                  decoration: BoxDecoration(
                    color: selected
                        ? sec.color.withValues(
                            alpha: context.isDark ? 0.22 : 0.16,
                          )
                        : dwo.rowFill,
                    borderRadius: BorderRadius.circular(999),
                    border: selected
                        ? Border.all(color: sec.color.withValues(alpha: 0.45))
                        : null,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 6,
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: sec.color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      Text(
                        '${context.tr(sec.name)} ${sec.count}',
                        style: DwoText.hint.copyWith(
                          fontSize: 12.5,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: selected ? dwo.textPrimary : dwo.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 12),
        // 86%-width single-column focus PageView with peeking next column
        Expanded(
          child: PageView.builder(
            controller: _pageController,
            padEnds: false,
            itemCount: sections.length,
            onPageChanged: (index) => setState(() => _activeColumn = index),
            itemBuilder: (context, index) {
              final section = sections[index];
              return Padding(
                padding: EdgeInsets.only(
                  left: index == 0 ? 16 : 6,
                  right: index == sections.length - 1 ? 16 : 6,
                  bottom: 16,
                ),
                child: _MobileKanbanColumn(
                  project: project,
                  section: section,
                  onSessionOpened: _sessionOpened,
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _MobileKanbanColumn extends ConsumerWidget {
  const _MobileKanbanColumn({
    required this.project,
    required this.section,
    required this.onSessionOpened,
  });

  final ShellProject project;
  final ShellSection section;
  final VoidCallback onSessionOpened;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final controller = ref.read(shellControllerProvider.notifier);
    final tint = section.color.withValues(alpha: context.isDark ? 0.08 : 0.11);

    return Container(
      decoration: BoxDecoration(
        color: Color.alphaBlend(tint, dwo.surface),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: section.color.withValues(alpha: context.isDark ? 0.22 : 0.28),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 10, 8),
            child: Row(
              spacing: 8,
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    color: section.color,
                    shape: BoxShape.circle,
                  ),
                ),
                Expanded(
                  child: Row(
                    spacing: 6,
                    children: [
                      Flexible(
                        child: Text(
                          context.tr(section.name),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.rowTitle.copyWith(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: dwo.textPrimary,
                          ),
                        ),
                      ),
                      Text(
                        '${section.count}',
                        style: DwoText.hint.copyWith(color: dwo.textSecondary),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: context.tr('编辑分区'),
                  onPressed: () => controller.editSection(section.id),
                  style: IconButton.styleFrom(
                    minimumSize: const Size.square(30),
                    padding: EdgeInsets.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: Icon(
                    FLucideIcons.pencil,
                    size: 14.5,
                    color: dwo.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(10, 2, 10, 10),
              children: [
                for (final session in section.sessions) ...[
                  _KanbanSessionCard(
                    project: project,
                    session: session,
                    onSessionOpened: onSessionOpened,
                    onTap: () {
                      controller.openSession(session);
                      onSessionOpened();
                    },
                    onLongPress: () => showMobileSessionActionsSheet(
                      context,
                      sessionId: session.id,
                      moveProjectId: project.id,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                Material(
                  color: dwo.surface.withValues(
                    alpha: context.isDark ? 0.45 : 0.72,
                  ),
                  borderRadius: BorderRadius.circular(12),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () {
                      controller.newSessionInSection(
                        projectId: project.id,
                        sectionId: section.id,
                      );
                      onSessionOpened();
                    },
                    child: Container(
                      height: 40,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: dwo.borderSoft),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        spacing: 6,
                        children: [
                          Icon(
                            FLucideIcons.plus,
                            size: 15,
                            color: dwo.textSecondary,
                          ),
                          Text(
                            context.tr('新建会话'),
                            style: DwoText.bodySmall.copyWith(
                              color: dwo.textSecondary,
                              fontWeight: FontWeight.w500,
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
        ],
      ),
    );
  }
}

class _KanbanSessionCard extends ConsumerWidget {
  const _KanbanSessionCard({
    required this.project,
    required this.session,
    required this.onSessionOpened,
    required this.onTap,
    required this.onLongPress,
  });

  final ShellProject project;
  final ShellSession session;
  final VoidCallback onSessionOpened;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final controller = ref.read(shellControllerProvider.notifier);
    final unread = showsTurnDot(session);
    final time = session.running
        ? context.tr(session.compacting ? '正在压缩上下文' : '工作中')
        : session.finishedAgo != null
        ? inboxTimeLabel(session.finishedAgo!)
        : null;

    return Material(
      color: dwo.surface,
      borderRadius: BorderRadius.circular(13),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: dwo.borderSoft),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 7,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 8,
                children: [
                  Expanded(
                    child: Text(
                      session.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.rowTitle.copyWith(
                        fontSize: 14,
                        color: dwo.textPrimary,
                      ),
                    ),
                  ),
                  if (session.running)
                    DwoStepSpinner(size: 15, color: dwo.accent)
                  else if (unread)
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: session.turnResult == ShellTurnResult.failed
                              ? dwo.danger
                              : dwo.accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                ],
              ),
              if (session.children.isNotEmpty)
                GestureDetector(
                  onTap: () => controller.toggleBoardSession(session.id),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: dwo.badgeDefaultFill,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 5,
                      children: [
                        Icon(FLucideIcons.bot, size: 12.5, color: dwo.accent),
                        Text(
                          '${session.children.length} agent',
                          style: DwoText.hint.copyWith(
                            fontSize: 11.5,
                            color: dwo.accent,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        Icon(
                          session.boardExpanded
                              ? FLucideIcons.chevronUp
                              : FLucideIcons.chevronDown,
                          size: 12,
                          color: dwo.accent,
                        ),
                      ],
                    ),
                  ),
                ),
              if (session.boardExpanded && session.children.isNotEmpty)
                Column(
                  children: [
                    for (final child in session.children)
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: () {
                          controller.openSession(child);
                          onSessionOpened();
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 5,
                          ),
                          child: Row(
                            spacing: 6,
                            children: [
                              Icon(
                                FLucideIcons.bot,
                                size: 13,
                                color: dwo.textSecondary,
                              ),
                              Expanded(
                                child: Text(
                                  child.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: DwoText.hint.copyWith(
                                    color: dwo.textPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              if (time != null)
                Text(
                  time,
                  style: DwoText.hint.copyWith(
                    fontSize: 12,
                    color: dwo.textSecondary,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MobilePillTab extends StatelessWidget {
  const _MobilePillTab({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final fg = active ? dwo.textPrimary : dwo.textSecondary;
    return Material(
      color: active ? dwo.boardNavSelected : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 5,
            children: [
              Icon(icon, size: 14.5, color: fg),
              Text(
                label,
                style: DwoText.rowTitle.copyWith(
                  fontSize: 13.5,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// 2. Mobile Scheduled Tasks (Board 03 · Screen 08)
// ═════════════════════════════════════════════════════════════════════════════

class MobileTasksPage extends ConsumerWidget {
  const MobileTasksPage({super.key, this.onSessionOpened});

  final VoidCallback? onSessionOpened;

  void _pickProject(
    BuildContext context,
    WidgetRef ref,
    List<TaskProject> projects,
    String? currentId,
  ) {
    final controller = ref.read(tasksControllerProvider.notifier);
    showMobileBottomSheet<void>(
      context: context,
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MobileSheetHeader(title: context.tr('筛选项目')),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 18),
              children: [
                ListTile(
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  title: Text(context.tr('全部项目')),
                  trailing: currentId == null
                      ? Icon(FLucideIcons.check, color: context.dwo.accent)
                      : null,
                  onTap: () {
                    controller.setProject(null);
                    Navigator.of(sheetContext).pop();
                  },
                ),
                for (final project in projects)
                  ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    title: Text(project.name),
                    trailing: currentId == project.id
                        ? Icon(FLucideIcons.check, color: context.dwo.accent)
                        : null,
                    onTap: () {
                      controller.setProject(project.id);
                      Navigator.of(sheetContext).pop();
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final state = ref.watch(tasksControllerProvider);
    final now = ref.watch(tasksNowProvider);
    final controller = ref.read(tasksControllerProvider.notifier);
    final status = ref.watch(managementStatusProvider('tasks'));
    final canAdd =
        ref.watch(managementSupportsProvider('schedule.add')) && !status.busy;
    final canRun =
        ref.watch(managementSupportsProvider('schedule.run')) && !status.busy;
    final canPause = ref.watch(managementSupportsProvider('schedule.set'));
    final canResume = ref.watch(managementSupportsProvider('schedule.set'));

    final projectLabel = state.projectId == null
        ? context.tr('全部项目')
        : state.projects
                  .where((p) => p.id == state.projectId)
                  .firstOrNull
                  ?.name ??
              context.tr('全部项目');

    return MobileSubpageScaffold(
      title: context.tr('规划任务'),
      showHost: true,
      trailing: MobileCircleButton(
        icon: FLucideIcons.plus,
        tooltip: context.tr('新建任务'),
        size: 36,
        onPressed: canAdd ? controller.startCreate : null,
      ),
      body: TaskDialogHost(
        child: DwoScrollFade(
          fadeColor: dwo.surface,
          edgeFade: DwoMetrics.mobileListEdgeFade,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            children: [
                    // Filter chips + project filter
                    Row(
                      children: [
                        Expanded(
                          child: dwoScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              spacing: 6,
                              children: [
                                for (final tab in TaskTab.values)
                                  GestureDetector(
                                    onTap: () => controller.setTab(tab),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 11,
                                        vertical: 6,
                                      ),
                                      decoration: BoxDecoration(
                                        color: state.tab == tab
                                            ? dwo.selected
                                            : dwo.rowFill,
                                        borderRadius: BorderRadius.circular(10),
                                        border: state.tab == tab
                                            ? Border.all(color: dwo.border)
                                            : null,
                                      ),
                                      child: Text(
                                        '${context.tr(tab.label)} ${state.countOf(tab)}',
                                        style: DwoText.hint.copyWith(
                                          fontSize: 12.5,
                                          fontWeight: state.tab == tab
                                              ? FontWeight.w600
                                              : FontWeight.w500,
                                          color: state.tab == tab
                                              ? dwo.textPrimary
                                              : dwo.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        GestureDetector(
                          onTap: () => _pickProject(
                            context,
                            ref,
                            state.projects,
                            state.projectId,
                          ),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: dwo.rowFill,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 4,
                              children: [
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: MediaQuery.sizeOf(context).width * 0.32,
                                  ),
                                  child: Text(
                                    projectLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: DwoText.hint.copyWith(
                                      fontSize: 12.5,
                                      color: dwo.textPrimary,
                                    ),
                                  ),
                                ),
                                Icon(
                                  FLucideIcons.chevronDown,
                                  size: 13,
                                  color: dwo.textSecondary,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    if (state.visibleJobs.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 28),
                        child: Center(
                          child: Text(
                            status.loading
                                ? context.tr('正在加载规划任务…')
                                : context.tr('没有匹配的任务'),
                            style: DwoText.body.copyWith(
                              color: dwo.textSecondary,
                            ),
                          ),
                        ),
                      )
                    else
                      for (final job in state.visibleJobs) ...[
                        _MobileTaskCard(
                          job: job,
                          now: now,
                          canRun: canRun,
                          canToggle:
                              job.canToggle &&
                              !status.busy &&
                              (job.enabled ? canPause : canResume),
                          onTap: () => controller.startEdit(job.key),
                          onRun: () => controller.runNow(job.key),
                          onToggle: (enabled) =>
                              controller.setEnabled(job.key, enabled),
                        ),
                        const SizedBox(height: 10),
                      ],
                    if (state.visibleRuns.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        context.tr('最近执行历史'),
                        style: DwoText.sectionHead.copyWith(
                          fontSize: 13.5,
                          color: dwo.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 10),
                      MobileCard(
                        padding: EdgeInsets.zero,
                        child: Column(
                          children: [
                            for (final (i, run)
                                in state.visibleRuns.indexed) ...[
                              if (i > 0)
                                const DwoDivider(indent: 14, endIndent: 14),
                              _MobileTaskRunRow(
                                run: run,
                                now: now,
                                onTap:
                                    run.sessionId == null ||
                                        run.sessionId!.isEmpty
                                    ? null
                                    : () {
                                        ref
                                            .read(
                                              shellControllerProvider.notifier,
                                            )
                                            .openSessionById(run.sessionId!);
                                        Navigator.of(context).pop();
                                        onSessionOpened?.call();
                                      },
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (state.hiddenRunCount > 0) ...[
                        const SizedBox(height: 10),
                        Center(
                          child: MobileSecondaryButton(
                            label: DwoL10n.of(context)
                                .loadMore(state.hiddenRunCount),
                            compact: true,
                            height: 36,
                            radius: 999,
                            onPressed: controller.loadMoreHistory,
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
    );
  }
}

class _MobileTaskCard extends StatelessWidget {
  const _MobileTaskCard({
    required this.job,
    required this.now,
    required this.canRun,
    required this.canToggle,
    required this.onTap,
    required this.onRun,
    required this.onToggle,
  });

  final TaskJob job;
  final DateTime now;
  final bool canRun;
  final bool canToggle;
  final VoidCallback onTap;
  final VoidCallback onRun;
  final ValueChanged<bool> onToggle;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final nextText = job.nextRunAt == null
        ? job.statusLabel
        : '${context.tr('下次')} ${taskRelativeLabel(now, job.nextRunAt!)}';

    return MobileCard(
      onTap: onTap,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          Row(
            spacing: 8,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: job.enabled ? dwo.accent : dwo.textDisabled,
                  shape: BoxShape.circle,
                ),
              ),
              Expanded(
                child: Text(
                  job.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.rowTitle.copyWith(
                    fontSize: 15,
                    color: dwo.textPrimary,
                  ),
                ),
              ),
              IconButton(
                tooltip: context.tr('立即运行'),
                onPressed: canRun ? onRun : null,
                style: IconButton.styleFrom(
                  minimumSize: const Size.square(30),
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: Icon(
                  FLucideIcons.play,
                  size: 15,
                  color: canRun ? dwo.textPrimary : dwo.textDisabled,
                ),
              ),
              DwoSwitch(
                value: job.enabled,
                size: DwoSwitchSize.compact,
                onChanged: canToggle ? onToggle : null,
              ),
            ],
          ),
          Text(
            job.projectLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DwoText.hint.copyWith(color: dwo.textSecondary),
          ),
          Row(
            spacing: 8,
            children: [
              Container(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * 0.46,
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: dwo.rowFill,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 4,
                  children: [
                    Icon(
                      FLucideIcons.clock3,
                      size: 12,
                      color: dwo.textSecondary,
                    ),
                    Flexible(
                      child: Text(
                        job.scheduleLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DwoText.hint.copyWith(
                          fontSize: 11.5,
                          color: dwo.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: Text(
                  nextText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.hint.copyWith(
                    fontSize: 12,
                    color: dwo.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MobileTaskRunRow extends StatelessWidget {
  const _MobileTaskRunRow({required this.run, required this.now, this.onTap});

  final TaskRun run;
  final DateTime now;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final color = taskRunColor(context, run.status);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(
          spacing: 10,
          children: [
            Icon(taskRunIcon(run.status), size: 16, color: color),
            Expanded(
              child: Text(
                run.job,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DwoText.bodySmall.copyWith(
                  color: dwo.textPrimary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            Flexible(
              child: Text(
                taskRunTimeLabel(now, run),
                maxLines: 2,
                textAlign: TextAlign.end,
                overflow: TextOverflow.ellipsis,
                style: DwoText.hint.copyWith(
                  fontSize: 12,
                  color: run.status.failed_ ? dwo.danger : dwo.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// 3. Mobile Channels (Board 03 · Screen 09)
// ═════════════════════════════════════════════════════════════════════════════

class MobileChannelsPage extends ConsumerWidget {
  const MobileChannelsPage({super.key});

  void _openBindDialog(BuildContext context, WidgetRef ref) {
    final kind = ref.read(channelsControllerProvider).selected?.kind;
    if (kind == null) return;
    showChannelBindDialog(context, kind);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MobileSubpageScaffold(
      title: context.tr('频道'),
      showHost: true,
      body: DwoScrollFade(
        fadeColor: context.dwo.surface,
        edgeFade: DwoMetrics.mobileListEdgeFade,
        child: ChannelsPage(
          showHeader: false,
          style: ChannelListStyle.rows,
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          onBind: () => _openBindDialog(context, ref),
        ),
      ),
    );
  }
}

// ═════════════════════════════════════════════════════════════════════════════
// 4. Mobile Customization (Skills / Prompts & Rules / Hooks)
// ═════════════════════════════════════════════════════════════════════════════

class MobileToolsPage extends ConsumerStatefulWidget {
  const MobileToolsPage({super.key});

  @override
  ConsumerState<MobileToolsPage> createState() => _MobileToolsPageState();
}

class _MobileToolsPageState extends ConsumerState<MobileToolsPage>
    with PromptEditing<MobileToolsPage> {
  CustomizationTab _tab = CustomizationTab.skills;
  late final TextEditingController _search;
  @override
  void initState() {
    super.initState();
    _search = TextEditingController(
      text: ref.read(toolsControllerProvider).query,
    );
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final state = ref.watch(toolsControllerProvider);
    final controller = ref.read(toolsControllerProvider.notifier);
    final hooksState = ref.watch(hooksControllerProvider);
    final hooksController = ref.read(hooksControllerProvider.notifier);
    if (_tab == CustomizationTab.prompts) watchPromptDrafts();

    final status = ref.watch(managementStatusProvider('tools'));
    final canInstall =
        (ref.watch(managementSupportsProvider('skill.add')) ||
            ref.watch(managementSupportsProvider('skill.ref.add'))) &&
        !status.busy;
    final canEditPrompts =
        ref.watch(managementSupportsProvider('prompt.set')) &&
        !ref.watch(managementStatusProvider('settings')).busy;
    final visible = state.visible;
    final externalGroups = state.visibleExternalGroups;

    final Widget trailing = switch (_tab) {
      CustomizationTab.skills => MobileCircleButton(
        icon: FLucideIcons.plus,
        tooltip: context.tr('添加技能'),
        size: 36,
        onPressed: canInstall
            ? () => ref
                  .read(shellControllerProvider.notifier)
                  .openDialog(ShellDialog.addSkill)
            : null,
      ),
      CustomizationTab.prompts => MobileCircleButton(
        icon: FLucideIcons.check,
        tooltip: context.tr('保存'),
        accent: promptsDirty,
        size: 34,
        onPressed: canEditPrompts && promptsDirty && !savingPrompts
            ? savePrompts
            : null,
      ),
      CustomizationTab.hooks => MobileCircleButton(
        icon: FLucideIcons.refreshCw,
        tooltip: context.tr('刷新'),
        size: 34,
        onPressed: hooksState.loading ? null : () => hooksController.refresh(),
      ),
    };

    return MobileSubpageScaffold(
      title: context.tr('定制'),
      showHost: true,
      trailing: trailing,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: dwoScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                spacing: DwoMetrics.taskTabGap,
                children: [
                  for (final item in [
                    (
                      tab: CustomizationTab.skills,
                      label: 'Skills',
                      count: state.visibleTotalCount as int?,
                    ),
                    (
                      tab: CustomizationTab.prompts,
                      label: context.tr('提示词与规则'),
                      count: null as int?,
                    ),
                    (
                      tab: CustomizationTab.hooks,
                      label: 'Hooks',
                      count: hooksState.hooks.length as int?,
                    ),
                  ])
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        setState(() => _tab = item.tab);
                        if (item.tab == CustomizationTab.hooks) {
                          unawaited(hooksController.refresh());
                        }
                      },
                      child: Container(
                        height: DwoMetrics.taskTabHeight,
                        padding: DwoMetrics.taskTabPadding,
                        decoration: BoxDecoration(
                          color: _tab == item.tab ? dwo.selected : null,
                          borderRadius: BorderRadius.circular(
                            DwoMetrics.taskTabRadius,
                          ),
                          border: _tab == item.tab
                              ? Border.all(color: dwo.border)
                              : null,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: DwoMetrics.taskTabGap,
                          children: [
                            Text(
                              item.label,
                              style: DwoText.filterLabel.copyWith(
                                color: _tab == item.tab
                                    ? dwo.textPrimary
                                    : dwo.textSecondary,
                                fontWeight: _tab == item.tab
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                            ),
                            if (item.count != null)
                              Text(
                                '${item.count}',
                                style: DwoText.filterLabel.copyWith(
                                  color: dwo.textSecondary,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (_tab == CustomizationTab.skills)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Container(
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: dwo.rowFill,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  spacing: 8,
                  children: [
                    Icon(
                      FLucideIcons.search,
                      size: 16,
                      color: dwo.textSecondary,
                    ),
                    Expanded(
                      child: TextField(
                        controller: _search,
                        onChanged: controller.setQuery,
                        cursorColor: dwo.accent,
                        style: DwoText.body.copyWith(color: dwo.textPrimary),
                        decoration: InputDecoration.collapsed(
                          hintText: context.tr('搜索技能…'),
                          hintStyle: DwoText.body.copyWith(
                            color: dwo.textSecondary,
                          ),
                        ),
                      ),
                    ),
                    if (state.query.isNotEmpty)
                      GestureDetector(
                        onTap: () {
                          _search.clear();
                          controller.setQuery('');
                        },
                        child: Icon(
                          FLucideIcons.x,
                          size: 15,
                          color: dwo.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          Expanded(
            child: DwoScrollFade(
              fadeColor: dwo.surface,
              edgeFade: DwoMetrics.mobileListEdgeFade,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                children: switch (_tab) {
                  CustomizationTab.skills => [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        '${context.tr('已安装')} · ${visible.length}',
                        style: DwoText.hint.copyWith(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                          color: dwo.textSecondary,
                        ),
                      ),
                    ),
                    if (visible.isEmpty && externalGroups.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 28),
                        child: Center(
                          child: Text(
                            context.tr('没有匹配的技能'),
                            style: DwoText.body.copyWith(
                              color: dwo.textSecondary,
                            ),
                          ),
                        ),
                      )
                    else ...[
                      if (visible.isNotEmpty)
                        MobileCard(
                          padding: EdgeInsets.zero,
                          child: Column(
                            children: [
                              for (final (index, skill) in visible.indexed) ...[
                                if (index > 0)
                                  const DwoDivider(indent: 14, endIndent: 14),
                                _MobileSkillRow(skill: skill),
                              ],
                            ],
                          ),
                        ),
                      for (final group in externalGroups) ...[
                        const SizedBox(height: 16),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            '${group.shortLabel} · ${group.skills.length}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DwoText.hint.copyWith(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: dwo.textSecondary,
                            ),
                          ),
                        ),
                        MobileCard(
                          padding: EdgeInsets.zero,
                          child: Column(
                            children: [
                              for (final (index, skill)
                                  in group.skills.indexed) ...[
                                if (index > 0)
                                  const DwoDivider(indent: 14, endIndent: 14),
                                _MobileSkillRow(skill: skill),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ],
                  ],
                  CustomizationTab.prompts => [
                    promptEditor(enabled: canEditPrompts),
                  ],
                  CustomizationTab.hooks => const [CustomizationHooksTab()],
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MobileSkillRow extends ConsumerWidget {
  const _MobileSkillRow({required this.skill});

  final ToolsSkill skill;

  Future<void> _openDetail(BuildContext context, WidgetRef ref) async {
    final controller = ref.read(toolsControllerProvider.notifier);
    controller.openSkill(skill.key);
    await showDwoDialog<void>(
      context: context,
      builder: (dialogContext) => SkillDetailDialog(
        name: skill.key,
        onClose: () => Navigator.of(dialogContext).pop(),
      ),
    );
    if (context.mounted) controller.backToList();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final controller = ref.read(toolsControllerProvider.notifier);
    final canToggle =
        ref.watch(managementSupportsProvider('skill.set')) &&
        !ref.watch(managementStatusProvider('tools')).busy;

    return InkWell(
      onTap: () => _openDetail(context, ref),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          spacing: 12,
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: dwo.badgeDefaultFill,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                skill.managed ? FLucideIcons.box : FLucideIcons.folderGit2,
                size: 17,
                color: dwo.accent,
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  Text(
                    skill.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.rowTitle.copyWith(
                      fontSize: 14.5,
                      color: dwo.textPrimary,
                    ),
                  ),
                  if (skill.description.isNotEmpty)
                    Text(
                      context.tr(skill.description),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.hint.copyWith(
                        fontSize: 12,
                        color: dwo.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
            DwoSwitch(
              value: skill.enabled,
              size: DwoSwitchSize.compact,
              onChanged: canToggle
                  ? (enabled) => controller.setEnabled(skill.key, enabled)
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}
