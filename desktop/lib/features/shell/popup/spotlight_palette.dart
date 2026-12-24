import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/dwo_l10n.dart';

import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_action.dart';
import '../../../design/components/dwo_extent_sliver.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/components/dwo_step_spinner.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../model/shell_models.dart';
import '../state/inbox_buckets.dart';
import '../state/mini_window.dart';
import '../state/shell_controller.dart';
import '../widget/shell_overlay_scope.dart';

part 'mini_topics.dart';

/// 侧栏左上角那颗搜索图标打开的 Spotlight 面板。
///
/// 一块居中的卡片：搜索行 → 分组结果 → 页脚。结果分四类：
///
/// - 会话：标题匹配，点开就是侧栏里点这一行；
/// - 项目：打开这个项目的看板；
/// - 分区：打开项目看板的「会话」屏；
/// - 快捷操作：「新建会话」「新建项目」——**永远都在**，不随搜索词消失。
///
/// 它是 `ShellPage` 栈里的最后一层：打开时先让浮层 / 对话框让位，搜索始终
/// 盖在最上面。
class SpotlightOverlay extends ConsumerStatefulWidget {
  const SpotlightOverlay({super.key});

  @override
  ConsumerState<SpotlightOverlay> createState() => _SpotlightOverlayState();
}

