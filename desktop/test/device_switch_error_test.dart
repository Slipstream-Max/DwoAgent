import 'package:dwo_desktop/app_shell/toast.dart';
import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/features/channels/state/channels_controller.dart';
import 'package:dwo_desktop/features/board/state/board_rules_state.dart';
import 'package:dwo_desktop/features/tools/state/tools_controller.dart';
import 'package:dwo_desktop/features/tasks/state/tasks_controller.dart';
import 'package:dwo_desktop/features/settings/state/management_state.dart';
import 'package:dwo_desktop/features/shell/state/chat_runtime.dart';
import 'package:dwo_desktop/features/shell/state/composer_state.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_gui_host.dart'
    show FakeGuiHost, GuiHostRequest, eventually, guiTestTokens;

class _SwitchHost extends FakeGuiHost {
  _SwitchHost({super.name}) {
    extraMethods.addAll({
      'skill.list',
      'schedule.list',
      'schedule.run.list',
      'project.rule.get',
    });
  }

  @override
  void respond(GuiHostRequest call) {
    if (rejectedMethods.contains(call.method)) {
      super.respond(call);
      return;
    }
    switch (call.method) {
      case 'skill.list':
        call.reply({'skills': <Object>[], 'disabled': <Object>[]});
      case 'schedule.list':
        call.reply(<Object>[]);
      case 'schedule.run.list':
        call.reply({'runs': <Object>[]});
      case 'project.rule.get':
        call.reply({'content': '$name rules'});
      default:
        super.respond(call);
    }
  }
}

