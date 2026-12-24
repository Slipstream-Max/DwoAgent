import 'package:dwo_desktop/features/board/state/board_rules_state.dart';
import 'package:dwo_desktop/features/channels/model/channel_models.dart';
import 'package:dwo_desktop/features/channels/state/channels_controller.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/state/settings_controller.dart';
import 'package:dwo_desktop/features/tasks/model/task_models.dart';
import 'package:dwo_desktop/features/tasks/model/task_schedule.dart';
import 'package:dwo_desktop/features/tasks/state/tasks_controller.dart';
import 'package:dwo_desktop/features/tools/model/tools_models.dart';
import 'package:dwo_desktop/features/tools/state/tools_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('model.available reasoning uses object ids and names', () {
    final container = ProviderContainer(
      overrides: [
        settingsControllerProvider.overrideWith(
          () => SettingsController(
            fixture: const SettingsSnapshot(
              defaultModel: 'fixture/model',
              defaultReasoning: 'medium',

            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    final controller = container.read(settingsControllerProvider.notifier);
    controller.availableModels = [
      {
        'id': 'fixture/model',
        'reasoning': [
          {'id': 'low', 'name': '低'},
          {'id': 'high', 'name': '高'},
        ],
      },
    ];
    expect(controller.reasoningChoices('fixture/model'), ['low', 'high']);
  });

  test(
    'task names are scoped by project and schedule payload keeps scope',
    () {
      final first = TaskJob(
        name: 'same',
        projectId: 'one',
        project: 'One',
        prompt: 'a',
        schedule: const TaskSchedule(cron: '0 9 * * *', timezone: 'UTC'),
        sessionMode: TaskSessionMode.newEveryTime,
        enabled: true,
      );
      final second = TaskJob(
        name: 'same',
        projectId: 'two',
        project: 'Two',
        prompt: 'b',
        schedule: const TaskSchedule(cron: '0 9 * * *', timezone: 'UTC'),
        sessionMode: TaskSessionMode.newEveryTime,
        enabled: true,
      );
      expect(first.key, isNot(second.key));
      expect(taskScope(first.projectId), {'projectId': 'one'});
      expect(taskScope(null), {'global': true});
    },
  );

  test('channel config wire is a complete backend config shape', () {
    const config = ChannelConfig(
      replayTurns: 3,
      tgProxy: 'http://proxy',
    );
    expect(config.toWire(ChannelKind.telegram), {
      'replayTurns': 3,
      'outputMode': 'last',
      'streaming': false,
      'tgProxy': 'http://proxy',
    });
    // 微信是 `replayTurns` + `outputMode` 两位（不含 streaming / enabled）。
    expect(
      const ChannelConfig(replayTurns: 5).toWire(ChannelKind.weixin),
      {'replayTurns': 5, 'outputMode': 'last'},
    );
  });

  test('disconnected controllers have empty remote state', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(container.read(toolsControllerProvider).skills, isEmpty);
    expect(container.read(tasksControllerProvider).jobs, isEmpty);
    expect(container.read(channelsControllerProvider).entries, isEmpty);
    expect(container.read(boardRulesProvider('project')), isEmpty);
  });

  test('fixture controllers opt in without daemon side effects', () {
    final fixture = ToolsState(
      skills: [
        const ToolsSkill(name: 'fixture', description: 'fixture', content: 'x'),
      ],
      query: '',
      selectedName: null,
    );
    final container = ProviderContainer(
      overrides: [
        toolsControllerProvider.overrideWith(
          () => ToolsController(fixture: fixture),
        ),
      ],
    );
    addTearDown(container.dispose);
    expect(
      container.read(toolsControllerProvider).skills.single.name,
      'fixture',
    );
    container.read(toolsControllerProvider.notifier).startEditing();
    expect(container.read(toolsControllerProvider).draft, isNull);
  });
}
