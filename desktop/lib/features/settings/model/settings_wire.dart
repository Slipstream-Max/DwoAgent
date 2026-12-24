import '../../../daemon/daemon_repository.dart';
import 'settings_models.dart';

Map<String, ProviderPreset> providerPresetsFromWire(Map<String, Object?> raw) => {
  for (final entry in jsonObject(raw).entries)
    entry.key: ProviderPreset.fromWire(entry.key, jsonObject(entry.value)),
};

List<ModelFamilyEntry> familiesFromWire(Map<String, Object?> catalog) => [
  for (final entry in jsonObject(catalog['families'] ?? {}).entries)
    ModelFamilyEntry(
      label: entry.key,
      name: jsonObject(entry.value)['displayName'] as String?,
      modelCount: jsonObject(jsonObject(entry.value)['models']).length,
      models: [
        for (final model in jsonObject(
          jsonObject(entry.value)['models'],
        ).entries)
          modelFromWire(model.key, jsonObject(model.value)),
      ],
      customModelIds: {
        ...(jsonObject(catalog['customModels'] ?? {})[entry.key] as List? ?? [])
            .whereType<String>(),
      },
    ),
];

Map<String, ModelEntry> catalogRefsFromWire(Map<String, Object?> raw) => {
  for (final entry in jsonObject(raw).entries)
    entry.key: modelFromWire(
      entry.key.contains('/')
          ? entry.key.substring(entry.key.indexOf('/') + 1)
          : entry.key,
      jsonObject(entry.value),
      profileFallback: entry.key,
    ),
};

List<ProviderEntry> providersFromWire(
  Map<String, Object?> providers,
  Map<String, Object?> catalog,
) {
  final families = jsonObject(catalog['families'] ?? {});
  final catalogRefs = jsonObject(catalog['catalogRefs'] ?? {});
  return [
    for (final entry in providers.entries)
      (() {
        final raw = jsonObject(entry.value);
        final models = jsonObject(raw['models'] ?? {});
        final enabled = raw['enabled'] is bool
            ? raw['enabled'] == true
            : raw['active'] == true;
        final providerHostedTools = (raw['hostedTools'] as List? ?? const [])
            .whereType<String>()
            .toList();
        final providerImageFileUrl =
            (raw['imageFileUrl'] as String?)?.trim().isNotEmpty == true
            ? (raw['imageFileUrl'] as String).trim()
            : null;
        final providerPromptCacheKey =
            (raw['promptCacheKey'] as String?)?.trim().isNotEmpty == true
            ? (raw['promptCacheKey'] as String).trim()
            : null;
        return ProviderEntry(
          id: entry.key,
          label: raw['displayName'] as String? ?? entry.key,
          enabled: enabled,
          baseUrl: raw['baseUrl'] as String? ?? '',
          apiKey: raw['apiKeyConfigured'] == true ? '已配置（隐藏）' : '',
          envVar: raw['apiKeyEnv'] as String? ?? '',
          hostedTools: providerHostedTools,
          imageFileUrl: providerImageFileUrl,
          promptCacheKey: providerPromptCacheKey,
          modelCount: models.length,
          models: [
            for (final model in models.entries)
              (() {
                final spec = jsonObject(model.value);
                final profileKey =
                    spec['profile'] as String? ??
                    '${entry.key}/${spec['modelId'] ?? model.key}';
                final profile = profileKey.split('/');
                final baseFamily = jsonObject(families[profile.first] ?? {});
                final baseModels = jsonObject(baseFamily['models'] ?? {});
                final base = jsonObject(
                  baseModels[profile.skip(1).join('/')] ??
                      catalogRefs[profileKey] ??
                      {},
                );
                final merged = <String, Object?>{
                  ...base,
                  if (providerHostedTools.isNotEmpty)
                    'hostedTools': providerHostedTools,
                  'imageFileUrl': ?providerImageFileUrl,
                  'promptCacheKey': ?providerPromptCacheKey,
                  for (final field in spec.entries)
                    if (field.value != null) field.key: field.value,
                  if (raw['models'] != null) 'modelName': model.key,
                };
                return modelFromWire(
                  model.key,
                  merged,
                  profileFallback: '${entry.key}/${spec['modelId'] ?? model.key}',
                );
              })(),
          ],
        );
      })(),
  ];
}

/// Extract grouped `reasoning: { efforts, default, summary }` with fallback to
/// legacy flat keys for test fixtures.
({List<String> efforts, String defaultEffort, String? summary})
reasoningFromWire(Map<String, Object?> value) {
  final grouped = value['reasoning'] is Map
      ? jsonObject(value['reasoning'])
      : null;
  if (grouped != null) {
    final efforts = (grouped['efforts'] as List? ?? const [])
        .whereType<String>()
        .toList();
    final def =
        grouped['default']?.toString() ??
        (efforts.isNotEmpty ? efforts.first : 'auto');
    final summary = (grouped['summary'] as String?)?.trim();
    return (
      efforts: efforts,
      defaultEffort: def,
      summary: (summary != null && summary.isNotEmpty) ? summary : null,
    );
  }
  final efforts = (value['reasoningEfforts'] as List? ?? const [])
      .whereType<String>()
      .toList();
  final def =
      value['defaultReasoningEffort']?.toString() ??
      (efforts.isNotEmpty ? efforts.first : 'auto');
  final summary = (value['reasoningSummary'] as String?)?.trim();
  return (
    efforts: efforts,
    defaultEffort: def,
    summary: (summary != null && summary.isNotEmpty) ? summary : null,
  );
}

({bool image, bool audio, bool video}) capabilitiesFromWire(
  Map<String, Object?> value,
) {
  final caps = value['capabilities'] is Map
      ? jsonObject(value['capabilities'])
      : const <String, Object?>{};
  final image = caps['image'] is bool
      ? caps['image'] == true
      : (caps['imageInput'] == 'inline' ||
            caps['imageInput'] == 'fileRef' ||
            caps['imageInput'] == true);
  final audio = caps['audio'] == true;
  final video = caps['video'] == true;
  return (image: image, audio: audio, video: video);
}

ModelEntry modelFromWire(
  String name,
  Map<String, Object?> value, {
  String? profileFallback,
}) {
  final caps = capabilitiesFromWire(value);
  final reasoning = reasoningFromWire(value);
  final rawImageFileUrl = (value['imageFileUrl'] as String?)?.trim();
  final imageFileUrl =
      (rawImageFileUrl != null && rawImageFileUrl.isNotEmpty)
      ? rawImageFileUrl
      : null;
  return ModelEntry(
    label: (value['modelName'] as String?)?.trim().isNotEmpty == true
        ? value['modelName'] as String
        : name,
    requestId: value['modelId'] as String? ?? name,
    context: value['contextWindowTokens']?.toString() ?? '未提供',
    maxOutput: value['maxOutputTokens']?.toString() ?? '未提供',
    image: caps.image,
    audio: caps.audio,
    video: caps.video,
    imageFileUrl: imageFileUrl,
    sideTools: (value['hostedTools'] as List? ?? const [])
        .whereType<String>()
        .toList(),
    efforts: reasoning.efforts,
    thinking: reasoning.efforts.any((e) => e != 'none'),
    defaultEffort: reasoning.defaultEffort,
    reasoningSummary: reasoning.summary,
    promptCacheKey: value['promptCacheKey'] as String?,
    profile: value['profile'] as String? ?? profileFallback ?? '',
    overrides: [
      for (final entry in value.entries)
        if (entry.value != null && !{'modelId', 'profile'}.contains(entry.key))
          ModelOverride(label: entry.key, value: entry.value.toString()),
    ],
  );
}
