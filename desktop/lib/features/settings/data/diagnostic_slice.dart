import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

const diagnosticMaxBodyBytes = 64 * 1024;
const _window = Duration(hours: 24);
const _recordsPerHour = 16;
const _maxRollBytes = 16 * 1024 * 1024;
const _maxLineBytes = 64 * 1024;

// Exact tracing target, severity and event from the daemon source. No wildcard
// targets, no text matching, and no passthrough for unknown fields or events.
enum _Kind {
  daemonStarting('dwo', 'INFO', 'daemon.starting'),
  daemonReady('dwo', 'INFO', 'daemon.ready'),
  daemonShutdownRequested('dwo', 'INFO', 'daemon.shutdown_requested'),
  daemonStopped('dwo', 'INFO', 'daemon.stopped'),
  daemonFailed('dwo', 'ERROR', 'daemon.failed'),
  loggingInitialized('dwo_host::logging', 'INFO', 'logging.initialized'),
  logCleanupFailed('dwo_host::logging', 'WARN', 'logging.cleanup_failed'),
  loggingProfileFallback(
    'dwo_host::logging',
    'WARN',
    'logging.profile_fallback',
  ),
  configApplyFailed('dwo_host::host', 'WARN', 'config.apply_failed'),
  ipcConnectionFailed('dwo_ipc', 'WARN', 'ipc.connection_failed'),
  websocketConfigFailed('dwo_websocket', 'WARN', 'websocket.config_failed'),
  websocketListenFailed('dwo_websocket', 'WARN', 'websocket.listen_failed'),
  websocketAcceptFailed('dwo_websocket', 'WARN', 'websocket.accept_failed'),
  websocketConnectionFailed(
    'dwo_websocket',
    'DEBUG',
    'websocket.connection_failed',
  ),
  channelStarted('dwo_channels::gateway', 'INFO', 'channel.started'),
  channelStopped('dwo_channels::gateway', 'INFO', 'channel.stopped'),
  channelStartFailed('dwo_channels::gateway', 'ERROR', 'channel.start_failed'),
  channelObserverRestoreFailed(
    'dwo_channels::gateway',
    'WARN',
    'channel.observer_restore_failed',
  ),
  scheduleTickFailed(
    'dwo_host::schedule::runtime',
    'ERROR',
    'schedule.tick_failed',
  ),
  scheduleHistoryWriteFailed(
    'dwo_host::schedule::runtime',
    'ERROR',
    'schedule.history_write_failed',
  ),
  noticeLagged(
    'dwo_host::host::session_notify',
    'WARN',
    'session.notice_lagged',
  ),
  liveEventsLagged(
    'dwo_agent_service::events',
    'WARN',
    'session.live_events_lagged',
  ),
  replayRetry('dwo_agent_service::events', 'WARN', 'session.replay_retry'),
  modelRequestStarted(
    'dwo_agent_service::model_request',
    'DEBUG',
    'model.request_started',
  ),
  modelRequestCompleted(
    'dwo_agent_service::model_request',
    'INFO',
    'model.request_completed',
  ),
  modelRequestFailed(
    'dwo_agent_service::model_request',
    'WARN',
    'model.request_failed',
  ),
  toolBatchStarted(
    'dwo_agent_service::tool_exec',
    'INFO',
    'tool.batch_started',
  ),
  toolBatchCompleted(
    'dwo_agent_service::tool_exec',
    'INFO',
    'tool.batch_completed',
  ),
  compactionStarted(
    'dwo_agent_service::compaction',
    'INFO',
    'context.compaction_started',
  ),
  compactionCompleted(
    'dwo_agent_service::compaction',
    'INFO',
    'context.compaction_completed',
  ),
  compactionFailed(
    'dwo_agent_service::compaction',
    'WARN',
    'context.compaction_background_failed',
  );

  const _Kind(this.target, this.level, this.event);
  final String target;
  final String level;
  final String event;
  int get priority => switch (level) {
    'ERROR' => 3,
    'WARN' => 2,
    'INFO' => 1,
    _ => 0,
  };
}

final _rules = {
  for (final kind in _Kind.values) (kind.target, kind.level, kind.event): kind,
};

class _Record {
  const _Record(this.kind, this.at, {this.elapsed, this.attempt, this.skipped});
  final _Kind kind;
  final DateTime at;
  final String? elapsed;
  final int? attempt;
  final String? skipped;

