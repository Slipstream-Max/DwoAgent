import 'package:flutter/material.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';

class ResetWebsocketTokenDialog extends StatelessWidget {
  const ResetWebsocketTokenDialog({super.key});

  static Future<bool> show(BuildContext context) async =>
      await showDwoDialog<bool>(
        context: context,
        builder: (_) => const ResetWebsocketTokenDialog(),
      ) ==
      true;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: DwoDialogShell(
      title: context.tr('重新生成 Token'),
      actions: [
        const Spacer(),
        DwoButton(
          label: context.tr('取消'),
          onPressed: () => Navigator.of(context).pop(false),
        ),
        DwoButton(
          key: const ValueKey('confirm-reset-websocket-token'),
          label: context.tr('重新生成'),
          variant: DwoButtonVariant.danger,
          onPressed: () => Navigator.of(context).pop(true),
        ),
      ],
      children: [
        Text(
          context.tr(
            '旧 Token 将立即失效，所有 WebSocket 连接都会断开，包括当前使用的 WebSocket 连接。本机直接连接不受影响。请在后端电脑上复制新 Token，并更新其他设备保存的连接。',
          ),
          style: DwoText.body.copyWith(color: context.dwo.textSecondary),
        ),
      ],
    ),
  );
}
