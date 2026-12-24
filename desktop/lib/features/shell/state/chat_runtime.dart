import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app_shell/client_platform.dart';
import '../../../app_shell/toast.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../daemon/native_session_store.dart';
import '../../openui/book.dart';
import '../../openui/session.dart';
import '../../settings/state/settings_controller.dart';
import '../data/chat_presenter.dart';
import '../model/chat_models.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../settings/model/settings_models.dart';
import 'chat_history_budget.dart';
import 'chat_search.dart';
import 'shell_controller.dart';

export '../../../daemon/native_session_store.dart';

class ChatRuntimeState {
  const ChatRuntimeState({
    this.sessions = const {},
    this.turnIndex = const {},
    this.spineTurns = const {},
    this.historyTurns = const {},
    this.connected = false,
    this.loading = const {},
    this.error,
  });

  final Map<String, AcpSessionView> sessions;
  final Map<String, List<ShellChatTurnIndexItem>> turnIndex;
  final Map<String, Map<String, ShellChatTurn>> spineTurns;
  final Map<String, Map<String, ShellChatTurn>> historyTurns;
  final Set<String> loading;
  final bool connected;
  final String? error;
}

/// Apply the network policy to the actual connection, including manually
/// configured WebSocket hosts and paired hosts that switch between routes.
/// This is independent of the platform's controls and layout.
bool useOnDemandChat(DaemonConnection? connection, {required bool mobile}) =>
    mobile || connection?.profile.isLocal == false;

final sessionStoreConnectorProvider =
    Provider<NativeSessionStore Function(DaemonConnection)>(
      (ref) =>
          (connection) => NativeSessionStore(connection, coalesceDeltas: true),
    );

/// Spine page size and background auto-backfill ceiling for long sessions.
const spinePageTurns = 100;
const _onDemandSpinePageTurns = 16;
const autoBackfillMaxTurns = 500;
const _spineReduceBatchSize = 25;

/// Chat transport lifetime is independent of every daemon Session lifetime.
class ChatRuntimeController extends Notifier<ChatRuntimeState> {
  bool get _onDemand =>
      useOnDemandChat(_connection, mobile: ref.read(mobileClientProvider));
  int get _pageTurns => _onDemand ? _onDemandSpinePageTurns : spinePageTurns;

  NativeSessionStore? _store;
  String? get endpointId => _store?.endpointId;
  DaemonConnection? _connection;
  StreamSubscription<AcpSessionView>? _states;
  StreamSubscription<Object>? _disconnects;
  Timer? _retry;
  Timer? _flush;
  int _epoch = 0;
  String? _host;

  /// 流式更新几十~上百条/秒，按约一帧 16ms 合并更新，
  /// 每个会话只把**最新一帧**推给 UI（见 [_flushPending]）。
  static const _streamWindow = Duration(milliseconds: 16);
  final _pending = <String, AcpSessionView>{};
  final _editingReplay = <String>{};

  final _loaded = <String>{};
  final _recent = <String>[];
  final _evictions = <String, Future<void>>{};
  static const retainedIdleSessions = 4;
  final _loads = <String, Future<void>>{};
  final _loadVersions = <String, int>{};
  final _sessionSeqs = <String, int>{};
  final _hasMoreSpine = <String, bool>{};
  final _spinePageLoads = <String, Future<void>>{};
  static const retainedHistoryTurns = ChatHistoryBudget.visibleTurnLimit;
  final _historyBudget = ChatHistoryBudget();
  final _historyViewport = <String, Set<String>>{};
  // Each pane contributes its own viewport. Scrolling a timeline must not
  // evict the turn being read in a sibling diff or conversation.
  final _paneTurns = <String, Map<String, Set<String>>>{};

  void updatePaneViewport(String tabId, String sessionId, List<String> turns) {
    final shell = ref.read(shellControllerProvider);
    if (!shell.tabs.any((t) => t.id == tabId && t.sessionId == sessionId)) {
      return;
    }
    final panes = _paneTurns.putIfAbsent(sessionId, () => {});
    panes[tabId] = turns.toSet();
    updateHistoryViewport(sessionId, _visibleTurns(shell, panes).toList());
  }

  Set<String> _visibleTurns(ShellState shell, Map<String, Set<String>> panes) =>
      {for (final group in shell.workspace.groups) ...?panes[group.selected]};
  final _detailLoads = <(String, String), Future<void>>{};
  final _indexLoads = <String>{};

  @override
  ChatRuntimeState build() {
    if (ref.read(shellControllerProvider.notifier).fixtureMode) {
      return const ChatRuntimeState();
    }
    ref.listen(daemonConnectionProvider, (_, next) {
      unawaited(_switchConnection(next));
    });
    ref.listen(shellControllerProvider, (previous, next) {
      final oldIds = previous?.subscribedIds ?? <String>{};
      final ids = next.subscribedIds..addAll(_windowOwners.values);
      final closed = oldIds.difference(ids);
      for (final id in closed) {
        _detachSession(id);
        _recent.remove(id);
        _sessionSeqs.remove(id);
        _hasMoreSpine.remove(id);
      }
      final history = state.historyTurns;
      final visibilityChanged = history.keys.any(
        (id) => previous?.isSessionVisible(id) != next.isSessionVisible(id),
      );
      if (previous?.tabs != next.tabs ||
          previous?.workspace != next.workspace) {
        final owners = {for (final t in next.tabs) t.id: t.sessionId};
        _paneTurns.removeWhere((session, panes) {
          panes.removeWhere((tab, _) => owners[tab] != session);
          _historyViewport[session] = _visibleTurns(next, panes);
          return panes.isEmpty;
        });
      }
      _historyViewport.removeWhere((id, _) => !next.isSessionVisible(id));
      if (closed.isNotEmpty) {
        state = ChatRuntimeState(
          sessions: {
            for (final entry in state.sessions.entries)
              if (ids.contains(entry.key)) entry.key: entry.value,
          },
          turnIndex: {
            for (final entry in state.turnIndex.entries)
              if (ids.contains(entry.key)) entry.key: entry.value,
          },
          spineTurns: {
            for (final entry in state.spineTurns.entries)
              if (ids.contains(entry.key)) entry.key: entry.value,
          },
          historyTurns: _historyBudget.trim(
            {
              for (final entry in state.historyTurns.entries)
                if (ids.contains(entry.key)) entry.key: entry.value,
            },
            isVisible: next.isSessionVisible,
            viewport: _historyViewport,
          ),
          loading: state.loading.intersection(ids),
          connected: state.connected,
          error: state.error,
        );
      } else if (visibilityChanged) {
        _publishHistory(
          _historyBudget.trim(
            history,
            isVisible: next.isSessionVisible,
            viewport: _historyViewport,
          ),
        );
      }
      syncChatVisibility(previous: previous);
      if (previous != null &&
          _loaded.isNotEmpty &&
          (!identical(previous.projects, next.projects) ||
              !identical(previous.workSessions, next.workSessions))) {
        _checkFinishedSessions(previous, next);
      }
    });
    ref.onDispose(() {
      _epoch++;
      _retry?.cancel();
      _flush?.cancel();
      unawaited(_states?.cancel());
      unawaited(_disconnects?.cancel());
      unawaited(_store?.dispose());
    });
    final connection = ref.read(daemonConnectionProvider);
    if (connection != null) {
      Future.microtask(() {
        if (ref.mounted &&
            _connection == null &&
            identical(ref.read(daemonConnectionProvider), connection)) {
          unawaited(_switchConnection(connection));
        }
      });
    }
    return const ChatRuntimeState();
  }

