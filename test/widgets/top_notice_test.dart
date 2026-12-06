import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/widgets/common/top_notice.dart';

/// What these cover is the contract the rest of the app leans on: that a
/// notice lands at the top rather than over the bottom controls, that a
/// second one waits its turn instead of stealing the first one's screen,
/// and that a flick gets rid of it.
void main() {
  Future<void> open(
    WidgetTester tester, {
    required void Function(BuildContext) onTap,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => onTap(context),
              child: const Text('raise'),
            ),
          ),
        ),
      ),
    );
  }

  tearDown(TopNotice.dismiss);

  testWidgets('it says what it was given', (tester) async {
    await open(
      tester,
      onTap: (context) => TopNotice.show(context, message: 'Payload copied'),
    );

    await tester.tap(find.text('raise'));
    await tester.pumpAndSettle();

    expect(find.text('Payload copied'), findsOneWidget);
  });

  testWidgets('it sits at the top, clear of the bottom of the screen', (
    tester,
  ) async {
    await open(
      tester,
      onTap: (context) => TopNotice.show(context, message: 'Expense deleted'),
    );

    await tester.tap(find.text('raise'));
    await tester.pumpAndSettle();

    final height = tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(
      tester.getCenter(find.text('Expense deleted')).dy,
      lessThan(height / 3),
      reason: 'the composer and the navigation bar live at the bottom; a '
          'message there would cover the thing being typed into',
    );
  });

  testWidgets('its action runs and then the notice goes', (tester) async {
    var undone = 0;
    await open(
      tester,
      onTap: (context) => TopNotice.show(
        context,
        message: 'Expense deleted',
        actionLabel: 'Undo',
        onAction: () => undone++,
      ),
    );

    await tester.tap(find.text('raise'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();

    expect(undone, 1);
    expect(find.text('Expense deleted'), findsNothing);
  });

  testWidgets('a flick to the side throws it away', (tester) async {
    await open(
      tester,
      onTap: (context) => TopNotice.show(context, message: 'Expense deleted'),
    );

    await tester.tap(find.text('raise'));
    await tester.pumpAndSettle();

    await tester.fling(
      find.text('Expense deleted'),
      const Offset(320, 0),
      1200,
    );
    await tester.pumpAndSettle();

    expect(find.text('Expense deleted'), findsNothing);
  });

  testWidgets('a flick upwards throws it away too', (tester) async {
    await open(
      tester,
      onTap: (context) => TopNotice.show(context, message: 'Expense deleted'),
    );

    await tester.tap(find.text('raise'));
    await tester.pumpAndSettle();

    await tester.fling(
      find.text('Expense deleted'),
      const Offset(0, -120),
      1200,
    );
    await tester.pumpAndSettle();

    expect(find.text('Expense deleted'), findsNothing);
  });

  testWidgets('a second notice waits rather than stealing the screen', (
    tester,
  ) async {
    await open(tester, onTap: (context) {
      TopNotice.show(context, message: 'First thing');
      TopNotice.show(context, message: 'Second thing');
    });

    await tester.tap(find.text('raise'));
    await tester.pumpAndSettle();

    expect(find.text('First thing'), findsOneWidget);
    expect(
      find.text('Second thing'),
      findsNothing,
      reason: 'two cards at the top of a phone would cover the app bar',
    );
  });

  testWidgets('it takes itself away when its time is up', (tester) async {
    await open(
      tester,
      onTap: (context) => TopNotice.show(
        context,
        message: 'Expense deleted',
        duration: const Duration(seconds: 1),
      ),
    );

    await tester.tap(find.text('raise'));
    await tester.pumpAndSettle();
    expect(find.text('Expense deleted'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(find.text('Expense deleted'), findsNothing);
  });
}
