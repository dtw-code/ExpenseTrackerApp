/// The button that opens Ask.
///
/// Its own widget, and public, for two reasons: the shell should not have to
/// know how the orb is built, and the button is the part worth testing on
/// its own — a test of the whole shell has to stand up four screens and a
/// database to reach it.
library;

import 'package:flutter/material.dart';

import 'package:expense_tracker/widgets/common/ai_orb.dart';

class AskOrbButton extends StatelessWidget {
  const AskOrbButton({super.key, required this.onPressed, this.animate});

  final VoidCallback onPressed;

  /// Passed through to [AiOrb]; `false` gives a still orb, which is what
  /// lets a widget test containing this button settle.
  final bool? animate;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return FloatingActionButton(
      onPressed: onPressed,
      tooltip: 'Ask about your money',
      // The orb carries the colour, so the disc under it stays quiet: a
      // tinted button would compete with the thing it is holding.
      backgroundColor: scheme.surfaceContainerHighest,
      foregroundColor: scheme.onSurface,
      elevation: 3,
      shape: const CircleBorder(),
      child: AiOrb(size: 40, animate: animate),
    );
  }
}
