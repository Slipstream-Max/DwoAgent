import '../../../daemon/daemon_repository.dart';
import '../../../l10n/dwo_l10n.dart';
import '../page/model_detail_page.dart';
import '../state/settings_controller.dart';
import '../widget/catalog_visuals.dart';
import '../widget/provider_discover_dialog.dart';
import 'settings_models.dart';
import 'settings_wire.dart';

bool isValidHttpUrl(String value) {
  final uri = Uri.tryParse(value.trim());
  return uri != null &&
      (uri.isScheme('http') || uri.isScheme('https')) &&
      uri.host.isNotEmpty;
}

String providerFilesUrl(String base) {
  final value = base.trim();
  if (value.isEmpty) return '';
  return '${value.endsWith('/') ? value.substring(0, value.length - 1) : value}/files';
}

(String, String)? splitProfileRef(String ref) {
  final slash = ref.indexOf('/');
  if (slash <= 0 || slash >= ref.length - 1) return null;
  return (ref.substring(0, slash), ref.substring(slash + 1));
}

/// Builds initial model drafts for a catalog [ProviderPreset], preserving
/// `preset.modelNames` display aliases across both Settings and Onboarding.
List<ModelEditDraft> draftsFromProviderPreset(
  SettingsSnapshot? snapshot,
  ProviderPreset preset, {
  bool includeMissingCatalogModels = false,
}) {
  final drafts = <ModelEditDraft>[];
  final families = snapshot?.modelFamilies ?? const <ModelFamilyEntry>[];
  final catalogRefs = snapshot?.catalogRefs ?? const <String, ModelEntry>{};
  for (final reference in preset.models) {
    final parts = splitProfileRef(reference);
    if (parts == null) continue;
    final family = families
        .where((entry) => entry.label == parts.$1)
        .firstOrNull;
    final model =
        family?.models
            .where((entry) => entry.requestId == parts.$2)
            .firstOrNull ??
        catalogRefs[reference];
    if (model == null && !includeMissingCatalogModels) continue;
    final presetAlias = preset.modelNames.entries
        .where((entry) => entry.value == reference)
        .map((entry) => entry.key)
        .firstOrNull;
    final label = presetAlias ?? model?.label ?? parts.$2;
    final presetEntry = preset.modelEntries[label];
    final rawModelId =
        (presetEntry?['modelId']?.toString().trim().isNotEmpty ?? false)
        ? presetEntry!['modelId']!.toString().trim()
        : parts.$2;
    final raw = <String, Object?>{
      if (presetEntry != null)
        for (final kv in presetEntry.entries)
          if (kv.value != null) kv.key: kv.value,
      'modelId': rawModelId,
      'profile': reference,
    };
    drafts.add(
      ModelEditDraft(
        model ??
            ModelEntry(
              label: label,
              requestId: rawModelId,
              context: '',
              maxOutput: '',
              profile: reference,
            ),
        family: false,
        baseModel: model,
        raw: raw,
      )..name = label,
    );
  }
  return drafts;
}

