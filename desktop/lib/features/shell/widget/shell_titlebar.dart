import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' show ReorderableListView, Tooltip;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';
import 'package:window_manager/window_manager.dart';

import '../../../app_shell/window_drag_regions.dart';
import '../../../design/components/dwo_action.dart';
import '../../../design/components/dwo_popup.dart';
import '../../../design/components/dwo_scroll_fade.dart';
import '../../../design/components/dwo_button.dart';
import '../../../design/components/dwo_dialog.dart';
import '../../../design/components/dwo_step_spinner.dart';
import '../../../design/components/dwo_window_controls.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../design/tokens/dwo_typography.dart';
import '../model/shell_models.dart';
import '../model/split_layout.dart';
import 'workspace_tabs.dart';
import '../model/workspace.dart';
import '../state/shell_controller.dart';
import '../state/tab_peel.dart';
import 'chat_session_capsule.dart' show SessionTabDetailsButton;
import 'session_activity.dart';
import 'split_layout_preview.dart';
import 'shell_sidebar_transition.dart';
import '../../../l10n/dwo_l10n.dart';

part 'titlebar/titlebar_tabs.dart';
part 'titlebar/titlebar_tab_views.dart';

/// Titlebar：搜索区(252) + Tabs + 拖拽区 + 窗口按钮。
class ShellTitlebar extends ConsumerStatefulWidget {
  const ShellTitlebar({super.key});

  @override
  ConsumerState<ShellTitlebar> createState() => _ShellTitlebarState();
}

