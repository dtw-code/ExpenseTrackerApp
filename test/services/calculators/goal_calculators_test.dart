import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/services/calculators/goal_calculators.dart';

import '../../support/money_fixture.dart';

void main() {
  group('calcSavingsPlan', () {
    test('spreads what is left over the days available', () {
      final plan = calcSavingsPlan(
        money: testMoney(),
        goalAmount: 40000,
        byDate: DateTime(2027, 3, 12),
        monthlySpare: 8000,
      );

      // 12 Dec to 12 Mar is 90 days.
      expect(plan.daysAvailable, 90);
      expect(plan.remaining, 40000);
      expect(plan.perDay, closeTo(444.44, 0.01));
      expect(plan.perWeek, closeTo(3111.11, 0.01));
      expect(plan.perMonth, closeTo(13518.52, 0.01));
    });

    test('money already put by reduces what is left to find', () {
      final plan = calcSavingsPlan(
        money: testMoney(),
        goalAmount: 40000,
        alreadySaved: 25000,
        byDate: DateTime(2027, 3, 12),
        monthlySpare: 8000,
      );

      expect(plan.remaining, 15000);
      expect(plan.verdict, GoalVerdict.tight);
      expect(plan.isReachable, isTrue);
    });

    test('comfortable when it takes less than half the spare room', () {
      final plan = calcSavingsPlan(
        money: testMoney(),
        goalAmount: 6000,
        byDate: DateTime(2027, 6, 12),
        monthlySpare: 8000,
      );

      expect(plan.verdict, GoalVerdict.comfortable);
    });

    test('unlikely when it needs more than the month has spare', () {
      final plan = calcSavingsPlan(
        money: testMoney(),
        goalAmount: 90000,
        byDate: DateTime(2027, 2, 12),
        monthlySpare: 8000,
      );

      expect(plan.verdict, GoalVerdict.unlikely);
      expect(plan.isReachable, isFalse);
    });

    test('a date in the past is refused rather than answered', () {
      final plan = calcSavingsPlan(
        money: testMoney(),
        goalAmount: 5000,
        byDate: DateTime(2026, 11, 1),
        monthlySpare: 8000,
      );

      expect(plan.verdict, GoalVerdict.dateNotAhead);
      expect(plan.daysAvailable, 0);
      expect(plan.perDay, 0);
      expect(plan.isReachable, isFalse);
    });

    test('today is not a plan either', () {
      final plan = calcSavingsPlan(
        money: testMoney(),
        goalAmount: 5000,
        byDate: DateTime(2026, 12, 12),
        monthlySpare: 8000,
      );
      expect(plan.verdict, GoalVerdict.dateNotAhead);
    });

    test('already saved enough', () {
      final plan = calcSavingsPlan(
        money: testMoney(),
        goalAmount: 5000,
        alreadySaved: 6000,
        byDate: DateTime(2027, 2, 1),
        monthlySpare: 8000,
      );

      expect(plan.verdict, GoalVerdict.alreadyThere);
      expect(plan.remaining, 0);
      expect(plan.isReachable, isTrue);
    });

    test('nothing spare makes any goal unlikely', () {
      final plan = calcSavingsPlan(
        money: testMoney(),
        goalAmount: 100,
        byDate: DateTime(2027, 6, 1),
        monthlySpare: 0,
      );
      expect(plan.verdict, GoalVerdict.unlikely);
    });

    test('without a spare figure it falls back to this month', () {
      final money = testMoney(
        expenses: [testExpense(day: 2, amount: 1000)],
        recurring: [testBill(day: 20, amount: 4000)],
      );

      final plan = calcSavingsPlan(
        money: money,
        goalAmount: 1000,
        byDate: DateTime(2027, 6, 1),
      );

      // Budget 9000, spent 1000, bills 4000.
      expect(plan.monthlySpare, 4000);
    });
  });

  group('calcGoalComparison', () {
    test('ranks by when each is reached', () {
      final comparison = calcGoalComparison(
        money: testMoney(),
        monthlySpare: 8000,
        goals: [
          Goal(name: 'Phone', amount: 40000, byDate: DateTime(2027, 6, 12)),
          Goal(name: 'Headphones', amount: 6000, byDate: DateTime(2027, 2, 12)),
        ],
      );

      expect(comparison.soonest!.goal.name, 'Headphones');
      expect(comparison.standings.last.goal.name, 'Phone');
    });

    test('a goal without a date is reached by spending everything spare', () {
      final comparison = calcGoalComparison(
        money: testMoney(),
        monthlySpare: 5000,
        goals: [const Goal(name: 'Laptop', amount: 15000)],
      );

      final standing = comparison.soonest!;
      expect(standing.requiredPerMonth, 5000);
      // Three months of the whole spare pot, from the 12th of December.
      expect(standing.reachableOn, DateTime(2026, 12, 12).add(
        const Duration(days: 92),
      ));
    });

    test('says when the goals do not fit together', () {
      final comparison = calcGoalComparison(
        money: testMoney(),
        monthlySpare: 8000,
        goals: [
          Goal(name: 'Phone', amount: 40000, byDate: DateTime(2027, 3, 12)),
          Goal(name: 'Trip', amount: 30000, byDate: DateTime(2027, 3, 12)),
        ],
      );

      expect(comparison.allTogetherFit, isFalse);
      expect(comparison.combinedShortfall, greaterThan(0));
      expect(
        comparison.combinedPerMonth,
        comparison.standings.fold<double>(
          0,
          (sum, s) => sum + s.requiredPerMonth,
        ),
      );
    });

    test('says when they do fit together', () {
      final comparison = calcGoalComparison(
        money: testMoney(),
        monthlySpare: 20000,
        goals: [
          Goal(name: 'Phone', amount: 12000, byDate: DateTime(2027, 12, 12)),
          Goal(name: 'Trip', amount: 12000, byDate: DateTime(2027, 12, 12)),
        ],
      );

      expect(comparison.allTogetherFit, isTrue);
      expect(comparison.combinedShortfall, 0);
    });

    test('an unreachable goal sorts last rather than first', () {
      final comparison = calcGoalComparison(
        money: testMoney(),
        monthlySpare: 0,
        goals: [
          const Goal(name: 'Someday', amount: 50000),
          Goal(name: 'Soon', amount: 1000, byDate: DateTime(2027, 1, 12)),
        ],
      );

      expect(comparison.soonest!.goal.name, 'Soon');
      expect(comparison.standings.last.reachableOn, isNull);
    });

    test('no goals is an empty comparison, not a crash', () {
      final comparison = calcGoalComparison(
        money: testMoney(),
        goals: const [],
      );
      expect(comparison.standings, isEmpty);
      expect(comparison.soonest, isNull);
      expect(comparison.allTogetherFit, isTrue);
    });
  });
}
