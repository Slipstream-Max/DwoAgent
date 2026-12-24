import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../app_shell/client_platform.dart';
import '../../../app_shell/toast.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_step_spinner.dart';
import '../../../design/dwo_theme.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../data/workspace_opener.dart';
import '../model/todo_models.dart';
import '../state/chat_runtime.dart';
import '../state/todo_state.dart';

/// 输入条**上面**那两段（稿子叫 `Plan`，我们的实现叫 Todo）：
///
/// ```
///    ┌───────────────────────────────────┐    ← 比输入条窄一圈、居中；上面两角圆
/// │ ⌄  Todo                       8 条   ×  │   计划段
/// │ ✓ …                                     │
/// │ ● …                                     │
///    ├───────────────────────────────────┤    ← 直边
/// │ ⌄  子 Agent                4 agents  × │   子 Agent 段（不带弧度）
/// │ ● 看板四列…（彩点 + prompt）              │
///    └───────────────────────────────────┘    ← 底边不圆，直接贴着输入条
/// [                  输入条（比它宽）                    ]
/// ```
///
/// 两段各自能收（左边那颗箭头）、能关（右边那颗 `×`）：收起时计划写
/// `Current: <进行中那步>  N left`，子 Agent 写 `4 agents running`。
/// 展开时行与行之间压一条满宽的分隔线；顺序永远是 **plan → subagent**。
class ShellTodoStrips extends ConsumerWidget {
  const ShellTodoStrips({super.key, this.showPlan = true});
  final bool showPlan;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = showPlan ? ref.watch(shellTodoProvider) : null;
    final status = ref.watch(activeSessionStatusProvider);
    final statusId = status?.id;
    final (sessionId, liveState, sessionCwd) = ref.watch(
      activeAcpSessionProvider.select((session) {
        final cwd = session?.info['cwd'];
        return (session?.sessionId, session?.state, cwd is String ? cwd : null);
      }),
    );
    final displaySessionId = sessionId ?? _statusSessionId(status);
    final dismissed = ref.watch(dismissedStatusesProvider);
    final showStatus =
        statusId != null && dismissed[displaySessionId ?? ''] != statusId;
    if (!(view != null && view.showPlan) && !showStatus) {
      return const SizedBox.shrink();
    }
    final fallbackCwd = ref.watch(activeSessionCwdProvider);
    final workspace = _statusWorkspace(status, sessionCwd ?? fallbackCwd);
    final state = liveState ?? _statusPhase(status);

    Future<void> openWorkspace() async {
      if (workspace == null) return;
      final connection = ref.read(daemonConnectionProvider);
      final toast = ref.read(toastProvider.notifier);
      if (connection == null || !connection.profile.isLocal) {
        toast.show(context.tr('远程连接无法打开本机文件浏览器'));
        return;
      }
      try {
        await ref.read(workspaceOpenerProvider).open(workspace);
      } on StateError catch (error) {
        toast.show(error.message, isError: true);
      } catch (error) {
        toast.show(error.toString(), isError: true);
      }
    }

