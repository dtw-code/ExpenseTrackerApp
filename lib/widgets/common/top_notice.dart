/// Transient messages, shown at the top of the screen.
///
/// Material's own SnackBar comes up from the bottom, which is exactly where
/// Ask puts its composer and where the shell puts its navigation bar — a
/// message there lands on top of the thing the user is typing into. These
/// notices come down from the top instead, out of the way of every bottom
/// control in the app, and they are thrown away with a flick rather than
/// waited out.
///
/// They live in the root overlay rather than in a Scaffold, so a notice
/// raised from a sheet or a dialog is still drawn above it, and so pushing
/// a route does not strand one behind the new screen.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

/// What a notice is about. Only the accent colour and the default icon
/// change — the shape stays the same so the eye learns one thing.
enum TopNoticeTone { neutral, success, warning, error }

/// Shows, and hides, the notice at the top of the screen.
///
/// One is up at a time and the rest wait their turn, which is how Material's
/// SnackBar behaves and why it is worth keeping: a message raised while
/// another is still being read would otherwise replace it before it had
/// been read, and the one that gets lost is usually the one that mattered.
class TopNotice {
  TopNotice._();

  static final List<_Pending> _queue = [];
  static OverlayEntry? _entry;
  static _TopNoticeCardState? _live;

  /// The overlay the notice on screen was put into. Kept so a notice left
  /// behind by a screen that has since gone — a route torn down while its
  /// message was still up, or one test's tree replaced by the next — can be
  /// recognised as stale instead of blocking the queue forever.
  static OverlayState? _host;

  /// Drops a notice whose overlay is no longer in the tree.
  static void _forgetIfStale() {
    final host = _host;
    if (host != null && !host.mounted) {
      _entry = null;
      _live = null;
      _host = null;
    }
  }

  /// Puts a notice on screen, or behind the one already there.
  ///
  /// [onAction] is run before the notice goes away, so the caller does not
  /// have to think about ordering; tapping the action always dismisses.
  static void show(
    BuildContext context, {
    required String message,
    IconData? icon,
    String? actionLabel,
    VoidCallback? onAction,
    TopNoticeTone tone = TopNoticeTone.neutral,
    Duration duration = const Duration(seconds: 4),
  }) {
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    _forgetIfStale();

    _queue.add(
      _Pending(
        overlay: overlay,
        message: message,
        icon: icon,
        actionLabel: actionLabel,
        onAction: onAction,
        tone: tone,
        duration: duration,
      ),
    );
    if (_entry == null) _pump();
  }

  /// Takes the current notice away and drops anything still waiting.
  static void dismiss() {
    _queue.clear();
    final live = _live;
    if (live != null) {
      live.retire();
      return;
    }
    _retire(_entry);
  }

  /// Shows the next notice in line, if there is one and the screen is free.
  static void _pump() {
    _forgetIfStale();
    if (_entry != null || _queue.isEmpty) return;
    final next = _queue.removeAt(0);
    if (!next.overlay.mounted) {
      _pump();
      return;
    }

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => _TopNoticeCard(
        message: next.message,
        icon: next.icon,
        actionLabel: next.actionLabel,
        onAction: next.onAction,
        tone: next.tone,
        duration: next.duration,
        onRetired: () => _retire(entry),
        onMounted: (state) {
          if (identical(entry, _entry)) _live = state;
        },
      ),
    );

    _entry = entry;
    _host = next.overlay;
    next.overlay.insert(entry);
  }

  static void _retire(OverlayEntry? entry) {
    if (entry == null) return;
    if (identical(entry, _entry)) {
      _entry = null;
      _live = null;
      _host = null;
    }
    if (entry.mounted) entry.remove();
    _pump();
  }
}

/// A notice that has been asked for but is not on screen yet.
class _Pending {
  const _Pending({
    required this.overlay,
    required this.message,
    required this.icon,
    required this.actionLabel,
    required this.onAction,
    required this.tone,
    required this.duration,
  });

  final OverlayState overlay;
  final String message;
  final IconData? icon;
  final String? actionLabel;
  final VoidCallback? onAction;
  final TopNoticeTone tone;
  final Duration duration;
}

class _TopNoticeCard extends StatefulWidget {
  const _TopNoticeCard({
    required this.message,
    required this.icon,
    required this.actionLabel,
    required this.onAction,
    required this.tone,
    required this.duration,
    required this.onRetired,
    required this.onMounted,
  });

  final String message;
  final IconData? icon;
  final String? actionLabel;
  final VoidCallback? onAction;
  final TopNoticeTone tone;
  final Duration duration;
  final VoidCallback onRetired;
  final ValueChanged<_TopNoticeCardState> onMounted;

  @override
  State<_TopNoticeCard> createState() => _TopNoticeCardState();
}

