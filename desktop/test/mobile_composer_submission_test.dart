import 'dart:async';

import 'package:dwo_desktop/app_shell/client_platform.dart';
import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/shell/model/composer_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/composer_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/composer_action_button.dart';
import 'package:dwo_desktop/features/shell/widget/shell_composer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/gui_fixtures.dart';
import 'support/memory_daemon_transport.dart';

class _HeldPrompt extends ChatRuntimeController {
  final reply = Completer<void>();
  final prompts = <String>[];

  @override
  ChatRuntimeState build() => const ChatRuntimeState(connected: true);

  @override
  Future<void> send(
    String id,
    String text, {
    List<Map<String, Object?>>? blocks,
  }) {
    prompts.add(text);
    return reply.future;
  }
}

ProviderContainer _client(_HeldPrompt runtime) {
  final container = ProviderContainer(
    overrides: [
      ...guiFixtureOverrides,
      mobileClientProvider.overrideWithValue(true),
      daemonConnectionProvider.overrideWithValue(connection(MemoryTransport())),
      chatRuntimeProvider.overrideWith(() => runtime),
    ],
  );
  addTearDown(container.dispose);
  container.listen(composerProvider, (_, _) {});
  container
      .read(shellControllerProvider.notifier)
      .openSession(
        container
            .read(shellControllerProvider)
            .projects
            .first
            .sections
            .first
            .sessions
            .first,
      );
  expect(
    container.read(shellControllerProvider).activeTab?.sessionId,
    's-implement',
  );
  return container;
}

Future<void> _mount(WidgetTester tester, ProviderContainer container) async {
  tester.view.physicalSize = const Size(360, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: dwoMaterialTheme(Brightness.light, touch: true),
        home: const Scaffold(body: Center(child: ShellComposer())),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'phone clears the field within one frame and sends only once while waiting',
    (tester) async {
      final runtime = _HeldPrompt();
      final client = _client(runtime);
      await _mount(tester, client);
      final field = find.byType(TextField);
      await tester.enterText(field, 'send this');
      await tester.pump();
      final button = find.byKey(ComposerActionButton.sendKey);
      final point = tester.getCenter(button);
      await tester.tap(button);
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      expect(client.read(composerProvider).sending, isTrue);
      expect(find.byKey(ComposerActionButton.sendingKey), findsOneWidget);
      expect(runtime.prompts, ['send this']);
      expect(runtime.reply.isCompleted, isFalse);

      // A subsequent draft can even be identical. It still belongs to the user.
      await tester.enterText(field, 'send this');
      await tester.tapAt(point);
      await tester.pump();
      await client.read(composerProvider.notifier).submit();
      expect(runtime.prompts, ['send this']);
      runtime.reply.complete();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, 'send this');
      expect(client.read(composerProvider).sending, isFalse);
      expect(find.byKey(ComposerActionButton.sendKey), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'phone keeps newer text and offers explicit recovery after a failed prompt',
    (tester) async {
      final runtime = _HeldPrompt();
      final client = _client(runtime);
      await _mount(tester, client);
      final field = find.byType(TextField);
      await tester.enterText(field, 'original');
      await tester.pump();
      await tester.tap(find.byKey(ComposerActionButton.sendKey));
      await tester.pump();
      await tester.enterText(field, 'new text');
      runtime.reply.completeError(StateError('rejected'));
      await tester.pumpAndSettle();
      expect(client.read(composerProvider).text, 'new text');
      await tester.tap(find.byKey(const ValueKey('mobile-recover-prompt')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(field).controller!.text,
        'new text\noriginal',
      );
      expect(find.byKey(const ValueKey('mobile-recover-prompt')), findsNothing);
      expect(runtime.prompts, ['original']);
      await tester.pump(const Duration(seconds: 3));
    },
  );

  test('phone returns pending state and rejected attachments only to the originating tab', () async {
    final runtime = _HeldPrompt();
    final client = _client(runtime);
    final shell = client.read(shellControllerProvider.notifier);
    final originalTab = client.read(shellControllerProvider).activeTabId!;
    final composer = client.read(composerProvider.notifier);
    final marker = composer.registerWorkspaceEntry(
      const WorkspacePathEntry(
        name: 'readme',
        relativePath: 'readme',
        path: '/repo/readme',
        uri: 'file:///repo/readme',
        isDir: false,
      ),
    );
    composer.setText('look $marker');
    final pending = composer.submit();
    await drain();
    expect(runtime.prompts, ['look']);
    shell.addTab();
    composer.setText('another tab');
    final otherTab = client.read(shellControllerProvider).activeTabId!;
    shell.selectTab(originalTab);
    expect(client.read(composerProvider).sending, isTrue);
    expect(client.read(composerProvider).isEmpty, isTrue);
    shell.selectTab(otherTab);
    runtime.reply.completeError(StateError('rejected'));
    await pending;
    expect(client.read(composerProvider).text, 'another tab');
    shell.selectTab(originalTab);
    expect(client.read(composerProvider).text, 'look $marker');
    expect(client.read(composerProvider).sending, isFalse);
    expect(client.read(composerProvider).attachments.single.name, 'readme');
    expect(composer.slotAttachments.values.single.marker, marker);
  });
}
