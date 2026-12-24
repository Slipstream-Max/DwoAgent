part of '../settings_page.dart';

/// 一行：左边 label（+ 可选说明），右边那块控件。
/// 「辅助任务」：默认收起，点「更多」把标题生成 / 会话预测 原样铺开。
///
/// 子项和主行同一套 [_Row] 和分隔线，不缩进 —— 层级只靠这行自己表达。
class _AuxiliaryTasks extends StatefulWidget {
  const _AuxiliaryTasks({required this.snapshot, required this.controller});

  final SettingsSnapshot snapshot;
  final SettingsController controller;

  @override
  State<_AuxiliaryTasks> createState() => _AuxiliaryTasksState();
}

class _AuxiliaryTasksState extends State<_AuxiliaryTasks> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final snapshot = widget.snapshot;
    final controller = widget.controller;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Row(
          label: l10n.t('辅助任务'),
          child: Semantics(
            button: true,
            expanded: _expanded,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => setState(() => _expanded = !_expanded),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: DwoMetrics.taskChipGap,
                  children: [
                    Text(
                      l10n.t(_expanded ? '收起' : '更多'),
                      style: DwoText.rowValue.copyWith(
                        color: dwo.textSecondary,
                      ),
                    ),
                    Icon(
                      _expanded
                          ? FLucideIcons.chevronUp
                          : FLucideIcons.chevronDown,
                      size: DwoMetrics.editorValueChevron,
                      color: dwo.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        AnimatedSize(
          duration: DwoMetrics.shellSectionAnimDuration,
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: _expanded
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const DwoDivider(),
                    _Row.model(
                      label: l10n.t('标题生成'),
                      child: ManagementGate(
                        method: 'config.set',
                        scope: 'settings',
                        child: _ModelMode(
                          id: 'title',
                          mode: !snapshot.titleGenerationEnabled
                              ? 'none'
                              : snapshot.titleModel.isEmpty
                              ? 'session'
                              : 'model',
                          noneLabel: l10n.t('无（截取前 10 字）'),
                          onMode: controller.setTitleMode,
                          modelOf: (s) => s.titleModel,
                          reasoningOf: (s) => s.titleReasoning,
                          onSave: controller.setTitleModelAndReasoning,
                        ),
                      ),
                    ),
                    const DwoDivider(),
                    _Row.model(
                      label: l10n.t('会话预测'),
                      child: _ModelMode(
                        id: 'prediction',
                        mode: !snapshot.inputPredictionEnabled
                            ? 'none'
                            : snapshot.inputPredictionModel.isEmpty
                            ? 'session'
                            : 'model',
                        noneLabel: l10n.t('无'),
                        onMode: (mode) async {
                          await controller.setInputPredictionMode(mode);
                          return true;
                        },
                        modelOf: (s) => s.inputPredictionModel,
                        reasoningOf: (s) => s.inputPredictionReasoning,
                        onSave: (model, reasoning) async {
                          await controller.setInputPredictionModelAndReasoning(
                            model,
                            reasoning,
                          );
                          return true;
                        },
                      ),
                    ),
                  ],
                )
              : const SizedBox(width: double.infinity, height: 0),
        ),
      ],
    );
  }
}

/// 「压缩触发比例」的 −/+ 档位：每次 5 个百分点。
class _CompressRatioStepper extends StatelessWidget {
  const _CompressRatioStepper({
    required this.percent,
    required this.controller,
  });

  final int percent;
  final SettingsController controller;

  static const step = 5;

  @override
  Widget build(BuildContext context) => DwoStepper(
    value: '$percent%',
    onMinus: percent - step >= 1
        ? () => controller.setCompressRatioPercent(percent - step)
        : null,
    onPlus: percent + step <= 100
        ? () => controller.setCompressRatioPercent(percent + step)
        : null,
    onSubmitted: controller.setCompressRatio,
  );
}

