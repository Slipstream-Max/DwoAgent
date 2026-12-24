import 'dart:convert';
import 'dart:math' as math;

import 'package:intl/intl.dart';
import 'package:openui_lang/openui_lang.dart' as ui;

import 'signatures.dart';

part 'kit_dates.dart';
part 'kit_stats.dart';

typedef _Args = Map<String, Object?>;

// Query results can be large. Bound generated lists and intermediate text
// before expansion, especially when the function appears inside @Each.
const _limit = 4096;
const _textLimit = 32768;
final kitFunctions = [
  for (final e in kitFunctionSignatures.entries)
    ui.defineFunction(
      name: e.key,
      description: e.key,
      params: [
        for (final k in e.value.split(' '))
          if (k.isNotEmpty)
            ui.PropDef(
              k.replaceAll('?', ''),
              ui.PropType.any,
              required: !k.endsWith('?'),
            ),
      ],
      fn: (args) {
        final output = _calculate(e.key, args);
        if (output is num && !output.isFinite) return null;
        if (output is List && output.length > _limit) return null;
        if (output is String && output.length > _textLimit) return null;
        return output;
      },
    ),
];

num? kitNumber(Object? value) {
  final n = value is num ? value : num.tryParse(value?.toString() ?? '');
  return n != null && n.isFinite ? n : null;
}

extension on _Args {
  num n(String key, [num fallback = 0]) => kitNumber(this[key]) ?? fallback;
  String s(String key, [String fallback = '']) =>
      this[key]?.toString() ?? fallback;
  List<Object?> rows([String key = 'list']) {
    final input = this[key];
    if (input is! List || input.length > _limit) {
      throw const FormatException('Invalid list');
    }
    return input;
  }
}

Object? _read(Object? row, String field) {
  if (field.isEmpty) return row;
  var current = row;
  for (final key in field.split('.')) {
    if (current is List) {
      final i = int.tryParse(key);
      if (i == null || i < 0 || i >= current.length) return null;
      current = current[i];
    } else if (current is Map) {
      current = current[key];
    } else {
      return null;
    }
  }
  return current;
}

// Input ids cross the boundary as strings. Compare lists and records by
// value, including after a query or window snapshot has rebuilt the objects.
String _identityOf(Object? item) {
  int budget = _limit;
  Object? key(Object? x, int depth) {
    if (--budget < 0 || depth > 48) {
      throw const FormatException('Excessive nesting');
    }
    if (x is num) {
      return x == 0 ? '0' : x.toString().replaceFirst(RegExp(r'\.0$'), '');
    }
    if (x is List) return [for (final v in x) key(v, depth + 1)];
    if (x is Map) {
      final keys = x.keys.whereType<String>().toList()..sort();
      return {for (final k in keys) k: key(x[k], depth + 1)};
    }
    return x;
  }

  return jsonEncode(key(item, 0));
}

bool _matches(Object? a, Object? b) =>
    a == b || _identityOf(a) == _identityOf(b);

