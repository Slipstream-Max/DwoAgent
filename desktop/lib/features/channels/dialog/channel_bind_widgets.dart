import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../app_shell/toast.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_step_spinner.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/channel_models.dart';
import 'bind_channel_dialog.dart';
import 'feishu_bind_dialog.dart';
import 'telegram_bind_dialog.dart';

/// Opens the bind wizard dialog appropriate for [kind].
Future<void> showChannelBindDialog(BuildContext context, ChannelKind kind) =>
    showDwoDialog<void>(
      context: context,
      builder: (dialogContext) {
        void close() => Navigator.of(dialogContext).pop();
        return switch (kind) {
          ChannelKind.telegram ||
          ChannelKind.discord => TelegramBindDialog(kind: kind, onClose: close),
          ChannelKind.feishu => FeishuBindDialog(kind: kind, onClose: close),
          _ => ChannelBindDialog(kind: kind, onClose: close),
        };
      },
    );

class ChannelBindHeader extends StatelessWidget {
  const ChannelBindHeader({
    super.key,
    required this.title,
    required this.onClose,
  });

  final String title;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return SizedBox(
      height: DwoMetrics.toolsAddDialogHeadHeight,
      child: Row(
        children: [
          Text(title, style: DwoText.tileTitle.copyWith(color: dwo.textPrimary)),
          const Spacer(),
          DwoIconButton(
            icon: FLucideIcons.x,
            variant: DwoIconButtonVariant.ghost,
            size: DwoMetrics.toolsAddDialogClose,
            color: dwo.textSecondary,
            onPressed: onClose,
          ),
        ],
      ),
    );
  }
}

class ChannelBindStepCaption extends StatelessWidget {
  const ChannelBindStepCaption({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: DwoText.bodySmall.copyWith(color: context.dwo.textPrimary),
  );
}

class ChannelBindErrorBox extends StatelessWidget {
  const ChannelBindErrorBox({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: dwo.glassTrack,
        borderRadius: BorderRadius.circular(
          DwoMetrics.toolsAddDialogInputRadius,
        ),
        border: Border.all(color: dwo.menuBorder),
      ),
      child: Text(
        message,
        style: DwoText.bodySmall.copyWith(color: dwo.danger),
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

class ChannelBindBusyRow extends StatelessWidget {
  const ChannelBindBusyRow({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: DwoMetrics.bindDialogStatusGap,
      children: [
        DwoStepSpinner(
          size: DwoMetrics.telegramWizardSpinner,
          color: dwo.accent,
        ),
        Text(
          text,
          style: DwoText.fieldLabel.copyWith(color: dwo.textSecondary),
        ),
      ],
    );
  }
}

class ChannelBindStatusRow extends StatelessWidget {
  const ChannelBindStatusRow({
    super.key,
    required this.color,
    required this.text,
  });

  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: DwoMetrics.bindDialogStatusGap,
      children: [
        Container(
          width: DwoMetrics.bindDialogDot,
          height: DwoMetrics.bindDialogDot,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        Text(
          text,
          style: DwoText.fieldLabel.copyWith(color: dwo.textSecondary),
        ),
      ],
    );
  }
}

/// Fixed-height status slot at the bottom of a wizard step so step height never jumps.
class ChannelBindStatusSlot extends StatelessWidget {
  const ChannelBindStatusSlot({
    super.key,
    required this.busy,
    this.note,
    this.busyLabel,
  });

  final bool busy;
  final String? note;
  final String? busyLabel;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: DwoMetrics.telegramWizardStatusSlot,
    child: busy
        ? ChannelBindBusyRow(text: busyLabel ?? context.tr('正在测试连接…'))
        : note != null
        ? Text(
            note!,
            style: DwoText.bodySmall.copyWith(color: context.dwo.danger),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          )
        : null,
  );
}

/// Copyable `/bind <code>` box shared across WeCom, Telegram, Discord, and Feishu wizards.
class ChannelBindCodeBox extends ConsumerStatefulWidget {
  const ChannelBindCodeBox({super.key, required this.text});

  /// Exact command string displayed and copied (e.g. `/bind DWO-7F3K`).
  final String text;

  @override
  ConsumerState<ChannelBindCodeBox> createState() => _ChannelBindCodeBoxState();
}

class _ChannelBindCodeBoxState extends ConsumerState<ChannelBindCodeBox> {
  bool _copied = false;
  Timer? _reset;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  void _copy() {
    Clipboard.setData(ClipboardData(text: widget.text));
    showDwoToast(context, context.tr('已复制到剪贴板'));
    setState(() => _copied = true);
    _reset?.cancel();
    _reset = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Container(
      height: DwoMetrics.bindDialogCodeHeight,
      padding: DwoMetrics.bindDialogCodePadding,
      decoration: BoxDecoration(
        color: dwo.glassTrack,
        borderRadius: BorderRadius.circular(DwoMetrics.bindDialogCodeRadius),
        border: Border.all(color: dwo.menuBorder),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: DwoMetrics.bindDialogCodeGap,
        children: [
          Text(
            widget.text,
            style: DwoText.bindCode.copyWith(color: dwo.textPrimary),
          ),
          DwoIconButton(
            icon: _copied ? FLucideIcons.check : FLucideIcons.copy,
            variant: DwoIconButtonVariant.ghost,
            size: DwoMetrics.bindDialogCopy,
            color: _copied ? dwo.statusOk : dwo.textSecondary,
            onPressed: _copy,
          ),
        ],
      ),
    );
  }
}

/// Shared final waiting-for-bind-code step used by Telegram/Discord and Feishu wizards.
class ChannelBindWaitingCodeBody extends StatelessWidget {
  const ChannelBindWaitingCodeBody({
    super.key,
    required this.caption,
    required this.bind,
    required this.confirmed,
    required this.instruction,
  });

  final String caption;
  final ChannelBindSession? bind;
  final bool confirmed;
  final String instruction;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final code = bind?.code ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: DwoMetrics.bindDialogFieldGap,
      children: [
        ChannelBindStepCaption(text: caption),
        Visibility(
          visible: !confirmed,
          maintainSize: true,
          maintainAnimation: true,
          maintainState: true,
          child: Text(
            context.tr('绑定码'),
            style: DwoText.fieldLabel.copyWith(color: dwo.textSecondary),
          ),
        ),
        if (confirmed)
          SizedBox(
            height: DwoMetrics.bindDialogCodeHeight,
            child: Center(
              child: Icon(
                FLucideIcons.check,
                size: DwoMetrics.telegramWizardCheck,
                color: dwo.statusOk,
              ),
            ),
          )
        else
          ChannelBindCodeBox(text: '/bind $code'),
        Visibility(
          visible: !confirmed && code.isNotEmpty,
          maintainSize: true,
          maintainAnimation: true,
          maintainState: true,
          child: Text(
            instruction,
            style: DwoText.hint.copyWith(color: dwo.textSecondary),
          ),
        ),
        if (bind?.status == ChannelBindStatus.failed)
          ChannelBindStatusRow(
            color: dwo.danger,
            text: bind?.message ?? context.tr('绑定失败'),
          )
        else if (bind?.status == ChannelBindStatus.expired)
          ChannelBindStatusRow(
            color: dwo.danger,
            text: context.tr('码已过期，正在换新…'),
          )
        else if (confirmed)
          ChannelBindStatusRow(
            color: dwo.accent,
            text: context.tr('绑定成功'),
          )
        else
          ChannelBindStatusRow(
            color: dwo.warning,
            text: context.tr('等待你的消息…'),
          ),
      ],
    );
  }
}
