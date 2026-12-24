part of '../shell_controller.dart';

typedef _FirstPrompt = ({String endpointId, List<ProjectJson> blocks});

mixin _ShellSessionOpsMixin on _ShellControllerBase {
  /// Prepare an existing session, or create one for a separate command.
  @override
  Future<String?> ensureActiveSession({required String title}) {
    if (fixtureMode) {
      if (state.activeTab?.sessionId == null) startSession(title: title);
      return Future.value(state.activeTab?.sessionId);
    }
    final activeSession = state.activeTab?.sessionId;
    if (activeSession != null &&
        !_pendingConfiguration.containsKey(activeSession) &&
        ref.read(daemonConnectionProvider) != null) {
      if (!_configWrites.containsKey(activeSession)) {
        return Future.value(activeSession);
      }
      // 期间可能又改了一次（模型连着切两下）：等到没有在途的 config 写为止。
      return _awaitConfigWrites(activeSession);
    }
    if (_creating != null) {
      if (state.activeTabId == _creatingTabId) return _creating!;
      _error(DwoL10n.translate('另一条会话仍在创建中，请稍后重试'));
      return Future.value(null);
    }
    return _beginSession(title);
  }

  /// A phone can create, configure and submit the first turn in one RPC.
  /// The returned ID is already acknowledged. Never submit those blocks again.
  Future<String?> startMobilePrompt({
    required String title,
    required String? endpointId,
    required List<ProjectJson> blocks,
  }) {
    if (_creating != null || state.activeTab?.sessionId != null) {
      _error(DwoL10n.translate('另一条会话仍在创建中，请稍后重试'));
      return Future.value(null);
    }
    return _beginSession(
      title,
      firstPrompt: (
        endpointId: endpointId ?? 'mobile-${_uuidV4()}',
        blocks: blocks,
      ),
    );
  }

  Future<String?> _beginSession(String title, {_FirstPrompt? firstPrompt}) {
    _creatingTabId = state.activeTabId;
    final future = _ensureActiveSession(title, firstPrompt: firstPrompt);
    _creating = future;
    unawaited(
      future.whenComplete(() {
        if (identical(_creating, future)) {
          _creating = null;
          _creatingTabId = null;
        }
      }),
    );
    return future;
  }

  Future<String?> _awaitConfigWrites(String id) async {
    while (_configWrites.containsKey(id)) {
      await _configWrites[id];
    }
    return id;
  }

  Future<String?> _ensureActiveSession(
    String title, {
    _FirstPrompt? firstPrompt,
  }) async {
    final connection = ref.read(daemonConnectionProvider);
    if (connection == null) {
      _error(DwoL10n.translate('尚未连接 daemon'));
      return null;
    }
    final generation = _generation;
    final originTabId = state.activeTabId;
    final existing = state.activeTab?.sessionId;
    if (existing != null && !_pendingConfiguration.containsKey(existing)) {
      return existing;
    }
    final project = _selectedProject;
    final sectionName = ref.read(newSessionSectionProvider);
    final section =
        project?.sections.where((s) => s.name == sectionName).firstOrNull ??
        project?.sections.firstOrNull;
    final rawConfig =
        _pendingConfiguration[existing] ??
        <String, Object?>{
          'policyMode': _policy(state.policy),
          if (connection.capabilities.sessionPersistent && state.persistent)
            'persistent': true,
          // 模型和档位不拆开发：没挑过（也没读到 daemon 默认）模型时两边都
          // 不发；发出去前经 [_sanitizeSessionConfig] 兜底校验，保证档位一定合法。
          if (state.model.isNotEmpty) 'model': state.model,
          if (state.model.isNotEmpty && !state.reasoning.isUnset)
            'reasoning': state.reasoning.name,
        };
    final config = _sanitizeSessionConfig(rawConfig);
    final sanitizedModel = config['model'] as String? ?? '';
    if (sanitizedModel.isEmpty &&
        connection.capabilities.sessionAddConfig &&
        ref.read(sessionModelDirectoryProvider).asData?.value.models.isEmpty ==
            true) {
      _error(DwoL10n.translate('请至少添加一个模型'));
      return null;
    }
    final sanitizedReasoning = ShellReasoning.fromWire(
      config['reasoning'] as String?,
    );
    if (state.activeTab?.sessionId == existing &&
        ((sanitizedModel.isNotEmpty && sanitizedModel != state.model) ||
            sanitizedReasoning != state.reasoning)) {
      state = state.copyWith(
        model: sanitizedModel.isNotEmpty ? sanitizedModel : null,
        reasoning: sanitizedReasoning,
      );
      _rememberDraftConfig();
    }
    String? id = existing;
    final ok = await _write((repository) async {
      ProjectSession? created;
      if (firstPrompt != null) {
        final result = await connection.rpc.sessionPrompt(
          endpointId: firstPrompt.endpointId,
          message: firstPrompt.blocks,
          projectId: project?.id,
          sectionId: section?.id,
          policyMode: config['policyMode'] as String?,
          model: config['model'] as String?,
          reasoning: config['reasoning'] as String?,
          persistent: config['persistent'] as bool?,
        );
        id = result['sessionId'] as String;
      } else if (id == null) {
        if (!connection.capabilities.sessionAddConfig) {
          await ref
              .read(daemonSettingsProvider.notifier)
              .ensureLegacyDefault(connection);
          if (!_current(generation, connection)) return;
        }
        final result = await repository.createSession(
          projectId: project?.id,
          sectionId: section?.id,
          config: config,
        );
        id = result.id;
        created = result.session;
      }
      if (!_current(generation, connection)) return;
      // 创建请求在途时仍能改模式。只补写原草稿最后的选择，不读后来切到的标签。
      final focused = state.activeTabId == originTabId;
      final placeholder = state.tabs
          .where((t) => t.id == originTabId)
          .firstOrNull;
      final requested = focused ? state.persistent : placeholder?.persistent;
      ProjectJson? update;
      if (firstPrompt == null && created == null) update = config;
      if (existing == null &&
          connection.capabilities.sessionPersistent &&
          requested != null &&
          requested != (config['persistent'] == true)) {
        update = {...?update, 'persistent': requested};
      }
      if (firstPrompt != null) {
        _conversationIds.add(id!);
      } else if (created == null) {
        // Only legacy hosts need a second write. Retain its ID for retries.
        _pendingConfiguration[id!] = update!;
      }
      if (focused) {
        _openTab(
          sessionId: id!,
          title: title,
          hasConversation: firstPrompt != null,
          replaceNewSession: true,
        );
        _creatingTabId = state.activeTabId;
      } else {
        // A user can switch/close tabs while session.new is in flight. Keep the
        // result with its original placeholder and do not steal the active tab.
        final tab = ShellTab(
          id: placeholder?.id ?? 'tab-${++_tabSeq}',
          kind: ShellTabKind.session,
          title: title,
          sessionId: id,
          hasConversation: firstPrompt != null,
          persistent: requested ?? (config['persistent'] == true),
        );
        state = state.copyWith(
          tabs: placeholder == null
              ? [...state.tabs, tab]
              : [
                  for (final item in state.tabs)
                    if (item.id == tab.id) tab else item,
                ],
        );
      }
      final session = update == null
          ? created
          : await repository.setSession(id!, update);
      if (!_current(generation, connection)) return;
      if (session != null) {
        _pendingConfiguration.remove(id!);
        _applySession(session, applyConfig: !_configWrites.containsKey(id));
      }
      if (state.activeTab?.sessionId == id) {
        state = state.copyWith(
          scope: ShellScope.sessions,
          // 没有项目归属的会话落在「会话」那组里：收着的话刚建出来看不见。
          sessionsExpanded: project == null ? true : null,
        );
      }
    });
    // 新会话立刻可见：立即对齐清单——这一拍马上对齐。
    if (_current(generation, connection)) unawaited(refresh());
    // An acknowledged prompt belongs to its original host even after a switch.
    if (firstPrompt != null) return id;
    return ok &&
            _current(generation, connection) &&
            state.activeTab?.sessionId == id
        ? id
        : null;
  }

  void _applySession(ProjectSession session, {bool applyConfig = true}) {
    _inventory?.sessions[session.id] = session;
    _signature = null;
    ShellSession merge(ShellSession item) => item.copyWith(
      title: item.id == session.id ? session.title : null,
      hasConversation: item.id == session.id
          ? session.hasConversation || _conversationIds.contains(session.id)
          : null,
      children: item.children.map(merge).toList(),
    );
    state = state.copyWith(
      projects: [
        for (final project in state.projects)
          project.copyWith(
            sections: [
              for (final section in project.sections)
                section.copyWith(
                  sessions: section.sessions.map(merge).toList(),
                ),
            ],
          ),
      ],
      tabs: [
        for (final tab in state.tabs)
          if (tab.sessionId == session.id && tab.kind == ShellTabKind.session)
            tab.copyWith(
              title: session.title,
              persistent: applyConfig ? session.persistent : null,
              hasConversation:
                  session.hasConversation ||
                  _conversationIds.contains(session.id),
            )
          else
            tab,
      ],
    );
    _syncWorkSession(session);
    if (applyConfig && state.activeTab?.sessionId == session.id) {
      final directory = ref.read(sessionModelDirectoryProvider).asData?.value;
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

  /// 未分类会话（没有 Project assignment）在侧栏「会话」组里按父子树组织；
  /// 每份会话快照写回来时把它对进 [ShellState.workSessions]，免得等下次全量
  /// 刷新才出现（映射规则同 `mapInventory`）：有父就挂在父下面，没有就补根行，
  /// 已经在了就把跑没跑与生成后的标题跟上。
  void _syncWorkSession(ProjectSession session) {
    if (_inventory?.assignments[session.id] != null) return;
    if (session.parentId != null &&
        _inventory?.assignments[session.parentId!] != null) {
      return;
    }
    final existing = _findWorkSession(state.workSessions, session.id);
    if (existing == null) {
      final added = session.toWork();
      if (session.parentId != null) {
        final nested = _insertWorkIntoParent(
          state.workSessions,
          session.parentId!,
          added,
          null,
        );
        if (nested != null) {
          state = state.copyWith(workSessions: nested);
          return;
        }
      }
      state = state.copyWith(workSessions: [...state.workSessions, added]);
      return;
    }
    var changed = false;
    ShellWorkSession update(ShellWorkSession current) {
      if (current.id == session.id) {
        final title = session.title.trim().isEmpty
            ? current.title
            : session.title;
        final hasConversation =
            current.hasConversation || session.hasConversation;
        final finishedAgo = session.finishedAgo ?? current.finishedAgo;
        final turnResult = session.turnResult ?? current.turnResult;
        final finishedAtMs = session.finishedAtMs ?? current.finishedAtMs;
        if (current.title == title &&
            current.running == session.running &&
            current.compacting == session.compacting &&
            current.hasConversation == hasConversation &&
            current.finishedAgo == finishedAgo &&
            current.turnResult == turnResult &&
            current.finishedAtMs == finishedAtMs) {
          return current;
        }
        changed = true;
        return current.copyWith(
          title: title,
          running: session.running,
          compacting: session.compacting,
          hasConversation: hasConversation,
          finishedAgo: finishedAgo,
          turnResult: turnResult,
          finishedAtMs: finishedAtMs,
        );
      }
      var same = true;
      final children = <ShellWorkSession>[];
      for (final child in current.children) {
        final next = update(child);
        if (!identical(next, child)) same = false;
        children.add(next);
      }
      return same ? current : current.copyWith(children: children);
    }

    final works = [for (final work in state.workSessions) update(work)];
    if (changed) {
      state = state.copyWith(workSessions: works);
    }
  }

  /// Called after chat has accepted a user message, not merely after creation.
  void setSessionHasConversation(String sessionId) {
    _conversationIds.add(sessionId);
    ShellSession mark(ShellSession session) => session.copyWith(
      hasConversation: session.id == sessionId ? true : session.hasConversation,
      children: session.children.map(mark).toList(),
    );
    ShellWorkSession markWork(ShellWorkSession work) => work.copyWith(
      hasConversation: work.id == sessionId ? true : work.hasConversation,
      children: work.children.map(markWork).toList(),
    );
    state = state.copyWith(
      tabs: [
        for (final tab in state.tabs)
          if (tab.sessionId == sessionId)
            tab.copyWith(hasConversation: true)
          else
            tab,
      ],
      projects: [
        for (final project in state.projects)
          project.copyWith(
            sections: [
              for (final section in project.sections)
                section.copyWith(sessions: section.sessions.map(mark).toList()),
            ],
          ),
      ],
      workSessions: state.workSessions.map(markWork).toList(),
    );
  }

  void openSessionById(String sessionId) {
    final session = _inventory?.sessions[sessionId];
    if (session != null) {
      openSession(session.toShell());
      return;
    }
    // fixture（没有清单）里没有可查的 Inventory：退到 Work 树里找那条，
    // 手动预览 / 测试里的未分类会话（含子会话）也能点开。
    if (!fixtureMode) return;
    final work = _findWorkSession(state.workSessions, sessionId);
    if (work != null) {
      openSession(work.toShell());
    }
  }

  /// A fork may finish while an older inventory read is still in flight.
  /// Wait for a fresh read before trying to open the newly created session.
  Future<bool> openSessionByIdAfterRefresh(String sessionId) async {
    await refresh();
    if (!ref.mounted) return false;
    if (!fixtureMode && _inventory?.sessions[sessionId] == null) {
      await refresh();
      if (!ref.mounted) return false;
    }
    openSessionById(sessionId);
    return state.activeTab?.sessionId == sessionId;
  }

  /// Keep the choice with the tab even when its draft has no model override.
  void togglePersistent() {
    if (!fixtureMode &&
        ref.read(daemonConnectionProvider)?.capabilities.sessionPersistent !=
            true) {
      return;
    }
    final tab = state.activeTab;
    final enabled = !state.persistent;
    if (tab == null) {
      state = state.copyWith(welcomePersistent: enabled);
    } else if (fixtureMode || tab.sessionId == null) {
      _showPersistent(tab.id, enabled);
    } else {
      _setSessionConfig({'persistent': enabled}, closePanel: false);
    }
  }

  void _showPersistent(String tabId, bool enabled) {
    state = state.copyWith(
      tabs: [
        for (final tab in state.tabs)
          if (tab.id == tabId) tab.copyWith(persistent: enabled) else tab,
      ],
    );
  }

  /// 写会话配置（模型 / 推理档位 / 持续执行 / 策略）。
  ///
  /// 模型和推理档位是**同一张浮层的上下两屏**：选完模型只退回推理档位，
  /// 挑完档位才收起（见 [selectModel] / [setReasoning]）。策略菜单是独立
  /// 浮层，选完就收。
  void _setSessionConfig(ProjectJson fields, {bool closePanel = true}) {
    final tab = state.activeTab;
    if (tab == null || tab.sessionId == null) return;
    final id = tab.sessionId!;
    final generation = _generation;
    final connection = ref.read(daemonConnectionProvider);
    final popup = state.popup;
    final persistent = fields['persistent'] as bool?;
    if (persistent != null) _showPersistent(tab.id, persistent);
    final pending = _pendingConfiguration[id];
    final payload = pending == null
        ? fields
        : _sanitizeSessionConfig(
            {...pending, ...fields},
            preferModelDefault:
                fields.containsKey('model') && !fields.containsKey('reasoning'),
          );
    if (pending != null) {
      _pendingConfiguration[id] = payload;
    }
    // 同一会话连着改模型：每个 `session.set` 都带一份回包配置。写请求是
    // 串行的，但回包顺序仍可能让旧回包晚一步落到 UI —— 只让最新那一笔改
    // 模型 / 档位，旧回包只更新标题、树和运行态。
    final revision = (_configRevisions[id] ?? 0) + 1;
    _configRevisions[id] = revision;
    final future = _write(
      (repository) async {
        final session = await repository.setSession(id, payload);
        if (_current(generation, connection)) {
          _pendingConfiguration.remove(id);
          _applySession(session, applyConfig: revision == _configRevisions[id]);
        }
      },
      onSuccess: () {
        // Changing the independent mode must not dismiss the picker or
        // jump back from a model search started while this write was pending.
        if (persistent != null || !identical(state.popup, popup)) return;
        state = state.copyWith(
          clearPopup: closePanel,
          modelStage: ModelPanelStage.thinking,
          modelQuery: '',
        );
      },
      onFailure: () {
        if (!_current(generation, connection) ||
            _configRevisions[id] != revision) {
          return;
        }
        final confirmed =
            _inventory?.sessions[id]?.persistent ?? tab.persistent;
        final current = state.tabs.where((t) => t.sessionId == id).firstOrNull;
        if (current != null && current.persistent != confirmed) {
          _showPersistent(current.id, confirmed);
        }
      },
    );
    _configWrites[id] = future;
    unawaited(
      future.whenComplete(() {
        if (identical(_configWrites[id], future)) _configWrites.remove(id);
        if (_configRevisions[id] == revision) _configRevisions.remove(id);
      }),
    );
  }

  // ── 浮层 ──────────────────────────────────────────────────────────────

  /// 打开 / 收起某个浮层。点另一个触发控件时，前一个直接让位（互斥）。
  void togglePopup(ShellPopup popup, Rect rect) {
    if (state.popup?.popup == popup) {
      closePopup();
      return;
    }
    state = state.copyWith(
      popup: ShellPopupAnchor(popup: popup, rect: rect),
      // 浮层和对话框互斥：弹浮层就先把对话框收掉。
      clearDialog: true,
      modelStage: ModelPanelStage.thinking,
    );
  }

  /// 打开项目行 `⋯` 那张菜单：先记下是哪个项目，再弹浮层。
  ///
  /// [alignEnd] 给 `⋯` 按钮用：菜单右缘对齐 [alignRight] —— 也就是项目
  /// 行的右缘（侧栏内容右缘），别伸进对话区；整行右键传指针点，保持
  /// 默认的左对齐。
  ///
  /// 跟 [togglePopup] 一样，再点一次同一个项目就收起来（浮层互斥）。
  void openProjectMenu(
    String projectId,
    Rect rect, {
    bool alignEnd = false,
    double? alignRight,
  }) {
    if (state.popup?.popup == ShellPopup.projectMenu &&
        state.projectMenuId == projectId) {
      closePopup();
      return;
    }
    state = state.copyWith(
      projectMenuId: projectId,
      popup: ShellPopupAnchor(
        popup: ShellPopup.projectMenu,
        rect: rect,
        alignEnd: alignEnd,
        alignRight: alignRight,
      ),
      // 浮层和对话框互斥：弹浮层就先把对话框收掉。
      clearDialog: true,
    );
  }

  /// 打开会话行**右键**菜单（置顶 / 修改标题 / 重新生成标题 / 归档）。
  ///
  /// 和 [openProjectMenu] 同一套：再右键同一条会话就收起来。[alignEnd] 给
  /// 置顶行尾那颗 `⋯` 用，让菜单右缘对齐整行，不伸进对话区。
  void openSessionMenu(
    String sessionId,
    Rect rect, {
    bool alignEnd = false,
    double? alignRight,
  }) {
    if (state.popup?.popup == ShellPopup.sessionMenu &&
        state.sessionMenuId == sessionId) {
      closePopup();
      return;
    }
    state = state.copyWith(
      sessionMenuId: sessionId,
      popup: ShellPopupAnchor(
        popup: ShellPopup.sessionMenu,
        rect: rect,
        alignEnd: alignEnd,
        alignRight: alignRight,
      ),
      // 浮层和对话框互斥：弹浮层就先把对话框收掉。
      clearDialog: true,
    );
  }

  /// 关浮层：顺手把模型面板退回推理档位、清掉搜索词。
  void closePopup() => state = state.copyWith(
    clearPopup: true,
    modelStage: ModelPanelStage.thinking,
    modelQuery: '',
  );

  /// 点模型行 → 模型列表；选完 / 返回 → 回到推理档位。
  void openModelList() => state = state.copyWith(
    modelStage: ModelPanelStage.models,
    modelQuery: '',
  );

  void selectModel(String model) {
    if (!fixtureMode && state.activeTab?.sessionId != null) {
      // 选完模型不是流程终点：滑回推理档位，等用户挑完思维链再收起浮层。
      _setSessionConfig({'model': model}, closePanel: false);
      return;
    }
    final directory = ref.read(sessionModelDirectoryProvider).asData?.value;
    final reasoning = model.isEmpty
        ? (fixtureMode ? state.reasoning : ShellReasoning.none)
        : _resolveReasoningFor(
            directory,
            model,
            current: state.reasoning,
            preferModelDefault: true,
          );
    state = state.copyWith(
      model: model,
      reasoning: reasoning,
      modelStage: ModelPanelStage.thinking,
      modelQuery: '',
    );
    _rememberDraftConfig();
  }

  void setModel(String model) => selectModel(model);

  /// The mobile picker commits a pair. Validate against the new model, then
  /// send one session.set so an earlier model reply cannot replace the effort.
  void selectModelAndReasoning(String model, String effort) {
    final selected = ShellReasoning.fromWire(effort);
    final reasoning = fixtureMode
        ? selected
        : _resolveReasoningFor(
            ref.read(sessionModelDirectoryProvider).asData?.value,
            model,
            current: selected,
          );
    if (!fixtureMode && state.activeTab?.sessionId != null) {
      _setSessionConfig({
        'model': model,
        if (!reasoning.isUnset) 'reasoning': reasoning.name,
      });
      return;
    }
    state = state.copyWith(model: model, reasoning: reasoning);
    _rememberDraftConfig();
  }

  /// 搜索框里打字。
  void setModelQuery(String query) => state = state.copyWith(modelQuery: query);

  /// 选完推理档位就收起浮层（不用再留在那儿）。
  void setReasoning(ShellReasoning reasoning) {
    final directory = ref.read(sessionModelDirectoryProvider).asData?.value;
    if (!fixtureMode && state.activeTab?.sessionId != null) {
      final normalized = _resolveReasoningFor(
        directory,
        state.model,
        current: reasoning,
      );
      if (normalized.isUnset) {
        state = state.copyWith(reasoning: normalized, clearPopup: true);
        return;
      }
      _setSessionConfig({'reasoning': normalized.name});
      return;
    }
    final normalized = fixtureMode
        ? reasoning
        : _resolveReasoningFor(directory, state.model, current: reasoning);
    state = state.copyWith(reasoning: normalized, clearPopup: true);
    _rememberDraftConfig();
  }

  /// Model capability IDs are open-ended; preserve their wire spelling.
  void setReasoningValue(String id) =>
      setReasoning(ShellReasoning.fromWire(id));

  void setPolicy(ShellPolicy policy) {
    if (!fixtureMode && state.activeTab?.sessionId != null) {
      _setSessionConfig({'policyMode': _policy(policy)});
      return;
    }
    state = state.copyWith(policy: policy, clearPopup: true);
  }

  // ── 对话框（新建项目 / 新建分区）───────────────────────────────────────

  /// 开一个对话框。开着浮层就先把它关掉（两者互斥）。
  void openDialog(ShellDialog dialog) => state = state.copyWith(
    dialog: dialog,
    dialogInstance: state.dialogInstance + 1,
    clearPopup: true,
    searchOpen: false,
  );

  /// 关对话框。顺手把「分区设置正在改谁」也清掉 —— 下次开另一个分区时
  /// 不该残留上一颗的 id。
  @override
  void closeDialog() => state = state.copyWith(
    clearDialog: true,
    clearDialogSection: true,
    clearDialogProject: true,
  );

  /// 建一条**不属于任何项目**的会话（用户发出第一条消息时调用）。
  ///
  /// 后端 `session.new` 既不带 `project_id` 也不带 `cwd` 时，Host 在
  /// `runtime/workspaces/<session-id>` 建一个 managed workspace（session id 是
  /// 新生成的 uuid，所以每次都是一个新目录），Session 不写 Project assignment。
  /// 这里把同一条语义落进状态：新会话带上那个 workspace 路径，并落到 `Work`
  /// 范围的 `未分类会话` 里（稿子 `02 Work` 就是这个分组）。
  ///
  /// 后端**没有「话题」这一层** —— `project.topic.create` 已经下线，这里建的
  /// 就是一条普通 Session。
  @override
  void createUnassignedSession() {
    if (!fixtureMode) {
      deselectProject();
      addTab();
      unawaited(ensureActiveSession(title: DwoL10n.translate('新会话')));
      return;
    }
    final id = 'session-${_uuidV4()}';
    state = state.copyWith(
      workSessions: [
        ...state.workSessions,
        ShellWorkSession(
          id: id,
          title: DwoL10n.translate('新会话'),
          workspace: '$_managedWorkspaceRoot/$id',
        ),
      ],
      scope: ShellScope.sessions,
      sessionsExpanded: true,
      clearPopup: true,
      clearDialog: true,
    );
  }

  void renameSession(String sessionId, String title) {
    if (title.trim().isEmpty) return;
    if (fixtureMode) return;
    final generation = _generation;
    final connection = ref.read(daemonConnectionProvider);
    unawaited(
      _write((repository) async {
        final session = await repository.setSession(sessionId, {
          'title': title.trim(),
        });
        if (_current(generation, connection)) _applySession(session);
      }),
    );
  }

  /// 菜单里点「重新生成标题」：`session.set` 的 `regenerate_title`，
  /// daemon 拿 transcript 重跑一份，新标题随后经快照 / 轮询同步回来。
  void regenerateSessionTitle(String sessionId) {
    if (fixtureMode) return;
    final generation = _generation;
    final connection = ref.read(daemonConnectionProvider);
    unawaited(
      _write((repository) async {
        final session = await repository.setSession(sessionId, {
          'regenerateTitle': true,
        });
        if (_current(generation, connection)) _applySession(session);
      }),
    );
  }

  /// 归档：先把会话从侧栏 / 看板里摘掉（乐观；子会话按 daemon 语义原地
  /// 提升成根），后端失败原位放回；成功由后台刷新自然收敛。
  void archiveSession(String sessionId) {
    var removed = false;
    final projects = [
      for (final project in state.projects)
        project.copyWith(
          sections: [
            for (final section in project.sections)
              section.copyWith(
                sessions: _stripSession(
                  section.sessions,
                  sessionId,
                  () => removed = true,
                ),
              ),
          ],
        ),
    ];
    var workRemoved = false;
    final workSessions = _stripWorkSession(
      state.workSessions,
      sessionId,
      () => workRemoved = true,
    );
    final pinned = state.pinnedSessionIds.contains(sessionId)
        ? state.pinnedSessionIds.where((id) => id != sessionId).toList()
        : null;
    if (removed || workRemoved || pinned != null) {
      state = state.copyWith(
        projects: removed ? projects : null,
        workSessions: workRemoved ? workSessions : null,
        pinnedSessionIds: pinned,
      );
      if (pinned != null) _persistPinnedSessions();
    }
    if (fixtureMode) return;
    _mutate(
      'session.set',
      {'sessionId': sessionId, 'archived': true},
      onSuccess: () => unawaited(refresh()),
      onFailure: () {
        // 归档失败：别拿整份 `state` 快照回滚（会盖掉这几秒里别的本地动作），
        // 拉一拍权威清单让它自己回来。写锁挡下的这一拍会在 [_write] 收尾补上。
        if (ref.mounted) unawaited(refresh());
      },
    );
  }

  /// 恢复归档会话（设置 · 归档页那颗 `archive-restore`）。
  void unarchiveSession(String sessionId, {void Function()? onSuccess}) =>
      _mutate(
        'session.set',
        {'sessionId': sessionId, 'archived': false},
        onSuccess: () {
          unawaited(refresh());
          onSuccess?.call();
        },
      );

  /// 删除：只对**已归档**的会话成立（活跃会话会被 daemon 拒掉），且不可逆。
  void deleteSession(String sessionId, {void Function()? onSuccess}) => _mutate(
    'session.del',
    {'sessionId': sessionId},
    onSuccess: () {
      unawaited(ref.read(openUiBookProvider(sessionId)).forget());
      unawaited(refresh());
      onSuccess?.call();
    },
  );

  /// 删除全部已归档会话（设置 · 归档页那颗 `删除全部`）。
  ///
  /// 一次写队列里逐条 `session.delete`，最后统一刷新一次 —— 别让 N 条删除
  /// 触发 N 次清单请求。某条失败就停，前面删掉的已经不可逆。
  Future<bool> deleteArchivedSessions(Iterable<String> sessionIds) {
    final ids = sessionIds.toList(growable: false);
    final host = _hostId;
    if (ids.isEmpty) return Future.value(true);
    return _write((repository) async {
      for (final id in ids) {
        await repository.mutate('session.del', {'sessionId': id});
        if (ref.mounted && host == _hostId) {
          await ref.read(openUiBookProvider(id)).forget();
        }
      }
    }, onSuccess: () => unawaited(refresh()));
  }
}