  Map<String, Object?> wire(DateTime incident) => {
    'event': kind.event,
    'seconds_before': incident.difference(at).inSeconds,
    if (elapsed != null) 'elapsed_bucket': elapsed,
    if (attempt != null) 'attempt': attempt,
    if (skipped != null) 'skipped_bucket': skipped,
  };
}

class DiagnosticSlice {
  DiagnosticSlice._(
    this.incidentAt,
    List<_Record> records, {
    required this.coverageLimited,
    required this.omittedRecords,
  }) : _records = List.unmodifiable(records);

  final DateTime incidentAt;
  final List<_Record> _records;
  final bool coverageLimited;
  final int omittedRecords;

  Map<String, Object?> report(String id) => {
    'schema_version': 2,
    'report_id': id,
    'occurred_at': incidentAt.millisecondsSinceEpoch ~/ 1000,
    'coverage_limited': coverageLimited,
    'omitted_records': omittedRecords,
    'records': [for (final record in _records) record.wire(incidentAt)],
  };
}

/// The trigger is still an explicit daemon failure, not an inferred crash.
/// Find an incident in the last 24 hours, then independently scan the 24 hours
/// ending at that incident (up to three rolls across both passes). All raw I/O
/// and parsing stay on a worker isolate, and only typed records leave it.
Future<DiagnosticSlice?> readDiagnosticSlice(
  Directory logDirectory, {
  required DateTime now,
  required DateTime enabledSince,
  required DateTime handledThrough,
}) {
  final path = logDirectory.path;
  return Isolate.run(() => _readSlice(path, now, enabledSince, handledThrough));
}

DiagnosticSlice? _readSlice(
  String path,
  DateTime now,
  DateTime enabledSince,
  DateTime handledThrough,
) {
  final minIncident = _later(now.subtract(_window), enabledSince);
  if (minIncident.isAfter(now)) return null;
  DateTime? found;
  final detectionLimited = _scanRolls(path, minIncident, now, (line) {
    // The target/level/timestamp are also checked by the typed parser below.
    final record = _parseRecord(line, failureOnly: true);
    if (record == null ||
        record.at.isBefore(minIncident) ||
        record.at.isAfter(now) ||
        !record.at.isAfter(handledThrough)) {
      return;
    }
    if (found == null || record.at.isAfter(found!)) found = record.at;
  });
  final incident = found;
  if (incident == null) return null;

  final fullStart = incident.subtract(_window);
  final start = _later(fullStart, enabledSince);
  final hours = List.generate(24, (_) => <_Record>[]);
  var eligible = 0;
  final contextLimited = _scanRolls(path, start, incident, (line) {
    final record = _parseRecord(line);
    if (record == null ||
        record.at.isBefore(start) ||
        record.at.isAfter(incident)) {
      return;
    }
    // Append the known trigger exactly once and last, even if its line was
    // duplicated, or a competing record has the same timestamp.
    if (record.kind == _Kind.daemonFailed && record.at == incident) return;
    eligible++;
    final hour = math.min(23, incident.difference(record.at).inHours);
    final bucket = hours[hour];
    if (bucket.length < _recordsPerHour) {
      bucket.add(record);
      return;
    }
    // Cap busy hours independently so very recent noise cannot erase all
    // older context. Retain higher-severity then newer records in each hour.
    var worst = 0;
    for (var i = 1; i < bucket.length; i++) {
      if (_prefer(bucket[worst], bucket[i])) worst = i;
    }
    if (_prefer(record, bucket[worst])) bucket[worst] = record;
  });
  final records = hours.expand((hour) => hour).toList()
    ..sort((a, b) => a.at.compareTo(b.at));
  final omitted = eligible - records.length;
  records.add(_Record(_Kind.daemonFailed, incident));
  return DiagnosticSlice._(
    incident,
    records,
    coverageLimited:
        detectionLimited || contextLimited || start.isAfter(fullStart),
    omittedRecords: omitted,
  );
}

bool _prefer(_Record a, _Record b) => a.kind.priority != b.kind.priority
    ? a.kind.priority > b.kind.priority
    : a.at.isAfter(b.at);

DateTime _later(DateTime a, DateTime b) => a.isAfter(b) ? a : b;

