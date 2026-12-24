import 'settings_models.dart';

/// 模型 id → 显示名：目录里查得到就用 `name`，否则原样退回 id。
String modelDisplayName(List<Map<String, Object?>> models, String model) {
  if (model.isEmpty) return model;
  final entry = models.where((m) => m['id'] == model).firstOrNull;
  final name = entry?['name'];
  return name is String && name.isNotEmpty ? name : model;
}

class ModelGroup {
  const ModelGroup(this.provider, this.label, this.entries);

  /// 目录里的供应商 id（分组键）。
  final String provider;

  /// 分组标题要显示的供应商名。
  final String label;

  /// (模型 id, 显示名)。
  final List<(String, String)> entries;
}

List<ModelGroup> groupModels(
  List<Map<String, Object?>> models,
  Map<String, String> providerLabels,
) {
  final grouped = <String, List<(String, String)>>{};
  for (final model in models) {
    final id = model['id'];
    if (id is! String || id.isEmpty) continue;
    final provider = model['provider'] is String
        ? model['provider'] as String
        : id.contains('/')
        ? id.split('/').first
        : id;
    final name = model['name'];
    grouped.putIfAbsent(provider, () => []).add((
      id,
      name is String && name.isNotEmpty ? name : id,
    ));
  }
  return [
    for (final entry in grouped.entries)
      ModelGroup(
        entry.key,
        providerLabelFor(providerLabels, entry.key),
        entry.value,
      ),
  ];
}

List<ModelGroup> filterModelGroups(
  String query,
  List<ModelGroup> groups, {
  bool matchProvider = false,
}) {
  final needle = query.trim().toLowerCase();
  if (needle.isEmpty) return groups;
  final filtered = <ModelGroup>[];
  for (final group in groups) {
    if (matchProvider &&
        (group.provider.toLowerCase().contains(needle) ||
            group.label.toLowerCase().contains(needle))) {
      filtered.add(group);
      continue;
    }
    final matches = [
      for (final entry in group.entries)
        if (entry.$1.toLowerCase().contains(needle) ||
            entry.$2.toLowerCase().contains(needle))
          entry,
    ];
    if (matches.isNotEmpty) {
      filtered.add(ModelGroup(group.provider, group.label, matches));
    }
  }
  return filtered;
}
