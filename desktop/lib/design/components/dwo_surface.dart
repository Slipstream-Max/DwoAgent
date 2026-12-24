import 'package:flutter/widgets.dart';

import '../dwo_theme.dart';
import '../tokens/dwo_metrics.dart';
import '../tokens/dwo_typography.dart';

/// 工作区页面里那块玻璃卡片（稿子 `Section Card` / `Card` / `Code Block`）。
///
/// 圆角 14、`$glass-fill` 底、`$border-soft` **内**描边（宽 1 物理像素）——
/// 描边画在内容之上、不吃布局（`BoxDecoration(border:)` 会把内容挤窄 2px），
/// 跟 `DwoPopupPanel` 一个路子。默认左右内边距 18、上下不给：行自己带高度
/// （技能行 68、基本信息行 56、执行历史行 64），卡片正好包住它们；要自己
/// 留白的（`Code Block` 的 `[16,18]`、任务卡片的 22）传 `padding`。
///
/// 工具 / 频道 / 任务三页共用（稿子 `Tools Skills QxWvW`、`Channels SeO3T`、
/// `Tasks IvmHA`）。
class DwoGlassCard extends StatelessWidget {
  const DwoGlassCard({super.key, required this.child, this.padding, this.fill});

  final Widget child;
  final EdgeInsetsGeometry? padding;

  /// 底色覆盖。默认 `null` = `glassFill`（8% 的玻璃——给垫在页面底上的
  /// 卡片用）。**浮在滚动内容上的**（问卷卡片这类）要传不透的底
  /// （`Color.alphaBlend(dwo.glassTrack, dwo.surface)`），否则底下的字会
  /// 透上来。
  final Color? fill;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final radius = BorderRadius.circular(DwoMetrics.cardRadius);

    return Stack(
      // `passthrough`：把父级给的约束原样交给灰底那层。
      //
      // 默认的 `loose` 会把**非定位**子项（灰底 + 内边距 + 内容）按它自己的
      // 尺寸摆 —— 父级给死宽度时，灰底缩到文字宽度，而 `Positioned.fill` 的
      // 线框照样铺满整个 `Stack`：就成了「线框满宽、灰底贴文字」，两块不齐
      // （浅色主题下最刺眼）。`passthrough` 之后灰底和线框永远同一个矩形。
      fit: StackFit.passthrough,
      children: [
        ClipRRect(
          borderRadius: radius,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: fill ?? dwo.glassFill,
              borderRadius: radius,
            ),
            child: Padding(
              padding: padding ?? DwoMetrics.cardPadding,
              child: child,
            ),
          ),
        ),
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: radius,
                border: Border.all(
                  color: dwo.borderSoft,
                  width: DwoMetrics.hairlineOf(context),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 小节头（`Section Head`）：左边标题（+ 可选计数），右边动作，高至少 20。
///
/// 头和卡片之间那 12 的空档**不在这儿** —— 由调用方用
/// `DwoMetrics.cardSectionGap` 排（`内容` 那个头还挂着一颗 32 高的按钮，
/// 行高得跟着它长，所以这里只给下限）。
class DwoSectionHead extends StatelessWidget {
  const DwoSectionHead({
    super.key,
    required this.title,
    this.count,
    this.actions = const [],
  });

  final String title;

  /// 标题紧跟着的那颗计数（`已安装 10` 的 `10`）。
  final int? count;

  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;

    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: DwoMetrics.sectionHeadHeight,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final heading = Row(
            mainAxisSize: MainAxisSize.min,
            spacing: DwoMetrics.sectionHeadGap,
            children: [
              Flexible(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DwoText.sectionHead.copyWith(color: dwo.textSecondary),
                ),
              ),
              if (count case final count?)
                Text(
                  '$count',
                  style: DwoText.sectionCount.copyWith(
                    color: dwo.textSecondary,
                  ),
                ),
            ],
          );
          if (actions.isEmpty) {
            return Align(alignment: Alignment.centerLeft, child: heading);
          }
          if (constraints.hasBoundedWidth && constraints.maxWidth < 460) {
            return SizedBox(
              width: constraints.maxWidth,
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: DwoMetrics.sectionHeadGap,
                runSpacing: 8,
                children: [
                  heading,
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: DwoMetrics.sectionHeadGap,
                    runSpacing: 8,
                    children: actions,
                  ),
                ],
              ),
            );
          }
          return Row(
            spacing: DwoMetrics.sectionHeadGap,
            children: [
              Expanded(
                child: Align(alignment: Alignment.centerLeft, child: heading),
              ),
              ...actions,
            ],
          );
        },
      ),
    );
  }
}

/// 行与行之间那条 1px 分隔线（稿子 `Divider`）。
class DwoDivider extends StatelessWidget {
  const DwoDivider({super.key, this.indent = 0, this.endIndent = 0});

  final double indent;
  final double endIndent;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 1,
    child: Padding(
      padding: EdgeInsets.only(left: indent, right: endIndent),
      child: ColoredBox(color: context.dwo.borderSoft),
    ),
  );
}