DateTime _utcDay(DateTime time) {
  final utc = time.toUtc();
  return DateTime.utc(utc.year, utc.month, utc.day);
}

/// Iterate bounded JSONL lines without loading whole rolls into memory. A
/// partial/oversized line is discarded whole, never parsed as a suffix.
bool _scanRolls(
  String path,
  DateTime from,
  DateTime through,
  void Function(Uint8List) visit,
) {
  var limited = false;
  final endDay = _utcDay(through);
  for (
    var day = _utcDay(from);
    !day.isAfter(endDay);
    day = day.add(const Duration(days: 1))
  ) {
    final stamp = day.toIso8601String().substring(0, 10);
    final file = File('$path${Platform.pathSeparator}dwo.$stamp.jsonl');
    try {
      if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        limited = true;
        continue;
      }
      final reader = file.openSync();
      try {
        final length = reader.lengthSync();
        final offset = math.max(0, length - _maxRollBytes);
        reader.setPositionSync(offset);
        var remaining = length - offset;
        var dropping = offset != 0;
        if (dropping) limited = true;
        final line = BytesBuilder(copy: false);
        while (remaining > 0) {
          final bytes = reader.readSync(math.min(remaining, _maxLineBytes));
          if (bytes.isEmpty) {
            limited = true;
            break;
          }
          remaining -= bytes.length;
          var start = 0;
          for (var i = 0; i < bytes.length; i++) {
            if (bytes[i] != 10) continue;
            if (!dropping && line.length + i - start <= _maxLineBytes) {
              line.add(Uint8List.sublistView(bytes, start, i));
              if (line.isNotEmpty) visit(line.takeBytes());
            } else {
              limited = true;
              line.clear();
            }
            dropping = false;
            start = i + 1;
          }
          if (!dropping && start < bytes.length) {
            if (line.length + bytes.length - start <= _maxLineBytes) {
              line.add(Uint8List.sublistView(bytes, start));
            } else {
              dropping = true;
              limited = true;
              line.clear();
            }
          }
        }
        // A live writer may not have committed the last record yet.
        if (line.isNotEmpty) limited = true;
      } finally {
        reader.closeSync();
      }
    } on FileSystemException {
      limited = true;
    }
  }
  return limited;
}

_Record? _parseRecord(Uint8List line, {bool failureOnly = false}) {
  try {
    final raw = jsonDecode(utf8.decode(line));
    if (raw is! Map<String, dynamic>) return null;
    final kind = _rules[(raw['target'], raw['level'], raw['event'])];
    if (kind == null || (failureOnly && kind != _Kind.daemonFailed)) {
      return null;
    }
    final timestamp = raw['timestamp'];
    if (timestamp is! String || !timestamp.endsWith('Z')) return null;
    final at = DateTime.tryParse(timestamp);
    if (at == null) return null;
    final elapsed = switch (kind) {
      _Kind.modelRequestCompleted ||
      _Kind.modelRequestFailed ||
      _Kind.toolBatchCompleted ||
      _Kind.compactionCompleted => _elapsedBucket(raw['duration_ms']),
      _ => null,
    };
    final attempt = switch (kind) {
      _Kind.modelRequestStarted ||
      _Kind.modelRequestCompleted ||
      _Kind.modelRequestFailed => raw['attempt'],
      _ => null,
    };
    final skipped = switch (kind) {
      _Kind.noticeLagged ||
      _Kind.liveEventsLagged => _skippedBucket(raw['skipped']),
      _ => null,
    };
    return _Record(
      kind,
      at,
      elapsed: elapsed,
      attempt: attempt is int && attempt >= 1 && attempt <= 32 ? attempt : null,
      skipped: skipped,
    );
  } on FormatException {
    return null;
  }
}

String? _elapsedBucket(Object? duration) => switch (duration) {
  int n when n >= 0 && n < 100 => 'lt_100ms',
  int n when n >= 100 && n < 1000 => 'lt_1s',
  int n when n >= 1000 && n < 10000 => 'lt_10s',
  int n when n >= 10000 && n < 60000 => 'lt_60s',
  int n when n >= 60000 && n <= 86400000 => 'gte_60s',
  _ => null,
};

String? _skippedBucket(Object? skipped) => switch (skipped) {
  1 => 'one',
  int n when n >= 2 && n < 10 => 'few',
  int n when n >= 10 && n <= 1000000 => 'many',
  _ => null,
};
