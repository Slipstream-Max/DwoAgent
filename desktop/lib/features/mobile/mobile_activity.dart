import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../app_shell/toast.dart';
import '../../daemon/daemon_connection.dart';
import '../../design/dwo_theme.dart';
import '../../design/tokens/dwo_typography.dart';
import '../../l10n/dwo_l10n.dart';
import '../shell/data/chat_presenter.dart';
import '../shell/model/chat_models.dart';
import '../shell/model/shell_models.dart';
import '../shell/state/chat_runtime.dart';
import '../shell/state/chat_state.dart';
import '../shell/state/session_artifacts.dart';
import '../shell/state/shell_controller.dart';
import '../shell/widget/chat_download.dart';
import 'mobile_sheets.dart';
import 'mobile_terminal.dart';
import 'mobile_tokens.dart';

export 'mobile_activity_details.dart';

/// The panel is deliberately not another terminal. Rows open a transcript
/// or navigate to a peer. Stopping a task always requires explicit confirmation.
Future<void> showMobileActivity(BuildContext context, String sessionId) async {
  final scope = ProviderScope.containerOf(context, listen: false);
  final result = await showMobileBottomSheet<Object>(
    context: context,
    builder: (_) => _ActivitySheet(sessionId),
  );
  if (!context.mounted ||
      scope.read(shellControllerProvider).activeTab?.sessionId != sessionId) {
    return;
  }
  if (result is ShellChatRun) {
    await showMobileCommandOutput(context, result, sessionId: sessionId);
  } else if (result is String) {
    final opened = await scope
        .read(shellControllerProvider.notifier)
        .openSessionByIdAfterRefresh(result);
    if (!opened && context.mounted) {
      scope
          .read(toastProvider.notifier)
          .show(context.tr('无法打开会话'), isError: true);
    }
  }
}

enum _Group { files, artifacts, plan, children, tasks, notes }

typedef _Note = ({String id, String? title, bool incoming, String? message});

class _ActivitySheet extends ConsumerStatefulWidget {
  const _ActivitySheet(this.id);
  final String id;
  @override
  ConsumerState<_ActivitySheet> createState() => _ActivitySheetState();
}

class _ActivitySheetState extends ConsumerState<_ActivitySheet> {
  _Group? _expanded;
  bool _changed = false;
  String? _file;
  List<_Note> _notes = const [];
  bool _loading = true, _failed = false;
  @override
  void initState() {
    super.initState();
    unawaited(_readNotes());
  }

