import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../daemon/daemon_repository.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../settings/state/management_state.dart';
import '../model/hooks_models.dart';

class HooksController extends Notifier<HooksState> {
  HooksController({this.fixture});

  final HooksState? fixture;
  final _refreshQueue = ManagementRefresh();
  String? _lastSessionId;
  String? _displayedSessionId;

  ManagementClient get _remote => ManagementClient(ref, 'hooks');

  @override
  HooksState build() {
    if (fixture != null) return fixture!;
    ref.listen(daemonConnectionProvider, (_, next) {
      _refreshQueue.invalidate();
      state = const HooksState();
      unawaited(refresh(sessionId: _lastSessionId));
    });
    ref.listen(daemonEventsProvider, (_, next) {
      next.whenData((event) {
        if (event.name == 'hook.changed') {
          unawaited(refresh(sessionId: _lastSessionId));
        }
      });
    });
    Future.microtask(() => refresh(sessionId: _lastSessionId));
    return const HooksState();
  }

  Future<void> refresh({String? sessionId}) {
    if (fixture != null) return Future.value();
    if (_lastSessionId != sessionId) {
      _lastSessionId = sessionId;
      _refreshQueue.invalidate();
    }
    return _refreshQueue.run(_refresh);
  }

  Future<void> _refresh(int generation) async {
    if (!ref.mounted) return;
    final connection = ref.read(daemonConnectionProvider);
    if (connection == null) return;
    final sessionId = _lastSessionId;
    if (_displayedSessionId != sessionId) {
      _displayedSessionId = sessionId;
      state = const HooksState(loading: true);
    } else {
      state = state.copyWith(loading: true, clearError: true);
    }
    try {
      if (!_remote.supports('hook.list')) {
        state = state.copyWith(
          loading: false,
          error: DwoL10n.translate('当前 daemon 不支持 Hooks'),
        );
        return;
      }
      final repository = DaemonRepository(connection);
      final params = <String, Object?>{
        if (sessionId != null && sessionId.isNotEmpty) 'sessionId': sessionId,
      };
      final raw = await repository.object('hook.list', params);
      if (!ref.mounted ||
          ref.read(daemonConnectionProvider) != connection ||
          !_refreshQueue.isCurrent(generation)) {
        return;
      }
      state = HooksState.fromWire(raw);
    } catch (error) {
      if (ref.mounted &&
          ref.read(daemonConnectionProvider) == connection &&
          _refreshQueue.isCurrent(generation)) {
        state = state.copyWith(loading: false, error: '$error');
        _remote.fail(error);
      }
    }
  }

  Future<bool> setEnabled(String id, bool enabled) async {
    final scope = _lastSessionId;
    final ok =
        fixture != null ||
        await _remote.command('hook.set', {'id': id, 'enabled': enabled});
    if (ok && ref.mounted && scope == _lastSessionId) {
      state = state.copyWith(
        hooks: [
          for (final item in state.hooks)
            item.id == id ? item.copyWith(enabled: enabled) : item,
        ],
      );
    }
    return ok;
  }

  Future<bool> setTrusted(String path, {bool trusted = true}) async {
    if (fixture != null) {
      final nextStatus = trusted ? 'trusted' : 'untrusted';
      state = state.copyWith(
        sources: [
          for (final s in state.sources)
            s.path == path
                ? HookSourceItem(
                    scope: s.scope,
                    path: s.path,
                    exists: s.exists,
                    contentHash: s.contentHash,
                    trustStatus: nextStatus,
                    parseError: s.parseError,
                    warnings: s.warnings,
                  )
                : s,
        ],
        hooks: [
          for (final h in state.hooks)
            h.sourcePath == path ? h.copyWith(trustStatus: nextStatus) : h,
        ],
      );
      return true;
    }
    final ok = await _remote.command('hook.trust', {
      'path': path,
      'trusted': trusted,
    });
    if (ok) {
      await refresh(sessionId: _lastSessionId);
    }
    return ok;
  }

  Future<bool> openInEditor({String? path}) async {
    if (fixture != null) return true;
    if (!_remote.supports('hook.open')) {
      _remote.fail(UnsupportedError(DwoL10n.translate('仅支持在本机打开 hooks.json')));
      return false;
    }
    final ok = await _remote.command('hook.open', {
      if (path != null && path.trim().isNotEmpty) 'path': path.trim(),
    });
    if (ok) {
      // File may have been created from template on first open.
      unawaited(refresh(sessionId: _lastSessionId));
    }
    return ok;
  }
}

final hooksControllerProvider = NotifierProvider<HooksController, HooksState>(
  HooksController.new,
);