  Future<void> _switchConnection(DaemonConnection? connection) async {
    if (connection != null &&
        identical(_connection, connection) &&
        _store != null &&
        _retry?.isActive != true) {
      return;
    }
    final host = connection == null ? null : _hostIdentity(connection);
    final sameHost = host == null || _host == null || host == _host;
    final keepOnNull =
        ref.read(daemonControllerProvider).phase ==
        DaemonConnectionPhase.reconnecting;
    final keepState = connection == null ? keepOnNull : sameHost;
    if (host != null) _host = host;
    if (connection == null && !keepOnNull) _host = null;
    final epoch = ++_epoch;
    _retry?.cancel();
    _connection = connection;
    _loaded.clear();
    _evictions.clear();
    _loads.clear();
    _loadVersions.clear();
    _spinePageLoads.clear();
    _detailLoads.clear();
    _historyViewport.clear();
    _paneTurns.clear();
    _historyBudget.viewportOverBudget = false;
    _indexLoads.clear();
    if (!keepState) {
      _recent.clear();
      _sessionSeqs.clear();
      _hasMoreSpine.clear();
    }
    final store = _store;
    _store = null;
    final states = _states;
    final disconnects = _disconnects;
    _states = null;
    _disconnects = null;
    _flush?.cancel();
    _flush = null;
    _pending.clear();
    _editingReplay.clear();
    state = keepState
        ? ChatRuntimeState(
            sessions: state.sessions,
            turnIndex: state.turnIndex,
            spineTurns: state.spineTurns,
            historyTurns: state.historyTurns,
            loading: const {},
            error: connection == null ? state.error : null,
          )
        : const ChatRuntimeState();
    await states?.cancel();
    await disconnects?.cancel();
    await store?.dispose();
    if (connection == null || epoch != _epoch || !ref.mounted) return;
    _open(connection, epoch);
  }

  void _open(DaemonConnection connection, int epoch) {
    try {
      final store = ref.read(sessionStoreConnectorProvider)(connection);
      if (epoch != _epoch || !ref.mounted) {
        unawaited(store.dispose());
        return;
      }
      _store = store;
      store.onPromptRewind = (id) {
        if (ref.mounted && epoch == _epoch && !_editingReplay.contains(id)) {
          unawaited(_replayRemoteEdit(id, store));
        }
      };
      state = ChatRuntimeState(
        sessions: state.sessions,
        turnIndex: state.turnIndex,
        spineTurns: state.spineTurns,
        historyTurns: state.historyTurns,
        connected: true,
      );
      _states = store.states.listen(
        (view) {
          if (epoch != _epoch || !ref.mounted) return;
          if (!_isVisible(view.sessionId) ||
              _editingReplay.contains(view.sessionId) ||
              !store.current.containsKey(view.sessionId)) {
            return;
          }
          final previous =
              _pending[view.sessionId] ?? state.sessions[view.sessionId];
          if (view.state == 'idle' &&
              previous?.state != 'idle' &&
              _loaded.contains(view.sessionId)) {
            unawaited(_refreshTurnIndex(view.sessionId));
          }
          _pending[view.sessionId] = store.session(view.sessionId);
          _flush ??= Timer(_streamWindow, _flushPending);
        },
        onError: (Object error) => _lost(epoch, error),
        onDone: () => _lost(epoch, StateError(DwoL10n.translate('聊天连接已断开'))),
      );
      _disconnects = store.disconnects.listen((error) => _lost(epoch, error));
      syncChatVisibility();
    } catch (error) {
      if (epoch != _epoch || !ref.mounted) return;
      _lost(epoch, error);
    }
  }

  /// 把攒下来的「每个会话最新一帧」推给 UI（最多 16ms 一批）。
  void _flushPending() {
    _flush = null;
    if (!ref.mounted || _pending.isEmpty) return;
    final pending = Map<String, AcpSessionView>.of(_pending);
    _pending.clear();
    var sessions = state.sessions;
    var turnIndex = state.turnIndex;
    var changed = false;
    for (final entry in pending.entries) {
      // 会话可能在这个窗口里被回收或关掉（两者都会从 [_loaded] 移除）。
      // 这种旧帧直接丢掉：需要它时加载路径会把最新一帧补上。
      if (!_loaded.contains(entry.key)) continue;
      if (_editingReplay.contains(entry.key)) continue;
      // 刚好在这个窗口里被关掉的会话就别再塞回去了。
      if (!_isVisible(entry.key)) continue;
      final previous = sessions[entry.key];
      if (!identical(previous, entry.value)) {
        sessions = {...sessions, entry.key: entry.value};
        changed = true;
      }
      final original = turnIndex[entry.key] ?? const <ShellChatTurnIndexItem>[];
      final activeId = entry.value.activeTurnId;
      // Text chunks replace the active message but share the timeline. Avoid
      // scanning the entire turn index for every token of a long answer.
      if (activeId != null &&
          original.lastOrNull?.id == activeId &&
          previous?.activeTurnId == activeId &&
          identical(previous?.timeline, entry.value.timeline)) {
        continue;
      }
      var index = original;
      for (final message in entry.value.messages.values) {
        final meta = message.meta['dwo'];
        final id = meta is Map ? meta['turnId'] : null;
        if (message.role == 'user_message' &&
            id is String &&
            !index.any((turn) => turn.id == id)) {
          index = [
            ...index,
            ShellChatTurnIndexItem(
              id: id,
              startedAtMs: 0,
              userPreview: message.text.runes
                  .take(100)
                  .map(String.fromCharCode)
                  .join(),
            ),
          ];
          changed = true;
        }
      }
      if (activeId != null && !index.any((turn) => turn.id == activeId)) {
        index = [
          ...index,
          ShellChatTurnIndexItem(id: activeId, startedAtMs: 0),
        ];
        changed = true;
      }
      if (!identical(original, index)) {
        turnIndex = {...turnIndex, entry.key: index};
      }
    }
    if (!changed) return;
    state = ChatRuntimeState(
      connected: true,
      loading: state.loading,
      sessions: sessions,
      turnIndex: turnIndex,
      spineTurns: state.spineTurns,
      historyTurns: state.historyTurns,
    );
  }

