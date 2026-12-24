import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/daemon/daemon_settings.dart';
import 'package:dwo_desktop/features/channels/model/channel_models.dart';
import 'package:dwo_desktop/features/channels/state/channels_controller.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/state/settings_controller.dart';
import 'package:dwo_desktop/features/settings/state/websocket_tokens.dart';
import 'package:dwo_desktop/features/shell/state/model_directory.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_gui_host.dart'
    show FakeGuiHost, eventually, guiTestTokens;

void main() {
  test(
    'token reset events refresh the token on a surviving connection',
    () async {
      final host = FakeGuiHost();
      await host.start();
      host.settingsSnapshot = {
        'websocket': {'enabled': true, 'mode': 'local', 'port': 7878},
      };
      host.extraMethods.add('websocket.token.get');
      final container = ProviderContainer();
      final controller = container.read(daemonControllerProvider.notifier);
      addTearDown(() async {
        await controller.disconnect();
        container.dispose();
        await host.stop();
        expect(host.unexpected, isEmpty);
      });
      await controller.connect(host.profile(), guiTestTokens);
      await container.read(settingsControllerProvider.future);
      final subscription = container.listen(websocketTokenProvider, (_, _) {});
      addTearDown(subscription.close);
      expect(
        await container.read(websocketTokenProvider.future),
        host.websocketToken,
      );
      host.websocketToken = 'regenerated-test-token';
      host.event(
        8,
        name: 'websocket.changed',
        params: {'tokenReset': true},
      );
      await eventually(
        () =>
            container.read(websocketTokenProvider).asData?.value ==
            host.websocketToken,
        'token should refresh after another client resets it',
      );
      expect(host.calls('websocket.token.get'), hasLength(2));
    },
  );

  test(
    'domain reads are shared once per connection and domain events patch without rereads',
    () async {
      final host = FakeGuiHost();
      await host.start();
      final container = ProviderContainer();
      final controller = container.read(daemonControllerProvider.notifier);
      addTearDown(() async {
        await controller.disconnect();
        container.dispose();
        await host.stop();
        expect(host.unexpected, isEmpty);
      });
      host.settingsSnapshot = {
        'config': {
          'policyMode': 'confirm',
          'models': {
            'default': {'model': 'test/model', 'reasoning': 'low'},
            'subagent': null,
            'titleGenerationEnabled': true,
            'title': null,
            'summary': null,
          },
          'context': {
            'compactionTriggerRatio': 0.7,
            'backgroundCompaction': false,
            'backgroundCompactionLeadTokens': 20000,
          },
          'logging': {'level': 'info', 'retentionDays': 14},
        },
        'providers': <String, Object?>{},
        'families': <String, Object?>{},
        'builtinFamilies': <String, Object?>{},
        'customFamilies': <String>[],
        'customModels': <String, Object?>{},
        'prompts': {'System.md': 'Initial'},
        'channels': {
          'weixin': {
            'name': 'weixin',
            'connected': true,
            'enabled': false,
            'config': {'enabled': false, 'replayTurns': 3},
          },
        },
        'websocket': {'enabled': false, 'port': 7878, 'mode': 'local'},
        'availableModels': [
          {
            'id': 'test/model',
            'name': 'Test',
            'provider': 'test',
            'reasoning': <Object>[],
          },
        ],
      };
      host.extraMethods.add('config.set');
      host.heldMethods.add('config.get');
      await controller.connect(host.profile(), guiTestTokens);
      final settings = container.listen(settingsControllerProvider, (_, _) {});
      final models = container.listen(sessionModelDirectoryProvider, (_, _) {});
      final channels = container.listen(channelsControllerProvider, (_, _) {});
      addTearDown(settings.close);
      addTearDown(models.close);
      addTearDown(channels.close);
      await host.waitFor('config.get');
      host.event(
        11,
        name: 'prompt.changed',
        params: {
          'prompts': {'System.md': 'After bootstrap'},
        },
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      host.release('config.get');
      await container.read(settingsControllerProvider.future);
      await container.read(sessionModelDirectoryProvider.future);
      await eventually(
        () => container.read(channelsControllerProvider).entries.isNotEmpty,
        'channel bootstrap',
      );
      final initial = container.read(settingsControllerProvider).requireValue;
      expect(initial.policyMode, SettingsPolicyMode.confirm);
      expect(initial.systemPrompt, 'After bootstrap');
      expect(initial.wsPort, 7878);
      expect(host.calls('config.get'), hasLength(1));
      final inventory = initial.providers;
      final modelInventory = container
          .read(daemonSettingsProvider)
          .requireValue['availableModels'];
      final calls = host.requests.length;
      host.event(
        12,
        name: 'channel.changed',
        params: {
          'channel': 'weixin',
          'enabled': true,
          'config': {'enabled': true, 'replayTurns': 5},
        },
      );
      host.event(
        13,
        name: 'config.changed',
        params: {
          'models': {
            'default': {'model': 'test/model', 'reasoning': 'high'},
            'subagent': null,
            'titleGenerationEnabled': true,
            'title': null,
            'summary': null,
          },
        },
      );
      await eventually(
        () =>
            container
                .read(sessionModelDirectoryProvider)
                .asData
                ?.value
                .defaultReasoning ==
            'high',
        'default patch',
      );
      expect(
        container
            .read(channelsControllerProvider)
            .entries
            .firstWhere((e) => e.kind == ChannelKind.weixin)
            .config
            .replayTurns,
        5,
      );
      expect(
        identical(
          container.read(settingsControllerProvider).requireValue.providers,
          inventory,
        ),
        isTrue,
      );
      expect(
        identical(
          container
              .read(daemonSettingsProvider)
              .requireValue['availableModels'],
          modelInventory,
        ),
        isTrue,
      );
      expect(host.requests, hasLength(calls));

      host.event(
        14,
        name: 'model.changed',
        params: {
          'families': {
            'qwen': {
              'models': {
                'qwen-extra': {
                  'contextWindowTokens': 32000,
                  'maxOutputTokens': 4096,
                },
              },
            },
          },
          'customFamilies': ['qwen'],
          'customModels': {
            'qwen': ['qwen-extra'],
          },
        },
      );
      await eventually(
        () =>
            container
                .read(settingsControllerProvider)
                .asData
                ?.value
                .modelFamilies
                .where((family) => family.label == 'qwen')
                .firstOrNull
                ?.customModelIds
                .contains('qwen-extra') ==
            true,
        'catalog metadata patch',
      );
      expect(
        container.read(settingsControllerProvider).requireValue.customFamilies,
        ['qwen'],
      );
      expect(host.calls('config.get'), hasLength(1));

      // A rejected local edit must preserve newer values pushed while it waited.
      host.heldMethods.add('config.set');
      final saved = container
          .read(settingsControllerProvider.notifier)
          .setPolicyMode(SettingsPolicyMode.confirm);
      await host.waitFor('config.set');
      host.event(
        15,
        name: 'config.changed',
        params: {
          'policyMode': 'full_access',
          'logging': {'level': 'warn', 'retentionDays': 8},
        },
      );
      await eventually(
        () =>
            container.read(settingsControllerProvider).requireValue.logLevel ==
            'warn',
        'external settings while writing',
      );
      host.rejectedMethods.add('config.set');
      host.release('config.set');
      expect(await saved, isFalse);
      final after = container.read(settingsControllerProvider).requireValue;
      expect(after.policyMode, SettingsPolicyMode.fullAccess);
      expect(after.logRetentionDays, 8);
      expect(after.defaultReasoning, 'high');
      expect(host.calls('config.get'), hasLength(1));
    },
  );
}
