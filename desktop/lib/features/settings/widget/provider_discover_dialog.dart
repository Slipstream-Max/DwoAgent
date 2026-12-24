import 'dart:async';

import 'package:flutter/material.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../daemon/daemon_repository.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_scroll_fade.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/components/dwo_spinner.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/components/dwo_scroll_page.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/settings_models.dart';
import '../model/settings_wire.dart';
import 'catalog_visuals.dart';
import 'settings_model_picker.dart';

const int kDefaultFallbackContextTokens = 128000;
const int kDefaultFallbackMaxOutputTokens = 32000;

/// One discovered model ready to be inserted into the provider editor's draft.
class ProviderDiscoveredImport {
  const ProviderDiscoveredImport({
    required this.modelId,
    required this.displayName,
    required this.entry,
    this.matchedModel,
    this.matchKind = 'unmatched',
    this.matchSource,
  });

  final String modelId;
  final String displayName;
  final Map<String, Object?> entry;
  final ModelEntry? matchedModel;
  final String matchKind;
  final String? matchSource;
}

/// Summary returned by [importsFromDiscoverResult] for one-click auto-import.
class DiscoverBatchResult {
  const DiscoverBatchResult({
    required this.endpoint,
    required this.filteredOutCount,
    required this.totalCount,
    required this.matchedCount,
    required this.unmatchedCount,
    required this.alreadyCount,
    required this.imports,
    this.matchedPresetId,
    this.suggestedDisplayName,
    this.suggestedHostedTools = const [],
    this.suggestedImageFileUrl,
    this.suggestedPromptCacheKey,
    this.recommendedDefaultId,
  });

  final String endpoint;
  final int filteredOutCount;
  final int totalCount;
  final int matchedCount;
  final int unmatchedCount;
  final int alreadyCount;
  final List<ProviderDiscoveredImport> imports;
  final String? matchedPresetId;
  final String? suggestedDisplayName;
  final List<String> suggestedHostedTools;
  final String? suggestedImageFileUrl;
  final String? suggestedPromptCacheKey;
  final String? recommendedDefaultId;
}

/// Converts a raw `provider.discover_models` RPC payload directly into a full
/// list of ready-to-import drafts without requiring manual row selection.
DiscoverBatchResult importsFromDiscoverResult(
  Map<String, Object?> raw, {
  required List<ModelFamilyEntry> families,
  required Set<String> existingModelIds,
  Set<String> existingProfiles = const {},
  Map<String, ModelEntry> catalogRefs = const {},
}) {
  final existingLower = {
    for (final id in existingModelIds)
      if (id.trim().isNotEmpty) id.trim().toLowerCase(),
  };
  final existingProfilesLower = {
    for (final p in existingProfiles)
      if (p.trim().isNotEmpty) p.trim().toLowerCase(),
  };
  final byProfile = <String, ModelEntry>{
    ...catalogRefs,
    for (final family in families)
      for (final model in family.models)
        '${family.label}/${model.requestId}': model,
  };
  final modelsRaw = raw['models'];
  final imports = <ProviderDiscoveredImport>[];
  var totalCount = 0;
  var matchedCount = 0;
  var unmatchedCount = 0;
  var alreadyCount = 0;
  if (modelsRaw is List) {
    for (final itemRaw in modelsRaw) {
      if (itemRaw is! Map) continue;
      final item = jsonObject(itemRaw);
      final id = item['id']?.toString().trim() ?? '';
      if (id.isEmpty) continue;
      totalCount++;
      final profileRaw = item['matchedProfile']?.toString().trim();
      final matchedProfile = (profileRaw == null || profileRaw.isEmpty)
          ? null
          : profileRaw;
      if (existingLower.contains(id.toLowerCase()) ||
          (matchedProfile != null &&
              existingProfilesLower.contains(matchedProfile.toLowerCase()))) {
        alreadyCount++;
        continue;
      }
      final matchKind = item['matchKind']?.toString() ?? 'unmatched';
      final matchSource = item['matchSource']?.toString();
      final baseSpecRaw = item['baseSpec'];
      final base =
          (matchedProfile != null ? byProfile[matchedProfile] : null) ??
          (matchedProfile != null && baseSpecRaw is Map
              ? modelFromWire(
                  matchedProfile.contains('/')
                      ? matchedProfile.substring(
                          matchedProfile.indexOf('/') + 1,
                        )
                      : matchedProfile,
                  jsonObject(baseSpecRaw),
                  profileFallback: matchedProfile,
                )
              : null);
      final suggestedRaw = item['suggestedEntry'];
      final entry = suggestedRaw is Map
          ? Map<String, Object?>.from(jsonObject(suggestedRaw))
          : <String, Object?>{'modelId': id};
      entry.remove('extraBody');
      entry['modelId'] = id;
      final displayRaw = item['displayName']?.toString().trim() ?? '';
      final displayName = displayRaw.isNotEmpty
          ? displayRaw
          : (base?.label.trim().isNotEmpty == true ? base!.label.trim() : id);
      if (matchedProfile != null || matchKind != 'unmatched') {
        matchedCount++;
      } else {
        unmatchedCount++;
      }
      imports.add(
        ProviderDiscoveredImport(
          modelId: id,
          displayName: displayName,
          entry: entry,
          matchedModel: base,
          matchKind: matchKind,
          matchSource: matchSource,
        ),
      );
    }
  }
  String? nonEmpty(Object? v) {
    final s = v?.toString().trim() ?? '';
    return s.isEmpty ? null : s;
  }

  return DiscoverBatchResult(
    endpoint: raw['endpoint']?.toString().trim() ?? '',
    filteredOutCount: (raw['filteredOutCount'] as num?)?.toInt() ?? 0,
    totalCount: totalCount,
    matchedCount: matchedCount,
    unmatchedCount: unmatchedCount,
    alreadyCount: alreadyCount,
    imports: imports,
    matchedPresetId: nonEmpty(raw['matchedPresetId']),
    suggestedDisplayName: nonEmpty(raw['suggestedDisplayName']),
    suggestedHostedTools: (raw['suggestedHostedTools'] as List? ?? const [])
        .whereType<String>()
        .toList(),
    suggestedImageFileUrl: nonEmpty(raw['suggestedImageFileUrl']),
    suggestedPromptCacheKey: nonEmpty(raw['suggestedPromptCacheKey']),
    recommendedDefaultId: nonEmpty(raw['recommendedDefaultId']),
  );
}

