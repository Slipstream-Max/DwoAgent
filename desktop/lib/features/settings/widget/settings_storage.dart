import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../app_shell/client_platform.dart';
import '../../../app_shell/toast.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_control.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_scroll_page.dart';
import '../../../design/components/dwo_reveal.dart';
import '../../../design/components/dwo_row.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../shell/model/shell_models.dart';
import '../../shell/state/inbox_buckets.dart';
import '../../shell/state/shell_controller.dart';
import '../model/storage_models.dart';
import '../state/archived_sessions.dart';
import '../state/storage_controller.dart';
import 'settings_section_card.dart';

enum _SessionCleanupFilter { large, inactive }

const _allProjectsFilter = '__all__';
const _unassignedProjectFilter = '__unassigned__';

void _refreshStorage(WidgetRef ref) {
  if (!ref.context.mounted) return;
  ref.invalidate(storageSummaryProvider);
  ref.invalidate(storageSessionSizesProvider);
  ref.invalidate(archivedSessionsProvider);
}

/// 存储管理页上半部分。归档列表另外监听数据，避免搜索和体积统计相互触发重建。
class SettingsStorageSection extends ConsumerStatefulWidget {
  const SettingsStorageSection({super.key});

  @override
  ConsumerState<SettingsStorageSection> createState() =>
      _SettingsStorageSectionState();
}