/// Builds the searchable model picker list across user-modified/custom
/// [families] (`model-extra.yaml`) and the full disk [catalogModels] index
/// (`model-catalog.yaml`), excluding entries already present in [existing].
List<Map<String, Object?>> buildAddModelCandidates({
  required List<ModelFamilyEntry> families,
  required List<Map<String, Object?>> catalogModels,
  required Iterable<ModelEditDraft> existing,
}) {
  final existingModelIds = <String>{
    for (final draft in existing)
      if ((draft.value['modelId']?.toString() ?? '').trim().isNotEmpty)
        draft.value['modelId']!.toString().trim().toLowerCase(),
  };
  final existingProfiles = <String>{
    for (final draft in existing)
      if ((draft.value['profile']?.toString() ?? '').trim().isNotEmpty)
        draft.value['profile']!.toString().trim().toLowerCase(),
  };
  final seenIds = <String>{};
  final candidates = <Map<String, Object?>>[];
  for (final family in families) {
    for (final model in family.models) {
      final profile = '${family.label}/${model.requestId}';
      final profileKey = profile.toLowerCase();
      seenIds.add(profileKey);
      if (existingModelIds.contains(model.requestId.toLowerCase()) ||
          existingProfiles.contains(profileKey)) {
        continue;
      }
      candidates.add({
        'id': profile,
        'name': model.label,
        'provider': family.displayName,
      });
    }
  }
  for (final item in catalogModels) {
    final profile = item['id']?.toString().trim() ?? '';
    if (profile.isEmpty) continue;
    final profileKey = profile.toLowerCase();
    if (!seenIds.add(profileKey)) continue;
    final parts = splitProfileRef(profile);
    if (parts == null) continue;
    if (existingModelIds.contains(parts.$2.toLowerCase()) ||
        existingProfiles.contains(profileKey)) {
      continue;
    }
    final name = (item['name']?.toString().trim().isNotEmpty ?? false)
        ? item['name']!.toString().trim()
        : parts.$2;
    final provider = (item['provider']?.toString().trim().isNotEmpty ?? false)
        ? item['provider']!.toString().trim()
        : parts.$1;
    candidates.add({
      'id': profile,
      'name': name,
      'provider': provider,
    });
  }
  return candidates;
}

/// Builds the full searchable preset template list across active/custom
/// [families] (`model-extra.yaml`) and the disk [catalogModels] index
/// (`model-catalog.yaml`), without excluding profiles already bound by other
/// models in the same provider (multiple provider models can share a template).
List<Map<String, Object?>> buildTemplatePickerCandidates({
  required List<ModelFamilyEntry> families,
  required List<Map<String, Object?>> catalogModels,
}) {
  final seenIds = <String>{};
  final candidates = <Map<String, Object?>>[];
  for (final family in families) {
    for (final model in family.models) {
      final profile = '${family.label}/${model.requestId}';
      if (!seenIds.add(profile.toLowerCase())) continue;
      candidates.add({
        'id': profile,
        'name': model.label,
        'provider': family.displayName,
      });
    }
  }
  for (final item in catalogModels) {
    final profile = item['id']?.toString().trim() ?? '';
    if (profile.isEmpty) continue;
    if (!seenIds.add(profile.toLowerCase())) continue;
    final parts = splitProfileRef(profile);
    if (parts == null) continue;
    final name = (item['name']?.toString().trim().isNotEmpty ?? false)
        ? item['name']!.toString().trim()
        : parts.$2;
    final provider = (item['provider']?.toString().trim().isNotEmpty ?? false)
        ? item['provider']!.toString().trim()
        : parts.$1;
    candidates.add({'id': profile, 'name': name, 'provider': provider});
  }
  return candidates;
}

/// Resolves a `family/modelId` template entry from active/custom [families],
/// [catalogRefs], lazily loaded [loadedTemplates], or lightweight [catalogModels].
ModelEntry? resolveCatalogTemplateModel({
  required String profile,
  required List<ModelFamilyEntry> families,
  Map<String, ModelEntry> catalogRefs = const {},
  Map<String, ModelEntry> loadedTemplates = const {},
  List<Map<String, Object?>> catalogModels = const [],
}) {
  final trimmed = profile.trim();
  if (trimmed.isEmpty) return null;
  for (final family in families) {
    for (final model in family.models) {
      if ('${family.label}/${model.requestId}' == trimmed) return model;
    }
  }
  final refHit = catalogRefs[trimmed] ?? loadedTemplates[trimmed];
  if (refHit != null) return refHit;
  return indexedTemplateModel(trimmed, catalogModels);
}

