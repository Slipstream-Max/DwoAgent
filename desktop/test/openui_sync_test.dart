import 'dart:async';
import 'dart:convert';

import 'package:dwo_desktop/features/openui/book.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:flutter_test/flutter_test.dart';

const _panel = r'''
root=Stack([CardHeader("版本"), Input("branch","分支","text",null,$ref),Input("note","备注","text",null,$note)])
$ref="main"
$note=""
''';

class _Daemon {
  int revision = 0, conflicts = 0, lists = 0;
  final overrides = <String, Object?>{};
  UiValues baseline = {};
  String? submitted;
  UiValues? submittedValues;
  bool online = true, removed = false;
  String source = _panel;
  Completer<void>? waitFor;
  final entered = Completer<void>();
  UiValues get state => {
    'overrides': Map.of(overrides),
    'baseline': Map.of(baseline),
    'revision': revision,
    'submitted': submitted,
    'submittedValues': submittedValues,
  };

  Future<UiValues> call(String method, UiValues params) async {
    if (!online) throw StateError('Offline');
    if (method == 'session.openui.list') {
      lists++;
      return {
        'views': [
          if (!removed)
            {
              'messageId': 'm',
              'blockIndex': 0,
              'recordedAtMs': 42,
              'source': source,
              ...state,
            },
        ],
        'next': null,
      };
    }
    expect(method, 'session.openui.update');
    final patch = params['patch'] as UiValues;
    expect(patch['messageId'], 'm');
    expect(patch['blockIndex'], 0);
    if (!entered.isCompleted) entered.complete();
    await waitFor?.future;
    if (patch['expectedRevision'] != revision) {
      conflicts++;
      return {'applied': false, 'changed': false, ...state};
    }
    final set = patch['set'] as UiValues;
    final remove = patch['remove'] as List;
    if (set.isNotEmpty || remove.isNotEmpty) {
      overrides.addAll(set);
      remove.forEach(overrides.remove);
      submitted = null;
      submittedValues = null;
    }
    if (patch['baseline'] != null) baseline = patch['baseline'] as UiValues;
    if (patch['submitted'] != null) {
      submitted = patch['submitted'] as String;
      submittedValues = patch['submittedValues'] as UiValues;
    }
    revision++;
    return {'applied': true, 'changed': true, ...state};
  }
}

