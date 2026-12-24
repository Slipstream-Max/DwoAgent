import 'package:flutter/widgets.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_popup.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/connection_profile.dart';

/// 卡片 / 列表行的「⋯」菜单（设计稿 `Menu 卡片操作`）。
///
/// 顺序固定：测试连接 / 编辑 / ── / 删除。
/// 本机连接不允许编辑地址与删除。
class ConnectionActionsMenu extends StatelessWidget {
  const ConnectionActionsMenu({
    super.key,
    required this.profile,
    required this.onTest,
    required this.onEdit,
    required this.onDelete,
  });

  final ConnectionProfile profile;
  final VoidCallback onTest;
  final VoidCallback onEdit;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return DwoPopupPanel(
      width: DwoMetrics.menuWidth,
      child: DwoPopupGroup(
        children: [
          DwoPopupItem(
            title: context.tr('测试连接'),
            leading: FLucideIcons.zap,
            onPressed: onTest,
          ),
          DwoPopupItem(
            title: context.tr('编辑'),
            leading: FLucideIcons.pencil,
            enabled: !profile.isLocal,
            onPressed: profile.isLocal ? null : onEdit,
          ),
          const DwoPopupSeparator(inset: 0),
          DwoPopupItem(
            title: context.tr('删除'),
            leading: FLucideIcons.trash2,
            enabled: !profile.isLocal && onDelete != null,
            foreground: dwo.dangerAction,
            leadingColor: dwo.dangerAction,
            onPressed: profile.isLocal ? null : onDelete,
          ),
        ],
      ),
    );
  }
}
