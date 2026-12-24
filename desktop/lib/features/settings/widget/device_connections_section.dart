import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../app_shell/toast.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_action.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_switch.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../connection/dialog/connection_form_dialog.dart';
import '../../connection/data/device_pairing.dart';
import '../../connection/dialog/device_authorizations.dart';
import '../../connection/dialog/device_pairing_dialog.dart';
import '../../connection/model/connection_profile.dart';
import '../../connection/state/connection_controller.dart';
import '../../connection/widget/connection_actions.dart';
import '../../connection/widget/connection_row.dart';
import '../dialog/lan_mode_dialog.dart';
import '../dialog/tunnel_settings_dialog.dart';
import 'settings_section_card.dart';

class DeviceConnectionsSection extends ConsumerWidget {
  const DeviceConnectionsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(connectionControllerProvider);
    final connections = state.asData?.value;
    final profiles =
        connections?.connections.where((item) => !item.isLocal).toList() ?? [];
    Future<void> test(ConnectionProfile profile) async {
      final result = await ref
          .read(connectionControllerProvider.notifier)
          .testConnection(profile: profile);
      if (!context.mounted) return;
      final l10n = DwoL10n.of(context);
      ref
          .read(toastProvider.notifier)
          .show(
            result.ok
                ? l10n.health(profile.name, result.latency!.inMilliseconds)
                : l10n.healthError(profile.name, result.error ?? ''),
            isError: !result.ok,
          );
    }

    return SettingsSectionCard(
      title: context.tr('设备连接配置'),
      actions: [
        DwoButton(
          label: context.tr('添加设备'),
          icon: FLucideIcons.plus,
          variant: DwoButtonVariant.glass,
          size: DwoButtonSize.small,
          onPressed: connections == null
              ? null
              : () => ConnectionFormDialog.showCreate(context),
        ),
      ],
      rows: [
        if (state.isLoading)
          _StatusRow(context.tr('读取中…'))
        else if (state.hasError)
          _StatusRow(context.tr('读取失败'))
        else if (profiles.isEmpty)
          _StatusRow(context.tr('暂无其他设备'))
        else
          for (final profile in profiles)
            ConnectionRow(
              embedded: true,
              profile: profile,
              status: connections!.statusOf(profile.id),
              onOpen: () async {
                final tokens = await ref
                    .read(connectionRepositoryProvider)
                    .tokensFor(profile);
                if (context.mounted) {
                  await ConnectionFormDialog.showEdit(
                    context,
                    profile: profile,
                    tokens: tokens,
                  );
                }
              },
              menuBuilder: (context, close) => buildConnectionActionsMenu(
                context: context,
                ref: ref,
                profile: profile,
                close: close,
                onTestConnection: test,
              ),
            ),
      ],
    );
  }
}

class DeviceSettingsGroup extends StatelessWidget {
  const DeviceSettingsGroup({
    super.key,
    required this.title,
    required this.rows,
    this.description,
    this.action,
  });

  final String title;
  final String? description;
  final Widget? action;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 3,
      children: [
        Text(
          title,
          style: DwoText.tileTitle.copyWith(color: context.dwo.textPrimary),
        ),
        if (description case final text?)
          Text(
            text,
            style: DwoText.bodySmall.copyWith(color: context.dwo.textSecondary),
          ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: DwoMetrics.settingsHeadGap,
      children: [
        if (action case final button?)
          LayoutBuilder(
            builder: (_, constraints) => constraints.maxWidth < 460
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 8,
                    children: [heading, button],
                  )
                : Row(
                    spacing: 16,
                    children: [
                      Expanded(child: heading),
                      button,
                    ],
                  ),
          )
        else
          heading,
        SettingsRowsCard(rows: rows),
      ],
    );
  }
}

