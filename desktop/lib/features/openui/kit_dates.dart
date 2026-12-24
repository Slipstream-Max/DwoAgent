part of 'kit_functions.dart';

String kitIsoDay(DateTime day) => day.toIso8601String().split('T').first;
DateTime _day(DateTime v) => DateTime.utc(v.year, v.month, v.day);

DateTime _parseDate(Object? value) {
  if (value is num) return DateTime.fromMillisecondsSinceEpoch(value.toInt());
  final s = value.toString().trim();
  final time = DateTime.parse(s);
  if (RegExp(r'^\d{4}-\d\d-\d\d$').hasMatch(s) && kitIsoDay(time) != s) {
    throw const FormatException('Invalid date');
  }
  return time.toLocal();
}

DateTime _addMonths(DateTime day, int n) {
  final max = DateTime.utc(day.year, day.month + n + 1, 0).day;
  return DateTime.utc(day.year, day.month + n, math.min(day.day, max));
}

DateTime _startOf(DateTime day, String unit) => switch (unit) {
  'week' => day.subtract(Duration(days: day.weekday - 1)),
  'month' => DateTime.utc(day.year, day.month),
  'quarter' => DateTime.utc(day.year, ((day.month - 1) ~/ 3) * 3 + 1),
  'year' => DateTime.utc(day.year),
  _ => day,
};

/// Calendar arithmetic uses UTC midnights so DST cannot add or lose a day.
Map<String, Object>? kitDateRange(String preset, {DateTime? now}) {
  final today = _day(now ?? DateTime.now());
  var end = today;
  DateTime? start;
  const one = Duration(days: 1);
  final period = RegExp(r'^(\d{1,5})([dwmy])$').firstMatch(preset);
  if (period != null) {
    final count = int.parse(period[1]!);
    if (count == 0) return null;
    final months = period[2] == 'y' ? count * 12 : count;
    start = switch (period[2]) {
      'm' || 'y' => _addMonths(today, -months).add(one),
      _ => today.subtract(
        Duration(days: count * (period[2] == 'w' ? 7 : 1) - 1),
      ),
    };
  } else if (preset.contains('..')) {
    final parts = preset.split('..');
    if (parts.length != 2) return null;
    try {
      start = _day(_parseDate(parts.first));
      end = _day(_parseDate(parts.last));
      if (end.isBefore(start)) return null;
    } on FormatException {
      return null;
    }
  } else {
    if (preset == 'yesterday') end = today.subtract(one);
    start = switch (preset) {
      'today' || 'yesterday' => end,
      'mtd' => _startOf(today, 'month'),
      'qtd' => _startOf(today, 'quarter'),
      'ytd' => _startOf(today, 'year'),
      'all' => DateTime.utc(1900),
      _ => null,
    };
  }
  if (start == null) return null;
  final days = end.difference(start).inDays + 1;
  if (days > 1000000) return null;
  return {
    'start': kitIsoDay(start),
    'end': kitIsoDay(end),
    'days': days,
    'previousStart': kitIsoDay(start.subtract(Duration(days: days))),
    'previousEnd': kitIsoDay(start.subtract(one)),
  };
}

Object? _dateFunction(String op, _Args a) {
  if (op == 'Today') return kitIsoDay(DateTime.now());
  if (op == 'Now') return DateTime.now().toUtc().toIso8601String();
  if (op == 'DateRange') return kitDateRange(a.s('value'));
  final start = _parseDate(a['date'] ?? a['from']);
  final day = _day(start);
  if (op == 'FormatDate') {
    if (const {'time', 'datetime'}.contains(a['style']) &&
        RegExp(r'^\d{4}-\d\d-\d\d$').hasMatch(a.s('date').trim())) {
      return null;
    }
    final pattern = switch (a['style']) {
      'short' => 'MMM d',
      'long' => 'EEEE, MMMM d, y',
      'weekday' => 'EEE',
      'month' => 'MMM y',
      'time' => 'h:mm a',
      'datetime' => 'MMM d, y, h:mm a',
      'iso' => 'yyyy-MM-dd',
      _ => 'MMM d, y',
    };
    return DateFormat(pattern, 'en_US').format(start);
  }
  if (op == 'StartOf') return kitIsoDay(_startOf(day, a.s('unit')));
  if (op == 'AddDays') {
    return kitIsoDay(day.add(Duration(days: a.n('days').toInt())));
  }
  if (op == 'AddMonths') {
    return kitIsoDay(_addMonths(day, a.n('months').toInt()));
  }
  final end = _day(_parseDate(a['to']));
  if (op == 'DaysBetween') return end.difference(day).inDays;
  var months = (end.year - day.year) * 12 + end.month - day.month;
  if (months > 0 && end.day < day.day) months--;
  if (months < 0 && end.day > day.day) months++;
  return months;
}
