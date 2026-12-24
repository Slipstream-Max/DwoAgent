part of 'mobile_settings.dart';

// Fetch the full directory only while the family tab is being viewed.
final _mobileFamilies = FutureProvider.autoDispose
    .family<List<CatalogFamilySummary>, String>((ref, query) async {
      ref.watch(daemonConnectionProvider);
      ref.watch(settingsControllerProvider.select((s) => s.value?.catalogMeta));
      if (query.isNotEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 180));
        if (!ref.mounted) return const [];
      }
      return ref
          .read(settingsControllerProvider.notifier)
          .browseCatalogFamilies(query: query);
    });

/// Keep editing and model discovery in the same draft as desktop. The host
/// enables entire providers. Individual bindings can be edited or removed.
class _CatalogPage extends ConsumerStatefulWidget {
  const _CatalogPage();

  @override
  ConsumerState<_CatalogPage> createState() => _CatalogPageState();
}

class _CatalogPageState extends ConsumerState<_CatalogPage> {
  final _expanded = <String>{};
  bool _families = false;
  String _query = '';
  String? _opening;
  bool _syncing = false;

  Future<void> _editor(ModelCatalogDialog dialog) => showDwoDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => dialog,
  );

  Future<void> _editFamily(SettingsSnapshot settings, String id) async {
    if (_opening != null) return;
    final host = ref.read(daemonConnectionProvider);
    setState(() => _opening = id);
    try {
      final loaded = ref.read(managementSupportsProvider('model.family.get'))
          ? await ref
                .read(settingsControllerProvider.notifier)
                .loadCatalogFamily(id)
          : null;
      if (!mounted || ref.read(daemonConnectionProvider) != host) return;
      final entry =
          loaded?.entry ??
          settings.modelFamilies.where((f) => f.label == id).firstOrNull;
      if (entry == null) throw StateError(context.tr('没有匹配的项'));
      await _editor(
        ModelCatalogDialog.family(
          entry: entry,
          initialRaw: loaded?.rawSpec,
          resettable: loaded?.resettable ?? false,
          allowExistingModelRemoval: true,
          removableModelIds: loaded?.resettable == true
              ? entry.customModelIds
              : {for (final model in entry.models) model.requestId},
        ),
      );
      if (mounted) ref.invalidate(_mobileFamilies);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _opening = null);
    }
  }

  Future<void> _syncCatalog(ModelCatalogMeta? meta) async {
    final host = ref.read(daemonConnectionProvider);
    var url = meta?.sourceUrl ?? '';
    final confirmed = await showMobileBottomSheet<bool>(
      context: context,
      builder: (sheet) => SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            MobileSheetHeader(title: sheet.tr('模型库')),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 16,
                children: [
                  if (meta != null && meta.available)
                    Text(
                      [
                        DwoL10n.current.modelCount(meta.modelCount),
                        if (meta.updatedAt.isNotEmpty)
                          meta.updatedAt.split('T').first,
                        if (meta.sizeBytes > 0)
                          formatStorageBytes(meta.sizeBytes),
                      ].join(' · '),
                      style: DwoText.hint.copyWith(
                        color: sheet.dwo.textSecondary,
                      ),
                    ),
                  TextFormField(
                    initialValue: url,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: sheet.tr('更新地址'),
                      hintText: meta?.defaultUrl,
                    ),
                    onChanged: (value) => url = value,
                  ),
                  MobilePrimaryButton(
                    label: sheet.tr('更新数据'),
                    glow: false,
                    onPressed: () => Navigator.pop(sheet, true),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (!mounted ||
        confirmed != true ||
        ref.read(daemonConnectionProvider) != host) {
      return;
    }
    setState(() => _syncing = true);
    try {
      final result = await ref
          .read(settingsControllerProvider.notifier)
          .updateModelCatalog(url: url.trim().isEmpty ? null : url.trim());
      if (!mounted || ref.read(daemonConnectionProvider) != host) return;
      ref.invalidate(_mobileFamilies);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.tr(result['notModified'] == true ? '已是最新版本' : '状态已更新'),
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$error')));
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  void _edit(SettingsSnapshot settings, [ProviderEntry? provider]) {
    final preset = settings.providerPresets[provider?.id];
    _editor(
      ModelCatalogDialog.provider(
        entry: provider,
        resettable: preset?.models.isNotEmpty ?? false,
        builtinPreset: preset,
        allowExistingModelRemoval: provider != null,
        removableModelIds: {
          if (provider != null)
            for (final model in provider.models)
              if (!(preset?.models.contains(model.profile) ?? false))
                model.requestId,
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(settingsControllerProvider);
    final settings = state.asData?.value;
    final controller = ref.read(settingsControllerProvider.notifier);
    final canEdit = ref.watch(managementSupportsProvider('provider.set'));
    final canCreate = ref.watch(managementSupportsProvider('provider.add'));
    final canDiscover = ref.watch(
      managementSupportsProvider('provider.add.autofill'),
    );
    final busy = ref.watch(
      managementStatusProvider('settings').select((s) => s.busy),
    );
    final dwo = context.dwo;
    if (settings == null) {
      return _SettingsScaffold(
        title: '供应商与模型',
        host: true,
        body: Center(
          child: state.hasError
              ? TextButton(
                  onPressed: () => ref.invalidate(settingsControllerProvider),
                  child: Text(context.tr('重试')),
                )
              : DwoStepSpinner(size: 18, color: dwo.accent),
        ),
      );
    }
    final canCreateFamily = ref.watch(
      managementSupportsProvider('model.family.add'),
    );
    final configured = {for (final p in settings.providers) p.id};
    bool matches(String value) => value.toLowerCase().contains(_query);
    final providers = [
      for (final enabled in [true, false])
        for (final provider in settings.providers)
          if (enabled == provider.enabled &&
              (matches(provider.label) ||
                  matches(provider.id) ||
                  matches(provider.baseUrl) ||
                  provider.models.any(
                    (m) => matches(m.requestId) || matches(m.label),
                  )))
            provider,
    ];
    final presets = [
      for (final preset in settings.providerPresets.values)
        if (!configured.contains(preset.id) &&
            (matches(preset.label) ||
                matches(preset.id) ||
                matches(preset.baseUrl) ||
                preset.models.any(matches)))
          preset,
    ];
    return _SettingsScaffold(
      title: '供应商与模型',
      host: true,
      action: MobileCircleButton(
        icon: FLucideIcons.plus,
        tooltip: context.tr(_families ? '新建模型家族' : '新建供应商'),
        onPressed: busy || !(_families ? canCreateFamily : canCreate)
            ? null
            : () async {
                if (!_families) {
                  _edit(settings);
                  return;
                }
                await _editor(const ModelCatalogDialog.family());
                if (mounted) ref.invalidate(_mobileFamilies);
              },
      ),
      children: [
        MobileSettingSegments<bool>(
          current: _families,
          values: const [false, true],
          label: (family) => context.tr(family ? '模型家族' : '供应商'),
          onChanged: (family) => setState(() {
            _families = family;
            _query = '';
          }),
        ),
        const SizedBox(height: 12),
        MobileCard(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: TextField(
            key: ValueKey(_families ? 'families-search' : 'providers-search'),
            style: DwoText.body.copyWith(color: dwo.textPrimary),
            decoration: InputDecoration(
              icon: Icon(
                FLucideIcons.search,
                size: 17,
                color: dwo.textSecondary,
              ),
              hintText: context.tr(_families ? '搜索模型家族或模型名' : '搜索供应商'),
              hintStyle: DwoText.body.copyWith(color: dwo.textSecondary),
              border: InputBorder.none,
            ),
            onChanged: (text) =>
                setState(() => _query = text.trim().toLowerCase()),
          ),
        ),
        const SizedBox(height: 12),
        if (_families)
          ..._familyRows(settings, busy)
        else ...[
          for (final provider in providers) ...[
            _SettingsCard(
              rows: [
                _SettingsRow(
                  key: ValueKey('mobile-provider-${provider.id}'),
                  icon: FLucideIcons.boxes,
                  title: provider.label,
                  subtitle: DwoL10n.current.modelCount(provider.modelCount),
                  onTap: () => setState(() {
                    if (!_expanded.add(provider.id)) {
                      _expanded.remove(provider.id);
                    }
                  }),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _expanded.contains(provider.id)
                            ? FLucideIcons.chevronDown
                            : FLucideIcons.chevronRight,
                        size: 15,
                        color: dwo.textSecondary,
                      ),
                      MobileCircleButton(
                        icon: FLucideIcons.pencil,
                        ghost: true,
                        tooltip: context.tr('编辑供应商'),
                        onPressed: busy
                            ? null
                            : () => _edit(settings, provider),
                      ),
                      DwoSwitch(
                        key: ValueKey('mobile-provider-toggle-${provider.id}'),
                        value: provider.enabled,
                        onChanged: canEdit && !busy
                            ? (enabled) => controller.setProvider(provider.id, {
                                'enabled': enabled,
                              })
                            : null,
                      ),
                    ],
                  ),
                ),
                if (_expanded.contains(provider.id)) ...[
                  for (final model in provider.models)
                    _SettingsRow(
                      icon: FLucideIcons.box,
                      title: model.label,
                      subtitle: model.label == model.requestId
                          ? null
                          : model.requestId,
                      detail:
                          settings.defaultModel ==
                              '${provider.id}/${model.requestId}'
                          ? context.tr('默认')
                          : null,
                      onTap: () => _edit(settings, provider),
                    ),
                  _SettingsRow(
                    icon: FLucideIcons.listFilter,
                    title: context.tr(canDiscover ? '添加或探测模型' : '添加模型'),
                    onTap: () => _edit(settings, provider),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 10),
          ],
          if (presets.isNotEmpty) ...[
            const _GroupLabel('未配置预设'),
            for (final preset in presets)
              _SettingsRow(
                icon: FLucideIcons.boxes,
                title: preset.label,
                detail: DwoL10n.current.modelCount(preset.models.length),
                onTap: canCreate && !busy
                    ? () => _editor(ModelCatalogDialog.provider(preset: preset))
                    : null,
              ),
          ] else if (providers.isEmpty)
            _GroupLabel(_query.isEmpty ? '还没有已配置的供应商' : '没有匹配的项'),
        ],
      ],
    );
  }

  List<Widget> _familyRows(SettingsSnapshot settings, bool busy) {
    final supports = ref.watch(
      managementSupportsProvider('model.family.list.all'),
    );
    final remote = supports ? ref.watch(_mobileFamilies(_query)) : null;
    final custom = settings.customFamilies.toSet();
    final entries = <String, ({String title, int count, bool modified})>{
      for (final f in settings.modelFamilies)
        if (f.displayName.toLowerCase().contains(_query) ||
            f.label.toLowerCase().contains(_query) ||
            f.models.any(
              (m) =>
                  m.label.toLowerCase().contains(_query) ||
                  m.requestId.toLowerCase().contains(_query),
            ))
          f.label: (
            title: f.displayName,
            count: f.modelCount,
            modified: custom.contains(f.label),
          ),
      for (final f in remote?.value ?? const <CatalogFamilySummary>[])
        f.family: (
          title: f.displayName,
          count: f.modelCount,
          modified: f.modified || f.source == 'custom',
        ),
    };
    return [
      if (ref.watch(managementSupportsProvider('model.catalog.sync')))
        _SettingsCard(
          rows: [
            _SettingsRow(
              icon: FLucideIcons.refreshCw,
              title: context.tr('模型库'),
              detail: context.tr(_syncing ? '更新中…' : '更新数据'),
              onTap: _syncing || busy
                  ? null
                  : () => _syncCatalog(settings.catalogMeta),
            ),
          ],
        ),
      if (remote?.isLoading == true)
        Center(child: DwoStepSpinner(size: 18, color: context.dwo.accent))
      else if (remote?.hasError == true)
        TextButton(
          onPressed: () => ref.invalidate(_mobileFamilies(_query)),
          child: Text(context.tr('重试')),
        )
      else if (entries.isEmpty)
        const _GroupLabel('没有匹配的项'),
      for (final modified in [true, false])
        for (final entry in entries.entries)
          if (entry.value.modified == modified)
            _SettingsRow(
              icon: modified ? FLucideIcons.pencil : FLucideIcons.layers,
              title: entry.value.title,
              detail: DwoL10n.current.modelCount(entry.value.count),
              trailing: _opening == entry.key
                  ? DwoStepSpinner(size: 16, color: context.dwo.accent)
                  : null,
              onTap: busy ? null : () => _editFamily(settings, entry.key),
            ),
    ];
  }
}