enum _DiscoverGroup { matched, unmatched, added }

class _DiscoveredModelItem {
  _DiscoveredModelItem({
    required this.id,
    required this.displayName,
    required this.matchKind,
    required this.matchedProfile,
    required this.upstream,
    required this.suggestedEntry,
    required this.initialGroup,
    this.matchSource,
    this.baseSpecModel,
    this.ownedBy,
    this.alreadyConfigured = false,
  }) : selectedProfile = matchedProfile;

  final String id;
  final String displayName;
  final String? ownedBy;
  final bool alreadyConfigured;
  final String matchKind;
  final String? matchSource;
  final String? matchedProfile;
  final ModelEntry? baseSpecModel;
  final Map<String, Object?> upstream;
  final Map<String, Object?> suggestedEntry;

  /// Frozen when the list loads so manual profile rebinding never teleports a
  /// row out from under the user's cursor.
  final _DiscoverGroup initialGroup;

  String? selectedProfile;
  bool manualRebound = false;

  static _DiscoveredModelItem fromWire(
    Map<String, Object?> raw, {
    required Set<String> existingModelIds,
  }) {
    final upstreamRaw = raw['upstream'];
    final suggestedRaw = raw['suggestedEntry'];
    final baseSpecRaw = raw['baseSpec'];
    final id = raw['id']?.toString() ?? '';
    final profileRaw = raw['matchedProfile']?.toString().trim();
    final matchedProfile = (profileRaw == null || profileRaw.isEmpty)
        ? null
        : profileRaw;
    final baseSpecModel = (matchedProfile != null && baseSpecRaw is Map)
        ? modelFromWire(
            matchedProfile.contains('/')
                ? matchedProfile.substring(matchedProfile.indexOf('/') + 1)
                : matchedProfile,
            jsonObject(baseSpecRaw),
            profileFallback: matchedProfile,
          )
        : null;
    final added = existingModelIds.any(
      (existing) => existing.trim().toLowerCase() == id.trim().toLowerCase(),
    );
    final group = added
        ? _DiscoverGroup.added
        : (matchedProfile != null
              ? _DiscoverGroup.matched
              : _DiscoverGroup.unmatched);
    return _DiscoveredModelItem(
      id: id,
      displayName: raw['displayName']?.toString() ?? '',
      ownedBy: raw['ownedBy']?.toString(),
      alreadyConfigured: raw['alreadyConfigured'] == true,
      matchKind: raw['matchKind']?.toString() ?? 'unmatched',
      matchSource: raw['matchSource']?.toString(),
      matchedProfile: matchedProfile,
      baseSpecModel: baseSpecModel,
      upstream: upstreamRaw is Map ? jsonObject(upstreamRaw) : const {},
      suggestedEntry: suggestedRaw is Map ? jsonObject(suggestedRaw) : const {},
      initialGroup: group,
    );
  }
}

/// Standalone dialog wrapper around [ProviderDiscoverView].
class ProviderDiscoverDialog extends StatelessWidget {
  const ProviderDiscoverDialog({
    super.key,
    required this.providerId,
    required this.baseUrl,
    required this.families,
    this.catalogModels = const [],
    required this.existingModelIds,
    required this.discover,
  });

  final String providerId;
  final String baseUrl;
  final List<ModelFamilyEntry> families;
  final List<Map<String, Object?>> catalogModels;
  final Set<String> existingModelIds;
  final Future<Map<String, Object?>> Function() discover;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final maxWidth = (media.size.width - 48).clamp(
      320.0,
      DwoMetrics.channelDetailDialogWidth,
    );
    final maxHeight = (media.size.height - media.viewInsets.vertical - 48)
        .clamp(320.0, DwoMetrics.channelDetailDialogMaxHeight);
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
        child: DwoPopupPanel(
          width: maxWidth,
          radius: DwoMetrics.shellDialogRadius,
          child: ProviderDiscoverView(
            providerId: providerId,
            baseUrl: baseUrl,
            families: families,
            catalogModels: catalogModels,
            existingModelIds: existingModelIds,
            discover: discover,
            onClose: () => Navigator.of(context).pop(),
            onImport: (imports) => Navigator.of(context).pop(imports),
          ),
        ),
      ),
    );
  }
}

/// Minimal, Spotlight-inspired model discovery view embeddable inside the
/// provider popup without stacking a second modal scrim.
class ProviderDiscoverView extends StatefulWidget {
  const ProviderDiscoverView({
    super.key,
    required this.providerId,
    required this.baseUrl,
    required this.families,
    this.catalogModels = const [],
    required this.existingModelIds,
    required this.discover,
    required this.onImport,
    required this.onClose,
    this.onBack,
  });