  void _lost(int epoch, Object error) {
    if (epoch != _epoch || !ref.mounted || _retry?.isActive == true) return;
    state = ChatRuntimeState(
      sessions: state.sessions,
      turnIndex: state.turnIndex,
      spineTurns: state.spineTurns,
      historyTurns: state.historyTurns,
      error: error.toString(),
    );
    final connection = _connection;
    if (connection == null) return;
    _retry = Timer(const Duration(seconds: 2), () {
      // The daemon controller owns transport recovery. Reopening ACP on a
      // transport it already discarded only adds a second retry loop.
      if (epoch == _epoch &&
          ref.mounted &&
          identical(ref.read(daemonConnectionProvider), connection)) {
        _connection = null;
        unawaited(_switchConnection(connection));
      }
    });
  }

  static String _hostIdentity(DaemonConnection connection) {
    final profile = connection.profile;
    return '${profile.id}|${profile.pairingHostId ?? profile.endpoint ?? 'local'}';
  }

  Future<void> _loadVisible(String id) async {
    final epoch = _epoch;
    try {
      await ensureLoaded(id);
    } catch (error) {
      if (!ref.mounted || epoch != _epoch) return;
      state = ChatRuntimeState(
        sessions: state.sessions,
        turnIndex: state.turnIndex,
        spineTurns: state.spineTurns,
        historyTurns: state.historyTurns,
        connected: state.connected,
        loading: state.loading.difference({id}),
        error: error.toString(),
      );
    }
  }

  Future<void> _replayRemoteEdit(String id, NativeSessionStore store) async {
    final version = _loadVersions[id];
    final loading = _loads[id];
    if (loading != null) await loading.catchError((Object _) {});
    if (!ref.mounted ||
        !identical(_store, store) ||
        version != _loadVersions[id] ||
        !_loaded.contains(id) ||
        !_editingReplay.add(id)) {
      return;
    }
    // A replacement prompt invalidates the old answers, including hydrated
    // history. Leave the last frame on screen until a full watch replaces it.
    _pending.remove(id);
    _loaded.remove(id);
    _loadVersions[id] = (version ?? 0) + 1;
    _sessionSeqs.remove(id);
    _hasMoreSpine.remove(id);
    _spinePageLoads.remove(id);
    _detailLoads.removeWhere((key, _) => key.$1 == id);
    try {
      await _loadVisible(id);
    } finally {
      if (identical(_store, store)) _editingReplay.remove(id);
    }
  }

  // A native window keeps its own session watch without making the
  // conversation tab active or marking unseen messages as read.
  final _windowOwners = <Object, String>{};

  VoidCallback retainWindowSession(String id) {
    final token = Object();
    _windowOwners[token] = id;
    syncChatVisibility();
    return () {
      if (_windowOwners.remove(token) == null ||
          _windowOwners.containsValue(id)) {
        return;
      }
      scheduleMicrotask(() {
        if (!ref.mounted || _windowOwners.containsValue(id)) return;
        syncChatVisibility();
        if (!ref.read(shellControllerProvider).subscribedIds.contains(id) &&
            (state.sessions.containsKey(id) || state.loading.contains(id))) {
          _dropCachedSession(id);
        }
      });
    };
  }

  bool _isVisible(String id) =>
      _windowOwners.containsValue(id) ||
      (!ref.read(shellControllerProvider.notifier).mobileHomeVisible &&
          ref.read(shellControllerProvider).isSessionVisible(id));

  /// The phone keeps its active tab while showing the inbox. The desktop
  /// may have multiple visible panes and auxiliary native windows.
  void syncChatVisibility({ShellState? previous}) {
    if (!state.connected || _store == null) return;
    final shell = ref.read(shellControllerProvider);
    final visible = <String>{
      ..._windowOwners.values,
      if (!ref.read(shellControllerProvider.notifier).mobileHomeVisible)
        for (final id in shell.subscribedIds)
          if (shell.isSessionVisible(id)) id,
    };
    for (final id in {..._loaded, ..._loads.keys}.difference(visible)) {
      _detachSession(id);
    }
    for (final id in visible) {
      if (previous?.isSessionVisible(id) != true &&
          !_loaded.contains(id) &&
          !_loads.containsKey(id)) {
        unawaited(_loadVisible(id));
      }
    }
    // Keep a bounded set of previous frames for fast back navigation.
    final cached = _recent.where((id) => !visible.contains(id)).toList();
    while (cached.length > retainedIdleSessions) {
      _dropCachedSession(cached.removeAt(0));
    }
  }

  void _dropCachedSession(String id) {
    _recent.remove(id);
    _sessionSeqs.remove(id);
    _hasMoreSpine.remove(id);
    state = ChatRuntimeState(
      sessions: {...state.sessions}..remove(id),
      turnIndex: {...state.turnIndex}..remove(id),
      spineTurns: {...state.spineTurns}..remove(id),
      historyTurns: {...state.historyTurns}..remove(id),
      connected: state.connected,
      loading: {...state.loading}..remove(id),
      error: state.error,
    );
  }

  void _detachSession(String id) {
    if (!_loaded.contains(id) && !_loads.containsKey(id)) return;
    _loaded.remove(id);
    _loads.remove(id);
    _pending.remove(id);
    _loadVersions[id] = (_loadVersions[id] ?? 0) + 1;
    _historyViewport.remove(id);
    _paneTurns.remove(id);
    _spinePageLoads.remove(id);
    _detailLoads.removeWhere((key, _) => key.$1 == id);
    // Detach only the local view. Running turns and pending approval are kept.
    final closing = _store!.unwatch(id).catchError((Object _) {});
    _evictions[id] = closing;
    unawaited(
      closing.whenComplete(() {
        if (identical(_evictions[id], closing)) _evictions.remove(id);
      }),
    );
    if (state.loading.contains(id)) {
      state = ChatRuntimeState(
        sessions: state.sessions,
        turnIndex: state.turnIndex,
        spineTurns: state.spineTurns,
        historyTurns: state.historyTurns,
        connected: state.connected,
        loading: state.loading.difference({id}),
        error: state.error,
      );
    }
  }

  Future<void> ensureLoaded(String id) async {
    final eviction = _evictions[id];
    if (eviction != null) await eviction;
    if (!ref.mounted || !_isVisible(id)) return;
    _recent
      ..remove(id)
      ..add(id);
    if (_connection == null) {
      final connection = ref.read(daemonConnectionProvider);
      if (connection != null) await _switchConnection(connection);
    }
    if (!ref.mounted || !_isVisible(id) || _loaded.contains(id)) return;
    final pending = _loads[id];
    if (pending != null) return pending;
    final loading = _load(id);
    _loads[id] = loading;
    try {
      await loading;
    } finally {
      if (identical(_loads[id], loading)) _loads.remove(id);
    }
  }

