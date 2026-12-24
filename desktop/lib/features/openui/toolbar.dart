import 'package:flutter/material.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../design/components/dwo_icon_button.dart';
import '../../design/components/dwo_popup.dart';
import '../../design/tokens/dwo_metrics.dart';
import '../../l10n/dwo_l10n.dart';
import 'document.dart';

/// The same controls sit in the inline footer and both window title bars.
class OpenUiActions extends StatelessWidget {
  const OpenUiActions({
    super.key,
    required this.document,
    this.openWindow,
    this.onPause,
    this.onReset,
    this.save,
    this.trailing,
    this.menu = const [],
    this.compact = false,
  });

  final OpenUiDocument document;
  final OpenUiActionButton? save, trailing;
  final List<OpenUiActionButton> menu;
  final bool compact;
  final VoidCallback? openWindow, onReset;
  final ValueChanged<bool>? onPause;

  @override
  Widget build(BuildContext context) {
    final doc = document;
    return ListenableBuilder(
      listenable: Listenable.merge([doc, doc.standard]),
      builder: (context, _) {
        if (!doc.ready) return const SizedBox.shrink();
        final canReset =
            doc.modified && !doc.sending && !(doc.standard?.busy ?? false);
        final items = <OpenUiActionButton>[
          if (doc.live)
            OpenUiActionButton(
              icon: doc.paused ? FLucideIcons.play : FLucideIcons.pause,
              label: doc.waitingToStart
                  ? '开始刷新'
                  : doc.paused
                  ? '继续刷新'
                  : '暂停刷新',
              onPressed: () => (onPause ?? doc.setPaused)(!doc.paused),
            ),
          if (doc.editable)
            OpenUiActionButton(
              icon: FLucideIcons.rotateCcw,
              label: '重置视图',
              onPressed: canReset ? (onReset ?? doc.reset) : null,
            ),
          ?save,
          if (openWindow != null)
            OpenUiActionButton(
              icon: FLucideIcons.externalLink,
              label: '在独立窗口打开',
              onPressed: openWindow,
            ),
          ?trailing,
        ];
        if (compact && items.length + menu.length > 1) {
          return _MoreActions([...items, ...menu]);
        }
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [...items, if (menu.isNotEmpty) _MoreActions(menu)],
        );
      },
    );
  }
}

class _MoreActions extends StatefulWidget {
  const _MoreActions(this.items);
  final List<OpenUiActionButton> items;
  @override
  State<_MoreActions> createState() => _MoreActionsState();
}

class _MoreActionsState extends State<_MoreActions> {
  final anchor = GlobalKey<DwoAnchoredPopupState>();
  @override
  Widget build(BuildContext context) => DwoAnchoredPopup(
    key: anchor,
    width: 188,
    popupBuilder: (context, close) => DwoPopupPanel(
      width: 188,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final item in widget.items)
            DwoPopupItem(
              title: context.tr(item.label),
              leading: item.icon,
              enabled: item.onPressed != null,
              onPressed: () {
                close();
                item.onPressed?.call();
              },
            ),
        ],
      ),
    ),
    child: OpenUiActionButton(
      icon: FLucideIcons.ellipsis,
      label: '视图操作',
      onPressed: () => anchor.currentState?.toggle(),
    ),
  );
}

class OpenUiActionButton extends StatelessWidget {
  const OpenUiActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      excludeFromSemantics: true,
      message: context.tr(label),
      child: DwoIconButton(
        semanticLabel: context.tr(label),
        icon: icon,
        size: 30,
        iconSize: 16,
        radius: DwoMetrics.shellPillRadius,
        variant: DwoIconButtonVariant.plain,
        onPressed: onPressed,
      ),
    );
  }
}