  final String providerId;
  final String baseUrl;
  final List<ModelFamilyEntry> families;
  final List<Map<String, Object?>> catalogModels;
  final Set<String> existingModelIds;
  final Future<Map<String, Object?>> Function() discover;
  final ValueChanged<List<ProviderDiscoveredImport>> onImport;
  final VoidCallback onClose;
  final VoidCallback? onBack;

  @override
  State<ProviderDiscoverView> createState() => _ProviderDiscoverViewState();
}

class _ProviderDiscoverViewState extends State<ProviderDiscoverView> {
  final _searchController = TextEditingController();
  bool _loading = true;
  String? _error;
  String _endpoint = '';
  int _filteredOutCount = 0;
  List<_DiscoveredModelItem> _items = const [];
  final Set<String> _selectedIds = {};
  String _query = '';

  late final Map<String, ModelEntry> _catalogByProfile = {
    for (final item in widget.catalogModels)
      if ((item['id']?.toString() ?? '').contains('/'))
        item['id']!.toString(): ModelEntry(
          label: (item['name']?.toString().trim().isNotEmpty ?? false)
              ? item['name']!.toString().trim()
              : item['id']!.toString().split('/').last,
          requestId: item['id']!.toString().split('/').last,
          context: ((item['contextWindowTokens'] as num?)?.toInt() ?? 0) > 0
              ? '${(item['contextWindowTokens'] as num).toInt()} tokens'
              : '',
          maxOutput: ((item['maxOutputTokens'] as num?)?.toInt() ?? 0) > 0
              ? '${(item['maxOutputTokens'] as num).toInt()} tokens'
              : '',
          profile: item['id']!.toString(),
        ),
    for (final family in widget.families)
      for (final model in family.models)
        '${family.label}/${model.requestId}': model,
  };

  late final List<Map<String, Object?>> _pickerModels = () {
    final seen = <String>{};
    final out = <Map<String, Object?>>[];
    for (final family in widget.families) {
      for (final model in family.models) {
        final id = '${family.label}/${model.requestId}';
        seen.add(id.toLowerCase());
        out.add({
          'id': id,
          'name': model.label,
          'provider': family.displayName,
        });
      }
    }
    for (final item in widget.catalogModels) {
      final id = item['id']?.toString().trim() ?? '';
      if (id.isEmpty || !seen.add(id.toLowerCase())) continue;
      out.add({
        'id': id,
        'name': (item['name']?.toString().trim().isNotEmpty ?? false)
            ? item['name']!.toString().trim()
            : id.split('/').last,
        'provider': (item['provider']?.toString().trim().isNotEmpty ?? false)
            ? item['provider']!.toString().trim()
            : id.split('/').first,
      });
    }
    return out;
  }();

