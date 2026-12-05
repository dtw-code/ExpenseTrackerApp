import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/widgets/common/ai_orb.dart';

/// What these cover is the orb's contract with the rest of the app: that it
/// paints in every state, that it can be switched off so a test of a screen
/// containing it can still settle, and that reduce-motion is honoured. The
/// look of it is not testable here and is not tried.
void main() {
  Widget wrap(Widget child, {bool reduceMotion = false}) => MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: MaterialApp(home: Scaffold(body: Center(child: child))),
  );

  for (final state in AiOrbState.values) {
    testWidgets('paints in $state without throwing', (tester) async {
      await tester.pumpWidget(wrap(AiOrb(state: state)));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));

      expect(find.byType(AiOrb), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a still orb lets a tree settle', (tester) async {
    await tester.pumpWidget(wrap(const AiOrb(animate: false)));

    // The real assertion is that this returns at all: pumpAndSettle on a
    // forever-animating widget times out, which is how a screen's own tests
    // would break if the orb could not be stilled.
    await tester.pumpAndSettle();

    expect(find.byType(AiOrb), findsOneWidget);
  });

  testWidgets('reduce-motion stills it without being asked', (tester) async {
    await tester.pumpWidget(wrap(const AiOrb(), reduceMotion: true));

    await tester.pumpAndSettle();

    expect(find.byType(AiOrb), findsOneWidget);
  });

  testWidgets('animate: true overrides reduce-motion for a deliberate caller', (
    tester,
  ) async {
    await tester.pumpWidget(
      wrap(const AiOrb(animate: true), reduceMotion: true),
    );
    await tester.pump(const Duration(milliseconds: 16));

    expect(tester.binding.hasScheduledFrame, isTrue);
  });

  testWidgets('changing state mid-flight does not throw', (tester) async {
    await tester.pumpWidget(wrap(const AiOrb(state: AiOrbState.idle)));
    await tester.pump(const Duration(milliseconds: 32));

    await tester.pumpWidget(wrap(const AiOrb(state: AiOrbState.listening)));
    await tester.pump(const Duration(milliseconds: 32));

    expect(tester.takeException(), isNull);
  });

  testWidgets('it takes the size it is given', (tester) async {
    await tester.pumpWidget(wrap(const AiOrb(size: 48, animate: false)));

    expect(tester.getSize(find.byType(AiOrb)), const Size(48, 48));
  });

  testWidgets('it is reachable as Ask for a screen reader', (tester) async {
    await tester.pumpWidget(wrap(const AiOrb(animate: false)));

    expect(
      find.bySemanticsLabel('Ask'),
      findsOneWidget,
      reason: 'the orb replaces a labelled navigation tab, so it has to '
          'announce itself as something',
    );
  });
}
