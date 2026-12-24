part of 'tasks_controller.dart';

/// 发布提交结果，执行记录的订阅由应用层持有，任务页可以随时关闭。
final manualRunSubmissionsProvider =
    NotifierProvider<ManualRunSubmissions, ManualRunResult?>(
      ManualRunSubmissions.new,
    );

class ManualRunSubmissions extends Notifier<ManualRunResult?> {
  @override
  ManualRunResult? build() => null;

  void accepted(TaskRun run) => state = ManualRunResult(run.job, run: run);

  void rejected(String name, Object error) {
    final reason = switch (error) {
      DwoRpcException() => error.message,
      StateError() => error.message,
      UnsupportedError() => error.message,
      TimeoutException() => DwoL10n.translate('提交超时，请查看执行历史确认任务是否已启动'),
      _ => error.toString(),
    };
    state = ManualRunResult(name, submissionError: reason);
  }
}

/// Only submissions from this client are eligible. History is also refreshed
/// after accepting a run, so a fast completion before the RPC reply isn't lost.
final manualRunResultsProvider =
    NotifierProvider<ManualRunResults, ManualRunResult?>(ManualRunResults.new);

class ManualRunResult {
  const ManualRunResult(this.name, {this.run, this.submissionError});

  final String name;
  final TaskRun? run;
  final String? submissionError;

  bool get succeeded => run?.status == TaskRunStatus.completed;
}

String? taskRunHostKey(DaemonConnection? connection) {
  final profile = connection?.profile;
  if (profile == null) return null;
  return '${profile.id}|${profile.pairingHostId ?? profile.endpoint}';
}

class ManualRunResults extends Notifier<ManualRunResult?> {
  final _pending = <String, TaskRun>{};
  final _turns = <String>{};
  ProviderSubscription<TasksState>? _history;

  @override
  ManualRunResult? build() {
    ref.listen(manualRunSubmissionsProvider, (_, submission) {
      if (submission == null) return;
      final run = submission.run;
      if (run == null) {
        state = submission;
      } else {
        _track(run);
      }
    });
    var host = taskRunHostKey(ref.read(daemonConnectionProvider));
    ref.listen(daemonConnectionProvider, (_, next) {
      if (next == null) return;
      final key = taskRunHostKey(next);
      if (host != key) {
        _pending.clear();
        _turns.clear();
        _stopWatching();
        state = null;
      }
      host = key;
    });
    ref.listen(daemonEventsProvider, (_, next) {
      final event = next.asData?.value;
      if (event == null || event.name != 'schedule.run_recorded') return;
      if (_pending.containsKey(event.params['runId'])) {
        _rememberTurn(event.params['turnId'] as String?);
      }
    });
    return null;
  }

  void _track(TaskRun run) {
    if (run.scheduled || run.runId.isEmpty) return;
    _observe(run);
    if (_pending.isEmpty) return;
    // Keep the existing event listener and fallback poll alive off the tasks
    // page. No second polling loop or application-wide task inventory load.
    _history ??= ref.listen(tasksControllerProvider, (previous, next) {
      if (identical(previous?.runs, next.runs)) return;
      for (final run in next.runs) {
        if (_pending.containsKey(run.runId)) _observe(run);
      }
      // Deleting an entry also removes its history, including queued runs.
      _pending.removeWhere((_, run) => next.jobNamed(run.jobKey) == null);
      if (_pending.isEmpty) _stopWatching();
    });
  }

  void _observe(TaskRun run) {
    _rememberTurn(run.turnId);
    if (run.status == TaskRunStatus.queued ||
        run.status == TaskRunStatus.running) {
      _pending[run.runId] = run;
      return;
    }
    _pending.remove(run.runId);
    state = ManualRunResult(run.job, run: run);
  }

  void _stopWatching() {
    _history?.close();
    _history = null;
  }

  void _rememberTurn(String? id) {
    if (id == null || id.isEmpty) return;
    _turns.add(id);
    if (_turns.length > 200) _turns.remove(_turns.first);
  }

  /// Suppress the generic chat completion for this turn only. Older daemons
  /// don't send turn IDs, so only match a session while it is actually running.
  bool coversTurn(String? turnId, String? sessionId) {
    if (turnId != null && turnId.isNotEmpty) return _turns.contains(turnId);
    return sessionId != null &&
        _pending.values.any(
          (run) =>
              run.status == TaskRunStatus.running && run.sessionId == sessionId,
        );
  }
}
