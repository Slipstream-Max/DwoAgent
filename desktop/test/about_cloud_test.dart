import 'dart:convert';
import 'dart:io';

import 'package:dwo_desktop/features/settings/data/about_cloud.dart';
import 'package:dwo_desktop/features/settings/data/diagnostic_slice.dart';
import 'package:dwo_desktop/features/settings/state/about_controller.dart';
import 'package:dwo_desktop/storage/app_paths.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory temp;
  late HttpServer server;
  late DateTime now;
  late List<({Uri uri, String? id, String? version})> checks;
  late List<({String? installationId, Map<String, dynamic> body})> reports;
  late int releaseStatus;
  late String remoteVersion;
  late int reportStatus;
  late String endpoint;
  late File preferences;

  AboutController client({String? updateEndpoint, String? version = '1.2.9'}) {
    final controller = AboutController(
      storage: JsonFileStorage(preferences),
      cloud: AboutCloud(
        updateEndpoint: updateEndpoint ?? '$endpoint/api/v1/releases/latest',
        diagnosticsEndpoint: '$endpoint/api/v1/diagnostics/reports',
        productVersion: version,
        platform: 'windows',
        arch: 'arm64',
      ),
      logDirectory: temp,
      clock: () => now,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('dwo_about_test_');
    preferences = File('${temp.path}/preferences.json');
    now = DateTime.utc(2026, 11, 21, 1);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    endpoint = 'http://127.0.0.1:${server.port}';
    checks = [];
    reports = [];
    releaseStatus = HttpStatus.ok;
    reportStatus = HttpStatus.accepted;
    remoteVersion = '1.2.10';
    server.listen((request) async {
      final id = request.headers.value('x-dwo-installation-id');
      final version = request.headers.value('x-dwo-installed-version');
      final response = request.response;
      response.headers.contentType = ContentType.json;
      if (request.method == 'GET') {
        checks.add((uri: request.uri, id: id, version: version));
        response.statusCode = releaseStatus;
        response.write(
          jsonEncode(
            releaseStatus == HttpStatus.notFound
                ? {'error': 'release not found'}
                : {
                    'version': remoteVersion,
                    'platform': 'windows',
                    'arch': 'arm64',
                    'channel': 'stable',
                    'download_url': '$endpoint/download.exe',
                  },
          ),
        );
      } else {
        expect(request.uri.path, '/api/v1/diagnostics/reports');
        reports.add((
          installationId: id,
          body: jsonDecode(
            await utf8.decoder.bind(request).join(),
          ) as Map<String, dynamic>,
        ));
        response.statusCode = reportStatus;
        response.write(
          jsonEncode({'accepted': reportStatus == HttpStatus.accepted}),
        );
      }
      await response.close();
    });
    addTearDown(() async {
      await server.close(force: true);
      await temp.delete(recursive: true);
    });
  });

  Future<void> log(
    DateTime at,
    String event, {
    String target = 'dwo',
    String? level,
    Map<String, Object?> fields = const {},
  }) async {
    final day = at.toIso8601String().split('T').first;
    await File('${temp.path}/dwo.$day.jsonl').writeAsString(
      '${jsonEncode({
        'timestamp': at.toIso8601String(),
        'target': target,
        'level': level ?? (event == 'daemon.failed' || event == 'process.panic' ? 'ERROR' : 'INFO'),
        'event': event,
        'message': 'private chat string',
        'error': 'secret token',
        'tool_args': {'cwd': 'private path'},
        'output': 'terminal output',
        'prompt': 'private prompt',
        'span': {'api_key': 'private key'},
        ...fields,
      })}\n',
      mode: FileMode.append,
    );
  }

  test(
    'first launch, weekly interval, manual while off, and persisted cadence',
    () async {
      final first = client();
      await first.start();
      expect(first.frequency, UpdateFrequency.weekly);
      expect(first.autoCheck, isTrue);
      expect(first.update.status, CloudStatus.update);
      expect(first.update.version, '1.2.10');
      expect(first.update.download?.path, '/download.exe');
      expect(isOpaqueId(checks.single.id), isTrue);
      expect(checks.single.version, '1.2.9');
      expect(checks.single.uri.queryParameters, {
        'platform': 'windows',
        'arch': 'arm64',
        'channel': 'stable',
      });
      now = now.add(const Duration(days: 6, hours: 23));
      await client().start();
      expect(checks, hasLength(1));
      now = now.add(const Duration(hours: 1));
      final next = client();
      await next.start();
      expect(checks, hasLength(2));
      await next.setFrequency(UpdateFrequency.daily);
      await next.setAutoCheck(false);
      now = now.add(const Duration(days: 2));
      final disabled = client();
      await disabled.start();
      expect(disabled.frequency, UpdateFrequency.daily);
      expect(disabled.autoCheck, isFalse);
      expect(checks, hasLength(2));
      await disabled.check();
      expect(checks, hasLength(3));
      await disabled.setAutoCheck(true);
      await client().start();
      expect(checks, hasLength(3));
      now = now.add(const Duration(days: 1));
      await client().start();
      expect(checks, hasLength(4));
    },
  );

  test('failed request throttles next startup; unconfigured does not consume interval', () async {
    final unconfigured = client(updateEndpoint: '');
    await unconfigured.start();
    expect(unconfigured.update.status, CloudStatus.unconfigured);
    expect(checks, isEmpty);
    final first = client();
    releaseStatus = HttpStatus.serviceUnavailable;
    await first.start();
    expect(first.update.status, CloudStatus.failed);
    expect(checks, hasLength(1));
    await first.start();
    await client().start();
    expect(checks, hasLength(1));
    final manual = client();
    releaseStatus = HttpStatus.notFound;
    await manual.check();
    expect(manual.update.status, CloudStatus.noRelease);
    releaseStatus = HttpStatus.ok;
    remoteVersion = '1.1.99';
    await manual.check();
    expect(manual.update.status, CloudStatus.current);
    expect(manual.update.download, isNull);
  });

  test('installation identity is automatic and stable across checks', () async {
    await preferences.writeAsString(
      jsonEncode({'about.autoCheck': false, 'about.shareStats': false}),
    );
    final first = client();
    await first.start();
    expect(checks, isEmpty);
    await first.check();
    final id = checks.single.id;
    expect(isOpaqueId(id), isTrue);
    expect(checks.single.version, '1.2.9');
    final second = client();
    await second.check();
    expect(checks.last.id, id);
    expect(checks.last.version, '1.2.9');
    expect(reports, isEmpty);
  });

  test('only a post-opt-in explicit daemon failure is previewed and sent by consent', () async {
    await log(now.subtract(const Duration(minutes: 20)), 'daemon.failed');
    final disabled = client();
    await disabled.setAutoCheck(false);
    await disabled.start();
    expect(disabled.diagnosticsEnabled, isFalse);
    expect(disabled.diagnosticPreview(), isNull);
    await disabled.submitDiagnostic();
    expect(reports, isEmpty);

    await disabled.check();
    await disabled.setDiagnostics(true);
    now = now.add(const Duration(minutes: 5));
    await log(now, 'process.panic', target: 'dwo_host::logging');
    await log(now, 'daemon.failed', target: 'untrusted_target');
    final ambiguous = client();
    await ambiguous.start();
    expect(ambiguous.pending, isNull);

    await log(now, 'daemon.starting');
    await log(now.add(const Duration(minutes: 1)), 'daemon.failed');
    await log(now.add(const Duration(minutes: 2)), 'daemon.ready');
    now = now.add(const Duration(minutes: 3));
    final review = client();
    await review.start();
    final preview = review.diagnosticPreview()!;
    expect(
      preview.keys,
      unorderedEquals([
        'schema_version',
        'report_id',
        'occurred_at',
        'records',
        'coverage_limited',
        'omitted_records',
      ]),
    );
    expect(preview['schema_version'], 2);
    expect(preview['records'], [
      {'event': 'daemon.starting', 'seconds_before': 60},
      {'event': 'daemon.failed', 'seconds_before': 0},
    ]);
    for (final sensitive in [
      'private',
      'secret',
      'terminal',
      'installation',
      checks.single.id!,
    ]) {
      expect(jsonEncode(preview), isNot(contains(sensitive)));
    }
    expect(reports, isEmpty);

    reportStatus = HttpStatus.serviceUnavailable;
    await review.submitDiagnostic();
    expect(review.sendFailed, isTrue);
    final restart = client();
    await restart.start();
    expect(reports, hasLength(1));
    expect(restart.diagnosticPreview(), preview);
    reportStatus = HttpStatus.accepted;
    await restart.submitDiagnostic();
    expect(reports, hasLength(2));
    expect(reports.every((request) => request.installationId == null), isTrue);
    expect(
      reports.every(
        (request) => jsonEncode(request.body) == jsonEncode(preview),
      ),
      isTrue,
    );
    final handled = client();
    await handled.start();
    expect(handled.pending, isNull);
  });

  test('24-hour slice uses daemon log timestamps across UTC rotations, not launch time', () async {
    final incident = DateTime.utc(2026, 11, 20, 23, 50);
    now = incident.subtract(const Duration(hours: 26));
    final prefs = client();
    await prefs.setAutoCheck(false);
    await prefs.setDiagnostics(true);
    await log(
      incident.subtract(const Duration(hours: 24, seconds: 1)),
      'daemon.stopped',
    );
    await log(
      incident.subtract(const Duration(hours: 24)),
      'logging.initialized',
      target: 'dwo_host::logging',
    );
    await log(
      incident.subtract(const Duration(hours: 23, minutes: 59)),
      'ipc.connection_failed',
      target: 'dwo_ipc',
      level: 'WARN',
      fields: {'path': 'private pipe', 'peer_uid': 1234, 'attempt': 2},
    );
    await log(
      incident.subtract(const Duration(hours: 7)),
      'model.request_failed',
      target: 'dwo_agent_service::model_request',
      level: 'WARN',
      fields: {
        'duration_ms': 2300,
        'attempt': 2,
        'model': 'private provider',
        'session_id': 'private-id',
        'input_tokens': 552,
      },
    );
    await log(
      incident.subtract(const Duration(hours: 4)),
      'session.live_events_lagged',
      target: 'dwo_agent_service::events',
      level: 'WARN',
      fields: {'skipped': 17},
    );
    await log(
      incident.subtract(const Duration(minutes: 22)),
      'tool.batch_completed',
      target: 'dwo_agent_service::tool_exec',
      fields: {
        'duration_ms': 70,
        'tool': 'private tool',
        'tool_count': 3,
        'arguments': {'command': 'private command'},
      },
    );
    await log(
      incident.subtract(const Duration(minutes: 21)),
      'tool.call_completed',
      target: 'dwo_agent_service::tool_exec',
    );
    await log(
      incident.subtract(const Duration(minutes: 20)),
      'model.request_failed',
      target: 'untrusted_target',
      level: 'WARN',
    );
    await log(
      incident.subtract(const Duration(minutes: 19)),
      'model.request_completed',
      target: 'dwo_agent_service::model_request',
      fields: {
        'duration_ms': 'private milliseconds',
        'attempt': 999,
        'finish_reason': 'private reason',
      },
    );
    await log(
      incident.subtract(const Duration(minutes: 15)),
      'daemon.starting',
      fields: {'message': 'X' * (65 * 1024)},
    );
    await log(incident, 'daemon.failed');
    await log(incident.add(const Duration(minutes: 12)), 'daemon.ready');
    now = incident.add(const Duration(hours: 2));
    final review = client();
    await review.start();
    final preview = review.diagnosticPreview()!;
    expect(preview['occurred_at'], incident.millisecondsSinceEpoch ~/ 1000);
    expect(
      preview['coverage_limited'],
      isTrue,
      reason: 'oversized line skipped',
    );
    expect(preview['records'], [
      {'event': 'logging.initialized', 'seconds_before': 86400},
      {'event': 'ipc.connection_failed', 'seconds_before': 86340},
      {
        'event': 'model.request_failed',
        'seconds_before': 25200,
        'elapsed_bucket': 'lt_10s',
        'attempt': 2,
      },
      {
        'event': 'session.live_events_lagged',
        'seconds_before': 14400,
        'skipped_bucket': 'many',
      },
      {
        'event': 'tool.batch_completed',
        'seconds_before': 1320,
        'elapsed_bucket': 'lt_100ms',
      },
      {'event': 'model.request_completed', 'seconds_before': 1140},
      {'event': 'daemon.failed', 'seconds_before': 0},
    ]);
    final raw = jsonEncode(preview);
    for (final field in [
      'message',
      'error',
      'span',
      'output',
      'prompt',
      'arguments',
      'private',
      'tool_count',
      'input_tokens',
      'peer_uid',
      'session_id',
    ]) {
      expect(raw, isNot(contains(field)));
    }
    expect(reports, isEmpty);
  });

  test(
    'busy hours cannot crowd out older records; payload has a strict bound',
    () async {
      final incident = DateTime.utc(2026, 11, 21, 1);
      now = incident.subtract(const Duration(hours: 25));
      final prefs = client();
      await prefs.setAutoCheck(false);
      await prefs.setDiagnostics(true);
      for (var hour = 0; hour < 24; hour++) {
        final start = incident.subtract(Duration(hours: hour));
        for (var second = 1; second <= 17; second++) {
          await log(
            start.subtract(Duration(seconds: second)),
            'model.request_completed',
            target: 'dwo_agent_service::model_request',
            fields: {'duration_ms': 800, 'attempt': 1},
          );
        }
      }
      await log(
        incident.subtract(const Duration(minutes: 30)),
        'websocket.listen_failed',
        target: 'dwo_websocket',
        level: 'WARN',
      );
      await log(incident, 'daemon.failed');
      now = incident;
      final review = client();
      await review.start();
      final preview = review.diagnosticPreview()!;
      final records = (preview['records'] as List).cast<Map<String, Object?>>();
      expect(records, hasLength(385));
      expect(records.first['seconds_before'], 23 * 3600 + 16);
      expect(
        records.where((record) => record['event'] == 'websocket.listen_failed'),
        hasLength(1),
      );
      expect(records.last, {'event': 'daemon.failed', 'seconds_before': 0});
      expect(preview['omitted_records'], 25);
      expect(
        utf8.encode(jsonEncode(preview)).length,
        lessThanOrEqualTo(diagnosticMaxBodyBytes),
      );
    },
  );

  test(
    'diagnostic opt-out clears a prepared report without transmitting',
    () async {
      final first = client();
      await first.setAutoCheck(false);
      await first.setDiagnostics(true);
      now = now.add(const Duration(hours: 2));
      await log(now.subtract(const Duration(minutes: 2)), 'daemon.failed');
      final review = client();
      await review.start();
      expect(review.pending, isNotNull);
      await review.setDiagnostics(false);
      await review.submitDiagnostic();
      expect(reports, isEmpty);
      final after = client();
      await after.start();
      expect(after.diagnosticPreview(), isNull);
    },
  );

  test(
    'packaged version and endpoint validation only accept intended formats',
    () {
      expect(AppPaths.parseProductVersion('2.17.0'), '2.17.0');
      expect(AppPaths.parseProductVersion('2.17.0+410'), '2.17.0');
      expect(AppPaths.parseProductVersion('2.17.0+410 id'), isNull);
      expect(AppPaths.parseProductVersion(null), isNull);
      expect(safeCloudUri('https://example.invalid/releases'), isNotNull);
      expect(safeCloudUri('http://example.invalid/releases'), isNull);
      expect(
        safeCloudUri(
          'http://www.dwo-ai.com:5580/api/v1/releases/latest',
          endpoint: true,
        ),
        isNotNull,
      );
      expect(safeCloudUri('http://www.dwo-ai.com/releases/pkg.exe'), isNull);
      expect(
        safeCloudUri('https://username:secret@example.invalid/releases'),
        isNull,
      );
      expect(
        safeCloudUri(
          'https://example.invalid/releases?token=secret',
          endpoint: true,
        ),
        isNull,
      );
    },
  );
}
