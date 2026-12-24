import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app_shell/window_glass.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../connection/dialog/device_authorizations.dart';
import '../dialog/shell_dialog_layer.dart';
import '../popup/shell_popup_layer.dart';
import '../popup/spotlight_palette.dart';
import '../state/mini_window.dart';
import '../state/shell_controller.dart';
import '../widget/shell_sidebar.dart';
import '../widget/shell_sidebar_transition.dart';
import '../widget/shell_titlebar.dart';
import '../widget/shell_work_surface.dart';
import '../widget/sidebar_resize_handle.dart';

/// 主应用壳层（设计稿 `01 Project h0VvKj`）。
///
/// 根是 `$chrome` 满铺（开出系统毛玻璃时透出桌面），上面竖排 Titlebar(40) +
/// Body；Body 左边 Sidebar
/// （默认 252，可拖右缘调宽；收起 / 展开带过渡）、右边 Work Surface。浮层是根上
/// 的最后一层，所以能贴着状态栏或侧栏页脚往上弹，也能盖住它们。
class ShellPage extends ConsumerWidget {
  const ShellPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    SingleActivator mod(LogicalKeyboardKey key) =>
        SingleActivator(key, meta: isMac, control: !isMac);
    final controller = ref.read(shellControllerProvider.notifier);
    final mini = ref.watch(
      miniWindowProvider.select((mode) => mode != MiniMode.normal),
    );
    // 搜索和话题切换留在小窗里，离开会话进入其他页面才恢复主窗口。
    ref.listen(
      shellControllerProvider.select(
        (s) => (
          s.activeTab?.sessionId == null,
          s.nav,
          s.settingsSection,
          s.dialog,
        ),
      ),
      (_, _) {
        if (ref.read(miniWindowProvider) != MiniMode.normal) {
          ref.read(miniWindowProvider.notifier).show(MiniMode.normal);
        }
      },
    );

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        mod(LogicalKeyboardKey.keyK): () {
          final state = ref.read(shellControllerProvider);
          if (state.searchOpen) {
            controller.closeSearch();
          } else {
            controller.openSearch();
          }
        },
        mod(LogicalKeyboardKey.keyN): controller.addTab,
        mod(LogicalKeyboardKey.keyT): controller.addTab,
        mod(LogicalKeyboardKey.keyW): () {
          final tabId = ref.read(shellControllerProvider).activeTabId;
          if (tabId != null) controller.closeTab(tabId);
        },
        mod(LogicalKeyboardKey.keyB): controller.toggleSidebar,
        mod(LogicalKeyboardKey.comma): () {
          final state = ref.read(shellControllerProvider);
          if (state.settingsSection != null) {
            controller.closeSettings();
          } else {
            controller.openSettings();
          }
        },
        for (var i = 0; i < 9; i++)
          mod(LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + i)): () {
            final tabs = ref.read(shellControllerProvider).tabs;
            if (i < tabs.length) controller.selectTab(tabs[i].id);
          },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          final state = ref.read(shellControllerProvider);
          if (state.searchOpen) {
            controller.closeSearch();
          } else if (state.dialog != null) {
            controller.closeDialog();
          } else if (state.popup != null) {
            controller.closePopup();
          }
        },
      },
      child: Focus(
        autofocus: true,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 侧栏及其顶部品牌区共用背景，标签栏与工作区使用实色表面。
            const DwoWindowBackdrop(),
            ColoredBox(
              // Linux 的主题实底已在背景层铺满，Windows 在这里叠加玻璃底色。
              color: DwoWindowGlass.surface(context),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (mini)
                    const ShellWorkSurface(mini: true)
                  else
                    // 标题栏和侧栏共享展开进度，动画过程中始终对齐。
                    const ShellSidebarTransition(child: _FramedShell()),
                  const ShellPopupLayer(),
                  // 对话框在浮层之上：两者互斥，但对话框要盖住整窗（含遮罩）。
                  const ShellDialogLayer(),
                  const DeviceApprovalMonitor(),
                  // Spotlight 搜索永远在最上面：打开时浮层 / 对话框先让位。
                  const SpotlightOverlay(),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The area outside the work surface exposes the window's existing backdrop.
/// A visible sidebar already provides the left edge.
class _FramedShell extends StatelessWidget {
  const _FramedShell();

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final inset = DwoMetrics.shellFrameInset(dpr);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        DwoMetrics.snapToPixel(inset * ShellSidebarScope.of(context), dpr),
        inset,
        inset,
        inset,
      ),
      child: const Column(
        children: [
          ClipRSuperellipse(
            borderRadius: BorderRadius.only(
              topRight: DwoMetrics.shellFrameCorner,
            ),
            child: ShellTitlebar(),
          ),
          Expanded(child: _Body()),
        ],
      ),
    );
  }
}

/// Body：左 Sidebar（宽度 = state 宽度 ×（1 − 过渡进度））、右 Work Surface；
/// 侧栏右缘再盖一个拖拽把手，跟着同一条边一起走。
class _Body extends ConsumerWidget {
  const _Body();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final width = ref.watch(
      shellControllerProvider.select((state) => state.sidebarWidth),
    );
    final shown = ShellSidebarScope.visibleWidth(context, width);

    return Stack(
      children: [
        Row(
          children: [
            if (shown > 0)
              SizedBox(
                width: shown,
                // 内容始终按**真实**宽度排版（不然过渡中会话行会一路回折），
                // 盒子窄了就从右边裁掉 —— 就是「往里滑出去」那个效果。
                child: ClipRect(
                  child: OverflowBox(
                    alignment: Alignment.centerLeft,
                    minWidth: width,
                    maxWidth: width,
                    child: ShellSidebar(width: width),
                  ),
                ),
              ),
            const Expanded(
              child: ClipRSuperellipse(
                borderRadius: BorderRadius.vertical(
                  bottom: DwoMetrics.shellFrameCorner,
                ),
                child: ShellWorkSurface(),
              ),
            ),
          ],
        ),
        // 把手跨在侧栏右缘上（热区居中于边界），盖在布局之上 ——
        // 不碰它的时候它不吃任何尺寸、也不画东西。
        if (shown > 0)
          Positioned(
            left: shown - DwoMetrics.shellSidebarHandleWidth / 2,
            top: 0,
            bottom: 0,
            width: DwoMetrics.shellSidebarHandleWidth,
            child: const SidebarResizeHandle(),
          ),
      ],
    );
  }
}