class _SettingsStorageSectionState
    extends ConsumerState<SettingsStorageSection> {
  bool _vacuumBusy = false;
  bool _cleanLogsBusy = false;
  bool _openDirBusy = false;
  bool _sessionScanBusy = false;

  void _refresh() => _refreshStorage(ref);

  Future<void> _runVacuum() async {
    if (_vacuumBusy) return;
    final call = ref.read(storageRpcCallerProvider);
    if (call == null) return;
    setState(() => _vacuumBusy = true);
    try {
      final res = await call('storage.vacuum');
      final reclaimed = (res['reclaimedBytes'] as num?)?.toInt() ?? 0;
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .show(
            reclaimed > 0
                ? '${context.tr('数据库压缩完成，释放')} ${formatStorageBytes(reclaimed)}'
                : context.tr('数据库已是紧凑状态'),
          );
      _refresh();
    } catch (error) {
      if (mounted) {
        ref.read(toastProvider.notifier).show(error.toString(), isError: true);
      }
    } finally {
      if (mounted) setState(() => _vacuumBusy = false);
    }
  }

  Future<void> _cleanLogs(StorageLogsInfo logs) async {
    if (_cleanLogsBusy || logs.fileCount == 0) return;
    final call = ref.read(storageRpcCallerProvider);
    if (call == null) return;
    final confirmed = await _confirm(
      title: context.tr('清理日志'),
      body:
          '${context.tr('将清理')} ${logs.fileCount} ${context.tr('个日志文件')}（${formatStorageBytes(logs.bytes)}），${context.tr('正在写入的日志会尝试清空。')}',
      confirmLabel: context.tr('清理'),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _cleanLogsBusy = true);
    try {
      final res = await call('storage.log.del');
      final reclaimed = (res['reclaimedBytes'] as num?)?.toInt() ?? 0;
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .show('${context.tr('已清理日志，释放')} ${formatStorageBytes(reclaimed)}');
      _refresh();
    } catch (error) {
      if (mounted) {
        ref.read(toastProvider.notifier).show(error.toString(), isError: true);
      }
    } finally {
      if (mounted) setState(() => _cleanLogsBusy = false);
    }
  }

  Future<void> _openProfileDir() async {
    if (_openDirBusy) return;
    final call = ref.read(storageRpcCallerProvider);
    if (call == null) return;
    setState(() => _openDirBusy = true);
    try {
      await call('storage.open');
    } catch (error) {
      if (mounted) {
        ref.read(toastProvider.notifier).show(error.toString(), isError: true);
      }
    } finally {
      if (mounted) setState(() => _openDirBusy = false);
    }
  }

  Future<void> _openWorkspaceCleanupDialog(StorageSummary summary) async {
    final call = ref.read(storageRpcCallerProvider);
    final cleaned = await showDwoDialog<bool>(
      context: context,
      builder: (_) => _WorkspaceCleanupDialog(
        workspaces: summary.workspaces,
        onConfirm: (names) async {
          if (call == null) return false;
          final res = await call('storage.workspace.del', {
            'names': names,
            'orphansOnly': false,
          });
          final removed = (res['removedCount'] as num?)?.toInt() ?? 0;
          final reclaimed = (res['reclaimedBytes'] as num?)?.toInt() ?? 0;
          if (mounted) {
            ref
                .read(toastProvider.notifier)
                .show(
                  '${context.tr('已清理')} $removed ${context.tr('个工作区，释放')} ${formatStorageBytes(reclaimed)}',
                );
          }
          return removed > 0;
        },
      ),
    );
    if (cleaned == true) _refresh();
  }

  Future<void> _openSessionCleanupDialog(StorageSummary summary) async {
    if (_sessionScanBusy) return;
    final call = ref.read(storageRpcCallerProvider);
    var sessions = summary.activeSessions;
    if (!summary.sessionSizesIncluded) {
      // The page summary intentionally skips the expensive document/chunk
      // scan. Only this dialog needs the exact per-session sizes, so gather
      // them here (with a busy label on the button) instead of on first paint.
      setState(() => _sessionScanBusy = true);
      try {
        final sizes = await ref.read(storageSessionSizesProvider.future);
        if (!mounted || sizes == null) return;
        sessions = [
          for (final session in sessions)
            session.withDbBytes(sizes[session.sessionId] ?? 0),
        ];
      } catch (_) {
        if (mounted) {
          ref
              .read(toastProvider.notifier)
              .show(context.tr('会话体积统计失败，请重试。'), isError: true);
        }
        return;
      } finally {
        if (mounted) setState(() => _sessionScanBusy = false);
      }
    }
    if (!mounted) return;
    final changed = await showDwoDialog<bool>(
      context: context,
      builder: (_) => _SessionCleanupDialog(
        sessions: sessions,
        onArchive: (sessionIds) async {
          if (call == null || sessionIds.isEmpty) return false;
          final res = await call('session.set', {
            'ids': sessionIds,
            'archived': true,
          });
          final count = (res['archivedCount'] as num?)?.toInt() ?? 0;
          if (mounted && count > 0) {
            ref
                .read(toastProvider.notifier)
                .show('${context.tr('已归档')} $count ${context.tr('个会话')}');
          }
          return count > 0;
        },
      ),
    );
    if (changed == true) _refresh();
  }

  Future<bool?> _confirm({
    required String title,
    required String body,
    required String confirmLabel,
    bool danger = true,
  }) => showDwoDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final dwo = dialogContext.dwo;
      return Material(
        type: MaterialType.transparency,
        child: DwoDialogShell(
          title: title,
          onClose: () => Navigator.of(dialogContext).pop(false),
          actions: [
            const Spacer(),
            DwoButton(
              label: context.tr('取消'),
              onPressed: () => Navigator.of(dialogContext).pop(false),
            ),
            DwoButton(
              label: confirmLabel,
              variant: danger
                  ? DwoButtonVariant.danger
                  : DwoButtonVariant.primary,
              onPressed: () => Navigator.of(dialogContext).pop(true),
            ),
          ],
          children: [
            Text(body, style: DwoText.body.copyWith(color: dwo.textSecondary)),
          ],
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final summaryAsync = ref.watch(storageSummaryProvider);
    final summary = summaryAsync.asData?.value;
    // Only active sessions need the document/chunk scan for the cleanup count.
    final needsSizes =
        summary != null &&
        !summary.sessionSizesIncluded &&
        summary.sessions.any((session) => !session.archived);
    final sizesAsync = needsSizes
        ? ref.watch(storageSessionSizesProvider)
        : null;
    final sizes = sizesAsync?.asData?.value;
    final sizesReady = !needsSizes || sizes != null;
    final isLocal =
        ref.watch(daemonConnectionProvider)?.profile.isLocal ?? true;
    final isMobile = ref.watch(mobileClientProvider);

    final inactiveBefore = DateTime.now()
        .subtract(const Duration(days: 14))
        .millisecondsSinceEpoch;
    var activeCount = 0;
    var inactiveCount = 0;
    var largeCount = 0;
    for (final session in summary?.sessions ?? const <StorageSessionItem>[]) {
      if (session.archived) continue;
      activeCount++;
      if (session.updatedAtMs <= inactiveBefore) inactiveCount++;
      final bytes = sizes == null
          ? session.totalBytes
          : session.workspaceBytes + (sizes[session.sessionId] ?? 0);
      if (bytes >= 10 * 1024 * 1024) largeCount++;
    }
    final largeCountLabel = sizesReady
        ? '$largeCount ${l10n.t('个大体积')}'
        : sizesAsync?.hasError == true
        ? l10n.t('体积统计失败')
        : l10n.t('正在统计体积…');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 20,
      children: [
        // ── 1. 存储分布柱状图 ───────────────────────────────────────────────
        SettingsSectionCard(
          title: l10n.t('空间占用'),
          action: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              if (summary != null)
                Text(
                  '${l10n.t('总计')} ${formatStorageBytes(summary.totalBytes)}',
                  style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
                ),
              DwoButton(
                label: l10n.t('刷新'),
                icon: FLucideIcons.refreshCw,
                size: DwoButtonSize.small,
                onPressed: summaryAsync.isLoading ? null : _refresh,
              ),
            ],
          ),
          rows: [
            if (summary == null)
              _StorageRowShell(
                left: Text(
                  summaryAsync.hasError
                      ? l10n.t('存储信息暂时读不出来')
                      : l10n.t('正在统计空间占用…'),
                  style: DwoText.rowTitle.copyWith(color: dwo.textSecondary),
                ),
                right: const SizedBox.shrink(),
              )
            else
              _StorageBarChart(summary: summary),
          ],
        ),

        // ── 2. 维护与清理工具 ───────────────────────────────────────────────
        SettingsSectionCard(
          title: l10n.t('空间维护'),
          rows: [
            _ActionRow(
              title: l10n.t('压缩数据库'),
              subtitle: summary == null
                  ? l10n.t('整理 SQLite 空闲页并收缩磁盘体积')
                  : '${l10n.t('当前')} ${formatStorageBytes(summary.database.bytes)}'
                        ' · ${l10n.t('空闲页可回收约')} ${formatStorageBytes(summary.database.freelistBytes)}',
              child: DwoButton(
                key: const ValueKey('storage-vacuum'),
                label: l10n.t(_vacuumBusy ? '压缩中…' : '压缩数据库'),
                icon: FLucideIcons.database,
                size: DwoButtonSize.small,
                onPressed: summary == null || _vacuumBusy ? null : _runVacuum,
              ),
            ),
            _ActionRow(
              title: l10n.t('清理会话工作区'),
              subtitle: summary == null
                  ? l10n.t('清理内置 workspaces 下的独立会话工作区（不动外部项目目录）')
                  : '${l10n.t('仅内置会话目录')} · ${summary.workspaces.length} ${l10n.t('个')}（${formatStorageBytes(summary.categories.workspacesBytes)}）'
                        '· ${summary.orphanWorkspaces.length} ${l10n.t('个孤儿')}',
              child: DwoButton(
                key: const ValueKey('storage-clean-workspaces'),
                label: l10n.t('清理工作区'),
                icon: FLucideIcons.folderX,
                size: DwoButtonSize.small,
                onPressed: summary == null || summary.workspaces.isEmpty
                    ? null
                    : () => _openWorkspaceCleanupDialog(summary),
              ),
            ),
            _ActionRow(
              title: l10n.t('会话清理'),
              subtitle: summary == null
                  ? l10n.t('按大体积或久未活动筛选并批量归档会话')
                  : '$activeCount ${l10n.t('个活跃会话')} · '
                        '$largeCountLabel · '
                        '$inactiveCount ${l10n.t('个久未活动')}',
              child: DwoButton(
                key: const ValueKey('storage-clean-sessions'),
                label: l10n.t(_sessionScanBusy ? '统计中…' : '会话清理'),
                icon: FLucideIcons.listFilter,
                size: DwoButtonSize.small,
                onPressed:
                    summary == null || activeCount == 0 || _sessionScanBusy
                    ? null
                    : () => _openSessionCleanupDialog(summary),
              ),
            ),
            _ActionRow(
              title: l10n.t('清理日志'),
              subtitle: summary == null
                  ? l10n.t('删除历史运行日志释放空间')
                  : '${summary.logs.fileCount} ${l10n.t('个日志文件')}（${formatStorageBytes(summary.logs.bytes)}）',
              child: DwoButton(
                key: const ValueKey('storage-clean-logs'),
                label: l10n.t(_cleanLogsBusy ? '清理中…' : '清理日志'),
                icon: FLucideIcons.fileX,
                size: DwoButtonSize.small,
                onPressed:
                    summary == null ||
                        summary.logs.fileCount == 0 ||
                        _cleanLogsBusy
                    ? null
                    : () => _cleanLogs(summary.logs),
              ),
            ),
            if (!isMobile)
              _ActionRow(
                title: l10n.t('打开 Profile 目录'),
                subtitle: summary?.profileRoot.isNotEmpty == true
                    ? summary!.profileRoot
                    : l10n.t('在文件管理器中查看配置、数据库与技能目录'),
                monoSubtitle: summary?.profileRoot.isNotEmpty == true,
                child: DwoButton(
                  key: const ValueKey('storage-open-profile'),
                  label: l10n.t('打开目录'),
                  icon: FLucideIcons.folderOpen,
                  size: DwoButtonSize.small,
                  onPressed: !isLocal || _openDirBusy ? null : _openProfileDir,
                ),
              ),
          ],
        ),
      ],
    );
  }
}