class _Row extends StatelessWidget {
  const _Row({
    required this.label,
    required this.child,
    this.description,
    this.tall = false,
  });

  // 给模型名一个有界的宽度，长名称省略时仍保留左侧标题和右侧档位。
  _Row.model({
    required String label,
    required Widget child,
    String? description,
  }) : this(
         label: label,
         description: description,
         tall: description != null,
         child: Expanded(
           flex: 2,
           child: Align(alignment: Alignment.centerRight, child: child),
         ),
       );

  final String label;
  final String? description;
  final Widget child;

  /// 带说明那档高 60，一行字那档 56。
  final bool tall;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final desc = description;

    return _inset(
      height: tall
          ? DwoMetrics.settingsRowTallHeight
          : DwoMetrics.settingsRowHeight,
      left: desc == null
          ? Text(
              label,
              style: DwoText.settingsRowTitle.copyWith(color: dwo.textPrimary),
            )
          : Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: DwoMetrics.settingsRowTextGap,
              children: [
                Text(
                  label,
                  style: DwoText.settingsRowTitle.copyWith(
                    color: dwo.textPrimary,
                  ),
                ),
                Text(
                  desc,
                  style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
                ),
              ],
            ),
      right: child,
    );
  }
}

class _ModelMode extends StatefulWidget {
  const _ModelMode({
    required this.id,
    required this.mode,
    required this.onMode,
    required this.modelOf,
    required this.reasoningOf,
    required this.onSave,
    this.noneLabel,
  });

  final String mode;
  final String id;
  final String? noneLabel;
  final Future<bool> Function(String) onMode;
  final String Function(SettingsSnapshot) modelOf;
  final String Function(SettingsSnapshot) reasoningOf;
  final Future<bool> Function(String, String) onSave;

  @override
  State<_ModelMode> createState() => _ModelModeState();
}

class _ModelModeState extends State<_ModelMode> {
  @override
  Widget build(BuildContext context) {
    return SettingsModelPicker(
      key: ValueKey('mode-${widget.id}'),
      mode: widget.mode,
      noneModeLabel: widget.noneLabel,
      onMode: widget.onMode,
      emptyLabel: context.tr('选择模型'),
      modelOf: widget.modelOf,
      reasoningOf: widget.reasoningOf,
      onSave: widget.onSave,
    );
  }
}

/// Provider / 连接那种「一行名字 + 一行小字」的 68 高行。
class _TwoLineRow extends StatelessWidget {
  const _TwoLineRow({
    required this.label,
    required this.description,
    required this.child,
  });

  final String label;
  final String description;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return _inset(
      height: DwoMetrics.providerRowHeight,
      gap: DwoMetrics.providerRowGap,
      left: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: DwoMetrics.settingsRowTextGap,
        children: [
          Text(
            label,
            style: DwoText.settingsRowTitle.copyWith(color: dwo.textPrimary),
          ),
          Text(
            description,
            style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
          ),
        ],
      ),
      right: child,
    );
  }
}

/// 行外壳：左右按 [DwoMetrics.settingsRowInset] 内缩，右边那块贴右。
Widget _inset({
  required double height,
  required Widget left,
  required Widget right,
  double gap = DwoMetrics.settingsRowGap,
}) => Padding(
  padding: const EdgeInsets.symmetric(horizontal: DwoMetrics.settingsRowInset),
  child: ConstrainedBox(
    constraints: BoxConstraints(minHeight: height),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        spacing: gap,
        children: [
          Expanded(child: left),
          right,
        ],
      ),
    ),
  ),
);

/// 右上那颗 32×32 的方形图标钮（稿子 `Reset`）。
class _SquareIconButton extends StatelessWidget {
  const _SquareIconButton({required this.icon, this.onPressed});

  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return SizedBox(
      width: DwoMetrics.settingsIconButton,
      height: DwoMetrics.settingsIconButton,
      child: IconButton(
        onPressed: onPressed,
        padding: EdgeInsets.zero,
        iconSize: DwoMetrics.settingsIconButtonIcon,
        icon: Icon(
          icon,
          color: onPressed == null ? dwo.textDisabled : dwo.textSecondary,
        ),
      ),
    );
  }
}

