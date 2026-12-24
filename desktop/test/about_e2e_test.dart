import 'dart:convert';
import 'dart:io';

import 'package:dwo_desktop/features/settings/data/about_cloud.dart';
import 'package:dwo_desktop/features/settings/state/about_controller.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:flutter_test/flutter_test.dart';

/// Optional HTTP integration against a freshly isolated local Cloud database.
void main() {
  final base = Platform.environment['DWO_ABOUT_SMOKE_API'];
  final token = Platform.environment['DWO_ABOUT_SMOKE_TOKEN'];
  test(
    'Desktop sends stable installation statistics and consented diagnostics to Cloud',
    () async {
      final uri = Uri.parse(base!);
      expect(uri.scheme, 'http');
      expect(uri.host, '127.0.0.1');
      expect(uri.authority.contains('@'), isFalse);
      expect(uri.path.isEmpty, isTrue);
      expect(uri.hasQuery || uri.hasFragment, isFalse);
      final dir = await Directory.systemTemp.createTemp('dwo_about_e2e_');
      addTearDown(() => dir.delete(recursive: true));
      final client = HttpClient()..findProxy = (_) => 'DIRECT';
      addTearDown(() => client.close(force: true));
      Future<Object?> admin(
        String path, {
        Map<String, Object?>? payload,
      }) async {
        final request = await client.openUrl(
          payload == null ? 'GET' : 'POST',
          uri.replace(path: '/api/v1/admin/$path'),
        );
        request.followRedirects = false;
        request.headers.set('X-Admin-Token', token!);
        if (payload != null) {
          request.headers.contentType = ContentType.json;
          request.write(jsonEncode(payload));
        }
        final response = await request.close();
        final body = await utf8.decoder.bind(response).join();
        expect(response.statusCode, payload == null ? 200 : 201);
        return jsonDecode(body);
      }

      final existing = await admin('overview') as Map;
      final existingReports = await admin('diagnostics/reports') as List;
      expect(
        existing['checked_30d'],
        0,
        reason: 'use an empty disposable database',
      );
      expect(
        existingReports,
        isEmpty,
        reason: 'use an empty disposable database',
      );
      await admin(
        'releases',
        payload: {
          'version': '99.0.0',
          'platform': 'windows',
          'arch': 'arm64',
          'download_url': '$base/download-placeholder',
          'sha256': '0' * 64,
          'size': 1,
        },
      );
      final now = DateTime.now().toUtc();
      var desktopClock = now.subtract(const Duration(minutes: 6));
      final cloud = AboutCloud(
        updateEndpoint: '$base/api/v1/releases/latest',
        diagnosticsEndpoint: '$base/api/v1/diagnostics/reports',
        productVersion: '1.2.3',
        platform: 'windows',
        arch: 'arm64',
      );
      AboutController desktop() {
        final controller = AboutController(
          storage: JsonFileStorage(File('${dir.path}/preferences.json')),
          cloud: cloud,
          logDirectory: dir,
          clock: () => desktopClock,
        );
        addTearDown(controller.dispose);
        return controller;
      }

      final first = desktop();
      await first.start();
      expect(first.update.status, CloudStatus.update);
      expect(first.update.version, '99.0.0');
      expect((await admin('overview') as Map)['checked_today'], 1);
      await first.setAutoCheck(false);
      await first.check();
      await first.check();
      final overview = await admin('overview') as Map;
      expect(overview['checked_today'], 1);
      expect(overview['checked_30d'], 1);
      expect(overview['versions'], [
        {'version': '1.2.3', 'installations': 1},
      ]);

      final failure = now.subtract(const Duration(minutes: 2));
      final requestTime = failure.subtract(const Duration(seconds: 42));
      final modelRecord = {
        'timestamp': requestTime.toIso8601String(),
        'target': 'dwo_agent_service::model_request',
        'level': 'WARN',
        'event': 'model.request_failed',
        'duration_ms': 700,
        'attempt': 2,
        'error': 'fake-credential',
        'session_id': 'fake-session',
        'model': 'fake-custom-model',
      };
      final requestDay = requestTime.toIso8601String().split('T').first;
      await File('${dir.path}/dwo.$requestDay.jsonl')
          .writeAsString('${jsonEncode(modelRecord)}\n');
      final day = failure.toIso8601String().split('T').first;
      await File('${dir.path}/dwo.$day.jsonl').writeAsString(
        '${jsonEncode({'timestamp': failure.toIso8601String(), 'target': 'dwo', 'level': 'ERROR', 'event': 'daemon.failed', 'error': 'fake-private-key', 'message': 'fake-chat'})}\n',
        mode: FileMode.append,
      );
      desktopClock = now;
      final optedOut = desktop();
      await optedOut.start();
      expect(optedOut.pending, isNull);
      await optedOut.submitDiagnostic();
      expect(await admin('diagnostics/reports'), isEmpty);
      desktopClock = now.subtract(const Duration(minutes: 5));
      await optedOut.setDiagnostics(true);
      desktopClock = now;
      final review = desktop();
      await review.start();
      final preview = review.diagnosticPreview()!;
      expect(preview['records'], [
        {
          'event': 'model.request_failed',
          'seconds_before': 42,
          'elapsed_bucket': 'lt_1s',
          'attempt': 2,
        },
        {'event': 'daemon.failed', 'seconds_before': 0},
      ]);
      expect(await admin('diagnostics/reports'), isEmpty);
      await review.submitDiagnostic();
      expect(review.pending, isNull);
      final reports = await admin('diagnostics/reports') as List;
      expect(reports, hasLength(1));
      expect(reports.single['report'], preview);
      expect(jsonEncode(reports), isNot(contains('fake-')));
      expect((await admin('overview') as Map)['checked_today'], 1);
    },
    skip: base == null || token == null
        ? 'requires disposable loopback API and admin token'
        : false,
  );
}
