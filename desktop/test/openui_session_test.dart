import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dwo_desktop/features/openui/blocks.dart';
import 'package:dwo_desktop/features/openui/book.dart';

import 'support/openui_examples.dart';

import 'package:dwo_desktop/features/openui/session.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openui_lang/openui_lang.dart' as ui;

void main() {
  const code = 'root = Stack([Heading("数据")], "图表")';
  const fenced = '~~~openui\n$code\n~~~';
  test('markdown boundaries, longer fences and assistant-only raw root', () {
    const text = '前言\r\n$fenced\n说明\n~~~openui\n$code\n~~~\n尾注';
    final parts = splitOpenUi(text)!;
    expect(parts.map((p) => p.raw).join(), text);
    expect(parts.where((p) => p.source != null).map((p) => p.index), [0, 1]);
    expect(splitOpenUi('~~~~md\n$fenced\n~~~~'), isNull);
    expect(splitOpenUi('~~~dart\n$code\n~~~'), isNull);
    expect(splitOpenUi(code)!.single.source, code);
    expect(splitOpenUi('说明 $code'), isNull);
    expect(splitOpenUi('~~~openui\n$code'), isNull);
    expect(
      splitOpenUi('~~~openui\n$code', streaming: true)!.single.complete,
      isFalse,
    );
  });

  const trip = r'''
root = Stack([formPanel, submit], "深圳 4 日亲子行程")
$tripDate = ""
$rain = false
formPanel = Panel([dateInput, rainSwitch, rainNotice])
dateInput = Input("出行日期", "tripdate", $tripDate, "如 2027-01-20 至 01-23")
rainSwitch = Switch("查看雨天备选", "rain", $rain)
rainNotice = Notice("雨天或台风备选", $rain)
submit = Button("按日期精修行程", @ToAssistant("shenzhen-refine"))
''';

  final received = <String>[];
  final notices = <String>[];
  final stats = sessionStats(null);
  late InMemoryStorage storage;
  Future<OpenUiBook> load({
    String key = 'a',
    Future<void> Function(String)? send,
  }) async {
    final b = OpenUiBook(
      storage: storage,
      key: key,
      send:
          send ??
          (text) async {
            received.add(text);
          },
      notify: notices.add,
      sources: uiSources(stats),
    );
    addTearDown(b.dispose);
    await b.loaded;
    return b;
  }

  setUp(() {
    storage = InMemoryStorage();
    received.clear();
    notices.clear();
  });
  UiBlock block(String source) => UiBlock(source, source: source);

  test(
    'travel form binds the model variable and keeps the public field name',
    () async {
      final b = await load();
      final entry = b.register(block(trip), 'date')!;
      final doc = b.attach(entry);
      doc.change('tripdate', '2');
      expect(doc.values['tripdate'], '2');
      doc.change('tripdate', '2027-01-20 至 01-23');
      doc.change('rain', true);
      expect(doc.values, {'tripdate': '2027-01-20 至 01-23', 'rain': true});
      expect(doc.overrides, doc.values);
      await b.flush();
      b.detach(entry);
      final restored = await load();
      final again = restored.attach(restored.entries.single);
      expect(again.values['tripdate'], '2027-01-20 至 01-23');
      await again.submit(
        again.root!.nodesOf('children').last.props['action'] as ui.ActionValue,
      );
      final payload = jsonDecode(
        received.single.substring(uiMessagePrefix.length),
      );
      expect(payload['values'], {
        'tripdate': '2027-01-20 至 01-23',
        'rain': true,
      });
      await restored.flush();
      restored.detach(restored.entries.single);
      final last = await load();
      final submitted = last.attach(last.entries.single);
      expect(submitted.submission!.formState, payload['values']);
      last.detach(last.entries.single);
    },
  );

  test('a legacy receipt cannot claim that a lost date was sent', () async {
    final b = await load();
    final entry = b.register(block(trip), 'old')!;
    entry.edits = {'tripdate': '2', 'rain': true};
    entry.submitted = 'shenzhen-refine';
    await b.flush();
    final restored = await load();
    final doc = restored.attach(restored.entries.single);
    expect(doc.submission, isNull);
    expect(doc.values, {'tripdate': '2', 'rain': true});
    expect(received, isEmpty);
    doc.change('tripdate', '2027-01-20');
    await doc.submit(
      doc.root!.nodesOf('children').last.props['action'] as ui.ActionValue,
    );
    expect(received.single, contains('2027-01-20'));
    restored.detach(restored.entries.single);
  });

  test(
    'every bundled skill example parses against the standard library',
    () async {
      final b = await load();
      final skill = File('../resources/skills/dwo-openui/SKILL.md')
          .readAsStringSync();
      final examples = splitOpenUi(skill)!
          .where((p) => p.source != null)
          .toList();
      expect(examples, hasLength(2));
      for (final block in examples) {
        final entry = b.register(block, 'm')!;
        final doc = b.attach(entry);
        final result = doc.standard!.parseCurrent();
        expect(result.errors, isEmpty, reason: block.source);
        expect(result.unresolved, isEmpty, reason: block.source);
        if (entry.title == '任务概览') {
          expect(entry.form, isFalse);
          expect(result.queries.map((q) => q.tool).toSet(), {
            'session_status',
            'session_tasks',
          });
          expect(doc.root!.nodesOf('children'), hasLength(3));
        } else {
          expect(entry.title, '选择测试方案');
          expect(entry.form, isTrue);
          expect(doc.values, {'goal': '', 'note': ''});
        }
        b.detach(entry);
      }
      expect(notices, isEmpty);
      expect(received, isEmpty);
    },
  );

  test('older task overviews still receive changes and notify once', () async {
    final b = await load();
    final entry = b.register(
      block(r'''
root = Stack([mode, count, status], "任务概览")
$show = true
mode = Switch("显示进度", "show", $show)
count = Grid([Metric("已完成", $dwoCompleted, "项"), Metric("总任务", $dwoTasks, "项")])
status = Notice("任务已全部完成", $show && $dwoTasks > 0 && $dwoCompleted == $dwoTasks)
'''),
      'm',
    )!;
    final doc = b.attach(entry);
    expect(doc.values['show'], true);
    final next = uiSources((
      tasks: 2,
      done: 2,
      terminals: 1,
      agents: 2,
      running: true,
    ));
    b.refresh(next);
    b.refresh({...next, 'dwoTerminals': 0});
    await Future<void>.delayed(Duration.zero);
    expect(notices, ['任务已全部完成']);
    expect(
      doc.root!.nodesOf('children')[1].nodesOf('children').first.props['value'],
      2,
    );
    b.detach(entry);
  });

  test(
    'edits survive re-open, failed RPC and edits during a pending receipt',
    () async {
      final b = await load();
      final entry = b.register(block(OpenUiExample.performance.source), 'msg')!;
      final doc = b.attach(entry);
      expect(b.attach(entry), same(doc));
      doc.change('precision', 'FP8');
      b.detach(entry);
      b.detach(entry);
      await b.flush();
      final other = await load(key: 'unrelated-host');
      expect(other.entries, isEmpty);
      final restored = await load();
      final e = restored.entries.single;
      final live = restored.attach(e);
      expect(live.values['precision'], 'FP8');
      await expectLater(
        restored.withChanges<void>((s) async {
          throw StateError('unavailable');
        }),
        throwsStateError,
      );
      final pending = Completer<void>();
      final sending = restored.withChanges((s) {
        expect(s, contains('"precision":"FP8"'));
        return pending.future;
      });
      await Future<void>.delayed(Duration.zero);
      live.change('precision', 'FP16');
      pending.complete();
      await sending;
      expect(e.changes, {'precision': 'FP16'});
      await restored.withChanges((s) async => expect(s, contains('FP16')));
      await restored.withChanges((s) async => expect(s, isEmpty));
      restored.detach(e);
    },
  );

  test(
    'form submission waits for acknowledgement and never emits drafts',
    () async {
      var attempts = 0;
      final b = await load(
        send: (text) async {
          if (++attempts == 1) throw StateError('disconnected');
          received.add(text);
        },
      );
      final entry = b.register(block(OpenUiExample.survey.source), 'a')!;
      final doc = b.attach(entry);
      final action =
          doc.root!.nodesOf('children').last.props['action'] as ui.ActionValue;
      doc.change('goal', '减少显存占用');
      doc.change('note', '草稿');
      await b.withChanges<void>((s) async => expect(s, isEmpty));
      await doc.submit(action);
      expect(doc.submission, isNull);
      expect(doc.sendFailed, isTrue);
      await Future.wait([doc.submit(action), doc.submit(action)]);
      expect(received, hasLength(1));
      final result = jsonDecode(
        received.single.substring(uiMessagePrefix.length),
      );
      final readable = openUiReceipt(received.single, (s) => s);
      expect(readable, contains('补充说明　草稿'));
      expect(readable, isNot(contains(uiMessagePrefix)));
      expect(result['values'], doc.values);
      expect(result['event'], 'submit');
      b.detach(entry);
      await b.flush();
      final reloaded = await load();
      final again = reloaded.attach(reloaded.entries.single);
      expect(again.submission?.args, ['survey']);
      expect(again.values['note'], '草稿');
      reloaded.detach(reloaded.entries.single);
      await reloaded.forget();
      expect((await load()).entries, isEmpty);
    },
  );

  test('bad or oversized UI is not stored', () async {
    final b = await load();
    for (final bad in [
      'root = Stack([Query("x",{})])',
      'root = Stack([Switch("x","dwoRunning",true)])',
      'root = Stack([Mutation("unregistered", {})])',
      'root = Stack([Heading("${'a' * 33000}")])',
      'root = Stack([Unknown()])',
    ]) {
      expect(b.register(block(bad), 'msg'), isNull);
    }
    expect(b.entries, isEmpty);
  });
}
