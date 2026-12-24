/// 会话对话（chat）的数据模型 —— 稿子 `Session Chat JEYDx8` 的 `Chat Body`，
/// 形态取自 `Chat States GVnqjL`（`会话 · 对话全状态`）。
///
/// 一轮对话的形状：
///
/// 1. **用户消息**（`S1`）：右对齐气泡，短句自适应、长句在 520 处换行；
///    一轮可以先由用户开题，中途再插几条 steer（也是用户消息）。
/// 2. **工作过程**：助手在最终回答之前干的所有事 ——
///    过程组（`S3`：一行摘要折起来，展开是「思考 / 读取 / 编辑 / 运行」逐条
///    列出（`S3 L1`），每条再展开才是自己的正文：思考全文、diff、终端输出
///    （`S3 Full`）），以及它在中途写下的正文（中间回答）。
/// 3. **最终回答**：这一轮最后那段正文 —— 只有它是「回答」。
///
/// 所以这里没有「一条消息一个 role」那种模型：助手那条消息是**一串块**，
/// 正文与过程组按顺序排。渲染时一轮只有**一个**「工作过程」：中间正文、
/// 工具段落和 steer 消息按时间顺序收在它里面（展开才铺开），收起时
/// steer 气泡留在外面，只有最后那段正文作为回答。
library;

import 'composer_models.dart';
import '../../../l10n/dwo_l10n.dart';

/// 用户消息的编辑请求。正文和附件一起带回输入条，发送时整体替换原消息。
typedef EditUserMessageCallback = Future<void> Function({
  required String turnId,
  required String messageId,
  required String text,
  required List<ShellAttachment> attachments,
  required bool isCurrentTurn,
  required int laterTurnCount,
});

/// 从某一条用户 prompt fork 一条新会话。分支上下文包含这条 prompt，
/// 不包含它之后的回答或 steer。
typedef ForkUserMessageCallback = Future<void> Function({
  required String turnId,
  required String messageId,
});

/// 打开气泡胶囊指向的来源会话。
typedef OpenSessionCallback = Future<void> Function(String sessionId);

/// 按需拉取单轮完整详情（思考全文、终端输出、diff 补丁、大图字节）。
typedef HydrateTurnCallback = Future<void> Function(
  String turnId, {
  List<String> extraTurnIds,
});

/// 超长会话（>500 轮）滚近更早边界时按 100 轮一页拉取轻量主干。
typedef LoadOlderSpineCallback = Future<void> Function();

/// diff 里一行的种类 —— 决定这一行的底色（增删只靠底色区分，行首不挂 `+`/`-`）。
enum ShellChatDiffKind { context, added, removed }

/// diff 里的一行（稿子 `S3f Edit1 Diff R0…R5`）。
class ShellChatDiffLine {
  const ShellChatDiffLine(this.kind, this.text, {this.oldLine, this.newLine});

  final int? oldLine;
  final int? newLine;

  final ShellChatDiffKind kind;

  /// 代码本身（不含行首那个符号）。
  final String text;

  /// 复制到剪贴板时挂在行首的 `+` / `-`。
  ///
  /// 界面上不再画这一格（增删只看行底颜色），但复制出去的文本仍要能认出
  /// 改动方向，所以这一格留在字符串里。
  String get sign => switch (kind) {
    ShellChatDiffKind.context => ' ',
    ShellChatDiffKind.added => '+',
    ShellChatDiffKind.removed => '-',
  };
}

/// 终端的一行输出（稿子 `S3f Terminal Out0…Out2`）。
class ShellChatOutputLine {
  const ShellChatOutputLine(this.text, {this.dim = true});

  final String text;

  /// 灰一行（`$text-2`）还是正常文字色（`$text`）—— 稿子里进度行是灰的，
  /// 最后那句 `test result: ok…` 是正常色。
  final bool dim;
}

/// 过程组里的一条工具调用。
sealed class ShellChatTool {
  const ShellChatTool();

  /// 行首那个动词（`思考` / `读取` / `编辑`）。
  String get name;
}

/// 轨迹左列按时间排列的记录，正文和终端输出仍按需加载。
sealed class ShellChatStep {
  int? get recordedAtMs;
}