  Future<void> _load(String id) async {
    final loadVersion = _loadVersions[id] ?? 0;
    if (!ref.mounted || loadVersion != (_loadVersions[id] ?? 0)) return;
    final store = _store;
    final connection = _connection;
    final epoch = _epoch;
    if (store == null || connection == null || !state.connected) {
      throw StateError(DwoL10n.translate('聊天通道尚未连接'));
    }
    state = ChatRuntimeState(
      sessions: state.sessions,
      turnIndex: state.turnIndex,
      spineTurns: state.spineTurns,
      historyTurns: state.historyTurns,
      connected: true,
      loading: {...state.loading, id},
    );
    final prevSession = state.sessions[id];
    final prevSeq = _sessionSeqs[id];
    final prevSpine = state.spineTurns[id];
    final lastCompletedTurnId = _lastCompletedSpineTurnId(id);
    try {
      // Single atomic RPC: returns turns + spine + transcript + active_step +
      // terminal_views + pending_permission + usage + phase AND starts live
      // `session.event` streaming on this connection.
      // Old daemons also use sinceSeq to filter every future live frame.
      // A subsequent edit may rewind *below* it. Use the turn cursor for
      // incremental history, and validate the snapshot locally instead.
      var view = await store.watch(
        id,
        turns: 3,
        spineLimit: _pageTurns,
        afterTurnId: prevSession != null && prevSeq != null
            ? lastCompletedTurnId
            : null,
      );
      if (epoch != _epoch ||
          !ref.mounted ||
          loadVersion != (_loadVersions[id] ?? 0)) {
        return;
      }
      var canResumeIncremental =
          prevSession != null && prevSeq != null && view['spine_reset'] != true;
      if (prevSession != null &&
          prevSeq != null &&
          canResumeIncremental &&
          _transcriptReplaced(prevSession, store.session(id), prevSeq, view)) {
        canResumeIncremental = false;
        if (lastCompletedTurnId != null) {
          view = await store.watch(id, turns: 3, spineLimit: _pageTurns);
          if (!ref.mounted ||
              epoch != _epoch ||
              loadVersion != (_loadVersions[id] ?? 0)) {
            return;
          }
        }
      }
      final parsedSpine = await _readSpineTurnsChunked(
        view['spine'],
        previous: canResumeIncremental ? prevSpine : null,
      );
      if (epoch != _epoch ||
          !ref.mounted ||
          loadVersion != (_loadVersions[id] ?? 0)) {
        return;
      }
      final nextSpine = canResumeIncremental
          ? <String, ShellChatTurn>{...?prevSpine, ...parsedSpine}
          : parsedSpine;
      final preservedHistory = canResumeIncremental
          ? <String, ShellChatTurn>{
              for (final entry
                  in (state.historyTurns[id] ?? const <String, ShellChatTurn>{})
                      .entries)
                if (entry.value.completed) entry.key: entry.value,
            }
          : const <String, ShellChatTurn>{};
      final responseSeq = (view['seq'] as num?)?.toInt();
      if (responseSeq != null) {
        _sessionSeqs[id] = responseSeq;
      }
      if (canResumeIncremental) {
        _hasMoreSpine[id] =
            _hasMoreSpine[id] ?? (view['has_more_spine'] == true);
      } else {
        _hasMoreSpine[id] = view['has_more_spine'] == true;
      }
      _loaded.add(id);
      state = ChatRuntimeState(
        sessions: {...state.sessions, id: store.session(id)},
        turnIndex: {...state.turnIndex, id: _readTurnIndex(view['turns'])},
        spineTurns: {
          ...state.spineTurns,
          id: nextSpine.isEmpty
              ? const <String, ShellChatTurn>{}
              : Map.unmodifiable(nextSpine),
        },
        historyTurns: {
          ...state.historyTurns,
          id: preservedHistory.isEmpty
              ? const <String, ShellChatTurn>{}
              : Map.unmodifiable(preservedHistory),
        },
        connected: true,
        loading: state.loading.difference({id}),
      );
      if (!_onDemand &&
          _hasMoreSpine[id] == true &&
          nextSpine.length < autoBackfillMaxTurns) {
        unawaited(_backfillSpinePages(id));
      }
    } catch (_) {
      if (ref.mounted &&
          epoch == _epoch &&
          loadVersion == (_loadVersions[id] ?? 0)) {
        state = ChatRuntimeState(
          sessions: state.sessions,
          turnIndex: state.turnIndex,
          spineTurns: state.spineTurns,
          historyTurns: state.historyTurns,
          connected: state.connected,
          loading: state.loading.difference({id}),
          error: state.error,
        );
      }
      rethrow;
    }
  }

  Future<void> send(
    String id,
    String text, {
    List<Map<String, Object?>>? blocks,
  }) async {
    final connection = ref.read(daemonConnectionProvider);
    if (connection == null) {
      throw StateError(DwoL10n.translate('聊天通道尚未连接'));
    }
    if (_connection == null) await _switchConnection(connection);
    if (!ref.mounted || !identical(connection, _connection) || _store == null) {
      throw StateError(DwoL10n.translate('连接已切换，请重新发送'));
    }
    final store = _store!;
    final version = _loadVersions[id];
    // The daemon accepts a prompt independently of the transcript subscription.
    // A remote history replay must not delay sending. Local slash commands
    // may read the current turn or mutate the reducer, so keep those ordered.
    final parallel = _onDemand && !text.trimLeft().startsWith('/');
    if (!parallel) {
      await ensureLoaded(id);
      if (!ref.mounted || !identical(store, _store)) {
        throw StateError(DwoL10n.translate('连接已切换，请重新发送'));
      }
    }
    // Running sessions accept another prompt directly: never pre-cancel.
    // Put the prompt on the wire first. A cold watch can return a large frame.
    Future<Map<String, Object?>> transmit(String suffix) {
      if (!ref.mounted ||
          !identical(store, _store) ||
          !identical(connection, ref.read(daemonConnectionProvider))) {
        throw StateError(DwoL10n.translate('连接已切换，请重新发送'));
      }
      return store.prompt(
        id,
        text + suffix,
        blocks: blocks == null || suffix.isEmpty
            ? blocks
            : [
                ...blocks,
                {'type': 'text', 'text': suffix},
              ],
      );
    }

    final submission =
        text.trimLeft().startsWith('/') || text.startsWith(uiMessagePrefix)
        ? transmit('')
        : ref.read(openUiBookProvider(id)).withChanges(transmit);
    if (parallel && !_loaded.contains(id) && !_loads.containsKey(id)) {
      unawaited(_loadVisible(id));
    }
    final receipt = await submission;
    final messageId = receipt['messageId'];
    if (parallel &&
        messageId is String &&
        messageId.isNotEmpty &&
        store.current[id]?.messages.containsKey(messageId) != true) {
      unawaited(_checkPromptEcho(id, messageId, store, version));
    }
  }

  Future<void> _checkPromptEcho(
    String id,
    String messageId,
    NativeSessionStore store,
    int? version,
  ) async {
    // An RPC reply and its session.event may arrive in either order. Allow
    // the live echo or an in-flight snapshot to win before repairing the watch.
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (!ref.mounted || !identical(store, _store)) return;
    final loading = _loads[id];
    if (loading != null) await loading.catchError((Object _) {});
    if (!ref.mounted ||
        !identical(store, _store) ||
        version != _loadVersions[id] ||
        store.current[id]?.messages.containsKey(messageId) == true) {
      return;
    }
    // Acknowledged by the host: refresh the affected view once, never resend.
    await _resyncSession(id);
  }

