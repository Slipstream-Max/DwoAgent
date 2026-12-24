import 'package:dwo_desktop/design/components/dwo_popup.dart';
import 'package:dwo_desktop/design/components/dwo_switch.dart';
import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/features/channels/model/channel_models.dart';
import 'package:dwo_desktop/features/channels/state/channels_controller.dart';
import 'package:dwo_desktop/features/notifications/model/notification_models.dart';
import 'package:dwo_desktop/features/notifications/notification_dispatch.dart';
import 'package:dwo_desktop/features/notifications/notification_presenter.dart';
import 'package:dwo_desktop/features/notifications/state/notification_prefs.dart';
import 'package:dwo_desktop/features/settings/state/management_state.dart';
import 'package:dwo_desktop/features/settings/widget/settings_channel_push.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:dwo_desktop/storage/storage_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('通知偏好默认未聚焦，改完写回本地存储', () async {
    final storage = InMemoryStorage();
    final container = ProviderContainer(
      overrides: [storageProvider.overrideWithValue(storage)],
    );
    addTearDown(container.dispose);

    final defaults = await container.read(notificationPrefsProvider.future);
    expect(defaults.completed, NotificationTrigger.unfocused);
    expect(defaults.permission, NotificationTrigger.unfocused);
    expect(defaults.questionnaire, NotificationTrigger.unfocused);
    expect(defaults.sound, isTrue);

    final controller = container.read(notificationPrefsProvider.notifier);
    await controller.setCompleted(NotificationTrigger.always);
    await controller.setQuestionnaire(NotificationTrigger.never);
    await controller.setSound(false);

    final saved = await container
        .read(settingsRepositoryProvider)
        .readNotificationSettings();
    expect(saved['completed'], 'always');
    expect(saved['permission'], 'unfocused');
    expect(saved['questionnaire'], 'never');
    expect(saved['sound'], false);
  });

  test('旧版声音偏好按开关兼容', () {
    expect(NotificationPreferences.fromJson({'sound': 'alert'}).sound, isTrue);
    expect(NotificationPreferences.fromJson({'sound': 'off'}).sound, isFalse);
    expect(NotificationPreferences.fromJson({}).sound, isTrue);
  });

  testWidgets('频道 popup 按账号开关，全部开启一次改完', (tester) async {
    final state = ChannelsState(
      entries: [
        ChannelEntry(
          kind: ChannelKind.weixin,
          connected: true,
          accounts: const [
            ChannelAccount(id: 'a', userId: 'wx-a', displayName: '工作微信'),
            ChannelAccount(id: 'b', userId: 'wx-b'),
          ],
        ),
        ChannelEntry(
          kind: ChannelKind.telegram,
          connected: true,
          accounts: const [
            ChannelAccount(id: 'c', userId: 'tg-c', displayName: 'main_bot'),
          ],
        ),
      ],
    );
    final container = ProviderContainer(
      overrides: [
        channelsControllerProvider.overrideWith(
          () => ChannelsController(fixture: state),
        ),
        managementFixtureProvider.overrideWithValue(
          ManagementFixture(
            methods: const {'channel.account.set'},
            execute: (method, params) async => true,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const Scaffold(body: Center(child: SettingsChannelPushMenu())),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('未开启'), findsOneWidget);
    await tester.tap(find.byType(SettingsChannelPushMenu));
    await tester.pumpAndSettle();

    expect(find.byType(DwoPopupPanel), findsOneWidget);
    expect(find.text('工作微信'), findsOneWidget);
    expect(find.text('main_bot'), findsOneWidget);
    expect(find.text('全部开启'), findsOneWidget);

    await tester.tap(find.byType(DwoSwitch).first);
    await tester.pumpAndSettle();
    expect(find.text('1 个账号开启'), findsOneWidget);

    await tester.tap(find.text('全部开启'));
    await tester.pumpAndSettle();
    expect(find.text('3 个账号开启'), findsOneWidget);
    expect(find.text('全部关闭'), findsOneWidget);
  });

  group('系统通知分发', () {
    // 事件时间戳 = 2023-11-14T22:13:20Z；默认 now 比它晚 1 秒，不算重放。
    const at = 1700000000000;
    final now = DateTime.fromMillisecondsSinceEpoch(at + 1000);
    const event = <String, Object?>{
      'kind': 'completed',
      'sessionId': 's-1',
      'title': '重构侧栏',
      'detail': '  3 处改动  ',
      'at': at,
    };

    NotificationDispatcher dispatcher({
      required NotificationPresenter presenter,
      NotificationPreferences preferences = const NotificationPreferences(),
      bool windowFocused = false,
      NotificationDedupe? dedupe,
      List<bool>? sounds,
      List<String>? opened,
      bool soundFails = false,
    }) => NotificationDispatcher(
      presenter: presenter,
      preferences: preferences,
      windowFocused: windowFocused,
      dedupe: dedupe ?? NotificationDedupe(),
      clock: () => now,
      playSound: (enabled) async {
        if (soundFails) throw StateError('no audio device');
        sounds?.add(enabled);
      },
      openSession: (sessionId) => opened?.add(sessionId),
    );

    test('标题拼类型前缀，正文去掉空白，按开关播提示音', () async {
      final presenter = _RecordingPresenter();
      final sounds = <bool>[];
      final outcome = await dispatcher(presenter: presenter, sounds: sounds)
          .dispatch(event);

      expect(outcome, NotificationOutcome.shown);
      expect(presenter.shown.single.title, '会话完成 · 重构侧栏');
      expect(presenter.shown.single.body, '3 处改动');
      expect(sounds, [true]);
    });

    test('未知类型不弹', () async {
      final presenter = _RecordingPresenter();
      final outcome = await dispatcher(presenter: presenter).dispatch({
        ...event,
        'kind': 'heartbeat',
      });

      expect(outcome, NotificationOutcome.ignoredKind);
      expect(presenter.shown, isEmpty);
    });

    test('关闭档不弹', () async {
      final presenter = _RecordingPresenter();
      final outcome = await dispatcher(
        presenter: presenter,
        preferences: const NotificationPreferences(
          completed: NotificationTrigger.never,
        ),
      ).dispatch(event);

      expect(outcome, NotificationOutcome.muted);
      expect(presenter.shown, isEmpty);
    });

    test('未聚焦档在窗口聚焦时不弹，失焦时弹', () async {
      final focused = _RecordingPresenter();
      expect(
        await dispatcher(presenter: focused, windowFocused: true)
            .dispatch(event),
        NotificationOutcome.suppressedByFocus,
      );
      expect(focused.shown, isEmpty);

      final blurred = _RecordingPresenter();
      expect(
        await dispatcher(presenter: blurred).dispatch(event),
        NotificationOutcome.shown,
      );
      expect(blurred.shown, hasLength(1));
    });

    test('一直档即使窗口聚焦也弹', () async {
      final presenter = _RecordingPresenter();
      final outcome = await dispatcher(
        presenter: presenter,
        windowFocused: true,
        preferences: const NotificationPreferences(
          completed: NotificationTrigger.always,
        ),
      ).dispatch(event);

      expect(outcome, NotificationOutcome.shown);
      expect(presenter.shown, hasLength(1));
    });

    test('超过两分钟的重放事件不弹', () async {
      final presenter = _RecordingPresenter();
      final stale = await NotificationDispatcher(
        presenter: presenter,
        preferences: const NotificationPreferences(),
        windowFocused: false,
        playSound: (_) async {},
        openSession: (_) {},
        clock: () => DateTime.fromMillisecondsSinceEpoch(
          at + notificationReplayWindow.inMilliseconds + 1000,
        ),
      ).dispatch(event);

      expect(stale, NotificationOutcome.stale);
      expect(presenter.shown, isEmpty);
    });

    test('同一事件重放只弹一次', () async {
      final presenter = _RecordingPresenter();
      final dedupe = NotificationDedupe();
      final run = dispatcher(presenter: presenter, dedupe: dedupe);

      expect(await run.dispatch(event), NotificationOutcome.shown);
      expect(await run.dispatch(event), NotificationOutcome.duplicate);
      expect(presenter.shown, hasLength(1));

      // 时间戳不同就是另一条事件。
      expect(
        await run.dispatch({...event, 'at': at + 1}),
        NotificationOutcome.shown,
      );
      expect(presenter.shown, hasLength(2));
    });

    test('去重表最多记 200 条', () {
      final dedupe = NotificationDedupe();
      for (var i = 0; i < notificationDedupeCapacity; i++) {
        expect(dedupe.admit('k$i'), isTrue);
      }
      expect(dedupe.length, notificationDedupeCapacity);
      // 表里已有的不会再进。
      expect(dedupe.admit('k199'), isFalse);

      // 第 201 条挤掉最早的 k0。
      expect(dedupe.admit('overflow'), isTrue);
      expect(dedupe.length, notificationDedupeCapacity);

      // k0 已被挤掉，可以重新进来；它又把 k1 挤掉。
      expect(dedupe.admit('k0'), isTrue);
      expect(dedupe.admit('k1'), isTrue);
      expect(dedupe.admit('k1'), isFalse);
    });

    test('没有会话 id 不弹', () async {
      final presenter = _RecordingPresenter();
      final outcome = await dispatcher(presenter: presenter).dispatch({
        ...event,
        'sessionId': '',
      });

      expect(outcome, NotificationOutcome.invalid);
      expect(presenter.shown, isEmpty);
    });

    test('平台没有通知板时只响提示音', () async {
      final presenter = _RecordingPresenter(supported: false);
      final sounds = <bool>[];
      final outcome = await dispatcher(presenter: presenter, sounds: sounds)
          .dispatch(event);

      expect(outcome, NotificationOutcome.unsupported);
      expect(presenter.shown, isEmpty);
      expect(sounds, [true]);
    });

    test('提示音失败不影响通知', () async {
      final presenter = _RecordingPresenter();
      final outcome = await dispatcher(
        presenter: presenter,
        soundFails: true,
      ).dispatch(event);

      expect(outcome, NotificationOutcome.shown);
      expect(presenter.shown, hasLength(1));
    });

    test('通知发送失败只返回 failed，不向外抛', () async {
      final presenter = _RecordingPresenter(failure: StateError('no daemon'));
      final outcome = await dispatcher(presenter: presenter).dispatch(event);

      expect(outcome, NotificationOutcome.failed);
    });

    test('点击通知回到对应会话', () async {
      final presenter = _RecordingPresenter();
      final opened = <String>[];
      await dispatcher(presenter: presenter, opened: opened).dispatch(event);

      presenter.taps['s-1']!();
      expect(opened, ['s-1']);
    });

    test('系统通知一律 silent，点击转回 onTap', () async {
      LocalNotificationRequest? captured;
      var taps = 0;
      final presenter = LocalNotificationPresenter(
        sender: (request) async => captured = request,
      );
      await presenter.show(
        const NotificationContent(title: '会话完成 · t', body: 'b'),
        sessionId: 's-9',
        onTap: () => taps++,
      );

      expect(captured, isNotNull);
      expect(captured!.title, '会话完成 · t');
      expect(captured!.body, 'b');
      expect(captured!.details.windows?.audio?.isSilent, isTrue);
      expect(captured!.details.macOS?.presentSound, isFalse);
      expect(captured!.details.iOS?.presentSound, isFalse);
      expect(captured!.details.linux?.suppressSound, isTrue);
      expect(captured!.details.android?.playSound, isFalse);

      LocalNotificationPresenter.dispatchTap(captured!.payload);
      expect(taps, 1);
    });
  });
}

/// 记录调用、可注入失败的 `NotificationPresenter`。
class _RecordingPresenter implements NotificationPresenter {
  _RecordingPresenter({this.supported = true, this.failure});

  @override
  final bool supported;

  /// 非空时 `show` 直接抛错，模拟「平台插件不可用」。
  final Object? failure;

  final List<NotificationContent> shown = <NotificationContent>[];
  final Map<String, VoidCallback> taps = <String, VoidCallback>{};

  @override
  Future<void> show(
    NotificationContent content, {
    required String sessionId,
    required VoidCallback onTap,
  }) async {
    final error = failure;
    if (error != null) throw error;
    shown.add(content);
    taps[sessionId] = onTap;
  }
}
