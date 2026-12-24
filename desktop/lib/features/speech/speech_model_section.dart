import 'dart:async';

import 'package:dwo_speech/dwo_speech.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../app_shell/toast.dart';
import '../../design/components/dwo_button.dart';
import '../../design/components/dwo_dialog.dart';
import '../../design/components/dwo_icon_button.dart';
import '../../design/dwo_theme.dart';
import '../../design/tokens/dwo_metrics.dart';
import '../../design/tokens/dwo_typography.dart';
import '../../l10n/dwo_l10n.dart';
import '../settings/widget/settings_section_card.dart';
import 'local_speech.dart';
import 'speech_model_picker.dart';

/// These settings always belong to the device displaying this page, even
/// while disconnected or paired to a different host.
class SpeechModelSection extends ConsumerStatefulWidget {
  const SpeechModelSection({super.key, required this.mobile});
  final bool mobile;

  @override
  ConsumerState<SpeechModelSection> createState() => _SpeechModelSectionState();
}

class _SpeechModelSectionState extends ConsumerState<SpeechModelSection> {
  bool _picking = false;
  ModelIssue? _pickerIssue;

  @override
  void initState() {
    super.initState();
    final speech = ref.read(localSpeechProvider);
    if (speech.phase != ModelPhase.failed) unawaited(speech.check());
  }

  Future<void> _pick(bool archive) async {
    final speech = ref.read(localSpeechProvider);
    if (_picking || !speech.canInstall) return;
    setState(() {
      _picking = true;
      _pickerIssue = null;
    });
    try {
      await ref
          .read(speechModelPickerProvider)
          .pick(speech, archive: archive, mobile: widget.mobile);
    } on FormatException {
      _pickerIssue = archive ? ModelIssue.archive : ModelIssue.files;
    } catch (_) {
      _pickerIssue = ModelIssue.storage;
    } finally {
      if (mounted) {
        setState(() => _picking = false);
        // On short screens the result in the model card can be above the fold.
        if (_pickerIssue != null ||
            speech.issue != null ||
            speech.phase == ModelPhase.ready) {
          final position = Scrollable.maybeOf(
            context,
            axis: Axis.vertical,
          )?.position;
          if (position != null && position.pixels > position.minScrollExtent) {
            unawaited(
              position.animateTo(
                position.minScrollExtent,
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOut,
              ),
            );
          }
        }
      }
    }
  }

