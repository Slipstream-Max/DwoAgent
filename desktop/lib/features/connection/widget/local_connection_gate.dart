import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';
import 'package:window_manager/window_manager.dart';

import '../../../app_shell/toast.dart';
import '../../../app_shell/window_glass.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_brand_mark.dart';
import '../../../design/components/dwo_window_controls.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../../storage/app_paths.dart';
import '../model/connection_profile.dart';
import '../state/connection_controller.dart';

final localStartupProvider = FutureProvider<void>(retry: (_, _) => null, (ref) {
  var expired = false;
  String? pendingId;
  final result = Completer<void>();
  final deadline = Timer(const Duration(seconds: 10), () {
    expired = true;
    if (ref.mounted && pendingId != null) {
      ref
          .read(connectionControllerProvider.notifier)
          .cancelPendingConnection(pendingId!);
    }
    result.completeError(
      TimeoutException('Local backend connection timed out'),
    );
  });
  ref.onDispose(() {
    expired = true;
    deadline.cancel();
  });

  Future<void> connect() async {
    final connections = await ref.read(connectionControllerProvider.future);
    if (!ref.mounted || expired) return;
    final local =
        connections.connections.where((item) => item.isLocal).firstOrNull ??
        const ConnectionProfile.local();
    pendingId = local.id;
    final result = await ref
        .read(connectionControllerProvider.notifier)
        .connect(local);
    if (!result.ok) throw StateError(result.error ?? 'Local connection failed');
  }

  connect().then(
    (_) {
      deadline.cancel();
      if (!result.isCompleted) result.complete();
    },
    onError: (Object error, StackTrace stack) {
      deadline.cancel();
      if (!result.isCompleted) result.completeError(error, stack);
    },
  );
  return result.future;
});

/// The settings shell's glass canvas, without any application content behind it.
class LocalConnectionGate extends ConsumerWidget {
  const LocalConnectionGate({
    super.key,
    required this.busy,
    this.error,
    this.opacity = 1,
  });

  final double opacity;

  final bool busy;
  final Object? error;

  Future<void> _openLog(WidgetRef ref) async {
    try {
      final paths = AppPaths.current ?? await AppPaths.initialize();
      final path = paths.launcherLogPath;
      final (program, arguments) = Platform.isWindows
          ? ('notepad.exe', [path])
          : Platform.isMacOS
          ? ('open', [path])
          : ('xdg-open', [path]);
      await Process.start(program, arguments);
    } catch (error) {
      ref.read(toastProvider.notifier).show('$error', isError: true);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final surface = DwoWindowGlass.surface(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        DwoWindowBackdrop(opacity: opacity),
        ColoredBox(
          key: const ValueKey('local-startup-glass'),
          color: surface.withValues(alpha: surface.a * opacity),
        ),
        Center(
          child: dwoScrollView(
            padding: const EdgeInsets.all(24),
            child: SizedBox(
              width: 440,
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 20,
                  children: [
                    Center(
                      child: Opacity(
                        opacity: opacity,
                        child: Transform.scale(
                          scale: 0.92 + 0.08 * opacity,
                          child: DwoBrandMark(spinning: busy),
                        ),
                      ),
                    ),
                    if (!busy)
                      Text(
                        context.tr(
                          error is TimeoutException ? '本机后端连接超时' : '本机后端连接失败',
                        ),
                        style: DwoText.dialogTitle.copyWith(
                          color: context.dwo.textPrimary,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    if (!busy && error != null && error is! TimeoutException)
                      Text(
                        '$error',
                        style: DwoText.body.copyWith(
                          color: context.dwo.textSecondary,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    if (!busy)
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          DwoButton(
                            key: const ValueKey('reconnect-local'),
                            label: context.tr('重试'),
                            icon: FLucideIcons.refreshCw,
                            variant: DwoButtonVariant.primary,
                            onPressed: busy
                                ? null
                                : () => ref.invalidate(localStartupProvider),
                          ),
                          DwoButton(
                            label: context.tr('日志'),
                            icon: FLucideIcons.fileText,
                            onPressed: () => _openLog(ref),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: DwoMetrics.shellTitlebarHeight,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onPanStart: (_) {
              try {
                unawaited(windowManager.startDragging());
              } catch (_) {}
            },
          ),
        ),
        Positioned(
          top: 0,
          right: 0,
          child: Opacity(opacity: opacity, child: const DwoWindowControls()),
        ),
      ],
    );
  }
}
