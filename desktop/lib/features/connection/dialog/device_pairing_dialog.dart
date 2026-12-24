import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_field.dart';
import '../../../design/components/dwo_qr_code.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../data/device_pairing.dart';
import '../data/pairing_handshake.dart';
import '../state/connection_controller.dart';

enum PairingEntry { choose, invite, receive }

void showDevicePairing(
  BuildContext context, {
  PairingEntry entry = PairingEntry.choose,
}) => showDwoDialog<void>(
  context: context,
  builder: (_) => Material(
    type: MaterialType.transparency,
    child: _DevicePairingDialog(entry: entry),
  ),
);

enum _Step { choose, invite, receive, waiting, success }

class _DevicePairingDialog extends ConsumerStatefulWidget {
  const _DevicePairingDialog({required this.entry});

  final PairingEntry entry;

  @override
  ConsumerState<_DevicePairingDialog> createState() =>
      _DevicePairingDialogState();
}

class _DevicePairingDialogState extends ConsumerState<_DevicePairingDialog> {
  final _input = TextEditingController();
  final _qr = GlobalKey();
  _Step _step = _Step.choose;
  Timer? _clock;
  DeviceInvite? _invite;
  DeviceInvite? _fileInvite;
  String? _filename;
  String? _error;
  bool _busy = false;
  bool _copied = false;
  bool _saved = false;
  bool _saving = false;
  PairingHandshakeSession? _handshake;

  @override
  void initState() {
    super.initState();
    if (widget.entry == PairingEntry.receive) _step = _Step.receive;
    if (widget.entry == PairingEntry.invite) unawaited(_generate());
  }

  @override
  void dispose() {
    _clock?.cancel();
    _handshake?.cancel();
    _input.dispose();
    super.dispose();
  }

  void _open(_Step step) => setState(() {
    _step = step;
    _error = null;
  });

