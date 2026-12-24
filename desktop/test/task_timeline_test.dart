import 'package:dwo_desktop/features/tasks/model/task_models.dart';
import 'package:dwo_desktop/features/tasks/model/task_schedule.dart';
import 'package:dwo_desktop/features/tasks/model/task_timeline.dart';
import 'package:flutter_test/flutter_test.dart';

TaskJob _job({
  String cron = '0 9 * * *',
  TaskWhen? when,
  DateTime? nextRunAt,
}) => TaskJob(
  name: '每日站会',
  projectId: 'p1',
  project: 'dwoagent',
  prompt: '写摘要',
  schedule: TaskSchedule(cron: cron),
  sessionMode: TaskSessionMode.newEveryTime,
  enabled: true,
  when: when,
  nextRunAt: nextRunAt,
);

TaskRun _run({
  required DateTime at,
  bool scheduled = true,
  TaskRunStatus status = TaskRunStatus.completed,
  Duration duration = const Duration(minutes: 5),
}) => TaskRun(
  job: '每日站会',
  projectId: 'p1',
  index: 0,
  status: status,
  scheduled: scheduled,
  startedAt: at,
  dueAt: at,
  duration: duration,
);

void main() {
  group('taskOccurrencesBetween', () {
    test('每天 09:00 三天三个点', () {
      final at = taskOccurrencesBetween(
        _job(),
        DateTime(2026, 9, 8),
        DateTime(2026, 9, 11),
      );
      expect(at, [
        DateTime(2026, 9, 8, 9),
        DateTime(2026, 9, 9, 9),
        DateTime(2026, 9, 10, 9),
      ]);
    });

    test('每周一 18:00 一周一个点', () {
      final at = taskOccurrencesBetween(
        _job(cron: '0 18 * * 1'),
        DateTime(2026, 9, 7),
        DateTime(2026, 9, 14),
      );
      expect(at, [DateTime(2026, 9, 7, 18)]);
    });

    test('每 30 分钟在一小时里两个点（左闭右开）', () {
      final at = taskOccurrencesBetween(
        _job(cron: '*/30 * * * *'),
        DateTime(2026, 9, 9, 9),
        DateTime(2026, 9, 9, 10),
      );
      expect(at, [DateTime(2026, 9, 9, 9), DateTime(2026, 9, 9, 9, 30)]);
    });

    test('每 6 小时', () {
      final at = taskOccurrencesBetween(
        _job(cron: '0 */6 * * *'),
        DateTime(2026, 9, 9),
        DateTime(2026, 9, 9, 13),
      );
      expect(at, [
        DateTime(2026, 9, 9),
        DateTime(2026, 9, 9, 6),
        DateTime(2026, 9, 9, 12),
      ]);
    });

    test('一次性只在当天出现', () {
      final job = _job(when: TaskWhen.once(DateTime(2026, 9, 9, 20, 30)));
      expect(
        taskOccurrencesBetween(
          job,
          DateTime(2026, 9, 9),
          DateTime(2026, 9, 10),
        ),
        [DateTime(2026, 9, 9, 20, 30)],
      );
      expect(
        taskOccurrencesBetween(
          job,
          DateTime(2026, 9, 10),
          DateTime(2026, 9, 11),
        ),
        isEmpty,
      );
    });

    test('认不出的 cron 退回 nextRunAt', () {
      final at = taskOccurrencesBetween(
        _job(cron: '不是 cron', nextRunAt: DateTime(2026, 9, 9, 12)),
        DateTime(2026, 9, 9),
        DateTime(2026, 9, 10),
      );
      expect(at, [DateTime(2026, 9, 9, 12)]);
    });
  });

  group('taskTimelineEntries', () {
    test('按触发时间把 run 贴回去', () {
      final job = _job();
      final entries = taskTimelineEntries(
        job: job,
        runs: [_run(at: DateTime(2026, 9, 9, 9))],
        from: DateTime(2026, 9, 8),
        to: DateTime(2026, 9, 11),
      );
      expect(entries.map((entry) => entry.at), [
        DateTime(2026, 9, 8, 9),
        DateTime(2026, 9, 9, 9),
        DateTime(2026, 9, 10, 9),
      ]);
      expect(entries[1].run, isNotNull);
      expect(entries[0].run, isNull);
      expect(entries[2].run, isNull);
    });

    test('手动 run 不贴到计划点上', () {
      final entries = taskTimelineEntries(
        job: _job(),
        runs: [_run(at: DateTime(2026, 9, 9, 9), scheduled: false)],
        from: DateTime(2026, 9, 8),
        to: DateTime(2026, 9, 11),
      );
      expect(entries.every((entry) => entry.run == null), isTrue);
    });

    test('cron 变了、对不上的历史 run 也照样落一条', () {
      final entries = taskTimelineEntries(
        job: _job(),
        runs: [_run(at: DateTime(2026, 9, 8, 15))],
        from: DateTime(2026, 9, 8),
        to: DateTime(2026, 9, 11),
      );
      expect(entries.length, 4);
      expect(
        entries.any(
          (entry) => entry.at == DateTime(2026, 9, 8, 15) && entry.run != null,
        ),
        isTrue,
      );
    });
  });
}