class _ShellTitlebarState extends ConsumerState<ShellTitlebar>
    with WindowListener {
  final _dragRegions = DwoWindowDragRegions();

  final _brandKey = GlobalKey(debugLabel: 'titlebar-brand-drag');
  final _tabsGapKey = GlobalKey(debugLabel: 'titlebar-gap-drag');
  bool _fullScreen = false;
  Duration? _lastTitlebarTapTime;
  Offset? _lastTitlebarTapPos;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    unawaited(_syncFullScreen());
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    // 小窗复用同一个原生窗口。旧矩形留在 Windows 端会让标题栏按钮
    // 的点击被 WM_NCHITTEST 判成拖窗，恢复主窗时新标题栏会重新上报。
    _dragRegions.dispose();
    super.dispose();
  }

  Future<void> _syncFullScreen() async {
    try {
      final fullScreen = await windowManager.isFullScreen();
      if (mounted && _fullScreen != fullScreen) {
        setState(() => _fullScreen = fullScreen);
      }
    } catch (_) {
      // 非桌面平台或测试环境没有原生窗口实现，保持默认值。
    }
  }

  @override
  void onWindowEnterFullScreen() {
    if (mounted && !_fullScreen) setState(() => _fullScreen = true);
  }

  @override
  void onWindowLeaveFullScreen() {
    if (mounted && _fullScreen) setState(() => _fullScreen = false);
  }

  Future<void> _startDragging() async {
    _lastTitlebarTapTime = null;
    _lastTitlebarTapPos = null;
    try {
      // 拖动时先把浮层收掉，免得它冻在半路（原来由 `_DragArea` 干这件事）。
      ref.read(shellControllerProvider.notifier).closePopup();
      await windowManager.startDragging();
    } catch (_) {
      // 非桌面平台或窗口未就绪时忽略。
    }
  }

  void _handleTitlebarPointerDown(PointerDownEvent event) {
    if (event.buttons != kPrimaryMouseButton &&
        event.kind == PointerDeviceKind.mouse) {
      return;
    }
    final prevTime = _lastTitlebarTapTime;
    final prevPos = _lastTitlebarTapPos;
    if (prevTime != null &&
        prevPos != null &&
        event.timeStamp - prevTime <= kDoubleTapTimeout &&
        (event.position - prevPos).distance <= kDoubleTapSlop) {
      _lastTitlebarTapTime = null;
      _lastTitlebarTapPos = null;
      unawaited(_toggleMaximize());
      return;
    }
    _lastTitlebarTapTime = event.timeStamp;
    _lastTitlebarTapPos = event.position;
  }

  Future<void> _toggleMaximize() async {
    try {
      ref.read(shellControllerProvider.notifier).closePopup();
      if (await windowManager.isMaximized()) {
        await windowManager.unmaximize();
      } else {
        await windowManager.maximize();
      }
    } catch (_) {
      // 非桌面平台或窗口未就绪时忽略。
    }
  }

  void _scheduleDragRegionsReport() =>
      _dragRegions.report(context, [_brandKey, _tabsGapKey]);

  @override
  Widget build(BuildContext context) {
    _scheduleDragRegionsReport();
    final visibleSidebar = ShellSidebarScope.visibleWidth(
      context,
      ref.watch(shellControllerProvider.select((state) => state.sidebarWidth)),
    );
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final macTrafficInset = isMac && !_fullScreen
        ? DwoMetrics.macTrafficLightsWidth
        : 0.0;
    return SizedBox(
      height: DwoMetrics.snapToPixel(DwoMetrics.shellTitlebarHeight, dpr),
      // 窗口拖动放在整条标题栏**背后**的一层，而不是包住所有内容：
      // Tab / 按钮自己吃掉指针，没被吃掉的空白处才拖窗口。这样 Tab 的
      // 拖拽排序不会跟标题栏拖动抢手势。
      child: Stack(
        fit: StackFit.expand,
        children: [
          // The brand sits on the same backdrop as the sidebar. Once the
          // sidebar closes, the remaining toggle sits on the solid work area.
          Positioned.fill(
            left: visibleSidebar,
            child: ClipPath(
              clipper: WorkspaceHeaderClipper(
                ref.watch(
                  shellControllerProvider.select(
                    (s) =>
                        s.nav == null &&
                            s.settingsSection == null &&
                            s.splitGroups.isEmpty
                        ? s.workspace
                        : const WorkspaceGroup.empty(),
                  ),
                ),
                dpr,
              ),
              child: ColoredBox(
                key: const ValueKey('titlebar-surface'),
                color: context.dwo.surface,
              ),
            ),
          ),
          Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _handleTitlebarPointerDown,
            // Windows 触控板双指是 `PointerPanZoom`，交给系统原生拖动；
            // macOS 上双指滑动是滚动手势，不应在标题栏空白处误触发拖窗。
            onPointerPanZoomStart: isMac ? null : (_) => _startDragging(),
            child: GestureDetector(
              excludeFromSemantics: true,
              behavior: HitTestBehavior.opaque,
              supportedDevices: isMac
                  ? const {
                      PointerDeviceKind.mouse,
                      PointerDeviceKind.touch,
                      PointerDeviceKind.stylus,
                      PointerDeviceKind.invertedStylus,
                    }
                  : null,
              // 保留空 onTap，让单击不会落入唯一竞争者 PanRecognizer 而误触发 startDragging。
              onTap: () {},
              onPanStart: (_) => _startDragging(),
            ),
          ),
          Row(
            children: [
              _SearchArea(
                brandKey: _brandKey,
                visibleSidebar: visibleSidebar,
                macTrafficInset: macTrafficInset,
                onGeometryChanged: _scheduleDragRegionsReport,
              ),
              // 标签条吃掉搜索区与窗口按钮之间的**全部**宽度：标签多了就在条内滚，
              // 不再被一个拖拽区截掉一截。
              Expanded(
                child:
                    ref.watch(
                      shellControllerProvider.select(
                        (s) => s.splitGroups.isEmpty,
                      ),
                    )
                    ? WorkspaceTopBars(
                        gapKey: _tabsGapKey,
                        macInset: macTrafficInset,
                        onGeometryChanged: _scheduleDragRegionsReport,
                      )
                    : GroupTabStrip(
                        gapKey: _tabsGapKey,
                        macTrafficInset: macTrafficInset,
                        onGeometryChanged: _scheduleDragRegionsReport,
                      ),
              ),
              DwoWindowControls(),
            ],
          ),
        ],
      ),
    );
  }
}

