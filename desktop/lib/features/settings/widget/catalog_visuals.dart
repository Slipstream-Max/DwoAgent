import 'package:flutter/material.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../design/components/dwo_outer_shadow.dart';
import '../../../design/components/dwo_selection_menu.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../../../l10n/dwo_l10n.dart';

/// Strips protocol and trailing `/v1` slashes for quiet host display.
String cleanHostLabel(String baseUrl) {
  final trimmed = baseUrl.trim();
  if (trimmed.isEmpty) return '';
  final withScheme = trimmed.contains('://') ? trimmed : 'https://$trimmed';
  final uri = Uri.tryParse(withScheme);
  if (uri != null && uri.host.isNotEmpty) {
    return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
  }
  return trimmed
      .replaceFirst(RegExp(r'^https?://', caseSensitive: false), '')
      .replaceFirst(RegExp(r'/v1/?$', caseSensitive: false), '')
      .replaceAll(RegExp(r'/+$'), '');
}

/// Parses a leading positive integer token count from wire ints or strings like
/// `'128000 tokens'`.
int? parseLeadingTokens(Object? raw) {
  if (raw is int) return raw > 0 ? raw : null;
  if (raw is num) {
    final value = raw.toInt();
    return value > 0 ? value : null;
  }
  if (raw is String) {
    final first = raw.trim().split(RegExp(r'\s+')).firstOrNull;
    if (first == null || first.isEmpty) return null;
    final parsed = int.tryParse(first);
    return (parsed != null && parsed > 0) ? parsed : null;
  }
  return null;
}

/// Formats token counts compactly (`1M`, `1.05M`, `384k`, `128k`, `512`).
String formatCompactTokens(int value) {
  if (value <= 0) return '';
  if (value >= 1000000) {
    final m = value / 1000000;
    final formatted = m == m.roundToDouble()
        ? m.round().toString()
        : m.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
    return '${formatted}M';
  }
  if (value >= 1000) {
    if (value % 1000 == 0) return '${value ~/ 1000}k';
    if (value >= 10000) return '${(value / 1000).round()}k';
    final k = (value / 1000)
        .toStringAsFixed(1)
        .replaceFirst(RegExp(r'\.?0+$'), '');
    return '${k}k';
  }
  return '$value';
}

/// Renders positive capability glyphs only (multimodal, thinking, hosted tools).
class CatalogCapabilityIcons extends StatelessWidget {
  const CatalogCapabilityIcons({
    super.key,
    required this.hasImage,
    this.hasAudio = false,
    this.hasVideo = false,
    this.hasFileRef = false,
    required this.hasThinking,
    this.hostedToolCount = 0,
    this.iconSize = 12.5,
    this.spacing = 6,
    this.color,
  });

  final bool hasImage;
  final bool hasAudio;
  final bool hasVideo;
  final bool hasFileRef;
  final bool hasThinking;
  final int hostedToolCount;
  final double iconSize;
  final double spacing;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    if (!hasImage &&
        !hasAudio &&
        !hasVideo &&
        !hasThinking &&
        hostedToolCount <= 0) {
      return const SizedBox.shrink();
    }
    final l10n = DwoL10n.of(context);
    final iconColor = color ?? context.dwo.textSecondary.withValues(alpha: 0.88);
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: spacing,
      children: [
        if (hasImage)
          Tooltip(
            message: hasFileRef
                ? context.tr('图片输入 · 文件引用')
                : context.tr('支持图片输入'),
            child: Icon(FLucideIcons.eye, size: iconSize, color: iconColor),
          ),
        if (hasAudio)
          Tooltip(
            message: context.tr('支持音频输入'),
            child: Icon(FLucideIcons.mic, size: iconSize, color: iconColor),
          ),
        if (hasVideo)
          Tooltip(
            message: context.tr('支持视频输入'),
            child: Icon(FLucideIcons.video, size: iconSize, color: iconColor),
          ),
        if (hasThinking)
          Tooltip(
            message: context.tr('支持深度思考'),
            child: Icon(
              FLucideIcons.sparkles,
              size: iconSize,
              color: iconColor,
            ),
          ),
        if (hostedToolCount > 0)
          Tooltip(
            message: l10n.isEnglish
                ? '$hostedToolCount hosted tools'
                : '$hostedToolCount 个托管工具',
            child: Icon(FLucideIcons.globe, size: iconSize, color: iconColor),
          ),
      ],
    );
  }
}

/// Option for [CatalogSegmentedBar].
class CatalogSegmentItem<T> {
  const CatalogSegmentItem({
    required this.value,
    required this.label,
    this.itemKey,
    this.count,
  });

  final T value;
  final String label;
  final Key? itemKey;
  final int? count;
}