  // Inventory changes and session.event arrive independently. If a remote
  // turn finished while the app was suspended, its final frame may be absent
  // even though the socket survived. Repair only a conflicting live watch.
  void _checkFinishedSessions(ShellState previous, ShellState next) {
    final store = _store;
    if (store == null || !state.connected) return;
    for (final id in _loaded) {
      final view = store.session(id);
      if (!view.isRunning) continue;
      final row = next.sessionById(id);
      if (row == null || row.running || row.waitingPermission) continue;
      final old = previous.sessionById(id);
      if (old?.running != true && old?.finishedAtMs == row.finishedAtMs) {
        continue;
      }
      final version = _loadVersions[id];
      final turn = view.activeTurnId;
      unawaited(
        Future<void>.delayed(_streamWindow, () async {
          if (!ref.mounted ||
              !identical(store, _store) ||
              !state.connected ||
              !_loaded.contains(id) ||
              version != _loadVersions[id]) {
            return;
          }
          final latest = store.session(id);
          if (!latest.isRunning || latest.activeTurnId != turn) return;
          await _resyncSession(id);
        }),
      );
    }
  }

  Future<void> _resyncSession(String id) async {
    if (!state.connected ||
        _loads.containsKey(id) ||
        _editingReplay.contains(id) ||
        !_isVisible(id)) {
      return;
    }
    _loaded.remove(id);
    _pending.remove(id);
    _loadVersions[id] = (_loadVersions[id] ?? 0) + 1;
    await _loadVisible(id);
  }

  Future<void> edit(
    String id, {
    required String turnId,
    required String messageId,
    required String text,
    required List<Map<String, Object?>> blocks,
    required bool confirmRewind,
  }) async {
    final connection = _connection;
    final store = _store;
    if (connection == null || store == null) {
      throw StateError(DwoL10n.translate('聊天通道尚未连接'));
    }
    await ensureLoaded(id);
    _pending.remove(id);
    _editingReplay.add(id);
    try {
      await connection.rpc.sessionPromptEdit(
        sessionId: id,
        turnId: turnId,
        messageId: messageId,
        message: blocks,
        confirmRewind: confirmRewind,
      );
      final epoch = _epoch;
      final version = (_loadVersions[id] ?? 0) + 1;
      _loadVersions[id] = version;
      _sessionSeqs.remove(id);
      _hasMoreSpine.remove(id);
      _spinePageLoads.remove(id);
      _detailLoads.removeWhere((key, _) => key.$1 == id);
      bool isCurrent() =>
          ref.mounted &&
          epoch == _epoch &&
          version == (_loadVersions[id] ?? 0) &&
          _loaded.contains(id);
      // Detach first so stale pre-rewind live events are isolated and a tab
      // close during rewind never restarts a watch.
      await store.unwatch(id);
      if (!isCurrent()) return;
      final view = await store.watch(id, turns: 3, spineLimit: _pageTurns);
      if (!isCurrent()) return;
      final parsedSpine = await _readSpineTurnsChunked(view['spine']);
      if (!isCurrent()) return;
      final editedSeq = (view['seq'] as num?)?.toInt();
      if (editedSeq != null) _sessionSeqs[id] = editedSeq;
      _hasMoreSpine[id] = view['has_more_spine'] == true;
      _pending.remove(id);
      state = ChatRuntimeState(
        sessions: {...state.sessions, id: store.session(id)},
        turnIndex: {...state.turnIndex, id: _readTurnIndex(view['turns'])},
        spineTurns: {...state.spineTurns, id: parsedSpine},
        historyTurns: {...state.historyTurns, id: const {}},
        connected: state.connected,
        loading: state.loading.difference({id}),
        error: state.error,
      );
      if (!_onDemand &&
          _hasMoreSpine[id] == true &&
          parsedSpine.length < autoBackfillMaxTurns) {
        unawaited(_backfillSpinePages(id));
      }
    } finally {
      _editingReplay.remove(id);
    }
  }

  Future<String?> forkAt(String id, String turnId, {String? messageId}) async {
    final connection = _connection;
    if (connection == null) {
      throw StateError(DwoL10n.translate('聊天通道尚未连接'));
    }
    final result = await connection.rpc.sessionFork(
      id,
      turnId: messageId == null ? turnId : null,
      messageId: messageId,
    );
    final forked = result['sessionId'];
    return forked is String ? forked : null;
  }

  String? _lastCompletedSpineTurnId(String id) {
    final order = state.turnIndex[id];
    final spine = state.spineTurns[id];
    if (order == null || order.isEmpty || spine == null || spine.isEmpty) {
      return null;
    }
    for (var i = order.length - 1; i >= 0; i--) {
      final turnId = order[i].id;
      if (spine[turnId]?.completed == true) return turnId;
    }
    return null;
  }

  String? _earliestSpineTurnId(String id) {
    final order = state.turnIndex[id];
    final spine = state.spineTurns[id];
    if (order == null || order.isEmpty || spine == null || spine.isEmpty) {
      return null;
    }
    for (final item in order) {
      if (spine.containsKey(item.id)) return item.id;
    }
    return null;
  }

  Future<void> _refreshTurnIndex(String id) async {
    if (!_indexLoads.add(id)) return;
    final connection = _connection;
    final epoch = _epoch;
    final version = _loadVersions[id] ?? 0;
    try {
      final afterTurnId = _lastCompletedSpineTurnId(id);
      final result = await connection?.rpc.sessionTurnList(
        id,
        turns: 0,
        spineLimit: _pageTurns,
        afterTurnId: afterTurnId,
        sinceSeq: _sessionSeqs[id],
      );
      if (!ref.mounted ||
          epoch != _epoch ||
          version != (_loadVersions[id] ?? 0) ||
          !_loaded.contains(id) ||
          result == null) {
        return;
      }
      final prevSpine = state.spineTurns[id];
      final reset = result['spine_reset'] == true;
      final delta = await _readSpineTurnsChunked(
        result['spine'],
        previous: reset ? null : prevSpine,
      );
      if (!ref.mounted ||
          epoch != _epoch ||
          version != (_loadVersions[id] ?? 0) ||
          !_loaded.contains(id)) {
        return;
      }
      final nextSeq = (result['seq'] as num?)?.toInt();
      if (nextSeq != null) _sessionSeqs[id] = nextSeq;
      if (reset) {
        _hasMoreSpine[id] = result['has_more_spine'] == true;
      }
      final merged = reset
          ? delta
          : <String, ShellChatTurn>{...?prevSpine, ...delta};
      state = ChatRuntimeState(
        sessions: state.sessions,
        turnIndex: {...state.turnIndex, id: _readTurnIndex(result['turns'])},
        spineTurns: {
          ...state.spineTurns,
          id: merged.isEmpty
              ? const <String, ShellChatTurn>{}
              : Map.unmodifiable(merged),
        },
        historyTurns: state.historyTurns,
        connected: state.connected,
        loading: state.loading,
        error: state.error,
      );
    } catch (error) {
      // The existing view remains usable; a reconnect reloads the index.
    } finally {
      if (epoch == _epoch) _indexLoads.remove(id);
    }
  }

