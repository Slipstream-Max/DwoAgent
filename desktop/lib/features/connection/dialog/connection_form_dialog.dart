import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../l10n/dwo_l10n.dart';

import '../../../design/components/dwo_badge.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_field.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../data/connection_repository.dart';
import '../model/connection_profile.dart';
import '../state/connection_controller.dart';

/// 添加 / 编辑远程连接。
///
/// 设计稿里是两个帧（`Dialog 添加远程连接` / `Dialog 连接配置`），结构完全相同，
/// 只有三处差异：编辑态多一个状态胶囊、token 显示为掩码、Footer 多一个“删除”。
/// 所以这里用同一个组件按 [ConnectionFormMode] 渲染。
enum ConnectionFormMode { create, edit }

class ConnectionFormDialog extends ConsumerStatefulWidget {
  const ConnectionFormDialog({
    super.key,
    required this.mode,
    this.profile,
    this.tokens,
  });

  final ConnectionFormMode mode;
  final ConnectionProfile? profile;
  final ConnectionCredentials? tokens;

  static Future<void> showCreate(BuildContext context) => showDwoDialog<void>(
    context: context,
    builder: (_) => const ConnectionFormDialog(mode: ConnectionFormMode.create),
  );

  static Future<void> showEdit(
    BuildContext context, {
    required ConnectionProfile profile,
    required ConnectionCredentials tokens,
  }) => showDwoDialog<void>(
    context: context,
    builder: (_) => ConnectionFormDialog(
      mode: ConnectionFormMode.edit,
      profile: profile,
      tokens: tokens,
    ),
  );

  @override
  ConsumerState<ConnectionFormDialog> createState() =>
      _ConnectionFormDialogState();
}

class _ConnectionFormDialogState extends ConsumerState<ConnectionFormDialog> {
  late final TextEditingController _name;
  late final TextEditingController _address;
  final _tokenKey = GlobalKey<DwoSecretInputState>();
  late bool _isDefault;

  String? _nameError;
  String? _addressError;
  String? _tokenError;
  bool _testing = false;
  ProbeOutcome? _outcome;

  bool get _isEdit => widget.mode == ConnectionFormMode.edit;

