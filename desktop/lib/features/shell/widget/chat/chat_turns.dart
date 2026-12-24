part of '../chat_body.dart';

/// 正在补详情的轮次：历史骨架会把大图的内联数据裁掉，只剩空 `image` 块。
/// 行真正建出来（滚进视口）时补一次详情，图片才会出现；用集合挡住同一轮
/// 反复排队。
final _imageDetailFetching = <String>{};

class _HistoryTurnPlaceholder extends StatelessWidget {
  const _HistoryTurnPlaceholder({super.key, required this.height});

  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: ClipRect(
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.only(top: 20),
          child: Text(
            context.tr('正在加载历史消息'),
            style: DwoText.shellChatBody.copyWith(
              color: context.dwo.textDisabled,
            ),
          ),
        ),
      ),
    ),
  );
}

// Estimate unseen rows from the content we already have, without building a
// Markdown/selection tree. Actual layout replaces this value once and the list
// remembers it. Closed work details and thought bodies are never read here.
double _estimateTurnHeight(
  ShellChatTurn turn,
  double width,
  TextScaler scaler,
) {
  if (!turn.loaded) return _unloadedTurnHeight(scaler);
  width = math.max(1, math.min(width, DwoMetrics.shellChatColumnWidth));
  var height = DwoMetrics.shellChatGap;
  if (turn.question != null || turn.attachments.isNotEmpty) {
    height +=
        _estimateUserBubbleRowHeight(
          turn.question ?? '',
          math.min(width - 28, DwoMetrics.shellChatBubbleMaxWidth),
          scaler,
          truncated: turn.questionTruncated && !turn.detailLoaded,
        ) +
        DwoMetrics.shellChatGap;
    if (turn.attachments.isNotEmpty) height += 80;
  }
  final answerIndex = turn.completed ? _finalAnswerIndex(turn.blocks) : -1;
  if (answerIndex >= 0) {
    // Collapsed, a finished turn reads as: steering prompts, one 工作过程 row,
    // the answer. Everything else in the process is hidden behind that row.
    final blocks = turn.blocks;
    final process = blocks.sublist(0, answerIndex);
    for (final block in process) {
      if (block is ShellChatSessionMessage) {
        height += 28.0;
        continue;
      }
      if (block is! ShellChatUserMessage) continue;
      height +=
          _estimateUserBubbleRowHeight(
            block.text,
            math.min(width - 28, DwoMetrics.shellChatBubbleMaxWidth),
            scaler,
            truncated: block.truncated && !turn.detailLoaded,
          ) +
          DwoMetrics.shellChatGap;
    }
    if (process.any(
      (block) =>
          block is! ShellChatUserMessage && block is! ShellChatSessionMessage,
    )) {
      height += 24 + DwoMetrics.shellChatAssistantGap;
    }
    if (blocks[answerIndex] case ShellChatParagraph(
      :final text,
      :final truncated,
    )) {
      height +=
          _estimateTextHeight(text, width, scaler.scale(15), 1.6) +
          DwoMetrics.shellChatAssistantGap;
      if (truncated && !turn.detailLoaded) height += 26;
    }
    for (var index = answerIndex + 1; index < blocks.length; index++) {
      final block = blocks[index];
      if (block is! ShellChatNotice) continue;
      height +=
          (block.isError ? 104.0 : 28.0) + DwoMetrics.shellChatAssistantGap;
    }
    if (turn.loaded) height += 28;
  } else {
    for (final block in turn.blocks) {
      height += switch (block) {
        ShellChatParagraph(:final text, :final truncated) =>
          _estimateTextHeight(text, width, scaler.scale(15), 1.6) +
              (truncated && !turn.detailLoaded ? 26.0 : 0.0),
        ShellChatUserMessage(:final text, :final truncated) =>
          _estimateUserBubbleRowHeight(
            text,
            math.min(width - 28, DwoMetrics.shellChatBubbleMaxWidth),
            scaler,
            truncated: truncated && !turn.detailLoaded,
          ),
        ShellChatSessionMessage() => 28.0,
        ShellChatPageLink() => 52.0,
        ShellChatToolGroup() => 28.0,
        ShellChatNotice(:final isError) => isError ? 104.0 : 28.0,
      };
      height += DwoMetrics.shellChatAssistantGap;
    }
  }
  if (turn.backgroundRuns.isNotEmpty) {
    height += turn.backgroundRuns.length * 28.0 + DwoMetrics.shellChatGap;
  }
  return math.max(1, height);
}