Object? _calculate(String op, _Args a) {
  final v = a['value'];
  final text = a.s('text');
  final field = a.s('field');
  final item = a['item'];
  final n = a.n('n').toInt();
  int index(int i, int length) => (i < 0 ? length + i : i).clamp(0, length);
  switch (op) {
    case 'Default':
      return v == null || v == '' || (v is num && !v.isFinite)
          ? a['fallback']
          : v;
    case 'Upper':
      return text.toUpperCase();
    case 'Lower':
      return text.toLowerCase();
    case 'Trim':
      return text.trim();
    case 'Capitalize':
      return text.replaceAllMapped(
        RegExp(r'(^|\s)(\S)'),
        (m) => '${m[1]}${m[2]!.toUpperCase()}',
      );
    case 'Pad':
      return a
          .s('value')
          .padLeft(
            a.n('length').toInt().clamp(0, 4096),
            a.s('char', '0').split('').firstOrNull ?? '0',
          );
    case 'Join':
      final parts = a.rows().map((x) => _read(x, field)).whereType<Object>();
      final buffer = StringBuffer();
      for (final p in parts) {
        if (buffer.isNotEmpty) buffer.write(a.s('sep', ', '));
        buffer.write(p);
        if (buffer.length > _textLimit) return null;
      }
      return buffer.toString();
    case 'Plural':
      final word = a.s('word');
      return '${a.n('n')} ${a.n('n') == 1 ? word : a.s('plural', '${word}s')}';
    case 'Split':
      return text
          .split(a.s('sep', ','))
          .map((e) => e.trim())
          .where((s) => s.isNotEmpty)
          .take(_limit + 1)
          .toList();
    case 'Replace':
      final find = a.s('find'), replacement = a.s('replacement');
      if (find.isEmpty) return text;
      if (replacement.length > find.length &&
          find.allMatches(text).length * (replacement.length - find.length) +
                  text.length >
              _textLimit) {
        return null;
      }
      return text.replaceAll(find, replacement);
    case 'Duration':
      return kitDuration(a.n('seconds'), clock: a['style'] == 'clock');
    case 'Format':
      final kind = a['kind'] ?? 'number';
      return formatMetric(v, {
        'type': kind,
        'pad': kind == 'currency',
        'decimals':
            a['decimals'] ??
            (kind == 'currency'
                ? 2
                : kind == 'number'
                ? 2
                : 1),
        'currency': a['currency'],
      });
    case 'Append':
      return [...a.rows(), item];
    case 'Prepend':
      return [item, ...a.rows()];
    case 'Concat':
      return [...a.rows(), ...a.rows('more')];
    case 'Remove':
      return [
        for (final row in a.rows())
          if (!_matches(_read(row, field), v)) row,
      ];
    case 'RemoveAt':
      final list = a.rows(), raw = a.n('index').toInt();
      final at = raw < 0 ? raw + list.length : raw;
      return [
        for (final (i, row) in list.indexed)
          if (i != at) row,
      ];
    case 'Update':
      return [
        for (final row in a.rows())
          if (row is Map && _matches(_read(row, field), v))
            {...row, a.s('setField'): a['setValue']}
          else
            row,
      ];
    case 'Toggle':
      final list = a.rows();
      return list.any((e) => _matches(e, item))
          ? list.where((e) => !_matches(e, item)).toList()
          : [...list, item];
    case 'Includes':
      return a['list'] is String
          ? item != null && a.s('list').contains('$item')
          : a.rows().any((x) => _matches(x, item));
    case 'Find':
      return a.rows().where((x) => _matches(_read(x, field), v)).firstOrNull;
    case 'IndexOf':
      return a.rows().indexWhere((v) => _matches(v, item));
    case 'Take':
      final list = a.rows();
      return n >= 0
          ? list.take(n).toList()
          : list.skip(index(n, list.length)).toList();
    case 'Slice':
      final string = a['list'] is String;
      final list = string ? a.s('list').runes.toList() : a.rows();
      final start = index(a.n('start').toInt(), list.length);
      final end = index(a.n('end', list.length).toInt(), list.length);
      final sub = list.sublist(start, math.max(start, end));
      return string ? String.fromCharCodes(sub.cast<int>()) : sub;
    case 'Unique':
      final seen = <String>{};
      return [
        for (final row in a.rows())
          if (seen.add(_identityOf(row))) row,
      ];
    case 'Reverse':
      return a.rows().reversed.toList();
    case 'Range':
      final start = a.n('start'), step = a.n('step', 1);
      if (step == 0) return null;
      final count = ((a.n('end') - start) / step).ceil();
      if (count > _limit) return null;
      return [for (int i = 0; i < count; i++) start + i * step];
    case 'Pick':
      final list = a.rows();
      return list.isEmpty ? null : list[math.Random().nextInt(list.length)];
    case 'Shuffle':
      return [...a.rows()]..shuffle();
    case 'Flatten':
      return a
          .rows()
          .expand((x) => x is List ? x : <Object?>[x])
          .take(_limit + 1)
          .toList();
    case 'Chunk':
      final list = a.rows(), size = a.n('size').toInt();
      if (size <= 0) return null;
      return [
        for (int i = 0; i < list.length; i += size)
          list.sublist(i, math.min(list.length, i + size)),
      ];
    case 'Pow':
      return math.pow(a.n('base').toDouble(), a.n('exponent'));
    case 'Sqrt':
      return math.sqrt(a.n('number'));
    case 'Random':
      final min = a.n('min'), max = a.n('max');
      if (min > max) return null;
      if (a['integer'] == true) {
        final span = max.floor() - min.ceil() + 1;
        return span < 1
            ? null
            : min.ceil() + (math.Random().nextDouble() * span).floor();
      }
      return min + math.Random().nextDouble() * (max - min);
    case 'Clamp':
      return a.n('number').clamp(a.n('min'), a.n('max'));
    case 'Percent':
      return a.n('total') == 0 ? 0 : a.n('part') / a.n('total') * 100;
    case 'Lerp':
      return a.n('a') + (a.n('b') - a.n('a')) * a.n('t');
    case 'Payment':
      final rate = a.n('rate') / (a['rateUnit'] == 'decimal' ? 1 : 100);
      final count = a.n('periods');
      if (rate <= -1 || count <= 0) return null;
      return rate == 0
          ? a.n('principal') / count
          : a.n('principal') * rate / (1 - math.pow(1 + rate, -count));
    case 'Convert':
      return _convertUnit(
        a.n('value'),
        a.s('from').trim().toLowerCase(),
        a.s('to').trim().toLowerCase(),
      );
    case 'Allocate':
      return _allocate(a);
    case 'MixColor':
      List<int> rgb(String hex) {
        var h = hex.trim().replaceFirst('#', '');
        if (h.length == 3) h = h.split('').map((s) => s + s).join();
        if (h.length != 6) throw const FormatException('Invalid color');
        return [
          for (int i = 0; i < 6; i += 2)
            int.parse(h.substring(i, i + 2), radix: 16),
        ];
      }
      final from = rgb(a.s('from')),
          to = rgb(a.s('to')),
          t = a.n('t').clamp(0, 1);
      return '#${[for (int i = 0; i < 3; i++) (from[i] + (to[i] - from[i]) * t).round().toRadixString(16).padLeft(2, '0')].join()}';
    case 'Now':
    case 'Today':
    case 'FormatDate':
    case 'AddDays':
    case 'AddMonths':
    case 'DaysBetween':
    case 'MonthsBetween':
    case 'StartOf':
    case 'DateRange':
      return _dateFunction(op, a);
    default:
      return _dataFunction(op, a);
  }
}