  /// Remote sessions fetch another page as the viewport nears unloaded turns.
  /// Local desktop sessions can also call this from their background backfill.
  Future<void> loadOlderSpinePage(String sessionId) async {
    if (!_loaded.contains(sessionId) ||
        _editingReplay.contains(sessionId) ||
        _hasMoreSpine[sessionId] != true) {
      return;
    }
    final inflight = _spinePageLoads[sessionId];
    if (inflight != null) return inflight;
    final future = _fetchOlderSpinePage(sessionId);
    _spinePageLoads[sessionId] = future;
    try {
      await future;
    } finally {
      if (identical(_spinePageLoads[sessionId], future)) {
        _spinePageLoads.remove(sessionId);
      }
    }
  }

  Future<void> _fetchOlderSpinePage(String sessionId) async {
    final connection = _connection;
    if (connection == null ||
        !state.connected ||
        !_loaded.contains(sessionId)) {
      return;
    }
    final beforeTurnId = _earliestSpineTurnId(sessionId);
    if (beforeTurnId == null) {
      _hasMoreSpine[sessionId] = false;
      return;
    }
    final epoch = _epoch;
    final version = _loadVersions[sessionId] ?? 0;
    final page = await connection.rpc.sessionTurnSpine(
      sessionId,
      beforeTurnId: beforeTurnId,
      limit: _pageTurns,
    );
    if (!ref.mounted ||
        epoch != _epoch ||
        version != (_loadVersions[sessionId] ?? 0) ||
        !_loaded.contains(sessionId) ||
        _editingReplay.contains(sessionId)) {
      return;
    }
    final older = await _readSpineTurnsChunked(
      page['spine'],
      previous: state.spineTurns[sessionId],
    );
    if (!ref.mounted ||
        epoch != _epoch ||
        version != (_loadVersions[sessionId] ?? 0) ||
        !_loaded.contains(sessionId) ||
        _editingReplay.contains(sessionId)) {
      return;
    }
    _hasMoreSpine[sessionId] = page['hasMore'] == true && older.isNotEmpty;
    if (older.isEmpty) return;
    final merged = <String, ShellChatTurn>{
      ...older,
      ...?state.spineTurns[sessionId],
    };
    state = ChatRuntimeState(
      sessions: state.sessions,
      turnIndex: state.turnIndex,
      spineTurns: {...state.spineTurns, sessionId: Map.unmodifiable(merged)},
      historyTurns: state.historyTurns,
      connected: state.connected,
      loading: state.loading,
      error: state.error,
    );
  }

  Future<void> _backfillSpinePages(String sessionId) async {
    final epoch = _epoch;
    final version = _loadVersions[sessionId] ?? 0;
    while (ref.mounted &&
        epoch == _epoch &&
        version == (_loadVersions[sessionId] ?? 0) &&
        _loaded.contains(sessionId) &&
        !_editingReplay.contains(sessionId) &&
        _hasMoreSpine[sessionId] == true &&
        (state.spineTurns[sessionId]?.length ?? 0) < autoBackfillMaxTurns) {
      await Future<void>.delayed(Duration.zero);
      if (!ref.mounted ||
          epoch != _epoch ||
          version != (_loadVersions[sessionId] ?? 0) ||
          !_loaded.contains(sessionId)) {
        return;
      }
      try {
        await loadOlderSpinePage(sessionId);
      } catch (_) {
        return;
      }
    }
  }

  void updateHistoryViewport(String sessionId, List<String> visible) {
    if (!ref.read(shellControllerProvider).isSessionVisible(sessionId)) return;
    final ids = visible.toSet();
    if (setEquals(_historyViewport[sessionId], ids)) return;
    _historyViewport[sessionId] = ids;
    if (_historyBudget.viewportOverBudget) {
      _publishHistory(
        _historyBudget.trim(
          state.historyTurns,
          isVisible: ref.read(shellControllerProvider).isSessionVisible,
          viewport: _historyViewport,
        ),
      );
    }
  }

  void _publishHistory(HistoryTurns history) {
    if (identical(state.historyTurns, history)) return;
    state = ChatRuntimeState(
      sessions: state.sessions,
      turnIndex: state.turnIndex,
      spineTurns: state.spineTurns,
      historyTurns: history,
      connected: state.connected,
      loading: state.loading,
      error: state.error,
    );
  }

  /// Hydrates full detail (`radius: 0`) for one clicked historical turn (plus
  /// any absorbed continuation sub-turns) without scanning neighboring turns.
  Future<void> hydrateTurnDetail(
    String sessionId,
    String turnId, {
    List<String> extraTurnIds = const [],
  }) async {
    if (!_loaded.contains(sessionId) || _editingReplay.contains(sessionId)) {
      return;
    }
    final ids = <String>[
      turnId,
      for (final extra in extraTurnIds)
        if (extra.isNotEmpty && extra != turnId) extra,
    ];
    await Future.wait([
      for (final id in ids) _hydrateSingleTurnDetail(sessionId, id),
    ]);
  }

  Future<void> _hydrateSingleTurnDetail(String sessionId, String turnId) async {
    final existing = state.historyTurns[sessionId]?[turnId];
    if (existing != null && existing.completed && existing.detailLoaded) {
      return;
    }
    final key = (sessionId, turnId);
    final inflight = _detailLoads[key];
    if (inflight != null) return inflight;
    final future = _fetchSingleTurnDetail(sessionId, turnId);
    _detailLoads[key] = future;
    try {
      await future;
    } finally {
      if (identical(_detailLoads[key], future)) {
        _detailLoads.remove(key);
      }
    }
  }

  Future<void> _fetchSingleTurnDetail(String sessionId, String turnId) async {
    final connection = _connection;
    if (connection == null ||
        !state.connected ||
        !_loaded.contains(sessionId)) {
      return;
    }
    final epoch = _epoch;
    final loadVersion = _loadVersions[sessionId] ?? 0;
    final result = await connection.rpc.sessionTurnHistory(
      sessionId,
      turnId,
      radius: 0,
    );
    if (!ref.mounted ||
        epoch != _epoch ||
        loadVersion != (_loadVersions[sessionId] ?? 0) ||
        !_loaded.contains(sessionId) ||
        _editingReplay.contains(sessionId)) {
      return;
    }
    if (result is! List || result.isEmpty) return;
    final events = <Object?>[
      for (final raw in result.whereType<Map>())
        if (raw['payload'] case {'turn_id': final String id} when id == turnId)
          raw,
    ];
    if (events.isEmpty) return;
    final hydrated = presentTranscriptTurn(
      turnId: turnId,
      events: events,
      detailLoaded: true,
    );
    if (hydrated == null) return;
    final weight = ChatHistoryBudget.estimate(events);
    _historyBudget.record(hydrated, weight);
    final shell = ref.read(shellControllerProvider);
    final protected = {
      ...?_historyViewport[sessionId],
      if (shell.isSessionVisible(sessionId)) turnId,
    };
    final history = <String, ShellChatTurn>{...?state.historyTurns[sessionId]}
      ..remove(turnId);
    history[turnId] = hydrated;
    final histories = {...state.historyTurns}
      ..remove(sessionId)
      ..[sessionId] = Map.unmodifiable(history);
    _publishHistory(
      _historyBudget.trim(
        histories,
        isVisible: shell.isSessionVisible,
        viewport: {..._historyViewport, sessionId: protected},
      ),
    );
  }

