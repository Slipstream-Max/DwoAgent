import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forui_lucide/forui_lucide.dart';

import '../../../app_shell/client_platform.dart';
import '../../../daemon/daemon_connection.dart';
import '../../../design/components/dwo_action.dart';
import '../../../design/components/dwo_step_spinner.dart';
import '../../../design/dwo_theme.dart';
import '../../../design/tokens/dwo_metrics.dart';
import '../../../l10n/dwo_l10n.dart';
import '../state/chat_runtime.dart';
import '../state/composer_state.dart';
import '../state/shell_controller.dart';

AcpSessionView? watchComposerSession(WidgetRef ref) {
  // 分屏里每个窗格的动作键必须看**自己这条会话**：不能都读全局活动
  // 会话，否则一个暂停、一个进行中会画成同一个「继续」。
  final targetTabId = ref.watch(composerTargetTabProvider);
  final targetSessionId = ref.watch(
    shellControllerProvider.select(
      (state) => state.tabs
          .where((tab) => tab.id == targetTabId)
          .firstOrNull
          ?.sessionId,
    ),
  );
  // 分屏窗格：按本格 Tab 的会话。没有对应 Tab（比如单测里只喂了一条
  // 「活动会话」）时退回全局活动会话，保持旧行为。
  return (targetSessionId == null
          ? null
          : ref.watch(acpSessionProvider(targetSessionId))) ??
      ref.watch(activeAcpSessionProvider);
}

/// 输入条右下角那颗**圆形动作键**：同一个位置按会话状态换三副面孔。
///
/// - 空闲（idle）：发送（向上箭头）—— 草稿空着 / 附件还在上传时是很淡的
///   淡蓝底、点不动；有东西可发就是 #3566EF 亮蓝底 + 白箭头；
/// - 跑着（running / requires_action）：停止（白色圆角方块）—— 取消当前这一轮；
/// - 跑着、但草稿里有字：又翻回发送 —— 这句话是**补充指令**，发出去是 steer
///   当前这一轮，不该顺手把它停掉（ACP 的 prompt 就是这么定的）；
/// - 刚被停下（idle + 停因 `cancelled`）：继续（白色播放三角）—— 发 `/resume`，
///   让 dwo 把这一轮接着做完。一开始打字、或者它自己又跑起来，就回到发送/停止。
///
/// 三态的判据全在 provider 里（[activeSessionRunningProvider] /
/// [activeSessionStoppedProvider]），这颗按钮只负责画和按。
class ComposerActionButton extends ConsumerStatefulWidget {
  const ComposerActionButton({super.key, this.onSubmit})
    : temporary = false,
      onStop = null;

  const ComposerActionButton.temporary({super.key, this.onSubmit, this.onStop})
    : temporary = true;

  final bool temporary;
  final VoidCallback? onStop;

  final VoidCallback? onSubmit;

  /// 测试 / 无障碍定位用：外圈那块圆、以及三副面孔各自的小图标。
  static const surfaceKey = ValueKey('composer-action-surface');
  static const sendKey = ValueKey('composer-action-send');
  static const sendingKey = ValueKey('composer-action-sending');
  static const stopKey = ValueKey('composer-action-stop');
  static const resumeKey = ValueKey('composer-action-resume');

  @override
  ConsumerState<ComposerActionButton> createState() =>
      _ComposerActionButtonState();
}

/// 三副面孔：发送 / 停止 / 继续。
enum _ComposerAction { send, stop, resume }

class _ComposerActionButtonState extends ConsumerState<ComposerActionButton> {
  /// 「继续」已经点下去、还在等 daemon 接住的那一小段：别让人点第二下。
  bool _resuming = false;

  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    if (widget.temporary) {
      final stopping = widget.onStop != null;
      return _surface(
        context,
        action: stopping ? _ComposerAction.stop : _ComposerAction.send,
        tooltip: context.tr(stopping ? '停止' : '发送'),
        onPressed: widget.onStop ?? widget.onSubmit,
        ready: stopping || widget.onSubmit != null,
        mobile: false,
      );
    }
    final runtime = ref.watch(chatRuntimeProvider);
    final composer = ref.watch(composerProvider);
    final mobile = ref.watch(mobileClientProvider);
    // Clearing the field must not turn a quick second tap into a cancellation
    // or a resume while the first prompt is still being acknowledged.
    if (composer.sending && mobile) {
      return Semantics(
        label: DwoL10n.of(context).isEnglish ? 'Sending' : '发送中',
        liveRegion: true,
        child: SizedBox.square(
          key: ComposerActionButton.sendingKey,
          dimension: 48,
          child: Center(child: DwoStepSpinner(size: 17, color: dwo.accent)),
        ),
      );
    }
    final daemon = ref.watch(daemonConnectionProvider);
    final session = watchComposerSession(ref);
    final running = session?.isRunning ?? false;
    final stopped =
        session?.state == 'idle' && session?.stopReason == 'cancelled';
    final l10n = DwoL10n.of(context);
    final uploadBlocked = composer.hasPendingUploads;
    final uploadFailed = composer.hasUploadFailures;

    // 跑着的时候手里有草稿 = 要「补一句」而不是「停下」。
    final targetAction = running && composer.isEmpty
        ? _ComposerAction.stop
        : stopped && composer.isEmpty
        ? _ComposerAction.resume
        : _ComposerAction.send;

