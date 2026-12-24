import 'dart:async';

import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';
import 'package:intl/intl.dart';

import '../../../app_shell/toast.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_field.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../data/device_name.dart';
import '../data/device_pairing.dart';
import 'device_pairing_dialog.dart';

String _deviceName(Map device) => (device['name'] as String? ?? '').trim();

/// Old pairings only store a name and a random pairing ID, not a phone model.
String authorizedDeviceName(BuildContext context, Map device) {
  final name = _deviceName(device);
  if (validDeviceName(name)) return name;
  final id = device['id'] as String? ?? '';
  final label = context.tr('未命名设备');
  return id.length < 4
      ? label
      : '$label · ${id.substring(id.length - 4).toUpperCase()}';
}

String _lastUsed(BuildContext context, Map device) {
  final seconds = device['lastUsedAt'];
  if (seconds is! int || seconds <= 0) return context.tr('已获准连接本机');
  final date = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
  return '${context.tr('上次使用')} · ${DateFormat('yyyy-MM-dd HH:mm').format(date)}';
}

class DeviceApprovalMonitor extends ConsumerStatefulWidget {
  const DeviceApprovalMonitor({super.key});

  @override
  ConsumerState<DeviceApprovalMonitor> createState() =>
      _DeviceApprovalMonitorState();
}

class _DeviceApprovalMonitorState extends ConsumerState<DeviceApprovalMonitor> {
  Timer? _timer;
  bool _checking = false;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _check(DwoRpcClient rpc) async {
    if (_checking || !mounted) return;
    _checking = true;
    try {
      final result = await rpc.call('device.pending.get');
      final request = result['request'];
      if (request is! Map ||
          !mounted ||
          ref.read(localDeviceConnectionProvider).asData?.value?.rpc != rpc) {
        return;
      }
      final displayName = authorizedDeviceName(context, request);
      final canRename =
          ref
              .read(localDeviceConnectionProvider)
              .asData
              ?.value
              ?.supports('device.set') ==
          true;
      final decision = await showDwoDialog<String>(
        context: context,
        builder: (_) => _DeviceNameDialog(
          initialName: displayName,
          approval: true,
          canRename: canRename,
        ),
      );
      if (!mounted ||
          ref.read(localDeviceConnectionProvider).asData?.value?.rpc != rpc) {
        return;
      }
      final id = request['id'];
      await rpc.call(
        'device.pending.set',
        params: {'id': id, 'allow': decision != null},
      );
      // The approved device retains the pending request's ID. Older daemons
      // support approval without accepting an alias in device.pending.set.
      if (decision != null && canRename && decision != displayName) {
        try {
          await rpc.call('device.set', params: {'id': id, 'name': decision});
        } catch (_) {
          if (mounted) {
            ref
                .read(toastProvider.notifier)
                .show(context.tr('已允许连接，但设备重命名失败。请在「管理授权」中重试。'), isError: true);
          }
        }
      }
      if (mounted) ref.invalidate(authorizedDevicesProvider);
    } catch (_) {
      // A disconnected requester expires on the host. Poll again once connected.
    } finally {
      _checking = false;
    }
  }

