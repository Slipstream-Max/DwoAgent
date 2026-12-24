import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../app_shell/toast.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_action.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/components/dwo_step_spinner.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../openui/session.dart';
import '../../openui/book.dart' show SessionPages;
import '../data/chat_file_opener.dart';
import '../data/chat_presenter.dart';
import '../data/workspace_opener.dart';
import '../model/chat_models.dart';
import '../model/workspace.dart';

import '../model/shell_models.dart';
import '../state/chat_runtime.dart';
import '../state/chat_state.dart';
import '../state/composer_state.dart';
import '../state/mini_window.dart';
import '../state/session_artifacts.dart';
import '../state/shell_controller.dart';
import 'chat_code_text.dart';
import 'chat_download.dart';
import 'session_activity.dart'
    show
        SessionActivity,
        approvalDotColor,
        markSessionSeen,
        sessionSummaryActivity,
        showsTurnDot,
        watchSessionActivity;

part 'capsule/capsule_widgets.dart';
part 'capsule/session_details.dart';
part 'capsule/workspace_activity.dart';

class _PendingSessionMessage {
  const _PendingSessionMessage({
    required this.peerId,
    required this.peerTitle,
    required this.inbound,
    this.preview,
  });

  final String peerId;
  final String peerTitle;
  final bool inbound;
  final String? preview;
}

class _OverviewFileStat {
  const _OverviewFileStat({
    required this.path,
    required this.fileName,
    required this.added,
    required this.removed,
    required this.downloadable,
  });

  final String path;
  final String fileName;
  final int added;
  final int removed;
  final bool downloadable;
}

/// 聊天工作区右上角的会话轨迹和活动详情。分屏时每个窗格独立展示。
class ChatSessionCapsule extends ConsumerStatefulWidget {
  const ChatSessionCapsule({
    super.key,
    required this.conversation,
    this.above,
    this.inline = false,
  });
  final bool inline;

  final List<ShellChatTurn> conversation;
  final Widget? above;

  @override
  ConsumerState<ChatSessionCapsule> createState() => _ChatSessionCapsuleState();
}

