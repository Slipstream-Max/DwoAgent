import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../dwo_theme.dart';
import '../tokens/dwo_colors.dart';
import '../../l10n/dwo_l10n.dart';
import '../tokens/dwo_metrics.dart';
import 'dwo_spinner.dart' show DwoMotion;

/// Eight identical radial strokes; only the current stroke's color is accented.
/// Every step is exactly 500ms (one turn is 4000ms);
/// only the highlight's rotation changes. The clock starts on mount without
/// waiting for visibility, focus, user input or message updates.
class DwoStepSpinner extends StatefulWidget {
  const DwoStepSpinner({
    super.key,
    this.size = DwoMetrics.shellSpinner,
    this.color,
  }) : assert(size >= 10);

  static const stepDuration = Duration(milliseconds: 500);
  static const spokeCount = 8;

  final double size;
  final Color? color;

  @override
  State<DwoStepSpinner> createState() => _DwoStepSpinnerState();
}

// One shared timer keeps simultaneous spinners on the same frame. When the
// last mounted, ticker-enabled consumer leaves, there is no timer or frame.
class _StepClock extends ChangeNotifier {
  static final instance = _StepClock();
  Timer? _timer;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    _timer ??= Timer.periodic(
      DwoStepSpinner.stepDuration,
      (_) => notifyListeners(),
    );
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _timer?.cancel();
      _timer = null;
    }
  }
}

class _DwoStepSpinnerState extends State<DwoStepSpinner> {
  final _step = ValueNotifier<int>(0);
  bool _tickerEnabled = false;
  bool _listening = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    _syncClock();
  }

  @override
  void didUpdateWidget(DwoStepSpinner oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncClock();
  }

  void _syncClock() {
    final run = DwoMotion.animating && _tickerEnabled;
    if (run == _listening) return;
    _listening = run;
    if (run) {
      _StepClock.instance.addListener(_advance);
    } else {
      _StepClock.instance.removeListener(_advance);
    }
  }

  void _advance() =>
      _step.value = (_step.value + 1) % DwoStepSpinner.spokeCount;

  @override
  void dispose() {
    if (_listening) _StepClock.instance.removeListener(_advance);
    _step.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const count = DwoStepSpinner.spokeCount;
    final graphic = RepaintBoundary(
      child: SizedBox.square(
        dimension: widget.size,
        child: CustomPaint(
          painter: _ActiveSpokePainter(widget.color ?? context.dwo.accent),
        ),
      ),
    );
    final spokes = context.isDark
        ? const _FixedSpokes(dark: true)
        : const _FixedSpokes(dark: false);
    return Semantics(
      label: DwoL10n.translate('正在加载'),
      child: RepaintBoundary(
        child: SizedBox.square(
          dimension: widget.size,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              Positioned.fill(child: spokes),
              ValueListenableBuilder<int>(
                valueListenable: _step,
                child: graphic,
                builder: (context, step, child) {
                  return Transform.rotate(
                    angle: (step % count) * math.pi * 2 / count,
                    filterQuality: null,
                    child: child,
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FixedSpokes extends StatelessWidget {
  const _FixedSpokes({required this.dark});
  final bool dark;

  @override
  Widget build(BuildContext context) =>
      RepaintBoundary(child: CustomPaint(painter: _SpokesPainter(dark)));
}

class _SpokesPainter extends CustomPainter {
  const _SpokesPainter(this.dark);
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final dimension = size.shortestSide;
    final paint = Paint()
      ..color = (dark ? DwoColors.dark : DwoColors.light).textDisabled
      ..strokeWidth = dimension * .06
      ..strokeCap = StrokeCap.round;
    final center = size.center(Offset.zero);
    for (var spoke = 0; spoke < DwoStepSpinner.spokeCount; spoke++) {
      final angle =
          spoke * math.pi * 2 / DwoStepSpinner.spokeCount - math.pi / 2;
      final direction = Offset(math.cos(angle), math.sin(angle));
      _drawSpoke(canvas, center, direction, dimension, paint);
    }
  }

  @override
  bool shouldRepaint(_SpokesPainter oldDelegate) => dark != oldDelegate.dark;
}

class _ActiveSpokePainter extends CustomPainter {
  const _ActiveSpokePainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final dimension = size.shortestSide;
    final center = size.center(Offset.zero);
    _drawSpoke(
      canvas,
      center,
      const Offset(0, -1),
      dimension,
      Paint()
        ..color = color
        ..strokeWidth = dimension * .06
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_ActiveSpokePainter oldDelegate) =>
      color != oldDelegate.color;
}

void _drawSpoke(
  Canvas canvas,
  Offset center,
  Offset direction,
  double dimension,
  Paint paint,
) => canvas.drawLine(
  center + direction * (dimension * .23),
  center + direction * (dimension * .41),
  paint,
);
