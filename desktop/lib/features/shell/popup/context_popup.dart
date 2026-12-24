import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../design/components/dwo_popup.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import '../../settings/state/settings_controller.dart';
import '../model/context_budget.dart';
import '../model/shell_models.dart';
import '../state/chat_runtime.dart';
import '../state/model_options.dart';
import '../state/shell_controller.dart';

/// `Popup · Context`：状态栏那圈上下文环点出来的用量。
///
/// 一条三段式用量条 —— 左边已用、中间压缩线（后台压缩开着时还有一段
/// 预压缩区间）、右边输出预留。哪一段要不要紧，看它自己的颜色；具体数字
/// 悬停或点一下那一段才出，面板里不再堆说明文字。
///
/// 没会话时只有一句「没有进行中的会话」（跟状态栏那个空圈对应）。
class ContextPopup extends ConsumerWidget {
  const ContextPopup({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final fixture = ref.read(shellControllerProvider.notifier).fixtureMode;
    final session = ref.watch(activeAcpSessionProvider);
    final hasSession = session != null || fixture;
    final usage = session?.usage ?? (fixture ? fixtureContextUsage : null);
    final budget = contextBudgetFor(
      settings: ref.watch(settingsControllerProvider).asData?.value,
      usage: usage,
      modelId: ref.watch(activeModelIdProvider),
    );
    final fraction = contextFraction(usage) ?? 0;
    final usedRaw = usage?['used'];
    final used = usedRaw is num && usedRaw > 0 ? usedRaw.toInt() : 0;
    final window = budget.windowTokens;
    final output = budget.outputTokens;
    final lastRequest = lastRequestUsageOf(usage);
    final cacheHitRate = lastRequest?.cacheHitRate;
    final tokenSpeed = lastRequest?.tokensPerSecond;

    return DwoPopupPanel(
      width: DwoMetrics.shellPopupContextWidth,
      child: DwoPopupGroup(
        children: [
          if (!hasSession)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Text(
                l10n.contextNoSession(),
                textAlign: TextAlign.center,
                style: DwoText.shellMenuDesc.copyWith(color: dwo.textSecondary),
              ),
            )
          else ...[
            _ContextRow(
              child: Row(
                children: [
                  Text(
                    context.tr('上下文窗口'),
                    style: DwoText.shellMenuSection.copyWith(
                      color: dwo.textSecondary,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    formatContextPercent(fraction),
                    style: DwoText.shellMenuItem.copyWith(
                      color: dwo.textPrimary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
            _ContextRow(
              child: _ContextBar(
                budget: budget,
                used: used,
                level: contextLevelOf(fraction, budget),
              ),
            ),
            _ContextRow(
              child: Row(
                children: [
                  Text(
                    window == null
                        ? formatTokenCount(used)
                        : '${formatTokenCount(used)} / '
                              '${formatTokenCount(window)}',
                    style: DwoText.shellMenuSection.copyWith(
                      color: dwo.textSecondary,
                    ),
                  ),
                  const Spacer(),
                  if (output != null)
                    Text(
                      l10n.contextReserved(formatTokenCount(output)),
                      style: DwoText.shellMenuSection.copyWith(
                        color: dwo.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
            if (cacheHitRate != null || tokenSpeed != null) ...[
              const DwoPopupSeparator(inset: 0),
              _ContextRow(
                child: Row(
                  children: [
                    if (cacheHitRate != null)
                      Text(
                        l10n.contextCacheHit(
                          formatContextPercent(cacheHitRate),
                        ),
                        style: DwoText.shellMenuSection.copyWith(
                          color: dwo.textSecondary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    const Spacer(),
                    if (tokenSpeed != null)
                      Text(
                        formatTokenSpeed(tokenSpeed),
                        style: DwoText.shellMenuSection.copyWith(
                          color: dwo.textSecondary,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

/// 上下文弹层的一行：水平内边距和 `DwoPopupItem` 对齐（分组 5 + 行 8）。
class _ContextRow extends StatelessWidget {
  const _ContextRow({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
    child: child,
  );
}

/// 三段式用量条 + 每段自己的悬停 / 点击提示。
class _ContextBar extends StatelessWidget {
  const _ContextBar({
    required this.budget,
    required this.used,
    required this.level,
  });

  final ContextBudget budget;
  final int used;
  final ContextLevel level;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    const height = DwoMetrics.shellContextBarHeight;
    final window = budget.windowTokens;

    // 不知道窗口就只画一条空轨道 —— 不画假的百分比。
    if (window == null || window <= 0) {
      return Container(
        height: height,
        decoration: BoxDecoration(
          color: dwo.borderSoft,
          borderRadius: BorderRadius.circular(height / 2),
        ),
      );
    }

    final hard = budget.compactTokens;
    final soft = budget.compactSoftTokens;
    final input = budget.inputTokens;
    double share(num? tokens) =>
        tokens == null ? 0 : (tokens / window).clamp(0.0, 1.0).toDouble();

    return SizedBox(
      height: height,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          double x(num? tokens) => share(tokens) * width;

          final usedShare = share(used);
          final usedX = usedShare * width;
          final hardX = x(hard);
          final softX = x(soft);
          final inputX = x(input);

          // 压缩预先让出一截：两条线只差 2% 时也要留出能点的宽度。
          var bandLeft = (softX - 4).clamp(0.0, width);
          var bandRight = (hardX - 4).clamp(0.0, width);
          if (bandRight - bandLeft < 6) {
            bandLeft = (bandRight - 6).clamp(0.0, width);
          }

          return Stack(
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _ContextBarPainter(
                    usedFraction: usedShare,
                    softFraction: soft == null ? null : share(soft),
                    hardFraction: hard == null ? null : share(hard),
                    reserveFraction: input == null ? null : share(input),
                    track: dwo.borderSoft,
                    used: contextLevelColor(dwo, level),
                    line: dwo.warning,
                    reserve: dwo.textSecondary,
                  ),
                ),
              ),
              _hit(
                left: 0,
                right: usedX,
                message: l10n.contextUsedTooltip(
                  formatTokenCount(used),
                  formatContextPercent(usedShare),
                ),
              ),
              if (input != null && inputX < width)
                _hit(
                  left: inputX,
                  right: width,
                  message: l10n.contextOutputTooltip(
                    formatTokenCount(input),
                    formatContextPercent(share(input)),
                  ),
                ),
              if (soft != null && hard != null)
                _hit(
                  left: bandLeft,
                  right: bandRight,
                  message: l10n.contextSoftTooltip(
                    formatTokenCount(soft),
                    formatTokenCount(hard),
                  ),
                ),
              if (hard != null)
                _hit(
                  left: (hardX - 4).clamp(0.0, width),
                  right: (hardX + 4).clamp(0.0, width),
                  message: l10n.contextHardTooltip(
                    formatTokenCount(hard),
                    formatContextPercent(share(hard)),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  /// 一段的隐形热区：悬停出提示，点一下也出（跟鼠标习惯一致）。
  Widget _hit({
    required double left,
    required double right,
    required String message,
  }) {
    final width = (right - left).clamp(0.0, double.infinity);
    if (width <= 0) return const SizedBox.shrink();
    return Positioned(
      left: left,
      width: width,
      top: 0,
      bottom: 0,
      child: Tooltip(
        message: message,
        triggerMode: TooltipTriggerMode.tap,
        waitDuration: const Duration(milliseconds: 320),
        preferBelow: false,
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _ContextBarPainter extends CustomPainter {
  const _ContextBarPainter({
    required this.usedFraction,
    required this.softFraction,
    required this.hardFraction,
    required this.reserveFraction,
    required this.track,
    required this.used,
    required this.line,
    required this.reserve,
  });

  final double usedFraction;
  final double? softFraction;
  final double? hardFraction;
  final double? reserveFraction;
  final Color track;
  final Color used;
  final Color line;
  final Color reserve;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = Radius.circular(size.height / 2);
    final bounds = Offset.zero & size;
    final outline = RRect.fromRectAndRadius(bounds, radius);

    canvas.drawRRect(outline, Paint()..color = track);
    canvas.save();
    canvas.clipRRect(outline);

    if (usedFraction > 0) {
      canvas.drawRect(
        Rect.fromLTWH(0, 0, size.width * usedFraction, size.height),
        Paint()..color = used,
      );
    }

    // 输出预留：窗口最右边那一截，斜线压一层，一眼能看出“这段不能用”。
    final reserveFraction = this.reserveFraction;
    if (reserveFraction != null && reserveFraction < 1) {
      final left = size.width * reserveFraction;
      final area = Rect.fromLTWH(left, 0, size.width - left, size.height);
      canvas.drawRect(area, Paint()..color = reserve.withValues(alpha: 0.10));
      canvas.save();
      canvas.clipRect(area);
      final hatch = Paint()
        ..color = reserve.withValues(alpha: 0.28)
        ..strokeWidth = 1;
      for (var x = area.left - size.height; x < area.right; x += 4) {
        canvas.drawLine(
          Offset(x, size.height),
          Offset(x + size.height, 0),
          hatch,
        );
      }
      canvas.restore();
      canvas.drawRect(
        Rect.fromLTWH(left, 0, 1, size.height),
        Paint()..color = reserve.withValues(alpha: 0.35),
      );
    }

    // 后台压缩区间：软线到硬线，淡一层，提示“从这里开始提前压缩”。
    final soft = softFraction;
    final hard = hardFraction;
    if (soft != null && hard != null && hard > soft) {
      canvas.drawRect(
        Rect.fromLTWH(
          size.width * soft,
          0,
          size.width * (hard - soft),
          size.height,
        ),
        Paint()..color = line.withValues(alpha: 0.45),
      );
    }

    // 硬压缩线：一条竖线，压在用量上面，永远看得见。
    if (hard != null) {
      final x = size.width * hard;
      canvas.drawRect(
        Rect.fromLTWH(
          math.max(0, math.min(size.width - 1.5, x - 0.75)),
          0,
          1.5,
          size.height,
        ),
        Paint()..color = line,
      );
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(_ContextBarPainter oldDelegate) =>
      oldDelegate.usedFraction != usedFraction ||
      oldDelegate.softFraction != softFraction ||
      oldDelegate.hardFraction != hardFraction ||
      oldDelegate.reserveFraction != reserveFraction ||
      oldDelegate.track != track ||
      oldDelegate.used != used ||
      oldDelegate.line != line ||
      oldDelegate.reserve != reserve;
}