    // 与 ShellComposerWrap 共用左右留白。手机任务条在缩进后居中，
    // 两端留出输入框圆角的空间。
    const mobileWidthFactor = .95 * .94;
    final mobile = ref.watch(mobileClientProvider);
    return LayoutBuilder(
      builder: (context, constraints) {
        final l10n = DwoL10n.of(context);
        final available = math.max(
          0.0,
          constraints.maxWidth - DwoMetrics.shellComposerSideInset * 2,
        );
        final composer = mobile
            ? available
            : math.min(DwoMetrics.shellComposerWidth, available);
        final inset = composer >= 360 ? DwoMetrics.shellTodoSideInset : 8.0;
        final width = math.max(0.0, composer - inset * 2);
        return Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: mobile ? width * mobileWidthFactor : width,
            ),
            // 它是**浮**在对话上的，所以底得是**实底**（`todoFill`：亮色
            // #ececec）—— 对话从底下过的时候不能透上来；不描边，层次全靠
            // 底色。上面两角圆、下面两角方，底下直接接输入条。
            child: Container(
              key: const ValueKey('todo-block'),
              decoration: BoxDecoration(
                color: context.dwo.todoFill,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(DwoMetrics.shellTodoBlockRadius),
                ),
                // 跟输入条同一颗影子，两块看起来才是一叠浮块。
                boxShadow: [context.dwo.floatingShadow],
              ),
              // 上 / 左 / 右三边压一条 1px 描边；**底边不画** —— 那里跟输入条
              // 贴在一起，画一条线会把「一叠浮块」割成两块。
              // 挂在 `foregroundDecoration` 上不吃布局，浮块尺寸一个像素不变。
              foregroundDecoration: ShapeDecoration(
                shape: _TodoBlockBorder(
                  color: context.dwo.todoBorder,
                  radius: DwoMetrics.shellTodoBlockRadius,
                  width: DwoMetrics.hairlineOf(context),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if ((view != null && view.showPlan))
                    _Section(
                      header: _Header(
                        open: !view.planCollapsed,
                        tooltip: view.planCollapsed
                            ? l10n.t('展开')
                            : l10n.t('收起'),
                        onToggle: ref
                            .read(shellTodoProvider.notifier)
                            .togglePlan,
                        onClose: ref.read(shellTodoProvider.notifier).closePlan,
                        children: view.planCollapsed
                            ? [
                                _Label(l10n.t('当前：')),
                                const SizedBox(width: 6),
                                // `Expanded`（不是 `Flexible`）：文字的盒子把中间的余量全吃掉，
                                // 「N left」和 `×` 才会被顶到最右边；文字长了就在框里截断。
                                Expanded(
                                  child: _Text(
                                    view.todo.current?.text ??
                                        '${view.todo.done}/${view.todo.total}',
                                    ellipsis: true,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                _Meta(l10n.itemsLeft(view.todo.left)),
                              ]
                            : [
                                _Label(l10n.t('待办')),
                                const Spacer(),
                                _Meta(
                                  DwoL10n.of(context)
                                      .itemCount(view.todo.total),
                                ),
                              ],
                      ),
                      rows: view.planCollapsed
                          ? const []
                          : [
                              for (final step in view.todo.steps)
                                _StepRow(step: step),
                            ],
                    ),
                  if ((view != null && view.showPlan) && showStatus)
                    const _Divider(),
                  if (showStatus)
                    _StatusSection(
                      key: const ValueKey('status-block'),
                      sessionId: displaySessionId,
                      workspace: workspace,
                      state: state,
                      onOpenWorkspace: workspace == null ? null : openWorkspace,
                      onClose: () {
                        final dismissedId = statusId;
                        final session = displaySessionId;
                        ref
                            .read(dismissedStatusesProvider.notifier)
                            .dismiss(session ?? '', dismissedId);
                        if (session != null) {
                          ref
                              .read(chatRuntimeProvider.notifier)
                              .dismissStatuses(session);
                        }
                      },
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 一段：段头 + （展开时的）各行，行与行之间压一条分隔线。
class _Section extends StatelessWidget {
  const _Section({required this.header, required this.rows});

  final Widget header;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      header,
      for (final row in rows) ...[const _Divider(), row],
    ],
  );
}

/// 段头：左边收放的箭头 + 内容 + 右边那颗 `×`。
class _Header extends StatelessWidget {
  const _Header({
    required this.open,
    required this.tooltip,
    required this.onToggle,
    required this.onClose,
    required this.children,
  });

  final bool open;
  final String tooltip;
  final VoidCallback onToggle;
  final VoidCallback onClose;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: DwoMetrics.shellTodoHeaderPadding,
    child: Row(
      children: [
        _TapIcon(
          icon: open ? FLucideIcons.chevronDown : FLucideIcons.chevronRight,
          tooltip: tooltip,
          onTap: onToggle,
        ),
        const SizedBox(width: DwoMetrics.shellChatItemGap),
        ...children,
        const SizedBox(width: 6),
        _TapIcon(
          icon: FLucideIcons.x,
          tooltip: DwoL10n.of(context).t('关闭'),
          onTap: onClose,
        ),
      ],
    ),
  );
}

/// `/status` 的临时卡片：会话 id、工作区和当前运行状态。
///
/// 它跟 Todo / 子 Agent 共用一个底：接在它们**下面**，X 只关自己。模型和
/// 上下文信息已经在下面的输入条/状态栏里，这里不重复。
class _StatusSection extends StatelessWidget {
  const _StatusSection({
    super.key,
    required this.sessionId,
    required this.workspace,
    required this.state,
    required this.onOpenWorkspace,
    required this.onClose,
  });

  final String? sessionId;
  final String? workspace;
  final String? state;
  final VoidCallback? onOpenWorkspace;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final l10n = DwoL10n.of(context);
    final running = _stateRunning(state);
    final displayWorkspace = workspace == null
        ? null
        : WorkspaceOpener.localPath(workspace!);
    final stateText = sessionId == null && workspace == null
        ? l10n.t('未开始')
        : _stateLabel(context, state);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: DwoMetrics.shellTodoHeaderPadding,
          child: Row(
            children: [
              _Label(l10n.t('状态')),
              const Spacer(),
              _TapIcon(
                icon: FLucideIcons.x,
                tooltip: l10n.t('关闭'),
                onTap: onClose,
              ),
            ],
          ),
        ),
        _StatusRow(
          label: l10n.t('会话 ID'),
          value: sessionId ?? l10n.t('未开始'),
          mono: true,
          trailing: sessionId == null
              ? null
              : _CopyIcon(text: sessionId!, tooltip: '复制会话 ID'),
        ),
        _StatusRow(
          label: l10n.t('工作区'),
          value: displayWorkspace ?? l10n.t('不可用'),
          mono: true,
          tooltip: displayWorkspace,
          trailing: onOpenWorkspace == null
              ? null
              : _TapIcon(
                  icon: FLucideIcons.arrowUpRight,
                  tooltip: l10n.t('打开工作区'),
                  onTap: onOpenWorkspace!,
                ),
        ),
        _StatusRow(
          label: l10n.t('当前状态'),
          value: stateText,
          valueColor: running ? context.dwo.accent : context.dwo.textSecondary,
        ),
      ],
    );
  }
}