double _estimateUserBubbleRowHeight(
  String text,
  double width,
  TextScaler scaler, {
  required bool truncated,
}) {
  final fontSize = scaler.scale(15);
  final lineHeight = fontSize * 1.5;
  final natural = _estimateTextHeight(text, width, fontSize, 1.5);
  var collapsed = false;
  var textHeight = natural;
  if (!truncated) {
    final lines = _estimateTextLines(text, width, fontSize);
    if (lines > DwoMetrics.shellChatBubbleCollapseLines) {
      collapsed = true;
      textHeight = math.min(
        natural,
        lineHeight * DwoMetrics.shellChatBubbleCollapseLines,
      );
    }
  }
  return textHeight +
      20 +
      DwoMetrics.shellChatBubbleActionHeight +
      (collapsed
          ? DwoMetrics.shellChatBubbleFooterGap +
                DwoMetrics.shellChatBubbleFooterHeight
          : 0) +
      (truncated ? 26.0 : 0.0);
}

int _estimateTextLines(String text, double width, double fontSize) {
  var lines = 0;
  for (final paragraph in text.split(RegExp(r'\n\s*\n'))) {
    var lineWidth = 0.0;
    var paragraphLines = 1;
    for (final rune in paragraph.runes) {
      if (rune == 10) {
        paragraphLines++;
        lineWidth = 0;
      } else {
        lineWidth += fontSize * (rune < 0x2e80 ? .52 : 1);
        if (lineWidth > math.max(1, width)) {
          paragraphLines++;
          lineWidth = 0;
        }
      }
    }
    lines += paragraphLines;
  }
  return lines;
}

double _estimateTextHeight(
  String text,
  double width,
  double fontSize,
  double lineHeight,
) {
  var height = 0.0;
  for (final paragraph in text.split(RegExp(r'\n\s*\n'))) {
    if (height > 0) height += 10;
    var lineWidth = 0.0;
    var lines = 1;
    for (final rune in paragraph.runes) {
      if (rune == 10) {
        lines++;
        lineWidth = 0;
      } else {
        lineWidth += fontSize * (rune < 0x2e80 ? .52 : 1);
        if (lineWidth > math.max(1, width)) {
          lines++;
          lineWidth = 0;
        }
      }
    }
    height += lines * fontSize * lineHeight;
  }
  return height;
}

class _TranscriptTurn extends StatelessWidget {
  const _TranscriptTurn({
    super.key,
    required this.turn,
    required this.identity,
    this.turnId,
    this.isCurrentTurn = true,
    this.laterTurnCount = 0,
    this.onHydrateTurn,
    this.onEditMessage,
    this.onForkMessage,
    this.onOpenSession,
    required this.gap,
  });
  final ShellChatTurn turn;
  final String identity;
  final String? turnId;
  final bool isCurrentTurn;
  final int laterTurnCount;
  final HydrateTurnCallback? onHydrateTurn;
  final EditUserMessageCallback? onEditMessage;
  final ForkUserMessageCallback? onForkMessage;
  final OpenSessionCallback? onOpenSession;

