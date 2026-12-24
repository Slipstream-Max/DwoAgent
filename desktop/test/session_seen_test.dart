import 'dart:convert';
import 'dart:io';

import 'package:dwo_desktop/features/shell/data/session_seen.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/widget/session_activity.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory client;
  late File file;

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('dwo-seen-');
    addTearDown(() => root.delete(recursive: true));
    client = Directory('${root.path}/client');
    file = File('${client.path}/session_seen.json');
  });

  bool dot(
    String id,
    int time, [
    ShellTurnResult result = ShellTurnResult.completed,
  ]) => showsTurnDot(
    ShellSession(id: id, title: id, turnResult: result, finishedAtMs: time),
  );

  test('首次启动未打开会话也会保存基准，重启后仍提醒离线期间完成的回合', () async {
    await SessionSeen.load(client.path);
    final floor = SessionSeen.seenAt('untouched');
    expect(floor, greaterThan(0));
    expect(await file.exists(), isTrue);

    await SessionSeen.load(client.path);
    expect(SessionSeen.seenAt('untouched'), floor);
    expect(dot('old', floor), isFalse);
    expect(dot('new', floor + 1), isTrue);
    expect(dot('failed', floor + 1, ShellTurnResult.failed), isTrue);
  });

  test('打开会话并保存后重启，历史会话不再批量亮点', () async {
    await SessionSeen.load(client.path);
    final floor = SessionSeen.seenAt('old-0');
    SessionSeen.mark('old-0', floor - 1);
    SessionSeen.mark('recent', floor + 10);
    SessionSeen.mark('recent', floor + 5);
    SessionSeen.mark('other', floor + 20);

    await SessionSeen.load(client.path);
    for (var i = 0; i < 120; i++) {
      expect(dot('old-$i', floor - 1), isFalse);
    }
    expect(SessionSeen.seenAt('recent'), floor + 10);
    expect(dot('recent', floor + 10), isFalse);
    expect(dot('recent', floor + 11), isTrue);
    expect(dot('other', floor + 20), isFalse);
  });

  test('兼容旧的逐会话记录，升级不会抹掉未读', () async {
    await client.create();
    await file.writeAsString(jsonEncode({'read': 100, 'updated': 200}));
    await SessionSeen.load(client.path);
    expect(dot('read', 100), isFalse);
    expect(dot('updated', 201), isTrue);
    expect(dot('unseen', 150), isTrue);

    SessionSeen.mark('updated', 201);
    await SessionSeen.load(client.path);
    expect(SessionSeen.seenAt('read'), 100);
    expect(dot('updated', 201), isFalse);
    expect(dot('unseen', 150), isTrue);
  });
}
