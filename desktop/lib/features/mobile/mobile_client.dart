import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../daemon/daemon_connection.dart';
import '../../design/components/dwo_brand_mark.dart';
import '../../design/components/dwo_glass_window.dart';
import '../../design/components/dwo_scroll_behavior.dart';
import '../../design/dwo_theme.dart';
import '../../design/tokens/dwo_typography.dart';
import '../../l10n/dwo_l10n.dart';
import '../connection/model/connection_profile.dart';
import '../connection/state/connection_controller.dart';
import '../notifications/notification_presenter.dart';
import '../notifications/state/notification_route.dart';
import '../notifications/window_focus.dart';
import '../settings/state/language_controller.dart';
import 'background_connection.dart';
import 'mobile_pairing.dart';
import 'mobile_reveal_shell.dart';
import 'mobile_settings.dart';
import 'mobile_sheets.dart';
import 'mobile_tokens.dart';

export 'mobile_settings.dart' show MobileDeviceSwitcher, MobileSettings;
export 'mobile_sidebar.dart' show MobileSidebar;

enum _OnboardingPairAction { camera, gallery, link }

class MobileClient extends ConsumerStatefulWidget {
  const MobileClient({super.key});

  @override
  ConsumerState<MobileClient> createState() => _MobileClientState();
}

class _MobileClientState extends ConsumerState<MobileClient>
    with WidgetsBindingObserver {
  bool _restoring = true;
  bool _keptConnection = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ref.listenManual(backgroundConnectionProvider, (_, next) {
      if (next.isLoading || !mounted) return;
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle != AppLifecycleState.paused &&
          lifecycle != AppLifecycleState.hidden) {
        return;
      }
      // Home can race the OS acknowledging startForeground(). Reconcile the
      // existing socket once we have the actual service state.
      final daemon = ref.read(daemonControllerProvider.notifier);
      _keptConnection = next.value?.running == true;
      if (_keptConnection) {
        daemon.resume();
      } else {
        daemon.suspend();
      }
    });
    unawaited(_restore());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(stopBackgroundConnection());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = ref.read(daemonControllerProvider.notifier);
    final focus = ref.read(windowFocusProvider.notifier);
    if (state == AppLifecycleState.resumed) {
      focus.set(true);
      if (_keptConnection) {
        // A foreground service can still encounter Doze or a radio handoff.
        // Recheck the socket even if the heartbeat timer never suspended.
        controller.probeOrReconnect();
      } else {
        controller.resume();
      }
      _keptConnection = false;
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      focus.set(false);
      // A preference alone is insufficient. Keep heartbeats and retries only
      // while Android is actually hosting the foreground connection service.
      _keptConnection =
          ref.read(backgroundConnectionProvider).value?.running == true;
      if (!_keptConnection) controller.suspend();
    } else if (state == AppLifecycleState.inactive) {
      focus.set(false);
    }
  }

  Future<void> _restore([ConnectionProfile? paired]) async {
    try {
      final state = await ref.read(connectionControllerProvider.future);
      if (!mounted) return;
      final tap = notificationTarget.value;
      final requestedId = tap?.profileId;
      final device =
          paired ??
          state.connections
              .where((device) => !device.disabled && device.id == requestedId)
              .firstOrNull ??
          state.connections
              .where((device) => device.lastConnectedAt != null)
              .fold(
                state.defaultConnection,
                (latest, device) =>
                    latest?.lastConnectedAt?.isAfter(device.lastConnectedAt!) ==
                        true
                    ? latest
                    : device,
              );
      if (device != null) {
        final result = await ref
            .read(connectionControllerProvider.notifier)
            .connect(device);
        if (!mounted) return;
        _error = result.error;
        // The switcher already displays the error. Don't immediately start
        // a second handshake for a failed cold-start selection.
        if (!result.ok &&
            device.id == requestedId &&
            tap == notificationTarget.value) {
          notificationTarget.value = null;
        }
      }
    } catch (_) {
      if (mounted) _error = '无法读取已保存的设备。';
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  Future<void> _pair(_OnboardingPairAction action) async {
    final future = switch (action) {
      _OnboardingPairAction.camera => pairMobileViaCamera(context, ref),
      _OnboardingPairAction.gallery => pairMobileViaGallery(context, ref),
      _OnboardingPairAction.link => pairMobileViaLinkSheet(context),
    };
    final profile = await future;
    if (profile == null || !mounted) return;
    setState(() => _restoring = true);
    await _restore(profile);
  }

  @override
  Widget build(BuildContext context) {
    final devices = ref.watch(connectionControllerProvider).asData?.value;
    final phase = ref.watch(
      daemonControllerProvider.select((state) => state.phase),
    );
    if (_restoring) {
      return Scaffold(
        backgroundColor: context.dwo.surface,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 18,
            children: [
              const DwoBrandMark(size: 56),
              SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: context.dwo.composerActionActive,
                ),
              ),
            ],
          ),
        ),
      );
    }
    // Start routing only after the initial device selection has settled.
    ref.watch(notificationRouteProvider);
    if (devices?.activeId != null ||
        phase == DaemonConnectionPhase.reconnecting) {
      return MobileRevealShell(key: ValueKey(devices?.activeId));
    }
    if (devices?.connections.isNotEmpty == true) {
      return MobileDeviceSwitcher(initialError: _error);
    }
    return _MobilePairingOnboarding(
      devicesReady: devices != null,
      error: _error,
      onPair: _pair,
      onRetryLoad: () {
        ref.invalidate(connectionControllerProvider);
        setState(() {
          _error = null;
          _restoring = true;
        });
        unawaited(_restore());
      },
    );
  }
}