class _TopNoticeCardState extends State<_TopNoticeCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _enter = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
    reverseDuration: const Duration(milliseconds: 200),
  );

  /// Where the finger has dragged the card to, in pixels. Reset by the
  /// spring back when the drag was not far enough to count.
  Offset _drag = Offset.zero;

  /// Set once the card is on its way out, so a second dismissal — the timer
  /// firing just as the user flicks it — does not try to remove it twice.
  bool _retiring = false;

  /// Set while the card is being thrown off-screen, so the travel is
  /// animated rather than snapped and the fade comes from the exit
  /// animation instead of from the drag distance.
  bool _flinging = false;

  Timer? _timer;

  @override
  void initState() {
    super.initState();
    widget.onMounted(this);
    _enter.forward();
    _timer = Timer(widget.duration, retire);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _enter.dispose();
    super.dispose();
  }

  /// Plays the card out and removes it. Safe to call more than once.
  Future<void> retire() async {
    if (_retiring) return;
    _retiring = true;
    _timer?.cancel();
    if (mounted) {
      await _enter.reverse();
    }
    widget.onRetired();
  }

  /// Throws the card off the screen in the direction it was flicked, then
  /// removes it — a flick that snapped back would feel like a dropped input.
  Future<void> _fling(Offset towards) async {
    if (_retiring) return;
    _retiring = true;
    _timer?.cancel();
    if (mounted) {
      setState(() {
        _flinging = true;
        _drag = towards;
      });
      unawaited(_enter.reverse());
      await Future<void>.delayed(const Duration(milliseconds: 220));
    }
    widget.onRetired();
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (_retiring) return;
    setState(() {
      final next = _drag + details.delta;
      // Downward travel is resisted: there is nothing below to throw the
      // card to, and letting it follow the finger down would look like the
      // card could be parked over the screen.
      _drag = Offset(next.dx, next.dy > 0 ? next.dy * 0.25 : next.dy);
    });
  }

  void _onDragEnd(DragEndDetails details) {
    if (_retiring) return;
    final velocity = details.velocity.pixelsPerSecond;
    final width = MediaQuery.sizeOf(context).width;

    if (_drag.dy < -28 || velocity.dy < -600) {
      _fling(Offset(_drag.dx, -220));
      return;
    }
    if (_drag.dx.abs() > width * 0.28 || velocity.dx.abs() > 700) {
      _fling(Offset(_drag.dx.sign * width, _drag.dy));
      return;
    }
    setState(() => _drag = Offset.zero);
  }

  Color _accent(ColorScheme scheme) => switch (widget.tone) {
    TopNoticeTone.neutral => scheme.primary,
    TopNoticeTone.success => scheme.tertiary,
    TopNoticeTone.warning => scheme.secondary,
    TopNoticeTone.error => scheme.error,
  };

  IconData _icon() =>
      widget.icon ??
      switch (widget.tone) {
        TopNoticeTone.neutral => Icons.info_outline_rounded,
        TopNoticeTone.success => Icons.check_circle_outline_rounded,
        TopNoticeTone.warning => Icons.error_outline_rounded,
        TopNoticeTone.error => Icons.report_gmailerrorred_rounded,
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accent = _accent(scheme);
    final top = MediaQuery.paddingOf(context).top;

    // How far along the horizontal throw the card is, used to fade it out
    // as it leaves so the edge of the screen is not a hard cut.
    final width = MediaQuery.sizeOf(context).width;
    final thrown = _flinging
        ? 0.0
        : (_drag.dx.abs() / (width * 0.6)).clamp(0.0, 1.0);
    final lifted = _flinging
        ? 0.0
        : (math.max(0.0, -_drag.dy) / 120).clamp(0.0, 1.0);

    return Positioned(
      top: top + 10,
      left: 12,
      right: 12,
      child: AnimatedBuilder(
        animation: _enter,
        builder: (context, child) {
          final t = CurvedAnimation(
            parent: _enter,
            curve: Curves.easeOutCubic,
            reverseCurve: Curves.easeInCubic,
          ).value;
          return Opacity(
            opacity: t * (1 - thrown) * (1 - lifted * 0.9),
            child: Transform.translate(
              offset: Offset(0, (1 - t) * -90),
              child: child,
            ),
          );
        },
        child: AnimatedSlide(
          offset: Offset(_drag.dx / math.max(width, 1), _drag.dy / 120),
          duration: _flinging
              ? const Duration(milliseconds: 220)
              : _drag == Offset.zero
              ? const Duration(milliseconds: 220)
              : Duration.zero,
          curve: _flinging ? Curves.easeOutCubic : Curves.easeOutBack,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanUpdate: _onDragUpdate,
            onPanEnd: _onDragEnd,
            child: Material(
              color: Colors.transparent,
              child: Semantics(
                liveRegion: true,
                child: Container(
                  decoration: BoxDecoration(
                    color: Color.alphaBlend(
                      accent.withValues(alpha: 0.10),
                      scheme.surfaceContainerHighest,
                    ),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: accent.withValues(alpha: 0.28),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.28),
                        blurRadius: 24,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          14,
                          12,
                          widget.actionLabel == null ? 14 : 6,
                          12,
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 32,
                              height: 32,
                              decoration: BoxDecoration(
                                color: accent.withValues(alpha: 0.16),
                                shape: BoxShape.circle,
                              ),
                              child: Icon(_icon(), size: 18, color: accent),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                widget.message,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: scheme.onSurface,
                                  fontWeight: FontWeight.w500,
                                  height: 1.25,
                                ),
                              ),
                            ),
                            if (widget.actionLabel != null) ...[
                              const SizedBox(width: 8),
                              TextButton(
                                onPressed: () {
                                  widget.onAction?.call();
                                  retire();
                                },
                                style: TextButton.styleFrom(
                                  foregroundColor: accent,
                                  textStyle: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                ),
                                child: Text(widget.actionLabel!),
                              ),
                            ],
                          ],
                        ),
                      ),
                      // The grab handle: the only hint that the card can be
                      // thrown away, and small enough not to read as a
                      // control that does something on its own.
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Container(
                          width: 34,
                          height: 3,
                          decoration: BoxDecoration(
                            color: scheme.onSurface.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