/// Compact glass segmented switcher aligned with Dwo's [DwoText.filterLabel]
/// (`14px`) and [DwoText.button] (`13px`) tokens.
class CatalogSegmentedBar<T> extends StatelessWidget {
  const CatalogSegmentedBar({
    super.key,
    required this.value,
    required this.items,
    required this.onChanged,
    this.height = 36,
    this.horizontalPadding = 12,
    this.compact = false,
    this.radius = 9,
    this.enabled = true,
  });

  final T value;
  final List<CatalogSegmentItem<T>> items;
  final ValueChanged<T>? onChanged;
  final double height;
  final double horizontalPadding;
  final bool compact;
  final double radius;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final interactive = enabled && onChanged != null;
    final pillRadius = (radius - 2).clamp(4.0, 12.0);
    return Opacity(
      opacity: interactive ? 1.0 : 0.55,
      child: Container(
        height: height,
        padding: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: dwo.glassTrack,
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(
            color: dwo.borderSoft,
            width: DwoMetrics.hairlineOf(context),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 2,
          children: [
            for (final item in items)
              _buildSegment(context, dwo, item, pillRadius, interactive),
          ],
        ),
      ),
    );
  }

  Widget _buildSegment(
    BuildContext context,
    dynamic dwo,
    CatalogSegmentItem<T> item,
    double pillRadius,
    bool interactive,
  ) {
    final selected = item.value == value;
    return GestureDetector(
      key: item.itemKey,
      behavior: HitTestBehavior.opaque,
      onTap: interactive ? () => onChanged!(item.value) : null,
      child: MouseRegion(
        cursor: interactive
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        child: DwoOuterShadow(
          borderRadius: BorderRadius.circular(pillRadius),
          color: selected
              ? context.dwo.selectedShadow.color
              : const Color(0x00000000),
          blurRadius: context.dwo.selectedShadow.blurRadius,
          offset: context.dwo.selectedShadow.offset,
          child: Container(
            height: height - 4,
            padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected ? dwo.glassThumb : Colors.transparent,
              borderRadius: BorderRadius.circular(pillRadius),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 5,
              children: [
                Text(
                  item.label,
                  maxLines: 1,
                  style: (compact ? DwoText.button : DwoText.filterLabel)
                      .copyWith(
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: selected ? dwo.textPrimary : dwo.textSecondary,
                      ),
                ),
                if (item.count case final count?)
                  Text(
                    '$count',
                    maxLines: 1,
                    style: (compact ? DwoText.bodySmall : DwoText.sectionCount)
                        .copyWith(
                          fontWeight: FontWeight.w500,
                          color: selected
                              ? dwo.textSecondary
                              : dwo.textSecondary.withValues(alpha: 0.72),
                        ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact vertical-label form input that syncs external resets without jumping
/// the caret during typing.
class CatalogCompactInput extends StatefulWidget {
  const CatalogCompactInput({
    super.key,
    required this.value,
    this.inputKey,
    this.hint,
    this.mono = false,
    this.obscure = false,
    this.height = DwoMetrics.settingsDetailInputHeight,
    this.onChanged,
    this.onSubmitted,
    this.trailing,
  });

  final String value;
  final Key? inputKey;
  final String? hint;
  final bool mono;
  final bool obscure;
  final double height;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final Widget? trailing;

  @override
  State<CatalogCompactInput> createState() => _CatalogCompactInputState();
}

class _CatalogCompactInputState extends State<CatalogCompactInput> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.value,
  );
  final FocusNode _focus = FocusNode();
  bool _focused = false;
  String? _lastEmitted;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_handleFocus);
  }

  void _handleFocus() {
    if (!mounted) return;
    setState(() => _focused = _focus.hasFocus);
    if (!_focus.hasFocus && _controller.text != widget.value) {
      _controller.text = widget.value;
      _lastEmitted = null;
    }
  }

  @override
  void didUpdateWidget(covariant CatalogCompactInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != _controller.text) {
      final externalChange =
          widget.value != oldWidget.value && widget.value != _lastEmitted;
      if (!_focus.hasFocus || externalChange) {
        _controller.value = TextEditingValue(
          text: widget.value,
          selection: TextSelection.collapsed(offset: widget.value.length),
        );
        _lastEmitted = null;
      }
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_handleFocus);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final isDark = dwo.brightness == Brightness.dark;
    final editable = widget.onChanged != null;
    final style = DwoText.shellSectionDialogInput.copyWith(
      fontFamilyFallback: widget.mono ? DwoFonts.monoFallback : null,
      color: editable ? dwo.textPrimary : dwo.textSecondary,
    );
    final textStyle = widget.obscure
        ? style.copyWith(
            fontFamily: DwoFonts.mono,
            fontFamilyFallback: DwoFonts.monoFallback,
            letterSpacing: -1.5,
          )
        : style;
    final hintStyle = style.copyWith(
      fontFamily: DwoFonts.cjk,
      letterSpacing: 0,
      color: dwo.textDisabled,
    );
    final fillColor = editable
        ? (isDark ? dwo.glassInset : dwo.glassFill)
        : (isDark ? dwo.surface.withValues(alpha: 0.45) : dwo.inputFill);
    return Container(
      height: widget.height,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: fillColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: _focused ? dwo.accent : dwo.borderSoft,
          width: _focused ? 1 : DwoMetrics.hairlineOf(context),
        ),
      ),
      child: Row(
        spacing: 6,
        children: [
          Expanded(
            child: editable
                ? TextField(
                    key: widget.inputKey,
                    contextMenuBuilder: dwoEditableContextMenu,
                    controller: _controller,
                    focusNode: _focus,
                    obscureText: widget.obscure,
                    obscuringCharacter: '•',
                    cursorColor: dwo.accent,
                    style: textStyle,
                    onChanged: (text) {
                      _lastEmitted = text;
                      widget.onChanged!(text);
                    },
                    onSubmitted: widget.onSubmitted,
                    decoration: InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.zero,
                      hintText: widget.hint,
                      hintStyle: hintStyle,
                    ),
                  )
                : Text(
                    key: widget.inputKey,
                    widget.value.isEmpty ? (widget.hint ?? '') : widget.value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: widget.value.isEmpty ? hintStyle : style,
                  ),
          ),
          ?widget.trailing,
        ],
      ),
    );
  }
}

