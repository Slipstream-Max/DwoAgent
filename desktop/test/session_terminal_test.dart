import 'dart:async';

import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/mobile/mobile_terminal.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';
import 'support/memory_daemon_transport.dart';

const _tab = ShellTab(
  id: 'terminal-tab',
  kind: ShellTabKind.session,
  title: 'Terminal test',
  sessionId: 'session-1',
);

class _Shell extends ShellController {
  _Shell() : super(fixtureMode: true);

  @override
  ShellState build() =>
      super.build().copyWith(tabs: const [_tab], activeTabId: _tab.id);
}

class _Host extends MemoryTransport {
  int _count = 0;
  final _reads = <String, Completer<void>>{};
  Completer<void>? opening;

  @override
  Future<JsonObject> request(JsonObject envelope) async {
    final method = envelope['method'] as String;
    if (!method.startsWith('terminal.')) return super.request(envelope);
    calls.add(envelope);
    final params = envelope['params'] as Map;
    final id = params['terminalId'] as String?;
    final result = <String, Object?>{};
    switch (method) {
      case 'terminal.open':
        await opening?.future;
        final key = 'pty-${++_count}';
        _reads[key] = Completer<void>();
        result.addAll({
          'terminalId': key,
          'cwd': '/repo',
          'output': '\x1b[32m$key\x1b[0m',
          'exited': false,
        });
      case 'terminal.read':
        await _reads[id]!.future;
        result.addAll({'output': '', 'exited': true});
      case 'terminal.write':
        expect(_reads[id]?.isCompleted, isFalse);
      case 'terminal.close':
        _reads[id]!.complete();
        result['closed'] = true;
      default:
        fail('Unexpected terminal RPC');
    }
    return {'jsonrpc': '2.0', 'id': envelope['id'], 'result': result};
  }

  List<Object?> values(String method, String field) => [
    for (final call in named('terminal.$method'))
      (call['params'] as Map)[field],
  ];
}

Future<void> _mount(
  WidgetTester tester,
  _Host host, {
  bool readOnly = false,
  bool supported = true,
}) async {
  tester.view.physicalSize = const Size(360, 700);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final remote = connection(
    host,
    methods: [if (supported) 'terminal.open'],
    pairingHostId: 'paired',
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...guiFixtures(controller: _Shell.new),
        activeAcpSessionProvider.overrideWithValue(
          AcpSessionView(sessionId: _tab.sessionId!),
        ),
        acpSessionProvider(_tab.sessionId!).overrideWithValue(null),
        daemonConnectionProvider.overrideWithValue(remote),
      ],
      child: MaterialApp(
        theme: dwoMaterialTheme(Brightness.dark)
            .copyWith(platform: TargetPlatform.android),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => readOnly
                  ? showMobileCommandOutput(
                      context,
                      const ShellChatRun(
                        command: 'echo hello',
                        output: [ShellChatOutputLine('hello')],
                        terminalId: 'agent-task',
                        exitCode: 0,
                      ),
                      sessionId: _tab.sessionId,
                    )
                  : showMobileTerminal(context, _tab.sessionId!),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('open'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  if (host.opening == null) await tester.pumpAndSettle();
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  testWidgets('mobile terminal keeps commands, drafts and tabs separate', (
    tester,
  ) async {
    final host = _Host();
    await _mount(tester, host);
    expect(host.values('open', 'sessionId'), ['session-1']);
    expect(find.text('pty-1'), findsOneWidget);
    final input = find.byType(TextField);
    await tester.enterText(input, 'echo done');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump();
    expect(host.values('write', 'input'), ['echo done\r']);

    await tester.enterText(input, 'draft');
    await tester.tap(find.byTooltip('新建终端'));
    await tester.pumpAndSettle();
    expect(host.values('open', 'sessionId'), ['session-1', 'session-1']);
    expect(find.text('draft'), findsNothing);
    await tester.enterText(input, 'second');
    await tester.tap(find.byTooltip('发送命令'));
    await tester.pumpAndSettle();
    expect(host.values('write', 'terminalId').last, 'pty-2');
    expect(host.values('write', 'input').last, 'second\r');

    await tester.tap(find.byTooltip('切换终端'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckedPopupMenuItem<int>, '终端 1'));
    await tester.pumpAndSettle();
    expect(find.text('draft'), findsOneWidget);
    await tester.tap(find.byTooltip('切换终端'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭当前终端'));
    await tester.pumpAndSettle();
    expect(host.values('close', 'terminalId'), ['pty-1']);
    expect(find.text('pty-2'), findsOneWidget);
    await tester.tap(find.byTooltip('返回会话'));
    await tester.pumpAndSettle();
    expect(host.values('close', 'terminalId'), ['pty-1', 'pty-2']);
    expect(host.named('session.prompt'), isEmpty);
  });

  testWidgets('late PTY open is closed after leaving the terminal route', (
    tester,
  ) async {
    final host = _Host()..opening = Completer<void>();
    await _mount(tester, host);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    host.opening!.complete();
    await tester.pump();
    expect(host.values('close', 'terminalId'), ['pty-1']);
    expect(host.named('terminal.read'), isEmpty);
  });

  testWidgets('task output is copyable without opening or writing to a PTY', (
    tester,
  ) async {
    final host = _Host();
    await _mount(tester, host, readOnly: true);
    expect(find.text('echo hello'), findsOneWidget);
    expect(find.text('hello'), findsOneWidget);
    expect(find.text('只读'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    await tester.tap(find.byTooltip('复制命令和输出'));
    await tester.pump();
    expect(copied, 'echo hello\nhello');
    expect(host.named('terminal.open'), isEmpty);
    expect(host.named('terminal.write'), isEmpty);
  });

  testWidgets('mobile terminal sends a raw interrupt', (tester) async {
    final host = _Host();
    await _mount(tester, host);
    expect(find.text('pty-1'), findsOneWidget);
    await tester.tap(find.text('Ctrl+C'));
    await tester.pumpAndSettle();
    expect(host.values('write', 'input'), ['\x03']);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(host.values('close', 'terminalId'), ['pty-1']);
  });

  testWidgets('older hosts do not open a terminal', (tester) async {
    final host = _Host();
    await _mount(tester, host, supported: false);
    expect(find.textContaining('管理授权'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(host.named('terminal.open'), isEmpty);
  });
}