ModelEntry? indexedTemplateModel(
  String trimmed,
  List<Map<String, Object?>> catalogModels,
) {
  final parts = splitProfileRef(trimmed);
  if (parts == null) return null;
  final indexEntry = catalogModels
      .where((item) => item['id']?.toString() == trimmed)
      .firstOrNull;
  if (indexEntry == null) return null;
  final ctx = (indexEntry['contextWindowTokens'] as num?)?.toInt() ?? 0;
  final out = (indexEntry['maxOutputTokens'] as num?)?.toInt() ?? 0;
  final label = (indexEntry['name']?.toString().trim().isNotEmpty ?? false)
      ? indexEntry['name']!.toString().trim()
      : parts.$2;
  return ModelEntry(
    label: label,
    requestId: parts.$2,
    context: ctx > 0 ? '$ctx tokens' : '',
    maxOutput: out > 0 ? '$out tokens' : '',
    contextShort: ctx > 0 ? formatCompactTokens(ctx) : '',
    profile: trimmed,
  );
}

/// Rebinds a provider model [draft] (including fallback/custom models) to an
/// existing preset template [profile]. Clears template-inherited override keys
/// (`contextWindowTokens`, `maxOutputTokens`, `capabilities`, `reasoning`) so
/// the model cleanly inherits the chosen template while keeping its `modelId`,
/// display `name`, and provider-specific settings.
void applyTemplateToProviderDraft(
  ModelEditDraft draft, {
  required String profile,
  ModelEntry? baseModel,
}) {
  final trimmed = profile.trim();
  if (trimmed.isEmpty) return;
  draft.value['profile'] = trimmed;
  draft.baseModel = baseModel;
  draft.value.remove('contextWindowTokens');
  draft.value.remove('maxOutputTokens');
  draft.value.remove('capabilities');
  draft.value.remove('reasoning');
  draft.value.remove('reasoningEfforts');
  draft.value.remove('defaultReasoningEffort');
  draft.value.remove('reasoningSummary');
}

/// Detaches a provider model [draft] from its preset template into a standalone
/// custom model, preserving its currently effective window, modalities, and
/// reasoning efforts inside `draft.value`.
void detachTemplateFromProviderDraft(
  ModelEditDraft draft, {
  ModelEntry? currentBase,
}) {
  final effCtx =
      parseLeadingTokens(draft.value['contextWindowTokens']) ??
      parseLeadingTokens(currentBase?.context) ??
      kDefaultFallbackContextTokens;
  final effOut =
      parseLeadingTokens(draft.value['maxOutputTokens']) ??
      parseLeadingTokens(currentBase?.maxOutput) ??
      kDefaultFallbackMaxOutputTokens;
  final caps = draft.value.containsKey('capabilities')
      ? capabilitiesFromWire(draft.value)
      : (
          image: currentBase?.image ?? false,
          audio: currentBase?.audio ?? false,
          video: currentBase?.video ?? false,
        );
  final hasReasoning =
      draft.value.containsKey('reasoning') ||
      draft.value.containsKey('reasoningEfforts') ||
      draft.value.containsKey('defaultReasoningEffort') ||
      draft.value.containsKey('reasoningSummary');
  final reasoning = hasReasoning
      ? reasoningFromWire(draft.value)
      : (
          efforts: currentBase?.efforts ?? const <String>[],
          defaultEffort: currentBase?.defaultEffort ?? 'auto',
          summary: currentBase?.reasoningSummary,
        );

  draft.value.remove('profile');
  draft.baseModel = null;
  draft.value['contextWindowTokens'] = effCtx;
  draft.value['maxOutputTokens'] = effOut;
  final capsMap = <String, Object?>{
    if (caps.image) 'image': true,
    if (caps.audio) 'audio': true,
    if (caps.video) 'video': true,
  };
  if (capsMap.isNotEmpty) {
    draft.value['capabilities'] = capsMap;
  } else {
    draft.value.remove('capabilities');
  }
  draft.value.remove('reasoningEfforts');
  draft.value.remove('defaultReasoningEffort');
  draft.value.remove('reasoningSummary');
  if (reasoning.efforts.isNotEmpty) {
    final def = reasoning.efforts.contains(reasoning.defaultEffort)
        ? reasoning.defaultEffort
        : reasoning.efforts.first;
    draft.value['reasoning'] = <String, Object?>{
      'efforts': [...reasoning.efforts],
      'default': def,
      if (reasoning.summary != null && reasoning.summary!.isNotEmpty)
        'summary': reasoning.summary,
    };
  } else {
    draft.value.remove('reasoning');
  }
}

