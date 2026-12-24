import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_dialog.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../dialog/channel_detail_dialog.dart';
import '../model/channel_models.dart';
import '../state/channels_controller.dart';
import 'channel_glyph.dart';

/// 一条渠道：图标块 | 名字（+ `已绑定账号 N`）| 激活状态 / `绑定` 胶囊 | chevron。
///
/// 启停开关已下沉到详情里的每个独立账号，渠道列表本身不放总开关；
/// 只要有任意绑定账号处于启用态，该渠道即显示为已启用。
class ChannelTile extends ConsumerWidget {
  const ChannelTile({super.key, required this.kind, required this.onBind});

  final ChannelKind kind;

  /// 「绑定」那颗 → 壳层的绑定弹窗（频道页不 import 壳层，动作从上面抛下来）。
  final VoidCallback onBind;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final summary = ref.watch(
      channelsControllerProvider.select((state) {
        final entry = state.entries.where((e) => e.kind == kind).firstOrNull;
        return entry == null
            ? null
            : (entry.accounts.length, entry.connected, entry.enabled);
      }),
    );
    if (summary == null) return const SizedBox.shrink();
    final (accountCount, connected, enabled) = summary;

    // 名字 17 / 行高 1.4 + 3 + 绑定数 12.5 / 行高 1.3 —— 界面字号拉大时整条
    // 跟着长，不能钉死在 40 上（最大字号下会顶出十几 px）。
    final scaler = MediaQuery.textScalerOf(context);
    final rowHeight = math.max(
      DwoMetrics.channelCardRowHeight,
      scaler.scale(17) * 1.4 +
          DwoMetrics.channelCardTextGap +
          scaler.scale(12.5) * 1.3 +
          // 行高换算和排版取整差一点点（实测 0.6px），留 1px 的余量。
          1,
    );

    return Semantics(
      button: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _openChannelDetail(context, ref, kind, onBind),
          child: Padding(
            padding: DwoMetrics.channelCardRowPadding,
            child: SizedBox(
              height: rowHeight,
              child: Row(
                spacing: DwoMetrics.channelCardIconGap,
                children: [
                  ChannelIconTile(kind: kind),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: DwoMetrics.channelCardTextGap,
                      children: [
                        Text(
                          context.tr(kind.label),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.channelName.copyWith(
                            color: dwo.textPrimary,
                          ),
                        ),
                        if (accountCount > 0)
                          Text(
                            '${context.tr('已绑定账号')} '
                            '$accountCount',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DwoText.rowValue.copyWith(
                              fontSize: 12.5,
                              height: 1.3,
                              color: dwo.textSecondary,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (connected)
                    _ChannelStatusBadge(enabled: enabled)
                  else
                    const ChannelBindPill(),
                  Icon(
                    FLucideIcons.chevronRight,
                    size: DwoMetrics.toolsRowChevron,
                    color: dwo.textSecondary,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 整窗居中的详情弹窗：先让 controller 记住「当前是哪一家」（绑定向导读
/// `selected`），路由收掉后再清掉。
Future<void> _openChannelDetail(
  BuildContext context,
  WidgetRef ref,
  ChannelKind kind,
  VoidCallback onBind,
) async {
  final controller = ref.read(channelsControllerProvider.notifier);
  controller.open(kind);
  await showDwoDialog<void>(
    context: context,
    builder: (dialogContext) => ChannelDetailDialog(
      kind: kind,
      onBind: onBind,
      onClose: () => Navigator.of(dialogContext).pop(),
    ),
  );
  if (context.mounted) controller.backToList();
}

/// 渠道左上那个 40×40 的图标块（稿子 `Icon Tile`）：底是 `glassInset`，
/// 里面是这家自己的品牌标。
class ChannelIconTile extends StatelessWidget {
  const ChannelIconTile({super.key, required this.kind});

  final ChannelKind kind;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return Container(
      width: DwoMetrics.channelTile,
      height: DwoMetrics.channelTile,
      decoration: BoxDecoration(
        color: dwo.glassInset,
        borderRadius: BorderRadius.circular(DwoMetrics.channelTileRadius),
      ),
      child: Center(
        child: ChannelGlyph(
          kind: kind,
          size: DwoMetrics.channelTileIcon,
          color: dwo.textPrimary,
        ),
      ),
    );
  }
}

/// 渠道激活状态指示（只读）：由是否存在启用账号自动推导。
class _ChannelStatusBadge extends StatelessWidget {
  const _ChannelStatusBadge({required this.enabled});

  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: enabled ? dwo.statusOk : dwo.textDisabled,
          ),
        ),
        Text(
          enabled ? context.tr('已启用') : context.tr('已暂停'),
          style: DwoText.taskMeta.copyWith(
            color: enabled ? dwo.textSecondary : dwo.textDisabled,
          ),
        ),
      ],
    );
  }
}

/// 没连上时那一颗（稿子 `Bind Pill`：高 22 / 圆角 6 / `$accent` 底 / `$menu` 字）。
class ChannelBindPill extends StatelessWidget {
  const ChannelBindPill({super.key});

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return Container(
      height: DwoMetrics.channelBindHeight,
      padding: DwoMetrics.channelBindPadding,
      decoration: BoxDecoration(
        color: dwo.accent,
        borderRadius: BorderRadius.circular(DwoMetrics.channelBindRadius),
      ),
      alignment: Alignment.center,
      child: Text(
        context.tr('绑定'),
        style: DwoText.channelBind.copyWith(color: dwo.onAccent),
      ),
    );
  }
}
