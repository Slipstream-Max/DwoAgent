part of '../shell_composer.dart';

class _ComposerAttachButton extends StatelessWidget {
  const _ComposerAttachButton({
    required this.mobile,
    required this.onSlash,
    required this.onAttach,
  });
  final bool mobile;
  final VoidCallback onSlash, onAttach;

  @override
  Widget build(BuildContext context) {
    return _ComposerTool(
      key: ValueKey(mobile ? 'mobile-composer-attach' : 'composer-attach'),
      mobile: mobile,
      icon: FLucideIcons.paperclip,
      label: context.tr('添加文件或使用斜杠命令'),
      onPressed: () async {
        final box = context.findRenderObject()! as RenderBox;
        final overlay =
            Overlay.of(context).context.findRenderObject()! as RenderBox;
        final offset = box.localToGlobal(Offset.zero, ancestor: overlay);
        final height = mobile ? 48.0 : 40.0;
        final result = await showMenu<bool>(
          context: context,
          color: context.dwo.composerFill,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          position: RelativeRect.fromRect(
            Rect.fromLTWH(
              offset.dx,
              offset.dy - height * 2 - 24,
              box.size.width,
              0,
            ),
            Offset.zero & overlay.size,
          ),
          items: [
            for (final slash in [false, true])
              PopupMenuItem(
                key: ValueKey(slash ? 'composer-slash' : 'composer-add-file'),
                height: height,
                value: slash,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 10,
                  children: [
                    Icon(
                      slash ? FLucideIcons.slash : FLucideIcons.paperclip,
                      size: 16,
                    ),
                    Text(
                      context.tr(
                        slash
                            ? '斜杠命令'
                            : mobile
                            ? '添加文件'
                            : '添加文件或文件夹',
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
        if (!context.mounted || result == null) return;
        (result ? onSlash : onAttach)();
      },
    );
  }
}

class _ComposerTool extends StatelessWidget {
  const _ComposerTool({
    super.key,
    required this.label,
    required this.mobile,
    required this.onPressed,
    this.icon,
    this.child,
  });
  final String label;
  final bool mobile;
  final VoidCallback? onPressed;
  final IconData? icon;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final dwo = context.dwo;
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: icon != null
          ? DwoIconButton(
              semanticLabel: label,
              variant: DwoIconButtonVariant.plain,
              color: dwo.textPrimary,
              size: mobile ? 48 : DwoMetrics.shellComposerToolSize,
              radius: 24,
              iconSize: mobile ? 20 : DwoMetrics.shellComposerToolIcon,
              icon: icon!,
              onPressed: onPressed,
            )
          : DwoAction(
              label: label,
              radius: 24,
              onPressed: onPressed,
              child: SizedBox.square(
                dimension: mobile ? 48 : DwoMetrics.shellComposerActionSize,
                child: Center(child: child),
              ),
            ),
    );
  }
}

class _VoiceLink extends StatelessWidget {
  const _VoiceLink({
    required this.icon,
    required this.label,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerRight,
    child: DwoAction(
      onPressed: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 5,
          children: [
            Icon(icon, size: 13, color: context.dwo.textSecondary),
            Text(
              label,
              style: DwoText.shellChatFoot.copyWith(
                color: context.dwo.textSecondary,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _RecordingRow extends ConsumerWidget {
  const _RecordingRow({
    required this.take,
    required this.mobile,
    required this.onSend,
  });
  final Dictation take;
  final bool mobile;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final dwo = context.dwo;
    final session = watchComposerSession(ref);
    final connected = ref.watch(daemonConnectionProvider) != null;
    final draft = ref.watch(composerProvider);
    final canSubmit = connected && !draft.sending && draft.uploadsReady;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): take.cancel,
        for (final shortcut in const [
          SingleActivator(LogicalKeyboardKey.enter),
          SingleActivator(LogicalKeyboardKey.numpadEnter),
          SingleActivator(LogicalKeyboardKey.keyM, control: true),
        ])
          shortcut: () {
            if (take.phase == DictationPhase.listening) take.finish();
          },
      },
      child: Focus(
        autofocus: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (session != null && session.isRunning && connected)
              _VoiceLink(
                icon: FLucideIcons.square,
                label: context.tr('停止任务'),
                onTap: () => ref
                    .read(chatRuntimeProvider.notifier)
                    .cancel(session.sessionId),
              ),
            ListenableBuilder(
              listenable: take,
              builder: (context, _) {
                final live = take.phase == DictationPhase.listening;
                final send = live && take.hasSpeech && canSubmit;
                final seconds = take.elapsed.inSeconds;
                final elapsed =
                    '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
                return Row(
                  children: [
                    _ComposerTool(
                      key: const ValueKey('dictation-cancel'),
                      mobile: mobile,
                      icon: FLucideIcons.x,
                      label: context.tr('取消听写'),
                      onPressed: take.cancel,
                    ),
                    Expanded(
                      child: RepaintBoundary(
                        child: live
                            ? CustomPaint(
                                size: Size(double.infinity, mobile ? 36 : 30),
                                painter: _WavePainter(
                                  List.of(take.levels),
                                  dwo.accent,
                                  dwo.textDisabled,
                                ),
                              )
                            : Text(
                                context.tr(
                                  take.phase == DictationPhase.starting
                                      ? '正在启动麦克风…'
                                      : '正在转写…',
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: DwoText.shellChatFoot.copyWith(
                                  color: dwo.textSecondary,
                                ),
                              ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Text(
                        elapsed,
                        style: DwoText.mono.copyWith(
                          fontSize: 13,
                          color: dwo.textSecondary,
                        ),
                      ),
                    ),
                    _ComposerTool(
                      key: const ValueKey('dictation-finish'),
                      mobile: mobile,
                      label: context.tr('停止听写，填入草稿'),
                      onPressed: live ? take.finish : null,
                      child: Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: dwo.danger.withValues(alpha: .11),
                        ),
                        alignment: Alignment.center,
                        child: Container(
                          width: 12,
                          height: 12,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(3),
                            color: live ? dwo.danger : dwo.textDisabled,
                          ),
                        ),
                      ),
                    ),
                    if (!mobile)
                      const SizedBox(width: DwoMetrics.shellComposerActionsGap),
                    _ComposerTool(
                      key: const ValueKey('dictation-send'),
                      mobile: mobile,
                      label: context.tr('结束听写并发送整条草稿'),
                      onPressed: send ? onSend : null,
                      child: Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: send
                              ? dwo.composerActionActive
                              : dwo.composerActionIdle,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          FLucideIcons.arrowUp,
                          size: DwoMetrics.shellComposerActionIcon,
                          color: send
                              ? dwo.onAccent
                              : dwo.composerActionIdleForeground,
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter(this.levels, this.active, this.idle);
  final List<double> levels;
  final Color active, idle;
  @override
  void paint(Canvas canvas, Size size) {
    const step = 6.0;
    const stroke = 3.5;
    final count = (size.width / step).floor();
    final paint = Paint()
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    final center = size.height / 2;
    for (var i = 0; i < count; i++) {
      final index = levels.length - count + i;
      final level = index < 0 ? 0.0 : levels[index];
      // Boost ordinary speech visually while keeping silence flat and peaks in bounds.
      final amplitude = level * (2 - level);
      final height = math.max(.15, (center - stroke / 2) * amplitude);
      final x = size.width - (count - i - .5) * step;
      paint.color = index < 0
          ? idle
          : active.withValues(alpha: .32 + .68 * (i + 1) / count);
      canvas.drawLine(
        Offset(x, center - height),
        Offset(x, center + height),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_WavePainter oldDelegate) => true;
}