// Searching changes the visible rows, not the project metadata. Build this
// index once per snapshot instead of scanning all sessions on each keystroke.
final _archiveIndexProvider = Provider.autoDispose((ref) {
  final summary = ref.watch(storageSummaryProvider).asData?.value;
  final shellProjects = ref.watch(
    shellControllerProvider.select((s) => s.projects),
  );
  final archivedMetaById = <String, StorageSessionItem>{
    for (final s in summary?.sessions ?? const <StorageSessionItem>[])
      if (s.archived) s.sessionId: s,
  };

  // 汇总可选项目（来自壳层项目 + 归档会话关联项目），保持顺序稳定。
  final projectNamesById = <String, String>{
    for (final ShellProject p in shellProjects) p.id: p.name,
    for (final s in archivedMetaById.values)
      if (s.projectId != null && s.projectName != null)
        s.projectId!: s.projectName!,
  };
  return (metadata: archivedMetaById, projects: projectNamesById);
});

/// The filter sees the full archive. Only rows near the viewport are mounted.
class SettingsArchivedSessionsSliver extends ConsumerStatefulWidget {
  const SettingsArchivedSessionsSliver({super.key});

  @override
  ConsumerState<SettingsArchivedSessionsSliver> createState() =>
      _ArchivedSessionsState();
}

class _ArchivedSessionsState
    extends ConsumerState<SettingsArchivedSessionsSliver> {
  bool _deleteAllArchivedBusy = false;
  String _projectFilter = _allProjectsFilter;
  String _searchQuery = '';

  void _refresh() => _refreshStorage(ref);

  Future<void> _deleteAllArchived(List<ArchivedSessionEntry> entries) async {
    if (_deleteAllArchivedBusy || entries.isEmpty) return;
    final l10n = DwoL10n.of(context);
    final confirmed = await showDwoDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final dwo = dialogContext.dwo;
        return Material(
          type: MaterialType.transparency,
          child: DwoDialogShell(
            title: l10n.t('删除全部归档会话'),
            onClose: () => Navigator.of(dialogContext).pop(false),
            actions: [
              const Spacer(),
              DwoButton(
                label: l10n.t('取消'),
                onPressed: () => Navigator.of(dialogContext).pop(false),
              ),
              DwoButton(
                key: const ValueKey('confirm-delete-all-archived'),
                label: l10n.t('删除全部'),
                variant: DwoButtonVariant.danger,
                onPressed: () => Navigator.of(dialogContext).pop(true),
              ),
            ],
            children: [
              Text(
                l10n.deleteAllArchivedConfirm(entries.length),
                style: DwoText.body.copyWith(color: dwo.textSecondary),
              ),
            ],
          ),
        );
      },
    );
    if (confirmed != true || !mounted) return;
    setState(() => _deleteAllArchivedBusy = true);
    try {
      await ref
          .read(shellControllerProvider.notifier)
          .deleteArchivedSessions(entries.map((entry) => entry.id));
      _refresh();
    } finally {
      if (mounted) setState(() => _deleteAllArchivedBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final archivedAsync = ref.watch(archivedSessionsProvider);
    final archivedEntries = archivedAsync.asData?.value;
    final archivedList = archivedEntries ?? const <ArchivedSessionEntry>[];
    final index = ref.watch(_archiveIndexProvider);
    final archivedMetaById = index.metadata;
    final projectNamesById = index.projects;
    final projectOptions = <(String id, String label)>[
      (_allProjectsFilter, l10n.t('全部项目')),
      (_unassignedProjectFilter, l10n.t('未归属项目')),
      for (final entry in projectNamesById.entries) (entry.key, entry.value),
    ];
    final selectedProjectOption = projectOptions.firstWhere(
      (opt) => opt.$1 == _projectFilter,
      orElse: () => projectOptions.first,
    );

    final query = _searchQuery.trim().toLowerCase();
    final filteredArchived =
        query.isEmpty && selectedProjectOption.$1 == _allProjectsFilter
        ? archivedList
        : archivedList
              .where((entry) {
                final meta = archivedMetaById[entry.id];
                if (selectedProjectOption.$1 == _unassignedProjectFilter) {
                  if (meta?.projectId != null) return false;
                } else if (selectedProjectOption.$1 != _allProjectsFilter) {
                  if (meta?.projectId != selectedProjectOption.$1) return false;
                }
                if (query.isNotEmpty) {
                  final hay =
                      '${entry.title} ${entry.id} ${meta?.projectName ?? ''}'
                          .toLowerCase();
                  if (!hay.contains(query)) return false;
                }
                return true;
              })
              .toList(growable: false);

    final filters = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: DwoMetrics.settingsHeadGap,
      children: [
        DwoSectionHead(
          title: l10n.t('归档的会话'),
          count: archivedList.isEmpty ? null : filteredArchived.length,
          actions: [
            DwoButton(
              key: const ValueKey('delete-all-archived'),
              label: l10n.t(_deleteAllArchivedBusy ? '删除中…' : '删除全部'),
              icon: FLucideIcons.trash2,
              variant: DwoButtonVariant.danger,
              size: DwoButtonSize.small,
              onPressed: archivedList.isEmpty || _deleteAllArchivedBusy
                  ? null
                  : () => _deleteAllArchived(archivedList),
            ),
          ],
        ),
        // 独立筛选栏：左搜索框 + 右项目下拉（不被下方列表卡片包裹）
        LayoutBuilder(
          builder: (context, constraints) {
            final narrow = constraints.maxWidth < 430;
            final searchBox = Container(
              height: 36,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: dwo.glassFill,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: dwo.borderSoft),
              ),
              child: Row(
                spacing: 8,
                children: [
                  Icon(FLucideIcons.search, size: 14, color: dwo.textSecondary),
                  Expanded(
                    child: TextField(
                      key: const ValueKey('archived-search-input'),
                      onChanged: (value) =>
                          setState(() => _searchQuery = value),
                      style: DwoText.bodySmall.copyWith(color: dwo.textPrimary),
                      decoration: InputDecoration(
                        isDense: true,
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.zero,
                        hintText: l10n.t('搜索归档会话…'),
                        hintStyle: DwoText.bodySmall.copyWith(
                          color: dwo.textDisabled,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
            final choice = DwoChoice(
              key: const ValueKey('archived-project-filter'),
              width: narrow ? 150 : 170,
              options: [for (final opt in projectOptions) opt.$2],
              value: selectedProjectOption.$2,
              onSelected: (label) {
                final match = projectOptions.firstWhere(
                  (opt) => opt.$2 == label,
                  orElse: () => projectOptions.first,
                );
                setState(() => _projectFilter = match.$1);
              },
              child: Container(
                height: 36,
                padding: EdgeInsets.symmetric(horizontal: narrow ? 10 : 12),
                decoration: BoxDecoration(
                  color: dwo.glassFill,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: dwo.borderSoft),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: [
                    Icon(
                      FLucideIcons.folder,
                      size: 14,
                      color: dwo.textSecondary,
                    ),
                    ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: narrow ? 88 : 120),
                      child: Text(
                        selectedProjectOption.$2,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DwoText.bodySmall.copyWith(
                          color: dwo.textPrimary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    Icon(
                      FLucideIcons.chevronDown,
                      size: 14,
                      color: dwo.textSecondary,
                    ),
                  ],
                ),
              ),
            );
            return Row(
              spacing: 10,
              children: [
                if (narrow)
                  Expanded(child: searchBox)
                else
                  SizedBox(width: 220, child: searchBox),
                if (!narrow) const Spacer(),
                choice,
              ],
            );
          },
        ),
      ],
    );
    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(
              top: 20,
              bottom: DwoMetrics.settingsHeadGap,
            ),
            child: filters,
          ),
        ),
        if (filteredArchived.isEmpty)
          SliverToBoxAdapter(
            child: SettingsRowsCard(
              rows: [
                _StorageRowShell(
                  left: Text(
                    l10n.t(
                      archivedEntries == null
                          ? archivedAsync.hasError
                                ? '归档列表暂时读不出来'
                                : '加载中…'
                          : archivedEntries.isEmpty
                          ? '还没有归档的会话'
                          : '没有匹配的归档会话',
                    ),
                    style: DwoText.rowTitle.copyWith(color: dwo.textSecondary),
                  ),
                  right: const SizedBox.shrink(),
                ),
              ],
            ),
          )
        else
          DwoSliverCard(
            itemCount: filteredArchived.length,
            extentForIndex: MediaQuery.textScalerOf(context).scale(15) > 15
                ? null
                : (i) => _archiveRowHeight(
                    archivedMetaById[filteredArchived[i].id],
                  ),
            itemBuilder: (context, i) {
              final entry = filteredArchived[i];
              return _ArchivedStorageRow(
                key: ValueKey(entry.id),
                entry: entry,
                meta: archivedMetaById[entry.id],
                onMutated: _refresh,
              );
            },
          ),
      ],
    );
  }
}

