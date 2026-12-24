import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_repository.dart';
import '../model/shell_models.dart';

typedef ProjectJson = Map<String, Object?>;
typedef ProjectApproval = ({String id, String toolCallId, String title});

/// Session headers keep snake_case metadata inside RPC envelopes.
class ProjectSession {
  const ProjectSession({
    required this.id,
    required this.title,
    required this.cwd,
    required this.model,
    required this.policy,
    required this.reasoning,
    this.persistent = false,
    this.parentId,
    this.running = false,
    this.compacting = false,
    this.hasConversation = false,
    this.finishedAgo,
    this.turnResult,
    this.finishedAtMs,
    this.createdAtMs,
    this.updatedAtMs,
    this.waitingPermission = false,
    this.pendingApproval,
    this.pendingQuestionnaireId,
  });

  factory ProjectSession.fromHeader(ProjectJson record) {
    final info = jsonObject(record['info']);
    final llm = jsonObject(record['llm']);
    final finished = info['last_turn_finished_at_ms'] as num?;
    // 时间档的年龄按「最后活动」推：`lastTurnFinishedAtMs` 不一定在，
    // `info.updated_at_ms` 总能兜住（它只喂 finishedAgo，不参与
    // “有没有对话”的判断）。
    final updated = info['updated_at_ms'] as num?;
    final activity = finished ?? updated;
    return ProjectSession(
      id: info['id'] as String,
      title: info['title'] as String? ?? '',
      cwd: info['cwd'] as String? ?? '',
      parentId: info['parent_session_id'] as String?,
      model: llm['model'] as String? ?? '',
      policy: switch (info['mode']) {
        'full_access' => ShellPolicy.fullAccess,
        'confirm' => ShellPolicy.confirm,
        _ => throw FormatException(
          'Unsupported session policy: ${info['mode']}',
        ),
      },
      reasoning: ShellReasoning.fromWire(llm['reasoning'] as String?),
      persistent: info['persistent'] == true,
      running: false,
      hasConversation: record['has_conversation'] == true,
      turnResult: parseTurnResult(info['last_turn_status']),
      finishedAtMs: finished?.toInt(),
      createdAtMs: (info['created_at_ms'] as num?)?.toInt(),
      updatedAtMs: updated?.toInt(),
      waitingPermission:
          record['pendingApproval'] != null ||
          record['pending_approval'] != null,
      finishedAgo: activity == null
          ? null
          : Duration(
              milliseconds:
                  (DateTime.now().millisecondsSinceEpoch - activity.toInt())
                      .clamp(0, 1 << 53),
            ),
    );
  }

  factory ProjectSession.fromList(ProjectJson item) {
    final phase = item['status'];
    final approval = item['pendingApproval'];
    final running =
        phase == 'running' ||
        phase == 'compacting' ||
        phase == 'waiting_permission' ||
        phase == 'cancelling';
    // 列表接口不一定带 `lastTurnFinishedAtMs`；`updatedAt`（最后活动时间）
    // 兜底 —— Inbox 的年龄 / 分组就是按它算的。
    final finished =
        item['lastTurnFinishedAtMs'] as num? ?? item['updatedAt'] as num?;
    return ProjectSession(
      id: item['sessionId'] as String,
      title: item['title'] as String? ?? '',
      cwd: item['cwd'] as String? ?? '',
      parentId: item['parentSessionId'] as String?,
      model: item['model'] as String? ?? '',
      policy: switch (item['policy']) {
        'full_access' => ShellPolicy.fullAccess,
        'confirm' => ShellPolicy.confirm,
        _ => throw FormatException(
          'Unsupported session policy: ${item['policy']}',
        ),
      },
      reasoning: ShellReasoning.fromWire(item['reasoning'] as String?),
      persistent: item['persistent'] == true,
      running: running,
      compacting: phase == 'compacting',
      hasConversation: item['hasConversation'] == true,
      pendingQuestionnaireId: item['pendingQuestionnaireId'] as String?,
      turnResult: parseTurnResult(item['lastTurnStatus']),
      finishedAtMs: item['lastTurnFinishedAtMs'] is num
          ? (item['lastTurnFinishedAtMs'] as num).toInt()
          : null,
      // 列表把「等工具审批」标成 phase，并附一份 pendingApproval 摘要；
      // 两者都只来自权限请求，问卷单独读取。
      waitingPermission:
          phase == 'waiting_permission' || item['pendingApproval'] != null,
      pendingApproval: switch (approval) {
        {'id': final String id} when id.isNotEmpty => (
          id: id,
          toolCallId: approval['toolCallId'] as String? ?? '',
          title:
              approval['title'] as String? ??
              approval['toolName'] as String? ??
              '',
        ),
        _ => null,
      },
      createdAtMs: (item['createdAt'] as num?)?.toInt(),
      updatedAtMs: (item['updatedAt'] as num?)?.toInt(),
      finishedAgo: finished == null
          ? null
          : Duration(
              milliseconds:
                  (DateTime.now().millisecondsSinceEpoch - finished.toInt())
                      .clamp(0, 1 << 53),
            ),
    );
  }

