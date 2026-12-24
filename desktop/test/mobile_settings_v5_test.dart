import 'dart:async';

import 'package:dwo_desktop/app_shell/client_platform.dart';
import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/design/components/dwo_control.dart';
import 'package:dwo_desktop/design/components/dwo_switch.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/mobile/mobile_settings.dart';
import 'package:dwo_desktop/features/notifications/dwo_notification_host.dart';
import 'package:dwo_desktop/features/notifications/model/notification_models.dart';
import 'package:dwo_desktop/features/notifications/notification_presenter.dart';
import 'package:dwo_desktop/features/notifications/state/notification_prefs.dart';
import 'package:dwo_desktop/features/settings/model/settings_models.dart';
import 'package:dwo_desktop/features/settings/state/settings_controller.dart';
import 'package:dwo_desktop/features/settings/state/usage_controller.dart';
import 'package:dwo_desktop/features/speech/local_speech.dart';
import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart';

import 'support/fake_speech.dart';
import 'support/management_fixtures.dart';

class _DelayedPrefs extends NotificationPrefsController {
  _DelayedPrefs(this.ready);

  final Completer<NotificationPreferences> ready;

  @override
  Future<NotificationPreferences> build() => ready.future;
}

Future<ProviderContainer> _phone(
  WidgetTester tester, {
  Brightness brightness = Brightness.light,
  UsageRpcCaller? usage,
  AndroidNotificationAccess? access,
  bool supportsProgress = false,
}) async {
  tester.view.physicalSize = const Size(320, 640);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  managementCommandCalls.clear();
  final container = ProviderContainer(
    overrides: [
      localSpeechProvider.overrideWithValue(FakeSpeech(installed: false)),
      ...managementGuiFixtures(
        settings: () => SettingsController(
          fixture: const SettingsSnapshot(
            defaultModel: 'sample/model',
            defaultReasoning: 'high',
            providers: [
              ProviderEntry(
                id: 'sample',
                label: 'Sample',
                baseUrl: 'https://example.org',
                modelCount: 1,
                models: [
                  ModelEntry(
                    label: 'Test model',
                    requestId: 'model',
                    context: '128000',
                    maxOutput: '8192',
                  ),
                ],
              ),
            ],
          ),
          availableModelsFixture: const [
            {
              'id': 'sample/model',
              'name': 'Test model',
              'provider': 'sample',
              'reasoning': [
                {'id': 'off'},
                {'id': 'high'},
                {'id': 'max'},
              ],
            },
          ],
        ),
      ),
      mobileClientProvider.overrideWithValue(true),
      if (usage != null) usageRpcCallerProvider.overrideWithValue(usage),
      if (access != null)
        androidNotificationAccessProvider.overrideWithValue(access),
      if (supportsProgress)
        inboxLiveUpdatesProvider.overrideWith((ref) {
          final service = InboxLiveUpdates();
          ref.onDispose(service.revision.dispose);
          return service;
        }),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: dwoMaterialTheme(brightness, touch: true),
        home: const MobileSettings(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

void main() {
  testWidgets('phone speech settings are local and use multiple-file import', (
    tester,
  ) async {
    await _phone(tester);
    await _tap(tester, find.byKey(const ValueKey('mobile-settings-speech')));
    expect(find.text('X-ASR 480 ms'), findsOneWidget);
    expect(find.text('选择四个文件'), findsOneWidget);
    expect(find.text('选择文件夹'), findsNothing);
    expect(find.text('当前电脑'), findsNothing);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('mobile-settings-speech')),
      findsOneWidget,
    );
  });

  testWidgets(
    'phone General sits between the shortcut row and computer settings',
    (tester) async {
      final container = await _phone(tester);
      final general = find.byKey(const ValueKey('mobile-settings-general'));
      final device = find.byKey(
        const ValueKey('mobile-settings-current-device'),
      );
      for (final title in ['定制', '频道', '规划任务']) {
        final shortcut = tester.getCenter(find.text(title)).dy;
        expect(shortcut, greaterThan(tester.getBottomLeft(device).dy));
        expect(shortcut, lessThan(tester.getTopLeft(general).dy));
      }
      expect(
        tester.getBottomLeft(general).dy,
        lessThan(tester.getTopLeft(find.text('当前电脑')).dy),
      );
      expect(
        tester.getBottomLeft(find.text('当前电脑')).dy,
        lessThan(tester.getTopLeft(find.text('默认模型')).dy),
      );
      expect(find.text('通知'), findsNothing);
      expect(find.byType(DwoStepper), findsNothing);
      await _tap(tester, general);
      expect(find.text('当前电脑'), findsNothing);
      final about = find.text('关于 DwoAgent');
      for (final label in ['外观', '通知', '语言', '界面字号', '聊天字号']) {
        expect(
          tester.getCenter(find.text(label)).dy,
          lessThan(tester.getCenter(about).dy),
        );
      }
      expect(find.byType(DwoStepper), findsNWidgets(2));
      SettingsSnapshot snapshot() =>
          container.read(settingsControllerProvider).requireValue;
      final initial = snapshot();
      await _tap(
        tester,
        find.descendant(
          of: find.byType(DwoStepper).first,
          matching: find.byIcon(FLucideIcons.plus),
        ),
      );
      expect(snapshot().uiFontSize, initial.uiFontSize + 1);
      expect(snapshot().chatFontSize, initial.chatFontSize);
      await _tap(
        tester,
        find.descendant(
          of: find.byType(DwoStepper).last,
          matching: find.byIcon(FLucideIcons.minus),
        ),
      );
      expect(snapshot().chatFontSize, initial.chatFontSize - 1);
      await _tap(tester, find.text('恢复默认字号'));
      expect(snapshot().isDefaultFontSizes, isTrue);
      expect(managementCommandCalls, isEmpty);
    },
  );

  testWidgets('the first session notification waits for saved preferences', (
    tester,
  ) async {
    final events = StreamController<DwoEvent>();
    final sent = <LocalNotificationRequest>[];
    final ready = Completer<NotificationPreferences>();
    final container = ProviderContainer(
      overrides: [
        daemonEventsProvider.overrideWith((_) => events.stream),
        notificationPrefsProvider.overrideWith(() => _DelayedPrefs(ready)),
        notificationPresenterProvider.overrideWithValue(
          LocalNotificationPresenter(
            sender: (request) async => sent.add(request),
          ),
        ),
      ],
    );
    addTearDown(events.close);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const DwoNotificationHost(child: SizedBox()),
      ),
    );
    events.add(
      DwoEvent(
        seq: 1,
        name: 'session.notified',
        params: {
          'kind': 'permission',
          'title': 'First event',
          'sessionId': 'first-mobile-event',
        },
      ),
    );
    await tester.pump();
    expect(sent, isEmpty);
    ready.complete(
      const NotificationPreferences(
        permission: NotificationTrigger.always,
        sound: false,
      ),
    );
    await tester.pump();
    expect(sent.single.payload, endsWith(':first-mobile-event'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'Android permission is requested on explicit opt-in and denial leaves preferences untouched',
    (tester) async {
      var requests = 0;
      var granted = false;
      final container = await _phone(
        tester,
        access: (
          check: () async => granted,
          request: () async {
            requests++;
            return granted = requests > 1;
          },
        ),
      );
      await container
          .read(notificationPrefsProvider.notifier)
          .setQuestionnaire(NotificationTrigger.never);
      await _tap(tester, find.byKey(const ValueKey('mobile-settings-general')));
      await _tap(
        tester,
        find.byKey(const ValueKey('mobile-settings-notifications')),
      );
      final authorize = find.byKey(
        const ValueKey('mobile-notifications-enabled'),
      );
      expect(requests, 0);
      expect(authorize, findsOneWidget);
      await _tap(tester, authorize);
      expect(requests, 1);
      expect(authorize, findsOneWidget);
      expect(find.textContaining('请在系统设置中允许'), findsOneWidget);
      expect(
        container.read(notificationPrefsProvider).requireValue.permission,
        NotificationTrigger.unfocused,
      );
      await _tap(tester, authorize);
      expect(requests, 2);
      expect(authorize, findsNothing);
      expect(
        container.read(notificationPrefsProvider).requireValue.questionnaire,
        NotificationTrigger.never,
      );
      granted = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(authorize, findsOneWidget);
      expect(requests, 2);
    },
  );

  testWidgets(
    'phone separates policy from four independent model assignments',
    (tester) async {
      final container = await _phone(tester);
      await _tap(tester, find.byKey(const ValueKey('mobile-settings-policy')));
      await _tap(tester, find.text('全权'));
      expect(managementCommandCalls.last.params, {'policyMode': 'full_access'});
      await _tap(
        tester,
        find.byKey(const ValueKey('mobile-settings-defaults')),
      );
      for (final id in ['default', 'subagent', 'title', 'prediction']) {
        expect(find.byKey(ValueKey('mobile-model-$id')), findsOneWidget);
      }
      expect(find.text('默认模型'), findsOneWidget);
      expect(find.text('主会话'), findsOneWidget);
      expect(find.text('压缩触发比例'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('background-compaction')),
        findsOneWidget,
      );
      final done = find.byKey(const ValueKey('mobile-model-apply'));
      await _tap(tester, find.byKey(const ValueKey('mobile-model-default')));
      expect(find.text('推理强度'), findsOneWidget);
      await _tap(tester, find.text('Max'));
      expect(
        container
            .read(settingsControllerProvider)
            .requireValue
            .defaultReasoning,
        'high',
      );
      await _tap(tester, done);
      expect(
        container
            .read(settingsControllerProvider)
            .requireValue
            .defaultReasoning,
        'max',
      );
      expect(managementCommandCalls.last.params, {
        'models': {
          'default': {'model': 'sample/model', 'reasoning': 'max'},
        },
      });
      await _tap(tester, find.byKey(const ValueKey('mobile-model-title')));
      await _tap(tester, find.text('无（截取前 10 字）'));
      await _tap(tester, done);
      final saved = container.read(settingsControllerProvider).requireValue;
      expect(saved.titleGenerationEnabled, isFalse);
      expect(saved.defaultModel, 'sample/model');
      expect(saved.policyMode, SettingsPolicyMode.fullAccess);
      await _tap(tester, find.byKey(const ValueKey('mobile-model-prediction')));
      await _tap(tester, find.text('跟随会话').last);
      await _tap(tester, done);
      final changed = container.read(settingsControllerProvider).requireValue;
      expect(changed.inputPredictionEnabled, isTrue);
      expect(changed.inputPredictionModel, isEmpty);
      expect(changed.titleGenerationEnabled, isFalse);
      await _tap(tester, find.byKey(const ValueKey('mobile-model-subagent')));
      await _tap(tester, find.text('Test model').last);
      await _tap(tester, find.text('Max').last);
      await _tap(tester, done);
      expect(
        container.read(settingsControllerProvider).requireValue.subagentModel,
        'sample/model',
      );
      expect(
        container
            .read(settingsControllerProvider)
            .requireValue
            .subagentReasoning,
        'max',
      );
    },
  );

  testWidgets('phone notification triggers and channel push stay independent', (
    tester,
  ) async {
    final container = await _phone(
      tester,
      brightness: Brightness.dark,
      supportsProgress: true,
    );
    await _tap(tester, find.byKey(const ValueKey('mobile-settings-general')));
    await _tap(
      tester,
      find.byKey(const ValueKey('mobile-settings-notifications')),
    );
    await _tap(tester, find.text('等待批准'));
    await _tap(tester, find.text('始终'));
    await _tap(tester, find.text('自动化启动'));
    await _tap(tester, find.text('从不'));
    final prefs = container.read(notificationPrefsProvider).requireValue;
    expect(prefs.permission, NotificationTrigger.always);
    expect(prefs.questionnaire, NotificationTrigger.unfocused);
    expect(prefs.completed, NotificationTrigger.unfocused);
    expect(prefs.automation, NotificationTrigger.never);
    final progress = find.byKey(const ValueKey('mobile-live-updates-enabled'));
    expect(tester.widget<DwoSwitch>(progress).value, isTrue);
    await _tap(tester, progress);
    expect(tester.widget<DwoSwitch>(progress).value, isFalse);
    expect(find.text('等待批准'), findsOneWidget);
    expect(find.text('等待回答'), findsOneWidget);
    expect(find.text('会话完成'), findsOneWidget);
    expect(find.text('自动化启动'), findsOneWidget);
    expect(find.text('接收提醒的账号'), findsOneWidget);
    await _tap(tester, progress);
    expect(
      container.read(notificationPrefsProvider).requireValue.permission,
      NotificationTrigger.always,
    );
    await _tap(tester, find.text('接收提醒的账号'));
    expect(find.text('管理频道'), findsOneWidget);
  });

  testWidgets('compact phone can browse provider settings', (tester) async {
    await _phone(tester);
    await _tap(tester, find.byKey(const ValueKey('mobile-settings-catalog')));
    expect(find.text('供应商与模型'), findsOneWidget);
    expect(find.text('供应商'), findsOneWidget);
    expect(find.text('模型家族'), findsOneWidget);
    expect(find.byKey(const ValueKey('providers-search')), findsOneWidget);
    expect(find.text('Sample'), findsOneWidget);
    await _tap(tester, find.text('Sample'));
    expect(find.text('Test model'), findsOneWidget);
    expect(find.text('添加模型'), findsOneWidget);
    await _tap(
      tester,
      find.byKey(const ValueKey('mobile-provider-toggle-sample')),
    );
    expect(managementCommandCalls.last.method, 'provider.set');
    expect(managementCommandCalls.last.params, {
      'id': 'sample',
      'enabled': false,
    });
    await tester.tap(find.byTooltip('编辑供应商'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('provider-enabled-switch')),
      findsOneWidget,
    );
    await _tap(
      tester,
      find.byKey(const ValueKey('provider-server-features-toggle')),
    );
    expect(find.text('缓存提示键'), findsOneWidget);
  });

  testWidgets('usage page uses host date for both periods', (tester) async {
    final queries = <Map<String, Object?>>[];
    await _phone(
      tester,
      usage: (method, [params = const {}]) async {
        if (method == 'usage.period.get') queries.add(params);
        final days = params['days'] as int? ?? 30;
        return {
          'fromDate': '2026-11-${(31 - days).toString().padLeft(2, '0')}',
          'toDate': '2026-11-30',
          'totals': {'totalTokens': days * 100, 'requestCount': days},
          'daily': [
            for (var day = 31 - days; day <= 30; day++)
              {
                'date': '2026-11-${day.toString().padLeft(2, '0')}',
                'totalTokens': day * 10,
              },
          ],
        };
      },
    );
    await _tap(tester, find.byKey(const ValueKey('mobile-settings-usage')));
    expect(find.text('模型用量'), findsOneWidget);
    expect(find.text('模型 Token 用量趋势'), findsOneWidget);
    expect(queries.last, {'days': 30, 'endDate': '2026-11-30'});
    await _tap(tester, find.text('7 天'));
    expect(queries.last, {'days': 7, 'endDate': '2026-11-30'});
    expect(find.text('11月24日 – 11月30日'), findsOneWidget);
  });

  testWidgets('shortcuts open mobile skills, channels and scheduled tasks', (
    tester,
  ) async {
    await _phone(tester);
    for (final title in ['定制', '频道', '规划任务']) {
      await _tap(tester, find.text(title));
      expect(find.text(title), findsOneWidget);
      await _tap(tester, find.byTooltip('返回'));
    }
  });
}