const _units = <Map<String, num>>[
  {
    'm': 1,
    'mm': .001,
    'cm': .01,
    'km': 1000,
    'ft': .3048,
    'in': .0254,
    'yd': .9144,
    'mi': 1609.344,
  },
  {
    'kg': 1,
    'mg': 1e-6,
    'g': .001,
    'oz': .028349523125,
    'lb': .45359237,
    'st': 6.35029318,
  },
  {
    'l': 1,
    'ml': .001,
    'tsp': .00492892159375,
    'tbsp': .01478676478125,
    'floz': .0295735295625,
    'cup': .2365882365,
    'pt': .473176473,
    'qt': .946352946,
    'gal': 3.785411784,
  },
  {'m/s': 1, 'km/h': 1 / 3.6, 'mph': .44704, 'kn': 1852 / 3600},
  {'m2': 1, 'km2': 1e6, 'ft2': .09290304, 'ha': 10000, 'acre': 4046.8564224},
];
num? _convertUnit(num v, String from, String to) {
  for (final units in _units) {
    if (units.containsKey(from) && units.containsKey(to)) {
      return v * units[from]! / units[to]!;
    }
  }
  final c = switch (from) {
    'c' => v,
    'f' => (v - 32) * 5 / 9,
    'k' => v - 273.15,
    _ => null,
  };
  if (c == null) return null;
  return switch (to) {
    'c' => c,
    'f' => c * 1.8 + 32,
    'k' => c + 273.15,
    _ => null,
  };
}

