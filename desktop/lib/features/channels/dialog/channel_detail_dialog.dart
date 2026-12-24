// `TextField` 在 material 那边（自绘的外观在 `design/components` 里）。
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_row.dart';
import '../../../design/components/dwo_scroll_fade.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/components/dwo_switch.dart';
import '../../../design/components/dwo_scroll_page.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../settings/state/management_state.dart';
import '../../settings/widget/management_feedback.dart';
import '../model/channel_models.dart';
import '../state/channels_controller.dart';
import '../widget/channel_glyph.dart';
import 'channel_account_name_dialog.dart';

/// 渠道详情弹窗（稿子 `Channel Detail q8I5E`，改成列表上浮的一层）。
///
/// 头：图标块 + 渠道名 + 开关 + ✕；主体是已绑定账号列表和
/// `设置` 卡（回放轮数 / Telegram 代理）；页脚只留一颗 `关闭`。
///
/// 三块对应的后端方法跟以前的详情页一样：
/// - 开关：`channel.<id>.enable|disable`；
/// - `连接`：`channel.list` 的 accounts；添加账号走原绑定向导，解绑传 account_id；
/// - `设置`：`channel.<id>.config` 读 / 写的那份 `*ChannelConfig`。
class ChannelDetailDialog extends ConsumerWidget {
  const ChannelDetailDialog({
    super.key,
    required this.kind,
    required this.onBind,
    required this.onClose,
  });

  final ChannelKind kind;

  /// `绑定` 那颗 → 壳层那层绑定模态（微信 / QQ 二维码，Telegram / 飞书向导）。
  /// 壳层从 `channelsControllerProvider.selected` 认是哪一家，所以打开弹窗时
  /// 已经把「选中的渠道」放进 controller 了。
  final VoidCallback onBind;

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entry = ref.watch(
      channelsControllerProvider.select(
        (state) => state.entries.where((item) => item.kind == kind).firstOrNull,
      ),
    );
    if (entry == null) return const SizedBox.shrink();
    final controller = ref.read(channelsControllerProvider.notifier);
    final busy = ref.watch(managementStatusProvider('channels')).busy;
    final canBind =
        ref.watch(managementSupportsProvider('channel.bind.begin')) &&
        ref.watch(managementSupportsProvider('channel.bind.poll'));

