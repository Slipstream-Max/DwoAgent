import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../app_shell/client_platform.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_field.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../state/chat_runtime.dart';

/// 问卷卡片：**一次一题**（顶部 `问卷 i/n` 进度，底部 `上一问` / `下一问`），
/// 选项成排、每题留一个自由文本框；`跳过` / `发送` 随时可用。
///
/// daemon 通过原生 `questionnaire_requested` 事件发过来；回答或跳过走
/// `session.respond`。卡片由视图里的待答问卷驱动 ——
/// 答完、或被其它端处理掉，都会随视图更新自己消失。
class ChatQuestionnaireCard extends ConsumerStatefulWidget {
  const ChatQuestionnaireCard({
    super.key,
    required this.request,
    this.onSubmitted,
  });

  final AcpQuestionnaire request;
  final VoidCallback? onSubmitted;

  @override
  ConsumerState<ChatQuestionnaireCard> createState() =>
      _ChatQuestionnaireCardState();
}

class _ChatQuestionnaireCardState extends ConsumerState<ChatQuestionnaireCard> {
  late final List<TextEditingController> _texts = [
    for (final _ in widget.request.fields) TextEditingController(),
  ];
  late final List<Set<String>> _selections = [
    for (final _ in widget.request.fields) <String>{},
  ];
  bool _sending = false;
  bool _sent = false;
  String? _error;
  int _current = 0;

  @override
  void dispose() {
    for (final controller in _texts) {
      controller.dispose();
    }
    super.dispose();
  }

  /// 每题一条：写了字就用字，没写就用选中的选项（都没有就留空 → 未作答）。
  List<String> _answers() => [
    for (final (index, _) in widget.request.fields.indexed)
      _texts[index].text.trim().isNotEmpty
          ? _texts[index].text.trim()
          : _selections[index].join('、'),
  ];

  Future<void> _submit({required bool skip}) async {
    if (_sending || _sent) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await ref
          .read(chatRuntimeProvider.notifier)
          .questionnaire(widget.request, answers: skip ? null : _answers());
      if (mounted) {
        setState(() => _sent = true);
        widget.onSubmitted?.call();
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final fields = widget.request.fields;
    final mobile = ref.watch(mobileClientProvider);

    Widget button({
      required String label,
      required VoidCallback? onPressed,
      bool primary = false,
    }) {
      if (!mobile) {
        return DwoButton(
          label: label,
          variant: primary ? DwoButtonVariant.primary : DwoButtonVariant.glass,
          size: DwoButtonSize.small,
          onPressed: onPressed,
        );
      }
      // Unlike a desktop toolbar button, long options can span multiple lines.
      return TextButton(
        style: TextButton.styleFrom(
          minimumSize: const Size(44, 44),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          foregroundColor: primary ? dwo.onAccent : dwo.textPrimary,
          backgroundColor: primary ? dwo.accent : dwo.glassTrack,
          textStyle: DwoText.buttonSmall,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        onPressed: onPressed,
        child: Text(label, textAlign: TextAlign.center),
      );
    }

    final pages = [
      if (fields.length > 1) ...[
        button(
          label: context.tr('上一问'),
          onPressed: _sending || _sent || _current == 0
              ? null
              : () => setState(() => _current -= 1),
        ),
        button(
          label: context.tr('下一问'),
          onPressed: _sending || _sent || _current >= fields.length - 1
              ? null
              : () => setState(() => _current += 1),
        ),
      ],
    ];
    final actions = [
      button(
        label: context.tr('跳过'),
        onPressed: _sending || _sent ? null : () => _submit(skip: true),
      ),
      button(
        label: context.tr('发送'),
        primary: true,
        onPressed: _sending || _sent ? null : () => _submit(skip: false),
      ),
    ];
    Widget pair(List<Widget> items) => Row(
      mainAxisSize: MainAxisSize.min,
      spacing: DwoMetrics.shellChatItemGap,
      children: [for (final item in items) Flexible(child: item)],
    );

    return DwoGlassCard(
      padding: DwoMetrics.shellChatApprovalPadding,
      // 浮层得用不透的底：对话内容从底下过，玻璃底会把字透上来。
      fill: Color.alphaBlend(dwo.glassTrack, dwo.surface),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: DwoMetrics.shellChatItemGap,
        children: [
          Row(
            spacing: DwoMetrics.shellChatRowGap,
            children: [
              Icon(
                FLucideIcons.circleHelp,
                size: DwoMetrics.shellChatIcon,
                color: dwo.accent,
              ),
              Flexible(
                child: Text(
                  fields.length > 1
                      ? DwoL10n.of(context)
                            .questionnaireProgress(_current + 1, fields.length)
                      : context.tr('问卷'),
                  style: DwoText.shellChatTool.copyWith(color: dwo.accent),
                ),
              ),
              if (_sent)
                Text(
                  context.tr('已发送'),
                  style: DwoText.shellChatFoot.copyWith(
                    color: dwo.textSecondary,
                  ),
                ),
            ],
          ),
          if (fields.isNotEmpty) ...[
            Text(
              fields[_current].multiple
                  ? DwoL10n.of(context)
                        .multipleChoice(fields[_current].question)
                  : fields[_current].question,
              style: DwoText.shellChatBubble.copyWith(color: dwo.textPrimary),
            ),
            if (fields[_current].options.isNotEmpty)
              Wrap(
                spacing: DwoMetrics.shellChatRowGap,
                runSpacing: DwoMetrics.shellChatRowGap,
                children: [
                  for (final option in fields[_current].options)
                    button(
                      label: option,
                      primary: _selections[_current].contains(option),
                      onPressed: _sending || _sent
                          ? null
                          : () => setState(() {
                              final selected = _selections[_current];
                              if (!fields[_current].multiple) {
                                _selections[_current] =
                                    selected.contains(option)
                                    ? <String>{}
                                    : {option};
                                return;
                              }
                              final next = <String>{...selected};
                              if (!next.remove(option)) next.add(option);
                              _selections[_current] = next;
                            }),
                    ),
                ],
              ),
            DwoInput(
              controller: _texts[_current],
              hint: context.tr('或直接写答案'),
              textStyle: DwoText.shellChatBubble.copyWith(
                color: dwo.textPrimary,
              ),
            ),
          ],
          if (mobile)
            Wrap(
              alignment: WrapAlignment.end,
              spacing: DwoMetrics.shellChatItemGap,
              runSpacing: DwoMetrics.shellChatItemGap,
              children: [if (pages.isNotEmpty) pair(pages), pair(actions)],
            )
          else
            Row(
              spacing: DwoMetrics.shellChatItemGap,
              children: [...pages, const Spacer(), ...actions],
            ),
          if (_error != null)
            Semantics(
              liveRegion: true,
              child: Text(_error!, style: TextStyle(color: dwo.danger)),
            ),
        ],
      ),
    );
  }
}