    final (:action, :tooltip, :onPressed) = switch (targetAction) {
      _ComposerAction.send => (
        action: _ComposerAction.send,
        tooltip: uploadFailed
            ? l10n.uploadFailedRetry
            : uploadBlocked
            ? l10n.uploadInProgress
            : running
            ? context.tr('发送补充指令（不取消当前任务）')
            : context.tr('发送'),
        onPressed: daemon != null && composer.canSend
            ? widget.onSubmit ??
                  () => unawaited(ref.read(composerProvider.notifier).submit())
            : null,
      ),
      _ComposerAction.stop => (
        action: _ComposerAction.stop,
        tooltip: context.tr('停止（取消当前任务）'),
        onPressed: runtime.connected && session != null
            ? () => ref
                  .read(chatRuntimeProvider.notifier)
                  .cancel(session.sessionId)
            : null,
      ),
      _ComposerAction.resume => (
        action: _ComposerAction.resume,
        tooltip: context.tr('继续（把这一轮接着做完）'),
        onPressed: runtime.connected && session != null && !_resuming
            ? () => unawaited(_resume(session.sessionId))
            : null,
      ),
    };

    // 发送那副面孔只要草稿可以发（哪怕 daemon 这一瞬还没接住）就画亮蓝：
    // 用户看到自己打了字，按钮就该是「准备好了」的样子；点不点得动是另一回事。
    // 停止 / 继续按会话在不在来定。
    final ready = action == _ComposerAction.send
        ? composer.canSend
        : onPressed != null;
    return _surface(
      context,
      action: action,
      tooltip: tooltip,
      onPressed: onPressed,
      ready: ready,
      mobile: mobile,
    );
  }

  Widget _surface(
    BuildContext context, {
    required _ComposerAction action,
    required String tooltip,
    required VoidCallback? onPressed,
    required bool ready,
    required bool mobile,
  }) {
    final dwo = context.dwo;
    final enabled = onPressed != null;
    final base = ready ? dwo.composerActionActive : dwo.composerActionIdle;
    final hoverOverlay = dwo.brightness == Brightness.dark
        ? Colors.white.withValues(alpha: 0.12)
        : Colors.black.withValues(alpha: 0.08);
    final background = _hovered && enabled
        ? Color.alphaBlend(hoverOverlay, base)
        : base;

    return Tooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _pressed = false;
        }),
        child: DwoAction(
          label: tooltip,
          radius: DwoMetrics.shellComposerActionSize / 2,
          onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
          onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
          onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
          onPressed: onPressed,
          child: Padding(
            padding: EdgeInsets.all(mobile ? 9 : 0),
            child: AnimatedScale(
              scale: _pressed && enabled ? 0.94 : 1,
              duration: const Duration(milliseconds: 90),
              curve: Curves.easeOut,
              child: AnimatedContainer(
                key: ComposerActionButton.surfaceKey,
                duration: const Duration(milliseconds: 120),
                curve: Curves.easeOut,
                width: DwoMetrics.shellComposerActionSize,
                height: DwoMetrics.shellComposerActionSize,
                decoration: BoxDecoration(
                  color: background,
                  shape: BoxShape.circle,
                ),
                // 能点时是白图标（压在 #3566EF 上）；空草稿时用同一个蓝的
                // 淡色版底 + 深一号的蓝图标。
                child: Center(
                  child: _glyph(
                    action,
                    ready ? dwo.onAccent : dwo.composerActionIdleForeground,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _glyph(_ComposerAction action, Color color) => switch (action) {
    _ComposerAction.send => Icon(
      FLucideIcons.arrowUp,
      key: ComposerActionButton.sendKey,
      size: DwoMetrics.shellComposerActionIcon,
      color: color,
    ),
    _ComposerAction.stop => Container(
      key: ComposerActionButton.stopKey,
      width: DwoMetrics.shellComposerStopGlyph,
      height: DwoMetrics.shellComposerStopGlyph,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(
          DwoMetrics.shellComposerStopGlyphRadius,
        ),
      ),
    ),
    _ComposerAction.resume => _PlayGlyph(
      key: ComposerActionButton.resumeKey,
      color: color,
      size: DwoMetrics.shellComposerResumeIcon,
    ),
  };

  Future<void> _resume(String sessionId) async {
    setState(() => _resuming = true);
    try {
      await ref.read(chatRuntimeProvider.notifier).resume(sessionId);
    } finally {
      if (mounted) setState(() => _resuming = false);
    }
  }
}

/// 「继续」那颗的实心播放三角。
///
/// 不用 Material 图标：那是另一套字体，测试 / golden 里没加载时会画成一个
/// 方块；自己画还能把三个尖角做圆一点（参考图就是圆角三角）。
class _PlayGlyph extends StatelessWidget {
  const _PlayGlyph({super.key, required this.color, required this.size});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(size), painter: _PlayGlyphPainter(color));
}

class _PlayGlyphPainter extends CustomPainter {
  const _PlayGlyphPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // 先画一个内缩的三角，再用同色、圆角 join 的描边把三个尖角「磨圆」；
    // 描边宽度决定圆角大小。
    final stroke = size.width * 0.2;
    final inset = stroke / 2;
    final path = Path()
      ..moveTo(size.width * 0.24 + inset, size.height * 0.15 + inset)
      ..lineTo(size.width * 0.86 - inset, size.height / 2)
      ..lineTo(size.width * 0.24 + inset, size.height * 0.85 - inset)
      ..close();
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = stroke;
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_PlayGlyphPainter oldDelegate) =>
      oldDelegate.color != color;
}
