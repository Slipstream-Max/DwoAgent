import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_field.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../settings/state/management_state.dart';
import '../model/channel_models.dart';
import '../state/channels_controller.dart';

class ChannelAccountNameDialog extends ConsumerStatefulWidget {
  const ChannelAccountNameDialog({
    super.key,
    required this.kind,
    required this.account,
  });

  final ChannelKind kind;
  final ChannelAccount account;

  @override
  ConsumerState<ChannelAccountNameDialog> createState() =>
      _ChannelAccountNameDialogState();
}

class _ChannelAccountNameDialogState
    extends ConsumerState<ChannelAccountNameDialog> {
  late final _name = TextEditingController(
    text: widget.account.displayName ?? '',
  );
  final _focus = FocusNode();
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final name = _name.text.trim();
    if (name.runes.length > 64 ||
        name.contains(RegExp(r'[\x00-\x1F\x7F-\x9F]'))) {
      setState(() => _error = '备注最多 64 个字符，不能包含换行或控制字符。');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final saved = await ref
        .read(channelsControllerProvider.notifier)
        .renameAccount(widget.kind, widget.account.id, name);
    if (!mounted) return;
    if (saved) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _saving = false;
        _error =
            ref.read(managementStatusProvider('channels')).error ?? '保存失败，请重试';
      });
    }
  }

  @override
  Widget build(BuildContext context) => DwoFormDialog(
    title: context.tr('账号备注'),
    width: 480,
    onClose: _saving ? null : () => Navigator.of(context).pop(),
    actions: [
      const Spacer(),
      DwoButton(
        label: context.tr('取消'),
        variant: DwoButtonVariant.secondary,
        onPressed: _saving ? null : () => Navigator.of(context).pop(),
      ),
      DwoButton(
        label: context.tr(_saving ? '保存中…' : '保存'),
        variant: DwoButtonVariant.primary,
        onPressed: _saving ? null : _save,
      ),
    ],
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DwoField(
          label: context.tr('备注名'),
          hint: context.tr('留空显示原始账号 ID；最多 64 个字符。'),
          error: _error == null ? null : context.tr(_error!),
          child: DwoInput(
            controller: _name,
            focusNode: _focus,
            readOnly: _saving,
            hint: context.tr('例如：我的微信、工作号'),
            onSubmitted: (_) => _save(),
          ),
        ),
        const SizedBox(height: 16),
        SelectableText(
          contextMenuBuilder: dwoEditableContextMenu,
          widget.account.userId,
          style: DwoText.taskMeta.copyWith(color: context.dwo.textSecondary),
        ),
        const SizedBox(height: 8),
        Text(
          context.tr('分不清账号？在对应聊天中发送 /name 备注名，列表会自动更新。'),
          style: DwoText.hint.copyWith(color: context.dwo.textSecondary),
        ),
      ],
    ),
  );
}
