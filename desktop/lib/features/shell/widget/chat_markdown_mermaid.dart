import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_mermaid/flutter_mermaid.dart';
import 'package:markdown/markdown.dart' as md;

import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_colors.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';
import 'chat_media_viewer.dart';

/// ```mermaid 围栏块 → [MermaidElementBuilder]。
///
/// 只截取语言标记恰为 `mermaid` 的围栏块（大小写不敏感，反引号 / `~` 围栏都认）。
/// 其余围栏仍走聊天自己的代码块卡片，互不影响。
class MermaidBlockSyntax extends md.FencedCodeBlockSyntax {
  const MermaidBlockSyntax();

  @override
  bool canParse(md.BlockParser parser) {
    final match = pattern.firstMatch(parser.current.content);
    if (match == null) return false;
    final info =
        match.namedGroup('backtickInfo') ?? match.namedGroup('tildeInfo') ?? '';
    return info.trim().toLowerCase() == 'mermaid';
  }

  @override
  md.Node parse(md.BlockParser parser) {
    final match = pattern.firstMatch(parser.current.content)!;
    final marker = match.namedGroup('backtick') ?? match.namedGroup('tilde')!;
    final indent = match[1]!.length;
    final code = parseChildLines(
      parser,
      marker,
      indent,
    ).map((line) => line.content).join('\n').trim();
    return md.Element('mermaid', [md.Text(code)]);
  }
}

/// 把 `mermaid` 块节点渲染成聊天里的图表卡片。
class MermaidElementBuilder extends MarkdownElementBuilder {
  MermaidElementBuilder();

  @override
  bool isBlockElement() => true;

  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final code = element.textContent.trim();
    if (code.isEmpty) return const SizedBox.shrink();
    return _MermaidCard(code: code);
  }
}

// Keep the layout as well as the parse result across streaming rebuilds.
// Flowchart layout mutates the nodes, so cache separately for each style.
final _diagramCache = <(String, MermaidStyle), Widget>{};

Widget _renderDiagram(String code, MermaidStyle style) {
  final key = (code, style);
  final cached = _diagramCache[key];
  if (cached != null) return cached;
  if (_diagramCache.length >= 32) {
    _diagramCache.remove(_diagramCache.keys.first);
  }
  return _diagramCache[key] = _buildDiagram(code, style);
}

Widget _buildDiagram(String code, MermaidStyle style) {
  try {
    final data = const MermaidParser().parseWithData(code)?.diagram;
    if (data == null) return _MermaidFallback(code: code);
    if (data.type == DiagramType.flowchart) {
      final size = const DagreLayout().computeLayout(
        data,
        style,
        Size.infinite,
      );
      if (size.isEmpty || !size.isFinite) return _MermaidFallback(code: code);
      return ColoredBox(
        color: Color(style.backgroundColor),
        child: CustomPaint(
          size: size,
          painter: _ChatFlowchartPainter(diagram: data, style: style),
        ),
      );
    }
    return MermaidDiagram(
      code: code,
      style: style,
      errorBuilder: (context, error) =>
          SizedBox(width: 420, child: _MermaidFallback(code: code)),
    );
  } catch (_) {
    return _MermaidFallback(code: code);
  }
}

// flutter_mermaid's flowchart labels omit MermaidStyle.fontFamily. Use the
// chat font for both the on-screen diagram and the copied PNG.
class _ChatFlowchartPainter extends FlowchartPainter {
  const _ChatFlowchartPainter({required super.diagram, required super.style});

  @override
  void drawText(
    Canvas canvas,
    String text,
    Offset position,
    TextStyle textStyle, {
    TextAlign align = TextAlign.center,
    Color? backgroundColor,
    double? maxWidth,
  }) => super.drawText(
    canvas,
    text,
    position,
    textStyle.copyWith(fontFamily: style.fontFamily),
    align: align,
    backgroundColor: backgroundColor,
    maxWidth: maxWidth,
  );
}

/// 深 / 浅两套样式只在模块级建一次：实例身份稳定，重建时不会触发图重新布局；
/// 图内文字跟 App 正文字体走。
final MermaidStyle _darkMermaidStyle = MermaidStyle.dark().copyWith(
  fontFamily: DwoFonts.cjk,
  backgroundColor: DwoColors.dark.surface.toARGB32(),
);
final MermaidStyle _lightMermaidStyle = const MermaidStyle().copyWith(
  fontFamily: DwoFonts.cjk,
  backgroundColor: DwoColors.light.surface.toARGB32(),
);

Widget chatMermaid(String code) => _MermaidCard(code: code);

class _MermaidCard extends StatelessWidget {
  const _MermaidCard({required this.code});

  final String code;

  @override
  Widget build(BuildContext context) {
    final diagram = _renderDiagram(
      code,
      context.isDark ? _darkMermaidStyle : _lightMermaidStyle,
    );
    if (diagram is _MermaidFallback) return diagram;
    return ChatMediaPreview(
      code: code,
      enlarged: diagram,
      child: FittedBox(fit: BoxFit.scaleDown, child: diagram),
    );
  }
}

/// 画不出来时的落回：按代码块展示源码，别把内容吞了。
class _MermaidFallback extends StatelessWidget {
  const _MermaidFallback({required this.code});

  final String code;

  @override
  Widget build(BuildContext context) {
    final colors = context.dwo;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: colors.chatCodeSurface,
        border: Border.all(color: colors.borderSoft),
        borderRadius: BorderRadius.circular(DwoMetrics.shellChatCodeRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            code,
            style: DwoText.shellChatCode.copyWith(color: colors.textPrimary),
          ),
          const SizedBox(height: 8),
          Text(
            context.tr('Mermaid 渲染失败，已按源码展示'),
            style: DwoText.bodySmall.copyWith(color: colors.textSecondary),
          ),
        ],
      ),
    );
  }
}