/// Builds a new catalog model draft for a provider.
///
/// Server-side features (`hostedTools`, `imageFileUrl`, `promptCacheKey`) now
/// live on the provider itself, so a bound model only needs `modelId` and `profile`.
ModelEditDraft? buildCatalogModelDraft({
  required String profile,
  required List<ModelFamilyEntry> families,
  required Iterable<ModelEditDraft> existing,
  Map<String, ModelEntry> catalogRefs = const {},
  List<Map<String, Object?>> catalogModels = const [],
}) {
  final resolved = resolveCatalogTemplateModel(
    profile: profile,
    families: families,
    catalogRefs: catalogRefs,
    catalogModels: catalogModels,
  );
  if (resolved == null) return null;
  final requestLower = resolved.requestId.toLowerCase();
  if (existing.any(
    (draft) =>
        (draft.value['modelId']?.toString().trim().toLowerCase() ?? '') ==
        requestLower,
  )) {
    return null;
  }
  var name = resolved.label;
  var suffix = 2;
  while (existing.any((draft) => draft.name.trim() == name)) {
    name = '${resolved.label} (${suffix++})';
  }
  final raw = <String, Object?>{
    'modelId': resolved.requestId,
    'profile': profile,
  };
  return ModelEditDraft(
    resolved,
    family: false,
    isNew: true,
    baseModel: resolved,
    raw: raw,
  )..name = name;
}

/// Converts discovered model imports into deduplicated [ModelEditDraft]s.
List<ModelEditDraft> draftsFromDiscoveredImports(
  List<ProviderDiscoveredImport> imports, {
  required Iterable<ModelEditDraft> existing,
}) {
  final added = <ModelEditDraft>[];
  final usedIds = {
    for (final d in existing)
      if ((d.value['modelId']?.toString() ?? '').trim().isNotEmpty)
        d.value['modelId']!.toString().trim().toLowerCase(),
  };
  final usedNames = {for (final d in existing) d.name.trim()};
  for (final item in imports) {
    if (!usedIds.add(item.modelId.trim().toLowerCase())) continue;
    final baseName = item.displayName.trim().isEmpty
        ? item.modelId
        : item.displayName.trim();
    var name = baseName;
    var suffix = 2;
    while (!usedNames.add(name)) {
      name = '$baseName (${suffix++})';
    }
    final entry = Map<String, Object?>.from(item.entry)
      ..remove('extraBody')
      ..['modelId'] = item.modelId;
    final entryModel = item.matchedModel ?? modelFromWire(name, entry);
    added.add(
      ModelEditDraft(
        entryModel,
        family: false,
        isNew: true,
        raw: entry,
        baseModel: item.matchedModel,
      )..name = name,
    );
  }
  return added;
}

/// Validates optional `imageFileUrl` on a provider or provider model payload.
/// Empty string `""` is explicitly valid (forces inline image mode).
String? validateImageFileUrl(DwoL10n l10n, String? rawUrl) {
  if (rawUrl == null) return null;
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) return null;
  if (!isValidHttpUrl(trimmed)) {
    return l10n.t('文件引用需要填写有效的文件上传接口 URL');
  }
  return null;
}

