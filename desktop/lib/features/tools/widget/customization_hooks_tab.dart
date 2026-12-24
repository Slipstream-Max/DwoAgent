import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_scroll_page.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/components/dwo_switch.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../settings/state/management_state.dart';
import '../model/hooks_models.dart';
import '../model/tools_models.dart';
import '../state/hooks_controller.dart';
import 'customization_group.dart';

/// 定制页 → Hooks 分段：展示已解析的全局与工作区 Hooks（兼容 Claude Code / Codex JSON），
/// 支持独立开关、工作区 SHA-256 信任确认、以及唤起外部编辑器编辑 `hooks.json`。
class CustomizationHooksTab extends ConsumerWidget {
  const CustomizationHooksTab({super.key, this.asSliver = false});

  final bool asSliver;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final state = ref.watch(hooksControllerProvider);
    final controller = ref.read(hooksControllerProvider.notifier);
    final canOpen = ref.watch(managementSupportsProvider('hook.open'));
    final canTrust = ref.watch(managementSupportsProvider('hook.trust'));
    final canToggle =
        ref.watch(managementSupportsProvider('hook.set')) &&
        !ref.watch(managementStatusProvider('hooks')).busy;

    final grouped = state.grouped;
    final standardSize = MediaQuery.textScalerOf(context).scale(15) <= 15;
    // 只有一个元信息标签时不会换行，拖动滚动条可以直接定位。
    bool singleChip(HookItem hook) =>
        hook.matcher == null &&
        hook.ifRule == null &&
        !hook.isAsync &&
        !hook.isWorkspace &&
        hook.isTrusted;

    final notices = <Widget>[
      for (final src in state.errorSources)
        _NoticeBanner(
          icon: FLucideIcons.circleAlert,
          accent: dwo.danger,
          title: context.tr('hooks.json 解析失败'),
          subtitle: '${src.displayPath}\n${src.parseError}',
          actions: [
            if (canOpen)
              DwoButton(
                label: context.tr('打开修复'),
                variant: DwoButtonVariant.glass,
                size: DwoButtonSize.small,
                onPressed: () => controller.openInEditor(path: src.path),
              ),
          ],
        ),
      for (final src in state.untrustedSources)
        _NoticeBanner(
          key: ValueKey('hook-trust-banner:${src.path}'),
          icon: FLucideIcons.shieldAlert,
          accent: dwo.accent,
          title: context.tr(
            src.trustStatus == 'modified'
                ? '工作区 hooks.json 已变更，需重新信任'
                : '发现工作区 hooks.json，信任后才会执行',
          ),
          subtitle: src.displayPath,
          actions: [
            if (canOpen)
              DwoButton(
                label: context.tr('查看文件'),
                variant: DwoButtonVariant.glass,
                size: DwoButtonSize.small,
                onPressed: () => controller.openInEditor(path: src.path),
              ),
            DwoButton(
              key: ValueKey('hook-trust-btn:${src.path}'),
              label: context.tr('信任并启用'),
              variant: DwoButtonVariant.primary,
              size: DwoButtonSize.small,
              onPressed: canTrust
                  ? () => controller.setTrusted(src.path, trusted: true)
                  : null,
            ),
          ],
        ),
      if (state.allWarnings.isNotEmpty)
        _NoticeBanner(
          icon: FLucideIcons.triangleAlert,
          accent: dwo.textSecondary,
          title: context.tr('部分配置已忽略'),
          subtitle: state.allWarnings.join('\n'),
        ),
      if (grouped.isEmpty)
        CustomizationGroup(
          title: context.tr('已配置'),
          subtitle: state.globalFile.isNotEmpty
              ? contractHomePath(state.globalFile)
              : null,
          tooltip: state.globalFile.isNotEmpty ? state.globalFile : null,
          count: 0,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: DwoMetrics.cardInset,
              vertical: 22,
            ),
            child: Center(
              child: Text(
                context.tr('尚未配置 Hooks，点击右上角「编辑 hooks.json」添加'),
                textAlign: TextAlign.center,
                style: DwoText.toolsRowDesc.copyWith(color: dwo.textSecondary),
              ),
            ),
          ),
        ),
    ];
    final groups = <Widget>[
      for (final group in grouped)
        CustomizationGroup(
          asSliver: asSliver,
          key: ValueKey('hook-event-group:${group.meta.name}'),
          title: group.meta.name,
          subtitle: context.tr(group.meta.label),
          count: group.items.length,
          rows: DwoSliverCard(
            itemCount: group.items.length,
            itemExtent: standardSize && group.items.every(singleChip)
                ? DwoMetrics.toolsRowHeight
                : null,
            itemBuilder: (context, index) {
              final hook = group.items[index];
              return _HookRow(
                hook: hook,
                canToggle: canToggle,
                onToggle: (enabled) => controller.setEnabled(hook.id, enabled),
              );
            },
          ),
        ),
    ];
    if (!asSliver) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 18,
        children: [...notices, ...groups],
      );
    }
    final sections = [...notices.map(dwoSliverBox), ...groups];
    return SliverMainAxisGroup(
      slivers: [
        for (final (i, section) in sections.indexed) ...[
          if (i > 0) const SliverToBoxAdapter(child: SizedBox(height: 18)),
          section,
        ],
      ],
    );
  }
}

