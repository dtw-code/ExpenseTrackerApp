import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/services/calculators/cost_calculators.dart';

import '../../support/money_fixture.dart';

void main() {
  group('calcAnnualise', () {
    test('a monthly amount', () {
      final cost = calcAnnualise(500, SpendCycle.month);
      expect(cost.perYear, 6000);
      expect(cost.perMonth, 500);
      expect(cost.perWeek, closeTo(115.38, 0.01));
    });

    test('a weekly amount', () {
      final cost = calcAnnualise(100, SpendCycle.week);
      expect(cost.perYear, 5200);
      expect(cost.perMonth, closeTo(433.33, 0.01));
      expect(cost.perWeek, 100);
    });

    test('a daily amount', () {
      final cost = calcAnnualise(30, SpendCycle.day);
      expect(cost.perYear, 10950);
      expect(cost.perMonth, closeTo(912.5, 0.01));
    });

    test('a yearly amount is left alone', () {
      final cost = calcAnnualise(1200, SpendCycle.year);
      expect(cost.perYear, 1200);
      expect(cost.perMonth, 100);
    });

    test('weekly and monthly views of the same habit agree on the year', () {
      expect(
        calcAnnualise(100, SpendCycle.week).perYear,
        calcAnnualise(calcAnnualise(100, SpendCycle.week).perMonth,
                SpendCycle.month)
            .perYear,
      );
    });
  });

  group('calcRepeatPurchaseCost', () {
    test('coffee three times a week', () {
      final cost = calcRepeatPurchaseCost(
        money: testMoney(),
        unitAmount: 120,
        times: 3,
        per: SpendCycle.week,
      );

      expect(cost.perWeek, 360);
      expect(cost.perYear, 18720);
      expect(cost.perMonth, closeTo(1560, 0.01));
      // 1560 of a 9000 budget.
      expect(cost.budgetShare, closeTo(0.173, 0.001));
    });

    test('with no budget set the share is zero, not infinity', () {
      final cost = calcRepeatPurchaseCost(
        money: testMoney(monthlyBudget: 0),
        unitAmount: 120,
        times: 3,
        per: SpendCycle.week,
      );

      expect(cost.perMonth, greaterThan(0));
      expect(cost.budgetShare, 0);
    });

    test('the inputs come back with the answer', () {
      final cost = calcRepeatPurchaseCost(
        money: testMoney(),
        unitAmount: 120,
        times: 3,
        per: SpendCycle.week,
      );

      expect(cost.unitAmount, 120);
      expect(cost.times, 3);
      expect(cost.per, SpendCycle.week);
      expect(cost.budget, 9000);
    });
  });

  group('calcBreakEven', () {
    const pass = CostOption(name: 'Monthly pass', upfront: 1200);
    const perRide = CostOption(name: 'Per ride', perUnit: 30);

    test('names the cheaper option at the usage asked about', () {
      final low = calcBreakEven(optionA: pass, optionB: perRide, usage: 20);
      expect(low.totalA, 1200);
      expect(low.totalB, 600);
      expect(low.cheaper!.name, 'Per ride');
      expect(low.difference, 600);

      final high = calcBreakEven(optionA: pass, optionB: perRide, usage: 60);
      expect(high.cheaper!.name, 'Monthly pass');
    });

    test('finds where they cross', () {
      final result = calcBreakEven(
        optionA: pass,
        optionB: perRide,
        usage: 20,
      );
      expect(result.crossoverUsage, 40);
      expect(result.crossoverAhead, isTrue);
    });

    test('a tie is a tie, not a winner', () {
      final result = calcBreakEven(
        optionA: pass,
        optionB: perRide,
        usage: 40,
      );
      expect(result.totalA, result.totalB);
      expect(result.cheaper, isNull);
      expect(result.difference, 0);
      expect(result.crossoverAhead, isFalse);
    });

    test('equal running costs never cross', () {
      final result = calcBreakEven(
        optionA: const CostOption(name: 'A', upfront: 100, perUnit: 10),
        optionB: const CostOption(name: 'B', upfront: 200, perUnit: 10),
        usage: 5,
      );
      expect(result.crossoverUsage, isNull);
      expect(result.cheaper!.name, 'A');
    });

    test('a crossover already behind is not reported as ahead', () {
      final result = calcBreakEven(
        optionA: pass,
        optionB: perRide,
        usage: 100,
      );
      expect(result.crossoverUsage, 40);
      expect(result.crossoverAhead, isFalse);
    });
  });
}