    return DwoPopupPanel(
      width: DwoMetrics.channelDetailDialogWidth,
      radius: DwoMetrics.shellDialogRadius,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxHeight: DwoMetrics.channelDetailDialogMaxHeight,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Head(entry: entry, onClose: onClose),
            Flexible(
              child: DwoScrollFade(
                edgeFade: DwoMetrics.shellListEdgeFade,
                child: DwoScrollPage(
                  shrinkWrap: entry.accounts.length <= DwoSliverCard.eagerLimit,
                  padding: const EdgeInsets.fromLTRB(22, 8, 22, 8),
                  slivers: [
                    dwoSliverBox(
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          DwoSectionHead(
                            title: context.tr('账号'),
                            count: entry.accounts.length,
                            actions: [
                              DwoButton(
                                label: context.tr('添加账号'),
                                icon: FLucideIcons.plus,
                                variant: DwoButtonVariant.glass,
                                size: DwoButtonSize.small,
                                onPressed: canBind && !busy ? onBind : null,
                              ),
                            ],
                          ),
                          const SizedBox(height: DwoMetrics.cardSectionGap),
                        ],
                      ),
                    ),
                    _AccountList(entry: entry),
                    dwoSliverBox(
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const SizedBox(
                            height: DwoMetrics.detailDialogSectionGap,
                          ),
                          DwoSectionHead(title: context.tr('设置')),
                          const SizedBox(height: DwoMetrics.cardSectionGap),
                          ManagementGate(
                            method: 'channel.set',
                            scope: 'channels',
                            available: controller.canConfigure(entry.kind),
                            child: _ConfigCard(entry: entry),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 4, 22, 18),
              child: Row(
                children: [
                  const Spacer(),
                  DwoButton(
                    label: context.tr('关闭'),
                    variant: DwoButtonVariant.secondary,
                    onPressed: onClose,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 页头：图标块 40 → 渠道中文名 → ✕（启停开关已下沉至每个绑定账号行）。
class _Head extends StatelessWidget {
  const _Head({required this.entry, required this.onClose});

  final ChannelEntry entry;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 18, 14, 6),
      child: Row(
        spacing: 12,
        children: [
          Container(
            width: DwoMetrics.channelTile,
            height: DwoMetrics.channelTile,
            decoration: BoxDecoration(
              color: dwo.glassInset,
              borderRadius: BorderRadius.circular(DwoMetrics.channelTileRadius),
            ),
            child: Center(
              child: ChannelGlyph(
                kind: entry.kind,
                size: DwoMetrics.channelTileIcon,
                color: dwo.textPrimary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              context.tr(entry.kind.label),
              style: DwoText.channelName.copyWith(color: dwo.textPrimary),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          DwoIconButton.small(
            icon: FLucideIcons.x,
            color: dwo.textSecondary,
            onPressed: onClose,
          ),
        ],
      ),
    );
  }
}

/// 四家统一的账号列表：名称旁编辑备注，右侧解绑，会话信息只读。
class _AccountList extends StatelessWidget {
  const _AccountList({required this.entry});

  // 默认字号下首行含 28px 编辑按钮，次行 19px，垂直内边距各 10px。
  static const _rowHeight = 28.0 + 19.0 + 2 * 10.0;

  final ChannelEntry entry;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    if (entry.accounts.isEmpty) {
      return dwoSliverBox(
        DwoGlassCard(
          padding: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: DwoMetrics.cardInset,
              vertical: 16,
            ),
            child: Text(
              context.tr('未绑定'),
              style: DwoText.rowValue.copyWith(color: dwo.textSecondary),
            ),
          ),
        ),
      );
    }
    return DwoSliverCard(
      itemCount: entry.accounts.length,
      // 两行文字都已限制为单行。大字号保留按内容布局的空间。
      itemExtent: MediaQuery.textScalerOf(context).scale(15) <= 15
          ? _rowHeight
          : null,
      itemBuilder: (_, i) {
        final account = entry.accounts[i];
        return _BoundAccountRow(
          key: ValueKey(account.id),
          kind: entry.kind,
          account: account,
        );
      },
    );
  }
}

class _BoundAccountRow extends ConsumerWidget {
  const _BoundAccountRow({
    super.key,
    required this.kind,
    required this.account,
  });

  final ChannelKind kind;
  final ChannelAccount account;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final busy = ref.watch(managementStatusProvider('channels')).busy;
    final canUnbind = ref.watch(
      managementSupportsProvider('channel.account.del'),
    );
    final canEditAccount = ref.watch(
      managementSupportsProvider('channel.account.set'),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: DwoMetrics.cardInset,
        vertical: 10,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Tooltip(
                        message: account.userId,
                        child: Text(
                          account.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.rowLabel.copyWith(
                            color: dwo.textPrimary,
                          ),
                        ),
                      ),
                    ),
                    if (canEditAccount) ...[
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: context.tr('编辑备注'),
                        icon: const Icon(FLucideIcons.pencil, size: 14),
                        color: dwo.textSecondary,
                        padding: const EdgeInsets.all(5),
                        constraints: const BoxConstraints.tightFor(
                          width: 28,
                          height: 28,
                        ),
                        style: const ButtonStyle(
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: busy
                            ? null
                            : () => showDwoDialog<void>(
                                context: context,
                                builder: (_) => ChannelAccountNameDialog(
                                  kind: kind,
                                  account: account,
                                ),
                              ),
                      ),
                    ],
                  ],
                ),
                Text(
                  '${context.tr('当前会话')}: ${account.selectedSessionId ?? context.tr('未选择')}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.taskMeta.copyWith(color: dwo.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          DwoSwitch(
            key: ValueKey('channel-account-enabled-${account.id}'),
            value: account.enabled,
            size: DwoSwitchSize.compact,
            onChanged: canEditAccount && !busy
                ? (enabled) => ref
                      .read(channelsControllerProvider.notifier)
                      .setAccountEnabled(kind, account.id, enabled)
                : null,
          ),
          const SizedBox(width: 6),
          Tooltip(
            message: account.notify
                ? context.tr('其他会话通知：已开启')
                : context.tr('其他会话通知：已关闭'),
            child: IconButton(
              icon: Icon(
                account.notify ? FLucideIcons.bell : FLucideIcons.bellOff,
                size: 15,
              ),
              color: account.notify ? dwo.accent : dwo.textSecondary,
              padding: const EdgeInsets.all(5),
              constraints: const BoxConstraints.tightFor(width: 28, height: 28),
              style: const ButtonStyle(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: busy
                  ? null
                  : () => ref
                        .read(channelsControllerProvider.notifier)
                        .setAccountNotify(kind, account.id, !account.notify),
            ),
          ),
          DwoButton(
            label: context.tr('解绑'),
            icon: FLucideIcons.unlink,
            variant: DwoButtonVariant.glass,
            size: DwoButtonSize.small,
            onPressed: canUnbind && !busy
                ? () async {
                    final label = account.displayName?.trim().isNotEmpty == true
                        ? account.displayName!.trim()
                        : account.userId;
                    final confirmed = await showDwoConfirmDialog(
                      context: context,
                      title: context.tr('确认解绑账号'),
                      message: DwoL10n.of(context).isEnglish
                          ? 'Unbind "$label"? Messages from this account will stop routing to DWO.'
                          : '确定要解绑“$label”吗？解绑后该账号将不再转发消息到 DWO。',
                      confirmLabel: context.tr('解绑'),
                    );
                    if (!confirmed) return;
                    await ref
                        .read(channelsControllerProvider.notifier)
                        .unbindAccount(kind, account.id);
                  }
                : null,
          ),
        ],
      ),
    );
  }
}

