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

/// Three-step bind wizard for Telegram and Discord bots.
class TelegramBindDialog extends ConsumerStatefulWidget {
  const TelegramBindDialog({
    super.key,
    required this.kind,
    required this.onClose,
  });

  final ChannelKind kind;
  final VoidCallback onClose;

  @override
  ConsumerState<TelegramBindDialog> createState() => _TelegramBindDialogState();
}

enum _WizardStep { checking, token, proxy, waiting }

const telegramTokenMissingMarker = channelCredentialsMissingMarker;

class _TelegramBindDialogState extends ConsumerState<TelegramBindDialog> {
  bool get _discord => widget.kind == ChannelKind.discord;

  late final ChannelsController _channels;
  final _token = TextEditingController();
  final _proxy = TextEditingController();
  _WizardStep _step = _WizardStep.checking;
  String? _note;
  String? _error;
  bool _busy = false;
  int _flow = 0;

  @override
  void initState() {
    super.initState();
    _channels = ref.read(channelsControllerProvider.notifier);
    _proxy.text = _entry()?.config.proxyFor(widget.kind) ?? '';
    if (_entry()?.accounts.isNotEmpty == true) {
      _step = _WizardStep.token;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_probe());
      });
    }
  }

  ChannelEntry? _entry() => ref
      .read(channelsControllerProvider)
      .entries
      .where((entry) => entry.kind == widget.kind)
      .firstOrNull;

  @override
  void dispose() {
    _channels.stopBindPolling();
    _token.dispose();
    _proxy.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(channelsControllerProvider);
    if (widget.kind != ChannelKind.telegram && !_discord) {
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

    return ShellDialogPanel(
      width: DwoMetrics.telegramWizardWidth,
      padding: DwoMetrics.toolsAddDialogPadding,
      gap: DwoMetrics.toolsAddDialogGap,
      children: [
        ChannelBindHeader(
          title: context.tr(_discord ? '绑定 Discord' : '绑定 Telegram'),
          onClose: _close,
        ),
        SizedBox(
          height: DwoMetrics.telegramWizardContentHeight,
          child: switch (_step) {
            _WizardStep.checking => Center(
              child: ChannelBindBusyRow(text: context.tr('正在检查连接…')),
            ),
            _WizardStep.token => _tokenStep(context),
            _WizardStep.proxy => _proxyStep(context),
            _WizardStep.waiting => ChannelBindWaitingCodeBody(
              caption: context.tr('第 3 步 · 发消息完成绑定'),
              bind: bind,
              confirmed: confirmed,
              instruction: _waitingInstruction(context, bind),
            ),
          },
        ),
        _footer(context, confirmed),
      ],
    );
  }

  String _waitingInstruction(BuildContext context, ChannelBindSession? bind) {
    final code = bind?.code ?? '';
    final isEnglish = DwoL10n.of(context).isEnglish;
    if (_discord) {
      return isEnglish
          ? 'In Discord, privately message ${bind?.botUsername ?? 'your bot'}: /bind $code'
          : '在 Discord 私聊 ${bind?.botUsername ?? '你的机器人'}，发送 /bind $code';
    }
    final bot = bind?.botUsername ?? 'dwo_agent_bot';
    return isEnglish
        ? 'In Telegram, send /bind $code to @$bot'
        : '在 Telegram 中向 @$bot 发送 /bind $code';
  }

  Widget _tokenStep(BuildContext context) {
    final dwo = context.dwo;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: DwoMetrics.telegramWizardStepGap,
      children: [
        ChannelBindStepCaption(text: context.tr('第 1 步 · 创建机器人')),
        if (_discord)
          Text(
            context.tr('在 Discord 开发者门户创建应用，复制 Bot Token，并把 Bot 加到你可管理的服务器。'),
            style: DwoText.bodySmall.copyWith(
              color: dwo.textSecondary,
              height: 1.7,
            ),
          )
        else
          Text.rich(
            TextSpan(
              style: DwoText.bodySmall.copyWith(
                color: dwo.textSecondary,
                height: 1.7,
              ),
              children: [
                TextSpan(text: context.tr('1. 打开 Telegram，找 ')),
                TextSpan(
                  text: '@BotFather',
                  style: TextStyle(color: dwo.accent),
                ),
                TextSpan(text: context.tr('（链接：')),
                TextSpan(
                  text: 'https://t.me/BotFather',
                  style: TextStyle(color: dwo.accent),
                ),
                TextSpan(
                  text: context.tr('）\n2. 发 /start 开始，再发 /newbot 按提示建机器人\n'),
                ),
                TextSpan(
                  text: context.tr('3. 复制它最后发来的 Bot Token（形如 123456789:AA…）'),
                ),
              ],
            ),
          ),
        ShellDialogField(
          label: 'Bot Token',
          labelStyle: DwoText.fieldLabel,
          gap: DwoMetrics.bindDialogFieldGap,
          child: ShellDialogInput(
            controller: _token,
            obscureText: true,
            hint: context.tr(
              _discord ? '粘贴 Discord Bot Token' : '粘贴 @BotFather 给的 token',
            ),
            textStyle: DwoText.monoSmall,
            radius: DwoMetrics.toolsAddDialogInputRadius,
            onSubmitted: (_) => _saveToken(),
          ),
        ),
        ChannelBindStatusSlot(busy: _busy, note: _note),
      ],
    );
  }

  Widget _proxyStep(BuildContext context) {
    final dwo = context.dwo;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: DwoMetrics.telegramWizardStepGap,
      children: [
        ChannelBindStepCaption(text: context.tr('第 2 步 · 连接测试')),
        if (_error != null) ChannelBindErrorBox(message: _error!),
        ShellDialogField(
          label: context.tr('代理'),
          labelStyle: DwoText.fieldLabel,
          gap: DwoMetrics.bindDialogFieldGap,
          child: ShellDialogInput(
            controller: _proxy,
            hint: 'http://127.0.0.1:7897',
            textStyle: DwoText.monoSmall,
            radius: DwoMetrics.toolsAddDialogInputRadius,
            onSubmitted: (_) => _testProxy(),
          ),
        ),
        Text(
          context.tr('直连不通时填代理软件里的 HTTP 代理地址；留空 = 直连。'),
          style: DwoText.hint.copyWith(color: dwo.textSecondary),
        ),
        ChannelBindStatusSlot(busy: _busy, note: _note),
      ],
    );
  }

  Widget _footer(BuildContext context, bool confirmed) {
    final primary = switch (_step) {
      _WizardStep.token => DwoButton(
        label: context.tr('保存并测试连接'),
        variant: DwoButtonVariant.primary,
        size: DwoButtonSize.regular,
        onPressed: _busy ? null : _saveToken,
      ),
      _WizardStep.proxy => DwoButton(
        label: context.tr('测试连接'),
        variant: DwoButtonVariant.primary,
        size: DwoButtonSize.regular,
        onPressed: _busy ? null : _testProxy,
      ),
      _ => null,
    };
    return Row(
      spacing: DwoMetrics.telegramWizardButtonGap,
      children: [
        if (_step == _WizardStep.proxy)
          DwoButton(
            label: context.tr('重填 Token'),
            variant: DwoButtonVariant.glass,
            size: DwoButtonSize.regular,
            onPressed: _busy
                ? null
                : () => setState(() {
                    _step = _WizardStep.token;
                    _note = null;
                  }),
          ),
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

  void _settle(bool ok) {
    if (ok) {
      setState(() {
        _busy = false;
        _step = _WizardStep.waiting;
        _error = null;
      });
      return;
    }
    final message =
        ref.read(channelsControllerProvider).bind?.message ??
        context.tr('连接失败，再试一次');
    setState(() {
      _busy = false;
      if (message.contains(telegramTokenMissingMarker)) {
        _step = _WizardStep.token;
        _error = null;
      } else {
        _step = _WizardStep.proxy;
        _error = message;
      }
    });
  }

  Future<void> _saveToken() async {
    if (_busy) return;
    final token = _token.text.trim();
    if (token.isEmpty) {
      setState(
        () => _note = context.tr(
          _discord ? '请先粘贴 Discord Bot Token' : '先把 @BotFather 给的 token 粘进来',
        ),
      );
      return;
    }
    final flow = ++_flow;
    setState(() {
      _busy = true;
      _note = null;
      _error = null;
    });
    final saved = await _channels.saveToken(widget.kind, token);
    if (!mounted || flow != _flow) return;
    if (!saved) {
      setState(() {
        _busy = false;
        _note = context.tr('Token 保存失败，再试一次');
      });
      return;
    }
    final ok = await _channels.beginBind(widget.kind);
    if (!mounted || flow != _flow) return;
    _settle(ok);
  }

  Future<void> _testProxy() async {
    if (_busy) return;
    final flow = ++_flow;
    setState(() {
      _busy = true;
      _note = null;
    });
    final base = _entry()?.config ?? const ChannelConfig();
    final proxy = _proxy.text.trim();
    final saved = await _channels.saveConfig(
      widget.kind,
      base.withProxy(widget.kind, proxy),
    );
    if (!mounted || flow != _flow) return;
    if (!saved) {
      setState(() {
        _busy = false;
        _note = context.tr('代理保存失败，再试一次');
      });
      return;
    }
    final ok = await _channels.beginBind(widget.kind);
    if (!mounted || flow != _flow) return;
    _settle(ok);
  }

  void _close() {
    _flow++;
    _channels.cancelBind();
    widget.onClose();
  }
}