double _archiveRowHeight(StorageSessionItem? meta) => meta?.projectName != null
    ? DwoMetrics.settingsRowTallHeight
    : DwoMetrics.settingsRowHeight;

/// 顶部横向 Liquid Glass 分段圆柱条：
/// 纤细通透的液态玻璃水平圆柱（顶部镜面高光、底缘折射回光、柔和透射彩影与细腻椭圆截面），
/// 下方配五分类图例（颜色点、名称、体积、占比）。
class _StorageBarChart extends StatelessWidget {
  const _StorageBarChart({required this.summary});

  final StorageSummary summary;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final c = summary.categories;
    final isDark = dwo.brightness == Brightness.dark;

    // 亮色使用清透的 Apple / macOS 液态玻璃亮色系，避免压暗发闷；暗色略提纯保持通透。
    final segments = <_CylinderSegment>[
      _CylinderSegment(
        label: l10n.t('会话'),
        bytes: c.sessionsBytes,
        color: isDark ? const Color(0xFF5FA8FF) : const Color(0xFF4F93FF),
      ),
      _CylinderSegment(
        label: l10n.t('工作区'),
        bytes: c.workspacesBytes,
        color: isDark ? const Color(0xFF4CD696) : const Color(0xFF34C77B),
      ),
      _CylinderSegment(
        label: l10n.t('技能'),
        bytes: c.skillsBytes,
        color: isDark ? const Color(0xFFB38CFF) : const Color(0xFF9B6BFF),
      ),
      _CylinderSegment(
        label: l10n.t('附件'),
        bytes: c.attachmentsBytes,
        color: isDark ? const Color(0xFFFFB55A) : const Color(0xFFFFA940),
      ),
      _CylinderSegment(
        label: l10n.t('日志'),
        bytes: c.logsBytes,
        color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF9AA8BC),
      ),
    ];

    final total = summary.totalBytes <= 0 ? 1 : summary.totalBytes;

    return Padding(
      padding: const EdgeInsets.fromLTRB(
        DwoMetrics.settingsRowInset,
        14,
        DwoMetrics.settingsRowInset,
        16,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          SizedBox(
            height: 48,
            child: DwoReveal(
              key: ValueKey(
                'storage-bars-${summary.totalBytes}-${summary.categories.sessionsBytes}-${summary.categories.workspacesBytes}',
              ),
              child: RepaintBoundary(
                child: _HorizontalCylinderChart(
                  segments: segments,
                  totalBytes: summary.totalBytes,
                  isDark: isDark,
                  emptyColor: dwo.glassTrack,
                  rimColor: dwo.borderSoft,
                ),
              ),
            ),
          ),
          // 五分类图例（颜色圆点 + 分类名 + 体积 + 占比）
          Wrap(
            spacing: 18,
            runSpacing: 10,
            children: [
              for (final seg in segments)
                _StorageLegendItem(
                  label: seg.label,
                  sizeText: formatStorageBytes(seg.bytes),
                  percentText: seg.bytes <= 0
                      ? '0%'
                      : ((seg.bytes * 100) / total) < 1
                      ? '<1%'
                      : '${((seg.bytes * 100) / total).round()}%',
                  color: seg.color,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _CylinderSegment {
  const _CylinderSegment({
    required this.label,
    required this.bytes,
    required this.color,
  });

  final String label;
  final int bytes;
  final Color color;
}

class _HorizontalCylinderChart extends StatelessWidget {
  const _HorizontalCylinderChart({
    required this.segments,
    required this.totalBytes,
    required this.isDark,
    required this.emptyColor,
    required this.rimColor,
  });

  final List<_CylinderSegment> segments;
  final int totalBytes;
  final bool isDark;
  final Color emptyColor;
  final Color rimColor;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        final layout = _computeCylinderLayout(
          width,
          height,
          segments,
          totalBytes,
        );
        return Stack(
          children: [
            Positioned.fill(
              child: CustomPaint(
                painter: _HorizontalCylinderPainter(
                  layout: layout,
                  isDark: isDark,
                  emptyColor: emptyColor,
                  rimColor: rimColor,
                ),
              ),
            ),
            for (final slice in layout.slices)
              Positioned(
                left: (slice.startX - layout.rx).clamp(0.0, width),
                top: layout.top,
                width: ((slice.endX - slice.startX) + layout.rx).clamp(
                  0.0,
                  width,
                ),
                height: layout.cylHeight,
                child: Tooltip(
                  message:
                      '${slice.segment.label} · ${formatStorageBytes(slice.segment.bytes)}',
                  child: const SizedBox.expand(),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _CylinderSlice {
  const _CylinderSlice({
    required this.segment,
    required this.startX,
    required this.endX,
  });

  final _CylinderSegment segment;
  final double startX;
  final double endX;
}

class _CylinderLayout {
  const _CylinderLayout({
    required this.top,
    required this.cylHeight,
    required this.rx,
    required this.ry,
    required this.leftX,
    required this.rightX,
    required this.slices,
  });

  final double top;
  final double cylHeight;
  final double rx;
  final double ry;
  final double leftX;
  final double rightX;
  final List<_CylinderSlice> slices;

  double get bottom => top + cylHeight;
  double get cy => top + ry;
}

_CylinderLayout _computeCylinderLayout(
  double width,
  double height,
  List<_CylinderSegment> segments,
  int totalBytes,
) {
  final cylHeight = (height - 18).clamp(24.0, 30.0);
  final ry = cylHeight / 2;
  final rx = (cylHeight * 0.26).clamp(6.5, 9.0);
  final top = ((height - cylHeight) / 2 - 2).clamp(2.0, height);
  final leftX = rx + 4;
  final rightX = math.max(leftX + 20, width - rx - 4);
  final bodyLen = rightX - leftX;

  final active = [
    for (final s in segments)
      if (s.bytes > 0) s,
  ];
  if (active.isEmpty || totalBytes <= 0) {
    return _CylinderLayout(
      top: top,
      cylHeight: cylHeight,
      rx: rx,
      ry: ry,
      leftX: leftX,
      rightX: rightX,
      slices: const [],
    );
  }

  // 给小占比段一个最小可见宽度，确保每段圆柱截面都清晰可辨。
  final minSlice = math.min(14.0, bodyLen / (active.length * 2.8));
  final rawWidths = [
    for (final s in active)
      math.max(minSlice, bodyLen * (s.bytes / totalBytes)),
  ];
  final rawSum = rawWidths.fold<double>(0, (a, b) => a + b);
  final scale = rawSum > 0 ? bodyLen / rawSum : 1.0;

  final slices = <_CylinderSlice>[];
  var cursor = leftX;
  for (var i = 0; i < active.length; i++) {
    final w = i == active.length - 1 ? rightX - cursor : rawWidths[i] * scale;
    final next = (cursor + w).clamp(cursor, rightX);
    slices.add(_CylinderSlice(segment: active[i], startX: cursor, endX: next));
    cursor = next;
  }
  return _CylinderLayout(
    top: top,
    cylHeight: cylHeight,
    rx: rx,
    ry: ry,
    leftX: leftX,
    rightX: rightX,
    slices: slices,
  );
}

class _HorizontalCylinderPainter extends CustomPainter {
  const _HorizontalCylinderPainter({
    required this.layout,
    required this.isDark,
    required this.emptyColor,
    required this.rimColor,
  });

  final _CylinderLayout layout;
  final bool isDark;
  final Color emptyColor;
  final Color rimColor;

  Color _tone(Color base, double delta) {
    final hsl = HSLColor.fromColor(base);
    return hsl
        .withLightness((hsl.lightness + delta).clamp(0.08, 0.97))
        .toColor();
  }

  Color _blendWhite(Color base, double amount) =>
      Color.lerp(base, Colors.white, amount) ?? base;

  Path _segmentBodyPath(double startX, double endX) {
    final leftRect = Rect.fromCenter(
      center: Offset(startX, layout.cy),
      width: layout.rx * 2,
      height: layout.cylHeight,
    );
    final rightRect = Rect.fromCenter(
      center: Offset(endX, layout.cy),
      width: layout.rx * 2,
      height: layout.cylHeight,
    );
    return Path()
      ..moveTo(startX, layout.top)
      ..lineTo(endX, layout.top)
      ..arcTo(rightRect, -math.pi / 2, math.pi, false)
      ..lineTo(startX, layout.bottom)
      ..arcTo(leftRect, math.pi / 2, math.pi, false)
      ..close();
  }

  void _paintCausticGlow(
    Canvas canvas,
    double startX,
    double endX,
    Color base,
  ) {
    final glowRect = Rect.fromLTRB(
      startX - layout.rx * 0.4,
      layout.bottom - 3,
      endX + layout.rx * 0.4,
      layout.bottom + 7,
    );
    canvas.drawOval(
      glowRect,
      Paint()
        ..color = base.withValues(alpha: isDark ? 0.24 : 0.20)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
    );
  }

  void _paintBodyFill(Canvas canvas, double startX, double endX, Color base) {
    final path = _segmentBodyPath(startX, endX);
    final rect = Rect.fromLTRB(
      startX - layout.rx,
      layout.top,
      endX + layout.rx,
      layout.bottom,
    );
    final colors = isDark
        ? [
            _blendWhite(base, 0.34).withValues(alpha: 0.78),
            _blendWhite(base, 0.16).withValues(alpha: 0.72),
            base.withValues(alpha: 0.68),
            _tone(base, -0.09).withValues(alpha: 0.78),
            _blendWhite(base, 0.20).withValues(alpha: 0.64),
          ]
        : [
            _blendWhite(base, 0.52).withValues(alpha: 0.86),
            _blendWhite(base, 0.28).withValues(alpha: 0.78),
            _blendWhite(base, 0.08).withValues(alpha: 0.76),
            base.withValues(alpha: 0.82),
            _blendWhite(base, 0.34).withValues(alpha: 0.74),
          ];
    final gradient = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: colors,
      stops: const [0.0, 0.24, 0.54, 0.84, 1.0],
    );
    canvas.drawPath(path, Paint()..shader = gradient.createShader(rect));
  }

  void _paintSeamRing(
    Canvas canvas,
    double x,
    Color leftColor,
    Color rightColor,
  ) {
    final seamRect = Rect.fromCenter(
      center: Offset(x, layout.cy),
      width: layout.rx * 2,
      height: layout.cylHeight,
    );
    // 轻盈的半透明玻璃切面，带细微折射亮环而非厚重暗线。
    canvas.drawOval(
      seamRect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withValues(alpha: isDark ? 0.16 : 0.34),
            _blendWhite(
              rightColor,
              0.35,
            ).withValues(alpha: isDark ? 0.12 : 0.18),
            Colors.white.withValues(alpha: isDark ? 0.10 : 0.24),
          ],
        ).createShader(seamRect),
    );

    // 背面轻弧（透视）
    canvas.drawArc(
      seamRect,
      -math.pi / 2,
      math.pi,
      false,
      Paint()
        ..color = Colors.white.withValues(alpha: isDark ? 0.20 : 0.42)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.85,
    );

    // 正面折射分隔弧：极细的色体边线 + 紧贴的亮白折射边
    canvas.drawArc(
      seamRect,
      math.pi / 2,
      math.pi,
      false,
      Paint()
        ..color = _tone(
          leftColor,
          -0.10,
        ).withValues(alpha: isDark ? 0.40 : 0.28)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );
    canvas.drawArc(
      seamRect.shift(const Offset(0.9, 0)),
      math.pi / 2,
      math.pi,
      false,
      Paint()
        ..color = Colors.white.withValues(alpha: isDark ? 0.42 : 0.72)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9,
    );
  }

  void _paintEndCap(Canvas canvas, double x, Color base) {
    final capRect = Rect.fromCenter(
      center: Offset(x, layout.cy),
      width: layout.rx * 2,
      height: layout.cylHeight,
    );
    // 右侧通透玻璃端盖：明亮斜向折射渐变 + 锐利白镜面边缘。
    final capShader = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        _blendWhite(base, isDark ? 0.44 : 0.72).withValues(alpha: 0.92),
        _blendWhite(base, isDark ? 0.16 : 0.36).withValues(alpha: 0.84),
        _blendWhite(base, isDark ? 0.06 : 0.22).withValues(alpha: 0.86),
      ],
      stops: const [0.0, 0.52, 1.0],
    ).createShader(capRect);
    canvas.drawOval(capRect, Paint()..shader = capShader);

    canvas.drawOval(
      capRect,
      Paint()
        ..color = Colors.white.withValues(alpha: isDark ? 0.50 : 0.88)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (layout.slices.isEmpty) {
      _paintBodyFill(canvas, layout.leftX, layout.rightX, emptyColor);
      _paintEndCap(canvas, layout.rightX, emptyColor);
      return;
    }

    final fullBodyPath = _segmentBodyPath(layout.leftX, layout.rightX);

    // 1. 底部彩色光晕
    for (final slice in layout.slices) {
      _paintCausticGlow(canvas, slice.startX, slice.endX, slice.segment.color);
    }

    // 2. 玻璃管底衬（半透明毛玻璃感）
    canvas.drawPath(
      fullBodyPath,
      Paint()..color = Colors.white.withValues(alpha: isDark ? 0.08 : 0.55),
    );

    // 3. 从左到右绘制液态彩色段
    for (final slice in layout.slices) {
      _paintBodyFill(canvas, slice.startX, slice.endX, slice.segment.color);
    }

    // 4. Liquid Glass 贯穿式顶部镜面反光带 + 底部细折射回光
    canvas.save();
    canvas.clipPath(fullBodyPath);
    final topSpecular = RRect.fromRectAndRadius(
      Rect.fromLTRB(
        layout.leftX - layout.rx * 0.4,
        layout.top + 2.0,
        layout.rightX + layout.rx * 0.4,
        layout.top + layout.cylHeight * 0.36,
      ),
      Radius.circular(layout.cylHeight * 0.2),
    );
    canvas.drawRRect(
      topSpecular,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withValues(alpha: isDark ? 0.46 : 0.72),
            Colors.white.withValues(alpha: isDark ? 0.12 : 0.22),
            Colors.white.withValues(alpha: 0.0),
          ],
          stops: const [0.0, 0.55, 1.0],
        ).createShader(topSpecular.outerRect),
    );

    final bottomRefraction = Rect.fromLTRB(
      layout.leftX - layout.rx,
      layout.bottom - layout.cylHeight * 0.22,
      layout.rightX + layout.rx,
      layout.bottom,
    );
    canvas.drawRect(
      bottomRefraction,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withValues(alpha: 0.0),
            Colors.white.withValues(alpha: isDark ? 0.22 : 0.42),
          ],
        ).createShader(bottomRefraction),
    );
    canvas.restore();

    // 5. 绘制段与段之间的液态玻璃椭圆截面
    for (var i = 0; i < layout.slices.length - 1; i++) {
      final current = layout.slices[i];
      final next = layout.slices[i + 1];
      _paintSeamRing(
        canvas,
        current.endX,
        current.segment.color,
        next.segment.color,
      );
    }

    // 6. 左端面柔和透视亮弧
    final leftRect = Rect.fromCenter(
      center: Offset(layout.leftX, layout.cy),
      width: layout.rx * 2,
      height: layout.cylHeight,
    );
    canvas.drawArc(
      leftRect,
      -math.pi / 2,
      math.pi,
      false,
      Paint()
        ..color = Colors.white.withValues(alpha: isDark ? 0.24 : 0.52)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9,
    );

    // 7. 右侧通透椭圆端面
    _paintEndCap(canvas, layout.rightX, layout.slices.last.segment.color);

    // 8. 外层玻璃镜面描边（顶部偏亮白，底缘轻透）
    final outlineRect = Rect.fromLTRB(
      layout.leftX - layout.rx,
      layout.top,
      layout.rightX + layout.rx,
      layout.bottom,
    );
    canvas.drawPath(
      fullBodyPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withValues(alpha: isDark ? 0.52 : 0.90),
            rimColor.withValues(alpha: isDark ? 0.35 : 0.45),
            Colors.white.withValues(alpha: isDark ? 0.28 : 0.72),
          ],
        ).createShader(outlineRect)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0,
    );
  }

  @override
  bool shouldRepaint(covariant _HorizontalCylinderPainter oldDelegate) {
    final previous = oldDelegate.layout;
    if (oldDelegate.isDark != isDark ||
        oldDelegate.emptyColor != emptyColor ||
        oldDelegate.rimColor != rimColor ||
        previous.slices.length != layout.slices.length ||
        previous.rightX != layout.rightX) {
      return true;
    }
    for (var i = 0; i < layout.slices.length; i++) {
      final old = previous.slices[i];
      final current = layout.slices[i];
      if (old.endX != current.endX ||
          old.segment.color != current.segment.color) {
        return true;
      }
    }
    return false;
  }
}

