part of '../settings_page.dart';

/// 「显示全部」供应商弹窗：展示已配置供应商与全部内置预设，支持搜索，点开即进入配置。
class _AllProvidersDialog extends StatefulWidget {
  const _AllProvidersDialog({required this.items, required this.onPick});

  final List<Object> items;
  final ValueChanged<Object> onPick;

  @override
  State<_AllProvidersDialog> createState() => _AllProvidersDialogState();
}

class _AllProvidersDialogState extends State<_AllProvidersDialog> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  String _idOf(Object item) =>
      item is ProviderPreset ? item.id : (item as ProviderEntry).id;

  String _labelOf(Object item) =>
      item is ProviderPreset ? item.label : (item as ProviderEntry).label;

  String _baseUrlOf(Object item) =>
      item is ProviderPreset ? item.baseUrl : (item as ProviderEntry).baseUrl;

  int _modelCountOf(Object item) => item is ProviderPreset
      ? item.models.length
      : (item as ProviderEntry).modelCount;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final q = _query.trim().toLowerCase();
    final filtered = [
      for (final item in widget.items)
        if (q.isEmpty ||
            _labelOf(item).toLowerCase().contains(q) ||
            _idOf(item).toLowerCase().contains(q) ||
            _baseUrlOf(item).toLowerCase().contains(q))
          item,
    ];

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 580),
        child: DwoPopupPanel(
          width: 520,
          radius: DwoMetrics.shellSpotlightRadius,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _CatalogSpotlightSearchBar(
                controller: _searchController,
                hintText: l10n.t('搜索供应商'),
                onChanged: (value) => setState(() => _query = value),
                onClear: () {
                  _searchController.clear();
                  setState(() => _query = '');
                },
                onClose: () => Navigator.of(context).pop(),
              ),
              Flexible(
                child: filtered.isEmpty
                    ? Padding(
                        padding: DwoMetrics.shellSpotlightListPadding,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _CatalogSpotlightGroupHead(
                              label: l10n.t('全部供应商'),
                              count: filtered.length,
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 24,
                              ),
                              child: Text(
                                l10n.t('没有匹配的项'),
                                textAlign: TextAlign.center,
                                style: DwoText.shellSpotlightMeta.copyWith(
                                  color: dwo.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    : DwoScrollFade(
                        edgeFade: DwoMetrics.shellListEdgeFade,
                        child: ListView.separated(
                          shrinkWrap: true,
                          padding: DwoMetrics.shellSpotlightListPadding,
                          itemCount: filtered.length + 1,
                          separatorBuilder: (_, _) => const SizedBox(height: 2),
                          itemBuilder: (context, index) {
                            if (index == 0) {
                              return _CatalogSpotlightGroupHead(
                                label: l10n.t('全部供应商'),
                                count: filtered.length,
                              );
                            }
                            final item = filtered[index - 1];
                            final id = _idOf(item);
                            final isConfigured = item is ProviderEntry;
                            final isEnabled = isConfigured && item.enabled;
                            final badge = isConfigured
                                ? l10n.t(isEnabled ? '已启用' : '已停用')
                                : null;
                            final host = cleanHostLabel(_baseUrlOf(item));
                            final count = _modelCountOf(item);
                            return _PickerActionTile(
                              key: ValueKey('picker-$id'),
                              title: _labelOf(item),
                              badge: badge,
                              badgeAccent: isEnabled,
                              subtitle: host,
                              monoSubtitle: true,
                              trailing: count > 0
                                  ? l10n.modelCount(count)
                                  : null,
                              onTap: () {
                                final pick = widget.onPick;
                                Navigator.of(context).pop();
                                pick(item);
                              },
                            );
                          },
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

/// 「显示全部」模型家族弹窗：按需流式列出已修改/自定义与 `config/models/model-catalog.yaml`
/// 中的全部模型家族（支持按家族名或具体模型名搜索），点选后按需加载该家族进入编辑弹窗。
class _AllFamiliesDialog extends ConsumerStatefulWidget {
  const _AllFamiliesDialog({
    required this.snapshot,
    required this.onPickLoaded,
    required this.onPickLocal,
  });

  final SettingsSnapshot snapshot;
  final ValueChanged<LoadedCatalogFamily> onPickLoaded;
  final ValueChanged<ModelFamilyEntry> onPickLocal;

  @override
  ConsumerState<_AllFamiliesDialog> createState() => _AllFamiliesDialogState();
}

class _AllFamiliesDialogState extends ConsumerState<_AllFamiliesDialog> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  List<CatalogFamilySummary> _items = const [];
  bool _loading = false;
  String? _openingFamily;
  String? _error;
  Timer? _debounce;
  int _requestSeq = 0;
  bool _updatingCatalog = false;
  bool _editingCatalogUrl = false;
  String? _catalogNotice;
  bool _catalogNoticeError = false;
  late final TextEditingController _catalogUrlController =
      TextEditingController(
        text:
            widget.snapshot.catalogMeta?.sourceUrl ??
            'https://models.dev/api.json',
      );

  @override
  void initState() {
    super.initState();
    _items = _seedFromSnapshot();
    unawaited(_fetch(''));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    _catalogUrlController.dispose();
    super.dispose();
  }

  Future<void> _updateCatalog() async {
    if (_updatingCatalog) return;
    final l10n = DwoL10n.of(context);
    setState(() {
      _updatingCatalog = true;
      _catalogNotice = null;
      _catalogNoticeError = false;
    });
    try {
      final rawUrl = _catalogUrlController.text.trim();
      final result = await ref
          .read(settingsControllerProvider.notifier)
          .updateModelCatalog(url: rawUrl.isEmpty ? null : rawUrl);
      if (!mounted) return;
      final notModified = result['notModified'] == true;
      final rawCatalog = result['catalog'] ?? result['status'];
      final status = rawCatalog is Map
          ? ModelCatalogMeta.fromWire(
              Map<String, Object?>.from(rawCatalog),
            )
          : ref.read(settingsControllerProvider).asData?.value.catalogMeta;
      final preserved = (result['preservedProfiles'] as List? ?? const [])
          .whereType<String>()
          .length;
      setState(() {
        _updatingCatalog = false;
        _catalogNoticeError = false;
        if (notModified) {
          _catalogNotice = l10n.t('已是最新版本');
        } else {
          final count = status?.modelCount ?? 0;
          _catalogNotice = l10n.isEnglish
              ? 'Updated: $count models${preserved > 0 ? ' ($preserved preserved)' : ''}'
              : '已更新：$count 个模型${preserved > 0 ? '（$preserved 个旧引用已保留）' : ''}';
        }
      });
      if (!notModified) unawaited(_fetch(_query));
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _updatingCatalog = false;
        _catalogNoticeError = true;
        _catalogNotice = '$error';
      });
    }
  }

  String _formatCatalogSize(int bytes) {
    if (bytes <= 0) return '';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  String _formatCatalogDate(String iso) {
    final trimmed = iso.trim();
    return trimmed.length >= 10 ? trimmed.substring(0, 10) : trimmed;
  }

  List<CatalogFamilySummary> _seedFromSnapshot() {
    final custom = widget.snapshot.customFamilies.toSet();
    final items = <CatalogFamilySummary>[];
    for (final family in widget.snapshot.modelFamilies) {
      var maxCtx = 0;
      for (final m in family.models) {
        final ctx =
            parseLeadingTokens(m.context) ??
            parseLeadingTokens(m.contextShort) ??
            0;
        if (ctx > maxCtx) maxCtx = ctx;
      }
      items.add(
        CatalogFamilySummary(
          family: family.label,
          displayName: family.displayName,
          modelCount: family.modelCount,
          maxContextWindowTokens: maxCtx,
          source: custom.contains(family.label) ? 'custom' : 'catalog',
          modified: custom.contains(family.label),
        ),
      );
    }
    items.sort((a, b) {
      int rank(CatalogFamilySummary e) =>
          e.source == 'custom' ? 0 : (e.modified ? 1 : 2);
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : a.family.compareTo(b.family);
    });
    return items;
  }

  Future<void> _fetch(String query) async {
    final seq = ++_requestSeq;
    final supports = ref.read(
      managementSupportsProvider('model.family.list.all'),
    );
    if (!supports) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await ref
          .read(settingsControllerProvider.notifier)
          .browseCatalogFamilies(query: query);
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _items = result;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  void _onQueryChanged(String value) {
    setState(() => _query = value);
    _debounce?.cancel();
    if (ref.read(managementSupportsProvider('model.family.list.all'))) {
      _debounce = Timer(const Duration(milliseconds: 180), () {
        if (mounted) unawaited(_fetch(value));
      });
    }
  }

  Future<void> _pick(CatalogFamilySummary item) async {
    if (_openingFamily != null) return;
    final local = widget.snapshot.modelFamilies
        .where((f) => f.label == item.family)
        .firstOrNull;
    final supportsFamilyRpc = ref.read(
      managementSupportsProvider('model.family.get'),
    );
    if (local != null && !supportsFamilyRpc) {
      final pickLocal = widget.onPickLocal;
      Navigator.of(context).pop();
      pickLocal(local);
      return;
    }
    setState(() {
      _openingFamily = item.family;
      _error = null;
    });
    try {
      final loaded = await ref
          .read(settingsControllerProvider.notifier)
          .loadCatalogFamily(item.family);
      if (!mounted) return;
      if (loaded != null) {
        final pickLoaded = widget.onPickLoaded;
        Navigator.of(context).pop();
        pickLoaded(loaded);
      } else if (local != null) {
        final pickLocal = widget.onPickLocal;
        Navigator.of(context).pop();
        pickLocal(local);
      } else {
        setState(() => _openingFamily = null);
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _openingFamily = null;
        _error = '$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final q = _query.trim().toLowerCase();
    final filtered = [
      for (final item in _items)
        if (q.isEmpty ||
            item.family.toLowerCase().contains(q) ||
            item.displayName.toLowerCase().contains(q) ||
            item.matchedModels.any((m) => m.toLowerCase().contains(q)))
          item,
    ];

    final liveMeta =
        ref.watch(settingsControllerProvider).asData?.value.catalogMeta ??
        widget.snapshot.catalogMeta;
    final canUpdateCatalog = ref.watch(
      managementSupportsProvider('model.catalog.sync'),
    );
    final metaParts = <String>[];
    if (liveMeta != null && liveMeta.available) {
      metaParts.add(
        l10n.isEnglish
            ? '${liveMeta.modelCount} models'
            : '${liveMeta.modelCount} 个模型',
      );
      final date = _formatCatalogDate(liveMeta.updatedAt);
      if (date.isNotEmpty) metaParts.add(date);
      final size = _formatCatalogSize(liveMeta.sizeBytes);
      if (size.isNotEmpty) metaParts.add(size);
    } else if (canUpdateCatalog) {
      metaParts.add(l10n.t('尚未下载'));
    }

    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 620),
        child: DwoPopupPanel(
          width: 520,
          radius: DwoMetrics.shellSpotlightRadius,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _CatalogSpotlightSearchBar(
                controller: _searchController,
                hintText: l10n.t('搜索模型家族或模型名'),
                onChanged: _onQueryChanged,
                onClear: () {
                  _searchController.clear();
                  _onQueryChanged('');
                },
                onClose: () => Navigator.of(context).pop(),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                  child: Text(
                    _error!,
                    style: DwoText.bodySmall.copyWith(color: dwo.danger),
                  ),
                ),
              Flexible(
                child: filtered.isEmpty
                    ? Padding(
                        padding: DwoMetrics.shellSpotlightListPadding,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _CatalogSpotlightGroupHead(
                              label: l10n.t('全部模型家族'),
                              count: filtered.length,
                              trailing: _loading ? l10n.t('正在加载模型库…') : null,
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 24,
                              ),
                              child: Text(
                                l10n.t('没有匹配的项'),
                                textAlign: TextAlign.center,
                                style: DwoText.shellSpotlightMeta.copyWith(
                                  color: dwo.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    : DwoScrollFade(
                        edgeFade: DwoMetrics.shellListEdgeFade,
                        child: ListView.separated(
                          shrinkWrap: true,
                          padding: DwoMetrics.shellSpotlightListPadding,
                          itemCount: filtered.length + 1,
                          separatorBuilder: (_, _) => const SizedBox(height: 2),
                          itemBuilder: (context, index) {
                            if (index == 0) {
                              return _CatalogSpotlightGroupHead(
                                label: l10n.t('全部模型家族'),
                                count: filtered.length,
                                trailing: _loading ? l10n.t('正在加载模型库…') : null,
                              );
                            }
                            final item = filtered[index - 1];
                            final maxCtx = formatCompactTokens(
                              item.maxContextWindowTokens,
                            );
                            final meta = maxCtx.isEmpty
                                ? l10n.modelCount(item.modelCount)
                                : '$maxCtx · ${l10n.modelCount(item.modelCount)}';
                            final badge = item.source == 'custom'
                                ? l10n.t('自定义')
                                : item.modified
                                ? l10n.t('已修改')
                                : l10n.t('模型库');
                            final badgeAccent =
                                item.source == 'custom' || item.modified;
                            final subtitle = item.matchedModels.isNotEmpty
                                ? item.matchedModels.join(' · ')
                                : (item.displayName.toLowerCase() !=
                                          item.family.toLowerCase()
                                      ? item.family
                                      : '');
                            final isOpening = _openingFamily == item.family;
                            return _PickerActionTile(
                              key: ValueKey('picker-${item.family}'),
                              title: item.displayName,
                              badge: badge,
                              badgeAccent: badgeAccent,
                              subtitle: subtitle,
                              monoSubtitle: item.matchedModels.isEmpty,
                              trailing: isOpening ? '…' : meta,
                              monoTrailing: true,
                              onTap: () => unawaited(_pick(item)),
                            );
                          },
                        ),
                      ),
              ),
              if (metaParts.isNotEmpty || canUpdateCatalog) ...[
                const DwoDivider(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 14, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 8,
                    children: [
                      if (_editingCatalogUrl)
                        Container(
                          height: 32,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: BoxDecoration(
                            color: dwo.glassInset,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: dwo.borderSoft),
                          ),
                          child: Row(
                            spacing: 6,
                            children: [
                              Text(
                                l10n.t('更新地址'),
                                style: DwoText.bodySmall.copyWith(
                                  color: dwo.textSecondary,
                                ),
                              ),
                              Expanded(
                                child: TextField(
                                  key: const ValueKey(
                                    'model-catalog-url-input',
                                  ),
                                  controller: _catalogUrlController,
                                  enabled: !_updatingCatalog,
                                  style: DwoText.bodySmall.copyWith(
                                    fontFamilyFallback: DwoFonts.monoFallback,
                                    color: dwo.textPrimary,
                                  ),
                                  decoration: InputDecoration.collapsed(
                                    hintText:
                                        liveMeta?.defaultUrl ??
                                        'https://models.dev/api.json',
                                    hintStyle: DwoText.bodySmall.copyWith(
                                      color: dwo.textDisabled,
                                    ),
                                  ),
                                  onSubmitted: (_) => unawaited(_updateCatalog()),
                                ),
                              ),
                            ],
                          ),
                        ),
                      Row(
                        spacing: 8,
                        children: [
                          Expanded(
                            child: Text(
                              _catalogNotice ?? metaParts.join(' · '),
                              key: const ValueKey(
                                'model-catalog-meta-summary',
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: DwoText.bodySmall.copyWith(
                                color: _catalogNoticeError
                                    ? dwo.danger
                                    : dwo.textSecondary,
                              ),
                            ),
                          ),
                          if (canUpdateCatalog) ...[
                            DwoIconButton.small(
                              key: const ValueKey('toggle-catalog-url'),
                              icon: FLucideIcons.link2,
                              color: _editingCatalogUrl
                                  ? dwo.accent
                                  : dwo.textSecondary,
                              onPressed: _updatingCatalog
                                  ? null
                                  : () => setState(
                                      () => _editingCatalogUrl =
                                          !_editingCatalogUrl,
                                    ),
                            ),
                            DwoButton(
                              key: const ValueKey('update-model-catalog'),
                              label: l10n.t(
                                _updatingCatalog ? '更新中…' : '更新数据',
                              ),
                              icon: FLucideIcons.refreshCw,
                              variant: DwoButtonVariant.glass,
                              size: DwoButtonSize.small,
                              onPressed: _updatingCatalog
                                  ? null
                                  : () => unawaited(_updateCatalog()),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _CatalogSpotlightSearchBar extends StatelessWidget {
  const _CatalogSpotlightSearchBar({
    required this.controller,
    required this.hintText,
    required this.onChanged,
    required this.onClear,
    required this.onClose,
  });

  final TextEditingController controller;
  final String hintText;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return SizedBox(
      height: DwoMetrics.shellSpotlightSearchHeight,
      child: Padding(
        padding: DwoMetrics.shellSpotlightSearchPadding,
        child: Row(
          spacing: DwoMetrics.shellSpotlightSearchGap,
          children: [
            Icon(
              FLucideIcons.search,
              size: DwoMetrics.shellSpotlightSearchIcon,
              color: dwo.textSecondary,
            ),
            Expanded(
              child: TextField(
                key: const ValueKey('catalog-picker-search'),
                autofocus: true,
                controller: controller,
                contextMenuBuilder: dwoEditableContextMenu,
                onChanged: onChanged,
                cursorColor: dwo.accent,
                style: DwoText.shellSpotlightInput.copyWith(
                  color: dwo.textPrimary,
                ),
                decoration: InputDecoration.collapsed(
                  hintText: hintText,
                  hintStyle: DwoText.shellSpotlightInput.copyWith(
                    color: dwo.textSecondary,
                  ),
                ),
              ),
            ),
            if (controller.text.isNotEmpty)
              DwoIconButton.small(
                icon: FLucideIcons.x,
                color: dwo.textSecondary,
                onPressed: onClear,
              )
            else
              DwoIconButton.small(
                icon: FLucideIcons.x,
                color: dwo.textSecondary,
                onPressed: onClose,
              ),
          ],
        ),
      ),
    );
  }
}

class _CatalogSpotlightGroupHead extends StatelessWidget {
  const _CatalogSpotlightGroupHead({
    required this.label,
    required this.count,
    this.trailing,
  });

  final String label;
  final int count;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return SizedBox(
      height: DwoMetrics.shellSpotlightGroupHeight,
      child: Padding(
        padding: DwoMetrics.shellSpotlightGroupPadding,
        child: Row(
          spacing: 6,
          children: [
            Text(
              label,
              style: DwoText.shellSpotlightGroup.copyWith(
                color: dwo.textSecondary,
              ),
            ),
            Text(
              '$count',
              style: DwoText.shellSpotlightGroup.copyWith(
                color: dwo.textDisabled,
              ),
            ),
            if (trailing != null)
              Text(
                trailing!,
                style: DwoText.shellSpotlightGroup.copyWith(
                  color: dwo.textSecondary,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _PickerActionTile extends StatefulWidget {
  const _PickerActionTile({
    super.key,
    required this.title,
    required this.onTap,
    this.badge,
    this.badgeAccent = false,
    this.subtitle = '',
    this.monoSubtitle = false,
    this.trailing,
    this.monoTrailing = false,
  });

  final String title;
  final String? badge;
  final bool badgeAccent;
  final String subtitle;
  final bool monoSubtitle;
  final String? trailing;
  final bool monoTrailing;
  final VoidCallback onTap;

  @override
  State<_PickerActionTile> createState() => _PickerActionTileState();
}

class _PickerActionTileState extends State<_PickerActionTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: _hovered
                ? dwo.accent.withValues(alpha: 0.14)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(
              DwoMetrics.shellSpotlightItemRadius,
            ),
          ),
          child: Row(
            spacing: 10,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 2,
                  children: [
                    Row(
                      spacing: 8,
                      children: [
                        Flexible(
                          child: Text(
                            widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DwoText.shellRow.copyWith(
                              color: dwo.textPrimary,
                            ),
                          ),
                        ),
                        if (widget.badge != null)
                          Text(
                            widget.badge!,
                            maxLines: 1,
                            style: DwoText.bodySmall.copyWith(
                              fontWeight: widget.badgeAccent
                                  ? FontWeight.w500
                                  : FontWeight.w400,
                              color: widget.badgeAccent
                                  ? dwo.accent
                                  : dwo.textSecondary,
                            ),
                          ),
                      ],
                    ),
                    if (widget.subtitle.isNotEmpty)
                      Text(
                        widget.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DwoText.shellMenuDesc.copyWith(
                          fontFamilyFallback: widget.monoSubtitle
                              ? DwoFonts.monoFallback
                              : null,
                          color: dwo.textSecondary,
                        ),
                      ),
                  ],
                ),
              ),
              if (widget.trailing != null)
                Text(
                  widget.trailing!,
                  style: DwoText.bodySmall.copyWith(
                    fontFamilyFallback: widget.monoTrailing
                        ? DwoFonts.monoFallback
                        : null,
                    color: dwo.textSecondary,
                  ),
                ),
              Icon(
                FLucideIcons.chevronRight,
                size: 14,
                color: dwo.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
