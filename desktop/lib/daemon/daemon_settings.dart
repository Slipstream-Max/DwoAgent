import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'daemon_connection.dart';
import 'daemon_repository.dart';

/// Shared per-connection view assembled from v4 domain RPCs and kept current
/// by domain-scoped events.
class DaemonSettings extends AsyncNotifier<Map<String, Object?>> {
  static const _events = {
    'config.changed',
    'provider.changed',
    'model.changed',
    'prompt.changed',
    'daemon.changed',
    'websocket.changed',
    'channel.changed',
  };

  @override
  Future<Map<String, Object?>> build() async {
    final connection = ref.watch(daemonConnectionProvider);
    if (connection == null) return const {};
    final pending = <DwoEvent>[];
    var ready = false;
    var cursor = 0;
    ref.listen(daemonEventsProvider, (_, next) {
      next.whenData((event) {
        if (!ref.mounted ||
            ref.read(daemonConnectionProvider) != connection ||
            !_events.contains(event.name)) {
          return;
        }
        if (!ready) {
          pending.add(event);
          return;
        }
        if (event.seq <= cursor) return;
        cursor = event.seq;
        final current = state.asData?.value;
        if (current != null) state = AsyncData(_patch(current, event));
      });
    });

    final checkCaps = connection.capabilities.methods.isNotEmpty;
    Future<Object?> fetch(String method) =>
        checkCaps && !connection.supports(method)
        ? Future.value()
        : connection.rpc.callValue(method);

    final res = await Future.wait<Object?>([
      fetch('config.get'),
      fetch('provider.list.all'),
      fetch('model.list.available'),
      fetch('model.family.list.active'),
      fetch('model.catalog.get'),
      fetch('prompt.list'),
      fetch('daemon.get'),
      fetch('websocket.get'),
      fetch('channel.list'),
    ]);

    final providers = _map(res[1]);
    final families = _map(res[3]);
    final channels = <String, Object?>{
      if (res[8] is List)
        for (final raw in res[8] as List)
          if (raw is Map)
            if ((raw['name'] ?? raw['channel'])?.toString() case final id?
                when id.isNotEmpty)
              id: jsonObject(raw),
    };

    var snapshot = <String, Object?>{
      'config': _map(res[0]),
      'providers': _map(providers['providers']),
      'providerPresets': _map(providers['presets']),
      'availableModels': _map(res[2])['models'] ?? const <Object?>[],
      'families': _map(families['families']),
      'customFamilies': families['customFamilies'] ?? const <Object?>[],
      'customModels': _map(families['customModels']),
      'catalogRefs': _map(families['catalogRefs']),
      'catalogModels': families['catalogModels'] ?? const <Object?>[],
      if (res[4] is Map) 'catalogMeta': jsonObject(res[4]),
      'prompts': _map(res[5])['prompts'] ?? const <String, Object?>{},
      'daemon': _map(res[6]),
      'websocket': _map(res[7]),
      'channels': channels,
    };

    pending.sort((a, b) => a.seq.compareTo(b.seq));
    for (final event in pending) {
      if (event.seq <= cursor) continue;
      snapshot = _patch(snapshot, event);
      cursor = event.seq;
    }
    ready = true;
    return snapshot;
  }

  Map<String, Object?> _patch(Map<String, Object?> current, DwoEvent event) {
    final next = {...current};
    final p = event.params;
    void copyKeys(List<String> keys) {
      for (final key in keys) {
        if (p.containsKey(key)) next[key] = p[key];
      }
    }

    switch (event.name) {
      case 'config.changed':
        next['config'] = {..._map(current['config']), ...p};
      case 'provider.changed':
        if (p['providers'] is Map) {
          next['providers'] = _patchMap(current['providers'], p['providers']);
        }
        copyKeys(const ['availableModels', 'catalogRefs']);
      case 'model.changed':
        if (p['families'] is Map) {
          next['families'] = _patchMap(current['families'], p['families']);
        }
        copyKeys(const [
          'customFamilies',
          'customModels',
          'catalogRefs',
          'catalogModels',
          'catalogMeta',
          'availableModels',
        ]);
      case 'prompt.changed':
        if (p['prompts'] is Map) {
          next['prompts'] = _patchMap(current['prompts'], p['prompts']);
        }
      case 'daemon.changed':
        next['daemon'] = {..._map(current['daemon']), ...p};
      case 'websocket.changed':
        if (p.containsKey('enabled')) {
          next['websocket'] = {..._map(current['websocket']), ...p};
        }
      case 'channel.changed':
        final id = (p['channel'] ?? p['name'])?.toString();
        if (id == null || id.isEmpty) return current;
        final channels = {..._map(current['channels'])};
        channels[id] = {..._map(channels[id]), ...p};
        next['channels'] = channels;
    }
    return next;
  }

  /// Older session.add validates the global default before accepting a
  /// per-session model. Repair only an explicitly empty default, and never
  /// promote a model picked for just this conversation to a global setting.
  Future<void> ensureLegacyDefault(DaemonConnection connection) async {
    if (connection.capabilities.sessionAddConfig ||
        !connection.supports('config.set')) {
      return;
    }
    final current = state.asData?.value;
    if (current == null || ref.read(daemonConnectionProvider) != connection) {
      return;
    }
    final models = _map(_map(current['config'])['models']);
    if (!models.containsKey('default') ||
        _map(models['default'])['model']?.toString().trim().isNotEmpty == true) {
      return;
    }
    final selection = effectiveModelDefault(current);
    if (selection.isEmpty) return;
    final result = await connection.rpc.call(
      'config.set',
      params: {
        'models': {'default': selection},
      },
    );
    if (ref.mounted &&
        identical(state.asData?.value, current) &&
        result['models'] is Map) {
      state = AsyncData({...current, 'config': result});
    }
  }
}

JsonObject _map(Object? value) =>
    value is Map ? jsonObject(value) : <String, Object?>{};

/// Old hosts may publish enabled models without a default after onboarding.
/// Use one selection for settings, the picker and the first prompt. Never
/// inherit an orphaned reasoning effort when choosing a replacement model.
JsonObject effectiveModelDefault(JsonObject snapshot) {
  final models = _map(_map(snapshot['config'])['models']);
  final selection = _map(models['default']);
  final model = selection['model'];
  if (model is String && model.trim().isNotEmpty) return selection;
  for (final entry in snapshot['availableModels'] as List? ?? const []) {
    final id = entry is Map ? entry['id'] : null;
    if (id is String && id.trim().isNotEmpty) return {'model': id};
  }
  return const {};
}

JsonObject _patchMap(Object? base, Object? delta) {
  final values = {..._map(base)};
  for (final entry in _map(delta).entries) {
    if (entry.value == null) {
      values.remove(entry.key);
    } else {
      values[entry.key] = entry.value;
    }
  }
  return values;
}

final daemonSettingsProvider =
    AsyncNotifierProvider<DaemonSettings, Map<String, Object?>>(
      DaemonSettings.new,
    );
