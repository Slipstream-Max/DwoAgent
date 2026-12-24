import 'dart:async';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../app_shell/toast.dart';
import '../../design/components/dwo_step_spinner.dart';
import '../../design/dwo_theme.dart';
import '../../design/tokens/dwo_typography.dart';
import '../../l10n/dwo_l10n.dart';
import '../connection/data/device_pairing.dart';
import '../connection/data/pairing_handshake.dart';
import '../connection/model/connection_profile.dart';
import '../connection/state/connection_controller.dart';
import 'mobile_sheets.dart';
import 'mobile_tokens.dart';

/// Opens the full-bleed dark QR camera directly (zero intermediate form).
///
/// Once a valid `dwo://pair/` QR is detected (or chosen via the scanner's
/// gallery shortcut), pops the scanner and immediately opens the pairing
/// handshake bottom sheet. Cancelling returns straight to the caller.
Future<ConnectionProfile?> pairMobileViaCamera(
  BuildContext context,
  WidgetRef ref,
) async {
  final invite = await Navigator.of(context).push<DeviceInvite>(
    MaterialPageRoute(builder: (_) => const MobileQrScannerPage()),
  );
  if (invite == null || !context.mounted) return null;
  return showMobilePairingHandshakeSheet(context, invite: invite);
}

/// Opens the OS photo/image picker directly (zero intermediate form).
///
/// Decodes the selected QR image in a background isolate and immediately opens
/// the pairing handshake bottom sheet, or displays a toast on invalid images.
Future<ConnectionProfile?> pairMobileViaGallery(
  BuildContext context,
  WidgetRef ref,
) async {
  final invite = await _pickInviteFromGallery(context, ref);
  if (invite == null || !context.mounted) return null;
  return showMobilePairingHandshakeSheet(context, invite: invite);
}

/// Opens the sleek rounded Bottom Sheet for pasting an invite link directly,
/// transitioning inline into the host-confirmation handshake inside the SAME sheet.
Future<ConnectionProfile?> pairMobileViaLinkSheet(BuildContext context) =>
    showMobileBottomSheet<ConnectionProfile>(
      context: context,
      builder: (_) => const _MobilePairingSheet(),
    );

/// Opens the host-confirmation handshake Bottom Sheet directly for a decoded invite.
Future<ConnectionProfile?> showMobilePairingHandshakeSheet(
  BuildContext context, {
  required DeviceInvite invite,
}) => showMobileBottomSheet<ConnectionProfile>(
  context: context,
  builder: (_) => _MobilePairingSheet(initialInvite: invite),
);