Map<String, Object?> _statusInfo(AcpSystemEvent? status) {
  final data = status?.data;
  final record = data?['record'];
  if (record is! Map) return const {};
  final info = record['info'];
  return info is Map ? Map<String, Object?>.from(info) : const {};
}

String? _statusSessionId(AcpSystemEvent? status) {
  final id = _statusInfo(status)['id'];
  return id is String && id.trim().isNotEmpty ? id : null;
}

String? _statusWorkspace(AcpSystemEvent? status, String? fallback) {
  final cwd = _statusInfo(status)['cwd'];
  if (cwd is String && cwd.trim().isNotEmpty) return cwd;
  return fallback;
}

String? _statusPhase(AcpSystemEvent? status) {
  final phase = status?.data['phase'];
  return phase is String && phase.trim().isNotEmpty ? phase : null;
}

bool _stateRunning(String? state) {
  final value = state?.trim().toLowerCase();
  if (value == null || value.isEmpty) return false;
  return !const {
    'idle',
    'stopped',
    'completed',
    'cancelled',
    'failed',
  }.contains(value);
}

String _stateLabel(BuildContext context, String? state) {
  final value = state?.trim();
  if (value == null || value.isEmpty) return context.tr('未知');
  return _stateRunning(value) ? context.tr('运行中') : context.tr('已停止');
}

class _StatusRow extends StatelessWidget {
  const _StatusRow({
    required this.label,
    required this.value,
    this.mono = false,
    this.tooltip,
    this.trailing,
    this.valueColor,
  });

  final String label;
  final String value;
  final bool mono;
  final String? tooltip;
  final Widget? trailing;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final style = (mono ? DwoText.shellChatPath : DwoText.shellChatTool)
        .copyWith(color: valueColor ?? dwo.textPrimary);
    final text = Text(
      value,
      maxLines: mono ? 1 : 3,
      overflow: mono ? TextOverflow.ellipsis : TextOverflow.fade,
      style: style,
    );
    return Padding(
      padding: DwoMetrics.shellTodoRowPadding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: DwoMetrics.shellStatusLabelWidth,
            child: _Label(label),
          ),
          const SizedBox(width: DwoMetrics.shellChatItemGap),
          Expanded(
            child: tooltip == null
                ? text
                : Tooltip(message: tooltip!, child: text),
          ),
          if (trailing != null) ...[const SizedBox(width: 6), trailing!],
        ],
      ),
    );
  }
}

/// `会话 ID` 行尾那颗：点一下把 id 拷到剪贴板，图标短暂换成对勾。
class _CopyIcon extends ConsumerStatefulWidget {
  const _CopyIcon({required this.text, required this.tooltip});

  final String text;
  final String tooltip;

  @override
  ConsumerState<_CopyIcon> createState() => _CopyIconState();
}

class _CopyIconState extends ConsumerState<_CopyIcon> {
  Timer? _resetTimer;
  bool _copied = false;

  Future<void> _copy() async {
    try {
      await Clipboard.setData(ClipboardData(text: widget.text));
      if (!mounted) return;
      setState(() => _copied = true);
      ref.read(toastProvider.notifier).show(context.tr('已复制'));
      _resetTimer?.cancel();
      _resetTimer = Timer(const Duration(milliseconds: 1500), () {
        if (mounted) setState(() => _copied = false);
      });
    } catch (_) {
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .show(context.tr('复制失败，请重试'), isError: true);
    }
  }

  @override
  void dispose() {
    _resetTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _TapIcon(
    icon: _copied ? FLucideIcons.check : FLucideIcons.copy,
    tooltip: _copied ? '已复制' : widget.tooltip,
    onTap: _copy,
  );
}

/// 段与行之间那条满宽的分隔线。
class _Divider extends StatelessWidget {
  const _Divider();

  @override
  Widget build(BuildContext context) => SizedBox(
    height: DwoMetrics.shellTodoDivider,
    child: ColoredBox(color: context.dwo.divider),
  );
}

/// 段头里的名字（`Current:` / `Todo` / `子 Agent`）。
class _Label extends StatelessWidget {
  const _Label(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: DwoText.shellChatTool.copyWith(color: context.dwo.textSecondary),
  );
}

/// 段头里的正文（正在跑的那一步）。
class _Text extends StatelessWidget {
  const _Text(this.text, {this.ellipsis = false});

