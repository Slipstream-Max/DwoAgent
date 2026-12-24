part of '../shell_controller.dart';

mixin _ShellProjectOpsMixin on _ShellControllerBase {
  /// 项目改名（侧栏项目行 `⋯` → 编辑）。
  ///
  /// Refresh the authoritative project name only after a successful write.
  void renameProject(String id, String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    if (!fixtureMode) {
      _mutate('project.set', {
        'projectId': id,
        'name': trimmed,
      }, onSuccess: () => _applyProjectName(id, trimmed));
      return;
    }
    _applyProjectName(id, trimmed);
  }

  /// 项目设置：名称 + 工作目录一起保存。
  ///
  /// 改 cwd 后 Host 会把该项目下的全部会话重挂到新目录；写成功后重新拉一次
  /// 项目清单，侧栏里的 pwd 以 daemon 规范化后的路径为准。
  void updateProject({
    required String id,
    required String name,
    required String pwd,
  }) {
    final trimmedName = name.trim();
    final trimmedPwd = pwd.trim();
    if (trimmedName.isEmpty || trimmedPwd.isEmpty) return;
    final previous = state.projects.where((p) => p.id == id).firstOrNull;

    if (!fixtureMode) {
      _applyProjectName(id, trimmedName);
      _applyProjectPwd(id, trimmedPwd);
      _mutate(
        'project.set',
        {'projectId': id, 'name': trimmedName, 'pwd': trimmedPwd},
        closeDialog: true,
        onSuccess: () => unawaited(refresh()),
        onFailure: () {
          if (!ref.mounted || previous == null) return;
          _applyProjectName(id, previous.name);
          _applyProjectPwd(id, previous.pwd ?? '');
        },
      );
      return;
    }

    _applyProjectName(id, trimmedName);
    _applyProjectPwd(id, trimmedPwd);
    closeDialog();
  }

  /// 改名的本地对账：项目行 + 它的看板 Tab 标题一起换。
  void _applyProjectName(String id, String name) {
    state = state.copyWith(
      projects: [
        for (final project in state.projects)
          if (project.id == id) project.copyWith(name: name) else project,
      ],
      tabs: [
        for (final tab in state.tabs)
          if (tab.kind == ShellTabKind.board && tab.projectId == id)
            tab.copyWith(title: name)
          else
            tab,
      ],
    );
  }

  void _applyProjectPwd(String id, String pwd) {
    state = state.copyWith(
      projects: [
        for (final project in state.projects)
          if (project.id == id) project.copyWith(pwd: pwd) else project,
      ],
    );
  }

  /// Delete project metadata; the refreshed session inventory retains sessions.
  void deleteProject(String id) {
    if (!fixtureMode) {
      _mutate('project.del', {
        'projectId': id,
      }, onSuccess: () => _applyProjectDeleted(id));
      return;
    }
    _applyProjectDeleted(id);
  }

  /// 删项目的本地对账：项目行拿掉、它的看板 Tab 关掉；名下的会话**不删** ——
  /// 保留原有父子树落进「未分类会话」（跟刷新后由后端清单算出来的一致，见 `mapInventory`）。
  void _applyProjectDeleted(String id) {
    final project = state.projects.where((item) => item.id == id).firstOrNull;
    if (project == null) return;
    final known = <String>{};
    void collectKnown(Iterable<ShellWorkSession> sessions) {
      for (final session in sessions) {
        known.add(session.id);
        collectKnown(session.children);
      }
    }

    collectKnown(state.workSessions);
    ShellWorkSession? toWork(ShellSession session) {
      if (!known.add(session.id)) return null;
      return ShellWorkSession(
        id: session.id,
        title: session.title,
        workspace:
            _inventory?.sessions[session.id]?.cwd ??
            '$_managedWorkspaceRoot/${session.id}',
        children: [for (final child in session.children) ?toWork(child)],
        expanded: session.expanded,
        agent: session.agent,
        running: session.running,
        compacting: session.compacting,
        hasConversation: session.hasConversation,
        finishedAgo: session.finishedAgo,
        turnResult: session.turnResult,
        finishedAtMs: session.finishedAtMs,
        waitingPermission: session.waitingPermission,
      );
    }

    final orphaned = <ShellWorkSession>[
      for (final section in project.sections)
        for (final session in section.sessions) ?toWork(session),
    ];
    final tabs = [
      for (final tab in state.tabs)
        if (!(tab.kind == ShellTabKind.board && tab.projectId == id)) tab,
    ];
    final splitGroups = _pruneSplitGroups(state.splitGroups, tabs);
    final activeAlive = tabs.any((tab) => tab.id == state.activeTabId);
    state = state.copyWith(
      projects: [
        for (final item in state.projects)
          if (item.id != id) item,
      ],
      tabs: tabs,
      splitGroups: splitGroups,
      activeTabId: activeAlive ? null : tabs.lastOrNull?.id,
      clearActiveTab: !activeAlive && tabs.isEmpty,
      workSessions: [...state.workSessions, ...orphaned],
    );
  }

  // ── 项目 / 主题 ───────────────────────────────────────────────────────

  /// 新建项目（稿子 `Popup · New Project` 的「创建项目」）。
  ///
  /// 后端 `project.create` 收 `{ name?, pwd }`：`pwd` 必须是绝对路径，名称省略时
  /// 拿目录名兜底，Host 还会**自动建一个默认 Section**（名字 `默认`、颜色
  /// `#6b7280`）。名称空着就什么都不做（按钮还能接着点）。
  void createProject({
    required String name,
    required String pwd,
    VoidCallback? onSuccess,
  }) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;

    if (!fixtureMode) {
      if (_creatingProject) return;
      _creatingProject = true;
      _mutate(
        'project.add',
        {'name': trimmed, 'pwd': pwd.trim()},
        closeDialog: true,
        onSuccess: () {
          _creatingProject = false;
          onSuccess?.call();
        },
        onFailure: () => _creatingProject = false,
      );
      return;
    }

    state = state.copyWith(
      projects: [
        ShellProject(
          id: 'project-${_uuidV4()}',
          name: trimmed,
          pwd: pwd.trim(),
          sections: [
            ShellSection(
              id: 'section-${_uuidV4()}',
              name: shellDefaultSectionName,
              color: shellDefaultSectionColor,
              sessions: const [],
            ),
          ],
        ),
        ...state.projects,
      ],
      clearDialog: true,
    );
    onSuccess?.call();
  }

  /// 新建分区（稿子 `Popup · New Section` 的「创建」）。
  ///
  /// 后端 `project.section.create` 收 `{ project_id, name, color? }`，`color`
  /// 省略时用 `#6b7280`；新分区接在最后（Host 按 `order` 排序）。名称空着
  /// 什么都不做。
  void createSection({
    required String projectId,
    required String name,
    required Color color,
    VoidCallback? onSuccess,
  }) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;

    if (!fixtureMode) {
      if (_creatingSection) return;
      _creatingSection = true;
      _mutate(
        'project.section.add',
        {'projectId': projectId, 'name': trimmed, 'color': _color(color)},
        closeDialog: true,
        onSuccess: () {
          _creatingSection = false;
          onSuccess?.call();
        },
        onFailure: () => _creatingSection = false,
      );
      return;
    }

    state = state.copyWith(
      projects: [
        for (final project in state.projects)
          project.id == projectId
              ? project.copyWith(
                  sections: [
                    ...project.sections,
                    ShellSection(
                      id: 'section-${_uuidV4()}',
                      name: trimmed,
                      color: color,
                      sessions: const [],
                    ),
                  ],
                )
              : project,
      ],
      clearDialog: true,
    );
    onSuccess?.call();
  }

  /// 「不选择项目」：**什么都不建**，只把 hero 那句大字的项目清掉 —— 文案退成
  /// 「在这做什么？」（`NewSessionBody` 就是按项目名是否为空分岔的）。
  /// 不踢会话、不切范围、也不动列表。
  ///
  /// 分区（`newSessionSectionProvider`）**故意不动**：临时会话的文案本来就不画
  /// 分区，留着它，用户点「这」重新挑项目时才能还原成「在 X 的 Y 里做什么？」
  /// —— 一起清掉的话会渲染出「在 X 的 里做什么？」。
  ///
  /// 真正的会话留到用户在工作区发出**第一条消息**时才建，走下面的
  /// [createUnassignedSession]。
  @override
  void deselectProject() {
    ref.read(newSessionProjectProvider.notifier).select('');
    state = state.copyWith(clearPopup: true, clearDialog: true);
  }

  /// hero 里换项目：项目选择弹层 / 项目行那颗 `+` / 看板「新建」/ 新建项目
  /// 都走这儿 —— 换完把 hero 里的分区也带回**这个项目**（见
  /// [_syncNewSessionSection]），别把上一个项目的分区留在新项目名下。
  @override
  void selectNewSessionProject(String name) {
    final previous = ref.read(newSessionProjectProvider);
    ref.read(newSessionProjectProvider.notifier).select(name);
    // 点的是**当前这个项目本身**：分区不动 —— hero 里可能还挂着初始占位
    // （`NewSessionSection` 初值「看板分区」，任何项目里都没有这个名字），
    // 重新点一下同一个项目就把它归一成「第一个分区」太越权。
    if (name != previous) _syncNewSessionSection();
  }

  /// hero 里的分区跟当前项目对不齐时纠回来。
  ///
  /// 名字还是这个项目里的分区就留着（「不选择项目」再选回来时的还原靠它）；
  /// 不是了 —— 比如从别的项目切过来，还挂着上一个项目的分区 —— 就落到它的
  /// **第一个分区**，跟后端 `session.new` 不带 `section_id` 时的落点一致。
  @override
  void _syncNewSessionSection() {
    final project = state.projects
        .where((item) => item.name == ref.read(newSessionProjectProvider))
        .firstOrNull;
    if (project == null || project.sections.isEmpty) return;
    final current = ref.read(newSessionSectionProvider);
    if (project.sections.any((section) => section.name == current)) return;
    ref
        .read(newSessionSectionProvider.notifier)
        .select(project.sections.first.name);
  }
}
