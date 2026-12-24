import 'dart:async';

import 'package:dwo_desktop/app_shell/toast.dart';
import 'package:dwo_desktop/daemon/daemon_connection.dart';
import 'package:dwo_desktop/features/notifications/dwo_notification_host.dart';
import 'package:dwo_desktop/features/notifications/model/notification_models.dart';
import 'package:dwo_desktop/features/notifications/notification_dispatch.dart';
import 'package:dwo_desktop/features/notifications/notification_presenter.dart';
import 'package:dwo_desktop/features/notifications/state/notification_prefs.dart';
import 'package:dwo_desktop/features/notifications/window_focus.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/tasks/model/task_models.dart';
import 'package:dwo_desktop/features/tasks/state/tasks_controller.dart';
import 'package:dwo_desktop/storage/dwo_storage.dart';
import 'package:dwo_desktop/storage/storage_providers.dart';
import 'package:dwo_rpc/dwo_rpc.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_gui_host.dart';

List<String> _mockMinimizedWindow(WidgetTester tester) {
  const window = MethodChannel('window_manager');
  final messenger = tester.binding.defaultBinaryMessenger;
  final calls = <String>[];
  messenger.setMockMethodCallHandler(window, (call) async {
    calls.add(call.method);
    return call.method == 'isMinimized' ? true : null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(window, null));
  return calls;
}

class _NotificationShell extends ShellController {
  _NotificationShell() : super(fixtureMode: true);

  String? opened;

  @override
  Future<bool> openSessionByIdAfterRefresh(String sessionId) async {
    opened = sessionId;
    return true;
  }
}

Map<String, Object?> _run(String id, String status) => {
  'name': '每日汇总',
  'runId': id,
  'scheduled': false,
  'status': status,
  'startedAt': '2026-12-18T01:00:00Z',
  if (status != 'skipped') 'sessionId': 's1',
  if (status != 'queued' && status != 'skipped') 'turnId': 'turn-$id',
  if (status == 'completed') 'response': '已生成汇总表',
  if (status == 'failed') 'error': 'HTTP 403: model access denied',
  if (status == 'skipped') 'finishReason': 'target_unavailable',
};

class _ScheduleHost extends FakeGuiHost {
  _ScheduleHost() {
    extraMethods.addAll({'schedule.list', 'schedule.run', 'schedule.run.list'});
  }

  final runs = <Map<String, Object?>>[];
  String initial = 'queued';
  bool completeBeforeReply = false;

  @override
  void respond(GuiHostRequest call) {
    switch (call.method) {
      case 'schedule.list':
        call.reply([
          {
            'entry': {
              'name': '每日汇总',
              'prompt': '生成汇总表',
              'status': 'active',
              'when': {'type': 'repeat'},
              'target': {'type': 'new'},
            },
          },
        ]);
      case 'schedule.run':
        if (initial == 'rejected') {
          call.reject(errorMessage: 'schedule not found');
          return;
        }
        final id = 'r${runs.length}';
        runs.add(_run(id, completeBeforeReply ? 'completed' : initial));
        call.reply(_run(id, initial));
      case 'schedule.run.list':
        call.reply({'runs': runs});
      default:
        super.respond(call);
    }
  }

  void updateRun(int index, String status) {
    runs[index] = _run('r$index', status);
    event(cursor + 1, name: 'schedule.run_recorded', params: runs[index]);
  }
}

void main() {
  group('立即运行 RPC 与执行历史', () {
    late _ScheduleHost host;
    late ProviderContainer container;
    late ProviderSubscription<TasksState> page;
    late TasksController tasks;
    late List<ManualRunResult> results;

    setUp(() async {
      host = _ScheduleHost();
      await host.start();
      container = ProviderContainer(retry: (_, _) => null);
      results = [];
      container.listen(manualRunResultsProvider, (_, next) {
        if (next != null) results.add(next);
      });
      await container
          .read(daemonControllerProvider.notifier)
          .connect(host.profile(), guiTestTokens);
      page = container.listen(tasksControllerProvider, (_, _) {});
      tasks = container.read(tasksControllerProvider.notifier);
      await eventually(() => page.read().jobs.isNotEmpty, '任务列表加载');
    });

    tearDown(() async {
      await container.read(daemonControllerProvider.notifier).disconnect();
      container.dispose();
      await host.stop();
    });

    test('切走任务页后按运行 ID 逐次通知，忽略历史、自动执行和重复事件', () async {
      expect(await tasks.runNow('每日汇总'), isTrue);
      expect(await tasks.runNow('每日汇总'), isTrue);
      page.close();
      host.runs.add({..._run('automatic', 'completed'), 'scheduled': true});
      host.runs.add(_run('other-client', 'failed'));
      host.updateRun(0, 'running');
      await eventually(
        () => container.read(tasksControllerProvider).runs.length == 4,
        '后台刷新',
      );
      expect(results, isEmpty);
      final tracker = container.read(manualRunResultsProvider.notifier);
      expect(tracker.coversTurn('turn-r0', 's1'), isTrue);
      expect(tracker.coversTurn('turn-unrelated', 's1'), isFalse);
      host.updateRun(1, 'failed');
      await eventually(() => results.length == 1, '失败提醒');
      expect(results.single.run?.runId, 'r1');
      expect(
        manualRunContent(results.single).body,
        'HTTP 403: model access denied',
      );
      host.updateRun(1, 'failed');
      host.updateRun(0, 'completed');
      await eventually(() => results.length == 2, '成功提醒');
      expect(results.last.run?.runId, 'r0');
      expect(manualRunContent(results.last).body, '已生成汇总表');
      await tasks.refresh();
      expect(results, hasLength(2));
    });

    test('任务在 RPC 回复前已完成也只提示一次', () async {
      host.completeBeforeReply = true;
      expect(await tasks.runNow('每日汇总'), isTrue);
      await tasks.refresh();
      expect(results.single.succeeded, isTrue);
    });

    test('切页后漏收任务事件，仍从轮询拿到结果', () async {
      expect(await tasks.runNow('每日汇总'), isTrue);
      page.close();
      host.runs[0] = _run('r0', 'completed');
      await eventually(() => results.isNotEmpty, '完成事件丢失后的历史轮询');
      expect(results.single.succeeded, isTrue);
    });

    test('无会话的目标失效与提交拒绝也有具体原因', () async {
      host.initial = 'skipped';
      expect(await tasks.runNow('每日汇总'), isTrue);
      expect(manualRunContent(results.single).body, contains('目标会话不可用'));
      host.initial = 'rejected';
      expect(await tasks.runNow('每日汇总'), isFalse);
      expect(results, hasLength(2));
      expect(manualRunContent(results.last).body, 'schedule not found');
    });

    test('切换主机后忽略旧主机的待完成任务', () async {
      expect(await tasks.runNow('每日汇总'), isTrue);
      final other = _ScheduleHost();
      await other.start();
      addTearDown(other.stop);
      other.runs.add(_run('r0', 'failed'));
      await container
          .read(daemonControllerProvider.notifier)
          .connect(other.profile('other'), guiTestTokens);
      await eventually(
        () => page.read().runs.single.status == TaskRunStatus.failed,
        '新主机历史',
      );
      expect(results, isEmpty);
    });
  });

  test('失败通知显示超时、认证错误及服务端原因，隐藏回显的凭据', () {
    String body(Map<String, Object?> overrides) {
      final run = TaskRun.fromWire({..._run('r0', 'failed'), ...overrides}, 0);
      return manualRunContent(ManualRunResult(run.job, run: run)).body;
    }

    expect(body({'finishReason': 'timeout', 'error': ''}), '任务执行超时');
    expect(body({'status': 'cancelled', 'error': null}), '本次执行已取消');
    final preview = body({
      'error':
          'model provider authentication failed (HTTP 403): '
          '{"error":{"message":"Access denied for sk-1234567890"}}',
    });
    expect(preview, '认证失败 (HTTP 403): Access denied for ***');
    expect(
      body({'error': 'HTTP 401 api_key=secret Bearer abcdef'}),
      'HTTP 401 api_key=*** Bearer ***',
    );
  });

  testWidgets('周期自动执行仅在实际开始时提醒，点击进入会话，结束沿用会话通知', (tester) async {
    _mockMinimizedWindow(tester);
    final events = StreamController<DwoEvent>();
    final sent = <LocalNotificationRequest>[];
    final shell = _NotificationShell();
    final container = ProviderContainer(
      overrides: [
        storageProvider.overrideWithValue(InMemoryStorage()),
        shellControllerProvider.overrideWith(() => shell),
        daemonEventsProvider.overrideWith((_) => events.stream),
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
    await container.read(notificationPrefsProvider.future);
    final prefs = container.read(notificationPrefsProvider.notifier);
    await prefs.setSound(false);
    const eventName = 'schedule.run_recorded';
    const start = {
      'runId': 'repeat-1',
      'name': '每日汇总',
      'sessionId': 'session-daily',
      'scheduled': true,
      'recurring': true,
      'status': 'running',
      'turnId': 'daily-1',
    };
    var seq = 0;
    Future<void> emit(Map<String, Object?> changes) async {
      events.add(
        DwoEvent.fromEnvelope({
          'jsonrpc': '2.0',
          'method': eventName,
          'params': {
            'seq': ++seq,
            'params': {...start, ...changes},
          },
        }),
      );
      await tester.pump();
    }

    events.add(
      DwoEvent.fromReplay({'seq': ++seq, 'event': eventName, 'params': start}),
    );
    await emit({'status': 'queued'});
    await emit({'scheduled': false});
    await emit({'recurring': false});
    await emit({'status': 'skipped'});
    expect(sent, isEmpty);

    await emit({});
    await emit({});
    expect(sent.single.title, '周期任务已启动 · 每日汇总');
    LocalNotificationPresenter.dispatchTap(sent.single.payload);
    await tester.pump();
    expect(shell.opened, 'session-daily');
    container.read(windowFocusProvider.notifier).set(false);
    await emit({'status': 'completed'});
    events.add(
      DwoEvent(
        seq: ++seq,
        name: 'session.notified',
        params: {
          'kind': 'completed',
          'sessionId': 'session-daily',
          'turnId': 'daily-1',
          'title': '每日汇总',
        },
      ),
    );
    await tester.pump();
    expect(sent, hasLength(2));
    expect(sent.last.title, '会话完成 · 每日汇总');

    await emit({'runId': 'repeat-2', 'turnId': 'daily-2'});
    expect(sent, hasLength(3));
    expect(sent.last.title, '周期任务已启动 · 每日汇总');
    await prefs.setCompleted(NotificationTrigger.never);
    await emit({'runId': 'repeat-3', 'turnId': 'daily-3'});
    expect(sent, hasLength(3));
    expect(container.read(toastProvider), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('前台成功和失败都发系统通知，合并同一回合，保留会话中其他回合的通知', (tester) async {
    final windowCalls = _mockMinimizedWindow(tester);
    final events = StreamController<DwoEvent>();
    final sent = <LocalNotificationRequest>[];
    final shell = _NotificationShell();
    var unavailable = false;
    final container = ProviderContainer(
      overrides: [
        storageProvider.overrideWithValue(InMemoryStorage()),
        shellControllerProvider.overrideWith(() => shell),
        daemonEventsProvider.overrideWith((_) => events.stream),
        notificationPresenterProvider.overrideWithValue(
          LocalNotificationPresenter(
            sender: (request) async {
              if (unavailable) {
                throw StateError('notification service unavailable');
              }
              sent.add(request);
            },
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
    await container.read(notificationPrefsProvider.future);
    final prefs = container.read(notificationPrefsProvider.notifier);
    await prefs.setSound(false);
    final submissions = container.read(manualRunSubmissionsProvider.notifier);
    submissions.accepted(TaskRun.fromWire(_run('ok', 'completed'), 0));
    submissions.accepted(TaskRun.fromWire(_run('bad', 'failed'), 0));
    await tester.pump();
    expect(sent, hasLength(2));
    expect(sent.first.title, '定时任务已完成 · 每日汇总');
    expect(sent.first.body, '已生成汇总表');
    expect(sent.first.payload, endsWith(':s1'));
    expect(sent.last.title, '定时任务执行失败 · 每日汇总');
    expect(sent.last.body, contains('403'));
    LocalNotificationPresenter.dispatchTap(sent.last.payload);
    await tester.pump();
    expect(windowCalls, containsAllInOrder(['restore', 'show', 'focus']));
    expect(shell.opened, 's1');
    await prefs.setCompleted(NotificationTrigger.always);
    for (final id in ['bad', 'other']) {
      events.add(
        DwoEvent(
          seq: 1,
          name: 'session.notified',
          params: {
            'kind': 'failed',
            'title': id,
            'sessionId': 's1',
            'turnId': 'turn-$id',
          },
        ),
      );
      await tester.pump();
    }
    expect(sent, hasLength(3));
    expect(sent.last.title, contains('other'));
    unavailable = true;
    submissions.accepted(TaskRun.fromWire(_run('down', 'failed'), 0));
    await tester.pump();
    expect(container.read(toastProvider)?.text, contains('403'));
    unavailable = false;
    await prefs.setCompleted(NotificationTrigger.never);
    submissions.accepted(TaskRun.fromWire(_run('skip', 'skipped'), 0));
    await tester.pump();
    expect(sent, hasLength(3));
    expect(container.read(toastProvider)?.text, contains('目标会话不可用'));
    container.read(toastProvider.notifier).hide();
    await tester.pumpWidget(const SizedBox());
  });
}
