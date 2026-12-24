import 'package:flutter/widgets.dart';

import '../../../l10n/dwo_l10n.dart';
import 'workspace.dart';

/// 侧栏顶部的两段范围（设计稿 `Scope Row` 的分段控件）。
///
/// 项目和会话现在都在 [sessions] 这一页里 —— 页内分「项目」「会话」两组：
/// 前者是挂着分区的项目树，后者是没有项目归属的那串会话（以前那条单独的
/// `Work` 段）。所以分段控件只剩这么两段。
enum ShellScope { sessions, inbox }

/// 侧栏列表的两种排法 —— 「项目」标题行那颗 `list-tree` 按钮切换。
///
/// - [sessions]（默认）：项目下面直接平铺会话，稿子 `01 Project` 那种；
/// - [sections]：按分区分组，稿子 `06 Overview` 那种。
enum ShellListMode { sessions, sections }

/// 侧栏那三项导航（`Tools` / `Tasks` / `Channels`）。
///
/// 它跟**看板页里那排页内导航**（[ShellBoardSection]）不是一回事：那是
/// 项目页自己的一层，切的是项目页里的哪一屏。
///
/// 跟 Tab 不是一回事：Tab（Titlebar 那条标签条）换的是**会话**，导航换的是
/// 整片工作区 —— 工具 / 任务 / 频道这类页。同一时刻最多一个：`ShellState.nav`
/// 非空时工作区画那一页，空着才画当前 Tab 的会话。
///
/// 三项都落了：`Tools`（`Tools Skills QxWvW` + `Skill Detail U6AWgS` +
/// `Popup · Add Skill ZEa5e`）、`Tasks`（`Tasks IvmHA` + `Task Editor aoz2Q` +
/// `Task Detail FvNBs`）、`Channels`（`Channels SeO3T` + `Channel Detail
/// q8I5E`）。三页各自管自己那几层（列表 ⇄ 详情 ⇄ 编辑器），壳层只负责换成
/// 哪一页（见 `ShellWorkSurface`）。
enum ShellNav { tools, tasks, channels }

/// 看板页（项目页）里那排页内导航（稿子 `Project Board` 的 `Proj Nav`）。
///
/// 三屏是一页：看板、会话、规则。
/// 排在最右那颗 `规划任务` **不在这个枚举里**：它标着 `↗`，点它跳出去开壳层
/// 已有的**规划任务页**（`Scheduled`）。
enum ShellBoardSection { board, sessions, rules }

/// 侧栏列表里的一行会话。
///
/// 会话可以挂**子会话**：稿子 `01 Project` 里那条 `bot` 行就是它上面那条会话的子会话，
/// 父会话行左侧的 `chevron-up` / `chevron-right` 点一下收起 / 展开这些子会话
/// （**展开指上、收起指右**，和分区行那两个图标不一样，别统一）。
/// 平铺时子会话**不缩进** —— 靠 `bot` 图标 + 紧跟父会话的顺序表达（稿子就是这样）。
/// 最后一轮回合的结果（后端 `lastTurnStatus`）。
enum ShellTurnResult { completed, failed, cancelled }

class ShellSession {
  const ShellSession({
    required this.id,
    required this.title,
    this.children = const [],
    this.expanded = true,
    this.boardExpanded = false,
    this.agent = false,
    this.running = false,
    this.compacting = false,
    this.finishedAgo,
    this.unread = false,
    this.turnResult,
    this.finishedAtMs,
    this.hasConversation = false,
    this.waitingPermission = false,
  });

  final String id;
  final String title;

  /// 子会话。
  final List<ShellSession> children;

  /// 子会话是否展开（父会话行左侧那个 chevron 的状态：展开 `chevron-up` / 收起 `chevron-right`）。
  final bool expanded;

  /// 看板里这一段子会话展着没开（卡片底下那颗 `N agent` 的 tag / 会话那屏的
  /// 行首箭头）：**和侧栏那棵树（[expanded]）各管各的** —— 两边互不相干。
  /// 看板默认收着，点一下才把子 agent 摊出来。
  final bool boardExpanded;

  /// 这条是子会话（Agent 跑起来的）→ 行首画 `bot`。
  final bool agent;

  /// 运行中 → 行尾 `loader-circle`（`$accent`）。
  final bool running;
  final bool compacting;

