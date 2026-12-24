import 'dart:convert';

import 'package:dwo_desktop/features/openui/blocks.dart';
import 'package:dwo_desktop/features/openui/book.dart';

import 'support/openui_examples.dart';

import 'package:dwo_desktop/features/openui/session.dart';
import 'package:dwo_desktop/features/openui/windows.dart';

import 'support/fake_window_link.dart';

import 'package:openui_lang/openui_lang.dart' as ui;

import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/composer_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_gui_host.dart' show FakeGuiHost, eventually, guiTestTokens;

void main() {
  late FakeGuiHost host;
  late ProviderContainer container;
  late ShellController shell;
  late ChatRuntimeController runtime;

  Future<void> connect() async {
    await container
        .read(daemonControllerProvider.notifier)
        .connect(host.profile(), guiTestTokens);
    await eventually(
      () => container.read(chatRuntimeProvider).connected,
      'ACP connected',
    );
    await shell.refresh();
  }

  Future<void> open(String id) async {
    shell.openSessionById(id);
    expect(container.read(shellControllerProvider).activeTab?.sessionId, id);
    await runtime.ensureLoaded(id);
    await eventually(
      () =>
          container
              .read(chatRuntimeProvider)
              .sessions[id]
              ?.messages
              .isNotEmpty ==
          true,
      '$id replayed',
    );
  }

  setUp(() async {
    host = FakeGuiHost()..addSession('s1');
    await host.start();
    container = ProviderContainer();
    // Match a mounted GUI: Riverpod can pause dependencies of providers that
    // are only read. Keep the runtime and composer actively observed.
    container.listen(chatRuntimeProvider, (_, _) {});
    container.listen(composerProvider, (_, _) {});
    shell = container.read(shellControllerProvider.notifier);
    runtime = container.read(chatRuntimeProvider.notifier);
  });

  test('OpenUI routes explicit submissions and one-time deltas to the original session', () async {
    host.addSession('s2');
    await connect();
    await open('s1');
    final b = container.read(openUiBookProvider('s1'));
    await b.loaded;
    final survey = b.register(
      splitOpenUi(OpenUiExample.survey.source)!.single,
      'form',
    )!;
    final form = b.attach(survey);
    form.change('goal', '降低首字延迟');
    final perf = b.register(
      splitOpenUi(OpenUiExample.performance.source)!.single,
      'panel',
    )!;
    final panel = b.attach(perf);
    panel.change('precision', 'FP8');
    await open('s2');
    await runtime.send('s2', 'different session');
    expect(
      host.calls('session.prompt').last.params['message'],
      'different session',
    );
    final action =
        form.root!.nodesOf('children').last.props['action'] as ui.ActionValue;
    await form.submit(action);
    final sent = host.calls('session.prompt').last.params;
    expect(sent['sessionId'], 's1');
    final json = jsonDecode(
      (sent['message'] as String).substring(uiMessagePrefix.length),
    );
    expect(json['values'], form.values);
    expect(json['action'], 'survey');
    await runtime.send(
      's1',
      'next',
      blocks: [
        {'type': 'text', 'text': 'next'},
      ],
    );
    final content = host.calls('session.prompt').last.params['message'] as List;
    expect(content.first['text'], 'next');
    expect(content.last['text'], contains('"precision":"FP8"'));
    expect(content.last['text'], isNot(contains('goal')));
    await runtime.send('s1', 'again');
    expect(host.calls('session.prompt').last.params['message'], 'again');
    b.detach(survey);
    b.detach(perf);
  });

  test('the live client binds its view to the session, updates a field, and applies remote edits', () async {
    const list = 'session.openui.list', update = 'session.openui.update';
    host.extraMethods.addAll([list, update]);
    host.heldMethods.addAll([list, update]);
    host.addSession('s2');
    await connect();
    await open('s1');
    final watch = container.listen(liveUiBookProvider('s1'), (_, _) {});
    final book = watch.read();
    UiValues view(int revision, String value) => {
      'revision': revision,
      'messageId': 'm',
      'blockIndex': 0,
      'recordedAtMs': 110,
      'source': r'''root=Stack([CardHeader("本机测试"),Input("name","名称","text",null,$name)])
$name="默认"''',
      'overrides': value.isEmpty ? {} : {'name': value},
      'baseline': <String, Object?>{},
    };
    final first = await host.waitFor(list);
    expect(first.params, {'sessionId': 's1'});
    first.reply({
      'views': [view(0, '')],
    });
    await eventually(() => book.entries.isNotEmpty, 'loaded remote view');
    final entry = book.entries.single;
    final doc = book.attach(entry);
    expect(doc.values['name'], '默认');
    expect(doc.title, '本机测试');
    await open('s2');
    doc.standard!.setFormValue('name', '电脑');
    final save = book.syncNow();
    final mutation = await host.waitFor(update);
    expect(mutation.params['sessionId'], 's1');
    expect(mutation.params['patch']['expectedRevision'], 0);
    expect(mutation.params['patch']['set'], {'name': '电脑'});
    mutation.reply({'applied': true, 'changed': true, ...view(1, '电脑')});
    await save;
    host.event(
      host.cursor + 1,
      name: 'session.openui.changed',
      params: {
        'sessionId': 's2',
        'messageId': 'm',
        'blockIndex': 0,
        'revision': 2,
      },
    );
    host.event(
      host.cursor + 1,
      name: 'session.openui.changed',
      params: {
        'sessionId': 's1',
        'messageId': 'm',
        'blockIndex': 0,
        'revision': 2,
      },
    );
    final pull = await host.waitFor(list, count: 2);
    expect(pull.params, {'sessionId': 's1', 'messageId': 'm'});
    pull.reply({
      'views': [view(2, '手机')],
    });
    await eventually(
      () => doc.values['name'] == '手机',
      'remote edit in mounted view',
    );
    expect(entry.revision, 2);
    expect(host.calls(update).length, 1);
    expect(host.calls(list).length, 2);
    expect(host.calls('session.prompt'), isEmpty);
    book.detach(entry);
    watch.close();
  });

  test(
    'a completed visible file query reads from its own workspace automatically',
    () async {
      const method = 'workspace.read';
      host.extraMethods.add(method);
      host.heldMethods.add(method);
      host.addSession('s2');
      await connect();
      await open('s1');
      final book = container.read(openUiBookProvider('s1'));
      await book.loaded;
      const answer = '''
文字
~~~openui
root=Stack([CardHeader("进度"),TextContent(data.label)])
data=Query("file_data",{path:"reports/status.json"},{label:"等待数据"})
''';
      final pending = splitOpenUi(answer, streaming: true)!.last;
      expect(book.register(pending, 'm'), isNull);
      final part = splitOpenUi('$answer~~~\n', streaming: true)!.last;
      final entry = book.register(part, 'm')!;
      final doc = book.attach(entry);
      await open('s2');
      expect(host.calls(method), isEmpty);
      doc.standard!.show('inline', true);
      doc.standard!.show('panel', true);
      final request = await host.waitFor(method);
      expect(request.params['sessionId'], 's1');
      expect(request.params['path'], 'reports/status.json');
      expect(request.params['offset'], 0);
      expect(request.params['length'], 512 * 1024);
      final bytes = utf8.encode('{"label":"构建完成"}');
      request.reply({
        'name': 'status.json',
        'size': bytes.length,
        'offset': 0,
        'version': 'v1',
        'data': base64Encode(bytes),
        'eof': true,
      });
      await eventually(
        () =>
            doc.standard!.queryData.isNotEmpty ||
            doc.standard!.failures.isNotEmpty,
        'applied local workspace data',
      );
      expect(doc.standard!.failures, isEmpty);
      expect(doc.standard!.queryData, {
        'data': {'label': '构建完成'},
      });
      expect(host.calls(method), hasLength(1));
      expect(host.calls('session.prompt'), isEmpty);
      book.detach(entry);
    },
  );

  test(
    'each detached view retains its session until the last window closes',
    () async {
      host.addSession('s2');
      await connect();
      await open('s1');
      final firstTab = container.read(shellControllerProvider).activeTab!.id;
      final book = container.read(openUiBookProvider('s1'));
      await book.loaded;
      final block = splitOpenUi(
        'root=Stack([CardHeader("会话进度"), TextContent(read.state)])\nread=Query("session_status",{},{state:"等待"})',
      )!.single;
      final first = book.register(block, 'one')!;
      final second = book.register(block, 'two')!;
      final links = <FakeWindowLink>[];
      final manager = OpenUiWindows(
        container,
        launch: () async {
          final link = FakeWindowLink();
          links.add(link);
          return link;
        },
      );
      addTearDown(manager.dispose);
      manager.open('s1', book, first);
      await eventually(
        () => links.isNotEmpty && links.first.log.isNotEmpty,
        'first native window',
      );
      links.first.incoming.add({'type': 'ready'});
      links.first.incoming.add({'type': 'visible', 'value': true});
      await eventually(
        () => first.document?.standard?.queryData['read'] != null,
        'live owner query',
      );
      manager.open('s1', book, first);
      expect(links.single.log.last['type'], 'focus');
      manager.open('s1', book, second);
      await eventually(
        () => links.length == 2 && links.last.log.isNotEmpty,
        'second native window',
      );
      links.last.incoming.add({'type': 'ready'});
      links.last.incoming.add({'type': 'visible', 'value': true});
      await open('s2');
      shell.closeTab(firstTab);
      await Future<void>.delayed(Duration.zero);
      bool unwatched() => host
          .calls('session.unwatch')
          .any((e) => e.params['sessionId'] == 's1');
      expect(unwatched(), isFalse);
      expect(container.read(chatRuntimeProvider).sessions, contains('s1'));
      links.first.close();
      await eventually(() => first.document == null, 'first window released');
      expect(unwatched(), isFalse);
      expect(second.document, isNotNull);
      links.last.close();
      await eventually(unwatched, 'last detached view releases owner');
      expect(second.document, isNull);
      expect(host.calls('session.prompt'), isEmpty);
    },
  );

  test(
    'Genui change notices fetch only the affected page on its original session',
    () async {
      const library = 'session.genui.list',
          manage = 'session.genui.manage',
          views = 'session.openui.list';
      final methods = [library, manage, views, 'session.openui.update'];
      host.extraMethods.addAll(methods);
      host.heldMethods.addAll(methods);
      host.addSession('s2');
      await connect();
      await open('s1');
      final watch = container.listen(liveUiBookProvider('s1'), (_, _) {});
      final book = watch.read();
      final initial = await host.waitFor(library);
      expect(initial.params, {'sessionId': 's1'});
      initial.reply({'pages': []});
      (await host.waitFor(views)).reply({'views': []});
      await eventually(() => !book.syncing, 'page directory ready');
      expect(book.canSave, isTrue);
      await open('s2');
      for (final id in ['s2', 's1']) {
        host.event(
          host.cursor + 1,
          name: 'session.genui.changed',
          params: {
            'sessionId': id,
            'pageId': 'pg_test',
            'revision': 1,
            'deleted': false,
          },
        );
      }
      final read = await host.waitFor(library, count: 2);
      expect(read.params, {'sessionId': 's1', 'pageId': 'pg_test'});
      final page = {
        'pageId': 'pg_test',
        'revision': 1,
        'stateRevision': 0,
        'title': '标题',
        'updatedAtMs': 1,
        'source': 'root=Col([Title("表单")])',
        'overrides': <String, Object?>{},
        'baseline': <String, Object?>{},
      };
      read.reply({
        'pages': [page],
      });
      await eventually(() => book.pages.isNotEmpty, 'page fetched');
      final renaming = book.renamePage(book.pages.single, '新名称');
      final change = await host.waitFor(manage);
      expect(change.params, {
        'sessionId': 's1',
        'command': {
          'action': 'rename',
          'pageId': 'pg_test',
          'expectedRevision': 1,
          'title': '新名称',
        },
      });
      change.reply({
        'applied': true,
        'changed': true,
        'deleted': false,
        'page': {...page, 'title': '新名称', 'revision': 2},
      });
      expect(await renaming, isTrue);
      expect(book.pages.single.title, '新名称');
      host.event(
        host.cursor + 1,
        name: 'session.genui.changed',
        params: {
          'sessionId': 's1',
          'pageId': 'pg_test',
          'revision': 2,
          'deleted': true,
        },
      );
      final deleted = await host.waitFor(library, count: 3);
      expect(deleted.params, {'sessionId': 's1', 'pageId': 'pg_test'});
      deleted.reply({'pages': []});
      await eventually(() => book.pages.isEmpty, 'deletion reconciled');
      expect(host.calls('session.prompt'), isEmpty);
      expect(host.calls(views), hasLength(1));
      watch.close();
    },
  );

  tearDown(() async {
    await container.read(daemonControllerProvider.notifier).disconnect();
    container.dispose();
    await host.stop();
    expect(
      host.unexpected,
      isEmpty,
      reason: 'GUI must not own daemon/session lifecycle',
    );
  });
}
