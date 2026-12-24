part of '../shell_controller.dart';

Map<String, Object?> workspaceSnapshot(ShellState state) {
  final tabs = state.tabs
      .where((t) => t.target?.page != WorkspacePage.btw)
      .toList();
  final root = state.workspace.reconcile(
    tabs.map((t) => t.id),
    state.activeTabId,
    state.activeTabId,
  );
  return {
    'layout': root.toJson(),
    'focus':
        root.containing(state.activeTabId)?.selected ??
        root.groups.first.selected,
    'tabs': [
      for (final tab in tabs)
        {
          'id': tab.id,
          'kind': tab.kind.name,
          'title': tab.title,
          'session': tab.sessionId,
          'project': tab.projectId,
          if (tab.target case final t?) ...{
            'page': t.page.name,
            'owner': t.owner,
            'object': t.object,
            'path': t.path,
          },
        },
    ],
  };
}

ShellState? restoreWorkspace(Map raw, ShellState state) {
  final byId = <String, ShellTab>{};
  for (final obj in (raw['tabs'] as List).whereType<Map>()) {
    final kind = ShellTabKind.values.byName(obj['kind'] as String);
    final page = kind == ShellTabKind.view
        ? WorkspacePage.values.byName(obj['page'] as String)
        : null;
    if (page == WorkspacePage.btw) continue;
    final id = obj['id'] as String;
    byId[id] = ShellTab(
      id: id,
      kind: kind,
      title: page == WorkspacePage.openui && obj['object'] == null
          ? DwoL10n.translate(WorkspacePage.openui.label)
          : obj['title'] as String,
      projectId: obj['project'] as String?,
      sessionId: obj['session'] as String?,
      target: page == null
          ? null
          : WorkspaceTarget(
              page,
              obj['owner'] as String?,
              object: obj['object'] as String?,
              path: obj['path'] as String?,
            ),
    );
  }
  final root = WorkspaceNode.decode(raw['layout'], byId.keys.toSet());
  if (root == null) return null;
  final tabs = [
    for (final g in root.groups)
      for (final id in g.tabs) byId[id]!,
  ];
  final current =
      byId[root.containing(raw['focus'] as String?)?.selected] ??
      byId[root.groups.first.selected]!;
  return state.copyWith(
    workspace: root,
    tabs: tabs,
    activeTabId: current.id,
    selectedSessionId: current.sessionId,
    clearSelectedSession: current.sessionId == null,
  );
}

mixin _WorkspaceMixin on _ShellControllerBase {
  ShellTab _view(String id, WorkspaceTarget t, String? title) => ShellTab(
    id: id,
    kind: ShellTabKind.view,
    title: title ?? DwoL10n.translate(t.page.label),
    target: t,
    sessionId: t.page == WorkspacePage.agent ? t.object : t.owner,
    hasConversation: t.page == WorkspacePage.agent && t.object != null,
  );

  void syncPageTitle(String owner, String id, String title) {
    bool matches(ShellTab t) =>
        t.target?.page == WorkspacePage.openui &&
        t.target?.owner == owner &&
        t.target?.object == id &&
        t.title != title;
    if (!state.tabs.any(matches)) return;
    state = state.copyWith(
      tabs: [
        for (final t in state.tabs)
          if (matches(t)) t.copyWith(title: title) else t,
      ],
    );
  }

  // Only the launcher and an explicit selector replace a view in place.
  void openView(
    WorkspaceTarget target, {
    required String? source,
    String? title,
    bool replace = false,
  }) {
    final origin = state.workspace.containing(source);
    if (source != null && origin == null) return;
    final reuse = replace && source != null;
    if (reuse && state.tabs.firstWhere((t) => t.id == source).target == null) {
      return;
    }
    final tab = _view(reuse ? source : 'view-${_uuidV4()}', target, title);
    final tabs = [
      for (final old in state.tabs)
        if (old.id == tab.id) tab else old,
      if (!reuse) tab,
    ];
    var root = state.workspace.reconcile(
      tabs.map((t) => t.id),
      source,
      reuse || origin == null ? tab.id : source,
    );
    if (!reuse && origin != null) {
      root = root.dock(tab.id, origin.id, Dock.right, _uuidV4());
    }
    state = state.copyWith(
      tabs: tabs,
      workspace: root,
      activeTabId: tab.id,
      selectedSessionId: tab.sessionId,
      clearSelectedSession: tab.sessionId == null,
      clearNav: true,
      clearSettings: true,
      clearPopup: true,
    );
    _syncActiveConfig();
  }

  void dockTab(String id, String group, Dock side, {int? index}) {
    final root = state.workspace.dock(id, group, side, _uuidV4(), index: index);
    if (root == state.workspace) return;
    final tabs = {for (final t in state.tabs) t.id: t};
    final ordered = [
      for (final g in root.groups)
        for (final key in g.tabs) tabs[key]!,
    ];
    state = state.copyWith(
      workspace: root,
      tabs: ordered,
      activeTabId: id,
      selectedSessionId: tabs[id]?.sessionId,
      clearSelectedSession: tabs[id]?.sessionId == null,
      clearNav: true,
      clearSettings: true,
      clearPopup: true,
    );
    _syncActiveConfig();
  }

  void resizePane(String id, double ratio) =>
      state = state.copyWith(workspace: state.workspace.resize(id, ratio));
}