/// Validates a provider model draft against catalog base models and bounds.
String? validateProviderModelDraft(
  DwoL10n l10n,
  String name,
  Map<String, Object?> value,
  List<ModelFamilyEntry> families, {
  Map<String, ModelEntry> catalogRefs = const {},
  Set<String> knownCatalogIds = const {},
  ModelEntry? fallbackBase,
}) {
  final profileStr = value['profile']?.toString() ?? '';
  ModelEntry? base;
  for (final family in families) {
    for (final model in family.models) {
      if ('${family.label}/${model.requestId}' == profileStr) {
        base = model;
      }
    }
  }
  base ??= catalogRefs[profileStr];
  if (base == null &&
      fallbackBase != null &&
      fallbackBase.profile == profileStr) {
    base = fallbackBase;
  }
  final custom = profileStr.trim().isEmpty;
  final knownInCatalog = !custom && knownCatalogIds.contains(profileStr);
  if (!custom && base == null && !knownInCatalog) {
    return l10n.modelMissingBase(name);
  }
  final contextWindow =
      value['contextWindowTokens'] ??
      (base == null ? null : parseLeadingTokens(base.context));
  final output =
      value['maxOutputTokens'] ??
      (base == null ? null : parseLeadingTokens(base.maxOutput));
  if (custom || base != null || value['contextWindowTokens'] != null || value['maxOutputTokens'] != null) {
    if (contextWindow is! int ||
        output is! int ||
        output <= 0 ||
        contextWindow <= output) {
      return l10n.modelContextInvalid(name);
    }
  }
  for (final key in ['compactionTriggerRatio', 'temperature', 'topP']) {
    final number = value[key];
    if (number != null && (number is! num || !number.isFinite)) {
      return l10n.modelInvalidNumber(name, key);
    }
  }
  final ratio = value['compactionTriggerRatio'];
  if (ratio is num && (ratio <= 0 || ratio > 1)) {
    return l10n.t('压缩触发比例必须大于 0、不超过 1');
  }
  final hasReasoningOverride =
      value.containsKey('reasoning') ||
      value.containsKey('reasoningEfforts') ||
      value.containsKey('defaultReasoningEffort');
  final parsedReasoning = reasoningFromWire(value);
  final efforts = hasReasoningOverride
      ? parsedReasoning.efforts
      : (base?.efforts ?? const <String>[]);
  final preferred = hasReasoningOverride
      ? parsedReasoning.defaultEffort
      : (base?.defaultEffort ?? 'auto');
  if (efforts.isNotEmpty && !efforts.contains(preferred)) {
    return l10n.modelDefaultEffortInvalid(name);
  }
  if (value['extraBody'] != null &&
      value['extraBody'] is! Map<String, Object?>) {
    return l10n.t('Extra Body 必须为 JSON 对象');
  }
  return validateImageFileUrl(l10n, value['imageFileUrl'] as String?);
}

/// Converts a custom (profile-less) provider model draft into a clean family spec.
/// Server-side features (`hostedTools`, `promptCacheKey`, `imageFileUrl`) stay
/// on the provider model entry and are intentionally omitted from the family spec.
Map<String, Object?> familyModelSpecFromDraft(
  Map<String, Object?> value,
  String name,
) {
  final caps = capabilitiesFromWire(value);
  final reasoning = reasoningFromWire(value);
  final reasoningMap = <String, Object?>{
    if (reasoning.efforts.isNotEmpty) 'efforts': reasoning.efforts,
    if (reasoning.efforts.isNotEmpty) 'default': reasoning.defaultEffort,
    if (reasoning.summary != null) 'summary': reasoning.summary,
  };
  final capsMap = <String, Object?>{
    if (caps.image) 'image': true,
    if (caps.audio) 'audio': true,
    if (caps.video) 'video': true,
  };
  return {
    'modelName': (value['modelName']?.toString().trim().isNotEmpty ?? false)
        ? value['modelName']
        : name,
    'contextWindowTokens': value['contextWindowTokens'],
    'maxOutputTokens': value['maxOutputTokens'],
    if (capsMap.isNotEmpty) 'capabilities': capsMap,
    if (reasoningMap.isNotEmpty) 'reasoning': reasoningMap,
    if (value['temperature'] != null) 'temperature': value['temperature'],
    if (value['topP'] != null) 'topP': value['topP'],
    if (value['extraBody'] is Map && (value['extraBody'] as Map).isNotEmpty)
      'extraBody': value['extraBody'],
  };
}

