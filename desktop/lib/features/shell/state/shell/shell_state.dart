part of '../shell_controller.dart';

@immutable
class ShellState {
  const ShellState({
    this.settingsSection,
    required this.scope,
    required this.projects,
    required this.tabs,
    this.splitGroups = const [],
    this.workspace = const WorkspaceGroup.empty(),
    required this.activeTabId,
    required this.selectedSessionId,
    required this.nav,
    required this.popup,
    this.projectMenuId,
    this.sessionMenuId,
    required this.modelStage,
    required this.policy,
    this.welcomePersistent = false,
    required this.reasoning,
    required this.model,
    required this.modelQuery,
    required this.listMode,
    required this.sidebarWidth,
    required this.sidebarHidden,
    required this.searchOpen,
    required this.dialog,
    required this.dialogInstance,
    required this.boardSection,
    this.dialogProjectId,
    required this.dialogSectionId,
    required this.workSessions,
    required this.projectsExpanded,
    required this.sessionsExpanded,
    this.pinnedSessionIds = const [],
  });

  final ShellScope scope;
  final List<ShellProject> projects;
  final List<ShellTab> tabs;
  final WorkspaceNode workspace;
  Set<String> get subscribedIds => {
    for (final t in tabs) ...[
      if (t.sessionId != null) t.sessionId!,
      if (t.ownerId != null) t.ownerId!,
    ],
  };

  /// 同时存在的分屏分组。一个 Tab 最多属于一个分组；分组之间互不影响。
  ///
  /// 这里可以有空草稿（只放了一个窗格、还没拖入第二个会话）—— 它只活在
  /// 编辑态，再按一次分屏按钮会消失。
  final List<ShellSplitGroup> splitGroups;

  /// 当前 Tab；没有 Tab 时为 null（`04 Settings` 那种「只有 +」的形态）。
  final String? activeTabId;

  /// 侧栏里高亮的会话行。
  final String? selectedSessionId;

  /// 当前打开的是哪一项侧栏导航；null = 画当前 Tab 的会话。
  final ShellNav? nav;

  /// 非 null 就是「设置模式」：侧栏换成那四块，工作区画设置页。
  final SettingsSection? settingsSection;

  final ShellPopupAnchor? popup;

  /// 项目行 `⋯` 菜单正对着哪个项目（`ShellPopup.projectMenu` 用）。
  final String? projectMenuId;

  /// 会话行右键菜单正对着哪条会话（`ShellPopup.sessionMenu` 用）。
  final String? sessionMenuId;
  final ModelPanelStage modelStage;
  final ShellPolicy policy;

  /// The welcome screen can send a first prompt before a tab exists.
  final bool welcomePersistent;
  bool get persistent => activeTab?.persistent ?? welcomePersistent;

  final ShellReasoning reasoning;
  final String model;

  /// 模型列表顶上那个搜索框里的词。
  final String modelQuery;

  /// 侧栏列表的排法：默认平铺会话，`list-tree` 按钮切到按分区分组。
  final ShellListMode listMode;

  /// 侧栏宽度：可拖拽调宽（`shellSidebarMinWidth` ~ `shellSidebarMaxWidth`）。
  /// 收起时保留，展开原样回来。
  final double sidebarWidth;

  /// 侧栏是否收起。收起后 Titlebar 那块只剩「展开侧栏」按钮。
  final bool sidebarHidden;

  /// Spotlight 式全局搜索面板是否打开。
  ///
  /// 它盖在整个壳层之上（`SpotlightOverlay`），打开时先收起浮层和对话框，
  /// 免得三层模态叠在一起。
  final bool searchOpen;

  /// 当前打开的对话框（「新建项目」/「新建分区」）；没有时为 null。
  ///
  /// 和 [popup] 互斥：浮层和对话框都是整窗那一层，同时开着会叠在一起。
  final ShellDialog? dialog;

  /// 对话框每打开一次 +1。
  ///
  /// 写请求是异步的：保存分区时用户可能已经关掉弹层、又开了另一个。回复
  /// 回来时拿这个序号认一下，只关「自己打开的那一次」，别把后来开的关掉。
  final int dialogInstance;

  /// 看板页现在停在哪一屏（看板 / 会话 / 规则）。
  final ShellBoardSection boardSection;

  /// 「分区设置」对话框正在改哪个分区。
  ///
  /// 分区 id 是 `section-<uuid v4>`，全局唯一，所以只存 id 就够 ——
  /// 弹层自己从 [projects] 里把它属于哪个项目找出来。
  final String? dialogSectionId;

  /// 「项目设置」对话框正在改哪个项目。
  final String? dialogProjectId;

  /// 没有项目归属的会话 —— `Sessions` 页「会话」那一组。
  final List<ShellWorkSession> workSessions;

