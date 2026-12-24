import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/components/dwo_surface.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/channel_models.dart';
import '../state/channels_controller.dart';
import '../widget/channel_tile.dart';

/// 频道怎么排：频道页是两列卡片，引导页是一条条从上往下。
enum ChannelListStyle { grid, rows }

/// 频道页（稿子 `Channels SeO3T`）。
///
/// 四张卡两列，顺序就是后端 `ChannelKind` 的顺序（`channel.list` 按枚举回）。
/// 卡里只放后端真有的那几项：名字、`enabled` 开关（`channel.<id>.enable` /
/// `.disable`）、没绑定时那颗 `绑定` 胶囊（`connected: false`）；右侧 chevron
/// 进详情 —— 绑定 / 解绑那套只在详情里。
///
/// 详情改成**整窗居中的弹窗**（`showDwoDialog` 的路由）：列表一直留在底下；
/// 点遮罩 / ✕ 收掉。绑定向导再往上面叠一层，绑完回到详情。
class ChannelsPage extends ConsumerWidget {
  const ChannelsPage({
    super.key,
    required this.onBind,
    this.showHeader = true,
    this.style = ChannelListStyle.grid,
    this.padding = DwoMetrics.pagePadding,
    this.shrinkWrap = false,
  });

  /// 「绑定」那颗 → 壳层的 `Popup · Bind Weixin` / `Popup · Bind Telegram`。
  ///
  /// 频道页**不 import 壳层**（壳层已经 import 了它），所以动作从这儿抛上去。
  final VoidCallback onBind;
  final bool showHeader;
  final ChannelListStyle style;

  /// 滚动内容四周留白。引导页那一步自己收窄了宽度，这里传 `zero`。
  final EdgeInsetsGeometry padding;

  /// 引导页那种「外面自己居中」的用法：不占满高度、自己也不滚。
  final bool shrinkWrap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = _ChannelList(
      onBind: onBind,
      showHeader: showHeader,
      style: style,
      padding: padding,
      shrinkWrap: shrinkWrap,
    );
    if (shrinkWrap) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [list],
      );
    }
    return list;
  }
}

class _ChannelList extends ConsumerWidget {
  const _ChannelList({
    required this.onBind,
    required this.showHeader,
    required this.style,
    required this.padding,
    required this.shrinkWrap,
  });

  final VoidCallback onBind;
  final bool showHeader;
  final ChannelListStyle style;
  final EdgeInsetsGeometry padding;
  final bool shrinkWrap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 账号或配置更新时保留网格，只有渠道增删才改变布局。
    final kinds = [
      for (final kind in _channelDisplayOrder)
        if (ref.watch(
          channelsControllerProvider.select(
            (state) => state.entries.any((entry) => entry.kind == kind),
          ),
        ))
          kind,
    ];

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: shrinkWrap ? MainAxisSize.min : MainAxisSize.max,
      children: [
        // 这页的页头就一行标题（稿子里没有按钮），高度跟着字走；
        // 到第一行卡片之间 32。
        if (showHeader) ...[
          Text(
            context.tr('频道'),
            style: DwoText.pageTitleLarge.copyWith(
              color: context.dwo.textPrimary,
            ),
          ),
          const SizedBox(height: DwoMetrics.channelSectionGap),
        ],
        if (style == ChannelListStyle.rows)
          ..._rowList(kinds)
        else
          ..._grid(kinds),
      ],
    );
    if (shrinkWrap) return content;
    return dwoScrollView(padding: padding, child: content);
  }

  /// 两列排（稿子 `Ch Row` 一行两张卡）。
  List<List<ChannelKind>> _rows(List<ChannelKind> kinds) => [
    for (var i = 0; i < kinds.length; i += 2)
      kinds.sublist(i, i + 2 > kinds.length ? kinds.length : i + 2),
  ];

  List<Widget> _grid(List<ChannelKind> kinds) => [
    for (final (index, row) in _rows(kinds).indexed) ...[
      if (index > 0) const SizedBox(height: DwoMetrics.channelGridGap),
      Row(
        spacing: DwoMetrics.channelGridGap,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final kind in row)
            Expanded(
              // 卡只负责那层玻璃底和圆角，里面那条和引导页用的是同一个
              // [ChannelTile] —— 两处长得一模一样，不用各画一遍。
              child: DwoGlassCard(
                padding: EdgeInsets.zero,
                child: ChannelTile(kind: kind, onBind: onBind),
              ),
            ),
          // 奇数个时补一块等宽的空白：最后那张卡不会被拉成整行宽。
          if (row.length < 2) const Spacer(),
        ],
      ),
    ],
  ];

  /// 一条条从上往下：一个圆角容器，行与行之间一根分隔线。
  List<Widget> _rowList(List<ChannelKind> kinds) => [
    DwoGlassCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < kinds.length; i++) ...[
            if (i > 0)
              const DwoDivider(
                indent: DwoMetrics.cardInset,
                endIndent: DwoMetrics.cardInset,
              ),
            ChannelTile(
              key: ValueKey('channel-row-${kinds[i].id}'),
              kind: kinds[i],
              onBind: onBind,
            ),
          ],
        ],
      ),
    ),
  ];
}

/// 桌面上的固定展示顺序：微信 / QQ 一排，飞书 / Telegram 一排。
const _channelDisplayOrder = [
  ChannelKind.weixin,
  ChannelKind.qq,
  ChannelKind.feishu,
  ChannelKind.telegram,
  ChannelKind.discord,
  ChannelKind.wecom,
];
