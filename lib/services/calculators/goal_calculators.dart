/// Saving towards something: what it takes per day, week and month, whether
/// that is realistic, and what happens when several goals compete.
///
/// Pure functions. The clock is always an argument, never `DateTime.now()`.
library;

import 'package:expense_tracker/models/monthly_money.dart';
import 'package:expense_tracker/models/recurring_expense.dart';

/// How a required saving rate compares with the room available.
enum GoalVerdict {
  /// Comfortably inside what is spare.
  comfortable,

  /// Possible, but it takes most of what is spare.
  tight,

  /// More than is spare each month.
  unlikely,

  /// The date is today or already past, so there is nothing to plan.
  dateNotAhead,

  /// Already saved enough.
  alreadyThere,
}

/// What reaching a goal by a date would take.
class SavingsPlan {
  const SavingsPlan({
    required this.goalAmount,
    required this.alreadySaved,
    required this.byDate,
    required this.from,
    required this.monthlySpare,
    required this.daysAvailable,
    required this.verdict,
  });

  /// The inputs.
  final double goalAmount;
  final double alreadySaved;
  final DateTime byDate;
  final DateTime from;

  /// What the month has going spare, the figure the verdict is measured
  /// against.
  final double monthlySpare;

  final int daysAvailable;
  final GoalVerdict verdict;

  /// What is left to find.
  double get remaining {
    final left = goalAmount - alreadySaved;
    return left < 0 ? 0 : left;
  }

  double get perDay => daysAvailable <= 0 ? 0 : remaining / daysAvailable;

  double get perWeek => perDay * 7;

  double get perMonth => perDay * 365 / 12;

  bool get isReachable =>
      verdict == GoalVerdict.comfortable ||
      verdict == GoalVerdict.tight ||
      verdict == GoalVerdict.alreadyThere;
}

/// What it takes to have [goalAmount] by [byDate].
///
/// [monthlySpare] is the room the plan has to come out of. Default: what
/// this month has left after spending and bills, which is the best the app
/// can do until several months of history are summarised — a single month
/// is a thin basis for a verdict, and the figure is returned so an answer
/// can say what it was measured against.
SavingsPlan calcSavingsPlan({
  required MonthlyMoney money,
  required double goalAmount,
  required DateTime byDate,
  double alreadySaved = 0,
  double? monthlySpare,
  DateTime? from,
}) {
  final start = RecurringExpense.dayOf(from ?? money.asOf);
  final target = RecurringExpense.dayOf(byDate);
  final days = target.difference(start).inDays;
  final spare = monthlySpare ?? (money.budgetRemaining - money.committedOut);
  final remaining = goalAmount - alreadySaved;

  final verdict = _verdictFor(
    remaining: remaining,
    days: days,
    spare: spare,
  );

  return SavingsPlan(
    goalAmount: goalAmount,
    alreadySaved: alreadySaved,
    byDate: target,
    from: start,
    monthlySpare: spare,
    daysAvailable: days < 0 ? 0 : days,
    verdict: verdict,
  );
}

GoalVerdict _verdictFor({
  required double remaining,
  required int days,
  required double spare,
}) {
  if (remaining <= 0) return GoalVerdict.alreadyThere;
  if (days <= 0) return GoalVerdict.dateNotAhead;

  final perMonth = remaining / days * 365 / 12;
  if (spare <= 0) return GoalVerdict.unlikely;
  if (perMonth <= spare / 2) return GoalVerdict.comfortable;
  if (perMonth <= spare) return GoalVerdict.tight;
  return GoalVerdict.unlikely;
}

/// One thing being saved for.
class Goal {
  const Goal({
    required this.name,
    required this.amount,
    this.alreadySaved = 0,
    this.byDate,
  });

  final String name;
  final double amount;
  final double alreadySaved;

  /// Optional. Without one, the goal is ranked by how long it would take
  /// using everything that is spare.
  final DateTime? byDate;

  double get remaining {
    final left = amount - alreadySaved;
    return left < 0 ? 0 : left;
  }
}

/// One goal's position in the comparison.
class GoalStanding {
  const GoalStanding({
    required this.goal,
    required this.requiredPerMonth,
    required this.reachableOn,
  });

  final Goal goal;

  /// What this goal alone needs each month.
  final double requiredPerMonth;

  /// When it would be reached: its own date when it has one, otherwise the
  /// date everything spare would get there. Null when it never would.
  final DateTime? reachableOn;
}

/// Several goals weighed against one pot of spare money.
class GoalComparison {
  const GoalComparison({
    required this.standings,
    required this.monthlySpare,
    required this.from,
  });

  /// Ordered by how soon each is reached, soonest first; goals that are out
  /// of reach come last.
  final List<GoalStanding> standings;

  /// The inputs.
  final double monthlySpare;
  final DateTime from;

  GoalStanding? get soonest => standings.isEmpty ? null : standings.first;

  /// What all of them together would need each month.
  double get combinedPerMonth =>
      standings.fold<double>(0, (sum, s) => sum + s.requiredPerMonth);

  /// Whether every goal can be pursued at once out of [monthlySpare].
  bool get allTogetherFit => combinedPerMonth <= monthlySpare;

  /// What pursuing them all would cost beyond the spare room, or zero.
  double get combinedShortfall {
    final over = combinedPerMonth - monthlySpare;
    return over < 0 ? 0 : over;
  }
}

/// Which goal arrives first, and what chasing all of them would take.
///
/// A goal with a date is measured against that date. A goal without one is
/// measured as though all the spare money went to it, which is why the
/// combined figure matters: each goal's own date assumes it has the pot to
/// itself.
GoalComparison calcGoalComparison({
  required MonthlyMoney money,
  required List<Goal> goals,
  double? monthlySpare,
  DateTime? from,
}) {
  final start = RecurringExpense.dayOf(from ?? money.asOf);
  final spare = monthlySpare ?? (money.budgetRemaining - money.committedOut);

  final standings = <GoalStanding>[];
  for (final goal in goals) {
    final byDate = goal.byDate;

    if (byDate != null) {
      final plan = calcSavingsPlan(
        money: money,
        goalAmount: goal.amount,
        alreadySaved: goal.alreadySaved,
        byDate: byDate,
        monthlySpare: spare,
        from: start,
      );
      standings.add(
        GoalStanding(
          goal: goal,
          requiredPerMonth: plan.perMonth,
          reachableOn: RecurringExpense.dayOf(byDate),
        ),
      );
      continue;
    }

    if (goal.remaining <= 0) {
      standings.add(
        GoalStanding(goal: goal, requiredPerMonth: 0, reachableOn: start),
      );
      continue;
    }

    if (spare <= 0) {
      standings.add(
        GoalStanding(
          goal: goal,
          requiredPerMonth: goal.remaining,
          reachableOn: null,
        ),
      );
      continue;
    }

    final months = goal.remaining / spare;
    standings.add(
      GoalStanding(
        goal: goal,
        requiredPerMonth: spare,
        reachableOn: start.add(Duration(days: (months * 365 / 12).ceil())),
      ),
    );
  }

  standings.sort((a, b) {
    final left = a.reachableOn;
    final right = b.reachableOn;
    if (left == null && right == null) return 0;
    if (left == null) return 1;
    if (right == null) return -1;
    return left.compareTo(right);
  });

  return GoalComparison(
    standings: standings,
    monthlySpare: spare,
    from: start,
  );
}
