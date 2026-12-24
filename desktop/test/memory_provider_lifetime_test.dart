import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/chat_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Shell extends ShellController {
  _Shell() : super(fixtureMode: true);
  @override
  ShellState build() => super.build().copyWith(
    tabs: [
      for (var i = 0; i < 4; i++)
        ShellTab(
          id: 'tab$i',
          sessionId: 's$i',
          kind: ShellTabKind.session,
          title: '$i',
          hasConversation: true,
        ),
    ],
    activeTabId: 'tab0',
  );
}

class _Runtime extends ChatRuntimeController {
  @override
  ChatRuntimeState build() => ChatRuntimeState(
    sessions: {for (var i = 0; i < 4; i++) 's$i': view('s$i', 'original $i')},
  );
  void replace(String id, String text) => state = ChatRuntimeState(
    sessions: {...state.sessions, id: view(id, text)},
  );
}

AcpSessionView view(String id, String text) => AcpSessionView(
  sessionId: id,
  state: 'idle',
  messages: {
    'm': AcpMessage(
      'm',
      'agent_message',
      [
        {'type': 'text', 'text': text},
      ],
      {
        'dwo': {'turnId': 't'},
      },
    ),
  },
  timeline: const [AcpTimelineEntry('message', 'm', 'm')],
);

void main() {
  test(
    'real derived chat graph releases hidden panes and rebuilds latest content',
    () async {
      final container = ProviderContainer(
        overrides: [
          shellControllerProvider.overrideWith(_Shell.new),
          chatRuntimeProvider.overrideWith(_Runtime.new),
        ],
      );
      addTearDown(container.dispose);
      final subscriptions = [
        for (var i = 0; i < 4; i++)
          container.listen(chatForTabProvider('tab$i'), (_, _) {}),
      ];
      final active = container.listen(activeChatProvider, (_, _) {});
      for (var i = 0; i < 4; i++) {
        expect(subscriptions[i].read()!.single.blocks, isNotEmpty);
        expect(container.read(acpSessionProvider('s$i').exists), isTrue);
      }
      subscriptions[3].close();
      await container.pump();
      expect(container.read(chatForTabProvider('tab3').exists), isFalse);
      expect(container.read(acpSessionProvider('s3').exists), isFalse);
      expect(container.read(chatForTabProvider('tab1').exists), isTrue);
      (container.read(chatRuntimeProvider.notifier) as _Runtime).replace(
        's3',
        'latest reopened content',
      );
      final reopened = container.listen(chatForTabProvider('tab3'), (_, _) {});
      expect(reopened.read()!.single.blocks.single.toString(), isNotNull);
      expect(
        container.read(acpSessionProvider('s3'))!.messages['m']!.text,
        'latest reopened content',
      );
      reopened.close();
      active.close();
      for (var i = 0; i < 3; i++) {
        subscriptions[i].close();
      }
      await container.pump();
      expect(container.read(activeChatProvider.exists), isFalse);
      for (var i = 0; i < 4; i++) {
        expect(container.read(chatForTabProvider('tab$i').exists), isFalse);
        expect(container.read(acpSessionProvider('s$i').exists), isFalse);
      }
    },
  );
}