  @override
  void initState() {
    super.initState();
    _endpoint = _defaultEndpoint(widget.baseUrl);
    unawaited(_runDiscover());
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _runDiscover() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final raw = await widget.discover();
      if (!mounted) return;
      final modelsRaw = raw['models'];
      final items = <_DiscoveredModelItem>[
        if (modelsRaw is List)
          for (final item in modelsRaw)
            if (item is Map)
              _DiscoveredModelItem.fromWire(
                jsonObject(item),
                existingModelIds: widget.existingModelIds,
              ),
      ].where((item) => item.id.isNotEmpty).toList();
      final endpoint = raw['endpoint']?.toString().trim() ?? '';
      setState(() {
        _loading = false;
        _endpoint = endpoint.isEmpty
            ? _defaultEndpoint(widget.baseUrl)
            : endpoint;
        _filteredOutCount = (raw['filteredOutCount'] as num?)?.toInt() ?? 0;
        _items = items;
        _selectedIds.removeWhere(
          (id) => !items.any(
            (item) =>
                item.id == id && item.initialGroup != _DiscoverGroup.added,
          ),
        );
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  bool _matchesQuery(_DiscoveredModelItem item, String q) {
    if (q.isEmpty) return true;
    final base = item.selectedProfile == null
        ? null
        : _catalogByProfile[item.selectedProfile!];
    return item.id.toLowerCase().contains(q) ||
        item.displayName.toLowerCase().contains(q) ||
        (item.selectedProfile?.toLowerCase().contains(q) ?? false) ||
        (base?.label.toLowerCase().contains(q) ?? false);
  }

  ModelEntry? _resolveBase(_DiscoveredModelItem item) {
    final profile = item.selectedProfile;
    if (profile == null) return null;
    return _catalogByProfile[profile] ??
        (item.baseSpecModel?.profile == profile ? item.baseSpecModel : null);
  }

  Map<String, Object?> _buildEntry(_DiscoveredModelItem item) {
    if (!item.manualRebound && item.suggestedEntry.isNotEmpty) {
      return Map<String, Object?>.from(item.suggestedEntry);
    }
    return buildProviderEntryForBinding(
      modelId: item.id,
      profile: item.selectedProfile,
      base: _resolveBase(item),
      upstream: item.upstream,
    );
  }

  _EffectiveSummary _summaryFor(_DiscoveredModelItem item) {
    final entry = _buildEntry(item);
    final base = _resolveBase(item);
    final ctx =
        parseLeadingTokens(entry['contextWindowTokens']) ??
        parseLeadingTokens(base?.context) ??
        kDefaultFallbackContextTokens;
    final out =
        parseLeadingTokens(entry['maxOutputTokens']) ??
        parseLeadingTokens(base?.maxOutput) ??
        kDefaultFallbackMaxOutputTokens;
    final hasCaps = entry['capabilities'] is Map;
    final parsedCaps = capabilitiesFromWire(entry);
    final hasImage = hasCaps ? parsedCaps.image : (base?.image ?? false);
    final hasAudio = hasCaps ? parsedCaps.audio : (base?.audio ?? false);
    final hasVideo = hasCaps ? parsedCaps.video : (base?.video ?? false);
    final hasReasoning =
        entry.containsKey('reasoning') || entry.containsKey('reasoningEfforts');
    final efforts = hasReasoning
        ? reasoningFromWire(entry).efforts
        : (base?.efforts ?? const <String>[]);
    return _EffectiveSummary(
      contextWindow: ctx,
      maxOutput: out,
      hasImage: hasImage,
      hasAudio: hasAudio,
      hasVideo: hasVideo,
      thinking: efforts.isNotEmpty,
      upstreamContext: item.upstream['contextWindowTokens'] != null,
      upstreamOutput: item.upstream['maxOutputTokens'] != null,
    );
  }

  void _confirmImport() {
    final imports = <ProviderDiscoveredImport>[];
    for (final item in _items) {
      if (item.initialGroup == _DiscoverGroup.added ||
          !_selectedIds.contains(item.id)) {
        continue;
      }
      final base = _resolveBase(item);
      final entry = _buildEntry(item);
      final displayName = item.manualRebound
          ? (base?.label ??
                (item.displayName.isEmpty ? item.id : item.displayName))
          : (item.displayName.isNotEmpty
                ? item.displayName
                : (base?.label ?? item.id));
      imports.add(
        ProviderDiscoveredImport(
          modelId: item.id,
          displayName: displayName,
          entry: entry,
          matchedModel: base,
          matchKind: item.matchKind,
          matchSource: item.matchSource,
        ),
      );
    }
    widget.onImport(imports);
  }

  String _policyTooltip(BuildContext context) {
    final policy = context.tr(
      '自动匹配模型库预设；上游若标注上下文、输出或能力则优先采用，未知模型兜底 128k / 32k。',
    );
    return _endpoint.isEmpty ? policy : '$policy\nGET $_endpoint';
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(context, dwo),
        if (!_loading && _error == null) ...[
          _buildSearchBar(context, dwo),
          const DwoDivider(),
        ],
        Flexible(
          child: _loading
              ? _buildLoading(context, dwo)
              : (_error != null
                    ? _buildError(context, dwo)
                    : _buildResults(context, dwo)),
        ),
        _buildFooter(context, dwo, l10n),
      ],
    );
  }

  Widget _buildHeader(BuildContext context, dynamic dwo) {
    final refreshTip = _endpoint.isEmpty
        ? context.tr('重新检测')
        : '${context.tr('重新检测')} · GET $_endpoint';
    return Padding(
      padding: EdgeInsets.fromLTRB(
        widget.onBack != null ? 14 : DwoMetrics.detailDialogInset,
        18,
        14,
        4,
      ),
      child: Row(
        spacing: 8,
        children: [
          if (widget.onBack case final onBack?)
            DwoIconButton.small(
              key: const ValueKey('discover-back-btn'),
              icon: FLucideIcons.chevronLeft,
              color: dwo.textSecondary,
              onPressed: onBack,
            ),
          Text(
            context.tr('检测模型'),
            style: DwoText.channelName.copyWith(color: dwo.textPrimary),
          ),
          if (!_loading && _error == null && _items.isNotEmpty)
            Text(
              '${_items.length}',
              style: DwoText.sectionCount.copyWith(color: dwo.textSecondary),
            ),
          const Spacer(),
          if (!_loading)
            Tooltip(
              message: refreshTip,
              child: DwoIconButton.small(
                key: const ValueKey('discover-rediscover-btn'),
                icon: FLucideIcons.rotateCcw,
                color: dwo.textSecondary,
                onPressed: _runDiscover,
              ),
            ),
          DwoIconButton.small(
            key: const ValueKey('close-discover-dialog'),
            icon: FLucideIcons.x,
            color: dwo.textSecondary,
            onPressed: widget.onClose,
          ),
        ],
      ),
    );
  }

  Widget _buildSearchBar(BuildContext context, dynamic dwo) {
    return SizedBox(
      height: 46,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: DwoMetrics.detailDialogInset,
        ),
        child: Row(
          spacing: 10,
          children: [
            Icon(FLucideIcons.search, size: 16, color: dwo.textSecondary),
            Expanded(
              child: TextField(
                key: const ValueKey('discover-search-input'),
                contextMenuBuilder: dwoEditableContextMenu,
                controller: _searchController,
                onChanged: (value) => setState(() => _query = value),
                cursorColor: dwo.accent,
                style: DwoText.shellSearchHint.copyWith(color: dwo.textPrimary),
                decoration: InputDecoration.collapsed(
                  hintText: context.tr('搜索模型'),
                  hintStyle: DwoText.shellSearchHint.copyWith(
                    color: dwo.textSecondary,
                  ),
                ),
              ),
            ),
            if (_query.isNotEmpty)
              DwoIconButton(
                icon: FLucideIcons.x,
                variant: DwoIconButtonVariant.plain,
                size: 24,
                iconSize: 14,
                color: dwo.textSecondary,
                onPressed: () {
                  _searchController.clear();
                  setState(() => _query = '');
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildLoading(BuildContext context, dynamic dwo) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 64),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 12,
      children: [
        const DwoSpinner(size: 22),
        Text(
          context.tr('正在检测可用模型…'),
          style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
        ),
      ],
    ),
  );

  Widget _buildError(BuildContext context, dynamic dwo) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 48),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 10,
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: dwo.danger.withValues(alpha: 0.12),
            shape: BoxShape.circle,
          ),
          child: Icon(FLucideIcons.triangleAlert, size: 17, color: dwo.danger),
        ),
        Text(
          context.tr('无法获取模型列表'),
          style: DwoText.rowTitle.copyWith(color: dwo.textPrimary),
        ),
        Text(
          _error ?? '',
          style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
          textAlign: TextAlign.center,
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          context.tr('部分私有网关未开放 /models 接口，可返回手动添加。'),
          style: DwoText.bodySmall.copyWith(color: dwo.textDisabled),
          textAlign: TextAlign.center,
        ),
      ],
    ),
  );

  Widget _buildResults(BuildContext context, dynamic dwo) {
    final query = _query.trim().toLowerCase();
    final groups = <_DiscoverGroup, List<_DiscoveredModelItem>>{};
    for (final item in _items) {
      if (_matchesQuery(item, query)) {
        groups.putIfAbsent(item.initialGroup, () => []).add(item);
      }
    }
    if (groups.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
        child: Center(
          child: Text(
            context.tr(_items.isEmpty ? '未检测到可用的对话模型' : '没有匹配的模型'),
            style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
          ),
        ),
      );
    }

    final slivers = <Widget>[];
    var visibleCount = 0;
    for (final group in _DiscoverGroup.values) {
      final items = groups[group];
      if (items == null) continue;
      visibleCount += items.length;
      if (slivers.isNotEmpty) {
        slivers.add(const SliverToBoxAdapter(child: SizedBox(height: 10)));
      }
      slivers.add(
        dwoSliverBox(
          _buildGroupHeader(
            context,
            dwo,
            group: group,
            title: switch (group) {
              _DiscoverGroup.matched => context.tr('已识别'),
              _DiscoverGroup.unmatched => context.tr('未识别'),
              _DiscoverGroup.added => context.tr('已添加'),
            },
            subtitle: group == _DiscoverGroup.unmatched
                ? context.tr('默认 128k / 32k')
                : null,
            items: items,
            selectable: group != _DiscoverGroup.added,
          ),
        ),
      );
      slivers.add(
        SliverList.builder(
          itemCount: items.length,
          itemBuilder: (context, i) => _buildRow(items[i]),
        ),
      );
    }
    return DwoScrollFade(
      edgeFade: DwoMetrics.shellListEdgeFade,
      child: DwoScrollPage(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 14),
        shrinkWrap: visibleCount <= DwoSliverCard.eagerLimit,
        slivers: slivers,
      ),
    );
  }

  Widget _buildGroupHeader(
    BuildContext context,
    dynamic dwo, {
    required _DiscoverGroup group,
    required String title,
    String? subtitle,
    required List<_DiscoveredModelItem> items,
    required bool selectable,
  }) {
    final allSelected =
        selectable &&
        items.isNotEmpty &&
        items.every((item) => _selectedIds.contains(item.id));
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 5),
      child: Row(
        spacing: 6,
        children: [
          Text(
            title,
            style: DwoText.sectionHead.copyWith(color: dwo.textSecondary),
          ),
          Text(
            '${items.length}',
            style: DwoText.sectionCount.copyWith(color: dwo.textDisabled),
          ),
          if (subtitle != null)
            Flexible(
              child: Text(
                '· $subtitle',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DwoText.bodySmall.copyWith(color: dwo.textDisabled),
              ),
            ),
          const Spacer(),
          if (selectable)
            GestureDetector(
              key: ValueKey('discover-group-toggle-${group.name}'),
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() {
                if (allSelected) {
                  for (final item in items) {
                    _selectedIds.remove(item.id);
                  }
                } else {
                  for (final item in items) {
                    _selectedIds.add(item.id);
                  }
                }
              }),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 2,
                  ),
                  child: Text(
                    context.tr(allSelected ? '取消' : '全选'),
                    style: DwoText.button.copyWith(
                      color: allSelected ? dwo.textSecondary : dwo.accent,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildRow(_DiscoveredModelItem item) {
    final added = item.initialGroup == _DiscoverGroup.added;
    final checked = !added && _selectedIds.contains(item.id);
    final summary = _summaryFor(item);
    final base = _resolveBase(item);
    final showFuzzyDot =
        !added && !item.manualRebound && item.matchKind == 'fuzzy';

    return _DiscoverModelRow(
      key: ValueKey('discover-item-${item.id}'),
      itemId: item.id,
      added: added,
      checked: checked,
      showFuzzyDot: showFuzzyDot,
      summary: summary,
      profileLabel: base?.label,
      manualRebound: item.manualRebound,
      selectedProfile: item.selectedProfile ?? '',
      pickerModels: _pickerModels,
      onToggle: added
          ? null
          : () => setState(() {
              if (_selectedIds.contains(item.id)) {
                _selectedIds.remove(item.id);
              } else {
                _selectedIds.add(item.id);
              }
            }),
      onSelectProfile: (profile) => setState(() {
        item.selectedProfile = profile.isEmpty ? null : profile;
        item.manualRebound = true;
        if (!added) _selectedIds.add(item.id);
      }),
      onSelectCustom: () => setState(() {
        item.selectedProfile = null;
        item.manualRebound = true;
        if (!added) _selectedIds.add(item.id);
      }),
    );
  }

  Widget _buildFooter(BuildContext context, dynamic dwo, DwoL10n l10n) {
    final backLabel = widget.onBack != null
        ? context.tr('返回')
        : context.tr('取消');
    final dismiss = widget.onBack ?? widget.onClose;

    if (_loading) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(22, 6, 22, 18),
        child: Row(
          children: [
            Expanded(
              child: Text(
                context.tr('仅读取列表，不消耗额度'),
                style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
              ),
            ),
            DwoButton(
              label: backLabel,
              variant: DwoButtonVariant.secondary,
              onPressed: dismiss,
            ),
          ],
        ),
      );
    }

    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(22, 6, 22, 18),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          spacing: DwoMetrics.shellDialogFooterGap,
          children: [
            DwoButton(
              label: widget.onBack != null
                  ? context.tr('返回')
                  : context.tr('关闭'),
              variant: DwoButtonVariant.secondary,
              onPressed: dismiss,
            ),
            DwoButton(
              key: const ValueKey('discover-retry-btn'),
              label: context.tr('重试'),
              variant: DwoButtonVariant.primary,
              onPressed: _runDiscover,
            ),
          ],
        ),
      );
    }

    final chosenCount = _items
        .where(
          (i) =>
              i.initialGroup != _DiscoverGroup.added &&
              _selectedIds.contains(i.id),
        )
        .length;

    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 6, 22, 18),
      child: Row(
        spacing: DwoMetrics.shellDialogFooterGap,
        children: [
          Expanded(
            child: chosenCount > 0
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 6,
                    children: [
                      Flexible(
                        child: Text(
                          l10n.isEnglish
                              ? '$chosenCount selected'
                              : '已选 $chosenCount 项',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.button.copyWith(
                            color: dwo.textPrimary,
                          ),
                        ),
                      ),
                      Text(
                        '·',
                        style: DwoText.bodySmall.copyWith(
                          color: dwo.textDisabled,
                        ),
                      ),
                      GestureDetector(
                        key: const ValueKey('discover-clear-selection'),
                        onTap: () => setState(_selectedIds.clear),
                        child: MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: Text(
                            context.tr('清空'),
                            style: DwoText.button.copyWith(color: dwo.accent),
                          ),
                        ),
                      ),
                    ],
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 5,
                    children: [
                      Flexible(
                        child: Text(
                          _filteredOutCount > 0
                              ? (l10n.isEnglish
                                    ? 'Filtered $_filteredOutCount non-chat models'
                                    : '已过滤 $_filteredOutCount 个非对话模型')
                              : context.tr('自动匹配模型库预设'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.bodySmall.copyWith(
                            color: dwo.textSecondary,
                          ),
                        ),
                      ),
                      Tooltip(
                        key: const ValueKey('discover-policy-tooltip'),
                        message: _policyTooltip(context),
                        child: Icon(
                          FLucideIcons.info,
                          size: 13.5,
                          color: dwo.textSecondary,
                        ),
                      ),
                    ],
                  ),
          ),
          DwoButton(
            label: backLabel,
            variant: DwoButtonVariant.secondary,
            onPressed: dismiss,
          ),
          DwoButton(
            key: const ValueKey('discover-import-btn'),
            label: chosenCount == 0
                ? context.tr('导入')
                : (l10n.isEnglish ? 'Import $chosenCount' : '导入 $chosenCount'),
            variant: DwoButtonVariant.primary,
            onPressed: chosenCount == 0 ? null : _confirmImport,
          ),
        ],
      ),
    );
  }
}

