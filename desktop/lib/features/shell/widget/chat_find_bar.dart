import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../features/settings/widget/dwo_font_scale.dart';
import '../../../l10n/dwo_l10n.dart';
import '../state/chat_search.dart';

/// 会话工作区右上角浮动查找条（贴近 `ChatSessionCapsule` 左侧）。
///
/// 视觉与右侧操作栏完全统一：外框 `shellPopupRadius`（12px）+ `4px` 内边距 +
/// 内输入框与按钮 `shellPopupItemRadius`（8px）同心圆角，内嵌 `Aa / ab / .*`
/// 开关收一层到 `6px`。
class ChatFindBar extends StatefulWidget {
  const ChatFindBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.snapshot,
    required this.maxWidth,
    required this.onQueryChanged,
    required this.onToggleCase,
    required this.onToggleWholeWord,
    required this.onToggleRegex,
    required this.onPrevious,
    required this.onNext,
    required this.onClose,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final ChatSearchSnapshot snapshot;
  final double maxWidth;
  final ValueChanged<String> onQueryChanged;
  final VoidCallback onToggleCase;
  final VoidCallback onToggleWholeWord;
  final VoidCallback onToggleRegex;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onClose;

  @override
  State<ChatFindBar> createState() => _ChatFindBarState();
}