List<num>? _allocate(_Args a) {
  final scale = math.pow(10, a.n('decimals', 2).toInt().clamp(0, 8));
  final parts = a.rows('weights').map(kitNumber).whereType<num>().toList();
  if (parts.any((v) => v < 0)) return null;
  final sum = parts.fold<num>(0, (x, y) => x + y);
  if (parts.isEmpty || parts.length != a.rows('weights').length) return null;
  if (sum == 0) return List<num>.filled(parts.length, 0);
  final total = a.n('total');
  final count = (total.abs() * scale).round();
  final shares = [for (final w in parts) count * w / sum];
  final rounded = shares.map((v) => v.floor()).toList();
  final order = List<int>.generate(parts.length, (i) => i)
    ..sort((i, j) {
      final v = (shares[j] - rounded[j]).compareTo(shares[i] - rounded[i]);
      return v == 0 ? i.compareTo(j) : v;
    });
  final rest = count - rounded.fold<int>(0, (s, v) => s + v);
  for (final i in order.take(rest)) {
    rounded[i]++;
  }
  return [for (final v in rounded) total.sign * v / scale];
}

String kitDuration(num seconds, {bool clock = false}) {
  final n = seconds.abs().round(), sign = seconds < 0 ? '-' : '';
  final h = n ~/ 3600, m = n ~/ 60 % 60, s = n % 60;
  String two(int i) => i.toString().padLeft(2, '0');
  if (clock) return sign + (h > 0 ? '$h:${two(m)}:${two(s)}' : '$m:${two(s)}');
  if (h > 0) return '$sign${h}h${m > 0 ? ' ${m}m' : ''}';
  if (m > 0) return '$sign${m}m${s > 0 ? ' ${two(s)}s' : ''}';
  return '$sign${s}s';
}

String formatMetric(Object? value, [Object? format]) {
  if (value == null) return '—';
  if (value is! num) return value.toString();
  if (!value.isFinite) return '—';
  final opts = format is Map ? format : const {};
  final kind = (opts['type'] ?? format ?? 'number').toString();
  final currency =
      kind.startsWith('currency') ||
      (kind == 'compact' && opts['currency'] != null);
  final currencyCode = opts['currency']?.toString() ?? 'USD';
  final places = kitNumber(opts['decimals'])?.toInt().clamp(0, 8);
  if (kind == 'duration') {
    if (value.abs() < 1 && value != 0) return '${(value * 1000).round()}ms';
    if (value.abs() < 60) return '${formatMetric(value)}s';
    return kitDuration(value);
  }
  final display = switch (kind) {
    'ratio' => value * 100,
    'ms' when value.abs() >= 1000 => value / 1000,
    _ => value,
  };
  final suffix = switch (kind) {
    'percent' || 'ratio' => '%',
    'days' => 'd',
    'multiplier' => '×',
    'ms' => value.abs() >= 1000 ? ' s' : ' ms',
    _ => '',
  };
  final compact = kind.contains('compact');
  final digits =
      places ??
      (kind == 'currency-precise'
          ? 2
          : currency && !compact
          ? 0
          : 2);
  final formatter = compact
      ? NumberFormat.compact(locale: 'en_US')
      : NumberFormat.decimalPattern('en_US');
  if (compact) {
    formatter.significantDigits = 3;
  }
  if (!compact || places != null) {
    formatter.maximumFractionDigits = digits;
    formatter.minimumFractionDigits = opts['pad'] == false
        ? 0
        : places ?? (kind == 'currency-precise' ? 2 : 0);
  }
  final symbol = currency
      ? NumberFormat.simpleCurrency(
          name: currencyCode,
          locale: 'en_US',
        ).currencySymbol
      : '';
  return '${opts['prefix'] ?? ''}$symbol${formatter.format(display)}$suffix${opts['suffix'] ?? ''}';
}