  @override
  void initState() {
    super.initState();
    final profile = widget.profile;
    _name = TextEditingController(text: profile?.name ?? '');
    _address = TextEditingController(text: profile?.address ?? '');
    _isDefault = profile?.isDefault ?? false;
  }

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return DwoDialogShell(
      title: context.tr(_isEdit ? '连接配置' : '添加设备'),
      actions: [
        if (_isEdit)
          DwoButton(
            label: context.tr('删除'),
            icon: FLucideIcons.trash2,
            variant: DwoButtonVariant.danger,
            onPressed:
                ref
                            .watch(connectionControllerProvider)
                            .asData
                            ?.value
                            .activeId ==
                        widget.profile?.id ||
                    ref
                            .watch(connectionControllerProvider)
                            .asData
                            ?.value
                            .pendingId ==
                        widget.profile?.id
                ? null
                : _delete,
          ),
        const Spacer(),
        DwoButton(
          label: context.tr('测试连接'),
          icon: FLucideIcons.zap,
          onPressed: _testing ? null : _test,
        ),
        DwoButton(
          label: context.tr('取消'),
          onPressed: () => Navigator.of(context).pop(),
        ),
        DwoButton(
          label: context.tr(_isEdit ? '保存' : '添加'),
          variant: DwoButtonVariant.primary,
          onPressed: _submit,
        ),
      ],
      children: [
        if (_isEdit || _testing || _outcome != null) _statusPill(),
        DwoField(
          label: context.tr('名称'),
          error: _nameError,
          child: DwoInput(
            controller: _name,
            hint: context.tr('例如：家里台式'),
            textStyle: DwoText.body.copyWith(color: dwo.textPrimary),
          ),
        ),
        DwoField(
          label: context.tr('地址'),
          hint: context.tr('局域网填写 ws://IP:端口；公网填写加密代理提供的 wss://地址。'),
          error: _addressError,
          child: DwoInput(
            controller: _address,
            hint: 'ws://192.168.1.22:7878',
            textStyle: DwoText.monoInput.copyWith(color: dwo.textPrimary),
          ),
        ),
        DwoField(
          label: 'Token',
          isRequired: true,
          error: _tokenError,
          child: DwoSecretInput(
            key: _tokenKey,
            initial: widget.tokens?.token,
            placeholder: context.tr('连接 Token'),
          ),
        ),
      ],
    );
  }

  Widget _statusPill() {
    final dwo = context.dwo;
    final (label, color, background) = switch (this) {
      _ when _testing => (context.tr('测试中…'), dwo.textSecondary, dwo.rowFill),
      _ when _outcome != null && _outcome!.ok => (
        DwoL10n.of(context).testConnected('${_outcome!.latency}'),
        dwo.statusOk,
        dwo.statusPillFill,
      ),
      _ when _outcome != null => (
        DwoL10n.of(context).testFailed(_outcome!.error ?? ''),
        dwo.dangerAction,
        dwo.dangerAction.withValues(alpha: 0.12),
      ),
      _ => (context.tr('未测试'), dwo.textSecondary, dwo.rowFill),
    };

    return DwoStatusPill(label: label, color: color, background: background);
  }

  ConnectionCredentials get _tokens =>
      ConnectionCredentials(token: _tokenKey.currentState?.value);

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _outcome = null;
    });
    final tokens = _tokens;
    final result = await ref
        .read(connectionProbeProvider)
        .probe(
          profile:
              widget.profile ??
              ConnectionProfile(id: 'draft', name: _name.text.trim()),
          address: _address.text.trim(),
          token: tokens.token,
        );
    if (!mounted) return;
    setState(() {
      _testing = false;
      _outcome = ProbeOutcome(
        ok: result.ok,
        latency: result.latency == null
            ? null
            : '${result.latency!.inMilliseconds}ms',
        error: result.error,
      );
    });
  }

  Future<void> _submit() async {
    final name = _name.text.trim();
    final address = _address.text.trim();
    final tokens = _tokens;
    final addressError = _validateAddress(address);

    setState(() {
      _nameError = name.isEmpty ? DwoL10n.translate('名称不能为空') : null;
      _addressError = addressError;
      _tokenError = tokens.isComplete ? null : DwoL10n.translate('请填写 Token');
    });
    if (_nameError != null || addressError != null || _tokenError != null) {
      return;
    }

    final controller = ref.read(connectionControllerProvider.notifier);
    if (_isEdit) {
      await controller.updateConnection(
        id: widget.profile!.id,
        name: name,
        address: address,
        tokens: tokens,
        isDefault: _isDefault,
      );
    } else {
      await controller.addConnection(
        name: name,
        address: address,
        tokens: tokens,
        makeDefault: _isDefault,
      );
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _delete() async {
    await ref
        .read(connectionControllerProvider.notifier)
        .removeConnection(widget.profile!.id);
    if (mounted) Navigator.of(context).pop();
  }

  /// 只接受 WebSocket base 地址，管理和聊天复用此连接。
  static String? _validateAddress(String address) {
    if (address.isEmpty) return DwoL10n.translate('地址不能为空');
    final uri = Uri.tryParse(address);
    if (uri == null || uri.host.isEmpty) {
      return DwoL10n.translate('地址形如 ws://192.168.1.22:7878');
    }
    if (uri.scheme != 'ws' && uri.scheme != 'wss') {
      return DwoL10n.translate('协议只支持 ws:// 或 wss://');
    }
    if ((uri.hasPort && (uri.port < 1 || uri.port > 65535)) ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      return DwoL10n.translate('请填写有效的主机和端口，Token 在下方单独填写');
    }
    if (uri.path.isNotEmpty && uri.path != '/') {
      return DwoL10n.translate('只填到端口，无需添加路径');
    }
    return null;
  }
}

/// 测试结果（UI 只需要展示用的字符串）。
class ProbeOutcome {
  const ProbeOutcome({required this.ok, this.latency, this.error});

  final bool ok;
  final String? latency;
  final String? error;
}

/// Token 输入框。
///
/// 就是一个标准密码框：
///
/// - 控制器里存**真实 token**，密文只是渲染（`obscureText`），
///   密文态每个字符渲染成一个圆点，点数与真实长度一一对应；
/// - 输入 / 删除 / 光标 / 选区 / 粘贴全部作用在真实值上，不需要另存一份镜像值，
///   所以不会出现"输入被吞"或"点数跟长度对不上"；
/// - 眼睛只切显示，切来切去不改值；复制拿到的永远是真实值。
class DwoSecretInput extends StatefulWidget {
  const DwoSecretInput({super.key, this.initial, this.placeholder});

  final String? initial;
  final String? placeholder;

  @override
  State<DwoSecretInput> createState() => DwoSecretInputState();
}

class DwoSecretInputState extends State<DwoSecretInput> {
  late final TextEditingController _controller;
  bool _revealed = false;

  /// 真实 token。
  String get value => _controller.text;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initial ?? '');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _toggleReveal() {
    setState(() => _revealed = !_revealed);
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return DwoInput(
      controller: _controller,
      // 密文态就是标准密码框：一个字符一个点（Flutter 的 obscuringCharacter
      // 默认就是 '•'）。控制器里始终是真实值，所以一切编辑都落在真值上。
      obscureText: !_revealed,
      hint: widget.placeholder,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      textStyle: DwoText.monoToken.copyWith(color: dwo.textPrimary),
      actions: [
        DwoInputAction(
          icon: _revealed ? FLucideIcons.eyeOff : FLucideIcons.eye,
          onPressed: _toggleReveal,
        ),
        DwoInputAction(
          icon: FLucideIcons.copy,
          // 尾部按钮是显式动作，密文/明文都给真值。
          // （系统复制那条路径归 Flutter 管：EditableTextState.copySelection
          // 在 obscureText 时直接 return，不会写剪贴板。）
          onPressed: () => copyToClipboard(value),
        ),
      ],
    );
  }
}
