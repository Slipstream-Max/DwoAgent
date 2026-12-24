part of '../chat_body.dart';

/// Common selection and hover style for trajectory items and chat file reviews.
class _ChatPreviewRow extends StatelessWidget {
  const _ChatPreviewRow({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.iconLabel,
    this.iconColor,
    this.labelStyle,
    this.wrapLabel,
    this.running = false,
    this.trailing = const [],
  });

  final IconData icon;
  final String? iconLabel;
  final Color? iconColor;
  final String label;
  final TextStyle? labelStyle;
  final bool selected;
  final bool running;
  final VoidCallback? onTap;
  final Widget Function(Widget label)? wrapLabel;
  final List<Widget> trailing;

  static const height = 32.0;
  static const _radius = BorderRadius.all(Radius.circular(8));

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final tint = selected ? dwo.textPrimary : dwo.chatToolText;
    final text = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: labelStyle ?? DwoText.shellChatTool.copyWith(color: tint),
    );
    return Semantics(
      button: onTap != null,
      selected: selected,
      child: SizedBox(
        height: height,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: Material(
            // Resolve the file card's neutral selection once against its
            // surface so it looks identical on the bare timeline.
            color: selected
                ? Color.alphaBlend(dwo.glassTrack, dwo.chatCodeSurface)
                : Colors.transparent,
            borderRadius: _radius,
            child: InkWell(
              onTap: onTap,
              borderRadius: _radius,
              hoverColor: selected
                  ? Colors.transparent
                  : dwo.glassTrack.withValues(alpha: .04),
              focusColor: dwo.glassTrack,
              highlightColor: dwo.glassTrack,
              splashColor: Colors.transparent,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  spacing: DwoMetrics.shellChatRowGap,
                  children: [
                    Icon(
                      icon,
                      semanticLabel: iconLabel,
                      size: DwoMetrics.shellChatIcon,
                      color: iconColor ?? tint,
                    ),
                    Expanded(
                      child: running
                          ? DwoTextShimmer(
                              active: true,
                              baseColor: _shimmerBaseColor(context, base: tint),
                              highlightColor: dwo.textPrimary,
                              child: text,
                            )
                          : wrapLabel?.call(text) ?? text,
                    ),
                    ...trailing,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NoticeBlock extends StatefulWidget {
  const _NoticeBlock({super.key, required this.notice});

  final ShellChatNotice notice;

  @override
  State<_NoticeBlock> createState() => _NoticeBlockState();
}

class _NoticeBlockState extends State<_NoticeBlock> {
  late bool _expanded = widget.notice.isError;

  @override
  void didUpdateWidget(covariant _NoticeBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.notice.isError && widget.notice.isError) {
      _expanded = true;
    }
  }

  void _toggle() => setState(() => _expanded = !_expanded);

  @override
  Widget build(BuildContext context) {
    final notice = widget.notice;
    final error = notice.isError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ToolLine(
          verb: _noticeSummary(context, notice),
          icon: _noticeIcon(notice),
          color: error ? context.dwo.danger : null,
          expanded: error ? _expanded : null,
          onTap: error ? _toggle : null,
        ),
        if (error)
          _Collapse(
            expanded: _expanded,
            gap: DwoMetrics.shellChatRowGap,
            child: _NoticeErrorCard(notice: notice),
          ),
      ],
    );
  }
}

class _NoticeErrorCard extends StatelessWidget {
  const _NoticeErrorCard({required this.notice});

  final ShellChatNotice notice;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final detail = _noticeDetail(notice);
    final type = _noticeErrorType(context, notice);
    final copyText = detail ?? type;

    return Container(
      margin: EdgeInsets.only(
        left: DwoMetrics.shellChatIcon + DwoMetrics.shellChatRowGap,
      ),
      padding: const EdgeInsets.fromLTRB(10, 6, 4, 8),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          dwo.danger.withValues(alpha: 0.05),
          dwo.surface,
        ),
        border: Border.all(color: dwo.danger.withValues(alpha: 0.22)),
        borderRadius: BorderRadius.circular(DwoMetrics.shellChatBubbleRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  type,
                  style: DwoText.shellChatTool.copyWith(color: dwo.danger),
                ),
              ),
              ChatCopyButton(text: copyText, label: context.tr('复制错误信息')),
            ],
          ),
          if (detail != null) ...[
            const SizedBox(height: 2),
            ConstrainedBox(
              constraints: const BoxConstraints(
                maxHeight: DwoMetrics.shellChatCodeHeight,
              ),
              child: dwoScrollView(
                child: SelectableText(
                  contextMenuBuilder: dwoEditableContextMenu,
                  detail,
                  style: DwoText.shellChatPath.copyWith(
                    color: dwo.textSecondary,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _MeasureChatSize extends SingleChildRenderObjectWidget {
  const _MeasureChatSize({required this.onSize, required super.child});
  final ValueChanged<Size> onSize;
  @override
  RenderObject createRenderObject(BuildContext context) =>
      _MeasureChatSizeBox(onSize);
  @override
  void updateRenderObject(
    BuildContext context,
    _MeasureChatSizeBox renderObject,
  ) {
    renderObject.onSize = onSize;
  }
}

class _MeasureChatSizeBox extends RenderProxyBox {
  _MeasureChatSizeBox(this.onSize);
  ValueChanged<Size> onSize;
  @override
  void performLayout() {
    super.performLayout();
    onSize(size);
  }
}

/// 输入条那条线往下的**渐隐**。
///
/// 从输入条**顶边**（一点不淡）慢慢淡到输入条**底边**、再到对话区底边
/// ＝状态栏上沿（基本就是底色）—— 输入条和状态栏之间那条缝里字还看得见，
/// 那是「慢慢隐去」的那一段。
///
/// 这层不含模糊（输入条本身是不透明实底，见 `ShellComposer`），也不吃
/// 指针 —— 被盖住的内容照样点得到。
class _ComposerFade extends StatelessWidget {
  const _ComposerFade({required this.zone});

  /// 这一层（渐隐带）的总高 = 输入条那一块（含底下那 10 的留白）。
  final double zone;

  @override
  Widget build(BuildContext context) {
    final surface = context.dwo.surface;
    // 曲线在**输入条底边**折一下：顶边 → 底边只淡到
    // [DwoMetrics.shellChatFadeMidAlpha]，底边 → 对话区底边（底下那条缝）
    // 再淡到 [DwoMetrics.shellChatFadeEndAlpha]。
    final mid = zone <= 0
        ? 1.0
        : ((zone - DwoMetrics.shellComposerWrapBottom) / zone).clamp(0.05, 1.0);
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            surface.withValues(alpha: 0),
            surface.withValues(alpha: DwoMetrics.shellChatFadeMidAlpha),
            surface.withValues(alpha: DwoMetrics.shellChatFadeEndAlpha),
          ],
          stops: [0, mid, 1],
        ),
      ),
    );
  }
}

/// 气泡上方那颗小胶囊：会话标题 + 提问/回答，或问卷回答。
class _UserTag extends StatefulWidget {
  const _UserTag({required this.label, required this.source, this.onTap});

  final String label;
  final ShellChatUserSource? source;
  final VoidCallback? onTap;

  @override
  State<_UserTag> createState() => _UserTagState();
}

class _UserTagState extends State<_UserTag> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final (icon, trailing) = switch (widget.source) {
      ShellChatUserSource.questionnaire => (FLucideIcons.circleHelp, null),
      ShellChatUserSource.sessionPrompt => (
        FLucideIcons.messageSquare,
        l10n.sessionPromptTag(),
      ),
      ShellChatUserSource.sessionResult => (
        FLucideIcons.messageSquare,
        l10n.sessionAnswerTag(),
      ),
      ShellChatUserSource.sessionSystemStatus => (FLucideIcons.info, null),
      null => (FLucideIcons.messageSquare, null),
    };
    final clickable = widget.onTap != null;
    return ConstrainedBox(
      constraints: const BoxConstraints(
        maxWidth: DwoMetrics.shellChatUserTagMaxWidth,
      ),
      child: MouseRegion(
        cursor: clickable ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: clickable ? (_) => setState(() => _hovered = true) : null,
        onExit: clickable ? (_) => setState(() => _hovered = false) : null,
        child: GestureDetector(
          onTap: widget.onTap,
          behavior: HitTestBehavior.opaque,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: _hovered ? dwo.hover : dwo.surface,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: dwo.accent.withValues(alpha: _hovered ? 0.8 : 0.55),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: DwoMetrics.shellChatFootIcon,
                  color: dwo.accent,
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Tooltip(
                    message: widget.label,
                    child: Text(
                      widget.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.shellChatFoot.copyWith(
                        color: dwo.textPrimary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
                if (trailing case final trailing?) ...[
                  const SizedBox(width: 6),
                  Text(
                    trailing,
                    style: DwoText.shellChatFoot.copyWith(
                      color: dwo.accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 用户消息：右对齐气泡（稿子 `S1`）—— `userBubbleFill` 底（亮色 `#ecf2fe`）、
/// 圆角 12、不描边，15/1.5，长句在 520 处换行。
///
/// 气泡右下角下面给「复制消息」（只复制正文，附件不进剪贴板）留了一行 ——
/// 跟助手那条的「复制回答」是同一颗按钮，只是跟着气泡靠右。那一行的高度
/// **常驻**、按钮只在鼠标停到这条消息上时淡出来：换成 hover 才长出来的话
/// 整条消息会变高，而对话区的行高是量过的（`_MeasureChatSize`），一抖就带着
/// 滚动跳。只有挂件、没有正文的消息不给（没东西可复制）。
class _UserBubble extends StatefulWidget {
  const _UserBubble({
    super.key,
    required this.text,
    required this.recordedAtMs,
    this.truncated = false,
    this.onExpand,
    this.searchTargetId,
    this.attachments = const [],
    this.label,
    this.labelSource,
    this.relaySessionId,
    this.onFork,
    this.onEdit,
    this.onOpenSession,
  });

  final String text;
  final int? recordedAtMs;
  final bool truncated;
  final Future<void> Function()? onExpand;
  final String? searchTargetId;

  /// 气泡顶上那行小标题（如「问卷回答」）；普通消息为空。
  final String? label;

  /// 标签来源；决定胶囊的图标和「提问 / 回答」后缀。
  final ShellChatUserSource? labelSource;

  /// 来源会话 id；点击胶囊时跳过去。
  final String? relaySessionId;

  /// 发这条消息时挂上来的附件 —— 画在正文上面，跟输入条上那排是同一个东西。
  final List<ShellAttachment> attachments;

  /// 编辑这条用户消息；为空时不显示编辑按钮。
  final VoidCallback? onEdit;

  /// 从这条消息所在的轮 fork；为空时不显示分支按钮。
  final VoidCallback? onFork;

  /// 打开来源会话；为空时胶囊不可点。
  final OpenSessionCallback? onOpenSession;

  @override
  State<_UserBubble> createState() => _UserBubbleState();
}

class _UserBubbleState extends State<_UserBubble> {
  bool _hovered = false;
  String get _displayText => widget.text.contains(uiMessagePrefix)
      ? openUiReceipt(widget.text, (s) => context.tr(s))
      : widget.text;
  bool _expanded = false;
  final _promptScroll = ScrollController();

  String? _measuredText;
  double? _measuredWidth;
  TextScaler? _measuredScaler;
  ({int lines, double height})? _measuredPrompt;

  @override
  void didUpdateWidget(covariant _UserBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.truncated && !widget.truncated) {
      // 点「展开全文」补全被裁掉的历史详情后，直接保持展开；超长时再封顶滚动。
      _expanded = true;
    } else if (!oldWidget.truncated && widget.truncated) {
      _expanded = false;
    }
  }

  @override
  void dispose() {
    _promptScroll.dispose();
    super.dispose();
  }

  void _toggleExpanded() {
    if (_promptScroll.hasClients) _promptScroll.jumpTo(0);
    setState(() => _expanded = !_expanded);
  }

  ({int lines, double height}) _measurePrompt(
    BuildContext context,
    TextStyle style,
    double maxWidth,
  ) {
    final width = maxWidth.isFinite
        ? maxWidth
        : DwoMetrics.shellChatBubbleMaxWidth;
    final scaler = MediaQuery.textScalerOf(context);
    final cached = _measuredPrompt;
    if (cached != null &&
        _measuredText == _displayText &&
        _measuredWidth == width &&
        _measuredScaler == scaler) {
      return cached;
    }
    final painter = TextPainter(
      text: TextSpan(text: _displayText, style: style),
      textDirection: Directionality.of(context),
      textScaler: scaler,
      maxLines: null,
    )..layout(maxWidth: math.max(1, width));
    final measured = (
      lines: painter.computeLineMetrics().length,
      height: painter.height,
    );
    painter.dispose();
    _measuredText = _displayText;
    _measuredWidth = width;
    _measuredScaler = scaler;
    _measuredPrompt = measured;
    return measured;
  }

  Widget _buildUserText(
    BuildContext context, {
    required TextStyle style,
    int? maxLines,
    TextOverflow? overflow,
  }) {
    final dwo = context.dwo;
    final targetId = widget.searchTargetId;
    final scope = targetId == null ? null : ChatSearchScope.maybeOf(context);
    if (targetId == null ||
        scope == null ||
        !scope.snapshot.isActive ||
        !scope.snapshot.hasMatchesInTarget(targetId)) {
      if (widget.text.contains(uiMessagePrefix) ||
          !sessionReferenceTagPattern.hasMatch(widget.text)) {
        return Text(
          _displayText,
          style: style,
          maxLines: maxLines,
          overflow: overflow,
        );
      }
      final spans = <InlineSpan>[];
      var cursor = 0;
      for (final match in sessionReferenceTagPattern.allMatches(widget.text)) {
        if (match.start > cursor) {
          spans.add(TextSpan(text: widget.text.substring(cursor, match.start)));
        }
        final id = unescapeXmlAttr(match.group(1)!);
        final title = unescapeXmlAttr(match.group(2) ?? '');
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: SelectionContainer.disabled(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 1.5),
                child: ComposerSessionChip(
                  session: ComposerSessionRef(id: id, title: title),
                  onTap: widget.onOpenSession == null
                      ? null
                      : () => widget.onOpenSession!(id),
                ),
              ),
            ),
          ),
        );
        cursor = match.end;
      }
      if (cursor < widget.text.length) {
        spans.add(TextSpan(text: widget.text.substring(cursor)));
      }
      return Text.rich(
        TextSpan(style: style, children: spans),
        maxLines: maxLines,
        overflow: overflow,
      );
    }
    final result = highlightPlainText(
      text: widget.text,
      style: style,
      matcher: scope.snapshot.matcher!,
      matchColor: dwo.chatSearchMatch,
      activeMatchColor: dwo.chatSearchActiveMatch,
      startMatchIndex: 0,
      activeLocalIndex: scope.snapshot.activeLocalIndexFor(targetId),
    );
    final hasActive = result.activeCharOffset != null;
    if (hasActive) {
      scope.activeCaret.set(result.activeCharOffset!, result.plainLength);
    }
    return Text.rich(
      result.span,
      key: hasActive ? scope.activeAnchorKey : null,
      maxLines: maxLines,
      overflow: overflow,
    );
  }

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    explicitChildNodes: true,
    label: widget.label == null ? context.tr('用户消息') : null,
    child: _buildBubble(context),
  );

  Widget _buildBubble(BuildContext context) {
    final dwo = context.dwo;
    // 只有挂件的消息没有正文可复制（正文里那几个占位字符发出去前已经摘掉了）。
    final copyable = widget.text.trim().isNotEmpty;
    final hasActions =
        copyable ||
        widget.onEdit != null ||
        widget.onFork != null ||
        (widget.recordedAtMs ?? 0) > 0;
    final showHydrateBar = widget.truncated && widget.onExpand != null;
    final style = DwoText.shellChatBubble.copyWith(color: dwo.textPrimary);
    final bubbleFill = Color.alphaBlend(dwo.userBubbleFill, dwo.surface);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: Container(
              padding: DwoMetrics.shellChatBubblePadding,
              decoration: BoxDecoration(
                color: dwo.userBubbleFill,
                borderRadius: BorderRadius.circular(
                  DwoMetrics.shellChatBubbleRadius,
                ),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: DwoMetrics.shellChatBubbleMaxWidth,
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final measured = copyable && !showHydrateBar
                        ? _measurePrompt(context, style, constraints.maxWidth)
                        : null;
                    final collapsible =
                        measured != null &&
                        measured.lines >
                            DwoMetrics.shellChatBubbleCollapseLines;
                    final scrollable =
                        collapsible &&
                        measured.height >
                            DwoMetrics.shellChatBubbleScrollMaxHeight;
                    final collapsed = collapsible && !_expanded;
                    final scrollMode = collapsible && _expanded && scrollable;

                    Widget buildPromptBody() {
                      if (scrollMode) {
                        return ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxHeight:
                                DwoMetrics.shellChatBubbleScrollMaxHeight,
                          ),
                          child: RawScrollbar(
                            controller: _promptScroll,
                            thumbVisibility: !isMobileClient,
                            interactive: true,
                            thickness: DwoMetrics.shellChatScrollbar,
                            radius: const Radius.circular(3),
                            thumbColor: dwo.textDisabled,
                            child: DwoScrollFade(
                              fadeColor: bubbleFill,
                              edgeFade: DwoMetrics.shellChatBubbleScrollFade,
                              child: dwoScrollView(
                                controller: _promptScroll,
                                primary: false,
                                padding: const EdgeInsets.only(right: 14),
                                child: SelectionArea(
                                  contextMenuBuilder: dwoSelectableContextMenu,
                                  child: _buildUserText(context, style: style),
                                ),
                              ),
                            ),
                          ),
                        );
                      }
                      final text = _buildUserText(
                        context,
                        style: style,
                        maxLines: collapsed
                            ? DwoMetrics.shellChatBubbleCollapseLines
                            : null,
                        overflow: collapsed ? TextOverflow.ellipsis : null,
                      );
                      return SelectionArea(
                        contextMenuBuilder: dwoSelectableContextMenu,
                        child: collapsed
                            ? Stack(
                                children: [
                                  text,
                                  Positioned(
                                    left: 0,
                                    right: 0,
                                    bottom: 0,
                                    height:
                                        DwoMetrics.shellChatBubbleFadeHeight,
                                    child: IgnorePointer(
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            begin: Alignment.topCenter,
                                            end: Alignment.bottomCenter,
                                            colors: [
                                              bubbleFill.withValues(alpha: 0),
                                              bubbleFill.withValues(alpha: .82),
                                              bubbleFill,
                                            ],
                                            stops: const [0, .55, 1],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              )
                            : text,
                      );
                    }

                    Widget promptBlock = buildPromptBody();
                    if (collapsible) {
                      promptBlock = Stack(
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(
                              bottom:
                                  DwoMetrics.shellChatBubbleFooterGap +
                                  DwoMetrics.shellChatBubbleFooterHeight,
                            ),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minWidth:
                                    DwoMetrics.shellChatBubbleFooterMinWidth,
                              ),
                              child: promptBlock,
                            ),
                          ),
                          Positioned(
                            left: -6,
                            bottom: 0,
                            height: DwoMetrics.shellChatBubbleFooterHeight,
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: _PromptToggle(
                                expanded: _expanded,
                                onTap: _toggleExpanded,
                              ),
                            ),
                          ),
                          Positioned(
                            right: 0,
                            bottom: 0,
                            height: DwoMetrics.shellChatBubbleFooterHeight,
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: Text(
                                context
                                    .tr('共 # 行')
                                    .replaceFirst('#', '${measured.lines}'),
                                style: DwoText.shellChatFoot.copyWith(
                                  color: dwo.textSecondary,
                                  height: 1,
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    }
                    // `spacing` 只在**两项都有**时才顶出空档：只发了附件、或者只有正文的
                    // 时候都不会多出一截空白。
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: DwoMetrics.shellAttachGap,
                      children: [
                        if (widget.attachments.isNotEmpty)
                          ComposerAttachmentStrip(
                            attachments: widget.attachments,
                          ),
                        if (widget.label case final label?)
                          _UserTag(
                            label: label,
                            source: widget.labelSource,
                            onTap:
                                widget.relaySessionId == null ||
                                    widget.onOpenSession == null
                                ? null
                                : () => widget.onOpenSession!(
                                    widget.relaySessionId!,
                                  ),
                          ),
                        if (widget.text.isNotEmpty) promptBlock,
                        if (showHydrateBar)
                          _TruncatedTextExpandBar(onExpand: widget.onExpand),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
          // 高度常驻的一行：按钮透明时也不塌，hover 一抖都不抖。
          SizedBox(
            height: DwoMetrics.shellChatBubbleActionHeight,
            child: Align(
              alignment: Alignment.centerRight,
              child: hasActions
                  ? _ActionFade(
                      visible: _hovered,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (widget.recordedAtMs case final ms? when ms > 0)
                            Flexible(child: _MessageTime(ms, prompt: true)),
                          if (widget.onEdit case final edit?)
                            ChatTooltip(
                              message: context.tr('编辑消息'),
                              child: DwoIconButton(
                                icon: FLucideIcons.pencil,
                                semanticLabel: context.tr('编辑消息'),
                                variant: DwoIconButtonVariant.plain,
                                size: 28,
                                iconSize: 14,
                                onPressed: edit,
                              ),
                            ),
                          if (copyable)
                            ChatCopyButton(
                              text: collapseSessionReferenceTagsToDirective(
                                widget.text,
                              ),
                              label: context.tr('复制消息'),
                            ),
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
                        ],
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ),
        ],
      ),
    );
  }
}

/// 用户气泡左下角的「展开全文 / 收起」。
class _PromptToggle extends StatefulWidget {
  const _PromptToggle({required this.expanded, required this.onTap});

  final bool expanded;
  final VoidCallback onTap;

  @override
  State<_PromptToggle> createState() => _PromptToggleState();
}

class _PromptToggleState extends State<_PromptToggle> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: DwoAction(
        expanded: widget.expanded,
        onPressed: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          decoration: BoxDecoration(
            color: _hovered ? dwo.accent.withValues(alpha: .10) : null,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                widget.expanded
                    ? FLucideIcons.chevronUp
                    : FLucideIcons.chevronDown,
                size: 13,
                color: dwo.accent,
              ),
              const SizedBox(width: 4),
              Text(
                widget.expanded ? context.tr('收起') : context.tr('展开全文'),
                style: DwoText.shellChatFoot.copyWith(
                  color: dwo.accent,
                  fontWeight: FontWeight.w600,
                  height: 1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 悬停、键盘聚焦或开启辅助导航时显示消息操作。
///
/// 只改不透明度、不参与显隐布局：外面的行高常驻，hover 时消息不会变高，
/// 对话区量过的行高也不会跟着抖。透明时连指针一起吃掉，避免点到看不见的按钮。
class _ActionFade extends ConsumerWidget {
  const _ActionFade({required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final showActions =
        visible ||
        ref.watch(mobileClientProvider) ||
        MediaQuery.accessibleNavigationOf(context);
    return Focus(
      canRequestFocus: false,
      includeSemantics: false,
      child: Builder(
        builder: (context) {
          final shown = showActions || Focus.of(context).hasFocus;
          return AnimatedOpacity(
            duration: DwoMetrics.shellChatActionFade,
            opacity: shown ? 1 : 0,
            child: IgnorePointer(ignoring: !shown, child: child),
          );
        },
      ),
    );
  }
}
