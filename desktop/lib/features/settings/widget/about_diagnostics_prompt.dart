import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app_shell/startup_window.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../state/about_controller.dart';

/// The preview is offered once on launch; closing it never sends anything.
class AboutDiagnosticsPrompt extends ConsumerStatefulWidget {
  const AboutDiagnosticsPrompt({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<AboutDiagnosticsPrompt> createState() =>
      _AboutDiagnosticsPromptState();
}

class _AboutDiagnosticsPromptState
    extends ConsumerState<AboutDiagnosticsPrompt> {
  bool _offered = false;

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(aboutControllerProvider);
    final visible = ref.watch(startupWindowVisibleProvider);
    return ListenableBuilder(
      listenable: controller,
      child: widget.child,
      builder: (context, child) {
        if (visible && !_offered && controller.pending != null) {
          _offered = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted &&
                (ModalRoute.of(context)?.isCurrent ?? false)) {
              unawaited(showDiagnosticPreview(context, controller));
            }
          });
        }
        return child!;
      },
    );
  }
}

Future<void> showDiagnosticPreview(
  BuildContext context,
  AboutController controller,
) async {
  if (controller.diagnosticPreview() == null) return;
  await showDialog<void>(
    context: context,
    builder: (context) => ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final preview = controller.diagnosticPreview();
        final report = controller.pending;
        void close() => Navigator.of(context).pop();
        return Center(
          child: DwoFormDialog(
            title: context.tr('崩溃报告预览'),
            width: 520,
            onClose: close,
            actions: [
              DwoButton(
                label: context.tr('不发送'),
                onPressed: controller.sending
                    ? null
                    : () async {
                        await controller.discardDiagnostic();
                        if (context.mounted) close();
                      },
              ),
              const Spacer(),
              DwoButton(
                label: context.tr('确认发送'),
                variant: DwoButtonVariant.primary,
                onPressed:
                    preview == null ||
                        !controller.cloud.canSendDiagnostics ||
                        controller.sending
                    ? null
                    : () async {
                        await controller.submitDiagnostic();
                        if (context.mounted && controller.pending == null) {
                          close();
                        }
                      },
              ),
            ],
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                Text(
                  context.tr('检测到本机后台服务严重故障。下方是故障前最多 24 小时的筛选日志；确认后仅发送预览中的内容。'),
                  style: DwoText.body.copyWith(color: context.dwo.textPrimary),
                ),
                if (report != null)
                  Text(
                    MaterialLocalizations.of(context)
                        .formatFullDate(report.incidentAt.toLocal()),
                    style: DwoText.bodySmall.copyWith(
                      color: context.dwo.textSecondary,
                    ),
                  ),
                if (report != null &&
                    (report.coverageLimited || report.omittedRecords > 0))
                  Text(
                    context.tr('有些时间段或记录因开启时间、文件状态或大小限制未包含。'),
                    style: DwoText.bodySmall.copyWith(
                      color: context.dwo.textSecondary,
                    ),
                  ),
                if (preview != null)
                  SelectableText(
                    const JsonEncoder.withIndent('  ').convert(preview),
                    style: DwoText.mono.copyWith(
                      color: context.dwo.textSecondary,
                    ),
                  ),
                if (!controller.cloud.canSendDiagnostics ||
                    controller.sendFailed ||
                    controller.sending)
                  Text(
                    context.tr(
                      !controller.cloud.canSendDiagnostics
                          ? '诊断服务未配置或地址无效。'
                          : controller.sendFailed
                          ? '报告未发送成功。不会自动重试。'
                          : '正在发送报告…',
                    ),
                    style: DwoText.bodySmall.copyWith(
                      color: context.dwo.textPrimary,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