  Future<ChatSessionSearchResult> searchSession(
    String sessionId,
    ChatSearchQuery query,
  ) async {
    final connection = _connection;
    if (connection == null || !state.connected || query.text.isEmpty) {
      return ChatSessionSearchResult.empty;
    }
    final raw = await connection.rpc.sessionTurnSearch(
      sessionId,
      query: query.text,
      matchCase: query.matchCase,
      wholeWord: query.wholeWord,
      useRegex: query.useRegex,
    );
    final counts = <String, int>{};
    if (raw['turns'] case final List turns) {
      for (final entry in turns.whereType<Map>()) {
        final turnId = entry['turnId'];
        final count = entry['matchCount'];
        if (turnId is String && count is num && count > 0) {
          counts[turnId] = count.toInt();
        }
      }
    }
    return ChatSessionSearchResult(
      invalidRegex: raw['invalidRegex'] == true,
      truncated: raw['truncated'] == true,
      totalMatches: (raw['totalMatches'] as num?)?.toInt() ?? 0,
      turnMatchCounts: Map.unmodifiable(counts),
    );
  }

  void cancel(String id) {
    if (!state.connected || !_loaded.contains(id) || _store == null) {
      ref
          .read(toastProvider.notifier)
          .show(DwoL10n.translate('请等待聊天连接恢复'), isError: true);
      return;
    }
    unawaited(
      _store!.cancel(id).catchError((Object error) {
        if (ref.mounted) {
          ref
              .read(toastProvider.notifier)
              .show(error.toString(), isError: true);
        }
      }),
    );
  }

  Future<void> compact(String id) async {
    final connection = _connection;
    final epoch = _epoch;
    try {
      await ensureLoaded(id);
      if (!identical(connection, _connection) || _store == null) {
        throw StateError(DwoL10n.translate('连接已切换，请重试'));
      }
      await _store!.compact(id);
    } catch (error) {
      if (!ref.mounted ||
          ref.read(daemonConnectionProvider) != connection ||
          epoch != _epoch) {
        return;
      }
      ref.read(toastProvider.notifier).show(error.toString(), isError: true);
    }
  }

  void dismissStatuses(String sessionId) {
    _store?.dismissStatuses(sessionId);
  }

  Future<void> resume(String id) async {
    final connection = _connection;
    final epoch = _epoch;
    try {
      await ensureLoaded(id);
      if (!identical(connection, _connection) || _store == null) {
        throw StateError(DwoL10n.translate('连接已切换，请重试'));
      }
      await _store!.resume(id);
    } catch (error) {
      if (!ref.mounted ||
          ref.read(daemonConnectionProvider) != connection ||
          epoch != _epoch) {
        return;
      }
      ref.read(toastProvider.notifier).show(error.toString(), isError: true);
    }
  }

  Future<void> permission(AcpPermission permission, bool allow) async {
    if (!state.connected || _store == null) {
      throw StateError(DwoL10n.translate('聊天连接已断开'));
    }
    await _store!.respondPermission(permission, allow: allow);
  }

  Future<void> questionnaire(
    AcpQuestionnaire request, {
    List<String>? answers,
  }) async {
    if (!state.connected || _store == null) {
      throw StateError(DwoL10n.translate('聊天连接已断开'));
    }
    await _store!.respondQuestionnaire(request, answers: answers);
  }
}

final chatRuntimeProvider =
    NotifierProvider<ChatRuntimeController, ChatRuntimeState>(
      ChatRuntimeController.new,
    );

/// 按会话 id 取 ACP 视图。分屏后每个窗格读自己的这条，不再共用“当前会话”。
final acpSessionProvider = Provider.autoDispose.family<AcpSessionView?, String>(
  (ref, sessionId) => ref.watch(
    chatRuntimeProvider.select((runtime) => runtime.sessions[sessionId]),
  ),
);

final activeAcpSessionProvider = Provider<AcpSessionView?>((ref) {
  final id = ref.watch(
    shellControllerProvider.select((s) => s.activeTab?.sessionId),
  );
  return id == null ? null : ref.watch(acpSessionProvider(id));
});

@immutable
class NextInputSuggestion {
  const NextInputSuggestion({required this.turnId, required this.text});

  final String turnId;
  final String text;
}

final nextInputSuggestionsProvider =
    NotifierProvider<
      NextInputSuggestionsController,
      Map<String, NextInputSuggestion>
    >(NextInputSuggestionsController.new);

