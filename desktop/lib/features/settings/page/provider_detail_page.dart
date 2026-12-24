import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../daemon/daemon_repository.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_icon_button.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_scroll_fade.dart';
import '../../../design/components/dwo_search_field.dart';
import '../../../design/components/dwo_surface.dart';
import '../../../design/components/dwo_switch.dart';
import '../../../design/components/dwo_scroll_behavior.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/provider_draft_helpers.dart';
import '../model/provider_input_helpers.dart';
import '../model/settings_models.dart';
import '../model/settings_wire.dart';
import '../state/management_state.dart';
import '../state/settings_controller.dart';
import '../widget/catalog_visuals.dart';
import '../widget/provider_discover_dialog.dart';
import '../widget/settings_model_picker.dart';
import 'model_detail_page.dart';
import 'model_template_editing.dart';

/// Owner configuration and all model drafts are saved together.
class ModelCatalogDialog extends ConsumerStatefulWidget {
  const ModelCatalogDialog.family({
    super.key,
    ModelFamilyEntry? entry,
    this.resettable = false,
    this.initialRaw,
    this.builtinPreset,
    this.allowExistingModelRemoval = false,
    this.removableModelIds = const {},
    this.onSave,
    this.embedded = false,
    this.onSaved,
    this.onRemoved,
    this.onCancel,
  }) : family = entry,
       provider = null,
       preset = null,
       familyMode = true;

  const ModelCatalogDialog.provider({
    super.key,
    ProviderEntry? entry,
    this.preset,
    this.builtinPreset,
    this.resettable = false,
    this.allowExistingModelRemoval = false,
    this.removableModelIds = const {},
    this.onSave,
    this.embedded = false,
    this.onSaved,
    this.onRemoved,
    this.onCancel,
  }) : provider = entry,
       family = null,
       initialRaw = null,
       familyMode = false;

  final ModelFamilyEntry? family;
  final ProviderEntry? provider;

  /// 新建时用哪条内置预设（`resources/providers/<id>.yaml`）。
  /// `null` = 从空白开始。
  final ProviderPreset? preset;

  /// 外部按需加载的家族原始 wire 数据（例如从 `config/models/model-catalog.yaml` 流式读取）。
  final Map<String, Object?>? initialRaw;

  /// 已配置内置供应商的默认模型别名，用于逐模型恢复。
  final ProviderPreset? builtinPreset;
  final bool resettable;
  final bool allowExistingModelRemoval;
  final Set<String> removableModelIds;
  final bool familyMode;
  final Future<bool> Function(String, Map<String, Object?>)? onSave;
  final bool embedded;
  final VoidCallback? onSaved;
  final VoidCallback? onRemoved;
  final VoidCallback? onCancel;

  @override
  ConsumerState<ModelCatalogDialog> createState() => _ModelCatalogDialogState();
}

