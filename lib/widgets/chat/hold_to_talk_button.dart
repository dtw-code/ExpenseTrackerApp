/// Push to talk, for the Ask composer.
///
/// Held down the microphone is open; released it closes. Not a toggle: a
/// toggle leaves the microphone open when somebody is interrupted, and
/// leaves them wondering whether it is still listening. A finger on a
/// button cannot be ambiguous about that.
///
/// What it does *not* do is send. The words land in the composer for the
/// user to read first, because recognition errors here are overwhelmingly
/// numeric — 350 for 3500, a name for a word that sounds like it — and the
/// assistant on the other end can write to the ledger. One editable field
/// in between costs a tap and removes that whole class of mistake.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:expense_tracker/services/speech/speech_transcriber.dart';
import 'package:expense_tracker/widgets/common/ai_orb.dart';

/// A press shorter than this was a tap, not an attempt to speak.
///
/// Without this a stray tap opens and shuts the microphone inside a frame
/// and the engine reports hearing nothing, which reads as a broken feature
/// rather than as a misunderstanding about how the button works.
const _tapRatherThanHold = Duration(milliseconds: 400);

class HoldToTalkButton extends StatefulWidget {
  const HoldToTalkButton({
    super.key,
    required this.transcriber,
    required this.onText,
    required this.onFailure,
    this.onStart,
    this.onHint,
    this.enabled = true,
    this.animate,
    this.clock = DateTime.now,
  });

  final SpeechTranscriber transcriber;

  /// A session is beginning. Fires on the press, before the microphone is
  /// asked for, so a caller can note what was in the field already.
  final VoidCallback? onStart;

  /// Everything heard so far in this session, ready to go in a text field.
  final void Function(String text) onText;

  /// Something went wrong and the user has to be told.
  final void Function(SpeechException failure) onFailure;

  /// The user tapped when they needed to hold. Not a failure: nothing went
  /// wrong, they just have not been told how it works yet.
  final void Function(String hint)? onHint;

  final bool enabled;

  /// Passed to [AiOrb]; `false` lets a widget test settle.
  final bool? animate;

  /// Injected, because a widget test's `pump` moves the framework's clock
  /// and not the wall clock: with [DateTime.now] every release in a test
  /// looks like it happened instantly, and so looks like a tap.
  final DateTime Function() clock;

  @override
  State<HoldToTalkButton> createState() => _HoldToTalkButtonState();
}

class _HoldToTalkButtonState extends State<HoldToTalkButton> {
  StreamSubscription<SpeechResult>? _results;

  /// Whether a finger is currently down, as opposed to whether the engine
  /// has got going — [start] is asynchronous, and a quick press can be over
  /// before it returns.
  bool _held = false;

  bool _listening = false;

  /// Set when a press turns out to have been a tap, so the "heard nothing"
  /// that follows is reported as the hint instead of as a failure.
  bool _wasTap = false;

  DateTime? _pressedAt;

  @override
  void initState() {
    super.initState();
    _results = widget.transcriber.results.listen(
      (result) => widget.onText(result.text),
      onError: _onError,
    );
  }

  @override
  void dispose() {
    _results?.cancel();
    super.dispose();
  }

  void _onError(Object error) {
    if (!mounted) return;
    setState(() => _listening = false);

    if (error is! SpeechException) return;

    // A tap that heard nothing is not worth an error message; anything
    // else is.
    if (_wasTap && error.failure == SpeechFailure.noSpeech) {
      _wasTap = false;
      return;
    }
    _wasTap = false;
    widget.onFailure(error);
  }

  Future<void> _press() async {
    if (!widget.enabled || _held) return;

    _held = true;
    _wasTap = false;
    _pressedAt = widget.clock();
    widget.onStart?.call();
    setState(() => _listening = true);
    HapticFeedback.mediumImpact();

    try {
      await widget.transcriber.start();
    } on SpeechException catch (failure) {
      if (!mounted) return;
      _held = false;
      setState(() => _listening = false);
      widget.onFailure(failure);
      return;
    }

    // The finger came up while the engine was still starting, so there is
    // a session now that nobody is holding.
    if (!_held) await _stopEngine();
  }

  Future<void> _release() async {
    if (!_held) return;
    _held = false;

    final heldFor = _pressedAt == null
        ? Duration.zero
        : widget.clock().difference(_pressedAt!);
    if (heldFor < _tapRatherThanHold) {
      _wasTap = true;
      widget.onHint?.call('Hold the button down while you speak.');
    }

    await _stopEngine();
  }

  Future<void> _stopEngine() async {
    // stop, never cancel: cancel discards what was said, which to somebody
    // who has just finished a sentence is indistinguishable from the app
    // losing it.
    await widget.transcriber.stop();
    if (!mounted) return;
    setState(() => _listening = false);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Semantics(
      button: true,
      enabled: widget.enabled,
      label: 'Hold to speak',
      child: Listener(
        // Pointer events rather than a long-press gesture: a long press
        // waits half a second before it fires, and by then the first words
        // are already spoken and lost.
        onPointerDown: (_) => _press(),
        onPointerUp: (_) => _release(),
        onPointerCancel: (_) => _release(),
        child: Container(
          width: 48,
          height: 48,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _listening
                ? scheme.primaryContainer
                : scheme.surfaceContainerHighest,
          ),
          child: _listening
              // The orb, because the one moment the AI is unmistakably
              // doing something is the moment it is hearing you.
              ? AiOrb(
                  size: 30,
                  state: AiOrbState.listening,
                  animate: widget.animate,
                )
              : Icon(
                  Icons.mic_none_rounded,
                  size: 22,
                  color: widget.enabled
                      ? scheme.onSurfaceVariant
                      : scheme.onSurfaceVariant.withValues(alpha: 0.38),
                ),
        ),
      ),
    );
  }
}