/// 分段合并按钮：`[ ✨ 自动配置 | ⌄ ]`（左侧执行一键自动配置，右侧打开手动筛选/新增模型菜单）。
class SplitAutoConfigureButton extends StatefulWidget {
  const SplitAutoConfigureButton({
    super.key,
    required this.label,
    required this.icon,
    required this.primaryEnabled,
    required this.menuEnabled,
    required this.onPrimary,
    required this.onMenu,
    this.primaryKey,
    this.menuKey,
  });

  final String label;
  final IconData icon;
  final bool primaryEnabled;
  final bool menuEnabled;
  final VoidCallback onPrimary;
  final VoidCallback onMenu;
  final Key? primaryKey;
  final Key? menuKey;

  @override
  State<SplitAutoConfigureButton> createState() =>
      _SplitAutoConfigureButtonState();
}

class _SplitAutoConfigureButtonState extends State<SplitAutoConfigureButton> {
  bool _hoverPrimary = false;
  bool _hoverMenu = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final radius = DwoMetrics.buttonSmallRadius;
    return Container(
      height: DwoMetrics.buttonSmallHeight,
      decoration: BoxDecoration(
        color: dwo.glassTrack,
        borderRadius: BorderRadius.circular(radius),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          MouseRegion(
            cursor: widget.primaryEnabled
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            onEnter: (_) => setState(() => _hoverPrimary = true),
            onExit: (_) => setState(() => _hoverPrimary = false),
            child: GestureDetector(
              key: widget.primaryKey,
              behavior: HitTestBehavior.opaque,
              onTap: widget.primaryEnabled ? widget.onPrimary : null,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 90),
                opacity: widget.primaryEnabled ? 1 : 0.45,
                child: Container(
                  height: DwoMetrics.buttonSmallHeight,
                  padding: const EdgeInsets.only(left: 11, right: 9),
                  color: _hoverPrimary && widget.primaryEnabled
                      ? dwo.menuHover
                      : Colors.transparent,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: DwoMetrics.buttonSmallGap,
                    children: [
                      Icon(
                        widget.icon,
                        size: DwoMetrics.buttonSmallIcon,
                        color: dwo.textPrimary,
                      ),
                      Text(
                        widget.label,
                        style: DwoText.buttonSmall.copyWith(
                          color: dwo.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Container(
            width: 1,
            height: 16,
            color: dwo.borderSoft,
          ),
          MouseRegion(
            cursor: widget.menuEnabled
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            onEnter: (_) => setState(() => _hoverMenu = true),
            onExit: (_) => setState(() => _hoverMenu = false),
            child: GestureDetector(
              key: widget.menuKey,
              behavior: HitTestBehavior.opaque,
              onTap: widget.menuEnabled ? widget.onMenu : null,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 90),
                opacity: widget.menuEnabled ? 1 : 0.45,
                child: Container(
                  width: 28,
                  height: DwoMetrics.buttonSmallHeight,
                  color: _hoverMenu && widget.menuEnabled
                      ? dwo.menuHover
                      : Colors.transparent,
                  alignment: Alignment.center,
                  child: Icon(
                    FLucideIcons.chevronDown,
                    size: 13.5,
                    color: dwo.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
