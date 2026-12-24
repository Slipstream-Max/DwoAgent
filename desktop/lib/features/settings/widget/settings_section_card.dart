import 'package:flutter/widgets.dart';

import '../../../design/components/dwo_surface.dart';
import '../../../design/tokens/dwo_metrics.dart';

/// 设置页的一块：`DwoSectionHead`（14·600） + 一张 `$glass-fill` 的卡。
///
/// 卡片**不给左右内边距**，行与分隔线都按 [DwoMetrics.settingsRowInset] 内缩。
class SettingsSectionCard extends StatelessWidget {
  const SettingsSectionCard({
    super.key,
    required this.title,
    required this.rows,
    this.action,
    this.actions = const [],
    this.count,
  });

  final String title;
  final List<Widget> rows;
  final Widget? action;
  final List<Widget> actions;

  /// 标题右边那一下计数（`外部技能目录 2`）。
  final int? count;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: DwoMetrics.settingsHeadGap,
    children: [
      DwoSectionHead(
        title: title,
        count: count,
        actions: [?action, ...actions],
      ),
      SettingsRowsCard(rows: rows),
    ],
  );
}

class SettingsRowsCard extends StatelessWidget {
  const SettingsRowsCard({super.key, required this.rows});

  final List<Widget> rows;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: DwoGlassCard(
      padding: DwoMetrics.settingsCardPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0)
              const DwoDivider(
                indent: DwoMetrics.settingsRowInset,
                endIndent: DwoMetrics.settingsRowInset,
              ),
            rows[i],
          ],
        ],
      ),
    ),
  );
}