class _SearchArea extends ConsumerWidget {
  const _SearchArea({
    required this.brandKey,
    required this.visibleSidebar,
    required this.macTrafficInset,
    required this.onGeometryChanged,
  });

  final GlobalKey brandKey;
  final double visibleSidebar;
  final double macTrafficInset;
  final VoidCallback onGeometryChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 侧栏宽度 / 收起进度 / 搜索结果都会挪动品牌区，报给原生端的矩形
    // 必须跟着这一帧重新量。
    onGeometryChanged();
    final dwo = context.dwo;
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    // 设置模式里搜会话 / 项目没有意义，那颗搜索图标先收起来。
    final inSettings = ref.watch(
      shellControllerProvider.select((state) => state.settingsSection != null),
    );
    final toggle = ref.read(shellControllerProvider.notifier).toggleSidebar;
    final openSearch = ref.read(shellControllerProvider.notifier).openSearch;
    final progress = ShellSidebarScope.of(context);

    // 品牌那一格是**算出来的**，不跟图标平分剩下的宽度 —— 平分的话 200 宽时
    // 它只拿到 87，26 号字（127.4px）会被砍成「Dwo…」。右边两颗图标是固定占用：
    // 搜索图标 18 + 折叠按钮 28（= 44 的 Toggle Area 去掉两侧 8 内边距）= 46。
    const iconsWidth =
        DwoMetrics.shellSearchIcon +
        DwoMetrics.shellSidebarToggleAreaWidth -
        DwoMetrics.shellGutter * 2;
    // 本行宽度跟着侧栏走（收起时收到 36，macOS 非全屏需额外让出红绿灯安全区），
    // gap 也一起收掉 —— 都在这算，免得下面各处各写一份。
    final collapsedWidth =
        DwoMetrics.shellSidebarToggleWidth(progress) + macTrafficInset;
    final areaWidth = visibleSidebar + collapsedWidth * progress;
    final gap = DwoMetrics.shellSearchAreaGap * (1 - progress);
    // 最窄侧栏 200：200 − 16(area padding) − 10(两道 gap) − 46 = 128，
    // 再减品牌自己的 16 内边距，留给文字 112 ≥ HarmonyOS Sans SC 600 / 22px 的 110.25。
    final brandSlot =
        (areaWidth -
                DwoMetrics.shellSearchAreaPadding.horizontal -
                macTrafficInset -
                gap * 2 -
                iconsWidth)
            .clamp(0.0, double.infinity);

    // 品牌跟收起进度一起淡出：到一半时已经完全透明，不再硬切 —— 硬切会在
    // 左沿留下一个字的一小截（看着像个黑点）。展开时再淡回来。
    final brandOpacity = ((0.5 - progress) / 0.32).clamp(0.0, 1.0);
    // 搜索图标同理：被挤到只剩两三个像素时，`centerRight` 的裁切会留下半
    // 颗放大镜，所以先把它淡掉。
    final searchOpacity = ((0.85 - progress) / 0.22).clamp(0.0, 1.0);

