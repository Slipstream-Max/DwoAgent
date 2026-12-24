import '../../../l10n/dwo_l10n.dart';

enum TaskWhenType { once, repeat }

class TaskWhen {
  const TaskWhen.once(DateTime time) : at = time, schedule = null;
  const TaskWhen.repeat(TaskSchedule value) : schedule = value, at = null;
  final DateTime? at;
  final TaskSchedule? schedule;
  bool get isOnce => at != null;
  Map<String, Object?> toWire() => isOnce
      ? {'type': 'once', 'at': at!.toUtc().toIso8601String()}
      : {
          'type': 'repeat',
          'cron': schedule!.cron,
          'timezone': schedule!.timezone,
        };
}

String taskOneShotLabel(DateTime at) =>
    '${DwoL10n.translate('一次性')} ${_two(at.month)}-${_two(at.day)} ${taskClock(at)}';

String taskWhenLabel(TaskWhen when) => when.isOnce
    ? taskOneShotLabel(when.at!.toLocal())
    : taskCronLabel(when.schedule!.cron);

/// 周期触发（后端 `ScheduleWhen::Repeat`）：一个 **5 段** cron + 一个时区。
///
/// 后端只认五段 `分 时 日 月 周`（`next_after` 那边自己补 `0 ` 当秒），时区要么
/// `local`、要么一个 IANA 名。编辑器的 `重复`（间隔 / 每天 / 每周 / 每月）拼出来
/// 的就是这个 cron —— 界面上不出现 cron 本身，但那几行必须能拼回合法表达式。
///
/// 时区在新编辑器里不出现（存 `local`，按本机时区算）；老任务保留它存着的值。
class TaskSchedule {
  const TaskSchedule({required this.cron, this.timezone = 'local'});

  /// 五段 cron。
  final String cron;

  /// `local` 或 IANA 时区名。
  final String timezone;

  TaskSchedule copyWith({String? cron, String? timezone}) => TaskSchedule(
    cron: cron ?? this.cron,
    timezone: timezone ?? this.timezone,
  );
}

/// `重复` 那一行能选的那几档。
enum TaskRepeat {
  interval('间隔'),
  daily('每天'),
  weekly('每周'),
  monthly('每月');

  const TaskRepeat(this.label);

  final String label;
}

/// `间隔` 的单位。
enum TaskIntervalUnit {
  minutes('分钟'),
  hours('小时');

  const TaskIntervalUnit(this.label);

  final String label;
}

/// 详情页 `时区` 那行的显示名。
///
/// 新编辑器不再提供这一行；老任务存着的值照旧展示。
String taskTimezoneLabel(String timezone) =>
    timezone == 'local' ? DwoL10n.translate('本机时区') : timezone;

/// 把 cron 拆成五段；段数不对（后端会拒）就返回 null。
List<String>? taskCronParts(String cron) {
  final parts = cron.trim().split(RegExp(r'\s+'));
  return parts.length == 5 ? parts : null;
}

int? _int(String text) => int.tryParse(text);

String _two(int value) => value.toString().padLeft(2, '0');

/// cron 里星期那段的数字：1~6 = 周一~周六，7 = 周日（0 也算周日）。
const _weekdayNames = ['一', '二', '三', '四', '五', '六', '日'];

const _englishWeekdayNames = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

String _weekdayName(int weekday) => _weekdayNames[(weekday - 1).clamp(0, 6)];

String _englishWeekdayName(int weekday) =>
    _englishWeekdayNames[(weekday - 1).clamp(0, 6)];

/// 周一到周五那一组（「工作日」）。
const _workdays = {1, 2, 3, 4, 5};

bool _isWorkdays(Set<int> days) =>
    days.length == _workdays.length && days.containsAll(_workdays);

