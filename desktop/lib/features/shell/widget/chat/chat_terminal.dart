part of '../chat_body.dart';

/// 运行项默认显示终端图标、摘要和小箭头。
/// 展开卡片后，点击命令可查看完整内容，下方显示输出和状态。
class _RunItem extends ConsumerWidget {
  const _RunItem({
    super.key,
    required this.run,
    this.searchTargetId,
    required this.completed,
    required this.expanded,
    required this.onToggle,
  });

  final ShellChatRun run;
  final String? searchTargetId;
  final bool completed;
  final bool expanded;
  final VoidCallback onToggle;

  Widget _buildTitle(BuildContext context) {
    final dwo = context.dwo;
    final style = DwoText.shellChatTool.copyWith(color: dwo.chatToolText);
    final targetId = searchTargetId;
    final scope = targetId == null ? null : ChatSearchScope.maybeOf(context);
    ChatCodeSearch? search;
    if (targetId != null &&
        scope != null &&
        scope.snapshot.isActive &&
        scope.snapshot.hasMatchesInTarget(targetId)) {
      search = ChatCodeSearch(
        matcher: scope.snapshot.matcher!,
        startMatchIndex: 0,
        activeLocalIndex: scope.snapshot.activeLocalIndexFor(targetId),
        activeAnchorKey: scope.activeAnchorKey,
        activeCaret: scope.activeCaret,
      );
    }
    final showCommand =
        (run.summary?.trim().isEmpty ?? true) && run.command.trim().isNotEmpty;
    return ChatCodeText(
      run.displayTitle,
      language: showCommand ? 'shell' : '',
      style: style,
      search: search,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mobile = ref.watch(mobileClientProvider);
    final dwo = context.dwo;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: expanded,
          label: context.tr('命令输出'),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: mobile
                  ? () => showMobileCommandOutput(context, run)
                  : onToggle,
              child: Row(
                spacing: DwoMetrics.shellChatRowGap,
                children: [
                  Icon(
                    FLucideIcons.squareTerminal,
                    size: DwoMetrics.shellChatIcon,
                    color: dwo.chatToolText,
                  ),
                  Flexible(
                    child: DwoTextShimmer(
                      active: run.running,
                      baseColor: _shimmerBaseColor(context),
                      highlightColor: dwo.textPrimary,
                      child: _buildTitle(context),
                    ),
                  ),
                  _Chevron(expanded: expanded, color: dwo.chatToolText),
                ],
              ),
            ),
          ),
        ),
        if (!mobile)
          _Collapse(
            expanded: expanded,
            gap: DwoMetrics.shellChatItemGap,
            child: _TerminalCard(
              storageKey: key,
              run: run,
              completed: completed,
            ),
          ),
      ],
    );
  }
}

/// 聊天卡片和轨迹预览共用命令、输出和页脚。轨迹预览另有固定标题栏。
class _TerminalCard extends StatefulWidget {
  const _TerminalCard({
    super.key,
    this.storageKey,
    this.onClose,
    this.workspace,
    required this.run,
    required this.completed,
  });

  final Key? storageKey;
  final ({String query, int? active})? workspace;
  final VoidCallback? onClose;
  final ShellChatRun run;
  final bool completed;

  @override
  State<_TerminalCard> createState() => _TerminalCardState();
}

class _TerminalCardState extends State<_TerminalCard> {
  bool _commandExpanded = false;
  bool _hovered = false;
  bool _focused = false;
  bool _restored = false;

