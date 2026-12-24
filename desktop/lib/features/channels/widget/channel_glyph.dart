import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../../design/dwo_theme.dart';
import '../model/channel_models.dart';

/// 渠道的品牌标：单色 SVG，颜色跟着调用方给的主题色走（默认 `textPrimary`）。
///
/// 四张标都是线稿（`stroke="currentColor"`），和界面里其余 lucide 图标的笔触
/// 一个调子；不另开品牌色 —— 深浅两套主题里都只靠文字色区分层级。
class ChannelGlyph extends StatelessWidget {
  const ChannelGlyph({
    super.key,
    required this.kind,
    this.size = 20,
    this.color,
  });

  final ChannelKind kind;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final tint = color ?? context.dwo.textPrimary;
    final box = size * kind.glyphScale;
    // 飞书只有官方的彩色位图（他们没出单色 SVG），这一颗按 alpha 蒙版染色：
    // 两块形状之间那道透明的缝会原样留下，等于一只单色的鸟。
    if (kind.glyph.endsWith('.png')) {
      return Image.asset(
        kind.glyph,
        width: box,
        height: box,
        fit: BoxFit.contain,
        color: tint,
        colorBlendMode: BlendMode.srcIn,
        filterQuality: FilterQuality.high,
      );
    }
    return SvgPicture.asset(
      kind.glyph,
      width: box,
      height: box,
      theme: SvgTheme(currentColor: tint),
    );
  }
}
