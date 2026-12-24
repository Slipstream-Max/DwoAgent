import 'dart:convert';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';

import '../../../daemon/daemon_repository.dart';
import '../../../l10n/dwo_l10n.dart';

import 'task_schedule.dart';

/// 一次执行的结果 —— 后端 `ScheduleRunStatus`（`dwo-host/src/schedule`）。
///
/// `completed` / `running` 用 `$accent`，
/// `failed` 用 `$danger`，`queued` / `cancelled` 淡一档（`$text-2`）。
enum TaskRunStatus {
  queued('queued', '排队中'),
  running('running', '执行中'),
  completed('completed', '已完成'),
  failed('failed', '失败'),
  cancelled('cancelled', '已取消'),
  skipped('skipped', '未触发'),
  missed('missed', '未触发');

  const TaskRunStatus(this.id, this.label);

  final String id;
  final String label;

  /// 后端快照里的那个值。
  static TaskRunStatus? parse(String id) {
    for (final status in values) {
      if (status.id == id) return status;
    }
    return null;
  }

  /// 这一档算「不太好」—— 列表里画红的（图标和状态都用 `$danger`）。
  bool get failed_ => this == TaskRunStatus.failed;
}

/// 投递目标 —— 后端 `ScheduleTarget`：
///
/// ```text
/// { type: "new", reuse: false | true, title? }
/// { type: "session", sessionId: "…" }
/// ```
enum TaskSessionMode {
  newEveryTime('每次新建'),
  newOnce('新建一次'),
  fixed('固定会话');

  const TaskSessionMode(this.label);

  final String label;
}

/// 权限策略 —— 后端 `SessionMode`（`dwo-tools` 的 `policy.rs`）。
///
/// `ScheduleEntry.policy` 是可空的：空着 = 跟随会话自己的默认，所以那一档也得
/// 有一个说法（[TaskJob.policyLabel] 的 `跟随默认`）。
enum TaskPolicy {
  fullAccess('full_access', '全权'),
  confirm('confirm', '确认');

  const TaskPolicy(this.id, this.label);

  final String id;
  final String label;

  static TaskPolicy? parse(String id) {
    if (id.isEmpty) return null;
    for (final policy in values) {
      if (policy.id == id) return policy;
    }
    throw FormatException('Unsupported schedule policy: $id');
  }
}

/// 一条任务 —— 后端 `ScheduleEntry`（`crates/dwo-host/src/schedule`）加上
/// `ScheduleEntryStatus` 里那几项快照值。
///
/// 后端那几支（`crates/dwo-host/src/host/schedule_api.rs`）：
/// - `schedule.list` / `.status` → 任务 + 下一次运行时间、正在跑的 run、
///   最近几次 run、绑定的会话、**实际生效的模型**（`跟随默认` 时就是这个）；
/// - `schedule.add` / `.update` → 建 / 改（更新用旧 `name` 定位，支持改名）；
/// - `schedule.pause` / `.resume` → active / paused；ended / blocked 不可切换；
/// - `schedule.run` → 立刻跑一次（`scheduled: false`，历史里记成 `手动`）；
/// - `schedule.history` → 某条任务（或不带任务 = 全部）的最近若干次；
/// - `schedule.delete` → 删掉。
///
/// 生产数据由 `schedule.list` / `schedule.history` 读取；[taskJobsMock] /
/// [taskRunsMock] 仅供显式测试 fixture 使用。
@immutable
class TaskJob {
  const TaskJob({
    required this.name,
    required this.projectId,
    required this.project,
    required this.prompt,
    required this.schedule,
    required this.sessionMode,
    required this.enabled,
    this.section,
    this.sessionId,
    this.sessionTitle,
    this.model,
    this.reasoning,
    this.policy,
    this.nextRunAt,
    this.lastRun,
    this.wire = const {},
    this.effectiveModel,
    this.when,
    this.status = '',
    this.creator = 'user',
    this.endedReason,
  });

  final TaskWhen? when;
  final String status;
  final String creator;
  final String? endedReason;
  TaskWhen get plannedWhen => when ?? TaskWhen.repeat(schedule);
  bool get canToggle =>
      status.isEmpty || status == 'active' || status == 'paused';
  String get statusLabel => DwoL10n.translate(switch (status) {
    'ended' => '已结束',
    'blocked' => '目标不可用',
    _ => enabled ? '已启用' : '已暂停',
  });

  /// 任务名（后端 `name`，也是 `schedule.*` 的键）。同一个项目里唯一。
  final String name;
  final Map<String, Object?> wire;
  final String? effectiveModel;
  String get key => taskKey(projectId, name);
  Map<String, Object?> get scope => taskScope(projectId);

