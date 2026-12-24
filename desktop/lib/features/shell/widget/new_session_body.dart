import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../l10n/dwo_l10n.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../model/shell_models.dart';
import '../popup/shell_popup_trigger.dart';
import '../state/new_session_state.dart';
import 'shell_composer.dart';

/// 空态（`01 Project / 07 New Session` 的 `New Session Body`）。
///
/// 居中一行大字「在 dwoagent 的看板分区里做什么？」：项目名与主题名用 `$accent`，
/// 下面各压一条 1.5 高的虚线；再下面是同一个 [ShellComposer]。
class NewSessionBody extends StatelessWidget {
  const NewSessionBody({super.key});

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: DwoMetrics.shellPromptPadding,
      child: Column(
        children: [
          // 大字在「输入条以上」的那块里居中；输入条贴着内容区底边。
          Expanded(child: Center(child: NewSessionPromptSentence())),
          ShellComposerWrap(),
        ],
      ),
    );
  }
}

/// 桌面与移动端共用的新会话标题句（「在 X 的 Y 里做什么？」）。
///
/// 桌面端不传回调，使用 [ShellPopupTrigger] 弹出锚定浮层；移动端传入
/// [onPickProject] / [onPickSection] 弹出原生 BottomSheet。
class NewSessionPromptSentence extends ConsumerWidget {
  const NewSessionPromptSentence({
    super.key,
    this.onPickProject,
    this.onPickSection,
    this.fontSize,
    this.lineHeight,
    this.wordGap,
    this.runSpacing,
  });

  final VoidCallback? onPickProject;
  final VoidCallback? onPickSection;
  final double? fontSize;
  final double? lineHeight;
  final double? wordGap;
  final double? runSpacing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final project = ref.watch(newSessionProjectProvider);
    final topic = ref.watch(newSessionSectionProvider);
    final l10n = DwoL10n.of(context);
    final english = l10n.isEnglish;
    final topicLabel = l10n.t(topic);
    // 空串 = 选了「不选择项目」：这条待建的会话没有项目、也没有分区。
    final hasProject = project.isNotEmpty;

    Widget word(
      String text, {
      bool accent = false,
      bool dashed = false,
      bool lead = false,
      VoidCallback? onTap,
    }) => _PromptWord(
      text: text,
      accent: accent,
      dashed: dashed,
      lead: lead,
      fontSize: fontSize,
      lineHeight: lineHeight,
      wordGap: wordGap,
      onTap: onTap,
    );

    Widget picker(ShellPopup popup, String text, VoidCallback? onTap) {
      if (onTap != null) {
        return word(text, accent: true, dashed: true, lead: true, onTap: onTap);
      }
      return ShellPopupTrigger(
        popup: popup,
        builder: (context, state) =>
            word(text, accent: true, dashed: true, lead: true),
      );
    }

    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      runSpacing: runSpacing ?? DwoMetrics.shellPromptRunGap,
      children: english
          ? [
              word('What should we do'),
              if (hasProject) ...[
                word('in', lead: true),
                picker(ShellPopup.projectPicker, project, onPickProject),
                word("'s"),
                picker(ShellPopup.sectionPicker, topicLabel, onPickSection),
              ] else ...[
                word('in', lead: true),
                picker(ShellPopup.projectPicker, 'here', onPickProject),
              ],
              word('?'),
            ]
          : [
              word('在'),
              if (hasProject) ...[
                picker(ShellPopup.projectPicker, project, onPickProject),
                word('的', lead: true),
                picker(ShellPopup.sectionPicker, topicLabel, onPickSection),
                word('里做什么？', lead: true),
              ] else ...[
                picker(ShellPopup.projectPicker, '这', onPickProject),
                word('做什么？', lead: true),
              ],
            ],
    );
  }
}

/// 大字里的一"块"：文字 + 底下那条 1.5 高的标尺。
class _PromptWord extends StatelessWidget {
  const _PromptWord({
    required this.text,
    this.accent = false,
    this.dashed = false,
    this.lead = false,
    this.fontSize,
    this.lineHeight,
    this.wordGap,
    this.onTap,
  });

  final String text;
  final bool accent;
  final bool dashed;
  final bool lead;
  final double? fontSize;
  final double? lineHeight;
  final double? wordGap;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final content = Padding(
      padding: EdgeInsets.only(
        left: lead ? (wordGap ?? DwoMetrics.shellPromptWordGap) : 0,
      ),
      child: IntrinsicWidth(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 2,
          children: [
            Text(
              text,
              style: DwoText.shellPrompt.copyWith(
                fontSize: fontSize,
                height: lineHeight,
                color: accent ? dwo.accent : dwo.textPrimary,
              ),
            ),
            SizedBox(
              height: DwoMetrics.shellPromptRuleHeight,
              child: dashed
                  ? CustomPaint(painter: _DashedRule(color: dwo.textPrimary))
                  : null,
            ),
          ],
        ),
      ),
    );
    if (onTap == null) return content;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: content,
    );
  }
}

/// 1.5 高的虚线：固定 5.5px 一个周期（实 2.75 / 虚 2.75）。
///
/// 早先是按字宽取百分比，结果一个字的「这」和八个字符的 `dwoagent` 疏密不一样
/// —— 密度不该跟词长走。
class _DashedRule extends CustomPainter {
  const _DashedRule({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0) return;
    // 固定周期：虚线密度只跟这个常量有关，不随词的宽度变。
    final period = DwoMetrics.shellPromptRulePeriod;
    final dash = period / 2;
    final paint = Paint()..color = color;
    for (var x = 0.0; x < size.width; x += period) {
      canvas.drawRect(
        Rect.fromLTWH(x, 0, dash.clamp(0, size.width - x), size.height),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_DashedRule oldDelegate) => oldDelegate.color != color;
}
