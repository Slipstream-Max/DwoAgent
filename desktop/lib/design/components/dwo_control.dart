import 'package:flutter/material.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../dwo_theme.dart';
import 'dwo_outer_shadow.dart';
import 'dwo_row.dart';
import '../tokens/dwo_metrics.dart';
import '../tokens/dwo_typography.dart';

/// 分段控件里的一格。
class DwoSegmentOption<T> {
  const DwoSegmentOption({
    required this.value,
    required this.icon,
    required this.label,
  });

  final T value;
  final IconData icon;
  final String label;
}

/// 侧栏与设置共用的分段按钮；选中时展开文案。
class DwoSegment extends StatelessWidget {
  const DwoSegment({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onPressed,
    this.iconOnly = false,
    this.itemPadding = DwoMetrics.shellSegmentItemPadding,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final bool iconOnly;
  final VoidCallback onPressed;

  /// 选中那颗左右的内边距（侧栏那条是 8，设置页照 `Settings Full` 是 12）。
  final double itemPadding;

  /// 选中段（图标 + 文案）那一格的宽度：按这条文案自己算。
  double widthFor(TextScaler textScaler) =>
      itemPadding * 2 +
      DwoMetrics.shellRowIcon +
      DwoMetrics.shellSegmentItemGap +
      labelWidth(label, textScaler: textScaler);

  /// 按真实样式量一遍文案 —— 宽度得跟着字体走，不能写死。
  static double labelWidth(
    String label, {
    TextScaler textScaler = TextScaler.noScaling,
  }) {
    final painter = TextPainter(
      text: TextSpan(text: label, style: DwoText.shellRow),
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  static double widthOf(
    String label, {
    double itemPadding = DwoMetrics.shellSegmentItemPadding,
    TextScaler textScaler = TextScaler.noScaling,
  }) =>
      itemPadding * 2 +
      DwoMetrics.shellRowIcon +
      DwoMetrics.shellSegmentItemGap +
      labelWidth(label, textScaler: textScaler);

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final textScaler = MediaQuery.textScalerOf(context);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onPressed,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: DwoOuterShadow(
          borderRadius: BorderRadius.circular(
            DwoMetrics.shellSegmentItemRadius,
          ),
          color: selected
              ? context.dwo.selectedShadow.color
              : const Color(0x00000000),
          blurRadius: context.dwo.selectedShadow.blurRadius,
          offset: context.dwo.selectedShadow.offset,
          child: AnimatedContainer(
            // 拖拽跨过让位阈值会切 `iconOnly`：这一下必须**瞬切**。
            // 动画的话中间几帧宽度还停在 74，而图标行的自然宽放不下 → 直接溢出报错。
            // （反过来 24 → 74 不用管：动画只会落后，落后就是更窄，不会溢出。）
            duration: iconOnly
                ? Duration.zero
                : const Duration(milliseconds: 160),
            curve: Curves.easeOutCubic,
            height: DwoMetrics.shellSegmentItemHeight,
            width: selected && !iconOnly
                ? widthFor(textScaler)
                : DwoMetrics.shellLeadSlot,
            decoration: BoxDecoration(
              color: selected ? dwo.glassThumb : null,
              borderRadius: BorderRadius.circular(
                DwoMetrics.shellSegmentItemRadius,
              ),
            ),
            // 宽度是动画出来的：选中瞬间文案就出来了，宽度还在 24 → 会撑爆。
            // 所以文案用 OverflowBox 按自然宽度排，外面用 ClipRect 裁。
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.center,
                minWidth: 0,
                maxWidth: double.infinity,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: DwoMetrics.shellSegmentItemGap,
                  children: [
                    Icon(
                      icon,
                      size: DwoMetrics.shellRowIcon,
                      color: selected ? dwo.accent : dwo.textPrimary,
                    ),
                    if (selected && !iconOnly)
                      Text(
                        label,
                        style: DwoText.shellRow.copyWith(
                          color: dwo.textPrimary,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// `Segmented Control` 整条：`$glass-track` 的轨道里排几颗 [DwoSegment]。
///
/// 轨道随当前按钮宽度一起伸缩，段间只留固定间距。
class DwoSegmented<T> extends StatelessWidget {
  const DwoSegmented({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.itemPadding = DwoMetrics.shellSegmentItemPadding,
  });

  final List<DwoSegmentOption<T>> options;
  final T value;
  final ValueChanged<T> onChanged;

  /// 与侧栏保持相同的选中段内边距。
  final double itemPadding;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Container(
      height: DwoMetrics.segmentedHeight,
      padding: DwoMetrics.segmentedPadding,
      decoration: BoxDecoration(
        color: dwo.glassTrack,
        borderRadius: BorderRadius.circular(DwoMetrics.segmentedRadius),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: DwoMetrics.segmentGap,
        children: [
          for (final option in options)
            DwoSegment(
              key: ValueKey(option.value),
              icon: option.icon,
              label: option.label,
              itemPadding: itemPadding,
              selected: option.value == value,
              onPressed: () => onChanged(option.value),
            ),
        ],
      ),
    );
  }
}

/// 每一格都常驻「图标 + 文案」的分段控件：选中那颗底下是一块会**滑过去**的白胶囊。
///
/// [DwoSegmented] 适合三档以上的预设（主题 `浅色 / 深色 / 系统`）：未选中的格子
/// 收成一颗图标，靠选中态把文案展开。这里大多只有两档、两边都得一眼认出来，所以
/// 文案一直留着，选中态改用一块滑动的胶囊（160ms / `easeOutCubic`）表示。
class DwoSlidingSegmented<T> extends StatelessWidget {
  const DwoSlidingSegmented({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    this.height = 32,
    this.radius = 8,
    this.itemPadding = 12,
    this.iconSize = 14,
    this.iconGap = 6,
    this.gap = 2,
  });

  final List<DwoSegmentOption<T>> options;
  final T value;
  final ValueChanged<T> onChanged;

  /// 整条轨道的高度。
  final double height;

  /// 轨道圆角。
  final double radius;

  /// 每格左右的内边距。
  final double itemPadding;

  /// 图标尺寸。
  final double iconSize;

  /// 图标与文案之间的间距。
  final double iconGap;

  /// 格与格之间的间距 —— 胶囊滑过去时不贴着邻居。
  final double gap;

  static const _inset = 2.0;
  static const _pillRadius = 6.0;

  /// 文案按**选中态的字重**量：选中的字更粗、更宽，两格都按它算就不会溢出。
  double _widthFor(String label, TextScaler textScaler) {
    final painter = TextPainter(
      text: TextSpan(
        text: label,
        style: DwoText.filterLabel.copyWith(
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
    )..layout();
    final width = painter.width;
    painter.dispose();
    // +1 是留给抗锯齿的零头：整数宽度比量出来的小数窄一点点就会报溢出。
    return itemPadding * 2 + iconSize + iconGap + width + 1;
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final textScaler = MediaQuery.textScalerOf(context);
    final widths = [
      for (final option in options) _widthFor(option.label, textScaler),
    ];
    final found = options.indexWhere((option) => option.value == value);
    final selected = found < 0 ? 0 : found;
    var left = 0.0;
    for (var i = 0; i < selected; i++) {
      left += widths[i] + gap;
    }

    return Container(
      height: height,
      padding: const EdgeInsets.all(_inset),
      decoration: BoxDecoration(
        color: dwo.glassTrack,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: dwo.borderSoft),
      ),
      child: Stack(
        children: [
          AnimatedPositioned(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOutCubic,
            left: left,
            top: 0,
            width: widths[selected],
            height: height - _inset * 2,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: dwo.glassFill,
                borderRadius: BorderRadius.circular(_pillRadius),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x0F000000),
                    blurRadius: 2,
                    offset: Offset(0, 1),
                  ),
                ],
              ),
            ),
          ),
          SizedBox(
            height: height - _inset * 2,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: gap,
              children: [
                for (final (index, option) in options.indexed)
                  SizedBox(
                    width: widths[index],
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onChanged(option.value),
                        child: Semantics(
                          button: true,
                          selected: index == selected,
                          label: option.label,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            spacing: iconGap,
                            children: [
                              Icon(
                                option.icon,
                                size: iconSize,
                                color: index == selected
                                    ? dwo.accent
                                    : dwo.textSecondary,
                              ),
                              Text(
                                option.label,
                                maxLines: 1,
                                style: DwoText.filterLabel.copyWith(
                                  fontSize: 13,
                                  fontWeight: index == selected
                                      ? FontWeight.w600
                                      : FontWeight.w500,
                                  color: index == selected
                                      ? dwo.textPrimary
                                      : dwo.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 稿子里的 `Stepper`（「界面字号」「聊天字号」…）：
/// `−` 与 `+` 各一颗 28（圆角 8、图标 14），中间 72 宽是**可以自己填的**一格。
///
/// [onMinus] / [onPlus] 传 null 就是那颗按不动（到边界了）；
/// [onSubmitted] 收到的是填进去的原文（调用方自己解析、夹范围）。
class DwoStepper extends StatelessWidget {
  const DwoStepper({
    super.key,
    required this.value,
    this.onMinus,
    this.onPlus,
    this.onSubmitted,
  });

  final String value;
  final VoidCallback? onMinus;
  final VoidCallback? onPlus;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: DwoMetrics.stepperHeight,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        DwoStepButton(icon: FLucideIcons.minus, onPressed: onMinus),
        SizedBox(
          width: DwoMetrics.stepperValueWidth,
          child: DwoInput(
            key: ValueKey(value),
            width: DwoMetrics.stepperValueWidth,
            mono: true,
            // 数字在整个格子里居中（左右两颗 −/+ 夹着，偏左会像没对齐）。
            center: true,
            initial: value,
            onSubmitted: onSubmitted,
            onFocusLost: onSubmitted,
          ),
        ),
        DwoStepButton(icon: FLucideIcons.plus, onPressed: onPlus),
      ],
    ),
  );
}

/// 步进器左右那两颗（也是「恢复默认字号」那种方形图标钮，只是尺寸不同）。
class DwoStepButton extends StatefulWidget {
  const DwoStepButton({super.key, required this.icon, this.onPressed});

  final IconData icon;
  final VoidCallback? onPressed;

  @override
  State<DwoStepButton> createState() => _DwoStepButtonState();
}

class _DwoStepButtonState extends State<DwoStepButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final enabled = widget.onPressed != null;

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: Container(
          width: DwoMetrics.stepperButton,
          height: DwoMetrics.stepperButton,
          decoration: BoxDecoration(
            color: _hover && enabled ? dwo.glassTrack : null,
            borderRadius: BorderRadius.circular(DwoMetrics.stepperButtonRadius),
          ),
          child: Icon(
            widget.icon,
            size: DwoMetrics.stepperIcon,
            color: enabled ? dwo.textPrimary : dwo.textDisabled,
          ),
        ),
      ),
    );
  }
}