void main() {
  late _Daemon daemon;
  final sent = <String>[], warnings = <String>[];
  setUp(() {
    daemon = _Daemon();
    sent.clear();
    warnings.clear();
  });

  Future<OpenUiBook> client([InMemoryStorage? disk]) async {
    final b = OpenUiBook(
      storage: disk ?? InMemoryStorage(),
      key: 'client',
      send: (s) async => sent.add(s),
      notify: warnings.add,
      sources: {},
    );
    addTearDown(b.dispose);
    await b.connect(daemon.call);
    return b;
  }

  test('two devices rebase independent overrides, ignore echo and acknowledge a single delta', () async {
    final a = await client(), b = await client();
    final left = a.attach(a.entries.single);
    final right = b.attach(b.entries.single);
    expect(left.values, {'branch': 'main', 'note': ''});
    left.standard!.setFormValue('branch', 'release');
    right.standard!.setFormValue('note', '本机');
    await a.syncNow();
    await b.syncNow();
    expect(daemon.conflicts, 1);
    expect(daemon.overrides, {'ref': 'release', 'note': '本机'});
    expect(right.values, {'branch': 'release', 'note': '本机'});
    final change = {
      'messageId': 'm',
      'blockIndex': 0,
      'revision': daemon.revision,
    };
    final before = daemon.lists;
    b.invalidate(change);
    await b.syncNow();
    expect(daemon.lists, before);
    a.invalidate(change);
    await a.syncNow();
    expect(left.values, right.values);
    final suffix = await a.withChanges((s) async => s);
    expect(suffix, contains('"ref":"release"'));
    await a.syncNow();
    await b.reload();
    expect(await b.withChanges((s) async => s), '');
    right.standard!.setFormValue('branch', 'main');
    expect(b.entries.single.changes, {'ref': 'main'});
    await b.syncNow();
    await a.reload();
    expect(left.values['branch'], 'main');
    expect(warnings, isEmpty);
    a.detach(a.entries.single);
    b.detach(b.entries.single);
    daemon.removed = true;
    await a.reload();
    expect(a.entries, isEmpty);
  });

  test('reset removes the saved overrides and sends no new message', () async {
    final a = await client(), b = await client();
    final left = a.attach(a.entries.single);
    final right = b.attach(b.entries.single);
    left.standard!
      ..setFormValue('branch', 'release')
      ..setFormValue('note', '待发布');
    await a.syncNow();
    await a.withChanges((s) async => s);
    await a.syncNow();
    await b.reload();
    expect(right.values['branch'], 'release');
    right.reset();
    await b.syncNow();
    await a.reload();
    expect(daemon.overrides, isEmpty);
    expect(left.values, {'branch': 'main', 'note': ''});
    expect(left.values, right.values);
    expect(sent, isEmpty);
    expect(a.entries.single.changes, {'ref': 'main', 'note': ''});
    expect(warnings, isEmpty);
    a.detach(a.entries.single);
    b.detach(b.entries.single);
  });

  test('a keystroke during a pending write survives an earlier echo', () async {
    final b = await client();
    final e = b.entries.single;
    final doc = b.attach(e);
    daemon.waitFor = Completer<void>();
    doc.standard!.setFormValue('note', 'a');
    final first = b.syncNow();
    await daemon.entered.future;
    doc.standard!.setFormValue('note', 'ab');
    daemon.waitFor!.complete();
    await first;
    expect(doc.values['note'], 'ab');
    await b.syncNow();
    expect(daemon.overrides['note'], 'ab');
    b.detach(e);
  });

  test(
    'offline edits recover without replacing newer fields on reconnect',
    () async {
      final storage = InMemoryStorage();
      final a = await client(storage);
      final e = a.entries.single;
      final doc = a.attach(e);
      daemon.online = false;
      doc.standard!.setFormValue('branch', 'patch');
      await a.syncNow();
      await a.flush();
      a.detach(e);
      await a.connect(null);
      expect(warnings, hasLength(1));
      daemon
        ..online = true
        ..revision = 2;
      daemon.overrides['note'] = 'published';
      final b = await client(storage);
      expect(b.entries.single.edits, {'ref': 'patch', 'note': 'published'});
      expect(daemon.overrides, b.entries.single.edits);
      expect(sent, isEmpty);
    },
  );

  test('a scoped form transmits only its own fields, keeps its receipt and never persists passwords', () async {
    daemon.source = r'''
root=Stack([CardHeader("出行"),form,Input("extra","选填","text",null,$extra)])
$extra=""
$ref=""
$private=""
form=Form("dates",Buttons([confirm]),[day,pw])
day=FormControl("出行日期",Input("date","请输入","text",null,$ref))
pw=FormControl("口令",Input("code","","password",null,$private))
confirm=Button("提交")
''';
    final a = await client();
    final e = a.entries.single;
    final doc = a.attach(e);
    final c = doc.standard!..show('one', true);
    c
      ..setFormValue('extra', '无关')
      ..setFormValue('date', '1月')
      ..setFormValue('code', 'secret');
    expect(c.formValue('code'), 'secret');
    expect(e.changes, isEmpty);
    final btn = doc.root!
        .nodesOf('children')[1]
        .nodeOf('buttons')!
        .nodesOf('buttons')
        .first;
    expect(await c.runAction(c.buttonAction(btn)), isTrue);
    expect(daemon.submittedValues, {'date': '1月'});
    expect(jsonEncode(daemon.state), isNot(contains('secret')));
    expect(sent.single, isNot(contains('secret')));
    expect(sent.single, isNot(contains('无关')));
    a.detach(e);
    final b = await client();
    final restored = b.attach(b.entries.single);
    expect(restored.submission?.formState, {'date': '1月'});
    expect(restored.values['extra'], '无关');
    expect(restored.standard!.formValue('code'), isNull);
    restored.standard!.setFormValue('date', '2月');
    await b.syncNow();
    expect(daemon.submitted, isNull);
    expect(sent, hasLength(1));
    expect(warnings, isEmpty);
    b.detach(b.entries.single);
  });
}
