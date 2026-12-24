import 'dart:async';

import 'package:dwo_rpc/dwo_rpc.dart' show DwoRpcException;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../daemon/daemon_connection.dart';
import '../../../daemon/daemon_repository.dart';
import '../../settings/state/management_state.dart';
import '../../../l10n/dwo_l10n.dart';
import '../model/task_models.dart';
import '../model/task_schedule.dart';

part 'manual_run_results.dart';

final tasksNowProvider = Provider<DateTime>((ref) => DateTime.now());

enum TaskTab {
  all('全部'),
  enabled('已启用'),
  paused('已暂停');

  const TaskTab(this.label);
  final String label;
}

/// `规划任务` 页的两种看法：卡片列表 / 时间轴。
enum TaskLayout {
  list('列表'),
  timeline('甘特');

  const TaskLayout(this.label);

  final String label;
}

class TasksState {
  const TasksState({
    required this.jobs,
    required this.runs,
    this.projects = const [],
    this.modelCatalog = const [],
    this.sessions = const [],
    this.query = '',
    this.tab = TaskTab.all,
    this.layout = TaskLayout.list,
    this.projectId,
    this.historyJob,
    this.historyShown = taskHistoryWindow,
    this.selected,
    this.draft,
    this.creating = false,
  });
  final List<TaskJob> jobs;
  final List<TaskRun> runs;
  final List<TaskProject> projects;

  /// 模型选择器的目录（`model.available` 的 `models` 原始形状）。
  final List<Map<String, Object?>> modelCatalog;

  /// 会话选择器那份列表（root 会话，按最后活动倒序）。
  final List<TaskSession> sessions;
  final String query;
  final TaskTab tab;
  final TaskLayout layout;
  final String? projectId;
  final String? historyJob;
  final int historyShown;
  final String? selected;
  final TaskDraft? draft;
  final bool creating;
  bool get editing => draft != null;

  TaskJob? jobNamed(String? name) {
    if (name == null) return null;
    final exact = jobs.where((job) => job.key == name).firstOrNull;
    if (exact != null) return exact;
    final matches = jobs.where((job) => job.name == name).toList();
    return matches.length == 1 ? matches.single : null;
  }

  TaskJob? get selectedJob => jobNamed(selected);
  List<TaskJob> get visibleJobs {
    final q = query.trim().toLowerCase();
    if (q.isEmpty && tab == TaskTab.all && projectId == null) return jobs;
    return jobs
        .where(
          (job) =>
              (tab == TaskTab.all ||
                  (job.canToggle && job.enabled == (tab == TaskTab.enabled))) &&
              (projectId == null || projectId == job.projectId) &&
              (q.isEmpty ||
                  '${job.name} ${job.prompt}'.toLowerCase().contains(q)),
        )
        .toList();
  }

  int countOf(TaskTab tab) => jobs
      .where(
        (job) =>
            tab == TaskTab.all ||
            (job.canToggle && job.enabled == (tab == TaskTab.enabled)),
      )
      .length;
  List<TaskRun> get filteredRuns {
    if (historyJob == null && projectId == null) {
      return runs;
    }
    return runs
        .where(
          (run) =>
              (historyJob == null || run.jobKey == historyJob) &&
              (projectId == null || run.projectId == projectId),
        )
        .toList();
  }

  List<TaskRun> get visibleRuns => filteredRuns.take(historyShown).toList();
  int get hiddenRunCount => filteredRuns.length - visibleRuns.length;
  List<TaskRun> runsOf(String job) {
    final key = jobNamed(job)?.key ?? job;
    return runs.where((run) => run.jobKey == key).toList();
  }

