import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../design/components/dwo_brand_mark.dart';
import '../../design/components/dwo_scroll_behavior.dart';
import '../../design/dwo_theme.dart';
import '../../design/tokens/dwo_typography.dart';
import '../../l10n/dwo_l10n.dart';
import '../shell/state/composer_state.dart';
import '../shell/widget/new_session_body.dart';
import '../shell/widget/shell_composer.dart';
import 'mobile_sheets.dart';

/// Mobile New Session empty state (Board 04 · Screen 11).
///
/// Reuses [NewSessionPromptSentence] with native mobile bottom sheet pickers,
/// plus quick-start prompt chips and the bottom mobile composer.
class MobileNewSessionBody extends ConsumerWidget {
  const MobileNewSessionBody({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    return Column(
      children: [
        Expanded(
          child: Center(
            child: dwoScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const DwoBrandMark(size: 46),
                  const SizedBox(height: 22),
                  NewSessionPromptSentence(
                    fontSize: 25,
                    lineHeight: 1.3,
                    wordGap: 8,
                    runSpacing: 8,
                    onPickProject: () => showMobileProjectPickerSheet(context),
                    onPickSection: () => showMobileSectionPickerSheet(context),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    context.tr('点虚线可切换项目，或选「不选择项目」直接建临时会话'),
                    textAlign: TextAlign.center,
                    style: DwoText.hint.copyWith(
                      fontSize: 12.5,
                      color: dwo.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 22),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _QuickPromptChip(
                        icon: FLucideIcons.sparkles,
                        label: context.tr('检查当前改动'),
                        onTap: () => ref
                            .read(composerProvider.notifier)
                            .setText(context.tr('帮我检查一下当前工作区的改动')),
                      ),
                      _QuickPromptChip(
                        icon: FLucideIcons.zap,
                        label: context.tr('总结今日进度'),
                        onTap: () => ref
                            .read(composerProvider.notifier)
                            .setText(context.tr('帮我总结一下今天的进度与待办')),
                      ),
                      _QuickPromptChip(
                        icon: FLucideIcons.squareTerminal,
                        label: context.tr('运行工作区测试'),
                        onTap: () => ref
                            .read(composerProvider.notifier)
                            .setText(context.tr('运行当前项目的测试并汇报结果')),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        const ShellComposerWrap(),
      ],
    );
  }
}

class _QuickPromptChip extends StatelessWidget {
  const _QuickPromptChip({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final isDark = context.isDark;
    return Material(
      color: isDark ? dwo.chatCodeSurface : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(999),
        side: BorderSide(color: dwo.borderSoft, width: 0.8),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              Icon(icon, size: 13.5, color: dwo.accent),
              Text(
                label,
                style: DwoText.bodySmall.copyWith(
                  fontSize: 12.5,
                  color: dwo.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
