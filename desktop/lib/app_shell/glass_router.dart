import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/window_manager.dart';

import '../daemon/daemon_connection.dart';
import '../features/connection/state/connection_controller.dart';
import '../features/notifications/window_focus.dart';
import '../features/connection/widget/local_connection_gate.dart';
import '../features/onboarding/page/onboarding_page.dart';
import '../features/onboarding/state/onboarding_controller.dart';
import '../features/settings/widget/auto_update_banner.dart';
import '../features/shell/page/shell_page.dart';
import '../features/shell/state/mini_window.dart';
import '../design/components/dwo_window_controls.dart';
import 'startup_window.dart';
import 'toast.dart';

class DwoGlassRouter extends ConsumerStatefulWidget {
  const DwoGlassRouter({super.key});

  @override
  ConsumerState<DwoGlassRouter> createState() => _DwoGlassRouterState();
}

class _DwoGlassRouterState extends ConsumerState<DwoGlassRouter>
    with WindowListener {
  Timer? _minimumTimer;
  bool _minimumElapsed = false;
  bool _fadeFromGate = true;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    unawaited(_syncFocus());
  }

  Future<void> _syncFocus() async {
    try {
      final focused = await windowManager.isFocused();
      if (mounted) ref.read(windowFocusProvider.notifier).set(focused);
    } catch (_) {
      // 测试 / 非桌面环境没有窗口插件，保留默认的「聚焦」。
    }
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    _minimumTimer?.cancel();
    super.dispose();
  }

  @override
  void onWindowFocus() => ref.read(windowFocusProvider.notifier).set(true);

  @override
  void onWindowBlur() => ref.read(windowFocusProvider.notifier).set(false);

  void _updateReady(bool ready) {
    if (_ready == ready) return;
    _ready = ready;
    _minimumTimer?.cancel();
    _minimumElapsed = false;
    _fadeFromGate = true;
    if (!ready) {
      // 重连页会盖住会话标题栏，同时也会盖住小窗的还原按钮。
      if (ref.read(miniWindowProvider) != MiniMode.normal) {
        unawaited(ref.read(miniWindowProvider.notifier).show(MiniMode.normal));
      }
      return;
    }
    _minimumTimer = Timer(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _minimumElapsed = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final windowVisible = ref.watch(startupWindowVisibleProvider);
    final onboardingVisible = ref.watch(onboardingVisibleProvider);
    final startup = ref.watch(localStartupProvider);
    final daemon = ref.watch(daemonControllerProvider);
    final connections = ref.watch(connectionControllerProvider).asData?.value;
    final active = connections?.connections
        .where((item) => item.id == connections.activeId)
        .firstOrNull;
    final localFailed =
        connections?.connections.any(
          (item) => item.isLocal && connections.errors.containsKey(item.id),
        ) ??
        false;
    final localUnavailable =
        startup.isLoading ||
        localFailed ||
        (daemon.connection == null &&
            (startup.hasError || active?.isLocal == true));
    final localError = connections?.connections
        .where((item) => item.isLocal)
        .map((item) => connections.errors[item.id])
        .nonNulls
        .firstOrNull;
    final error = startup.isLoading
        ? null
        : startup.error ?? localError ?? daemon.error;
    _updateReady(windowVisible && !localUnavailable);
    final visible = localUnavailable || !_minimumElapsed;
    final shellVisible = !visible && !onboardingVisible;
    final reducedMotion = MediaQuery.disableAnimationsOf(context);
    // Leaving onboarding should reveal the shell without replaying the logo.
    if (!visible && onboardingVisible) _fadeFromGate = false;

    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: shellVisible ? 1 : 0),
      duration: !shellVisible || reducedMotion
          ? Duration.zero
          : const Duration(seconds: 1),
      curve: Curves.easeOut,
      // Keep the session tree mounted, but never paint it behind the
      // translucent connection screen while waiting or reconnecting.
      child: Offstage(offstage: !shellVisible, child: const ShellPage()),
      builder: (context, progress, shell) {
        final fade = shellVisible && !reducedMotion ? 1.0 - progress : 0.0;
        return Stack(
          fit: StackFit.expand,
          children: [
            CustomPaint(
              foregroundPainter: fade > 0 ? _ShellFade(fade) : null,
              child: shell!,
            ),
            if (visible || (_fadeFromGate && fade > 0))
              IgnorePointer(
                ignoring: !visible,
                child: LocalConnectionGate(
                  busy: error == null,
                  error: error,
                  opacity: visible ? 1 : fade,
                ),
              ),
            if (!visible && onboardingVisible) ...[
              const OnboardingPage(),
              const Positioned(top: 0, right: 0, child: DwoWindowControls()),
            ],
            const AutoUpdateBanner(),
            const DwoToastLayer(),
          ],
        );
      },
    );
  }
}

/// The shell is the first thing painted on this transparent window. Attenuate
/// its pixels in place before drawing the glass, logo and controls. Group
/// opacity on either full-window subtree would require an offscreen surface.
class _ShellFade extends CustomPainter {
  const _ShellFade(this.opacity);

  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..color = const Color(0xff000000).withValues(alpha: opacity)
        ..blendMode = BlendMode.dstOut,
    );
  }

  @override
  bool shouldRepaint(_ShellFade oldDelegate) => oldDelegate.opacity != opacity;
}