class _StorageLegendItem extends StatelessWidget {
  const _StorageLegendItem({
    required this.label,
    required this.sizeText,
    required this.percentText,
    required this.color,
  });

  final String label;
  final String sizeText;
  final String percentText;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        Text(
          label,
          style: DwoText.bodySmall.copyWith(
            color: dwo.textPrimary,
            fontWeight: FontWeight.w500,
          ),
        ),
        Text(
          sizeText,
          style: DwoText.monoToken.copyWith(
            fontSize: 12,
            color: dwo.textSecondary,
          ),
        ),
        Text(
          percentText,
          style: DwoText.bodySmall.copyWith(
            fontSize: 11.5,
            color: dwo.textDisabled,
          ),
        ),
      ],
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.title,
    required this.subtitle,
    required this.child,
    this.monoSubtitle = false,
  });

  final String title;
  final String subtitle;
  final Widget child;
  final bool monoSubtitle;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return _StorageRowShell(
      height: DwoMetrics.settingsRowTallHeight,
      left: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: DwoMetrics.settingsRowTextGap,
        children: [
          Text(
            title,
            style: DwoText.settingsRowTitle.copyWith(color: dwo.textPrimary),
          ),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DwoText.bodySmall.copyWith(
              fontFamilyFallback: monoSubtitle ? DwoFonts.monoFallback : null,
              color: dwo.textSecondary,
            ),
          ),
        ],
      ),
      right: child,
    );
  }
}