class _ChatFindBarState extends State<ChatFindBar> {
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focused = widget.focusNode.hasFocus;
    widget.focusNode.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(covariant ChatFindBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_onFocusChanged);
      _focused = widget.focusNode.hasFocus;
      widget.focusNode.addListener(_onFocusChanged);
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocusChanged);
    super.dispose();
  }

  void _onFocusChanged() {
    if (!mounted) return;
    final next = widget.focusNode.hasFocus;
    if (next != _focused) setState(() => _focused = next);
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final hardware = HardwareKeyboard.instance;
    if (key == LogicalKeyboardKey.escape) {
      widget.onClose();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (hardware.isShiftPressed) {
        widget.onPrevious();
      } else {
        widget.onNext();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.f3) {
      if (hardware.isShiftPressed) {
        widget.onPrevious();
      } else {
        widget.onNext();
      }
      return KeyEventResult.handled;
    }
    if (hardware.isAltPressed &&
        !hardware.isControlPressed &&
        !hardware.isMetaPressed) {
      if (key == LogicalKeyboardKey.keyC) {
        widget.onToggleCase();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyW) {
        widget.onToggleWholeWord();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyR) {
        widget.onToggleRegex();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final isLight = dwo.brightness == Brightness.light;
    final snapshot = widget.snapshot;
    final query = snapshot.query;
    final hasQuery = query.text.isNotEmpty;
    final hasMatches = snapshot.matches.isNotEmpty;
    final width = math
        .min(DwoMetrics.shellChatFindWidth, widget.maxWidth)
        .clamp(220.0, DwoMetrics.shellChatFindWidth);

    final String? countLabel;
    final Color countColor;
    if (!hasQuery) {
      countLabel = null;
      countColor = dwo.textSecondary;
    } else if (snapshot.invalidRegex) {
      countLabel = context.tr('无效正则');
      countColor = dwo.danger;
    } else if (!hasMatches) {
      countLabel = snapshot.indexing ? context.tr('搜索中…') : context.tr('无结果');
      countColor = snapshot.indexing ? dwo.textSecondary : dwo.danger;
    } else {
      final suffix = snapshot.indexing
          ? '…'
          : snapshot.truncated
          ? '+'
          : '';
      countLabel =
          '${snapshot.activeIndex + 1} / ${snapshot.matches.length}$suffix';
      countColor = dwo.textSecondary;
    }

    final inputBorderColor = snapshot.invalidRegex
        ? dwo.danger
        : _focused
        ? dwo.accent
        : dwo.borderSoft;

    return DwoUiFontScaleOverride(
      child: Focus(
        skipTraversal: true,
        onKeyEvent: _handleKeyEvent,
        child: Container(
          key: const ValueKey('chat-find-bar'),
          width: width,
          height: DwoMetrics.shellChatFindHeight,
          padding: const EdgeInsets.all(DwoMetrics.shellChatFindPadding),
          decoration: BoxDecoration(
            color: dwo.menu,
            borderRadius: BorderRadius.circular(DwoMetrics.shellPopupRadius),
            border: Border.all(
              color: dwo.borderSoft,
              width: DwoMetrics.hairlineOf(context),
            ),
            boxShadow: [
              BoxShadow(
                color: dwo.scrim.withValues(alpha: isLight ? 0.06 : 0.18),
                blurRadius: 10,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Row(
            children: [
              Expanded(
                child: Container(
                  height: DwoMetrics.shellChatFindInputHeight,
                  padding: const EdgeInsets.only(left: 10, right: 3),
                  decoration: BoxDecoration(
                    color: dwo.inputFill,
                    borderRadius: BorderRadius.circular(
                      DwoMetrics.shellPopupItemRadius,
                    ),
                    border: Border.all(color: inputBorderColor, width: 1),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const ValueKey('chat-find-input'),
                          contextMenuBuilder: dwoEditableContextMenu,
                          controller: widget.controller,
                          focusNode: widget.focusNode,
                          onChanged: widget.onQueryChanged,
                          cursorColor: dwo.accent,
                          cursorWidth: 1.4,
                          maxLines: 1,
                          style: DwoText.body.copyWith(color: dwo.textPrimary),
                          decoration: InputDecoration.collapsed(
                            hintText: context.tr('查找'),
                            hintStyle: DwoText.body.copyWith(
                              color: dwo.textSecondary,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      _FindOptionButton(
                        key: const ValueKey('chat-find-case'),
                        tooltip: '${context.tr('区分大小写')} (Alt+C)',
                        active: query.matchCase,
                        onTap: widget.onToggleCase,
                        child: Text(
                          'Aa',
                          textScaler: TextScaler.noScaling,
                          style: DwoText.hint.copyWith(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            height: 1,
                          ),
                        ),
                      ),
                      const SizedBox(width: 2),
                      _FindOptionButton(
                        key: const ValueKey('chat-find-word'),
                        tooltip: '${context.tr('全词匹配')} (Alt+W)',
                        active: query.wholeWord,
                        onTap: widget.onToggleWholeWord,
                        child: const _WholeWordGlyph(),
                      ),
                      const SizedBox(width: 2),
                      _FindOptionButton(
                        key: const ValueKey('chat-find-regex'),
                        tooltip: '${context.tr('使用正则表达式')} (Alt+R)',
                        active: query.useRegex,
                        onTap: widget.onToggleRegex,
                        child: Text(
                          '.*',
                          textScaler: TextScaler.noScaling,
                          style: DwoText.mono.copyWith(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            height: 1,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (countLabel != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 7),
                  child: Text(
                    countLabel,
                    key: const ValueKey('chat-find-count'),
                    maxLines: 1,
                    softWrap: false,
                    textScaler: TextScaler.noScaling,
                    style: DwoText.shellChatFoot.copyWith(
                      color: countColor,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                )
              else
                const SizedBox(width: 4),
              const SizedBox(width: 4),
              _FindNavButton(
                key: const ValueKey('chat-find-prev'),
                icon: FLucideIcons.chevronUp,
                tooltip: '${context.tr('上一个匹配')} (Shift+Enter)',
                enabled: hasMatches,
                onTap: widget.onPrevious,
              ),
              const SizedBox(width: 2),
              _FindNavButton(
                key: const ValueKey('chat-find-next'),
                icon: FLucideIcons.chevronDown,
                tooltip: '${context.tr('下一个匹配')} (Enter)',
                enabled: hasMatches,
                onTap: widget.onNext,
              ),
              const SizedBox(width: 2),
              _FindNavButton(
                key: const ValueKey('chat-find-close'),
                icon: FLucideIcons.x,
                tooltip: '${context.tr('关闭查找')} (Esc)',
                enabled: true,
                onTap: widget.onClose,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 包装 [ChatFindBar] 进出场动效（与全站浮层共用 `DwoPopupTransition`）。
class AnimatedChatFindBar extends StatelessWidget {
  const AnimatedChatFindBar({
    super.key,
    required this.animation,
    required this.child,
  });

  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) => DwoPopupTransition(
    animation: animation,
    slideOffset: const Offset(0, -4),
    child: child,
  );
}

class _FindOptionButton extends StatefulWidget {
  const _FindOptionButton({
    super.key,
    required this.tooltip,
    required this.active,
    required this.onTap,
    required this.child,
  });

  final String tooltip;
  final bool active;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_FindOptionButton> createState() => _FindOptionButtonState();
}

class _FindOptionButtonState extends State<_FindOptionButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final Color? fill;
    final Color fg;
    if (widget.active) {
      fill = dwo.badgeDefaultFill;
      fg = dwo.badgeDefaultForeground;
    } else if (_hovered) {
      fill = dwo.rowFill;
      fg = dwo.textPrimary;
    } else {
      fill = null;
      fg = dwo.textSecondary;
    }

    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 90),
            width: DwoMetrics.shellChatFindOptionSize,
            height: DwoMetrics.shellChatFindOptionSize,
            decoration: BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(
                DwoMetrics.shellChatFindOptionRadius,
              ),
            ),
            child: Center(
              child: DefaultTextStyle.merge(
                style: TextStyle(color: fg),
                child: IconTheme.merge(
                  data: IconThemeData(color: fg),
                  child: widget.child,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FindNavButton extends StatefulWidget {
  const _FindNavButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final bool enabled;
  final VoidCallback onTap;

  @override
  State<_FindNavButton> createState() => _FindNavButtonState();
}

class _FindNavButtonState extends State<_FindNavButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final fg = !widget.enabled
        ? dwo.textDisabled
        : _hovered
        ? dwo.textPrimary
        : dwo.textSecondary;

    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 400),
      child: MouseRegion(
        cursor: widget.enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.enabled ? widget.onTap : null,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 90),
            width: DwoMetrics.shellChatFindNavSize,
            height: DwoMetrics.shellChatFindNavSize,
            decoration: BoxDecoration(
              color: widget.enabled && _hovered ? dwo.menuHover : null,
              borderRadius: BorderRadius.circular(
                DwoMetrics.shellPopupItemRadius,
              ),
            ),
            child: Center(child: Icon(widget.icon, size: 15, color: fg)),
          ),
        ),
      ),
    );
  }
}

/// 全词匹配图标：`ab` + 下方 U 形括弧底线，视觉贴近 IDE 查找条。
class _WholeWordGlyph extends StatelessWidget {
  const _WholeWordGlyph();

  @override
  Widget build(BuildContext context) {
    final color =
        DefaultTextStyle.of(context).style.color ?? context.dwo.textSecondary;
    return SizedBox(
      width: 16,
      height: 16,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned(
            top: 0.5,
            child: Text(
              'ab',
              textScaler: TextScaler.noScaling,
              style: DwoText.hint.copyWith(
                fontSize: 9.5,
                fontWeight: FontWeight.w600,
                height: 1.0,
                color: color,
              ),
            ),
          ),
          Positioned.fill(
            child: CustomPaint(painter: _WholeWordBracketPainter(color)),
          ),
        ],
      ),
    );
  }
}

class _WholeWordBracketPainter extends CustomPainter {
  const _WholeWordBracketPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final path = Path()
      ..moveTo(2, size.height - 4.2)
      ..lineTo(2, size.height - 2)
      ..lineTo(size.width - 2, size.height - 2)
      ..lineTo(size.width - 2, size.height - 4.2);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _WholeWordBracketPainter oldDelegate) =>
      oldDelegate.color != color;
}