class _ChatSessionCapsuleState extends ConsumerState<ChatSessionCapsule>
    with SingleTickerProviderStateMixin {
  final _link = LayerLink();
  final _tapGroupId = Object();
  late final _overview = DwoAnimatedPopupEntry(vsync: this);

  bool _changesExpanded = false;
  bool _viewsExpanded = false;
  bool _planExpanded = true;
  bool _subagentsExpanded = true;
  bool _bgTasksExpanded = true;
  bool _messagesExpanded = true;
  final Set<String> _openTaskIds = <String>{};
  final Set<String> _seenTaskIds = <String>{};
  String? _confirmStopTaskId;

  List<_PendingSessionMessage>? _fetchedA2a;
  String? _fetchedA2aSessionId;

  @override
  void dispose() {
    _overview.dispose();
    super.dispose();
  }

  String? _resolveTabId(ShellState shell) =>
      ref.read(composerTargetTabProvider) ?? shell.activeTabId;

  void _toggleOverview(String sessionId) {
    if (_overview.isOpen) {
      _removeOverlay();
      return;
    }
    final overlay = Overlay.of(context, rootOverlay: true);
    _overview.show(overlay, (_) => _buildOverlay());
    setState(() {});
    unawaited(_refreshA2aStatus(sessionId));
  }

  void _removeOverlay() {
    if (!_overview.isOpen) return;
    _overview.hide();
    setState(() {});
  }

  Future<void> _refreshA2aStatus(String sessionId) async {
    final connection = ref.read(daemonConnectionProvider);
    if (connection == null) return;
    try {
      final raw = await connection.rpc.sessionGet(sessionId);
      if (!mounted) return;
      final a2a = raw['a2a'];
      if (a2a is! Map) return;
      final shell = ref.read(shellControllerProvider);
      final parsed = <_PendingSessionMessage>[];

      final todoReplies = a2a['todoReplies'];
      if (todoReplies is List) {
        for (final item in todoReplies.whereType<Map>()) {
          final from = item['from']?.toString() ?? '';
          if (from.isEmpty) continue;
          final title =
              shell.sessionById(from)?.title ??
              (item['title'] is String &&
                      (item['title'] as String).trim().isNotEmpty
                  ? item['title'] as String
                  : from);
          parsed.add(
            _PendingSessionMessage(
              peerId: from,
              peerTitle: title,
              inbound: true,
              preview: item['message']?.toString(),
            ),
          );
        }
      }

      final outbound = a2a['outboundWaiting'] ?? a2a['waitingContacts'];
      if (outbound is List) {
        for (final item in outbound.whereType<Map>()) {
          final to = (item['to'] ?? item['responder'])?.toString() ?? '';
          if (to.isEmpty) continue;
          final title = shell.sessionById(to)?.title ?? to;
          parsed.add(
            _PendingSessionMessage(
              peerId: to,
              peerTitle: title,
              inbound: false,
              preview: item['message']?.toString(),
            ),
          );
        }
      }

      setState(() {
        _fetchedA2aSessionId = sessionId;
        _fetchedA2a = parsed;
      });
      _overview.markNeedsBuild();
    } catch (_) {
      // Ignore transient RPC errors; live ACP view fallback still renders.
    }
  }

  List<_PendingSessionMessage> _deriveLiveA2a(
    AcpSessionView? view,
    ShellState shell,
  ) {
    if (view == null) return const [];
    final inboundOpen = <String, _PendingSessionMessage>{};
    final outboundOpen = <String, _PendingSessionMessage>{};

    for (final entry in view.timeline) {
      if (entry.kind == 'message') {
        final msg = view.messages[entry.key];
        if (msg == null) continue;
        final dwo = msg.meta['dwo'];
        final relay = dwo is Map ? dwo['relay'] : null;
        if (msg.role == 'session_message' ||
            (dwo is Map && dwo['source'] == 'session')) {
          final relayMap = relay is Map ? relay : const {};
          final peerId =
              (relayMap['session_id'] ?? msg.senderSessionId)?.toString() ?? '';
          if (peerId.isEmpty) continue;
          final kind = relayMap['kind']?.toString() ?? 'prompt';
          final title =
              shell.sessionById(peerId)?.title ??
              (relayMap['title'] is String &&
                      (relayMap['title'] as String).trim().isNotEmpty
                  ? relayMap['title'] as String
                  : peerId);
          if (kind == 'prompt') {
            inboundOpen[peerId] = _PendingSessionMessage(
              peerId: peerId,
              peerTitle: title,
              inbound: true,
              preview: msg.text,
            );
          } else {
            outboundOpen.remove(peerId);
          }
        }
      } else if (entry.kind == 'tool') {
        final tool = view.tools[entry.id];
        if (tool == null || (tool.name ?? tool.title) != 'a2a') continue;
        if (tool.status == 'failed') continue;
        final input = tool.fields['rawInput'];
        final output = tool.fields['rawOutput'];
        final inputMap = input is Map ? input : const {};
        final outputMap = output is Map ? output : const {};
        final action = inputMap['action']?.toString() ?? '';
        if (action == 'send' || action == 'reply') {
          final to = inputMap['to']?.toString() ?? '';
          if (to.isEmpty) continue;
          if (inboundOpen.remove(to) != null || outputMap['settled'] == true) {
            continue;
          }
          final title =
              shell.sessionById(to)?.title ??
              (outputMap['title'] is String &&
                      (outputMap['title'] as String).trim().isNotEmpty
                  ? outputMap['title'] as String
                  : to);
          outboundOpen[to] = _PendingSessionMessage(
            peerId: to,
            peerTitle: title,
            inbound: false,
            preview: inputMap['message']?.toString(),
          );
        }
      }
    }
    return [...inboundOpen.values, ...outboundOpen.values];
  }

  List<_OverviewFileStat> _collectLatestChanges() {
    final lastTurn = widget.conversation.lastOrNull;
    if (lastTurn == null) return const [];
    final byPath = <String, _OverviewFileStat>{};
    for (final block in lastTurn.blocks) {
      if (block is! ShellChatToolGroup) continue;
      for (final tool in block.tools) {
        if (tool is! ShellChatEdit || tool.failed || tool.path.isEmpty) {
          continue;
        }
        final target = tool.path.split(' → ').last.trim();
        final fileName = target.split(RegExp(r'[/\\]+')).last;
        final added = tool.effectiveAddedLines;
        final removed = tool.effectiveRemovedLines;
        final prev = byPath[target];
        byPath[target] = _OverviewFileStat(
          path: target,
          fileName: fileName.isEmpty ? target : fileName,
          added: (prev?.added ?? 0) + added,
          removed: (prev?.removed ?? 0) + removed,
          downloadable: tool.verb != '删除' && !tool.running,
        );
      }
    }
    return byPath.values.toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final targetTabId = ref.watch(composerTargetTabProvider);
    final shell = ref.watch(shellControllerProvider);
    final tabId = targetTabId ?? shell.activeTabId;
    final tab = tabId == null
        ? null
        : shell.tabs.where((t) => t.id == tabId).firstOrNull;
    final sessionId = tab?.sessionId;
    if (tab == null || sessionId == null) return const SizedBox.shrink();

    final acpSession = ref.watch(activeAcpSessionProvider);
    final parent = shell.sessionById(sessionId);
    final subagents = parent?.children ?? const <ShellSession>[];
    final controller = ref.read(shellControllerProvider.notifier);
    SessionActivity activity(ShellSession session) => sessionSummaryActivity(
      session,
      summary: controller.sessionSummary(session.id),
    );
    final bgTasks = acpSession == null
        ? const <ShellChatRun>[]
        : collectBackgroundTasks(acpSession);
    final hasOverviewRunning =
        subagents.any((s) => activity(s) == SessionActivity.running) ||
        bgTasks.any((task) => task.running);
    final hasOverviewRequest =
        (parent != null && activity(parent) == SessionActivity.approval) ||
        subagents.any((s) => activity(s) == SessionActivity.approval);
    final hasOverviewCompleted =
        !hasOverviewRunning &&
        !hasOverviewRequest &&
        (subagents.any(showsTurnDot) ||
            bgTasks.indexed.any((entry) {
              final (index, task) = entry;
              final key = task.terminalId ?? '$index';
              return !task.running && !_seenTaskIds.contains(key);
            }));

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _overview.markNeedsBuild();
    });

    if (widget.inline) {
      final plan = acpSession?.plan?['entries'];
      return _activityRow(
        plan is List ? plan.whereType<Map>().toList() : const [],
        sessionId,
        hasOverviewRunning || hasOverviewRequest,
      );
    }
    final overviewActive = _overview.isOpen;
    final isLight = dwo.brightness == Brightness.light;

    final radius = BorderRadius.circular(DwoMetrics.shellChatCapsuleRadius);
    return CompositedTransformTarget(
      link: _link,
      child: Container(
        key: const ValueKey('chat-session-capsule'),
        width: DwoMetrics.shellChatCapsuleWidth,
        padding: const EdgeInsets.all(DwoMetrics.shellChatCapsulePadding),
        decoration: BoxDecoration(
          color: dwo.menu,
          borderRadius: radius,
          boxShadow: [
            BoxShadow(
              color: dwo.scrim.withValues(alpha: isLight ? 0.06 : 0.18),
              blurRadius: 10,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        // 描边叠在内容之上，不占布局 —— 否则 42 = 5 + 32 + 5 会被吃掉 2px。
        foregroundDecoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(
            color: dwo.borderSoft,
            width: DwoMetrics.hairlineOf(context),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: DwoMetrics.shellChatCapsuleGap,
          children: [
            ?widget.above,
            TapRegion(
              groupId: _tapGroupId,
              child: _CapsuleIconButton(
                key: const ValueKey('capsule-overview-btn'),
                tooltip: context.tr('活动详情'),
                active: overviewActive,
                onTap: () => _toggleOverview(sessionId),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Icon(
                      FLucideIcons.squareMenu,
                      size: DwoMetrics.shellChatCapsuleButtonIcon,
                      color: overviewActive
                          ? dwo.textPrimary
                          : dwo.textSecondary,
                    ),
                    if (hasOverviewRunning)
                      Positioned(
                        right: -3,
                        bottom: -3,
                        child: DwoStepSpinner(
                          key: const ValueKey('capsule-overview-spinner'),
                          size: 10,
                          color: dwo.accent,
                        ),
                      ),
                    if (hasOverviewRequest || hasOverviewCompleted)
                      Positioned(
                        top: -2,
                        right: -2,
                        child: Container(
                          key: const ValueKey('capsule-overview-dot'),
                          width: DwoMetrics.shellChatCapsuleDot,
                          height: DwoMetrics.shellChatCapsuleDot,
                          decoration: BoxDecoration(
                            color: hasOverviewRequest
                                ? approvalDotColor(context)
                                : dwo.accent,
                            shape: BoxShape.circle,
                          ),
                        ),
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

  Widget _buildOverlay() {
    if (!mounted) return const SizedBox.shrink();

    return Stack(
      children: [
        CompositedTransformFollower(
          link: _link,
          targetAnchor: Alignment.topLeft,
          followerAnchor: widget.inline
              ? Alignment.bottomLeft
              : Alignment.topRight,
          offset: widget.inline ? const Offset(0, -6) : const Offset(-8, 0),
          showWhenUnlinked: false,
          child: TapRegion(
            groupId: _tapGroupId,
            onTapOutside: (_) => _removeOverlay(),
            child: DwoPopupTransition(
              animation: _overview.animation,
              slideOffset: const Offset(6, 0),
              child: Material(
                type: MaterialType.transparency,
                child: widget.inline
                    ? _workspaceMenu()
                    : _buildOverviewPopover(),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildOverviewPopover() {
    final dwo = context.dwo;
    final shell = ref.read(shellControllerProvider);
    final controller = ref.read(shellControllerProvider.notifier);
    final tabId = _resolveTabId(shell);
    final tab = tabId == null
        ? null
        : shell.tabs.where((t) => t.id == tabId).firstOrNull;
    final sessionId = tab?.sessionId;
    if (tab == null || sessionId == null) return const SizedBox.shrink();

    final acpSession = ref.read(activeAcpSessionProvider);
    final cwd =
        (acpSession?.info['cwd'] as String?) ??
        controller.cwdForSession(sessionId);

    final changes = _collectLatestChanges();
    final totalAdded = changes.fold(0, (s, c) => s + c.added);
    final totalRemoved = changes.fold(0, (s, c) => s + c.removed);

    final subagents =
        shell.sessionById(sessionId)?.children ?? const <ShellSession>[];
    final bgTasks = acpSession == null
        ? const <ShellChatRun>[]
        : collectBackgroundTasks(acpSession);
    final messages = _fetchedA2aSessionId == sessionId && _fetchedA2a != null
        ? _fetchedA2a!
        : _deriveLiveA2a(acpSession, shell);
    final plan = acpSession?.plan;
    final planEntries = plan?['entries'] is List
        ? (plan!['entries'] as List).whereType<Map>().toList()
        : const <Map>[];
    final completedPlanCount = planEntries
        .where((entry) => entry['status'] == 'completed')
        .length;

    final connection = ref.read(daemonConnectionProvider);
    final remote = connection?.profile.isLocal == false;
    Future<void> openFile(String path) async {
      _removeOverlay();
      if (!identical(connection, ref.read(daemonConnectionProvider))) return;
      if (remote) {
        await downloadChatFile(
          context,
          ref,
          path,
          directory: cwd,
          sessionId: sessionId,
        );
        return;
      }
      if (connection == null && !controller.fixtureMode) return;
      try {
        final opened = await ref
            .read(chatFileOpenerProvider)
            .open(path, directory: cwd);
        if (opened || !mounted) return;
      } catch (_) {
        if (!mounted) return;
      }
      ref.read(toastProvider.notifier).show('无法打开文件：$path', isError: true);
    }

    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 420),
      child: DwoPopupPanel(
        key: const ValueKey('capsule-overview-popover'),
        width: DwoMetrics.shellChatCapsulePopoverWidth,
        child: dwoScrollView(
          child: DwoPopupGroup(
            children: [
              _capsulePopupItem(
                leading: FLucideIcons.fileDiff,
                title: context.tr('本轮修改'),
                foreground: dwo.textSecondary,
                leadingColor: dwo.textSecondary,
                trailingWidget: changes.isEmpty
                    ? const _CapsuleCountBadge(label: '0')
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 6,
                        children: [
                          Text(
                            '+$totalAdded',
                            style: DwoText.shellMenuMeta.copyWith(
                              color: dwo.chatDiffAddText,
                            ),
                          ),
                          Text(
                            '-$totalRemoved',
                            style: DwoText.shellMenuMeta.copyWith(
                              color: dwo.chatDiffDelText,
                            ),
                          ),
                        ],
                      ),
                onPressed: changes.isEmpty
                    ? null
                    : () {
                        setState(() => _changesExpanded = !_changesExpanded);
                        _overview.markNeedsBuild();
                      },
              ),
              if (_changesExpanded && changes.isNotEmpty)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final change in changes)
                      _capsulePopupItem(
                        leading: remote && change.downloadable
                            ? FLucideIcons.download
                            : FLucideIcons.fileText,
                        title: change.fileName,
                        trailingWidget: Text(
                          '+${change.added} -${change.removed}',
                          style: DwoText.shellChatFoot.copyWith(
                            color: dwo.textSecondary,
                          ),
                        ),
                        onPressed: remote && !change.downloadable
                            ? null
                            : () => unawaited(openFile(change.path)),
                      ),
                  ],
                ),
              // The overlay lives above the split panes. Keep the query on
              // the same host and tab as the file action inside this pane.
              if (connection != null)
                UncontrolledProviderScope(
                  container: ProviderScope.containerOf(context, listen: false),
                  child: _OverviewArtifacts(
                    key: ValueKey((connection, sessionId)),
                    sessionId: sessionId,
                    remote: remote,
                    onOpen: (path) => unawaited(openFile(path)),
                  ),
                ),
              if (plan != null) ...[
                const DwoPopupSeparator(inset: 0),
                _OverviewSection(
                  title: context.tr('任务进度'),
                  icon: FLucideIcons.listChecks,
                  count: planEntries.length,
                  countLabel: '$completedPlanCount/${planEntries.length}',
                  progress: planEntries.isEmpty
                      ? 0
                      : completedPlanCount / planEntries.length,
                  expanded: _planExpanded,
                  onToggle: () {
                    setState(() => _planExpanded = !_planExpanded);
                    _overview.markNeedsBuild();
                  },
                  children: [
                    for (final entry in planEntries)
                      _OverviewPlanRow(
                        content: '${entry['content'] ?? ''}',
                        status: '${entry['status'] ?? 'pending'}',
                      ),
                  ],
                ),
              ],
              const DwoPopupSeparator(inset: 0),
              _OverviewSection(
                title: context.tr('子会话'),
                icon: FLucideIcons.bot,
                count: subagents.length,
                expanded: _subagentsExpanded,
                onToggle: () {
                  setState(() => _subagentsExpanded = !_subagentsExpanded);
                  _overview.markNeedsBuild();
                },
                children: [
                  for (final sub in subagents)
                    Consumer(
                      builder: (context, ref, _) {
                        final activity = watchSessionActivity(ref, sub);
                        final running = activity == SessionActivity.running;
                        final waiting = activity == SessionActivity.approval;
                        final Widget? stateIndicator = waiting
                            ? _capsuleStatusDot(approvalDotColor(context))
                            : running
                            ? DwoStepSpinner(
                                size: _capsulePopupItemIcon,
                                color: dwo.accent,
                              )
                            : showsTurnDot(sub)
                            ? _capsuleStatusDot(dwo.accent)
                            : null;
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _capsulePopupItem(
                              leading: FLucideIcons.bot,
                              title: sub.title,
                              trailingWidget: stateIndicator == null && !running
                                  ? null
                                  : Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (stateIndicator != null)
                                          SizedBox(
                                            width: 22,
                                            height: 22,
                                            child: Center(
                                              child: stateIndicator,
                                            ),
                                          ),
                                        if (running && !waiting)
                                          _PopoverMiniAction(
                                            icon: FLucideIcons.square,
                                            tooltip: context.tr('停止（取消当前任务）'),
                                            onTap: () {
                                              setState(() {
                                                _confirmStopTaskId =
                                                    _confirmStopTaskId == sub.id
                                                    ? null
                                                    : sub.id;
                                              });
                                              _overview.markNeedsBuild();
                                            },
                                          ),
                                      ],
                                    ),
                              onPressed: () {
                                markSessionSeen(sub);
                                _removeOverlay();
                                unawaited(
                                  controller.openSessionByIdAfterRefresh(
                                    sub.id,
                                  ),
                                );
                              },
                            ),
                            if (_confirmStopTaskId == sub.id)
                              Padding(
                                padding: EdgeInsets.only(
                                  left:
                                      DwoMetrics.shellPopupItemPadding.left +
                                      DwoMetrics.shellPopupItemIcon +
                                      DwoMetrics.shellPopupItemGap,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        context.tr('确定停止此子会话？'),
                                        style: DwoText.shellMenuMeta.copyWith(
                                          color: dwo.textSecondary,
                                        ),
                                      ),
                                    ),
                                    TextButton(
                                      onPressed: () {
                                        setState(
                                          () => _confirmStopTaskId = null,
                                        );
                                        _overview.markNeedsBuild();
                                      },
                                      child: Text(context.tr('取消')),
                                    ),
                                    TextButton(
                                      onPressed: () async {
                                        final connection = ref.read(
                                          daemonConnectionProvider,
                                        );
                                        if (connection == null) return;
                                        try {
                                          await connection.rpc.sessionCancel(
                                            sub.id,
                                          );
                                          if (!mounted) return;
                                          setState(
                                            () => _confirmStopTaskId = null,
                                          );
                                          _overview.markNeedsBuild();
                                        } catch (error) {
                                          if (!mounted) return;
                                          ref
                                              .read(toastProvider.notifier)
                                              .show(
                                                error.toString(),
                                                isError: true,
                                              );
                                        }
                                      },
                                      child: Text(context.tr('停止')),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                ],
              ),
              const DwoPopupSeparator(inset: 0),
              _OverviewSection(
                title: context.tr('后台任务'),
                icon: FLucideIcons.squareTerminal,
                count: bgTasks.length,
                expanded: _bgTasksExpanded,
                onToggle: () {
                  setState(() => _bgTasksExpanded = !_bgTasksExpanded);
                  _overview.markNeedsBuild();
                },
                children: [
                  for (final (index, task) in bgTasks.indexed) ...[
                    Builder(
                      builder: (context) {
                        final key = task.terminalId ?? '$index';
                        final tailOpen = _openTaskIds.contains(key);
                        final taskSeen = _seenTaskIds.contains(key);
                        final Widget? stateIndicator = task.running
                            ? DwoStepSpinner(
                                size: _capsulePopupItemIcon,
                                color: dwo.accent,
                              )
                            : taskSeen
                            ? null
                            : _capsuleStatusDot(dwo.accent);
                        final tailLines = task.output;
                        final snippet = tailLines.length <= 5
                            ? tailLines
                            : tailLines.sublist(tailLines.length - 5);
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: DwoMetrics.shellPopupGroupGap,
                          children: [
                            _capsulePopupItem(
                              leading: FLucideIcons.terminal,
                              title: task.displayTitle,
                              trailingWidget:
                                  stateIndicator == null &&
                                      !(task.terminalId != null && task.running)
                                  ? null
                                  : Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (stateIndicator != null)
                                          SizedBox(
                                            width: 22,
                                            height: 22,
                                            child: Center(
                                              child: stateIndicator,
                                            ),
                                          ),
                                        if (task.terminalId != null &&
                                            task.running)
                                          _PopoverMiniAction(
                                            icon: FLucideIcons.square,
                                            tooltip: context.tr('停止（取消当前任务）'),
                                            onTap: () {
                                              setState(() {
                                                _confirmStopTaskId =
                                                    _confirmStopTaskId == key
                                                    ? null
                                                    : key;
                                              });
                                              _overview.markNeedsBuild();
                                            },
                                          ),
                                      ],
                                    ),
                              onPressed: () {
                                setState(() {
                                  _seenTaskIds.add(key);
                                  if (!_openTaskIds.remove(key)) {
                                    _openTaskIds.add(key);
                                  }
                                });
                                _overview.markNeedsBuild();
                              },
                            ),
                            if (tailOpen && task.command.isNotEmpty)
                              Padding(
                                padding: EdgeInsets.only(
                                  left:
                                      DwoMetrics.shellPopupItemPadding.left +
                                      DwoMetrics.shellPopupItemIcon +
                                      DwoMetrics.shellPopupItemGap,
                                ),
                                child: ChatCodeText(
                                  task.command,
                                  language: 'shell',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: DwoText.shellMenuMeta.copyWith(
                                    color: dwo.textSecondary,
                                  ),
                                ),
                              ),
                            if (_confirmStopTaskId == key)
                              Padding(
                                padding: EdgeInsets.only(
                                  left:
                                      DwoMetrics.shellPopupItemPadding.left +
                                      DwoMetrics.shellPopupItemIcon +
                                      DwoMetrics.shellPopupItemGap,
                                  right: DwoMetrics.shellPopupItemPadding.right,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        context.tr('确定停止此后台任务？'),
                                        style: DwoText.shellMenuMeta.copyWith(
                                          color: dwo.textSecondary,
                                        ),
                                      ),
                                    ),
                                    TextButton(
                                      onPressed: () {
                                        setState(
                                          () => _confirmStopTaskId = null,
                                        );
                                        _overview.markNeedsBuild();
                                      },
                                      child: Text(context.tr('取消')),
                                    ),
                                    TextButton(
                                      onPressed: () async {
                                        final connection = ref.read(
                                          daemonConnectionProvider,
                                        );
                                        final terminalId = task.terminalId;
                                        if (connection == null ||
                                            terminalId == null) {
                                          return;
                                        }
                                        try {
                                          await connection.rpc.call(
                                            'session.killTerminal',
                                            params: {
                                              'sessionId': sessionId,
                                              'terminalId': terminalId,
                                            },
                                          );
                                          if (!mounted) return;
                                          setState(
                                            () => _confirmStopTaskId = null,
                                          );
                                          _overview.markNeedsBuild();
                                        } catch (error) {
                                          if (!mounted) return;
                                          ref
                                              .read(toastProvider.notifier)
                                              .show(
                                                error.toString(),
                                                isError: true,
                                              );
                                        }
                                      },
                                      child: Text(context.tr('停止')),
                                    ),
                                  ],
                                ),
                              ),
                            if (tailOpen && snippet.isNotEmpty)
                              Container(
                                margin: EdgeInsets.only(
                                  left:
                                      DwoMetrics.shellPopupItemPadding.left +
                                      DwoMetrics.shellPopupItemIcon +
                                      DwoMetrics.shellPopupItemGap,
                                  right: DwoMetrics.shellPopupItemPadding.right,
                                  bottom: 2,
                                ),
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: dwo.rowFill,
                                  borderRadius: BorderRadius.circular(
                                    DwoMetrics.shellPopupItemRadius,
                                  ),
                                ),
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxHeight: DwoMetrics.shellChatCodeHeight,
                                  ),
                                  child: dwoScrollView(
                                    primary: false,
                                    child: SelectionArea(
                                      contextMenuBuilder:
                                          dwoSelectableContextMenu,
                                      child: Text(
                                        snippet.map((l) => l.text).join('\n'),
                                        style: DwoText.shellChatFoot.copyWith(
                                          color: dwo.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ],
                ],
              ),
              const DwoPopupSeparator(inset: 0),
              _OverviewSection(
                title: context.tr('会话留言'),
                icon: FLucideIcons.messageSquare,
                count: messages.length,
                expanded: _messagesExpanded,
                onToggle: () {
                  setState(() => _messagesExpanded = !_messagesExpanded);
                  _overview.markNeedsBuild();
                },
                children: [
                  for (final msg in messages)
                    _capsulePopupItem(
                      leadingWidget: Icon(
                        msg.inbound
                            ? FLucideIcons.arrowDownLeft
                            : FLucideIcons.arrowUpRight,
                        size: _capsulePopupItemIcon,
                        color: msg.inbound ? dwo.accent : dwo.textSecondary,
                      ),
                      title: msg.peerTitle,
                      trailingWidget: Text(
                        context.tr(msg.inbound ? '待回复' : '等对方'),
                        style: DwoText.shellMenuMeta.copyWith(
                          color: msg.inbound ? dwo.accent : dwo.textSecondary,
                        ),
                      ),
                      onPressed: () {
                        _removeOverlay();
                        unawaited(
                          controller.openSessionByIdAfterRefresh(msg.peerId),
                        );
                      },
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

class _OverviewArtifacts extends ConsumerStatefulWidget {
  const _OverviewArtifacts({
    super.key,
    required this.sessionId,
    required this.remote,
    required this.onOpen,
  });

  final String sessionId;
  final bool remote;
  final ValueChanged<String> onOpen;

  @override
  ConsumerState<_OverviewArtifacts> createState() => _OverviewArtifactsState();
}

class _OverviewArtifactsState extends ConsumerState<_OverviewArtifacts> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final provider = sessionArtifactsProvider(widget.sessionId);
    final result = ref.watch(provider);
    final dwo = context.dwo;
    final data = result.value;
    final title = context.tr(data?.partial == true ? '已加载的产物' : '全部产物');
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const DwoPopupSeparator(inset: 0),
        if (result.hasError)
          _capsulePopupItem(
            leading: FLucideIcons.package,
            title: context.tr('加载产物失败，点击重试'),
            trailing: FLucideIcons.refreshCw,
            onPressed: () => ref.invalidate(provider),
          )
        else if (data == null || data.paths.isEmpty)
          _capsulePopupItem(
            leading: FLucideIcons.package,
            title: title,
            foreground: dwo.textSecondary,
            leadingColor: dwo.textSecondary,
            trailingWidget: data == null
                ? DwoStepSpinner(size: _capsulePopupItemIcon, color: dwo.accent)
                : const _CapsuleCountBadge(label: '0'),
          )
        else
          _OverviewSection(
            icon: FLucideIcons.package,
            title: title,
            count: data.paths.length,
            expanded: _expanded,
            onToggle: () => setState(() => _expanded = !_expanded),
            children: [
              SizedBox(
                height:
                    math.min(6, data.paths.length) *
                    DwoMetrics.shellPopupItemHeight,
                child: ListView.builder(
                  primary: false,
                  padding: EdgeInsets.zero,
                  itemExtent: DwoMetrics.shellPopupItemHeight,
                  itemCount: data.paths.length,
                  itemBuilder: (context, index) {
                    final path = data.paths[index];
                    return Tooltip(
                      message: path,
                      child: _capsulePopupItem(
                        leading: widget.remote
                            ? FLucideIcons.download
                            : FLucideIcons.fileText,
                        title: data.labels[index],
                        onPressed: () => widget.onOpen(path),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
      ],
    );
  }
}