  TasksState copyWith({
    List<TaskJob>? jobs,
    List<TaskRun>? runs,
    List<TaskProject>? projects,
    List<Map<String, Object?>>? modelCatalog,
    List<TaskSession>? sessions,
    String? query,
    TaskTab? tab,
    TaskLayout? layout,
    String? projectId,
    bool clearProject = false,
    String? historyJob,
    bool clearHistoryJob = false,
    int? historyShown,
    String? selected,
    bool clearSelected = false,
    TaskDraft? draft,
    bool clearDraft = false,
    bool? creating,
  }) => TasksState(
    jobs: jobs ?? this.jobs,
    runs: runs ?? this.runs,
    projects: projects ?? this.projects,
    modelCatalog: modelCatalog ?? this.modelCatalog,
    sessions: sessions ?? this.sessions,
    query: query ?? this.query,
    tab: tab ?? this.tab,
    layout: layout ?? this.layout,
    projectId: clearProject ? null : projectId ?? this.projectId,
    historyJob: clearHistoryJob ? null : historyJob ?? this.historyJob,
    historyShown: historyShown ?? this.historyShown,
    selected: clearSelected ? null : selected ?? this.selected,
    draft: clearDraft ? null : draft ?? this.draft,
    creating: creating ?? this.creating,
  );
}

class TasksController extends Notifier<TasksState> {
  TasksController({this.fixture});
  final TasksState? fixture;
  final _refreshQueue = ManagementRefresh();
  Timer? _runPoll;
  ManagementClient get _remote => ManagementClient(ref, 'tasks');
  static const _empty = TasksState(jobs: [], runs: []);
  @override
  TasksState build() {
    if (fixture != null) return fixture!;
    // 连接换了**不清空**：先留着上一份数据，`refresh` 回来再覆盖 ——
    // 别让页面先空一拍。
    ref.listen(daemonConnectionProvider, (_, next) {
      _refreshQueue.invalidate();
      if (next == null) {
        _runPoll?.cancel();
        _runPoll = null;
      }
      unawaited(refresh());
    });
    ref.listen(daemonRevisionProvider, (_, next) => unawaited(refresh()));
    // 任务的增删改 / 手动跑：后端会发 `schedule.changed` / `schedule.run`。
    ref.listen(daemonEventsProvider, (_, next) {
      next.whenData((event) {
        if (event.name == 'schedule.changed' ||
            event.name == 'schedule.run_recorded') {
          unawaited(refresh());
        }
      });
    });
    ref.onDispose(() {
      _runPoll?.cancel();
      _runPoll = null;
    });
    Future.microtask(refresh);
    return _empty;
  }

  Future<void> refresh() =>
      fixture == null ? _refreshQueue.run(_refresh) : Future.value();

  Future<void> _refresh(int generation) async {
    if (!ref.mounted) return;
    final connection = ref.read(daemonConnectionProvider);
    if (connection == null) return;
    final status = ref.read(managementStatusProvider('tasks').notifier);
    status.set(const ManagementStatus(loading: true));
    try {
      if (!_remote.supports('schedule.list')) {
        throw UnsupportedError(DwoL10n.translate('规划任务不可用'));
      }
      final repository = DaemonRepository(connection);
      final projects = <TaskProject>[
        const TaskProject(id: '', name: 'Work'),
        if (_remote.supports('project.list'))
          for (final project in await repository.list('project.list'))
            TaskProject(
              id: project['id'] as String,
              name: project['name'] as String,
              sections: [
                for (final section in project['sections'] as List? ?? [])
                  jsonObject(section)['id'] as String,
              ],
              sectionNames: {
                for (final section in project['sections'] as List? ?? [])
                  jsonObject(section)['id'] as String:
                      jsonObject(section)['name'] as String,
              },
              sectionColors: {
                for (final section in project['sections'] as List? ?? [])
                  jsonObject(section)['id'] as String: taskSectionColorFromHex(
                    jsonObject(section)['color'] as String?,
                  ),
              },
            ),
      ];
      final jobs = <TaskJob>[];
      final runs = <TaskRun>[];
      // 各 scope 的「任务 + 历史」、模型目录、会话列表**一起发**出去 ——
      // 一个接一个等是最贵的那段。
      final modelsFuture = _remote.supports('model.list.available')
          ? repository.object('model.list.available')
          : Future.value(<String, Object?>{});
      final sessionsFuture = _loadSessions(repository);
      final scopesFuture = _loadAllScopes(repository, projects);
      final (models, sessions, loaded) = await (
        modelsFuture,
        sessionsFuture,
        scopesFuture,
      ).wait;
      if (!ref.mounted ||
          ref.read(daemonConnectionProvider) != connection ||
          !_refreshQueue.isCurrent(generation)) {
        return;
      }
      jobs.addAll(loaded.jobs);
      runs.addAll(loaded.runs);
      runs.sort((a, b) => b.startedAt.compareTo(a.startedAt));
      state = state.copyWith(
        jobs: jobs,
        runs: runs,
        projects: projects,
        modelCatalog: [
          for (final model in models['models'] as List? ?? [])
            jsonObject(model),
        ],
        sessions: sessions,
      );
      status.set(const ManagementStatus());
      _scheduleRunPoll();
    } catch (error) {
      if (ref.mounted &&
          ref.read(daemonConnectionProvider) == connection &&
          _refreshQueue.isCurrent(generation)) {
        _remote.fail(error);
      }
    }
  }

