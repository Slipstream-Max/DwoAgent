part of '../shell_controller.dart';

mixin _ShellInventoryMixin on _ShellControllerBase {
  /// Session summaries from the current computer, without loading a transcript.
  Iterable<ProjectSession> get sessionSummaries =>
      _inventory?.sessions.values ?? const <ProjectSession>[];
  ProjectSession? sessionSummary(String id) => _inventory?.sessions[id];

  /// A notification may precede its session.changed or initial list. Join
  /// any pending snapshot, then fetch at most the missing row on modern hosts.
  Future<void> ensureSessionSummary(String id) async {
    if (sessionSummary(id) != null) return;
    final generation = _generation;
    final pending = _refreshInFlight;
    if (pending != null) await pending;
    if (!ref.mounted ||
        generation != _generation ||
        sessionSummary(id) != null) {
      return;
    }
    if (_inventory != null &&
        ref.read(daemonConnectionProvider)?.supports('session.list.compact') ==
            true) {
      if (!_sessionChanges.containsKey(id)) _changedSessions.add(id);
      await _flushInventory();
    } else if (pending == null) {
      await refresh();
    }
  }

  /// Revision-driven refresh. A failed read keeps the last complete snapshot.
  @override
  Future<void> refresh() {
    _fullInventory = true;
    return _flushInventory();
  }

  @override
  Future<void> _flushInventory() {
    if (fixtureMode || !ref.mounted) return Future.value();
    // An immediate refresh also consumes any previously scheduled event.
    _inventoryRefresh?.cancel();
    _inventoryRefresh = null;
    // 写请求还在路上：这一拍先记下，等写队列空出来再补（见 [_write] 的收尾）。
    // 不能直接扔掉 —— `project.changed` 往往比写回复先到，扔了就没人再补了。
    if (_writing > 0) {
      _refreshPending = true;
      return Future.value();
    }
    // 已经有一拍在读：跟着它一起等，完事再补一拍（别并发叠一堆慢查询）。
    final inFlight = _refreshInFlight;
    if (inFlight != null) {
      _refreshPending = true;
      return inFlight;
    }
    final ids = _fullInventory ? const <String>{} : {..._changedSessions};
    final changes = _fullInventory
        ? const <String, ProjectSession?>{}
        : {..._sessionChanges};
    _sessionChanges.clear();
    _changedSessions.clear();
    _fullInventory = false;
    final retry = _inventoryRetryQueued;
    _inventoryRetryQueued = false;
    final future = _readInventory(ids, changes, retry: retry);
    _refreshInFlight = future;
    return future.whenComplete(() {
      if (!identical(_refreshInFlight, future)) return;
      _refreshInFlight = null;
      // 读的这会儿又来了事件（或者写锁挡下的那一拍）：紧接着再补一拍。
      if (_refreshPending) {
        _refreshPending = false;
        _queueInventoryRefresh();
      }
    });
  }

  Future<void> _readInventory(
    Set<String> ids,
    Map<String, ProjectSession?> changes, {
    required bool retry,
  }) async {
    final connection = ref.read(daemonConnectionProvider);
    if (connection == null) return;
    final generation = _generation;
    final sequence = ++_readSequence;
    try {
      final repository = ref.read(projectRepositoryProvider);
      final base = _inventory;
      final inventory = (ids.isNotEmpty || changes.isNotEmpty) && base != null
          ? await repository.loadChanged(base, ids, changes)
          : await repository.load();
      if (!_current(generation, connection)) return;
      if (sequence != _readSequence) {
        // A concurrent write invalidated this batch. Its IDs must not be
        // forgotten when the next event refers to an unrelated session.
        _fullInventory = true;
        _refreshPending = true;
        return;
      }
      // 指纹没变就别碰 state —— 重复事件不能让壳层白白重建。
      final signature = _inventorySignature(inventory);
      if (signature == _signature) return;
      _mergeInventory(inventory);
      if (base == null &&
          !ref.read(mobileClientProvider) &&
          state.tabs.isEmpty) {
        unawaited(_restoreDesktop(_hostId));
      }
      _signature = signature;
    } catch (error) {
      if (!_current(generation, connection)) return;
      // Requeue only the read. Merge the failed subset with any IDs received
      // in flight, preserving a full refresh requested by a concurrent write.
      if ((ids.isEmpty && changes.isEmpty) ||
          sequence != _readSequence ||
          _inventory == null) {
        _fullInventory = true;
      } else if (!_fullInventory) {
        for (final id in [...ids, ...changes.keys]) {
          if (!_sessionChanges.containsKey(id)) _changedSessions.add(id);
        }
        if (_changedSessions.length > 64) _fullInventory = true;
      }
      if (!retry) {
        _inventoryRetryQueued = true;
        _queueInventoryRefresh();
      } else if (sequence == _readSequence) {
        // The next real event can still reconcile these IDs. Do not poll.
        _error(error);
      }
    }
  }

  // Local layout storage may be slow. Never hold up the session inventory.
  Future<void> _restoreDesktop(String? host) async {
    if (host == null) return;
    final tabSeq = _tabSeq;
    try {
      final saved = await ref.read(storageProvider).read('workspace.v1.$host');
      if (!ref.mounted ||
          saved is! Map ||
          host != _hostId ||
          state.tabs.isNotEmpty ||
          tabSeq != _tabSeq ||
          _inventory == null) {
        return;
      }
      final restored = restoreWorkspace(saved, state);
      if (restored == null) return;
      final valid = restored.tabs
          .where(
            (tab) => tab.kind == ShellTabKind.board
                ? state.projects.any((p) => p.id == tab.projectId)
                : tab.ownerId == null ||
                      _inventory!.sessions.containsKey(tab.ownerId),
          )
          .toList();
      if (valid.isEmpty) return;
      for (final tab in valid) {
        _tabSeq = max(
          _tabSeq,
          int.tryParse(tab.id.replaceFirst('tab-', '')) ?? 0,
        );
      }
      final focus =
          valid.where((t) => t.id == restored.activeTabId).firstOrNull ??
          valid.first;
      state = restored.copyWith(
        tabs: valid,
        activeTabId: focus.id,
        selectedSessionId: focus.sessionId,
        clearSelectedSession: focus.sessionId == null,
      );
      _mergeInventory(_inventory!);
    } catch (e) {
      debugPrint('Workspace restore failed: $e');
    }
  }

  /// Only include the fields used by _mergeInventory.
  String _inventorySignature(ProjectInventory inventory) {
    final buffer = StringBuffer();
    for (final project in inventory.projects) {
      buffer
        ..write('P:')
        ..write(project.id)
        ..write('|')
        ..write(project.name)
        ..write('|')
        ..write(project.pwd);
      for (final section in project.sections) {
        buffer
          ..write('|S:')
          ..write(section.id)
          ..write('|')
          ..write(section.name)
          ..write('|')
          ..write(section.color);
      }
      buffer.write(';');
    }
    final assignmentIds = inventory.assignments.keys.toList()..sort();
    for (final id in assignmentIds) {
      final assignment = inventory.assignments[id]!;
      buffer
        ..write('A:')
        ..write(id)
        ..write('|')
        ..write(assignment.projectId)
        ..write('|')
        ..write(assignment.sectionId)
        ..write(';');
    }
    final sessionIds = inventory.sessions.keys.toList()..sort();
    for (final id in sessionIds) {
      final session = inventory.sessions[id]!;
      buffer
        ..write('S:')
        ..write(id)
        ..write('|')
        ..write(session.title)
        ..write('|')
        ..write(session.cwd)
        ..write('|')
        ..write(session.parentId)
        ..write('|')
        ..write(session.model)
        ..write('|')
        ..write(session.policy.name)
        ..write('|')
        ..write(session.reasoning.name)
        ..write('|')
        ..write(session.persistent)
        ..write('|')
        ..write(session.running)
        ..write('|')
        ..write(session.compacting)
        ..write('|')
        ..write(session.finishedAtMs)
        ..write('|')
        ..write(session.updatedAtMs)
        ..write('|')
        ..write(session.turnResult)
        ..write('|')
        ..write(session.hasConversation)
        ..write('|')
        ..write(session.waitingPermission)
        ..write('|')
        ..write(session.pendingApproval)
        ..write('|')
        ..write(session.pendingQuestionnaireId)
        ..write(';');
    }
    return buffer.toString();
  }

  void _mergeInventory(ProjectInventory inventory) {
    final oldProjects = {for (final p in state.projects) p.id: p};
    final oldSections = {
      for (final p in state.projects)
        for (final s in p.sections) s.id: s,
    };
    final oldSessions = <String, ShellSession>{};
    void collect(List<ShellSession> sessions) {
      for (final session in sessions) {
        oldSessions[session.id] = session;
        collect(session.children);
      }
    }

    for (final section in oldSections.values) {
      collect(section.sessions);
    }
    final oldWorkSessions = <String, ShellWorkSession>{};
    void collectWork(List<ShellWorkSession> sessions) {
      for (final session in sessions) {
        oldWorkSessions[session.id] = session;
        collectWork(session.children);
      }
    }

    collectWork(state.workSessions);
    ShellSession merge(ShellSession session) => session.copyWith(
      expanded:
          oldSessions[session.id]?.expanded ??
          oldWorkSessions[session.id]?.expanded,
      boardExpanded: oldSessions[session.id]?.boardExpanded,
      hasConversation:
          session.hasConversation || _conversationIds.contains(session.id),
      children: session.children.map(merge).toList(),
    );
    ShellWorkSession mergeWork(ShellWorkSession work) => work.copyWith(
      expanded:
          oldWorkSessions[work.id]?.expanded ?? oldSessions[work.id]?.expanded,
      hasConversation:
          work.hasConversation || _conversationIds.contains(work.id),
      children: work.children.map(mergeWork).toList(),
    );
    final projects = inventory.projects
        .map(
          (project) => project.copyWith(
            expanded: oldProjects[project.id]?.expanded,
            sections: project.sections
                .map(
                  (section) => section.copyWith(
                    expanded: oldSections[section.id]?.expanded,
                    sessions: section.sessions.map(merge).toList(),
                  ),
                )
                .toList(),
          ),
        )
        .toList();
    final projectNames = {for (final p in projects) p.id: p.name};
    final tabs = <ShellTab>[];
    for (final tab in state.tabs) {
      if (tab.kind == ShellTabKind.newSession) {
        tabs.add(tab);
      } else if (tab.target != null) {
        if (tab.ownerId == null ||
            inventory.sessions.containsKey(tab.ownerId)) {
          tabs.add(tab);
        }
      } else if (tab.kind == ShellTabKind.board) {
        final name = projectNames[tab.projectId];
        if (name != null) tabs.add(tab.copyWith(title: name));
      } else {
        final session = inventory.sessions[tab.sessionId];
        if (session != null) {
          tabs.add(
            tab.copyWith(
              title: session.title,
              persistent: session.persistent,
              hasConversation:
                  session.hasConversation ||
                  _conversationIds.contains(session.id),
            ),
          );
        }
      }
    }
    final active =
        tabs.where((t) => t.id == state.activeTabId).firstOrNull ??
        tabs.lastOrNull;
    final splitGroups = _pruneSplitGroups(state.splitGroups, tabs);
    // 清单是 daemon 的顺序；用户排过序的项目 / 分区先套回本地偏好，再进 state。
    final (orderedProjects, _) = _orderedProjects(_orderProjects(projects));
    final mergedWork = inventory.workSessions.map(mergeWork).toList();
    final stillEmpty = state.activeTab == null && active == null;
    _inventory = inventory;
    state = state.copyWith(
      projects: orderedProjects,
      workSessions: _orderWorkSessions(mergedWork),
      tabs: tabs,
      splitGroups: splitGroups,
      activeTabId: active?.id,
      clearActiveTab: active == null,
      selectedSessionId: active?.sessionId,
      clearSelectedSession: active?.sessionId == null,
    );
    _markVisibleSessionSeen();
    // A sidebar refresh must not replace a manual choice on the welcome page.
    if (!stillEmpty || !_emptyDraftOverride) _syncActiveConfig();
    // 项目清单刷新后把 hero 的分区也对一遍 —— 新建项目、改名这类异步路径
    // 到这一刻才拿得到新项目，分区跟着落回它名下（见 [_syncNewSessionSection]）。
    _syncNewSessionSection();
  }

  @override
  ShellProject? get _selectedProject {
    final assignment = _inventory?.assignments[state.activeTab?.sessionId];
    final id = state.activeTab?.projectId ?? assignment?.projectId;
    if (id != null) return state.projects.where((p) => p.id == id).firstOrNull;
    if (state.activeTab?.sessionId != null) return null;
    final name = ref.read(newSessionProjectProvider);
    return state.projects.where((p) => p.name == name).firstOrNull;
  }

  /// 某个 Tab 自己的状态栏配置。
  ///
  /// 当前 Tab 用 `state`（乐观值最及时）；非当前 Tab 从清单里的会话配置取，
  /// 这样每个分屏窗格显示的是它自己那条会话，而不是活动窗格的一份复制。
  ///
  /// 还没开口的新会话 Tab（`newSession`）没有会话可查：用它自己记下的草稿
  /// （[ShellTab.model] / [ShellTab.reasoning]），别拿活动窗格那一份顶上 ——
  /// 否则分屏里那块药丸会显示隔壁会话的模型。
  ({ShellPolicy policy, String model, ShellReasoning reasoning}) configForTab(
    ShellTab tab,
  ) {
    if (tab.id == state.activeTabId) {
      return (
        policy: state.policy,
        model: state.model,
        reasoning: state.reasoning,
      );
    }
    final directory = ref.read(sessionModelDirectoryProvider).asData?.value;
    final session = _inventory?.sessions[tab.sessionId];
    final model = session?.model ?? tab.model ?? state.model;
    final rawReasoning = session?.reasoning ?? tab.reasoning ?? state.reasoning;
    return (
      policy: session?.policy ?? state.policy,
      model: model,
      reasoning: fixtureMode
          ? rawReasoning
          : _resolveReasoningFor(
              directory,
              model,
              current: rawReasoning,
              allowDaemonDefault: session == null,
            ),
    );
  }

  /// 某条会话的工作目录；状态卡打开文件浏览器时用。
  String? cwdForSession(String? id) {
    if (id == null) return null;
    final cwd = _inventory?.sessions[id]?.cwd;
    if (cwd != null && cwd.isNotEmpty) return cwd;
    final work = _findWorkSession(state.workSessions, id);
    if (work != null && work.workspace.isNotEmpty) return work.workspace;
    return null;
  }

  @override
  void _syncActiveConfig() {
    final tab = state.activeTab;
    final id = tab?.sessionId;
    final directory = ref.read(sessionModelDirectoryProvider).asData?.value;
    if (id == null) {
      // 还没开口的新会话：配置跟着这张 Tab 自己那份草稿走（见 [ShellTab.model]）。
      // 关掉所有 Tab 回到空态（tab == null）时，回到 daemon 的默认模型与合法档位，
      // 避免把刚关掉的那条会话的配置（或未设档位）带进下一条新会话。
      if (tab != null && tab.kind == ShellTabKind.newSession) {
        final model = tab.model ?? state.model;
        final reasoning = fixtureMode
            ? (tab.reasoning ?? state.reasoning)
            : _resolveReasoningFor(
                directory,
                model,
                current: tab.reasoning ?? state.reasoning,
                allowDaemonDefault: true,
              );
        state = state.copyWith(model: model, reasoning: reasoning);
      } else if (tab == null && !fixtureMode) {
        _emptyDraftOverride = false;
        final defaults = _newSessionDefaults(directory);
        if (defaults != null) {
          state = state.copyWith(
            model: defaults.model,
            reasoning: defaults.reasoning,
          );
        } else if (directory != null &&
            directory.models.isEmpty &&
            directory.defaultModel.isEmpty) {
          state = state.copyWith(model: '', reasoning: ShellReasoning.none);
        } else {
          state = state.copyWith(
            reasoning: _resolveReasoningFor(
              directory,
              state.model,
              current: state.reasoning,
              allowDaemonDefault: true,
            ),
          );
        }
      }
      return;
    }
    // 配置写请求在路上（或首配尚未完成）时不拿清单里的旧配置去盖：`session.set`
    // 的回包可能比清单晚到，先盖旧值再被回包改回来，药丸会闪一下旧模型。
    if (_configWrites.containsKey(id) ||
        _pendingConfiguration.containsKey(id)) {
      return;
    }
    final session = _inventory?.sessions[id];
    if (session != null) {
      state = state.copyWith(
        model: session.model,
        policy: session.policy,
        reasoning: fixtureMode
            ? session.reasoning
            : _resolveReasoningFor(
                directory,
                session.model,
                current: session.reasoning,
              ),
      );
    }
  }

  /// 模型目录到位或发生变化（设置页增删模型 / 切换默认模型）时，同步壳层、
  /// 空态 Tab 草稿和待完成首配表，保证任何状态下的模型与推理档位都合法。
  @override
  void _reconcileModelConfig(SessionModelDirectory directory) {
    final noModels = directory.models.isEmpty && directory.defaultModel.isEmpty;
    final defaults = _newSessionDefaults(directory);

    bool keepChoice(String model, bool overridden) =>
        overridden &&
        !noModels &&
        model.isNotEmpty &&
        (directory.models.isEmpty || directory.modelById(model) != null);

    ({String model, ShellReasoning reasoning}) normalizeDraft(
      String currentModel,
      ShellReasoning currentReasoning,
      bool keep,
    ) {
      if (!keep) return defaults ?? (model: '', reasoning: ShellReasoning.none);
      return (
        model: currentModel,
        reasoning: _resolveReasoningFor(
          directory,
          currentModel,
          current: currentReasoning,
          allowDaemonDefault: true,
        ),
      );
    }

    var tabsChanged = false;
    final nextTabs = <ShellTab>[];
    for (final tab in state.tabs) {
      if (tab.kind != ShellTabKind.newSession) {
        nextTabs.add(tab);
        continue;
      }
      final keep = keepChoice(tab.model ?? '', tab.modelOverridden);
      final next = normalizeDraft(
        tab.model ?? '',
        tab.reasoning ?? ShellReasoning.none,
        keep,
      );
      if (next.model.isEmpty) {
        if (tab.model != null || tab.reasoning != null) {
          tabsChanged = true;
          nextTabs.add(tab.copyWith(clearDraftConfig: true));
        } else {
          nextTabs.add(tab);
        }
      } else if (tab.model != next.model || tab.reasoning != next.reasoning) {
        tabsChanged = true;
        nextTabs.add(
          tab.copyWith(
            model: next.model,
            reasoning: next.reasoning,
            modelOverridden: keep,
          ),
        );
      } else {
        nextTabs.add(tab);
      }
    }

    String? nextModel;
    ShellReasoning? nextReasoning;
    final activeTab = state.activeTab;
    if (activeTab?.sessionId == null) {
      final keep = keepChoice(
        state.model,
        activeTab?.modelOverridden ?? _emptyDraftOverride,
      );
      if (activeTab == null) _emptyDraftOverride = keep;
      final next = normalizeDraft(state.model, state.reasoning, keep);
      if (next.model != state.model) nextModel = next.model;
      if (next.reasoning != state.reasoning) nextReasoning = next.reasoning;
    } else if (state.model.isNotEmpty) {
      final resolved = _resolveReasoningFor(
        directory,
        state.model,
        current: state.reasoning,
      );
      if (resolved != state.reasoning) nextReasoning = resolved;
    }

    for (final id in _pendingConfiguration.keys.toList()) {
      _pendingConfiguration[id] = _sanitizeSessionConfig(
        _pendingConfiguration[id]!,
        directoryOverride: directory,
        replaceUnknownModel: true,
      );
    }

    if (tabsChanged || nextModel != null || nextReasoning != null) {
      state = state.copyWith(
        model: nextModel,
        reasoning: nextReasoning,
        tabs: tabsChanged ? nextTabs : null,
      );
    }
  }

  /// 新会话的起始配置：daemon 配置里的默认模型 + 合法默认推理档位
  /// （设置 → 通用 → 默认模型，`model.set_default` 写的那份）。
  ///
  /// 目录还没到或没有任何可用模型时返回 null。
  @override
  ({String model, ShellReasoning reasoning})? _newSessionDefaults([
    SessionModelDirectory? directory,
  ]) {
    final dir =
        directory ?? ref.read(sessionModelDirectoryProvider).asData?.value;
    if (dir == null) return null;
    final model =
        dir.defaultModel.isNotEmpty &&
            (dir.models.isEmpty || dir.modelById(dir.defaultModel) != null)
        ? dir.defaultModel
        : (dir.models.isEmpty ? '' : '${dir.models.first['id'] ?? ''}');
    if (model.isEmpty) return null;
    final reasoning = _resolveReasoningFor(
      dir,
      model,
      preferModelDefault: true,
      allowDaemonDefault: true,
    );
    return (model: model, reasoning: reasoning);
  }

  /// 把活动空态 Tab 当前的模型 / 档位记回它自己身上（见 [ShellTab.model]）。
  ///
  /// 只在 `newSession` Tab 上落：真会话的配置在清单里，看板 Tab 没有配置。
  @override
  void _rememberDraftConfig() {
    final tab = state.activeTab;
    if (tab == null) {
      _emptyDraftOverride = state.model.isNotEmpty;
      return;
    }
    if (tab.kind != ShellTabKind.newSession) return;
    state = state.copyWith(
      tabs: [
        for (final item in state.tabs)
          if (item.id == tab.id)
            state.model.isEmpty
                ? item.copyWith(clearDraftConfig: true)
                : item.copyWith(
                    model: state.model,
                    reasoning: state.reasoning,
                    modelOverridden: true,
                  )
          else
            item,
      ],
    );
  }

  /// 提取模型显式声明的合法推理档位列表；条目未携带 `reasoning` 列表（例如
  /// 旧 fixture）时返回 null，不做白名单约束。
  List<String>? _reasoningChoicesFor(Map<String, Object?> entry) {
    final raw = entry['reasoning'];
    if (raw is! List) return null;
    return [
      for (final effort in raw.whereType<Map>())
        if (effort['id'] != null && effort['id'].toString().trim().isNotEmpty)
          effort['id'].toString().trim(),
    ];
  }

  /// 为 [model] 解析一个保证合法的推理档位。
  ///
  /// - 模型声明了空的 `reasoning` 列表 → [ShellReasoning.none]（不发 `reasoning`）；
  /// - 模型声明了非空 `reasoning` 列表 → 保证返回值一定在列表内（优先保留合法的
  ///   [current]，除非 [preferModelDefault] 为 true；否则依次取合法的 daemon
  ///   默认档、模型默认档或首个合法档）；
  /// - 目录未就绪或模型不在目录中 → 保留非空的 [current] 或回退到 [ShellReasoning.none]。
  @override
  ShellReasoning _resolveReasoningFor(
    SessionModelDirectory? directory,
    String model, {
    ShellReasoning? current,
    bool preferModelDefault = false,
    bool allowDaemonDefault = false,
  }) {
    if (model.isEmpty) return ShellReasoning.none;
    final entry = directory?.modelById(model);
    if (entry != null) {
      final choices = _reasoningChoicesFor(entry);
      if (choices != null) {
        if (choices.isEmpty) return ShellReasoning.none;
        if (!preferModelDefault &&
            current != null &&
            choices.contains(current.name)) {
          return current;
        }
        if (allowDaemonDefault &&
            directory != null &&
            model == directory.defaultModel &&
            directory.defaultReasoning.isNotEmpty &&
            choices.contains(directory.defaultReasoning)) {
          return ShellReasoning.fromWire(directory.defaultReasoning);
        }
        return ShellReasoning.fromWire(_preferredReasoningWire(entry));
      }
    }
    if (!preferModelDefault && current != null && !current.isUnset) {
      return current;
    }
    if (allowDaemonDefault &&
        directory != null &&
        model == directory.defaultModel &&
        directory.defaultReasoning.isNotEmpty) {
      return ShellReasoning.fromWire(directory.defaultReasoning);
    }
    return current ?? ShellReasoning.none;
  }

  /// 目录里那条模型的默认档（wire 值）：默认档在候选里就用默认档，否则退回
  /// 候选的第一个；连候选都没有就 null。
  String? _preferredReasoningWire(Map<String, Object?> entry) {
    final choices = _reasoningChoicesFor(entry);
    if (choices == null || choices.isEmpty) return null;
    final preferred = entry['defaultReasoning'];
    return preferred is String && choices.contains(preferred)
        ? preferred
        : choices.first;
  }

  /// 把待发给 `session.set` 的配置字段规范化为当前模型目录下的合法组合。
  @override
  ProjectJson _sanitizeSessionConfig(
    ProjectJson raw, {
    SessionModelDirectory? directoryOverride,
    bool preferModelDefault = false,
    bool replaceUnknownModel = false,
  }) {
    final directory =
        directoryOverride ??
        ref.read(sessionModelDirectoryProvider).asData?.value;
    final result = <String, Object?>{
      if (raw['persistent'] is bool) 'persistent': raw['persistent'],
      if (raw['policyMode'] is String &&
          (raw['policyMode'] as String).isNotEmpty)
        'policyMode': raw['policyMode'],
    };
    var model = raw['model'] is String ? (raw['model'] as String).trim() : '';
    final rawReasoning = raw['reasoning'] is String
        ? ShellReasoning.fromWire(raw['reasoning'] as String)
        : ShellReasoning.none;

    if (directory != null &&
        directory.models.isEmpty &&
        directory.defaultModel.isEmpty) {
      model = '';
    } else if (directory != null &&
        (model.isEmpty ||
            (replaceUnknownModel &&
                directory.models.isNotEmpty &&
                directory.modelById(model) == null))) {
      model = _newSessionDefaults(directory)?.model ?? '';
    }

    if (model.isNotEmpty) {
      result['model'] = model;
      final reasoning = _resolveReasoningFor(
        directory,
        model,
        current: preferModelDefault ? null : rawReasoning,
        preferModelDefault: preferModelDefault,
        allowDaemonDefault: rawReasoning.isUnset,
      );
      if (!reasoning.isUnset) {
        result['reasoning'] = reasoning.name;
      }
    }
    return result;
  }

  /// 该会话是否还停在「已 `session.new`、但首配 `session.set` 尚未完成」状态。
  bool isPendingConfiguration(String sessionId) =>
      _pendingConfiguration.containsKey(sessionId);
}