/// Clean 3-option "添加设备" bottom sheet used from Host Switcher and Manage Devices,
/// launching the exact same direct camera / gallery / link flows as Onboarding.
Future<ConnectionProfile?> showMobileAddDeviceSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  final method = await showMobileBottomSheet<_AddDeviceMethod>(
    context: context,
    builder: (sheetContext) {
      final dwo = sheetContext.dwo;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MobileSheetHeader(
            title: sheetContext.tr('添加设备'),
            subtitle: sheetContext.tr('在电脑端「设置 → 设备与连接 → 生成邀请」获取二维码或链接'),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 4, 18, 22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                MobilePrimaryButton(
                  icon: FLucideIcons.scanLine,
                  label: sheetContext.tr('扫描主机配对二维码'),
                  height: 52,
                  onPressed: () =>
                      Navigator.of(sheetContext).pop(_AddDeviceMethod.camera),
                ),
                Row(
                  spacing: 10,
                  children: [
                    Expanded(
                      child: MobileCard(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 13,
                        ),
                        onTap: () =>
                            Navigator.of(sheetContext)
                                .pop(_AddDeviceMethod.gallery),
                        child: Row(
                          spacing: 10,
                          children: [
                            Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: dwo.badgeDefaultFill,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(
                                FLucideIcons.image,
                                size: 17,
                                color: dwo.accent,
                              ),
                            ),
                            Expanded(
                              child: Text(
                                sheetContext.tr('从相册识别'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: DwoText.rowTitle.copyWith(
                                  fontSize: 14,
                                  color: dwo.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Expanded(
                      child: MobileCard(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 13,
                        ),
                        onTap: () =>
                            Navigator.of(sheetContext)
                                .pop(_AddDeviceMethod.link),
                        child: Row(
                          spacing: 10,
                          children: [
                            Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: dwo.badgeDefaultFill,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(
                                FLucideIcons.link,
                                size: 17,
                                color: dwo.accent,
                              ),
                            ),
                            Expanded(
                              child: Text(
                                sheetContext.tr('粘贴邀请链接'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: DwoText.rowTitle.copyWith(
                                  fontSize: 14,
                                  color: dwo.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
  if (method == null || !context.mounted) return null;
  return switch (method) {
    _AddDeviceMethod.camera => pairMobileViaCamera(context, ref),
    _AddDeviceMethod.gallery => pairMobileViaGallery(context, ref),
    _AddDeviceMethod.link => pairMobileViaLinkSheet(context),
  };
}

enum _AddDeviceMethod { camera, gallery, link }

Future<DeviceInvite?> _pickInviteFromGallery(
  BuildContext context,
  WidgetRef ref,
) async {
  switch (await pickDeviceInviteImage()) {
    case GalleryInviteCancelled():
      return null;
    case GalleryInviteInvalid():
      if (context.mounted) {
        ref
            .read(toastProvider.notifier)
            .show(context.tr('这张图片里没有可用的 Dwo 邀请。'), isError: true);
      }
      return null;
    case GalleryInviteReadError():
      if (context.mounted) {
        ref
            .read(toastProvider.notifier)
            .show(context.tr('无法读取这张图片，请重新选择。'), isError: true);
      }
      return null;
    case GalleryInviteDecoded(:final invite):
      if (!invite.expires.isAfter(DateTime.now())) {
        if (context.mounted) {
          ref
              .read(toastProvider.notifier)
              .show(context.tr('邀请已失效，请让主机重新生成。'), isError: true);
        }
        return null;
      }
      return invite;
  }
}

/// Full-bleed dark camera QR scanner with floating controls & corner-bracket viewfinder.
class MobileQrScannerPage extends ConsumerStatefulWidget {
  const MobileQrScannerPage({super.key});

  @override
  ConsumerState<MobileQrScannerPage> createState() =>
      _MobileQrScannerPageState();
}

class _MobileQrScannerPageState extends ConsumerState<MobileQrScannerPage>
    with WidgetsBindingObserver {
  CameraController? _camera;
  Future<void> _cameraWork = Future.value();
  int _generation = 0;
  bool _foreground = true;
  bool _cameraFailed = false;
  bool _decoding = false;
  final _lastScan = Stopwatch();
  bool _returning = false;
  bool _invalid = false;
  bool _pickingGallery = false;
  bool _torchOn = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_syncCamera());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (_foreground == foreground) return;
    _foreground = foreground;
    if (_pickingGallery || _returning) return;
    setState(() {
      unawaited(_syncCamera());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _foreground = false;
    unawaited(_syncCamera());
    super.dispose();
  }

  // Opening the permission prompt can itself pause and resume the app. Serialize
  // camera operations and immediately invalidate callbacks from the old stream.
  Future<void> _syncCamera() {
    final generation = ++_generation;
    final previous = _camera;
    _camera = null;
    _torchOn = false;
    _cameraFailed = false;
    return _cameraWork = _cameraWork.then((_) async {
      if (previous != null) await _releaseCamera(previous);
      if (generation != _generation ||
          !_foreground ||
          _pickingGallery ||
          _returning) {
        return;
      }

      CameraController? camera;
      try {
        final cameras = await availableCameras();
        if (generation != _generation) return;
        final lens = cameras.firstWhere(
          (c) => c.lensDirection == CameraLensDirection.back,
          orElse: () => cameras.first,
        );
        camera = CameraController(
          lens,
          ResolutionPreset.high,
          enableAudio: false,
          imageFormatGroup: ImageFormatGroup.yuv420,
        );
        await camera.initialize();
        if (generation != _generation) return;
        await camera.startImageStream((image) => _scan(image, generation));
        if (generation != _generation) return;
        setState(() => _camera = camera);
      } catch (_) {
        if (generation == _generation) setState(() => _cameraFailed = true);
      } finally {
        if (camera != null && camera != _camera) await _releaseCamera(camera);
      }
    });
  }

  static Future<void> _releaseCamera(CameraController camera) async {
    try {
      if (camera.value.isStreamingImages) await camera.stopImageStream();
    } on Exception {
      // The OS may already have stopped the stream when going into background.
    }
    try {
      await camera.dispose();
    } on Exception {
      // A denied permission may leave no native camera to dispose.
    }
  }

  Future<void> _scan(CameraImage image, int generation) async {
    if (generation != _generation ||
        _returning ||
        _decoding ||
        (_lastScan.isRunning && _lastScan.elapsedMilliseconds < 200)) {
      return;
    }
    if (image.format.group != ImageFormatGroup.yuv420 || image.planes.isEmpty) {
      return;
    }
    _lastScan
      ..reset()
      ..start();
    _decoding = true;
    try {
      final y = image.planes.first;
      final text = await decodeDeviceInviteLuma(
        y.bytes,
        width: image.width,
        height: image.height,
        bytesPerRow: y.bytesPerRow,
      );
      if (text == null ||
          generation != _generation ||
          !mounted ||
          _returning ||
          ModalRoute.isCurrentOf(context) != true) {
        return;
      }
      final invite = DeviceInvite.parse(text);
      if (invite == null) {
        if (!_invalid) setState(() => _invalid = true);
        return;
      }
      _returning = true;
      Navigator.of(context).pop(invite);
    } finally {
      _decoding = false;
    }
  }

  Future<void> _toggleTorch() async {
    final camera = _camera;
    if (camera == null) return;
    final enable = !_torchOn;
    try {
      await camera.setFlashMode(enable ? FlashMode.torch : FlashMode.off);
      if (mounted && _camera == camera) setState(() => _torchOn = enable);
    } on CameraException {
      // Some devices have no torch.
    }
  }

  Future<void> _pickGallery() async {
    if (_pickingGallery || _returning) return;
    setState(() => _pickingGallery = true);
    try {
      await _syncCamera();
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      final invite = await _pickInviteFromGallery(context, ref);
      if (invite != null &&
          mounted &&
          ModalRoute.isCurrentOf(context) == true) {
        _returning = true;
        Navigator.of(context).pop(invite);
      }
    } finally {
      if (mounted && !_returning) {
        setState(() => _pickingGallery = false);
        unawaited(_syncCamera());
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF0A0F16),
        body: Stack(
          fit: StackFit.expand,
          children: [
            if (_camera case final camera?)
              ClipRect(
                child: FittedBox(
                  fit: BoxFit.cover,
                  child: SizedBox.fromSize(
                    size:
                        MediaQuery.orientationOf(context) ==
                            Orientation.portrait
                        ? camera.value.previewSize!.flipped
                        : camera.value.previewSize!,
                    child: CameraPreview(camera),
                  ),
                ),
              )
            else if (_cameraFailed)
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 14,
                    children: [
                      Container(
                        width: 56,
                        height: 56,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.08),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          FLucideIcons.cameraOff,
                          size: 26,
                          color: Colors.white70,
                        ),
                      ),
                      Text(
                        context.tr('无法打开相机'),
                        style: DwoText.dialogTitle.copyWith(
                          fontSize: 17,
                          color: Colors.white,
                        ),
                      ),
                      Text(
                        context.tr('请检查相机权限，或直接从相册识别保存的配对二维码。'),
                        textAlign: TextAlign.center,
                        style: DwoText.bodySmall.copyWith(
                          color: Colors.white70,
                          height: 1.5,
                        ),
                      ),
                      const SizedBox(height: 4),
                      SizedBox(
                        width: 210,
                        child: MobilePrimaryButton(
                          icon: FLucideIcons.image,
                          label: context.tr('从相册识别'),
                          height: 46,
                          onPressed: _pickGallery,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            // Translucent viewfinder frame overlay
            if (!_cameraFailed)
              IgnorePointer(
                child: CustomPaint(
                  painter: _ScannerViewfinderPainter(
                    accent: dwo.composerActionActive,
                  ),
                ),
              ),
            // Floating translucent top bar
            SafeArea(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                    child: Row(
                      children: [
                        Material(
                          color: const Color(0x66000000),
                          shape: const CircleBorder(),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => Navigator.of(context).maybePop(),
                            child: const SizedBox.square(
                              dimension: 38,
                              child: Icon(
                                FLucideIcons.chevronLeft,
                                size: 20,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            context.tr('扫描配对二维码'),
                            textAlign: TextAlign.center,
                            style: DwoText.rowTitle.copyWith(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        Material(
                          color: _torchOn
                              ? dwo.composerActionActive
                              : const Color(0x66000000),
                          shape: const CircleBorder(),
                          clipBehavior: Clip.antiAlias,
                          child: Tooltip(
                            message: context.tr(_torchOn ? '关闭手电筒' : '打开手电筒'),
                            child: InkWell(
                              onTap: _camera == null ? null : _toggleTorch,
                              child: const SizedBox.square(
                                dimension: 38,
                                child: Icon(
                                  FLucideIcons.flashlight,
                                  size: 18,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Material(
                          color: const Color(0x66000000),
                          borderRadius: BorderRadius.circular(999),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: _pickingGallery ? null : _pickGallery,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 13,
                                vertical: 8,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                spacing: 5,
                                children: [
                                  const Icon(
                                    FLucideIcons.image,
                                    size: 14.5,
                                    color: Colors.white,
                                  ),
                                  Text(
                                    context.tr('相册'),
                                    style: DwoText.hint.copyWith(
                                      fontSize: 13,
                                      color: Colors.white,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 34),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xAA0C131D),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: _invalid
                              ? dwo.warning.withValues(alpha: 0.65)
                              : Colors.white.withValues(alpha: 0.14),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        spacing: 7,
                        children: [
                          Icon(
                            _invalid
                                ? FLucideIcons.alertCircle
                                : FLucideIcons.scanLine,
                            size: 15,
                            color: _invalid ? dwo.warning : Colors.white70,
                          ),
                          Flexible(
                            child: Text(
                              context.tr(
                                _invalid
                                    ? '请扫描 DwoAgent 主机生成的配对二维码'
                                    : '将主机上的配对二维码放入取景框',
                              ),
                              textAlign: TextAlign.center,
                              style: DwoText.hint.copyWith(
                                fontSize: 13,
                                color: _invalid ? dwo.warning : Colors.white,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ScannerViewfinderPainter extends CustomPainter {
  const _ScannerViewfinderPainter({required this.accent});

  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final boxSide = math.min(size.width * 0.68, 264.0);
    final rect = Rect.fromCenter(
      center: Offset(size.width / 2, size.height * 0.45),
      width: boxSide,
      height: boxSide,
    );
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(22));

    // Dimmed exterior with clear rounded scan aperture
    final overlay = Path()
      ..addRect(Offset.zero & size)
      ..addRRect(rrect)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(overlay, Paint()..color = const Color(0x88070B12));

    // Crisp subtle inner border
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.22)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );

    // Corner brackets
    final bracket = Paint()
      ..color = accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.6
      ..strokeCap = StrokeCap.round;
    const len = 26.0;
    const r = 20.0;

    // Top-left
    canvas.drawPath(
      Path()
        ..moveTo(rect.left, rect.top + len)
        ..lineTo(rect.left, rect.top + r)
        ..quadraticBezierTo(rect.left, rect.top, rect.left + r, rect.top)
        ..lineTo(rect.left + len, rect.top),
      bracket,
    );
    // Top-right
    canvas.drawPath(
      Path()
        ..moveTo(rect.right - len, rect.top)
        ..lineTo(rect.right - r, rect.top)
        ..quadraticBezierTo(rect.right, rect.top, rect.right, rect.top + r)
        ..lineTo(rect.right, rect.top + len),
      bracket,
    );
    // Bottom-left
    canvas.drawPath(
      Path()
        ..moveTo(rect.left, rect.bottom - len)
        ..lineTo(rect.left, rect.bottom - r)
        ..quadraticBezierTo(rect.left, rect.bottom, rect.left + r, rect.bottom)
        ..lineTo(rect.left + len, rect.bottom),
      bracket,
    );
    // Bottom-right
    canvas.drawPath(
      Path()
        ..moveTo(rect.right - len, rect.bottom)
        ..lineTo(rect.right - r, rect.bottom)
        ..quadraticBezierTo(
          rect.right,
          rect.bottom,
          rect.right,
          rect.bottom - r,
        )
        ..lineTo(rect.right, rect.bottom - len),
      bracket,
    );
  }

  @override
  bool shouldRepaint(_ScannerViewfinderPainter old) => old.accent != accent;
}

/// Inline link-input + host-confirmation handshake bottom sheet.
class _MobilePairingSheet extends ConsumerStatefulWidget {
  const _MobilePairingSheet({this.initialInvite});

  final DeviceInvite? initialInvite;

  @override
  ConsumerState<_MobilePairingSheet> createState() =>
      _MobilePairingSheetState();
}

enum _PairingPhase { input, waiting }

class _MobilePairingSheetState extends ConsumerState<_MobilePairingSheet> {
  final _input = TextEditingController();
  _PairingPhase _phase = _PairingPhase.input;
  DeviceInvite? _activeInvite;
  PairingHandshakeSession? _handshake;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialInvite;
    if (initial != null) {
      _phase = _PairingPhase.waiting;
      _activeInvite = initial;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_connectInvite(initial));
      });
    }
  }

  @override
  void dispose() {
    _handshake?.cancel();
    _input.dispose();
    super.dispose();
  }

  DeviceInvite? get _parsedInput => DeviceInvite.parse(_input.text);

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      setState(() => _error = '剪贴板里没有邀请链接。');
      return;
    }
    _input.text = text;
    _input.selection = TextSelection.collapsed(offset: text.length);
    setState(() {
      _error = DeviceInvite.parse(text) == null ? '剪贴板内容不是有效的 Dwo 邀请链接。' : null;
    });
  }

  Future<void> _submitInput() async {
    final invite = _parsedInput;
    if (invite == null) {
      setState(() => _error = '请输入有效的 Dwo 邀请链接。');
      return;
    }
    await _connectInvite(invite);
  }

  Future<void> _connectInvite(DeviceInvite invite) async {
    if (_busy) return;
    if (!invite.expires.isAfter(DateTime.now())) {
      setState(() {
        _phase = _PairingPhase.input;
        _error = '邀请已失效，请让主机重新生成。';
      });
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _busy = true;
      _phase = _PairingPhase.waiting;
      _activeInvite = invite;
      _error = null;
    });
    final session = PairingHandshakeSession();
    _handshake = session;
    try {
      final outcome = await session.run(invite);
      if (!mounted) return;
      switch (outcome) {
        case PairingHandshakeAccepted(:final token):
          final profile = await ref
              .read(connectionControllerProvider.notifier)
              .savePairedConnection(
                hostId: invite.hostId,
                name: invite.name,
                routes: invite.routes,
                token: token,
                lanPin: invite.lanPin,
              );
          if (!mounted) return;
          ref
              .read(toastProvider.notifier)
              .show('${context.tr('配对成功')} · ${profile.name}');
          Navigator.of(context).pop(profile);
        case PairingHandshakeDeclined():
          _fail('主机拒绝了配对，请获取新的邀请。');
        case PairingHandshakeExpired():
          _fail('邀请已失效，请让主机重新生成。');
        case PairingHandshakeFailed():
          _fail('配对未完成，请检查主机连接后重试。');
        case PairingHandshakeCancelled():
          break;
      }
    } catch (_) {
      if (mounted && identical(_handshake, session)) {
        _fail('配对信息未能保存，请检查设备存储后重新配对。');
      }
    } finally {
      if (identical(_handshake, session)) _handshake = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    if (widget.initialInvite != null) {
      ref.read(toastProvider.notifier).show(context.tr(message), isError: true);
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _phase = _PairingPhase.input;
      _error = message;
    });
  }

  void _cancel() {
    _handshake?.cancel();
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final isDark = context.isDark;

    if (_phase == _PairingPhase.waiting && _activeInvite != null) {
      final invite = _activeInvite!;
      final hasWan = invite.routes.any(
        (route) => !DeviceInvite.privateLanAddress(route.host),
      );
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MobileSheetHeader(title: context.tr('等待主机确认')),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: dwo.badgeDefaultFill,
                      shape: BoxShape.circle,
                    ),
                    child: Center(
                      child: DwoStepSpinner(
                        size: 28,
                        color: dwo.composerActionActive,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  invite.name,
                  textAlign: TextAlign.center,
                  style: DwoText.pageTitleLarge.copyWith(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: dwo.textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: dwo.rowFill,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 5,
                      children: [
                        Icon(
                          hasWan
                              ? FLucideIcons.globe
                              : FLucideIcons.shieldCheck,
                          size: 13,
                          color: dwo.statusOk,
                        ),
                        Text(
                          context.tr(
                            hasWan ? '支持外网连接 · 端到端加密' : '局域网直连 · TLS 证书固定',
                          ),
                          style: DwoText.hint.copyWith(
                            fontSize: 12,
                            color: dwo.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  context.tr('已发送配对请求，请在电脑端弹窗中点击「允许连接」。'),
                  textAlign: TextAlign.center,
                  style: DwoText.bodySmall.copyWith(
                    color: dwo.textSecondary,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 22),
                MobileSecondaryButton(
                  label: context.tr('取消请求'),
                  height: 46,
                  onPressed: _cancel,
                ),
              ],
            ),
          ),
        ],
      );
    }

    final parsed = _parsedInput;
    final hasInput = _input.text.trim().isNotEmpty;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MobileSheetHeader(
          title: context.tr('粘贴邀请链接'),
          subtitle: context.tr('在电脑端「设置 → 设备与连接 → 生成邀请」复制'),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                decoration: BoxDecoration(
                  color: isDark ? dwo.surface : dwo.rowFill,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: _error != null
                        ? dwo.danger.withValues(alpha: 0.6)
                        : parsed != null
                        ? dwo.statusOk.withValues(alpha: 0.55)
                        : dwo.borderSoft,
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 8,
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('mobile-pairing-link-input'),
                        controller: _input,
                        autofocus: true,
                        minLines: 2,
                        maxLines: 4,
                        keyboardType: TextInputType.url,
                        textInputAction: TextInputAction.done,
                        cursorColor: dwo.composerActionActive,
                        style: DwoText.mono.copyWith(
                          fontSize: 13,
                          color: dwo.textPrimary,
                          height: 1.45,
                        ),
                        decoration: InputDecoration.collapsed(
                          hintText: 'dwo://pair/…',
                          hintStyle: DwoText.mono.copyWith(
                            fontSize: 13,
                            color: dwo.textSecondary,
                          ),
                        ),
                        onChanged: (_) => setState(() => _error = null),
                        onSubmitted: (_) {
                          if (parsed != null) unawaited(_submitInput());
                        },
                      ),
                    ),
                    if (hasInput)
                      GestureDetector(
                        onTap: () {
                          _input.clear();
                          setState(() => _error = null);
                        },
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: Icon(
                            FLucideIcons.x,
                            size: 16,
                            color: dwo.textSecondary,
                          ),
                        ),
                      )
                    else
                      Material(
                        color: isDark ? dwo.chatCodeSurface : Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(999),
                          side: BorderSide(color: dwo.borderSoft, width: 0.8),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: _pasteFromClipboard,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 6,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 4,
                              children: [
                                Icon(
                                  FLucideIcons.clipboard,
                                  size: 13.5,
                                  color: dwo.accent,
                                ),
                                Text(
                                  context.tr('粘贴'),
                                  style: DwoText.hint.copyWith(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: dwo.textPrimary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (parsed != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: dwo.statusOk.withValues(alpha: isDark ? 0.14 : 0.09),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: dwo.statusOk.withValues(alpha: 0.32),
                    ),
                  ),
                  child: Row(
                    spacing: 9,
                    children: [
                      Icon(FLucideIcons.monitor, size: 16, color: dwo.statusOk),
                      Expanded(
                        child: Text(
                          '${parsed.name} · ${context.tr('邀请有效')}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.bodySmall.copyWith(
                            color: dwo.textPrimary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      Icon(
                        FLucideIcons.circleCheck,
                        size: 15,
                        color: dwo.statusOk,
                      ),
                    ],
                  ),
                ),
              if (_error case final msg?)
                Text(
                  context.tr(msg),
                  style: DwoText.bodySmall.copyWith(color: dwo.danger),
                ),
              const SizedBox(height: 2),
              MobilePrimaryButton(
                key: const ValueKey('mobile-pairing-submit'),
                label: context.tr('请求配对'),
                height: 50,
                radius: 14,
                onPressed: parsed != null && !_busy ? _submitInput : null,
              ),
            ],
          ),
        ),
      ],
    );
  }
}