/// Saves any profile-less custom models into a provider-named model family and
/// backfills each model's `profile` field. Returns `false` if saving failed.
Future<bool> saveCustomFamilyForModels({
  required SettingsController settings,
  required String providerId,
  required Map<String, Object?> models,
}) async {
  final custom = <String, Map<String, Object?>>{};
  for (final entry in models.entries) {
    final value = entry.value;
    if (value is! Map<String, Object?>) continue;
    if ((value['profile']?.toString() ?? '').trim().isNotEmpty) continue;
    custom[entry.key] = value;
  }
  if (custom.isEmpty) return true;

  final families = jsonObject(settings.catalogWire['families'] ?? {});
  final existing = jsonObject(families[providerId] ?? {});
  final familyModels = jsonObject(existing['models'] ?? {});
  for (final entry in custom.entries) {
    final modelId = entry.value['modelId']!.toString();
    familyModels[modelId] = familyModelSpecFromDraft(entry.value, entry.key);
  }
  final cleaned = Map<String, Object?>.from(existing)
    ..remove('baseUrl')
    ..['models'] = familyModels;
  final saved = await settings.upsertFamily(providerId, cleaned);
  if (!saved) return false;
  for (final entry in custom.entries) {
    final modelId = entry.value['modelId']!.toString();
    entry.value['profile'] = '$providerId/$modelId';
  }
  return true;
}

/// Probes ordered Base URL candidates for `provider.add.autofill`, returning
/// the first successful `(workingUrl, rawResult)` or throwing the last error.
Future<(String, Map<String, Object?>)> probeProviderModels({
  required SettingsController settings,
  required List<String> candidates,
  String? providerId,
  String? apiKey,
  String? apiKeyEnv,
  Map<String, String>? headers,
}) async {
  Object? lastError;
  for (final url in candidates) {
    try {
      final raw = await settings.discoverProviderModels(
        provider: providerId != null && providerId.isNotEmpty
            ? providerId
            : null,
        baseUrl: url,
        apiKey: apiKey,
        apiKeyEnv: apiKeyEnv,
        headers: headers,
      );
      return (url, raw);
    } catch (error) {
      lastError = error;
    }
  }
  if (lastError != null) {
    Error.throwWithStackTrace(lastError, StackTrace.current);
  }
  throw StateError('No Base URL candidates');
}

/// Formats a consistent one-click configure summary notice for Settings & Onboarding.
String formatOneClickConfigureNotice(
  DwoL10n l10n,
  DiscoverBatchResult batch, {
  required bool onboarding,
}) {
  if (batch.imports.isEmpty) {
    if (batch.alreadyCount > 0) {
      return l10n.isEnglish
          ? (onboarding
                ? 'All ${batch.alreadyCount} detected models are ready'
                : 'All ${batch.alreadyCount} detected models are already configured')
          : '检测到的 ${batch.alreadyCount} 个模型均已在列表中';
    }
    return l10n.t('未检测到可用的对话模型');
  }
  final unmatchedEn = batch.unmatchedCount > 0
      ? ', ${batch.unmatchedCount} default'
      : '';
  final unmatchedZh = batch.unmatchedCount > 0
      ? '，${batch.unmatchedCount} 个默认参数'
      : '';
  if (l10n.isEnglish) {
    return onboarding
        ? 'Configured ${batch.imports.length} models (${batch.matchedCount} matched$unmatchedEn)'
        : 'Configured ${batch.imports.length} models (${batch.matchedCount} matched$unmatchedEn). Click Save to finish.';
  }
  return onboarding
      ? '已一键配置 ${batch.imports.length} 个模型（${batch.matchedCount} 个已匹配最佳参数$unmatchedZh），点保存即可继续'
      : '已一键配置 ${batch.imports.length} 个模型（${batch.matchedCount} 个已匹配最佳参数$unmatchedZh），点保存即可生效';
}
