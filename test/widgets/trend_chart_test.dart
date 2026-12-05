import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/widgets/chart/trend_chart.dart';

/// Reading a figure off the line.
///
/// The chart was something to look at; these tests are about the part that
/// makes it something to ask a question of — touch a point and it names
/// the day or the month, and the amount there.
void main() {
  final months = [
    TrendPoint(date: DateTime(2026, 9), total: 3109),
    TrendPoint(date: DateTime(2026, 10), total: 3110),
    TrendPoint(date: DateTime(2026, 11), total: 12004),
    TrendPoint(date: DateTime(2026, 12), total: 4210),
  ];

  final days = [
    TrendPoint(date: DateTime(2026, 12, 1), total: 221),
    TrendPoint(date: DateTime(2026, 12, 5), total: 1480),
    TrendPoint(date: DateTime(2026, 12, 9), total: 4210),
  ];

  Future<void> show(
    WidgetTester tester,
    List<TrendPoint> points, {
    bool cumulative = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 360,
              child: TrendChart(points: points, cumulative: cumulative),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// A tap at [fraction] across the plot.
  Future<void> tapAcross(WidgetTester tester, double fraction) async {
    final box = tester.getRect(find.byType(CustomPaint).last);
    await tester.tapAt(Offset(box.left + box.width * fraction, box.center.dy));
    await tester.pumpAndSettle();
  }

  testWidgets('it opens on the latest point, and says it can be moved', (
    tester,
  ) async {
    await show(tester, months);

    expect(find.text('Rs 4,210 in December 2026'), findsOneWidget);
    expect(find.text('Touch the line for another day'), findsOneWidget);
  });

  testWidgets('touching the line names the month under your finger', (
    tester,
  ) async {
    await show(tester, months);

    await tapAcross(tester, 0.0);
    expect(find.text('Rs 3,109 in September 2026'), findsOneWidget);

    // And the hint is gone, because the thing it was asking for happened.
    expect(find.text('Touch the line for another day'), findsNothing);
    expect(find.text('That month in full'), findsOneWidget);
  });

  testWidgets('the nearest point wins, so a near miss still reads', (
    tester,
  ) async {
    await show(tester, months);

    // Two thirds across, between the third and fourth of four points:
    // nearest is the third.
    await tapAcross(tester, 0.66);
    expect(find.text('Rs 12,004 in November 2026'), findsOneWidget);
  });

  testWidgets('a running total is worded as one', (tester) async {
    await show(tester, days, cumulative: true);

    expect(find.text('Rs 4,210 by 9 December'), findsOneWidget);

    await tapAcross(tester, 0.5);
    expect(find.text('Rs 1,480 by 5 December'), findsOneWidget);
    expect(find.text('Spent so far that day'), findsOneWidget);
  });

  testWidgets('dragging along the line reads it off as you go', (tester) async {
    await show(tester, months);

    final box = tester.getRect(find.byType(CustomPaint).last);
    final gesture = await tester.startGesture(
      Offset(box.left + 2, box.center.dy),
    );

    // The reading follows the finger once it has moved far enough to be a
    // drag rather than a tap; before that the gesture is still undecided,
    // which is the framework's call and the right one.
    await gesture.moveTo(Offset(box.left + 24, box.center.dy));
    await tester.pump();
    expect(find.text('Rs 3,109 in September 2026'), findsOneWidget);

    await gesture.moveTo(Offset(box.left + box.width * 0.34, box.center.dy));
    await tester.pump();
    expect(find.text('Rs 3,110 in October 2026'), findsOneWidget);

    await gesture.up();
    await tester.pumpAndSettle();
    // The reading stays after the finger lifts; it is there to be read.
    expect(find.text('Rs 3,110 in October 2026'), findsOneWidget);
  });

  testWidgets('one point is not a trend, and says so instead', (tester) async {
    await show(tester, [TrendPoint(date: DateTime(2026, 12), total: 4210)]);

    expect(find.text('Add more expenses to see a trend'), findsOneWidget);
    expect(find.textContaining('Rs'), findsNothing);
  });

  testWidgets('no points at all is the same message, not a crash', (
    tester,
  ) async {
    await show(tester, const []);

    expect(find.text('Add more expenses to see a trend'), findsOneWidget);
  });

  testWidgets('a screen reader is told what is being shown', (tester) async {
    await show(tester, months);

    expect(
      tester
          .getSemantics(
            find.bySemanticsLabel('Spending trend, Rs 4,210 in December 2026'),
          )
          .label,
      contains('December 2026'),
    );
  });
}
