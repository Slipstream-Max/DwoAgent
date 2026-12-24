part of 'view.dart';

Widget _standardMetric(BuildContext context, ui.ElementNode node) {
  final d = context.dwo;
  final value = node.props['value'];
  final trend = node.props['trend'];
  final caption = node.stringOf('subtext');
  final previous = node.stringOf('previousValue');
  return Wrap(
    spacing: 8,
    runSpacing: 4,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Text(
        value?.toString() ?? '—',
        style: DwoText.rowTitle.copyWith(
          color: d.textPrimary,
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
      if (previous.isNotEmpty)
        Text(
          previous,
          style: DwoText.bodySmall.copyWith(
            color: d.textSecondary,
            decoration: TextDecoration.lineThrough,
          ),
        ),
      if (caption.isNotEmpty)
        Text(
          caption,
          style: DwoText.bodySmall.copyWith(color: d.textSecondary),
        ),
      if (trend is Map && trend['value'] != null)
        Text(
          '${trend['direction'] == 'up' ? '↑' : '↓'} ${trend['value']}',
          style: DwoText.bodySmall.copyWith(
            color: trend['direction'] == 'up'
                ? d.chatDiffAddText
                : d.chatDiffDelText,
          ),
        ),
    ],
  );
}

class _ViewAccordion extends StatefulWidget {
  const _ViewAccordion({required this.items, required this.render});
  final List<ui.ElementNode> items;
  final Widget Function(ui.ElementNode) render;
  @override
  State<_ViewAccordion> createState() => _ViewAccordionState();
}

class _ViewAccordionState extends State<_ViewAccordion> {
  int? expanded = 0;
  bool interacted = false;

  @override
  void didUpdateWidget(_ViewAccordion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!interacted && widget.items.length > oldWidget.items.length) {
      expanded = widget.items.length - 1;
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = context.dwo;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, item) in widget.items.indexed) ...[
          if (i > 0) const DwoDivider(),
          DwoAction(
            radius: DwoMetrics.rowRadius,
            onPressed: () => setState(() {
              interacted = true;
              expanded = expanded == i ? null : i;
            }),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
              child: Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: Text(
                      item.stringOf('trigger'),
                      style: DwoText.rowTitle.copyWith(color: d.textPrimary),
                    ),
                  ),
                  Icon(
                    expanded == i
                        ? FLucideIcons.chevronDown
                        : FLucideIcons.chevronRight,
                    size: 14,
                    color: d.textSecondary,
                  ),
                ],
              ),
            ),
          ),
          if (expanded == i)
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 0, 6, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  for (final child in item.nodesOf('content'))
                    widget.render(child),
                ],
              ),
            ),
        ],
      ],
    );
  }
}

// The same message can be mounted in two panes. Present a modal only once
// for the shared document, and remove its route when the owning pane dies.
class _ViewModal extends StatefulWidget {
  const _ViewModal({
    required this.controller,
    required this.node,
    required this.render,
  });
  final StandardUiController controller;
  final ui.ElementNode node;
  final Widget Function(ui.ElementNode) render;
  @override
  State<_ViewModal> createState() => _ViewModalState();
}

class _ViewModalState extends State<_ViewModal> {
  ModalRoute<void>? route;
  bool presenting = false;

  void close() {
    final dialog = route;
    route = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (dialog != null && dialog.isActive) {
        dialog.navigator?.removeRoute(dialog);
      }
    });
  }

  @override
  void dispose() {
    close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final id = widget.node.componentId ?? widget.node.statementId;
    if (widget.node.props['open'] == false) {
      if (presenting) close();
    } else if (!controller.isStreaming &&
        !presenting &&
        TickerMode.valuesOf(context).enabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted ||
            presenting ||
            widget.node.props['open'] == false ||
            !controller.claimDialog(id)) {
          return;
        }
        presenting = true;
        try {
          await showDwoDialog<void>(
            context: context,
            builder: (ctx) {
              if (!mounted) return const SizedBox.shrink();
              route = ModalRoute.of<void>(ctx);
              return ListenableBuilder(
                listenable: controller,
                builder: (dialog, _) {
                  if (!mounted) return const SizedBox.shrink();
                  return DwoDialogShell(
                    title: widget.node.stringOf('title'),
                    onClose: () => Navigator.of(dialog).pop(),
                    children: [
                      for (final child in widget.node.nodesOf('children'))
                        widget.render(child),
                    ],
                  );
                },
              );
            },
          );
        } finally {
          route = null;
          presenting = false;
        }
      });
    }
    return const SizedBox.shrink();
  }
}
