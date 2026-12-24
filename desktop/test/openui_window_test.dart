import 'dart:async';
import 'dart:convert';

import 'package:dwo_desktop/app_shell/auxiliary_window.dart';
import 'package:dwo_desktop/app_shell/window_link.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/openui/blocks.dart';
import 'package:dwo_desktop/features/openui/book.dart';
import 'package:dwo_desktop/features/openui/document.dart';
import 'package:dwo_desktop/features/openui/window_binding.dart';
import 'package:dwo_desktop/features/openui/window_content.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_window_link.dart';

const _source = r'''
root=Stack([CardHeader("进度看板"),TextContent(data.state),progress,filter,send])
$filter="a"
data=Query("file_data",{path:$filter},{state:"等待"},2)
progress=MetricIndicatorInline($dwoTasks,"数量")
filter=Input("filter","筛选","text",null,$filter)
send=Button("确认",@ToAssistant("已确认"))
''';

void main() {
  test('screen bounds restore on the correct monitor, including negative positions', () {
    const screens = [
      Rect.fromLTWH(-1280, 0, 1280, 800),
      Rect.fromLTWH(0, 0, 1360, 768),
    ];
    expect(
      restoreWindowBounds([-960, 30, 700, 450], screens),
      const Rect.fromLTWH(-960, 30, 700, 450),
    );
    expect(restoreWindowBounds([-960, 30, 700, 450], screens.skip(1)), isNull);
    expect(
      restoreWindowBounds([20, 610, 20, 40], screens),
      const Rect.fromLTWH(20, 568, 328, 200),
    );
    expect(restoreWindowBounds([1, 2, 3900, 3800], screens), screens.last);
    expect(restoreWindowBounds([1, 2, 3, double.nan], screens), isNull);
  });

  testWidgets(
    'owner and native mirror share one poller, pause, edits, reset and explicit submission',
    (tester) async {
      final reads = <String>[];
      final messages = <String>[];
      final book = OpenUiBook(
        storage: InMemoryStorage(),
        key: 'test',
        sources: const {'dwoTasks': 3},
        notify: (s) => fail(s),
        readTool: (name, args) async {
          reads.add(args['path'] as String);
          return {'state': '采样${reads.length}'};
        },
        send: (s) async => messages.add(s),
      );
      await book.loaded;
      final entry = book.register(splitOpenUi(_source)!.single, 'answer')!;
      final doc = book.attach(entry);
      doc.standard!.show('chat', true);
      await tester.pump();
      expect(reads, ['a']);
      expect(identical(book.attach(entry), doc), isTrue);
      late OpenUiWindowMirror child;
      final host = OpenUiWindowBinding(
        doc,
        (state) => child.receive(windowWire(state)),
      );
      child = OpenUiWindowMirror(
        _source,
        windowWire(host.snapshot()),
        (msg) => unawaited(host.receive(windowWire(msg))),
      );
      final c = child.document.standard!..show('child', true);
      await host.receive({'type': 'visible', 'value': true});
      await tester.pump(const Duration(seconds: 2));
      expect(reads, ['a', 'a']);
      expect(c.queryData['data'], {'state': '采样2'});
      await host.receive({'type': 'pause', 'value': true});
      book.refresh({'dwoTasks': 11});
      await tester.pump(const Duration(seconds: 10));
      expect(doc.paused, isTrue);
      expect(child.document.paused, isTrue);
      expect(child.document.sessionSources['dwoTasks'], 3);
      expect(reads, hasLength(2));
      c.setFormValue('filter', 'b');
      await tester.pump();
      expect(doc.overrides, {'filter': 'b'});
      expect(entry.edits, {'filter': 'b'});
      // Closing the original tab must not orphan or stop the remaining window.
      doc.standard!.show('chat', false);
      book.detach(entry);
      expect(entry.document, same(doc));
      doc.setPaused(false);
      await tester.pump();
      expect(child.document.sessionSources['dwoTasks'], 11);
      expect(reads, ['a', 'a', 'b']);
      await host.receive({'type': 'visible', 'value': false});
      await tester.pump(const Duration(seconds: 6));
      expect(reads, hasLength(3));
      await host.receive({'type': 'visible', 'value': true});
      await tester.pump();
      expect(reads, hasLength(4));
      expect(messages, isEmpty);
      final button = child.document.root!.nodesOf('children').last;
      expect(await c.runAction(c.buttonAction(button)), isTrue);
      await tester.pump();
      expect(messages, hasLength(1));
      final sent = jsonDecode(
        messages.single.substring(uiMessagePrefix.length),
      );
      expect(sent['values'], {'filter': 'b'});
      expect(doc.submission?.args.first, '已确认');
      await host.receive({'type': 'reset'});
      await tester.pump();
      expect(doc.values['filter'], 'a');
      expect(child.document.values['filter'], 'a');
      expect(entry.edits, isEmpty);
      expect(reads.last, 'a');
      expect(messages, hasLength(1));
      host.dispose();
      child.dispose();
      book.detach(entry);
      expect(entry.document, isNull);
      await tester.pump(const Duration(seconds: 3));
      expect(reads, hasLength(5));
      book.dispose();
    },
  );

  test('late snapshots do not replace newer keystrokes and concurrent fields merge', () async {
    final owner = OpenUiDocument()
      ..push('root=Stack([Input("first"), Input("second")])')
      ..finish();
    final frames = <WindowMessage>[];
    final edits = <WindowMessage>[];
    final host = OpenUiWindowBinding(owner, (m) => frames.add(windowWire(m)));
    final mirror = OpenUiWindowMirror(
      'root=Stack([Input("first"), Input("second")])',
      windowWire(host.snapshot()),
      (m) => edits.add(windowWire(m)),
    );
    final c = mirror.document.standard!;
    c.setFormValue('first', 'A');
    c.setFormValue('first', 'ABC');
    owner.standard!.setFormValue('second', '保留');
    await host.receive(edits.first);
    await Future<void>.delayed(Duration.zero);
    mirror.receive(frames.last);
    expect(c.formValue('first'), 'ABC');
    await host.receive(edits.last);
    await Future<void>.delayed(Duration.zero);
    mirror.receive(frames.last);
    expect(c.formState, {'first': 'ABC', 'second': '保留'});
    expect(owner.overrides, c.formState);
    expect(edits, hasLength(2));
    host.dispose();
    mirror.dispose();
    owner.dispose();
  });

  testWidgets(
    'the smallest independent frame uses Dwo actions and does not run a second query',
    (tester) async {
      tester.view.physicalSize = const Size(328, 260);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final link = FakeWindowLink();
      final state = <String, Object?>{
        'type': 'state',
        'ack': 0,
        'reset': 0,
        'edits': {'filter': 'b'},
        'sources': {'dwoTasks': 2},
        'paused': false,
        'errors': {},
        'data': {
          'data': {'state': '已加载'},
        },
      };
      final content = OpenUiWindowContent(
        {'source': _source, 'state': windowWire(state)},
        link,
        (message) => fail(message),
      );
      await tester.pumpWidget(
        ProviderScope(
          child: DwoWindowApp(
            title: '独立窗口的很长很长的标题',
            style: const {'theme': 'dark', 'language': 'zh', 'fontSize': 15},
            content: content,
            send: link.send,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('暂停刷新'), findsOneWidget);
      expect(find.byTooltip('重置视图'), findsOneWidget);
      expect(find.byTooltip('窗口置顶'), findsOneWidget);
      expect(find.byTooltip('在独立窗口打开'), findsNothing);
      expect(find.text('已加载'), findsOneWidget);
      await tester.pump(const Duration(seconds: 8));
      expect(link.log, isEmpty);
      await tester.tap(find.byTooltip('暂停刷新'));
      await tester.tap(find.byTooltip('重置视图'));
      await tester.pump();
      expect(link.log.map((e) => e['type']), ['pause', 'reset']);
      content.receive(windowWire({...state, 'paused': true}));
      content.receive({'type': 'saveState', 'value': 'saved'});
      await tester.pumpAndSettle();
      for (final label in ['继续刷新', '查看已保存页面', '重置视图']) {
        final icon = find.descendant(
          of: find.byTooltip(label),
          matching: find.byType(Icon),
        );
        expect(
          tester.widget<Icon>(icon).color,
          tester.element(icon).dwo.textSecondary,
        );
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      content.dispose();
      link.close();
    },
  );
}