  /// **上次跑完到现在多久**（Inbox 那一支用它分桶 / 出时间标签）。
  ///
  /// 后端给的是绝对时间戳 `SessionStatusSnapshot.last_turn_finished_at_ms`，
  /// 在 snapshot 边界换算成相对值再喂进来 —— 跟 `running`（`active_turn_id`）
  /// 一样是「快照那一刻」的数；存成相对值，黄金图才不会随日历漂。
  /// 从没跑过是 null。
  final Duration? finishedAgo;

  /// 有新消息 → 行尾 7×7 的 `$accent` 圆点。
  final bool unread;

  /// 最后一轮的结果；null = 还没跑过或还没结束。
  final ShellTurnResult? turnResult;

  /// 最后一轮结束的绝对时间戳，和 [turnResult] 一起决定行尾状态点。
  final int? finishedAtMs;

  /// 已经有对话。
  final bool hasConversation;

  /// 有工具调用等待用户批准（会话清单里的 `waiting_permission` /
  /// `pendingApproval`）。**只算工具审批，不含问卷**。
  final bool waitingPermission;

  /// 算上所有层级的子会话，一共几条。
  int get totalCount =>
      children.fold(1, (sum, child) => sum + child.totalCount);

  ShellSession copyWith({
    String? title,
    bool? hasConversation,
    List<ShellSession>? children,
    bool? expanded,
    bool? boardExpanded,
    bool? running,
    bool? compacting,
    bool? unread,
    Duration? finishedAgo,
    ShellTurnResult? turnResult,
    int? finishedAtMs,
    bool? waitingPermission,
  }) => ShellSession(
    id: id,
    title: title ?? this.title,
    children: children ?? this.children,
    expanded: expanded ?? this.expanded,
    boardExpanded: boardExpanded ?? this.boardExpanded,
    agent: agent,
    running: running ?? this.running,
    compacting: compacting ?? this.compacting,
    finishedAgo: finishedAgo ?? this.finishedAgo,
    unread: unread ?? this.unread,
    turnResult: turnResult ?? this.turnResult,
    finishedAtMs: finishedAtMs ?? this.finishedAtMs,
    hasConversation: hasConversation ?? this.hasConversation,
    waitingPermission: waitingPermission ?? this.waitingPermission,
  );
}

/// 侧栏里的一个分区（稿子 `06 Overview` 的 `Section …` 行）。
///
/// 列表只表达 `Project → Section → Session`：稿子里 Section 和 Session 之间那层
/// `Topic …`（`#` 图标 + `↗`）不要了。
class ShellSection {
  const ShellSection({
    required this.id,
    required this.name,
    required this.color,
    required this.sessions,
    this.expanded = true,
  });

  final String id;
  final String name;

  /// 名字左边那颗 10×10 的点。稿子里四个分区依次是琥珀 / 蓝 / 紫 / 绿，
  /// 亮暗两套帧里是同一组色值，所以直接写死在这儿。
  final Color color;

  final List<ShellSession> sessions;

  /// 展开 / 收起。收起时只画分区那一行（`chevron-right`）。
  final bool expanded;

  /// 行尾的计数 —— 里面有多少条会话（含子会话）。
  int get count => sessions.fold(0, (sum, session) => sum + session.totalCount);

  ShellSection copyWith({
    String? name,
    Color? color,
    List<ShellSession>? sessions,
    bool? expanded,
  }) => ShellSection(
    id: id,
    name: name ?? this.name,
    color: color ?? this.color,
    sessions: sessions ?? this.sessions,
    expanded: expanded ?? this.expanded,
  );
}

/// 侧栏里的一个项目（`Project` 行 + 它的分区）。
class ShellProject {
  const ShellProject({
    required this.id,
    required this.name,
    required this.sections,
    this.pwd,
    this.expanded = true,
  });

  final String id;
  final String name;

  /// 项目根目录 —— 后端 `project.json` 的 `pwd`（绝对路径）。
  final String? pwd;

  final List<ShellSection> sections;

  /// 整个项目展开 / 收起（项目行**行首**那颗 chevron）。
  /// 收起时它下面的分区 / 会话全都不画（见 `ShellSidebar` 的 `_CollapseBox`）。
  final bool expanded;