class PairedConnectionsSection extends ConsumerWidget {
  const PairedConnectionsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final connections = ref.watch(connectionControllerProvider);
    final state = connections.asData?.value;
    final active = ref.watch(daemonConnectionProvider);
    final l10n = DwoL10n.of(context);
    final current = active?.profile;
    final target = current == null || current.isLocal
        ? context.tr('本机')
        : current.name;
    return DeviceSettingsGroup(
      title: context.tr('远程访问'),
      description: current == null
          ? context.tr('选择要访问的电脑。')
          : l10n.isEnglish
          ? 'Viewing projects and sessions on $target. New tasks run there.'
          : '查看$target的项目和会话，新任务将在$target上运行。',
      action: DwoButton(
        label: context.tr('连接其他电脑'),
        icon: FLucideIcons.plus,
        variant: DwoButtonVariant.glass,
        size: DwoButtonSize.small,
        onPressed: state == null
            ? null
            : () => showDevicePairing(context, entry: PairingEntry.receive),
      ),
      rows: [
        if (state == null)
          _StatusRow(context.tr(connections.hasError ? '读取失败' : '读取中…')),
        for (final profile in state?.connections ?? const <ConnectionProfile>[])
          DeviceSettingRow(
            icon: profile.isLocal ? FLucideIcons.monitor : FLucideIcons.laptop,
            inline: true,
            highlighted: current?.id == profile.id,
            title: profile.isLocal ? context.tr('本机') : profile.name,
            description: state?.pendingId == profile.id
                ? context.tr('正在连接…')
                : profile.isLocal
                ? switch (defaultTargetPlatform) {
                    TargetPlatform.windows => 'Windows',
                    TargetPlatform.macOS => 'macOS',
                    TargetPlatform.linux => 'Linux',
                    _ => context.tr('这台电脑'),
                  }
                : current?.id == profile.id
                ? context.tr(switch (active?.endpoint) {
                    final uri? when uri.scheme == 'iroh' => 'Iroh',
                    final uri? when uri.scheme == 'easytier' => 'EasyTier',
                    final uri?
                        when uri.scheme == 'wss' &&
                            !DeviceInvite.privateLanAddress(uri.host) =>
                      '外网连接',
                    _ => '局域网直连',
                  })
                : profile.pairingHostId != null
                ? context.tr('已配对')
                : profile.displayAddress,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 8,
              children: [
                if (current?.id == profile.id) ...[
                  Icon(FLucideIcons.check, size: 16, color: context.dwo.accent),
                  Text(
                    context.tr('正在使用'),
                    style: DwoText.bodySmall.copyWith(
                      color: context.dwo.accent,
                    ),
                  ),
                ] else
                  DwoButton(
                    label: context.tr(profile.isLocal ? '切回本机' : '切换'),
                    size: DwoButtonSize.small,
                    onPressed: state?.pendingId != null
                        ? null
                        : () async {
                            final result = await ref
                                .read(connectionControllerProvider.notifier)
                                .connect(profile);
                            if (!result.ok && context.mounted) {
                              ref
                                  .read(toastProvider.notifier)
                                  .show(
                                    context.tr('连接失败，请检查设备是否在线。'),
                                    isError: true,
                                  );
                            }
                          },
                  ),
                if (!profile.isLocal &&
                    current?.id != profile.id &&
                    state?.pendingId == null)
                  _SavedDeviceMenu(profile: profile),
              ],
            ),
          ),
      ],
    );
  }
}

class _SavedDeviceMenu extends ConsumerWidget {
  const _SavedDeviceMenu({required this.profile});
  final ConnectionProfile profile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    return DwoAnchoredPopup(
      estimatedHeight: 96,
      popupBuilder: (popupContext, close) => DwoPopupPanel(
        width: DwoMetrics.menuWidth,
        child: DwoPopupGroup(
          children: [
            DwoPopupItem(
              title: context.tr('编辑'),
              leading: FLucideIcons.pencil,
              onPressed: () async {
                close();
                final tokens = await ref
                    .read(connectionRepositoryProvider)
                    .tokensFor(profile);
                if (context.mounted) {
                  await ConnectionFormDialog.showEdit(
                    context,
                    profile: profile,
                    tokens: tokens,
                  );
                }
              },
            ),
            const DwoPopupSeparator(inset: 0),
            DwoPopupItem(
              title: context.tr('删除'),
              leading: FLucideIcons.trash2,
              foreground: dwo.dangerAction,
              leadingColor: dwo.dangerAction,
              onPressed: () async {
                close();
                final confirmed = await showDwoConfirmDialog(
                  context: context,
                  title: context.tr('删除连接'),
                  message: DwoL10n.of(context).isEnglish
                      ? 'Remove saved connection “${profile.name}”?'
                      : '确定删除已保存的连接「${profile.name}」？',
                  confirmLabel: context.tr('删除'),
                );
                if (!confirmed) return;
                try {
                  await ref
                      .read(connectionControllerProvider.notifier)
                      .removeConnection(profile.id);
                } catch (error) {
                  if (context.mounted) {
                    ref
                        .read(toastProvider.notifier)
                        .show(error.toString(), isError: true);
                  }
                }
              },
            ),
          ],
        ),
      ),
      child: const DwoMoreButton(subtle: true),
    );
  }
}

