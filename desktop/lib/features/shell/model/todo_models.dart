import 'shell_models.dart';

/// 计划里一步的状态。
enum ShellTodoStepState { done, running, pending, cancelled }

/// 子 Agent 那颗点用哪个色 —— 只存角色，具体色值到主题里取（浅色 / 深色都对）。
enum ShellTodoDot { accent, green, amber, violet, red }

/// 计划里的一步。
class ShellTodoStep {
  const ShellTodoStep(this.text, this.state);

  final String text;
  final ShellTodoStepState state;
}

/// 派出去的一条子 Agent。
class ShellTodoAgent {
  const ShellTodoAgent({required this.prompt, required this.dot, this.session});

  /// 派给这条子 Agent 的 prompt —— 展开时行里显示的就是它。
  final String prompt;

  /// 行首那颗点。
  final ShellTodoDot dot;

  /// 行尾那颗箭头跳过去的会话（没挂会话就不画箭头）。
  final ShellSession? session;
}

/// 输入条卡片顶上那两段（稿子叫 `Plan`，我们的实现叫 Todo）的数据。
///
/// - **计划**：✓ 完成 / ● 进行中 / ◌ 待办，文字就是那一步；
/// - **子 Agent**：行首一颗彩点，右边是**派给它的那句 prompt**。
class ShellTodo {
  const ShellTodo({this.steps = const [], this.agents = const []});

  /// 计划（上面那段）。
  final List<ShellTodoStep> steps;

  /// 子 Agent（下面那段）。
  final List<ShellTodoAgent> agents;

  bool get isEmpty => steps.isEmpty && agents.isEmpty;

  /// 做完的步数 —— 收起那条里的 `7 left` 是拿它减出来的。
  int get done =>
      steps.where((step) => step.state == ShellTodoStepState.done).length;

  int get total => steps.length;

  /// 还剩下的（进行中那条也算「还没完」）。
  int get left => steps
      .where(
        (step) =>
            step.state != ShellTodoStepState.done &&
            step.state != ShellTodoStepState.cancelled,
      )
      .length;

  /// 收起时显示哪一条：正在跑的那一步。
  ShellTodoStep? get current {
    for (final step in steps) {
      if (step.state == ShellTodoStepState.running) return step;
    }
    return null;
  }
}

/// 桌面上先吃 mock：8 步、第 1 步已完成、第 2 步在跑，后面挂四条子 Agent。
/// 接上后端之后换成这条会话（/子会话）的 plan + 它派出去的子 Agent。
final shellTodoMock = ShellTodo(
  steps: const [
    ShellTodoStep('读设计稿：Project Board ebpEV / 其余四屏', ShellTodoStepState.done),
    ShellTodoStep(
      '补 token：DwoColors.boardCard / boardNavSelected、board metrics、board 字级',
      ShellTodoStepState.running,
    ),
    ShellTodoStep(
      '壳层：board Tab（ShellTab.projectId + openBoard）、工作区出看板页、侧栏那颗入口',
      ShellTodoStepState.pending,
    ),
    ShellTodoStep('看板页：面包屑 / 页头 / 页内导航 / 四列看板', ShellTodoStepState.pending),
    ShellTodoStep('会话 / 规则两屏', ShellTodoStepState.pending),
    ShellTodoStep('四列拖拽落位（松手改挂分区）+ 计数跟着动', ShellTodoStepState.pending),
    ShellTodoStep('黄金图与页面测试', ShellTodoStepState.pending),
    ShellTodoStep('接 RPC（board.* 还没定）', ShellTodoStepState.pending),
  ],
  agents: [
    ShellTodoAgent(
      prompt: '看板四列按稿子铺出来：列宽、卡片、＋新建会话，两端渐隐',
      dot: ShellTodoDot.accent,
      session: _verify,
    ),
    ShellTodoAgent(
      prompt: 'channels 页的收藏 / 置顶交互，跟着 tools 页那套行',
      dot: ShellTodoDot.green,
      session: _audit,
    ),
    ShellTodoAgent(
      prompt: '会话列表的分组与筛选交互',
      dot: ShellTodoDot.amber,
      session: _channels,
    ),
    ShellTodoAgent(
      prompt: '规则页编辑态 / 只读态同一个框，别让字挪位',
      dot: ShellTodoDot.violet,
      session: _settings,
    ),
  ],
);

/// 在 mock 会话树里按 id 拽一条会话出来（侧栏里那条子会话）。
ShellSession? _sessionById(String id) {
  ShellSession? walk(List<ShellSession> list) {
    for (final session in list) {
      if (session.id == id) return session;
      final hit = walk(session.children);
      if (hit != null) return hit;
    }
    return null;
  }

  for (final project in shellProjects) {
    for (final section in project.sections) {
      final hit = walk(section.sessions);
      if (hit != null) return hit;
    }
  }
  return null;
}

final _verify = _sessionById('s-verify');
final _audit = _sessionById('s-audit');
final _channels = _sessionById('s-channels');
final _settings = _sessionById('s-settings');
