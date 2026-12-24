part of '../shell_controller.dart';

mixin _ShellPrefsMixin on _ShellControllerBase {
  // ── 看板卡片顺序：客户端自己的偏好（`boardOrder` 落盘）────────────────

  @override
  Future<void> _loadBoardOrder() async {
    if (fixtureMode) return;
    try {
      final raw = await ref.read(storageProvider).read(StorageKeys.boardOrder);
      if (!ref.mounted) return;
      final parsed = _parseBoardOrder(raw);
      // 读盘期间用户已经拖过：以内存里刚记下的为准，磁盘只补没碰过的分区。
      _boardOrder = _boardOrderTouched
          ? <String, List<String>>{...parsed, ..._boardOrder}
          : parsed;
      if (_boardOrder.isNotEmpty) _applyBoardOrder();
    } catch (_) {
      // 读失败（或存储不可用）就按「没有排序偏好」处理。
    }
  }

  /// 启动读回后，把当前 state 里的会话顺序按偏好重排一次。
  void _applyBoardOrder() {
    if (fixtureMode || _boardOrder.isEmpty) return;
    final (ordered, changed) = _orderedProjects(state.projects);
    final work = _orderWorkSessions(state.workSessions);
    if (changed || !identical(work, state.workSessions)) {
      state = state.copyWith(projects: ordered, workSessions: work);
    }
  }

  /// 新会话按原相对顺序排在前面，已排序的会话随后。
  @override
  (List<ShellProject>, bool) _orderedProjects(List<ShellProject> projects) {
    var changed = false;
    final ordered = [
      for (final project in projects)
        project.copyWith(
          sections: [
            for (final section in project.sections)
              _orderSection(section, () => changed = true),
          ],
        ),
    ];
    return (ordered, changed);
  }

  ShellSection _orderSection(
    ShellSection section,
    void Function() markChanged,
  ) {
    final sessions = _orderTree<ShellSession>(
      section.sessions,
      section.id,
      (s) => s.id,
      (s) => s.children,
      (s, children) => s.copyWith(children: children),
    );
    if (identical(sessions, section.sessions)) return section;
    markChanged();
    return section.copyWith(sessions: sessions);
  }

  @override
  List<ShellWorkSession> _orderWorkSessions(List<ShellWorkSession> sessions) =>
      _orderTree<ShellWorkSession>(
        sessions,
        _workOrderKey,
        (s) => s.id,
        (s) => s.children,
        (s, children) => s.copyWith(children: children),
      );

  List<T> _orderTree<T>(
    List<T> nodes,
    String group,
    String Function(T) id,
    List<T> Function(T) children,
    T Function(T, List<T>) withChildren,
  ) {
    final ordered = _byPreference(nodes, _boardOrder[group], id);
    List<T>? updated;
    for (var i = 0; i < ordered.length; i++) {
      final node = ordered[i];
      final old = children(node);
      if (old.isEmpty) continue;
      final next = _orderTree(old, id(node), id, children, withChildren);
      if (!identical(next, old)) {
        updated ??= List.of(ordered);
        updated[i] = withChildren(node, next);
      }
    }
    return updated ?? ordered;
  }

  @override
  List<ShellProject> _orderProjects(List<ShellProject> projects) =>
      _byPreference(projects, _projectOrder, (p) => p.id);

  /// Keep the original list instance when the order hasn't changed.
  List<T> _byPreference<T>(
    List<T> items,
    List<String>? sequence,
    String Function(T) id,
  ) {
    if (sequence == null || sequence.isEmpty || items.length < 2) return items;
    final rank = <String, int>{};
    for (final (index, key) in sequence.indexed) {
      rank.putIfAbsent(key, () => index);
    }
    final known = <T>[];
    final unknown = <T>[];
    for (final item in items) {
      (rank.containsKey(id(item)) ? known : unknown).add(item);
    }
    known.sort((a, b) => rank[id(a)]!.compareTo(rank[id(b)]!));
    final reordered = [...unknown, ...known];
    for (var i = 0; i < items.length; i++) {
      if (!identical(reordered[i], items[i])) return reordered;
    }
    return items;
  }

  /// 记下这几个分区「当前看到」的根顺序（拖拽后用），并落盘。
  @override
  void _rememberBoardOrder(List<String> sectionIds) {
    if (fixtureMode) return;
    var dirty = false;
    for (final sectionId in sectionIds) {
      for (final project in state.projects) {
        for (final section in project.sections) {
          if (section.id != sectionId) continue;
          final ids = [for (final session in section.sessions) session.id];
          final previous = _boardOrder[sectionId];
          if (previous == null || !_sameStringList(previous, ids)) {
            _boardOrder[sectionId] = ids;
            dirty = true;
          }
        }
      }
    }
    if (dirty) {
      _boardOrderTouched = true;
      _persistBoardOrder();
    }
  }

  /// 记下一组同级会话（分区根 / 某条父会话的 children）的顺序并落盘。
  @override
  void _rememberGroupOrder(String groupId, List<String> ids) {
    if (fixtureMode) return;
    final previous = _boardOrder[groupId];
    if (previous != null && _sameStringList(previous, ids)) return;
    _boardOrder[groupId] = ids;
    _boardOrderTouched = true;
    _persistBoardOrder();
  }

  static List<String> _ids(Object? value) => value is List
      ? value.whereType<String>().where((id) => id.isNotEmpty).toList()
      : [];

  static Map<String, List<String>> _parseBoardOrder(Object? value) => {
    if (value is Map)
      for (final entry in value.entries)
        if (entry.key is String && entry.value is List)
          entry.key as String: _ids(entry.value),
  };

  int _readPrefsVersion = 0;
  final _edits = <String, int>{};

  // A full change event already carries all three fields. Older hosts may
  // only send a notification, in which case fetch the authoritative snapshot.
  @override
  Future<void> _syncRemotePrefs([Map<String, Object?>? snapshot]) async {
    if (fixtureMode || !ref.mounted) return;
    final connection = ref.read(daemonConnectionProvider);
    if (connection == null || !connection.supports('client.prefs.get')) return;
    final generation = _generation;
    final version = ++_readPrefsVersion;
    final edits = {..._edits};
    final pending = _pendingPrefs.keys.toSet();
    bool canApply(String key) =>
        !pending.contains(key) && _edits[key] == edits[key];

    try {
      final prefs =
          snapshot?['pinnedSessionIds'] is List &&
              snapshot?['projectOrder'] is List &&
              snapshot?['boardOrder'] is Map
          ? snapshot!
          : await connection.rpc.clientPrefsGet();
      // A delayed disk read must never overwrite a newer remote snapshot.
      await Future.wait([?_pinnedLoad, ?_projectOrderLoad, ?_boardOrderLoad]);
      if (version != _readPrefsVersion || !_current(generation, connection)) {
        return;
      }

      final pins = prefs['pinnedSessionIds'];
      if (pins is List && canApply('pinnedSessionIds')) {
        final next = _ids(pins);
        if (!_sameStringList(next, _pinnedSessionIds)) {
          _pinnedSessionIds = next;
          state = state.copyWith(pinnedSessionIds: List.of(next));
        }
      }
      var resetOrder = false;
      final projects = prefs['projectOrder'];
      if (projects is List && canApply('projectOrder')) {
        final next = _ids(projects);
        if (!_sameStringList(next, _projectOrder)) {
          resetOrder = next.isEmpty;
          _projectOrder = next;
          _applyProjectOrder();
        }
      }
      final boards = prefs['boardOrder'];
      if (boards is Map && canApply('boardOrder')) {
        final next = _parseBoardOrder(boards);
        resetOrder |= _boardOrder.entries.any(
          (entry) =>
              entry.value.isNotEmpty && (next[entry.key]?.isEmpty ?? true),
        );
        _boardOrder = next;
        _applyBoardOrder();
      }
      // Removing an order needs the original inventory, not the sorted UI.
      if (resetOrder && _inventory != null) {
        _signature = null;
        unawaited(refresh());
      }
    } catch (_) {
      // Older or offline hosts can keep using the disk preferences.
    }
  }

  // Serialize each preference independently. Ignore echoes while a local
  // write is outstanding and never send a queued change to a different host.
  void _persistPref(String key, Future<void>? load, Object Function() value) {
    if (fixtureMode || !ref.mounted) return;
    final connection = ref.read(daemonConnectionProvider);
    final generation = _generation;
    final revision = _edits[key] = (_edits[key] ?? 0) + 1;
    final previous = _pendingPrefs[key] ?? Future<void>.value();
    _pendingPrefs[key] = previous
        .then((_) async {
          await load;
          if (_edits[key] != revision || !_current(generation, connection)) {
            return;
          }
          final snapshot = value();
          final localKey = key == 'pinnedSessionIds'
              ? StorageKeys.pinnedSessions
              : key;
          try {
            await ref.read(storageProvider).write(localKey, snapshot);
          } catch (_) {
            // A failed cache write should not block cross-device sync.
          }
          if (connection == null ||
              !connection.supports('client.prefs.set') ||
              !_current(generation, connection)) {
            return;
          }
          try {
            await connection.rpc.clientPrefsSet({key: snapshot});
          } catch (_) {
            // Keep the local preference while offline.
          }
        })
        .whenComplete(() {
          if (_edits[key] == revision) _pendingPrefs.remove(key);
        });
  }

  void _persistBoardOrder() => _persistPref(
    StorageKeys.boardOrder,
    _boardOrderLoad,
    () => {
      for (final entry in _boardOrder.entries) entry.key: List.of(entry.value),
    },
  );

  // ── 侧栏项目顺序：客户端自己的偏好（`projectOrder` 落盘）──────────────

  @override
  Future<void> _loadProjectOrder() async {
    if (fixtureMode) return;
    try {
      final raw = await ref
          .read(storageProvider)
          .read(StorageKeys.projectOrder);
      if (!ref.mounted) return;
      final parsed = _ids(raw);
      if (_projectOrderTouched) {
        // 读盘期间用户已经拖过：以内存里刚记下的为准，磁盘只补还没见过
        // 的项目（排在前面），不能把新顺序盖回旧的。
        final seen = _projectOrder.toSet();
        _projectOrder = [
          for (final id in parsed)
            if (!seen.contains(id)) id,
          ..._projectOrder,
        ];
      } else {
        _projectOrder = parsed;
      }
      if (_projectOrder.isNotEmpty) _applyProjectOrder();
    } catch (_) {
      // 读失败（或存储不可用）就按「没有排序偏好」处理。
    }
  }

  /// 启动读回后，把当前 state 里的项目按偏好重排一次。
  void _applyProjectOrder() {
    if (fixtureMode || _projectOrder.isEmpty) return;
    final ordered = _orderProjects(state.projects);
    if (identical(ordered, state.projects)) return;
    state = state.copyWith(projects: ordered);
  }

  @override
  void _persistProjectOrder() => _persistPref(
    StorageKeys.projectOrder,
    _projectOrderLoad,
    () => List.of(_projectOrder),
  );

  // ── 置顶会话：客户端自己的偏好（`pinnedSessions` 落盘）────────────────

  /// 右键 / `⋯` 菜单里的「置顶 / 取消置顶」：本地立即生效，再排队落盘。
  void togglePinnedSession(String sessionId) {
    final next = List<String>.of(_pinnedSessionIds);
    final removed = next.remove(sessionId);
    if (!removed) next.add(sessionId);
    _pinnedSessionIds = next;
    // 读盘还没回来时记下这一笔：并进磁盘那份时，刚取消的不能被旧列表补回来。
    if (!_pinnedLoaded) {
      if (removed) {
        _pinnedPendingRemoved.add(sessionId);
      } else {
        _pinnedPendingRemoved.remove(sessionId);
      }
    }
    state = state.copyWith(pinnedSessionIds: List<String>.of(next));
    _persistPinnedSessions();
  }

  @override
  Future<void> _loadPinnedSessions() async {
    if (fixtureMode) {
      _pinnedLoaded = true;
      return;
    }
    try {
      final raw = await ref
          .read(storageProvider)
          .read(StorageKeys.pinnedSessions);
      if (!ref.mounted) return;
      final parsed = _ids(raw);
      // 读盘期间用户可能已经置顶 / 取消过：磁盘里的顺序打底，先摘掉刚取消
      // 的，再把刚置顶的接在后面。
      final merged = <String>[];
      for (final id in parsed) {
        if (_pinnedPendingRemoved.contains(id)) continue;
        merged.add(id);
      }
      for (final id in _pinnedSessionIds) {
        if (!merged.contains(id)) merged.add(id);
      }
      _pinnedSessionIds = merged;
      state = state.copyWith(
        pinnedSessionIds: List<String>.of(_pinnedSessionIds),
      );
    } catch (_) {
      // 读失败（或存储不可用）就保留内存里已有的置顶。
    } finally {
      _pinnedLoaded = true;
      _pinnedPendingRemoved.clear();
    }
  }

  @override
  void _persistPinnedSessions() => _persistPref(
    'pinnedSessionIds',
    _pinnedLoad,
    () => List.of(_pinnedSessionIds),
  );
}
