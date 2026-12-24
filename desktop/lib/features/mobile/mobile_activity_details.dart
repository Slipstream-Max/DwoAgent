import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../app_shell/toast.dart';
import '../../daemon/daemon_connection.dart';
import '../../design/dwo_theme.dart';
import '../../design/tokens/dwo_typography.dart';
import '../../l10n/dwo_l10n.dart';
import '../notifications/notification_presenter.dart';
import '../notifications/state/topic_tracking.dart';
import '../shell/model/context_budget.dart';
import '../shell/model/shell_models.dart';
import '../shell/state/chat_runtime.dart';
import '../shell/state/chat_state.dart';
import '../shell/state/shell_controller.dart';
import 'mobile_notification_access.dart';
import 'mobile_sheets.dart';
import 'mobile_tokens.dart';

({String name, String? path}) mobileWorkspace(WidgetRef ref, String id) {
  final shell = ref.watch(shellControllerProvider);
  bool contains(ShellSession session) =>
      session.id == id || session.children.any(contains);
  final project = shell.projects
      .where((p) => p.sections.any((section) => section.sessions.any(contains)))
      .firstOrNull;
  final cwd =
      ref.watch(
        acpSessionProvider(id).select((view) => view?.info['cwd']?.toString()),
      ) ??
      ref.read(shellControllerProvider.notifier).cwdForSession(id) ??
      project?.pwd;
  return (name: project?.name ?? '', path: cwd);
}

enum _DetailAction { find, pin, fork, archive, context }

Future<void> showMobileSessionDetails(
  BuildContext context,
  String sessionId,
  String tabId, {
  required VoidCallback onArchived,
}) async {
  final scope = ProviderScope.containerOf(context, listen: false);
  final action = await showMobileBottomSheet<_DetailAction>(
    context: context,
    builder: (_) => _SessionInfo(sessionId),
  );
  if (!context.mounted ||
      action == null ||
      scope.read(shellControllerProvider).activeTab?.id != tabId) {
    return;
  }
  final controller = scope.read(shellControllerProvider.notifier);
  switch (action) {
    case _DetailAction.find:
      scope.read(chatFindRequestsProvider(tabId).notifier).open();
    case _DetailAction.pin:
      controller.togglePinnedSession(sessionId);
    case _DetailAction.fork:
      final latest = scope.read(chatForTabProvider(tabId))?.lastOrNull?.id;
      if (latest == null) {
        scope
            .read(toastProvider.notifier)
            .show(context.tr('当前还没有可分支的对话轮次'), isError: true);
        return;
      }
      try {
        final next = await scope
            .read(chatRuntimeProvider.notifier)
            .forkAt(sessionId, latest);
        if (context.mounted && next != null) {
          await controller.openSessionByIdAfterRefresh(next);
        }
      } catch (error) {
        if (context.mounted) {
          scope
              .read(toastProvider.notifier)
              .show(error.toString(), isError: true);
        }
      }
    case _DetailAction.archive:
      final ok = await showMobileConfirmDialog(
        context,
        title: context.tr('归档会话'),
        message: context.tr('归档后，可在存储管理中恢复此会话。'),
        confirmLabel: context.tr('归档'),
        danger: true,
      );
      if (context.mounted &&
          ok == true &&
          scope.read(shellControllerProvider).activeTab?.id == tabId) {
        controller.archiveSession(sessionId);
        onArchived();
      }
    case _DetailAction.context:
      await showMobileContextSheet(context);
  }
}

class _SessionInfo extends ConsumerStatefulWidget {
  const _SessionInfo(this.id);
  final String id;
  @override
  ConsumerState<_SessionInfo> createState() => _SessionInfoState();
}

class _SessionInfoState extends ConsumerState<_SessionInfo> {
  bool _edit = false, _path = false;
  bool _changingTracking = false;
  final _text = TextEditingController();
  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _copy(String value) async {
    try {
      await Clipboard.setData(ClipboardData(text: value));
      if (mounted) ref.read(toastProvider.notifier).show(context.tr('已复制到剪贴板'));
    } on PlatformException {
      if (mounted) {
        ref
            .read(toastProvider.notifier)
            .show(context.tr('复制失败'), isError: true);
      }
    }
  }

  void _save() {
    final value = _text.text.trim();
    if (value.isEmpty) return;
    ref.read(shellControllerProvider.notifier).renameSession(widget.id, value);
    setState(() => _edit = false);
  }

