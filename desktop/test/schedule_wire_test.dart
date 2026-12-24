import 'package:dwo_desktop/features/tasks/model/task_models.dart';
import 'package:dwo_desktop/features/tasks/model/task_schedule.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('one-shot entry preserves ended state, creator and target on edit', () {
    final job = TaskJob.fromWire({
      'entry': {
        'name': 'follow-up',
        'prompt': 'Check progress',
        'when': {'type': 'once', 'at': '2026-11-14T01:00:00Z'},
        'target': {'type': 'session', 'sessionId': 'session-one'},
        'status': 'ended',
        'endedReason': 'fired',
        'creator': 'agent',
        'sourceSessionId': 'session-one',
      },
    }, 'Global');
    expect(job.plannedWhen.isOnce, isTrue);
    expect(job.canToggle, isFalse);
    expect(job.creator, 'agent');
    expect(job.sessionMode, TaskSessionMode.fixed);
    final draft = TaskDraft.of(job);
    expect(draft.whenType, TaskWhenType.once);
    final wire = draft.toWire();
    expect((wire['when'] as Map)['at'], '2026-11-14T01:00:00.000Z');
    expect(wire['target'], {'type': 'session', 'sessionId': 'session-one'});
    expect(wire.containsKey('sectionId'), isFalse);
    expect(wire.containsKey('cwd'), isFalse);
  });

  test('missed run without startedAt is readable and has no delivery', () {
    final run = TaskRun.fromWire({
      'name': 'follow-up',
      'runId': 'run-missed',
      'status': 'missed',
      'scheduled': true,
      'dueAt': '2026-11-12T01:00:00Z',
      'firedAt': null,
      'startedAt': null,
      'finishReason': 'missed',
    }, 1);
    expect(run.status, TaskRunStatus.missed);
    expect(run.firedAt, isNull);
    expect(run.startedAt.toUtc(), DateTime.utc(2026, 11, 12, 1));
  });

  test('new one-shot requires future date and emits UTC wire time', () {
    final draft = TaskDraft(
      name: 'later',
      prompt: 'Check',
      whenType: TaskWhenType.once,
      onceAt: DateTime.now().add(const Duration(hours: 1)),
    );
    expect(draft.valid, isTrue);
    expect((draft.toWire()['when'] as Map)['type'], 'once');
    expect(draft.copyWith(onceAt: DateTime(2000)).valid, isFalse);
  });
}
