part of '../chat_body.dart';

/// A completed turn has exactly one 工作过程 disclosure.
///
/// Expanded it sits at the top of the process and opens the raw timeline below
/// it: tool sections, intermediate answers and the steering prompts that
/// steered the agent, in the order they happened. Collapsed it stands for the
/// whole process — the steering prompts stay readable above it, so the turn
/// still reads as "my prompts, one process line, the answer".
class _CompletedTurn extends StatefulWidget {
  const _CompletedTurn({
    required this.identity,
    this.turnId,
    this.isCurrentTurn = true,
    this.laterTurnCount = 0,
    required this.turn,
    this.onHydrate,
    this.onEditMessage,
    this.onForkMessage,
    this.onOpenSession,
  });

  final String identity;
  final String? turnId;
  final bool isCurrentTurn;
  final int laterTurnCount;
  final ShellChatTurn turn;
  final Future<void> Function()? onHydrate;
  final EditUserMessageCallback? onEditMessage;
  final ForkUserMessageCallback? onForkMessage;
  final OpenSessionCallback? onOpenSession;

  @override
  State<_CompletedTurn> createState() => _CompletedTurnState();
}

class _CompletedTurnState extends State<_CompletedTurn> {
  bool get _detailLoaded => widget.turn.detailLoaded;
  bool _expanded = false;
  bool _processLayout = false;
  bool _hydrating = false;
  bool _restored = false;
  (ChatSearchQuery, int)? _lastSearchExpand;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_restored) {
      _restored = true;
      _expanded =
          PageStorage.maybeOf(context)
              ?.readState(context, identifier: (widget.identity, 'work')) ==
          true;
      _processLayout = _expanded;
    }
    final scope = ChatSearchScope.maybeOf(context);
    final active = scope?.snapshot.activeMatch;
    if (scope != null &&
        active != null &&
        active.turnIdentity == widget.identity &&
        active.inCompletedProcess) {
      final token = (scope.snapshot.query, active.globalIndex);
      if (_lastSearchExpand != token) {
        _lastSearchExpand = token;
        if (!_expanded) {
          _expanded = true;
          _processLayout = true;
          PageStorage.maybeOf(
            context,
          )?.writeState(context, true, identifier: (widget.identity, 'work'));
          if (!_detailLoaded && widget.onHydrate != null && !_hydrating) {
            _hydrating = true;
            unawaited(
              widget.onHydrate!().whenComplete(() {
                if (mounted) setState(() => _hydrating = false);
              }),
            );
          }
        }
      }
    }
  }

  void _toggleWork() {
    if (_hydrating) return;
    if (!_expanded && !_detailLoaded && widget.onHydrate != null) {
      setState(() => _hydrating = true);
      unawaited(() async {
        try {
          await widget.onHydrate!();
        } catch (_) {}
        if (!mounted) return;
        setState(() {
          _hydrating = false;
          _expanded = true;
          _processLayout = true;
          PageStorage.maybeOf(
            context,
          )?.writeState(context, true, identifier: (widget.identity, 'work'));
        });
      }());
      return;
    }
    setState(() {
      _expanded = !_expanded;
      if (_expanded) {
        _processLayout = true;
      } else if (MediaQuery.disableAnimationsOf(context)) {
        _processLayout = false;
      }
      PageStorage.maybeOf(
        context,
      )?.writeState(context, _expanded, identifier: (widget.identity, 'work'));
    });
  }

  @override
  Widget build(BuildContext context) {
    final blocks = widget.turn.blocks;
    VoidCallback? editAction(
      String messageId,
      String text,
      List<ShellAttachment> attachments,
    ) {
      final callback = widget.onEditMessage;
      final targetTurn = widget.turnId;
      if (callback == null ||
          targetTurn == null ||
          (text.trim().isEmpty && attachments.isEmpty)) {
        return null;
      }
      return () => unawaited(
        callback(
          turnId: targetTurn,
          messageId: messageId,
          text: text,
          attachments: attachments,
          isCurrentTurn: widget.isCurrentTurn,
          laterTurnCount: widget.laterTurnCount,
        ),
      );
    }

    VoidCallback? forkAction(String messageId) {
      final callback = widget.onForkMessage;
      final targetTurn = widget.turnId;
      if (callback == null || targetTurn == null) return null;
      return () =>
          unawaited(callback(turnId: targetTurn, messageId: messageId));
    }

    final answerIndex = _finalAnswerIndex(blocks);
    if (answerIndex < 0) {
      // No closing paragraph: nothing to fold around, keep the live layout.
      return _TranscriptBlocks(
        identity: widget.identity,
        turnIdentity: widget.identity,
        blockOffset: 0,
        turnId: widget.turnId,
        isCurrentTurn: widget.isCurrentTurn,
        laterTurnCount: widget.laterTurnCount,
        detailLoaded: _detailLoaded,
        onHydrate: widget.onHydrate,
        onEditMessage: widget.onEditMessage,
        onForkMessage: widget.onForkMessage,
        blocks: blocks,
        completed: true,
      );
    }

    final children = <Widget>[];
    void gap() {
      if (children.isNotEmpty) {
        children.add(const SizedBox(height: DwoMetrics.shellChatAssistantGap));
      }
    }

    Widget steer(ShellChatUserMessage message, int blockIndex) => _UserBubble(
      key: ValueKey('${widget.identity}:user:${message.id}'),
      text: message.text,
      recordedAtMs: message.recordedAtMs,
      truncated: message.truncated && !_detailLoaded,
      onExpand: widget.onHydrate,
      searchTargetId: ChatSearchTargetIds.userMessage(
        widget.identity,
        message.id,
        blockIndex,
      ),
      attachments: message.attachments,
      label: message.label,
      labelSource: message.labelSource,
      relaySessionId: message.relaySessionId,
      onOpenSession: widget.onOpenSession,
      onFork: forkAction(message.id),
      onEdit: editAction(message.id, message.text, message.attachments),
    );

    Widget answer(ShellChatParagraph block, int blockIndex) {
      final text = block.text;
      final isTruncated = block.truncated && !_detailLoaded;
      final targetId = ChatSearchTargetIds.paragraph(
        widget.identity,
        blockIndex,
      );
      if (!widget.turn.loaded) {
        return _ChatParagraph(
          messageId: block.id,
          recordedAtMs: block.recordedAtMs ?? widget.turn.completedAtMs,
          text: text,
          completedAnswer: true,
          truncated: isTruncated,
          onExpand: widget.onHydrate,
          searchTargetId: targetId,
        );
      }
      return _AnswerWithActions(
        messageId: block.id,
        text: text,
        recordedAtMs: block.recordedAtMs ?? widget.turn.completedAtMs,
        completedAnswer: true,
        truncated: isTruncated,
        onExpand: widget.onHydrate,
        searchTargetId: targetId,
        onFork: !block.forkable || block.id == null
            ? null
            : forkAction(block.id!),
      );
    }

    // Everything before the closing answer is the process: narration, tool
    // groups and the steering prompts that arrived while the agent worked.
    // One turn, one 工作过程 row — never a row per steer.
    final closing = blocks[answerIndex] as ShellChatParagraph;
    final process = blocks.sublist(0, answerIndex);
    final hasWork = process.any((block) => !_staysVisibleOutsideWork(block));

    if (!hasWork || !_processLayout) {
      // Collapsed — or a process made only of steering prompts / background
      // terminal triggers: they stay visible where they arrived, and one row
      // stands for the rest.
      for (var index = 0; index < process.length; index++) {
        final block = process[index];
        if (block is ShellChatUserMessage) {
          gap();
          children.add(steer(block, index));
        } else if (block is ShellChatPageLink) {
          gap();
          children.add(_UiPageCard(block));
        } else if (block is ShellChatSessionMessage) {
          gap();
          children.add(
            _SessionMessageRow(
              key: ValueKey('${widget.identity}:session-message:$index'),
              message: block,
              onOpenSession: widget.onOpenSession,
            ),
          );
        } else if (block is ShellChatNotice &&
            (block.category == 'background_task_exited' ||
                block.category == 'background_terminal_exited')) {
          gap();
          children.add(
            _NoticeBlock(
              key: PageStorageKey('${widget.identity}:bg-notice:$index'),
              notice: block,
            ),
          );
        }
      }
    }

    if (hasWork) {
      gap();
      final worked = _workDurationLabel(
        context,
        widget.turn.startedAtMs,
        widget.turn.completedAtMs ?? closing.recordedAtMs,
      );
      children.add(
        _GroupHeader(
          summary: worked ?? context.tr('工作过程'),
          running: _hydrating,
          expanded: _expanded,
          onToggle: _toggleWork,
        ),
      );
      children.add(
        _Collapse(
          key: const ValueKey('work-process-drawer'),
          expanded: _expanded,
          gap: DwoMetrics.shellChatGroupGap,
          onDismissed: () {
            if (!mounted || _expanded) return;
            setState(() => _processLayout = false);
          },
          child: _TranscriptBlocks(
            identity: widget.identity,
            turnIdentity: widget.identity,
            blockOffset: 0,
            turnId: widget.turnId,
            isCurrentTurn: widget.isCurrentTurn,
            laterTurnCount: widget.laterTurnCount,
            detailLoaded: _detailLoaded,
            onHydrate: widget.onHydrate,
            onEditMessage: widget.onEditMessage,
            onForkMessage: widget.onForkMessage,
            onOpenSession: widget.onOpenSession,
            blocks: process,
            completed: true,
            process: true,
          ),
        ),
      );
    }

    gap();
    children.add(answer(closing, answerIndex));
    for (var index = answerIndex + 1; index < blocks.length; index++) {
      final block = blocks[index];
      if (block is! ShellChatNotice) continue;
      gap();
      children.add(
        _NoticeBlock(
          key: PageStorageKey('${widget.identity}:notice:$index'),
          notice: block,
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }
}

/// The last real assistant paragraph, ignoring trailing system notices.
///
/// A turn that ends in a tool card (for example a pending approval) has no
/// final answer yet, even if an earlier paragraph exists inside it.
int _finalAnswerIndex(List<ShellChatBlock> blocks) {
  final lastNonNotice = blocks.lastIndexWhere(
    (block) => block is! ShellChatNotice,
  );
  return lastNonNotice >= 0 && blocks[lastNonNotice] is ShellChatParagraph
      ? lastNonNotice
      : -1;
}

bool _staysVisibleOutsideWork(ShellChatBlock block) =>
    block is ShellChatPageLink ||
    block is ShellChatUserMessage ||
    block is ShellChatSessionMessage ||
    (block is ShellChatNotice &&
        (block.category == 'background_task_exited' ||
            block.category == 'background_terminal_exited'));

bool _isModelAuthFailure(ShellChatNotice notice) {
  if (notice.category != 'turn_failed' &&
      notice.category != 'model_retry_exhausted') {
    return false;
  }
  // Turn failures and model retry notices use different codes. Older
  // transcripts may only have the model client's error text.
  final kind = notice.data['errorKind'] ?? notice.data['errorCode'];
  if (kind == 'auth_failed' || kind == 'authentication') return true;
  if (kind != null && kind != 'turn_failed') return false;
  const legacyPrefix = 'model provider authentication failed (HTTP ';
  return _noticeDetail(notice)?.startsWith(legacyPrefix) ?? false;
}

String _noticeSummary(BuildContext context, ShellChatNotice notice) {
  if (_isModelAuthFailure(notice)) return context.tr('认证失败');
  final data = notice.data;
  switch (notice.category) {
    case 'status':
      return context.tr('状态已更新');
    case 'background_task_exited':
    case 'background_terminal_exited':
      final l10n = DwoL10n.of(context);
      final timedOut =
          data['timedOut'] == true || data['status'] == 'timed_out';
      final completed = !timedOut && data['status'] == 'completed';
      final label = timedOut
          ? context.tr('后台终端已超时')
          : completed
          ? context.tr('后台终端已完成')
          : context.tr('后台终端执行失败');
      final summary = (data['summary'] as String?)?.trim() ?? '';
      final command = summary.isNotEmpty
          ? summary
          : ((data['command'] as String?)?.trim() ?? '');
      final exitCode = data['exitCode'] as num?;
      final suffix = !timedOut && !completed && exitCode != null
          ? l10n.isEnglish
                ? ' (exit ${exitCode.toInt()})'
                : '（退出码 ${exitCode.toInt()}）'
          : '';
      return command.isEmpty ? '$label$suffix' : '$label $command$suffix';
    case 'background_terminal_wake_limit':
      return context.tr('后台终端自动续跑已达上限，已暂停自动唤醒');
    case 'compaction_started':
      return context.tr('正在压缩上下文');
    case 'compaction_completed':
      return data['compacted'] == false
          ? context.tr('没有可压缩的内容')
          : context.tr('上下文已压缩');
    case 'compaction_cancelled':
      return context.tr('上下文压缩已取消');
    case 'compaction_failed':
      return context.tr('上下文压缩失败');
    case 'image_file_ref_fallback':
      final count = notice.data['count'];
      return count is num && count > 1
          ? context
                .tr('图片文件引用失败，{count} 张已回退为直接传图')
                .replaceAll('{count}', '$count')
          : context.tr('图片文件引用失败，已回退为直接传图');
    case 'model_retrying':
      final l10n = DwoL10n.of(context);
      final retry = data['retry'];
      final max = data['maxRetries'];
      final progress = retry is num && max is num
          ? l10n.isEnglish
                ? ' ($retry/$max)'
                : '（$retry/$max）'
          : '';
      return '${context.tr('模型请求失败，正在重试')}$progress';
    case 'model_retry_exhausted':
      return context.tr('模型请求失败');
    case 'turn_failed':
      return context.tr('执行失败');
    case 'turn_cancelled':
      return context.tr('已停止');
    case 'fork_completed':
      return context.tr('会话已分叉');
    case 'interrupted_attempt':
      return context.tr('模型输出中断');
  }
  final text = notice.text?.trim();
  return text == null || text.isEmpty ? context.tr('系统通知') : text;
}

IconData _noticeIcon(ShellChatNotice notice) {
  if (notice.isError) return FLucideIcons.circleAlert;
  if (notice.category.startsWith('compaction_')) return FLucideIcons.archive;
  if (notice.category == 'image_file_ref_fallback') {
    return FLucideIcons.circleAlert;
  }
  if (notice.category.startsWith('model_')) return FLucideIcons.refreshCw;
  return switch (notice.category) {
    'background_task_exited' ||
    'background_terminal_exited' => FLucideIcons.squareTerminal,
    'background_terminal_wake_limit' => FLucideIcons.circleAlert,
    'turn_cancelled' => FLucideIcons.circleStop,
    'fork_completed' => FLucideIcons.gitFork,
    _ => FLucideIcons.info,
  };
}

String? _noticeDetail(ShellChatNotice notice) {
  for (final key in const ['error', 'detail', 'message', 'body', 'reason']) {
    final value = notice.data[key];
    if (value is String && value.trim().isNotEmpty) return value.trim();
    if (value != null) return value.toString();
  }
  final text = notice.text?.trim();
  return text == null || text.isEmpty ? null : text;
}

String _noticeErrorType(BuildContext context, ShellChatNotice notice) {
  final data = notice.data;
  final raw = [
    data['errorKind'],
    data['error'],
    data['message'],
    data['detail'],
    notice.text,
  ].whereType<String>().join('\n').toLowerCase();

  if (raw.contains('quota') ||
      raw.contains('insufficient_quota') ||
      raw.contains('billing')) {
    return context.tr('额度不足');
  }
  if (_isModelAuthFailure(notice)) {
    return context.tr('请检查 API Key 和模型访问权限');
  }
  if (raw.contains('context window') ||
      raw.contains('context_length') ||
      raw.contains('maximum context') ||
      raw.contains('too large')) {
    return context.tr('请求过大');
  }
  if (raw.contains('timed out') ||
      raw.contains('timeout') ||
      raw.contains('deadline exceeded')) {
    return context.tr('请求超时');
  }
  if (raw.contains('rate limited') || raw.contains('rate_limited')) {
    return context.tr('请求频率受限');
  }
  if (raw.contains('daemon')) return context.tr('Daemon 错误');

  return switch (data['errorKind']) {
    'authentication' => context.tr('认证失败'),
    'invalid_request' => context.tr('请求无效'),
    'provider_status' => context.tr('供应商不可用'),
    'http' => context.tr('网络请求失败'),
    'protocol' || 'invalid_response' => context.tr('响应无效'),
    'stream_interrupted' => context.tr('连接中断'),
    'config' => context.tr('配置错误'),
    'unknown_model' => context.tr('模型不存在'),
    'missing_api_key' => context.tr('缺少 API Key'),
    _ => switch (notice.category) {
      'compaction_failed' => context.tr('上下文压缩失败'),
      'turn_failed' => context.tr('执行失败'),
      _ => context.tr('请求失败'),
    },
  };
}