  /// 「项目」分组标题行收起了没有（收起 = 下面所有项目整组不进树）。
  ///
  /// 跟单个项目的 [ShellProject.expanded] 各管各的：标题行管整组，项目行管自己
  /// 那一棵树。
  final bool projectsExpanded;

  /// 「会话」分组标题行收起了没有（收起 = 没有项目归属的那串会话不进树）。
  final bool sessionsExpanded;

  /// 用户置顶的会话 id（按置顶先后）。
  ///
  /// 画在「收件箱」入口下面那一组；真正渲染时按 id 从项目树 / 未分类会话里
  /// 找当前标题和状态，找不到的（已删除 / 别的设备上的）只是不画。
  final List<String> pinnedSessionIds;

  ShellTab? get activeTab {
    for (final tab in tabs) {
      if (tab.id == activeTabId) return tab;
    }
    return null;
  }

  /// 当前工作区应该显示的分组：只认当前 Tab 所在的那一个。
  ShellSplitGroup? get splitGroup {
    final id = activeTabId;
    return id == null ? null : splitGroupFor(id);
  }

  /// [tabId] 所在的分组；没有返回 null。
  ShellSplitGroup? splitGroupFor(String tabId) {
    for (final group in splitGroups) {
      if (group.contains(tabId)) return group;
    }
    return null;
  }

  /// 当前会话是否已经有对话。
  bool get activeHasConversation => activeTab?.hasConversation ?? false;

  /// 这条会话此刻是不是真的摆在眼面前 —— 工作区正画着它，没被导航页 / 设置页
  /// 顶掉；它是活动 Tab 的会话，或者它在分屏的某个窗格里。
  ///
  /// 行尾那颗「回合结束」的状态点只对**没摆在眼前**的会话画：正在看的这条
  /// 不该自己给自己点一颗未读点（见 `showsTurnDot` / `_showsRowDot`）。
  bool isSessionVisible(String sessionId) {
    if (nav != null || settingsSection != null) return false;
    if (activeTab?.sessionId == sessionId || activeTab?.ownerId == sessionId) {
      return true;
    }
    for (final tab in tabs) {
      if ((tab.ownerId == sessionId || tab.sessionId == sessionId) &&
          workspace.containing(tab.id)?.selected == tab.id) {
        return true;
      }
    }
    final group = splitGroup;
    if (group == null) return false;
    for (final tabId in group.tabIds) {
      for (final tab in tabs) {
        if (tab.id == tabId && tab.sessionId == sessionId) return true;
      }
    }
    return false;
  }

  /// 按「置顶先后」解析出来的会话：项目树里的和未分类会话都算。
  List<ShellSession> get pinnedSessions {
    final result = <ShellSession>[];
    for (final id in pinnedSessionIds) {
      final session = sessionById(id);
      if (session != null) result.add(session);
    }
    return result;
  }

  /// 全项目 + 未分类会话里按 id 找一条会话（含各层子会话）。
  ShellSession? sessionById(String id) {
    ShellSession? found;
    void walk(Iterable<ShellSession> sessions) {
      for (final session in sessions) {
        if (found != null) return;
        if (session.id == id) {
          found = session;
          return;
        }
        walk(session.children);
      }
    }

    for (final project in projects) {
      for (final section in project.sections) {
        walk(section.sessions);
      }
    }
    if (found != null) return found;
    return _findWorkSession(workSessions, id)?.toShell();
  }

  /// 查找某条子会话挂载的直接父会话（根会话返回 null）。
  ShellSession? parentSessionOf(String id) {
    ShellSession? found;
    void walk(Iterable<ShellSession> sessions) {
      for (final session in sessions) {
        if (found != null) return;
        if (session.children.any((child) => child.id == id)) {
          found = session;
          return;
        }
        walk(session.children);
      }
    }

    for (final project in projects) {
      for (final section in project.sections) {
        walk(section.sessions);
      }
    }
    if (found != null) return found;

    ShellWorkSession? workParent;
    void walkWork(Iterable<ShellWorkSession> sessions) {
      for (final session in sessions) {
        if (workParent != null) return;
        if (session.children.any((child) => child.id == id)) {
          workParent = session;
          return;
        }
        walkWork(session.children);
      }
    }

    walkWork(workSessions);
    return workParent?.toShell();
  }

  /// Whether any project or workspace session (including child sub-sessions)
  /// currently has an active turn running.
  bool get hasRunningSession {
    bool anyRunning(Iterable<ShellSession> sessions) {
      for (final session in sessions) {
        if (session.running || anyRunning(session.children)) return true;
      }
      return false;
    }

    for (final project in projects) {
      for (final section in project.sections) {
        if (anyRunning(section.sessions)) return true;
      }
    }

    bool anyWorkRunning(Iterable<ShellWorkSession> sessions) {
      for (final session in sessions) {
        if (session.running || anyWorkRunning(session.children)) return true;
      }
      return false;
    }

    return anyWorkRunning(workSessions);
  }

