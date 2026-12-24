import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_scroll_page.dart';
import '../../../design/components/dwo_switch.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../settings/state/management_state.dart';
import '../dialog/skill_detail_dialog.dart';
import '../model/tools_models.dart';
import '../state/tools_controller.dart';
import 'customization_group.dart';

/// 定制页 → Skills 分段内容：按「已安装」+ 各「外置路径（节选）」分组展示，
/// 所有内置与外置技能均可独立开关。
class CustomizationSkillsTab extends ConsumerWidget {
  const CustomizationSkillsTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final state = ref.watch(visibleSkillsProvider);
    final controller = ref.read(toolsControllerProvider.notifier);
    final installed = state.installed;
    final externalGroups = state.groups;
    final hasQuery = state.query.trim().isNotEmpty;
    final canRemoveRef =
        ref.watch(managementSupportsProvider('skill.ref.del')) &&
        !ref.watch(managementStatusProvider('tools')).busy;

    if (hasQuery && installed.isEmpty && externalGroups.isEmpty) {
      return dwoSliverBox(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 28),
          child: Center(
            child: Text(
              context.tr('没有匹配的技能'),
              style: DwoText.toolsRowDesc.copyWith(color: dwo.textSecondary),
            ),
          ),
        ),
      );
    }

    DwoSliverCard? rows(List<ToolsSkill> skills) => skills.isEmpty
        ? null
        : DwoSliverCard(
            itemCount: skills.length,
            itemExtent: DwoMetrics.toolsRowHeight,
            itemBuilder: (_, i) => CustomizationSkillRow(
              key: ValueKey(skills[i].key),
              skill: skills[i],
            ),
          );

    final groups = <Widget>[
      if (!hasQuery || installed.isNotEmpty)
        CustomizationGroup(
          asSliver: true,
          rows: rows(installed),
          title: context.tr('已安装'),
          count: installed.length,
          child: installed.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: DwoMetrics.cardInset,
                    vertical: 22,
                  ),
                  child: Center(
                    child: Text(
                      context.tr('尚未安装技能，点击右上角「添加技能」导入或引用'),
                      style: DwoText.toolsRowDesc.copyWith(
                        color: dwo.textSecondary,
                      ),
                    ),
                  ),
                )
              : null,
        ),
      for (final group in externalGroups)
        CustomizationGroup(
          asSliver: true,
          rows: group.exists ? rows(group.skills) : null,
          key: ValueKey('ext-skill-group:${group.path}'),
          title: group.shortLabel,
          tooltip: group.fullPath,
          count: group.skills.length,
          trailing: Tooltip(
            message: context.tr('移除引用'),
            child: DwoIconButton(
              key: ValueKey('remove-skill-ref:${group.path}'),
              icon: FLucideIcons.x,
              variant: DwoIconButtonVariant.plain,
              size: 24,
              iconSize: 13.5,
              radius: 6,
              color: dwo.textSecondary,
              onPressed: canRemoveRef
                  ? () => controller.removeSkillRef(group.path)
                  : null,
            ),
          ),
          child: !group.exists
              ? Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: DwoMetrics.cardInset,
                    vertical: 16,
                  ),
                  child: Row(
                    spacing: 8,
                    children: [
                      Icon(
                        FLucideIcons.triangleAlert,
                        size: 14,
                        color: dwo.danger,
                      ),
                      Expanded(
                        child: Text(
                          context.tr('目录不存在或无法访问'),
                          style: DwoText.toolsRowDesc.copyWith(
                            color: dwo.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              : group.skills.isEmpty
              ? Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: DwoMetrics.cardInset,
                    vertical: 16,
                  ),
                  child: Text(
                    context.tr('此目录中未发现技能'),
                    style: DwoText.toolsRowDesc.copyWith(
                      color: dwo.textSecondary,
                    ),
                  ),
                )
              : null,
        ),
    ];
    return SliverMainAxisGroup(
      slivers: [
        for (final (i, group) in groups.indexed) ...[
          if (i > 0) const SliverToBoxAdapter(child: SizedBox(height: 18)),
          group,
        ],
      ],
    );
  }
}

/// 一行技能：图标块 40×40 → 名字 / 描述 → 独立开关 → chevron。
class CustomizationSkillRow extends ConsumerWidget {
  const CustomizationSkillRow({super.key, required this.skill});

  final ToolsSkill skill;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final controller = ref.read(toolsControllerProvider.notifier);
    final canToggle =
        ref.watch(managementSupportsProvider('skill.set')) &&
        !ref.watch(managementStatusProvider('tools')).busy;

    return DwoHoverFill(
      color: dwo.rowFill,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _openDetail(context, ref),
        child: Container(
          height: DwoMetrics.toolsRowHeight,
          padding: DwoMetrics.cardRowPadding,
          child: Row(
            spacing: DwoMetrics.toolsRowGap,
            children: [
              Container(
                width: DwoMetrics.toolsRowTile,
                height: DwoMetrics.toolsRowTile,
                decoration: BoxDecoration(
                  color: dwo.glassInset,
                  borderRadius: BorderRadius.circular(
                    DwoMetrics.toolsRowTileRadius,
                  ),
                ),
                child: Center(
                  child: Icon(
                    skill.managed
                        ? FLucideIcons.sparkles
                        : FLucideIcons.folderGit2,
                    size: DwoMetrics.toolsRowTileIcon,
                    color: skill.enabled ? dwo.textPrimary : dwo.textSecondary,
                  ),
                ),
              ),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: DwoMetrics.toolsRowTextGap,
                  children: [
                    Text(
                      skill.name,
                      style: DwoText.toolsRowName.copyWith(
                        color: skill.enabled
                            ? dwo.textPrimary
                            : dwo.textSecondary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (skill.description.isNotEmpty)
                      Text(
                        context.tr(skill.description),
                        style: DwoText.toolsRowDesc.copyWith(
                          color: dwo.textSecondary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
              ),
              Row(
                spacing: DwoMetrics.toolsRowTrailGap,
                children: [
                  DwoSwitch(
                    value: skill.enabled,
                    size: DwoSwitchSize.compact,
                    onChanged: canToggle
                        ? (enabled) => controller.setEnabled(skill.key, enabled)
                        : null,
                  ),
                  Icon(
                    FLucideIcons.chevronRight,
                    size: DwoMetrics.toolsRowChevron,
                    color: dwo.textSecondary,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openDetail(BuildContext context, WidgetRef ref) async {
    final controller = ref.read(toolsControllerProvider.notifier);
    controller.openSkill(skill.key);
    await showDwoDialog<void>(
      context: context,
      builder: (dialogContext) => SkillDetailDialog(
        name: skill.key,
        onClose: () => Navigator.of(dialogContext).pop(),
      ),
    );
    if (context.mounted) controller.backToList();
  }
}
