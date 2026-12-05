import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/services/calculators/budget_calculators.dart';

import '../../support/money_fixture.dart';

void main() {
  group('calcSafeToSpend', () {
    test('divides what is left after bills across the days remaining', () {
      final money = testMoney(
        expenses: [testExpense(day: 2, amount: 1000)],
        recurring: [testBill(day: 20, amount: 4000)],
      );

      final safe = calcSafeToSpend(money);
      expect(safe.scope, SafeToSpendScope.overall);
      expect(safe.budget, 9000);
      expect(safe.spent, 1000);
      expect(safe.committedOut, 4000);
      expect(safe.daysRemaining, 20);
      expect(safe.available, 4000);
      expect(safe.perDay, 200);
      expect(safe.isOverCommitted, isFalse);
    });

    test('expected income does not raise it', () {
      final withIncome = calcSafeToSpend(
        testMoney(
          expenses: [testExpense(day: 2, amount: 1000)],
          recurring: [
            testBill(day: 20, amount: 4000),
            testIncome(day: 28, amount: 20000),
          ],
        ),
      );
      final withoutIncome = calcSafeToSpend(
        testMoney(
          expenses: [testExpense(day: 2, amount: 1000)],
          recurring: [testBill(day: 20, amount: 4000)],
        ),
      );

      expect(withIncome.perDay, withoutIncome.perDay);
      expect(withIncome.available, withoutIncome.available);
    });

    test('an over-committed month reports a shortfall, not a negative rate',
        () {
      final safe = calcSafeToSpend(
        testMoney(
          expenses: [testExpense(day: 2, amount: 6000)],
          recurring: [testBill(day: 20, amount: 5000)],
        ),
      );

      expect(safe.available, -2000);
      expect(safe.isOverCommitted, isTrue);
      expect(safe.shortfall, 2000);
      expect(safe.perDay, 0);
    });

    test('a zero budget gives zero, not a crash', () {
      final safe = calcSafeToSpend(testMoney(monthlyBudget: 0));
      expect(safe.available, 0);
      expect(safe.perDay, 0);
    });

    test('the last day of the month still divides by one', () {
      final safe = calcSafeToSpend(
        testMoney(asOf: DateTime(2026, 12, 31, 20)),
      );
      expect(safe.daysRemaining, 1);
      expect(safe.perDay, 9000);
    });

    test('a month already over divides by nothing', () {
      final safe = calcSafeToSpend(testMoney(asOf: DateTime(2027, 1, 3)));
      expect(safe.daysRemaining, 0);
      expect(safe.perDay, 0);
    });

    test('a group scope uses that group and leaves bills out', () {
      final money = testMoney(
        expenses: [
          testExpense(day: 2, amount: 1500, tagId: 'tag_groceries'),
          testExpense(day: 3, amount: 500, tagId: 'tag_food'),
        ],
        recurring: [testBill(day: 20, amount: 4000)],
      );

      final safe = calcSafeToSpend(money, groupId: 'group_essentials');
      expect(safe.scope, SafeToSpendScope.group);
      expect(safe.label, 'Essentials');
      expect(safe.budget, 6000);
      expect(safe.spent, 1500);
      // Rent is not filed under a subcategory, so it cannot be charged here.
      expect(safe.committedOut, 0);
      expect(safe.available, 4500);
      expect(safe.perDay, 225);
    });

    test('an over-allocated group is still reported honestly', () {
      final money = testMoney(
        expenses: [testExpense(day: 2, amount: 7000, tagId: 'tag_groceries')],
      );

      final safe = calcSafeToSpend(money, groupId: 'group_essentials');
      expect(safe.available, -1000);
      expect(safe.isOverCommitted, isTrue);
      expect(safe.perDay, 0);
    });
  });

  group('calcAffordability', () {
    test('fits when the budget covers it after the bills', () {
      final money = testMoney(
        expenses: [testExpense(day: 2, amount: 1000)],
        recurring: [testBill(day: 20, amount: 4000)],
      );

      final verdict = calcAffordability(money, 3000);
      expect(verdict.budgetRemaining, 8000);
      expect(verdict.obligations, 4000);
      expect(verdict.available, 4000);
      expect(verdict.fits, isTrue);
      expect(verdict.slack, 1000);
      expect(verdict.shortfall, 0);
      expect(verdict.safeFromDate, isNull);
      expect(verdict.mustDisclose, isTrue);
    });

    test('does not count income that has not arrived yet', () {
      final money = testMoney(
        recurring: [
          testBill(day: 20, amount: 5000),
          testIncome(day: 28, amount: 20000),
        ],
      );

      final today = calcAffordability(money, 6000);
      expect(today.incomeCountedByThen, 0);
      expect(today.available, 4000);
      expect(today.fits, isFalse);
      expect(today.shortfall, 2000);
    });

    test('says which date it does work from', () {
      final money = testMoney(
        recurring: [
          testBill(day: 20, amount: 5000),
          testIncome(day: 28, amount: 20000),
        ],
      );

      final verdict = calcAffordability(money, 6000);
      expect(verdict.safeFromDate, DateTime(2026, 12, 28));

      // And on that date it does.
      final onThatDay = calcAffordability(
        money,
        6000,
        when: DateTime(2026, 12, 28),
      );
      expect(onThatDay.fits, isTrue);
      expect(onThatDay.incomeCountedByThen, 20000);
    });

    test('no date helps when the month never covers it', () {
      final money = testMoney(recurring: [testIncome(day: 28, amount: 500)]);

      final verdict = calcAffordability(money, 100000);
      expect(verdict.fits, isFalse);
      expect(verdict.safeFromDate, isNull);
    });

    test('bills later than the purchase are still set aside', () {
      final money = testMoney(recurring: [testBill(day: 31, amount: 8000)]);

      // Buying on the 13th, with a bill due on the 31st.
      final verdict = calcAffordability(
        money,
        2000,
        when: DateTime(2026, 12, 13),
      );
      expect(verdict.obligations, 8000);
      expect(verdict.available, 1000);
      expect(verdict.fits, isFalse);
    });

    test('discloses even when there is no income to count', () {
      final verdict = calcAffordability(testMoney(), 100);
      expect(verdict.mustDisclose, isTrue);
      expect(verdict.disclosure, contains('No expected income'));
      expect(verdict.disclosure, isNot(contains('owe')));
    });
  });

  group('calcWhatIf', () {
    test('a percentage cut on a group moves the monthly total', () {
      final money = testMoney();

      final result = calcWhatIf(money, [
        const WhatIfChange.group('group_lifestyle', percent: -20),
      ]);

      expect(result.monthlyBefore, 9000);
      expect(result.monthlyAfter, 8400);
      expect(result.monthlyDelta, -600);
      expect(result.annualDelta, -7200);
      expect(result.lines.single.name, 'Lifestyle');
      expect(result.lines.single.before, 3000);
      expect(result.lines.single.after, 2400);
    });

    test('an absolute figure replaces the budget', () {
      final result = calcWhatIf(testMoney(), [
        const WhatIfChange.group('group_essentials', absolute: 5000),
      ]);

      expect(result.monthlyAfter, 8000);
      expect(result.monthlyDelta, -1000);
    });

    test('a tag change carries its group with it', () {
      // Groceries is 50% of Essentials' 6000, so 3000.
      final result = calcWhatIf(testMoney(), [
        const WhatIfChange.tag('tag_groceries', absolute: 2000),
      ]);

      expect(result.lines.single.before, 3000);
      expect(result.lines.single.after, 2000);
      expect(result.monthlyAfter, 8000);
      expect(result.monthlyDelta, -1000);
    });

    test('several changes compound', () {
      final result = calcWhatIf(testMoney(), [
        const WhatIfChange.group('group_lifestyle', percent: -50),
        const WhatIfChange.tag('tag_groceries', absolute: 2500),
      ]);

      expect(result.lines, hasLength(2));
      // Lifestyle 3000 -> 1500, Essentials 6000 -> 5500.
      expect(result.monthlyAfter, 7000);
    });

    test('a cut below zero stops at zero', () {
      final result = calcWhatIf(testMoney(), [
        const WhatIfChange.group('group_lifestyle', absolute: -500),
      ]);
      expect(result.lines.single.after, 0);
      expect(result.monthlyAfter, 6000);
    });

    test('an unknown id is ignored rather than invented', () {
      final result = calcWhatIf(testMoney(), [
        const WhatIfChange.group('group_nonsense', absolute: 1000),
      ]);
      expect(result.lines, isEmpty);
      expect(result.monthlyAfter, result.monthlyBefore);
    });
  });
}
