import 'dart:async';

import 'package:dwo_desktop/app_shell/toast.dart';
import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/settings/widget/settings_model_picker.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/model/workspace.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/chat_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/shell_titlebar.dart';
import 'package:dwo_desktop/features/shell/widget/shell_work_surface.dart';
import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart';
import 'support/memory_daemon_transport.dart';

final _sessions = shellProjects.first.sections.first.sessions;
final _session = _sessions.first;
const _turns = [ShellChatTurn(id: 't1', question: '检查语音输入')];

class _Host extends MemoryTransport {
  @override
  Future<JsonObject> request(JsonObject envelope) async {
    if (envelope['method'] != 'session.btw') return super.request(envelope);
    calls.add(envelope);
    return {
      'jsonrpc': '2.0',
      'id': envelope['id'],
      'result': {'answer': '还差 Android 适配。'},
    };
  }
}

class _MainChat extends ChatRuntimeController {
  final sent = <(String, String)>[];

  @override
  Future<void> send(String id, String text, {List<JsonObject>? blocks}) async {
    sent.add((id, text));
  }
}

Future<ProviderContainer> _mount(
  WidgetTester tester, {
  _Host? host,
  DaemonConnection? live,
  _MainChat? chat,
}) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      ...guiFixtures(conversation: _turns),
      daemonConnectionProvider.overrideWithValue(
        live ??
            (host == null ? null : connection(host, methods: ['session.btw'])),
      ),
      if (chat != null) chatRuntimeProvider.overrideWith(() => chat),
      chatForSessionProvider(_session.id).overrideWithValue(_turns),
      acpSessionProvider(_session.id)
          .overrideWithValue(AcpSessionView(sessionId: _session.id)),
    ],
  );
  addTearDown(container.dispose);
  container.read(shellControllerProvider.notifier).openSession(_session);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: dwoMaterialTheme(Brightness.light),
        home: const Scaffold(
          body: Column(
            children: [
              ShellTitlebar(),
              Expanded(child: ShellWorkSurface()),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return container;
}

Finder _field(String tab) => find.descendant(
  of: find.byKey(ValueKey('page-$tab')),
  matching: find.byType(EditableText),
);

EditableText _editor(WidgetTester tester, String tab) =>
    tester.widget<EditableText>(_field(tab));

Future<void> _submit(WidgetTester tester, String source, String text) async {
  await tester.enterText(_field(source), text);
  await tester.pump();
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump();
}

void main() {
  testWidgets(
    'BTW renders before completion, isolates replies and cancels on stop or close',
    (tester) async {
      final frames = StreamController<JsonObject>();
      final asks = <JsonObject>[];
      final cancelled = <String>[];
      final transport = DwoConnection.fromMessages(frames.stream, (
        frame,
      ) async {
        if (frame['method'] == 'session.btw') {
          asks.add(frame);
          return;
        }
        if (frame['method'] == 'session.btw.cancel') {
          cancelled.add((frame['params'] as Map)['requestId'] as String);
        }
        frames.add({
          'jsonrpc': '2.0',
          'id': frame['id'],
          'result': <String, Object?>{},
        });
      }, () async {});
      addTearDown(frames.close);
      addTearDown(transport.close);
      final live = DaemonConnection(
        profile: connection(_Host()).profile,
        rpc: DwoRpcClient(transport),
        capabilities: const DwoCapabilities(
          protocolVersion: 4,
          requestIds: true,
          structuredErrors: true,
          eventCursor: true,
          methods: ['session.btw'],
          methodSpecs: [],
          events: ['session.btw.delta'],
        ),
      );
      final c = await _mount(tester, live: live, chat: _MainChat());
      final source = c.read(shellControllerProvider).activeTabId!;
      await _submit(tester, source, '/btw 进度呢');
      final tab = c.read(shellControllerProvider).activeTabId!;
      Map params(int i) => asks[i]['params'] as Map;
      void delta(int i, String text, {String? owner, String? request}) {
        frames.add({
          'jsonrpc': '2.0',
          'method': 'session.btw.delta',
          'params': {
            'sessionId': owner ?? _session.id,
            'requestId': request ?? params(i)['requestId'],
            'text': text,
          },
        });
      }

      void complete(int i, String text) {
        frames.add({
          'jsonrpc': '2.0',
          'id': asks[i]['id'],
          'result': {'answer': text},
        });
      }

      expect(params(0)['stream'], isTrue);
      delta(0, '其他窗口', request: 'other');
      delta(0, '其他会话', owner: 'other');
      delta(0, '已经');
      await tester.pump();
      await tester.pump();
      expect(find.text('已经', findRichText: true), findsOneWidget);
      c.read(shellControllerProvider.notifier)
        ..selectTab(source)
        ..openSession(_sessions.last);
      await tester.pump();
      delta(0, '完成');
      await tester.pump();
      await tester.pump();
      expect(find.text('已经完成', findRichText: true), findsOneWidget);
      complete(0, '已经完成。');
      await tester.pump();
      await tester.pump();
      expect(find.text('已经完成。', findRichText: true), findsOneWidget);
      expect(find.text('已经完成', findRichText: true), findsNothing);
      await _submit(tester, tab, '再问');
      delta(1, '只看到这里');
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-action-stop')));
      await tester.pump();
      expect(cancelled, [params(1)['requestId']]);
      await _submit(tester, tab, '第三问');
      expect(params(2)['history'], [
        ['进度呢', '已经完成。'],
      ]);
      delta(1, '迟到的内容');
      complete(1, '无效答案');
      delta(2, '第三段');
      await tester.pump();
      await tester.pump();
      expect(find.text('只看到这里', findRichText: true), findsOneWidget);
      expect(find.text('第三段', findRichText: true), findsOneWidget);
      c.read(shellControllerProvider.notifier).closeTab(tab);
      await tester.pump();
      await tester.pump();
      expect(cancelled.last, params(2)['requestId']);
      delta(2, '已关闭');
      complete(2, '已关闭');
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );
  for (final command in ['/btw', '/bt']) {
    testWidgets(
      '$command + Enter opens and focuses an empty BTW on the right',
      (tester) async {
        final host = _Host();
        final chat = _MainChat();
        final c = await _mount(tester, host: host, chat: chat);
        final source = c.read(shellControllerProvider).activeTabId!;
        await _submit(tester, source, command);

        final shell = c.read(shellControllerProvider);
        final btw = shell.activeTab!;
        expect(btw.target?.page, WorkspacePage.btw);
        expect(btw.ownerId, _session.id);
        expect(shell.workspace.groups, hasLength(2));
        expect(
          tester.getCenter(_field(btw.id)).dx,
          greaterThan(tester.getCenter(_field(source)).dx),
        );
        final input = _editor(tester, btw.id);
        expect(input.focusNode.hasFocus, isTrue);
        expect(input.controller.text, isEmpty);
        expect(_editor(tester, source).controller.text, isEmpty);
        expect(host.named('session.btw'), isEmpty);
        expect(chat.sent, isEmpty);
      },
    );
  }

  testWidgets(
    'temporary composer matches the main height and sends a local model choice only',
    (tester) async {
      final host = _Host();
      final chat = _MainChat();
      final c = await _mount(tester, host: host, chat: chat);
      final before = c.read(shellControllerProvider);
      await _submit(tester, before.activeTabId!, '/btw');
      final id = c.read(shellControllerProvider).activeTabId!;
      expect(
        tester.getSize(find.byKey(const ValueKey('btw-composer'))).height,
        DwoMetrics.shellComposerHeight,
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('btw-status-bar'))).height,
        DwoMetrics.shellStatusBarHeight,
      );
      final picker = find.byKey(const ValueKey('btw-model-picker'));
      expect(find.text('只读'), findsOneWidget);
      tester.widget<DwoModelPicker>(picker).onChanged('sample/side', 'low');
      await tester.pump();
      expect(tester.widget<DwoModelPicker>(picker).model, 'sample/side');
      await _submit(tester, id, '独立问题');
      final params = host.named('session.btw').single['params'] as Map;
      expect(params['model'], 'sample/side');
      expect(params['reasoning'], 'low');
      expect(c.read(shellControllerProvider).model, before.model);
      expect(c.read(shellControllerProvider).reasoning, before.reasoning);
      expect(chat.sent, isEmpty);
      c.read(shellControllerProvider.notifier).closeTab(id);
      await tester.pump();
      await _submit(tester, before.activeTabId!, '/btw');
      expect(tester.widget<DwoModelPicker>(picker).model, isNot('sample/side'));
    },
  );
  testWidgets(
    '/btw keeps questions and history with the original session after switching chats',
    (tester) async {
      final host = _Host();
      final chat = _MainChat();
      final c = await _mount(tester, host: host, chat: chat);
      final source = c.read(shellControllerProvider).activeTabId!;
      await _submit(tester, source, '/btw  还差什么？');

      final shell = c.read(shellControllerProvider);
      expect(shell.activeTab?.target?.page, WorkspacePage.btw);
      final params = host.named('session.btw').single['params'] as Map;
      expect(params['sessionId'], _session.id);
      expect(params['question'], '还差什么？');
      expect(params['context'], contains(_turns.single.question!));
      expect(params['history'], isEmpty);
      expect(_editor(tester, source).controller.text, isEmpty);
      expect(find.text('还差 Android 适配。', findRichText: true), findsOneWidget);

      c.read(shellControllerProvider.notifier)
        ..selectTab(source)
        ..openSession(_sessions.last);
      await tester.pump();
      expect(
        c.read(shellControllerProvider).activeTab?.sessionId,
        _sessions.last.id,
      );
      final followUp = _field(shell.activeTabId!);
      await tester.tap(followUp);
      await tester.enterText(followUp, '具体说说');
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump();

      final second = host.named('session.btw').last['params'] as Map;
      expect(second['sessionId'], _session.id);
      expect(second['question'], '具体说说');
      expect(second['history'], [
        ['还差什么？', '还差 Android 适配。'],
      ]);
      expect(chat.sent, isEmpty);
    },
  );

  testWidgets(
    'offline BTW keeps its private question until closed and never restores it',
    (tester) async {
      final c = await _mount(tester);
      final ctl = c.read(shellControllerProvider.notifier);
      ShellState shell() => c.read(shellControllerProvider);
      final source = shell().activeTabId!;
      const question = '能否离线使用？';
      await _submit(tester, source, '/btw $question');

      final btw = shell().activeTab!;
      expect(btw.target?.page, WorkspacePage.btw);
      expect(_editor(tester, source).controller.text, isEmpty);
      expect(_editor(tester, btw.id).controller.text, question);
      final snap = workspaceSnapshot(shell());
      expect(snap.toString(), isNot(contains(question)));
      expect(restoreWorkspace(snap, shell())!.tabs.map((t) => t.id), [source]);

      ctl.closeTab(btw.id);
      await tester.pump();
      expect(find.text(question), findsNothing);
      await _submit(tester, source, '/btw');
      expect(shell().activeTab?.target?.page, WorkspacePage.btw);
      expect(_editor(tester, shell().activeTabId!).controller.text, isEmpty);
    },
  );

  testWidgets(
    '/btw in an empty tab preserves the draft without starting a session',
    (tester) async {
      final host = _Host();
      final chat = _MainChat();
      final c = await _mount(tester, host: host, chat: chat);
      c.read(shellControllerProvider.notifier).addTab();
      await tester.pump();
      final tab = c.read(shellControllerProvider).activeTabId!;
      const draft = '/btw 目前有哪些修改？';
      await _submit(tester, tab, draft);

      final shell = c.read(shellControllerProvider);
      expect(shell.activeTabId, tab);
      expect(shell.activeTab?.kind, ShellTabKind.newSession);
      expect(_editor(tester, tab).controller.text, draft);
      expect(c.read(toastProvider)?.isError, isTrue);
      c.read(toastProvider.notifier).hide();
      expect(host.named('session.btw'), isEmpty);
      expect(chat.sent, isEmpty);
    },
  );

  testWidgets(
    'inline /btw and longer command names stay in the main conversation',
    (tester) async {
      final host = _Host();
      final chat = _MainChat();
      final c = await _mount(tester, host: host, chat: chat);
      final source = c.read(shellControllerProvider).activeTabId!;
      for (final text in ['请解释 /btw 命令', '/btwice 示例']) {
        await _submit(tester, source, text);
        expect(c.read(shellControllerProvider).activeTabId, source);
        expect(chat.sent.last, (_session.id, text));
      }
      expect(host.named('session.btw'), isEmpty);
    },
  );
}
