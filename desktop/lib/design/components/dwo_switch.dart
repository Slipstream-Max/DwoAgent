import 'package:flutter/widgets.dart';

import '../dwo_theme.dart';
import '../tokens/dwo_metrics.dart';

/// 开关的两档尺寸。
enum DwoSwitchSize {
  /// 42×24、滑块 18、内缩 3（连接设置页「设为默认连接」那套）。
  regular,

  /// 32×18、滑块 14、内缩 2（渠道卡行尾、稿子 `Tools Skills` 行尾与
  /// `Skill Detail` 页头那颗小开关）。关闭态的轨道是 `switchTrackOffSmall`
  /// —— 暗色下也要看得见（不能拿压黑的 `glassInset` 顶）。
  compact,
}

/// 42×24 的开关，滑块 18、内缩 3（设计稿 `Switch`）；小的那档见 [DwoSwitchSize]。
class DwoSwitch extends StatelessWidget {
  const DwoSwitch({
    super.key,
    required this.value,
    this.onChanged,
    this.size = DwoSwitchSize.regular,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final DwoSwitchSize size;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final enabled = onChanged != null;
    final compact = size == DwoSwitchSize.compact;
    final width = compact
        ? DwoMetrics.switchSmallWidth
        : DwoMetrics.switchWidth;
    final height = compact
        ? DwoMetrics.switchSmallHeight
        : DwoMetrics.switchHeight;
    final thumb = compact
        ? DwoMetrics.switchSmallThumb
        : DwoMetrics.switchThumb;
    final inset = compact
        ? DwoMetrics.switchSmallInset
        : DwoMetrics.switchInset;

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? () => onChanged!(!value) : null,
        child: Opacity(
          opacity: enabled ? 1.0 : 0.45,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: width,
            height: height,
            padding: EdgeInsets.all(inset),
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            decoration: BoxDecoration(
              color: value
                  ? dwo.switchTrackOn
                  : (compact ? dwo.switchTrackOffSmall : dwo.switchTrackOff),
              borderRadius: BorderRadius.circular(height / 2),
            ),
            child: Container(
              width: thumb,
              height: thumb,
              decoration: BoxDecoration(
                color: dwo.switchThumb,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