  Future<void> _confirmRemove(LocalSpeech speech) async {
    final confirmed = await showDwoDialog<bool>(
      context: context,
      builder: (context) => DwoFormDialog(
        title: context.tr('删除语音模型？'),
        width: 400,
        onClose: () => Navigator.pop(context),
        actions: [
          const Spacer(),
          DwoButton(
            label: context.tr('取消'),
            onPressed: () => Navigator.pop(context),
          ),
          DwoButton(
            key: const ValueKey('speech-remove-confirm'),
            label: context.tr('确认删除'),
            variant: DwoButtonVariant.danger,
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
        child: Text(
          context.tr('将从本机移除 X-ASR，释放约 161 MiB。原始文件会保留，再次听写需重新下载或导入。'),
          style: DwoText.body.copyWith(
            color: context.dwo.textSecondary,
            height: 1.55,
          ),
        ),
      ),
    );
    if (mounted && confirmed == true) await speech.remove();
  }

  Future<void> _copy(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) showDwoToast(context, context.tr('已复制'));
    } catch (_) {
      if (mounted) showDwoToast(context, context.tr('复制失败，请重试'), isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final speech = ref.watch(localSpeechProvider);
    final dwo = context.dwo;
    final mobile = widget.mobile;
    return ListenableBuilder(
      listenable: speech,
      builder: (context, _) {
        final ready = speech.phase == ModelPhase.ready;
        final importing = speech.phase == ModelPhase.importing;
        final action = ready
            ? DwoButton(
                key: const ValueKey('speech-remove'),
                variant: DwoButtonVariant.danger,
                label: context.tr('删除模型'),
                onPressed: speech.busy ? null : () => _confirmRemove(speech),
              )
            : speech.phase == ModelPhase.downloading ||
                  (speech.canInstall && !_picking)
            ? SpeechDownloadButton(
                speech,
                onDownload: () {
                  setState(() => _pickerIssue = null);
                  unawaited(speech.download());
                },
              )
            : null;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SettingsRowsCard(
              rows: [
                _ModelRow(
                  icon: FLucideIcons.mic,
                  prominent: true,
                  title: 'X-ASR 480 ms',
                  description: context.tr('中英文混说 · 流式识别 · 本机 CPU'),
                  action: action,
                  details: _picking && !importing && !ready
                      ? Text(
                          context.tr('正在读取本地文件…'),
                          style: DwoText.body.copyWith(
                            color: dwo.textSecondary,
                          ),
                        )
                      : SpeechModelProgress(
                          speech,
                          pickerIssue: speech.canInstall ? _pickerIssue : null,
                        ),
                ),
                if (ready && !mobile && speech.modelPath != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 10,
                    ),
                    child: Row(
                      spacing: 10,
                      children: [
                        Icon(
                          FLucideIcons.folder,
                          size: 16,
                          color: dwo.textSecondary,
                        ),
                        Expanded(
                          child: SelectableText(
                            speech.modelPath!,
                            style: DwoText.bodySmall.copyWith(
                              color: dwo.textSecondary,
                            ),
                          ),
                        ),
                        Tooltip(
                          message: context.tr('复制安装路径'),
                          child: DwoIconButton(
                            variant: DwoIconButtonVariant.plain,
                            semanticLabel: context.tr('复制安装路径'),
                            icon: FLucideIcons.copy,
                            onPressed: () => _copy(speech.modelPath!),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 12, 4, 24),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 7,
                children: [
                  Icon(
                    FLucideIcons.shieldCheck,
                    size: 16,
                    color: dwo.textSecondary,
                  ),
                  Expanded(
                    child: Text(
                      context.tr('语音只在本机识别，不保存录音。听写时使用系统默认麦克风。'),
                      style: DwoText.bodySmall.copyWith(
                        color: dwo.textSecondary,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            SettingsSectionCard(
              title: context.tr(ready ? '离线安装说明' : '从本地导入'),
              rows: [
                _ModelRow(
                  icon: FLucideIcons.archive,
                  title: context.tr('原始压缩包'),
                  description: context.tr(
                    '选择官方 X-ASR 480 ms 的 .tar.bz2 文件，无需解压。',
                  ),
                  action: ready
                      ? null
                      : DwoButton(
                          key: const ValueKey('speech-import-archive'),
                          label: context.tr('选择压缩包'),
                          onPressed: speech.canInstall && !_picking
                              ? () => _pick(true)
                              : null,
                        ),
                ),
                _ModelRow(
                  icon: FLucideIcons.folderOpen,
                  title: context.tr('已解压的模型'),
                  description: context.tr(
                    mobile ? '在文件选择器中同时选中以下四个文件。' : '选择直接包含以下四个文件的文件夹。',
                  ),
                  action: ready
                      ? null
                      : DwoButton(
                          key: const ValueKey('speech-import-files'),
                          label: context.tr(mobile ? '选择四个文件' : '选择文件夹'),
                          onPressed: speech.canInstall && !_picking
                              ? () => _pick(false)
                              : null,
                        ),
                  details: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final name in LocalSpeech.fileNames)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: dwo.rowFill,
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            name,
                            style: DwoText.mono.copyWith(
                              fontSize: 12,
                              color: dwo.textSecondary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
              child: Text(
                context.tr(
                  '仅支持 X-ASR 480 ms 的 INT8 版（2026-06-05）。校验通过后会复制到应用目录，原文件保持不变。',
                ),
                style: DwoText.bodySmall.copyWith(
                  color: dwo.textSecondary,
                  height: 1.5,
                ),
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('speech-copy-url'),
                icon: const Icon(FLucideIcons.link, size: 15),
                label: Text(context.tr('复制官方下载链接')),
                onPressed: () => _copy(LocalSpeech.downloadUrl.toString()),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ModelRow extends StatelessWidget {
  const _ModelRow({
    required this.icon,
    required this.title,
    required this.description,
    this.details,
    this.action,
    this.prominent = false,
  });
  final IconData icon;
  final String title, description;
  final Widget? details, action;
  final bool prominent;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: DwoMetrics.settingsRowInset,
        vertical: 17,
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final narrow =
              box.maxWidth < 440 ||
              MediaQuery.textScalerOf(context).scale(14) > 19;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              Row(
                spacing: 12,
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: prominent
                          ? dwo.accent.withValues(alpha: .11)
                          : dwo.rowFill,
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Icon(
                      icon,
                      size: 20,
                      color: prominent ? dwo.accent : dwo.textSecondary,
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Text(
                          title,
                          style:
                              (prominent
                                      ? DwoText.dialogTitle
                                      : DwoText.rowTitle)
                                  .copyWith(color: dwo.textPrimary),
                        ),
                        Text(
                          description,
                          style: DwoText.bodySmall.copyWith(
                            color: dwo.textSecondary,
                            height: 1.45,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!narrow && action != null) action!,
                ],
              ),
              if (details != null)
                Padding(
                  padding: EdgeInsets.only(left: narrow ? 0 : 50),
                  child: details,
                ),
              if (narrow && action != null)
                Align(alignment: Alignment.centerLeft, child: action),
            ],
          );
        },
      ),
    );
  }
}
