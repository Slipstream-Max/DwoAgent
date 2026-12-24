import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter/material.dart' show Material, MaterialType;
import 'package:forui_lucide/forui_lucide.dart';

import 'dwo_scroll_behavior.dart';
import '../dwo_theme.dart';
import '../tokens/dwo_metrics.dart';
import '../tokens/dwo_typography.dart';
import '../../l10n/dwo_l10n.dart';
import 'dwo_button.dart';
import 'dwo_icon_button.dart';
import 'dwo_popup.dart';
import 'dwo_scroll_fade.dart';

/// 任务和设置编辑器共用的弹窗外壳：固定标题、渐隐滚动区、底部操作。
class DwoFormDialog extends StatelessWidget {
  const DwoFormDialog({
    super.key,
    required this.title,
    required this.width,
    required this.child,
    required this.actions,
    this.onClose,
    this.closeKey,
    this.scrollKey,
    this.maxHeight = double.infinity,
    this.headerActions = const [],
  });

  final String title;
  final double width;
  final double maxHeight;
  final Widget child;
  final List<Widget> actions;
  final List<Widget> headerActions;
  final VoidCallback? onClose;
  final Key? closeKey;
  final Key? scrollKey;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final availableHeight = (media.size.height - media.viewInsets.vertical - 48)
        .clamp(0.0, double.infinity);
    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: (media.size.width - 48).clamp(0.0, width),
          maxHeight: availableHeight.clamp(0.0, maxHeight),
        ),
        child: DwoPopupPanel(
          width: width,
          radius: DwoMetrics.shellDialogRadius,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 16, 16, 4),
                child: Row(
                  spacing: DwoMetrics.sectionHeadGap,
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: DwoText.dialogTitle.copyWith(
                          color: context.dwo.textPrimary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    ...headerActions,
                    DwoIconButton.small(
                      key: closeKey,
                      icon: FLucideIcons.x,
                      color: context.dwo.textSecondary,
                      onPressed: onClose,
                    ),
                  ],
                ),
              ),
              Flexible(
                child: DwoScrollFade(
                  edgeFade: DwoMetrics.shellListEdgeFade,
                  child: dwoScrollView(
                    key: scrollKey,
                    padding: const EdgeInsets.fromLTRB(24, 8, 24, 4),
                    child: child,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 18),
                child: Row(spacing: 12, children: actions),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 对话框骨架：480 宽、圆角 16、padding 24、子项间距 14。
///
/// 对应设计稿 `Dialog 添加远程连接` / `Dialog 连接配置`：
/// `D Head`（标题 + 小关闭）+ 主体 + `D Footer`。
class DwoDialogShell extends StatelessWidget {
  const DwoDialogShell({
    super.key,
    required this.title,
    this.children = const [],
    this.actions = const [],
    this.onClose,
  });

  final String title;

  /// 主体内容，自动间距 14。
  final List<Widget> children;

  /// `D Footer` 里的按钮，间距 10；需要靠右请自行插入 `Spacer`。
  final List<Widget> actions;

  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    final maxWidth = math.max(
      240.0,
      math.min(DwoMetrics.dialogWidth, MediaQuery.sizeOf(context).width - 32),
    );

    return Container(
      width: maxWidth,
      padding: const EdgeInsets.all(DwoMetrics.dialogPadding),
      decoration: BoxDecoration(
        color: dwo.dialog,
        borderRadius: BorderRadius.circular(DwoMetrics.dialogRadius),
        border: Border.all(
          color: dwo.borderSoft,
          width: DwoMetrics.hairlineOf(context),
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x40000000),
            blurRadius: 40,
            offset: Offset(0, 16),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: DwoMetrics.dialogGap,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: DwoMetrics.dialogHeadHeight,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: DwoText.dialogTitle.copyWith(color: dwo.textPrimary),
                  ),
                ),
                DwoIconButton.small(
                  icon: FLucideIcons.x,
                  color: dwo.textSecondary,
                  onPressed: onClose ?? () => Navigator.of(context).maybePop(),
                ),
              ],
            ),
          ),
          ...children,
          if (actions.isNotEmpty)
            ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: DwoMetrics.dialogFooterHeight,
              ),
              child: Row(
                spacing: DwoMetrics.dialogFooterGap,
                children: actions,
              ),
            ),
        ],
      ),
    );
  }
}

/// 统一二次确认弹窗（用于不可逆删除/清理操作）。
Future<bool> showDwoConfirmDialog({
  required BuildContext context,
  required String title,
  required String message,
  String? confirmLabel,
  bool destructive = true,
}) async {
  final result = await showDwoDialog<bool>(
    context: context,
    builder: (dialogContext) => DwoDialogShell(
      title: title,
      onClose: () => Navigator.of(dialogContext).pop(false),
      actions: [
        const Spacer(),
        DwoButton(
          label: dialogContext.tr('取消'),
          variant: DwoButtonVariant.secondary,
          onPressed: () => Navigator.of(dialogContext).pop(false),
        ),
        DwoButton(
          key: const ValueKey('dwo-confirm-ok'),
          label: confirmLabel ?? dialogContext.tr('确定'),
          variant: destructive
              ? DwoButtonVariant.danger
              : DwoButtonVariant.primary,
          onPressed: () => Navigator.of(dialogContext).pop(true),
        ),
      ],
      children: [
        Text(
          message,
          style: DwoText.body.copyWith(color: dialogContext.dwo.textSecondary),
        ),
      ],
    ),
  );
  return result == true;
}

/// 弹出 Dwo 对话框（居中、遮罩、30ms 淡入 / 90ms 淡出 + 轻微缩放）。
Future<T?> showDwoDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  final scrim = context.dwo.scrim;

  return Navigator.of(context, rootNavigator: true).push<T>(
    _DwoDialogRoute<T>(
      builder: builder,
      barrierDismissible: barrierDismissible,
      barrierColor: scrim,
    ),
  );
}

class _DwoDialogRoute<T> extends PopupRoute<T> {
  _DwoDialogRoute({
    required this.builder,
    required this.barrierDismissible,
    required this.barrierColor,
  });

  final WidgetBuilder builder;

  @override
  final bool barrierDismissible;

  @override
  final Color barrierColor;

  @override
  String get barrierLabel => 'DwoDialog';

  @override
  Duration get transitionDuration => DwoMetrics.shellPopupInDuration;

  @override
  Duration get reverseTransitionDuration => DwoMetrics.shellPopupOutDuration;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => Padding(
    padding: MediaQuery.viewInsetsOf(context),
    child: Align(alignment: Alignment.center, child: builder(context)),
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => FadeTransition(
    opacity: animation,
    child: ScaleTransition(
      scale: Tween<double>(begin: 0.98, end: 1).animate(
        CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
      ),
      child: child,
    ),
  );
}