  ShellState copyWith({
    SettingsSection? settingsSection,
    bool clearSettings = false,
    ShellScope? scope,
    List<ShellProject>? projects,
    List<ShellTab>? tabs,
    WorkspaceNode? workspace,
    List<ShellSplitGroup>? splitGroups,
    String? activeTabId,
    bool clearActiveTab = false,
    String? selectedSessionId,
    bool clearSelectedSession = false,
    ShellNav? nav,
    bool clearNav = false,
    ShellPopupAnchor? popup,
    bool clearPopup = false,
    String? projectMenuId,
    String? sessionMenuId,
    ModelPanelStage? modelStage,
    ShellPolicy? policy,
    bool? welcomePersistent,
    ShellReasoning? reasoning,
    String? model,
    String? modelQuery,
    ShellListMode? listMode,
    double? sidebarWidth,
    bool? sidebarHidden,
    bool? searchOpen,
    ShellDialog? dialog,
    int? dialogInstance,
    bool clearDialog = false,
    ShellBoardSection? boardSection,
    String? dialogProjectId,
    bool clearDialogProject = false,
    String? dialogSectionId,
    bool clearDialogSection = false,
    List<ShellWorkSession>? workSessions,
    bool? projectsExpanded,
    bool? sessionsExpanded,
    List<String>? pinnedSessionIds,
  }) => ShellState(
    settingsSection: clearSettings
        ? null
        : (settingsSection ?? this.settingsSection),
    scope: scope ?? this.scope,
    projects: projects ?? this.projects,
    tabs: tabs ?? this.tabs,
    workspace:
        workspace ??
        (tabs == null && activeTabId == null
            ? this.workspace
            : this.workspace.reconcile(
                (tabs ?? this.tabs).map((t) => t.id),
                this.activeTabId,
                clearActiveTab ? null : activeTabId ?? this.activeTabId,
              )),
    splitGroups: splitGroups ?? this.splitGroups,
    activeTabId: clearActiveTab ? null : (activeTabId ?? this.activeTabId),
    selectedSessionId: clearSelectedSession
        ? null
        : (selectedSessionId ?? this.selectedSessionId),
    nav: clearNav ? null : (nav ?? this.nav),
    popup: clearPopup ? null : (popup ?? this.popup),
    projectMenuId: projectMenuId ?? this.projectMenuId,
    sessionMenuId: sessionMenuId ?? this.sessionMenuId,
    modelStage: modelStage ?? this.modelStage,
    policy: policy ?? this.policy,
    welcomePersistent: (tabs ?? this.tabs).isEmpty
        ? (welcomePersistent ?? this.welcomePersistent)
        : false,
    reasoning: reasoning ?? this.reasoning,
    model: model ?? this.model,
    modelQuery: modelQuery ?? this.modelQuery,
    listMode: listMode ?? this.listMode,
    sidebarWidth: sidebarWidth ?? this.sidebarWidth,
    sidebarHidden: sidebarHidden ?? this.sidebarHidden,
    searchOpen: searchOpen ?? this.searchOpen,
    dialog: clearDialog ? null : (dialog ?? this.dialog),
    dialogInstance: dialogInstance ?? this.dialogInstance,
    boardSection: boardSection ?? this.boardSection,
    dialogProjectId: clearDialogProject
        ? null
        : (dialogProjectId ?? this.dialogProjectId),
    dialogSectionId: clearDialogSection
        ? null
        : (dialogSectionId ?? this.dialogSectionId),
    workSessions: workSessions ?? this.workSessions,
    projectsExpanded: projectsExpanded ?? this.projectsExpanded,
    sessionsExpanded: sessionsExpanded ?? this.sessionsExpanded,
    pinnedSessionIds: pinnedSessionIds ?? this.pinnedSessionIds,
  );
}

/// 生成一个 v4 uuid（RFC 4122）。
///
/// 后端的 id 全是 `<prefix>-<uuid v4>`（`session-…` / `project-…` / `section-…`），
/// 桌面端还没引 uuid 包，这里按同一条规则自己拼 —— 别换成时间戳：id 会写进
/// `runtime/workspaces/<session-id>` 这种路径，得跟后端一样是随机 uuid。
/// 从一棵会话树里摘掉某条会话（连着它下面的子会话）；别处原样留着。
///
/// 看板的拖拽（[ShellController.moveSession]）用它把卡片从原来那一列里拿掉
/// —— 写成一棵新树而不是原地改，`copyWith` 那条链才走得通。
List<ShellSession> _withoutSession(List<ShellSession> sessions, String id) {
  // 只复制通往被移动会话的路径。其他列继续使用原列表和已量过的卡片高度。
  for (var i = 0; i < sessions.length; i++) {
    final session = sessions[i];
    if (session.id == id) return [...sessions]..removeAt(i);
    if (session.children.isEmpty) continue;
    final children = _withoutSession(session.children, id);
    if (!identical(children, session.children)) {
      return [...sessions]..[i] = session.copyWith(children: children);
    }
  }
  return sessions;
}