/// `重复` 那行看到的那一档；认不出就是 null（当自定义表达式显示）。
TaskRepeat? taskRepeatOf(String cron) {
  final parts = taskCronParts(cron);
  if (parts == null) return null;
  final minute = parts[0];
  final hour = parts[1];
  final day = parts[2];
  final month = parts[3];
  final week = parts[4];
  if (month != '*') return null;
  if (day != '*') {
    // 每月：`分 时 几号 月 周`（周必须是 `*`）。
    if (week != '*' || _int(minute) == null || _int(hour) == null) return null;
    return taskMonthDaysOf(cron).isEmpty ? null : TaskRepeat.monthly;
  }
  if (week != '*') {
    // 只有**范围写法** `1-5` 才是「每天 + 工作日启动」；`1,2,3,4,5` 这种
    // 列表写法是「每周」多选出来的 —— 日子一样，但别把人跳回「每天」。
    if (week == '1-5') return TaskRepeat.daily;
    final days = taskWeekdaysOf(cron);
    if (days.isEmpty) return null;
    return TaskRepeat.weekly;
  }
  if (minute.startsWith('*/')) return TaskRepeat.interval;
  if (hour.startsWith('*/')) return TaskRepeat.interval;
  if (_int(minute) != null && _int(hour) != null) return TaskRepeat.daily;
  return null;
}

/// `每天` 那一档是否勾了「工作日启动」（周字段是**范围写法** `1-5`；
/// `1,2,3,4,5` 那种列表是「每周」多选出来的，不算）。
bool taskWorkdaysOf(String cron) {
  final parts = taskCronParts(cron);
  return parts != null && parts[4] == '1-5';
}

/// `时间` 那行的小时；认不出就是 null。
int? taskHourOf(String cron) {
  final parts = taskCronParts(cron);
  if (parts == null) return null;
  return _int(parts[1]);
}

/// `时间` 那行的分钟。
int? taskMinuteOf(String cron) {
  final parts = taskCronParts(cron);
  if (parts == null) return null;
  return _int(parts[0]);
}

/// `每 N 分钟` 那个 N（`*/N * * * *`）。
int? taskIntervalOf(String cron) {
  final parts = taskCronParts(cron);
  if (parts == null) return null;
  final minute = parts[0];
  return minute.startsWith('*/') ? _int(minute.substring(2)) : null;
}

/// `每 N 小时` 那个 N（`0 */N * * *`）。
int? taskHourIntervalOf(String cron) {
  final parts = taskCronParts(cron);
  if (parts == null) return null;
  final hour = parts[1];
  return hour.startsWith('*/') ? _int(hour.substring(2)) : null;
}

/// `间隔` 那行的单位；没有间隔就是 null。
TaskIntervalUnit? taskIntervalUnitOf(String cron) {
  if (taskIntervalOf(cron) != null) return TaskIntervalUnit.minutes;
  if (taskHourIntervalOf(cron) != null) return TaskIntervalUnit.hours;
  return null;
}

/// `间隔` 那个 N（分钟或小时，看单位）；没有间隔就是 null。
int? taskIntervalValueOf(String cron) =>
    taskIntervalOf(cron) ?? taskHourIntervalOf(cron);

/// `生效星期` / `每周` 那排格子选中的是哪几天（1 = 周一 … 7 = 周日）。
Set<int> taskWeekdaysOf(String cron) {
  final parts = taskCronParts(cron);
  if (parts == null) return const {};
  final week = parts[4];
  if (week == '*') return const {};
  final days = <int>{};
  for (final piece in week.split(',')) {
    if (piece.contains('-')) {
      final bounds = piece.split('-');
      final from = _int(bounds.first);
      final to = bounds.length > 1 ? _int(bounds[1]) : null;
      if (from != null && to != null) {
        for (var day = from; day <= to; day++) {
          days.add(day == 0 ? 7 : day);
        }
      }
      continue;
    }
    final day = _int(piece);
    if (day != null) days.add(day == 0 || day == 7 ? 7 : day);
  }
  return days;
}

/// `每月` 选中的是几号（升序；1~31）。
List<int> taskMonthDaysOf(String cron) {
  final parts = taskCronParts(cron);
  if (parts == null) return const [];
  final day = parts[2];
  if (day == '*') return const [];
  final days = <int>{};
  for (final piece in day.split(',')) {
    if (piece.contains('-')) {
      final bounds = piece.split('-');
      final from = _int(bounds.first);
      final to = bounds.length > 1 ? _int(bounds[1]) : null;
      if (from != null && to != null) {
        for (var value = from; value <= to; value++) {
          if (value >= 1 && value <= 31) days.add(value);
        }
      }
      continue;
    }
    final value = _int(piece);
    if (value != null && value >= 1 && value <= 31) days.add(value);
  }
  return days.toList()..sort();
}

