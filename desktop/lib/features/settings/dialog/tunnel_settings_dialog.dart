import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../app_shell/toast.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/components/dwo_switch.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../connection/data/device_pairing.dart';

class TunnelChannel {
  const TunnelChannel({
    required this.id,
    required this.name,
    required this.runtimeAvailable,
  });

  final String id;
  final String name;
  final bool runtimeAvailable;
}

class TunnelStatus {
  const TunnelStatus({required this.state, this.endpoint, this.detail});

  final String state;
  final String? endpoint;
  final String? detail;

  factory TunnelStatus.fromJson(Map<Object?, Object?> json) => TunnelStatus(
    state: '${json['state'] ?? 'idle'}',
    endpoint: json['endpoint'] as String?,
    detail: (json['detail'] as String?)?.trim(),
  );
}

class TunnelSnapshot {
  const TunnelSnapshot({
    required this.channels,
    required this.activeChannels,
    required this.statuses,
  });

  final List<TunnelChannel> channels;
  final Set<String> activeChannels;
  final Map<String, TunnelStatus> statuses;

  TunnelChannel? byId(String id) {
    for (final channel in channels) {
      if (channel.id == id) return channel;
    }
    return null;
  }

  factory TunnelSnapshot.fromJson(JsonObject json) {
    final rawStatuses = (json['statuses'] as Map?) ?? const {};
    final channels = [
      for (final item in (json['builtins'] as List?) ?? const [])
        if (item case {'id': String id, 'name': String name})
          TunnelChannel(
            id: id,
            name: name,
            runtimeAvailable: item['runtimeAvailable'] == true,
          ),
    ];
    final selected = (json['activeChannels'] as List?) ?? const [];
    return TunnelSnapshot(
      channels: channels,
      activeChannels: {
        if (json['enabled'] == true)
          for (final channel in channels)
            if (selected.contains(channel.id)) channel.id,
      },
      statuses: {
        for (final channel in channels)
          if (rawStatuses[channel.id] case final Map status)
            channel.id: TunnelStatus.fromJson(status),
      },
    );
  }
}

final localTunnelChannelsProvider = FutureProvider.autoDispose<TunnelSnapshot?>(
  (ref) async {
    final host = await ref.watch(localDeviceConnectionProvider.future);
    if (host == null || !host.supports('tunnel.list')) return null;
    return TunnelSnapshot.fromJson(await host.rpc.call('tunnel.list'));
  },
);

class TunnelSettingsDialog extends ConsumerStatefulWidget {
  const TunnelSettingsDialog({super.key});

  static Future<void> show(BuildContext context) => showDwoDialog<void>(
    context: context,
    builder: (_) => const TunnelSettingsDialog(),
  );

  @override
  ConsumerState<TunnelSettingsDialog> createState() =>
      _TunnelSettingsDialogState();
}

class _TunnelSettingsDialogState extends ConsumerState<TunnelSettingsDialog> {
  String? _saving;

  Future<void> _toggle(TunnelSnapshot snapshot, String id, bool enabled) async {
    if (_saving != null) return;
    setState(() => _saving = id);
    try {
      final host = await ref.read(localDeviceConnectionProvider.future);
      if (host == null) return;
      final selected = [
        for (final channel in snapshot.channels)
          if (channel.id == id
              ? enabled
              : snapshot.activeChannels.contains(channel.id))
            channel.id,
      ];
      await host.rpc.call(
        'tunnel.set',
        params: {'channels': selected, 'enabled': selected.isNotEmpty},
      );
      if (!mounted) return;
      ref.invalidate(localDeviceStatusProvider);
      ref.invalidate(localTunnelChannelsProvider);
    } catch (_) {
      if (mounted) {
        ref
            .read(toastProvider.notifier)
            .show(context.tr('连接设置保存失败，请重试。'), isError: true);
      }
    } finally {
      if (mounted) setState(() => _saving = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = ref.watch(localTunnelChannelsProvider);
    final snap = result.value;
    final dwo = context.dwo;
    return DwoFormDialog(
      title: context.tr('跨网络连接'),
      width: 440,
      maxHeight: 560,
      onClose: () => Navigator.of(context).pop(),
      headerActions: [
        Tooltip(
          message: context.tr('刷新'),
          child: DwoIconButton.small(
            key: const ValueKey('tunnel-refresh'),
            icon: FLucideIcons.refreshCw,
            color: dwo.textSecondary,
            onPressed: result.isLoading
                ? null
                : () => ref.invalidate(localTunnelChannelsProvider),
          ),
        ),
      ],
      actions: [
        const Spacer(),
        DwoButton(
          key: const ValueKey('tunnel-done'),
          label: context.tr('完成'),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
      child: snap == null || snap.channels.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Center(
                child: Text(
                  context.tr(result.isLoading ? '读取中…' : '未找到内置连接组件，请更新桌面端'),
                  style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
                ),
              ),
            )
          : DwoGlassCard(
              padding: EdgeInsets.zero,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final channel in snap.channels) ...[
                    if (channel != snap.channels.first)
                      const DwoDivider(
                        indent: DwoMetrics.settingsRowInset,
                        endIndent: DwoMetrics.settingsRowInset,
                      ),
                    _TunnelChannelRow(
                      channel: channel,
                      enabled: snap.activeChannels.contains(channel.id),
                      runtime: snap.statuses[channel.id],
                      saving: _saving == channel.id,
                      onToggle: _saving != null || result.isLoading
                          ? null
                          : (value) => _toggle(snap, channel.id, value),
                    ),
                  ],
                ],
              ),
            ),
    );
  }
}

class _TunnelChannelRow extends StatelessWidget {
  const _TunnelChannelRow({
    required this.channel,
    required this.enabled,
    required this.runtime,
    required this.saving,
    required this.onToggle,
  });

  final TunnelChannel channel;
  final bool enabled;
  final TunnelStatus? runtime;
  final bool saving;
  final ValueChanged<bool>? onToggle;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final (subtitle, color) = switch (true) {
      _ when !channel.runtimeAvailable => ('未找到内置连接组件，请更新桌面端', dwo.danger),
      _ when saving => ('保存中…', dwo.accent),
      _
          when enabled &&
              runtime?.state == 'connected' &&
              runtime?.endpoint?.isNotEmpty == true =>
        ('已就绪，可以生成邀请', dwo.statusOk),
      _ when enabled && runtime?.state == 'unavailable' => (
        runtime?.detail ?? '连接渠道暂不可用，正在重试',
        dwo.danger,
      ),
      _ when enabled => ('连接中…', dwo.accent),
      _ => (
        switch (channel.id) {
          'builtin-iroh' => '优先设备直连，无法直连时使用加密中继',
          'builtin-easytier' => '通过独立虚拟网络连接，不接管系统 VPN',
          _ => '使用公网加密隧道，仅允许配对设备访问',
        },
        dwo.textSecondary,
      ),
    };

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: DwoMetrics.settingsRowInset,
        vertical: 11,
      ),
      child: Row(
        spacing: 10,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              spacing: 2,
              children: [
                Text(
                  channel.name,
                  style: DwoText.settingsRowTitle.copyWith(
                    color: dwo.textPrimary,
                  ),
                ),
                Text(
                  context.tr(subtitle),
                  style: DwoText.bodySmall.copyWith(color: color),
                ),
              ],
            ),
          ),
          DwoSwitch(
            key: ValueKey('tunnel-switch-${channel.id}'),
            size: DwoSwitchSize.compact,
            value: enabled,
            onChanged: channel.runtimeAvailable || enabled ? onToggle : null,
          ),
        ],
      ),
    );
  }
}
