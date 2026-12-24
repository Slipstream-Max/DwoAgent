part of '../shell_controller.dart';

mixin _ShellBoardDragMixin on _ShellControllerBase {
  // ── 看板（项目页）──────────────────────────────────────────────────────

  /// 点侧栏项目行中间那颗 `square-kanban`：开 / 切到那个项目的看板 Tab。
  ///
  /// 一个项目只开一张：已经开着就切过去（不重复开）—— 和点会话行一个规矩。
  void openBoard(String projectId) {
    final project = state.projects
        .where((item) => item.id == projectId)
        .firstOrNull;
    if (project == null) return;

    final existing = state.tabs
        .where(
          (tab) => tab.kind == ShellTabKind.board && tab.projectId == projectId,
        )
        .firstOrNull;
    if (existing != null) {
      selectTab(existing.id);
      return;
    }

    final tab = ShellTab(
      id: 'tab-${++_tabSeq}',
      kind: ShellTabKind.board,
      title: project.name,
      projectId: projectId,
    );
    state = state.copyWith(
      tabs: [...state.tabs, tab],
      activeTabId: tab.id,
      clearSelectedSession: true,
      clearNav: true,
      clearPopup: true,
      clearDialog: true,
    );
  }

  /// 看板页里那排页内导航（看板 / 会话 / 规则）。
  void selectBoardSection(ShellBoardSection section) =>
      state = state.copyWith(boardSection: section);

  /// 看板某一列（或页头那颗 `新建`）的「新建会话」。
  ///
  /// 会话**不在这儿建**：跟 `+` / hero 那条路一个规矩 —— 等用户在空态里发出
  /// 第一句话才真正建出来（见 [startSession]）。这里只把 hero 里那两个词切到
  /// 这个项目 / 这个分区，再开一张空态 Tab，所以那句话会落在这个分区里。
  void newSessionInSection({
    required String projectId,
    required String sectionId,
  }) {
    final project = state.projects
        .where((item) => item.id == projectId)
        .firstOrNull;
    final section = project?.sections
        .where((item) => item.id == sectionId)
        .firstOrNull;
    if (project == null || section == null) return;

    // 先走统一的「换项目」入口（它会把 hero 的分区也带到这个项目名下），
    // 再显式落到这一列的分区 —— 后面这一句会把同步结果盖成列里那个。
    selectNewSessionProject(project.name);
    ref.read(newSessionSectionProvider.notifier).select(section.name);
    addTab();
  }

  /// 看板列头那颗铅笔 → `Popup · Section Settings`（改的就是这个分区）。
  void editSection(String sectionId) => state = state.copyWith(
    dialog: ShellDialog.sectionSettings,
    dialogInstance: state.dialogInstance + 1,
    dialogSectionId: sectionId,
    clearPopup: true,
  );

  /// 项目行 `⋯` → 编辑：名称 + 工作目录。
  void openProjectSettings(String projectId) => state = state.copyWith(
    dialog: ShellDialog.projectSettings,
    dialogInstance: state.dialogInstance + 1,
    dialogProjectId: projectId,
    clearDialogSection: true,
    clearPopup: true,
    searchOpen: false,
  );

  /// 分区设置里那颗「保存」：改名 + 换色。名称空着什么都不做（框还留着）。
  void updateSection({
    required String id,
    required String name,
    required Color color,
  }) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;

    if (!fixtureMode) {
      final project = _sectionProject(id);
      if (project != null) {
        final previous = _sectionById(id);
        // 先本地生效：等 daemon 那一拍清单回来之前，颜色 / 名字已经在这张脸上。
        // 只靠 `project.changed` 不行 —— 事件可能在写请求还没回复时就到了，
        // 那一拍刷新会被 [_write] 的写锁挡掉（见 [refresh]），界面上就一直是
        // 旧颜色，直到下一次别的写（比如拖分区）再带出一拍刷新。
        _applySection(id, name: trimmed, color: color);
        _mutate(
          'project.section.set',
          {
            'projectId': project.id,
            'sectionId': id,
            'name': trimmed,
            'color': _color(color),
          },
          closeDialog: true,
          onFailure: () {
            if (!ref.mounted || previous == null) return;
            _applySection(id, name: previous.name, color: previous.color);
          },
        );
      }
      return;
    }

    state = state.copyWith(
      projects: [
        for (final project in state.projects)
          project.copyWith(
            sections: [
              for (final section in project.sections)
                section.id == id
                    ? section.copyWith(name: trimmed, color: color)
                    : section,
            ],
          ),
      ],
      clearDialog: true,
      clearDialogSection: true,
    );
  }

  ShellSection? _sectionById(String id) {
    for (final project in state.projects) {
      for (final section in project.sections) {
        if (section.id == id) return section;
      }
    }
    return null;
  }

  /// 只改某个分区的名字 / 颜色（本地乐观对账）。
  void _applySection(String id, {String? name, Color? color}) {
    state = state.copyWith(
      projects: [
        for (final project in state.projects)
          project.copyWith(
            sections: [
              for (final section in project.sections)
                section.id == id
                    ? section.copyWith(name: name, color: color)
                    : section,
            ],
          ),
      ],
    );
  }

  /// Backend restrictions (including nonempty sections) are surfaced unchanged.
  void deleteSection(String id) {
    if (!fixtureMode) {
      final project = _sectionProject(id);
      if (project != null) {
        if (_deletingSection) return;
        _deletingSection = true;
        _mutate(
          'project.section.del',
          {'projectId': project.id, 'sectionId': id},
          closeDialog: true,
          onSuccess: () => _deletingSection = false,
          onFailure: () => _deletingSection = false,
        );
      }
      return;
    }
    state = state.copyWith(
      projects: [
        for (final project in state.projects)
          project.copyWith(
            sections: [
              for (final section in project.sections)
                if (section.id != id) section,
            ],
          ),
      ],
      clearDialog: true,
      clearDialogSection: true,
    );
  }

  /// 看板里把一张卡片拖到另一列（或同列换位）：先按手势**完全本地生效**，
  /// 后端只负责「换分区」这一件事（拖拽落点这种顺序归客户端自己管）。
  ///
  /// 分区内的先后 daemon 不持久化：拖完由 [_rememberBoardOrder] 记进
  /// `boardOrder` 并落盘，清单刷新合并时套回去 —— 刷新不会把卡片弹回原位。
  /// 跨分区仍发 `project.session.assign`；只有失败才回滚（含顺序表）。
  ///
  /// [before] 说的是**列表里现在这个顺序**的位置：同一分区往后再拖时先把自己
  /// 摘掉、插队点会跟着往前挪一格（不挪的话卡片会落在指针后面那一格）。
  void moveSession({
    required String sessionId,
    required String sectionId,
    int? before,
  }) {
    final moving = _findSession(sessionId);
    if (moving == null) return;

    final from = _locateSession(sessionId);
    final sameSection = from != null && from.sectionId == sectionId;
    if (!fixtureMode && !sameSection && _sectionProject(sectionId) == null) {
      return;
    }

    final revision = (_sessionMoveRevisions[sessionId] ?? 0) + 1;
    _sessionMoveRevisions[sessionId] = revision;
    final affected = <String>{if (from != null) from.sectionId, sectionId};
    // 回滚要连「当时挂在哪个父会话下面」一起记住：拖子会话时它可能被
    // 提升成根，只记分区 + 根下标会把它插错层。
    final fromLocation = _sessionLocation(sessionId);

    var index = before;
    if (index != null &&
        from != null &&
        from.sectionId == sectionId &&
        from.rootIndex < index) {
      index -= 1;
    }

    state = state.copyWith(
      projects: [
        for (final project in state.projects)
          project.copyWith(
            sections: [
              for (final section in project.sections)
                if (section.id == sectionId)
                  section.copyWith(
                    sessions: _insertAt(
                      _withoutSession(section.sessions, sessionId),
                      moving,
                      index,
                    ),
                  )
                else
                  section.copyWith(
                    sessions: _withoutSession(section.sessions, sessionId),
                  ),
            ],
          ),
      ],
    );
    // 把这两个分区「现在的样子」记成顺序偏好（同列换位也走这里）。
    _rememberBoardOrder(affected.toList());

    if (fixtureMode || sameSection) {
      if (_sessionMoveRevisions[sessionId] == revision) {
        _sessionMoveRevisions.remove(sessionId);
      }
      return;
    }

    final project = _sectionProject(sectionId);
    if (project == null) return;
    _mutate(
      'project.session.set',
      {'projectId': project.id, 'sectionId': sectionId, 'sessionId': sessionId},
      onSuccess: () {
        if (_sessionMoveRevisions[sessionId] == revision) {
          _sessionMoveRevisions.remove(sessionId);
        }
      },
      onFailure: () {
        if (!ref.mounted || fromLocation == null) return;
        if (_sessionMoveRevisions[sessionId] != revision) {
          // 已经有更新的一次移动：不回滚旧动作，只拉一拍让服务端的
          // section 归属收敛（新移动的写会在队列里继续跑）。
          unawaited(refresh());
          return;
        }
        _sessionMoveRevisions.remove(sessionId);
        // 只把这一条搬回原位；别拿整份 `state` 快照回滚 —— 写请求在路上的
        // 这几秒里用户可能还挪了别的卡片，整份盖回去会把新动作一起抹掉。
        _restoreSessionPosition(
          sessionId: sessionId,
          sectionId: fromLocation.sectionId,
          parentId: fromLocation.parentId,
          index: fromLocation.index,
        );
        // 顺序偏好按**回滚后的现状**重记，而不是恢复旧快照。
        _rememberBoardOrder(affected.toList());
      },
    );
  }

  /// 侧栏里把**子会话**拖到同一父会话下的另一格：层级不能变（daemon 没有
  /// 改 parent 的 RPC），只换同级顺序，顺序偏好按父会话 id 落盘。
  void moveNestedSession({
    required String sessionId,
    required String parentId,
    int? before,
  }) {
    final location = _sessionLocation(sessionId);
    if (location != null) {
      final moving = _findSession(sessionId);
      final parent = _findSession(parentId);
      if (moving == null || parent == null || location.parentId != parentId) {
        return;
      }

      final siblings = parent.children;
      final from = location.index;
      if (from < 0 || from >= siblings.length) return;
      var index = (before ?? siblings.length).clamp(0, siblings.length);
      if (from < index) index -= 1;
      if (index == from) return;

      state = state.copyWith(
        projects: [
          for (final project in state.projects)
            project.copyWith(
              sections: [
                for (final section in project.sections)
                  section.copyWith(
                    sessions:
                        _insertIntoParent(
                          _withoutSession(section.sessions, sessionId),
                          parentId,
                          moving,
                          index,
                        ) ??
                        section.sessions,
                  ),
              ],
            ),
        ],
      );
      final next = [...siblings]..removeAt(from);
      next.insert(index, moving);
      _rememberGroupOrder(parentId, [for (final session in next) session.id]);
      return;
    }

    final workLocation = _workSessionLocation(state.workSessions, sessionId);
    final movingWork = _findWorkSession(state.workSessions, sessionId);
    final parentWork = _findWorkSession(state.workSessions, parentId);
    if (workLocation == null ||
        movingWork == null ||
        parentWork == null ||
        workLocation.parentId != parentId) {
      return;
    }

    final siblings = parentWork.children;
    final from = workLocation.index;
    if (from < 0 || from >= siblings.length) return;
    var index = (before ?? siblings.length).clamp(0, siblings.length);
    if (from < index) index -= 1;
    if (index == from) return;

    state = state.copyWith(
      workSessions:
          _insertWorkIntoParent(
            _withoutWorkSession(state.workSessions, sessionId),
            parentId,
            movingWork,
            index,
          ) ??
          state.workSessions,
    );
    final next = [...siblings]..removeAt(from);
    next.insert(index, movingWork);
    _rememberGroupOrder(parentId, [for (final session in next) session.id]);
  }

  /// 一条会话在树里的位置：哪个分区、挂在哪个父会话下（null = 根）、第几格。
  ({String sectionId, String? parentId, int index})? _sessionLocation(
    String id,
  ) {
    for (final project in state.projects) {
      for (final section in project.sections) {
        for (var index = 0; index < section.sessions.length; index++) {
          final root = section.sessions[index];
          if (root.id == id) {
            return (sectionId: section.id, parentId: null, index: index);
          }
          final nested = _childLocation(root.children, root.id, id);
          if (nested != null) {
            return (
              sectionId: section.id,
              parentId: nested.parentId,
              index: nested.index,
            );
          }
        }
      }
    }
    return null;
  }

  static ({String parentId, int index})? _childLocation(
    List<ShellSession> children,
    String parentId,
    String id,
  ) {
    for (var index = 0; index < children.length; index++) {
      final child = children[index];
      if (child.id == id) return (parentId: parentId, index: index);
      final nested = _childLocation(child.children, child.id, id);
      if (nested != null) return nested;
    }
    return null;
  }

  /// 把一条会话搬回 [sectionId] 的第 [index] 格；[parentId] 非空就挂回父会话
  /// 底下（父会话这几秒里没了就退回分区根）。
  void _restoreSessionPosition({
    required String sessionId,
    required String sectionId,
    required String? parentId,
    required int index,
  }) {
    final session = _findSession(sessionId);
    if (session == null) return;
    state = state.copyWith(
      projects: [
        for (final project in state.projects)
          project.copyWith(
            sections: [
              for (final section in project.sections)
                if (section.id == sectionId)
                  section.copyWith(
                    sessions: () {
                      final rest = _withoutSession(section.sessions, sessionId);
                      if (parentId == null) {
                        return _insertAt(rest, session, index);
                      }
                      return _insertIntoParent(
                            rest,
                            parentId,
                            session,
                            index,
                          ) ??
                          _insertAt(rest, session, index);
                    }(),
                  )
                else
                  section.copyWith(
                    sessions: _withoutSession(section.sessions, sessionId),
                  ),
            ],
          ),
      ],
    );
  }

  /// 把 [session] 插进 [parentId] 的 children 第 [index] 格；找不到父会话返回
  /// null（调用方退回插在分区根上）。
  static List<ShellSession>? _insertIntoParent(
    List<ShellSession> sessions,
    String parentId,
    ShellSession session,
    int index,
  ) {
    for (var i = 0; i < sessions.length; i++) {
      final item = sessions[i];
      if (item.id == parentId) {
        return [
          ...sessions.take(i),
          item.copyWith(children: _insertAt(item.children, session, index)),
          ...sessions.skip(i + 1),
        ];
      }
      final nested = _insertIntoParent(item.children, parentId, session, index);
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

  /// 看板里把一整列（分区）拖到别处：在项目里换顺序。
  ///
  /// [before] 是**项目里现在这个顺序**的位置（插到第几个分区之前），从前往后
  /// 拖时和 [moveSession] 一样：先摘掉自己、把位置往前挪一格。
  void moveSection({required String sectionId, required int before}) {
    for (final project in state.projects) {
      final oldIndex = project.sections.indexWhere(
        (section) => section.id == sectionId,
      );
      if (oldIndex < 0) continue;

      final revision = (_sectionMoveRevisions[sectionId] ?? 0) + 1;
      _sectionMoveRevisions[sectionId] = revision;
      var index = before.clamp(0, project.sections.length);
      if (oldIndex < index) index -= 1;

      final moved = project.sections[oldIndex];
      final rest = [...project.sections]..removeAt(oldIndex);
      rest.insert(index.clamp(0, rest.length), moved);

      state = state.copyWith(
        projects: [
          for (final item in state.projects)
            item.id == project.id ? item.copyWith(sections: rest) : item,
        ],
      );
      if (!fixtureMode) {
        _mutate(
          'project.section.set',
          {'projectId': project.id, 'sectionId': sectionId, 'position': index},
          onSuccess: () {
            if (_sectionMoveRevisions[sectionId] == revision) {
              _sectionMoveRevisions.remove(sectionId);
            }
          },
          onFailure: () {
            if (!ref.mounted) return;
            if (_sectionMoveRevisions[sectionId] != revision) {
              // 同一列已经有更新的拖动：旧失败不再回滚。
              return;
            }
            _sectionMoveRevisions.remove(sectionId);
            // 只把这一列搬回原位，别拿整份 `state` 快照回滚：写请求在路上的
            // 这几秒里用户可能改了名字 / 颜色，或挪了别的列。
            final current = state.projects
                .where((item) => item.id == project.id)
                .firstOrNull;
            if (current == null) return;
            final from = current.sections.indexWhere(
              (section) => section.id == sectionId,
            );
            if (from < 0 || from == oldIndex) return;
            final sections = [...current.sections];
            final moved = sections.removeAt(from);
            sections.insert(oldIndex.clamp(0, sections.length), moved);
            state = state.copyWith(
              projects: [
                for (final item in state.projects)
                  item.id == project.id
                      ? item.copyWith(sections: sections)
                      : item,
              ],
            );
          },
        );
      } else if (_sectionMoveRevisions[sectionId] == revision) {
        _sectionMoveRevisions.remove(sectionId);
      }
      return;
    }
  }

  /// 侧栏里把项目上下拖动：项目顺序是客户端自己的偏好（daemon 没有排序
  /// RPC），先本地生效，再落一份 `projectOrder`。
  ///
  /// [before] 是**现在列表里**的位置（插到第几个项目之前），从前往后拖时
  /// 和 [moveSession] 一样：先摘掉自己、把位置往前挪一格。
  void moveProject({required String projectId, required int before}) {
    final projects = state.projects;
    final from = projects.indexWhere((project) => project.id == projectId);
    if (from < 0) return;
    var index = before.clamp(0, projects.length);
    if (from < index) index -= 1;
    if (index == from) return;

    final next = [...projects];
    final moved = next.removeAt(from);
    next.insert(index.clamp(0, next.length), moved);
    state = state.copyWith(projects: next);
    _projectOrder = [for (final project in next) project.id];
    _projectOrderTouched = true;
    _persistProjectOrder();
  }

  /// 侧栏「会话」组里换顺序：没有项目归属，也就没有分区内顺序 RPC 可用，
  /// 跟看板卡片一样只记客户端偏好。
  void moveWorkSession({required String sessionId, int? before}) {
    final sessions = state.workSessions;
    final from = sessions.indexWhere((session) => session.id == sessionId);
    if (from < 0) return;
    var index = (before ?? sessions.length).clamp(0, sessions.length);
    if (from < index) index -= 1;
    if (index == from) return;

    final next = [...sessions];
    final moved = next.removeAt(from);
    next.insert(index.clamp(0, next.length), moved);
    state = state.copyWith(workSessions: next);
    _rememberGroupOrder(_workOrderKey, [
      for (final session in next) session.id,
    ]);
  }

  /// 全项目里按 id 找一条会话（含各层子会话）。
  ShellSession? _findSession(String id) {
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

    for (final project in state.projects) {
      for (final section in project.sections) {
        walk(section.sessions);
      }
    }
    return found;
  }

  /// 一条会话挂在哪个分区、是那列里第几条**根**会话（子会话按它的根算 ——
  /// 拖子会话动的就是它那一段）。
  ({String sectionId, int rootIndex})? _locateSession(String id) {
    for (final project in state.projects) {
      for (final section in project.sections) {
        for (var index = 0; index < section.sessions.length; index++) {
          if (_holdsSession(section.sessions[index], id)) {
            return (sectionId: section.id, rootIndex: index);
          }
        }
      }
    }
    return null;
  }

  /// 这棵（子）树里有没有这条会话。
  bool _holdsSession(ShellSession session, String id) =>
      session.id == id ||
      session.children.any((child) => _holdsSession(child, id));
}