class _SpotlightOverlayState extends ConsumerState<SpotlightOverlay>
    with SingleTickerProviderStateMixin {
  final _query = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  late final AnimationController _animation = AnimationController(
    vsync: this,
    duration: DwoMetrics.shellPopupInDuration,
    reverseDuration: DwoMetrics.shellPopupOutDuration,
  );
  bool _visible = false;

  /// 当前结果（按屏幕上的顺序摊平）。
  List<_SpotlightEntry> _entries = const [];
  int _selected = 0;
  bool _choosingProject = false;
  String? _projectId;
  _MiniTopics? _topics;

  @override
  void initState() {
    super.initState();
    if (ref.read(shellControllerProvider).searchOpen) {
      _visible = true;
      _animation.value = 1;
    }
  }

  @override
  void dispose() {
    _animation.dispose();
    _query.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _handleOpenChanged(bool open) {
    if (!open) {
      _focus.unfocus();
      _animation.reverse().whenComplete(() {
        if (mounted && !ref.read(shellControllerProvider).searchOpen) {
          setState(() {
            _visible = false;
            _topics = null;
            _entries = const [];
          });
        }
      });
      return;
    }

    // 每次开都从空白开始：上一轮的词和选中项不该留到下一次。
    _query.clear();
    _choosingProject = false;
    _projectId = null;
    _selected = 0;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() => _visible = true);
    _animation.forward(from: _animation.value == 0 ? 0 : null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  void _close() {
    _focus.unfocus();
    ref.read(shellControllerProvider.notifier).closeSearch();
  }

  void _onQueryChanged(String _) {
    setState(() => _selected = 0);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _moveSelection(int delta) {
    if (_entries.isEmpty) return;
    setState(() {
      _selected = (_selected + delta + _entries.length) % _entries.length;
    });
    _topics?.reveal(_scroll, _selected);
  }

  void _activateSelected() {
    if (_entries.isEmpty) return;
    final index = _selected.clamp(0, _entries.length - 1);
    _activate(_entries[index]);
  }

  void _activate(_SpotlightEntry entry) {
    if (_topics == null || !_choosingProject) _close();
    entry.onActivate();
  }

  void _showProjects(bool choosing, {String? projectId}) {
    _choosingProject = choosing;
    if (!choosing) _projectId = projectId;
    _clearQuery();
  }

  void _clearQuery() {
    _query.clear();
    _onQueryChanged('');
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      shellControllerProvider.select((state) => state.searchOpen),
      (_, next) => _handleOpenChanged(next),
    );

    final open = ref.watch(
      shellControllerProvider.select((state) => state.searchOpen),
    );
    if (!_visible && !open) {
      return const IgnorePointer(child: SizedBox.shrink());
    }

    final projects = ref.watch(
      shellControllerProvider.select((state) => state.projects),
    );
    final workSessions = ref.watch(
      shellControllerProvider.select((state) => state.workSessions),
    );
    final controller = ref.read(shellControllerProvider.notifier);

    return Positioned.fill(
      child: IgnorePointer(
        ignoring: !open,
        child: FadeTransition(
          opacity: _animation,
          child: _buildPalette(
            context,
            projects: projects,
            workSessions: workSessions,
            controller: controller,
          ),
        ),
      ),
    );
  }

  Widget _buildPalette(
    BuildContext context, {
    required List<ShellProject> projects,
    required List<ShellWorkSession> workSessions,
    required ShellController controller,
  }) {
    final dwo = context.dwo;
    final query = _query.text.trim();
    final mode = ref.watch(miniWindowProvider);
    final mini = mode != MiniMode.normal;
    _topics = mini
        ? _MiniTopics(
            compact: mode == MiniMode.compact,
            query: query,
            projects: projects,
            workSessions: workSessions,
            pinned: ref.watch(
              shellControllerProvider.select((s) => s.pinnedSessionIds),
            ),
            active: ref.watch(
              shellControllerProvider.select((s) => s.activeTab?.sessionId),
            ),
            choosingProject: _choosingProject,
            projectId: _projectId,
            chooseProject: (id) => _showProjects(false, projectId: id),
            openSession: controller.openSession,
          )
        : null;
    final view =
        _topics?.view ??
        _buildView(
          query,
          projects: projects,
          workSessions: workSessions,
          controller: controller,
        );
    _entries = [for (final group in view.groups) ...group.entries];
    final selectedIndex = _entries.isEmpty
        ? -1
        : _selected.clamp(0, _entries.length - 1);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = mini
            ? math.min(420.0, constraints.maxWidth - 16)
            : math.min(
                DwoMetrics.shellSpotlightWidth,
                math.max(280.0, constraints.maxWidth - 48),
              );
        final top = mini
            ? (constraints.maxHeight < 280 ? 8.0 : 42.0)
            : math.max(
                32.0,
                math.min(
                  DwoMetrics.shellSpotlightTop,
                  constraints.maxHeight * 0.12,
                ),
              );
        final height = mini
            ? math.min(_topics!.panelHeight, constraints.maxHeight - top - 8)
            : math.max(
                260.0,
                math.min(
                  DwoMetrics.shellSpotlightHeight,
                  constraints.maxHeight - top - 36,
                ),
              );

        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                excludeFromSemantics: true,
                behavior: HitTestBehavior.opaque,
                onTap: _close,
                child: ColoredBox(
                  color: mini ? const Color(0x0F000000) : dwo.scrim,
                ),
              ),
            ),
            Positioned(
              top: top,
              left: mini ? null : 0,
              right: mini ? 8 : 0,
              child: Center(
                child: SizedBox(
                  key: const ValueKey('spotlight:panel'),
                  width: width,
                  height: height,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(
                        DwoMetrics.shellSpotlightRadius,
                      ),
                      color: mini ? dwo.surface : null,
                      boxShadow: mini ? null : DwoMetrics.shellSpotlightShadow,
                    ),
                    child: ShellOverlayScope(
                      onDismiss: _close,
                      onKeyEvent: (node, event) {
                        if (event is! KeyDownEvent &&
                            event is! KeyRepeatEvent) {
                          return KeyEventResult.ignored;
                        }
                        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                          _moveSelection(1);
                          return KeyEventResult.handled;
                        }
                        if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
                          _moveSelection(-1);
                          return KeyEventResult.handled;
                        }
                        if (event.logicalKey == LogicalKeyboardKey.enter ||
                            event.logicalKey ==
                                LogicalKeyboardKey.numpadEnter) {
                          if (!_query.value.composing.isValid ||
                              _query.value.composing.isCollapsed) {
                            _activateSelected();
                            return KeyEventResult.handled;
                          }
                        }
                        return KeyEventResult.ignored;
                      },
                      child: DwoPopupPanel(
                        width: width,
                        radius: DwoMetrics.shellSpotlightRadius,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildSearchRow(context),
                            if (mini) const DwoPopupSeparator(),
                            Expanded(
                              child: _topics != null && _entries.isNotEmpty
                                  ? _topics!.list(
                                      context,
                                      _scroll,
                                      (i) => _buildRow(
                                        _entries[i],
                                        i,
                                        selectedIndex,
                                      ),
                                    )
                                  : _buildResults(
                                      context,
                                      query,
                                      view,
                                      selectedIndex,
                                    ),
                            ),
                            if (!mini)
                              _buildActions(context, view, selectedIndex),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildSearchRow(BuildContext context) {
    final dwo = context.dwo;
    final topics = _topics;
    final mini = topics != null;
    final hint = context.tr(
      !mini
          ? '搜索会话、项目和分区'
          : _choosingProject
          ? '搜索项目'
          : _projectId != null
          ? '搜索会话'
          : '搜索项目或会话',
    );

    return SizedBox(
      height: mini ? 42 : DwoMetrics.shellSpotlightSearchHeight,
      child: Padding(
        padding: mini
            ? const EdgeInsets.only(left: 12, right: 6)
            : DwoMetrics.shellSpotlightSearchPadding,
        child: Row(
          spacing: mini ? 6 : DwoMetrics.shellSpotlightSearchGap,
          children: [
            if (mini && _choosingProject)
              DwoIconButton.small(
                semanticLabel: context.tr('返回话题'),
                icon: FLucideIcons.arrowLeft,
                onPressed: () => _showProjects(false, projectId: _projectId),
              )
            else
              Icon(
                FLucideIcons.search,
                size: mini ? 16 : DwoMetrics.shellSpotlightSearchIcon,
                color: dwo.textSecondary,
              ),
            Expanded(
              child: Semantics(
                label: _query.text.isEmpty ? null : hint,
                child: TextField(
                  contextMenuBuilder: dwoEditableContextMenu,
                  controller: _query,
                  focusNode: _focus,
                  onChanged: _onQueryChanged,
                  cursorColor: dwo.accent,
                  style: (mini ? DwoText.shellRow : DwoText.shellSpotlightInput)
                      .copyWith(color: dwo.textPrimary),
                  decoration: InputDecoration.collapsed(
                    hintText: hint,
                    hintStyle:
                        (mini ? DwoText.shellRow : DwoText.shellSpotlightInput)
                            .copyWith(color: dwo.textSecondary),
                  ),
                ),
              ),
            ),
            if (_query.text.isNotEmpty)
              DwoIconButton.small(
                icon: FLucideIcons.x,
                semanticLabel: context.tr('清空搜索'),
                onPressed: _clearQuery,
              ),
            if (topics != null && !_choosingProject)
              _MiniProjectButton(
                label: topics.filterLabel,
                onPressed: () => _showProjects(true),
              ),
            if (mini && _query.text.isEmpty)
              DwoIconButton.small(
                semanticLabel: context.tr('关闭'),
                icon: FLucideIcons.x,
                onPressed: _close,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildResults(
    BuildContext context,
    String query,
    _SpotlightView view,
    int selectedIndex,
  ) {
    final dwo = context.dwo;
    final children = <Widget>[];
    var index = 0;

    if (query.isNotEmpty && !view.hasMatch) {
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 10),
          child: Text(
            DwoL10n.of(context).noMatches(query),
            style: DwoText.shellSpotlightMeta.copyWith(
              color: dwo.textSecondary,
            ),
          ),
        ),
      );
    }

    for (final group in view.groups) {
      if (group.label == '快捷操作' || group.entries.isEmpty) continue;
      children.add(_SpotlightGroupHead(label: context.tr(group.label)));
      for (final entry in group.entries) {
        final itemIndex = index++;
        children.add(_buildRow(entry, itemIndex, selectedIndex));
      }
    }

    if (children.isEmpty) {
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
          child: Text(
            query.isEmpty ? context.tr('还没有会话') : context.tr('没有可显示的内容'),
            style: DwoText.shellSpotlightMeta.copyWith(
              color: dwo.textSecondary,
            ),
          ),
        ),
      );
    }

    return Scrollbar(
      controller: _scroll,
      child: dwoScrollView(
        controller: _scroll,
        padding: DwoMetrics.shellSpotlightListPadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }

  /// 快捷操作固定在结果列表下面：结果再多、再滚，它们也一直看得见。
  Widget _buildActions(
    BuildContext context,
    _SpotlightView view,
    int selectedIndex,
  ) {
    final group = view.groups
        .where((group) => group.label == '快捷操作')
        .firstOrNull;
    if (group == null || group.entries.isEmpty) {
      return const SizedBox.shrink();
    }

    final startIndex = _entries.length - group.entries.length;
    return Container(
      padding: DwoMetrics.shellSpotlightListPadding,
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: context.dwo.borderSoft)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SpotlightGroupHead(label: context.tr(group.label)),
          for (final (offset, entry) in group.entries.indexed)
            _buildRow(entry, startIndex + offset, selectedIndex),
        ],
      ),
    );
  }

  Widget _buildRow(_SpotlightEntry entry, int itemIndex, int selectedIndex) =>
      Semantics(
        container: true,
        button: true,
        selected: itemIndex == selectedIndex,
        child: _SpotlightRow(
          key: ValueKey('spotlight:${entry.id}'),
          entry: entry,
          mini: _topics != null,
          selected: itemIndex == selectedIndex,
          onHover: () {
            if (selectedIndex == itemIndex) return;
            setState(() => _selected = itemIndex);
          },
          onTap: () => _activate(entry),
        ),
      );

  _SpotlightView _buildView(
    String query, {
    required List<ShellProject> projects,
    required List<ShellWorkSession> workSessions,
    required ShellController controller,
  }) {
    final sessions = <_SpotlightEntry>[];
    final projectEntries = <_SpotlightEntry>[];
    final sectionEntries = <_SpotlightEntry>[];

    for (final project in projects) {
      for (final section in project.sections) {
        for (final session in _flattenSessions(section.sessions)) {
          sessions.add(
            _SpotlightEntry(
              id: 'session:${session.id}',
              title: session.title,
              meta: project.name,
              icon: session.agent
                  ? FLucideIcons.bot
                  : FLucideIcons.messageSquare,
              searchText: session.title,
              running: session.running,
              onActivate: () => controller.openSession(session),
            ),
          );
        }
      }
    }

    for (final work in workSessions) {
      for (final session in _flattenSessions([work.toShell()])) {
        sessions.add(
          _SpotlightEntry(
            id: 'session:${session.id}',
            title: session.title,
            meta: '未分类',
            icon: session.agent ? FLucideIcons.bot : FLucideIcons.messageSquare,
            searchText: session.title,
            running: session.running,
            onActivate: () => controller.openSessionById(session.id),
          ),
        );
      }
    }

    for (final project in projects) {
      final pwd = project.pwd?.trim() ?? '';
      projectEntries.add(
        _SpotlightEntry(
          id: 'project:${project.id}',
          title: project.name,
          meta: '',
          icon: FLucideIcons.folder,
          searchText: '${project.name} $pwd',
          onActivate: () => controller.openBoard(project.id),
        ),
      );

      for (final section in project.sections) {
        sectionEntries.add(
          _SpotlightEntry(
            id: 'section:${section.id}',
            title: section.name,
            meta: project.name,
            dotColor: section.color,
            searchText: '${section.name} ${project.name}',
            onActivate: () {
              controller.openBoard(project.id);
              controller.selectBoardSection(ShellBoardSection.sessions);
            },
          ),
        );
      }
    }

    final actions = [
      _SpotlightEntry(
        id: 'action:new-session',
        title: '新建会话',
        meta: '',
        icon: FLucideIcons.plus,
        searchText: '新建会话 新建对话 新聊天 开始对话 new chat session',
        action: true,
        onActivate: () {
          controller.closeSearch();
          controller.addTab();
        },
      ),
      _SpotlightEntry(
        id: 'action:new-project',
        title: '新建项目',
        meta: '',
        icon: FLucideIcons.folderPlus,
        searchText: '新建项目 创建项目 添加项目 文件夹 目录 new project',
        action: true,
        onActivate: () {
          controller.closeSearch();
          controller.openDialog(ShellDialog.newProject);
        },
      ),
    ];

    final groups = <_SpotlightGroup>[];
    if (query.isEmpty) {
      groups.add(
        _SpotlightGroup(label: '最近会话', entries: sessions.take(6).toList()),
      );
    } else {
      final sessionMatches = _rank(sessions, query, 7);
      if (sessionMatches.isNotEmpty) {
        groups.add(_SpotlightGroup(label: '会话', entries: sessionMatches));
      }
      final projectMatches = _rank(projectEntries, query, 4);
      if (projectMatches.isNotEmpty) {
        groups.add(_SpotlightGroup(label: '项目', entries: projectMatches));
      }
      final sectionMatches = _rank(sectionEntries, query, 4);
      if (sectionMatches.isNotEmpty) {
        groups.add(_SpotlightGroup(label: '分区', entries: sectionMatches));
      }
    }
    groups.add(_SpotlightGroup(label: '快捷操作', entries: actions));

    return _SpotlightView(
      groups: groups,
      hasMatch: groups.any(
        (group) => group.label != '快捷操作' && group.entries.isNotEmpty,
      ),
    );
  }
}

/// 只对名字做大小写无关的子串匹配；词首命中排在词中命中前面。
int _matchScore(String haystack, String query) {
  final text = haystack.toLowerCase();
  final needle = query.toLowerCase();
  if (needle.isEmpty) return 0;

  final tokens = needle.split(RegExp(r'\s+')).where((it) => it.isNotEmpty);
  if (!tokens.every((token) => text.contains(token))) return -1;
  if (text == needle) return 0;
  if (text.startsWith(needle)) return 1;
  if (text
      .split(RegExp(r'[\s\-_/\\·]+'))
      .any((word) => word.startsWith(needle))) {
    return 2;
  }
  if (text.contains(needle)) return 3;
  return 4;
}

List<_SpotlightEntry> _rank(
  List<_SpotlightEntry> entries,
  String query,
  int limit,
) {
  final ranked = <({_SpotlightEntry entry, int score, int order})>[];
  for (var index = 0; index < entries.length; index++) {
    final score = _matchScore(entries[index].searchText, query);
    if (score >= 0) {
      ranked.add((entry: entries[index], score: score, order: index));
    }
  }
  ranked.sort((a, b) {
    final byScore = a.score.compareTo(b.score);
    return byScore != 0 ? byScore : a.order.compareTo(b.order);
  });
  return [for (final item in ranked.take(limit)) item.entry];
}

Iterable<ShellSession> _flattenSessions(List<ShellSession> sessions) sync* {
  for (final session in sessions) {
    yield session;
    yield* _flattenSessions(session.children);
  }
}

class _SpotlightEntry {
  const _SpotlightEntry({
    required this.id,
    required this.title,
    required this.meta,
    required this.searchText,
    required this.onActivate,
    this.icon,
    this.dotColor,
    this.running = false,
    this.action = false,
  });

  final String id;
  final String title;
  final String meta;
  final String searchText;
  final VoidCallback onActivate;
  final IconData? icon;
  final Color? dotColor;
  final bool running;
  final bool action;
}

class _SpotlightGroup {
  const _SpotlightGroup({required this.label, required this.entries});

  final String label;
  final List<_SpotlightEntry> entries;
}

class _SpotlightView {
  const _SpotlightView({required this.groups, required this.hasMatch});

  final List<_SpotlightGroup> groups;
  final bool hasMatch;
}

class _SpotlightGroupHead extends StatelessWidget {
  const _SpotlightGroupHead({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: DwoMetrics.shellSpotlightGroupHeight,
    child: Padding(
      padding: DwoMetrics.shellSpotlightGroupPadding,
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          label,
          style: DwoText.shellSpotlightGroup.copyWith(
            color: context.dwo.textSecondary,
          ),
        ),
      ),
    ),
  );
}

class _SpotlightRow extends StatelessWidget {
  const _SpotlightRow({
    super.key,
    required this.mini,
    required this.entry,
    required this.selected,
    required this.onHover,
    required this.onTap,
  });

  final _SpotlightEntry entry;
  final bool mini;
  final bool selected;
  final VoidCallback onHover;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    final Widget leading;
    if (entry.dotColor case final color?) {
      leading = Container(
        width: DwoMetrics.shellSpotlightDot,
        height: DwoMetrics.shellSpotlightDot,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      );
    } else {
      leading = Icon(
        entry.icon,
        size: mini ? 15 : DwoMetrics.shellSpotlightItemIcon,
        color: mini && entry.icon == FLucideIcons.check
            ? dwo.accent
            : dwo.textSecondary,
      );
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => onHover(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: mini
              ? _MiniTopics.rowHeight
              : DwoMetrics.shellSpotlightItemHeight,
          padding: DwoMetrics.shellSpotlightItemPadding,
          decoration: BoxDecoration(
            color: selected ? dwo.accent.withValues(alpha: 0.14) : null,
            borderRadius: BorderRadius.circular(
              DwoMetrics.shellSpotlightItemRadius,
            ),
          ),
          child: Row(
            spacing: mini ? 6 : DwoMetrics.shellSpotlightItemGap,
            children: [
              SizedBox(
                width: DwoMetrics.shellSpotlightItemIcon,
                height: DwoMetrics.shellSpotlightItemIcon,
                child: Center(child: leading),
              ),
              Expanded(
                child: Text(
                  context.tr(entry.title),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.shellSpotlightItem.copyWith(
                    color: dwo.textPrimary,
                  ),
                ),
              ),
              if (entry.meta.isNotEmpty)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: mini ? 80 : DwoMetrics.shellSpotlightMetaMaxWidth,
                  ),
                  child: Text(
                    context.tr(entry.meta),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        (mini
                                ? DwoText.shellSpotlightMeta
                                : DwoText.shellSpotlightItem)
                            .copyWith(color: dwo.textSecondary),
                  ),
                ),
              if (entry.running)
                DwoStepSpinner(
                  size: DwoMetrics.shellSpotlightItemIcon,
                  color: dwo.accent,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
