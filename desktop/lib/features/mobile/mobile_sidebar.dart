import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../daemon/daemon_connection.dart';
import '../../design/components/dwo_brand_mark.dart';
import '../../design/components/dwo_scroll_behavior.dart';
import '../../design/components/dwo_scroll_fade.dart';
import '../../design/dwo_theme.dart';
import '../../design/tokens/dwo_typography.dart';
import '../../l10n/dwo_l10n.dart';
import '../connection/state/connection_controller.dart';
import '../shell/model/shell_models.dart';
import '../shell/state/chat_runtime.dart';
import '../shell/state/inbox_buckets.dart';
import '../shell/state/shell_controller.dart';
import '../shell/widget/permission_card.dart';
import '../shell/widget/questionnaire_card.dart';
import '../shell/widget/session_activity.dart';
import 'mobile_requests.dart';
import 'mobile_sheets.dart';

part 'mobile_home_chrome.dart';
part 'mobile_home_feed.dart';

enum _HomeTab {
  inbox('收件箱', FLucideIcons.inbox),
  projects('项目', FLucideIcons.folder),
  sessions('会话', FLucideIcons.messagesSquare);

  const _HomeTab(this.title, this.icon);
  final String title;
  final IconData icon;
}

enum _Create { project, topic }

int countUnreadMobileSessions(ShellState shell) =>
    _homeSessions(shell).where((e) => showsTurnDot(e.session)).length;

/// The full-screen phone home is also the persistent tablet master pane.
class MobileSidebar extends ConsumerStatefulWidget {
  const MobileSidebar({
    super.key,
    required this.width,
    required this.onOpenBoard,
    required this.onOpenSettings,
    required this.onManageDevices,
    required this.onDestinationOpened,
  });

  final double width;
  final ValueChanged<String> onOpenBoard;
  final VoidCallback onOpenSettings;
  final VoidCallback onManageDevices;
  final VoidCallback onDestinationOpened;

  @override
  ConsumerState<MobileSidebar> createState() => _MobileSidebarState();
}

class _MobileSidebarState extends ConsumerState<MobileSidebar> {
  _HomeTab _tab = _HomeTab.inbox;
  String? _locatedProject;
  final _projectScroll = ScrollController();

  @override
  void dispose() {
    _projectScroll.dispose();
    super.dispose();
  }

  void _show(_HomeTab tab) {
    if (tab != _tab) setState(() => _tab = tab);
  }

  Future<void> _search() async {
    final id = await showMobileSearchSheet(context);
    if (!mounted || id == null) return;
    final project = ref
        .read(shellControllerProvider)
        .projects
        .where((item) => item.id == id)
        .firstOrNull;
    if (project == null) return;
    if (!project.expanded) {
      ref.read(shellControllerProvider.notifier).toggleProject(id);
    }
    setState(() {
      _tab = _HomeTab.projects;
      _locatedProject = id;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _projectScroll.hasClients) _projectScroll.jumpTo(0);
    });
  }

  Future<void> _create() async {
    final action = await showMobileBottomSheet<_Create>(
      context: context,
      builder: (sheet) => dwoScrollView(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            MobileSheetHeader(title: sheet.tr('新建')),
            for (final item in _Create.values)
              ListTile(
                key: ValueKey(
                  item == _Create.project
                      ? 'mobile-create-project'
                      : 'mobile-create-topic',
                ),
                contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                leading: Icon(
                  item == _Create.project
                      ? FLucideIcons.folderPlus
                      : FLucideIcons.messageSquarePlus,
                ),
                title: Text(
                  sheet.tr(item == _Create.project ? '新建项目' : '新建话题'),
                ),
                subtitle: Text(
                  sheet.tr(
                    item == _Create.project ? '在当前电脑上添加工作目录' : '选择项目，或开始临时会话',
                  ),
                ),
                onTap: () => Navigator.pop(sheet, item),
              ),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == _Create.project) {
      _newProject();
    } else {
      _topic();
    }
  }

  void _newProject() {
    _show(_HomeTab.projects);
    ref
        .read(shellControllerProvider.notifier)
        .openDialog(ShellDialog.newProject);
  }

  void _topic([ShellProject? project]) {
    final controller = ref.read(shellControllerProvider.notifier);
    if (project == null) {
      controller.startUnassignedSession();
    } else if (project.sections.isEmpty) {
      controller.selectNewSessionProject(project.name);
      controller.addTab();
    } else {
      controller.newSessionInSection(
        projectId: project.id,
        sectionId: project.sections.first.id,
      );
    }
    widget.onDestinationOpened();
  }

  void _open(ShellSession session) {
    ref.read(shellControllerProvider.notifier).openSession(session);
    widget.onDestinationOpened();
  }

  Widget _projects(ShellState shell) {
    final projects = [...shell.projects];
    if (projects.isEmpty) {
      return _EmptyHome(tab: _tab, onCreate: _newProject);
    }
    // A search result is revealed without mutating the daemon's project order.
    final found = projects.indexWhere((p) => p.id == _locatedProject);
    if (found > 0) projects.insert(0, projects.removeAt(found));
    return ListView.builder(
      key: const PageStorageKey('mobile-project-list'),
      controller: _projectScroll,
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 104),
      itemCount: projects.length,
      itemBuilder: (context, i) {
        final project = projects[i];
        return _ProjectTreeSection(
          key: ValueKey(project.id),
          project: project,
          listMode: shell.listMode,
          selected: shell.selectedSessionId,
          onBoard: () => widget.onOpenBoard(project.id),
          onOpen: _open,
          onTopic: () => _topic(project),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final shell = ref.watch(shellControllerProvider);
    final dark = context.isDark;
    final background = dark ? const Color(0xff151d28) : Colors.white;
    return SizedBox(
      width: widget.width,
      child: Material(
        color: background,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 222,
              child: ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (rect) => LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.white.withValues(alpha: dark ? .33 : .66),
                    Colors.transparent,
                  ],
                  stops: const [.24, 1],
                ).createShader(rect),
                child: Image.asset(
                  dark
                      ? 'assets/images/login-bg-dark.webp'
                      : 'assets/images/login-bg-light.webp',
                  fit: BoxFit.cover,
                ),
              ),
            ),
            SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compact =
                      constraints.maxWidth < 380 || constraints.maxHeight < 470;
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _HomeHeader(
                            tab: _tab,
                            compact: compact,
                            grouped: shell.listMode == ShellListMode.sections,
                            onSearch: _search,
                            onProject: _newProject,
                            onDevices: () => showMobileHostSwitcherSheet(
                              context,
                              onManageDevices: widget.onManageDevices,
                              onOpenSettings: widget.onOpenSettings,
                            ),
                          ),
                          Expanded(
                            child: DwoScrollFade(
                              edgeFade: 14,
                              child: _tab == _HomeTab.projects
                                  ? _projects(shell)
                                  : _HomeFeed(
                                      tab: _tab,
                                      onOpen: _open,
                                      onCreate: _topic,
                                    ),
                            ),
                          ),
                        ],
                      ),
                      // Keep the end of a scrolled row from peeking through
                      // the gap between the glass dock and the create button.
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: compact ? 78 : 82,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  background.withValues(alpha: 0),
                                  background,
                                ],
                                stops: const [0, .4],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        left: 16,
                        right: 16,
                        bottom: 8,
                        child: _HomeDock(
                          tab: _tab,
                          onTab: _show,
                          onCreate: _create,
                          compact: compact,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
