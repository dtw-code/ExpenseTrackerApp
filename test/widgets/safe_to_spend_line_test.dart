import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/services/calculators/budget_calculators.dart';
import 'package:expense_tracker/widgets/common/safe_to_spend_line.dart';

import '../support/money_fixture.dart';

Future<void> pump(WidgetTester tester, SafeToSpend safeToSpend) {
  return tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: SafeToSpendLine(safeToSpend: safeToSpend)),
    ),
  );
}

void main() {
  testWidgets('shows the per-day figure and the days left', (tester) async {
    final safe = calcSafeToSpend(
      testMoney(
        expenses: [testExpense(day: 2, amount: 1000)],
        recurring: [testBill(day: 20, amount: 4000)],
      ),
    );

    await pump(tester, safe);

    expect(find.text('Rs 200 a day for the remaining 20 days'), findsOneWidget);
  });

  testWidgets('says how far past the plan an over-committed month is',
      (tester) async {
    final safe = calcSafeToSpend(
      testMoney(
        expenses: [testExpense(day: 2, amount: 6000)],
        recurring: [testBill(day: 20, amount: 5000)],
      ),
    );

    await pump(tester, safe);

    expect(
      find.text('Rs 2000 past the plan, with 20 days to go'),
      findsOneWidget,
    );
  });

  testWidgets('says day, not days, on the last day', (tester) async {
    final safe = calcSafeToSpend(
      testMoney(asOf: DateTime(2026, 12, 31, 20)),
    );

    await pump(tester, safe);

    expect(find.text('Rs 9000 a day for the remaining 1 day'), findsOneWidget);
  });

  test('it stays hidden when there is nothing to say', () {
    // No budget set.
    expect(
      SafeToSpendLine.worthShowing(
        calcSafeToSpend(testMoney(monthlyBudget: 0)),
      ),
      isFalse,
    );

    // A month that has already ended.
    expect(
      SafeToSpendLine.worthShowing(
        calcSafeToSpend(testMoney(asOf: DateTime(2027, 1, 5))),
      ),
      isFalse,
    );

    expect(SafeToSpendLine.worthShowing(calcSafeToSpend(testMoney())), isTrue);
  });
}