class _StorageRowShell extends StatelessWidget {
  const _StorageRowShell({
    required this.left,
    required this.right,
    this.height = DwoMetrics.settingsRowHeight,
  });

  final Widget left;
  final Widget right;
  final double height;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: DwoMetrics.settingsRowInset,
    ),
    child: ConstrainedBox(
      constraints: BoxConstraints(minHeight: height),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          spacing: DwoMetrics.settingsRowGap,
          children: [
            Expanded(child: left),
            right,
          ],
        ),
      ),
    ),
  );
}

class _ArchivedStorageRow extends ConsumerStatefulWidget {
  const _ArchivedStorageRow({
    super.key,
    required this.entry,
    required this.meta,
    required this.onMutated,
  });

  final ArchivedSessionEntry entry;
  final StorageSessionItem? meta;
  final VoidCallback onMutated;

  @override
  ConsumerState<_ArchivedStorageRow> createState() =>
      _ArchivedStorageRowState();
}

class _ArchivedStorageRowState extends ConsumerState<_ArchivedStorageRow> {
  bool _confirming = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final entry = widget.entry;
    final meta = widget.meta;
    final delta = DateTime.now().millisecondsSinceEpoch - entry.updatedAtMs;

    return _StorageRowShell(
      height: _archiveRowHeight(meta),
      left: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 2,
        children: [
          Text(
            entry.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DwoText.settingsRowTitle.copyWith(color: dwo.textPrimary),
          ),
          if (meta?.projectName case final projectName?)
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 4,
              children: [
                Icon(FLucideIcons.folder, size: 12, color: dwo.textSecondary),
                Flexible(
                  child: Text(
                    projectName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
                  ),
                ),
              ],
            ),
        ],
      ),
      right: _confirming
          ? Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 8,
              children: [
                DwoButton(
                  label: l10n.t('取消'),
                  size: DwoButtonSize.small,
                  onPressed: () => setState(() => _confirming = false),
                ),
                DwoButton(
                  label: l10n.t('删除'),
                  variant: DwoButtonVariant.danger,
                  size: DwoButtonSize.small,
                  onPressed: () {
                    ref
                        .read(shellControllerProvider.notifier)
                        .deleteSession(entry.id, onSuccess: widget.onMutated);
                  },
                ),
              ],
            )
          : Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                if (meta != null)
                  Text(
                    formatStorageBytes(meta.totalBytes),
                    style: DwoText.monoToken.copyWith(color: dwo.textSecondary),
                  ),
                Text(
                  inboxTimeLabel(Duration(milliseconds: delta < 0 ? 0 : delta)),
                  style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
                ),
                SizedBox(
                  width: DwoMetrics.settingsIconButton,
                  height: DwoMetrics.settingsIconButton,
                  child: IconButton(
                    onPressed: () {
                      ref
                          .read(shellControllerProvider.notifier)
                          .unarchiveSession(
                            entry.id,
                            onSuccess: widget.onMutated,
                          );
                    },
                    padding: EdgeInsets.zero,
                    iconSize: DwoMetrics.settingsIconButtonIcon,
                    icon: Icon(
                      FLucideIcons.archiveRestore,
                      color: dwo.textSecondary,
                    ),
                  ),
                ),
                SizedBox(
                  width: DwoMetrics.settingsIconButton,
                  height: DwoMetrics.settingsIconButton,
                  child: IconButton(
                    onPressed: () => setState(() => _confirming = true),
                    padding: EdgeInsets.zero,
                    iconSize: DwoMetrics.settingsIconButtonIcon,
                    icon: Icon(FLucideIcons.trash2, color: dwo.textSecondary),
                  ),
                ),
              ],
            ),
    );
  }
}

