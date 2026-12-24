import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../model/todo_models.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../settings/state/language_controller.dart';
import 'chat_runtime.dart';
import 'shell_controller.dart';

/// 某个会话派出去的子 Agent。
///
/// 参数是**父会话 id**，不是「当前聚焦的 Tab」—— 分屏里两个窗格各问各的，
/// 不会互相抢同一个父会话（之前只有一份、跟 activeTab 走，所以两个窗格都
/// 显示聚焦那一格的孩子）。
final childAgentsProvider =
    FutureProvider.family<List<ShellTodoAgent>, String?>((ref, parent) async {
      // 子 Agent 的「名称 · 状态」是这里拼好的；语言变了要重新取一遍，
      // 否则会保留切换前的旧文案。
      ref.watch(languageControllerProvider);
      final connection = ref.watch(daemonConnectionProvider);
      if (parent == null || connection == null) return const [];
      // Share the status stream with the sidebar, even on the local desktop.
      ref.watch(
        shellControllerProvider.select((s) => (s.projects, s.workSessions)),
      );
      final summaries = ref
          .read(shellControllerProvider.notifier)
          .sessionSummaries;
      return [
        for (final s in summaries)
          if (s.parentId == parent)
            ShellTodoAgent(
              prompt:
                  '${s.title} · ${DwoL10n.translate(s.waitingPermission
                      ? '等待确认'
                      : s.pendingQuestionnaireId != null
                      ? '等待回答'
                      : s.compacting
                      ? '整理上下文'
                      : s.running
                      ? '运行中'
                      : '空闲')}',
              dot: s.waitingPermission || s.pendingQuestionnaireId != null
                  ? ShellTodoDot.amber
                  : s.running
                  ? ShellTodoDot.accent
                  : ShellTodoDot.green,
              session: s.toShell(),
            ),
      ];
    });

/// Todo 两段的视图状态：各收各的、各关各的。
class ShellTodoView {
  const ShellTodoView({
    required this.todo,
    this.planCollapsed = true,
    this.planVisible = true,
  });

  final ShellTodo todo;

  /// 计划那段：收起时只剩一条 `Current: <进行中那步>  N left`。
  final bool planCollapsed;
  final bool planVisible;

  bool get showPlan => planVisible && todo.steps.isNotEmpty;
  bool get showAgents => todo.agents.isNotEmpty;

  ShellTodoView copyWith({
    ShellTodo? todo,
    bool? planCollapsed,
    bool? planVisible,
  }) => ShellTodoView(
    todo: todo ?? this.todo,
    planCollapsed: planCollapsed ?? this.planCollapsed,
    planVisible: planVisible ?? this.planVisible,
  );
}

/// 每个会话关掉的那条 `/status` 快照（sessionId → status messageId）。
///
/// 不放进 [ShellTodoView]：`ShellTodoController.build` 跟着当前会话重建，
/// 切一次 Tab 整个 view 就重置了，关掉的状态会跟着复活。这条 provider
/// 不依赖会话，切走再回来仍然记得；新的 `/status` 换了 id 才会再出现。
class DismissedStatuses extends Notifier<Map<String, String>> {
  @override
  Map<String, String> build() => const {};

  void dismiss(String sessionId, String statusId) {
    if (state[sessionId] == statusId) return;
    state = Map.unmodifiable({...state, sessionId: statusId});
  }
}

final dismissedStatusesProvider =
    NotifierProvider<DismissedStatuses, Map<String, String>>(
      DismissedStatuses.new,
    );

/// 会话页输入条顶上那两段的状态。
///
/// 桌面上先吃 mock（[shellTodoMock]）；接上后端之后数据换成这条会话（/子会话）
/// 的 plan + 它派出去的子 Agent，面板不用动。
class ShellTodoController extends Notifier<ShellTodoView> {
  ShellTodoController({this.initial});

  /// 单测 / 黄金图要喂一份自己的数据时用。
  final ShellTodoView? initial;

  @override
  ShellTodoView build() {
    if (initial != null) return initial!;
    // 跟着**本窗格**的会话走：分屏的窗格各自把 `activeAcpSessionProvider`
    // 换成自己那条，所以两个窗格各显示自己的 plan / 子 Agent。
    final parent = ref.watch(
      activeAcpSessionProvider.select((session) => session?.sessionId),
    );
    ref.watch(daemonConnectionProvider);
    ref.listen(
      activeAcpSessionProvider,
      (_, next) => state = state.copyWith(todo: _todo(parent)),
    );
    ref.listen(
      childAgentsProvider(parent),
      (_, next) => state = state.copyWith(todo: _todo(parent)),
    );
    return ShellTodoView(todo: _todo(parent));
  }

  ShellTodo _todo(String? parent) {
    final plan = ref.read(activeAcpSessionProvider)?.plan;
    final entries = plan?['entries'];
    return ShellTodo(
      steps: entries is List
          ? entries
                .whereType<Map>()
                .map(
                  (entry) => ShellTodoStep(
                    '${entry['content'] ?? ''}',
                    switch (entry['status']) {
                      'completed' => ShellTodoStepState.done,
                      'in_progress' => ShellTodoStepState.running,
                      'cancelled' => ShellTodoStepState.cancelled,
                      _ => ShellTodoStepState.pending,
                    },
                  ),
                )
                .toList()
          : const [],
      // Keep visible rows during a targeted inventory refresh.
      agents: ref.read(childAgentsProvider(parent)).value ?? const [],
    );
  }

  /// 计划那段的箭头：收起 / 展开。
  void togglePlan() =>
      state = state.copyWith(planCollapsed: !state.planCollapsed);

  /// 计划那段的 ×。
  void closePlan() => state = state.copyWith(planVisible: false);
}

final shellTodoProvider = NotifierProvider<ShellTodoController, ShellTodoView>(
  ShellTodoController.new,
);
