import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../app_shell/client_platform.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_action.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../state/chat_runtime.dart';

typedef _RequestKey = ({String sessionId, Object id, String toolCallId});

// session.list carries a tool name, not its parameters. Only load the current
// turn when an unopened request is actually shown, without subscribing to it.
final _permissionInput = FutureProvider.autoDispose
    .family<Object?, _RequestKey>((ref, key) async {
      final connection = ref.watch(daemonConnectionProvider);
      if (connection == null || key.toolCallId.isEmpty) return null;
      final view = await connection.rpc.sessionTurnList(
        key.sessionId,
        turns: 1,
        spineLimit: 1,
      );
      final pending = view['pending_permission'];
      if (pending is! Map ||
          pending['request_id'] != key.id ||
          pending['tool_call_id'] != key.toolCallId) {
        return null;
      }
      final session = applyNativeSessionView(AcpReducer(), key.sessionId, view);
      return session.tools[key.toolCallId]?.fields['rawInput'];
    });

/// 独立悬浮在输入条上方的权限批准卡片（不与输入条粘连）。
///
/// 由 `AcpSessionView.permissions` 驱动；点击允许或拒绝后随视图更新自动收起。
class ChatPermissionCard extends ConsumerStatefulWidget {
  const ChatPermissionCard({
    super.key,
    required this.request,
    this.compactActions = false,
    this.onSubmitted,
  });

  final AcpPermission request;
  final bool compactActions;
  final VoidCallback? onSubmitted;

  @override
  ConsumerState<ChatPermissionCard> createState() => _ChatPermissionCardState();
}

class _ChatPermissionCardState extends ConsumerState<ChatPermissionCard> {
  bool _sending = false;
  bool _expanded = false;
  String? _error;

  String get _detail {
    if (widget.request.title.trim().isNotEmpty) {
      return widget.request.title.trim();
    }
    final toolCall = widget.request.params['toolCall'];
    if (toolCall is Map && toolCall['title'] is String) {
      final t = (toolCall['title'] as String).trim();
      if (t.isNotEmpty) return t;
    }
    return '工具执行请求';
  }