  factory TaskJob.fromWire(Map<String, Object?> value, String projectName) {
    final job = jsonObject(value['entry']);
    final schedule = jsonObject(job['when']);
    final session = jsonObject(job['target']);
    final at = schedule['type'] == 'once'
        ? DateTime.parse(schedule['at'] as String).toLocal()
        : null;
    final recent = (value['activeRuns'] as List? ?? []).isNotEmpty
        ? value['activeRuns'] as List
        : value['recentRuns'] as List? ?? [];
    return TaskJob(
      name: job['name'] as String,
      projectId: value['projectId'] as String? ?? '',
      project: projectName,
      prompt: job['prompt'] as String,
      when: at == null ? null : TaskWhen.once(at),
      status: job['status'] as String,
      creator: job['creator'] as String? ?? 'user',
      endedReason: job['endedReason'] as String?,
      section: job['sectionId'] as String?,
      schedule: TaskSchedule(
        cron: schedule['cron'] as String? ?? '0 9 * * *',
        timezone: schedule['timezone'] as String? ?? 'local',
      ),
      sessionMode: session['type'] == 'session'
          ? TaskSessionMode.fixed
          : session['reuse'] == true
          ? TaskSessionMode.newOnce
          : TaskSessionMode.newEveryTime,
      sessionId: (session['sessionId'] ?? value['boundSessionId']) as String?,
      sessionTitle: session['title'] as String?,
      enabled: job['status'] == 'active',
      model: job['model'] as String?,
      reasoning: job['reasoning'] as String?,
      policy: TaskPolicy.parse(job['policy'] as String? ?? ''),
      nextRunAt: DateTime.tryParse(value['nextRunAt'] as String? ?? '')
          ?.toLocal(),
      lastRun: recent.isEmpty
          ? null
          : TaskRunStatus.parse(jsonObject(recent.first)['status'] as String),
      effectiveModel: value['effectiveModel'] as String?,
      wire: job,
    );
  }

  /// 归属项目（后端 `project_id`；这条任务建在哪个项目下）。
  final String projectId;
  final String project;

  /// 归属分区（后端 `section_id`，可空 —— 不挂分区也行）。
  final String? section;

  /// 任务指令（后端 `prompt`）：每次跑起来就是这条会话的第一句话。
  final String prompt;

  /// 周期触发的 cron 与时区；一次性时间保存在 [when]。
  final TaskSchedule schedule;

  /// 投递目标（后端 `target.type` / `target.reuse`）。
  final TaskSessionMode sessionMode;

  /// 固定或已复用的会话 ID（`target.sessionId` / `boundSessionId`）。
  final String? sessionId;
  final String? sessionTitle;

  /// 指定模型；空着 = 跟随默认（后端状态里会回实际生效的那个）。
  final String? model;

  /// 推理强度；空着 = 默认。
  final String? reasoning;

  /// 权限策略；空着 = 跟随默认。
  final TaskPolicy? policy;

  /// 开关（后端 `status == active`）。
  final bool enabled;

  /// 下次运行时间（后端 `next_run_at`）。停用的任务是 null —— 稿子里那张
  /// 暂停卡没有「下次运行」那行，就是这个 null。
  final DateTime? nextRunAt;

  /// 最近一次跑的结果（卡片上那个小状态点用得上）。
  final TaskRunStatus? lastRun;

  /// 卡片第二行：`dwoagent · 站会记录`。
  String get projectLabel => section == null ? project : '$project · $section';

  /// 卡片那颗胶囊里的计划。
  String get scheduleLabel => taskWhenLabel(plannedWhen);

  /// `运行` 那张卡里的三行。
  String get sessionLabel => switch (sessionMode) {
    TaskSessionMode.fixed =>
      sessionTitle ?? sessionId ?? DwoL10n.translate('未指定会话'),
    _ => DwoL10n.translate(sessionMode.label),
  };

  String get modelLabel =>
      model ?? effectiveModel ?? DwoL10n.translate('跟随默认模型');

  String get reasoningLabel => reasoning ?? DwoL10n.translate('默认');

  String get policyLabel => policy == null
      ? DwoL10n.translate('跟随默认')
      : DwoL10n.translate(policy!.label);

