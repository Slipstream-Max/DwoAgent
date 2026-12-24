import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_model_label.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../settings/state/settings_controller.dart';
import '../model/context_budget.dart';
import '../model/shell_models.dart';
import '../popup/shell_popup_trigger.dart';
import '../state/chat_runtime.dart';
import '../state/model_directory.dart';
import '../state/model_options.dart';
import '../state/shell_controller.dart';
import 'policy_style.dart';

/// 状态栏（高 44）：策略 → 弹性空隙 → 上下文 → 模型。
///
/// 发送 / 停止那颗**不在这一行了** —— 它就在输入条自己的最右边
/// （见 `ComposerActionButton`：空闲发送、跑着停止、刚停下继续）。
/// 添加文件那颗也搬进了输入条（左下角的回形针，见 `ShellComposer`），
/// 状态栏不再重复放一个。
///
/// 窗口能缩到屏宽 1/3，窄到一定程度这条按档退让（`DwoMetrics` 里那几个
/// `shellStatus*MinWidth`）：先收策略 / 上下文的文案，最后连
/// 附件和上下文也收掉 —— 只剩模型名。模型名**按剩余宽度截断**，
/// 所以窄窗下只会看到省略号，不会溢出。
class ShellStatusBar extends ConsumerWidget {
  const ShellStatusBar({super.key, this.tabId});

  /// 分屏窗格传自己的 Tab；不传就是活动 Tab（普通单会话页）。
  final String? tabId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (tab, policy, model, reasoning, welcomePersistent) = ref.watch(
      shellControllerProvider.select(
        (s) => (
          tabId == null
              ? s.activeTab
              : s.tabs.where((item) => item.id == tabId).firstOrNull,
          s.policy,
          s.model,
          s.reasoning,
          s.welcomePersistent,
        ),
      ),
    );
    final config = tab == null
        ? (policy: policy, model: model, reasoning: reasoning)
        : ref.read(shellControllerProvider.notifier).configForTab(tab);
    final directory =
        ref.watch(sessionModelDirectoryProvider).asData?.value ??
        SessionModelDirectory.empty;
    final effectiveModel = config.model.isEmpty && tab?.sessionId == null
        ? directory.defaultModel
        : config.model;
    final modelLabel = modelDisplayName(directory.models, effectiveModel);

