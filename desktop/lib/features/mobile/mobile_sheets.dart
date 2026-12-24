import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../daemon/daemon_connection.dart';
import '../../design/components/dwo_step_spinner.dart';
import '../../design/components/dwo_scroll_to_selected.dart';
import '../../design/components/dwo_scroll_behavior.dart';
import '../../design/dwo_theme.dart';
import '../../design/tokens/dwo_typography.dart';
import '../../l10n/dwo_l10n.dart';
import '../connection/model/connection_profile.dart';
import '../connection/state/connection_controller.dart';
import '../settings/model/model_choices.dart';
import '../settings/state/settings_controller.dart';
import '../shell/model/context_budget.dart';
import '../shell/model/shell_models.dart';
import '../shell/state/chat_runtime.dart';
import '../shell/state/model_directory.dart';
import '../shell/state/model_options.dart';
import '../shell/state/new_session_state.dart';
import '../shell/state/shell_controller.dart';
import '../shell/widget/policy_style.dart';
import 'mobile_pairing.dart';
import 'mobile_tokens.dart';

part 'mobile_model_picker.dart';

/// Unified rounded-top mobile modal bottom sheet matching the v2 mobile spec.
Future<T?> showMobileBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = true,
}) {
  final dwo = context.dwo;
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: dwo.scrim,
    builder: (sheetContext) {
      final isDark = sheetContext.isDark;
      final sheetDwo = sheetContext.dwo;
      final media = MediaQuery.of(sheetContext);
      final viewInsets = media.viewInsets;
      final available = math.max(
        180.0,
        media.size.height - viewInsets.bottom - media.viewPadding.top,
      );
      final maxHeight = math.min(media.size.height * 0.86, available);
      return Padding(
        padding: EdgeInsets.only(bottom: viewInsets.bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: Container(
            decoration: BoxDecoration(
              color: isDark ? sheetDwo.chrome : Colors.white,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(31),
              ),
              border: Border(
                top: BorderSide(
                  color: isDark ? sheetDwo.border : sheetDwo.borderSoft,
                  width: 0.9,
                ),
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x14102036),
                  blurRadius: 16,
                  offset: Offset(0, -6),
                ),
              ],
            ),
            child: SafeArea(
              top: false,
              child: Material(
                type: MaterialType.transparency,
                child: builder(sheetContext),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class MobileSheetHeader extends StatelessWidget {
  const MobileSheetHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 10),
        Container(
          width: 38,
          height: 4.5,
          decoration: BoxDecoration(
            color: dwo.border,
            borderRadius: BorderRadius.circular(999),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 16, 10),
          child: Row(
            spacing: 8,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: DwoText.dialogTitle.copyWith(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: dwo.textPrimary,
                      ),
                    ),
                    if (subtitle case final text?)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          text,
                          style: DwoText.hint.copyWith(
                            color: dwo.textSecondary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              ?trailing,
              MobileCircleButton(
                icon: FLucideIcons.x,
                tooltip: context.tr('关闭'),
                size: 32,
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Policy selector bottom sheet (Confirm vs Full Access).
Future<void> showMobilePolicySheet(BuildContext context) =>
    showMobileBottomSheet<void>(
      context: context,
      builder: (_) => const _MobilePolicySheet(),
    );

class _MobilePolicySheet extends ConsumerWidget {
  const _MobilePolicySheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(shellControllerProvider.select((s) => s.policy));
    final controller = ref.read(shellControllerProvider.notifier);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MobileSheetHeader(title: context.tr('权限策略')),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
          child: Column(
            spacing: 10,
            children: [
              for (final option in const [
                ShellPolicy.confirm,
                ShellPolicy.fullAccess,
              ])
                _PolicyCard(
                  policy: option,
                  selected: option == policy,
                  onTap: () {
                    controller.setPolicy(option);
                    Navigator.of(context).pop();
                  },
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PolicyCard extends StatelessWidget {
  const _PolicyCard({
    required this.policy,
    required this.selected,
    required this.onTap,
  });

  final ShellPolicy policy;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final color = shellPolicyColor(context, policy);
    return Material(
      color: selected
          ? color.withValues(alpha: context.isDark ? 0.14 : 0.08)
          : dwo.rowFill,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? color.withValues(alpha: 0.45) : dwo.borderSoft,
            ),
          ),
          child: Row(
            spacing: 12,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(shellPolicyIcon(policy), size: 18, color: color),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    Text(
                      context.tr(policy.label),
                      style: DwoText.rowTitle.copyWith(
                        fontSize: 15,
                        color: dwo.textPrimary,
                      ),
                    ),
                    Text(
                      context.tr(policy.description),
                      style: DwoText.hint.copyWith(color: dwo.textSecondary),
                    ),
                  ],
                ),
              ),
              if (selected) Icon(FLucideIcons.check, size: 18, color: color),
            ],
          ),
        ),
      ),
    );
  }
}

/// Context window usage bottom sheet.
Future<void> showMobileContextSheet(BuildContext context) =>
    showMobileBottomSheet<void>(
      context: context,
      builder: (_) => const _MobileContextSheet(),
    );

class _MobileContextSheet extends ConsumerWidget {
  const _MobileContextSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final fixture = ref.read(shellControllerProvider.notifier).fixtureMode;
    final session = ref.watch(activeAcpSessionProvider);
    final hasSession = session != null || fixture;
    final usage = session?.usage ?? (fixture ? fixtureContextUsage : null);
    final budget = contextBudgetFor(
      settings: ref.watch(settingsControllerProvider).asData?.value,
      usage: usage,
      modelId: ref.watch(activeModelIdProvider),
    );
    final fraction = contextFraction(usage) ?? 0;
    final usedRaw = usage?['used'];
    final used = usedRaw is num && usedRaw > 0 ? usedRaw.toInt() : 0;
    final window = budget.windowTokens;
    final output = budget.outputTokens;
    final lastRequest = lastRequestUsageOf(usage);
    final cacheHitRate = lastRequest?.cacheHitRate;
    final tokenSpeed = lastRequest?.tokensPerSecond;
    final level = contextLevelOf(fraction, budget);
    final levelColor = contextLevelColor(dwo, level);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MobileSheetHeader(
          title: context.tr('上下文窗口'),
          subtitle: hasSession
              ? (window == null
                    ? formatTokenCount(used)
                    : '${formatTokenCount(used)} / ${formatTokenCount(window)}')
              : l10n.contextNoSession(),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 20, 22),
          child: hasSession
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 14,
                  children: [
                    Row(
                      children: [
                        Text(
                          formatContextPercent(fraction),
                          style: DwoText.pageTitleLarge.copyWith(
                            fontSize: 28,
                            color: levelColor,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        const Spacer(),
                        if (output != null)
                          Text(
                            l10n.contextReserved(formatTokenCount(output)),
                            style: DwoText.hint.copyWith(
                              color: dwo.textSecondary,
                            ),
                          ),
                      ],
                    ),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: SizedBox(
                        height: 10,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ColoredBox(color: dwo.borderSoft),
                            FractionallySizedBox(
                              alignment: Alignment.centerLeft,
                              widthFactor: fraction.clamp(0.0, 1.0),
                              child: ColoredBox(color: levelColor),
                            ),
                            if (budget.compactTokens != null &&
                                window != null &&
                                window > 0)
                              FractionallySizedBox(
                                alignment: Alignment.centerLeft,
                                widthFactor: (budget.compactTokens! / window)
                                    .clamp(0.0, 1.0),
                                child: Align(
                                  alignment: Alignment.centerRight,
                                  child: Container(
                                    width: 2,
                                    color: dwo.warning,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    if (cacheHitRate != null || tokenSpeed != null)
                      Row(
                        children: [
                          if (cacheHitRate != null)
                            Text(
                              l10n.contextCacheHit(
                                formatContextPercent(cacheHitRate),
                              ),
                              style: DwoText.hint.copyWith(
                                color: dwo.textSecondary,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          const Spacer(),
                          if (tokenSpeed != null)
                            Text(
                              formatTokenSpeed(tokenSpeed),
                              style: DwoText.hint.copyWith(
                                color: dwo.textSecondary,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                        ],
                      ),
                    if (session != null)
                      MobileSecondaryButton(
                        icon: FLucideIcons.archive,
                        label: context.tr('立即压缩上下文'),
                        height: 44,
                        onPressed: () {
                          Navigator.of(context).pop();
                          unawaited(
                            ref
                                .read(chatRuntimeProvider.notifier)
                                .compact(session.sessionId),
                          );
                        },
                      ),
                  ],
                )
              : Padding(
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                    l10n.contextNoSession(),
                    textAlign: TextAlign.center,
                    style: DwoText.body.copyWith(color: dwo.textSecondary),
                  ),
                ),
        ),
      ],
    );
  }
}

/// Session long-press action sheet (Pin, Rename, Regenerate Title, Move Section, Archive).
Future<void> showMobileSessionActionsSheet(
  BuildContext context, {
  required String sessionId,
  String? moveProjectId,
}) => showMobileBottomSheet<void>(
  context: context,
  builder: (_) => _MobileSessionActionsSheet(
    sessionId: sessionId,
    moveProjectId: moveProjectId,
  ),
);

class _MobileSessionActionsSheet extends ConsumerStatefulWidget {
  const _MobileSessionActionsSheet({
    required this.sessionId,
    this.moveProjectId,
  });

  final String sessionId;
  final String? moveProjectId;

  @override
  ConsumerState<_MobileSessionActionsSheet> createState() =>
      _MobileSessionActionsSheetState();
}

class _MobileSessionActionsSheetState
    extends ConsumerState<_MobileSessionActionsSheet> {
  bool _renaming = false;
  bool _moving = false;
  final _titleController = TextEditingController();

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final state = ref.watch(shellControllerProvider);
    final controller = ref.read(shellControllerProvider.notifier);
    final session = state.sessionById(widget.sessionId);
    if (session == null) return const SizedBox.shrink();
    final pinned = state.pinnedSessionIds.contains(widget.sessionId);

    void submitRename() {
      final name = _titleController.text.trim();
      if (name.isNotEmpty) {
        controller.renameSession(widget.sessionId, name);
      }
      Navigator.of(context).pop();
    }

    if (_renaming) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MobileSheetHeader(title: context.tr('修改标题')),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 14,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 11,
                  ),
                  decoration: BoxDecoration(
                    color: dwo.rowFill,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: dwo.borderSoft),
                  ),
                  child: TextField(
                    controller: _titleController,
                    autofocus: true,
                    onSubmitted: (_) => submitRename(),
                    cursorColor: dwo.accent,
                    style: DwoText.body.copyWith(color: dwo.textPrimary),
                    decoration: InputDecoration.collapsed(
                      hintText: context.tr('会话标题'),
                      hintStyle: DwoText.body.copyWith(
                        color: dwo.textSecondary,
                      ),
                    ),
                  ),
                ),
                Row(
                  spacing: 10,
                  children: [
                    Expanded(
                      child: MobileSecondaryButton(
                        label: context.tr('取消'),
                        height: 44,
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ),
                    Expanded(
                      child: MobilePrimaryButton(
                        label: context.tr('保存'),
                        height: 44,
                        radius: 13,
                        glow: false,
                        onPressed: submitRename,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      );
    }

    if (_moving && widget.moveProjectId != null) {
      final project = state.projects
          .where((p) => p.id == widget.moveProjectId)
          .firstOrNull;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MobileSheetHeader(title: context.tr('移动到分区')),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
              children: [
                for (final section
                    in project?.sections ?? const <ShellSection>[])
                  _SheetActionRow(
                    leading: Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: section.color,
                        shape: BoxShape.circle,
                      ),
                    ),
                    label: section.name,
                    onTap: () {
                      controller.moveSession(
                        sessionId: widget.sessionId,
                        sectionId: section.id,
                      );
                      Navigator.of(context).pop();
                    },
                  ),
              ],
            ),
          ),
        ],
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MobileSheetHeader(title: session.title),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _SheetActionRow(
                icon: FLucideIcons.pin,
                label: DwoL10n.of(context).pinAction(pinned),
                onTap: () {
                  controller.togglePinnedSession(widget.sessionId);
                  Navigator.of(context).pop();
                },
              ),
              _SheetActionRow(
                icon: FLucideIcons.pencil,
                label: context.tr('修改标题'),
                onTap: () {
                  _titleController.text = session.title;
                  _titleController.selection = TextSelection(
                    baseOffset: 0,
                    extentOffset: _titleController.text.length,
                  );
                  setState(() => _renaming = true);
                },
              ),
              _SheetActionRow(
                icon: FLucideIcons.sparkles,
                label: context.tr('重新生成标题'),
                onTap: () {
                  controller.regenerateSessionTitle(widget.sessionId);
                  Navigator.of(context).pop();
                },
              ),
              if (widget.moveProjectId != null)
                _SheetActionRow(
                  icon: FLucideIcons.arrowRightLeft,
                  label: context.tr('移动到分区'),
                  onTap: () => setState(() => _moving = true),
                ),
              Divider(height: 12, color: dwo.divider),
              _SheetActionRow(
                icon: FLucideIcons.archive,
                label: context.tr('归档'),
                danger: true,
                onTap: () {
                  controller.archiveSession(widget.sessionId);
                  Navigator.of(context).pop();
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Project long-press action sheet.
Future<void> showMobileProjectActionsSheet(
  BuildContext context, {
  required ShellProject project,
  required VoidCallback onOpenBoard,
}) => showMobileBottomSheet<void>(
  context: context,
  builder: (_) =>
      _MobileProjectActionsSheet(project: project, onOpenBoard: onOpenBoard),
);

class _MobileProjectActionsSheet extends ConsumerWidget {
  const _MobileProjectActionsSheet({
    required this.project,
    required this.onOpenBoard,
  });

  final ShellProject project;
  final VoidCallback onOpenBoard;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final controller = ref.read(shellControllerProvider.notifier);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MobileSheetHeader(title: project.name, subtitle: project.pwd),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _SheetActionRow(
                icon: FLucideIcons.columns3,
                label: context.tr('打开项目看板'),
                onTap: () {
                  Navigator.of(context).pop();
                  onOpenBoard();
                },
              ),
              _SheetActionRow(
                icon: FLucideIcons.messageSquarePlus,
                label: context.tr('新建会话'),
                onTap: () {
                  Navigator.of(context).pop();
                  final first = project.sections.firstOrNull;
                  if (first != null) {
                    controller.newSessionInSection(
                      projectId: project.id,
                      sectionId: first.id,
                    );
                  } else {
                    controller.selectNewSessionProject(project.name);
                    controller.addTab();
                  }
                },
              ),
              _SheetActionRow(
                icon: FLucideIcons.folderPlus,
                label: context.tr('新建分区'),
                onTap: () {
                  Navigator.of(context).pop();
                  controller.selectNewSessionProject(project.name);
                  controller.openDialog(ShellDialog.newSection);
                },
              ),
              _SheetActionRow(
                icon: FLucideIcons.pencil,
                label: context.tr('编辑项目'),
                onTap: () {
                  Navigator.of(context).pop();
                  controller.openProjectSettings(project.id);
                },
              ),
              Divider(height: 12, color: dwo.divider),
              _SheetActionRow(
                icon: FLucideIcons.trash2,
                label: context.tr('删除项目'),
                danger: true,
                onTap: () async {
                  Navigator.of(context).pop();
                  final ok = await showMobileConfirmDialog(
                    context,
                    title: context.tr('删除项目'),
                    message: project.name,
                    confirmLabel: context.tr('删除'),
                    danger: true,
                  );
                  if (ok == true) controller.deleteProject(project.id);
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Project picker bottom sheet for MobileNewSessionBody.
Future<void> showMobileProjectPickerSheet(BuildContext context) =>
    showMobileBottomSheet<void>(
      context: context,
      builder: (_) => const _MobileProjectPickerSheet(),
    );

class _MobileProjectPickerSheet extends ConsumerStatefulWidget {
  const _MobileProjectPickerSheet();

  @override
  ConsumerState<_MobileProjectPickerSheet> createState() =>
      _MobileProjectPickerSheetState();
}

class _MobileProjectPickerSheetState
    extends ConsumerState<_MobileProjectPickerSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final projects = ref.watch(
      shellControllerProvider.select((s) => s.projects),
    );
    final current = ref.watch(newSessionProjectProvider);
    final controller = ref.read(shellControllerProvider.notifier);
    final needle = _query.trim().toLowerCase();
    final matched = [
      for (final project in projects)
        if (needle.isEmpty || project.name.toLowerCase().contains(needle))
          project,
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MobileSheetHeader(title: context.tr('选择项目')),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: _SheetSearchInput(
            hint: context.tr('搜索项目'),
            onChanged: (v) => setState(() => _query = v),
          ),
        ),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 18),
            children: [
              _SheetActionRow(
                icon: FLucideIcons.messageSquare,
                label: context.tr('不选择项目'),
                subtitle: context.tr('直接创建临时会话'),
                selected: current.isEmpty,
                onTap: () {
                  controller.deselectProject();
                  Navigator.of(context).pop();
                },
              ),
              Divider(height: 12, color: dwo.divider),
              for (final project in matched)
                _SheetActionRow(
                  icon: FLucideIcons.folder,
                  label: project.name,
                  selected: project.name == current,
                  onTap: () {
                    controller.selectNewSessionProject(project.name);
                    Navigator.of(context).pop();
                  },
                ),
              Divider(height: 12, color: dwo.divider),
              _SheetActionRow(
                icon: FLucideIcons.folderPlus,
                label: context.tr('新建项目'),
                onTap: () {
                  Navigator.of(context).pop();
                  controller.openDialog(ShellDialog.newProject);
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Section picker bottom sheet for MobileNewSessionBody.
Future<void> showMobileSectionPickerSheet(BuildContext context) =>
    showMobileBottomSheet<void>(
      context: context,
      builder: (_) => const _MobileSectionPickerSheet(),
    );

class _MobileSectionPickerSheet extends ConsumerStatefulWidget {
  const _MobileSectionPickerSheet();

  @override
  ConsumerState<_MobileSectionPickerSheet> createState() =>
      _MobileSectionPickerSheetState();
}

class _MobileSectionPickerSheetState
    extends ConsumerState<_MobileSectionPickerSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final projects = ref.watch(
      shellControllerProvider.select((s) => s.projects),
    );
    final projectName = ref.watch(newSessionProjectProvider);
    final current = ref.watch(newSessionSectionProvider);
    final sections =
        projects.where((p) => p.name == projectName).firstOrNull?.sections ??
        const <ShellSection>[];
    final needle = _query.trim().toLowerCase();
    final matched = [
      for (final section in sections)
        if (needle.isEmpty || section.name.toLowerCase().contains(needle))
          section,
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MobileSheetHeader(title: context.tr('选择分区')),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: _SheetSearchInput(
            hint: context.tr('搜索分区'),
            onChanged: (v) => setState(() => _query = v),
          ),
        ),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 18),
            children: [
              for (final section in matched)
                _SheetActionRow(
                  leading: Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: section.color,
                      shape: BoxShape.circle,
                    ),
                  ),
                  label: section.name,
                  selected: section.name == current,
                  onTap: () {
                    ref
                        .read(newSessionSectionProvider.notifier)
                        .select(section.name);
                    Navigator.of(context).pop();
                  },
                ),
              Divider(height: 12, color: dwo.divider),
              _SheetActionRow(
                icon: FLucideIcons.plus,
                label: context.tr('新建分区'),
                onTap: () {
                  Navigator.of(context).pop();
                  ref
                      .read(shellControllerProvider.notifier)
                      .openDialog(ShellDialog.newSection);
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Shared computer picker for home and the current computer in settings.
Future<void> showMobileHostSwitcherSheet(
  BuildContext context, {
  VoidCallback? onManageDevices,
  VoidCallback? onOpenSettings,
}) => showMobileBottomSheet<void>(
  context: context,
  builder: (_) => _MobileHostSwitcherSheet(
    onManageDevices: onManageDevices,
    onOpenSettings: onOpenSettings,
  ),
);

class _MobileHostSwitcherSheet extends ConsumerStatefulWidget {
  const _MobileHostSwitcherSheet({this.onManageDevices, this.onOpenSettings});

  final VoidCallback? onManageDevices;
  final VoidCallback? onOpenSettings;

  @override
  ConsumerState<_MobileHostSwitcherSheet> createState() =>
      _MobileHostSwitcherSheetState();
}

class _MobileHostSwitcherSheetState
    extends ConsumerState<_MobileHostSwitcherSheet> {
  String? _error;

  String _routeLabel(BuildContext context, ConnectionProfile profile) {
    final host = Uri.tryParse(profile.address ?? '')?.host ?? '';
    if (host.isEmpty) return context.tr('已配对');
    final local =
        host.endsWith('.local') ||
        RegExp(r'^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.)').hasMatch(host);
    return context.tr(local ? '局域网直连' : '外网连接');
  }

  Future<void> _select(ConnectionProfile profile) async {
    final state = ref.read(connectionControllerProvider).asData?.value;
    if (state == null || state.pendingId != null) return;
    final online =
        ref.read(daemonControllerProvider).phase ==
        DaemonConnectionPhase.connected;
    if (state.activeId == profile.id && online) {
      Navigator.of(context).pop();
      return;
    }
    setState(() => _error = null);
    final result = await ref
        .read(connectionControllerProvider.notifier)
        .connect(profile);
    if (!mounted) return;
    if (result.ok) {
      Navigator.of(context).pop();
    } else {
      setState(() => _error = result.error ?? '无法连接到设备。');
    }
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final state = ref.watch(connectionControllerProvider).asData?.value;
    final daemon = ref.watch(daemonControllerProvider);
    final devices = state?.connections ?? const <ConnectionProfile>[];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MobileSheetHeader(title: context.tr('切换电脑')),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
            children: [
              for (final device in devices) ...[
                _HostSheetCard(
                  name: device.name,
                  subtitle: _routeLabel(context, device),
                  active: state?.activeId == device.id,
                  online:
                      state?.activeId == device.id &&
                      daemon.phase == DaemonConnectionPhase.connected,
                  connecting: state?.pendingId == device.id,
                  onTap: state?.pendingId == null
                      ? () => _select(device)
                      : null,
                ),
                const SizedBox(height: 8),
              ],
              if (_error case final message?)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    context.tr(message),
                    style: DwoText.bodySmall.copyWith(color: dwo.danger),
                  ),
                ),
              if (widget.onManageDevices != null)
                _SheetActionRow(
                  icon: FLucideIcons.monitorCog,
                  label: context.tr('管理电脑'),
                  onTap: () {
                    Navigator.of(context).pop();
                    widget.onManageDevices!();
                  },
                ),
              if (widget.onOpenSettings != null)
                KeyedSubtree(
                  key: const ValueKey('mobile-sidebar-settings'),
                  child: _SheetActionRow(
                    icon: FLucideIcons.settings,
                    label: context.tr('设置'),
                    onTap: () {
                      Navigator.of(context).pop();
                      widget.onOpenSettings!();
                    },
                  ),
                ),
              const SizedBox(height: 6),
              MobilePrimaryButton(
                icon: FLucideIcons.scanLine,
                label: context.tr('添加电脑'),
                height: 48,
                radius: 14,
                onPressed: state == null || state.pendingId != null
                    ? null
                    : () async {
                        final profile = await showMobileAddDeviceSheet(
                          context,
                          ref,
                        );
                        if (mounted && profile != null) {
                          unawaited(_select(profile));
                        }
                      },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _HostSheetCard extends StatelessWidget {
  const _HostSheetCard({
    required this.name,
    required this.subtitle,
    required this.active,
    required this.online,
    required this.connecting,
    this.onTap,
  });

  final String name;
  final String subtitle;
  final bool active;
  final bool online;
  final bool connecting;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final isDark = context.isDark;
    return Material(
      color: active
          ? dwo.accent.withValues(alpha: isDark ? 0.16 : 0.08)
          : (isDark ? dwo.surface.withValues(alpha: 0.65) : Colors.white),
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: active
                  ? dwo.accent.withValues(alpha: 0.45)
                  : dwo.borderSoft,
            ),
          ),
          child: Row(
            spacing: 12,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: dwo.badgeDefaultFill,
                  shape: BoxShape.circle,
                ),
                child: Icon(FLucideIcons.monitor, size: 17, color: dwo.accent),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.rowTitle.copyWith(
                        fontSize: 15,
                        color: dwo.textPrimary,
                      ),
                    ),
                    Row(
                      spacing: 6,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: online
                                ? dwo.statusOk
                                : connecting
                                ? dwo.warning
                                : dwo.textDisabled,
                            shape: BoxShape.circle,
                          ),
                        ),
                        Text(
                          connecting ? context.tr('正在连接…') : subtitle,
                          style: DwoText.hint.copyWith(
                            color: dwo.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (connecting)
                DwoStepSpinner(size: 16, color: dwo.accent)
              else if (active)
                Icon(FLucideIcons.check, size: 18, color: dwo.accent),
            ],
          ),
        ),
      ),
    );
  }
}

/// The home magnifier is scoped to projects on the connected computer.
Future<String?> showMobileSearchSheet(BuildContext context) =>
    showMobileBottomSheet<String>(
      context: context,
      builder: (_) => const _MobileProjectSearch(),
    );

class _MobileProjectSearch extends ConsumerStatefulWidget {
  const _MobileProjectSearch();

  @override
  ConsumerState<_MobileProjectSearch> createState() =>
      _MobileProjectSearchState();
}

class _MobileProjectSearchState extends ConsumerState<_MobileProjectSearch> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final projects = ref.watch(
      shellControllerProvider.select((s) => s.projects),
    );
    final found = projects
        .where(
          (p) =>
              p.name.toLowerCase().contains(_query) ||
              (p.pwd?.toLowerCase().contains(_query) ?? false),
        )
        .toList();
    final host = ref.watch(daemonControllerProvider).connection?.profile;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        MobileSheetHeader(title: context.tr('搜索项目'), subtitle: host?.name),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
          child: _SheetSearchInput(
            autofocus: true,
            hint: context.tr('输入项目名称'),
            onChanged: (text) =>
                setState(() => _query = text.trim().toLowerCase()),
          ),
        ),
        Flexible(
          child: found.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    context.tr('没有找到项目'),
                    style: DwoText.body.copyWith(
                      color: context.dwo.textSecondary,
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
                  shrinkWrap: true,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  itemCount: found.length,
                  itemBuilder: (context, i) => _SheetActionRow(
                    icon: FLucideIcons.folder,
                    label: found[i].name,
                    subtitle: found[i].pwd,
                    trailing: Icon(
                      FLucideIcons.chevronRight,
                      size: 16,
                      color: context.dwo.textSecondary,
                    ),
                    onTap: () => Navigator.of(context).pop(found[i].id),
                  ),
                ),
        ),
      ],
    );
  }
}

