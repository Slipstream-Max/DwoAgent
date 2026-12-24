import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../model/provider_draft_helpers.dart';
import '../model/settings_models.dart';
import '../state/settings_controller.dart';
import 'model_detail_page.dart';

/// Each dialog owns its cache. Only an explicit edit marks the settings form
/// dirty. A late catalog response must use the drafts still in the dialog.
mixin ModelTemplateEditing<T extends ConsumerStatefulWidget>
    on ConsumerState<T> {
  final loadedTemplates = <String, ModelEntry>{};
  final _loading = <String>{};

  List<ModelEditDraft> get templateDrafts;
  void templatesChanged({required bool edited});

  ModelEntry? _resolve(
    String profile,
    List<ModelFamilyEntry> families, {
    bool hydrate = false,
  }) {
    final snapshot = ref.read(settingsControllerProvider).asData?.value;
    final full = resolveCatalogTemplateModel(
      profile: profile,
      families: families,
      catalogRefs: snapshot?.catalogRefs ?? const {},
      loadedTemplates: loadedTemplates,
    );
    if (full != null) return full;
    final parts = splitProfileRef(profile);
    if (hydrate && parts != null && _loading.add(parts.$1)) {
      unawaited(_hydrate(parts.$1));
    }
    return indexedTemplateModel(profile, snapshot?.catalogModels ?? const []);
  }

  void selectModelTemplate(
    ModelEditDraft draft,
    String profile,
    List<ModelFamilyEntry> families,
  ) {
    final key = profile.trim();
    if (key.isEmpty) return;
    applyTemplateToProviderDraft(
      draft,
      profile: key,
      baseModel: _resolve(key, families, hydrate: true),
    );
    templatesChanged(edited: true);
  }

  void detachModelTemplate(
    ModelEditDraft draft,
    List<ModelFamilyEntry> families,
  ) {
    final key = draft.value['profile']?.toString().trim() ?? '';
    detachTemplateFromProviderDraft(
      draft,
      currentBase: _resolve(key, families) ?? draft.baseModel,
    );
    templatesChanged(edited: true);
  }

  Future<void> _hydrate(String family) async {
    final LoadedCatalogFamily? loaded;
    try {
      loaded = await ref
          .read(settingsControllerProvider.notifier)
          .loadCatalogFamily(family);
    } catch (_) {
      // Keep the lightweight index values on a transient fetch failure.
      return;
    } finally {
      _loading.remove(family);
    }
    if (!mounted || loaded == null) return;
    for (final model in loaded.entry.models) {
      loadedTemplates['$family/${model.requestId}'] = model;
    }
    for (final draft in templateDrafts) {
      final profile = draft.value['profile']?.toString().trim() ?? '';
      final model = loadedTemplates[profile];
      if (model != null && profile.startsWith('$family/')) {
        draft.baseModel = model;
      }
    }
    templatesChanged(edited: false);
  }
}
