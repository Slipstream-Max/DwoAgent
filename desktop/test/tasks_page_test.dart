import 'package:dwo_desktop/design/dwo_theme.dart';
import 'package:dwo_desktop/design/tokens/dwo_metrics.dart';
import 'package:dwo_desktop/design/components/dwo_control.dart';
import 'package:dwo_desktop/design/components/dwo_popup.dart';
import 'package:dwo_desktop/features/shell/page/shell_page.dart';
import 'package:dwo_desktop/features/shell/model/shell_models.dart';
import 'package:dwo_desktop/features/shell/state/shell_controller.dart';
import 'package:dwo_desktop/features/shell/widget/shell_sidebar.dart';
import 'package:dwo_desktop/features/tasks/model/task_models.dart';
import 'package:dwo_desktop/features/tasks/model/task_schedule.dart';
import 'package:dwo_desktop/features/tasks/dialog/task_dialog.dart';
import 'package:dwo_desktop/features/tasks/page/tasks_page.dart';
import 'package:dwo_desktop/features/tasks/state/tasks_controller.dart';
import 'package:dwo_desktop/features/tasks/widget/task_editor_widgets.dart';
import 'package:dwo_desktop/features/tasks/widget/task_timeline.dart';
import 'package:dwo_desktop/features/tasks/widget/task_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'support/dwo_fonts.dart';
import 'support/management_fixtures.dart';
import 'support/shell_fixtures.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await loadDwoFonts();
  });

  late ProviderContainer container;
  addTearDownContainer() => addTearDown(container.dispose);

  Future<void> pumpShell(
    WidgetTester tester, {
    List<Override>? overrides,
  }) async {
    container = ProviderContainer(
      overrides: overrides ?? managementGuiFixtureOverrides,
    );
    addTearDownContainer();

    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = DwoMetrics.shellSize * 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dwoMaterialTheme(Brightness.dark),
          home: const ShellPage(),
          builder: (context, child) => Material(type: MaterialType.transparency, child: child),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder navTasks() => find.descendant(
    of: find.byType(ShellSidebar),
    matching: find.text('规划任务'),
  );

  Future<void> openTasks(WidgetTester tester) async {
    await tester.tap(navTasks());
    await tester.pumpAndSettle();
  }

  TasksState state() => container.read(tasksControllerProvider);

  testWidgets('任务页：侧栏点进来按项目分组，页签报 4 / 3 / 1', (tester) async {
    await pumpShell(tester);
    expect(container.read(tasksControllerProvider.exists), isFalse);
    await openTasks(tester);
    expect(container.read(tasksControllerProvider.exists), isTrue);

    expect(find.byType(TasksPage), findsOneWidget);
    for (final job in taskJobsMock) {
      expect(find.text(job.name), findsWidgets);
      expect(find.text(job.project), findsWidgets);
    }
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('task-tab-all')),
        matching: find.text('4'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('task-tab-enabled')),
        matching: find.text('3'),
      ),
      findsOneWidget,
    );
    expect(state().countOf(TaskTab.paused), 1);

    // 下次运行那句跟着 cron + 快照时刻算（`明天 09:00`）。
    expect(state().jobNamed('每日站会摘要')!.nextRunAt, DateTime(2026, 9, 11, 9));
    // 周报那条是 `每周五 18:00`，而快照那一刻是周四 —— 最近一次正好是明天。
    expect(state().jobNamed('周报生成')!.nextRunAt, DateTime(2026, 9, 11, 18));
  });

  /// 停用的任务后端不给 `next_run_at`，卡片上那行就没有 —— 稿子里那张暂停的
  /// 卡片也没有。
  testWidgets('任务页：关掉一条之后就没有「下次运行」那行了', (tester) async {
    await pumpShell(tester);
    await openTasks(tester);

    // 直接按状态改（等同于点了那张卡脚上的开关）。
    container
        .read(tasksControllerProvider.notifier)
        .setEnabled('每日站会摘要', false);
    await tester.pumpAndSettle();

    expect(find.text('下次运行 明天 09:00'), findsNothing);
    expect(state().jobNamed('每日站会摘要')!.nextRunAt, isNull);
    expect(state().countOf(TaskTab.enabled), 2);
    expect(state().countOf(TaskTab.paused), 2);
  });

  testWidgets('任务页：页签筛得动，搜索框已经拿掉', (tester) async {
    await pumpShell(tester);
    await openTasks(tester);

    await tester.tap(find.text('已暂停').first);
    await tester.pumpAndSettle();
    expect(state().visibleJobs.map((job) => job.name), ['依赖升级检查']);

    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    expect(state().visibleJobs, hasLength(taskJobsMock.length));
    expect(find.text('搜索任务'), findsNothing);
    // 执行历史不跟着页签筛（那是另一份筛子）。
    expect(find.text('执行历史'), findsOneWidget);
  });

  testWidgets('任务页：▶ 立刻跑一次，历史最前面多一条「手动 / 执行中」', (tester) async {
    await pumpShell(tester);
    await openTasks(tester);

    final before = state().runs.length;
    container.read(tasksControllerProvider.notifier).runNow('测试回归');
    await tester.pumpAndSettle();

    final runs = state().runs;
    expect(runs.length, before + 1);
    expect(runs.first.job, '测试回归');
    expect(runs.first.scheduled, isFalse);
    expect(runs.first.status, TaskRunStatus.running);
    expect(runs.first.index, greaterThan(0));
    expect(find.text('手动'), findsWidgets);
    expect(find.text('执行中'), findsWidgets);
  });

  testWidgets('任务页：点卡片弹出编辑弹窗，删除之后弹窗关掉并且少一条', (tester) async {
    await pumpShell(tester);
    await openTasks(tester);

    // 点卡片 = 打开那颗可编辑的弹窗（没有单独的详情页 / 编辑按钮）。
    await tester.tap(find.text('每日站会摘要').first);
    await tester.pumpAndSettle();
    expect(find.byType(TaskDialog), findsOneWidget);
    expect(find.text('编辑'), findsNothing);
    expect(find.text('基本信息'), findsOneWidget);
    expect(find.text('计划'), findsOneWidget);
    // 编辑弹窗里的「下次运行」是按**当前时间**推算的预览（不再回放 fixture 值）。
    expect(find.text('下次运行'), findsOneWidget);

    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('dwo-confirm-ok')));
    await tester.pumpAndSettle();
    expect(find.byType(TaskDialog), findsNothing);
    expect(state().jobNamed('每日站会摘要'), isNull);
    expect(state().jobs.length, taskJobsMock.length - 1);
    expect(state().runs.any((run) => run.job == '每日站会摘要'), isFalse);
  });

  testWidgets('任务页：点执行历史的行直接跳去这次跑出来的会话', (tester) async {
    await pumpShell(
      tester,
      overrides: [
        ...shellFixtures(controller: _JumpShellController.new),
        ...managementFixtures(),
      ],
    );
    await openTasks(tester);

    // 历史那行在折叠线下面，先滚到它。
    final row = find
        .descendant(of: find.byType(TaskRunRow), matching: find.text('每日站会摘要'))
        .first;
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(
      container.read(shellControllerProvider).activeTab?.sessionId,
      'session-c0ffee02',
    );
  });

  testWidgets('任务页：加载更多把剩下的历史摊开', (tester) async {
    await pumpShell(tester);
    await openTasks(tester);
    final total = state().filteredRuns.length;
    final more = '加载更多（${total - taskHistoryWindow}）';
    expect(total, greaterThan(taskHistoryWindow));
    await tester.drag(find.byType(TasksPage), const Offset(0, -550));
    await tester.pumpAndSettle();
    expect(find.text(more), findsOneWidget);
    // 先显示一个窗口，剩余数量从完整 fixture 推导。
    expect(total, managementTasksFixture.runs.length);
    expect(state().visibleRuns.length, taskHistoryWindow);

    // 那颗按钮在折叠线下面，先滚到它。
    await tester.ensureVisible(find.text(more));
    await tester.pumpAndSettle();
    await tester.tap(find.text(more));
    await tester.pumpAndSettle();
    expect(state().visibleRuns.length, taskHistoryWindow * 2);
    expect(state().hiddenRunCount, total - taskHistoryWindow * 2);
  });

  testWidgets('任务页：切到甘特，点项目名只看该项目', (tester) async {
    await pumpShell(tester);
    await openTasks(tester);

    await tester.tap(find.text('甘特'));
    await tester.pumpAndSettle();

    expect(find.byType(TaskTimelineView), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(TaskTimelineView),
        matching: find.text('每日站会摘要'),
      ),
      findsOneWidget,
    );

    final project = find.descendant(
      of: find.byType(TaskTimelineView),
      matching: find.text('dwoagent'),
    );
    expect(project, findsOneWidget);
    await tester.tap(project);
    await tester.pumpAndSettle();

    expect(state().projectId, isNotNull);
    expect(
      find.descendant(
        of: find.byType(TaskTimelineView),
        matching: find.text('依赖升级检查'),
      ),
      findsNothing,
    );

    await tester.tap(
      find.descendant(
        of: find.byType(TaskTimelineView),
        matching: find.text('dwoagent'),
      ),
    );
    await tester.pumpAndSettle();
    expect(state().projectId, isNull);

    await tester.tap(find.text('列表'));
    await tester.pumpAndSettle();
    expect(find.byType(TaskTimelineView), findsNothing);
  });

  testWidgets('编辑弹窗：新建任务保存走 fake management command', (tester) async {
    await pumpShell(tester);
    await openTasks(tester);

    await tester.tap(find.text('新建任务'));
    await tester.pumpAndSettle();
    expect(find.byType(TaskDialog), findsOneWidget);
    expect(find.text('任务标题'), findsOneWidget);
    expect(find.text('任务指令'), findsOneWidget);
    // 名字 / 指令都空着 —— 存不下去（后端 `schedule.add` 也会拒）。
    expect(state().draft!.valid, isFalse);

    // 弹窗里第一格是标题、第二格才是指令（列表背后的搜索框不算）。
    final fields = find.descendant(
      of: find.byType(TaskDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(fields.at(0), '依赖巡检');
    await tester.enterText(fields.at(1), '每周查一遍依赖。');
    await tester.pumpAndSettle();
    expect(state().draft!.valid, isTrue);

    // 确定在右下角（固定脚，不用滚）。
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    expect(find.byType(TaskDialog), findsNothing);
    expect(managementCommandCalls.single.method, 'schedule.add');
    final payload = managementCommandCalls.single.params;
    expect(payload['projectId'], 'dwoagent');
    expect((payload['entry'] as Map)['name'], '依赖巡检');
    expect((payload['entry'] as Map)['prompt'], '每周查一遍依赖。');
  });

  testWidgets('一次性编辑器显示日期时间并保存新 when / target', (tester) async {
    resetManagementCommandCalls();
    await pumpShell(tester);
    await openTasks(tester);
    await tester.tap(find.text('新建任务'));
    await tester.pumpAndSettle();
    final at = DateTime.now().add(const Duration(days: 2));
    container
        .read(tasksControllerProvider.notifier)
        .updateDraft(
          (draft) => draft.copyWith(
            name: '回看',
            prompt: '检查进展',
            whenType: TaskWhenType.once,
            onceAt: at,
          ),
        );
    await tester.pumpAndSettle();
    // 一次性：日期 / 时间两格直接铺在 `重复` 下面，不用再点开一层弹窗。
    expect(find.byKey(const ValueKey('task-once-at')), findsOneWidget);
    expect(find.byKey(const ValueKey('task-once-date')), findsOneWidget);
    expect(find.byKey(const ValueKey('task-once-time')), findsOneWidget);
    expect(find.text('日期'), findsOneWidget);
    expect(find.text('时间'), findsOneWidget);
    expect(state().draft!.valid, isTrue);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    final payload = managementCommandCalls.single.params['entry'] as Map;
    expect(payload['when'], {
      'type': 'once',
      'at': at.toUtc().toIso8601String(),
    });
    expect(payload['target'], {'type': 'new', 'reuse': false});
    expect(payload.containsKey('schedule'), isFalse);
    expect(payload.containsKey('session'), isFalse);
  });

  testWidgets('一次性：日期 / 时间两格摊在表单里，点开各自的 forui 浮层', (tester) async {
    await pumpShell(tester);
    await openTasks(tester);
    await tester.tap(find.text('新建任务'));
    await tester.pumpAndSettle();
    container
        .read(tasksControllerProvider.notifier)
        .updateDraft(
          (draft) => draft.copyWith(
            whenType: TaskWhenType.once,
            onceAt: DateTime(2026, 11, 20, 9, 30),
          ),
        );
    await tester.pumpAndSettle();

    // 不用先点开弹窗：日期、时间各自一格，值就在框里。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('task-once-date')),
        matching: find.text('2026-11-20'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('task-once-time')),
        matching: find.text('09:30'),
      ),
      findsOneWidget,
    );
    expect(find.byType(Dialog), findsNothing);

    // 日期那格点开是 forui 月历 —— 没有确认 / 取消那一层。
    final date = find.byKey(const ValueKey('task-once-date'));
    await tester.ensureVisible(date);
    await tester.pumpAndSettle();
    await tester.tap(date);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(DwoCalendarPicker), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);

    // 点一天就直接落到草稿上：时分沿用原来的 09:30。
    await tester.tap(find.text('21').last);
    await tester.pumpAndSettle();
    expect(state().draft!.onceAt, DateTime(2026, 11, 21, 9, 30));
  });

  testWidgets('一次性：时间那格点开是 forui 的时分轮', (tester) async {
    await pumpShell(tester);
    await openTasks(tester);
    await tester.tap(find.text('新建任务'));
    await tester.pumpAndSettle();
    container
        .read(tasksControllerProvider.notifier)
        .updateDraft(
          (draft) => draft.copyWith(
            whenType: TaskWhenType.once,
            onceAt: DateTime(2026, 11, 20, 9, 30),
          ),
        );
    await tester.pumpAndSettle();

    final time = find.byKey(const ValueKey('task-once-time'));
    await tester.ensureVisible(time);
    await tester.pumpAndSettle();
    await tester.tap(time);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(DwoTimePicker), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('计划：重复里选「一次性」就摊出日期 / 时间两格', (tester) async {
    await pumpShell(tester);
    await openTasks(tester);
    await tester.tap(find.text('新建任务'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('每天'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('每天'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(DwoPopupPanel).last,
        matching: find.text('一次性'),
      ),
    );
    await tester.pumpAndSettle();

    expect(state().draft!.whenType, TaskWhenType.once);
    expect(state().draft!.onceAt, isNotNull);
    expect(find.byKey(const ValueKey('task-once-date')), findsOneWidget);
    expect(find.byKey(const ValueKey('task-once-time')), findsOneWidget);
    // 顺手排出来的默认时刻是半小时后，不会落在一个空值上。
    expect(find.text('日期'), findsOneWidget);
    expect(find.text('时间'), findsOneWidget);
  });

  testWidgets('编辑器：重复 / 生效星期 / 时间拼出来的还是合法五段 cron', (tester) async {
    await pumpShell(tester);
    await openTasks(tester);
    await tester.tap(find.text('新建任务'));
    await tester.pumpAndSettle();

    final controller = container.read(tasksControllerProvider.notifier);
    expect(state().draft!.cron, '0 9 * * *');

    controller.updateDraft(
      (draft) => draft.copyWith(
        cron: taskBuildCron(
          repeat: TaskRepeat.weekly,
          hour: taskHourOf(draft.cron) ?? 9,
          minute: taskMinuteOf(draft.cron) ?? 0,
          weekdays: const {1, 3, 5},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(state().draft!.cron, '00 09 * * 1,3,5');
    expect(taskCronParts(state().draft!.cron), hasLength(5));
    expect(taskRepeatLabel(state().draft!.cron), '每周');
  });

  testWidgets('编辑弹窗：位置 / 对话 / 计划 几颗控件都能走通', (tester) async {
    await pumpShell(tester);
    await openTasks(tester);
    await tester.tap(find.text('新建任务'));
    await tester.pumpAndSettle();

    expect(state().draft!.projectId, 'dwoagent');

    // 位置：点开 → `dwoagent` / `工作` / `选择文件夹…`；进分区屏选一个分区。
    await tester.tap(
      find.descendant(
        of: find.byType(TaskLocationPicker),
        matching: find.text('dwoagent'),
      ),
    );
    await tester.pumpAndSettle();
    // 弹窗本身也是一块 `DwoPopupPanel`：浮层里那颗永远排在最后。
    final panel = find.byType(DwoPopupPanel).last;
    expect(
      find.descendant(of: panel, matching: find.text('工作')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: panel, matching: find.text('选择文件夹…')),
      findsOneWidget,
    );
    // 两屏都在树里：第一屏的项目行和第二屏的「返回」行都写着 dwoagent，
    // 取第一屏那颗（它在前面）。
    await tester.tap(
      find.descendant(of: panel, matching: find.text('dwoagent')).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: panel, matching: find.text('站会记录')));
    await tester.pumpAndSettle();
    expect(state().draft!.projectId, 'dwoagent');
    expect(state().draft!.section, '站会记录');

    // 对话：切「固定会话」→ 多出「继续的对话」，挑一条会话。
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is DwoSegment && widget.label == '固定会话',
      ),
    );
    await tester.pumpAndSettle();
    expect(state().draft!.sessionMode, TaskSessionMode.fixed);
    expect(find.text('继续的对话'), findsOneWidget);
    await tester.tap(find.text('选择一个对话'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(DwoPopupPanel).last,
        matching: find.text('周报生成'),
      ),
    );
    await tester.pumpAndSettle();
    expect(state().draft!.sessionId, 'session-c0ffee01');

    // 计划：切「每月」→ 出日历下拉，点开加一个 15 号。
    await tester.ensureVisible(find.text('每天'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('每天'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(DwoPopupPanel).last,
        matching: find.text('每月'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('生效日期'), findsOneWidget);
    await tester.ensureVisible(find.text('1 号'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1 号'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('15'));
    await tester.pumpAndSettle();
    expect(find.text('1、15 号'), findsOneWidget);
    expect(state().draft!.cron, '00 09 1,15 * *');
    expect(taskCronParts(state().draft!.cron), hasLength(5));

    // 关掉日历下拉（点空白处收起 —— 那是浮层自己的遮罩，弹窗不受影响），
    // 切「每周」再选一~五：留在每周，不跳「每天 + 工作日启动」。
    await tester.tapAt(const Offset(60, 120));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('每月'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('每月'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(DwoPopupPanel).last,
        matching: find.text('每周'),
      ),
    );
    await tester.pumpAndSettle();
    for (final day in ['二', '三', '四', '五']) {
      await tester.ensureVisible(find.text(day));
      await tester.pumpAndSettle();
      await tester.tap(find.text(day));
      await tester.pumpAndSettle();
    }
    expect(state().draft!.cron, '00 09 * * 1,2,3,4,5');
    expect(taskRepeatOf(state().draft!.cron), TaskRepeat.weekly);
    expect(find.text('生效星期'), findsOneWidget);
    expect(find.text('工作日启动'), findsNothing);
  });

  test('计划：标签 / 拼 cron / 粗算下次运行', () {
    expect(taskCronLabel('0 9 * * *'), '每天 09:00');
    expect(taskCronLabel('0 18 * * 5'), '每周五 18:00');
    expect(taskCronLabel('*/30 * * * *'), '每 30 分钟');
    expect(taskCronLabel('0 */6 * * *'), '每 6 小时');
    expect(taskCronLabel('30 * * * *'), '每小时 :30');

    expect(
      taskBuildCron(repeat: TaskRepeat.daily, hour: 9, minute: 0),
      '00 09 * * *',
    );
    expect(
      taskBuildCron(
        repeat: TaskRepeat.weekly,
        hour: 18,
        minute: 0,
        weekdays: const {5},
      ),
      '00 18 * * 5',
    );
    expect(
      taskBuildCron(
        repeat: TaskRepeat.weekly,
        hour: 9,
        minute: 0,
        weekdays: const {1, 2, 3, 4, 5},
      ),
      '00 09 * * 1,2,3,4,5',
    );
    // 一~五的「列表」写法是每周多选出来的，不会跳回「每天 + 工作日启动」；
    // 只有范围写法 `1-5` 才是那个「工作日启动」的样子。
    expect(taskRepeatOf('00 09 * * 1,2,3,4,5'), TaskRepeat.weekly);
    expect(taskWorkdaysOf('00 09 * * 1,2,3,4,5'), isFalse);
    expect(taskRepeatOf('00 09 * * 1-5'), TaskRepeat.daily);
    expect(taskWorkdaysOf('00 09 * * 1-5'), isTrue);
    expect(
      taskBuildCron(
        repeat: TaskRepeat.interval,
        hour: 9,
        minute: 0,
        interval: 30,
      ),
      '*/30 * * * *',
    );
    expect(
      taskBuildCron(
        repeat: TaskRepeat.interval,
        hour: 9,
        minute: 0,
        intervalUnit: TaskIntervalUnit.hours,
        interval: 6,
      ),
      '00 */6 * * *',
    );
    // 值照抄输入、不夹 —— 合不合法交给后端（daemon）判。
    expect(
      taskBuildCron(
        repeat: TaskRepeat.interval,
        hour: 9,
        minute: 0,
        interval: 120,
      ),
      '*/120 * * * *',
    );

    // 粗算：mock 那一刻是 2026-09-10 10:00（周四）。
    expect(taskNextRun(taskMockNow, '0 9 * * *'), DateTime(2026, 9, 11, 9));
    expect(taskNextRun(taskMockNow, '0 18 * * 5'), DateTime(2026, 9, 11, 18));
    expect(
      taskNextRun(taskMockNow, '*/30 * * * *'),
      DateTime(2026, 9, 10, 10, 30),
    );

    expect(
      taskRelativeLabel(taskMockNow, DateTime(2026, 9, 11, 9)),
      '明天 09:00',
    );
    expect(taskRelativeLabel(taskMockNow, DateTime(2026, 9, 9, 9)), '昨天 09:00');
    expect(
      taskRelativeLabel(taskMockNow, DateTime(2026, 9, 12, 18)),
      '周六 18:00',
    );
    expect(taskAbsoluteLabel(DateTime(2026, 9, 11, 9)), '2026-09-11 09:00');
  });
}

/// 带一条「未分类会话」的壳层 fixture：点执行历史那行要能跳进真实会话。
class _JumpShellController extends ShellController {
  _JumpShellController() : super(fixtureMode: true);

  @override
  ShellState build() => super.build().copyWith(
    workSessions: const [
      ShellWorkSession(
        id: 'session-c0ffee02',
        title: '每日站会摘要',
        workspace: 'runtime/workspaces/session-c0ffee02',
      ),
    ],
  );
}