/// 思考（`思考 ›`）：展开是思考全文，左边压一条 2 宽的竖线。
/// [body] 为空表示还没有内容（流式中）—— 这时整条**不出 chevron**，
/// 也就不能展开。
class ShellChatThink extends ShellChatTool implements ShellChatStep {
  // Keep the public body argument while also supporting a deferred source.
  const ShellChatThink({
    String? body,
    this.running = false,
    this.id,
    this.recordedAtMs,
  })
    // ignore: prefer_initializing_formals
    : _body = body,
       _loadBody = null,
       pageCount = null,
       pageAt = null;
  const ShellChatThink.lazy(
    this._loadBody, {
    this.running = false,
    this.id,
    this.recordedAtMs,
  }) : _body = null,
       pageCount = null,
       pageAt = null;
  const ShellChatThink.paged(
    this._loadBody, {
    required this.pageCount,
    required this.pageAt,
    this.id,
    this.recordedAtMs,
    this.running = false,
  }) : _body = null;

  final String? id;
  @override
  final int? recordedAtMs;
  final String? _body;
  final String Function()? _loadBody;
  final int Function()? pageCount;
  final String Function(int index)? pageAt;
  String? get body => _body ?? _loadBody?.call();
  String? get previewText {
    if (!hasPagedBody) return body;
    return bodyPageCount > 0 ? bodyPageAt(0) : null;
  }

  bool get hasBody => _body != null || _loadBody != null || bodyPageCount > 0;
  bool get hasPagedBody => pageCount != null && pageAt != null;
  int get bodyPageCount =>
      pageCount?.call() ?? (body?.isNotEmpty == true ? 1 : 0);
  String bodyPageAt(int index) {
    if (pageAt case final load?) return load(index);
    if (index != 0) throw RangeError.index(index, [body]);
    return body ?? '';
  }

  /// The thought stream is still arriving. The chat keeps this item visible
  /// initially while live; manual collapse wins. Completion folds it immediately.
  final bool running;

  @override
  String get name => '思考';
}

/// 读取：文件名直接可见，完整路径供悬浮查看；图片可展开缩略图。
class ShellChatRead extends ShellChatTool {
  const ShellChatRead(this.path, {this.mimeType});

  final String path;
  final String? mimeType;

  bool get isImage =>
      (mimeType?.startsWith('image/') ?? false) ||
      RegExp(
        r'\.(png|jpe?g|gif|webp|bmp|wbmp|avif|svg)$',
        caseSensitive: false,
      ).hasMatch(path);

  @override
  String get name => '读取';
}

/// 编辑（`编辑 crates/…/store.rs ›`）：展开是那个文件的 diff。
class ShellChatEdit extends ShellChatTool implements ShellChatStep {
  const ShellChatEdit({
    required this.path,
    this.recordedAtMs,
    this.diff = const [],
    this.reviewDiff,
    this.addedLines,
    this.removedLines,
    this.running = false,
    this.verb = '编辑',
    this.failed = false,
  });

  final String path;
  @override
  final int? recordedAtMs;
  final List<ShellChatDiffLine> diff;

  /// Unified hunks with surrounding context for the trajectory review.
  /// The compact chat card continues to render changed lines only.
  final List<ShellChatDiffLine>? reviewDiff;
  final int? addedLines;
  final int? removedLines;
  final bool running;
  final String verb;
  final bool failed;

  int get effectiveAddedLines =>
      addedLines ??
      diff.where((line) => line.kind == ShellChatDiffKind.added).length;

  int get effectiveRemovedLines =>
      removedLines ??
      diff.where((line) => line.kind == ShellChatDiffKind.removed).length;

  bool get hasDiff =>
      diff.isNotEmpty || effectiveAddedLines > 0 || effectiveRemovedLines > 0;

  @override
  String get name => verb;
}

class ShellChatPlan extends ShellChatTool {
  const ShellChatPlan({
    required this.updating,
    this.failed = false,
    this.creating = false,
  });

  final bool updating;
  final bool failed;
  final bool creating;

  @override
  // A failed todo request is still the same user-facing operation. Failure is
  // deliberately kept as metadata for callers, but never becomes a noisy
  // second label in the transcript.
  String get name => updating ? (creating ? '模型写计划' : '模型编辑了计划') : '模型查看了计划';
}

