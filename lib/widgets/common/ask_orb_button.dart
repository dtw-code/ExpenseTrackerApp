/// The button that opens Ask.
///
/// Its own widget, and public, for two reasons: the shell should not have to
/// know how the orb is built, and the button is the part worth testing on
/// its own — a test of the whole shell has to stand up four screens and a
/// database to reach it.
library;

import 'package:flutter/material.dart';

import 'package:expense_tracker/widgets/common/ai_orb.dart';

/// How wide the button's disc is, and how wide the orb inside it is.
///
/// Bigger than a standard 56pt FAB: the orb is the app's mark as well as its
/// button, and at 56 the weather inside it was too small to read. The orb
/// fills the disc almost exactly, so the two edges coincide and the button
/// reads as one object rather than as a sphere resting on a plate.
const double _buttonSize = 72;
const double _orbSize = 66;

class AskOrbButton extends StatelessWidget {
  const AskOrbButton({super.key, required this.onPressed, this.animate});

  final VoidCallback onPressed;

  /// Passed through to [AiOrb]; `false` gives a still orb, which is what
  /// lets a widget test containing this button settle.
  final bool? animate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    // The size goes through the theme because a FloatingActionButton sizes
    // itself from there and ignores constraints a parent hands it.
    return Theme(
      data: theme.copyWith(
        floatingActionButtonTheme: theme.floatingActionButtonTheme.copyWith(
          sizeConstraints: const BoxConstraints.tightFor(
            width: _buttonSize,
            height: _buttonSize,
          ),
        ),
      ),
      child: FloatingActionButton(
        onPressed: onPressed,
        tooltip: 'Ask about your money',
        // The orb carries the colour, so the disc under it stays quiet: a
        // tinted button would compete with the thing it is holding.
        backgroundColor: scheme.surfaceContainerHighest,
        foregroundColor: scheme.onSurface,
        elevation: 4,
        shape: const CircleBorder(),
        child: AiOrb(size: _orbSize, animate: animate),
      ),
    );
  }
}