  /// Every finished turn gets one compact "changed this turn" card for
  /// multi-file work, outside the completed-work disclosure. A single edit
  /// already has its own inline card.
  final double gap;
  @override
  Widget build(BuildContext context) {
    final turn = this.turn;
    // Editing rewinds the source, while a durable prompt can be forked mid-turn.
    final editCallback = turn.completed ? onEditMessage : null;
    final forkCallback = onForkMessage;
    final hydrateCallback = onHydrateTurn;
    final Future<void> Function()? hydrateTurn =
        !turn.detailLoaded && hydrateCallback != null && turnId != null
        ? () => hydrateCallback(turnId!, extraTurnIds: turn.mergedTurnIds)
        : null;
    // 骨架里的图片没有数据：这一行进了视口就自动补详情，不用等用户点
    // 「工作过程」。补完 detailLoaded 变 true，不会重复触发。
    final hydrate = hydrateTurn;
    final imageTurnId = turnId;
    if (hydrate != null &&
        imageTurnId != null &&
        _turnNeedsHistoryImages(turn) &&
        _imageDetailFetching.add(imageTurnId)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(() async {
          try {
            await hydrate();
          } catch (_) {
            // 失败就留在集合外，下次滚到这一行再试。
          } finally {
            _imageDetailFetching.remove(imageTurnId);
          }
        }());
      });
    }
    VoidCallback? editAction(
      String? messageId,
      String text,
      List<ShellAttachment> attachments,
    ) {
      final callback = editCallback;
      final targetTurn = turnId;
      if (callback == null ||
          targetTurn == null ||
          messageId == null ||
          (text.trim().isEmpty && attachments.isEmpty)) {
        return null;
      }
      return () => unawaited(
        callback(
          turnId: targetTurn,
          messageId: messageId,
          text: text,
          attachments: attachments,
          isCurrentTurn: isCurrentTurn,
          laterTurnCount: laterTurnCount,
        ),
      );
    }

    VoidCallback? forkAction(String? messageId) {
      final callback = forkCallback;
      final targetTurn = turnId;
      if (callback == null || targetTurn == null || messageId == null) {
        return null;
      }
      return () =>
          unawaited(callback(turnId: targetTurn, messageId: messageId));
    }

    final children = <Widget>[
      if (turn.question != null || turn.attachments.isNotEmpty)
        _UserBubble(
          key: ValueKey('$identity:user'),
          text: turn.question ?? '',
          recordedAtMs: turn.startedAtMs,
          truncated: turn.questionTruncated && !turn.detailLoaded,
          onExpand: hydrateTurn,
          searchTargetId: ChatSearchTargetIds.question(identity),
          attachments: turn.attachments,
          label: turn.questionLabel,
          labelSource: turn.questionLabelSource,
          relaySessionId: turn.relaySessionId,
          onOpenSession: onOpenSession,
          onFork: forkAction(turn.questionId),
          onEdit: editAction(
            turn.questionId,
            turn.question ?? '',
            turn.attachments,
          ),
        ),
    ];
    final hasFinalAnswer =
        turn.completed && _finalAnswerIndex(turn.blocks) >= 0;
    if (hasFinalAnswer) {
      // Steering bubbles stay in the transcript at the point they were sent:
      // a turn can hold several answers, so pulling every bubble to the top
      // would detach it from the step it steered into.
      if (turn.blocks.isNotEmpty) {
        children.add(
          _CompletedTurn(
            identity: identity,
            turn: turn,
            turnId: turnId,
            isCurrentTurn: isCurrentTurn,
            laterTurnCount: laterTurnCount,
            onHydrate: hydrateTurn,
            onEditMessage: editCallback,
            onForkMessage: forkCallback,
            onOpenSession: onOpenSession,
          ),
        );
      }
    } else {
      var start = 0;
      void assistant(int end) {
        if (end == start) return;
        final blocks = turn.blocks.sublist(start, end);
        final segment = '$identity:$start';
        children.add(
          _TranscriptBlocks(
            identity: segment,
            turnIdentity: identity,
            blockOffset: start,
            turnId: turnId,
            isCurrentTurn: isCurrentTurn,
            isTailSegment: isCurrentTurn && end == turn.blocks.length,
            laterTurnCount: laterTurnCount,
            detailLoaded: turn.detailLoaded,
            onHydrate: hydrateTurn,
            onEditMessage: editCallback,
            onForkMessage: forkCallback,
            onOpenSession: onOpenSession,
            blocks: blocks,
            completed: turn.completed,
          ),
        );
      }

      for (final (index, block) in turn.blocks.indexed) {
        if (block is ShellChatUserMessage) {
          assistant(index);
          children.add(
            _UserBubble(
              key: ValueKey('$identity:user:${block.id}'),
              text: block.text,
              recordedAtMs: block.recordedAtMs,
              truncated: block.truncated && !turn.detailLoaded,
              onExpand: hydrateTurn,
              searchTargetId: ChatSearchTargetIds.userMessage(
                identity,
                block.id,
                index,
              ),
              attachments: block.attachments,
              label: block.label,
              labelSource: block.labelSource,
              relaySessionId: block.relaySessionId,
              onOpenSession: onOpenSession,
              onFork: forkAction(block.id),
              onEdit: editAction(block.id, block.text, block.attachments),
            ),
          );
          start = index + 1;
        }
      }
      assistant(turn.blocks.length);
    }
    // When there is no final answer, a single edit is already visible inline.
    // Keep the multi-file summary for those turns as well.
    if (turn.completed) {
      final changes = _collectTurnChanges(turn.blocks);
      if (changes.length > 1 || (hasFinalAnswer && changes.isNotEmpty)) {
        children.add(
          _TurnChanges(
            identity: identity,
            changes: changes,
            detailLoaded: turn.detailLoaded,
            onHydrate: hydrateTurn,
          ),
        );
      }
    }
    final absorbTrailingSegment =
        isCurrentTurn &&
        !turn.completed &&
        children.isNotEmpty &&
        turn.blocks.isNotEmpty &&
        turn.blocks.last is ShellChatToolGroup &&
        (turn.blocks.length == 1 ||
            turn.blocks[turn.blocks.length - 2] is ShellChatUserMessage);
    return Padding(
      padding: EdgeInsets.only(bottom: gap),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: DwoMetrics.shellChatColumnWidth,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (index, child) in children.indexed)
                if (absorbTrailingSegment && index == children.length - 1)
                  _TailAbsorbedSlot(
                    enabled: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (index > 0)
                          const SizedBox(height: DwoMetrics.shellChatGap),
                        child,
                      ],
                    ),
                  )
                else ...[
                  if (index > 0)
                    const SizedBox(height: DwoMetrics.shellChatGap),
                  child,
                ],
            ],
          ),
        ),
      ),
    );
  }
}

