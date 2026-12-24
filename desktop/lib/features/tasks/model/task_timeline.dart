import 'package:flutter/foundation.dart';

import 'task_models.dart';
import 'task_schedule.dart';

/// 时间轴上的一次计划触发，以及落在它上面的那次 run（还没跑就是 null）。
@immutable
class TaskTimelineEntry {
  const TaskTimelineEntry({required this.job, required this.at, this.run});

  final TaskJob job;

  /// 计划触发时刻（本地时区）。
  final DateTime at;

  final TaskRun? run;

  bool get executed => run != null;
  bool get failed => run?.status == TaskRunStatus.failed;
  Duration? get duration => run?.duration;
}

/// 把一条任务在 `[from, to)` 里的计划触发摊平。
///
/// 只认编辑器拼得出的那几档 cron（间隔 / 每天 / 每周 / 每月）；认不出的表达式
/// 退化成「后端给的 `next_run_at` 在窗口里就画那一个」，不硬猜。时区按本机算
/// —— 新任务的计划本来存 `local`，老任务的 IANA 时区只影响下一次预览。
List<DateTime> taskOccurrencesBetween(TaskJob job, DateTime from, DateTime to) {
  if (!to.isAfter(from)) return const [];

  final when = job.plannedWhen;
  if (when.isOnce) {
    final at = when.at!.toLocal();
    return at.isBefore(from) || !at.isBefore(to) ? const [] : [at];
  }

  final occurrences = _expandCron(when.schedule!.cron, from, to);
  if (occurrences.isNotEmpty) return occurrences;

  final next = job.nextRunAt;
  if (next != null && !next.isBefore(from) && next.isBefore(to)) {
    return [next];
  }
  return const [];
}

/// 把计划触发和 run 对上：同一条任务、`scheduled` 的那次、触发时刻相差不超过
/// 30 分钟。后端有时把迟到补跑记在 `due_at` 上，所以优先用它。
///
/// 认不出的 cron 或补跑落不到任何一条计划上的 run，会按它自己的时间补一个
/// 条目前面 —— 历史里跑过的那次不该在图上消失。
List<TaskTimelineEntry> taskTimelineEntries({
  required TaskJob job,
  required Iterable<TaskRun> runs,
  required DateTime from,
  required DateTime to,
}) {
  final occurrences = taskOccurrencesBetween(job, from, to);
  final scheduled = [
    for (final run in runs)
      if (run.jobKey == job.key && run.scheduled) run,
  ];
  final used = <TaskRun>{};
  final entries = <TaskTimelineEntry>[];

  for (final at in occurrences) {
    TaskRun? match;
    var best = const Duration(days: 1);
    for (final run in scheduled) {
      if (used.contains(run)) continue;
      final stamp = run.dueAt ?? run.startedAt;
      final delta = stamp.difference(at).abs();
      if (delta < best && delta <= const Duration(minutes: 30)) {
        best = delta;
        match = run;
      }
    }
    if (match != null) used.add(match);
    entries.add(TaskTimelineEntry(job: job, at: at, run: match));
  }

  for (final run in scheduled) {
    if (used.contains(run)) continue;
    final at = run.dueAt ?? run.startedAt;
    if (at.isBefore(from) || !at.isBefore(to)) continue;
    entries.add(TaskTimelineEntry(job: job, at: at, run: run));
  }

  entries.sort((a, b) => a.at.compareTo(b.at));
  return entries;
}

/// 最多摊这么多次 —— `* * * * *` 那种表达式在长窗口里会爆炸。
const _occurrenceCap = 8000;

List<DateTime> _expandCron(String cron, DateTime from, DateTime to) {
  final parts = taskCronParts(cron);
  if (parts == null) return const [];

  final minutes = _cronField(parts[0], 0, 59);
  final hours = _cronField(parts[1], 0, 23);
  final days = _cronField(parts[2], 1, 31);
  final months = _cronField(parts[3], 1, 12);
  final rawWeekdays = _cronField(parts[4], 0, 7);
  if (minutes == null ||
      hours == null ||
      days == null ||
      months == null ||
      rawWeekdays == null) {
    return const [];
  }
  final weekdays = {for (final value in rawWeekdays) value == 7 ? 0 : value};
  final daysRestricted = parts[2].trim() != '*';
  final weekdaysRestricted = parts[4].trim() != '*';

  final result = <DateTime>[];
  var day = DateTime(from.year, from.month, from.day);
  final last = DateTime(to.year, to.month, to.day);
  while (!day.isAfter(last)) {
    if (months.contains(day.month)) {
      final dayMatch = days.contains(day.day);
      final weekdayMatch = weekdays.contains(day.weekday % 7);
      final match = daysRestricted && weekdaysRestricted
          ? dayMatch || weekdayMatch
          : daysRestricted
          ? dayMatch
          : weekdaysRestricted
          ? weekdayMatch
          : true;
      if (match) {
        for (final hour in hours) {
          for (final minute in minutes) {
            final at = DateTime(day.year, day.month, day.day, hour, minute);
            if (!at.isBefore(from) && at.isBefore(to)) result.add(at);
            if (result.length >= _occurrenceCap) {
              result.sort();
              return result;
            }
          }
        }
      }
    }
    day = DateTime(day.year, day.month, day.day + 1);
  }
  result.sort();
  return result;
}

/// 读一段 cron 字段：`*` / `*/n` / `a,b` / `a-b` / `a-b/n`。
///
/// 认不出就返回 null —— 调用方拿不到完整的一份就不画。
Set<int>? _cronField(String raw, int min, int max) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  if (text == '*') return {for (var value = min; value <= max; value++) value};

  final values = <int>{};
  for (final piece in text.split(',')) {
    final part = piece.trim();
    if (part.isEmpty) return null;

    final slash = part.indexOf('/');
    final base = slash < 0 ? part : part.substring(0, slash);
    final step = slash < 0 ? null : int.tryParse(part.substring(slash + 1));
    if (slash >= 0 && (step == null || step <= 0)) return null;

    late final int start;
    late final int end;
    if (base == '*') {
      start = min;
      end = max;
    } else if (base.contains('-')) {
      final bounds = base.split('-');
      if (bounds.length != 2) return null;
      start = int.tryParse(bounds[0]) ?? -1;
      end = int.tryParse(bounds[1]) ?? -1;
    } else {
      start = int.tryParse(base) ?? -1;
      end = start;
    }
    if (start < min || end > max || start > end) return null;

    final increment = step ?? 1;
    for (var value = start; value <= end; value += increment) {
      values.add(value);
    }
  }
  return values.isEmpty ? null : values;
}