/// 卡片那颗计划胶囊里的字（`每天 09:00` / `工作日 09:00` / `每周一、三、五 18:00`
/// / `每月 1、15 号 09:00` / `每 30 分钟` / `每 6 小时`）。
///
/// 认不出的表达式原样吐回去 —— 后端认的 cron 比这几档多，别把用户写的吃掉。
String taskCronLabel(String cron) {
  final english = DwoL10n.current.isEnglish;
  final parts = taskCronParts(cron);
  if (parts == null) return cron;
  final minute = parts[0];
  final hour = parts[1];
  final week = parts[4];
  final minuteValue = _int(minute);
  final hourValue = _int(hour);
  final interval = taskIntervalOf(cron);

  if (interval != null) {
    return english ? 'Every $interval min' : '每 $interval 分钟';
  }
  final hourInterval = taskHourIntervalOf(cron);
  if (hourInterval != null) {
    if (minuteValue == 0) {
      return english ? 'Every $hourInterval hours' : '每 $hourInterval 小时';
    }
    return english
        ? 'Every $hourInterval hours :${_two(minuteValue!)}'
        : '每 $hourInterval 小时 :${_two(minuteValue!)}';
  }
  if (hour == '*' && minuteValue != null) {
    if (minuteValue == 0) return english ? 'Every hour' : '每小时';
    return english
        ? 'Every hour :${_two(minuteValue)}'
        : '每小时 :${_two(minuteValue)}';
  }
  if (minuteValue == null || hourValue == null) return cron;
  final clock = '${_two(hourValue)}:${_two(minuteValue)}';

  final monthDays = taskMonthDaysOf(cron);
  if (monthDays.isNotEmpty) {
    return english
        ? 'Monthly on ${monthDays.join(', ')} at $clock'
        : '每月 ${monthDays.join('、')} 号 $clock';
  }
  if (week == '*') return english ? 'Daily $clock' : '每天 $clock';
  final days = taskWeekdaysOf(cron).toList()..sort();
  if (days.isEmpty) return cron;
  if (_isWorkdays(days.toSet())) {
    return english ? 'Weekdays $clock' : '工作日 $clock';
  }
  if (english) {
    final names = days.map(_englishWeekdayName).join(', ');
    return 'Weekly on $names at $clock';
  }
  final names = days.map(_weekdayName).join('、');
  return '每周$names $clock';
}

/// 编辑器 / 详情 `重复` 那行的值。
String taskRepeatLabel(String cron) {
  final repeat = taskRepeatOf(cron);
  return repeat == null ? cron : DwoL10n.translate(repeat.label);
}

/// 把编辑器那几项拼回五段 cron。
///
/// - `间隔`：分钟 → `*/N * * * *`；小时 → `00 */N * * *`；
/// - `每天`：`M H * * *`；勾了「工作日启动」→ `M H * * 1-5`；
/// - `每周`：`M H * * 天`（一个没选就是周一）；
/// - `每月`：`M H 几号 * *`（一个没选就是 1 号）。
String taskBuildCron({
  required TaskRepeat repeat,
  required int hour,
  required int minute,
  TaskIntervalUnit intervalUnit = TaskIntervalUnit.minutes,
  int interval = 30,
  bool workdays = false,
  Set<int> weekdays = const {},
  Set<int> monthDays = const {},
}) {
  final clocked = '${_two(minute)} ${_two(hour)}';
  switch (repeat) {
    case TaskRepeat.interval:
      // 值照抄输入、不夹 —— 合不合法由后端把关。
      if (intervalUnit == TaskIntervalUnit.minutes) {
        return '*/$interval * * * *';
      }
      return '00 */$interval * * *';
    case TaskRepeat.daily:
      return workdays ? '$clocked * * 1-5' : '$clocked * * *';
    case TaskRepeat.weekly:
      final days = weekdays.isEmpty ? const {1} : weekdays;
      final sorted = days.toList()..sort();
      final field = sorted.map((day) => day == 7 ? 0 : day).join(',');
      return '$clocked * * $field';
    case TaskRepeat.monthly:
      final days = monthDays.isEmpty ? const {1} : monthDays;
      final sorted = days.toList()..sort();
      return '$clocked ${sorted.join(',')} * *';
  }
}