  Future<void> _generate() async {
    setState(() {
      _step = _Step.invite;
      _invite = null;
      _busy = true;
      _error = null;
      _copied = false;
      _saved = false;
    });
    _clock?.cancel();
    try {
      final host = await ref.read(localDeviceConnectionProvider.future);
      if (host == null || !host.supports('device.invite.add')) {
        if (mounted) setState(() => _error = '请先启动或更新本机后端。');
        return;
      }
      final status = await host.rpc.websocketGet();
      final lan = status['enabled'] == true && status['mode'] == 'lan';
      final public = (status['public'] as Map?)?['enabled'] == true;
      if (!lan && !public) {
        if (mounted) setState(() => _error = '请先在「允许其他设备访问本机」中开启局域网直连或跨网络连接。');
        return;
      }
      final publicList = (status['publicEndpoints'] as List?) ?? const [];
      if (!lan && status['publicEndpoint'] == null && publicList.isEmpty) {
        if (mounted) setState(() => _error = '外网连接正在准备，请稍后重试。');
        return;
      }
      final invite = await createDeviceInvite(host.rpc);
      if (!mounted) return;
      setState(() => _invite = invite);
      _clock = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted || _step != _Step.invite) {
          timer.cancel();
          return;
        }
        setState(() {});
        if (!invite.expires.isAfter(DateTime.now())) timer.cancel();
      });
    } catch (_) {
      if (mounted) setState(() => _error = '无法生成邀请，请检查本机连接设置后重试。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _setLink(String value) => setState(() {
    _filename = null;
    _fileInvite = null;
    _error = null;
  });

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final text = data?.text?.trim();
    if (text == null || text.isEmpty) {
      setState(() => _error = '剪贴板里没有邀请链接。');
      return;
    }
    _input.text = text;
    _setLink(text);
  }

  Future<void> _pick() async {
    setState(() => _busy = true);
    try {
      final result = await pickDeviceInviteImage();
      if (!mounted) return;
      switch (result) {
        case GalleryInviteCancelled():
          return;
        case GalleryInviteDecoded(:final invite, :final filename):
          setState(() {
            _input.clear();
            _fileInvite = invite;
            _filename = filename;
            _error = null;
          });
        case GalleryInviteInvalid():
          setState(() {
            _input.clear();
            _fileInvite = null;
            _filename = null;
            _error = '这张图片里没有可用的 Dwo 邀请。';
          });
        case GalleryInviteReadError():
          setState(() => _error = '无法读取这张图片，请重新选择。');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveImage() async {
    final object = _qr.currentContext?.findRenderObject();
    if (object is! RenderRepaintBoundary) return;
    setState(() => _saving = true);
    try {
      final image = await object.toImage(pixelRatio: 4);
      final ByteData? data;
      try {
        data = await image.toByteData(format: ui.ImageByteFormat.png);
      } finally {
        image.dispose();
      }
      if (data == null) throw StateError('PNG encoding failed');
      final location = await getSaveLocation(
        suggestedName: 'Dwo-pairing.png',
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'PNG',
            extensions: ['png'],
            uniformTypeIdentifiers: ['public.png'],
          ),
        ],
      );
      if (location == null) return;
      await File(location.path)
          .writeAsBytes(data.buffer.asUint8List(), flush: true);
      if (mounted) setState(() => _saved = true);
    } catch (_) {
      if (mounted) setState(() => _error = '图片保存失败，请重试。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _request() async {
    if (_busy) return;
    final invite = _fileInvite ?? DeviceInvite.parse(_input.text);
    if (invite == null) {
      setState(() => _error = '请输入有效的 Dwo 邀请链接。');
      return;
    }
    if (!invite.expires.isAfter(DateTime.now())) {
      setState(() => _error = '邀请已失效，请让主机重新生成。');
      return;
    }
    setState(() {
      _busy = true;
      _step = _Step.waiting;
      _error = null;
      _invite = invite;
    });
    final session = PairingHandshakeSession();
    _handshake = session;
    try {
      final outcome = await session.run(invite);
      if (!mounted) return;
      switch (outcome) {
        case PairingHandshakeAccepted(:final token):
          await ref
              .read(connectionControllerProvider.notifier)
              .savePairedConnection(
                hostId: invite.hostId,
                name: invite.name,
                routes: invite.routes,
                token: token,
                lanPin: invite.lanPin,
              );
          if (mounted) _open(_Step.success);
        case PairingHandshakeDeclined():
          setState(() {
            _step = _Step.receive;
            _error = '主机拒绝了配对，请获取新的邀请。';
          });
        case PairingHandshakeExpired():
          setState(() {
            _step = _Step.receive;
            _error = '邀请已失效，请让主机重新生成。';
          });
        case PairingHandshakeFailed():
          setState(() {
            _step = _Step.receive;
            _error = '配对未完成，请检查主机连接后重试。';
          });
        case PairingHandshakeCancelled():
          break;
      }
    } finally {
      if (identical(_handshake, session)) _handshake = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  void _close() => Navigator.of(context).pop();

  @override
  Widget build(BuildContext context) {
    final invite = _invite;
    final left = invite?.expires.difference(DateTime.now()).inSeconds ?? 0;
    final canShare = left > 0 && invite != null;
    final fromMenu = widget.entry == PairingEntry.choose;
    final back = DwoButton(
      label: context.tr(fromMenu ? '返回' : '取消'),
      onPressed: !fromMenu
          ? _close
          : _busy
          ? null
          : () => _open(_Step.choose),
    );
    final error = _error == null
        ? null
        : Text(
            context.tr(_error!),
            style: DwoText.hint.copyWith(color: context.dwo.danger),
          );
    switch (_step) {
      case _Step.choose:
        return DwoDialogShell(
          title: context.tr('添加设备'),
          children: [
            PairingInfo(
              icon: FLucideIcons.link,
              title: context.tr('连接其他设备'),
              description: context.tr('粘贴对方的邀请链接，或选择二维码图片。'),
              onTap: () => _open(_Step.receive),
            ),
            PairingInfo(
              icon: FLucideIcons.qrCode,
              title: context.tr('邀请设备连接本机'),
              description: context.tr('复制邀请链接或保存二维码图片，发给另一台设备。'),
              onTap: _generate,
            ),
          ],
        );
      case _Step.invite:
        return DwoDialogShell(
          title: context.tr('邀请设备连接本机'),
          actions: [
            back,
            const Spacer(),
            if (canShare) ...[
              DwoButton(
                label: context.tr(_saved ? '图片已保存' : '保存二维码图片'),
                icon: FLucideIcons.download,
                onPressed: _saving ? null : _saveImage,
              ),
              DwoButton(
                label: context.tr(_copied ? '已复制' : '复制邀请链接'),
                icon: FLucideIcons.copy,
                variant: DwoButtonVariant.primary,
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: invite.link));
                  if (mounted) setState(() => _copied = true);
                },
              ),
            ] else if (!_busy)
              DwoButton(
                label: context.tr('重新生成'),
                variant: DwoButtonVariant.primary,
                onPressed: _generate,
              ),
          ],
          children: [
            if (_busy) Text(context.tr('正在生成邀请…')),
            if (!canShare && invite != null) Text(context.tr('邀请已失效，请重新生成。')),
            if (canShare) ...[
              Row(
                spacing: 20,
                children: [
                  RepaintBoundary(
                    key: _qr,
                    child: Container(
                      width: DwoMetrics.bindDialogQr,
                      height: DwoMetrics.bindDialogQr,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(
                          DwoMetrics.bindDialogQrRadius,
                        ),
                        border: Border.all(
                          color: context.dwo.borderSoft,
                          width: DwoMetrics.hairlineOf(context),
                        ),
                      ),
                      alignment: Alignment.center,
                      child: DwoQrCode(
                        data: invite.link,
                        color: const Color(0xff111318),
                        size: DwoMetrics.bindDialogQrImage,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 8,
                      children: [
                        Text(
                          invite.name,
                          style: DwoText.settingsRowTitle.copyWith(
                            color: context.dwo.textPrimary,
                          ),
                        ),
                        _Detail(context.tr('把邀请链接或二维码图片发给另一台设备。')),
                        _Detail(
                          '${(left ~/ 60).toString().padLeft(2, '0')}:${(left % 60).toString().padLeft(2, '0')} · ${context.tr('仅可使用一次')}',
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              PairingInfo(
                icon:
                    invite.routes.any(
                      (route) => !DeviceInvite.privateLanAddress(route.host),
                    )
                    ? FLucideIcons.globe
                    : FLucideIcons.network,
                title: context.tr(
                  invite.routes.any(
                        (route) => !DeviceInvite.privateLanAddress(route.host),
                      )
                      ? '支持外网配对'
                      : '仅限局域网配对',
                ),
                description: context.tr(
                  invite.routes.any(
                        (route) => !DeviceInvite.privateLanAddress(route.host),
                      )
                      ? '离开当前网络也能使用该邀请。'
                      : '请让两台设备连接同一个网络。',
                ),
              ),
            ],
            ?error,
          ],
        );
      case _Step.receive:
        return DwoDialogShell(
          title: context.tr('连接其他电脑'),
          actions: [
            back,
            const Spacer(),
            DwoButton(
              label: context.tr('请求配对'),
              variant: DwoButtonVariant.primary,
              onPressed:
                  !_busy &&
                      (_fileInvite != null || _input.text.trim().isNotEmpty)
                  ? _request
                  : null,
            ),
          ],
          children: [
            DwoField(
              label: context.tr('邀请链接'),
              child: DwoInput(
                controller: _input,
                hint: context.tr('粘贴对方发来的邀请链接'),
                onChanged: _setLink,
                onSubmitted: (_) => _request(),
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                DwoButton(
                  label: context.tr('粘贴链接'),
                  icon: FLucideIcons.clipboard,
                  onPressed: _busy ? null : _paste,
                ),
                DwoButton(
                  label: context.tr('选择二维码图片'),
                  icon: FLucideIcons.folderOpen,
                  onPressed: _busy ? null : _pick,
                ),
              ],
            ),
            if (_filename case final name?)
              PairingInfo(
                icon: FLucideIcons.image,
                title: name,
                description: '${context.tr('已识别邀请')} · ${_fileInvite!.name}',
              ),
            ?error,
          ],
        );
      case _Step.waiting:
        return DwoDialogShell(
          title: context.tr('等待主机确认'),
          actions: [
            const Spacer(),
            DwoButton(label: context.tr('取消请求'), onPressed: _close),
          ],
          children: [
            PairingInfo(
              icon: FLucideIcons.clock3,
              title: invite!.name,
              description: context.tr('请在主机上点「允许连接」。'),
            ),
          ],
        );
      case _Step.success:
        return DwoDialogShell(
          title: context.tr('配对成功'),
          actions: [
            const Spacer(),
            DwoButton(
              label: context.tr('完成'),
              variant: DwoButtonVariant.primary,
              onPressed: _close,
            ),
          ],
          children: [
            PairingInfo(
              icon: FLucideIcons.check,
              title: invite!.name,
              description: context.tr('已加入「远程访问」'),
            ),
          ],
        );
    }
  }
}

class _Detail extends StatelessWidget {
  const _Detail(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: DwoText.bodySmall.copyWith(color: context.dwo.textSecondary),
  );
}

class PairingInfo extends StatelessWidget {
  const PairingInfo({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
    this.onTap,
    this.trailing,
  });

  final IconData icon;
  final String title;
  final String description;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final radius = BorderRadius.circular(DwoMetrics.cardRadius);
    final child = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        spacing: 12,
        children: [
          Icon(icon, size: 18, color: dwo.textSecondary),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.settingsRowTitle.copyWith(
                    color: dwo.textPrimary,
                  ),
                ),
                if (description.isNotEmpty) _Detail(description),
              ],
            ),
          ),
          ?trailing,
          if (onTap != null)
            Icon(FLucideIcons.chevronRight, size: 16, color: dwo.textSecondary),
        ],
      ),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: dwo.glassFill,
        borderRadius: radius,
        border: Border.all(
          color: dwo.borderSoft,
          width: DwoMetrics.hairlineOf(context),
        ),
      ),
      child: onTap == null
          ? child
          : Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: onTap,
                borderRadius: radius,
                hoverColor: dwo.menuHover,
                child: child,
              ),
            ),
    );
  }
}
