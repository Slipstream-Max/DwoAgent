part of '../shell_controller.dart';

mixin _ShellTabsLayoutMixin on _ShellControllerBase {
  /// `list-tree`：会话视图 ⇄ 分区视图。
  void toggleListMode() => state = state.copyWith(
    listMode: state.listMode == ShellListMode.sessions
        ? ShellListMode.sections
        : ShellListMode.sessions,
  );

  /// 拖侧栏右缘：宽度夹在 [min, max] 之间；已经在边界上就不再动（省一次重建）。
  void resizeSidebar(double width) {
    final clamped = width
        .clamp(DwoMetrics.shellSidebarMinWidth, DwoMetrics.shellSidebarMaxWidth)
        .toDouble();
    if (clamped == state.sidebarWidth) return;
    state = state.copyWith(sidebarWidth: clamped);
  }

  /// 收起 / 展开侧栏。宽度留着，展开时原样回来。
  void toggleSidebar() => state = state.copyWith(
    sidebarHidden: !state.sidebarHidden,
    clearPopup: true,
  );

  /// 打开侧栏左上角那颗搜索图标对应的 Spotlight 面板。
  void openSearch() {
    if (state.searchOpen) return;
    state = state.copyWith(
      searchOpen: true,
      clearPopup: true,
      clearDialog: true,
      clearDialogSection: true,
    );
  }

  /// 收起搜索面板。
  void closeSearch() {
    if (!state.searchOpen) return;
    state = state.copyWith(searchOpen: false);
  }

  /// 点会话行：高亮它，并把它的 Tab 打开 / 切过去。
  @override
  void openSession(ShellSession session) {
    if (!fixtureMode &&
        !(_inventory?.sessions.containsKey(session.id) ?? false)) {
      return;
    }
    SessionSeen.mark(
      session.id,
      session.finishedAtMs ?? DateTime.now().millisecondsSinceEpoch,
    );
    _openTab(
      sessionId: session.id,
      title: session.title,
      hasConversation:
          session.hasConversation || _conversationIds.contains(session.id),
    );
    _syncActiveConfig();
  }

  /// 摆在眼前的会话算「已读」：行尾那颗点只提醒**没看过**的那几条。
  ///
  /// 侧栏行自己也会顺手记一次（`_showsRowDot`）；这里补的是行没被构建出来的
  /// 情况 —— 项目 / 分区收着、侧栏收起来的时候。会话清单刷新、切 Tab、从
  /// 导航页 / 设置页退回会话，都顺手对一遍。
  @override
  void _markVisibleSessionSeen() {
    if (mobileHomeVisible) return;
    final id = state.activeTab?.sessionId;
    if (id == null || !state.isSessionVisible(id)) return;
    final finishedAt =
        _inventory?.sessions[id]?.finishedAtMs ??
        _findWorkSession(state.workSessions, id)?.finishedAtMs;
    if (finishedAt != null) SessionSeen.mark(id, finishedAt);
  }

  /// 用户在工作区里发出第一条消息 —— **会话到这一刻才真正建出来**（见
  /// [createUnassignedSession] 那段），建完把那张「还没开口」的标签顶掉。
  ///
  /// 有项目就挂到它第一个分区下面（后端 `session.new` 带 `project_id` / `cwd`
  /// 那条路，Host 按 `order` 排在前面的分区）；「不选择项目」走 managed workspace
  /// 那条（`Work` 范围的 `未分类会话`）。两种情况都把范围切到会话落地的那个范围
  /// —— 不然刚建出来的会话在侧栏里根本看不见。
  @override
  void startSession({required String title}) {
    if (!fixtureMode) {
      unawaited(ensureActiveSession(title: title));
      return;
    }
    // hero 上选的项目（`NewSessionBody` 读的是同一份状态）。
    final projectName = ref.read(newSessionProjectProvider);
    final project = state.projects
        .where((item) => item.name == projectName)
        .firstOrNull;

    if (project == null) {
      createUnassignedSession();
      final session = state.workSessions.last;
      _openTab(
        sessionId: session.id,
        title: title,
        hasConversation: true,
        replaceNewSession: true,
      );
      return;
    }

    final session = ShellSession(
      id: 'session-${_uuidV4()}',
      title: title,
      hasConversation: true,
    );

    // 新会话落哪个分区：**hero 里选的那个**（`newSessionSectionProvider`）——
    // 看板列尾那颗「新建会话」就是先把 hero 切到那一列、再开一张空态 Tab 的。
    // 名字对不上（`NewSessionSection` 的初值 `看板分区` 根本不在任何项目里）
    // 就退回第一个分区：后端 `session.new` 不带 `section_id` 时也是这条语义
    // （Host 按 `order` 排在最前那个分区）。
    final sectionName = ref.read(newSessionSectionProvider);
    final landingId =
        project.sections
            .where((section) => section.name == sectionName)
            .firstOrNull
            ?.id ??
        project.sections.firstOrNull?.id;

    state = state.copyWith(
      projects: [
        for (final item in state.projects)
          item.id == project.id
              ? item.copyWith(
                  // 项目里一个分区都没有（理论上不会：`createProject` 会补一个
                  // 默认分区）就现补一个，别让这条会话没地方挂。
                  sections: item.sections.isEmpty
                      ? [
                          ShellSection(
                            id: 'section-${_uuidV4()}',
                            name: shellDefaultSectionName,
                            color: shellDefaultSectionColor,
                            sessions: [session],
                          ),
                        ]
                      : [
                          for (final section in item.sections)
                            section.id == landingId
                                ? section.copyWith(
                                    sessions: [...section.sessions, session],
                                  )
                                : section,
                        ],
                )
              : item,
      ],
      scope: ShellScope.sessions,
      clearNav: true,
    );
    _openTab(
      sessionId: session.id,
      title: title,
      hasConversation: true,
      replaceNewSession: true,
    );
  }

  /// 把一个会话挂成 Tab（已经开着就切过去）。
  ///
  /// [replaceNewSession] 是给「发出第一条消息」用的：用户正好停在「还没开口的新
  /// 会话」那张标签上时，把它**顶替**掉（id 留着）—— 发完看到的是同一张标签，
  /// 只是从空态变成了对话，而不是旁边又多冒出来一张。
  @override
  void _openTab({
    required String sessionId,
    required String title,
    required bool hasConversation,
    bool replaceNewSession = false,
  }) {
    final existing = state.tabs
        .where(
          (tab) =>
              tab.kind == ShellTabKind.session && tab.sessionId == sessionId,
        )
        .firstOrNull;
    if (existing != null) {
      _focusTab(existing.id);
      return;
    }

    final placeholder = replaceNewSession ? state.activeTab : null;
    final replacing =
        placeholder != null && placeholder.kind == ShellTabKind.newSession;
    final tab = ShellTab(
      id: replacing ? placeholder.id : 'tab-${++_tabSeq}',
      kind: ShellTabKind.session,
      title: title,
      sessionId: sessionId,
      hasConversation: hasConversation,
      persistent:
          _inventory?.sessions[sessionId]?.persistent ??
          (replaceNewSession && state.persistent),
    );
    state = state.copyWith(
      tabs: replacing
          ? [
              for (final item in state.tabs)
                if (item.id == tab.id) tab else item,
            ]
          : [...state.tabs, tab],
      activeTabId: tab.id,
      selectedSessionId: sessionId,
      clearNav: true,
      // 打开会话的语义同样是「去这个会话」：设置模式一并退出。
      clearSettings: true,
      clearPopup: true,
    );
  }

  /// 收起 / 展开一个项目（项目行行首那颗 chevron）。
  ///
  /// 收起时它下面的分区 / 会话全都不进 widget 树，展开时原样回来。
  void toggleProject(String id) => state = state.copyWith(
    projects: [
      for (final project in state.projects)
        project.id == id
            ? project.copyWith(expanded: !project.expanded)
            : project,
    ],
  );

  /// 展开 / 收起一个分区。
  void toggleSection(String id) => state = state.copyWith(
    projects: [
      for (final project in state.projects)
        project.copyWith(
          sections: [
            for (final section in project.sections)
              section.id == id
                  ? section.copyWith(expanded: !section.expanded)
                  : section,
          ],
        ),
    ],
  );

  /// 收起 / 展开一条会话的子会话（会话视图与「会话」组里那个 chevron）。
  void toggleSession(String id) => state = state.copyWith(
    projects: [
      for (final project in state.projects)
        project.copyWith(
          sections: [
            for (final section in project.sections)
              section.copyWith(
                sessions: _toggleSessionIn(section.sessions, id),
              ),
          ],
        ),
    ],
    workSessions: _toggleWorkSessionIn(state.workSessions, id),
  );

  List<ShellSession> _toggleSessionIn(
    List<ShellSession> sessions,
    String id,
  ) => [
    for (final session in sessions)
      session.id == id
          ? session.copyWith(expanded: !session.expanded)
          : session.copyWith(children: _toggleSessionIn(session.children, id)),
  ];

  List<ShellWorkSession> _toggleWorkSessionIn(
    List<ShellWorkSession> sessions,
    String id,
  ) => [
    for (final session in sessions)
      session.id == id
          ? session.copyWith(expanded: !session.expanded)
          : session.copyWith(
              children: _toggleWorkSessionIn(session.children, id),
            ),
  ];

  /// 看板里那颗 `N agent` 的 tag（会话那屏行首那颗箭头也走它）：把这一段子
  /// 会话摊开 / 收起 —— **不动侧栏那棵树**，两边各管各的。
  void toggleBoardSession(String id) => state = state.copyWith(
    projects: [
      for (final project in state.projects)
        project.copyWith(
          sections: [
            for (final section in project.sections)
              section.copyWith(
                sessions: _toggleBoardSessionIn(section.sessions, id),
              ),
          ],
        ),
    ],
  );

  // ── Tabs ──────────────────────────────────────────────────────────────

  @override
  void selectTab(String id) {
    _focusTab(id);
  }

  void _focusTab(String id) {
    // 单窗格只是「点开分屏按钮、还没拖入第二个会话」的临时编辑态：
    // 焦点一旦离开它，就不能留下一个单会话的假分组。
    final splitGroups = [
      for (final group in state.splitGroups)
        if (group.paneCount > 1 || group.contains(id)) group,
    ];
    state = state.copyWith(
      splitGroups: splitGroups,
      activeTabId: id,
      selectedSessionId: _sessionOf(id),
      // 看板那张 Tab 不挂会话：切过去时侧栏里那条高亮得灭掉，不然「选中的会话」
      // 和眼前这一页对不上。
      clearSelectedSession: _sessionOf(id) == null,
      clearNav: true,
      // 点 Tab 的语义是「去这个会话」：设置模式一起退掉。
      clearSettings: true,
      clearPopup: true,
    );
    _markVisibleSessionSeen();
    _syncActiveConfig();
  }

  /// `+`：开一个还没开口的新会话 Tab。
  ///
  /// 模型 / 档位从 daemon 配置的默认起步，**不继承**上一条会话 —— 否则用户在
  /// 设置里把默认模型换成 flash，点 `+` 还是上一条会话的模型。
  @override
  void addTab() {
    final directory = ref.read(sessionModelDirectoryProvider).asData?.value;
    final defaults = _newSessionDefaults(directory);
    final noModels =
        !fixtureMode &&
        directory != null &&
        directory.models.isEmpty &&
        directory.defaultModel.isEmpty;
    final tab = ShellTab(
      id: 'tab-${++_tabSeq}',
      kind: ShellTabKind.newSession,
      title: DwoL10n.translate('新会话'),
      model: defaults?.model,
      reasoning: defaults?.reasoning,
    );
    state = state.copyWith(
      tabs: [...state.tabs, tab],
      activeTabId: tab.id,
      clearSelectedSession: true,
      clearNav: true,
      clearSettings: true,
      // `copyWith` 传 null 保留原值：目录没到（未连接 / 老 daemon）时保持现状；
      // 目录已明确无任何可用模型时清空残留配置。
      model: noModels ? '' : defaults?.model,
      reasoning: noModels
          ? ShellReasoning.none
          : (defaults?.reasoning ??
                (fixtureMode
                    ? null
                    : _resolveReasoningFor(
                        directory,
                        state.model,
                        current: state.reasoning,
                        allowDaemonDefault: true,
                      ))),
    );
  }

  /// 关掉一个 Tab；关的是当前 Tab 就顺延到右边（没有就往左）。
  ///
  /// **不动 `nav`**：关 Tab 不是「去某个会话」。在工具页顺手关掉一条会话 Tab
  /// 不该把人从工具页踢出去（`activeTabId` 该顺延就顺延，切回会话时看到的就是
  /// 顺延之后那条）。
  @override
  void closeTab(String id) {
    final index = state.tabs.indexWhere((tab) => tab.id == id);
    if (index < 0) return;
    final tabs = [...state.tabs]..removeAt(index);
    final splitGroups = _pruneSplitGroups(state.splitGroups, tabs);
    final previousActive = state.activeTabId;
    final keepActive = previousActive != id
        ? tabs.where((tab) => tab.id == previousActive).firstOrNull
        : null;
    final group = state.workspace.containing(id);
    final remaining = group?.tabs.where((t) => t != id).toList() ?? [];
    final neighbor = remaining.isEmpty
        ? null
        : remaining[group!.tabs.indexOf(id).clamp(0, remaining.length - 1)];
    final next =
        keepActive ??
        tabs.where((t) => t.id == neighbor).firstOrNull ??
        (tabs.isEmpty
            ? null
            : tabs[index < tabs.length ? index : tabs.length - 1]);

    if (previousActive != id) {
      state = state.copyWith(tabs: tabs, splitGroups: splitGroups);
      return;
    }

    // 走 `copyWith`：以后往 state 里加字段不用回来补这里（漏一个就悄悄重置了）。
    state = state.copyWith(
      tabs: tabs,
      splitGroups: splitGroups,
      activeTabId: next?.id,
      clearActiveTab: next == null,
      selectedSessionId: next == null ? null : _sessionIn(tabs, next.id),
      clearSelectedSession: next?.sessionId == null,
      clearPopup: true,
    );
    _syncActiveConfig();
  }

  /// 拖拽 Tab 换顺序。
  ///
  /// `ReorderableListView.onReorderItem` 已经把「向下拖时先移除再插入」的
  /// 下标调好了，这里直接按最终位置插入。当前选中的 Tab 不跟着挪 ——
  /// 这条只改排列，不改选择。
  void moveTab(int oldIndex, int newIndex) {
    final length = state.tabs.length;
    if (oldIndex < 0 || oldIndex >= length) return;
    if (newIndex < 0 || newIndex >= length || newIndex == oldIndex) return;
    final tabs = [...state.tabs];
    final tab = tabs.removeAt(oldIndex);
    tabs.insert(newIndex, tab);
    reorderTabs(tabs.map((t) => t.id).toList());
  }

  /// 标签条把「一个分屏组」当成一个整体拖动后，按整组顺序重排所有 Tab。
  void reorderTabs(List<String> orderedIds) {
    final byId = {for (final tab in state.tabs) tab.id: tab};
    final next = [
      for (final id in orderedIds)
        if (byId[id] != null) byId[id]!,
    ];
    if (next.length != state.tabs.length) return;
    state = state.copyWith(
      tabs: next,
      workspace: state.workspace.transform(
        (g) => WorkspaceGroup(
          g.id,
          orderedIds.where(g.tabs.contains).toList(),
          g.selected,
        ),
      ),
    );
  }

  // ── 分屏 ─────────────────────────────────────────────────────────────

  /// Tab 左上角那颗分屏按钮。
  ///
  /// 第一次点：以这张 Tab 为锚点进入「分屏编辑」（可以拖其它 Tab 进来）；
  /// 多窗格分组再点一次：固定 / 重新进入可调节状态。
  void toggleSplit(String tabId) {
    final tab = state.tabs.where((item) => item.id == tabId).firstOrNull;
    if (tab == null || tab.kind == ShellTabKind.board) return;

    final group = state.splitGroupFor(tabId);
    if (group == null) {
      startSplit(tabId);
      return;
    }

    if (group.locked) {
      _setSplitLock(group, false, preferredTabId: tabId);
      return;
    }
    if (group.paneCount <= 1) {
      state = state.copyWith(
        splitGroups: [
          for (final item in state.splitGroups)
            if (item.anchorTabId != group.anchorTabId) item,
        ],
        activeTabId: tabId,
        selectedSessionId: tab.sessionId,
        clearSelectedSession: tab.sessionId == null,
        clearNav: true,
        clearSettings: true,
        clearPopup: true,
      );
      _syncActiveConfig();

      return;
    }

    _setSplitLock(group, true, preferredTabId: tabId);
  }

  void _setSplitLock(
    ShellSplitGroup group,
    bool locked, {
    String? preferredTabId,
  }) {
    final currentActive = state.activeTabId;
    final targetId = preferredTabId != null && group.contains(preferredTabId)
        ? preferredTabId
        : currentActive != null && group.contains(currentActive)
        ? currentActive
        : group.tabIds.firstOrNull;
    if (targetId == null) return;
    final tab = state.tabs.where((item) => item.id == targetId).firstOrNull;
    if (tab == null) return;
    state = state.copyWith(
      splitGroups: _replaceSplitGroup(group.copyWith(locked: locked)),
      activeTabId: tab.id,
      selectedSessionId: tab.sessionId,
      clearSelectedSession: tab.sessionId == null,
      clearNav: true,
      clearSettings: true,
      clearPopup: true,
    );
    _syncActiveConfig();
  }

  /// 以 [tabId] 为第一个窗格开启分屏编辑。
  ///
  /// 真正的多窗格分组（2~4 个）都会保留；上一次没拖入任何会话的空草稿
  /// 会在开新草稿时被清掉，避免同时堆一堆只有一个窗格的「假分组」。
  void startSplit(String tabId) {
    final tab = state.tabs.where((item) => item.id == tabId).firstOrNull;
    if (tab == null || tab.kind == ShellTabKind.board) return;

    final groups = [
      for (final group in state.splitGroups)
        if (group.paneCount > 1) group,
      ShellSplitGroup.single(tabId),
    ];
    state = state.copyWith(
      splitGroups: groups,
      activeTabId: tabId,
      selectedSessionId: tab.sessionId,
      clearSelectedSession: tab.sessionId == null,
      clearNav: true,
      clearSettings: true,
      clearPopup: true,
    );
    _syncActiveConfig();
  }

  /// 这个 Tab 现在能不能被拖进分屏。
  bool canAddTabToSplit(String tabId, {String? groupId}) {
    final group = _splitGroupByKey(groupId);
    final tab = state.tabs.where((item) => item.id == tabId).firstOrNull;
    return group != null &&
        !group.locked &&
        group.paneCount < 4 &&
        tab != null &&
        tab.kind != ShellTabKind.board &&
        !state.splitGroups.any((item) => item.contains(tabId));
  }

  /// 把标签条上的另一张 Tab 拖进分屏里的 [slot]。
  void addTabToSplit(String tabId, ShellSplitSlot slot, {String? groupId}) {
    final group = _splitGroupByKey(groupId);
    if (group == null) return;
    if (!canAddTabToSplit(tabId, groupId: group.anchorTabId)) return;
    final next = group.addPane(tabId, slot);
    if (identical(next, group)) return;

    final tab = state.tabs.where((item) => item.id == tabId).first;
    state = state.copyWith(
      splitGroups: _replaceSplitGroup(next),
      activeTabId: tabId,
      selectedSessionId: tab.sessionId,
      clearSelectedSession: tab.sessionId == null,
      clearNav: true,
      clearSettings: true,
      clearPopup: true,
    );
    _syncActiveConfig();
  }

  /// 顶部合并 Tab 里把一张会话拖到另一张上：交换两个窗格的位置。
  ///
  /// 只交换槽位，不改左右列各有几个窗格，所以 3 窗格 / 4 窗格的形状不变。
  void swapSplitTabs(String groupId, String tabId, String otherTabId) {
    if (tabId == otherTabId) return;
    final group = _splitGroupByKey(groupId);
    if (group == null ||
        !group.contains(tabId) ||
        !group.contains(otherTabId)) {
      return;
    }
    final left = [...group.leftTabs];
    final right = [...group.rightTabs];
    final leftA = left.indexOf(tabId);
    final leftB = left.indexOf(otherTabId);
    final rightA = right.indexOf(tabId);
    final rightB = right.indexOf(otherTabId);
    if (leftA >= 0 && leftB >= 0) {
      left[leftA] = otherTabId;
      left[leftB] = tabId;
    } else if (rightA >= 0 && rightB >= 0) {
      right[rightA] = otherTabId;
      right[rightB] = tabId;
    } else if (leftA >= 0 && rightB >= 0) {
      left[leftA] = otherTabId;
      right[rightB] = tabId;
    } else if (rightA >= 0 && leftB >= 0) {
      right[rightA] = otherTabId;
      left[leftB] = tabId;
    }
    final next = group.copyWith(leftTabs: left, rightTabs: right);
    final members = [
      for (final id in next.tabIds)
        state.tabs.where((tab) => tab.id == id).firstOrNull,
    ].whereType<ShellTab>().toList();
    final firstIndex = state.tabs.indexWhere((tab) => group.contains(tab.id));
    final others = [
      for (final tab in state.tabs)
        if (!group.contains(tab.id)) tab,
    ];
    final tabs = members.length == next.paneCount && firstIndex >= 0
        ? [...others.take(firstIndex), ...members, ...others.skip(firstIndex)]
        : state.tabs;
    state = state.copyWith(tabs: tabs, splitGroups: _replaceSplitGroup(next));
  }

  /// 拖分割线：只改比例，不动窗格归属。
  void setSplitRatios({
    String? groupId,
    double? columnRatio,
    double? rowRatio,
  }) {
    final group = _splitGroupByKey(groupId);
    if (group == null) return;
    state = state.copyWith(
      splitGroups: _replaceSplitGroup(
        group.copyWith(
          columnRatio: columnRatio
              ?.clamp(
                DwoMetrics.shellSplitMinRatio,
                DwoMetrics.shellSplitMaxRatio,
              )
              .toDouble(),
          rowRatio: rowRatio
              ?.clamp(
                DwoMetrics.shellSplitMinRatio,
                DwoMetrics.shellSplitMaxRatio,
              )
              .toDouble(),
        ),
      ),
    );
  }

  /// 右键分屏按钮确认后的「取消分组」。
  void ungroupSplit([String? groupId]) {
    final group = _splitGroupByKey(groupId);
    if (group == null) return;
    state = state.copyWith(
      splitGroups: [
        for (final item in state.splitGroups)
          if (item.anchorTabId != group.anchorTabId) item,
      ],
    );
  }

  ShellSplitGroup? _splitGroupByKey(String? key) {
    if (key == null) return state.splitGroup;
    for (final group in state.splitGroups) {
      if (group.anchorTabId == key || group.contains(key)) return group;
    }
    return null;
  }

  List<ShellSplitGroup> _replaceSplitGroup(ShellSplitGroup next) => [
    for (final group in state.splitGroups)
      if (group.anchorTabId == next.anchorTabId) next else group,
  ];

  @override
  List<ShellSplitGroup> _pruneSplitGroups(
    List<ShellSplitGroup> groups,
    List<ShellTab> tabs,
  ) {
    final valid = {
      for (final tab in tabs)
        if (tab.kind != ShellTabKind.board) tab.id,
    };
    final next = <ShellSplitGroup>[];
    for (final group in groups) {
      final pruned = group.prune(valid);
      if (pruned != null) next.add(pruned);
    }
    return next;
  }

  String? _sessionOf(String tabId) {
    return _sessionIn(state.tabs, tabId);
  }

  String? _sessionIn(List<ShellTab> tabs, String tabId) {
    for (final tab in tabs) {
      if (tab.id == tabId) return tab.sessionId;
    }
    return null;
  }

  List<ShellSession> _toggleBoardSessionIn(
    List<ShellSession> sessions,
    String id,
  ) => [
    for (final session in sessions)
      session.id == id
          ? session.copyWith(boardExpanded: !session.boardExpanded)
          : session.copyWith(
              children: _toggleBoardSessionIn(session.children, id),
            ),
  ];
}
