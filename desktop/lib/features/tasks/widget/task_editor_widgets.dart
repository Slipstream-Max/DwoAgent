import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_field.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../shell/data/folder_picker.dart';
import '../model/task_models.dart';
import '../model/task_schedule.dart';

/// 一个分组里 [items] 行的自然高度（行 32、行间 2、分组内边距 4×2）。
double _rowsHeight(int items) =>
    items * DwoMetrics.shellPopupItemHeight +
    (items - 1) * DwoMetrics.shellPopupGroupGap +
    DwoMetrics.shellPopupGroupPadding * 2;

/// 位置那一行显示什么：`项目 · 分区` / `Work` / 路径。
///
/// 生产里 `projects` 的第一项就是 id 为空的 `Work`（全局 scope）。
String taskLocationLabel(
  List<TaskProject> projects,
  String projectId,
  String? section,
  String? cwd,
) {
  if (cwd != null && cwd.isNotEmpty) return cwd;
  final project = projects.where((p) => p.id == projectId).firstOrNull;
  final name = projectId.isEmpty
      ? DwoL10n.translate('工作')
      : (project?.name ?? projectId);
  if (projectId.isEmpty) return name;
  if (section == null || section.isEmpty) return name;
  return '$name · ${project?.sectionNames[section] ?? section}';
}

/// 新建位置：`项目 · 分区` / `Work`（托管 workspace）/ 一个路径（= 后端 `cwd`）。
///
/// 面板参考模型下拉框：先选项目、滑到分区那一屏；底下还一组 `Work` 和
/// 「选择文件夹…」。编辑老任务时项目锁死（[allowProjectChange] false）：
/// 打开就直接进分区那一屏；`Work` 没得挑，路径可以重选一个文件夹。
class TaskLocationPicker extends ConsumerStatefulWidget {
  const TaskLocationPicker({
    super.key,
    required this.projects,
    required this.projectId,
    required this.section,
    required this.cwd,
    required this.allowProjectChange,
    required this.onChanged,
  });

  /// 可选的项目；第一项是 id 为空的 `Work`。
  final List<TaskProject> projects;
  final String projectId;
  final String? section;
  final String? cwd;
  final bool allowProjectChange;

  /// (projectId, section, cwd)：选项目/分区时 `cwd` 传 null，选路径时 `projectId` 传空。
  final void Function(String projectId, String? section, String? cwd) onChanged;

  @override
  ConsumerState<TaskLocationPicker> createState() => _TaskLocationPickerState();
}