  /// 详情页那行元信息：`dwoagent · 站会记录`。
  ///
  /// 稿子那行是 `dwoagent · 站会记录 · 下次运行 2026-09-11 09:00` ——
  /// 这里用**绝对**时间（跟编辑器 `下次运行` 那行一个写法）；停用的任务后端
  /// 不给 `next_run_at`，那一段就不写。
  String metaLabel() => [
    projectLabel,
    if (nextRunAt case final next?)
      DwoL10n.current.isEnglish
          ? 'Next run ${taskAbsoluteLabel(next)}'
          : '下次运行 ${taskAbsoluteLabel(next)}',
  ].join(' · ');

  TaskJob copyWith({
    String? name,
    String? prompt,
    TaskSchedule? schedule,
    TaskSessionMode? sessionMode,
    bool? enabled,
    String? section,
    String? sessionId,
    String? sessionTitle,
    String? model,
    String? reasoning,
    TaskPolicy? policy,
    DateTime? nextRunAt,
    bool clearNextRun = false,
    TaskRunStatus? lastRun,
  }) => TaskJob(
    name: name ?? this.name,
    wire: wire,
    effectiveModel: effectiveModel,
    projectId: projectId,
    project: project,
    section: section ?? this.section,
    prompt: prompt ?? this.prompt,
    schedule: schedule ?? this.schedule,
    when: when,
    status: enabled == null ? status : (enabled ? 'active' : 'paused'),
    creator: creator,
    endedReason: endedReason,
    sessionMode: sessionMode ?? this.sessionMode,
    sessionId: sessionId ?? this.sessionId,
    sessionTitle: sessionTitle ?? this.sessionTitle,
    model: model ?? this.model,
    reasoning: reasoning ?? this.reasoning,
    policy: policy ?? this.policy,
    enabled: enabled ?? this.enabled,
    nextRunAt: clearNextRun ? null : (nextRunAt ?? this.nextRunAt),
    lastRun: lastRun ?? this.lastRun,
  );
}

/// 跑过的一次 —— 后端 `ScheduleRun`：
///
/// ```text
/// { name, status, scheduled, startedAt, finishedAt, sessionId, turnId,
///   dueAt, firedAt, late, finishReason }
/// ```
///
/// 桌面端这边只摊开列表要用的那几个：[index] 是「第几次」（历史里的序号，
/// 详情页 `第 12 次` 那个字），[duration] 由 `finished_at - started_at` 算。
@immutable
class TaskRun {
  const TaskRun({
    required this.job,
    required this.index,
    required this.status,
    required this.scheduled,
    required this.startedAt,
    this.duration,
    this.projectId = '',
    this.runId = '',
    this.sessionId,
    this.turnId,
    this.response = '',
    this.error,
    this.late = false,
    this.dueAt,
    this.firedAt,
    this.finishReason,
  });

  final bool late;
  final DateTime? dueAt;
  final DateTime? firedAt;
  final String? finishReason;
  String get statusLabel => late
      ? '${DwoL10n.translate(status.label)} · ${DwoL10n.translate('迟到')}'
      : DwoL10n.translate(status.label);

  final String job;
  final String projectId;
  final String runId;
  final String? sessionId;
  final String? turnId;
  final String response;
  final String? error;
  String get jobKey => taskKey(projectId, job);

  factory TaskRun.fromWire(Map<String, Object?> value, int index) {
    final start = DateTime.parse(
      (value['startedAt'] ?? value['firedAt'] ?? value['dueAt']) as String,
    ).toLocal();
    final finish = DateTime.tryParse(value['finishedAt'] as String? ?? '')
        ?.toLocal();
    return TaskRun(
      job: value['name'] as String,
      projectId: value['projectId'] as String? ?? '',
      runId: value['runId'] as String,
      index: index,
      status:
          TaskRunStatus.parse(value['status'] as String) ??
          (throw FormatException('未知任务状态: ${value['status']}')),
      scheduled: value['scheduled'] == true,
      startedAt: start,
      duration: finish?.difference(start),
      sessionId: value['sessionId'] as String?,
      turnId: value['turnId'] as String?,
      response: value['response'] as String? ?? '',
      error: value['error'] as String?,
      late: value['late'] == true,
      dueAt: DateTime.tryParse(value['dueAt'] as String? ?? '')?.toLocal(),
      firedAt: DateTime.tryParse(value['firedAt'] as String? ?? '')?.toLocal(),
      finishReason: value['finishReason'] as String?,
    );
  }
  final int index;
  final TaskRunStatus status;

  /// `scheduled`：定时跑的还是手动点的（历史里写 `定时` / `手动`）。
  final bool scheduled;

  final DateTime startedAt;

  /// 跑完的用时；还在跑是 null。
  final Duration? duration;

