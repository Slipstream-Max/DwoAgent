import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../l10n/dwo_l10n.dart';
import '../dwo_theme.dart';
import '../tokens/dwo_typography.dart';

/// 模型选择入口。持续执行时用图标替代推理档位，窄窗下保留箭头。
class DwoModelLabel extends StatelessWidget {
  const DwoModelLabel({
    super.key,
    required this.name,
    required this.effort,
    required this.open,
    this.persistent = false,
  });

  final String name;
  final String effort;
  final bool open;
  final bool persistent;

  static const _gap = 4.0;
  static const _iconSize = 13.0;
  static const _persistentSize = 18.0;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return LayoutBuilder(
      builder: (context, box) {
        final textWidth = box.maxWidth - _iconSize - _gap;
        return ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320 + _iconSize + _gap),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: _gap,
            children: [
              if (textWidth > 0)
                Flexible(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.sectionTitle.copyWith(
                      color: dwo.textPrimary,
                    ),
                  ),
                ),
              if (persistent && textWidth >= _persistentSize + _gap)
                Icon(
                  FLucideIcons.infinity,
                  size: _persistentSize,
                  color: dwo.accent,
                  semanticLabel: context.tr('持续执行'),
                )
              else if (effort.isNotEmpty && textWidth >= 80)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: math.min(72, textWidth * 0.4),
                  ),
                  child: Text(
                    effort,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DwoText.bodySmall.copyWith(color: dwo.textSecondary),
                  ),
                ),
              AnimatedRotation(
                turns: open ? 0.5 : 0,
                duration: const Duration(milliseconds: 140),
                child: Icon(
                  FLucideIcons.chevronUp,
                  size: math.min(_iconSize, box.maxWidth),
                  color: dwo.textSecondary,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