  ShellProject copyWith({
    String? name,
    List<ShellSection>? sections,
    bool? expanded,
    String? pwd,
  }) => ShellProject(
    id: id,
    name: name ?? this.name,
    sections: sections ?? this.sections,
    pwd: pwd ?? this.pwd,
    expanded: expanded ?? this.expanded,
  );
}

/// 一条**没有项目归属**的会话。
///
/// 后端语义（`session.new` 既不带 `project_id` 也不带 `cwd`）：Host 在
/// `runtime/workspaces/<session-id>` 给这条会话建一个 managed workspace，
/// 并且**不写** Project assignment —— 也就是「不选择项目」。
/// 侧栏在 `Work` 范围下按 `未分类会话` 分组画这些行（稿子 `02 Work`）。
class ShellWorkSession {
  const ShellWorkSession({
    required this.id,
    required this.title,
    required this.workspace,
    this.children = const [],
    this.expanded = true,
    this.agent = false,
    this.running = false,
    this.compacting = false,
    this.hasConversation = false,
    this.finishedAgo,
    this.turnResult,
    this.finishedAtMs,
    this.waitingPermission = false,
  });

  /// 会话 id。后端的 SessionId 就是 `session-<uuid v4>`。
  final String id;

  final String title;

  /// managed workspace 的路径（相对 profile root：`runtime/workspaces/<session-id>`）。
  /// 绝对路径由 Host 把 profile root 拼在前面。
  final String workspace;

  /// 子会话（调起的子 Agent 会话树，和项目里的 [ShellSession.children] 同构）。
  final List<ShellWorkSession> children;

  /// 子会话是否展开（父会话行左侧 chevron：展开 `chevron-up` / 收起 `chevron-right`）。
  final bool expanded;

  /// 这条是子会话（子 Agent）→ 行首画 `bot`。
  final bool agent;

  /// 正在跑（`activeTurnId` 非空 / `phase: running`）—— 侧栏 `Work` 那一行的
  /// 右端挂转圈用，跟项目里的会话行（`_SessionRow`）同一颗、同一档。
  final bool running;
  final bool compacting;

  /// 已经有对话 —— 从 `Inbox` 点开这一行时，用于初始化 Tab 状态。
  final bool hasConversation;

  /// **上次跑完到现在多久**（Inbox 分桶 / 出时间标签用）。
  ///
  /// 跟 [ShellSession.finishedAgo] 同一个口径：后端给绝对时间戳，在
  /// snapshot 边界换成相对值。从没跑过是 null。
  final Duration? finishedAgo;

  /// 最后一轮的结果；和 [ShellSession.turnResult] 同一口径。
  final ShellTurnResult? turnResult;

  /// 最后一轮结束的绝对时间戳（行尾状态点用）。
  final int? finishedAtMs;

  /// 有工具调用等待用户批准（和 [ShellSession.waitingPermission] 同一口径）。
  final bool waitingPermission;

  /// 算上所有层级的子会话，一共几条。
  int get totalCount =>
      children.fold(1, (sum, child) => sum + child.totalCount);

  /// 转成 [ShellSession]（含整棵子会话树）：供 Inbox 分桶、置顶、搜索与打开会话共用。
  ShellSession toShell() => ShellSession(
    id: id,
    title: title,
    children: [for (final child in children) child.toShell()],
    expanded: expanded,
    agent: agent,
    running: running,
    compacting: compacting,
    hasConversation: hasConversation,
    finishedAgo: finishedAgo,
    turnResult: turnResult,
    finishedAtMs: finishedAtMs,
    waitingPermission: waitingPermission,
  );

  ShellWorkSession copyWith({
    String? title,
    List<ShellWorkSession>? children,
    bool? expanded,
    bool? agent,
    bool? running,
    bool? compacting,
    bool? hasConversation,
    Duration? finishedAgo,
    ShellTurnResult? turnResult,
    int? finishedAtMs,
    bool? waitingPermission,
  }) => ShellWorkSession(
    id: id,
    title: title ?? this.title,
    workspace: workspace,
    children: children ?? this.children,
    expanded: expanded ?? this.expanded,
    agent: agent ?? this.agent,
    running: running ?? this.running,
    compacting: compacting ?? this.compacting,
    hasConversation: hasConversation ?? this.hasConversation,
    finishedAgo: finishedAgo ?? this.finishedAgo,
    turnResult: turnResult ?? this.turnResult,
    finishedAtMs: finishedAtMs ?? this.finishedAtMs,
    waitingPermission: waitingPermission ?? this.waitingPermission,
  );
}