  String get sourceLabel => DwoL10n.translate(scheduled ? '定时' : '手动');

  TaskRun copyWith({
    String? projectId,
    TaskRunStatus? status,
    bool? scheduled,
    DateTime? startedAt,
    Duration? duration,
  }) => TaskRun(
    job: job,
    projectId: projectId ?? this.projectId,
    runId: runId,
    sessionId: sessionId,
    turnId: turnId,
    response: response,
    error: error,
    late: late,
    dueAt: dueAt,
    firedAt: firedAt,
    finishReason: finishReason,
    index: index,
    status: status ?? this.status,
    scheduled: scheduled ?? this.scheduled,
    startedAt: startedAt ?? this.startedAt,
    duration: duration ?? this.duration,
  );
}

/// 任务编辑器 / 详情里那个「项目」（后端 `project.list` 里的一项）。
class TaskProject {
  const TaskProject({
    required this.id,
    required this.name,
    this.sections = const [],
    this.sectionNames = const {},
    this.sectionColors = const {},
  });

  final String id;
  final String name;
  final List<String> sections;
  final Map<String, String> sectionNames;

  /// 分区 id → 分区色。任务卡片 / 甘特都用它，而不是项目色。
  final Map<String, Color> sectionColors;

  /// 分区显示名：`sectionNames[id]`，老数据没有 names 时退回 id。
  String? sectionLabel(String? sectionId) {
    if (sectionId == null || sectionId.isEmpty) return null;
    return sectionNames[sectionId] ?? sectionId;
  }

  /// 分区色；没挂分区或找不到颜色时由调用方决定兜底色。
  Color? sectionColor(String? sectionId) {
    if (sectionId == null || sectionId.isEmpty) return null;
    return sectionColors[sectionId];
  }
}

/// 后端 `project.list` 里分区颜色是 `#rrggbb`；解析失败退回默认分区灰。
Color taskSectionColorFromHex(String? value) {
  final raw = (value ?? '').trim().replaceFirst('#', '');
  final parsed = int.tryParse(raw, radix: 16);
  if (raw.length != 6 || parsed == null) return const Color(0xFF6B7280);
  return Color(0xFF000000 | parsed);
}

/// 一条可选的「对话」（新建任务里「继续的对话」那份列表；来自 `session.list`）。
@immutable
class TaskSession {
  const TaskSession({
    required this.id,
    required this.title,
    required this.updatedAt,
    this.running = false,
  });

  final String id;
  final String title;
  final DateTime updatedAt;
  final bool running;

  /// 列表里那行字：标题空了就退回 id。
  String get label => title.trim().isEmpty ? id : title;
}

/// 编辑器的草稿：还没落库的那份表单。
///
/// 每一格都对应后端的一个字段（见 [TaskJob] 上面那段），`新建任务` 与
/// `编辑` 走的是同一张表 —— 保存时一个走 `schedule.add`、一个走
/// `schedule.update`（见 `TasksController.saveDraft`）。
@immutable
class TaskDraft {
  const TaskDraft({
    this.name = '',
    this.projectId,
    this.section,
    this.cwd,
    this.prompt = '',
    this.cron = '0 9 * * *',
    this.timezone = 'local',
    this.sessionMode = TaskSessionMode.newEveryTime,
    this.sessionId,
    this.wire = const {},
    this.model,
    this.reasoning,
    this.policy = TaskPolicy.fullAccess,
    this.enabled = true,
    this.whenType = TaskWhenType.repeat,
    this.onceAt,
  });

  final TaskWhenType whenType;
  final DateTime? onceAt;

  final String name;
  final String? projectId;
  final String? section;

  /// 直接跑一个文件夹（后端 `--cwd`）；空着 = 项目 / 分区 / Work（全局）。
  final String? cwd;
  final String prompt;
  final String cron;
  final String timezone;
  final TaskSessionMode sessionMode;
  final String? sessionId;
  final Map<String, Object?> wire;
  final String? model;
  final String? reasoning;
  final TaskPolicy policy;
  final bool enabled;

  /// 从一条已有任务起草稿。
  ///
  /// 权限策略一律归到 `full_access`：编辑界面上没有这一行了，无人值守的任务
  /// 带 `confirm` 也跑不动（权限请求会被自动拒）。
  factory TaskDraft.of(TaskJob job) => TaskDraft(
    name: job.name,
    projectId: job.projectId,
    section: job.section,
    prompt: job.prompt,
    cron: job.schedule.cron,
    whenType: job.plannedWhen.isOnce ? TaskWhenType.once : TaskWhenType.repeat,
    onceAt: job.plannedWhen.at,
    cwd: job.wire['cwd'] as String?,
    timezone: job.schedule.timezone,
    sessionMode: job.sessionMode,
    sessionId: job.sessionId,
    wire: job.wire,
    model: job.model,
    reasoning: job.reasoning,
    policy: TaskPolicy.fullAccess,
    enabled: job.enabled,
  );

