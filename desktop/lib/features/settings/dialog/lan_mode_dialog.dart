import 'dart:async';

import 'package:flutter/material.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';

class LanModeDialog extends StatefulWidget {
  const LanModeDialog({super.key});

  static Future<bool> show(BuildContext context) async =>
      await showDwoDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const LanModeDialog(),
      ) ==
      true;

  @override
  State<LanModeDialog> createState() => _LanModeDialogState();
}

class _LanModeDialogState extends State<LanModeDialog> {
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
    final l10n = DwoL10n.of(context);
    return Material(
      type: MaterialType.transparency,
      child: DwoDialogShell(
        title: l10n.t('开启局域网直连'),
        actions: [
          const Spacer(),
          DwoButton(
            label: l10n.t('取消'),
            onPressed: () => Navigator.of(context).pop(false),
          ),
          DwoButton(
            key: const ValueKey('confirm-lan-mode'),
            label: _remaining == 0
                ? l10n.t('确定')
                : '${l10n.t('确定')} (${_remaining}s)',
            variant: DwoButtonVariant.primary,
            onPressed: _remaining == 0
                ? () => Navigator.of(context).pop(true)
                : null,
          ),
        ],
        children: [
          for (final text in [
            '局域网直连允许同一局域网内的设备连接此后端，仅适用于你信任的家庭或办公网络。',
            '点击「生成邀请」，用手机扫码配对。手机通过 WSS 校验电脑的证书指纹。手动填写 ws:// 地址时，Token 和消息不会加密。',
            '如需外网访问，请启用跨网络连接。请勿将 LAN 端口直接映射到公网。',
            '如果 Windows 防火墙提示显示「由组织管理」，说明系统策略不允许放行；请改用「仅本机」或联系管理员。',
          ])
            Text(
              l10n.t(text),
              style: DwoText.body.copyWith(color: context.dwo.textSecondary),
            ),
          if (_remaining > 0)
            Text(
              l10n.t('确认按钮需等待倒计时结束，避免误触。'),
              style: DwoText.hint.copyWith(color: context.dwo.textSecondary),
            ),
        ],
      ),
    );
  }
}