class _ProviderOverviewRow extends StatelessWidget {
  const _ProviderOverviewRow({
    super.key,
    required this.provider,
    required this.onPressed,
  });

  final ProviderEntry provider;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final host = cleanHostLabel(provider.baseUrl);

    return Semantics(
      button: true,
      child: DwoHoverFill(
        color: dwo.menuHover,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onPressed,
          child: Container(
            constraints: const BoxConstraints(
              minHeight: DwoMetrics.providerRowHeight,
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: DwoMetrics.settingsRowInset,
              vertical: 10,
            ),
            child: Row(
              spacing: 12,
              children: [
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 3,
                    children: [
                      Row(
                        spacing: 8,
                        children: [
                          Flexible(
                            child: Text(
                              provider.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: DwoText.settingsRowTitle.copyWith(
                                color: provider.enabled
                                    ? dwo.textPrimary
                                    : dwo.textSecondary,
                              ),
                            ),
                          ),
                          if (!provider.enabled)
                            Text(
                              l10n.t('已停用'),
                              maxLines: 1,
                              style: DwoText.bodySmall.copyWith(
                                fontWeight: FontWeight.w400,
                                color: dwo.textSecondary,
                              ),
                            ),
                        ],
                      ),
                      if (host.isNotEmpty)
                        Text(
                          host,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.bodySmall.copyWith(
                            fontFamilyFallback: DwoFonts.monoFallback,
                            color: dwo.textSecondary,
                          ),
                        ),
                    ],
                  ),
                ),
                Text(
                  l10n.modelCount(provider.modelCount),
                  style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
                ),
                Icon(
                  FLucideIcons.chevronRight,
                  size: 16,
                  color: dwo.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FamilyOverviewRow extends StatelessWidget {
  const _FamilyOverviewRow({
    super.key,
    required this.family,
    required this.modified,
    required this.onPressed,
  });

  final ModelFamilyEntry family;
  final bool modified;
  final VoidCallback onPressed;

  String _maxContext() {
    var maxCtx = 0;
    for (final model in family.models) {
      final value =
          parseLeadingTokens(model.context) ??
          parseLeadingTokens(model.contextShort) ??
          0;
      if (value > maxCtx) maxCtx = value;
    }
    return formatCompactTokens(maxCtx);
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final l10n = DwoL10n.of(context);
    final maxCtx = _maxContext();
    final meta = maxCtx.isEmpty
        ? l10n.modelCount(family.modelCount)
        : '$maxCtx · ${l10n.modelCount(family.modelCount)}';

    return Semantics(
      button: true,
      child: DwoHoverFill(
        color: dwo.menuHover,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onPressed,
          child: Container(
            constraints: const BoxConstraints(
              minHeight: DwoMetrics.settingsRowHeight,
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: DwoMetrics.settingsRowInset,
              vertical: 10,
            ),
            child: Row(
              spacing: 12,
              children: [
                Expanded(
                  child: Row(
                    spacing: 8,
                    children: [
                      Flexible(
                        child: Text(
                          family.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DwoText.settingsRowTitle.copyWith(
                            color: dwo.textPrimary,
                          ),
                        ),
                      ),
                      if (modified)
                        Text(
                          l10n.t('已修改'),
                          maxLines: 1,
                          style: DwoText.bodySmall.copyWith(
                            fontWeight: FontWeight.w500,
                            color: dwo.accent,
                          ),
                        ),
                    ],
                  ),
                ),
                Text(
                  meta,
                  style: DwoText.bodySmall.copyWith(
                    fontFamilyFallback: DwoFonts.monoFallback,
                    color: dwo.textSecondary,
                  ),
                ),
                Icon(
                  FLucideIcons.chevronRight,
                  size: 16,
                  color: dwo.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