  /// 有 `执行中 / 排队中` 的 run 时，隔几秒再看一眼 —— 后端跑完不一定会发
  /// `schedule.*` 事件，不自个儿刷新那行会一直停在「执行中」。
  void _scheduleRunPoll() {
    final ticking = state.runs.any(
      (run) =>
          run.status == TaskRunStatus.running ||
          run.status == TaskRunStatus.queued,
    );
    if (!ticking) {
      _runPoll?.cancel();
      _runPoll = null;
      return;
    }
    _runPoll ??= Timer.periodic(const Duration(seconds: 4), (_) {
      if (ref.mounted) unawaited(refresh());
    });
  }

  /// 优先用 `allScopes: true` 一次拉回所有作用域的任务与运行历史（消除 N+1
  /// 轮询）；旧测试 stub 不识别 `allScopes` 时再按项目逐个兜底。
  Future<({List<TaskJob> jobs, List<TaskRun> runs})> _loadAllScopes(
    DaemonRepository repository,
    List<TaskProject> projects,
  ) async {
    if (projects.length > 1) {
      try {
        final projectNames = {
          for (final project in projects) project.id: project.name,
        };
        final entries = await repository.list('schedule.list', {
          'allScopes': true,
        });
        final jobs = [
          for (final value in entries)
            TaskJob.fromWire(
              value,
              projectNames[value['projectId'] as String? ?? ''] ?? 'Work',
            ),
        ];
        final runs = <TaskRun>[];
        if (_remote.supports('schedule.run.list')) {
          final history = await repository.object('schedule.run.list', {
            'allScopes': true,
            'limit': taskHistoryLimit,
          });
          final values = (history['runs'] as List).map(jsonObject).toList();
          for (var i = 0; i < values.length; i++) {
            runs.add(TaskRun.fromWire(values[i], values.length - i));
          }
        }
        if (jobs.isNotEmpty || runs.isNotEmpty) {
          return (jobs: jobs, runs: runs);
        }
      } catch (_) {
        // Fall back to per-scope queries for legacy mock/test servers.
      }
    }
    final scopes = await Future.wait([
      for (final project in projects) _loadScope(repository, project),
    ]);
    return (
      jobs: [for (final scope in scopes) ...scope.jobs],
      runs: [for (final scope in scopes) ...scope.runs],
    );
  }

  /// 一个 scope 的任务 + 历史（`schedule.list` 和 `schedule.history`
  /// 互不依赖，各一支）。
  Future<({List<TaskJob> jobs, List<TaskRun> runs})> _loadScope(
    DaemonRepository repository,
    TaskProject project,
  ) async {
    final entries = await repository.list(
      'schedule.list',
      taskScope(project.id),
    );
    final jobs = [
      for (final value in entries) TaskJob.fromWire(value, project.name),
    ];
    if (!_remote.supports('schedule.run.list')) {
      return (jobs: jobs, runs: const <TaskRun>[]);
    }
    final history = await repository.object('schedule.run.list', {
      ...taskScope(project.id),
      'limit': taskHistoryLimit,
    });
    final values = (history['runs'] as List).map(jsonObject).toList();
    return (
      jobs: jobs,
      runs: [
        for (var i = 0; i < values.length; i++)
          TaskRun.fromWire(values[i], values.length - i),
      ],
    );
  }

