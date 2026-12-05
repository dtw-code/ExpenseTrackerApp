/// The mark the AI features are known by.
///
/// A small sphere with weather inside it: three soft blobs of colour drifting
/// on periods that do not divide into one another, so the motion never
/// visibly loops and never arrives anywhere. It reads as alive rather than
/// as a progress indicator, which is the point — it is an identity, not a
/// status.
///
/// Motion is driven by an accumulated phase rather than by an animation's
/// 0..1 value, so [AiOrbState] can change the speed mid-flight without the
/// picture jumping. The ticker is created through [TickerProviderStateMixin],
/// which means Flutter mutes it for free whenever the orb is on a route that
/// is not in front.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

/// How much is going on inside the orb.
enum AiOrbState {
  /// Nothing is happening. The orb drifts, slowly.
  idle,

  /// The microphone is open. Faster, wider, brighter — the one state that
  /// has to be unmistakable from across the room.
  listening,

  /// A turn is in flight.
  busy,
}

/// The speed and shape of the motion for one state.
///
/// Held apart from the widget so the numbers are readable as a set, and so a
/// state can be re-tuned without touching the painter.
class _Energy {
  const _Energy({
    required this.speed,
    required this.pulse,
    required this.spread,
    required this.glow,
  });

  /// Multiplier on the rate the phase accumulates at.
  final double speed;

  /// How much each blob breathes, as a fraction of its radius.
  final double pulse;

  /// How far the blobs wander from the middle, as a fraction of the radius.
  final double spread;

  /// Opacity of the blobs, and of the rim light.
  final double glow;

  static const _byState = {
    AiOrbState.idle: _Energy(speed: 0.14, pulse: 0.16, spread: 0.30, glow: 0.78),
    AiOrbState.listening: _Energy(
      speed: 0.52,
      pulse: 0.30,
      spread: 0.42,
      glow: 1.0,
    ),
    AiOrbState.busy: _Energy(speed: 0.33, pulse: 0.22, spread: 0.34, glow: 0.9),
  };

  static _Energy of(AiOrbState state) => _byState[state]!;

  /// Eased towards a new state, so switching looks like the orb speeding up
  /// rather than like a cut.
  static _Energy lerp(_Energy a, _Energy b, double t) => _Energy(
    speed: ui.lerpDouble(a.speed, b.speed, t)!,
    pulse: ui.lerpDouble(a.pulse, b.pulse, t)!,
    spread: ui.lerpDouble(a.spread, b.spread, t)!,
    glow: ui.lerpDouble(a.glow, b.glow, t)!,
  );
}

/// One drifting blob. The periods are deliberately not in simple ratios.
class _Blob {
  const _Blob({
    required this.rateX,
    required this.rateY,
    required this.phase,
    required this.radius,
    required this.orbit,
    required this.pulseRate,
  });

  final double rateX;
  final double rateY;
  final double phase;

  /// Blob radius, as a fraction of the orb's radius.
  final double radius;

  /// How far its centre sits from the orb's centre, as a fraction.
  final double orbit;

  final double pulseRate;

  static const all = [
    _Blob(
      rateX: 0.37,
      rateY: 0.53,
      phase: 0,
      radius: 0.62,
      orbit: 1.0,
      pulseRate: 0.71,
    ),
    _Blob(
      rateX: 0.61,
      rateY: 0.29,
      phase: 2.1,
      radius: 0.54,
      orbit: 1.22,
      pulseRate: 0.47,
    ),
    _Blob(
      rateX: 0.23,
      rateY: 0.43,
      phase: 4.3,
      radius: 0.70,
      orbit: 0.84,
      pulseRate: 0.89,
    ),
  ];
}

/// The orb itself.
///
/// [animate] exists for tests: a widget test that calls `pumpAndSettle` on a
/// tree containing a forever-animating widget never settles, so a test that
/// is not about the motion passes `animate: false` and gets a single still
/// frame. Left null, the orb animates unless the platform asks for reduced
/// motion.
class AiOrb extends StatefulWidget {
  const AiOrb({
    super.key,
    this.size = 34,
    this.state = AiOrbState.idle,
    this.animate,
  });

  final double size;
  final AiOrbState state;
  final bool? animate;

  @override
  State<AiOrb> createState() => _AiOrbState();
}

class _AiOrbState extends State<AiOrb> with TickerProviderStateMixin {
  /// Accumulated, never reset: the blobs' positions are a function of this,
  /// so it has to keep rising for the drift to stay continuous.
  final _phase = ValueNotifier<double>(0);

  Ticker? _ticker;
  Duration _last = Duration.zero;