/// 运行（终端项）：默认折叠为「终端图标 + summary + 小箭头」，展开后显示
/// `$ <command>`（点击命令可完整展开多行）+ 终端输出 + 页脚状态栏。
class ShellChatRun extends ShellChatTool implements ShellChatStep {
  const ShellChatRun({
    required this.command,
    this.recordedAtMs,
    this.summary,
    List<ShellChatOutputLine> output = const [],
    this.loadOutput,
    this.running = false,
    bool? foregroundRunning,
    this.elapsed,
    this.exitCode,
    this.terminalId,
    // Preserve the public output argument used by transcript fixtures.
    // ignore: prefer_initializing_formals
  }) : _output = output,
       foregroundRunning = foregroundRunning ?? running;

  final String command;
  @override
  final int? recordedAtMs;

  /// `run_task` 的简短摘要；为空（如旧历史记录）时回退展示单行压缩后的 [command]。
  final String? summary;
  final List<ShellChatOutputLine> _output;
  final List<ShellChatOutputLine> Function()? loadOutput;
  List<ShellChatOutputLine> get output => loadOutput?.call() ?? _output;

  /// 底层终端进程是否仍在运行（决定展开后的输出流与页脚 `运行中…`）。
  final bool running;

  /// 当前 `run_task` 调用自身是否仍在前台等待（已转入后台的终端为 `false`，
  /// 收进过程组而不再钉在折叠组外）。
  final bool foregroundRunning;

  /// 跑完用了多久（页脚右边那个 `0.61s`）。
  final Duration? elapsed;

  /// 退出码（页脚左边那个 `exit 0`）；运行中为空。
  final int? exitCode;

  /// 这条命令对应的 daemon 终端。
  final String? terminalId;

  @override
  String get name => '运行';

  /// 折叠行展示文字：优先 [summary]，否则压缩为单行的 [command]。
  String get displayTitle {
    final trimmed = summary?.trim();
    if (trimmed != null && trimmed.isNotEmpty) return trimmed;
    final compact = command.replaceAll(RegExp(r'\s+'), ' ').trim();
    return compact.isEmpty ? tr('运行命令') : compact;
  }

  /// 页脚左边那截状态：跑完是 `exit 0`（没有退出码就退成 `完成`），
  /// 运行中是 `运行中…`。
  String get status {
    if (running) return tr('运行中…');
    if (exitCode case final code?) return 'exit $code';
    return tr('完成');
  }

  /// 页脚右边那截耗时（`0.58s`）；不知道用了多久就为空 —— 那右边不画。
  String? get elapsedLabel {
    if (elapsed case final elapsed?) {
      return '${(elapsed.inMilliseconds / 1000).toStringAsFixed(2)}s';
    }
    return null;
  }
}

/// 对**已经在对话里出现过**的终端再做一次操作（查看进度 / 写入输入 / 停止）。
///
/// 每次操作保留独立的一行，按实际发生顺序展示。
class ShellChatTerminalRef extends ShellChatTool implements ShellChatStep {
  const ShellChatTerminalRef({
    required this.terminalId,
    this.recordedAtMs,
    this.summary,
    this.command = '',
    this.verb = '查看终端',
    List<ShellChatOutputLine> output = const [],
    this.loadOutput,
    // ignore: prefer_initializing_formals
  }) : _output = output;

  /// daemon 的 `terminal_id`。
  final String terminalId;
  @override
  final int? recordedAtMs;

  /// 关联终端的可读摘要（如 `性能采样`）。
  final String? summary;

  /// 原命令（查看/杀死时悬浮展示）或要写入的内容（交互终端输入）。
  final String command;

  /// 行首操作：`列出终端` / `查看终端` / `交互终端` / `杀死终端`。
  final String verb;

  final List<ShellChatOutputLine> _output;
  final List<ShellChatOutputLine> Function()? loadOutput;
  List<ShellChatOutputLine> get output => loadOutput?.call() ?? _output;

  bool get isInteractive => verb == '交互终端' || verb == '输入终端';

  String? get displayTarget {
    if (verb == '列出终端') return null;
    final trimmed = summary?.trim();
    if (trimmed != null && trimmed.isNotEmpty) return trimmed;
    if (terminalId.isNotEmpty) return terminalId;
    if (!isInteractive) {
      final compact = command.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (compact.isNotEmpty) return compact;
    }
    return null;
  }

  @override
  String get name => verb;
}

