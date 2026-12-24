import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/features/shell/model/todo_models.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/state/todo_state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_gui_host.dart'
    show FakeGuiHost, eventually, guiTestTokens;

void main() {
  test(
    'live plan and child agents follow the selected daemon session',
    () async {
      final host = FakeGuiHost()
        ..addSession('parent')
        ..addSession('child', phase: 'waiting_permission')
        ..addSession('completed-child', phase: 'idle');
      final children = {'child', 'completed-child'};
      host.sessionList = (_) => {
        'sessions': [
          for (final id in host.sessions.keys)
            {
              'sessionId': id,
              'title': id,
              'status': host.phases[id],
              'policy': 'full_access',
              if (children.contains(id)) 'parentSessionId': 'parent',
            },
        ],
        'nextCursor': null,
      };
      await host.start();
      final container = ProviderContainer();
      container.listen(chatRuntimeProvider, (_, _) {});
      container.listen(shellTodoProvider, (_, _) {});
      addTearDown(() async {
        await container.read(daemonControllerProvider.notifier).disconnect();
        container.dispose();
        await host.stop();
        expect(host.unexpected, isEmpty);
      });
      final shell = container.read(shellControllerProvider.notifier);
      final runtime = container.read(chatRuntimeProvider.notifier);
      await container
          .read(daemonControllerProvider.notifier)
          .connect(host.profile(), guiTestTokens);
      await eventually(
        () => container.read(chatRuntimeProvider).connected,
        'ACP connected',
      );
      await shell.refresh();
      shell.openSessionById('parent');
      await runtime.ensureLoaded('parent');
      await eventually(
        () => container.read(shellTodoProvider).todo.agents.length == 2,
        'child sessions loaded',
      );
      final agents = container.read(shellTodoProvider).todo.agents;
      expect(agents.first.dot, ShellTodoDot.amber);
      expect(agents.first.session!.running, isTrue);
      expect(agents.last.session!.running, isFalse);
      expect(agents.first.prompt, contains('等待确认'));

      host.update('parent', {
        'sessionUpdate': 'plan_update',
        'plan': {
          'entries': [
            {'content': 'inspect', 'status': 'completed', 'priority': 'high'},
            {
              'content': 'implement',
              'status': 'in_progress',
              'priority': 'high',
            },
            {'content': 'obsolete', 'status': 'cancelled', 'priority': 'low'},
            {'content': 'verify', 'status': 'pending', 'priority': 'medium'},
          ],
        },
      });
      await eventually(
        () => container.read(shellTodoProvider).todo.steps.length == 4,
        'live plan rendered',
      );
      final plan = container.read(shellTodoProvider).todo;
      expect(plan.steps.map((step) => step.text), [
        'inspect',
        'implement',
        'obsolete',
        'verify',
      ]);
      expect(plan.current!.text, 'implement');
      expect(plan.left, 2);
      expect(plan.steps[2].state, ShellTodoStepState.cancelled);

      host.phases['child'] = 'idle';
      host.event(8);
      await eventually(
        () => container
            .read(shellTodoProvider)
            .todo
            .agents
            .every((agent) => agent.session!.running == false),
        'child completed',
      );
      expect(container.read(shellTodoProvider).todo.steps, hasLength(4));

      host.update('parent', {
        'sessionUpdate': 'plan_update',
        'plan': {'entries': <Object>[]},
      });
      await eventually(
        () => !container.read(shellTodoProvider).showPlan,
        'plan cleared',
      );
      expect(container.read(shellTodoProvider).showAgents, isTrue);

      shell.openSession(
        container.read(shellTodoProvider).todo.agents.first.session!,
      );
      await runtime.ensureLoaded('child');
      await eventually(
        () => container.read(activeAcpSessionProvider)?.sessionId == 'child',
        'child opened independently',
      );
      expect(
        container
            .read(activeAcpSessionProvider)!
            .messages['answer-child']!
            .text,
        'host history',
      );
      expect(container.read(shellTodoProvider).todo.steps, isEmpty);
      await eventually(
        () => container.read(shellTodoProvider).todo.agents.isEmpty,
        'child has no descendants',
      );
      expect(host.calls('session.cancel'), isEmpty);
    },
  );
}