class _TruncatedTextExpandBar extends StatefulWidget {
  const _TruncatedTextExpandBar({required this.onExpand});

  final Future<void> Function()? onExpand;

  @override
  State<_TruncatedTextExpandBar> createState() =>
      _TruncatedTextExpandBarState();
}

class _TruncatedTextExpandBarState extends State<_TruncatedTextExpandBar> {
  bool _hovered = false;
  bool _loading = false;

  void _handleTap() {
    final expand = widget.onExpand;
    if (expand == null || _loading) return;
    setState(() => _loading = true);
    unawaited(
      expand().whenComplete(() {
        if (mounted) setState(() => _loading = false);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final clickable = widget.onExpand != null && !_loading;
    return MouseRegion(
      cursor: clickable ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: clickable ? (_) => setState(() => _hovered = true) : null,
      onExit: clickable ? (_) => setState(() => _hovered = false) : null,
      child: GestureDetector(
        onTap: clickable ? _handleTap : null,
        behavior: HitTestBehavior.opaque,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_loading)
                DwoStepSpinner(size: 12, color: dwo.accent)
              else
                Icon(
                  FLucideIcons.chevronsDown,
                  size: 13,
                  color: _hovered ? dwo.accent : dwo.textSecondary,
                ),
              const SizedBox(width: 5),
              Text(
                _loading ? context.tr('正在加载全文…') : context.tr('内容较长，点击展开全文'),
                style: DwoText.shellChatFoot.copyWith(
                  color: _loading || _hovered ? dwo.accent : dwo.textSecondary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Subscribe once per visible paragraph so a session's local image paths stay
/// relative to its working directory, including in completed work disclosures.
class _ChatParagraph extends ConsumerWidget {
  const _ChatParagraph({
    required this.text,
    this.messageId,
    this.recordedAtMs,
    this.streaming = false,
    this.completedAnswer = false,
    this.truncated = false,
    this.onExpand,
    this.searchTargetId,
  });

  final String text;
  final String? messageId;
  final int? recordedAtMs;
  final bool streaming;
  final bool completedAnswer;
  final bool truncated;
  final Future<void> Function()? onExpand;
  final String? searchTargetId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Keep links and selectable text separate. Streaming tokens must not
    // repeatedly announce the entire response as a live region.
    final cwd = ref.watch(
      activeAcpSessionProvider.select(
        (session) => session?.info['cwd'] as String?,
      ),
    );
    final scope = context.getInheritedWidgetOfExactType<_ChatViewportScope>();
    Widget prose(String data) => ChatMarkdown(
      data: data,
      streaming: streaming,
      historyCache: completedAnswer ? scope?.markdown : null,
      searchTargetId: searchTargetId,
      directory: cwd,
    );
    final message = messageId ?? searchTargetId;
    final parts = truncated || message == null || scope?.readOnly == true
        ? null
        : splitOpenUi(text, streaming: streaming);
    final markdown = Semantics(
      container: true,
      explicitChildNodes: true,
      label: context.tr('助手回复'),
      child: parts == null
          ? prose(text)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: DwoMetrics.shellChatGap,
              children: [
                for (final part in parts)
                  if (part.source != null)
                    _InlineOpenUi(
                      key: ValueKey((message, part.index)),
                      part: part,
                      message: message!,
                      recordedAtMs: recordedAtMs,
                      fallback: prose(part.raw),
                    )
                  else if (part.raw.trim().isNotEmpty)
                    prose(part.raw),
              ],
            ),
    );
    if (!truncated || onExpand == null) return markdown;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        markdown,
        const SizedBox(height: 6),
        _TruncatedTextExpandBar(onExpand: onExpand),
      ],
    );
  }
}

/// Keep hover updates local to the answer, including on completed turns.
class _AnswerWithActions extends StatefulWidget {
  const _AnswerWithActions({
    required this.text,
    this.messageId,
    required this.onFork,
    required this.recordedAtMs,
    this.streaming = false,
    this.completedAnswer = false,
    this.truncated = false,
    this.onExpand,
    this.searchTargetId,
  });

  final String text;
  final String? messageId;
  final VoidCallback? onFork;
  final int? recordedAtMs;
  final bool streaming;
  final bool completedAnswer;
  final bool truncated;
  final Future<void> Function()? onExpand;
  final String? searchTargetId;

  @override
  State<_AnswerWithActions> createState() => _AnswerWithActionsState();
}

class _AnswerWithActionsState extends State<_AnswerWithActions> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hovered = true),
    onExit: (_) => setState(() => _hovered = false),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ChatParagraph(
          text: widget.text,
          messageId: widget.messageId,
          recordedAtMs: widget.recordedAtMs,
          streaming: widget.streaming,
          completedAnswer: widget.completedAnswer,
          truncated: widget.truncated,
          onExpand: widget.onExpand,
          searchTargetId: widget.searchTargetId,
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: _ActionFade(
            visible: _hovered,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.onFork case final fork?)
                  ChatTooltip(
                    message: context.tr('从此分支'),
                    child: DwoIconButton(
                      icon: FLucideIcons.gitFork,
                      semanticLabel: context.tr('从此分支'),
                      variant: DwoIconButtonVariant.plain,
                      size: 28,
                      iconSize: 14,
                      onPressed: fork,
                    ),
                  ),
                ChatCopyButton(text: widget.text, label: context.tr('复制回答')),
                if (widget.recordedAtMs case final ms? when ms > 0)
                  Flexible(child: _MessageTime(ms)),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

class _TranscriptBlocks extends StatelessWidget {
  const _TranscriptBlocks({
    required this.identity,
    required this.turnIdentity,
    this.blockOffset = 0,
    this.turnId,
    this.isCurrentTurn = true,
    this.isTailSegment = false,
    this.laterTurnCount = 0,
    this.detailLoaded = true,
    this.onHydrate,
    this.onEditMessage,
    this.onForkMessage,
    this.onOpenSession,
    required this.blocks,
    required this.completed,
    this.process = false,
  });

  final String identity;
  final String turnIdentity;
  final int blockOffset;
  final String? turnId;
  final bool isCurrentTurn;
  final bool isTailSegment;
  final int laterTurnCount;
  final bool detailLoaded;
  final Future<void> Function()? onHydrate;
  final EditUserMessageCallback? onEditMessage;
  final ForkUserMessageCallback? onForkMessage;
  final OpenSessionCallback? onOpenSession;
  final List<ShellChatBlock> blocks;
  final bool completed;

  /// True inside a 工作过程 disclosure: every paragraph here is narration from
  /// the agent's working phase, never an answer.
  final bool process;

  @override
  Widget build(BuildContext context) {
    VoidCallback? editAction(
      String messageId,
      String text,
      List<ShellAttachment> attachments,
    ) {
      final callback = onEditMessage;
      final targetTurn = turnId;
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
          isCurrentTurn: isCurrentTurn,
          laterTurnCount: laterTurnCount,
        ),
      );
    }

    VoidCallback? forkAction(String messageId) {
      final callback = onForkMessage;
      final targetTurn = turnId;
      if (callback == null || targetTurn == null) return null;
      return () =>
          unawaited(callback(turnId: targetTurn, messageId: messageId));
    }

    // While a turn is still running there is no fold yet; the paragraph the
    // agent is writing stays an answer until it moves on to the next step, so
    // the rest of the prose is already painted as work here.
    final answer = process ? -1 : _finalAnswerIndex(blocks);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (index, block) in blocks.indexed)
          if (isTailSegment &&
              !process &&
              !completed &&
              index == blocks.length - 1 &&
              block is ShellChatToolGroup)
            _TailAbsorbedSlot(
              enabled: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (index > 0)
                    const SizedBox(height: DwoMetrics.shellChatAssistantGap),
                  _ToolGroup(
                    key: PageStorageKey('$identity:$index'),
                    turnIdentity: turnIdentity,
                    blockIndex: blockOffset + index,
                    group: block,
                    completed: completed,
                    detailLoaded: detailLoaded,
                    onHydrate: onHydrate,
                    onOpenSession: onOpenSession,
                  ),
                ],
              ),
            )
          else ...[
            if (index > 0)
              const SizedBox(height: DwoMetrics.shellChatAssistantGap),
            switch (block) {
              ShellChatUserMessage(
                :final text,
                :final id,
                :final attachments,
                :final label,
                :final labelSource,
                :final relaySessionId,
                :final truncated,
              ) =>
                _UserBubble(
                  text: text,
                  recordedAtMs: block.recordedAtMs,
                  truncated: truncated && !detailLoaded,
                  onExpand: onHydrate,
                  searchTargetId: ChatSearchTargetIds.userMessage(
                    turnIdentity,
                    id,
                    blockOffset + index,
                  ),
                  attachments: attachments,
                  label: label,
                  labelSource: labelSource,
                  relaySessionId: relaySessionId,
                  onOpenSession: onOpenSession,
                  onFork: forkAction(id),
                  onEdit: editAction(id, text, attachments),
                ),
              ShellChatParagraph(
                :final text,
                :final id,
                :final forkable,
                :final truncated,
              ) =>
                index == answer
                    ? forkable &&
                              id != null &&
                              onForkMessage != null &&
                              turnId != null
                          ? _AnswerWithActions(
                              messageId: id,
                              text: text,
                              recordedAtMs: block.recordedAtMs,
                              onFork: forkAction(id),
                              streaming: !completed,
                              truncated: truncated && !detailLoaded,
                              onExpand: onHydrate,
                              searchTargetId: ChatSearchTargetIds.paragraph(
                                turnIdentity,
                                blockOffset + index,
                              ),
                            )
                          : _ChatParagraph(
                              messageId: id,
                              recordedAtMs: block.recordedAtMs,
                              text: text,
                              streaming: !completed,
                              truncated: truncated && !detailLoaded,
                              onExpand: onHydrate,
                              searchTargetId: ChatSearchTargetIds.paragraph(
                                turnIdentity,
                                blockOffset + index,
                              ),
                            )
                    : _ChatParagraph(
                        messageId: id,
                        recordedAtMs: block.recordedAtMs,
                        text: text,
                        streaming: !completed,
                        truncated: truncated && !detailLoaded,
                        onExpand: onHydrate,
                        searchTargetId: ChatSearchTargetIds.paragraph(
                          turnIdentity,
                          blockOffset + index,
                        ),
                      ),
              ShellChatPageLink page => _UiPageCard(page),
              ShellChatToolGroup group => _ToolGroup(
                key: PageStorageKey('$identity:$index'),
                turnIdentity: turnIdentity,
                blockIndex: blockOffset + index,
                group: group,
                completed: completed,
                detailLoaded: detailLoaded,
                onHydrate: onHydrate,
                onOpenSession: onOpenSession,
              ),
              ShellChatNotice notice => _NoticeBlock(
                key: PageStorageKey('$identity:$index'),
                notice: notice,
              ),
              ShellChatSessionMessage message => _SessionMessageRow(
                key: PageStorageKey('$identity:session-message:$index'),
                message: message,
                onOpenSession: onOpenSession,
              ),
            },
          ],
      ],
    );
  }
}