  /// Where the motion is now, as opposed to [widget.state], which is where
  /// it is heading.
  late _Energy _energy = _Energy.of(widget.state);

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
  }

  @override
  void didUpdateWidget(AiOrb oldWidget) {
    super.didUpdateWidget(oldWidget);
    _retick();
  }

  @override
  void dispose() {
    _ticker?.dispose();
    _phase.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _retick();
  }

  void _retick() {
    if (_animating) {
      _start();
    } else {
      _stop();
    }
  }

  /// Honours the platform's reduce-motion setting: somebody who has asked
  /// the system for less movement should not be given a breathing sphere.
  bool get _animating =>
      widget.animate ??
      !(MediaQuery.maybeOf(context)?.disableAnimations ?? false);

  void _start() {
    if (_ticker != null && !_ticker!.isActive) {
      _last = Duration.zero;
      _ticker!.start();
    }
  }

  void _stop() {
    if (_ticker != null && _ticker!.isActive) _ticker!.stop();
  }

  void _onTick(Duration elapsed) {
    final dt = _last == Duration.zero
        ? 0.0
        : (elapsed - _last).inMicroseconds / Duration.microsecondsPerSecond;
    _last = elapsed;

    // Ease towards the target energy over roughly a third of a second, so a
    // change of state is a change of pace and not a jump cut.
    final target = _Energy.of(widget.state);
    _energy = _Energy.lerp(_energy, target, math.min(1, dt * 3));

    // Clamped because a dropped frame or a resumed app can hand over a very
    // large dt, which would teleport the blobs.
    _phase.value += math.min(dt, 1 / 30) * _energy.speed * math.pi * 2;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Three hues that are distinct in both of the app's schemes, so the
    // interference between the blobs is visible rather than muddy.
    final colors = [scheme.primary, scheme.tertiary, scheme.secondary];

    return Semantics(
      label: 'Ask',
      child: SizedBox.square(
        dimension: widget.size,
        child: RepaintBoundary(
          child: ValueListenableBuilder<double>(
            valueListenable: _phase,
            builder: (context, phase, _) => CustomPaint(
              painter: _OrbPainter(
                phase: phase,
                energy: _energy,
                colors: colors,
                base: scheme.surfaceContainerHighest,
                rim: scheme.onSurface,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _OrbPainter extends CustomPainter {
  _OrbPainter({
    required this.phase,
    required this.energy,
    required this.colors,
    required this.base,
    required this.rim,
  });

  final double phase;
  final _Energy energy;
  final List<Color> colors;
  final Color base;
  final Color rim;

  @override
  void paint(Canvas canvas, Size size) {
    final radius = size.shortestSide / 2;
    if (radius <= 0) return;
    final centre = Offset(size.width / 2, size.height / 2);

    canvas.save();
    canvas.clipPath(Path()..addOval(Rect.fromCircle(center: centre, radius: radius)));

    // A dark floor, so the blobs have something to glow against whichever
    // way the theme goes.
    canvas.drawCircle(centre, radius, Paint()..color = base);

    // Soft edges come from a blur rather than from a many-stopped gradient:
    // one blur is cheaper per frame and does not band on a low-end panel.
    final blur = MaskFilter.blur(BlurStyle.normal, radius * 0.22);

    for (var i = 0; i < _Blob.all.length; i++) {
      final blob = _Blob.all[i];
      final colour = colors[i % colors.length];

      final breathe = 1 + energy.pulse * math.sin(phase * blob.pulseRate + blob.phase);
      final blobRadius = radius * blob.radius * breathe;
      final orbit = radius * energy.spread * blob.orbit;

      final at = centre +
          Offset(
            orbit * math.cos(phase * blob.rateX + blob.phase),
            orbit * math.sin(phase * blob.rateY + blob.phase),
          );

      canvas.drawCircle(
        at,
        blobRadius,
        Paint()
          ..maskFilter = blur
          ..shader = ui.Gradient.radial(
            at,
            blobRadius,
            [
              colour.withValues(alpha: 0.85 * energy.glow),
              colour.withValues(alpha: 0.0),
            ],
            const [0.0, 1.0],
          ),
      );
    }

    canvas.restore();

    // A rim, which is what makes it read as a sphere rather than as a patch
    // of colour, and a highlight up and to the left for the same reason.
    canvas.drawCircle(
      centre,
      radius - 0.5,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = rim.withValues(alpha: 0.14),
    );
    canvas.drawArc(
      Rect.fromCircle(center: centre, radius: radius * 0.78),
      math.pi * 1.15,
      math.pi * 0.5,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = radius * 0.08
        ..strokeCap = StrokeCap.round
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, radius * 0.1)
        ..color = Colors.white.withValues(alpha: 0.22 * energy.glow),
    );
  }

  @override
  bool shouldRepaint(_OrbPainter old) =>
      old.phase != phase ||
      old.energy.glow != energy.glow ||
      old.energy.spread != energy.spread ||
      old.base != base;
}