/// Tab 的类型（决定 16×16 图标）。
enum ShellTabKind {
  view,

  /// 会话（`message-square`）。
  session,

  /// 项目看板（`square-kanban`）。
  board,

  /// 还没开口的新会话（`message-square`）。
  newSession,
}

/// Titlebar 上的一个 Tab。
class ShellTab {
  const ShellTab({
    required this.id,
    required this.kind,
    required this.title,
    this.sessionId,
    this.projectId,
    this.hasConversation = false,
    this.model,
    this.reasoning,
    this.persistent = false,
    this.modelOverridden = false,
    this.target,
  });

  final WorkspaceTarget? target;
  String? get ownerId => target?.owner ?? sessionId;
  final String id;
  final ShellTabKind kind;
  final String title;

  /// 对应的会话；`board` / `newSession` 为空。
  final String? sessionId;

  /// 看板 Tab 挂的那个项目（只有 `kind == board` 有值）—— 工作区按它取数据。
  final String? projectId;

  /// 这个 Tab 里的会话是否已经有对话。
  final bool hasConversation;

  /// 「还没开口」的新会话 Tab 自己的模型草稿（只有 `newSession` 有值）。
  ///
  /// 空 = 跟随壳层当前值（目录还没到 / 老 daemon）。有值它就是这张 Tab 的
  /// 配置来源：从别的会话点 `+` 不会把那条会话的模型带进来，切走再切回来
  /// 也不会被隔壁那条会话的配置盖掉（见 `ShellController.configForTab`）。
  final String? model;

  /// 同上，推理档位。
  final ShellReasoning? reasoning;

  /// Session mode, or the choice for this draft before it gets a session ID.
  final bool persistent;

  /// Only an explicit choice should survive a change to the global default.
  final bool modelOverridden;

  ShellTab copyWith({
    String? title,
    bool? hasConversation,
    String? model,
    ShellReasoning? reasoning,
    bool? persistent,
    bool? modelOverridden,
    bool clearDraftConfig = false,
  }) => ShellTab(
    target: target,
    id: id,
    kind: kind,
    title: title ?? this.title,
    sessionId: sessionId,
    projectId: projectId,
    hasConversation: hasConversation ?? this.hasConversation,
    model: clearDraftConfig ? null : (model ?? this.model),
    reasoning: clearDraftConfig ? null : (reasoning ?? this.reasoning),
    persistent: persistent ?? this.persistent,
    modelOverridden:
        !clearDraftConfig && (modelOverridden ?? this.modelOverridden),
  );
}

/// 壳层里同一时刻只允许存在一个的浮层。
enum ShellPopup {
  none,
  userMenu,
  policy,
  model,

  /// 状态栏那圈上下文环点出来的用量明细（`Popup · Context`）。
  context,
  projectPicker,
  sectionPicker,

  /// 侧栏项目行 `⋯` 那张菜单（编辑改名 / 删掉项目）。
  projectMenu,

  /// 会话行右键那张菜单（改标题 / 重新生成标题 / 归档）。
  sessionMenu,
}

/// 上下文用量：ACP `usage_update` 的 `used` / `size` 占比（0~1）。
///
/// 没拿到用量的会话返回 null —— 壳层里各处自己决定退到哪儿去
/// （fixture 是那 24% 的演示值），环和浮层都从这儿取数。
double? contextFraction(Map<String, Object?>? usage) {
  final used = usage?['used'];
  final size = usage?['size'];
  if (used is! num || size is! num || size <= 0) return null;
  return (used / size).clamp(0.0, 1.0).toDouble();
}

/// fixture / 演示模式下的用量：没有真会话时也给环和浮层一个像样的数。
const fixtureContextUsage = <String, Object?>{'used': 240000, 'size': 1000000};

/// 大数写法：`280000` → `280k`、`1050000` → `1.05M`（用量浮层里那行）。
String formatTokenCount(num value) {
  String trimmed(double scaled) {
    final text = scaled.toStringAsFixed(2);
    return text.contains('.') ? text.replaceFirst(RegExp(r'\.?0+$'), '') : text;
  }

  final tokens = value.toDouble();
  if (tokens >= 1000000) return '${trimmed(tokens / 1000000)}M';
  if (tokens >= 1000) return '${trimmed(tokens / 1000)}k';
  return tokens.round().toString();
}