/// 等确认的一条工具（`Confirm` 模式）：卡片上给它 `拒绝` / `允许` 两颗。
///
/// **只有 `Confirm` 模式**才把它画成卡片（`chat_body.dart` 里按策略过滤，
/// `Full Access` 下这条整个不出现 —— 该模式下本来就不会问）。
class ShellChatApproval extends ShellChatTool {
  const ShellChatApproval({
    required this.detail,
    this.toolName = '运行',
    this.requestKey,
    this.onRespond,
  });

  final String? requestKey;
  final Future<void> Function(bool allow)? onRespond;

  /// 要执行的那一行（命令 / 路径），等宽显示。
  final String detail;

  /// 行首那个动词（`运行` / `编辑`）。
  final String toolName;

  @override
  String get name => toolName;
}

class ShellChatGenericTool extends ShellChatTool {
  const ShellChatGenericTool({
    required this.title,
    required this.status,
    required this.body,
  });
  final String title;
  final String status;
  final String body;
  @override
  String get name => title;
}

/// A familiar user-facing operation, with raw details available on demand.
class ShellChatActivity extends ShellChatTool {
  const ShellChatActivity({
    required this.title,
    required this.category,
    this.target,
    this.sessionId,
    this.settings = const {},
    this.detail = '',
    this.running = false,
    this.expandable,
    this.replies = const [],
  });

  final String title;
  final String category;

  /// 行内紧跟标题的可读对象（例如子会话标题、目标会话名、远端工具名或等待对象）。
  final String? target;

  /// 关联的子会话或目标会话 ID（用于打开会话或从壳层解析实时会话标题）。
  final String? sessionId;

  /// 附加配置项（例如 subagent 的 `model` / `reasoning` / `readonly` / `fork`）。
  final Map<String, String> settings;
  final String detail;
  final bool running;
  final bool? expandable;

  /// Results returned by check/wait stay attached to the normal activity
  /// row. Only the trajectory projects them into the originating conversation.
  final List<ShellChatSessionMessage> replies;

  bool get canExpand =>
      expandable ?? (detail.isNotEmpty || settings.isNotEmpty);

  @override
  String get name => title;
}

/// 一轮内按时间排列的内容：助手正文、过程组和后续用户消息。
sealed class ShellChatBlock {
  const ShellChatBlock();
}

/// A reference to a saved page. The actual definition lives once, outside
/// the transcript, and each reference opens the current session copy.
class ShellChatPageLink extends ShellChatBlock {
  const ShellChatPageLink({
    required this.session,
    required this.id,
    required this.title,
    required this.action,
  });
  final String session, id, title, action;
}

/// Who produced a user bubble. `null` is the human at the keyboard; the
/// non-null values drive the small tag above the text.
enum ShellChatUserSource {
  questionnaire,
  sessionPrompt,
  sessionResult,
  sessionSystemStatus,
}

/// 执行中追加的独立用户消息，保留原始 messageId 和自己的附件。
class ShellChatUserMessage extends ShellChatBlock {
  const ShellChatUserMessage({
    required this.id,
    required this.text,
    this.recordedAtMs,
    this.label,
    this.labelSource,
    this.relaySessionId,
    this.attachments = const [],
    this.truncated = false,
  });

  final String id;
  final String text;
  final int? recordedAtMs;

  /// 气泡顶上那行小标签的文案（如「问卷回答」）；普通消息为空。
  final String? label;

  /// 标签的来源；决定胶囊的图标和「提问 / 回答」后缀。
  final ShellChatUserSource? labelSource;

  /// 来源会话 id；点击胶囊时用它跳转。
  final String? relaySessionId;
  final List<ShellAttachment> attachments;
  final bool truncated;
}

/// Direction of a message exchanged between two topics (A2A).
enum ShellSessionMessageDirection { sent, received }

/// How a session message was produced: a plain send, or the first prompt of a
/// freshly spawned subagent (rendered as `Agent 分配子会话`).
enum ShellSessionMessageKind { send, spawn, completed }

/// 会话之间的消息：和工具行一样放在转录里，不画成用户气泡。
///
/// 展开可以看到这条消息的 prompt 和对面会话的模型设置；标题带下划线，
/// 点开跳到对面那个话题。
class ShellChatSessionMessage extends ShellChatBlock {
  const ShellChatSessionMessage({
    required this.direction,
    this.recordedAtMs,
    required this.sessionId,
    required this.title,
    required this.text,
    this.kind = ShellSessionMessageKind.send,
    this.isSubagent = false,
    this.roundId,
    this.isReply = false,
    this.settings = const {},
  });