  Future<void> _toggleTracking(bool tracked) async {
    if (_changingTracking) return;
    final host = ref.read(daemonConnectionProvider);
    if (host == null) return;
    setState(() => _changingTracking = true);
    try {
      if (!tracked && !await requestMobileNotificationAccess(context, ref)) {
        return;
      }
      if (!mounted) return;
      final current = ref.read(daemonConnectionProvider);
      if (current == null ||
          notificationHostId(current) != notificationHostId(host) ||
          ref.read(shellControllerProvider).activeTab?.sessionId != widget.id) {
        return;
      }
      final controller = ref.read(topicTrackingProvider.notifier);
      if (tracked) {
        if (ref.read(trackedSessionIdProvider) != widget.id) return;
        await controller.untrack();
      } else {
        await controller.track(widget.id);
      }
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) {
        ref.read(toastProvider.notifier).show(error.toString(), isError: true);
      }
    } finally {
      if (mounted) setState(() => _changingTracking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final shell = ref.watch(shellControllerProvider);
    final id = widget.id;
    final title = shell.sessionById(id)?.title ?? shell.activeTab?.title ?? id;
    final pinned = shell.pinnedSessionIds.contains(id);
    final supportsProgress = ref.watch(inboxLiveUpdatesProvider) != null;
    final trackedId = supportsProgress
        ? ref.watch(trackedSessionIdProvider)
        : null;
    final tracked = trackedId == id;
    final en = DwoL10n.of(context).isEnglish;
    final workspace = mobileWorkspace(ref, id);
    final usage =
        ref.watch(acpSessionProvider(id).select((s) => s?.usage)) ??
        (ref.read(shellControllerProvider.notifier).fixtureMode
            ? fixtureContextUsage
            : null);
    final percent = formatContextPercent(contextFraction(usage) ?? 0.0);
    Widget action(_DetailAction result, IconData icon, String title) {
      final color = result == _DetailAction.archive
          ? dwo.danger
          : dwo.textPrimary;
      return Expanded(
        child: Material(
          color: dwo.rowFill,
          borderRadius: BorderRadius.circular(17),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => Navigator.pop(context, result),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(
                spacing: 6,
                children: [
                  Icon(icon, size: 19, color: color),
                  Text(
                    title,
                    style: DwoText.bodySmall.copyWith(color: color),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    Widget detail(
      IconData icon,
      String label,
      String value,
      VoidCallback? onTap,
    ) => InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 15, horizontal: 4),
        child: Row(
          spacing: 10,
          children: [
            Icon(icon, color: dwo.textSecondary, size: 18),
            Text(
              label,
              style: DwoText.body.copyWith(
                color: dwo.textPrimary,
                fontSize: 15,
              ),
            ),
            Expanded(
              child: Text(
                value,
                textAlign: TextAlign.end,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DwoText.body.copyWith(color: dwo.textSecondary),
              ),
            ),
            if (onTap != null)
              Icon(
                FLucideIcons.chevronRight,
                size: 15,
                color: dwo.textSecondary,
              ),
          ],
        ),
      ),
    );
    return Material(
      color: Colors.transparent,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: dwo.border,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: _edit
                      ? TextField(
                          key: const ValueKey('mobile-title-editor'),
                          controller: _text,
                          autofocus: true,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => _save(),
                          style: DwoText.rowTitle.copyWith(
                            color: dwo.textPrimary,
                          ),
                        )
                      : Text(
                          title,
                          style: DwoText.dialogTitle.copyWith(
                            color: dwo.textPrimary,
                            fontSize: 18,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                ),
                IconButton(
                  tooltip: context.tr(_edit ? '保存' : '修改标题'),
                  icon: Icon(
                    _edit ? FLucideIcons.check : FLucideIcons.pencil,
                    size: 16,
                    color: dwo.textSecondary,
                  ),
                  onPressed: _edit
                      ? _save
                      : () => setState(() {
                          _text.text = title;
                          _edit = true;
                        }),
                ),
                MobileCircleButton(
                  icon: FLucideIcons.x,
                  tooltip: context.tr('关闭'),
                  size: 33,
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
            InkWell(
              onTap: () => _copy(id),
              child: Padding(
                padding: const EdgeInsets.only(bottom: 14, top: 4),
                child: Row(
                  spacing: 8,
                  children: [
                    Flexible(
                      child: Text(
                        id,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DwoText.monoSmall.copyWith(
                          color: dwo.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    Icon(FLucideIcons.copy, size: 15, color: dwo.textSecondary),
                  ],
                ),
              ),
            ),
            Row(
              spacing: 7,
              children: [
                action(
                  _DetailAction.find,
                  FLucideIcons.search,
                  context.tr('查找'),
                ),
                action(
                  _DetailAction.pin,
                  FLucideIcons.pin,
                  context.tr(pinned ? '取消置顶' : '置顶'),
                ),
                action(
                  _DetailAction.fork,
                  FLucideIcons.gitFork,
                  context.tr('分支'),
                ),
                action(
                  _DetailAction.archive,
                  FLucideIcons.archive,
                  context.tr('归档'),
                ),
              ],
            ),
            const SizedBox(height: 13),
            Divider(height: 1, color: dwo.divider),
            if (supportsProgress) ...[
              InkWell(
                key: const ValueKey('mobile-track-topic'),
                onTap: _changingTracking
                    ? null
                    : () => _toggleTracking(tracked),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: 15,
                    horizontal: 4,
                  ),
                  child: Row(
                    spacing: 10,
                    children: [
                      Icon(FLucideIcons.activity, size: 18, color: dwo.accent),
                      Expanded(
                        child: Text(
                          tracked
                              ? (en ? 'Stop tracking' : '取消跟踪')
                              : (en ? 'Track this topic' : '跟踪此话题'),
                          style: DwoText.body.copyWith(
                            color: dwo.textPrimary,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      if (_changingTracking)
                        const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      else if (tracked)
                        Icon(FLucideIcons.check, color: dwo.accent, size: 17)
                      else if (trackedId != null)
                        Flexible(
                          child: Text(
                            en ? 'Replaces current topic' : '替换当前跟踪',
                            textAlign: TextAlign.end,
                            style: DwoText.hint.copyWith(
                              color: dwo.textSecondary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Divider(height: 1, color: dwo.divider),
            ],
            detail(
              FLucideIcons.folder,
              context.tr('工作区'),
              workspace.name.isEmpty ? context.tr('临时话题') : workspace.name,
              workspace.path == null
                  ? null
                  : () => setState(() => _path = !_path),
            ),
            if (_path && workspace.path != null)
              TextButton.icon(
                onPressed: () => _copy(workspace.path!),
                icon: const Icon(FLucideIcons.copy, size: 16),
                label: Text(workspace.path!, style: DwoText.monoSmall),
              ),
            detail(
              FLucideIcons.circle,
              context.tr('上下文窗口'),
              percent,
              () => Navigator.pop(context, _DetailAction.context),
            ),
          ],
        ),
      ),
    );
  }
}