  /// 名字、指令、合法触发时间和投递目标齐全才允许保存。
  bool get valid =>
      name.trim().isNotEmpty &&
      prompt.trim().isNotEmpty &&
      cron.trim().isNotEmpty &&
      (whenType != TaskWhenType.once ||
          (onceAt != null &&
              (wire.isNotEmpty || onceAt!.isAfter(DateTime.now())))) &&
      (sessionMode != TaskSessionMode.fixed ||
          (sessionId?.trim().isNotEmpty ?? false));

  Map<String, Object?> toWire() {
    final entry = <String, Object?>{
      ...wire,
      'name': name.trim(),
      'prompt': prompt.trim(),
      'status': enabled ? 'active' : 'paused',
      'when': whenType == TaskWhenType.once
          ? TaskWhen.once(onceAt!).toWire()
          : TaskWhen.repeat(TaskSchedule(cron: cron, timezone: timezone))
                .toWire(),
      'sectionId': sessionMode == TaskSessionMode.fixed ? null : section,
      'cwd': sessionMode == TaskSessionMode.fixed ? null : cwd,
      'model': model,
      'reasoning': reasoning,
      'policy': policy.id,
      'target': sessionMode == TaskSessionMode.fixed
          ? {'type': 'session', 'sessionId': sessionId!.trim()}
          : {
              'type': 'new',
              'reuse': sessionMode == TaskSessionMode.newOnce,
              if (jsonObject(wire['target'] ?? {})['title'] != null)
                'title': jsonObject(wire['target'])['title'],
            },
    };
    if (sessionMode == TaskSessionMode.fixed) {
      entry.remove('sectionId');
      entry.remove('cwd');
    }
    return entry;
  }

  TaskDraft copyWith({
    String? name,
    String? projectId,
    String? section,
    bool clearSection = false,
    String? cwd,
    bool clearCwd = false,
    String? prompt,
    String? cron,
    String? timezone,
    TaskSessionMode? sessionMode,
    String? sessionId,
    String? model,
    bool clearModel = false,
    String? reasoning,
    bool clearReasoning = false,
    TaskPolicy? policy,
    bool? enabled,
    TaskWhenType? whenType,
    DateTime? onceAt,
  }) => TaskDraft(
    name: name ?? this.name,
    projectId: projectId ?? this.projectId,
    section: clearSection ? null : section ?? this.section,
    cwd: clearCwd ? null : cwd ?? this.cwd,
    prompt: prompt ?? this.prompt,
    cron: cron ?? this.cron,
    timezone: timezone ?? this.timezone,
    sessionMode: sessionMode ?? this.sessionMode,
    sessionId: sessionId ?? this.sessionId,
    wire: wire,
    model: clearModel ? null : (model ?? this.model),
    reasoning: clearReasoning ? null : (reasoning ?? this.reasoning),
    policy: policy ?? this.policy,
    enabled: enabled ?? this.enabled,
    whenType: whenType ?? this.whenType,
    onceAt: onceAt ?? this.onceAt,
  );
}

/// 执行历史一次显示几条（稿子那页 5 条 + `加载更多（3）`）。
const taskHistoryWindow = 5;

/// 列表页那份历史一次**拉**几条（后端 `schedule.history` 的 `limit`）：
/// 稿子那页一共 8 条（5 条 + `加载更多（3）`），就是这个数。
const taskHistoryLimit = 500;

/// 详情页那份历史一次拉几条（稿子 `每日站会摘要` 一共 12 条：4 + `加载更多（8）`）。
const taskRunLimit = 500;

String taskKey(String? projectId, String name) =>
    jsonEncode([projectId ?? '', name]);

/// 任务的 scope：`项目` / `Work`（全局）/ 一个路径（后端 `--cwd`）。
///
/// [cwd] 非空时优先 —— 编辑器里「选择文件夹…」的新建位置就落在那个目录。
Map<String, Object?> taskScope(String? projectId, {String? cwd}) =>
    cwd != null && cwd.isNotEmpty
    ? {'cwd': cwd}
    : projectId == null || projectId.isEmpty
    ? {'global': true}
    : {'projectId': projectId};