class _ConfigCard extends ConsumerStatefulWidget {
  const _ConfigCard({required this.entry});

  final ChannelEntry entry;

  @override
  ConsumerState<_ConfigCard> createState() => _ConfigCardState();
}

class _ConfigCardState extends ConsumerState<_ConfigCard> {
  late ChannelConfig _draft = widget.entry.config;

  @override
  void didUpdateWidget(covariant _ConfigCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 没有「保存」那一步了：外面刷进来的配置直接同步（正在编辑的输入框
    // 不受影响 —— `DwoInput` 光标还在里面时不动它）。
    if (!identical(widget.entry.config, oldWidget.entry.config)) {
      _draft = widget.entry.config;
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.read(channelsControllerProvider.notifier);
    final config = _draft;
    final kind = widget.entry.kind;

    // 改完即写（`channel.<id>.config` 整条写回）：选项点中就提交，
    // 输入框回车 / 失焦时提交，没有「保存」按钮。
    Future<void> commit(ChannelConfig next) async {
      if (mounted) setState(() => _draft = next);
      final saved = await controller.saveConfig(kind, next);
      if (!saved && mounted) setState(() => _draft = widget.entry.config);
    }

    /// 代理那格：留空 = 直连（`clearProxy`），否则给地址。
    ChannelConfig proxyConfig(String value) =>
        config.withProxy(kind, value.trim());

    return DwoGlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DwoRow(
            label: context.tr('回放轮数'),
            description: DwoL10n.of(context)
                .replayDescription(channelReplayTurnsMax),
            tall: true,
            child: DwoChoice(
              options: [
                for (final turns in ChannelConfig.replayChoices)
                  DwoL10n.of(context).turns(turns),
              ],
              value: DwoL10n.of(context).turns(config.replayTurns),
              onSelected: (label) => commit(
                config.copyWith(replayTurns: int.parse(label.split(' ').first)),
              ),
            ),
          ),
          const DwoDivider(),
          if (kind != ChannelKind.weixin) ...[
            DwoRow(
              label: context.tr('流式回复'),
              description: context.tr('开启后逐段显示，关闭后整条发送。'),
              tall: true,
              child: DwoSwitch(
                key: const ValueKey('channel-streaming'),
                value: config.streaming,
                onChanged: (value) => commit(config.copyWith(streaming: value)),
              ),
            ),
            const DwoDivider(),
          ],
          DwoRow(
            label: context.tr('输出模式'),
            description: context.tr(
              kind == ChannelKind.weixin
                  ? '微信固定为最终回答：平台对同一用户有发送频率限制。'
                  : '最终回答只发最后一条；逐步回答会发每一步的回答。',
            ),
            tall: true,
            child: DwoChoice(
              options: [
                for (final mode in ChannelOutputMode.forKind(kind))
                  context.tr(mode.label),
              ],
              value: context.tr(config.outputMode.label),
              onSelected: (label) => commit(
                config.copyWith(
                  outputMode: ChannelOutputMode.forKind(kind)
                      .firstWhere((mode) => context.tr(mode.label) == label),
                ),
              ),
            ),
          ),
          if (kind == ChannelKind.telegram || kind == ChannelKind.discord) ...[
            const DwoDivider(),
            DwoRow(
              label: context.tr('代理'),
              description: context.tr('留空直连；给了必须是 http:// 或 https:// 开头的地址。'),
              tall: true,
              child: DwoInput(
                mono: true,
                initial: config.proxyFor(kind) ?? '',
                hint: 'http://127.0.0.1:7890',
                onSubmitted: (value) => commit(proxyConfig(value)),
                onFocusLost: (value) => commit(proxyConfig(value)),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