  final ShellSessionMessageDirection direction;
  final int? recordedAtMs;
  final ShellSessionMessageKind kind;
  final bool isSubagent;
  final String? roundId;
  final bool isReply;
  final String sessionId;
  final String title;
  final String text;

  /// 展开面板里的设置（`model` / `reasoning`）。
  final Map<String, String> settings;
}

/// 工具流里的占位：组装块时会被换成 [ShellChatSessionMessage]。
class ShellChatSessionMessageTool extends ShellChatTool {
  const ShellChatSessionMessageTool(this.message, {this.reply});

  final ShellChatSessionMessage message;
  final ShellChatSessionMessage? reply;

  @override
  String get name => message.title;
}

/// 一段助手正文（稿子 `A1 Text` / `A2 Text`）：不用气泡，撑满内容列。
class ShellChatParagraph extends ShellChatBlock implements ShellChatStep {
  const ShellChatParagraph(
    this.text, {
    this.id,
    this.recordedAtMs,
    this.forkable = true,
    this.truncated = false,
  });

  final String text;

  /// Durable assistant message id; used as an answer-level fork boundary.
  final String? id;
  @override
  final int? recordedAtMs;
  final bool forkable;
  final bool truncated;
}

/// A system event rendered inline in the transcript.
///
/// Unlike [ShellChatParagraph] this is never an assistant answer. Normal
/// notices render as one icon + label row; terminal errors additionally expose
/// a compact detail card.
class ShellChatNotice extends ShellChatBlock {
  const ShellChatNotice({
    required this.id,
    required this.category,
    required this.level,
    this.turnId,
    this.data = const {},
    this.text,
  });

  final String id;
  final String category;
  final String level;
  final String? turnId;
  final Map<String, Object?> data;

  /// Legacy daemon text used only when [category] is unknown.
  final String? text;

  bool get isError =>
      level == 'error' ||
      const {
        'compaction_failed',
        'model_retry_exhausted',
        'turn_failed',
        'daemon_error',
      }.contains(category);
}

/// A notice carried inside a process group.
///
/// Transient notices (compaction progress, retries, image fallbacks) should not
/// interrupt the answer once the agent keeps working. The presenter folds them
/// into the surrounding [ShellChatToolGroup]; expanding 工作过程 reveals the
/// same line that used to sit as a standalone block.
class ShellChatNoticeTool extends ShellChatTool {
  const ShellChatNoticeTool(this.notice);

  final ShellChatNotice notice;

  @override
  String get name => notice.category;
}

/// 过程组（稿子 `Tool Group`）：一行摘要 + 逐条列出的工具。
class ShellChatToolGroup extends ShellChatBlock {
  const ShellChatToolGroup(this.tools, {this.liveSummary});

  final List<ShellChatTool> tools;

  /// 运行中时摘要行显示的是**实时进度**（稿子
  /// `S3 Run Header Text`：`运行中，已读取 1 个文件，正在运行 cargo test`），
  /// 不再是那几个计数 —— 给到它就盖掉 [summary]。
  final String? liveSummary;

  bool get running => tools.any(
    (tool) =>
        (tool is ShellChatThink && tool.running) ||
        (tool is ShellChatEdit && tool.running) ||
        (tool is ShellChatRun && tool.foregroundRunning) ||
        (tool is ShellChatActivity && tool.running) ||
        (tool is ShellChatGenericTool && tool.status == 'in_progress'),
  );