class IncomingDeviceSettings extends ConsumerStatefulWidget {
  const IncomingDeviceSettings({super.key});

  @override
  ConsumerState<IncomingDeviceSettings> createState() =>
      _IncomingDeviceSettingsState();
}

class _IncomingDeviceSettingsState
    extends ConsumerState<IncomingDeviceSettings> {
  bool _busy = false;

  Future<void> _change(
    Map<String, Object?> config, {
    bool confirmLan = false,
  }) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (confirmLan && !await LanModeDialog.show(context)) return;
      if (!mounted) return;
      final host = await ref.read(localDeviceConnectionProvider.future);
      if (host == null) return;
      await host.rpc.call('websocket.set', params: config);
      if (mounted) {
        ref.invalidate(localDeviceStatusProvider);
        ref.invalidate(localTunnelChannelsProvider);
      }
    } catch (_) {
      if (mounted) {
        ref
            .read(toastProvider.notifier)
            .show(context.tr('连接设置保存失败，请重试。'), isError: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openTunnelConfig() async {
    await TunnelSettingsDialog.show(context);
    if (!mounted) return;
    ref.invalidate(localDeviceStatusProvider);
    ref.invalidate(localTunnelChannelsProvider);
  }

  ({String detail, String state}) _tunnelSummary(
    BuildContext context,
    Map<String, Object?>? status,
    TunnelSnapshot? snapshot,
  ) {
    final disabled = context.tr('在不同网络下也能连接本机。');
    if (status == null) return (detail: disabled, state: context.tr('读取中…'));
    final public = status['public'] as Map?;
    if (public?['enabled'] != true) {
      return (detail: disabled, state: context.tr('未开启'));
    }
    final ids =
        snapshot?.activeChannels ??
        (public?['channels'] as List?)?.whereType<String>() ??
        const <String>[];
    final names = ids.map((id) => snapshot?.byId(id)?.name ?? id).join(' · ');
    final endpoints =
        (status['publicEndpoints'] as List?)
            ?.whereType<String>()
            .where((url) => url.isNotEmpty)
            .length ??
        0;
    final count = endpoints > 0
        ? endpoints
        : (status['publicEndpoint'] as String?)?.isNotEmpty == true
        ? 1
        : 0;
    final detail = names.isEmpty ? disabled : names;
    if (count > 0) {
      return (
        detail: detail,
        state: DwoL10n.of(context).isEnglish
            ? '$count connected'
            : '$count 条已连接',
      );
    }
    final raw = status['tunnels'] as Map?;
    for (final id in ids) {
      final runtime =
          snapshot?.statuses[id] ??
          (raw?[id] is Map ? TunnelStatus.fromJson(raw![id] as Map) : null);
      if (runtime?.state == 'unavailable') {
        return (
          detail: runtime?.detail?.isNotEmpty == true
              ? runtime!.detail!
              : detail,
          state: context.tr('不可用'),
        );
      }
    }
    return (detail: detail, state: context.tr('连接中…'));
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(daemonEventsProvider, (_, next) {
      next.whenData((event) {
        if (!mounted) return;
        if (const {
          'tunnel.changed',
          'websocket.changed',
        }.contains(event.name)) {
          ref.invalidate(localDeviceStatusProvider);
          ref.invalidate(localTunnelChannelsProvider);
        }
      });
    });

    final status = ref.watch(localDeviceStatusProvider).asData?.value;
    final tunnelSnapshot = ref.watch(localTunnelChannelsProvider).asData?.value;
    final devices = ref.watch(authorizedDevicesProvider).asData?.value;
    final lan = status?['enabled'] == true && status?['mode'] == 'lan';
    final summary = _tunnelSummary(context, status, tunnelSnapshot);
    final authorized = devices
        ?.map((device) => authorizedDeviceName(context, device))
        .toList();
    return DeviceSettingsGroup(
      title: context.tr('允许其他设备访问本机'),
      description: context.tr('在本机生成邀请，等对方扫码或打开链接后，再确认授权。'),
      action: DwoButton(
        label: context.tr('生成邀请'),
        icon: FLucideIcons.qrCode,
        variant: DwoButtonVariant.glass,
        size: DwoButtonSize.small,
        onPressed: status == null || _busy
            ? null
            : () => showDevicePairing(context, entry: PairingEntry.invite),
      ),
      rows: [
        DeviceSettingRow(
          icon: FLucideIcons.shieldCheck,
          title: context.tr('已授权设备'),
          description: authorized == null
              ? context.tr('查看或撤销连接本机的权限。')
              : authorized.isEmpty
              ? context.tr('暂无获准连接本机的设备')
              : authorized.join(DwoL10n.of(context).isEnglish ? ', ' : '、'),
          trailing: DwoButton(
            label: context.tr('管理授权'),
            size: DwoButtonSize.small,
            onPressed: status == null
                ? null
                : () => showAuthorizedDevices(context),
          ),
        ),
        DeviceSettingRow(
          icon: FLucideIcons.wifi,
          title: context.tr('局域网直连'),
          description: context.tr('在同一局域网内直接连接本机。'),
          trailing: DwoSwitch(
            value: lan,
            onChanged: status == null || _busy
                ? null
                : (value) => _change(
                    value
                        ? {'enabled': true, 'mode': 'lan'}
                        : {'mode': 'local'},
                    confirmLan: value,
                  ),
          ),
        ),
        DwoAction(
          key: const ValueKey('configure-tunnel'),
          onPressed: status == null || _busy ? null : _openTunnelConfig,
          child: DeviceSettingRow(
            icon: FLucideIcons.globe,
            title: context.tr('跨网络连接'),
            description: summary.detail,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                Text(
                  summary.state,
                  style: DwoText.bodySmall.copyWith(
                    color: context.dwo.textSecondary,
                  ),
                ),
                Icon(
                  FLucideIcons.chevronRight,
                  size: 16,
                  color: context.dwo.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class DeviceSettingRow extends StatelessWidget {
  const DeviceSettingRow({
    super.key,
    required this.title,
    required this.description,
    required this.trailing,
    this.icon,
    this.inline = false,
    this.highlighted = false,
  });

  final String title;
  final String description;
  final Widget trailing;
  final IconData? icon;
  final bool inline;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final labels = [
      Text(
        title,
        style: DwoText.settingsRowTitle.copyWith(
          color: context.dwo.textPrimary,
        ),
      ),
      Text(
        description,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: DwoText.bodySmall.copyWith(color: context.dwo.textSecondary),
      ),
    ];
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: DwoMetrics.settingsRowHeight,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: DwoMetrics.settingsRowInset,
          vertical: 7,
        ),
        child: Row(
          spacing: 14,
          children: [
            if (icon case final icon?)
              Icon(
                icon,
                size: 18,
                color: highlighted
                    ? context.dwo.accent
                    : context.dwo.textSecondary,
              ),
            Expanded(
              child: inline
                  ? Wrap(
                      spacing: 10,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: labels,
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 3,
                      children: labels,
                    ),
            ),
            trailing,
          ],
        ),
      ),
    );
  }
}

/// 读取中 / 读取失败 / 空列表：占卡片里的一行，高度和内缩跟普通行一致。
class _StatusRow extends StatelessWidget {
  const _StatusRow(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: DwoMetrics.settingsRowHeight,
    child: Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: DwoMetrics.settingsRowInset,
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          text,
          style: DwoText.rowValue.copyWith(color: context.dwo.textSecondary),
        ),
      ),
    ),
  );
}