/// The first run always starts with a user-approved computer connection.
class _MobilePairingOnboarding extends ConsumerWidget {
  const _MobilePairingOnboarding({
    required this.devicesReady,
    this.error,
    required this.onPair,
    required this.onRetryLoad,
  });

  final bool devicesReady;
  final String? error;
  final Future<void> Function(_OnboardingPairAction action) onPair;
  final VoidCallback onRetryLoad;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final isDark = context.isDark;
    final compact = MediaQuery.sizeOf(context).width < 380;
    final labelSize = MediaQuery.textScalerOf(context).scale(13);
    final secondaryHeight = labelSize > 14
        ? labelSize * 3.2 + 8
        : (compact ? 46.0 : 48.0);
    void help() => showMobileBottomSheet<void>(
      context: context,
      builder: (sheet) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          MobileSheetHeader(title: context.tr('如何生成邀请')),
          for (final step in [
            '1. 在电脑端打开 DwoAgent，进入「设置 → 设备与连接」。',
            '2. 在可信的同一网络中开启「局域网直连」，或配置跨网络连接。点击「生成邀请」。',
            '3. 用手机扫码或粘贴邀请链接，核对电脑名称。在电脑上点击「允许连接」。',
          ])
            Text(
              context.tr(step),
              style: DwoText.body.copyWith(color: dwo.textPrimary, height: 1.6),
            ),
          MobileSecondaryButton(
            label: DwoL10n.of(context).isEnglish ? '简体中文' : 'English',
            icon: FLucideIcons.globe,
            radius: 24,
            onPressed: () {
              Navigator.pop(sheet);
              ref
                  .read(languageControllerProvider.notifier)
                  .set(
                    DwoL10n.of(context).isEnglish
                        ? DwoLanguage.zh
                        : DwoLanguage.en,
                  );
            },
          ),
        ],
      ),
    );
    return Scaffold(
      backgroundColor: isDark ? dwo.surface : Colors.white,
      body: Stack(
        fit: StackFit.expand,
        children: [
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 265,
            child: IgnorePointer(
              child: ShaderMask(
                shaderCallback: (rect) => const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.white, Colors.white, Colors.transparent],
                  stops: [0, 0.32, 1],
                ).createShader(rect),
                blendMode: BlendMode.dstIn,
                child: Opacity(
                  opacity: isDark ? .34 : .54,
                  child: Image.asset(
                    isDark
                        ? DwoGlassBackdrop.darkAsset
                        : DwoGlassBackdrop.lightAsset,
                    fit: BoxFit.cover,
                    alignment: Alignment.topCenter,
                  ),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 490),
                child: LayoutBuilder(
                  builder: (context, constraints) => dwoScrollView(
                    padding: const EdgeInsets.fromLTRB(23, 10, 23, 26),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minHeight: (constraints.maxHeight - 36).clamp(
                          0.0,
                          double.infinity,
                        ),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 20,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              DwoBrandMark(size: compact ? 26 : 28),
                              MobileCircleButton(
                                icon: FLucideIcons.circleHelp,
                                size: 44,
                                tooltip: context.tr('帮助'),
                                onPressed: help,
                              ),
                            ],
                          ),
                          Column(
                            children: [
                              SizedBox(
                                height: (constraints.maxWidth * .455)
                                    .clamp(0.0, constraints.maxHeight * .23)
                                    .clamp(0.0, 180.0),
                                child: const FittedBox(
                                  child: _PairingIllustration(),
                                ),
                              ),
                              SizedBox(height: compact ? 22 : 26),
                              Text(
                                context.tr('连接你的电脑'),
                                textAlign: TextAlign.center,
                                style: DwoText.body.copyWith(
                                  fontSize: compact ? 23 : 24,
                                  fontWeight: FontWeight.w600,
                                  color: dwo.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 12),
                              Text(
                                context.tr(
                                  '在电脑上打开 DwoAgent，进入\n「设置 → 设备与连接」，点击「生成邀请」。',
                                ),
                                textAlign: TextAlign.center,
                                style: DwoText.body.copyWith(
                                  height: 1.7,
                                  color: dwo.textSecondary,
                                ),
                              ),
                              TextButton(
                                onPressed: help,
                                child: Text(
                                  context.tr('如何生成邀请'),
                                  style: DwoText.bodySmall.copyWith(
                                    color: dwo.composerActionActive,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            spacing: 12,
                            children: [
                              if (error != null)
                                Text(
                                  context.tr(error!),
                                  textAlign: TextAlign.center,
                                  style: DwoText.bodySmall.copyWith(
                                    color: dwo.danger,
                                  ),
                                ),
                              if (!devicesReady)
                                MobileSecondaryButton(
                                  label: context.tr('重试'),
                                  onPressed: onRetryLoad,
                                ),
                              MobilePrimaryButton(
                                key: const ValueKey('mobile-onboarding-scan'),
                                label: context.tr('扫描配对二维码'),
                                icon: FLucideIcons.scanLine,
                                glow: false,
                                height: compact ? 48 : 50,
                                radius: 28,
                                onPressed: devicesReady
                                    ? () => onPair(_OnboardingPairAction.camera)
                                    : null,
                              ),
                              Row(
                                spacing: 10,
                                children: [
                                  Expanded(
                                    child: MobileSecondaryButton(
                                      key: const ValueKey(
                                        'mobile-onboarding-gallery',
                                      ),
                                      icon: FLucideIcons.image,
                                      radius: 26,
                                      height: secondaryHeight,
                                      maxLines: 2,
                                      compact: true,
                                      label: context.tr('从相册识别'),
                                      onPressed: devicesReady
                                          ? () => onPair(
                                              _OnboardingPairAction.gallery,
                                            )
                                          : null,
                                    ),
                                  ),
                                  Expanded(
                                    child: MobileSecondaryButton(
                                      key: const ValueKey(
                                        'mobile-onboarding-link',
                                      ),
                                      icon: FLucideIcons.link,
                                      radius: 26,
                                      height: secondaryHeight,
                                      maxLines: 2,
                                      compact: true,
                                      label: context.tr('粘贴邀请链接'),
                                      onPressed: devicesReady
                                          ? () => onPair(
                                              _OnboardingPairAction.link,
                                            )
                                          : null,
                                    ),
                                  ),
                                ],
                              ),
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  spacing: 6,
                                  children: [
                                    Icon(
                                      FLucideIcons.shieldCheck,
                                      size: 14,
                                      color: dwo.textSecondary,
                                    ),
                                    Flexible(
                                      child: Text(
                                        context.tr('连接前需要在电脑上确认'),
                                        style: DwoText.hint.copyWith(
                                          color: dwo.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A decorative diagram only. The invitation itself is generated on the host.
class _PairingIllustration extends StatelessWidget {
  const _PairingIllustration();

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final blue = dwo.composerActionActive;
    final fill = context.isDark ? dwo.chatCodeSurface : Colors.white;
    BoxDecoration panel(double radius) => BoxDecoration(
      color: fill,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: blue.withValues(alpha: .23), width: 1.4),
      boxShadow: const [
        BoxShadow(
          color: Color(0x13153556),
          offset: Offset(0, 5),
          blurRadius: 12,
        ),
      ],
    );
    Widget line(double width, [bool accent = false]) => Container(
      width: width,
      height: accent ? 5 : 3,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(3),
        color: accent
            ? blue.withValues(alpha: .66)
            : dwo.textSecondary.withValues(alpha: .22),
      ),
    );
    return ExcludeSemantics(
      child: SizedBox(
        width: 246,
        height: 178,
        child: Stack(
          children: [
            Positioned(
              top: 130,
              left: 94,
              child: Container(
                width: 38,
                height: 34,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      blue.withValues(alpha: .55),
                      blue.withValues(alpha: .13),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(top: 163, left: 78, child: line(70)),
            Positioned(
              top: 0,
              left: 5,
              width: 216,
              height: 138,
              child: DecoratedBox(
                decoration: panel(15),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 5, 4, 13),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Column(
                      children: [
                        Container(
                          height: 15,
                          color: dwo.textSecondary.withValues(alpha: .06),
                          padding: const EdgeInsets.only(left: 10),
                          child: Row(
                            spacing: 3,
                            children: [for (int i = 0; i < 3; i++) line(3)],
                          ),
                        ),
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Container(
                                width: 58,
                                color: blue.withValues(alpha: .10),
                                padding: const EdgeInsets.all(9),
                                child: Column(
                                  spacing: 8,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    line(32, true),
                                    line(40),
                                    line(33),
                                    line(38),
                                    line(28),
                                  ],
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.all(13),
                                child: Column(
                                  spacing: 12,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [line(65), line(115), line(102)],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              top: 28,
              left: 86,
              child: Container(
                width: 78,
                height: 78,
                decoration: panel(12),
                child: Icon(FLucideIcons.qrCode, color: blue, size: 58),
              ),
            ),
            Positioned(
              top: 57,
              right: 6,
              child: Transform.rotate(
                angle: .115,
                child: Container(
                  width: 58,
                  height: 113,
                  decoration: panel(15),
                  padding: const EdgeInsets.symmetric(vertical: 7),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      line(14),
                      Icon(FLucideIcons.scanLine, color: blue, size: 28),
                      line(21),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