    final bar = SizedBox(
      height: DwoMetrics.shellStatusBarHeight,
      child: Padding(
        padding: DwoMetrics.shellSearchAreaPadding,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            // 窄窗退让的档位：见上面那几个 `shellStatus*MinWidth`。
            // 分屏窗格比整窗窄得多，同样宽度下要更早收 pill，避免四个
            // 状态栏在 2×2 里互相挤爆。
            final pane = tabId != null;
            final compact =
                width < (pane ? 700.0 : DwoMetrics.shellStatusCompactMinWidth);
            final tiny = width < DwoMetrics.shellStatusTinyMinWidth;

            // 这一行里除模型名外每个可见件的保守宽度（量出来的值 + 余量）。
            // 拿它们的和给模型名算剩余空间 —— 窄了只截模型名，不挤别的。
            final widths = <double>[
              compact ? 55 : 150, // 策略
              0, // Spacer
              if (!tiny) (compact ? 38 : 72), // 上下文
              0, // 模型
            ];
            final gaps = (widths.length - 1) * DwoMetrics.shellTabBarGap;
            final modelMaxWidth = math.max(
              0.0,
              width - widths.reduce((a, b) => a + b) - gaps,
            );

            return Row(
              spacing: DwoMetrics.shellTabBarGap,
              children: [
                ShellPopupTrigger(
                  popup: ShellPopup.policy,
                  semanticLabel: compact
                      ? context.tr(config.policy.label)
                      : null,
                  builder: (context, state) => _PolicyPill(
                    state: state,
                    iconOnly: compact,
                    policy: config.policy,
                  ),
                ),
                const Spacer(),
                if (!tiny)
                  _ContextMeter(
                    ringOnly: compact,
                    model: effectiveModel,
                    sessionId: tab?.sessionId,
                  ),
                ShellPopupTrigger(
                  popup: ShellPopup.model,
                  builder: (context, state) => _StatusPill(
                    label: modelLabel.isEmpty
                        ? context.tr('未配置模型')
                        : modelLabel,
                    persistent: tab?.persistent ?? welcomePersistent,
                    effort: modelLabel.isEmpty
                        ? ''
                        : DwoL10n.of(context)
                              .reasoningLabel(config.reasoning.name),
                    state: state,
                    maxWidth: modelMaxWidth,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
    final id = tabId;
    if (id == null) return bar;
    // 分屏里每个窗格的状态栏都只作用于自己那条会话：按下先把焦点切过去，
    // 后面的 policy / model 浮层就不会改到隔壁窗格。
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) {
        if (ref.read(shellControllerProvider).activeTabId != id) {
          ref.read(shellControllerProvider.notifier).selectTab(id);
        }
      },
      child: bar,
    );
  }
}

/// 32 高的状态栏按钮：圆角 8、padding [0,8]，箭头在浮层打开时翻下去。
class _StatusPill extends StatelessWidget {
  const _StatusPill({
    required this.label,
    required this.effort,
    required this.persistent,
    required this.state,
    required this.maxWidth,
  });

  final String label;
  final String effort;
  final bool persistent;
  final ShellTriggerState state;

  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return Container(
      height: DwoMetrics.shellPillHeight,
      constraints: BoxConstraints(maxWidth: maxWidth),
      padding: DwoMetrics.shellPillPadding,
      decoration: BoxDecoration(
        color: state.hovered || state.open ? dwo.hover : null,
        borderRadius: BorderRadius.circular(DwoMetrics.shellPillRadius),
      ),
      child: DwoModelLabel(
        name: label,
        effort: effort,
        persistent: persistent,
        open: state.open,
      ),
    );
  }
}

/// 权限策略按钮：显示**当前模式**的图标与文案，颜色跟着模式走
/// （Full Access 橙、Confirm 正常色）。
class _PolicyPill extends StatelessWidget {
  const _PolicyPill({
    required this.state,
    required this.policy,
    this.iconOnly = false,
  });

  final ShellTriggerState state;
  final ShellPolicy policy;

  /// 窄窗形态：只剩图标 + chevron（文案让位给模型名）。
  final bool iconOnly;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final color = shellPolicyColor(context, policy);

    return Container(
      height: DwoMetrics.shellPillHeight,
      padding: DwoMetrics.shellPillPadding,
      decoration: BoxDecoration(
        color: state.hovered || state.open ? dwo.hover : null,
        borderRadius: BorderRadius.circular(DwoMetrics.shellPillRadius),
      ),
      child: Row(
        spacing: DwoMetrics.shellPillGap,
        children: [
          Row(
            spacing: DwoMetrics.shellPillInnerGap,
            children: [
              Icon(
                shellPolicyIcon(policy),
                size: DwoMetrics.shellStatusIcon,
                color: color,
              ),
              if (!iconOnly)
                Text(
                  context.tr(policy.label),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.shellRow.copyWith(color: color),
                ),
            ],
          ),
          AnimatedRotation(
            turns: state.open ? 0.5 : 0,
            duration: const Duration(milliseconds: 140),
            child: Icon(
              FLucideIcons.chevronUp,
              size: DwoMetrics.shellChevron,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

/// 上下文占用：18×18 的环 + 百分比；点开是 `Popup · Context` 的用量明细。
///
/// 没会话时只有一个空圈（不写百分比）；有会话还没上报用量就写 `0%`；正在
/// 压缩时环会转圈。颜色跟压缩线走 —— 越过硬线的 75% 转黄、92% 转红，拿不到
/// 压缩线时退回总窗口的 30% / 60%。
class _ContextMeter extends ConsumerWidget {
  const _ContextMeter({this.ringOnly = false, this.model = '', this.sessionId});

  /// 窄窗形态：只留那颗环（百分比让位）。
  final bool ringOnly;

  /// 这一格实际用的模型 id（查窗口 / 输出预留 / 模型级压缩比例）。
  final String model;

  /// 这一格的会话；null = 还没建会话。
  final String? sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final fixture = ref.read(shellControllerProvider.notifier).fixtureMode;
    final session = sessionId == null
        ? null
        : ref.watch(acpSessionProvider(sessionId!));
    final usage = session?.usage ?? (fixture ? fixtureContextUsage : null);
    final hasSession = sessionId != null || fixture;
    final fraction = hasSession ? (contextFraction(usage) ?? 0) : 0.0;
    final budget = contextBudgetFor(
      settings: ref.watch(settingsControllerProvider).asData?.value,
      usage: usage,
      modelId: model,
    );
    final compacting = sessionCompacting(session);

    final summary = _hoverMessage(
      l10n,
      hasSession: hasSession,
      fraction: fraction,
      budget: budget,
    );
    return Tooltip(
      message: summary,
      excludeFromSemantics: true,
      waitDuration: const Duration(milliseconds: 400),
      preferBelow: false,
      child: ShellPopupTrigger(
        popup: ShellPopup.context,
        semanticLabel: summary,
        builder: (context, state) => Container(
          height: DwoMetrics.shellPillHeight,
          padding: DwoMetrics.shellPillPadding,
          decoration: BoxDecoration(
            color: state.hovered || state.open ? dwo.hover : null,
            borderRadius: BorderRadius.circular(DwoMetrics.shellPillRadius),
          ),
          child: Row(
            spacing: DwoMetrics.shellPillInnerGap,
            children: [
              _ContextRing(
                fraction: fraction,
                color: contextLevelColor(dwo, contextLevelOf(fraction, budget)),
                track: dwo.border,
                spinning: compacting,
              ),
              if (!ringOnly && hasSession)
                Text(
                  formatContextPercent(fraction),
                  semanticsLabel: '',
                  style: DwoText.shellRow.copyWith(
                    color: dwo.textPrimary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 悬停提示：`上下文 22% · 距压缩 209k`。到线了就说到了，不显示负数。
String _hoverMessage(
  DwoL10n l10n, {
  required bool hasSession,
  required double fraction,
  required ContextBudget budget,
}) {
  if (!hasSession) return l10n.contextNoSession();
  final percent = formatContextPercent(fraction);
  final hard = budget.compactTokens;
  final window = budget.windowTokens;
  if (hard == null || window == null || window <= 0) {
    return l10n.contextHover(percent);
  }
  final used = (fraction * window).round();
  if (used >= hard) return l10n.contextHoverReached(percent);
  return l10n.contextHoverRemaining(percent, formatTokenCount(hard - used));
}

/// 那颗环：压缩进行中时转圈（固定 25% 的弧），平时画实际占比。
class _ContextRing extends StatefulWidget {
  const _ContextRing({
    required this.fraction,
    required this.color,
    required this.track,
    required this.spinning,
  });

  final double fraction;
  final Color color;
  final Color track;
  final bool spinning;

  @override
  State<_ContextRing> createState() => _ContextRingState();
}

class _ContextRingState extends State<_ContextRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void initState() {
    super.initState();
    if (widget.spinning) _spin.repeat();
  }

  @override
  void didUpdateWidget(_ContextRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.spinning == oldWidget.spinning) return;
    if (widget.spinning) {
      _spin.repeat();
    } else {
      _spin.stop();
      // 停在这一帧会留在一个奇怪的角度：下一帧再把它转回正上方。
      if (_spin.value != 0) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !widget.spinning) _spin.value = 0;
        });
      }
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: DwoMetrics.shellRing,
      height: DwoMetrics.shellRing,
      child: RotationTransition(
        turns: _spin,
        child: CustomPaint(
          painter: _RingPainter(
            track: widget.track,
            progress: widget.color,
            fraction: widget.spinning ? 0.25 : widget.fraction,
          ),
        ),
      ),
    );
  }
}

/// 设计稿 `Ring`：`innerRadius .78` 的淡圆环 + 从正上方顺时针 24% 的进度弧。
class _RingPainter extends CustomPainter {
  const _RingPainter({
    required this.track,
    required this.progress,
    required this.fraction,
  });

  final double fraction;

  final Color track;
  final Color progress;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final outer = size.width / 2;
    final inner = outer * DwoMetrics.shellRingInnerRatio;

    canvas.drawCircle(
      center,
      (outer + inner) / 2,
      Paint()
        ..color = track
        ..style = PaintingStyle.stroke
        ..strokeWidth = outer - inner,
    );
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: outer - 1),
      -math.pi / 2,
      2 * math.pi * fraction,
      false,
      Paint()
        ..color = progress
        ..style = PaintingStyle.stroke
        ..strokeWidth = DwoMetrics.shellRingStroke,
    );
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      oldDelegate.track != track ||
      oldDelegate.progress != progress ||
      oldDelegate.fraction != fraction;
}