  @override
  void initState() {
    super.initState();
    ref.listenManual(daemonEventsProvider, (_, next) {
      next.whenData((event) {
        if (event.name != 'device.changed') return;
        final local = ref.read(localDeviceConnectionProvider).asData?.value;
        if (local != null && local.supports('device.pending.get')) {
          unawaited(_check(local.rpc));
        }
        ref.invalidate(authorizedDevicesProvider);
      });
    });
    ref.listenManual(localDeviceConnectionProvider, (_, next) {
      _timer?.cancel();
      _timer = null;
      final local = next.asData?.value;
      if (local == null || !local.supports('device.pending.get')) return;
      unawaited(_check(local.rpc));
      // When the active connection is already local, `device.changed` events push
      // pairing requests immediately without polling. Keep a slow fallback only
      // when managing local pairing while viewing a remote host.
      final active = ref.read(daemonConnectionProvider);
      if (!identical(local, active)) {
        _timer = Timer.periodic(
          const Duration(seconds: 3),
          (_) => unawaited(_check(local.rpc)),
        );
      }
    }, fireImmediately: true);
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

final authorizedDevicesProvider = FutureProvider.autoDispose<List<Map>>((
  ref,
) async {
  final host = await ref.watch(localDeviceConnectionProvider.future);
  if (host == null || !host.supports('device.list')) return [];
  final result = await host.rpc.call('device.list');
  return (result['devices'] as List).whereType<Map>().toList();
});

void showAuthorizedDevices(BuildContext context) => showDwoDialog<void>(
  context: context,
  builder: (_) => const _AuthorizedDevicesDialog(),
);

class _AuthorizedDevicesDialog extends ConsumerWidget {
  const _AuthorizedDevicesDialog();

  Future<void> _terminal(
    BuildContext context,
    WidgetRef ref,
    Map device,
  ) async {
    final host = ref.read(localDeviceConnectionProvider).asData?.value;
    if (host == null ||
        !host.profile.isLocal ||
        !host.supports('device.terminal.set')) {
      return;
    }
    final allow = device['allowTerminal'] != true;
    final confirmed = await showDwoDialog<bool>(
      context: context,
      builder: (dialog) => Material(
        type: MaterialType.transparency,
        child: DwoDialogShell(
          title: context.tr(allow ? '允许这台设备使用独立终端？' : '关闭这台设备的独立终端？'),
          actions: [
            const Spacer(),
            DwoButton(
              label: context.tr('取消'),
              onPressed: () => Navigator.pop(dialog, false),
            ),
            DwoButton(
              key: const ValueKey('confirm-device-terminal'),
              label: context.tr(allow ? '允许终端' : '关闭终端'),
              variant: DwoButtonVariant.primary,
              onPressed: () => Navigator.pop(dialog, true),
            ),
          ],
          children: [
            Text(authorizedDeviceName(context, device), style: DwoText.body),
            Text(
              context.tr(
                allow
                    ? '这台设备可以直接以你的系统账户执行命令、读写文件。独立终端中的命令无需逐条批准，只向你信任的设备开放。'
                    : '这台设备的终端会立即关闭，连接会断开并自动重连。会话仍可使用。',
              ),
              style: DwoText.body.copyWith(color: context.dwo.textSecondary),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true ||
        !context.mounted ||
        ref.read(localDeviceConnectionProvider).asData?.value != host) {
      return;
    }
    try {
      await host.rpc.call(
        'device.terminal.set',
        params: {'id': device['id'], 'allow': allow},
      );
      if (context.mounted) ref.invalidate(authorizedDevicesProvider);
    } catch (_) {
      if (context.mounted) {
        ref
            .read(toastProvider.notifier)
            .show(context.tr('终端权限更新失败，请重试。'), isError: true);
      }
    }
  }

  Future<void> _rename(BuildContext context, WidgetRef ref, Map device) async {
    final host = ref.read(localDeviceConnectionProvider).asData?.value;
    if (host == null || !host.supports('device.set')) return;
    final name = await showDwoDialog<String>(
      context: context,
      builder: (_) => _DeviceNameDialog(
        initialName: validDeviceName(_deviceName(device))
            ? _deviceName(device)
            : '',
      ),
    );
    if (name == null || !context.mounted) return;
    try {
      await host.rpc.call(
        'device.set',
        params: {'id': device['id'], 'name': name},
      );
      if (context.mounted) ref.invalidate(authorizedDevicesProvider);
    } catch (_) {
      if (context.mounted) {
        ref
            .read(toastProvider.notifier)
            .show(context.tr('设备重命名失败，请重试。'), isError: true);
      }
    }
  }

  Future<void> _revoke(BuildContext context, WidgetRef ref, Map device) async {
    final host = ref.read(localDeviceConnectionProvider).asData?.value;
    if (host == null) return;
    final confirmed = await showDwoDialog<bool>(
      context: context,
      builder: (dialogContext) => Material(
        type: MaterialType.transparency,
        child: DwoDialogShell(
          title: context.tr('撤销这台设备的连接权限？'),
          actions: [
            const Spacer(),
            DwoButton(
              label: context.tr('取消'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
            ),
            DwoButton(
              label: context.tr('撤销权限'),
              variant: DwoButtonVariant.danger,
              onPressed: () => Navigator.of(dialogContext).pop(true),
            ),
          ],
          children: [
            Text(
              '${authorizedDeviceName(context, device)}\n${context.tr('撤销后，正在使用的连接也会断开。这台设备需要重新配对。')}',
              style: DwoText.body.copyWith(color: context.dwo.textSecondary),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      await host.rpc.call('device.del', params: {'id': device['id']});
      if (context.mounted) ref.invalidate(authorizedDevicesProvider);
    } catch (_) {
      if (context.mounted) {
        ref
            .read(toastProvider.notifier)
            .show(context.tr('撤销失败，请重试。'), isError: true);
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final devices = ref.watch(authorizedDevicesProvider);
    final local = ref.watch(localDeviceConnectionProvider).asData?.value;
    final hasTerminal =
        local != null &&
        local.profile.isLocal &&
        local.supports('device.terminal.set');
    return DwoFormDialog(
      title: context.tr('已授权连接本机的设备'),
      width: hasTerminal ? 600 : 480,
      onClose: () => Navigator.of(context).pop(),
      actions: [
        const Spacer(),
        DwoButton(
          label: context.tr('完成'),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
      child: devices.when(
        loading: () => Text(context.tr('读取中…')),
        error: (_, _) => Text(context.tr('读取失败')),
        data: (devices) => devices.isEmpty
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 6,
                children: [
                  Text(context.tr('暂无获准连接本机的设备')),
                  Text(
                    context.tr('配对新设备后，可以在这里重命名或撤销权限。'),
                    style: DwoText.bodySmall.copyWith(
                      color: context.dwo.textSecondary,
                    ),
                  ),
                ],
              )
            : Column(
                spacing: 10,
                children: [
                  for (final device in devices)
                    PairingInfo(
                      icon: FLucideIcons.shieldCheck,
                      title: authorizedDeviceName(context, device),
                      description: _lastUsed(context, device),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 8,
                        children: [
                          if (hasTerminal && device['allowTerminal'] is bool)
                            DwoButton(
                              label: context.tr(
                                device['allowTerminal'] == true
                                    ? '关闭终端'
                                    : '允许终端',
                              ),
                              icon: FLucideIcons.terminal,
                              size: DwoButtonSize.small,
                              onPressed: () => _terminal(context, ref, device),
                            ),
                          DwoButton(
                            label: context.tr(
                              validDeviceName(_deviceName(device))
                                  ? '重命名'
                                  : '命名',
                            ),
                            icon: FLucideIcons.pencil,
                            size: DwoButtonSize.small,
                            onPressed: () => _rename(context, ref, device),
                          ),
                          DwoButton(
                            label: context.tr('撤销'),
                            icon: FLucideIcons.trash2,
                            variant: DwoButtonVariant.danger,
                            size: DwoButtonSize.small,
                            onPressed: () => _revoke(context, ref, device),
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

class _DeviceNameDialog extends StatefulWidget {
  const _DeviceNameDialog({
    required this.initialName,
    this.approval = false,
    this.canRename = true,
  });

  final String initialName;
  final bool approval;
  final bool canRename;

  @override
  State<_DeviceNameDialog> createState() => _DeviceNameDialogState();
}

class _DeviceNameDialogState extends State<_DeviceNameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialName,
  );
  late final FocusNode _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    if (widget.approval) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focus.requestFocus();
        _controller.selection = TextSelection(
          baseOffset: 0,
          extentOffset: _controller.text.length,
        );
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _controller.text.trim();
    if (validDeviceName(name)) Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = DwoL10n.of(context);
    final approval = widget.approval;
    return DwoFormDialog(
      title: l10n.t(approval ? '允许新设备连接？' : '重命名设备'),
      width: 420,
      onClose: () => Navigator.of(context).pop(),
      actions: [
        const Spacer(),
        DwoButton(
          label: l10n.t(approval ? '拒绝' : '取消'),
          onPressed: () => Navigator.of(context).pop(),
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _controller,
          builder: (context, value, _) {
            final valid = validDeviceName(value.text);
            return DwoButton(
              key: ValueKey(
                approval ? 'confirm-approve-device' : 'confirm-rename-device',
              ),
              label: l10n.t(approval ? '允许连接' : '保存'),
              variant: DwoButtonVariant.primary,
              onPressed: valid ? _submit : null,
            );
          },
        ),
      ],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          if (approval) ...[
            PairingInfo(
              icon: FLucideIcons.link,
              title: widget.initialName,
              description: l10n.t('请求连接到这台电脑'),
            ),
            Text(
              l10n.t('只在你本人刚刚发起配对时允许。授权后，这台设备可以查看对话、读写文件，并以你的系统账户执行命令。'),
              style: DwoText.body.copyWith(color: context.dwo.textSecondary),
            ),
          ],
          if (widget.canRename)
            DwoField(
              label: l10n.t('在本机显示的名称'),
              hint: l10n.t('最多 64 个字符，用来区分不同设备。'),
              child: DwoInput(
                controller: _controller,
                focusNode: _focus,
                hint: l10n.t('例如：书房的笔记本'),
                onSubmitted: approval ? null : (_) => _submit(),
              ),
            ),
        ],
      ),
    );
  }
}
