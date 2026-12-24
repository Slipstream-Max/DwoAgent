part of '../chat_body.dart';

class _TerminalView extends ConsumerStatefulWidget {
  const _TerminalView({
    required this.tab,
    required this.rows,
    required this.run,
    required this.choose,
  });
  final ShellTab tab;
  final List<_Resource> rows;
  final ShellChatRun? run;
  final ValueChanged<_Resource> choose;
  @override
  ConsumerState<_TerminalView> createState() => _TerminalViewState();
}

class _TerminalViewState extends ConsumerState<_TerminalView> {
  final focus = FocusNode();
  String search = '';
  bool find = false, stopping = false;
  int active = 0;
  @override
  void dispose() {
    focus.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_TerminalView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tab.target?.object != widget.tab.target?.object) {
      active = 0;
      find = false;
      stopping = false;
      search = '';
    }
  }

  Future<void> stop() async {
    final connection = ref.read(daemonConnectionProvider);
    final terminal = widget.run?.terminalId;
    if (connection == null ||
        terminal == null ||
        stopping ||
        widget.run?.running != true) {
      return;
    }
    setState(() => stopping = true);
    try {
      await connection.rpc.call(
        'session.killTerminal',
        params: {'sessionId': widget.tab.ownerId, 'terminalId': terminal},
      );
    } catch (error) {
      if (mounted) {
        ref.read(toastProvider.notifier).show(error.toString(), isError: true);
      }
    } finally {
      if (mounted) setState(() => stopping = false);
    }
  }

  void openSearch() {
    setState(() => find = true);
    focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final d = context.dwo;
    ref.listen(chatFindRequestsProvider(widget.tab.id), (_, _) => openSearch());
    final run = widget.run;
    final output = run?.output ?? const <ShellChatOutputLine>[];
    final query = find ? search.toLowerCase() : '';
    final matches = [
      if (query.isNotEmpty)
        for (final (i, line) in output.indexed)
          if (line.text.toLowerCase().contains(query)) i,
    ];
    if (active >= matches.length) active = 0;
    void go(int delta) {
      if (matches.isEmpty) return;
      setState(() => active = (active + delta) % matches.length);
    }

    return _ResourceFrame(
      target: widget.tab.target!,
      title: run?.displayTitle ?? widget.tab.title,
      rows: widget.rows,
      choose: widget.choose,
      actions: [
        _action(context, FLucideIcons.search, '搜索', openSearch),
        if (run?.running == true)
          _action(context, FLucideIcons.square, '停止', stopping ? null : stop),
      ],
      header: !find
          ? null
          : Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 6, 0),
              child: Row(
                children: [
                  Expanded(
                    child: DwoSearchField(
                      width: null,
                      focusNode: focus,
                      value: search,
                      hint: context.tr('搜索输出'),
                      onChanged: (value) => setState(() {
                        search = value;
                        active = 0;
                      }),
                      onSubmitted: (_) {
                        go(1);
                        focus.requestFocus();
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${matches.isEmpty ? 0 : active + 1}/${matches.length}',
                    key: const ValueKey('terminal-match-count'),
                    style: TextStyle(color: d.textSecondary, fontSize: 12),
                  ),
                  _action(context, FLucideIcons.chevronUp, '上一个', () => go(-1)),
                  _action(
                    context,
                    FLucideIcons.chevronDown,
                    '下一个',
                    () => go(1),
                  ),
                  _action(
                    context,
                    FLucideIcons.x,
                    '关闭',
                    () => setState(() => find = false),
                  ),
                ],
              ),
            ),
      child: run == null
          ? _empty(
              context,
              widget.tab.target?.object == null ? '暂无运行终端' : '该终端当前不可用',
            )
          : Padding(
              padding: const EdgeInsets.all(10),
              child: _TerminalCard(
                key: ValueKey(run.terminalId),
                storageKey: ValueKey((widget.tab.id, run.terminalId)),
                run: run,
                completed: !run.running,
                workspace: (
                  query: query,
                  active: matches.isEmpty ? null : matches[active],
                ),
              ),
            ),
    );
  }
}
