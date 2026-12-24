import 'dart:convert';

import 'package:dwo_desktop/daemon/native_session_store.dart';
import 'package:dwo_desktop/features/openui/blocks.dart';
import 'package:dwo_desktop/features/openui/book.dart';
import 'package:dwo_desktop/features/shell/data/chat_presenter.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:dwo_desktop/l10n/dwo_l10n.dart';
import 'package:dwo_desktop/features/shell/model/workspace.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/genui_store.dart';

const view = r'''root=Stack([f,g],"面板")
$mode="甲"
$note=""
f=Select("选项","mode",$mode,["甲","乙"])
g=Input("备注","note",$note)''';

void main() {
  late TestPages server;
  late List<String> notices;
  late InMemoryStorage disk;
  setUp(() {
    disk = InMemoryStorage();
    notices = [];
    server = TestPages([chatView(view)]);
  });

  Future<OpenUiBook> connect({InMemoryStorage? cache}) async {
    final book = OpenUiBook(
      storage: cache ?? InMemoryStorage(),
      key: 'first',
      sources: {},
      send: (_) async => fail('unexpected submission'),
      notify: notices.add,
    );
    addTearDown(book.dispose);
    await book.connect(server.call, pages: true);
    return book;
  }

  test('Names in the shell do not extend the language grammar', () {
    expect(WorkspacePage.openui.label, '生成 UI');
    expect(
      const DwoL10n(DwoLanguage.en).t(WorkspacePage.openui.label),
      'Genui',
    );
    for (final tag in ['openui', 'OpenUI', 'openui-lang']) {
      expect(splitOpenUi('~~~$tag\n$view\n~~~')!.single.source, '$view\n');
    }
    expect(splitOpenUi('~~~genui\n$view\n~~~'), isNull);
    final receipt = jsonEncode({
      'event': 'submit',
      'title': '问卷',
      'values': {'x': 'yes'},
      'labels': {'x': '选项'},
    });
    for (final prefix in ['[Dwo/OpenUI] ', uiMessagePrefix]) {
      expect(openUiReceipt('$prefix$receipt', (s) => s), '已提交 · 问卷\n选项　yes');
    }
  });

  test('Save only once with pending values, keep chat independent, restore and remove by page ID', () async {
    final book = await connect(cache: disk);
    final inline = book.entries.single;
    expect(book.pages, isEmpty);
    final doc = book.attach(inline);
    doc.change('mode', '乙');
    final copy = (await book.savePage(inline))!;
    expect(copy.id, isNot(inline.id));
    expect(copy.edits, {'mode': '乙'});
    expect(copy.changes, isEmpty);
    expect(await book.savePage(inline), same(copy));
    expect(server.pages.length, 1);
    final saved = book.attach(copy);
    expect(saved.values['mode'], '乙');
    doc.change('mode', '甲');
    saved.change('note', '页面专用');
    await book.syncNow();
    expect(saved.values['mode'], '乙');
    expect(doc.values['note'], '');
    expect(server.pages[copy.id]!['overrides'], {'mode': '乙', 'note': '页面专用'});
    expect(await book.renamePage(copy, ' 已保存 '), isTrue);
    expect(book.savedFor(inline)!.title, '已保存');
    await book.flush();
    final second = await connect(cache: disk);
    expect(second.pages.single.title, '已保存');
    expect(second.pages.single.edits['note'], '页面专用');
    expect(await second.deletePage(second.pages.single), isTrue);
    book.invalidate({'pageId': copy.id, 'deleted': true});
    await book.syncNow();
    expect(book.entries.single, same(inline));
    expect(book.savedFor(inline), isNull);
    expect(doc.ready, isTrue);
    expect(notices, isEmpty);
    book.detach(copy);
    book.detach(inline);
  });

  test('Two devices and an agent reconcile independent state and definition changes', () async {
    server.create('看板', view);
    final a = await connect();
    final b = await connect();
    final e = a.pages.single;
    final f = b.pages.single;
    final first = a.attach(e);
    final second = b.attach(f);
    first.change('note', 'A');
    second.change('mode', '乙');
    await a.syncNow();
    await b.syncNow();
    expect(server.conflicts, 1);
    expect(second.values, {'note': 'A', 'mode': '乙'});
    // Replacing an option must never reapply an obsolete selection.
    final updated = view.replaceAll('乙', '丙');
    server.revise(e.id, updated, title: '新看板');
    first.change('note', '正在编辑');
    await a.syncNow();
    await a.syncNow();
    final next = a.pages.single;
    expect(next.id, e.id);
    expect(next.title, '新看板');
    expect(next.pageRevision, 2);
    final doc = a.attach(next);
    expect(doc.ready, isTrue);
    expect(doc.values, {'note': '正在编辑', 'mode': '甲'});
    await b.reload();
    expect(b.pages.single.edits, {'note': '正在编辑'});
    expect(first.ready, isTrue);
    a.detach(e);
    a.detach(next);
    b.detach(f);
    expect(notices, isEmpty);
  });

  test('Refreshing a page does not copy forms into the timeline or drop a page on rewind', () async {
    server.create('表单', r'''root=Col([Title("表单"),choice])
$choice="a"
choice=Select($choice,["a","b"],"模式")''');
    final b = await connect();
    final prev = b.pages.single;
    b.attach(prev).standard!.setFormValue('choice', 'b');
    await b.syncNow();
    expect(server.pages[prev.id]!['overrides'], {'choice': 'b'});
    server.messages.clear();
    server.revise(prev.id, prev.source.replaceAll('"b"', '"c"'));
    await b.reload();
    expect(b.entries.single.isPage, isTrue);
    final next = b.pages.single;
    expect(next.edits, isEmpty);
    expect(next.changes, isEmpty);
    expect(next.id, prev.id);
    server.revise(next.id, 'broken definition');
    await b.reload();
    expect(b.pages.single, same(next));
    expect(notices.single, contains('无法显示'));
    b.detach(prev);
  });

  test(
    'an outdated baseline does not erase a valid current selection',
    () async {
      final page = server.create('看板', view);
      page['baseline'] = <String, Object?>{'mode': '已移除'};
      page['overrides'] = <String, Object?>{'mode': '乙'};
      final book = await connect();
      await book.syncNow();
      expect(book.pages.single.edits, {'mode': '乙'});
      expect(book.pages.single.baseline, isEmpty);
      expect(page['overrides'], {'mode': '乙'});
      expect(page['baseline'], isEmpty);
      expect(notices, isEmpty);
      expect(book.pages.single.pending, isFalse);
    },
  );

  test(
    'Page writes render as stable chat links, lookup remains a compact tool',
    () {
      final reducer = AcpReducer();
      for (final action in ['create', 'read', 'update', 'delete']) {
        reducer.apply('owner', {
          'sessionUpdate': 'tool_call_update',
          'toolCallId': 'call-$action',
          'title': 'genui_page',
          'status': 'completed',
          'rawInput': {'action': action},
          'rawOutput': {
            'tool': 'genui_page',
            'status': 'completed',
            'pageId': 'pg_1',
            'title': '看板',
            'action': action,
            'changed': true,
          },
        });
      }
      for (final replay in [false, true]) {
        final blocks = presentConversation(
          reducer.session('owner'),
          historical: replay,
        ).expand((t) => t.blocks);
        final pages = blocks.whereType<ShellChatPageLink>();
        expect(pages.map((p) => p.action), ['create', 'update', 'delete']);
        expect(
          pages.every((p) => p.id == 'pg_1' && p.session == 'owner'),
          isTrue,
        );
        expect(
          blocks.whereType<ShellChatToolGroup>().single.tools.single.name,
          '读取页面',
        );
      }
    },
  );
}