/// 工作区清理弹窗：支持一键勾选孤儿工作区，或手动勾选任意工作区释放磁盘。
class _WorkspaceCleanupDialog extends StatefulWidget {
  const _WorkspaceCleanupDialog({
    required this.workspaces,
    required this.onConfirm,
  });

  final List<StorageWorkspaceItem> workspaces;
  final Future<bool> Function(List<String> names) onConfirm;

  @override
  State<_WorkspaceCleanupDialog> createState() =>
      _WorkspaceCleanupDialogState();
}

class _WorkspaceCleanupDialogState extends State<_WorkspaceCleanupDialog> {
  late final Set<String> _selected = {
    for (final w in widget.workspaces)
      if (w.orphan) w.name,
  };
  bool _busy = false;

  int get _selectedBytes => widget.workspaces
      .where((w) => _selected.contains(w.name))
      .fold<int>(0, (sum, w) => sum + w.bytes);

  void _selectOrphans() {
    setState(() {
      _selected
        ..clear()
        ..addAll(widget.workspaces.where((w) => w.orphan).map((w) => w.name));
    });
  }

  Future<void> _submit() async {
    if (_busy || _selected.isEmpty) return;
    setState(() => _busy = true);
    try {
      final changed = await widget.onConfirm(_selected.toList(growable: false));
      if (mounted) Navigator.of(context).pop(changed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final orphanCount = widget.workspaces.where((w) => w.orphan).length;

    return DwoFormDialog(
      title: l10n.t('清理会话工作区'),
      width: 560,
      maxHeight: 520,
      onClose: _busy ? null : () => Navigator.of(context).pop(false),
      headerActions: [
        DwoButton(
          key: const ValueKey('select-orphan-workspaces'),
          label: '${l10n.t('一键选孤儿')} ($orphanCount)',
          icon: FLucideIcons.sparkles,
          size: DwoButtonSize.small,
          onPressed: orphanCount == 0 || _busy ? null : _selectOrphans,
        ),
      ],
      actions: [
        Text(
          '${l10n.t('已选')} ${_selected.length} · ${formatStorageBytes(_selectedBytes)}',
          style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
        ),
        const Spacer(),
        DwoButton(
          label: l10n.t('取消'),
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
        ),
        DwoButton(
          key: const ValueKey('confirm-clean-workspaces'),
          label: l10n.t(_busy ? '清理中…' : '删除所选'),
          variant: DwoButtonVariant.danger,
          onPressed: _selected.isEmpty || _busy ? null : _submit,
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Text(
            l10n.t('仅展示内置 runtime/workspaces 下的独立会话工作区目录，不会触碰你本地的外部项目文件夹。'),
            style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
          ),
          for (final item in widget.workspaces)
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: _busy
                  ? null
                  : () => setState(() {
                      if (!_selected.add(item.name)) {
                        _selected.remove(item.name);
                      }
                    }),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: _selected.contains(item.name)
                      ? dwo.selected
                      : dwo.rowFill,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  spacing: 10,
                  children: [
                    Icon(
                      _selected.contains(item.name)
                          ? FLucideIcons.squareCheck
                          : FLucideIcons.square,
                      size: 16,
                      color: _selected.contains(item.name)
                          ? dwo.accent
                          : dwo.textSecondary,
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 2,
                        children: [
                          Row(
                            spacing: 6,
                            children: [
                              Flexible(
                                child: Text(
                                  item.ownerTitle?.isNotEmpty == true
                                      ? item.ownerTitle!
                                      : item.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: DwoText.rowTitle.copyWith(
                                    color: dwo.textPrimary,
                                  ),
                                ),
                              ),
                              if (item.orphan)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: dwo.warning.withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: Text(
                                    l10n.t('孤儿'),
                                    style: DwoText.bodySmall.copyWith(
                                      fontSize: 11,
                                      color: dwo.warning,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          Text(
                            item.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DwoText.monoToken.copyWith(
                              fontSize: 11.5,
                              color: dwo.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Text(
                      formatStorageBytes(item.bytes),
                      style: DwoText.monoToken.copyWith(color: dwo.textPrimary),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 会话清理弹窗：切换「大体积」与「旧会话」列表，支持多选并批量归档。
class _SessionCleanupDialog extends StatefulWidget {
  const _SessionCleanupDialog({
    required this.sessions,
    required this.onArchive,
  });

  final List<StorageSessionItem> sessions;
  final Future<bool> Function(List<String> sessionIds) onArchive;

  @override
  State<_SessionCleanupDialog> createState() => _SessionCleanupDialogState();
}

class _SessionCleanupDialogState extends State<_SessionCleanupDialog> {
  _SessionCleanupFilter _filter = _SessionCleanupFilter.large;
  final Set<String> _selected = <String>{};
  bool _busy = false;

  static const _inactiveThresholdMs = 14 * 24 * 60 * 60 * 1000;

  List<StorageSessionItem> _visibleSessions(int nowMs) {
    if (_filter == _SessionCleanupFilter.large) {
      return [...widget.sessions]
        ..sort((a, b) => b.totalBytes.compareTo(a.totalBytes));
    }
    return [
      for (final s in widget.sessions)
        if (nowMs - s.updatedAtMs >= _inactiveThresholdMs) s,
    ]..sort((a, b) => a.updatedAtMs.compareTo(b.updatedAtMs));
  }

  int get _selectedBytes => widget.sessions
      .where((s) => _selected.contains(s.sessionId))
      .fold<int>(0, (sum, s) => sum + s.totalBytes);

  Future<void> _submit() async {
    if (_busy || _selected.isEmpty) return;
    setState(() => _busy = true);
    try {
      final changed = await widget.onArchive(_selected.toList(growable: false));
      if (mounted) Navigator.of(context).pop(changed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final visible = _visibleSessions(nowMs);

    return DwoFormDialog(
      title: l10n.t('会话清理'),
      width: 600,
      maxHeight: 540,
      onClose: _busy ? null : () => Navigator.of(context).pop(false),
      headerActions: [
        DwoSegmented<_SessionCleanupFilter>(
          value: _filter,
          options: [
            DwoSegmentOption(
              value: _SessionCleanupFilter.large,
              icon: FLucideIcons.hardDrive,
              label: l10n.t('大体积'),
            ),
            DwoSegmentOption(
              value: _SessionCleanupFilter.inactive,
              icon: FLucideIcons.clock3,
              label: l10n.t('旧会话'),
            ),
          ],
          onChanged: (next) => setState(() {
            if (_filter != next) {
              _filter = next;
              _selected.clear();
            }
          }),
        ),
      ],
      actions: [
        Text(
          '${l10n.t('已选')} ${_selected.length} · ${formatStorageBytes(_selectedBytes)}',
          style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
        ),
        const Spacer(),
        if (visible.isNotEmpty)
          DwoButton(
            label: l10n.t('全选当前'),
            size: DwoButtonSize.small,
            onPressed: _busy
                ? null
                : () => setState(() {
                    _selected.addAll(visible.map((s) => s.sessionId));
                  }),
          ),
        DwoButton(
          label: l10n.t('取消'),
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
        ),
        DwoButton(
          key: const ValueKey('confirm-archive-sessions'),
          label: l10n.t(_busy ? '归档中…' : '归档所选'),
          variant: DwoButtonVariant.primary,
          onPressed: _selected.isEmpty || _busy ? null : _submit,
        ),
      ],
      child: visible.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(vertical: 28),
              child: Center(
                child: Text(
                  _filter == _SessionCleanupFilter.inactive
                      ? l10n.t('没有超过 14 天未活动的旧会话')
                      : l10n.t('暂无活跃会话'),
                  style: DwoText.body.copyWith(color: dwo.textSecondary),
                ),
              ),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 6,
              children: [
                for (final item in visible)
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: _busy
                        ? null
                        : () => setState(() {
                            if (!_selected.add(item.sessionId)) {
                              _selected.remove(item.sessionId);
                            }
                          }),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: _selected.contains(item.sessionId)
                            ? dwo.selected
                            : dwo.rowFill,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        spacing: 10,
                        children: [
                          Icon(
                            _selected.contains(item.sessionId)
                                ? FLucideIcons.squareCheck
                                : FLucideIcons.square,
                            size: 16,
                            color: _selected.contains(item.sessionId)
                                ? dwo.accent
                                : dwo.textSecondary,
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              spacing: 2,
                              children: [
                                Text(
                                  item.title.isEmpty
                                      ? item.sessionId
                                      : item.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: DwoText.rowTitle.copyWith(
                                    color: dwo.textPrimary,
                                  ),
                                ),
                                Text(
                                  '${item.projectName != null ? '${item.projectName} · ' : ''}'
                                  '${l10n.t('数据库')} ${formatStorageBytes(item.dbBytes)}'
                                  '${item.workspaceBytes > 0 ? ' · ${l10n.t('工作区')} ${formatStorageBytes(item.workspaceBytes)}' : ''}'
                                  ' · ${inboxTimeLabel(Duration(milliseconds: (nowMs - item.updatedAtMs).clamp(0, 1 << 50)))}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: DwoText.bodySmall.copyWith(
                                    color: dwo.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Text(
                            formatStorageBytes(item.totalBytes),
                            style: DwoText.monoToken.copyWith(
                              color: dwo.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}