  Future<void> _readNotes() async {
    final connection = ref.read(daemonConnectionProvider);
    try {
      if (connection == null) return;
      final response = await connection.rpc.sessionGet(widget.id);
      if (!mounted ||
          !identical(connection, ref.read(daemonConnectionProvider))) {
        return;
      }
      final data = response['a2a'];
      if (data is! Map) return;
      final notes = <_Note>[];
      void add(Object? items, bool incoming) {
        if (items is! List) return;
        for (final item in items.whereType<Map>()) {
          final id = (incoming ? item['from'] : item['to'] ?? item['responder'])
              ?.toString();
          if (id == null || id.isEmpty) continue;
          notes.add((
            id: id,
            title: item['title']?.toString(),
            incoming: incoming,
            message: item['message']?.toString(),
          ));
        }
      }

      add(data['todoReplies'], true);
      add(data['outboundWaiting'] ?? data['waitingContacts'], false);
      _notes = notes;
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _stop(String id, String title, {bool child = false}) async {
    final connection = ref.read(daemonConnectionProvider);
    if (connection == null) return;
    final ok = await showMobileConfirmDialog(
      context,
      title: context.tr(child ? '停止子会话？' : '停止后台任务？'),
      message: title,
      confirmLabel: context.tr('停止'),
      danger: true,
    );
    if (!mounted ||
        ok != true ||
        !identical(connection, ref.read(daemonConnectionProvider))) {
      return;
    }
    try {
      if (child) {
        await connection.rpc.sessionCancel(id);
      } else {
        await connection.rpc.call(
          'session.killTerminal',
          params: {'sessionId': widget.id, 'terminalId': id},
        );
      }
    } catch (error) {
      if (mounted) {
        ref.read(toastProvider.notifier).show(error.toString(), isError: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final id = widget.id;
    final shell = ref.watch(shellControllerProvider);
    final view = ref.watch(acpSessionProvider(id));
    final turn = ref.watch(chatForSessionProvider(id))?.lastOrNull;
    final remote = ref.watch(
      daemonConnectionProvider.select((c) => c?.profile.isLocal == false),
    );
    final artifactState = remote
        ? ref.watch(sessionArtifactsProvider(id))
        : null;
    final artifacts = artifactState?.value;
    void download(String path) {
      if (ref.read(daemonConnectionProvider)?.profile.isLocal != false) return;
      unawaited(downloadChatFile(context, ref, path, sessionId: id));
    }

    final files = <String, List<ShellChatEdit>>{};
    for (final block
        in turn?.blocks.whereType<ShellChatToolGroup>() ??
            const <ShellChatToolGroup>[]) {
      for (final edit in block.tools.whereType<ShellChatEdit>()) {
        if (edit.failed || edit.path.trim().isEmpty) continue;
        final path = edit.path.split(' → ').last.trim();
        (files[path] ??= []).add(edit);
      }
    }
    final raw = view?.plan?['entries'];
    final plan = raw is List ? raw.whereType<Map>().toList() : const <Map>[];
    final done = plan.where((step) => step['status'] == 'completed').length;
    final children = <String, ShellSession>{
      for (final child
          in shell.sessionById(id)?.children ?? const <ShellSession>[])
        child.id: child,
    };
    view?.subagents.forEach((childId, data) {
      children.putIfAbsent(
        childId,
        () => ShellSession(
          id: childId,
          title: data['title']?.toString() ?? childId,
          running: data['status'] == 'running',
          agent: true,
          hasConversation: true,
        ),
      );
    });
    final tasks = view == null
        ? const <ShellChatRun>[]
        : collectBackgroundTasks(view);
    final selected = _changed
        ? _expanded
        : plan.isNotEmpty
        ? _Group.plan
        : tasks.isNotEmpty
        ? _Group.tasks
        : null;
    Widget loading() => SizedBox.square(
      dimension: 14,
      child: CircularProgressIndicator(strokeWidth: 1.7, color: dwo.accent),
    );
    Widget badge(String value) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: dwo.rowFill,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Text(
        value,
        style: DwoText.hint.copyWith(
          color: dwo.textSecondary,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
    Widget delta(Iterable<ShellChatEdit> changes) => Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 7,
      children: [
        Text(
          '+${changes.fold<int>(0, (count, file) => count + file.effectiveAddedLines)}',
          style: DwoText.monoSmall.copyWith(color: dwo.chatDiffAddText),
        ),
        Text(
          '−${changes.fold<int>(0, (count, file) => count + file.effectiveRemovedLines)}',
          style: DwoText.monoSmall.copyWith(color: dwo.chatDiffDelText),
        ),
      ],
    );
    Widget section(
      _Group group,
      IconData icon,
      String title,
      int count, {
      List<Widget> Function()? body,
      Widget? trailing,
    }) {
      final open = selected == group && count > 0;
      return SliverList.list(
        children: [
          if (group != _Group.files) Divider(height: 1, color: dwo.divider),
          Semantics(
            expanded: open,
            child: InkWell(
              key: ValueKey('mobile-activity-${group.name}'),
              onTap: count == 0
                  ? null
                  : () => setState(() {
                      _changed = true;
                      _expanded = open ? null : group;
                      _file = null;
                    }),
              child: SizedBox(
                height: 48,
                child: Row(
                  spacing: 10,
                  children: [
                    Icon(icon, size: 17, color: dwo.textSecondary),
                    Expanded(
                      child: Text(
                        context.tr(title),
                        style: DwoText.rowTitle.copyWith(
                          fontSize: 14,
                          color: dwo.textPrimary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    trailing ?? badge('$count'),
                    SizedBox(
                      width: 16,
                      child: count == 0
                          ? null
                          : Icon(
                              open
                                  ? FLucideIcons.chevronDown
                                  : FLucideIcons.chevronRight,
                              size: 15,
                              color: dwo.textSecondary,
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (open && body != null) ...body(),
        ],
      );
    }

    Widget row(
      IconData icon,
      String text, {
      String? detail,
      Widget? end,
      VoidCallback? onTap,
      VoidCallback? onDownload,
      VoidCallback? stop,
      bool mono = false,
    }) {
      return Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: 10,
                  horizontal: 4,
                ),
                child: Row(
                  spacing: 9,
                  children: [
                    Icon(icon, size: 16, color: dwo.textSecondary),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            text,
                            style: (mono ? DwoText.mono : DwoText.bodySmall)
                                .copyWith(color: dwo.textPrimary),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (detail?.isNotEmpty == true)
                            Text(
                              detail!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: DwoText.hint.copyWith(
                                color: dwo.textSecondary,
                              ),
                            ),
                        ],
                      ),
                    ),
                    ?end,
                  ],
                ),
              ),
            ),
          ),
          if (onDownload != null)
            IconButton(
              icon: Icon(
                FLucideIcons.download,
                size: 17,
                color: dwo.textPrimary,
              ),
              tooltip: context.tr('下载文件'),
              onPressed: onDownload,
            ),
          if (stop != null)
            IconButton(
              icon: Icon(FLucideIcons.square, size: 15, color: dwo.textPrimary),
              tooltip: context.tr('停止'),
              onPressed: stop,
            ),
        ],
      );
    }

    return Material(
      color: Colors.transparent,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .54,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            MobileSheetHeader(title: context.tr('活动详情')),
            Flexible(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(21, 0, 21, 12),
                child: CustomScrollView(
                  shrinkWrap: true,
                  slivers: [
                    section(
                      _Group.files,
                      FLucideIcons.fileDiff,
                      '本轮修改',
                      files.length,
                      body: () => [
                        for (final entry in files.entries) ...[
                          row(
                            FLucideIcons.fileText,
                            entry.key.split(RegExp(r'[/\\]+')).last,
                            onTap: () => setState(
                              () =>
                                  _file = _file == entry.key ? null : entry.key,
                            ),
                            onDownload:
                                remote &&
                                    !entry.value.last.running &&
                                    entry.value.last.verb != '删除'
                                ? () => download(entry.key)
                                : null,
                            end: delta(entry.value),
                          ),
                          if (_file == entry.key)
                            _DiffList(path: entry.key, edits: entry.value),
                        ],
                      ],
                      trailing: files.isEmpty
                          ? null
                          : delta(files.values.expand((list) => list)),
                    ),
                    if (artifactState != null)
                      section(
                        _Group.artifacts,
                        FLucideIcons.package,
                        artifacts?.partial == true ? '已加载的产物' : '全部产物',
                        artifacts?.paths.length ?? 0,
                        trailing: artifactState.isLoading
                            ? loading()
                            : artifactState.hasError
                            ? TextButton(
                                onPressed: () => ref.invalidate(
                                  sessionArtifactsProvider(id),
                                ),
                                child: Text(context.tr('重试')),
                              )
                            : null,
                      ),
                    // Keep large histories in the sheet's one scroll viewport.
                    if (selected == _Group.artifacts && artifacts != null)
                      SliverList.builder(
                        itemCount: artifacts.paths.length,
                        itemBuilder: (_, i) {
                          final path = artifacts.paths[i];
                          return Tooltip(
                            message: path,
                            child: row(
                              FLucideIcons.fileText,
                              artifacts.labels[i],
                              onTap: () => download(path),
                              end: Icon(
                                FLucideIcons.download,
                                size: 17,
                                semanticLabel: context.tr('下载文件'),
                                color: dwo.textPrimary,
                              ),
                            ),
                          );
                        },
                      ),
                    section(
                      _Group.plan,
                      FLucideIcons.listChecks,
                      '任务进度',
                      plan.length,
                      body: () => [
                        for (final item in plan)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: 7,
                              horizontal: 4,
                            ),
                            child: Row(
                              spacing: 9,
                              children: [
                                if (item['status'] == 'in_progress')
                                  loading()
                                else
                                  Icon(
                                    item['status'] == 'completed'
                                        ? FLucideIcons.circleCheck
                                        : FLucideIcons.circle,
                                    color: dwo.textSecondary,
                                    size: 16,
                                  ),
                                Expanded(
                                  child: Text(
                                    item['content']?.toString() ?? '',
                                    style: DwoText.bodySmall.copyWith(
                                      color: item['status'] == 'in_progress'
                                          ? dwo.accent
                                          : dwo.textSecondary,
                                      decoration: item['status'] == 'completed'
                                          ? TextDecoration.lineThrough
                                          : null,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                      trailing: plan.isEmpty
                          ? null
                          : Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 9,
                              children: [
                                SizedBox(
                                  width: 50,
                                  height: 4,
                                  child: LinearProgressIndicator(
                                    value: done / plan.length,
                                    borderRadius: BorderRadius.circular(2),
                                    color: dwo.accent,
                                    backgroundColor: dwo.divider,
                                  ),
                                ),
                                badge('$done/${plan.length}'),
                              ],
                            ),
                    ),
                    section(
                      _Group.children,
                      FLucideIcons.bot,
                      '子会话',
                      children.length,
                      body: () => [
                        for (final child in children.values)
                          row(
                            FLucideIcons.bot,
                            child.title,
                            end: child.running ? loading() : null,
                            stop: child.running
                                ? () =>
                                      _stop(child.id, child.title, child: true)
                                : null,
                            onTap: () => Navigator.pop(context, child.id),
                          ),
                      ],
                    ),
                    section(
                      _Group.tasks,
                      FLucideIcons.squareTerminal,
                      '后台任务',
                      tasks.length,
                      body: () => [
                        for (final task in tasks)
                          row(
                            FLucideIcons.terminal,
                            task.command.isEmpty
                                ? task.displayTitle
                                : task.command,
                            mono: true,
                            end: task.running ? loading() : badge(task.status),
                            stop: task.running && task.terminalId != null
                                ? () =>
                                      _stop(task.terminalId!, task.displayTitle)
                                : null,
                            onTap: () => Navigator.pop(context, task),
                          ),
                      ],
                    ),
                    section(
                      _Group.notes,
                      FLucideIcons.messageSquare,
                      '会话留言',
                      _notes.length,
                      body: () => [
                        for (final note in _notes)
                          row(
                            note.incoming
                                ? FLucideIcons.arrowDownLeft
                                : FLucideIcons.arrowUpRight,
                            shell.sessionById(note.id)?.title ??
                                note.title ??
                                note.id,
                            detail: note.message,
                            end: badge(
                              context.tr(note.incoming ? '待回复' : '等待回复'),
                            ),
                            onTap: () => Navigator.pop(context, note.id),
                          ),
                      ],
                      trailing: _loading
                          ? loading()
                          : _failed
                          ? TextButton(
                              onPressed: () {
                                setState(() {
                                  _loading = true;
                                  _failed = false;
                                });
                                unawaited(_readNotes());
                              },
                              child: Text(context.tr('重试')),
                            )
                          : null,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DiffList extends StatelessWidget {
  const _DiffList({required this.path, required this.edits});
  final String path;
  final List<ShellChatEdit> edits;
  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final lines = edits.expand((file) => file.reviewDiff ?? file.diff).toList();
    return Container(
      constraints: const BoxConstraints(maxHeight: 210),
      decoration: BoxDecoration(
        color: dwo.rowFill,
        borderRadius: BorderRadius.circular(13),
      ),
      clipBehavior: Clip.antiAlias,
      margin: const EdgeInsets.only(bottom: 9),
      child: ListView.builder(
        primary: false,
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 5),
        itemCount: lines.length + 1,
        itemBuilder: (_, i) {
          if (i == 0) {
            return Padding(
              padding: const EdgeInsets.all(8),
              child: SelectableText(
                path,
                style: DwoText.monoSmall.copyWith(color: dwo.textSecondary),
              ),
            );
          }
          final line = lines[i - 1];
          final added = line.kind == ShellChatDiffKind.added,
              removed = line.kind == ShellChatDiffKind.removed;
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            color: added
                ? dwo.chatDiffAddSurface
                : removed
                ? dwo.chatDiffDelSurface
                : null,
            child: Text(
              '${line.sign} ${line.text}',
              style: DwoText.monoSmall.copyWith(
                fontFamily: DwoFonts.mono,
                fontFamilyFallback: DwoFonts.monoFallback,
                color: added
                    ? dwo.chatDiffAddText
                    : removed
                    ? dwo.chatDiffDelText
                    : dwo.textSecondary,
              ),
            ),
          );
        },
      ),
    );
  }
}
