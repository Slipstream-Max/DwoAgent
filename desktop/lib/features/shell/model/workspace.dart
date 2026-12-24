import 'dart:math' as math;

enum WorkspacePage {
  launcher('自由窗'),
  timeline('会话时间线'),
  changes('文件修改'),
  outputs('产物'),
  agent('Agent 对话'),
  terminal('运行终端'),
  btw('临时提问'),
  openui('生成 UI'),
  file('文件'),
  folder('文件夹');

  const WorkspacePage(this.label);
  final String label;
}

class WorkspaceTarget {
  const WorkspaceTarget(
    this.page,
    this.owner, {
    this.object,
    this.path,
    this.initialQuestion,
  });
  final WorkspacePage page;
  final String? owner;
  // Stable turn id, child session id or terminal id. Never an index.
  final String? object;
  final String? path;
  // Only for a new BTW tab. Temporary tabs are excluded from workspace snapshots.
  final String? initialQuestion;
}

enum Dock { center, left, right, top, bottom }

/// Leaves contain instance IDs. Removing the last tab contracts its parent.
sealed class WorkspaceNode {
  const WorkspaceNode(this.id);
  final String id;
  Iterable<WorkspaceGroup> get groups;
  WorkspaceGroup? containing(String? tab) =>
      groups.where((g) => g.tabs.contains(tab)).firstOrNull;
  WorkspaceNode? transform(WorkspaceNode? Function(WorkspaceGroup) map);
  WorkspaceNode resize(String split, double ratio);
  Map<String, dynamic> toJson();

  static WorkspaceNode? decode(
    Object? raw,
    Set<String> remaining, {
    int depth = 0,
  }) {
    if (raw is! Map || depth > 64 || raw['id'] is! String) return null;
    final id = raw['id'] as String;
    if (raw['tabs'] case final List list) {
      final tabs = list.whereType<String>().where(remaining.remove).toList();
      if (tabs.isEmpty) return null;
      return WorkspaceGroup(
        id,
        tabs,
        tabs.contains(raw['selected']) ? raw['selected'] as String : tabs.first,
      );
    }
    final a = decode(raw['first'], remaining, depth: depth + 1);
    final b = decode(raw['second'], remaining, depth: depth + 1);
    if (a == null || b == null) return a ?? b;
    return WorkspaceSplit(
      id,
      raw['horizontal'] == true,
      a,
      b,
      ((raw['ratio'] as num?) ?? 0.5).clamp(0.01, 0.99).toDouble(),
    );
  }

  WorkspaceNode reconcile(
    Iterable<String> ids,
    String? previous,
    String? focus,
  ) {
    final valid = ids.toSet();
    final added = valid.difference(groups.expand((g) => g.tabs).toSet());
    final destination = containing(previous)?.id ?? groups.first.id;
    return transform((g) {
          final tabs = [
            ...g.tabs.where(valid.contains),
            if (destination == g.id) ...added,
          ];
          if (tabs.isEmpty) return null;
          final current = tabs.contains(focus)
              ? focus!
              : tabs.contains(g.selected)
              ? g.selected
              : tabs[g.tabs.indexOf(g.selected).clamp(0, tabs.length - 1)];
          if (current == g.selected &&
              tabs.length == g.tabs.length &&
              tabs.every(g.tabs.contains)) {
            return g;
          }
          return WorkspaceGroup(g.id, tabs, current);
        }) ??
        const WorkspaceGroup.empty();
  }

  WorkspaceNode dock(
    String tab,
    String destination,
    Dock side,
    String uid, {
    int? index,
  }) {
    final target = groups.where((g) => g.id == destination).firstOrNull;
    if (target == null || containing(tab) == null) return this;
    if (side != Dock.center &&
        target.tabs.length == 1 &&
        target.selected == tab) {
      return this;
    }
    return transform((g) {
      if (!g.tabs.contains(tab) && g != target) return g;
      final ids = g.tabs.where((t) => t != tab).toList();
      if (g == target && side == Dock.center) {
        final old = g.tabs.indexOf(tab);
        var at = index ?? g.tabs.length;
        if (old >= 0 && old < at) at--;
        ids.insert(at.clamp(0, ids.length), tab);
        return WorkspaceGroup(g.id, ids, tab);
      }
      if (ids.isEmpty) return null;
      final group = WorkspaceGroup(
        g.id,
        ids,
        g.selected == tab
            ? ids[g.tabs.indexOf(tab).clamp(0, ids.length - 1)]
            : g.selected,
      );
      if (g != target) return group;
      final pane = WorkspaceGroup('g-$uid', [tab], tab);
      final before = side == Dock.left || side == Dock.top;
      return WorkspaceSplit(
        's-$uid',
        side == Dock.left || side == Dock.right,
        before ? pane : group,
        before ? group : pane,
        0.5,
      );
    })!;
  }
}

final class WorkspaceGroup extends WorkspaceNode {
  const WorkspaceGroup(super.id, this.tabs, this.selected);
  const WorkspaceGroup.empty() : this('root', const [], '');
  final List<String> tabs;
  final String selected;
  @override
  Iterable<WorkspaceGroup> get groups => [this];
  @override
  WorkspaceNode? transform(WorkspaceNode? Function(WorkspaceGroup) map) =>
      map(this);
  @override
  WorkspaceNode resize(String split, double ratio) => this;
  @override
  Map<String, dynamic> toJson() => {
    'id': id,
    'tabs': tabs,
    'selected': selected,
  };
}

final class WorkspaceSplit extends WorkspaceNode {
  const WorkspaceSplit(
    super.id,
    this.horizontal,
    this.first,
    this.second,
    this.ratio,
  );
  final bool horizontal;
  final WorkspaceNode first, second;
  final double ratio;
  @override
  Iterable<WorkspaceGroup> get groups sync* {
    yield* first.groups;
    yield* second.groups;
  }

  WorkspaceNode _with(WorkspaceNode a, WorkspaceNode b, double value) =>
      a == first && b == second && value == ratio
      ? this
      : WorkspaceSplit(id, horizontal, a, b, value);
  @override
  WorkspaceNode? transform(WorkspaceNode? Function(WorkspaceGroup) map) {
    final a = first.transform(map), b = second.transform(map);
    return a == null || b == null ? a ?? b : _with(a, b, ratio);
  }

  @override
  WorkspaceNode resize(String split, double value) => id == split
      ? _with(first, second, value.clamp(.01, .99))
      : _with(first.resize(split, value), second.resize(split, value), ratio);
  @override
  Map<String, dynamic> toJson() => {
    'id': id,
    'horizontal': horizontal,
    'ratio': ratio,
    'first': first.toJson(),
    'second': second.toJson(),
  };
}

double minimumSpan(WorkspaceNode n, bool horizontal) {
  if (n is WorkspaceGroup) return horizontal ? 270 : 230;
  final s = n as WorkspaceSplit;
  final a = minimumSpan(s.first, horizontal),
      b = minimumSpan(s.second, horizontal);
  return s.horizontal == horizontal ? a + b : math.max(a, b);
}

double splitOffset(WorkspaceSplit n, double span) {
  final a = minimumSpan(n.first, n.horizontal),
      b = minimumSpan(n.second, n.horizontal);
  return span < a + b
      ? span * a / (a + b)
      : (span * n.ratio).clamp(a, span - b);
}