  final String id;
  final String title;
  final String cwd;
  final String? parentId;
  final String model;
  final ShellPolicy policy;
  final ShellReasoning reasoning;
  final bool persistent;
  final bool running;
  final bool compacting;
  final bool hasConversation;
  final Duration? finishedAgo;
  final ShellTurnResult? turnResult;
  final int? finishedAtMs;
  final int? createdAtMs;
  final int? updatedAtMs;

  /// 有工具调用等待用户批准；仅工具审批，不含问卷。
  final bool waitingPermission;
  final ProjectApproval? pendingApproval;
  final String? pendingQuestionnaireId;

  ShellSession toShell({List<ShellSession> children = const []}) =>
      ShellSession(
        id: id,
        title: title,
        children: children,
        agent: parentId != null,
        running: running,
        compacting: compacting,
        hasConversation: hasConversation,
        finishedAgo: finishedAgo,
        turnResult: turnResult,
        finishedAtMs: finishedAtMs,
        waitingPermission: waitingPermission,
      );

  ShellWorkSession toWork({List<ShellWorkSession> children = const []}) =>
      ShellWorkSession(
        id: id,
        title: title,
        workspace: cwd,
        children: children,
        agent: parentId != null,
        running: running,
        compacting: compacting,
        hasConversation: hasConversation,
        finishedAgo: finishedAgo,
        turnResult: turnResult,
        finishedAtMs: finishedAtMs,
        waitingPermission: waitingPermission,
      );
}

ShellTurnResult? parseTurnResult(Object? value) => switch (value) {
  'completed' => ShellTurnResult.completed,
  'failed' => ShellTurnResult.failed,
  'cancelled' => ShellTurnResult.cancelled,
  _ => null,
};

class ProjectAssignment {
  const ProjectAssignment(this.projectId, this.sectionId);
  final String projectId;
  final String sectionId;
}

class ProjectInventory {
  const ProjectInventory({
    required this.projects,
    required this.sessions,
    required this.assignments,
    required this.workSessions,
    this.projectRecords,
  });

  // Keep direct assignments separate from inherited ones. Rebuild the tree
  // from these records when a remote host sends a small session change.
  final List<ProjectJson>? projectRecords;
  final List<ShellProject> projects;
  final Map<String, ProjectSession> sessions;
  final Map<String, ProjectAssignment> assignments;
  final List<ShellWorkSession> workSessions;
}

class ProjectRepository {
  ProjectRepository(this.daemon);
  final DaemonRepository daemon;

