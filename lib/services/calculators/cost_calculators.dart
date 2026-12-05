/// Cost arithmetic: what a repeating spend really comes to, and which of two
/// options is cheaper.
///
/// Pure functions, no clock, no database.
library;

import 'package:expense_tracker/models/monthly_money.dart';

/// How often something repeats.
enum SpendCycle { day, week, month, year }

/// The same cost expressed over the three periods people actually think in.
class AnnualisedCost {
  const AnnualisedCost({
    required this.amount,
    required this.cycle,
    required this.perWeek,
    required this.perMonth,
    required this.perYear,
  });

  /// The inputs.
  final double amount;
  final SpendCycle cycle;

  final double perWeek;
  final double perMonth;
  final double perYear;
}

/// A recurring amount, converted to weekly, monthly and yearly.
///
/// Weeks and months do not divide evenly, so everything goes through the
/// yearly figure: a week is a 52nd of the year, a month a 12th. That keeps
/// "four times a week" and "once a month" comparable without a fudge factor
/// appearing in two different places.
AnnualisedCost calcAnnualise(double amount, SpendCycle cycle) {
  final perYear = switch (cycle) {
    SpendCycle.day => amount * 365,
    SpendCycle.week => amount * 52,
    SpendCycle.month => amount * 12,
    SpendCycle.year => amount,
  };

  return AnnualisedCost(
    amount: amount,
    cycle: cycle,
    perWeek: perYear / 52,
    perMonth: perYear / 12,
    perYear: perYear,
  );
}

/// What a habit costs, and how much of the budget it takes.
class RepeatPurchaseCost {
  const RepeatPurchaseCost({
    required this.unitAmount,
    required this.times,
    required this.per,
    required this.budget,
    required this.cost,
  });

  /// The inputs.
  final double unitAmount;
  final double times;
  final SpendCycle per;
  final double budget;

  final AnnualisedCost cost;

  double get perWeek => cost.perWeek;
  double get perMonth => cost.perMonth;
  double get perYear => cost.perYear;

  /// Share of the monthly budget this habit takes, 0 to 1. Zero when no
  /// budget is set, rather than infinity.
  double get budgetShare => budget <= 0 ? 0 : perMonth / budget;
}

/// "Coffee three times a week" — what that comes to, and what share of the
/// month's plan it is.
RepeatPurchaseCost calcRepeatPurchaseCost({
  required MonthlyMoney money,
  required double unitAmount,
  required double times,
  required SpendCycle per,
}) {
  return RepeatPurchaseCost(
    unitAmount: unitAmount,
    times: times,
    per: per,
    budget: money.budget,
    cost: calcAnnualise(unitAmount * times, per),
  );
}

/// One of two things being compared: something paid once, plus a running
/// cost per use.
class CostOption {
  const CostOption({
    required this.name,
    this.upfront = 0,
    this.perUnit = 0,
  });

  final String name;
  final double upfront;
  final double perUnit;

  double totalAt(double usage) => upfront + perUnit * usage;
}

/// Which option is cheaper at the usage asked about, and where they cross.
class BreakEven {
  const BreakEven({
    required this.optionA,
    required this.optionB,
    required this.usage,
    required this.crossoverUsage,
  });

  /// The inputs.
  final CostOption optionA;
  final CostOption optionB;
  final double usage;

  /// Usage at which the two cost the same.
  ///
  /// Null when they never cross: same running cost, so whichever starts
  /// cheaper stays cheaper for good.
  final double? crossoverUsage;

  double get totalA => optionA.totalAt(usage);
  double get totalB => optionB.totalAt(usage);

  /// The cheaper option at [usage], or null when they cost the same.
  CostOption? get cheaper {
    if (totalA == totalB) return null;
    return totalA < totalB ? optionA : optionB;
  }

  double get difference => (totalA - totalB).abs();

  /// Whether the crossover is still ahead at the usage asked about.
  bool get crossoverAhead {
    final crossover = crossoverUsage;
    return crossover != null && crossover > usage;
  }
}

/// Compares two options at a usage level, and says where they break even.
BreakEven calcBreakEven({
  required CostOption optionA,
  required CostOption optionB,
  required double usage,
}) {
  final slope = optionB.perUnit - optionA.perUnit;
  double? crossover;
  if (slope != 0) {
    final at = (optionA.upfront - optionB.upfront) / slope;
    // A crossover at negative usage is arithmetic, not advice.
    if (at >= 0) crossover = at;
  }

  return BreakEven(
    optionA: optionA,
    optionB: optionB,
    usage: usage,
    crossoverUsage: crossover,
  );
}
