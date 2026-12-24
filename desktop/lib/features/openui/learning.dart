part of 'view.dart';

class _KitPopover extends StatefulWidget {
  const _KitPopover({required this.n, required this.render});
  final _Node n;
  final _Render render;
  @override
  State<_KitPopover> createState() => _KitPopoverState();
}

class _KitPopoverState extends State<_KitPopover> {
  final anchor = GlobalKey<DwoAnchoredPopupState>();
  final _revision = ValueNotifier<int>(0);

  @override
  void didUpdateWidget(_KitPopover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (anchor.currentState?.isOpen != true) return;
    // The root overlay builds before the page in some windows. Publish
    // this widget's new content only after the inline renderer has rebuilt.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && anchor.currentState?.isOpen == true) _revision.value++;
    });
  }

  @override
  void dispose() {
    _revision.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = math.min(320.0, MediaQuery.sizeOf(context).width - 28);
    return Align(
      alignment: Alignment.centerLeft,
      child: DwoAnchoredPopup(
        key: anchor,
        width: width,
        alignLeft: true,
        popupBuilder: (overlay, close) => DwoPopupPanel(
          width: width,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(overlay).height * .56,
            ),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(12),
              child: ListenableBuilder(
                listenable: _revision,
                builder: (_, _) =>
                    _slot(widget.n.props['content'], widget.render),
              ),
            ),
          ),
        ),
        child: DwoAction(
          onPressed: () => anchor.currentState?.toggle(),
          child: IgnorePointer(
            child: _slot(widget.n.props['trigger'], widget.render),
          ),
        ),
      ),
    );
  }
}

class _CarouselView extends StatefulWidget {
  const _CarouselView({
    required this.children,
    required this.itemWidth,
    required this.gap,
  });
  final List<Widget> children;
  final double itemWidth, gap;
  @override
  State<_CarouselView> createState() => _CarouselViewState();
}

class _CarouselViewState extends State<_CarouselView> {
  final _scroll = ScrollController();
  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, box) {
      final side = math.min(box.maxWidth, widget.itemWidth),
          stride = side + widget.gap;
      void move(int page) {
        if (!_scroll.hasClients || stride <= 0) return;
        final pos = _scroll.position;
        final target = (pos.pixels / stride).round() + page;
        unawaited(
          _scroll.animateTo(
            (target * stride).clamp(0.0, pos.maxScrollExtent),
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
          ),
        );
      }

      return _stack([
        NotificationListener<ScrollEndNotification>(
          onNotification: (event) {
            if (event.dragDetails != null) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) move(0);
              });
            }
            return false;
          },
          child: SingleChildScrollView(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: widget.gap,
              children: [
                for (final child in widget.children)
                  SizedBox(width: side, child: child),
              ],
            ),
          ),
        ),
        if (widget.children.length * stride - widget.gap > box.maxWidth)
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              for (final dir in [-1, 1])
                DwoIconButton.small(
                  semanticLabel: context.tr(dir < 0 ? '上一页' : '下一页'),
                  icon: dir < 0
                      ? FLucideIcons.chevronLeft
                      : FLucideIcons.chevronRight,
                  onPressed: () => move(dir),
                ),
            ],
          ),
      ], gap: 4);
    },
  );
}

class _Flashcard extends StatefulWidget {
  const _Flashcard({super.key, required this.n, required this.render});
  final _Node n;
  final _Render render;
  @override
  State<_Flashcard> createState() => _FlashcardState();
}

class _FlashcardState extends State<_Flashcard> {
  bool _back = false;
  @override
  Widget build(BuildContext context) {
    final d = context.dwo;
    final face = widget.n.props[_back ? 'back' : 'front'];
    final hint = widget.n.stringOf('hint');
    return DwoAction(
      onPressed: () => setState(() => _back = !_back),
      selected: _back,
      label: context.tr('翻面'),
      radius: DwoMetrics.cardRadius,
      child: DwoGlassCard(
        fill: _back ? d.accent.withValues(alpha: .075) : null,
        padding: const EdgeInsets.all(13),
        child: _stack([
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 112),
            child: Center(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 135),
                child: KeyedSubtree(
                  key: ValueKey(_back),
                  child: face is String
                      ? Text(
                          face,
                          textAlign: TextAlign.center,
                          style: DwoText.sectionTitle.copyWith(
                            color: d.textPrimary,
                          ),
                        )
                      : _slot(face, widget.render),
                ),
              ),
            ),
          ),
          Row(
            spacing: 6,
            children: [
              Expanded(
                child: _caption(
                  context,
                  !_back && hint.isNotEmpty
                      ? hint
                      : context.tr(_back ? '查看正面' : '查看背面'),
                ),
              ),
              Icon(FLucideIcons.rotateCw, size: 14, color: d.textSecondary),
            ],
          ),
        ]),
      ),
    );
  }
}

class _Celebration extends StatefulWidget {
  const _Celebration({required this.when});
  final bool when;
  @override
  State<_Celebration> createState() => _CelebrationState();
}

class _CelebrationState extends State<_Celebration>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1050),
  );
  bool _fired = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _check();
  }

  @override
  void didUpdateWidget(_Celebration old) {
    super.didUpdateWidget(old);
    _check();
  }

  void _check() {
    if (!_fired && widget.when && !MediaQuery.disableAnimationsOf(context)) {
      _motion.forward(from: 0);
    }
    if (!widget.when && _fired) _motion.reset();
    _fired = widget.when;
  }

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: CustomPaint(
      size: const Size(double.infinity, 1),
      painter: _Burst(_motion, _palette(context)),
    ),
  );
}

class _Burst extends CustomPainter {
  _Burst(this.motion, this.colors) : super(repaint: motion);
  final Animation<double> motion;
  final List<Color> colors;
  @override
  void paint(Canvas canvas, Size size) {
    final t = motion.value;
    if (t <= 0 || t >= 1) return;
    final p = Paint()
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    final r = math.Random(37);
    for (var i = 0; i < 32; i++) {
      final x = (r.nextDouble() - .5) * t * size.width * .94;
      final y = 98 * t * t - (100 + 130 * r.nextDouble()) * t;
      final pos = Offset(size.width / 2 + x, y);
      canvas.drawLine(
        pos,
        pos + Offset.fromDirection(i + t * 4, 4),
        p..color = colors[i % colors.length].withValues(alpha: 1 - t * t),
      );
    }
  }

  @override
  bool shouldRepaint(_Burst old) =>
      old.motion != motion || old.colors.first != colors.first;
}