  void _saveCommand() => PageStorage.maybeOf(context)?.writeState(
    context,
    _commandExpanded,
    identifier: (widget.storageKey, 'command-expanded'),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_restored) return;
    _restored = true;
    final saved = PageStorage.maybeOf(
      context,
    )?.readState(context, identifier: (widget.storageKey, 'command-expanded'));
    _commandExpanded = saved is bool ? saved : widget.onClose != null;
  }

  @override
  void didUpdateWidget(covariant _TerminalCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onClose == null &&
        widget.completed &&
        !oldWidget.completed &&
        _commandExpanded) {
      // Completion is a hard visual boundary. Do not carry a manually
      // expanded command title into the stable final result.
      _commandExpanded = false;
      _saveCommand();
    }
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    // Keep horizontal padding inside each row so the scrollbar stays flush
    // with the right edge, including when the preview is resized.
    final body = Padding(
      padding: DwoMetrics.shellChatTerminalPadding,
      child: LayoutBuilder(builder: _body),
    );
    if (widget.onClose case final close?) {
      return _TrajectoryPreviewFrame(
        icon: FLucideIcons.squareTerminal,
        title: context.tr('终端'),
        closeKey: const ValueKey('trajectory-terminal-close'),
        onClose: close,
        child: body,
      );
    }
    return Container(
      decoration: BoxDecoration(
        color: dwo.chatCodeSurface,
        border: Border.all(
          color: dwo.chatFrameBorder,
          width: DwoMetrics.hairlineOf(context),
        ),
        borderRadius: BorderRadius.circular(DwoMetrics.shellChatCodeRadius),
      ),
      child: body,
    );
  }

  Widget _body(BuildContext context, BoxConstraints constraints) {
    final run = widget.run;
    final dwo = context.dwo;
    final command = DwoText.shellChatTerminal.copyWith(color: dwo.chatToolText);
    final output = run.output;
    // The trajectory assigns a fixed viewport. Inline chat cards size to their
    // content and keep their original output cap.
    final fill = widget.onClose != null || widget.workspace != null;
    final commandText = ChatCodeText(
      run.command,
      language: 'shell',
      style: command,
      maxLines: _commandExpanded ? null : 1,
      overflow: _commandExpanded ? TextOverflow.clip : TextOverflow.ellipsis,
    );

    // In a free pane the expanded command and the output form one document.
    // Only the compact trajectory preview needs its own command viewport.
    final scrollCommand = widget.workspace != null && _commandExpanded;
    final commandRow = Focus(
      onFocusChange: (value) => setState(() => _focused = value),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Padding(
          padding: DwoMetrics.shellChatTerminalInset,
          child: Row(
            crossAxisAlignment: _commandExpanded
                ? CrossAxisAlignment.start
                : CrossAxisAlignment.center,
            spacing: DwoMetrics.shellChatRowGap,
            children: [
              Expanded(
                child: Semantics(
                  button: true,
                  expanded: _commandExpanded,
                  label: context.tr('完整命令'),
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: SelectionArea(
                      contextMenuBuilder: dwoSelectableContextMenu,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => setState(() {
                          _commandExpanded = !_commandExpanded;
                          _saveCommand();
                        }),
                        child: widget.onClose != null && _commandExpanded
                            ? ConstrainedBox(
                                constraints: BoxConstraints(
                                  // Give extra height to the output when
                                  // the user drags the turn taller.
                                  maxHeight: math.min(
                                    108,
                                    constraints.maxHeight * .38,
                                  ),
                                ),
                                child: dwoScrollView(
                                  primary: false,
                                  child: commandText,
                                ),
                              )
                            : commandText,
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: 28,
                height: 28,
                child: _hovered || _focused
                    ? ChatCopyButton(
                        text: run.command,
                        label: context.tr('复制命令'),
                      )
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: DwoMetrics.shellChatTerminalGap,
      children: [
        if (!scrollCommand) commandRow,
        if (fill)
          Expanded(
            key: const ValueKey('terminal-viewport'),
            child: output.isEmpty && !scrollCommand
                ? const SizedBox.shrink()
                : _TerminalOutput(
                    lines: output,
                    fill: true,
                    workspace: widget.workspace,
                    header: scrollCommand ? commandRow : null,
                  ),
          )
        else if (output.isNotEmpty)
          _TerminalOutput(lines: output),
        Padding(
          padding: DwoMetrics.shellChatTerminalInset,
          child: _RunFooter(
            run: run,
            outputText: output.isEmpty
                ? null
                : output.map((line) => line.text).join('\n'),
          ),
        ),
      ],
    );
  }
}

/// Even an expanded terminal builds only the output lines near its viewport.
class _TerminalOutput extends StatefulWidget {
  const _TerminalOutput({
    required this.lines,
    this.fill = false,
    this.workspace,
    this.header,
  });
  final ({String query, int? active})? workspace;

  final List<ShellChatOutputLine> lines;
  final bool fill;
  final Widget? header;

  @override
  State<_TerminalOutput> createState() => _TerminalOutputState();
}

class _TerminalOutputState extends State<_TerminalOutput> {
  final _scroll = ScrollController();
  late final _list = ListController();
  bool _atTail = true;
  bool get _searching => widget.workspace?.query.isNotEmpty == true;

  void _revealMatch() {
    final active = widget.workspace?.active;
    if (active == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          widget.workspace?.active != active ||
          !_list.isAttached ||
          !_scroll.hasClients) {
        return;
      }
      _list.jumpToItem(index: active, scrollController: _scroll, alignment: .5);
    });
  }

  bool _tailJumpScheduled = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_handleScroll);
    // 第一次展开时 ListView 还没量出 maxScrollExtent，等这一帧布局完再贴底。
    if (_searching) {
      _revealMatch();
    } else if (widget.header == null) {
      _scheduleTailJump();
    } else {
      _atTail = false;
    }
  }

  @override
  void didUpdateWidget(covariant _TerminalOutput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.header == null && widget.header != null) {
      _atTail = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.header != null && _scroll.hasClients) {
          _scroll.jumpTo(0);
        }
      });
      return;
    }
    // 终端在流式追加时，只有读者本来就贴着底才继续跟随；用户手动往上翻
    // 之后不要把他拽回底部。最后一行文本变化也要跟（有的流会原地改写末行）。
    final grew = widget.lines.length != oldWidget.lines.length;
    final lastChanged =
        widget.lines.isNotEmpty &&
        oldWidget.lines.isNotEmpty &&
        widget.lines.last.text != oldWidget.lines.last.text;
    if (_searching) {
      if (widget.workspace != oldWidget.workspace) _revealMatch();
    } else if (_atTail && (grew || lastChanged)) {
      _scheduleTailJump();
    }
  }

  @override
  void dispose() {
    if (widget.workspace != null) _list.dispose();
    _scroll.removeListener(_handleScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _handleScroll() {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    _atTail = position.pixels >= position.maxScrollExtent - 1;
  }

  void _scheduleTailJump() {
    if (_tailJumpScheduled || _searching) return;
    _tailJumpScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _tailJumpScheduled = false;
      if (!mounted || !_scroll.hasClients || _searching || !_atTail) return;
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
      _atTail = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final output = _output(context);
    if (!widget.fill) {
      return ConstrainedBox(
        constraints: const BoxConstraints(
          maxHeight: DwoMetrics.shellChatCodeHeight,
        ),
        child: output,
      );
    }
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (event) {
        // Shrinking the preview can move the last line below the viewport.
        if (!_searching && _atTail && event.metrics.extentAfter > 1) {
          _scheduleTailJump();
          WidgetsBinding.instance.ensureVisualUpdate();
        }
        return false;
      },
      child: output,
    );
  }

  Widget _output(BuildContext context) {
    final workspace = widget.workspace;
    final dwo = context.dwo;
    final padding = EdgeInsets.only(
      left: DwoMetrics.shellChatTerminalInset.left,
      right: DwoMetrics.shellChatScrollbar + DwoMetrics.shellChatRowGap,
    );
    final matcher = workspace != null && _searching
        ? RegExp(RegExp.escape(workspace.query), caseSensitive: false)
        : null;
    Widget lineAt(BuildContext context, int index) {
      final line = widget.lines[index];
      final style = DwoText.shellChatTerminal.copyWith(
        color: line.dim ? dwo.textSecondary : dwo.textPrimary,
      );
      return Padding(
        padding: EdgeInsets.only(
          bottom: index == widget.lines.length - 1
              ? 0
              : DwoMetrics.shellChatOutputGap,
        ),
        child: matcher == null || !matcher.hasMatch(line.text)
            ? Text(line.text, style: style)
            : Text.rich(
                highlightPlainText(
                  text: line.text,
                  style: style,
                  matcher: matcher,
                  matchColor: index == workspace?.active
                      ? dwo.chatSearchActiveMatch
                      : dwo.chatSearchMatch,
                  activeMatchColor: dwo.chatSearchActiveMatch,
                  startMatchIndex: 0,
                  activeLocalIndex: null,
                ).span,
              ),
      );
    }

    return SelectionArea(
      contextMenuBuilder: dwoSelectableContextMenu,
      child: Scrollbar(
        controller: _scroll,
        thumbVisibility: !isMobileClient,
        child: DwoScrollFade(
          fadeColor: widget.fill && workspace == null
              ? dwo.surface
              : dwo.chatCodeSurface,
          edgeFade: DwoMetrics.shellChatCodeEdgeFade,
          child: workspace == null
              ? ListView.builder(
                  controller: _scroll,
                  primary: false,
                  shrinkWrap: !widget.fill,
                  padding: padding,
                  itemCount: widget.lines.length,
                  itemBuilder: lineAt,
                )
              : CustomScrollView(
                  controller: _scroll,
                  primary: false,
                  slivers: [
                    if (widget.header case final header?)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.only(
                            bottom: DwoMetrics.shellChatTerminalGap,
                          ),
                          child: header,
                        ),
                      ),
                    SliverPadding(
                      padding: padding,
                      sliver: SuperSliverList.builder(
                        listController: _list,
                        itemCount: widget.lines.length,
                        itemBuilder: lineAt,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

/// 终端页脚：左边一颗点 + 退出码，右边耗时与复制输出按钮。
///
/// 完成态的点是绿的（`exit 0`）、非 0 走 `$danger`；运行中换成 spinner +
/// `运行中…`，整截走 `$accent`。耗时靠右站，右边和上面那些代码行同一条内边距。
class _RunFooter extends StatelessWidget {
  const _RunFooter({required this.run, this.outputText});

  final ShellChatRun run;
  final String? outputText;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final color = run.running ? dwo.accent : dwo.textSecondary;

    return Row(
      spacing: DwoMetrics.shellChatRowGap,
      children: [
        if (run.running)
          DwoStepSpinner(size: DwoMetrics.shellChatFootIcon, color: dwo.accent)
        else
          SizedBox(
            width: DwoMetrics.shellChatDot,
            height: DwoMetrics.shellChatDot,
            child: DecoratedBox(
              decoration: BoxDecoration(
                // 有退出码：0 绿、非 0 红；没有（丢失/被收掉）：中性灰。
                color: switch (run.exitCode) {
                  0 => dwo.chatDiffAddText,
                  null => dwo.textSecondary,
                  _ => dwo.danger,
                },
                shape: BoxShape.circle,
              ),
            ),
          ),
        Text(
          run.status,
          style: DwoText.shellChatTerminalFoot.copyWith(color: color),
        ),
        const Spacer(),
        if (run.elapsedLabel case final elapsed? when !run.running)
          Text(
            elapsed,
            style: DwoText.shellChatTerminalFoot.copyWith(
              color: dwo.textSecondary,
            ),
          ),
        if (outputText case final text? when text.isNotEmpty)
          ChatCopyButton(text: text, label: context.tr('复制输出')),
      ],
    );
  }
}

/// 展开 / 收起那颗 13×13 的 chevron：收起指右、展开翻成指下
/// （同一个字形转 90°，和状态栏那两颗药丸一个做派）。
class _Chevron extends StatelessWidget {
  const _Chevron({required this.expanded, required this.color});

  final bool expanded;
  final Color color;

  @override
  Widget build(BuildContext context) => AnimatedRotation(
    turns: expanded ? 0.25 : 0,
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : DwoMetrics.shellChatChevronDuration,
    child: Icon(
      FLucideIcons.chevronRight,
      size: DwoMetrics.shellChatIcon,
      color: color,
    ),
  );
}

/// 代码块（diff / 终端输出）的滚动视窗。
///
/// 展开之后**高度封顶**（[DwoMetrics.shellChatCodeHeight]），超出的部分在里面
/// 滚，右边挂一根**常显**的滑块给用户调 —— 产品要的就是这个：一块 diff 不能
/// 把整段对话顶到天上去。
///
/// 自备 `ScrollController`：外面还有一个整段对话的大滚动视图，不能让两根滚动条
/// 抢同一个 controller。右边留一条空档，滑块不压着代码。
class _CodeScroll extends StatefulWidget {
  const _CodeScroll({required this.child, this.padding});

  final Widget child;

  /// 内容右侧的留白：默认给滑块让出 12。铺底色的内容（diff）传
  /// [EdgeInsets.zero]，让底色一直铺到框的右缘 —— 否则滑块旁边会漏出
  /// 一条跟底色不同的缝（亮色主题下就是那条很扎眼的白条）。
  final EdgeInsets? padding;

  @override
  State<_CodeScroll> createState() => _CodeScrollState();
}

class _CodeScrollState extends State<_CodeScroll> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(
        maxHeight: DwoMetrics.shellChatCodeHeight,
      ),
      // 不套 `ScrollbarTheme`：和终端输出那块用同一个默认 `Scrollbar`
      // （同宽、同圆角、同颜色），两块代码视窗的滑块才是同一根。
      child: Scrollbar(
        controller: _controller,
        thumbVisibility: !isMobileClient,
        child: dwoScrollView(
          controller: _controller,
          padding:
              widget.padding ??
              EdgeInsets.only(
                right:
                    DwoMetrics.shellChatScrollbar + DwoMetrics.shellChatRowGap,
              ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// 从标题下缘拉开的抽屉。关闭时保留原内容直到动画结束，避免正文先消失、
/// 外框再缩回去；完全关闭后才卸载内容，不让长思考或终端树一直占用资源。
class _Collapse extends StatefulWidget {
  const _Collapse({
    super.key,
    required this.expanded,
    required this.gap,
    required this.child,
    this.onDismissed,
  });

  final bool expanded;
  final double gap;
  final Widget child;
  final VoidCallback? onDismissed;

  @override
  State<_Collapse> createState() => _CollapseState();
}

class _CollapseState extends State<_Collapse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _curve;
  late bool _showChild = widget.expanded;
  Widget? _closingChild;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      value: widget.expanded ? 1 : 0,
      duration: DwoMetrics.shellChatDrawerDuration,
      reverseDuration: DwoMetrics.shellChatDrawerReverseDuration,
    )..addStatusListener(_handleStatus);
    _curve = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
  }

  void _handleStatus(AnimationStatus status) {
    if (status != AnimationStatus.dismissed || widget.expanded || !_showChild) {
      return;
    }
    setState(() {
      _showChild = false;
      _closingChild = null;
    });
    widget.onDismissed?.call();
  }

  @override
  void didUpdateWidget(covariant _Collapse oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded == widget.expanded) return;
    if (widget.expanded) {
      _showChild = true;
      _closingChild = null;
      if (MediaQuery.disableAnimationsOf(context)) {
        _controller.value = 1;
      } else {
        _controller.forward();
      }
    } else {
      _closingChild = oldWidget.child;
      if (MediaQuery.disableAnimationsOf(context)) {
        _showChild = false;
        _closingChild = null;
        _controller.value = 0;
      } else {
        _controller.reverse();
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!MediaQuery.disableAnimationsOf(context)) return;
    _controller.stop();
    _closingChild = null;
    _showChild = widget.expanded;
    _controller.value = widget.expanded ? 1 : 0;
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_showChild) {
      return const SizedBox(width: double.infinity, height: 0);
    }
    final child = widget.expanded
        ? widget.child
        : _closingChild ?? widget.child;
    return SizeTransition(
      sizeFactor: _curve,
      alignment: Alignment.topCenter,
      child: FadeTransition(
        opacity: _curve,
        child: IgnorePointer(
          ignoring: !widget.expanded,
          child: ExcludeSemantics(
            excluding: !widget.expanded,
            child: Padding(
              padding: EdgeInsets.only(top: widget.gap),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
