import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/widgets/common/ai_orb.dart';
import 'package:expense_tracker/widgets/common/ask_orb_button.dart';

/// The button Ask moved to when it left the navigation bar.
void main() {
  Future<void> open(WidgetTester tester, VoidCallback onPressed) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          floatingActionButton: AskOrbButton(
            onPressed: onPressed,
            animate: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('it is the orb, not an icon', (tester) async {
    await open(tester, () {});

    expect(
      find.descendant(
        of: find.byType(FloatingActionButton),
        matching: find.byType(AiOrb),
      ),
      findsOneWidget,
    );
    expect(
      find.byIcon(Icons.auto_awesome_outlined),
      findsNothing,
      reason: 'the old navigation-bar icon should be gone, not reused',
    );
  });

  testWidgets('tapping it asks to open Ask', (tester) async {
    var taps = 0;
    await open(tester, () => taps++);

    await tester.tap(find.byType(AskOrbButton));
    await tester.pumpAndSettle();

    expect(taps, 1);
  });

  testWidgets('it says what it is for, since it has no label', (tester) async {
    await open(tester, () {});

    final fab = tester.widget<FloatingActionButton>(
      find.byType(FloatingActionButton),
    );

    expect(fab.tooltip, 'Ask about your money');
  });

  testWidgets('it sits bottom-right, under the thumb', (tester) async {
    await open(tester, () {});

    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    final centre = tester.getCenter(find.byType(AskOrbButton));

    expect(centre.dx, greaterThan(size.width / 2));
    expect(centre.dy, greaterThan(size.height / 2));
  });
}
