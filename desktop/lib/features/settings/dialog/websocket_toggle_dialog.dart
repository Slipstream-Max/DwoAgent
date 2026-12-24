import 'dart:async';

import 'package:flutter/material.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/settings_models.dart';

class WebsocketToggleDialog extends StatefulWidget {
  const WebsocketToggleDialog({
    super.key,
    required this.enabled,
    required this.mode,
    required this.port,
    required this.deviceName,
  });

  final bool enabled;
  final WebsocketMode mode;
  final int port;
  final String deviceName;

  static Future<bool> show(
    BuildContext context, {
    required bool enabled,
    required WebsocketMode mode,
    required int port,
    required String deviceName,
  }) async =>
      await showDwoDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => WebsocketToggleDialog(
          enabled: enabled,
          mode: mode,
          port: port,
          deviceName: deviceName,
        ),
      ) ==
      true;

  @override
  State<WebsocketToggleDialog> createState() => _WebsocketToggleDialogState();
}

class _WebsocketToggleDialogState extends State<WebsocketToggleDialog> {
  int _remaining = 5;
  late final Timer _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      setState(() => _remaining--);
      if (_remaining == 0) timer.cancel();
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final action = context.tr(widget.enabled ? '开启 WebSocket' : '关闭 WebSocket');
    return Material(
      type: MaterialType.transparency,
      child: DwoDialogShell(
        title: action,
        actions: [
          const Spacer(),
          DwoButton(
            label: context.tr('取消'),
            onPressed: () => Navigator.pop(context, false),
          ),
          DwoButton(
            key: const ValueKey('confirm-websocket-toggle'),
            label: _remaining == 0 ? action : '$action (${_remaining}s)',
            variant: widget.enabled
                ? DwoButtonVariant.primary
                : DwoButtonVariant.danger,
            onPressed: _remaining == 0
                ? () => Navigator.pop(context, true)
                : null,
          ),
        ],
        children: [
          Text(
            widget.deviceName,
            style: DwoText.body.copyWith(color: context.dwo.textPrimary),
          ),
          if (widget.enabled) ...[
            Text(
              '${context.tr('IP 模式')}：${context.tr(widget.mode == WebsocketMode.lan ? '局域网' : '仅本机')} · ${context.tr('端口')}：${widget.port}',
              style: DwoText.body.copyWith(color: context.dwo.textSecondary),
            ),
            Text(
              context.tr('开启后，其他客户端可使用地址和 Token 连接此设备。'),
              style: DwoText.body.copyWith(color: context.dwo.textSecondary),
            ),
            if (widget.mode == WebsocketMode.lan)
              Text(
                context.tr(
                  'ws:// 不会加密 Token 和消息。拿到 Token 的人可以操作后端，请勿把端口直接暴露到公网。',
                ),
                style: DwoText.body.copyWith(color: context.dwo.textSecondary),
              ),
            if (widget.mode == WebsocketMode.lan)
              Text(
                context.tr(
                  '如果 Windows 防火墙提示显示「由组织管理」，说明系统策略不允许放行；请改用「仅本机」或联系管理员。',
                ),
                style: DwoText.body.copyWith(color: context.dwo.textSecondary),
              ),
          ] else
            Text(
              context.tr(
                '关闭后，所有 WebSocket 客户端都会断开，包括使用 WebSocket 的当前连接。本机直接连接不受影响。',
              ),
              style: DwoText.body.copyWith(color: context.dwo.textSecondary),
            ),
          if (_remaining > 0)
            Text(
              context.tr('确认按钮需等待倒计时结束，避免误触。'),
              style: DwoText.hint.copyWith(color: context.dwo.textSecondary),
            ),
        ],
      ),
    );
  }
}