class _DiscoverModelRow extends StatefulWidget {
  const _DiscoverModelRow({
    super.key,
    required this.itemId,
    required this.added,
    required this.checked,
    required this.showFuzzyDot,
    required this.summary,
    required this.profileLabel,
    required this.manualRebound,
    required this.selectedProfile,
    required this.pickerModels,
    required this.onToggle,
    required this.onSelectProfile,
    required this.onSelectCustom,
  });

  final String itemId;
  final bool added;
  final bool checked;
  final bool showFuzzyDot;
  final _EffectiveSummary summary;
  final String? profileLabel;
  final bool manualRebound;
  final String selectedProfile;
  final List<Map<String, Object?>> pickerModels;
  final VoidCallback? onToggle;
  final ValueChanged<String> onSelectProfile;
  final VoidCallback onSelectCustom;

  @override
  State<_DiscoverModelRow> createState() => _DiscoverModelRowState();
}

class _DiscoverModelRowState extends State<_DiscoverModelRow> {
  bool _hovered = false;
  bool _triggerHovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final isDark = dwo.brightness == Brightness.dark;
    final bg = widget.checked
        ? dwo.accent.withValues(alpha: isDark ? 0.14 : 0.08)
        : (_hovered && !widget.added ? dwo.menuHover : Colors.transparent);
    final ctxText = formatCompactTokens(widget.summary.contextWindow);
    final outText = formatCompactTokens(widget.summary.maxOutput);
    final upstreamTokens =
        widget.summary.upstreamContext || widget.summary.upstreamOutput;
    final tokenWidget = Text(
      '$ctxText / $outText',
      style: DwoText.bodySmall.copyWith(
        fontFamilyFallback: DwoFonts.monoFallback,
        color: upstreamTokens ? dwo.accent : dwo.textSecondary,
      ),
    );