/// 壳层里同一时刻只允许存在一个的**对话框**。
///
/// 和浮层（[ShellPopup]）分开：浮层贴着触发控件往上弹，对话框是居中的模态。
/// 两者也互斥 —— 开着菜单又弹对话框，两块会一起盖在窗口上。
enum ShellDialog {
  /// 稿子 `Popup · New Project`（520 × 270）。
  newProject,

  /// 稿子 `Popup · New Section`（480 × 274）。中文文案按稿子写「新建分区」。
  newSection,

  /// 稿子 `Popup · Add Skill`（520 × 250）：定制页页头那只「添加」。
  addSkill,

  /// 看板列头那颗铅笔：`Popup · Section Settings`（480 宽，居中模态）。
  ///
  /// 和 [newSection] 是同一族（名称 + 颜色），差别是它改的是**已有的**那个分区
  /// —— 页脚多一颗「删除分区」，所以弹层要知道改的是谁（`dialogSectionId`）。
  sectionSettings,

  /// 项目行 `⋯` → 编辑：名称 + 工作目录。
  projectSettings,
}

/// 新建分区弹层里那排色板（稿子 `Popup · New Section` 的 `Swatches`）。
///
/// 前四个是现有分区的四色（进行中 / 待查看 / 待办 / 已完成），后两个是稿子
/// 多给的红 / 灰。
const shellSectionSwatches = <Color>[
  Color(0xFFB18CFF),
  Color(0xFFE0B062),
  Color(0xFF80B3FF),
  Color(0xFF6FD3A3),
  Color(0xFFE18383),
  Color(0xFF9CA3AF),
];

/// 后端在 `project.create` 里自动建的那个默认分区（`dwo-project`：
/// 名字 `默认`、颜色 `#6b7280`）。新建项目时照抄一份，项目才不是空的。
const shellDefaultSectionName = '默认';
const shellDefaultSectionColor = Color(0xFF6B7280);

/// 选择弹层里列的项目（稿子 `Popup · Project Picker` 的 5 条；侧栏的
/// `shellProjects` 是「已挂进会话的项目」，这里是可选项全集，两者不是一回事）。
const shellProjectCatalog = <String>[
  'dwoagent',
  'PhD_research',
  '某杨',
  '模拟卷',
  'newapi',
];

/// 模型面板的两级：推理档位 ⇄ 模型列表。
///
/// 两级共用同一个面板尺寸（240 × 221），内容一屏一屏往上推：
/// 模型列表从下面顶上来、把推理档位顶出去，选完再落回去（见 `ModelPopup`）。
/// 模型列表比面板高，所以在面板里滚。
enum ModelPanelStage { thinking, models }

/// Supported session permission modes.
enum ShellPolicy {
  fullAccess('完全访问', '不限制文件和网络访问'),
  confirm('确认', '执行前请求确认');

  const ShellPolicy(this.label, this.description);

  final String label;
  final String description;
}

/// Wire reasoning values are extensible (for example low/medium/xhigh). Keep the
/// four original quick choices without coercing other daemon values to auto.
/// An empty wire value represents "unset / model default" rather than a literal
/// `'auto'` effort, because most models reject `'auto'`.
@immutable
class ShellReasoning {
  const ShellReasoning._(this.name);

  static const none = ShellReasoning._('');
  static const auto = ShellReasoning._('auto');
  static const off = ShellReasoning._('off');
  static const high = ShellReasoning._('high');
  static const max = ShellReasoning._('max');
  static const values = [auto, off, high, max];

  factory ShellReasoning.fromWire(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty
        ? none
        : ShellReasoning._(trimmed);
  }

  final String name;

  bool get isUnset => name.isEmpty;

  @override
  bool operator ==(Object other) =>
      other is ShellReasoning && other.name == name;

  @override
  int get hashCode => name.hashCode;
}

extension ShellReasoningLabel on ShellReasoning {
  String get label => DwoL10n.current.reasoningLabel(name);
}

/// 模型列表里的一个 provider 分组。
class ShellModelProvider {
  const ShellModelProvider(this.name, this.models);

  final String name;
  final List<String> models;
}

