import 'package:dwo_desktop/app_shell/provider_scope.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/features/shell/model/chat_models.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/model/workspace.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/chat_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/state/tab_peel.dart';
import 'package:dwo_desktop/features/shell/widget/chat_body.dart';
import 'package:dwo_desktop/features/shell/widget/shell_work_surface.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/gui_fixtures.dart';

class _Shell extends ShellController {
  _Shell() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    tabs: [
      for (var i = 0; i < 2; i++)
        ShellTab(
          id: 'tab$i',
          sessionId: 's$i',
          kind: ShellTabKind.session,
          title: 'Session $i',
          hasConversation: true,
        ),
    ],
    activeTabId: 'tab0',
  );
}

class _Runtime extends ChatRuntimeController {
  @override
  ChatRuntimeState build() => ChatRuntimeState(
    sessions: {for (var i = 0; i < 2; i++) 's$i': _view('s$i', 'Answer $i')},
  );

  void replace(String text) => state = ChatRuntimeState(
    sessions: {...state.sessions, 's0': _view('s0', text)},
  );
}

AcpSessionView _view(String id, String text) => AcpSessionView(
  sessionId: id,
  state: 'idle',
  messages: {
    'answer': AcpMessage('answer', 'agent_message', [
      {'type': 'text', 'text': text},
    ], const {}),
  },
  timeline: const [AcpTimelineEntry('message', 'answer', 'answer')],
);

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  Future<ProviderContainer> pumpSurface(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = DwoMetrics.shellSize;
    addTearDown(tester.view.reset);
    final container = createDwoContainer(
      storage: InMemoryStorage(),
      overrides: [
        ...guiFixtures(controller: _Shell.new, conversation: const []),
        chatRuntimeProvider.overrideWith(_Runtime.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: dwoMaterialTheme(Brightness.light),
          home: const Scaffold(body: ShellWorkSurface()),
          builder: (_, child) =>
              Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(container.read(chatForTabProvider('tab0').exists), isTrue);
    return container;
  }

  for (final settings in [false, true]) {
    testWidgets(
      'open-tab chat stays cached behind ${settings ? 'settings' : 'tools'}',
      (tester) async {
        final container = await pumpSurface(tester);
        final shell = container.read(shellControllerProvider.notifier);
        if (settings) {
          shell.openSettings();
        } else {
          shell.toggleNav(ShellNav.tools);
        }
        await tester.pumpAndSettle();
        expect(find.byType(ChatSurface), findsNothing);
        expect(container.read(chatForTabProvider('tab0').exists), isTrue);
        (container.read(chatRuntimeProvider.notifier) as _Runtime).replace(
          'Latest answer',
        );
        await tester.pumpAndSettle();
        expect(container.read(chatForTabProvider('tab0').exists), isTrue);
        if (settings) {
          shell.closeSettings();
        } else {
          shell.toggleNav(ShellNav.tools);
        }
        await tester.pumpAndSettle();
        expect(container.read(chatForTabProvider('tab0').exists), isTrue);
        final turn = container.read(chatForTabProvider('tab0'))!.single;
        expect(
          (turn.blocks.single as ShellChatParagraph).text,
          'Latest answer',
        );
      },
    );
  }

  testWidgets('open split tabs stay cached when navigating away', (
    tester,
  ) async {
    final container = await pumpSurface(tester);
    final shell = container.read(shellControllerProvider.notifier);
    final group = container
        .read(shellControllerProvider)
        .workspace
        .containing('tab0')!;
    shell.dockTab('tab1', group.id, Dock.right);
    await tester.pumpAndSettle();
    expect(find.byType(ChatSurface), findsNWidgets(2));
    expect(container.read(chatForTabProvider('tab0').exists), isTrue);
    expect(container.read(chatForTabProvider('tab1').exists), isTrue);
    shell.toggleNav(ShellNav.tools);
    await tester.pumpAndSettle();
    expect(container.read(chatForTabProvider('tab0').exists), isTrue);
    expect(container.read(chatForTabProvider('tab1').exists), isTrue);
    expect(find.byType(ChatSurface), findsNothing);
    shell.toggleNav(ShellNav.tools);
    await tester.pumpAndSettle();
    expect(find.byType(ChatSurface), findsNWidgets(2));
  });

  testWidgets('closing the tab releases its cached chat presentation', (
    tester,
  ) async {
    final container = await pumpSurface(tester);
    final shell = container.read(shellControllerProvider.notifier);
    shell.closeTab('tab0');
    await tester.pumpAndSettle();
    expect(container.read(chatForTabProvider('tab0').exists), isFalse);
    expect(container.read(acpSessionProvider('s0').exists), isFalse);
    expect(container.read(shellControllerProvider).activeTab?.sessionId, 's1');
  });

  testWidgets('first-tab hover keeps the work surface mounted', (tester) async {
    final container = await pumpSurface(tester);
    final before = tester.state(find.byType(ChatSurface));
    final peel = container.read(shellTabPeelProvider);

    peel.firstHovered.value = true;
    await tester.pump();
    expect(tester.state(find.byType(ChatSurface)), same(before));

    peel.firstHovered.value = false;
    await tester.pump();
    expect(tester.state(find.byType(ChatSurface)), same(before));
  });
}
