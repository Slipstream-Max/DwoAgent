import 'package:flutter/widgets.dart';

import '../dwo_theme.dart';
import '../tokens/dwo_metrics.dart';
import '../tokens/dwo_typography.dart';

/// 8×8 状态点。
class DwoStatusDot extends StatelessWidget {
  const DwoStatusDot({
    super.key,
    required this.color,
    this.size = DwoMetrics.statusDot,
  });

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

/// 连接状态胶囊（设计稿 `Status Pill`：`已连接    12ms`）。
class DwoStatusPill extends StatelessWidget {
  const DwoStatusPill({
    super.key,
    required this.label,
    this.color,
    this.background,
  });

  final String label;
  final Color? color;
  final Color? background;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final fg = color ?? dwo.statusOk;

    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        height: DwoMetrics.statusPillHeight,
        padding: DwoMetrics.statusPillPadding,
        decoration: BoxDecoration(
          color: background ?? dwo.statusPillFill,
          borderRadius: BorderRadius.circular(DwoMetrics.statusPillHeight / 2),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: DwoMetrics.statusPillGap,
          children: [
            DwoStatusDot(color: fg),
            Text(label, style: DwoText.badge.copyWith(color: fg)),
          ],
        ),
      ),
    );
  }
}