  final String text;
  final bool ellipsis;

  @override
  Widget build(BuildContext context) => Text(
    text,
    maxLines: 1,
    overflow: ellipsis ? TextOverflow.ellipsis : TextOverflow.clip,
    style: DwoText.shellChatTool.copyWith(color: context.dwo.textPrimary),
  );
}

/// 段头末尾那点备注（`8 条` / `7 left` / `4 agents`）。
class _Meta extends StatelessWidget {
  const _Meta(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: DwoText.shellWorkCaption.copyWith(color: context.dwo.textSecondary),
  );
}

/// 计划里的一行：✓ 完成（绿）/ ● 进行中（蓝，转的）/ ◌ 待办（灰）。
class _StepRow extends StatelessWidget {
  const _StepRow({required this.step});

  final ShellTodoStep step;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final done = step.state == ShellTodoStepState.done;
    final dimmed = done || step.state == ShellTodoStepState.cancelled;

    return Padding(
      padding: DwoMetrics.shellTodoRowPadding,
      child: Row(
        children: [
          SizedBox(
            width: DwoMetrics.shellTodoIcon,
            child: switch (step.state) {
              ShellTodoStepState.done => Container(
                width: DwoMetrics.shellUnreadDot,
                height: DwoMetrics.shellUnreadDot,
                decoration: BoxDecoration(
                  color: dwo.accent,
                  shape: BoxShape.circle,
                ),
              ),
              ShellTodoStepState.running => DwoStepSpinner(
                size: DwoMetrics.shellTodoIcon,
                color: dwo.accent,
              ),
              ShellTodoStepState.pending ||
              ShellTodoStepState.cancelled => Container(
                width: DwoMetrics.shellUnreadDot,
                height: DwoMetrics.shellUnreadDot,
                decoration: BoxDecoration(
                  color: dwo.textDisabled,
                  shape: BoxShape.circle,
                ),
              ),
            },
          ),
          const SizedBox(width: DwoMetrics.shellChatItemGap),
          Expanded(
            child: Text(
              step.text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DwoText.shellChatTool.copyWith(
                color: dimmed ? dwo.textSecondary : dwo.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 段头上那几颗小图标（收放 / 关闭）：14 的图标，悬停变亮。
class _TapIcon extends StatefulWidget {
  const _TapIcon({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  State<_TapIcon> createState() => _TapIconState();
}

class _TapIconState extends State<_TapIcon> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return Tooltip(
      message: context.tr(widget.tooltip),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Padding(
            padding: const EdgeInsets.all(1),
            child: Icon(
              widget.icon,
              size: DwoMetrics.shellChatIcon,
              color: _hover ? dwo.textPrimary : dwo.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

/// 浮块那圈描边：只画**上 / 左 / 右**三边，底边留空。
///
/// 没走 `BoxDecoration(border:)`：非均匀边框配圆角在 Flutter 里不允许（debug
/// 会直接抛 `A borderRadius can only be given on borders with uniform colors.`），
/// 而这块必须保留上面两角的 12 圆角。
class _TodoBlockBorder extends ShapeBorder {
  const _TodoBlockBorder({
    required this.color,
    required this.radius,
    required this.width,
  });

  final Color color;
  final double radius;

  /// 线宽（逻辑像素）：调用方按 DPR 反算成「一条物理像素」。
  final double width;

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRRect(
        RRect.fromRectAndCorners(
          rect,
          topLeft: Radius.circular(radius),
          topRight: Radius.circular(radius),
        ),
      );

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect, textDirection: textDirection);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (rect.isEmpty) return;
    final r = math.min(radius, math.min(rect.width / 2, rect.height / 2));
    // 内缩半个线宽，让这条线正好压在盒子边线上而不是骑在边线上。
    final inset = width / 2;
    final path = Path()
      // 左下角起步 → 左边向上 → 左上圆角 → 顶边 → 右上圆角 → 右边向下，
      // 收在右下角（底边那一段不画）。
      ..moveTo(rect.left + inset, rect.bottom)
      ..lineTo(rect.left + inset, rect.top + r)
      ..arcToPoint(
        Offset(rect.left + r, rect.top + inset),
        radius: Radius.circular(r),
      )
      ..lineTo(rect.right - r, rect.top + inset)
      ..arcToPoint(
        Offset(rect.right - inset, rect.top + r),
        radius: Radius.circular(r),
      )
      ..lineTo(rect.right - inset, rect.bottom);
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..color = color,
    );
  }

  @override
  ShapeBorder scale(double t) =>
      _TodoBlockBorder(color: color, radius: radius * t, width: width);
}
