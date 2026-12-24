import 'package:dwo_desktop/app_shell/client_platform.dart';
import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/composer_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_gui_host.dart';

void main() {
  late FakeGuiHost host;
  late ProviderContainer app;

  setUp(() async {
    host = FakeGuiHost();
    host.settingsSnapshot = {
      'availableModels': [
        {'id': 'first-model', 'name': 'First', 'provider': 'example'},
        {'id': 'test-model', 'name': 'Test', 'provider': 'example'},
      ],
    };
    host.projectList = (_) => [
      {
        'id': 'p1',
        'name': 'Example',
        'pwd': '/tmp/project',
        'sections': [
          {'id': 'sec1', 'name': 'Main', 'color': '#6B7280', 'order': 0},
        ],
        'sessionAssignments': [
          for (final id in host.sessions.keys)
            {'sessionId': id, 'sectionId': 'sec1'},
        ],
      },
    ];
    await host.start();
    app = ProviderContainer(
      overrides: [mobileClientProvider.overrideWithValue(true)],
    );
    app.listen(chatRuntimeProvider, (_, _) {});
    app.listen(composerProvider, (_, _) {});
    await app
        .read(daemonControllerProvider.notifier)
        .connect(host.profile(), guiTestTokens);
    await eventually(
      () => app.read(chatRuntimeProvider).connected,
      'runtime connected',
    );
    final shell = app.read(shellControllerProvider.notifier);
    await shell.refresh();
    shell.selectNewSessionProject('Example');
    shell.selectModelAndReasoning('test-model', 'off');
  });

  tearDown(() async {
    await app.read(daemonControllerProvider.notifier).disconnect();
    app.dispose();
    await host.stop();
    expect(host.unexpected, isEmpty);
  });

  test(
    'first mobile turn reaches the host in one request and opens its reply',
    () async {
      host.heldMethods.add('session.prompt');
      final composer = app.read(composerProvider.notifier);
      composer.setText('First message');
      final submission = composer.submit();
      expect(app.read(composerProvider).text, isEmpty);
      expect(app.read(composerProvider).sending, isTrue);
      final request = await host.waitFor('session.prompt');
      expect(host.calls('session.add'), isEmpty);
      expect(host.calls('session.set'), isEmpty);
      expect(host.calls('session.watch'), isEmpty);
      expect(request.params, isNot(contains('sessionId')));
      expect(request.params, isNot(contains('title')));
      expect(request.params['projectId'], 'p1');
      expect(request.params['sectionId'], 'sec1');
      expect(request.params['model'], 'test-model');
      expect(request.params['policyMode'], isNotEmpty);
      expect(
        request.params['endpointId'],
        app.read(chatRuntimeProvider.notifier).endpointId,
      );
      composer.setText('Next draft');
      host.release('session.prompt');
      await submission;
      expect(app.read(composerProvider).text, 'Next draft');
      expect(app.read(composerProvider).sending, isFalse);
      final tab = app.read(shellControllerProvider).activeTab!;
      expect(tab.sessionId, 'created-1');
      expect(tab.hasConversation, isTrue);
      await eventually(
        () =>
            app
                .read(chatRuntimeProvider)
                .sessions[tab.sessionId]
                ?.messages
                .isNotEmpty ==
            true,
        'the submitted prompt appears without leaving the conversation',
      );
      expect(host.calls('session.prompt'), hasLength(1));
      expect(host.calls('session.set'), isEmpty);
    },
  );

  test(
    'a new mobile topic returns to the automatic default after a manual pick',
    () async {
      final shell = app.read(shellControllerProvider.notifier);
      expect(app.read(shellControllerProvider).model, 'test-model');
      shell.addTab();
      expect(app.read(shellControllerProvider).model, 'first-model');
      final composer = app.read(composerProvider.notifier);
      composer.setText('Use the default');
      await composer.submit();
      expect(host.calls('session.prompt').single.params['model'], 'first-model');
      expect(host.calls('session.add'), isEmpty);
      expect(host.calls('session.set'), isEmpty);
    },
  );

  test(
    'a rejected first prompt restores its draft without creating an empty tab',
    () async {
      host.rejectedMethods.add('session.prompt');
      final composer = app.read(composerProvider.notifier);
      composer.setText('Recover me');
      await composer.submit();
      expect(app.read(composerProvider).text, 'Recover me');
      expect(app.read(composerProvider).sending, isFalse);
      expect(app.read(shellControllerProvider).activeTab, isNull);
      expect(host.calls('session.prompt'), hasLength(1));
      expect(host.calls('session.add'), isEmpty);
    },
  );
}
