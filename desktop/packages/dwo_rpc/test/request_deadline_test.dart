import 'dart:async';
import 'dart:io';

import 'package:dwo_rpc/dwo_rpc.dart';

void check(bool ok, String reason) {
  if (!ok) throw StateError(reason);
}

/// 请求超时和连接超时是两口钟：连接只用 3 秒（本机管道），请求要按上游
/// 最慢的那条（微信扫码 35s 长轮询）留余量。这个测试钉住那条线 ——
/// 一个不回话的 daemon 到了请求自己的 deadline 才该被判超时。
Future<void> main() async {
  const deadline = Duration(milliseconds: 120);
  final incoming = StreamController<JsonObject>();
  final connection = DwoConnection.fromMessages(
    incoming.stream,
    (frame) async {},
    () async {},
    requestTimeout: deadline,
  );
  final watch = Stopwatch()..start();
  try {
    await DwoRpcClient(connection).call('channel.bind.poll');
    check(false, 'a silent daemon must time out');
  } on TimeoutException catch (error) {
    watch.stop();
    check(watch.elapsedMilliseconds >= 100,
        'deadline fired too early: ${watch.elapsedMilliseconds}ms');
    check(watch.elapsedMilliseconds < 5000,
        'deadline fired too late: ${watch.elapsedMilliseconds}ms');
    check('${error.message}'.contains('channel.bind.poll'),
        'timeout should name the method: $error');
  }
  await connection.close();
  await incoming.close();

  check(DwoConnection.defaultRequestTimeout >= const Duration(seconds: 40),
      'weixin polls a 35s upstream long-poll');

  // 连接那点超时（3s）不该被当成请求超时。
  final other = DwoConnection.fromMessages(
    const Stream<JsonObject>.empty(),
    (frame) async {},
    () async {},
  );
  check(other.requestTimeout == DwoConnection.defaultRequestTimeout,
      'fromMessages defaults to the request deadline, not the connect one');
  await other.close();

  stdout.writeln('request deadline tests passed');
}