  /// 会话选择器那份列表（root 会话、按最后活动倒序）。
  ///
  /// 读失败就空着 —— 这只喂新建任务的「继续的对话」，不该拖垮任务本身。
  Future<List<TaskSession>> _loadSessions(DaemonRepository repository) async {
    try {
      final items = await repository.sessions();
      final sessions = <TaskSession>[
        for (final item in items)
          if (item['parentSessionId'] == null && item['sessionId'] is String)
            TaskSession(
              id: item['sessionId'] as String,
              title: item['title'] as String? ?? '',
              updatedAt: DateTime.fromMillisecondsSinceEpoch(
                ((item['lastTurnFinishedAtMs'] ?? item['updatedAt']) as num?)
                        ?.toInt() ??
                    0,
              ),
              running: switch (item['status']) {
                'running' ||
                'compacting' ||
                'waiting_permission' ||
                'cancelling' => true,
                _ => false,
              },
            ),
      ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      return sessions;
    } catch (_) {
      return const [];
    }
  }

  void setQuery(String query) => state = state.copyWith(query: query);
  void setTab(TaskTab tab) => state = state.copyWith(tab: tab);
  void setLayout(TaskLayout layout) => state = state.copyWith(layout: layout);
  void setProject(String? projectId) => state = state.copyWith(
    projectId: projectId,
    clearProject: projectId == null,
  );
  void setHistoryJob(String? job) => state = state.copyWith(
    historyJob: job,
    clearHistoryJob: job == null,
    historyShown: taskHistoryWindow,
  );
  void loadMoreHistory() => state = state.copyWith(
    historyShown: state.historyShown + taskHistoryWindow,
  );
  void backToList() =>
      state = state.copyWith(clearSelected: true, clearDraft: true);
  Future<bool> _jobCommand(
    String method,
    String name, {
    Map<String, Object?> extra = const {},
    void Function(Object? value)? onResult,
    void Function(Object error)? onError,
  }) async {
    final job = state.jobNamed(name);
    if (job == null) {
      final error = StateError(DwoL10n.translate('任务不存在或名称不唯一，请指定项目'));
      _remote.fail(error, onError: onError);
      return false;
    }
    return _remote.command(
      method,
      {...job.scope, 'name': job.name, ...extra},
      reload: refresh,
      onResult: onResult,
      onError: onError,
    );
  }

  Future<bool> setEnabled(String name, bool enabled) async {
    final job = state.jobNamed(name);
    if (job == null || !job.canToggle) return false;
    // 前端优先：先把开关拨过去（开的顺手补一个下次运行预览），后端不认再
    // 回滚 —— 别等 RPC 回来才动。
    final next = enabled
        ? (job.nextRunAt ??
              (job.plannedWhen.isOnce
                  ? job.plannedWhen.at
                  : taskNextRun(ref.read(tasksNowProvider), job.schedule.cron)))
        : null;
    state = state.copyWith(
      jobs: [
        for (final item in state.jobs)
          item.key == job.key
              ? item.copyWith(
                  enabled: enabled,
                  nextRunAt: next,
                  clearNextRun: !enabled,
                )
              : item,
      ],
    );
    if (fixture != null) return true;
    final ok = await _jobCommand(
      'schedule.set',
      extra: {'status': enabled ? 'active' : 'paused'},
      name,
    );
    if (!ok && ref.mounted) {
      // 别用点开关前的 `job` 对象整条盖回去：连续拨两次时，第一次失败会把
      // 第二次的乐观值也抹掉。拉一拍权威清单，以 daemon 真值为准。
      unawaited(refresh());
    }
    return ok;
  }

  Future<bool> runNow(String name) async {
    if (fixture != null) {
      final job = state.jobNamed(name);
      if (job == null) return false;
      final index =
          state
              .runsOf(job.key)
              .fold(0, (max, run) => run.index > max ? run.index : max) +
          1;
      state = state.copyWith(
        runs: [
          TaskRun(
            job: job.name,
            projectId: job.projectId,
            runId: 'fixture-$index',
            index: index,
            status: TaskRunStatus.running,
            scheduled: false,
            startedAt: ref.read(tasksNowProvider),
          ),
          ...state.runs,
        ],
      );
      return true;
    }
    final submissions = ref.read(manualRunSubmissionsProvider.notifier);
    final title = state.jobNamed(name)?.name ?? name;
    return _jobCommand(
      'schedule.run',
      name,
      onResult: (value) =>
          submissions.accepted(TaskRun.fromWire(jsonObject(value), 0)),
      onError: (error) => submissions.rejected(title, error),
    );
  }

  Future<bool> remove(String name) async {
    if (fixture != null) {
      final job = state.jobNamed(name);
      if (job == null) return false;
      state = state.copyWith(
        jobs: [
          for (final item in state.jobs)
            if (item.key != job.key) item,
        ],
        runs: [
          for (final run in state.runs)
            if (run.jobKey != job.key) run,
        ],
        clearSelected: true,
        clearDraft: true,
        creating: false,
      );
      return true;
    }
    final selected = state.selected;
    final result = await _jobCommand('schedule.del', name);
    // 删除期间用户可能点开了另一条任务：别把新的选择顺手清掉。
    if (result && ref.mounted && state.selected == selected) backToList();
    return result;
  }

  void startCreate() {
    final project = state.projects
        .where((item) => item.id.isNotEmpty)
        .firstOrNull;
    state = state.copyWith(
      draft: TaskDraft(projectId: project?.id ?? ''),
      creating: true,
      clearSelected: true,
    );
  }

  void startEdit(String name) {
    final job = state.jobNamed(name);
    if (job != null) {
      state = state.copyWith(
        selected: job.key,
        draft: TaskDraft.of(job),
        creating: false,
      );
    }
  }

  void updateDraft(TaskDraft Function(TaskDraft) update) {
    if (state.draft != null) {
      state = state.copyWith(draft: update(state.draft!));
    }
  }

  void cancelEditing() =>
      state = state.copyWith(clearDraft: true, creating: false);
  Future<bool> saveDraft() async {
    final draft = state.draft;
    if (draft == null || !draft.valid) return false;
    final creating = state.creating;
    final original = state.selectedJob;
    // 标题（= `name`）可以改；项目不行 —— 后端一次只动一个 scope 里的任务。
    if (!creating &&
        (original == null || original.projectId != draft.projectId)) {
      _remote.fail(StateError(DwoL10n.translate('编辑任务不能更改所属项目')));
      return false;
    }
    // 编辑时 `name` 传旧名（定位用）、`entry.name` 是改后的标题，后端同一 scope 内改名。
    final result = await _remote.command(
      creating ? 'schedule.add' : 'schedule.set',
      {
        ...taskScope(
          creating && draft.sessionMode == TaskSessionMode.fixed
              ? null
              : draft.projectId,
          cwd: draft.sessionMode == TaskSessionMode.fixed ? null : draft.cwd,
        ),
        if (!creating) 'name': original!.name,
        'entry': draft.toWire(),
      },
      reload: refresh,
    );
    if (result &&
        !creating &&
        original != null &&
        draft.enabled != original.enabled) {
      await setEnabled(
        taskKey(draft.projectId, draft.name.trim()),
        draft.enabled,
      );
    }
    // 保存是拿点下去时那份草稿发的；期间用户又改 / 又开了别的任务时，
    // 别把新的草稿一起收掉。
    if (result && ref.mounted && identical(state.draft, draft)) cancelEditing();
    return result;
  }
}

final tasksControllerProvider = NotifierProvider<TasksController, TasksState>(
  TasksController.new,
);
