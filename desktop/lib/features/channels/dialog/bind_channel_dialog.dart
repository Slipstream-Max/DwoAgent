import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog_shell.dart';
import '../../../design/components/dwo_field.dart';
import '../../../design/components/dwo_qr_code.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/components/dwo_step_spinner.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/channel_models.dart';
import '../state/channels_controller.dart';
import 'channel_bind_widgets.dart';

/// QR-code bind dialog for Weixin, QQ, and WeCom.
class ChannelBindDialog extends ConsumerStatefulWidget {
  const ChannelBindDialog({
    super.key,
    required this.kind,
    required this.onClose,
  });

  final ChannelKind kind;
  final VoidCallback onClose;

  @override
  ConsumerState<ChannelBindDialog> createState() => _ChannelBindDialogState();
}

class _ChannelBindDialogState extends ConsumerState<ChannelBindDialog> {
  late final ChannelsController _channels;

  @override
  void initState() {
    super.initState();
    _channels = ref.read(channelsControllerProvider.notifier);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _channels.beginBind(widget.kind);
    });
  }

  @override
  void dispose() {
    // Stops local polling and sends `channel.bind.cancel` without mutating
    // Riverpod state during widget disposal; `_close()` handles explicit cancel.
    _channels.stopBindPolling();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final state = ref.watch(channelsControllerProvider);
    final kind = widget.kind;
    final bind = state.bind?.kind == kind ? state.bind : null;
    final code = bind?.code ?? '';
    final l10n = DwoL10n.of(context);
    final channelName = l10n.t(kind.label);
    final confirmed = bind?.status == ChannelBindStatus.confirmed;

    return ShellDialogPanel(
      width: DwoMetrics.bindDialogWidthQr,
      padding: DwoMetrics.toolsAddDialogPadding,
      gap: DwoMetrics.toolsAddDialogGap,
      children: [
        ChannelBindHeader(
          title: l10n.isEnglish
              ? 'Bind $channelName'
              : '绑定${_spaceBefore(kind)}${kind.label}',
          onClose: _close,
        ),
        Column(
          spacing: DwoMetrics.bindDialogQrGap,
          children: [
            _QrTile(bind: bind),
            Visibility(
              visible: !confirmed,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              child: Text(
                l10n.isEnglish
                    ? 'Scan the QR code with $channelName to bind.'
                    : '使用${kind.label}扫描二维码完成绑定。',
                style: DwoText.hint.copyWith(color: dwo.textSecondary),
              ),
            ),
            if (kind == ChannelKind.wecom &&
                code.isNotEmpty &&
                !confirmed) ...[
              Text(
                context.tr('扫码授权后，在企业微信私聊机器人并发送配对码。'),
                textAlign: TextAlign.center,
                style: DwoText.hint.copyWith(color: dwo.textSecondary),
              ),
              ChannelBindCodeBox(text: '/bind $code'),
            ],
            _QrStatusRow(bind: bind),
          ],
        ),
        if (bind?.status == ChannelBindStatus.needVerifyCode)
          _VerifyCodeRow(onSubmit: _channels.submitVerifyCode),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            DwoButton(
              label: context.tr(confirmed ? '完成' : '取消'),
              variant: DwoButtonVariant.glass,
              size: DwoButtonSize.regular,
              onPressed: _close,
            ),
          ],
        ),
      ],
    );
  }

  void _close() {
    _channels.cancelBind();
    widget.onClose();
  }
}

String _spaceBefore(ChannelKind kind) =>
    kind == ChannelKind.weixin ||
        kind == ChannelKind.feishu ||
        kind == ChannelKind.wecom
    ? ''
    : ' ';

class _QrTile extends StatelessWidget {
  const _QrTile({required this.bind});

  final ChannelBindSession? bind;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final status = bind?.status;
    final data = bind?.qrcode;

    if (status == ChannelBindStatus.confirmed) {
      return SizedBox(
        width: DwoMetrics.bindDialogQr,
        height: DwoMetrics.bindDialogQr,
        child: Center(
          child: Icon(
            FLucideIcons.check,
            size: DwoMetrics.bindDialogCheck,
            color: dwo.statusOk,
          ),
        ),
      );
    }

    final Widget content;
    if (status == ChannelBindStatus.failed ||
        status == ChannelBindStatus.expired) {
      content = Icon(
        FLucideIcons.x,
        size: DwoMetrics.bindDialogDead,
        color: dwo.danger,
      );
    } else if (data == null || data.isEmpty) {
      content = DwoStepSpinner(
        size: DwoMetrics.bindDialogSpinner,
        color: dwo.accent,
      );
    } else {
      content = DwoQrCode(
        data: data,
        color: dwo.textPrimary,
        size: DwoMetrics.bindDialogQrImage,
      );
    }

    return Container(
      width: DwoMetrics.bindDialogQr,
      height: DwoMetrics.bindDialogQr,
      decoration: BoxDecoration(
        color: dwo.glassTrack,
        borderRadius: BorderRadius.circular(DwoMetrics.bindDialogQrRadius),
        border: Border.all(color: dwo.menuBorder),
      ),
      child: Center(child: content),
    );
  }
}

class _QrStatusRow extends StatelessWidget {
  const _QrStatusRow({required this.bind});

  final ChannelBindSession? bind;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final (color, text) = switch (bind?.status) {
      null => (dwo.textSecondary, '正在生成二维码…'),
      ChannelBindStatus.waiting => (dwo.warning, '等待扫描…'),
      ChannelBindStatus.scanned => (dwo.warning, '已扫码，等待确认…'),
      ChannelBindStatus.needVerifyCode => (dwo.warning, '需要验证码，按手机上的提示填'),
      ChannelBindStatus.confirmed => (dwo.accent, '绑定成功'),
      ChannelBindStatus.expired => (dwo.danger, '已过期，关掉重开一个'),
      ChannelBindStatus.failed => (
        dwo.danger,
        bind?.message?.isNotEmpty == true ? bind!.message! : '绑定失败',
      ),
    };
    return ChannelBindStatusRow(color: color, text: context.tr(text));
  }
}

class _VerifyCodeRow extends ConsumerStatefulWidget {
  const _VerifyCodeRow({required this.onSubmit});

  final ValueChanged<String> onSubmit;

  @override
  ConsumerState<_VerifyCodeRow> createState() => _VerifyCodeRowState();
}

class _VerifyCodeRowState extends ConsumerState<_VerifyCodeRow> {
  String _value = '';

  @override
  Widget build(BuildContext context) {
    return Row(
      spacing: DwoMetrics.bindDialogFieldGap,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: DwoField(
            label: context.tr('验证码'),
            child: SizedBox(
              width: DwoMetrics.editorInputWidth,
              child: TextField(
                contextMenuBuilder: dwoEditableContextMenu,
                style: DwoText.rowValue.copyWith(
                  color: context.dwo.textPrimary,
                ),
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  hintText: context.tr('手机微信上显示的那串'),
                ),
                onChanged: (value) => _value = value,
              ),
            ),
          ),
        ),
        DwoButton(
          label: context.tr('提交'),
          variant: DwoButtonVariant.glass,
          size: DwoButtonSize.regular,
          onPressed: () => widget.onSubmit(_value.trim()),
        ),
      ],
    );
  }
}