void main() {
  late FakeGuiHost host;
  late FakeGuiHost other;
  late ProviderContainer container;
  late List<String> errors;

  setUp(() async {
    host = _SwitchHost()..addSession('s1');
    other = _SwitchHost(name: 'other');
    await host.start();
    await other.start();
    container = ProviderContainer(retry: (retryCount, error) => null);
    errors = [];
    container.listen(toastProvider, (_, next) {
      if (next?.isError == true) errors.add(next!.text);
    });
    await container
        .read(daemonControllerProvider.notifier)
        .connect(host.profile(), guiTestTokens);
  });

  tearDown(() async {
    await container.read(daemonControllerProvider.notifier).disconnect();
    container.dispose();
    await host.stop();
    await other.stop();
  });

  Future<void> switchHost() async {
    await container
        .read(daemonControllerProvider.notifier)
        .connect(other.profile(), guiTestTokens);
    await eventually(() => host.closedSockets.isNotEmpty, 'old socket closed');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }

  for (final scope in ['tools', 'tasks', 'rules:project']) {
    test('$scope still reports genuine errors on the active host', () async {
      final method = switch (scope) {
        'tools' => 'skill.list',
        'tasks' => 'schedule.list',
        _ => 'project.rule.get',
      };
      host.rejectedMethods.add(method);
      switch (scope) {
        case 'tools':
          container.listen(toolsControllerProvider, (_, _) {});
        case 'tasks':
          container.listen(tasksControllerProvider, (_, _) {});
        default:
          container.listen(boardRulesProvider('project'), (_, _) {});
      }
      await eventually(() => errors.isNotEmpty, '$scope error reported');
      expect(container.read(managementStatusProvider(scope)).error, isNotNull);
    });

    for (final paused in [false, true]) {
      test(
        '$scope refresh is isolated during host switch (paused=$paused)',
        () async {
          final subscription = switch (scope) {
            'tools' => container.listen(toolsControllerProvider, (_, _) {}),
            'tasks' => container.listen(tasksControllerProvider, (_, _) {}),
            _ => container.listen(boardRulesProvider('project'), (_, _) {}),
          };
          final method = switch (scope) {
            'tools' => 'skill.list',
            'tasks' => 'schedule.list',
            _ => 'project.rule.get',
          };
          await host.waitFor(method);
          await Future<void>.delayed(const Duration(milliseconds: 30));
          expect(errors, isEmpty);
          host.heldMethods.add(method);
          final pending = switch (scope) {
            'tools' =>
              container.read(toolsControllerProvider.notifier).refresh(),
            'tasks' =>
              container.read(tasksControllerProvider.notifier).refresh(),
            _ =>
              container.read(boardRulesProvider('project').notifier).refresh(),
          };
          await host.waitFor(method, count: 2);
          if (paused) subscription.pause();
          await switchHost();
          await pending;
          expect(errors, isEmpty);
          subscription.resume();
          await other.waitFor(method);
          await Future<void>.delayed(const Duration(milliseconds: 30));
          expect(errors, isEmpty);
          if (scope == 'rules:project') {
            expect(
              container.read(boardRulesProvider('project')),
              'other rules',
            );
          } else {
            expect(
              container.read(managementStatusProvider(scope)).error,
              isNull,
            );
            expect(
              container.read(managementStatusProvider(scope)).loading,
              isFalse,
            );
          }
        },
      );
    }
  }

  test('repeated switches isolate every mounted management page', () async {
    container.listen(toolsControllerProvider, (_, _) {});
    container.listen(tasksControllerProvider, (_, _) {});
    container.listen(channelsControllerProvider, (_, _) {});
    container.listen(boardRulesProvider('project'), (_, _) {});
    for (var i = 0; i < 8; i++) {
      final target = i.isEven ? other : host;
      await container
          .read(daemonControllerProvider.notifier)
          .connect(target.profile(), guiTestTokens);
      await eventually(
        () =>
            container.read(boardRulesProvider('project')) ==
            '${target.name} rules',
        'replacement rules loaded',
      );
      await eventually(
        () => ['tools', 'tasks', 'channels'].every((scope) {
          final status = container.read(managementStatusProvider(scope));
          return !status.loading && status.error == null;
        }),
        'replacement inventories loaded',
      );
      expect(errors, isEmpty);
    }
  });

  test(
    'parallel task reads settle together when switching mid-refresh',
    () async {
      container.listen(tasksControllerProvider, (_, _) {});
      await host.waitFor('schedule.run.list');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      host.heldMethods.addAll({'model.list.available', 'schedule.list'});
      final pending = container
          .read(tasksControllerProvider.notifier)
          .refresh();
      await host.waitFor('model.list.available', count: 2);
      await host.waitFor('schedule.list', count: 2);
      await switchHost();
      await pending;
      expect(errors, isEmpty);
    },
  );

  for (final paused in [false, true]) {
    test(
      'pending channel bootstrap ignores old host errors (paused=$paused)',
      () async {
        host.heldMethods.add('channel.list');
        final subscription = container.listen(
          channelsControllerProvider,
          (_, _) {},
        );
        await host.waitFor('channel.list');
        if (paused) subscription.pause();
        await switchHost();
        expect(errors, isEmpty);
        subscription.resume();
        await eventually(
          () => container.read(channelsControllerProvider).entries.isNotEmpty,
          'replacement channel settings loaded',
        );
        expect(other.calls('channel.list'), hasLength(1));
        expect(errors, isEmpty);
      },
    );
  }

  test(
    'channel bootstrap failures on the current host still report an error',
    () async {
      host.rejectedMethods.add('channel.list');
      container.listen(channelsControllerProvider, (_, _) {});
      await eventually(() => errors.isNotEmpty, 'current host error reported');
      expect(
        errors.every((error) => error.contains('Rejected by test host')),
        isTrue,
      );
    },
  );

  Future<void> openSession() async {
    container.listen(chatRuntimeProvider, (_, _) {});
    container.listen(composerProvider, (_, _) {});
    final shell = container.read(shellControllerProvider.notifier);
    await eventually(
      () => container.read(chatRuntimeProvider).connected,
      'chat ready',
    );
    await shell.refresh();
    shell.openSessionById('s1');
    await container.read(chatRuntimeProvider.notifier).ensureLoaded('s1');
  }

  test(
    'pending resume does not report a closed old host after switching',
    () async {
      await openSession();
      host.heldMethods.add('session.resume');
      final pending = container.read(chatRuntimeProvider.notifier).resume('s1');
      await host.waitFor('session.resume');
      await switchHost();
      await pending;
      expect(errors, isEmpty);
    },
  );

  test(
    'pending submission does not report a closed old host after switching',
    () async {
      await openSession();
      host.heldMethods.add('session.prompt');
      final composer = container.read(composerProvider.notifier);
      composer.setText('old host draft');
      final pending = composer.submit();
      await host.waitFor('session.prompt');
      await switchHost();
      await pending;
      expect(errors, isEmpty);
      expect(container.read(composerProvider).text, isEmpty);
    },
  );

  test('resume failures on the current host still report an error', () async {
    await openSession();
    host.rejectedMethods.add('session.resume');
    await container.read(chatRuntimeProvider.notifier).resume('s1');
    expect(errors, hasLength(1));
  });
}
