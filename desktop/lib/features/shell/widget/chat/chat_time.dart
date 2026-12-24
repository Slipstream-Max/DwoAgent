part of '../chat_body.dart';

/// Keep the transcript and session trajectory on the same clock.
String? _workDurationLabel(BuildContext context, int? start, int? end) {
  if (start == null || start <= 0 || end == null || end < start) return null;
  final duration = Duration(milliseconds: end - start);
  final hours = duration.inHours;
  final minutes = duration.inMinutes % 60;
  final seconds = duration.inSeconds % 60;
  final elapsed = [
    if (hours > 0) context.tr('# 小时').replaceFirst('#', '$hours'),
    if (minutes > 0)
      (seconds == 0 ? context.tr('# 分钟') : context.tr('# 分')).replaceFirst(
        '#',
        '$minutes',
      ),
    if (seconds > 0 || duration.inSeconds == 0)
      context.tr('# 秒').replaceFirst('#', '$seconds'),
  ].join(' ');
  return context.tr('工作了 #').replaceFirst('#', elapsed);
}

/// Local wall time in the existing message action row. A missing timestamp
/// stays absent, including on historical messages replayed today.
class _MessageTime extends StatelessWidget {
  const _MessageTime(this.ms, {this.prompt = false});

  final int ms;
  final bool prompt;

  static const _weekdays = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];

  String _two(int n) => n.toString().padLeft(2, '0');

  String _date(DateTime t, {bool year = true}) =>
      '${year ? '${t.year}-' : ''}${_two(t.month)}-${_two(t.day)}';

  String _label(BuildContext context, DateTime time) {
    final now = DateTime.now();
    final english = DwoL10n.of(context).isEnglish;
    final clock = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(time),
      alwaysUse24HourFormat:
          !english || MediaQuery.alwaysUse24HourFormatOf(context),
    );
    if (DateUtils.isSameDay(now, time)) return clock;

    // Compare local calendar dates, even across a daylight saving change.
    DateTime day(DateTime t) => DateTime.utc(t.year, t.month, t.day);
    final age = day(now).difference(day(time)).inDays;
    if (age > 0 && age < 7) {
      final weekday = english
          ? _weekdays[time.weekday - 1]
          : '周${'一二三四五六日'[time.weekday - 1]}';
      return '$weekday $clock';
    }
    final date = _date(time, year: time.year != now.year);
    return '$date $clock';
  }

  @override
  Widget build(BuildContext context) {
    final time = DateTime.fromMillisecondsSinceEpoch(ms);
    return Padding(
      padding: prompt
          ? const EdgeInsets.only(right: 6)
          : const EdgeInsets.only(left: 6),
      child: SelectionContainer.disabled(
        child: ChatTooltip(
          message:
              '${_date(time)} ${_two(time.hour)}:${_two(time.minute)}:${_two(time.second)}',
          child: Text(
            _label(context, time),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DwoText.shellChatFoot.copyWith(
              color: context.dwo.textSecondary,
              height: 1.2,
            ),
          ),
        ),
      ),
    );
  }
}
