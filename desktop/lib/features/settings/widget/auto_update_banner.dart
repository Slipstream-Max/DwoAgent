import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../app_shell/toast.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../shell/state/shell_controller.dart';
import '../state/about_controller.dart';

/// Tracks active session workload for [AboutController] and renders a subtle
/// floating banner during the brief silent-update countdown / install handoff.
class AutoUpdateBanner extends ConsumerStatefulWidget {
  const AutoUpdateBanner({super.key});

  @override
  ConsumerState<AutoUpdateBanner> createState() => _AutoUpdateBannerState();
}

class _AutoUpdateBannerState extends ConsumerState<AutoUpdateBanner> {
  bool? _syncedBusy;

  void _syncBusy(AboutController controller, bool busy) {
    if (_syncedBusy == busy) return;
    _syncedBusy = busy;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) controller.setWorkloadBusy(busy);
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(aboutControllerProvider);
    final busy = ref.watch(
      shellControllerProvider.select((state) => state.hasRunningSession),
    );
    _syncBusy(controller, busy);

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final stage = controller.autoUpdateStage;
        if (stage != AutoUpdateStage.countdown &&
            stage != AutoUpdateStage.installing) {
          return const SizedBox.shrink();
        }
        final dwo = context.dwo;
        final version = controller.stagedVersion ?? controller.update.version;
        final message = stage == AutoUpdateStage.installing
            ? context.tr('正在安装更新并重新打开…')
            : version == null
            ? context
                  .tr('新版本已就绪，{seconds} 秒后自动更新并重启')
                  .replaceAll('{seconds}', '${controller.countdownSeconds}')
            : context
                  .tr('新版本 {version} 已就绪，{seconds} 秒后自动更新并重启')
                  .replaceAll('{version}', version)
                  .replaceAll('{seconds}', '${controller.countdownSeconds}');

        return Positioned(
          left: 16,
          right: 16,
          bottom: DwoMetrics.toastBottomOffset,
          child: Center(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 560),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: dwo.menu,
                borderRadius: BorderRadius.circular(DwoMetrics.toastRadius),
                border: Border.all(color: dwo.menuBorder),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x33000000),
                    blurRadius: 24,
                    offset: Offset(0, 8),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 10,
                children: [
                  Icon(
                    FLucideIcons.refreshCw,
                    size: DwoMetrics.toastIcon,
                    color: dwo.statusOk,
                  ),
                  Flexible(
                    child: Text(
                      message,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.bodySmall.copyWith(color: dwo.textPrimary),
                    ),
                  ),
                  if (stage == AutoUpdateStage.countdown) ...[
                    DwoButton(
                      label: context.tr('立即更新'),
                      variant: DwoButtonVariant.primary,
                      size: DwoButtonSize.compact,
                      onPressed: () {
                        unawaited(
                          controller.installUpdate().catchError((_) {
                            if (context.mounted) {
                              ref
                                  .read(toastProvider.notifier)
                                  .show(
                                    context.tr('更新下载或安装器启动失败。'),
                                    isError: true,
                                  );
                            }
                          }),
                        );
                      },
                    ),
                    DwoButton(
                      label: context.tr('稍后'),
                      variant: DwoButtonVariant.secondary,
                      size: DwoButtonSize.compact,
                      onPressed: controller.deferAutoUpdate,
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
