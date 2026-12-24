import 'package:flutter/material.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';

enum EditRewindChoice { edit, branch }

Future<EditRewindChoice?> showEditRewindDialog(
  BuildContext context, {
  required int laterTurnCount,
  bool allowBranch = false,
}) => showDwoDialog<EditRewindChoice>(
  context: context,
  builder: (dialogContext) {
    void close([EditRewindChoice? choice]) =>
        Navigator.of(dialogContext).pop(choice);
    return DwoDialogShell(
      title: context.tr('编辑历史消息'),
      onClose: close,
      actions: [
        DwoButton(
          label: context.tr('取消'),
          variant: DwoButtonVariant.glass,
          size: DwoButtonSize.small,
          onPressed: close,
        ),
        const Spacer(),
        DwoButton(
          label: context.tr('仍然编辑'),
          variant: allowBranch
              ? DwoButtonVariant.glass
              : DwoButtonVariant.primary,
          size: DwoButtonSize.small,
          onPressed: () => close(EditRewindChoice.edit),
        ),
        if (allowBranch)
          DwoButton(
            label: context.tr('从此分支'),
            variant: DwoButtonVariant.primary,
            size: DwoButtonSize.small,
            onPressed: () => close(EditRewindChoice.branch),
          ),
      ],
      children: [
        if (allowBranch)
          Text(
            context.tr('当前回退较大，建议从此分支再提问'),
            style: DwoText.shellChatBody.copyWith(
              color: context.dwo.textPrimary,
            ),
          ),
        if (laterTurnCount > 0)
          Text(
            context
                .tr('将回退 {count} 轮，并重新执行这条消息。')
                .replaceAll('{count}', '$laterTurnCount'),
            style: DwoText.shellChatFoot.copyWith(
              color: context.dwo.textSecondary,
            ),
          ),
        Text(
          context.tr('编辑只回退对话上下文，已经执行的工具操作不会撤销。'),
          style: DwoText.shellChatFoot.copyWith(
            color: context.dwo.textSecondary,
          ),
        ),
      ],
    );
  },
);