    final triggerColor = widget.manualRebound
        ? dwo.accent
        : (widget.profileLabel != null ? dwo.textSecondary : dwo.textDisabled);

    return Opacity(
      opacity: widget.added ? 0.48 : 1.0,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 1),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            spacing: 12,
            children: [
              Expanded(
                child: GestureDetector(
                  key: ValueKey('discover-row-${widget.itemId}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: widget.onToggle,
                  child: MouseRegion(
                    cursor: widget.added
                        ? SystemMouseCursors.basic
                        : SystemMouseCursors.click,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      spacing: 10,
                      children: [
                        if (widget.added)
                          SizedBox(
                            width: 16,
                            height: 16,
                            child: Center(
                              child: Icon(
                                FLucideIcons.check,
                                size: 14,
                                color: dwo.statusOk,
                              ),
                            ),
                          )
                        else
                          Container(
                            width: 16,
                            height: 16,
                            decoration: BoxDecoration(
                              color: widget.checked
                                  ? dwo.accent
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(4.5),
                              border: Border.all(
                                color: widget.checked ? dwo.accent : dwo.border,
                                width: 1.4,
                              ),
                            ),
                            child: widget.checked
                                ? Icon(
                                    FLucideIcons.check,
                                    size: 11,
                                    color: dwo.onAccent,
                                  )
                                : null,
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
                                      widget.itemId,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: DwoText.settingsRowTitle.copyWith(
                                        color: dwo.textPrimary,
                                      ),
                                    ),
                                  ),
                                  if (widget.showFuzzyDot)
                                    Tooltip(
                                      key: ValueKey(
                                        'discover-fuzzy-dot-${widget.itemId}',
                                      ),
                                      message: context.tr('模糊匹配，建议核对右侧预设'),
                                      child: Container(
                                        width: 6,
                                        height: 6,
                                        decoration: BoxDecoration(
                                          color: dwo.warning,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              Row(
                                spacing: 8,
                                children: [
                                  if (upstreamTokens)
                                    Tooltip(
                                      message: context.tr('已优先采用上游接口标注的窗口大小'),
                                      child: tokenWidget,
                                    )
                                  else
                                    tokenWidget,
                                  CatalogCapabilityIcons(
                                    hasImage: widget.summary.hasImage,
                                    hasAudio: widget.summary.hasAudio,
                                    hasVideo: widget.summary.hasVideo,
                                    hasThinking: widget.summary.thinking,
                                    iconSize: 13.5,
                                    spacing: 6,
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              IgnorePointer(
                ignoring: widget.added,
                child: DwoModelPicker(
                  key: ValueKey('discover-profile-picker-${widget.itemId}'),
                  model: widget.selectedProfile,
                  reasoning: '',
                  models: widget.pickerModels,
                  modelOnly: true,
                  customLabel: context.tr('不绑定预设（默认 128k / 32k）'),
                  onCustom: widget.onSelectCustom,
                  onChanged: (profile, _) => widget.onSelectProfile(profile),
                  triggerBuilder: (toggle) => MouseRegion(
                    cursor: widget.added
                        ? SystemMouseCursors.basic
                        : SystemMouseCursors.click,
                    onEnter: (_) => setState(() => _triggerHovered = true),
                    onExit: (_) => setState(() => _triggerHovered = false),
                    child: GestureDetector(
                      key: ValueKey('discover-profile-btn-${widget.itemId}'),
                      behavior: HitTestBehavior.opaque,
                      onTap: widget.added ? null : toggle,
                      child: Container(
                        constraints: const BoxConstraints(maxWidth: 196),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: _triggerHovered && !widget.added
                              ? dwo.rowFill
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 4,
                          children: [
                            Flexible(
                              child: Text(
                                widget.profileLabel ?? context.tr('选择预设'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: DwoText.buttonSmall.copyWith(
                                  fontWeight:
                                      widget.manualRebound ||
                                          widget.profileLabel != null
                                      ? FontWeight.w500
                                      : FontWeight.w400,
                                  color: _triggerHovered && !widget.added
                                      ? (widget.manualRebound
                                            ? dwo.accent
                                            : dwo.textPrimary)
                                      : triggerColor,
                                ),
                              ),
                            ),
                            if (!widget.added)
                              Icon(
                                FLucideIcons.chevronDown,
                                size: 13,
                                color: _triggerHovered
                                    ? (widget.manualRebound
                                          ? dwo.accent
                                          : dwo.textPrimary)
                                    : triggerColor,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EffectiveSummary {
  const _EffectiveSummary({
    required this.contextWindow,
    required this.maxOutput,
    required this.hasImage,
    required this.hasAudio,
    required this.hasVideo,
    required this.thinking,
    required this.upstreamContext,
    required this.upstreamOutput,
  });

  final int contextWindow;
  final int maxOutput;
  final bool hasImage;
  final bool hasAudio;
  final bool hasVideo;
  final bool thinking;
  final bool upstreamContext;
  final bool upstreamOutput;
}

/// Computes an `AgentModelEntry` map for a discovered model after binding or
/// rebinding its profile, mirroring `dwo-model-client::discover`.
Map<String, Object?> buildProviderEntryForBinding({
  required String modelId,
  required String? profile,
  required ModelEntry? base,
  required Map<String, Object?> upstream,
}) {
  final uCtx = (upstream['contextWindowTokens'] as num?)?.toInt();
  final uOut = (upstream['maxOutputTokens'] as num?)?.toInt();
  final hasUpstreamCaps =
      upstream['capabilities'] is Map || upstream['imageInput'] != null;
  final uCaps = hasUpstreamCaps ? capabilitiesFromWire(upstream) : null;
  final uEfforts = upstream['reasoningEfforts'] is List
      ? (upstream['reasoningEfforts'] as List).whereType<String>().toList()
      : null;
  final uSupportsReasoning = upstream['supportsReasoning'] as bool?;
  final uSummary = upstream['reasoningSummary']?.toString().trim();
  final uTemp =
      upstream['temperature'] is num &&
          (upstream['temperature'] as num).isFinite
      ? (upstream['temperature'] as num).toDouble()
      : null;
  final uTopP = upstream['topP'] is num && (upstream['topP'] as num).isFinite
      ? (upstream['topP'] as num).toDouble()
      : null;

  if (profile != null && profile.isNotEmpty && base != null) {
    final entry = <String, Object?>{'modelId': modelId, 'profile': profile};

    final baseCtx =
        parseLeadingTokens(base.context) ?? kDefaultFallbackContextTokens;
    final baseOut =
        parseLeadingTokens(base.maxOutput) ?? kDefaultFallbackMaxOutputTokens;
    final effCtx = (uCtx != null && uCtx > 0) ? uCtx : baseCtx;
    if (uCtx != null && uCtx > 0 && effCtx != baseCtx) {
      entry['contextWindowTokens'] = effCtx;
    }
    final desiredOut = (uOut != null && uOut > 0) ? uOut : baseOut;
    final effOut = _clampMaxOutput(effCtx, desiredOut);
    if ((uOut != null || effOut != desiredOut) && effOut != baseOut) {
      entry['maxOutputTokens'] = effOut;
    }

    if (uCaps != null &&
        (uCaps.image != base.image ||
            uCaps.audio != base.audio ||
            uCaps.video != base.video)) {
      entry['capabilities'] = {
        if (uCaps.image) 'image': true,
        if (uCaps.audio) 'audio': true,
        if (uCaps.video) 'video': true,
      };
    }

    List<String>? nextEfforts;
    if (uEfforts != null) {
      nextEfforts = uEfforts;
    } else if (uSupportsReasoning == false && base.efforts.isNotEmpty) {
      nextEfforts = const <String>[];
    } else if (uSupportsReasoning == true && base.efforts.isEmpty) {
      nextEfforts = const ['auto'];
    }
    final nextSummary = (uSummary != null && uSummary.isNotEmpty)
        ? uSummary
        : base.reasoningSummary;
    final effortsChanged =
        nextEfforts != null && !_sameList(nextEfforts, base.efforts);
    final summaryChanged = nextSummary != base.reasoningSummary;
    if (effortsChanged || summaryChanged) {
      final efforts = nextEfforts ?? base.efforts;
      final def = _chooseDefaultEffort(efforts, base.defaultEffort);
      entry['reasoning'] = {
        'efforts': efforts,
        'default': def,
        if (nextSummary != null && nextSummary.isNotEmpty)
          'summary': nextSummary,
      };
    }

    if (uTemp != null) entry['temperature'] = uTemp;
    if (uTopP != null) entry['topP'] = uTopP;
    return entry;
  }

  // Standalone fallback: upstream values take precedence over
  // 128k / 32k / non-thinking / no-multimodal defaults.
  final ctx = (uCtx != null && uCtx > 0) ? uCtx : kDefaultFallbackContextTokens;
  final out = _clampMaxOutput(
    ctx,
    (uOut != null && uOut > 0) ? uOut : kDefaultFallbackMaxOutputTokens,
  );
  final capsMap = <String, Object?>{
    if (uCaps?.image == true) 'image': true,
    if (uCaps?.audio == true) 'audio': true,
    if (uCaps?.video == true) 'video': true,
  };
  final efforts =
      uEfforts ??
      (uSupportsReasoning == true ? const ['auto'] : const <String>[]);
  final defEffort = _chooseDefaultEffort(efforts, null);
  final reasoningMap = <String, Object?>{
    if (efforts.isNotEmpty) 'efforts': efforts,
    if (efforts.isNotEmpty) 'default': defEffort,
    if (uSummary != null && uSummary.isNotEmpty) 'summary': uSummary,
  };

  return <String, Object?>{
    'modelId': modelId,
    'contextWindowTokens': ctx,
    'maxOutputTokens': out,
    if (capsMap.isNotEmpty) 'capabilities': capsMap,
    if (reasoningMap.isNotEmpty) 'reasoning': reasoningMap,
    'temperature': ?uTemp,
    'topP': ?uTopP,
  };
}

String _defaultEndpoint(String baseUrl) {
  final trimmed = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  return trimmed.isEmpty ? '' : '$trimmed/models';
}

int _clampMaxOutput(int contextWindow, int desired) {
  if (desired > 0 && desired < contextWindow) return desired;
  final half = (contextWindow ~/ 2).clamp(1, kDefaultFallbackMaxOutputTokens);
  return half >= contextWindow ? (contextWindow - 1).clamp(1, half) : half;
}

String _chooseDefaultEffort(List<String> efforts, String? preferred) {
  if (efforts.isEmpty) return 'auto';
  if (preferred != null && efforts.contains(preferred)) return preferred;
  if (efforts.contains('auto')) return 'auto';
  if (efforts.contains('medium')) return 'medium';
  return efforts.first;
}

bool _sameList(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
