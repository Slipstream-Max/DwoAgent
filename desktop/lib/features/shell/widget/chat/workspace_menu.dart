part of '../chat_body.dart';

typedef _MenuChoice = ({String label, bool selected, VoidCallback select});

/// Keep pickers attached to the title within the pane, including when docked.
class _WorkspaceMenu extends StatefulWidget {
  const _WorkspaceMenu({
    super.key,
    required this.label,
    required this.choices,
    required this.child,
    this.alignLeft = false,
    this.width = DwoMetrics.menuWidth,
    this.searchHint,
    this.emptyLabel,
    this.enabled = true,
    this.onClose,
  });

  final String label;
  final List<_MenuChoice> Function() choices;
  final Widget child;
  final double width;
  final String? searchHint, emptyLabel;
  final bool alignLeft, enabled;
  final VoidCallback? onClose;

  @override
  State<_WorkspaceMenu> createState() => _WorkspaceMenuState();
}

class _WorkspaceMenuState extends State<_WorkspaceMenu> {
  final anchor = GlobalKey<DwoAnchoredPopupState>();
  bool hovered = false, open = false;
  void show() => anchor.currentState?.open();

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return DwoAnchoredPopup(
      key: anchor,
      width: widget.width,
      alignLeft: widget.alignLeft,
      estimatedHeight: widget.alignLeft ? 320 : 182,
      onOpenChanged: (value) {
        setState(() => open = value);
        if (!value) widget.onClose?.call();
      },
      popupBuilder: (context, close) => _WorkspaceOptions(
        width: widget.width,
        options: widget.choices(),
        close: close,
        hint: widget.searchHint,
        empty: widget.emptyLabel,
      ),
      child: Tooltip(
        message: widget.label,
        child: MouseRegion(
          onEnter: (_) => setState(() => hovered = true),
          onExit: (_) => setState(() => hovered = false),
          child: DwoAction(
            label: widget.label,
            expanded: open,
            onPressed: () => anchor.currentState?.toggle(),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: hovered || open ? context.dwo.hover : null,
                borderRadius: BorderRadius.circular(DwoMetrics.shellPillRadius),
              ),
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}

class _WorkspaceOptions extends StatefulWidget {
  const _WorkspaceOptions({
    required this.options,
    required this.width,
    required this.close,
    required this.hint,
    required this.empty,
  });

  final List<_MenuChoice> options;
  final double width;
  final VoidCallback close;
  final String? hint, empty;

  @override
  State<_WorkspaceOptions> createState() => _WorkspaceOptionsState();
}

class _WorkspaceOptionsState extends State<_WorkspaceOptions> {
  String query = '';

  @override
  Widget build(BuildContext context) {
    final needle = query.trim().toLowerCase();
    final matches = needle.isEmpty
        ? widget.options
        : widget.options
              .where((entry) => entry.label.toLowerCase().contains(needle))
              .toList();
    void choose(_MenuChoice entry) {
      entry.select();
      widget.close();
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): widget.close,
      },
      child: Focus(
        autofocus: widget.hint == null,
        child: DwoPopupPanel(
          width: widget.width,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.hint case final hint?)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 8, 8, 3),
                    child: DwoSearchField(
                      autofocus: true,
                      width: null,
                      value: query,
                      hint: hint,
                      onChanged: (value) => setState(() => query = value),
                      onSubmitted: (_) {
                        if (matches.isNotEmpty) choose(matches.first);
                      },
                    ),
                  ),
                Flexible(
                  child: matches.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.all(14),
                          child: _empty(
                            context,
                            widget.options.isEmpty
                                ? widget.empty ?? '暂无活动'
                                : '无匹配结果',
                          ),
                        )
                      : ListView.separated(
                          key: ValueKey(needle),
                          shrinkWrap: true,
                          primary: false,
                          padding: const EdgeInsets.all(
                            DwoMetrics.shellPopupGroupPadding,
                          ),
                          itemCount: matches.length,
                          separatorBuilder: (_, _) => const SizedBox(
                            height: DwoMetrics.shellPopupGroupGap,
                          ),
                          itemBuilder: (_, index) {
                            final entry = matches[index];
                            return DwoPopupItem(
                              title: entry.label,
                              selected: entry.selected,
                              trailing: entry.selected
                                  ? FLucideIcons.check
                                  : null,
                              onPressed: () => choose(entry),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _WorkspaceTitle extends StatelessWidget {
  const _WorkspaceTitle({
    required this.icon,
    required this.title,
    this.chevron = true,
  });
  final Widget icon;
  final String title;
  final bool chevron;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: DwoMetrics.shellPopupItemGap,
      children: [
        icon,
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DwoText.rowTitle.copyWith(color: context.dwo.textPrimary),
          ),
        ),
        if (chevron)
          Icon(
            FLucideIcons.chevronDown,
            color: context.dwo.textSecondary,
            size: 14,
          ),
      ],
    ),
  );
}

class _WorkspaceBar extends StatelessWidget {
  const _WorkspaceBar({required this.title, this.actions = const []});
  final Widget title;
  final List<Widget> actions;
  @override
  Widget build(BuildContext context) => Container(
    height: 48,
    padding: const EdgeInsets.symmetric(horizontal: 10),
    decoration: BoxDecoration(
      border: Border(
        bottom: BorderSide(
          color: context.dwo.border,
          width: DwoMetrics.hairlineOf(context),
        ),
      ),
    ),
    child: Row(
      children: [
        Expanded(
          child: Align(alignment: Alignment.centerLeft, child: title),
        ),
        ...actions,
      ],
    ),
  );
}