  Future<ProjectInventory> load() async {
    final lists = await Future.wait([
      daemon.list('project.list'),
      daemon.sessions(compact: true),
    ]);
    final projects = lists[0];
    final sessions = <String, ProjectSession>{};
    // The compact list contains only metadata and execution summaries.
    // Do not fetch per-session status during the recurring inventory refresh.
    for (final item in lists[1]) {
      final session = ProjectSession.fromList(item);
      sessions[session.id] = session;
    }
    return mapInventory(projects, sessions);
  }

  Future<ProjectInventory> loadChanged(
    ProjectInventory current,
    Set<String> ids,
    Map<String, ProjectSession?> changes,
  ) async {
    final records = current.projectRecords;
    if (records == null || !daemon.supportsCompactSessions) return load();
    // A newly created or restored session can have a project assignment
    // before a project.changed event arrives. Read only the project list too.
    final newSession =
        ids.any((id) => !current.sessions.containsKey(id)) ||
        changes.entries.any(
          (e) =>
              e.value != null &&
              !current.sessions.containsKey(e.key) &&
              !current.assignments.containsKey(e.key),
        );
    final lists = await Future.wait([
      if (newSession) daemon.list('project.list') else Future.value(records),
      if (ids.isNotEmpty)
        daemon.sessions(compact: true, sessionIds: ids)
      else
        Future.value(const <ProjectJson>[]),
    ]);
    final sessions = {...current.sessions};
    for (final change in changes.entries) {
      final session = change.value;
      if (session == null) {
        sessions.remove(change.key);
      } else {
        sessions[change.key] = session;
      }
    }
    final missing = {...ids};
    for (final raw in lists[1]) {
      final item = ProjectSession.fromList(raw);
      if (!missing.remove(item.id)) {
        throw const FormatException('Unexpected session in subset');
      }
      sessions[item.id] = item;
    }
    // A complete subset omits archived and deleted sessions.
    for (final id in missing) {
      sessions.remove(id);
    }
    return mapInventory(lists[0], sessions);
  }

  /// 不带 `title` 建会话：让 Host 走「自动标题」那条路（跟 ACP v1 的
  /// `session/new` 一致）——先用工作目录名占位，第一条用户消息进去后由模型
  /// 生成正式标题，再经 `session_info_update` / 会话变更事件落回侧栏和标签。
  Future<({String id, ProjectSession? session})> createSession({
    String? projectId,
    String? sectionId,
    required ProjectJson config,
  }) async {
    final inline = daemon.connection.capabilities.sessionAddConfig;
    final result = await daemon.object('session.add', {
      'projectId': ?projectId,
      'sectionId': ?sectionId,
      if (inline) ...config,
    });
    return (
      id: result['sessionId'] as String,
      session: inline && result['session'] is Map
          ? ProjectSession.fromHeader(jsonObject(result['session']))
          : null,
    );
  }

  Future<ProjectSession> setSession(String id, ProjectJson fields) async {
    final result = await daemon.object('session.set', {
      'sessionId': id,
      ...fields,
    });
    return ProjectSession.fromHeader(jsonObject(result['session']));
  }

  Future<void> mutate(String method, ProjectJson params) async {
    // section.reorder returns a list; other writes return objects.
    await daemon.value(method, params).timeout(const Duration(seconds: 8));
  }