/// 浮层锚点：触发控件的矩形（右键菜单传零宽的指针点）+ 面板内容。
@immutable
class ShellPopupAnchor {
  const ShellPopupAnchor({
    required this.popup,
    required this.rect,
    this.alignEnd = false,
    this.alignRight,
  });

  final ShellPopup popup;

  /// 触发控件在窗口坐标系里的矩形。
  final Rect rect;

  /// 面板右缘是否对齐 [alignRight]（没给就对齐 [rect] 右缘）。
  ///
  /// 项目行 `⋯` 用：菜单右缘对齐**项目行**（= 侧栏内容）的右缘，不按
  /// 按钮自己的右缘 —— 它右边还有看板 / 新建两颗按钮，按按钮对齐整张
  /// 菜单会伸进对话区。右键菜单的锚点是一个零宽的指针点，保持左对齐，
  /// 菜单才从指针**右边**展开（右对齐会从指针左边展开）。
  final bool alignEnd;

  /// [alignEnd] 时要对齐的窗口 x 坐标；null 时用 [rect].right。
  final double? alignRight;
}

// ══ mock 数据（与 `01 Project` 帧逐行一致）══════════════════════════════

const shellProjects = <ShellProject>[
  ShellProject(
    id: 'dwoagent',
    name: 'dwoagent',
    sections: [
      ShellSection(
        id: 'sec-doing',
        name: '进行中',
        color: Color(0xFFE0B062),
        sessions: [
          ShellSession(
            id: 's-implement',
            title: 'Implement desktop shell',
            running: true,
            hasConversation: true,
            // 稿子 `01 Project`：这条是父会话，下面那条 `bot` 是它的子会话。
            children: [
              ShellSession(
                id: 's-verify',
                title: 'Verify board interactions',
                agent: true,
                finishedAgo: Duration(minutes: 45),
                hasConversation: true,
              ),
            ],
          ),
          ShellSession(
            id: 's-audit',
            title: 'Audit sidebar actions',
            finishedAgo: Duration(hours: 5),
            hasConversation: true,
          ),
        ],
      ),
      ShellSection(
        id: 'sec-review',
        name: '待查看',
        color: Color(0xFF80B3FF),
        sessions: [
          ShellSession(
            id: 's-prototype',
            title: 'Prototype design review',
            finishedAgo: Duration(minutes: 8),
            unread: true,
            hasConversation: true,
          ),
        ],
      ),
      ShellSection(
        id: 'sec-todo',
        name: '待办',
        color: Color(0xFFB18CFF),
        expanded: false,
        sessions: [
          ShellSession(
            id: 's-rpc',
            title: 'Connect RPC transport',
            finishedAgo: Duration(days: 2),
          ),
          ShellSession(
            id: 's-tools',
            title: 'Wire tools & tasks',
            finishedAgo: Duration(days: 9),
          ),
          ShellSession(
            id: 's-channels',
            title: 'Channels 绑定流程',
            finishedAgo: Duration(days: 26),
          ),
          ShellSession(
            id: 's-settings',
            title: 'Settings 页面骨架',
            finishedAgo: Duration(days: 40),
          ),
        ],
      ),
      ShellSection(
        id: 'sec-done',
        name: '已完成',
        color: Color(0xFF6FD3A3),
        expanded: false,
        sessions: [
          ShellSession(
            id: 's-shell',
            title: 'Shell 壳层与浮层',
            finishedAgo: Duration(days: 120),
          ),
          ShellSession(
            id: 's-login',
            title: '登录 / 连接配置',
            finishedAgo: Duration(days: 400),
          ),
          // 这条从没跑过：Inbox 里落「更久远」，且不画时间标签。
          ShellSession(id: 's-theme', title: '主题双色板'),
        ],
      ),
    ],
  ),
];

const shellModelCatalog = <ShellModelProvider>[
  ShellModelProvider('deepseek', [
    'DeepSeek V4 Pro',
    'DeepSeek V4 Flash',
    'DeepSeek V4 Flash Vision',
    'DeepSeek V4.1 Flash',
  ]),
  ShellModelProvider('openai', ['GPT 5.6 Sol', 'GPT 5.6 Terra', 'GPT 5.5']),
  ShellModelProvider('grok', ['Grok 4.5', 'Grok 4.6']),
];
