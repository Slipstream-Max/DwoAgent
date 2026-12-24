import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/components/dwo_switch.dart';
import '../../../design/components/dwo_scroll_page.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../channels/model/channel_models.dart';
import '../../channels/state/channels_controller.dart';
import '../../channels/widget/channel_glyph.dart';

/// 「频道主动推送」行尾那颗：点开是所有渠道、所有账号的开关。
///
/// 渠道详情里账号行尾的铃铛改的是同一份账号配置；这里只是把四家渠道
/// 摊在一起，方便一次开完。切换时浮层不收起，点空白处才关。
class SettingsChannelPushMenu extends ConsumerStatefulWidget {
  const SettingsChannelPushMenu({super.key, this.width = 340});

  final double width;

  @override
  ConsumerState<SettingsChannelPushMenu> createState() =>
      _SettingsChannelPushMenuState();
}

class _SettingsChannelPushMenuState
    extends ConsumerState<SettingsChannelPushMenu>
    with SingleTickerProviderStateMixin {
  final LayerLink _link = LayerLink();
  late final DwoAnimatedPopupEntry _popup = DwoAnimatedPopupEntry(vsync: this);

  @override
  void dispose() {
    _popup.dispose();
    super.dispose();
  }

  void _close() {
    _popup.hide();
    if (mounted) setState(() {});
  }

  void _toggle() {
    if (_popup.isOpen) {
      _close();
      return;
    }
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) return;
    final entries = ref.read(channelsControllerProvider).entries;
    final accounts = entries.fold<int>(0, (sum, e) => sum + e.accounts.length);
    final groups = entries.where((entry) => entry.accounts.isNotEmpty).length;
    final placement = DwoPopupPlacement(
      context: context,
      overlay: overlay,
      anchor: context.findRenderObject()! as RenderBox,
      height: math.min(
        460,
        accounts == 0 ? 96 : 62 + accounts * 48 + groups * 30,
      ),
      width: widget.width,
    );
    _popup.show(
      overlay,
      (context) => Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              ignoring: !_popup.isOpen,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _close,
              ),
            ),
          ),
          CompositedTransformFollower(
            link: _link,
            showWhenUnlinked: false,
            targetAnchor: placement.targetAnchor,
            followerAnchor: placement.followerAnchor,
            offset: placement.offset,
            child: DwoPopupTransition(
              animation: _popup.animation,
              slideOffset: Offset(0, placement.openAbove ? 6 : -6),
              child: DwoPopupPanel(
                width: placement.popupWidth,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: placement.maxHeight),
                  child: _ChannelPushList(onClose: _close),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final (hasAccounts, enabled) = ref.watch(
      channelsControllerProvider.select((s) {
        final accounts = s.entries.expand((entry) => entry.accounts);
        return (accounts.isNotEmpty, accounts.where((a) => a.notify).length);
      }),
    );
    final summary = !hasAccounts
        ? context.tr('未绑定账号')
        : enabled == 0
        ? context.tr('未开启')
        : DwoL10n.of(context).enabledAccounts(enabled);

    return CompositedTransformTarget(
      link: _link,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggle,
          child: Row(
            spacing: DwoMetrics.taskChipGap,
            children: [
              Text(
                summary,
                style: DwoText.rowValue.copyWith(color: dwo.textPrimary),
              ),
              Icon(
                !_popup.isOpen
                    ? FLucideIcons.chevronDown
                    : FLucideIcons.chevronUp,
                size: DwoMetrics.editorValueChevron,
                color: dwo.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChannelPushList extends ConsumerWidget {
  const _ChannelPushList({required this.onClose});

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final entries = ref.watch(
      channelsControllerProvider.select((s) => s.entries),
    );
    final accounts = entries.expand((entry) => entry.accounts);
    final allEnabled =
        accounts.isNotEmpty && accounts.every((account) => account.notify);
    final controller = ref.read(channelsControllerProvider.notifier);

    Future<void> setAll(bool value) async {
      for (final entry in entries) {
        for (final account in entry.accounts) {
          if (account.notify != value) {
            await controller.setAccountNotify(entry.kind, account.id, value);
          }
        }
      }
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 标题跟设置页小节头同一档；「全部开启」用真实按钮，不用裸文字链接。
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 10, 6),
          child: DwoSectionHead(
            title: context.tr('频道主动推送'),
            actions: [
              if (accounts.isNotEmpty)
                DwoButton(
                  label: allEnabled ? context.tr('全部关闭') : context.tr('全部开启'),
                  icon: allEnabled ? FLucideIcons.x : FLucideIcons.check,
                  variant: DwoButtonVariant.glass,
                  size: DwoButtonSize.small,
                  onPressed: () => setAll(!allEnabled),
                ),
            ],
          ),
        ),
        const DwoDivider(indent: 12, endIndent: 12),
        Flexible(
          child: DwoScrollPage(
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 8),
            shrinkWrap: accounts.length <= DwoSliverCard.eagerLimit,
            slivers: [
              if (accounts.isEmpty)
                dwoSliverBox(
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 12, 10, 16),
                    child: Text(
                      context.tr('还没有绑定的频道账号'),
                      style: DwoText.bodySmall.copyWith(
                        color: dwo.textSecondary,
                      ),
                    ),
                  ),
                ),
              for (final (index, entry) in entries.indexed)
                if (entry.accounts.isNotEmpty) ...[
                  if (index > 0)
                    const SliverToBoxAdapter(child: SizedBox(height: 4)),
                  dwoSliverBox(
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                      child: Row(
                        spacing: 7,
                        children: [
                          ChannelGlyph(
                            kind: entry.kind,
                            size: 14,
                            color: dwo.textSecondary,
                          ),
                          Text(
                            context.tr(entry.kind.label),
                            style: DwoText.shellMenuSection.copyWith(
                              color: dwo.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  SliverList.separated(
                    itemCount: entry.accounts.length,
                    itemBuilder: (_, i) => _AccountNotifyRow(
                      kind: entry.kind,
                      account: entry.accounts[i],
                    ),
                    separatorBuilder: (_, _) =>
                        const DwoDivider(indent: 12, endIndent: 12),
                  ),
                ],
            ],
          ),
        ),
      ],
    );
  }
}

class _AccountNotifyRow extends ConsumerWidget {
  const _AccountNotifyRow({required this.kind, required this.account});

  final ChannelKind kind;
  final ChannelAccount account;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    return _HoverRow(
      onTap: () => ref
          .read(channelsControllerProvider.notifier)
          .setAccountNotify(kind, account.id, !account.notify),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          spacing: 10,
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  Text(
                    account.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.shellMenuItem.copyWith(
                      color: dwo.textPrimary,
                    ),
                  ),
                  Text(
                    context.tr('完成、审批与提问提醒'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.shellMenuDesc.copyWith(
                      color: dwo.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            DwoSwitch(
              value: account.notify,
              onChanged: (value) => ref
                  .read(channelsControllerProvider.notifier)
                  .setAccountNotify(kind, account.id, value),
            ),
          ],
        ),
      ),
    );
  }
}

/// 弹层行：高 48、圆角 8，悬停才显 `$menu-hover`，和 `DwoPopupItem` 同一套。
class _HoverRow extends StatefulWidget {
  const _HoverRow({required this.onTap, required this.child});

  final VoidCallback onTap;
  final Widget child;

  @override
  State<_HoverRow> createState() => _HoverRowState();
}

class _HoverRowState extends State<_HoverRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          height: 48,
          decoration: BoxDecoration(
            color: _hovered ? dwo.menuHover : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}