  Future<void> _respond(bool allow) async {
    if (_sending) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await ref
          .read(chatRuntimeProvider.notifier)
          .permission(widget.request, allow);
      if (mounted) widget.onSubmitted?.call();
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Widget _compactRequest(BuildContext context) {
    final dwo = context.dwo;
    final request = widget.request;
    final tool = request.params['toolCall'];
    final key = (
      sessionId: request.sessionId,
      id: request.id,
      toolCallId: tool is Map ? tool['toolCallId']?.toString() ?? '' : '',
    );
    final cached = ref.watch(
      acpSessionProvider(key.sessionId).select((session) {
        if (session?.permissions[key.id] == null) return null;
        return session?.tools[key.toolCallId]?.fields['rawInput'];
      }),
    );
    final provided = tool is Map ? tool['rawInput'] : null;
    final fetched = provided == null && cached == null
        ? ref.watch(_permissionInput(key))
        : null;
    final input = provided ?? cached ?? fetched?.asData?.value;
    final detail = switch (input) {
      null => null,
      String text => text,
      {'command': final String text} when input.length == 1 => text,
      _ => const JsonEncoder.withIndent('  ').convert(input),
    };
    final ready = detail != null && detail.trim().isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: DwoMetrics.shellChatItemGap,
      children: [
        Row(
          spacing: DwoMetrics.shellChatRowGap,
          children: [
            Icon(FLucideIcons.shieldAlert, size: 16, color: dwo.accent),
            Expanded(
              child: Text(
                context.tr('批准执行'),
                style: DwoText.rowTitle.copyWith(color: dwo.accent),
              ),
            ),
          ],
        ),
        Text(_detail, style: DwoText.rowTitle.copyWith(color: dwo.textPrimary)),
        if (ready)
          // Keep the actions below the complete payload, even for long
          // commands. The island owns the scroll view.
          Text(
            detail,
            style: DwoText.body.copyWith(color: dwo.textPrimary, height: 1.45),
          )
        else
          Text(
            context.tr(fetched?.isLoading == true ? '读取中…' : '历史消息加载失败，请重试'),
            style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
          ),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          spacing: 12,
          children: [
            if (!ready && fetched?.isLoading != true)
              IconButton(
                tooltip: context.tr('重试'),
                onPressed: () => ref.invalidate(_permissionInput(key)),
                icon: const Icon(FLucideIcons.refreshCw, size: 18),
              ),
            IconButton.filledTonal(
              tooltip: context.tr('拒绝'),
              style: IconButton.styleFrom(
                minimumSize: const Size.square(44),
                backgroundColor: dwo.danger.withValues(alpha: .1),
                foregroundColor: dwo.danger,
              ),
              onPressed: _sending ? null : () => _respond(false),
              icon: const Icon(FLucideIcons.x, size: 21),
            ),
            IconButton.filled(
              tooltip: context.tr('允许'),
              style: IconButton.styleFrom(minimumSize: const Size.square(44)),
              onPressed: !ready || _sending ? null : () => _respond(true),
              icon: const Icon(FLucideIcons.check, size: 21),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final mobile = ref.watch(mobileClientProvider);

    return DwoGlassCard(
      padding: DwoMetrics.shellChatApprovalPadding,
      fill: Color.alphaBlend(dwo.glassTrack, dwo.surface),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: DwoMetrics.shellChatItemGap,
        children: [
          if (mobile && widget.compactActions)
            _compactRequest(context)
          else
            Row(
              spacing: DwoMetrics.shellChatRowGap,
              children: [
                Icon(
                  FLucideIcons.shieldAlert,
                  size: DwoMetrics.shellChatIcon,
                  color: dwo.accent,
                ),
                Text(
                  context.tr('批准执行'),
                  style: DwoText.shellChatTool.copyWith(color: dwo.accent),
                ),
                Expanded(
                  child: Tooltip(
                    message: _detail,
                    excludeFromSemantics: true,
                    waitDuration: const Duration(milliseconds: 450),
                    child: DwoAction(
                      expanded: _expanded,
                      onPressed: () => setState(() => _expanded = !_expanded),
                      child: Text(
                        _detail,
                        maxLines: _expanded ? null : 2,
                        overflow: _expanded
                            ? TextOverflow.visible
                            : TextOverflow.ellipsis,
                        style: DwoText.shellChatPath.copyWith(
                          color: dwo.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
                if (!mobile) ...[
                  DwoButton(
                    label: context.tr('拒绝'),
                    variant: DwoButtonVariant.glass,
                    size: DwoButtonSize.small,
                    onPressed: _sending ? null : () => _respond(false),
                  ),
                  DwoButton(
                    label: context.tr('允许'),
                    variant: DwoButtonVariant.primary,
                    size: DwoButtonSize.small,
                    onPressed: _sending ? null : () => _respond(true),
                  ),
                ],
              ],
            ),
          if (mobile && !widget.compactActions)
            Row(
              spacing: 10,
              children: [
                Expanded(
                  child: DwoButton(
                    label: context.tr('拒绝'),
                    variant: DwoButtonVariant.glass,
                    size: DwoButtonSize.small,
                    onPressed: _sending ? null : () => _respond(false),
                  ),
                ),
                Expanded(
                  child: DwoButton(
                    label: context.tr('允许'),
                    variant: DwoButtonVariant.primary,
                    size: DwoButtonSize.small,
                    onPressed: _sending ? null : () => _respond(true),
                  ),
                ),
              ],
            ),
          if (_error != null)
            Semantics(
              liveRegion: true,
              child: Text(_error!, style: TextStyle(color: dwo.danger)),
            ),
        ],
      ),
    );
  }
}
