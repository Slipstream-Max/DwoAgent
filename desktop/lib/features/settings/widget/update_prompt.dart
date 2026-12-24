import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app_shell/toast.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../state/about_controller.dart';

String androidReleaseLabel(BuildContext context, AboutController controller) {
  final size = controller.update.size;
  final version = controller.update.version ?? '';
  if (size == null) return context.tr('发现新版本：') + version;
  return context
      .tr('发现新版本 {version} · {size} MB')
      .replaceAll('{version}', version)
      .replaceAll('{size}', (size / 1048576).toStringAsFixed(1));
}

Future<void> installUpdateWithFeedback(
  BuildContext context,
  WidgetRef ref,
  AboutController controller,
) async {
  try {
    await controller.installUpdate();
  } catch (_) {
    if (context.mounted) {
      ref
          .read(toastProvider.notifier)
          .show(context.tr('更新下载或安装器启动失败。'), isError: true);
    }
  }
}

/// Mounted above the mobile client so updates also work before pairing.
class AndroidUpdateBanner extends ConsumerStatefulWidget {
  const AndroidUpdateBanner({super.key});

  @override
  ConsumerState<AndroidUpdateBanner> createState() =>
      _AndroidUpdateBannerState();
}

class _AndroidUpdateBannerState extends ConsumerState<AndroidUpdateBanner> {
  late final AppLifecycleListener _lifecycle;
  bool _requested = false;

  @override
  void initState() {
    super.initState();
    unawaited(ref.read(aboutControllerProvider).start());
    _lifecycle = AppLifecycleListener(
      onResume: () =>
          unawaited(ref.read(aboutControllerProvider).onAndroidResume()),
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _install(AboutController controller) async {
    if (_requested) return;
    setState(() => _requested = true);
    try {
      await installUpdateWithFeedback(context, ref, controller);
    } finally {
      if (mounted) setState(() => _requested = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(aboutControllerProvider);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final downloading =
            _requested &&
            controller.autoUpdateStage == AutoUpdateStage.downloading;
        if (!downloading && !controller.showAndroidUpdate) {
          return const SizedBox.shrink();
        }
        final dwo = context.dwo;
        final staged = controller.hasStagedUpdate;
        final message = staged
            ? context
                  .tr('新版本 {version} 已就绪')
                  .replaceAll('{version}', controller.update.version!)
            : androidReleaseLabel(context, controller);
        return SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: Container(
              constraints: const BoxConstraints(maxWidth: 440),
              margin: const EdgeInsets.all(12),
              padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
              decoration: BoxDecoration(
                color: dwo.menu,
                borderRadius: BorderRadius.circular(DwoMetrics.toastRadius),
                border: Border.all(color: dwo.menuBorder),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x22000000),
                    blurRadius: 18,
                    offset: Offset(0, 5),
                  ),
                ],
              ),
              child: downloading
                  ? Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 8,
                      children: [
                        Text(
                          context.tr('正在下载并校验更新包…'),
                          style: DwoText.bodySmall.copyWith(
                            color: dwo.textPrimary,
                          ),
                        ),
                        LinearProgressIndicator(
                          value: controller.updateBytesTotal > 0
                              ? controller.updateBytesReceived /
                                    controller.updateBytesTotal
                              : null,
                        ),
                      ],
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 8,
                      children: [
                        Text(
                          message,
                          style: DwoText.settingsRowTitle.copyWith(
                            color: dwo.textPrimary,
                          ),
                        ),
                        Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            DwoButton(
                              label: context.tr('稍后'),
                              variant: DwoButtonVariant.ghost,
                              onPressed: controller.deferAutoUpdate,
                            ),
                            DwoButton(
                              label: context.tr(staged ? '立即安装' : '下载并安装'),
                              variant: DwoButtonVariant.primary,
                              onPressed: _requested
                                  ? null
                                  : () => _install(controller),
                            ),
                          ],
                        ),
                      ],
                    ),
            ),
          ),
        );
      },
    );
  }
}
