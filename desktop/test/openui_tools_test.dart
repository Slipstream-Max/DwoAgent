import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dwo_desktop/features/openui/document.dart';
import 'package:dwo_desktop/features/openui/tools.dart';
import 'package:dwo_desktop/protocol/acp/acp_reducer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const view = AcpSessionView(
    sessionId: 's1',
    state: 'running',
    plan: {
      'entries': [
        {'content': '写入', 'status': 'completed'},
        {'content': '验证', 'status': 'in_progress'},
      ],
    },
    terminals: {
      't': AcpTerminal(
        't',
        {'summary': '构建', 'command': 'flutter build'},
        [97, 98],
      ),
    },
    subagents: {
      'a': {
        'title': '测试',
        'state': {'state': 'running'},
        'model': 'test',
        'messages': ['private'],
      },
    },
    usage: {'used': 42},
  );
  final tools = OpenUiTools('s1', () => view, () => null);
  test(
    'session adapters stay scoped and do not expose raw chat or terminal bytes',
    () async {
      expect(await tools.query('session_status', {}), {
        'tasks': 2,
        'completed': 1,
        'running': true,
        'agents': 1,
        'terminals': 1,
        'state': 'running',
      });
      expect(await tools.query('session_tasks', {'limit': 1}), [
        {'title': '写入', 'priority': null, 'status': 'completed'},
      ]);
      expect(await tools.query('session_terminals', {}), [
        {'id': 't', 'title': '构建', 'running': true, 'exitCode': null},
      ]);
      expect(await tools.query('session_agents', {}), [
        {'id': 'a', 'title': '测试', 'status': 'running', 'model': 'test'},
      ]);
      expect(await tools.query('session_usage', {}), {'used': 42});
      await expectLater(
        OpenUiTools(
          'other',
          () => view,
          () => null,
        ).query('session_status', {}),
        throwsStateError,
      );
      await expectLater(
        tools.mutate('terminal.run', {}),
        throwsUnsupportedError,
      );
      await expectLater(
        tools.query('workspace.write', {}),
        throwsUnsupportedError,
      );
    },
  );

  test(
    'a visible HTTP query makes one automatic GET and never follows redirects',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <String>[];
      final url = 'http://127.0.0.1:${server.port}';
      server.listen((req) async {
        expect(req.method, 'GET');
        expect(req.headers.value('authorization'), isNull);
        requests.add(req.uri.path);
        switch (req.uri.path) {
          case '/ok':
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode({
                'samples': [1, 2, 3],
              }),
            );
          case '/redirect':
            req.response.statusCode = 302;
            req.response.headers.set(HttpHeaders.locationHeader, '$url/ok');
          case '/invalid':
            req.response.write('not JSON');
        }
        await req.response.close();
      });
      Future<Object?> get(String path) =>
          tools.query('http_json', {'url': '$url/$path'});
      final doc = OpenUiDocument(readTool: tools.query)
        ..push('''
root = Stack([CardHeader("采样"),Table([Col("请求",data.samples)])])
data = Query("http_json",{url:"$url/ok"},{samples:[]})
''')
        ..finish();
      addTearDown(doc.dispose);
      expect(doc.ready, isTrue);
      expect(requests, isEmpty);
      final controller = doc.standard!;
      final loaded = Completer<void>();
      controller.addListener(() {
        if (!loaded.isCompleted &&
            (controller.queryData.isNotEmpty ||
                controller.failures.isNotEmpty)) {
          loaded.complete();
        }
      });
      controller.show('inline', true);
      expect(controller.getQueryCall('data'), isNotNull);
      await loaded.future.timeout(const Duration(seconds: 5));
      expect(controller.failures, isEmpty);
      expect(controller.queryData['data'], {
        'samples': [1, 2, 3],
      });
      await expectLater(get('redirect'), throwsA(isA<HttpException>()));
      await expectLater(get('invalid'), throwsFormatException);
      expect(requests, ['/ok', '/redirect', '/invalid']);
      for (final url in [
        'file:///example',
        'dwo://navigate',
        'https://name:pwd@example.org',
      ]) {
        await expectLater(
          tools.query('http_json', {'url': url}),
          throwsFormatException,
        );
        await expectLater(openUiLink(url), throwsFormatException);
      }
    },
  );

  test('workspace data keeps UTF-8, quoted records, empty fields and leading zeroes', () {
    Object? parse(String text, String format) =>
        decodeViewData(utf8.encode(text), format);
    expect(parse('{"n":1}', 'json'), {'n': 1});
    expect(parse('数据', 'text'), '数据');
    expect(parse('id,备注,末尾\r\n001,"第一行,\r\n""第二行""",\r\n', 'csv'), [
      {'id': '001', '备注': '第一行,\r\n"第二行"', '末尾': ''},
    ]);
    for (final bad in ['a,a\n0,1', 'a,b\n0', 'a\n"broken']) {
      expect(() => parse(bad, 'csv'), throwsFormatException);
    }
    expect(() => parse('a' * (512 * 1024 + 1), 'text'), throwsFormatException);
  });
}
