import 'package:flutter/widgets.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../dwo_theme.dart';
import '../tokens/dwo_metrics.dart';
import '../tokens/dwo_typography.dart';

/// 轻量提示条。
///
/// 设计稿里没有这个组件：连接成功/失败需要一个不占版面的反馈，
/// 所以用浮层（由 [DwoToastLayer] 绝对定位）而不是往页面里插一行文字——
/// 插行会把居中的卡片整体顶上去。
class DwoToast extends StatelessWidget {
  const DwoToast({super.key, required this.message, this.isError = false});

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final accent = isError ? dwo.dangerAction : dwo.statusOk;

    return Container(
      constraints: const BoxConstraints(maxWidth: DwoMetrics.toastMaxWidth),
      height: DwoMetrics.toastHeight,
      padding: DwoMetrics.toastPadding,
      decoration: BoxDecoration(
        color: dwo.menu,
        borderRadius: BorderRadius.circular(DwoMetrics.toastRadius),
        border: Border.all(color: dwo.menuBorder),
        boxShadow: const [
          BoxShadow(
            color: Color(0x33000000),
            blurRadius: 24,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          Icon(
            isError ? FLucideIcons.triangleAlert : FLucideIcons.circleCheck,
            size: DwoMetrics.toastIcon,
            color: accent,
          ),
          Flexible(
            child: Semantics(
              container: true,
              liveRegion: true,
              child: Text(
                message,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DwoText.bodySmall.copyWith(color: dwo.textPrimary),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