/// `09:00`。
String taskClock(DateTime at) => '${_two(at.hour)}:${_two(at.minute)}';

/// 卡片那句 `下次运行 …`：
/// 今天 / 明天 / 昨天带钟点，一周内报星期，再远报 `MM-DD HH:MM`。
///
/// 后端给的是绝对时间（`next_run_at`，RFC3339 的 UTC），怎么显示是桌面端的事 ——
/// 跟侧栏那个「多久以前」一样，这里也按**快照那一刻**的 now 算。
String taskRelativeLabel(DateTime now, DateTime at) {
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(at.year, at.month, at.day);
  final delta = day.difference(today).inDays;
  final clock = taskClock(at);

  final english = DwoL10n.current.isEnglish;
  return switch (delta) {
    0 => english ? 'Today $clock' : '今天 $clock',
    1 => english ? 'Tomorrow $clock' : '明天 $clock',
    -1 => english ? 'Yesterday $clock' : '昨天 $clock',
    > 1 && < 8 =>
      english
          ? '${_englishWeekdayName(at.weekday)} $clock'
          : '周${_weekdayName(at.weekday)} $clock',
    _ => '${_two(at.month)}-${_two(at.day)} $clock',
  };
}

/// 编辑器 / 详情里那个绝对写法：`2026-09-11 09:00`。
String taskAbsoluteLabel(DateTime at) =>
    '${at.year}-${_two(at.month)}-${_two(at.day)} ${taskClock(at)}';

/// 粗算下一次运行（**编辑器预览 / mock 用**，按本机时区）。
///
/// 后端 `next_run_at` 是 Host 拿着计划时区算出来的；编辑器按同一套规则先推一个
/// 预览，保存之后以 Host 回的 `next_run_at` 为准：
/// - `*/N 分` → now + N 分钟；`M */N 时` → now + N 小时；
/// - `M * * * *` → 下一个 M 分；
/// - `M H 日 月 周`（每天 / 每周 / 每月）→ 往后找最近一个匹配的日子 + 那个钟点
///   （每天 / 每周八天内必有；每月最远扫 62 天，31 号的月份会跳过）。
///
/// 认不出来的表达式返回 null —— 宁可不写，也别写一个假的时间。
DateTime? taskNextRun(DateTime now, String cron) {
  final parts = taskCronParts(cron);
  if (parts == null) return null;
  final minute = parts[0];
  final hour = parts[1];

  final interval = taskIntervalOf(cron);
  if (interval != null && interval > 0) {
    return now.add(Duration(minutes: interval));
  }

  final hourInterval = taskHourIntervalOf(cron);
  if (hourInterval != null && hourInterval > 0) {
    return now.add(Duration(hours: hourInterval));
  }

  final minuteValue = _int(minute);
  if (minuteValue == null || minuteValue > 59) return null;

  if (hour == '*') {
    final candidate = DateTime(
      now.year,
      now.month,
      now.day,
      now.hour,
      minuteValue,
    );
    return candidate.isAfter(now)
        ? candidate
        : candidate.add(const Duration(hours: 1));
  }

  final hourValue = _int(hour);
  if (hourValue == null || hourValue > 23) return null;

  final monthDays = taskMonthDaysOf(cron);
  if (monthDays.isNotEmpty) {
    for (var offset = 0; offset < 62; offset++) {
      final day = DateTime(
        now.year,
        now.month,
        now.day,
      ).add(Duration(days: offset));
      if (!monthDays.contains(day.day)) continue;
      final candidate = DateTime(
        day.year,
        day.month,
        day.day,
        hourValue,
        minuteValue,
      );
      if (candidate.isAfter(now)) return candidate;
    }
    return null;
  }

  final days = taskWeekdaysOf(cron);
  for (var offset = 0; offset < 8; offset++) {
    final day = DateTime(
      now.year,
      now.month,
      now.day,
    ).add(Duration(days: offset));
    if (days.isNotEmpty && !days.contains(day.weekday)) continue;
    final candidate = DateTime(
      day.year,
      day.month,
      day.day,
      hourValue,
      minuteValue,
    );
    if (candidate.isAfter(now)) return candidate;
  }
  return null;
}