/// 从会话树里摘掉一条会话：**不动子会话**——它们原地提升成根（daemon 的
/// `unassign_session` 只解除这一条的 assignment，树会按「父还在不在成员里」
/// 重新拼）。归档的乐观表现用它。
List<ShellSession> _stripSession(
  List<ShellSession> sessions,
  String id,
  void Function() onRemoved,
) {
  var changed = false;
  final next = <ShellSession>[];
  for (final session in sessions) {
    if (session.id == id) {
      changed = true;
      onRemoved();
      next.addAll(session.children);
      continue;
    }
    final children = _stripSession(session.children, id, onRemoved);
    if (identical(children, session.children)) {
      next.add(session);
    } else {
      changed = true;
      next.add(session.copyWith(children: children));
    }
  }
  return changed ? next : sessions;
}

/// 把一条会话插到列表里的 [index] 之前；`index == null` = 追加到末尾。
List<ShellSession> _insertAt(
  List<ShellSession> sessions,
  ShellSession session,
  int? index,
) {
  if (index == null) return [...sessions, session];
  final at = index.clamp(0, sessions.length);
  return [...sessions.take(at), session, ...sessions.skip(at)];
}

ShellWorkSession? _findWorkSession(
  Iterable<ShellWorkSession> sessions,
  String id,
) {
  for (final session in sessions) {
    if (session.id == id) return session;
    final nested = _findWorkSession(session.children, id);
    if (nested != null) return nested;
  }
  return null;
}

({String? parentId, int index})? _workSessionLocation(
  List<ShellWorkSession> sessions,
  String id, {
  String? parentId,
}) {
  for (var index = 0; index < sessions.length; index++) {
    final item = sessions[index];
    if (item.id == id) return (parentId: parentId, index: index);
    final nested = _workSessionLocation(item.children, id, parentId: item.id);
    if (nested != null) return nested;
  }
  return null;
}

List<ShellWorkSession> _withoutWorkSession(
  List<ShellWorkSession> sessions,
  String id,
) => [
  for (final session in sessions)
    if (session.id != id)
      session.copyWith(children: _withoutWorkSession(session.children, id)),
];

List<ShellWorkSession>? _insertWorkIntoParent(
  List<ShellWorkSession> sessions,
  String parentId,
  ShellWorkSession session,
  int? index,
) {
  for (var i = 0; i < sessions.length; i++) {
    final item = sessions[i];
    if (item.id == parentId) {
      return [
        ...sessions.take(i),
        item.copyWith(children: _insertWorkAt(item.children, session, index)),
        ...sessions.skip(i + 1),
      ];
    }
    final nested = _insertWorkIntoParent(
      item.children,
      parentId,
      session,
      index,
    );
    if (nested != null) {
      return [
        ...sessions.take(i),
        item.copyWith(children: nested),
        ...sessions.skip(i + 1),
      ];
    }
  }
  return null;
}

List<ShellWorkSession> _insertWorkAt(
  List<ShellWorkSession> sessions,
  ShellWorkSession session,
  int? index,
) {
  if (index == null) return [...sessions, session];
  final at = index.clamp(0, sessions.length);
  return [...sessions.take(at), session, ...sessions.skip(at)];
}

List<ShellWorkSession> _stripWorkSession(
  List<ShellWorkSession> sessions,
  String id,
  void Function() onRemoved,
) {
  var changed = false;
  final next = <ShellWorkSession>[];
  for (final session in sessions) {
    if (session.id == id) {
      changed = true;
      onRemoved();
      next.addAll(session.children);
      continue;
    }
    final children = _stripWorkSession(session.children, id, onRemoved);
    if (identical(children, session.children)) {
      next.add(session);
    } else {
      changed = true;
      next.add(session.copyWith(children: children));
    }
  }
  return changed ? next : sessions;
}

String _uuidV4() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40; // 版本 4
  bytes[8] = (bytes[8] & 0x3f) | 0x80; // 变体 10xx
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return [
    hex.substring(0, 8),
    hex.substring(8, 12),
    hex.substring(12, 16),
    hex.substring(16, 20),
    hex.substring(20),
  ].join('-');
}

bool _sameStringList(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

String _color(Color color) =>
    '#${(color.toARGB32() & 0x00ffffff).toRadixString(16).padLeft(6, '0')}';

String _policy(ShellPolicy policy) => switch (policy) {
  ShellPolicy.fullAccess => 'full_access',
  ShellPolicy.confirm => 'confirm',
};
