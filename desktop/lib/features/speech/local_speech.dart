import 'dart:async';

import 'package:dwo_speech/dwo_speech.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../design/components/dwo_button.dart';
import '../../design/components/dwo_dialog.dart';
import '../../design/dwo_theme.dart';
import '../../design/tokens/dwo_typography.dart';
import '../../l10n/dwo_l10n.dart';

final localSpeechProvider = Provider<LocalSpeech>((ref) {
  final speech = LocalSpeech();
  ref.onDispose(speech.dispose);
  return speech;
});

String speechModelStatus(
  BuildContext context,
  LocalSpeech speech, {
  ModelIssue? pickerIssue,
}) {
  final issue = pickerIssue ?? speech.issue;
  if (issue != null) {
    return context.tr(switch (issue) {
      ModelIssue.archive => '压缩包校验失败，请选择完整的 X-ASR 480 ms 原始压缩包。',
      ModelIssue.files => '模型文件缺失或版本不符，请检查下方列出的四个文件。',
      ModelIssue.storage => '无法读写模型文件，请检查文件权限和可用空间。',
      ModelIssue.removal => '删除失败，请关闭占用模型的程序后重试。',
      ModelIssue.download => '模型下载失败，请检查网络和可用空间后重试。',
    });
  }
  return switch (speech.phase) {
    ModelPhase.unknown => context.tr('正在检查本机模型…'),
    ModelPhase.missing => context.tr('下载约 134 MB，安装后约 161 MiB。'),
    ModelPhase.downloading =>
      '${context.tr('正在下载模型')}  ${(speech.progress * 100).floor()}%',
    ModelPhase.importing => context.tr('正在校验并导入模型…'),
    ModelPhase.installing => context.tr('正在校验并安装模型…'),
    ModelPhase.removing => context.tr('正在删除模型…'),
    ModelPhase.failed => context.tr('无法读写模型文件，请检查文件权限和可用空间。'),
    ModelPhase.ready when speech.busy => context.tr('正在听写'),
    ModelPhase.ready => context.tr('已安装，约 161 MiB。点输入框的麦克风开始听写。'),
  };
}

class SpeechModelProgress extends StatelessWidget {
  const SpeechModelProgress(this.speech, {super.key, this.pickerIssue});
  final LocalSpeech speech;
  final ModelIssue? pickerIssue;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        if (speech.phase == ModelPhase.downloading ||
            speech.phase == ModelPhase.installing ||
            speech.phase == ModelPhase.importing)
          LinearProgressIndicator(
            value: speech.phase == ModelPhase.downloading
                ? speech.progress
                : null,
            backgroundColor: dwo.rowFill,
            color: dwo.accent,
          ),
        Text(
          speechModelStatus(context, speech, pickerIssue: pickerIssue),
          style: DwoText.body.copyWith(
            color: (pickerIssue ?? speech.issue) != null
                ? dwo.danger
                : dwo.textSecondary,
          ),
        ),
      ],
    );
  }
}

class SpeechDownloadButton extends StatelessWidget {
  const SpeechDownloadButton(this.speech, {super.key, this.onDownload});
  final LocalSpeech speech;
  final VoidCallback? onDownload;

  @override
  Widget build(BuildContext context) {
    if (speech.phase == ModelPhase.downloading) {
      return DwoButton(
        label: context.tr('取消下载'),
        onPressed: speech.cancelDownload,
      );
    }
    return DwoButton(
      key: const ValueKey('speech-download'),
      variant: DwoButtonVariant.primary,
      label: context.tr(speech.issue == ModelIssue.download ? '重新下载' : '下载并启用'),
      onPressed: speech.canInstall ? onDownload ?? speech.download : null,
    );
  }
}

/// The first-use dialog never starts the microphone. True opens settings.
Future<bool> showSpeechModel(
  BuildContext context,
  LocalSpeech speech, {
  required bool allowManage,
}) async {
  if (speech.phase == ModelPhase.unknown) unawaited(speech.check());
  final manage = await showDwoDialog<bool>(
    context: context,
    builder: (context) => ListenableBuilder(
      listenable: speech,
      builder: (context, _) {
        final dwo = context.dwo;
        return DwoFormDialog(
          width: 416,
          title: context.tr('本地语音输入'),
          onClose: () => Navigator.pop(context),
          actions: [
            const Spacer(),
            if (speech.canInstall || speech.phase == ModelPhase.downloading)
              SpeechDownloadButton(speech)
            else
              DwoButton(
                label: context.tr(
                  speech.phase == ModelPhase.ready ? '完成' : '关闭',
                ),
                onPressed: () => Navigator.pop(context),
              ),
          ],
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              Row(
                spacing: 8,
                children: [
                  Icon(FLucideIcons.mic, size: 18, color: dwo.accent),
                  Expanded(
                    child: Text(
                      'X-ASR · 480 ms · CPU',
                      style: DwoText.body.copyWith(color: dwo.textPrimary),
                    ),
                  ),
                ],
              ),
              Text(
                context.tr('支持中英文混说。语音只在本机识别，不保存录音。发送时仅提交输入框中的文字和附件。'),
                style: DwoText.body.copyWith(color: dwo.textSecondary),
              ),
              SpeechModelProgress(speech),
              if (allowManage && speech.canInstall)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const ValueKey('speech-manage'),
                    icon: const Icon(FLucideIcons.folderOpen, size: 16),
                    label: Text(context.tr('已有模型？从本地导入')),
                    onPressed: () => Navigator.pop(context, true),
                  ),
                ),
            ],
          ),
        );
      },
    ),
  );
  return manage == true;
}
