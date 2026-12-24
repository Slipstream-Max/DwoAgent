import 'package:dwo_desktop/features/shell/data/project_repository.dart';
import 'package:flutter_test/flutter_test.dart';

ProjectSession _session(
  String id, {
  String status = 'idle',
  String? parentId,
  Object? pendingApproval,
}) => ProjectSession.fromList({
  'sessionId': id,
  'title': id,
  'status': status,
  'policy': 'full_access',
  'parentSessionId': ?parentId,
  'pendingApproval': ?pendingApproval,
});

void main() {
  test('session.list 的 waiting_permission 和 pendingApproval 都表示工具审批', () {
    final waiting = _session('waiting', status: 'waiting_permission');
    expect(waiting.waitingPermission, isTrue);
    expect(waiting.running, isTrue, reason: '等审批仍算进行中');

    final pending = _session(
      'pending',
      pendingApproval: {
        'id': 'request-1',
        'toolCallId': 'tool-1',
        'toolName': 'file_edit',
        'title': 'Edit',
      },
    );
    expect(pending.waitingPermission, isTrue);

    expect(_session('idle').waitingPermission, isFalse);
  });

  test('toShell / toWork / toWork().toShell() 都保留审批状态', () {
    final waiting = _session('waiting', status: 'waiting_permission');
    expect(waiting.toShell().waitingPermission, isTrue);
    expect(waiting.toWork().waitingPermission, isTrue);
    expect(waiting.toWork().toShell().waitingPermission, isTrue);
  });

  test('copyWith 默认保留审批状态，也能显式清掉', () {
    final shell = _session('s', status: 'waiting_permission').toShell();
    expect(shell.copyWith(title: 'renamed').waitingPermission, isTrue);
    expect(shell.copyWith(waitingPermission: false).waitingPermission, isFalse);

    final work = _session('w', status: 'waiting_permission').toWork();
    expect(work.copyWith(title: 'renamed').waitingPermission, isTrue);
    expect(work.copyWith(waitingPermission: false).waitingPermission, isFalse);
  });

  test('mapInventory 把审批状态带进项目会话树和未分类 Work 树', () {
    final sessions = {
      for (final session in [
        _session('parent'),
        _session('child', status: 'waiting_permission', parentId: 'parent'),
        _session('work', status: 'waiting_permission'),
      ])
        session.id: session,
    };
    final inventory = ProjectRepository.mapInventory([
      {
        'id': 'project',
        'name': 'Project',
        'pwd': '/project',
        'sections': [
          {'id': 'section', 'name': 'Section', 'color': '#6B7280', 'order': 0},
        ],
        'sessionAssignments': [
          {'sessionId': 'parent', 'sectionId': 'section'},
          {'sessionId': 'child', 'sectionId': 'section'},
        ],
      },
    ], sessions);

    final parent = inventory.projects.single.sections.single.sessions.single;
    expect(parent.id, 'parent');
    expect(parent.waitingPermission, isFalse);
    expect(parent.children.single.waitingPermission, isTrue);

    expect(inventory.workSessions.single.id, 'work');
    expect(inventory.workSessions.single.waitingPermission, isTrue);
    expect(inventory.workSessions.single.toShell().waitingPermission, isTrue);
  });
}