  static ProjectInventory mapInventory(
    List<ProjectJson> records,
    Map<String, ProjectSession> sessions,
  ) {
    final assignments = <String, ProjectAssignment>{};
    for (final project in records) {
      for (final assignment in _objects(project['sessionAssignments'])) {
        assignments[assignment['sessionId'] as String] = ProjectAssignment(
          project['id'] as String,
          assignment['sectionId'] as String,
        );
      }
    }
    // An unassigned child inherits its closest assigned ancestor. Missing
    // parents and malformed cycles remain visible instead of vanishing.
    ProjectAssignment? locate(String id, Set<String> seen) {
      if (!seen.add(id)) return null;
      final own = assignments[id];
      if (own != null) return own;
      final parent = sessions[id]?.parentId;
      return parent == null ? null : locate(parent, seen);
    }

    for (final id in sessions.keys) {
      final assignment = locate(id, {});
      if (assignment != null) assignments[id] = assignment;
    }
    final visible = <String>{};
    List<T> buildForest<T>(
      List<ProjectSession> rawMembers,
      T Function(ProjectSession session, List<T> children) buildNode, {
      bool markVisible = false,
    }) {
      // 默认按创建时间倒序：新创建的会话排在最上面；缺少时间戳时保留原序。
      final indexed = rawMembers.indexed.toList()
        ..sort((a, b) {
          final ca = a.$2.createdAtMs ?? 0;
          final cb = b.$2.createdAtMs ?? 0;
          if (ca != cb) return cb.compareTo(ca);
          return a.$1.compareTo(b.$1);
        });
      final members = [for (final entry in indexed) entry.$2];
      final memberIds = members.map((s) => s.id).toSet();
      // A status batch can touch a single row in a large workspace. Index
      // parent links once rather than scanning every row for each parent.
      final children = <String, List<ProjectSession>>{};
      for (final member in members) {
        final parent = member.parentId;
        if (parent != null) (children[parent] ??= []).add(member);
      }
      final visited = <String>{};
      T node(ProjectSession session) {
        visited.add(session.id);
        if (markVisible) visible.add(session.id);
        return buildNode(session, [
          for (final child in children[session.id] ?? const <ProjectSession>[])
            if (!visited.contains(child.id)) node(child),
        ]);
      }

      return [
        for (final session in members)
          if (!memberIds.contains(session.parentId) &&
              !visited.contains(session.id))
            node(session),
        for (final session in members)
          if (!visited.contains(session.id)) node(session),
      ];
    }

    // 项目同样默认按创建时间倒序：新创建的项目排在上面；无时间戳则保留原序。
    final orderedRecords = records.indexed.toList()
      ..sort((a, b) {
        final ca = (a.$2['createdAtMs'] as num?)?.toInt() ?? 0;
        final cb = (b.$2['createdAtMs'] as num?)?.toInt() ?? 0;
        if (ca != cb) return cb.compareTo(ca);
        return a.$1.compareTo(b.$1);
      });

    final projects = [for (final entry in orderedRecords) entry.$2].map((
      project,
    ) {
      final sections = _objects(project['sections']).toList()
        ..sort(
          (a, b) =>
              ((a['order'] as num?) ?? 0).compareTo((b['order'] as num?) ?? 0),
        );
      return ShellProject(
        id: project['id'] as String,
        name: project['name'] as String,
        pwd: project['pwd'] as String?,
        sections: sections
            .map(
              (section) => ShellSection(
                id: section['id'] as String,
                name: section['name'] as String,
                color: Color(
                  0xff000000 |
                      (int.tryParse(
                            (section['color'] as String? ?? '').replaceFirst(
                              '#',
                              '',
                            ),
                            radix: 16,
                          ) ??
                          0x6b7280),
                ),
                sessions: buildForest(
                  sessions.values.where((session) {
                    final assignment = assignments[session.id];
                    return assignment?.projectId == project['id'] &&
                        assignment?.sectionId == section['id'];
                  }).toList(),
                  (session, children) => session.toShell(children: children),
                  markVisible: true,
                ),
              ),
            )
            .toList(),
      );
    }).toList();
    final unassigned = [
      for (final session in sessions.values)
        if (!visible.contains(session.id)) session,
    ];
    return ProjectInventory(
      projectRecords: records,
      projects: projects,
      sessions: sessions,
      assignments: assignments,
      workSessions: buildForest(
        unassigned,
        (session, children) => session.toWork(children: children),
      ),
    );
  }
}

Iterable<ProjectJson> _objects(Object? value) =>
    value is List ? value.map(jsonObject) : const [];

final projectRepositoryProvider = Provider<ProjectRepository>(
  (ref) => ProjectRepository(ref.watch(daemonRepositoryProvider)),
);
