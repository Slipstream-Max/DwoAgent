import 'dart:async';
import 'dart:io';

import 'package:dwo_rpc/dwo_rpc.dart';

void check(bool ok, String reason) {
  if (!ok) throw StateError(reason);
}

const skipNote = '''
SKIP local_connection_test: 这条用例要一个真实的本机 IPC 端点（daemon 命名管道 /
domain socket），当前没有端点，所以只打印说明，不算失败。

  dart run test/local_connection_test.dart <endpoint>    私有测试监听器（cargo test 就是这么跑的）
  dart run test/local_connection_test.dart --read-only   连已安装的 daemon，只读
  dart run test/local_connection_test.dart --mock        没有 daemon 也能跑：进程内的假双向连接

`cargo test -p dwo-server` 会自己起监听器，并用 PATH 上的 dart 加本目录的脚本驱动；
也可以用 DWO_TEST_DART / DWO_TEST_DART_SCRIPT 指定，DWO_SKIP_DART_TEST=1 显式跳过。
''';

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stdout.writeln(skipNote);
    return;
  }
  switch (args.first) {
    case '--mock':
      await runMock();
    case '--read-only':
      await runLive(null);
    default:
      await runLive(args.first);
  }
}

/// 真的连一条本机 IPC 连接：`endpoint == null` 时连已安装的 daemon（只读）。
Future<void> runLive(String? endpoint) async {
  final connection = await DwoConnection.connectLocal(endpoint: endpoint);
  final rpc = DwoRpcClient(connection);
  try {
    final status = await rpc.daemonGet();
    check(status['healthy'] == true, 'daemon health');
    if (endpoint != null) {
      final caps = await rpc.capabilities();
      check(caps.protocolVersion == 4, 'protocol version 4');
      final subscription = await rpc.subscribeEvents();
      check((subscription.replay.bootId ?? '').isNotEmpty, 'missing bootId');
      final listener = subscription.events.listen((_) {});

      // Create a session and verify native session.watch + session.unwatch on
      // the same connection alongside large multi-byte management requests.
      final created = await rpc.sessionAdd({'title': 'Dart native test'});
      final sessionId = created['sessionId'] as String;
      final sessionStream = StreamIterator(connection.sessionEvents);
      final watched = await rpc.sessionWatch(sessionId);
      check((watched['record'] as Map)['info']['id'] == sessionId,
          'session.watch returned view');

      final bigRequest = rpc.call('daemon.get', params: {
        'padding': List.filled(40000, '你好🌍').join(),
      });
      check((await bigRequest)['healthy'] == true,
          'management while watching/subscribed');

      final unwatched = await rpc.sessionUnwatch(sessionId);
      check(unwatched['unwatched'] == true, 'session.unwatch');

      final concurrent =
          await Future.wait(List.generate(48, (_) => rpc.daemonGet()));
      check(concurrent.every((value) => value['healthy'] == true),
          'parallel correlation');
      await listener.cancel();
      await sessionStream.cancel();
      check((await rpc.daemonGet())['healthy'] == true,
          'listener disposal closed management');
    }
    await Future.wait([connection.close(), connection.close()])
        .timeout(const Duration(seconds: 3));
    for (var i = 0; i < 12; i++) {
      final reopened = await DwoConnection.connectLocal(endpoint: endpoint);
      check((await DwoRpcClient(reopened).daemonGet())['healthy'] == true,
          'reconnect $i');
      await reopened.close().timeout(const Duration(seconds: 3));
    }
    stdout.writeln('native IPC tests passed');
  } finally {
    await connection.close();
  }
}

/// 没有 daemon 时的替身：进程内假双向连接，覆盖纯 JSON-RPC 2.0 线协议。
Future<void> runMock() async {
  final incoming = StreamController<JsonObject>();
  final connection = DwoConnection.fromMessages(incoming.stream, (frame) async {
    check(!frame.containsKey('route'), 'native wire frame must omit route');
    final id = frame['id'];
    if (frame['method'] == 'event.subscribe') {
      incoming.add({
        'jsonrpc': '2.0',
        'id': id,
        'result': {
          'bootId': 'mock-boot-1',
          'cursor': 0,
          'nextCursor': 1,
          'oldestCursor': 1,
          'truncated': false,
          'events': [
            {
              'seq': 1,
              'event': 'config.changed',
              'params': <String, Object?>{},
            },
          ],
        },
      });
      scheduleMicrotask(() {
        incoming.add({
          'jsonrpc': '2.0',
          'method': 'config.changed',
          'params': {
            'seq': 2,
            'params': {'source': 'profile'},
          },
        });
      });
      return;
    }
    if (frame['method'] == 'session.watch') {
      final params = frame['params'] as JsonObject;
      final sessionId = params['sessionId'];
      incoming.add({
        'jsonrpc': '2.0',
        'id': id,
        'result': {
          'record': {
            'info': {'id': sessionId}
          },
          'seq': 1,
        },
      });
      scheduleMicrotask(() {
        incoming.add({
          'jsonrpc': '2.0',
          'method': 'session.event',
          'params': {
            'sessionId': sessionId,
            'seq': 2,
            'payload': {'kind': 'assistant_delta', 'delta': 'hi'},
          },
        });
      });
      return;
    }
    incoming.add({
      'jsonrpc': '2.0',
      'id': id,
      'result': {'healthy': true},
    });
  }, () async {});

  final rpc = DwoRpcClient(connection);
  try {
    check((await rpc.daemonGet())['healthy'] == true, 'daemon health');

    final sessionEvents = StreamIterator(connection.sessionEvents);
    final subscription = await rpc.subscribeEvents();
    check(subscription.replay.bootId == 'mock-boot-1', 'bootId parsed');
    check(subscription.replay.events.single.seq == 1,
        'replay should carry the buffered event');
    final events = StreamIterator(subscription.events);
    check(await events.moveNext().timeout(const Duration(seconds: 5)),
        'missing live event');
    check(events.current.seq == 2 && events.current.name == 'config.changed',
        'live event');

    final watched = await rpc.sessionWatch('s-1');
    check((watched['record'] as Map)['info']['id'] == 's-1', 'watch snapshot');
    check(await sessionEvents.moveNext().timeout(const Duration(seconds: 5)),
        'missing session.event');
    check(sessionEvents.current['sessionId'] == 's-1', 'session.event routed');

    final concurrent =
        await Future.wait(List.generate(48, (_) => rpc.daemonGet()));
    check(concurrent.every((value) => value['healthy'] == true),
        'parallel correlation');

    await sessionEvents.cancel();
    await events.cancel();
    await Future.wait([connection.close(), connection.close()])
        .timeout(const Duration(seconds: 3));
    stdout.writeln('local RPC mock tests passed');
  } finally {
    await connection.close();
    await incoming.close();
  }
}