class _HookRow extends StatelessWidget {
  const _HookRow({
    required this.hook,
    required this.canToggle,
    required this.onToggle,
  });

  final HookItem hook;
  final bool canToggle;
  final ValueChanged<bool> onToggle;

  IconData _handlerIcon(String type) => switch (type) {
    'http' => FLucideIcons.globe,
    'prompt' => FLucideIcons.messageSquareText,
    'agent' => FLucideIcons.bot,
    _ => FLucideIcons.terminal,
  };

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final isMono = hook.handlerType == 'command' || hook.handlerType == 'http';

    return DwoHoverFill(
      cursor: MouseCursor.defer,
      color: dwo.rowFill,
      child: Container(
        constraints: const BoxConstraints(minHeight: DwoMetrics.toolsRowHeight),
        padding: const EdgeInsets.symmetric(
          horizontal: DwoMetrics.cardInset,
          vertical: 12,
        ),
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
                  _handlerIcon(hook.handlerType),
                  size: DwoMetrics.toolsRowTileIcon,
                  color: hook.enabled ? dwo.textPrimary : dwo.textSecondary,
                ),
              ),
            ),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: DwoMetrics.toolsRowTextGap + 2,
                children: [
                  Tooltip(
                    message: hook.summary,
                    waitDuration: const Duration(milliseconds: 400),
                    child: Text(
                      hook.summary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.toolsRowName.copyWith(
                        fontFamilyFallback: isMono
                            ? DwoFonts.monoFallback
                            : null,
                        color: hook.enabled
                            ? dwo.textPrimary
                            : dwo.textSecondary,
                      ),
                    ),
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      _MetaChip(label: hook.handlerType, mono: true),
                      if (hook.matcher != null)
                        _MetaChip(
                          label: 'matcher: ${hook.matcher}',
                          mono: true,
                        ),
                      if (hook.ifRule != null)
                        _MetaChip(label: 'if: ${hook.ifRule}', mono: true),
                      if (hook.isAsync)
                        const _MetaChip(label: 'async', mono: true),
                      if (hook.isWorkspace)
                        _MetaChip(
                          label: context.tr('工作区'),
                          highlight: !hook.isTrusted,
                        ),
                      if (!hook.isTrusted)
                        _MetaChip(label: context.tr('未信任'), highlight: true),
                    ],
                  ),
                ],
              ),
            ),
            DwoSwitch(
              key: ValueKey('hook-switch:${hook.id}'),
              value: hook.enabled,
              size: DwoSwitchSize.compact,
              onChanged: canToggle ? onToggle : null,
            ),
          ],
        ),
      ),
    );
  }
}

class _MetaChip extends StatelessWidget {
  const _MetaChip({
    required this.label,
    this.mono = false,
    this.highlight = false,
  });

  final String label;
  final bool mono;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
      decoration: BoxDecoration(
        color: highlight ? dwo.accent.withValues(alpha: 0.12) : dwo.glassInset,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: DwoText.hint.copyWith(
          fontSize: 10.5,
          fontFamilyFallback: mono ? DwoFonts.monoFallback : null,
          color: highlight ? dwo.accent : dwo.textSecondary,
        ),
      ),
    );
  }
}

class _NoticeBanner extends StatelessWidget {
  const _NoticeBanner({
    super.key,
    required this.icon,
    required this.accent,
    required this.title,
    required this.subtitle,
    this.actions = const [],
  });

  final IconData icon;
  final Color accent;
  final String title;
  final String subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return DwoGlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 10,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 16, color: accent),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 3,
              children: [
                Text(
                  title,
                  style: DwoText.bodySmall.copyWith(
                    fontWeight: FontWeight.w600,
                    color: dwo.textPrimary,
                  ),
                ),
                Text(
                  subtitle,
                  style: DwoText.hint.copyWith(
                    fontSize: 11.5,
                    fontFamilyFallback: DwoFonts.monoFallback,
                    color: dwo.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (actions.isNotEmpty)
            Wrap(spacing: 8, runSpacing: 6, children: actions),
        ],
      ),
    );
  }
}
