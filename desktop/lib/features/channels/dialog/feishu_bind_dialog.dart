import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog_shell.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/channel_models.dart';
import '../state/channels_controller.dart';
import 'channel_bind_widgets.dart';

/// Two-step bind wizard for Feishu enterprise bot applications.
class FeishuBindDialog extends ConsumerStatefulWidget {
  const FeishuBindDialog({
    super.key,
    required this.kind,
    required this.onClose,
  });

  final ChannelKind kind;
  final VoidCallback onClose;

  @override
  ConsumerState<FeishuBindDialog> createState() => _FeishuBindDialogState();
}

enum _WizardStep { checking, credentials, waiting }

const feishuCredentialsMissingMarker = channelCredentialsMissingMarker;

class _FeishuBindDialogState extends ConsumerState<FeishuBindDialog> {
  late final ChannelsController _channels;
  final _appId = TextEditingController();
  final _appSecret = TextEditingController();
  _WizardStep _step = _WizardStep.checking;
  String? _note;
  String? _error;
  bool _busy = false;
  int _flow = 0;

  @override
  void initState() {
    super.initState();
    _channels = ref.read(channelsControllerProvider.notifier);
    if (ref
        .read(channelsControllerProvider)
        .entries
        .any(
          (entry) => entry.kind == widget.kind && entry.accounts.isNotEmpty,
        )) {
      _step = _WizardStep.credentials;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_probe());
      });
    }
  }

  @override
  void dispose() {
    _channels.stopBindPolling();
    _appId.dispose();
    _appSecret.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(channelsControllerProvider);
    if (widget.kind != ChannelKind.feishu) {
      return const SizedBox.shrink();
    }
    ref.listen(channelsControllerProvider, (_, next) {
      final bind = next.bind;
      if (bind == null || bind.kind != widget.kind) return;
      if (bind.status == ChannelBindStatus.expired &&
          _step == _WizardStep.waiting &&
          !_busy) {
        unawaited(_refreshCode());
      }
    });

    final bind = state.bind?.kind == widget.kind ? state.bind : null;
    final confirmed = bind?.status == ChannelBindStatus.confirmed;
    final code = bind?.code ?? '';

    return ShellDialogPanel(
      width: DwoMetrics.telegramWizardWidth,
      padding: DwoMetrics.toolsAddDialogPadding,
      gap: DwoMetrics.toolsAddDialogGap,
      children: [
        ChannelBindHeader(title: context.tr('绑定飞书'), onClose: _close),
        SizedBox(
          height: DwoMetrics.feishuWizardContentHeight,
          child: switch (_step) {
            _WizardStep.checking => Center(
              child: ChannelBindBusyRow(text: context.tr('正在检查连接…')),
            ),
            _WizardStep.credentials => _credentialsStep(context),
            _WizardStep.waiting => ChannelBindWaitingCodeBody(
              caption: context.tr('第 2 步 · 发消息完成绑定'),
              bind: bind,
              confirmed: confirmed,
              instruction: DwoL10n.of(context).isEnglish
                  ? 'Send /bind $code to the bot in Feishu'
                  : '在飞书客户端里向机器人发送 /bind $code',
            ),
          },
        ),
        _footer(context, confirmed),
      ],
    );
  }

  Widget _credentialsStep(BuildContext context) {
    final dwo = context.dwo;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: DwoMetrics.telegramWizardStepGap,
      children: [
        ChannelBindStepCaption(text: context.tr('第 1 步 · 应用凭据')),
        Text.rich(
          TextSpan(
            style: DwoText.bodySmall.copyWith(
              color: dwo.textSecondary,
              height: 1.7,
            ),
            children: [
              TextSpan(text: context.tr('在开发者后台 ')),
              TextSpan(
                text: 'open.feishu.cn',
                style: TextStyle(color: dwo.accent),
              ),
              TextSpan(
                text:
                    context.tr(' 建好企业自建应用、启用机器人并订阅长连接事件，') +
                    context.tr('把它的 App ID / App Secret 填进来 —— 保存后会当场测一次连接。'),
              ),
            ],
          ),
        ),
        if (_error != null) ChannelBindErrorBox(message: _error!),
        ShellDialogField(
          label: 'App ID',
          labelStyle: DwoText.fieldLabel,
          gap: DwoMetrics.bindDialogFieldGap,
          child: ShellDialogInput(
            controller: _appId,
            hint: 'cli_xxxxxxxxxxxxxxxx',
            textStyle: DwoText.monoSmall,
            radius: DwoMetrics.toolsAddDialogInputRadius,
            onSubmitted: (_) => _saveCredentials(),
          ),
        ),
        ShellDialogField(
          label: 'App Secret',
          labelStyle: DwoText.fieldLabel,
          gap: DwoMetrics.bindDialogFieldGap,
          child: ShellDialogInput(
            controller: _appSecret,
            obscureText: true,
            hint: context.tr('应用后台里的 App Secret'),
            textStyle: DwoText.monoSmall,
            radius: DwoMetrics.toolsAddDialogInputRadius,
            onSubmitted: (_) => _saveCredentials(),
          ),
        ),
        ChannelBindStatusSlot(busy: _busy, note: _note),
      ],
    );
  }

  Widget _footer(BuildContext context, bool confirmed) {
    final primary = switch (_step) {
      _WizardStep.credentials => DwoButton(
        label: context.tr('保存并测试连接'),
        variant: DwoButtonVariant.primary,
        size: DwoButtonSize.regular,
        onPressed: _busy ? null : _saveCredentials,
      ),
      _ => null,
    };
    return Row(
      spacing: DwoMetrics.telegramWizardButtonGap,
      children: [
        const Spacer(),
        DwoButton(
          label: context.tr(confirmed ? '完成' : '取消'),
          variant: DwoButtonVariant.glass,
          size: DwoButtonSize.regular,
          onPressed: _close,
        ),
        ?primary,
      ],
    );
  }

  Future<void> _probe() async {
    if (_busy) return;
    final flow = ++_flow;
    setState(() {
      _busy = true;
      _note = null;
      _error = null;
    });
    final ok = await _channels.beginBind(widget.kind);
    if (!mounted || flow != _flow) return;
    _settle(ok);
  }

  Future<void> _refreshCode() async {
    if (_busy) return;
    final flow = ++_flow;
    setState(() => _busy = true);
    final ok = await _channels.beginBind(widget.kind);
    if (!mounted || flow != _flow) return;
    _settle(ok);
  }

  Future<void> _saveCredentials() async {
    if (_busy) return;
    final appId = _appId.text.trim();
    final appSecret = _appSecret.text.trim();
    if (appId.isEmpty || appSecret.isEmpty) {
      setState(() => _note = context.tr('把 App ID / App Secret 都填上'));
      return;
    }
    final flow = ++_flow;
    setState(() {
      _busy = true;
      _note = null;
      _error = null;
    });
    final saved = await _channels.saveFeishuCredentials(appId, appSecret);
    if (!mounted || flow != _flow) return;
    if (!saved) {
      setState(() {
        _busy = false;
        _note = context.tr('凭据保存失败，再试一次');
      });
      return;
    }
    final ok = await _channels.beginBind(widget.kind);
    if (!mounted || flow != _flow) return;
    _settle(ok);
  }

  void _settle(bool ok) {
    if (ok) {
      setState(() {
        _busy = false;
        _step = _WizardStep.waiting;
        _note = null;
        _error = null;
      });
      return;
    }
    final message =
        ref.read(channelsControllerProvider).bind?.message ??
        context.tr('连接失败，再试一次');
    setState(() {
      _busy = false;
      _step = _WizardStep.credentials;
      _error = message.contains(feishuCredentialsMissingMarker)
          ? null
          : message;
    });
  }

  void _close() {
    _flow++;
    _channels.cancelBind();
    widget.onClose();
  }
}