    return SizedBox(
      // 宽度跟着侧栏走（两块永远对齐）；收起时收到 36（macOS 窗口态为 36 + 72）。
      width: areaWidth,
      height: DwoMetrics.shellTitlebarHeight,
      child: Padding(
        // 右边那 8px 内边距跟着收起一起收掉：按钮右沿直接贴住标签条左沿，
        // 第一条 Tab 的左上圆角就挨着它（不再中间空一条）。
        padding: DwoMetrics.shellSearchAreaPadding.copyWith(
          left: DwoMetrics.shellSearchAreaPadding.left + macTrafficInset,
          right: DwoMetrics.shellSearchAreaPadding.right * (1 - progress),
        ),
        child: Row(
          // 收起过程中把这道 gap 一起收掉：收到 44 时
          // 8 + 0(框) + 5 + 28(按钮) + 8 = 49，会溢出。
          spacing: gap,
          children: [
            // macOS 上左上角留给原生红绿灯，品牌字样移到侧栏首行（`_MacSidebarBrand`）；
            // 其余平台品牌继续占着这一行的左端，收起时跟搜索一起淡出。
            if (!isMac && brandOpacity > 0)
              SizedBox(
                key: brandKey,
                width: brandSlot,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: DwoMetrics.shellGutter,
                  ),
                  // 品牌是纯装饰，不接指针：让它后面的标题栏拖动层能收到
                  // 从左上角按下的拖动（`RenderParagraph` 自己会命中）。
                  child: IgnorePointer(
                    child: Opacity(
                      opacity: brandOpacity,
                      child: ClipRect(
                        child: OverflowBox(
                          alignment: Alignment.centerLeft,
                          minWidth: 0,
                          maxWidth: double.infinity,
                          child: Text(
                            'DwoAgent',
                            style: DwoText.shellBrand.copyWith(
                              color: dwo.textPrimary,
                            ),
                            // 品牌字样是 logo，不跟界面字号一起放大 —— 这一格
                            // 的宽度是按 22 号字反推的。
                            textScaler: TextScaler.noScaling,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            Expanded(
              child: inSettings || searchOpacity <= 0
                  ? const SizedBox.shrink()
                  : Opacity(
                      opacity: searchOpacity,
                      child: ClipRect(
                        child: OverflowBox(
                          alignment: Alignment.centerRight,
                          minWidth: 0,
                          maxWidth: double.infinity,
                          child: DwoAction(
                            label: context.tr('搜索'),
                            onPressed: openSearch,
                            child: Icon(
                              FLucideIcons.search,
                              size: DwoMetrics.shellSearchIcon,
                              color: dwo.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
            SquareIconButton(
              // 收到一半就换成「展开」那颗（稿子 `05 Collapsed` 用 `panel-left`）。
              semanticLabel: context.tr(progress > 0.5 ? '展开侧栏' : '收起侧栏'),
              icon: progress > 0.5
                  ? FLucideIcons.panelLeft
                  : FLucideIcons.panelLeftClose,
              onPressed: toggle,
            ),
          ],
        ),
      ),
    );
  }
}

/// 壳层里 28×28 / 圆角 8 的小按钮（收起侧栏、+、行内动作）。
class SquareIconButton extends StatefulWidget {
  const SquareIconButton({
    super.key,
    this.icon,
    this.glyph,
    required this.semanticLabel,
    this.onPressed,
    this.iconSize = DwoMetrics.shellSmallButtonIcon,
    this.radius = DwoMetrics.shellSmallButtonRadius,
    this.size = DwoMetrics.shellSmallButton,
    this.color,
  }) : assert((icon == null) != (glyph == null));

  final IconData? icon;
  final Widget? glyph;
  final String semanticLabel;
  final VoidCallback? onPressed;
  final double iconSize;
  final double radius;
  final double size;
  final Color? color;

  @override
  State<SquareIconButton> createState() => _SquareIconButtonState();
}

class _SquareIconButtonState extends State<SquareIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final enabled = widget.onPressed != null;

    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: DwoAction(
        label: widget.semanticLabel,
        radius: widget.radius,
        onPressed: widget.onPressed,
        child: Container(
          width: widget.size,
          height: widget.size,
          decoration: BoxDecoration(
            color: _hovered && enabled ? dwo.glassTrack : null,
            borderRadius: BorderRadius.circular(widget.radius),
          ),
          child: Center(
            child:
                widget.glyph ??
                Icon(
                  widget.icon,
                  size: widget.iconSize,
                  color: widget.color ?? dwo.textPrimary,
                ),
          ),
        ),
      ),
    );
  }
}