class _SheetSearchInput extends StatelessWidget {
  const _SheetSearchInput({
    required this.hint,
    required this.onChanged,
    this.autofocus = false,
  });

  final String hint;
  final ValueChanged<String> onChanged;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 13),
      decoration: BoxDecoration(
        color: dwo.rowFill,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        spacing: 8,
        children: [
          Icon(FLucideIcons.search, size: 15, color: dwo.textSecondary),
          Expanded(
            child: TextField(
              autofocus: autofocus,
              onChanged: onChanged,
              cursorColor: dwo.accent,
              style: DwoText.body.copyWith(color: dwo.textPrimary),
              decoration: InputDecoration.collapsed(
                hintText: hint,
                hintStyle: DwoText.body.copyWith(color: dwo.textSecondary),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SheetActionRow extends StatelessWidget {
  const _SheetActionRow({
    this.icon,
    this.leading,
    required this.label,
    this.subtitle,
    this.trailing,
    this.selected = false,
    this.danger = false,
    required this.onTap,
  });

  final IconData? icon;
  final Widget? leading;
  final String label;
  final String? subtitle;
  final Widget? trailing;
  final bool selected;
  final bool danger;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final fg = danger
        ? dwo.danger
        : selected
        ? dwo.accent
        : dwo.textPrimary;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              spacing: 12,
              children: [
                if (leading != null)
                  SizedBox(width: 20, child: Center(child: leading))
                else if (icon != null)
                  Icon(icon, size: 18, color: danger ? dwo.danger : fg),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DwoText.body.copyWith(
                          color: fg,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                      if (subtitle case final sub? when sub.isNotEmpty)
                        Text(
                          sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.hint.copyWith(
                            fontSize: 12,
                            color: dwo.textSecondary,
                          ),
                        ),
                    ],
                  ),
                ),
                if (trailing != null)
                  trailing!
                else if (selected)
                  Icon(FLucideIcons.check, size: 17, color: dwo.accent),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