  /// 摘要行文案（稿子 `思考 2 次，读取 2 个文件，编辑 2 个文件，运行 1 条命令`）。
  ///
  /// 按工具条数拼，一条都没有的那类不出现。
  String get summary {
    final subagentMessages = tools.whereType<ShellChatSessionMessageTool>();
    final spawnCount = subagentMessages
        .where((tool) => tool.message.kind == ShellSessionMessageKind.spawn)
        .length;
    final completedCount = subagentMessages
        .where((tool) => tool.message.kind == ShellSessionMessageKind.completed)
        .length;
    if (liveSummary case final live?) {
      if (completedCount == 0) return live;
      return '$live，${tr('子会话完成 # 次').replaceFirst('#', '$completedCount')}';
    }
    final parts = <String>[];
    void add<T extends ShellChatTool>(String pattern) {
      final count = tools.whereType<T>().length;
      if (count > 0) {
        parts.add(tr(pattern).replaceFirst('#', '$count'));
      }
    }

    add<ShellChatThink>('思考 # 次');
    add<ShellChatRead>('读取 # 个文件');
    add<ShellChatEdit>('编辑 # 个文件');
    add<ShellChatPlan>('计划 # 次');
    add<ShellChatRun>('运行 # 条命令');
    final referenceChecks = tools
        .whereType<ShellChatTerminalRef>()
        .where((ref) => ref.verb == '查看终端' || ref.verb == '列出终端')
        .length;
    if (referenceChecks > 0) {
      parts.add(tr('查看终端 # 次').replaceFirst('#', '$referenceChecks'));
    }
    final interactiveCount = tools
        .whereType<ShellChatTerminalRef>()
        .where((ref) => ref.verb == '交互终端' || ref.verb == '输入终端')
        .length;
    if (interactiveCount > 0) {
      parts.add(tr('交互终端 # 次').replaceFirst('#', '$interactiveCount'));
    }
    final killCount = tools
        .whereType<ShellChatTerminalRef>()
        .where((ref) => ref.verb == '杀死终端' || ref.verb == '杀掉终端')
        .length;
    if (killCount > 0) {
      parts.add(tr('杀死终端 # 次').replaceFirst('#', '$killCount'));
    }
    add<ShellChatApproval>('待确认 # 条');
    add<ShellChatGenericTool>('工具 # 次');
    if (spawnCount > 0) {
      parts.add(tr('分配子会话 # 次').replaceFirst('#', '$spawnCount'));
    }
    if (completedCount > 0) {
      parts.add(tr('子会话完成 # 次').replaceFirst('#', '$completedCount'));
    }
    final relayCount = subagentMessages.length - spawnCount - completedCount;
    if (relayCount > 0) {
      parts.add(tr('会话消息 # 条').replaceFirst('#', '$relayCount'));
    }
    for (final category
        in tools
            .whereType<ShellChatActivity>()
            .map((t) => t.category)
            .toSet()) {
      final count = tools
          .whereType<ShellChatActivity>()
          .where((t) => t.category == category)
          .length;
      parts.add(
        DwoL10n.active == DwoLanguage.en
            ? '${tr(category)} ×$count'
            : '$category $count 次',
      );
    }
    if (parts.isEmpty) {
      final notices = tools.whereType<ShellChatNoticeTool>().length;
      if (notices > 0) {
        parts.add(tr('系统通知 # 条').replaceFirst('#', '$notices'));
      }
    }
    return parts.join(DwoL10n.active == DwoLanguage.en ? ', ' : '，');
  }
}

/// 一轮对话：起始用户消息和随后按时间排列的消息、工作过程。
///
/// [question] 为空表示这轮是助手先开口（没有用户气泡）。
class ShellChatTurn {
  const ShellChatTurn({
    this.id,
    this.startedAtMs,
    this.completedAtMs,
    this.mergedTurnIds = const [],
    this.questionId,
    this.question,
    this.questionTruncated = false,
    this.questionLabel,
    this.questionLabelSource,
    this.relaySessionId,
    this.blocks = const [],
    this.attachments = const [],
    this.backgroundRuns = const [],
    this.completed = true,
    this.loaded = true,
    this.detailLoaded = true,
    this.spineTruncated = false,
  });

  final String? id;
  final int? startedAtMs;
  final int? completedAtMs;

  /// 合并进本轮的后续异步续跑轮次 ID（如后台终端完成唤醒、子会话回传唤醒、A2A 回复唤醒）。
  final List<String> mergedTurnIds;
  final String? questionId;
  final String? question;
  final bool questionTruncated;

  bool ownsTurnId(String candidate) =>
      id == candidate || mergedTurnIds.contains(candidate);

  /// 用户气泡顶上那行小标题（如「问卷回答」）；普通消息为空。
  final String? questionLabel;

  /// 起始气泡标签的来源；决定胶囊的图标和「提问 / 回答」后缀。
  final ShellChatUserSource? questionLabelSource;

  /// 起始气泡的来源会话 id；点击胶囊时用它跳转。
  final String? relaySessionId;
  final List<ShellChatBlock> blocks;

  /// 当 Agent 暂无其他前台动作而仍有后台终端在跑时，挂在当前最后一轮底部的实时终端列表。
  final List<ShellChatRun> backgroundRuns;
  final bool completed;