class _ModelCatalogDialogState extends ConsumerState<ModelCatalogDialog>
    with ModelTemplateEditing<ModelCatalogDialog> {
  static const double _popupWidth = DwoMetrics.channelDetailDialogWidth;
  static const double _popupMaxHeight = 760;

  bool get _isNew => widget.family == null && widget.provider == null;
  String get _id =>
      widget.family?.label ?? widget.provider?.id ?? widget.preset?.id ?? '';
  bool get _editableName => !widget.familyMode || _isNew || !widget.resettable;

  late String _name;
  late String _baseUrl;
  String _apiKeyInput = '';
  bool _enabled = false;
  bool _enabledManuallyToggled = false;
  List<String> _providerHostedTools = [];
  String _providerImageFileUrl = '';
  String _providerPromptCacheKey = '';
  bool _serverFeaturesExpanded = false;
  bool _providerCustomCacheMode = false;
  final _providerToolInput = TextEditingController();
  final _providerCacheInput = TextEditingController();
  String? _providerToolError;
  String? _providerCacheError;
  late final Map<String, Object?> _raw;
  final _models = <ModelEditDraft>[];

  List<String> get _hostedToolOptions => {
    ..._providerHostedTools,
    for (final model in _models)
      ...(model.value['hostedTools'] as List? ?? []).whereType<String>(),
  }.toList();

  @override
  void dispose() {
    _providerToolInput.dispose();
    _providerCacheInput.dispose();
    super.dispose();
  }

  bool _modelsChanged = false;
  bool _saving = false;
  bool _discovering = false;
  bool _quickConfiguring = false;
  bool _showAllModels = false;
  bool _batchSelectMode = false;
  final Set<ModelEditDraft> _selectedModels = Set<ModelEditDraft>.identity();
  ModelEditDraft? _lastBatchToggled;
  String _modelFilter = '';
  String? _probedBaseUrl;
  String? _quickConfigNotice;
  bool _keyVisible = false;
  bool _keyEdited = false;
  bool _keyConfigured = false;
  int _keyClearRev = 0;
  String? _error;

  static const int _kCollapsedModelLimit = 24;

  String get _presetEnvHint =>
      widget.preset?.apiKeyEnv ?? widget.builtinPreset?.apiKeyEnv ?? '';

  String get _cleanedKeyInput => cleanProviderKeyInput(_apiKeyInput);

  bool get _isEnvInput =>
      isProviderEnvVarInput(_cleanedKeyInput, presetEnvHint: _presetEnvHint);

  String _effectiveBaseUrl() {
    final trimmed = _baseUrl.trim();
    if (trimmed.isEmpty) return '';
    if (_probedBaseUrl != null && trimmed == _probedBaseUrl) {
      return _probedBaseUrl!;
    }
    final presetUrl =
        (widget.preset?.baseUrl ?? widget.builtinPreset?.baseUrl ?? '').trim();
    if (presetUrl.isNotEmpty && trimmed == presetUrl) return trimmed;
    return normalizeProviderBaseUrl(trimmed);
  }

  /// 展开的模型（一次只开一个）。新建的模型默认是它。
  ModelEditDraft? _expandedDraft;

  bool get _resetOwner => widget.resettable;

  String get _removeMethod =>
      widget.familyMode ? 'model.family.del' : 'provider.del';

  bool _canRemoveModel(ModelEditDraft draft) =>
      draft.isNew ||
      (widget.allowExistingModelRemoval &&
          widget.removableModelIds.contains(draft.originalId));

  bool _isReadOnlyCatalogModel(ModelEditDraft draft) =>
      widget.familyMode &&
      widget.resettable &&
      !draft.isNew &&
      !widget.removableModelIds.contains(draft.originalId);

  Map<String, Object?>? _builtinProviderModel(ModelEditDraft draft) {
    final preset = widget.builtinPreset;
    if (widget.familyMode || !_resetOwner || draft.isNew || preset == null) {
      return null;
    }
    final profile = draft.value['profile']?.toString() ?? '';
    if (!preset.models.contains(profile)) return null;
    final modelId = splitProfileRef(profile)?.$2 ?? profile;
    final defaultName =
        preset.modelNames.entries
            .where((entry) => entry.value == profile)
            .map((entry) => entry.key)
            .firstOrNull ??
        modelId;
    final value = <String, Object?>{'modelId': modelId, 'profile': profile};
    if (draft.name == defaultName && _sameJson(draft.value, value)) return null;
    return {'name': defaultName, ...value};
  }

  bool _canResetModel(ModelEditDraft draft) {
    if (draft.isNew) return false;
    return _builtinProviderModel(draft) != null;
  }

  void _resetModel(ModelEditDraft draft) {
    final index = _models.indexOf(draft);
    if (index < 0) return;
    final defaults = _builtinProviderModel(draft);
    if (defaults == null) return;
    final modelId = defaults['modelId']!.toString();
    final profile = defaults['profile']!.toString();
    final raw = {'modelId': modelId, 'profile': profile};
    final reset = ModelEditDraft(
      modelFromWire(defaults['name']!.toString(), raw),
      family: false,
      raw: raw,
    )..name = defaults['name']!.toString();
    setState(() {
      _models[index] = reset;
      _expandedDraft = reset;
      _modelsChanged = true;
      _error = null;
    });
  }

  Future<void> _removeOwner() async {
    final l10n = DwoL10n.of(context);
    final action = l10n.t(_resetOwner ? '重置' : '删除');
    final kind = l10n.t(widget.familyMode ? '模型家族' : '供应商');
    final confirmBody = _resetOwner
        ? (widget.familyMode
              ? (l10n.isEnglish
                    ? 'Restore the built-in configuration and remove custom '
                          'changes and new models in this family. Unsaved '
                          'changes will be lost.'
                    : '恢复内置配置，移除这个家族的自定义修改和新增模型。未保存的修改会丢弃。')
              : (l10n.isEnglish
                    ? 'Restore the built-in preset and remove custom changes '
                          'and new models for this provider. Unsaved changes '
                          'will be lost.'
                    : '恢复内置预设，移除这个供应商的自定义修改和新增模型。未保存的修改会丢弃。'))
        : (l10n.isEnglish
              ? 'Delete this $kind and its model configuration. '
                    'Unsaved changes will be lost.'
              : '删除这个$kind及其模型配置。未保存的修改会丢弃。');
    final confirmed = await showDwoDialog<bool>(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: Colors.transparent,
        child: DwoPopupPanel(
          width: 420,
          radius: DwoMetrics.shellDialogRadius,
          child: Padding(
            padding: const EdgeInsets.all(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 14,
              children: [
                Text(
                  l10n.isEnglish
                      ? '$action $kind “$_name”?'
                      : '$action$kind「$_name」？',
                  style: DwoText.dialogTitle.copyWith(
                    fontSize: 16,
                    color: context.dwo.textPrimary,
                  ),
                ),
                Text(
                  confirmBody,
                  style: DwoText.bodySmall.copyWith(
                    color: context.dwo.textSecondary,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  spacing: 10,
                  children: [
                    DwoButton(
                      label: context.tr('取消'),
                      variant: DwoButtonVariant.glass,
                      onPressed: () => Navigator.of(context).pop(false),
                    ),
                    DwoButton(
                      key: const ValueKey('confirm-remove-catalog-owner'),
                      label: action,
                      variant: DwoButtonVariant.danger,
                      onPressed: () => Navigator.of(context).pop(true),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final controller = ref.read(settingsControllerProvider.notifier);
      final removed = widget.familyMode
          ? await controller.deleteFamily(_id)
          : await controller.deleteProvider(_id);
      if (!mounted) return;
      if (removed) {
        if (widget.embedded) {
          widget.onRemoved?.call();
        } else {
          Navigator.of(context).pop();
        }
      } else {
        setState(
          () => _error =
              ref.read(managementStatusProvider('settings')).error ??
              l10n.actionFailed(action),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = l10n.actionFailedDetail(action, error));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void initState() {
    super.initState();
    final controller = ref.read(settingsControllerProvider.notifier);
    final preset = widget.preset;
    if (preset != null) {
      _raw = const {};
      _name = preset.label;
      _baseUrl = preset.baseUrl;
      _apiKeyInput = '';
      _keyConfigured = false;
      _enabled = false;
      _providerHostedTools = [...preset.hostedTools];
      _providerImageFileUrl = preset.imageFileUrl ?? '';
      _providerPromptCacheKey = preset.promptCacheKey ?? '';
      if (_providerPromptCacheKey.isNotEmpty &&
          _providerPromptCacheKey != 'session' &&
          _providerPromptCacheKey != 'off') {
        _providerCustomCacheMode = true;
        _providerCacheInput.text = _providerPromptCacheKey;
      }
      final snapshot = ref.read(settingsControllerProvider).asData?.value;
      _models.addAll(
        draftsFromProviderPreset(
          snapshot,
          preset,
          includeMissingCatalogModels: true,
        ),
      );
      _expandedDraft = null;
      return;
    }
    final owners = widget.familyMode
        ? jsonObject(controller.catalogWire['families'] ?? {})
        : controller.providersWire;
    _raw = widget.initialRaw != null
        ? jsonObject(widget.initialRaw)
        : jsonObject(owners[_id] ?? {});
    _name = widget.family?.displayName ?? widget.provider?.label ?? '';
    _baseUrl = widget.provider?.baseUrl ?? '';
    _enabled = widget.provider?.enabled ?? false;
    _providerHostedTools = [...(widget.provider?.hostedTools ?? const [])];
    _providerImageFileUrl = widget.provider?.imageFileUrl ?? '';
    _providerPromptCacheKey = widget.provider?.promptCacheKey ?? '';
    if (_providerPromptCacheKey.isNotEmpty &&
        _providerPromptCacheKey != 'session' &&
        _providerPromptCacheKey != 'off') {
      _providerCustomCacheMode = true;
      _providerCacheInput.text = _providerPromptCacheKey;
    }
    _keyConfigured = _raw['apiKeyConfigured'] == true;
    final existingEnv = widget.provider?.envVar.trim() ?? '';
    _apiKeyInput = !_keyConfigured && existingEnv.isNotEmpty ? existingEnv : '';
    final entries = widget.family?.models ?? widget.provider?.models ?? [];
    final catalogRefs =
        ref.read(settingsControllerProvider).asData?.value.catalogRefs ??
        const <String, ModelEntry>{};
    final rawModels = jsonObject(_raw['models'] ?? {});
    if (rawModels.isNotEmpty) {
      for (final item in rawModels.entries) {
        final raw = jsonObject(item.value);
        final model =
            entries
                .where(
                  (m) => widget.familyMode
                      ? m.requestId == item.key
                      : m.label == item.key,
                )
                .firstOrNull ??
            entries
                .where((m) => m.requestId == (raw['modelId'] ?? item.key))
                .firstOrNull ??
            modelFromWire(item.key, raw);
        final resolvedProfile = widget.familyMode
            ? ''
            : ((raw['profile']?.toString().trim().isNotEmpty ?? false)
                  ? raw['profile']!.toString().trim()
                  : (model.profile.isEmpty
                        ? '$_id/${model.requestId}'
                        : model.profile));
        _models.add(
          ModelEditDraft(
            model,
            family: widget.familyMode,
            baseModel: widget.familyMode ? null : catalogRefs[resolvedProfile],
            raw: {
              ...raw,
              if (!widget.familyMode &&
                  (raw['profile'] == null || raw['profile'] == ''))
                'profile': resolvedProfile,
            },
          )..name = item.key,
        );
      }
    } else {
      _models.addAll(
        entries.map((model) {
          final resolvedProfile = model.profile.isEmpty
              ? '$_id/${model.requestId}'
              : model.profile;
          return ModelEditDraft(
            model,
            family: widget.familyMode,
            baseModel: widget.familyMode ? null : catalogRefs[resolvedProfile],
            raw: {if (!widget.familyMode) 'profile': resolvedProfile},
          );
        }),
      );
    }
    _expandedDraft = _models.where((model) => model.isNew).firstOrNull;
  }

  void _changed() => setState(() {
    _modelsChanged = true;
    _error = null;
  });

  bool _isFallbackDraft(ModelEditDraft draft, Set<String> customFamilies) {
    if (widget.familyMode) return false;
    final profile = draft.value['profile']?.toString().trim() ?? '';
    if (profile.isEmpty) return true;
    return _id.isNotEmpty &&
        profile.startsWith('$_id/') &&
        customFamilies.contains(_id);
  }

  void _enterBatchSelectMode() => setState(() {
    _batchSelectMode = true;
    _expandedDraft = null;
    _selectedModels.clear();
    _lastBatchToggled = null;
    _error = null;
  });

  void _exitBatchSelectMode() => setState(() {
    _batchSelectMode = false;
    _selectedModels.clear();
    _lastBatchToggled = null;
  });

  void _toggleBatchSelection(
    ModelEditDraft draft,
    List<ModelEditDraft> orderedVisible,
  ) {
    if (!_canRemoveModel(draft)) return;
    final shiftPressed = HardwareKeyboard.instance.isShiftPressed;
    setState(() {
      if (shiftPressed && _lastBatchToggled != null) {
        final start = orderedVisible.indexOf(_lastBatchToggled!);
        final end = orderedVisible.indexOf(draft);
        if (start >= 0 && end >= 0) {
          final lo = start < end ? start : end;
          final hi = start < end ? end : start;
          final shouldSelect = !_selectedModels.contains(draft);
          for (var i = lo; i <= hi; i++) {
            final item = orderedVisible[i];
            if (!_canRemoveModel(item)) continue;
            if (shouldSelect) {
              _selectedModels.add(item);
            } else {
              _selectedModels.remove(item);
            }
          }
          _lastBatchToggled = draft;
          return;
        }
      }
      if (!_selectedModels.remove(draft)) {
        _selectedModels.add(draft);
      }
      _lastBatchToggled = draft;
    });
  }

  void _toggleSelectAllFiltered(List<ModelEditDraft> removableFiltered) {
    if (removableFiltered.isEmpty) return;
    final allSelected = removableFiltered.every(_selectedModels.contains);
    setState(() {
      if (allSelected) {
        _selectedModels.removeAll(removableFiltered);
      } else {
        _selectedModels.addAll(removableFiltered);
      }
      _lastBatchToggled = null;
    });
  }

  void _deleteSelectedModels() {
    if (_selectedModels.isEmpty) return;
    setState(() {
      if (_expandedDraft != null && _selectedModels.contains(_expandedDraft)) {
        _expandedDraft = null;
      }
      _models.removeWhere(_selectedModels.contains);
      _selectedModels.clear();
      _lastBatchToggled = null;
      _batchSelectMode = false;
      _modelsChanged = true;
      _error = null;
    });
  }

  @override
  List<ModelEditDraft> get templateDrafts => _models;

  @override
  void templatesChanged({required bool edited}) {
    setState(() {
      if (edited) {
        _modelsChanged = true;
        _error = null;
      }
    });
  }

  void _addModel() => setState(() {
    _models.insert(
      0,
      ModelEditDraft(
        const ModelEntry(label: '', requestId: '', context: '', maxOutput: ''),
        family: widget.familyMode,
        isNew: true,
      ),
    );
    _expandedDraft = _models.first;
    _modelsChanged = true;
    _error = null;
  });

  /// 目录里没有的模型：先摆一张空卡片，保存时再补一个同名家族。
  void _addCustomModel() => setState(() {
    _models.insert(
      0,
      ModelEditDraft(
        const ModelEntry(label: '', requestId: '', context: '', maxOutput: ''),
        family: false,
        isNew: true,
      ),
    );
    _expandedDraft = _models.first;
    _modelsChanged = true;
    _error = null;
  });

  void _addProviderModel(String profile, List<ModelFamilyEntry> families) {
    if (_saving) return;
    final snapshot = ref.read(settingsControllerProvider).asData?.value;
    final draft = buildCatalogModelDraft(
      profile: profile,
      families: families,
      existing: _models,
      catalogRefs: snapshot?.catalogRefs ?? const {},
      catalogModels: snapshot?.catalogModels ?? const [],
    );
    if (draft == null) return;
    setState(() {
      _models.insert(0, draft);
      _modelsChanged = true;
      _error = null;
    });
  }

  void _openDiscoverView() {
    if (_saving || _quickConfiguring) return;
    if (_baseUrl.trim().isEmpty) {
      setState(() => _error = context.tr('请先填写 Base URL 再一键配置'));
      return;
    }
    setState(() {
      _error = null;
      _discovering = true;
    });
  }

  Future<void> _runOneClickConfigure() async {
    if (_saving || _quickConfiguring) return;
    final trimmedUrl = _baseUrl.trim();
    if (trimmedUrl.isEmpty) {
      setState(() => _error = context.tr('请先填写 Base URL 再一键配置'));
      return;
    }
    final presetUrl =
        (widget.preset?.baseUrl ?? widget.builtinPreset?.baseUrl ?? '').trim();
    final candidates = presetUrl.isNotEmpty && trimmedUrl == presetUrl
        ? [trimmedUrl]
        : discoverProviderBaseUrlCandidates(trimmedUrl);
    if (candidates.isEmpty) {
      setState(() => _error = context.tr('请先填写 Base URL 再一键配置'));
      return;
    }

    final controller = ref.read(settingsControllerProvider.notifier);
    final snapshot = ref.read(settingsControllerProvider).asData?.value;
    final families = snapshot?.modelFamilies ?? const <ModelFamilyEntry>[];
    final catalogRefs = snapshot?.catalogRefs ?? const <String, ModelEntry>{};
    final providerId = _isNew ? (widget.preset?.id ?? _name.trim()) : _id;
    final existingHeaders = _raw['headers'] is Map
        ? {
            for (final entry in jsonObject(_raw['headers']).entries)
              if (entry.value != null) entry.key: entry.value.toString(),
          }
        : null;
    final cleanedKey = _cleanedKeyInput;
    final isEnv = _isEnvInput;

    setState(() {
      _quickConfiguring = true;
      _error = null;
      _quickConfigNotice = null;
    });
    try {
      final (workingUrl, raw) = await probeProviderModels(
        settings: controller,
        candidates: candidates,
        providerId: providerId,
        apiKey: !isEnv && cleanedKey.isNotEmpty ? cleanedKey : null,
        apiKeyEnv: isEnv ? cleanedKey : null,
        headers: existingHeaders,
      );
      if (!mounted) return;

      final existingIds = {
        for (final d in _models)
          if ((d.value['modelId']?.toString() ?? '').trim().isNotEmpty)
            d.value['modelId']!.toString().trim(),
      };
      final existingProfiles =
          (widget.preset != null || widget.builtinPreset != null)
          ? {
              for (final d in _models)
                if ((d.value['profile']?.toString() ?? '').trim().isNotEmpty)
                  d.value['profile']!.toString().trim(),
            }
          : const <String>{};
      final batch = importsFromDiscoverResult(
        raw,
        families: families,
        existingModelIds: existingIds,
        existingProfiles: existingProfiles,
        catalogRefs: catalogRefs,
      );
      if (workingUrl != presetUrl) {
        _probedBaseUrl = workingUrl;
        _baseUrl = workingUrl;
      }
      if (_isNew && widget.preset == null && _name.trim().isEmpty) {
        final suggested =
            batch.suggestedDisplayName ??
            suggestProviderNameFromUrl(workingUrl);
        if (suggested.isNotEmpty) {
          _name = suggested;
        }
      }
      if (_isNew && widget.preset == null) {
        if (_providerHostedTools.isEmpty &&
            batch.suggestedHostedTools.isNotEmpty) {
          _providerHostedTools = [...batch.suggestedHostedTools];
        }
        if (_providerImageFileUrl.isEmpty &&
            batch.suggestedImageFileUrl != null) {
          _providerImageFileUrl = batch.suggestedImageFileUrl!;
        }
        if (_providerPromptCacheKey.isEmpty &&
            batch.suggestedPromptCacheKey != null) {
          _providerPromptCacheKey = batch.suggestedPromptCacheKey!;
        }
      }
      _applyDiscoveredImports(batch.imports);
      final notice = formatOneClickConfigureNotice(
        DwoL10n.of(context),
        batch,
        onboarding: false,
      );
      setState(() {
        _quickConfiguring = false;
        _quickConfigNotice = notice;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _quickConfiguring = false;
        _error = '$error';
      });
    }
  }

  void _applyDiscoveredImports(List<ProviderDiscoveredImport> imported) {
    setState(() {
      _discovering = false;
      if (imported.isEmpty) return;
      final added = draftsFromDiscoveredImports(imported, existing: _models);
      if (added.isNotEmpty) {
        _models.insertAll(0, added);
        if (added.length == 1) _expandedDraft = added.first;
        _modelsChanged = true;
        _error = null;
      }
    });
  }

  Future<void> _save() async {
    if (_saving || _quickConfiguring) return;
    final l10n = DwoL10n.of(context);
    var name = _name.trim();
    if (name.isEmpty &&
        !widget.familyMode &&
        _isNew &&
        _baseUrl.trim().isNotEmpty) {
      final derived = suggestProviderNameFromUrl(_baseUrl);
      if (derived.isNotEmpty) {
        final existing = ref
            .read(settingsControllerProvider.notifier)
            .providersWire;
        var candidate = derived;
        var suffix = 2;
        while (existing.containsKey(candidate)) {
          candidate = '$derived-${suffix++}';
        }
        name = candidate;
        _name = candidate;
      }
    }
    String? error;
    if (name.isEmpty) {
      error = context.tr('名称不能为空');
    } else if (_isNew &&
        (widget.familyMode
            ? jsonObject(
                ref
                        .read(settingsControllerProvider.notifier)
                        .catalogWire['families'] ??
                    {},
              ).containsKey(name)
            : ref
                  .read(settingsControllerProvider.notifier)
                  .providersWire
                  .containsKey(widget.preset?.id ?? name))) {
      error = context.tr('名称已存在');
    } else if (_models.isEmpty) {
      error = l10n.familyNeedsModel(
        context.tr(widget.familyMode ? '新建模型家族' : '新建供应商'),
      );
    }
    final names = <String>{};
    final requestIds = <String>{};
    final models = <String, Object?>{};
    for (final draft in _models) {
      final modelName = draft.name.trim();
      if (modelName.isEmpty) {
        error ??= context.tr('模型名称不能为空');
      } else if (!names.add(modelName)) {
        error ??= l10n.modelNameDuplicate(modelName);
      }
      final value = Map<String, Object?>.from(draft.value);
      if (widget.familyMode) {
        final contextTokens = value['contextWindowTokens'];
        final output = value['maxOutputTokens'];
        if (contextTokens is! int ||
            output is! int ||
            output <= 0 ||
            contextTokens <= output) {
          error ??= l10n.modelContextInvalid(modelName);
        }
        value.remove('modelId');
        value.remove('profile');
        value.remove('apiKeyConfigured');
        value.remove('hostedTools');
        value.remove('promptCacheKey');
        value.remove('imageFileUrl');
        value.remove('reasoningEfforts');
        value.remove('defaultReasoningEffort');
        value.remove('reasoningSummary');
        final parsedReasoning = reasoningFromWire(value);
        if (parsedReasoning.efforts.isNotEmpty) {
          final def =
              parsedReasoning.efforts.contains(parsedReasoning.defaultEffort)
              ? parsedReasoning.defaultEffort
              : parsedReasoning.efforts.first;
          value['reasoning'] = <String, Object?>{
            'efforts': parsedReasoning.efforts,
            'default': def,
            if (parsedReasoning.summary != null)
              'summary': parsedReasoning.summary,
          };
        } else {
          value.remove('reasoning');
        }
        final caps = capabilitiesFromWire(value);
        final capsMap = <String, Object?>{
          if (caps.image) 'image': true,
          if (caps.audio) 'audio': true,
          if (caps.video) 'video': true,
        };
        if (capsMap.isEmpty) {
          value.remove('capabilities');
        } else {
          value['capabilities'] = capsMap;
        }
      } else {
        final id = (value['modelId']?.toString() ?? '').trim();
        value['modelId'] = id;
        if (id.isEmpty) {
          error ??= l10n.modelRequestIdRequired(modelName);
        } else if (!requestIds.add(id)) {
          error ??= l10n.requestIdDuplicate(id);
        }
        final currentSnapshot = ref
            .read(settingsControllerProvider)
            .asData
            ?.value;
        error ??= validateProviderModelDraft(
          l10n,
          modelName,
          value,
          currentSnapshot?.modelFamilies ?? const <ModelFamilyEntry>[],
          catalogRefs: {...?currentSnapshot?.catalogRefs, ...loadedTemplates},
          knownCatalogIds: {
            for (final item
                in currentSnapshot?.catalogModels ??
                    const <Map<String, Object?>>[])
              if (item['id'] is String) item['id'] as String,
          },
          fallbackBase: draft.baseModel,
        );
      }
      models[modelName] = value;
    }
    if (!widget.familyMode) {
      error ??= validateImageFileUrl(l10n, _providerImageFileUrl);
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    final cleanedKey = _cleanedKeyInput;
    final isEnv = _isEnvInput;
    final resolvedBaseUrl = _effectiveBaseUrl();
    final trimmedImageUrl = _providerImageFileUrl.trim();
    final trimmedCacheKey = _providerPromptCacheKey.trim();
    final spec = <String, Object?>{
      for (final entry in _raw.entries)
        if (!{
          'apiKeyConfigured',
          'apiKey',
          'apiKeyEnv',
          'active',
          'baseUrl',
          'enabled',
          'hostedTools',
          'imageFileUrl',
          'promptCacheKey',
        }.contains(entry.key))
          entry.key: entry.value,
      if (widget.familyMode) ...{
        if (!widget.resettable) 'displayName': name,
      } else ...{
        'displayName': name,
        'baseUrl': resolvedBaseUrl.isEmpty ? null : resolvedBaseUrl,
        'enabled': _enabled,
        'hostedTools': _providerHostedTools,
        'imageFileUrl': trimmedImageUrl.isEmpty ? null : trimmedImageUrl,
        'promptCacheKey': trimmedCacheKey.isEmpty || trimmedCacheKey == 'off'
            ? null
            : trimmedCacheKey,
        if (isEnv)
          'apiKey': null
        else if (cleanedKey.isNotEmpty)
          'apiKey': cleanedKey
        else if (_keyEdited || _isNew)
          'apiKey': null,
        'apiKeyEnv': isEnv ? cleanedKey : null,
      },
      if (widget.familyMode ||
          _modelsChanged ||
          _raw['models'] != null ||
          _isNew)
        'models': models,
    };
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final controller = ref.read(settingsControllerProvider.notifier);
      final id = _isNew ? (widget.preset?.id ?? name) : _id;
      if (!widget.familyMode && await _saveCustomFamily(id, models)) {
        return;
      }
      final saved =
          await (widget.onSave?.call(id, spec) ??
              (widget.familyMode
                  ? (_isNew
                        ? controller.addFamily(id, spec)
                        : controller.setFamily(id, spec, replaceModels: true))
                  : (_isNew
                        ? controller.addProvider(id, spec)
                        : controller.setProvider(id, spec))));
      if (!mounted) return;
      if (saved) {
        if (widget.embedded) {
          widget.onSaved?.call();
        } else {
          Navigator.of(context).pop();
        }
      } else {
        setState(
          () => _error =
              ref.read(managementStatusProvider('settings')).error ??
              context.tr('保存失败，请重试'),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = l10n.actionFailedDetail(context.tr('保存'), error),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<bool> _saveCustomFamily(
    String providerId,
    Map<String, Object?> models,
  ) async {
    final saved = await saveCustomFamilyForModels(
      settings: ref.read(settingsControllerProvider.notifier),
      providerId: providerId,
      models: models,
    );
    if (!saved && mounted) {
      setState(
        () => _error =
            ref.read(managementStatusProvider('settings')).error ??
            context.tr('保存失败，请重试'),
      );
    }
    return !saved;
  }

  VoidCallback get _closeAction =>
      widget.onCancel ?? () => Navigator.of(context).pop();

  Widget _buildDiscoverSubView(List<ModelFamilyEntry> families) {
    final controller = ref.read(settingsControllerProvider.notifier);
    final trimmedUrl = _baseUrl.trim();
    final providerId = _isNew ? (widget.preset?.id ?? _name.trim()) : _id;
    final existingHeaders = _raw['headers'] is Map
        ? <String, String>{
            for (final entry in (_raw['headers'] as Map).entries)
              entry.key.toString(): entry.value.toString(),
          }
        : null;
    final existingIds = {
      for (final draft in _models)
        if ((draft.value['modelId']?.toString() ?? '').trim().isNotEmpty)
          draft.value['modelId']!.toString().trim(),
    };
    final cleanedKey = _cleanedKeyInput;
    final isEnv = _isEnvInput;
    final effectiveUrl = _effectiveBaseUrl();
    final discoverUrl = effectiveUrl.isEmpty ? trimmedUrl : effectiveUrl;
    return ProviderDiscoverView(
      providerId: providerId,
      baseUrl: discoverUrl,
      families: families,
      catalogModels:
          ref.read(settingsControllerProvider).asData?.value.catalogModels ??
          const [],
      existingModelIds: existingIds,
      onBack: () => setState(() => _discovering = false),
      onClose: _closeAction,
      onImport: _applyDiscoveredImports,
      discover: () => controller.discoverProviderModels(
        provider: providerId.isEmpty ? null : providerId,
        baseUrl: discoverUrl,
        apiKey: !isEnv && cleanedKey.isNotEmpty ? cleanedKey : null,
        apiKeyEnv: isEnv ? cleanedKey : null,
        headers: existingHeaders,
      ),
    );
  }

  Widget _buildFormHeader(BuildContext context, dynamic dwo, DwoL10n l10n) {
    final title = _isNew
        ? (widget.familyMode ? context.tr('新建模型家族') : context.tr('新建供应商'))
        : (_name.trim().isEmpty ? _id : _name.trim());
    final String? inlineMeta;
    if (widget.familyMode && !_isNew) {
      inlineMeta = context.tr(widget.resettable ? '模型库家族' : '自定义家族');
    } else {
      inlineMeta = null;
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(
        widget.embedded ? 18 : DwoMetrics.detailDialogInset,
        18,
        14,
        6,
      ),
      child: Row(
        spacing: 10,
        children: [
          Expanded(
            child: Row(
              spacing: 10,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.channelName.copyWith(color: dwo.textPrimary),
                  ),
                ),
                if (inlineMeta != null)
                  Text(
                    inlineMeta,
                    maxLines: 1,
                    style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
                  ),
              ],
            ),
          ),
          if (!widget.familyMode)
            Tooltip(
              message: context.tr(
                _enabled ? '已启用：参与模型列表与调用' : '已停用：仅保存配置，不参与模型列表与调用',
              ),
              child: DwoSwitch(
                key: const ValueKey('provider-enabled-switch'),
                value: _enabled,
                onChanged: _saving
                    ? null
                    : (value) => setState(() {
                        _enabled = value;
                        _enabledManuallyToggled = true;
                        _error = null;
                      }),
              ),
            ),
          if (!widget.embedded)
            DwoIconButton.small(
              key: const ValueKey('close-settings-editor'),
              icon: FLucideIcons.x,
              color: dwo.textSecondary,
              onPressed: _saving ? null : _closeAction,
            ),
        ],
      ),
    );
  }

  Widget _buildConnectionCard(BuildContext context, dynamic dwo) {
    if (widget.familyMode) {
      if (!_editableName) return const SizedBox.shrink();
      return DwoGlassCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          key: const ValueKey('field-名称'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 5,
          children: [
            Text(
              context.tr('名称'),
              style: DwoText.shellSectionDialogLabel.copyWith(
                color: dwo.textSecondary,
              ),
            ),
            CatalogCompactInput(
              key: const ValueKey('catalog-name'),
              value: _name,
              hint: context.tr('例如 my-family'),
              onChanged: (v) => setState(() {
                _name = v;
                _error = null;
              }),
            ),
          ],
        ),
      );
    }

    return DwoGlassCard(
      padding: const EdgeInsets.all(14),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 400;
          final nameField = Column(
            key: const ValueKey('field-名称'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 5,
            children: [
              Text(
                context.tr('名称'),
                style: DwoText.shellSectionDialogLabel.copyWith(
                  color: dwo.textSecondary,
                ),
              ),
              CatalogCompactInput(
                key: const ValueKey('catalog-name'),
                value: _name,
                hint: context.tr('例如 DeepSeek'),
                onChanged: (v) => setState(() {
                  _name = v;
                  _error = null;
                }),
              ),
            ],
          );
          final urlField = Column(
            key: const ValueKey('field-Base URL'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 5,
            children: [
              Text(
                'Base URL',
                style: DwoText.shellSectionDialogLabel.copyWith(
                  color: dwo.textSecondary,
                ),
              ),
              CatalogCompactInput(
                inputKey: const ValueKey('provider-base-url'),
                value: _baseUrl,
                mono: true,
                hint: 'https://api.example.com/v1',
                onChanged: (v) => setState(() {
                  _probedBaseUrl = null;
                  _quickConfigNotice = null;
                  _baseUrl = v;
                  _error = null;
                }),
              ),
            ],
          );

          final isEnv = _isEnvInput;
          final showEye = !isEnv && _apiKeyInput.isNotEmpty;
          final showClear = _keyConfigured || _apiKeyInput.isNotEmpty;
          final keyHint = _keyConfigured && !_keyEdited
              ? context.tr('已配置 · 输入可替换')
              : _presetEnvHint.isNotEmpty
              ? context
                    .tr('输入 API Key 或 {env}')
                    .replaceAll('{env}', _presetEnvHint)
              : context.tr('输入 API Key 或环境变量');

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              if (narrow) ...[
                nameField,
                urlField,
              ] else
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 12,
                  children: [
                    Expanded(flex: 4, child: nameField),
                    Expanded(flex: 6, child: urlField),
                  ],
                ),
              if (isDirectResponsesUnsupportedUrl(_baseUrl))
                Container(
                  key: const ValueKey('provider-direct-responses-warning'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: dwo.warning.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(
                      color: dwo.warning.withValues(alpha: 0.35),
                      width: DwoMetrics.hairlineOf(context),
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 8,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 1.5),
                        child: Icon(
                          FLucideIcons.triangleAlert,
                          size: 13.5,
                          color: dwo.warning,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          context.tr(
                            '官方直连暂不支持 Responses API，请将 Base URL 修改为支持 /responses 的中转或代理地址。',
                          ),
                          style: DwoText.bodySmall.copyWith(color: dwo.warning),
                        ),
                      ),
                    ],
                  ),
                ),
              Column(
                key: const ValueKey('provider-auth'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 5,
                children: [
                  Text(
                    'API Key',
                    style: DwoText.shellSectionDialogLabel.copyWith(
                      color: dwo.textSecondary,
                    ),
                  ),
                  KeyedSubtree(
                    key: const ValueKey('field-API Key'),
                    child: CatalogCompactInput(
                      key: ValueKey('provider-auth-box-$_keyClearRev'),
                      inputKey: ValueKey('provider-auth-value-$_keyClearRev'),
                      value: _apiKeyInput,
                      mono: true,
                      obscure: !isEnv && !_keyVisible,
                      hint: keyHint,
                      onChanged: (v) => setState(() {
                        _apiKeyInput = v;
                        _keyEdited = true;
                        if (v.trim().isNotEmpty) {
                          _keyConfigured = false;
                          if (!_enabledManuallyToggled) _enabled = true;
                        }
                      }),
                      trailing: (showEye || showClear)
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 2,
                              children: [
                                if (showEye)
                                  DwoIconButton(
                                    icon: _keyVisible
                                        ? FLucideIcons.eyeOff
                                        : FLucideIcons.eye,
                                    variant: DwoIconButtonVariant.plain,
                                    size: 22,
                                    iconSize: 13.5,
                                    color: dwo.textSecondary,
                                    onPressed: () => setState(
                                      () => _keyVisible = !_keyVisible,
                                    ),
                                  ),
                                if (showClear)
                                  DwoIconButton(
                                    key: const ValueKey('provider-auth-clear'),
                                    icon: FLucideIcons.x,
                                    variant: DwoIconButtonVariant.plain,
                                    size: 22,
                                    iconSize: 13.5,
                                    color: dwo.textSecondary,
                                    onPressed: () => setState(() {
                                      _apiKeyInput = '';
                                      _keyEdited = true;
                                      _keyConfigured = false;
                                      _keyClearRev++;
                                    }),
                                  ),
                              ],
                            )
                          : null,
                    ),
                  ),
                ],
              ),
              const DwoDivider(),
              _buildProviderServerFeatures(context, dwo, narrow),
            ],
          );
        },
      ),
    );
  }

  Widget _buildProviderServerFeatures(
    BuildContext context,
    dynamic dwo,
    bool narrow,
  ) {
    final l10n = DwoL10n.of(context);
    final hasAnyFeature =
        _providerHostedTools.isNotEmpty ||
        _providerImageFileUrl.trim().isNotEmpty ||
        (_providerPromptCacheKey.trim().isNotEmpty &&
            _providerPromptCacheKey.trim() != 'off');
    final cacheSegment = _providerCustomCacheMode
        ? '__custom__'
        : (_providerPromptCacheKey.trim() == 'session' ? 'session' : 'off');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        GestureDetector(
          key: const ValueKey('provider-server-features-toggle'),
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(
            () => _serverFeaturesExpanded = !_serverFeaturesExpanded,
          ),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                spacing: 6,
                children: [
                  Expanded(
                    child: Text(
                      context.tr('服务端特性（托管工具 / 缓存 / 文件上传）'),
                      style: DwoText.shellSectionDialogLabel.copyWith(
                        color: dwo.textSecondary,
                      ),
                    ),
                  ),
                  if (hasAnyFeature)
                    Container(
                      width: 5.5,
                      height: 5.5,
                      decoration: BoxDecoration(
                        color: dwo.accent,
                        shape: BoxShape.circle,
                      ),
                    ),
                  Icon(
                    _serverFeaturesExpanded
                        ? FLucideIcons.chevronUp
                        : FLucideIcons.chevronDown,
                    size: 14,
                    color: dwo.textSecondary,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (_serverFeaturesExpanded) ...[
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 6,
            children: [
              Text(
                context.tr('托管工具（向下继承给模型）'),
                style: DwoText.shellSectionDialogLabel.copyWith(
                  color: dwo.textSecondary,
                ),
              ),
              if (_providerHostedTools.isNotEmpty)
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final tool in _providerHostedTools)
                      Container(
                        height: 28,
                        padding: const EdgeInsets.only(left: 10, right: 6),
                        decoration: BoxDecoration(
                          color: dwo.badgeDefaultFill,
                          borderRadius: BorderRadius.circular(7),
                          border: Border.all(
                            color: dwo.accent.withValues(alpha: 0.45),
                            width: DwoMetrics.hairlineOf(context),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          spacing: 5,
                          children: [
                            Text(
                              tool,
                              style: DwoText.settingsChipLabel.copyWith(
                                fontWeight: FontWeight.w600,
                                color: dwo.badgeDefaultForeground,
                              ),
                            ),
                            GestureDetector(
                              key: ValueKey('remove-provider-tool-$tool'),
                              onTap: () => setState(() {
                                _providerHostedTools.remove(tool);
                                _providerToolError = null;
                              }),
                              child: Icon(
                                FLucideIcons.x,
                                size: 11.5,
                                color: dwo.badgeDefaultForeground.withValues(
                                  alpha: 0.8,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: CatalogCompactInput(
                      inputKey: const ValueKey('provider-hosted-tool-input'),
                      value: _providerToolInput.text,
                      mono: true,
                      hint: context.tr('例如 web_search'),
                      onChanged: (v) {
                        _providerToolInput.text = v;
                        if (_providerToolError != null) {
                          setState(() => _providerToolError = null);
                        }
                      },
                    ),
                  ),
                  DwoButton(
                    key: const ValueKey('provider-add-hosted-tool-btn'),
                    label: context.tr('添加'),
                    variant: DwoButtonVariant.glass,
                    size: DwoButtonSize.compact,
                    onPressed: () {
                      final name = _providerToolInput.text.trim();
                      if (name.isEmpty) return;
                      if (_providerHostedTools.contains(name)) {
                        setState(
                          () => _providerToolError = l10n.providerToolExists(
                            name,
                          ),
                        );
                        return;
                      }
                      setState(() {
                        _providerHostedTools.add(name);
                        _providerToolInput.clear();
                        _providerToolError = null;
                      });
                    },
                  ),
                ],
              ),
              if (_providerToolError case final err?)
                Text(err, style: DwoText.bodySmall.copyWith(color: dwo.danger)),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 6,
            children: [
              if (narrow) ...[
                Text(
                  context.tr('缓存提示键'),
                  style: DwoText.shellSectionDialogLabel.copyWith(
                    color: dwo.textSecondary,
                  ),
                ),
                CatalogSegmentedBar<String>(
                  value: cacheSegment,
                  compact: true,
                  height: 30,
                  horizontalPadding: 10,
                  items: [
                    CatalogSegmentItem(value: 'off', label: context.tr('关闭')),
                    CatalogSegmentItem(
                      value: 'session',
                      label: context.tr('按会话'),
                    ),
                    CatalogSegmentItem(
                      value: '__custom__',
                      label: context.tr('固定值'),
                    ),
                  ],
                  onChanged: (seg) => setState(() {
                    _providerCacheError = null;
                    if (seg == 'off') {
                      _providerCustomCacheMode = false;
                      _providerPromptCacheKey = '';
                    } else if (seg == 'session') {
                      _providerCustomCacheMode = false;
                      _providerPromptCacheKey = 'session';
                    } else {
                      _providerCustomCacheMode = true;
                    }
                  }),
                ),
              ] else
                Row(
                  children: [
                    Text(
                      context.tr('缓存提示键'),
                      style: DwoText.shellSectionDialogLabel.copyWith(
                        color: dwo.textSecondary,
                      ),
                    ),
                    const Spacer(),
                    CatalogSegmentedBar<String>(
                      value: cacheSegment,
                      compact: true,
                      height: 30,
                      horizontalPadding: 10,
                      items: [
                        CatalogSegmentItem(
                          value: 'off',
                          label: context.tr('关闭'),
                        ),
                        CatalogSegmentItem(
                          value: 'session',
                          label: context.tr('按会话'),
                        ),
                        CatalogSegmentItem(
                          value: '__custom__',
                          label: context.tr('固定值'),
                        ),
                      ],
                      onChanged: (seg) => setState(() {
                        _providerCacheError = null;
                        if (seg == 'off') {
                          _providerCustomCacheMode = false;
                          _providerPromptCacheKey = '';
                        } else if (seg == 'session') {
                          _providerCustomCacheMode = false;
                          _providerPromptCacheKey = 'session';
                        } else {
                          _providerCustomCacheMode = true;
                        }
                      }),
                    ),
                  ],
                ),
              if (_providerCustomCacheMode)
                CatalogCompactInput(
                  inputKey: const ValueKey('provider-cache-key-input'),
                  value: _providerCacheInput.text,
                  mono: true,
                  hint: context.tr('输入固定缓存提示键'),
                  onChanged: (v) {
                    _providerCacheInput.text = v;
                    setState(() {
                      _providerPromptCacheKey = v.trim();
                      _providerCacheError = null;
                    });
                  },
                ),
              if (_providerCacheError case final err?)
                Text(err, style: DwoText.bodySmall.copyWith(color: dwo.danger)),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 5,
            children: [
              Text(
                context.tr('图片文件上传接口 URL（留空则内联传输）'),
                style: DwoText.shellSectionDialogLabel.copyWith(
                  color: dwo.textSecondary,
                ),
              ),
              CatalogCompactInput(
                inputKey: const ValueKey('provider-image-file-url-input'),
                value: _providerImageFileUrl,
                mono: true,
                hint: 'https://api.deepseek.com/files',
                onChanged: (v) => setState(() {
                  _providerImageFileUrl = v;
                  _error = null;
                }),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildModelsSection(
    BuildContext context,
    dynamic dwo,
    List<ModelFamilyEntry> families,
    Set<String> customFamilies,
    List<Map<String, Object?>> candidates,
    List<Map<String, Object?>> templateCandidates,
    bool canDiscover,
  ) {
    final l10n = DwoL10n.of(context);
    final q = _modelFilter.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _models
        : _models
              .where(
                (d) =>
                    d.name.toLowerCase().contains(q) ||
                    (d.value['modelId']?.toString().toLowerCase().contains(q) ??
                        false),
              )
              .toList();
    final removableAll = _models.where(_canRemoveModel).toList();
    final removableFiltered = filtered.where(_canRemoveModel).toList();
    final selectedCount = _selectedModels
        .where((d) => _models.contains(d) && _canRemoveModel(d))
        .length;
    final allFilteredSelected =
        removableFiltered.isNotEmpty &&
        removableFiltered.every(_selectedModels.contains);
    final capped =
        !_showAllModels && q.isEmpty && filtered.length > _kCollapsedModelLimit;
    final visible = capped
        ? filtered.take(_kCollapsedModelLimit).toList()
        : filtered;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: DwoMetrics.cardSectionGap,
      children: [
        DwoSectionHead(
          title: context.tr('模型'),
          count: _models.length,
          actions: [
            if (_models.isNotEmpty)
              DwoSearchField(
                inputKey: const ValueKey('provider-models-filter'),
                width: _batchSelectMode ? 128 : 156,
                value: _modelFilter,
                hint: context.tr('搜索模型'),
                onChanged: (v) => setState(() => _modelFilter = v),
              ),
            if (_batchSelectMode) ...[
              DwoButton(
                key: const ValueKey('provider-models-select-all'),
                label: context.tr(allFilteredSelected ? '取消全选' : '全选'),
                variant: DwoButtonVariant.glass,
                size: DwoButtonSize.small,
                onPressed: _saving || removableFiltered.isEmpty
                    ? null
                    : () => _toggleSelectAllFiltered(removableFiltered),
              ),
              DwoButton(
                key: const ValueKey('provider-models-batch-delete'),
                label: selectedCount == 0
                    ? context.tr('删除')
                    : (l10n.isEnglish
                          ? 'Delete ($selectedCount)'
                          : '删除 ($selectedCount)'),
                icon: FLucideIcons.trash2,
                variant: DwoButtonVariant.danger,
                size: DwoButtonSize.small,
                onPressed: _saving || selectedCount == 0
                    ? null
                    : _deleteSelectedModels,
              ),
              DwoButton(
                key: const ValueKey('provider-models-batch-cancel'),
                label: context.tr('取消'),
                variant: DwoButtonVariant.secondary,
                size: DwoButtonSize.small,
                onPressed: _saving ? null : _exitBatchSelectMode,
              ),
            ] else ...[
              if (removableAll.isNotEmpty)
                DwoButton(
                  key: const ValueKey('provider-models-batch-toggle'),
                  label: context.tr('多选'),
                  icon: FLucideIcons.listChecks,
                  variant: DwoButtonVariant.glass,
                  size: DwoButtonSize.small,
                  onPressed: _saving ? null : _enterBatchSelectMode,
                ),
              if (widget.familyMode)
                DwoButton(
                  label: context.tr('新建模型'),
                  icon: FLucideIcons.plus,
                  variant: DwoButtonVariant.glass,
                  size: DwoButtonSize.small,
                  onPressed: _saving ? null : _addModel,
                )
              else
                IgnorePointer(
                  ignoring: _saving,
                  child: DwoModelPicker(
                    key: const ValueKey('add-provider-model-picker'),
                    model: '',
                    reasoning: '',
                    models: candidates,
                    modelOnly: true,
                    secondaryActionLabel: canDiscover
                        ? context.tr('手动筛选探测模型')
                        : null,
                    secondaryActionIcon: FLucideIcons.listFilter,
                    secondaryActionKey: const ValueKey(
                      'filter-provider-models',
                    ),
                    onSecondaryAction: canDiscover && !_quickConfiguring
                        ? _openDiscoverView
                        : null,
                    customLabel: context.tr('自定义模型'),
                    onCustom: _addCustomModel,
                    onChanged: (profile, _) =>
                        _addProviderModel(profile, families),
                    triggerBuilder: (toggle) => canDiscover
                        ? SplitAutoConfigureButton(
                            primaryKey: const ValueKey(
                              'discover-provider-models',
                            ),
                            menuKey: const ValueKey('add-provider-model-menu'),
                            label: context.tr(
                              _quickConfiguring ? '配置中…' : '自动配置',
                            ),
                            icon: FLucideIcons.sparkles,
                            primaryEnabled: !_saving && !_quickConfiguring,
                            menuEnabled: !_saving,
                            onPrimary: _runOneClickConfigure,
                            onMenu: toggle,
                          )
                        : DwoButton(
                            label: context.tr('新建模型'),
                            icon: FLucideIcons.chevronDown,
                            variant: DwoButtonVariant.glass,
                            size: DwoButtonSize.small,
                            onPressed: _saving ? null : toggle,
                          ),
                  ),
                ),
            ],
          ],
        ),
        if (_quickConfigNotice != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Text(
              _quickConfigNotice!,
              key: const ValueKey('provider-quick-config-notice'),
              style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
            ),
          ),
        if (_models.isEmpty)
          DwoGlassCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    context.tr('还没有模型'),
                    style: DwoText.rowValue.copyWith(color: dwo.textSecondary),
                  ),
                ),
                if (canDiscover)
                  GestureDetector(
                    key: const ValueKey('empty-discover-models'),
                    onTap: _saving || _quickConfiguring
                        ? null
                        : _runOneClickConfigure,
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: Text(
                        context.tr('自动配置全部模型'),
                        style: DwoText.buttonSmall.copyWith(color: dwo.accent),
                      ),
                    ),
                  ),
              ],
            ),
          )
        else if (visible.isEmpty)
          DwoGlassCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
            child: Text(
              context.tr('没有匹配的项'),
              style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
            ),
          )
        else
          DwoGlassCard(
            padding: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < visible.length; i++) ...[
                  if (i > 0) const DwoDivider(indent: 16, endIndent: 16),
                  ModelEditCard(
                    key: ObjectKey(visible[i]),
                    draft: visible[i],
                    family: widget.familyMode,
                    readOnly: _isReadOnlyCatalogModel(visible[i]),
                    expanded: identical(_expandedDraft, visible[i]),
                    onToggle: () => setState(() {
                      _expandedDraft = identical(_expandedDraft, visible[i])
                          ? null
                          : visible[i];
                    }),
                    selectable: _batchSelectMode,
                    canSelect: _canRemoveModel(visible[i]),
                    selected: _selectedModels.contains(visible[i]),
                    onSelectToggle: () =>
                        _toggleBatchSelection(visible[i], visible),
                    hostedToolOptions: _hostedToolOptions,
                    providerHostedTools: _providerHostedTools,
                    providerImageFileUrl: _providerImageFileUrl.trim().isEmpty
                        ? null
                        : _providerImageFileUrl.trim(),
                    providerPromptCacheKey:
                        _providerPromptCacheKey.trim().isEmpty
                        ? null
                        : _providerPromptCacheKey.trim(),
                    defaultImageFileUrl: providerFilesUrl(_baseUrl),
                    families: families,
                    templateCandidates: templateCandidates,
                    isFallbackTemplate: _isFallbackDraft(
                      visible[i],
                      customFamilies,
                    ),
                    onSelectTemplate: widget.familyMode
                        ? null
                        : (profile) => selectModelTemplate(
                            visible[i],
                            profile,
                            families,
                          ),
                    onDetachTemplate: widget.familyMode
                        ? null
                        : () => detachModelTemplate(visible[i], families),
                    onChanged: _changed,
                    onRemove: _canRemoveModel(visible[i])
                        ? () => setState(() {
                            if (identical(_expandedDraft, visible[i])) {
                              _expandedDraft = null;
                            }
                            _selectedModels.remove(visible[i]);
                            _models.remove(visible[i]);
                            _modelsChanged = true;
                          })
                        : null,
                    onReset: _canResetModel(visible[i])
                        ? () => _resetModel(visible[i])
                        : null,
                  ),
                ],
                if (capped) ...[
                  const DwoDivider(indent: 16, endIndent: 16),
                  InkWell(
                    key: const ValueKey('provider-models-expand-all'),
                    onTap: () => setState(() => _showAllModels = true),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 11,
                      ),
                      child: Text(
                        l10n.isEnglish
                            ? 'Show all ${filtered.length} models'
                            : '展开全部 ${filtered.length} 个模型',
                        textAlign: TextAlign.center,
                        style: DwoText.buttonSmall.copyWith(color: dwo.accent),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildFooter(BuildContext context, dynamic dwo, bool canSave) {
    final canRemove =
        !_isNew &&
        !_saving &&
        ref.watch(managementSupportsProvider(_removeMethod));
    final inset = widget.embedded ? 18.0 : DwoMetrics.detailDialogInset;
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 6, inset, 18),
      child: Row(
        spacing: DwoMetrics.shellDialogFooterGap,
        children: [
          if (!_isNew)
            DwoButton(
              key: const ValueKey('remove-catalog-owner'),
              label: context.tr(_resetOwner ? '重置' : '删除'),
              icon: _resetOwner ? FLucideIcons.rotateCcw : FLucideIcons.trash2,
              variant: _resetOwner
                  ? DwoButtonVariant.secondary
                  : DwoButtonVariant.danger,
              onPressed: canRemove ? _removeOwner : null,
            ),
          Expanded(
            child: _error == null
                ? const SizedBox.shrink()
                : Tooltip(
                    message: _error!,
                    child: Text(
                      _error!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: DwoText.bodySmall.copyWith(color: dwo.danger),
                    ),
                  ),
          ),
          DwoButton(
            label: context.tr('取消'),
            variant: DwoButtonVariant.secondary,
            onPressed: _saving ? null : _closeAction,
          ),
          DwoButton(
            label: context.tr('保存'),
            variant: DwoButtonVariant.primary,
            onPressed: _saving || !canSave ? null : _save,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final snapshot = ref.watch(settingsControllerProvider).asData?.value;
    final families = snapshot?.modelFamilies ?? const <ModelFamilyEntry>[];
    final customFamilies = snapshot?.customFamilies.toSet() ?? const <String>{};
    final catalogModels =
        snapshot?.catalogModels ?? const <Map<String, Object?>>[];
    final candidates = buildAddModelCandidates(
      families: families,
      catalogModels: catalogModels,
      existing: _models,
    );
    final templateCandidates = widget.familyMode
        ? const <Map<String, Object?>>[]
        : buildTemplatePickerCandidates(
            families: families,
            catalogModels: catalogModels,
          );
    ref.listen(daemonConnectionProvider, (previous, next) {
      if (!widget.embedded && previous != next) {
        final route = ModalRoute.of(context);
        final navigator = Navigator.of(context);
        navigator.popUntil((candidate) => candidate == route);
        if (route?.isCurrent == true) navigator.pop();
      }
    });
    final canSave =
        widget.onSave != null ||
        ref.watch(
          managementSupportsProvider(
            widget.familyMode
                ? (_isNew ? 'model.family.add' : 'model.family.set')
                : (_isNew ? 'provider.add' : 'provider.set'),
          ),
        );
    final canDiscover =
        !widget.familyMode &&
        ref.watch(managementSupportsProvider('provider.add.autofill'));

    final inset = widget.embedded ? 18.0 : DwoMetrics.detailDialogInset;
    final Widget content = (!widget.familyMode && _discovering)
        ? _buildDiscoverSubView(families)
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildFormHeader(context, dwo, l10n),
              Flexible(
                child: AbsorbPointer(
                  absorbing: _saving,
                  child: FocusScope(
                    canRequestFocus: !_saving,
                    child: DwoScrollFade(
                      edgeFade: DwoMetrics.shellListEdgeFade,
                      child: dwoScrollView(
                        key: const ValueKey('settings-editor-scroll'),
                        padding: EdgeInsets.fromLTRB(inset, 8, inset, 14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (!widget.familyMode || _editableName) ...[
                              DwoSectionHead(
                                title: context.tr(
                                  widget.familyMode ? '基础' : '连接',
                                ),
                              ),
                              const SizedBox(height: DwoMetrics.cardSectionGap),
                              _buildConnectionCard(context, dwo),
                              const SizedBox(
                                height: DwoMetrics.detailDialogSectionGap,
                              ),
                            ],
                            _buildModelsSection(
                              context,
                              dwo,
                              families,
                              customFamilies,
                              candidates,
                              templateCandidates,
                              canDiscover,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              _buildFooter(context, dwo, canSave),
            ],
          );

    if (widget.embedded) {
      return DwoGlassCard(
        padding: EdgeInsets.zero,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 540),
          child: content,
        ),
      );
    }

    final media = MediaQuery.of(context);
    final maxWidth = (media.size.width - 48).clamp(320.0, _popupWidth);
    final maxHeight = (media.size.height - media.viewInsets.vertical - 48)
        .clamp(320.0, _popupMaxHeight);

    return PopScope(
      canPop: !_saving && !_discovering,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _discovering && mounted) {
          setState(() => _discovering = false);
        }
      },
      child: Material(
        type: MaterialType.transparency,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
          child: DwoPopupPanel(
            width: maxWidth,
            radius: DwoMetrics.shellDialogRadius,
            child: content,
          ),
        ),
      ),
    );
  }
}

bool _sameJson(Object? left, Object? right) =>
    jsonEncode(_sortJson(left)) == jsonEncode(_sortJson(right));

Object? _sortJson(Object? value) {
  if (value is Map) {
    final entries = value.entries.toList()
      ..sort(
        (left, right) => left.key.toString().compareTo(right.key.toString()),
      );
    return {
      for (final entry in entries) entry.key.toString(): _sortJson(entry.value),
    };
  }
  if (value is List) return value.map(_sortJson).toList();
  return value;
}
