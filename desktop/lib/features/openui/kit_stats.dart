part of 'kit_functions.dart';

Map<Object, List<Object?>> _groups(List<Object?> rows, String field) {
  final out = <Object, List<Object?>>{};
  for (final row in rows) {
    final key = _read(row, field);
    if (key is num || key is String) (out[key!] ??= []).add(row);
  }
  return out;
}

num _aggregate(List<Object?> rows, String field, String op) {
  if (op == 'count') return rows.length;
  final vals = rows.map((r) => kitNumber(_read(r, field))).whereType<num>();
  if (vals.isEmpty) return 0;
  return switch (op) {
    'min' => vals.reduce(math.min),
    'max' => vals.reduce(math.max),
    'avg' => vals.reduce((x, y) => x + y) / vals.length,
    _ => vals.reduce((x, y) => x + y),
  };
}

int _compareValues(Object? a, Object? b) {
  final x = kitNumber(a), y = kitNumber(b);
  if (x != null && y != null) return x.compareTo(y);
  try {
    return _day(_parseDate(a)).compareTo(_day(_parseDate(b)));
  } catch (_) {
    return a.toString().compareTo(b.toString());
  }
}

Object? _dataFunction(String op, _Args a) {
  if (op == 'Change') {
    final prev = a.n('previous');
    return prev == 0 ? null : (a.n('current') - prev) / prev.abs() * 100;
  }
  if (op == 'Stats' || op == 'Histogram') {
    final list =
        a.rows('values').whereType<num>().where((v) => v.isFinite).toList()
          ..sort();
    final n = list.length;
    final min = a.n('min', list.firstOrNull ?? 0),
        max = a.n('max', list.lastOrNull ?? 0);
    if (op == 'Stats') {
      final mean = n == 0 ? 0 : list.reduce((x, y) => x + y) / n;
      final variance =
          list.fold<num>(0, (s, v) => s + (v - mean) * (v - mean)) /
          math.max(n, 1);
      return {
        'count': n,
        'min': min,
        'max': max,
        'mean': mean,
        'median': n == 0 ? 0 : (list[(n - 1) ~/ 2] + list[n ~/ 2]) / 2,
        'stdev': math.sqrt(variance),
      };
    }
    final bins = a.n('bins').toInt();
    if (bins <= 0 || bins > 500) return null;
    final counts = List.filled(bins, 0);
    final end = max > min ? max : min + 1;
    final step = (end - min) / bins;
    if (!(step > 0) || !step.isFinite) return null;
    final decimals = (1 - (math.log(step) / math.ln10).floor()).clamp(0, 16);
    for (final v in list) {
      if (v < min || v > end) continue;
      counts[step == 0 ? 0 : ((v - min) / step).floor().clamp(0, bins - 1)]++;
    }
    return [
      for (int i = 0; i < bins; i++)
        {
          'key': num.parse((min + i * step).toStringAsFixed(decimals))
              .toString()
              .replaceFirst(RegExp(r'\.0$'), ''),
          'value': counts[i],
        },
    ];
  }
  final rows = a.rows('rows'),
      field = a.s('field'),
      agg = a.s('agg', field.isEmpty ? 'count' : 'sum');
  switch (op) {
    case 'GroupBy':
      return [
        for (final e in _groups(rows, a.s('key')).entries)
          {'key': e.key, 'value': _aggregate(e.value, field, agg)},
      ];
    case 'Pivot':
      final cols = _groups(rows, a.s('colKey')).keys;
      final groups = _groups(rows, a.s('rowKey'));
      if (groups.length * cols.length > _limit * 4) return null;
      return [
        for (final group in groups.entries)
          {
            'key': group.key,
            for (final key in cols) '$key': 0,
            for (final col in _groups(group.value, a.s('colKey')).entries)
              '${col.key}': _aggregate(col.value, field, agg),
          },
      ];
    case 'Top':
      final sorted =
          rows.indexed
              .where((e) => kitNumber(_read(e.$2, field)) != null)
              .toList()
            ..sort((x, y) {
              final c = _compareValues(_read(x.$2, field), _read(y.$2, field));
              return c == 0
                  ? x.$1.compareTo(y.$1)
                  : a['direction'] == 'asc'
                  ? c
                  : -c;
            });
      return sorted
          .take(a.n('n').toInt().clamp(0, _limit))
          .map((e) => e.$2)
          .toList();
    case 'Between':
      return rows.where((row) {
        final val = _read(row, field);
        return val != null &&
            (a['min'] == null || _compareValues(val, a['min']) >= 0) &&
            (a['max'] == null || _compareValues(val, a['max']) <= 0);
      }).toList();
    case 'Bucket':
      final unit = a.s('unit');
      final map = <DateTime, List<Object?>>{};
      for (final row in rows) {
        try {
          final d = _day(_parseDate(_read(row, a.s('dateField'))));
          (map[_startOf(d, unit)] ??= []).add(row);
        } catch (_) {
          continue;
        }
      }
      if (map.isEmpty) return [];
      final keys = map.keys.toList()..sort();
      final result = <Object>[];
      var current = keys.first;
      for (var i = 0; !current.isAfter(keys.last); i++) {
        if (i >= _limit) return null;
        final group = map[current];
        final label = kitIsoDay(current);
        if (group != null || agg == 'count' || agg == 'sum') {
          result.add({
            'key': unit == 'month' ? label.substring(0, 7) : label,
            'value': group == null ? 0 : _aggregate(group, field, agg),
          });
        }
        current = unit == 'month'
            ? _addMonths(current, 1)
            : current.add(Duration(days: unit == 'week' ? 7 : 1));
      }
      return result;
    case 'Cumulative':
    case 'MovingAvg':
      final values = [
        for (final row in rows) kitNumber(_read(row, field)) ?? 0,
      ];
      if (op == 'MovingAvg' && a.n('window') < 1) return null;
      final window = a.n('window').toInt().clamp(1, _limit);
      num total = 0;
      return List<Object?>.generate(rows.length, (i) {
        total += values[i];
        if (op == 'MovingAvg' && i >= window) total -= values[i - window];
        final v = op == 'MovingAvg' ? total / math.min(i + 1, window) : total;
        final row = rows[i];
        return field.isNotEmpty && row is Map ? {...row, field: v} : v;
      });
    default:
      throw UnsupportedError(op);
  }
}