class _TaskLocationPickerState extends ConsumerState<TaskLocationPicker>
    with TickerProviderStateMixin {
  final LayerLink _link = LayerLink();
  OverlayEntry? _entry;
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: DwoMetrics.shellPopupInDuration,
    reverseDuration: DwoMetrics.shellPopupOutDuration,
  );
  late final AnimationController _push = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
    reverseDuration: const Duration(milliseconds: 240),
  );

  bool _open = false;

  /// 分区那一屏挂在哪个项目上（项目锁死时就是当前项目）。
  String? _stageProject;

  bool get _locked => !widget.allowProjectChange;

  @override
  void dispose() {
    _entry?.remove();
    _fade.dispose();
    _push.dispose();
    super.dispose();
  }

  TaskProject? _projectOf(String id) =>
      widget.projects.where((p) => p.id == id).firstOrNull;

  void _toggle() {
    if (_open) {
      unawaited(_close());
      return;
    }
    // 锁死时：指定了路径就直接重选文件夹；其余情况都只进分区那一屏。
    if (_locked && widget.cwd != null && widget.cwd!.isNotEmpty) {
      unawaited(_pickFolder());
      return;
    }
    _openPanel();
  }

  void _openPanel() {
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;
    setState(() {
      if (_locked) {
        _stageProject = widget.projectId;
        _push.value = 1;
      } else {
        _stageProject = null;
        _push.value = 0;
      }
    });
    final entry = OverlayEntry(
      builder: (context) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => unawaited(_close()),
            ),
          ),
          CompositedTransformFollower(
            link: _link,
            targetAnchor: Alignment.bottomRight,
            followerAnchor: Alignment.topRight,
            offset: const Offset(0, 6),
            child: AnimatedBuilder(
              animation: _fade,
              builder: (context, child) => Opacity(
                opacity: _fade.value.clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: Offset(
                    0,
                    8 * (1 - Curves.easeOutCubic.transform(_fade.value)),
                  ),
                  child: child,
                ),
              ),
              child: _buildPanel(),
            ),
          ),
        ],
      ),
    );
    overlay.insert(entry);
    setState(() {
      _entry = entry;
      _open = true;
    });
    _fade.forward(from: 0);
  }

  Future<void> _close() async {
    if (!_open) return;
    setState(() => _open = false);
    await _fade.reverse();
    if (mounted && !_open) {
      _entry?.remove();
      _entry = null;
    }
  }

  void _openSections(String projectId) {
    final sections = _projectOf(projectId)?.sections ?? const <String>[];
    if (sections.isEmpty) {
      _select(projectId, null, null);
      return;
    }
    setState(() {
      _stageProject = projectId;
    });
    _push.forward();
  }

  void _back() => _push.reverse();

  Future<void> _pickFolder() async {
    final path = await ref
        .read(folderPickerProvider)
        .pickFolder(initialDirectory: widget.cwd);
    if (path == null || path.isEmpty || !mounted) return;
    widget.onChanged('', null, path);
    unawaited(_close());
  }

  void _select(String projectId, String? section, String? cwd) {
    widget.onChanged(projectId, section, cwd);
    unawaited(_close());
  }

  double get _stageAHeight =>
      _rowsHeight(widget.projects.where((p) => p.id.isNotEmpty).length) +
      DwoMetrics.shellPopupSeparatorHeight +
      _rowsHeight(2);

  double get _stageBHeight {
    final projectId = _stageProject ?? widget.projectId;
    final sections = _projectOf(projectId)?.sections.length ?? 0;
    return _rowsHeight(sections + (_locked ? 0 : 1)) +
        DwoMetrics.shellPopupSeparatorHeight +
        _rowsHeight(1);
  }

  Widget _buildPanel() {
    return DwoPopupPanel(
      width: DwoMetrics.shellPopupPickerWidth,
      child: AnimatedBuilder(
        animation: _push,
        builder: (context, _) {
          final t = Curves.easeOutCubic.transform(_push.value);
          final stageA = _stageAHeight;
          final stageB = _stageBHeight;
          // 两层都在这个 Stack 里：滑入的那层会被外层高度（跟着动画长）挤扁，
          // 所以两层都用 `Positioned` 自己定高，外层只负责裁。
          return SizedBox(
            height: stageA + (stageB - stageA) * t,
            child: Stack(
              clipBehavior: Clip.hardEdge,
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  top: -t * stageA,
                  height: stageA,
                  child: _buildProjects(),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: (1 - t) * stageA,
                  height: stageB,
                  child: _buildSections(),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildProjects() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DwoPopupGroup(
          children: [
            for (final project in widget.projects)
              if (project.id.isNotEmpty)
                DwoPopupItem(
                  title: project.name,
                  leading: FLucideIcons.folder,
                  trailing: FLucideIcons.chevronRight,
                  onPressed: () => _openSections(project.id),
                ),
          ],
        ),
        const DwoPopupSeparator(),
        DwoPopupGroup(
          children: [
            DwoPopupItem(
              title: context.tr('工作'),
              leading: FLucideIcons.messageSquare,
              selected: widget.projectId.isEmpty,
              trailing: widget.projectId.isEmpty ? FLucideIcons.check : null,
              onPressed: () => _select('', null, null),
            ),
            DwoPopupItem(
              title: context.tr('选择文件夹…'),
              leading: FLucideIcons.folderOpen,
              onPressed: () => unawaited(_pickFolder()),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSections() {
    final projectId = _stageProject ?? widget.projectId;
    final project = _projectOf(projectId);
    final sections = project?.sections ?? const <String>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DwoPopupGroup(
          children: [
            if (!_locked)
              DwoPopupItem(
                title: project?.name ?? projectId,
                leading: FLucideIcons.arrowLeft,
                onPressed: _back,
              ),
            for (final section in sections)
              DwoPopupItem(
                title: project?.sectionNames[section] ?? section,
                selected:
                    projectId == widget.projectId && section == widget.section,
                trailing:
                    projectId == widget.projectId && section == widget.section
                    ? FLucideIcons.check
                    : null,
                onPressed: () => _select(projectId, section, null),
              ),
          ],
        ),
        const DwoPopupSeparator(),
        DwoPopupGroup(
          children: [
            DwoPopupItem(
              title: context.tr('不指定分区'),
              selected:
                  projectId == widget.projectId &&
                  (widget.section == null || widget.section!.isEmpty),
              trailing:
                  projectId == widget.projectId &&
                      (widget.section == null || widget.section!.isEmpty)
                  ? FLucideIcons.check
                  : null,
              onPressed: () => _select(projectId, null, null),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final interactive =
        widget.allowProjectChange ||
        widget.projectId.isNotEmpty ||
        (widget.cwd != null && widget.cwd!.isNotEmpty);
    final label = taskLocationLabel(
      widget.projects,
      widget.projectId,
      widget.section,
      widget.cwd,
    );

    return CompositedTransformTarget(
      link: _link,
      child: MouseRegion(
        cursor: interactive
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: interactive ? _toggle : null,
          child: Row(
            spacing: DwoMetrics.taskChipGap,
            children: [
              // `DwoRow` 的子控件拿到的是无界宽度：这里给文案封一个上限，
              // 长路径 / 长标题截断，而不是把卡片撑破。
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Text(
                  label,
                  style:
                      (widget.cwd != null && widget.cwd!.isNotEmpty
                              ? DwoText.rowValueMono
                              : DwoText.rowValue)
                          .copyWith(color: dwo.textPrimary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (interactive)
                Icon(
                  _open ? FLucideIcons.chevronUp : FLucideIcons.chevronDown,
                  size: DwoMetrics.editorValueChevron,
                  color: dwo.textSecondary,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 「继续的对话」：从最近的会话里挑一个（`session.list` 的 root 会话）。
///
/// 面板是搜索框 + 会话列表；行上写标题和「多久以前」（跟侧栏一个算法）。
class TaskSessionPicker extends StatefulWidget {
  const TaskSessionPicker({
    super.key,
    required this.sessions,
    required this.sessionId,
    required this.now,
    required this.onChanged,
  });

  final List<TaskSession> sessions;
  final String? sessionId;
  final DateTime now;
  final ValueChanged<String> onChanged;

  @override
  State<TaskSessionPicker> createState() => _TaskSessionPickerState();
}

class _TaskSessionPickerState extends State<TaskSessionPicker>
    with SingleTickerProviderStateMixin {
  final LayerLink _link = LayerLink();
  final TextEditingController _search = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  OverlayEntry? _entry;
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: DwoMetrics.shellPopupInDuration,
    reverseDuration: DwoMetrics.shellPopupOutDuration,
  );

  bool _open = false;

  @override
  void dispose() {
    _entry?.remove();
    _fade.dispose();
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _toggle() => _open ? unawaited(_close()) : _openPanel();

  void _openPanel() {
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;
    _search.clear();
    final entry = OverlayEntry(
      builder: (context) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => unawaited(_close()),
            ),
          ),
          CompositedTransformFollower(
            link: _link,
            targetAnchor: Alignment.bottomRight,
            followerAnchor: Alignment.topRight,
            offset: const Offset(0, 6),
            child: AnimatedBuilder(
              animation: _fade,
              builder: (context, child) => Opacity(
                opacity: _fade.value.clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: Offset(
                    0,
                    8 * (1 - Curves.easeOutCubic.transform(_fade.value)),
                  ),
                  child: child,
                ),
              ),
              child: _buildPanel(),
            ),
          ),
        ],
      ),
    );
    overlay.insert(entry);
    setState(() {
      _entry = entry;
      _open = true;
    });
    _fade.forward(from: 0);
    _searchFocus.requestFocus();
  }

  Future<void> _close() async {
    if (!_open) return;
    setState(() => _open = false);
    _searchFocus.unfocus();
    await _fade.reverse();
    if (mounted && !_open) {
      _entry?.remove();
      _entry = null;
    }
  }

  List<TaskSession> _filtered() {
    final needle = _search.text.trim().toLowerCase();
    if (needle.isEmpty) return widget.sessions;
    return [
      for (final session in widget.sessions)
        if (session.label.toLowerCase().contains(needle)) session,
    ];
  }

  Widget _buildPanel() {
    final dwo = context.dwo;
    return ListenableBuilder(
      listenable: _search,
      builder: (context, _) {
        final filtered = _filtered();
        final listHeight = filtered.isEmpty
            ? _rowsHeight(1)
            : _rowsHeight(filtered.length).clamp(48.0, 264.0);
        return DwoPopupPanel(
          width: DwoMetrics.shellPopupPickerWidth,
          child: SizedBox(
            height: DwoMetrics.shellModelSearchHeight + 1 + listHeight,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: DwoMetrics.shellModelSearchHeight,
                  child: Padding(
                    padding: DwoMetrics.shellModelSearchPadding,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: TextField(
                        contextMenuBuilder: dwoEditableContextMenu,
                        controller: _search,
                        focusNode: _searchFocus,
                        style: DwoText.shellMenuItem.copyWith(
                          color: dwo.textPrimary,
                        ),
                        cursorColor: dwo.accent,
                        cursorHeight: DwoMetrics.shellPopupItemIcon,
                        decoration: InputDecoration(
                          isDense: true,
                          border: InputBorder.none,
                          contentPadding: EdgeInsets.zero,
                          hintText: context.tr('搜索对话'),
                          hintStyle: DwoText.shellMenuItem.copyWith(
                            color: dwo.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox(height: 1, child: ColoredBox(color: dwo.borderSoft)),
                Expanded(
                  child: dwoScrollView(
                    child: DwoPopupGroup(
                      children: [
                        if (filtered.isEmpty)
                          DwoPopupItem(
                            title: context.tr('没有匹配的对话'),
                            enabled: false,
                          )
                        else
                          for (final session in filtered)
                            DwoPopupItem(
                              title: session.label,
                              meta: taskRelativeLabel(
                                widget.now,
                                session.updatedAt,
                              ),
                              selected: session.id == widget.sessionId,
                              trailing: session.id == widget.sessionId
                                  ? FLucideIcons.check
                                  : null,
                              marquee: true,
                              onPressed: () {
                                widget.onChanged(session.id);
                                unawaited(_close());
                              },
                            ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final selected = widget.sessions
        .where((session) => session.id == widget.sessionId)
        .firstOrNull;
    final label = selected?.label ?? widget.sessionId ?? context.tr('选择一个对话');

    return CompositedTransformTarget(
      link: _link,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggle,
          child: Row(
            spacing: DwoMetrics.taskChipGap,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Text(
                  label,
                  style: DwoText.rowValue.copyWith(color: dwo.textPrimary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Icon(
                _open ? FLucideIcons.chevronUp : FLucideIcons.chevronDown,
                size: DwoMetrics.editorValueChevron,
                color: dwo.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 「每月」的 `生效日期`：下拉出一张日历样式的 1~31（可多选）。
///
/// 面板是 7 列的小方块（跟月历一个排法），点几颗就选几天、点空白处收起 ——
/// 点一颗**不收起**，接着点下一颗。
class TaskMonthDayPicker extends StatefulWidget {
  const TaskMonthDayPicker({
    super.key,
    required this.selected,
    required this.onChanged,
  });

  /// 当前选中的几号。
  final Set<int> selected;

  /// 每点一颗就交回一次新的全集（面板不关，接着点）。
  final ValueChanged<Set<int>> onChanged;

  @override
  State<TaskMonthDayPicker> createState() => _TaskMonthDayPickerState();
}

class _TaskMonthDayPickerState extends State<TaskMonthDayPicker>
    with SingleTickerProviderStateMixin {
  final LayerLink _link = LayerLink();
  OverlayEntry? _entry;
  late final AnimationController _fade = AnimationController(
    vsync: this,
    duration: DwoMetrics.shellPopupInDuration,
    reverseDuration: DwoMetrics.shellPopupOutDuration,
  );

  bool _open = false;

  @override
  void dispose() {
    _entry?.remove();
    _fade.dispose();
    super.dispose();
  }

  void _toggle() => _open ? unawaited(_close()) : _openPanel();

  void _openPanel() {
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;
    // 贴着窗口底边弹时把面板翻到上面去，别让它掉出窗口。
    final box = context.findRenderObject() as RenderBox?;
    final trigger = box == null
        ? null
        : box.localToGlobal(Offset.zero) & box.size;
    final below =
        trigger == null ||
        trigger.bottom + 220 <= MediaQuery.sizeOf(context).height;
    final entry = OverlayEntry(
      builder: (context) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => unawaited(_close()),
            ),
          ),
          CompositedTransformFollower(
            link: _link,
            targetAnchor: below ? Alignment.bottomRight : Alignment.topRight,
            followerAnchor: below ? Alignment.topRight : Alignment.bottomRight,
            offset: Offset(0, below ? 6 : -6),
            child: AnimatedBuilder(
              animation: _fade,
              builder: (context, child) => Opacity(
                opacity: _fade.value.clamp(0.0, 1.0),
                child: Transform.translate(
                  offset: Offset(
                    0,
                    8 * (1 - Curves.easeOutCubic.transform(_fade.value)),
                  ),
                  child: child,
                ),
              ),
              child: _buildPanel(),
            ),
          ),
        ],
      ),
    );
    overlay.insert(entry);
    setState(() {
      _entry = entry;
      _open = true;
    });
    _fade.forward(from: 0);
  }

  Future<void> _close() async {
    if (!_open) return;
    setState(() => _open = false);
    await _fade.reverse();
    if (mounted && !_open) {
      _entry?.remove();
      _entry = null;
    }
  }

  void _toggleDay(int day) {
    final next = {...widget.selected};
    next.contains(day) ? next.remove(day) : next.add(day);
    widget.onChanged(next);
  }

  Widget _buildPanel() {
    // 面板挂在浮层里，父级重建带不动它 —— 用 `StatefulBuilder` 点一颗刷一下，
    // `widget.selected` 每次都读最新的。
    return StatefulBuilder(
      builder: (context, setPanelState) => DwoPopupPanel(
        width: DwoMetrics.taskMonthPanelWidth,
        child: DwoPopupGroup(
          children: [
            Wrap(
              spacing: DwoMetrics.editorDayGap,
              runSpacing: DwoMetrics.editorDayGap,
              children: [
                for (var day = 1; day <= 31; day++)
                  TaskNumberChip(
                    value: day,
                    selected: widget.selected.contains(day),
                    onTap: () {
                      _toggleDay(day);
                      setPanelState(() {});
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final days = widget.selected.toList()..sort();
    final label = days.isEmpty
        ? context.tr('未选择')
        : DwoL10n.of(context).isEnglish
        ? 'Days ${days.join(', ')}'
        : '${days.join('、')} 号';

    return CompositedTransformTarget(
      link: _link,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggle,
          child: Row(
            spacing: DwoMetrics.taskChipGap,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Text(
                  label,
                  style: DwoText.rowValue.copyWith(color: dwo.textPrimary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Icon(
                _open ? FLucideIcons.chevronUp : FLucideIcons.chevronDown,
                size: DwoMetrics.editorValueChevron,
                color: dwo.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 「每月」那一排号里的一格（30×30 的小方块，多选）。
class TaskNumberChip extends StatelessWidget {
  const TaskNumberChip({
    super.key,
    required this.value,
    required this.selected,
    required this.onTap,
  });

  final int value;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: DwoMetrics.taskDayNumber,
          height: DwoMetrics.taskDayNumber,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? dwo.accent : dwo.glassInset,
            borderRadius: BorderRadius.circular(DwoMetrics.taskDayNumberRadius),
            border: Border.all(color: selected ? dwo.accent : dwo.borderSoft),
          ),
          child: Text(
            '$value',
            style: DwoText.dayLabel.copyWith(
              fontSize: 12,
              color: selected ? dwo.onAccent : dwo.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// 一次性任务挑「什么时候」：`日期` / `时间` 两格并排，各弹各的浮层。
///
/// 不再套一层弹窗 —— 表单里直接看得见挑好的年月日与时分：[DwoCalendarPicker]
/// 翻月选日、[DwoTimePicker] 拨时与分，选完立刻落到草稿，没有 `确定` / `取消`。
/// 回出去的是**本地时区**的 [DateTime]（后端 `when.at` 落盘时再转 UTC）。
class TaskDateTimeField extends StatelessWidget {
  const TaskDateTimeField({
    super.key,
    required this.value,
    required this.onChanged,
    this.fallback,
  });

  /// 当前值；null 表示还没挑过（按 [fallback] 起一格）。
  final DateTime? value;

  final ValueChanged<DateTime> onChanged;

  /// 还没挑过时从哪个时刻起步（默认半小时后）。
  final DateTime? fallback;

  @override
  Widget build(BuildContext context) {
    final at =
        value ?? fallback ?? DateTime.now().add(const Duration(minutes: 30));
    return Padding(
      key: const ValueKey('task-once-at'),
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: DwoMetrics.editorTimeGap,
        children: [
          Expanded(
            child: _DatePopoverField(value: at, onChanged: onChanged),
          ),
          Expanded(
            child: _TimePopoverField(value: at, onChanged: onChanged),
          ),
        ],
      ),
    );
  }
}

/// 一颗下拉字段：`图标 + 值 + chevron`，高 40、圆角 9、`$glass-inset` 底。
class _PopoverFieldBox extends StatelessWidget {
  const _PopoverFieldBox({
    super.key,
    required this.icon,
    required this.text,
    required this.onTap,
  });

  final IconData icon;
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: Container(
          height: DwoMetrics.fieldHeight,
          padding: DwoMetrics.fieldPadding,
          decoration: BoxDecoration(
            color: dwo.glassInset,
            borderRadius: BorderRadius.circular(DwoMetrics.fieldRadius),
            border: Border.all(
              color: dwo.borderSoft,
              width: DwoMetrics.hairlineOf(context),
            ),
          ),
          child: Row(
            children: [
              Icon(icon, size: 16, color: dwo.textSecondary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.rowValue.copyWith(color: dwo.textPrimary),
                ),
              ),
              Icon(
                FLucideIcons.chevronDown,
                size: DwoMetrics.editorValueChevron,
                color: dwo.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 复用 [DwoAnimatedPopupEntry] 与 [DwoPopupPlacement] 的轻量锚点浮层。
class _DwoFieldPopover extends StatefulWidget {
  const _DwoFieldPopover({
    required this.panelWidth,
    required this.panelHeight,
    required this.anchorBuilder,
    required this.panelBuilder,
  });

  final double panelWidth;
  final double panelHeight;
  final Widget Function(VoidCallback toggle) anchorBuilder;
  final Widget Function(VoidCallback close) panelBuilder;

  @override
  State<_DwoFieldPopover> createState() => _DwoFieldPopoverState();
}

class _DwoFieldPopoverState extends State<_DwoFieldPopover>
    with SingleTickerProviderStateMixin {
  final LayerLink _link = LayerLink();
  late final DwoAnimatedPopupEntry _popup = DwoAnimatedPopupEntry(vsync: this);

  @override
  void didUpdateWidget(covariant _DwoFieldPopover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_popup.isMounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _popup.markNeedsBuild();
      });
    }
  }

  @override
  void dispose() {
    _popup.dispose();
    super.dispose();
  }

  void _toggle() {
    if (_popup.isOpen) {
      _popup.hide();
      return;
    }
    final overlay = Overlay.maybeOf(context);
    final anchor = context.findRenderObject();
    if (overlay == null || anchor is! RenderBox) return;
    final placement = DwoPopupPlacement(
      context: context,
      overlay: overlay,
      anchor: anchor,
      height: widget.panelHeight,
      width: widget.panelWidth,
    );
    _popup.show(
      overlay,
      (_) => Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _popup.hide,
            ),
          ),
          CompositedTransformFollower(
            link: _link,
            targetAnchor: placement.targetAnchor,
            followerAnchor: placement.followerAnchor,
            offset: placement.offset,
            child: DwoPopupTransition(
              animation: _popup.animation,
              slideOffset: Offset(0, placement.openAbove ? -6 : 6),
              child: DwoPopupPanel(
                width: placement.popupWidth,
                child: widget.panelBuilder(_popup.hide),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return CompositedTransformTarget(
      link: _link,
      child: widget.anchorBuilder(_toggle),
    );
  }
}

/// 轻量月历选择器（替代 `forui` 的 `FCalendar`）。
class DwoCalendarPicker extends StatefulWidget {
  const DwoCalendarPicker({
    super.key,
    this.minimum,
    this.maximum,
    required this.value,
    required this.onSelected,
  });

  final DateTime value;
  final DateTime? minimum, maximum;
  final ValueChanged<DateTime> onSelected;

  @override
  State<DwoCalendarPicker> createState() => _DwoCalendarPickerState();
}

class _DwoCalendarPickerState extends State<DwoCalendarPicker> {
  static const _zhWeekdays = ['一', '二', '三', '四', '五', '六', '日'];
  static const _enWeekdays = ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'];
  static const _enMonths = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  late DateTime _month = DateTime(widget.value.year, widget.value.month);

  void _shiftMonth(int delta) {
    setState(() {
      _month = DateTime(_month.year, _month.month + delta);
    });
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final isEnglish = DwoL10n.of(context).isEnglish;
    final weekdays = isEnglish ? _enWeekdays : _zhWeekdays;
    final monthLabel = isEnglish
        ? '${_enMonths[_month.month - 1]} ${_month.year}'
        : '${_month.year} 年 ${_month.month} 月';
    final firstWeekday = DateTime(_month.year, _month.month, 1).weekday;
    final leadingBlanks = firstWeekday - 1;
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    final rowCount = (leadingBlanks + daysInMonth + 6) ~/ 7;
    final now = DateTime.now();

    return Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              _CalendarNavButton(
                icon: FLucideIcons.chevronLeft,
                onTap: () => _shiftMonth(-1),
              ),
              Expanded(
                child: Text(
                  monthLabel,
                  textAlign: TextAlign.center,
                  style: DwoText.sectionHead.copyWith(color: dwo.textPrimary),
                ),
              ),
              _CalendarNavButton(
                icon: FLucideIcons.chevronRight,
                onTap: () => _shiftMonth(1),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              for (final label in weekdays)
                Expanded(
                  child: Center(
                    child: Text(
                      label,
                      style: DwoText.hint.copyWith(color: dwo.textSecondary),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          for (var row = 0; row < rowCount; row++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  for (var col = 0; col < 7; col++)
                    Expanded(
                      child: _buildDayCell(
                        context,
                        row * 7 + col - leadingBlanks + 1,
                        daysInMonth,
                        now,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildDayCell(
    BuildContext context,
    int day,
    int daysInMonth,
    DateTime now,
  ) {
    if (day < 1 || day > daysInMonth) {
      return const SizedBox(height: 34);
    }
    final dwo = context.dwo;
    final date = DateTime(_month.year, _month.month, day);
    if ((widget.minimum != null &&
            date.isBefore(DateUtils.dateOnly(widget.minimum!))) ||
        (widget.maximum != null &&
            date.isAfter(DateUtils.dateOnly(widget.maximum!)))) {
      return SizedBox(
        height: 34,
        child: Center(
          child: Text(
            '$day',
            style: DwoText.dayLabel.copyWith(
              color: dwo.textSecondary.withValues(alpha: .45),
            ),
          ),
        ),
      );
    }
    final selected =
        widget.value.year == _month.year &&
        widget.value.month == _month.month &&
        widget.value.day == day;
    final isToday =
        now.year == _month.year && now.month == _month.month && now.day == day;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => widget.onSelected(date),
        child: Container(
          height: 34,
          margin: const EdgeInsets.symmetric(horizontal: 2),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? dwo.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: !selected && isToday
                ? Border.all(color: dwo.borderSoft)
                : null,
          ),
          child: Text(
            '$day',
            style: DwoText.dayLabel.copyWith(
              color: selected ? dwo.onAccent : dwo.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}

class _CalendarNavButton extends StatelessWidget {
  const _CalendarNavButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: SizedBox(
          width: 28,
          height: 28,
          child: Icon(icon, size: 15, color: dwo.textSecondary),
        ),
      ),
    );
  }
}

/// 轻量 24 小时制时分滚轮选择器（替代 `forui` 的 `FTimePicker`）。
class DwoTimePicker extends StatefulWidget {
  const DwoTimePicker({
    super.key,
    required this.hour,
    required this.minute,
    required this.onChanged,
  });

  final int hour;
  final int minute;
  final void Function(int hour, int minute) onChanged;

  @override
  State<DwoTimePicker> createState() => _DwoTimePickerState();
}

class _DwoTimePickerState extends State<DwoTimePicker> {
  static const _itemExtent = 34.0;
  late int _hour = widget.hour.clamp(0, 23);
  late int _minute = widget.minute.clamp(0, 59);
  late final FixedExtentScrollController _hourController =
      FixedExtentScrollController(initialItem: _hour);
  late final FixedExtentScrollController _minuteController =
      FixedExtentScrollController(initialItem: _minute);

  @override
  void dispose() {
    _hourController.dispose();
    _minuteController.dispose();
    super.dispose();
  }

  Widget _buildWheel({
    required FixedExtentScrollController controller,
    required int count,
    required int selected,
    required ValueChanged<int> onChanged,
  }) {
    final dwo = context.dwo;
    return Expanded(
      child: ListWheelScrollView.useDelegate(
        controller: controller,
        itemExtent: _itemExtent,
        diameterRatio: 1.5,
        perspective: 0.002,
        physics: const FixedExtentScrollPhysics(),
        onSelectedItemChanged: onChanged,
        childDelegate: ListWheelChildBuilderDelegate(
          childCount: count,
          builder: (context, index) {
            final active = index == selected;
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => controller.animateToItem(
                index,
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOutCubic,
              ),
              child: Center(
                child: Text(
                  index.toString().padLeft(2, '0'),
                  style: (active ? DwoText.sectionHead : DwoText.bodySmall)
                      .copyWith(
                        color: active ? dwo.textPrimary : dwo.textSecondary,
                      ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return SizedBox(
      width: 180,
      height: 168,
      child: Stack(
        alignment: Alignment.center,
        children: [
          IgnorePointer(
            child: Container(
              height: _itemExtent,
              margin: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: dwo.rowFill,
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                _buildWheel(
                  controller: _hourController,
                  count: 24,
                  selected: _hour,
                  onChanged: (hour) {
                    setState(() => _hour = hour);
                    widget.onChanged(_hour, _minute);
                  },
                ),
                Text(
                  ':',
                  style: DwoText.sectionHead.copyWith(color: dwo.textSecondary),
                ),
                _buildWheel(
                  controller: _minuteController,
                  count: 60,
                  selected: _minute,
                  onChanged: (minute) {
                    setState(() => _minute = minute);
                    widget.onChanged(_hour, _minute);
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 「日期」那一格：点开是一张轻量月历。
class _DatePopoverField extends StatelessWidget {
  const _DatePopoverField({required this.value, required this.onChanged});

  final DateTime value;
  final ValueChanged<DateTime> onChanged;

  @override
  Widget build(BuildContext context) {
    return DwoField(
      label: context.tr('日期'),
      child: _DwoFieldPopover(
        panelWidth: 300,
        panelHeight: 286,
        anchorBuilder: (toggle) => _PopoverFieldBox(
          key: const ValueKey('task-once-date'),
          icon: FLucideIcons.calendar,
          text: _dateLabel(value),
          onTap: toggle,
        ),
        panelBuilder: (close) => DwoCalendarPicker(
          value: value,
          onSelected: (date) {
            onChanged(
              DateTime(
                date.year,
                date.month,
                date.day,
                value.hour,
                value.minute,
              ),
            );
            close();
          },
        ),
      ),
    );
  }
}

/// 「时间」那一格：点开是时分滚轮。
class _TimePopoverField extends StatelessWidget {
  const _TimePopoverField({required this.value, required this.onChanged});

  final DateTime value;
  final ValueChanged<DateTime> onChanged;

  @override
  Widget build(BuildContext context) {
    return DwoField(
      label: context.tr('时间'),
      child: _DwoFieldPopover(
        panelWidth: 180,
        panelHeight: 168,
        anchorBuilder: (toggle) => _PopoverFieldBox(
          key: const ValueKey('task-once-time'),
          icon: FLucideIcons.clock,
          text: taskClock(value),
          onTap: toggle,
        ),
        panelBuilder: (_) => DwoTimePicker(
          hour: value.hour,
          minute: value.minute,
          onChanged: (hour, minute) {
            onChanged(
              DateTime(value.year, value.month, value.day, hour, minute),
            );
          },
        ),
      ),
    );
  }
}

String _dateLabel(DateTime at) =>
    '${at.year}-${at.month.toString().padLeft(2, '0')}-'
    '${at.day.toString().padLeft(2, '0')}';
