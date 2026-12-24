import 'package:flutter/widgets.dart';

import '../../../design/components/dwo_badge.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/connection_profile.dart';

/// 连接设置页的列表行（设计稿 `Row xxx`：高 56、圆角 10、padding 14）。
class ConnectionRow extends StatefulWidget {
  const ConnectionRow({
    super.key,
    required this.profile,
    required this.status,
    required this.onOpen,
    this.menuBuilder,
    this.embedded = false,
  });

  final ConnectionProfile profile;
  final ConnectionStatus status;
  final VoidCallback onOpen;
  final Widget Function(BuildContext context, VoidCallback close)? menuBuilder;

  /// 嵌在设置页卡片里的行：不画自己的底色和描边，
  /// 内缩和行高跟卡片里的其它行一致。
  final bool embedded;

  @override
  State<ConnectionRow> createState() => _ConnectionRowState();
}

class _ConnectionRowState extends State<ConnectionRow> {
  bool _hovered = false;
  bool _menuOpen = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final profile = widget.profile;

    final dotColor = switch (widget.status) {
      ConnectionStatus.online => dwo.accent,
      ConnectionStatus.offline => dwo.dangerAction,
      _ => dwo.textSecondary,
    };

    return Opacity(
      opacity: profile.disabled ? 0.5 : 1,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onOpen,
          child: Container(
            height: widget.embedded
                ? DwoMetrics.settingsRowHeight
                : DwoMetrics.rowHeight,
            padding: widget.embedded
                ? const EdgeInsets.symmetric(
                    horizontal: DwoMetrics.settingsRowInset,
                  )
                : DwoMetrics.rowPadding,
            decoration: widget.embedded
                ? null
                : BoxDecoration(
                    color: dwo.rowFill,
                    borderRadius: BorderRadius.circular(DwoMetrics.rowRadius),
                    border: Border.all(
                      color: _hovered ? dwo.border : dwo.borderSoft,
                    ),
                  ),
            child: Row(
              spacing: DwoMetrics.rowGap,
              children: [
                DwoStatusDot(color: dotColor),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 3,
                    children: [
                      Text(
                        context.tr(profile.name),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DwoText.rowTitle.copyWith(
                          color: dwo.textPrimary,
                        ),
                      ),
                      Text(
                        profile.displayAddress,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DwoText.monoSmall.copyWith(
                          color: dwo.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (widget.menuBuilder case final builder?)
                  DwoAnchoredPopup(
                    onOpenChanged: (open) => setState(() => _menuOpen = open),
                    popupBuilder: builder,
                    child: DwoMoreButton(
                      subtle: !(_hovered || _menuOpen),
                      size: const Size(
                        DwoMetrics.rowMoreButtonSize,
                        DwoMetrics.rowMoreButtonSize,
                      ),
                      radius: DwoMetrics.menuItemRadius,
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