  /// False denotes an identity-only history slot. The transcript renders a
  /// loading placeholder; index previews belong exclusively to the topic rail.
  final bool loaded;

  /// False when the turn was rendered from the lightweight conversation spine
  /// (prompts, answers, tool summaries, file names and line counts are ready,
  /// while raw reasoning, terminal output, and unified diffs load on click).
  final bool detailLoaded;

  /// True when at least one prompt or answer inside this spine turn exceeded
  /// the 16 KB spine prose cap and can be expanded in full via `radius: 0`.
  final bool spineTruncated;

  /// 用户发这条消息时挂上来的附件（图片 / 文件）—— 输入条上那排原样带进气泡。
  final List<ShellAttachment> attachments;
}

class ShellChatTurnIndexItem {
  const ShellChatTurnIndexItem({
    required this.id,
    required this.startedAtMs,
    this.userPreview,
    this.answerPreview,
  });

  final String id;
  final int startedAtMs;
  final String? userPreview;
  final String? answerPreview;
}

const shellChatConversation = <ShellChatTurn>[
  ShellChatTurn(
    question: '重放每次都要重算摘要，能不能缓存在节点上、结构编辑时才失效？',
    blocks: [
      ShellChatParagraph(
        '看了下重放路径：每层都会重算聚合，和上次 sum_tree 里 seek 的问题一样。'
        '我把聚合缓存在内部节点上，用 generation counter 做失效——'
        '结构编辑只递增计数，惰性重算。',
      ),
      ShellChatToolGroup([
        ShellChatThink(
          body:
              '重放路径每层都会重算聚合——和 sum_tree 里 seek 的问题一样。'
              '把聚合缓存在内部节点上、用 generation counter 失效：'
              '结构编辑只递增计数，惰性重算，未编辑区域直接命中缓存。',
        ),
        ShellChatRead('crates/session-store/src/replay.rs'),
        ShellChatThink(
          body:
              '先确认聚合现在挂在哪儿：ReplayNode 上只有 summary，没有失效标记。'
              '缓存得跟节点走，结构编辑那条路径负责递增计数。',
        ),
        ShellChatRead('crates/session-store/src/store.rs'),
        ShellChatEdit(
          path: 'crates/session-store/src/store.rs',
          diff: [
            ShellChatDiffLine(ShellChatDiffKind.context, 'struct ReplayNode {'),
            ShellChatDiffLine(ShellChatDiffKind.context, '    height: u8,'),
            ShellChatDiffLine(
              ShellChatDiffKind.removed,
              '    summary: Summary,',
            ),
            ShellChatDiffLine(
              ShellChatDiffKind.added,
              '    summary_cache: SummaryCache,',
            ),
            ShellChatDiffLine(
              ShellChatDiffKind.context,
              '    children: Vec<ReplayNode>,',
            ),
            ShellChatDiffLine(ShellChatDiffKind.context, '}'),
          ],
        ),
        ShellChatEdit(
          path: 'crates/session-store/src/replay.rs',
          diff: [
            ShellChatDiffLine(
              ShellChatDiffKind.context,
              'let end = self.position.clone();',
            ),
            ShellChatDiffLine(
              ShellChatDiffKind.removed,
              'end.add_summary(&child.compute_summary());',
            ),
            ShellChatDiffLine(
              ShellChatDiffKind.added,
              'end.add_summary(child.cached_summary());',
            ),
            ShellChatDiffLine(
              ShellChatDiffKind.context,
              'if end.cmp(target).is_ge() {',
            ),
          ],
        ),
        ShellChatRun(
          command: 'cargo test -p session-store 2>&1 | tail -20',
          output: [
            ShellChatOutputLine('running 47 tests'),
            ShellChatOutputLine('.................................. ok'),
            ShellChatOutputLine(
              'test result: ok. 47 passed; 0 failed; 0 ignored; '
              'finished in 0.61s',
              dim: false,
            ),
          ],
          elapsed: Duration(milliseconds: 610),
          exitCode: 0,
        ),
      ]),
      ShellChatParagraph(
        '完成——内部节点现在带一个按 generation counter 失效的 SummaryCache；'
        '重放只对真正变化的子树重算摘要，未编辑区域全部命中缓存。'
        '47 个测试通过，含 2 个新增的失效测试。',
      ),
    ],
  ),
  ShellChatTurn(
    question: '那就发版吧：先跑一遍 release 测试，过了就 publish。',
    blocks: [
      ShellChatParagraph('release 那套过了。接下来这条要动 crates.io，得你放行。'),
      ShellChatToolGroup([
        ShellChatApproval(
          detail: 'cargo publish --allow-dirty -p session-store',
        ),
      ]),
    ],
  ),
  ShellChatTurn(
    question: '再跑一次回归，重点看 session-store 的读路径。',
    blocks: [
      ShellChatParagraph('回归过了。读路径没有再触发全量重算，只有被编辑过的子树重算了一次聚合。'),
      ShellChatToolGroup([
        ShellChatThink(
          body:
              '先看读路径有没有绕开缓存：cached_summary 只在 generation counter '
              '对不上的时候才回退到重算，命中就原样返回。',
        ),
        ShellChatRead('crates/session-store/src/replay.rs'),
        ShellChatRead('crates/session-store/src/store.rs'),
        ShellChatRun(
          command: 'cargo test -p session-store',
          output: [
            ShellChatOutputLine('running 47 tests'),
            ShellChatOutputLine(
              'test replay::tests::cached_summary_hits ... ok',
            ),
            ShellChatOutputLine(
              'test replay::tests::invalidate_on_edit ... ok',
            ),
            ShellChatOutputLine('test store::tests::replay_read_path ... ok'),
            ShellChatOutputLine('test store::tests::replay_write_path ... ok'),
            ShellChatOutputLine('test store::tests::generation_bump ... ok'),
            ShellChatOutputLine('test store::tests::cache_eviction ... ok'),
            ShellChatOutputLine('.................................. ok'),
            ShellChatOutputLine(
              'test result: ok. 47 passed; 0 failed; finished in 0.58s',
              dim: false,
            ),
          ],
          elapsed: Duration(milliseconds: 580),
          exitCode: 0,
        ),
      ]),
      ShellChatParagraph('47 个测试全绿；缓存命中率 93%，只有 replay.rs 那条路径重算过一次。'),
    ],
  ),
  ShellChatTurn(
    question: '把读路径也换成缓存吧，顺便看下 diff。',
    blocks: [
      ShellChatParagraph('换成 cached_summary 了，改动都落在 store.rs 那个实现块里。'),
      ShellChatToolGroup([
        ShellChatRead('crates/session-store/src/store.rs'),
        ShellChatEdit(
          path: 'crates/session-store/src/store.rs',
          diff: [
            ShellChatDiffLine(ShellChatDiffKind.context, 'impl ReplayNode {'),
            ShellChatDiffLine(
              ShellChatDiffKind.context,
              '    pub fn cached_summary(&self) -> &Summary {',
            ),
            ShellChatDiffLine(
              ShellChatDiffKind.removed,
              '        self.summary.compute()',
            ),
            ShellChatDiffLine(
              ShellChatDiffKind.added,
              '        match self.summary_cache.get(self.generation) {',
            ),
            ShellChatDiffLine(
              ShellChatDiffKind.added,
              '            Some(summary) => summary,',
            ),
            ShellChatDiffLine(
              ShellChatDiffKind.added,
              '            None => self.summary.compute(),',
            ),
            ShellChatDiffLine(ShellChatDiffKind.added, '        }'),
            ShellChatDiffLine(ShellChatDiffKind.context, '    }'),
            ShellChatDiffLine(ShellChatDiffKind.context, ''),
            ShellChatDiffLine(
              ShellChatDiffKind.context,
              '    pub fn invalidate(&mut self) {',
            ),
            ShellChatDiffLine(
              ShellChatDiffKind.added,
              '        self.generation += 1;',
            ),
            ShellChatDiffLine(ShellChatDiffKind.context, '    }'),
            ShellChatDiffLine(ShellChatDiffKind.context, '}'),
          ],
        ),
      ]),
      ShellChatParagraph('读路径现在全走缓存，只有 invalidate 之后那一次会重算。'),
    ],
  ),
  ShellChatTurn(
    question: '缓存什么时候失效？',
    blocks: [
      ShellChatParagraph(
        '结构编辑时递增 generation counter，读的时候发现计数对不上就重算 ——'
        '只影响那一条路径，兄弟子树照样命中缓存。',
      ),
    ],
  ),
];
