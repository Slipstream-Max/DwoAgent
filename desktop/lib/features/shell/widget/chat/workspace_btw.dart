part of '../chat_body.dart';

class _Btw extends ConsumerStatefulWidget {
  const _Btw({required this.tab, required this.turns});
  final ShellTab tab;
  final List<ShellChatTurn> turns;
  @override
  ConsumerState<_Btw> createState() => _BtwState();
}

class _BtwState extends ConsumerState<_Btw> {
  final input = TextEditingController();
  final focus = FocusNode();
  final history = <(String, String, {bool stopped})>[];
  final partial = StringBuffer();
  String? waiting;
  VoidCallback? cancel;
  String? snapshot;
  ({String model, String reasoning})? selectedModel;

  @override
  void initState() {
    super.initState();
    final question = widget.tab.target?.initialQuestion ?? '';
    input.value = TextEditingValue(
      text: question,
      selection: TextSelection.collapsed(offset: question.length),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      focus.requestFocus();
      if (question.isNotEmpty) unawaited(send());
    });
  }

  @override
  void dispose() {
    cancel?.call();
    input.dispose();
    focus.dispose();
    super.dispose();
  }

  String capture() {
    final turns = widget.turns.where((t) => t.loaded).toList();
    final text = turns
        .skip(math.max(0, turns.length - 8))
        .map(
          (t) => [
            if (t.question != null) 'User: ${t.question}',
            for (final b in t.blocks)
              if (b is ShellChatParagraph)
                'Assistant: ${b.text}'
              else if (b is ShellChatUserMessage)
                'User: ${b.text}',
          ].join('\n'),
        )
        .join('\n');
    return text.length > 32000 ? text.substring(text.length - 32000) : text;
  }

  Future<void> send() async {
    final question = input.text.trim();
    final connection = ref.read(daemonConnectionProvider);
    if (connection == null || question.isEmpty || waiting != null) return;
    final id = '${widget.tab.id}-${DateTime.now().microsecondsSinceEpoch}';
    final params = {'requestId': id, 'sessionId': widget.tab.ownerId};
    final streaming = connection.capabilities.events.contains(
      'session.btw.delta',
    );
    var cancelled = false;
    StreamSubscription<Map<String, Object?>>? deltas;
    cancel = () async {
      cancelled = true;
      unawaited(deltas?.cancel());
      try {
        await connection.rpc.call('session.btw.cancel', params: params);
      } catch (_) {}
    };
    partial.clear();
    input.clear();
    setState(() => waiting = question);
    focus.requestFocus();
    try {
      if (streaming) {
        deltas = connection.transport.btwDeltas.listen((event) {
          if (!mounted ||
              cancelled ||
              event['requestId'] != id ||
              event['sessionId'] != params['sessionId']) {
            return;
          }
          final text = event['text'];
          if (text is String && text.isNotEmpty) {
            setState(() => partial.write(text));
          }
        });
      }
      final result = await connection.rpc.call(
        'session.btw',
        params: {
          ...params,
          if (streaming) 'stream': true,
          'question': question,
          if (selectedModel case final config?) ...{
            'model': config.model,
            if (config.reasoning.isNotEmpty) 'reasoning': config.reasoning,
          },
          'context': snapshot ??= capture(),
          'history': [
            for (final item in history.skip(math.max(0, history.length - 16)))
              if (!item.stopped) [item.$1, item.$2],
          ],
        },
      );
      if (!mounted || cancelled) return;
      // The final reply is authoritative, including providers with no deltas.
      history.add((question, result['answer'] as String, stopped: false));
    } catch (e) {
      if (!mounted || cancelled) return;
      if (partial.isNotEmpty) {
        history.add((question, partial.toString(), stopped: true));
      } else if (input.text.isEmpty) {
        input.text = question;
      }
      ref.read(toastProvider.notifier).show(e.toString(), isError: true);
    } finally {
      unawaited(deltas?.cancel());
      if (mounted && !cancelled) {
        setState(() {
          partial.clear();
          waiting = null;
          cancel = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = context.dwo;
    final connected = ref.watch(daemonConnectionProvider) != null;
    return Column(
      children: [
        Expanded(
          child: ChatSurface(
            readOnly: true,
            showComposer: false,
            showOverlays: false,
            mini: true,
            conversation: [
              for (final (i, item) in history.indexed)
                ShellChatTurn(
                  id: 'btw-$i',
                  question: item.$1,
                  blocks: [
                    ShellChatParagraph(item.$2, forkable: false),
                    if (item.stopped)
                      ShellChatNotice(
                        id: 'btw-stop-$i',
                        category: 'turn_cancelled',
                        level: 'info',
                      ),
                  ],
                  completed: true,
                ),
              if (waiting != null)
                ShellChatTurn(
                  id: 'btw-${history.length}',
                  question: waiting,
                  blocks: [
                    if (partial.isNotEmpty)
                      ShellChatParagraph(partial.toString(), forkable: false),
                  ],
                  completed: false,
                ),
            ],
          ),
        ),
        ShellComposerWrap(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: focus.requestFocus,
            child: Container(
              key: const ValueKey('btw-composer'),
              constraints: const BoxConstraints(
                minHeight: DwoMetrics.shellComposerHeight,
                maxWidth: DwoMetrics.shellComposerWidth,
              ),
              padding: DwoMetrics.shellComposerPadding,
              decoration: BoxDecoration(
                color: d.composerFill,
                borderRadius: BorderRadius.circular(
                  DwoMetrics.shellComposerRadius,
                ),
                boxShadow: [d.floatingShadow],
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                spacing: DwoMetrics.shellComposerTextGap,
                children: [
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(
                        left: DwoMetrics.shellComposerTextGap,
                      ),
                      child: CallbackShortcuts(
                        bindings: {
                          for (final key in [
                            LogicalKeyboardKey.enter,
                            LogicalKeyboardKey.numpadEnter,
                          ])
                            SingleActivator(key): () {
                              if (!input.value.isComposingRangeValid) {
                                unawaited(send());
                              }
                            },
                        },
                        child: TextField(
                          controller: input,
                          focusNode: focus,
                          minLines: 1,
                          maxLines: DwoMetrics.shellComposerMaxLines,
                          keyboardType: TextInputType.multiline,
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => unawaited(send()),
                          contextMenuBuilder: dwoEditableContextMenu,
                          cursorColor: d.accent,
                          decoration: InputDecoration.collapsed(
                            hintText: 'Dwo Anything',
                            hintStyle: DwoText.shellComposerHint.copyWith(
                              color: d.textSecondary,
                            ),
                          ),
                          style: DwoText.shellComposerHint.copyWith(
                            color: d.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                  ValueListenableBuilder(
                    valueListenable: input,
                    builder: (_, value, _) => ComposerActionButton.temporary(
                      onSubmit:
                          connected &&
                              value.text.trim().isNotEmpty &&
                              waiting == null
                          ? () => unawaited(send())
                          : null,
                      onStop: waiting == null
                          ? null
                          : () {
                              cancel?.call();
                              setState(() {
                                if (partial.isNotEmpty) {
                                  history.add((
                                    waiting!,
                                    partial.toString(),
                                    stopped: true,
                                  ));
                                  partial.clear();
                                }
                                cancel = null;
                                waiting = null;
                              });
                            },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        _BtwStatusBar(
          tab: widget.tab,
          selection: selectedModel,
          onChanged: (model, reasoning) {
            setState(
              () => selectedModel = (model: model, reasoning: reasoning),
            );
          },
        ),
      ],
    );
  }
}

class _BtwStatusBar extends ConsumerWidget {
  const _BtwStatusBar({
    required this.tab,
    required this.selection,
    required this.onChanged,
  });

  final ShellTab tab;
  final ({String model, String reasoning})? selection;
  final void Function(String model, String reasoning) onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final d = context.dwo;
    final directory =
        ref.watch(sessionModelDirectoryProvider).asData?.value ??
        SessionModelDirectory.empty;
    ref.watch(
      shellControllerProvider.select(
        (s) => (s.activeTabId, s.model, s.reasoning, s.tabs),
      ),
    );
    final parent = ref.read(shellControllerProvider.notifier).configForTab(tab);
    final model =
        selection?.model ??
        (parent.model.isEmpty ? directory.defaultModel : parent.model);
    final reasoning =
        selection?.reasoning ??
        (parent.model.isEmpty
            ? directory.defaultReasoning
            : parent.reasoning.name);
    return SizedBox(
      key: const ValueKey('btw-status-bar'),
      height: DwoMetrics.shellStatusBarHeight,
      child: Padding(
        padding: DwoMetrics.shellSearchAreaPadding,
        child: LayoutBuilder(
          builder: (context, box) => Row(
            children: [
              Tooltip(
                message: context.tr('只读'),
                child: Padding(
                  padding: DwoMetrics.shellPillPadding,
                  child: Row(
                    spacing: DwoMetrics.shellPillInnerGap,
                    children: [
                      Icon(
                        FLucideIcons.shieldCheck,
                        size: DwoMetrics.shellStatusIcon,
                        color: d.textSecondary,
                      ),
                      if (box.maxWidth >= 300)
                        Text(
                          context.tr('只读'),
                          style: DwoText.shellRow.copyWith(
                            color: d.textSecondary,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Padding(
                    padding: DwoMetrics.shellPillPadding,
                    child: DwoModelPicker(
                      key: const ValueKey('btw-model-picker'),
                      compactLabel: true,
                      model: model,
                      reasoning: reasoning,
                      models: directory.models,
                      providerLabels: directory.providerLabels,
                      emptyLabel: context.tr('选择模型'),
                      onChanged: onChanged,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
