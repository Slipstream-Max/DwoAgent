import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../connection/dialog/connection_form_dialog.dart';
import '../../connection/data/device_pairing.dart';
import '../../connection/dialog/device_pairing_dialog.dart';
import '../../connection/model/connection_profile.dart';
import '../../connection/state/connection_controller.dart';
import '../state/shell_controller.dart';

class DeviceMenuPopup extends ConsumerStatefulWidget {
  const DeviceMenuPopup({super.key});

  @override
  ConsumerState<DeviceMenuPopup> createState() => _DeviceMenuPopupState();
}

class _DeviceMenuPopupState extends ConsumerState<DeviceMenuPopup>
    with SingleTickerProviderStateMixin {
  final _scrollController = ScrollController();
  late final _push = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
    reverseDuration: const Duration(milliseconds: 240),
  );
  bool _expanded = false;
  static const _visibleDevices = 4;
  static const _gap = DwoMetrics.shellPopupGroupGap;
  static const _rowHeight = DwoMetrics.shellPopupItemHeight;

  @override
  void dispose() {
    _push.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _close() => ref.read(shellControllerProvider.notifier).closePopup();

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(connectionControllerProvider).asData?.value;
    final active =
        ref.watch(daemonConnectionProvider)?.profile ??
        state?.connections
            .where((item) => item.id == state.activeId)
            .firstOrNull ??
        const ConnectionProfile.local();
    final profiles = state?.connections ?? <ConnectionProfile>[];
    final visibleCount = profiles.length.clamp(0, _visibleDevices);
    final listHeight =
        visibleCount * _rowHeight + math.max(0, visibleCount - 1) * _gap;
    final groupPadding = DwoMetrics.shellPopupGroupPadding;
    final groupBottomGap = DwoMetrics.shellPopupGroupGap;
    final currentDevice = DwoPopupGroup(
      // 本机与设置之间保持 2 + 8 + 2 = 12，和右键菜单的分隔一致。
      padding: EdgeInsets.fromLTRB(
        groupPadding,
        groupPadding,
        groupPadding,
        groupBottomGap,
      ),
      children: [
        Semantics(
          button: true,
          expanded: _expanded,
          child: DwoPopupItem(
            key: const ValueKey('device-menu-toggle'),
            title: active.isLocal ? context.tr('本机') : active.name,
            leading: active.isLocal
                ? FLucideIcons.monitor
                : FLucideIcons.server,
            trailing: FLucideIcons.chevronUp,
            selected: true,
            onPressed: () {
              setState(() => _expanded = !_expanded);
              if (MediaQuery.disableAnimationsOf(context)) {
                _push.value = _expanded ? 1 : 0;
              } else if (_expanded) {
                _push.forward();
              } else {
                _push.reverse();
              }
            },
          ),
        ),
      ],
    );
    final compact = Padding(
      padding: EdgeInsets.fromLTRB(groupPadding, 0, groupPadding, groupPadding),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: _gap,
        children: [
          const DwoPopupSeparator(inset: 0),
          DwoPopupItem(
            key: const ValueKey('device-menu-settings'),
            leading: FLucideIcons.settings,
            title: context.tr('设置'),
            onPressed: () {
              _close();
              ref.read(shellControllerProvider.notifier).openSettings();
            },
          ),
        ],
      ),
    );
    final devices = DwoPopupGroup(
      padding: EdgeInsets.fromLTRB(
        groupPadding,
        groupPadding,
        groupPadding,
        groupBottomGap,
      ),
      children: [
        if (profiles.isNotEmpty) ...[
          SizedBox(
            height: listHeight,
            child: Scrollbar(
              controller: _scrollController,
              thumbVisibility: profiles.length > _visibleDevices,
              child: ListView.separated(
                key: const ValueKey('device-menu-list'),
                controller: _scrollController,
                padding: EdgeInsets.zero,
                primary: false,
                itemCount: profiles.length,
                separatorBuilder: (_, _) => const SizedBox(height: _gap),
                itemBuilder: (context, index) {
                  final profile = profiles[index];
                  return DwoPopupItem(
                    key: ValueKey('device-menu-profile-${profile.id}'),
                    title: profile.isLocal ? context.tr('本机') : profile.name,
                    leading: profile.isLocal
                        ? FLucideIcons.monitor
                        : FLucideIcons.server,
                    leadingColor: state?.errors.containsKey(profile.id) == true
                        ? context.dwo.dangerAction
                        : null,
                    trailing: active.id == profile.id
                        ? FLucideIcons.check
                        : null,
                    meta: state?.pendingId == profile.id
                        ? context.tr('正在连接…')
                        : state?.errors.containsKey(profile.id) == true
                        ? context.tr('重试')
                        : null,
                    selected: active.id == profile.id,
                    enabled: state?.pendingId == null && !profile.disabled,
                    onPressed: () async {
                      if (active.id == profile.id &&
                          state?.statusOf(profile.id) ==
                              ConnectionStatus.online) {
                        _close();
                        return;
                      }
                      final result = await ref
                          .read(connectionControllerProvider.notifier)
                          .connect(profile);
                      if (result.ok && context.mounted) _close();
                    },
                  );
                },
              ),
            ),
          ),
          const DwoPopupSeparator(inset: 0),
        ],
        DwoPopupItem(
          key: const ValueKey('device-menu-add'),
          leading: FLucideIcons.plus,
          title: context.tr('添加设备'),
          onPressed: () {
            final local = ref.read(localDeviceConnectionProvider).asData?.value;
            _close();
            if (local?.supports('device.invite.add') == true) {
              showDevicePairing(context);
            } else {
              ConnectionFormDialog.showCreate(context);
            }
          },
        ),
      ],
    );

    return DwoPopupPanel(
      width: DwoMetrics.shellPopupUserWidth,
      child: AnimatedBuilder(
        animation: _push,
        builder: (context, _) {
          final t = Curves.easeOutCubic.transform(_push.value);
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_push.value > 0)
                ClipRect(
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    heightFactor: t,
                    child: Opacity(
                      opacity: t,
                      child: Transform.translate(
                        offset: Offset(0, 8 * (1 - t)),
                        child: IgnorePointer(
                          ignoring: _push.isAnimating,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [devices],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (_push.value < 1)
                ClipRect(
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    heightFactor: 1 - t,
                    child: Opacity(
                      opacity: _expanded ? 0 : 1 - t,
                      child: IgnorePointer(
                        ignoring: _expanded,
                        child: currentDevice,
                      ),
                    ),
                  ),
                ),
              compact,
            ],
          );
        },
      ),
    );
  }
}