class NextInputSuggestionsController
    extends Notifier<Map<String, NextInputSuggestion>> {
  final _versions = <String, int>{};
  final _requestedTurns = <String, String>{};

  @override
  Map<String, NextInputSuggestion> build() {
    ref.listen(daemonConnectionProvider, (_, _) {
      for (final id in _versions.keys.toList()) {
        _versions[id] = (_versions[id] ?? 0) + 1;
      }
      _requestedTurns.clear();
      state = const {};
    });
    return const {};
  }

  void clear(String sessionId) {
    _versions[sessionId] = (_versions[sessionId] ?? 0) + 1;
    _requestedTurns.remove(sessionId);
    if (!state.containsKey(sessionId)) return;
    state = Map.of(state)..remove(sessionId);
  }

  void predictOnce(String sessionId, String turnId) {
    if (_requestedTurns[sessionId] == turnId ||
        state[sessionId]?.turnId == turnId) {
      return;
    }
    _requestedTurns[sessionId] = turnId;
    unawaited(predict(sessionId, turnId));
  }

  Future<void> predict(String sessionId, String turnId) async {
    final version = (_versions[sessionId] ?? 0) + 1;
    _versions[sessionId] = version;
    state = Map.of(state)..remove(sessionId);

    final connection = ref.read(daemonConnectionProvider);
    if (connection == null || !connection.supports('session.prompt.suggest')) {
      return;
    }

    late final SettingsSnapshot settings;
    try {
      settings = await ref.read(settingsControllerProvider.future);
    } catch (_) {
      return;
    }
    if (!_isCurrent(sessionId, version, connection) ||
        !settings.inputPredictionEnabled) {
      return;
    }

    final shell = ref.read(shellControllerProvider);
    final tab = shell.tabs
        .where((tab) => tab.sessionId == sessionId)
        .firstOrNull;
    final sessionModel = tab == null
        ? null
        : ref.read(shellControllerProvider.notifier).configForTab(tab);
    final model = settings.inputPredictionModel.isNotEmpty
        ? settings.inputPredictionModel
        : sessionModel?.model ?? '';
    final reasoning = settings.inputPredictionModel.isNotEmpty
        ? settings.inputPredictionReasoning
        : sessionModel?.reasoning.name ?? '';
    if (model.isEmpty) return;

    try {
      final result = await connection.rpc
          .sessionPromptSuggest(
            sessionId: sessionId,
            expectedTurnId: turnId,
            model: model,
            reasoning: reasoning,
          )
          .timeout(const Duration(seconds: 25));
      if (!_isCurrent(sessionId, version, connection)) return;
      final session = ref.read(acpSessionProvider(sessionId));
      final suggestion = result['suggestion'];
      if (result['turnId'] != turnId ||
          session?.state != 'idle' ||
          session?.stopReason != 'end_turn' ||
          suggestion is! String ||
          suggestion.trim().isEmpty) {
        return;
      }
      state = {
        ...state,
        sessionId: NextInputSuggestion(turnId: turnId, text: suggestion.trim()),
      };
    } catch (_) {
      // Predictions are optional; model or transport errors should not interrupt chat.
    }
  }

  bool _isCurrent(String sessionId, int version, DaemonConnection connection) =>
      ref.mounted &&
      _versions[sessionId] == version &&
      identical(ref.read(daemonConnectionProvider), connection);
}

// An offline edit can already have generated enough events to pass the old
// sequence. Compare overlapping transcript turns, including a replaced answer
// after the same prompt was submitted again with identical text.
bool _transcriptReplaced(
  AcpSessionView previous,
  AcpSessionView current,
  int previousSeq,
  Map<String, Object?> view,
) {
  final seq = (view['seq'] as num?)?.toInt();
  if (seq != null && seq < previousSeq) return true;
  final overlapping = <String>{};
  for (final message in current.messages.values) {
    if (message.role != 'user_message') continue;
    final old = previous.messages[message.id];
    if (old == null) continue;
    if (old.text != message.text) return true;
    if (message.meta['dwo'] case {'turnId': final String id}) {
      overlapping.add(id);
    }
  }
  for (final message in previous.messages.values) {
    if (message.role != 'agent_message' && message.role != 'user_message') {
      continue;
    }
    if (message.meta['dwo'] case {'turnId': final String id}) {
      if (overlapping.contains(id) &&
          !current.messages.containsKey(message.id)) {
        return true;
      }
    }
  }
  return false;
}

List<ShellChatTurnIndexItem> _readTurnIndex(Object? value) {
  if (value is! List) return const [];
  // Order comes from the daemon (ordinal ascending); the client appends live
  // turns at the tail and never re-sorts, so a turn keeps the slot it was
  // stitched into when the transcript and the broadcast window were merged.
  return [
    for (final raw in value.whereType<Map>())
      if (raw['turnId'] is String)
        ShellChatTurnIndexItem(
          id: raw['turnId'] as String,
          startedAtMs: (raw['startedAtMs'] as num?)?.toInt() ?? 0,
          userPreview: raw['userPreview'] as String?,
          answerPreview: raw['answerPreview'] as String?,
        ),
  ];
}

Future<Map<String, ShellChatTurn>> _readSpineTurnsChunked(
  Object? value, {
  Map<String, ShellChatTurn>? previous,
}) async {
  if (value is! List || value.isEmpty) return const {};
  final byTurn = <String, List<Object?>>{};
  for (final raw in value.whereType<Map>()) {
    if (raw['payload'] case {'turn_id': final String id}) {
      (byTurn[id] ??= []).add(raw);
    }
  }
  if (byTurn.isEmpty) return const {};
  final result = <String, ShellChatTurn>{};
  var reducedInBatch = 0;
  for (final entry in byTurn.entries) {
    final existing = previous?[entry.key];
    if (existing != null && existing.completed) {
      result[entry.key] = existing;
      continue;
    }
    if (reducedInBatch >= _spineReduceBatchSize) {
      reducedInBatch = 0;
      await Future<void>.delayed(Duration.zero);
    }
    final presented = presentTranscriptTurn(
      turnId: entry.key,
      events: entry.value,
      detailLoaded: false,
    );
    reducedInBatch++;
    if (presented != null) {
      result[entry.key] = presented;
    }
  }
  return result.isEmpty ? const {} : Map.unmodifiable(result);
}

final activeSessionRunningProvider = Provider<bool>((ref) {
  return ref.watch(activeAcpSessionProvider)?.isRunning ?? false;
});

bool sessionCompacting(AcpSessionView? session) =>
    session?.isCompacting ?? false;

/// 这一轮是**被停下来的**（用户按了停止 / `/cancel`）：会话回到 `idle`，
/// 但 daemon 报的停因是 `cancelled` —— 跟跑完的 `end_turn` 区分开，
/// 输入条那颗动作键据此从「停止」翻成「继续」。
///
/// 只在**这一次连接里**记得：重新加载会话（换 Tab 被回收后再进来、重启应用）
/// 时重放那帧 idle 不带停因，按钮就回到普通的「发送」。
final activeSessionStoppedProvider = Provider<bool>((ref) {
  final session = ref.watch(activeAcpSessionProvider);
  return session?.state == 'idle' && session?.stopReason == 'cancelled';
});

final activeSlashCommandsProvider = Provider<List<Map<String, Object?>>>(
  (ref) => (ref.watch(activeAcpSessionProvider)?.commands ?? const [])
      .whereType<Map>()
      .map((value) => Map<String, Object?>.from(value))
      .toList(),
);

/// `/status` is a transient UI snapshot, not conversation prose. The newest
/// status notification for this pane drives the dismissible status strip.
final activeSessionStatusProvider = Provider.autoDispose<AcpSystemEvent?>((
  ref,
) {
  final session = ref.watch(activeAcpSessionProvider);
  return session == null ? null : latestSessionStatusEvent(session);
}, dependencies: [activeAcpSessionProvider]);

final activeSessionStatusIdProvider = Provider.autoDispose<String?>((ref) {
  return ref.watch(activeSessionStatusProvider)?.id;
}, dependencies: [activeSessionStatusProvider]);

/// The active session's workspace, from the shell inventory. This is the
/// fallback when an older daemon's `/status` event has no structured snapshot.
final activeSessionCwdProvider = Provider<String?>((ref) {
  final id = ref.watch(
    shellControllerProvider.select((s) => s.activeTab?.sessionId),
  );
  if (id == null) return null;
  ref.watch(
    shellControllerProvider.select((s) => (s.projects, s.workSessions)),
  );
  return ref.read(shellControllerProvider.notifier).cwdForSession(id);
});
