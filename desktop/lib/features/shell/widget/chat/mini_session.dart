part of '../chat_body.dart';

/// 小窗保留同一个输入条。进度只占用剩余空间，永远不参与原生窗口测量。
class MiniSessionWindow extends ConsumerWidget {
  const MiniSessionWindow({
    super.key,
    required this.conversation,
    required this.emptyLabel,
    required this.transcript,
  });

  final List<ShellChatTurn> conversation;
  final String emptyLabel;
  final Widget transcript;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final expanded = ref.watch(miniWindowProvider) == MiniMode.chat;
    final (sessionId, title) = ref.watch(
      shellControllerProvider.select((state) {
        final tab = state.activeTab;
        final id = tab?.sessionId;
        return (
          id,
          (id == null ? null : state.sessionById(id)?.title) ??
              tab?.title ??
              'Dwo',
        );
      }),
    );
    void show(MiniMode mode) =>
        unawaited(ref.read(miniWindowProvider.notifier).show(mode));
    void toggle() => show(expanded ? MiniMode.compact : MiniMode.chat);

    final content = ColoredBox(
      color: dwo.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 44,
            child: Padding(
              padding: const EdgeInsets.only(left: 16, right: 8, top: 4),
              child: Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanStart: (_) =>
                          unawaited(windowManager.startDragging()),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.rowTitle.copyWith(
                            color: dwo.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  DwoIconButton(
                    key: const ValueKey('mini-topic-switch'),
                    variant: DwoIconButtonVariant.plain,
                    semanticLabel: context.tr('切换话题'),
                    icon: FLucideIcons.search,
                    size: 32,
                    iconSize: 16,
                    color: dwo.textSecondary,
                    onPressed: ref
                        .read(shellControllerProvider.notifier)
                        .openSearch,
                  ),
                  DwoIconButton(
                    variant: DwoIconButtonVariant.plain,
                    semanticLabel: context.tr(expanded ? '收起迷你聊天' : '展开迷你聊天'),
                    icon: expanded
                        ? FLucideIcons.chevronUp
                        : FLucideIcons.chevronDown,
                    size: 32,
                    iconSize: 16,
                    color: dwo.textSecondary,
                    onPressed: toggle,
                  ),
                  DwoIconButton(
                    variant: DwoIconButtonVariant.plain,
                    semanticLabel: context.tr('展开完整窗口'),
                    icon: FLucideIcons.maximize2,
                    size: 32,
                    iconSize: 15,
                    color: dwo.textSecondary,
                    onPressed: () => show(MiniMode.normal),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: AnimatedSwitcher(
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : MiniWindowHost.transitionDuration,
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              layoutBuilder: (current, previous) => Stack(
                fit: StackFit.expand,
                children: [
                  for (final old in previous) IgnorePointer(child: old),
                  ?current,
                ],
              ),
              child: conversation.isEmpty
                  ? DwoAction(
                      key: const ValueKey('mini-empty'),
                      onPressed: toggle,
                      child: Center(
                        child: Text(
                          emptyLabel,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.shellChatTool.copyWith(
                            color: dwo.textSecondary,
                          ),
                        ),
                      ),
                    )
                  : expanded
                  ? Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: DwoScrollFade(
                        edgeFade: 18,
                        fadeColor: dwo.surface,
                        child: transcript,
                      ),
                    )
                  : DwoAction(
                      label: context.tr('展开迷你聊天'),
                      onPressed: toggle,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                        child: DwoChatFontScale(
                          child: MediaQuery.withClampedTextScaling(
                            maxScaleFactor: 1.15,
                            child: _MiniProgress(
                              key: ValueKey((sessionId, conversation.length)),
                              turn: conversation.lastOrNull,
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            child: ShellComposer(key: ValueKey(sessionId), mini: true),
          ),
        ],
      ),
    );
    // Windows 隐藏标题栏后，原生顶边几乎没有拖拽区域，向内补 5 个逻辑像素。
    return Stack(
      fit: StackFit.expand,
      children: [
        content,
        if (expanded && Theme.of(context).platform == TargetPlatform.windows)
          const DragToResizeArea(resizeEdgeSize: 5, child: SizedBox.expand()),
      ],
    );
  }
}

class _MiniProgress extends ConsumerWidget {
  const _MiniProgress({super.key, required this.turn});
  final ShellChatTurn? turn;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pending = ref.watch(
      activeAcpSessionProvider.select(
        (session) => session?.permissions.isNotEmpty == true
            ? '等待批准'
            : session?.questionnaires.isNotEmpty == true
            ? '等待你的回答'
            : null,
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // 四行草稿优先占用空间，剩余高度仅够一行时保留最新进度。
        if (constraints.maxHeight < 21) return const SizedBox.shrink();
        final brief = constraints.maxHeight < 64;
        return Align(
          alignment: Alignment.centerLeft,
          child: pending != null
              ? _ToolLine(verb: pending)
              : _content(context, brief),
        );
      },
    );
  }

  Widget _content(BuildContext context, bool brief) {
    final latest = turn;
    if (latest == null || !latest.loaded) {
      return const _ToolLine(verb: '加载中…', spinning: true);
    }
    // 从最新事件往回看，不让常驻的后台终端遮住新的思考或回复。
    for (var i = latest.blocks.length - 1; i >= 0; i--) {
      final block = latest.blocks[i];
      if (block is ShellChatParagraph && block.text.trim().isNotEmpty) {
        return _reply(context, block.text.trim(), lines: brief ? 1 : 2);
      }
      if (block is ShellChatNotice) {
        return _reply(context, _noticeSummary(context, block));
      }
      if (block is! ShellChatToolGroup || block.tools.isEmpty) continue;
      final tools = block.tools;
      final tool = tools.last;
      if (tool is ShellChatThink && (tool.running || !latest.completed)) {
        if (brief) return const _ToolLine(verb: '思考');
        return _MiniThought(thought: tool);
      }
      final runs = tools.reversed
          .whereType<ShellChatRun>()
          .where((t) => t.foregroundRunning)
          .take(brief ? 1 : 2);
      if (runs.isNotEmpty) return _terminals(context, runs.toList().reversed);
      if (latest.completed) continue;
      return switch (tool) {
        ShellChatRun() => _terminal(context, tool.summary),
        ShellChatTerminalRef() => _terminal(context, tool.summary),
        ShellChatRead() => _ToolLine(verb: tool.name, path: tool.path),
        ShellChatEdit() => _ToolLine(verb: tool.name, path: tool.path),
        ShellChatActivity() => _reply(
          context,
          [context.tr(tool.name), ?tool.target].join(' '),
        ),
        ShellChatNoticeTool() => _reply(
          context,
          _noticeSummary(context, tool.notice),
        ),
        _ => _reply(context, context.tr(tool.name)),
      };
    }
    if (latest.backgroundRuns.isNotEmpty) {
      return _terminals(context, latest.backgroundRuns.take(brief ? 1 : 2));
    }
    return _ToolLine(
      verb: latest.completed ? '已完成' : '思考',
      icon: latest.completed ? FLucideIcons.check : FLucideIcons.brain,
    );
  }

  Widget _reply(BuildContext context, String text, {int lines = 2}) => Text(
    text,
    maxLines: lines,
    overflow: TextOverflow.ellipsis,
    style: DwoText.shellChatBody.copyWith(color: context.dwo.textPrimary),
  );

  Widget _terminals(BuildContext context, Iterable<ShellChatRun> runs) =>
      Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 10,
        children: [for (final run in runs) _terminal(context, run.summary)],
      );

  Widget _terminal(BuildContext context, String? summary) {
    final color = context.dwo.chatToolText;
    return Row(
      spacing: DwoMetrics.shellChatRowGap,
      children: [
        Icon(
          FLucideIcons.squareTerminal,
          size: DwoMetrics.shellChatIcon,
          color: color,
        ),
        Expanded(
          child: Text(
            summary?.trim().isNotEmpty == true
                ? summary!.trim()
                : context.tr('运行命令'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DwoText.shellChatTool.copyWith(color: color),
          ),
        ),
      ],
    );
  }
}

/// 跟随会话内容直接刷新，分页记录只取尾页。
class _MiniThought extends StatelessWidget {
  const _MiniThought({required this.thought});
  final ShellChatThink thought;

  String _tail() {
    final count = thought.hasPagedBody ? thought.bodyPageCount : 0;
    final body = thought.hasPagedBody
        ? (count > 0 ? thought.bodyPageAt(count - 1) : '')
        : thought.body ?? '';
    return body.substring(math.max(0, body.length - 512)).trimRight();
  }

  @override
  Widget build(BuildContext context) {
    final style = DwoText.shellChatThink.copyWith(
      color: context.dwo.chatToolText,
    );
    final lineHeight =
        MediaQuery.textScalerOf(context).scale(style.fontSize!) * style.height!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _ToolLine(verb: '思考'),
        const SizedBox(height: 6),
        Flexible(
          child: Container(
            height: lineHeight * 2,
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  width: DwoMetrics.shellChatThinkBar,
                  color: context.dwo.chatThinkBar,
                ),
              ),
            ),
            padding: const EdgeInsets.only(left: DwoMetrics.shellChatThinkGap),
            alignment: Alignment.topLeft,
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.bottomLeft,
                minHeight: lineHeight * 2,
                maxHeight: double.infinity,
                child: Text(_tail(), style: style),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
