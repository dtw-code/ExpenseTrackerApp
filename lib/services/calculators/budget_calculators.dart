/// Budget-side arithmetic: what is left, what fits, what a change would do.
///
/// Every function here is pure. Nothing reads the database, nothing calls
/// `DateTime.now()` — the clock arrives inside [MonthlyMoney.asOf] or as an
/// argument — so the same inputs always give the same answer, and a test can
/// sit on any date it likes.
///
/// Loans are not an input to any of these, in either direction. Money lent
/// out and money repaid belong to the other book; see `calcSettlement`.
library;

import 'package:expense_tracker/models/monthly_money.dart';
import 'package:expense_tracker/models/recurring_expense.dart';


/// What `calcSafeToSpend` was asked about.
enum SafeToSpendScope { overall, group }

/// A per-day allowance for the rest of the month, with its working shown.
class SafeToSpend {
  const SafeToSpend({
    required this.scope,
    required this.label,
    required this.budget,
    required this.spent,
    required this.committedOut,
    required this.daysRemaining,
    this.groupId,
  });

  final SafeToSpendScope scope;
  final String? groupId;

  /// What this figure is about: "Overall" or the subcategory's name.
  final String label;

  // The inputs, kept so an answer can show its arithmetic.
  final double budget;
  final double spent;
  final double committedOut;
  final int daysRemaining;

  /// Budget left once what has been spent and what is still owed are taken
  /// off. Negative when the month is already over-committed.
  double get available => budget - spent - committedOut;

  /// What can be spent each remaining day and still stay inside the plan.
  ///
  /// Zero rather than negative when there is nothing left: "minus Rs 40 a
  /// day" is not an instruction anyone can follow. [shortfall] carries the
  /// bad news instead.
  double get perDay {
    if (daysRemaining <= 0 || available <= 0) return 0;
    return available / daysRemaining;
  }

  bool get isOverCommitted => available < 0;

  /// How far past the plan this month already is, or zero.
  double get shortfall => available < 0 ? -available : 0;
}

/// How much can be spent per day for the rest of the month.
///
/// Income is deliberately not part of this: it answers "what keeps me inside
/// the plan I set", and money arriving does not raise the plan.
///
/// With a [groupId], obligations are left out of the sum, because recurring
/// bills are not filed under a subcategory — there is no honest way to
/// charge the rent to Essentials. The overall figure is the one that
/// accounts for them.
SafeToSpend calcSafeToSpend(MonthlyMoney money, {String? groupId}) {
  if (groupId == null) {
    return SafeToSpend(
      scope: SafeToSpendScope.overall,
      label: 'Overall',
      budget: money.budget,
      spent: money.spent,
      committedOut: money.committedOut,
      daysRemaining: money.daysRemaining,
    );
  }

  final group = money.catalog.group(groupId);
  return SafeToSpend(
    scope: SafeToSpendScope.group,
    groupId: groupId,
    label: group?.name ?? 'Subcategory',
    budget: money.budgetByGroup[groupId] ?? 0,
    spent: money.spentByGroup[groupId] ?? 0,
    committedOut: 0,
    daysRemaining: money.daysRemaining,
  );
}

/// Whether one purchase fits, and from when if it does not fit yet.
class Affordability {
  const Affordability({
    required this.amount,
    required this.when,
    required this.budgetRemaining,
    required this.obligations,
    required this.incomeCountedByThen,
    required this.safeFromDate,
  });

  /// The inputs.
  final double amount;
  final DateTime when;
  final double budgetRemaining;

  /// Everything still owed this month, set aside whatever the purchase date
  /// — a bill due on the 28th still has to be paid if the money goes today.
  final double obligations;

  /// Recurring income expected to have arrived by [when]. Income later in
  /// the month is not counted, because it is not there yet on the day of the
  /// purchase.
  final double incomeCountedByThen;

  /// The first date this purchase works, when it does not work on [when].
  /// Null when it already works, or when no later date in the month helps.
  final DateTime? safeFromDate;

  double get available => budgetRemaining - obligations + incomeCountedByThen;

  bool get fits => available >= amount;

  /// How much is missing, or zero when it fits.
  double get shortfall => fits ? 0 : amount - available;

  /// What would be left over, or zero when it does not fit.
  double get slack => fits ? available - amount : 0;

  /// Always true: this is the cash view, and an answer built on it has to
  /// say so. Constant rather than conditional, so the same question never
  /// quietly changes character.
  bool get mustDisclose => true;

  String get disclosure {
    return [
      'Measured against your budget, not a bank balance.',
      if (obligations > 0)
        'Rs ${obligations.toStringAsFixed(0)} of bills still due this month '
            'is set aside.',
      if (incomeCountedByThen > 0)
        'Rs ${incomeCountedByThen.toStringAsFixed(0)} of expected income is '
            'counted.'
      else
        'No expected income was counted.',
    ].join(' ');
  }
}

/// Can this amount be spent, on [when] or today?
///
/// The rule is conservative on both sides: every bill still due this month
/// is set aside regardless of the purchase date, and income counts only once
/// it has arrived by that date.
///
/// When the answer is no, [Affordability.safeFromDate] gives the first date
/// in the month that does work — "not today, but from the 28th" is far more
/// use than a flat no. Money other people owe the user is not consulted, in
/// either direction.
Affordability calcAffordability(
  MonthlyMoney money,
  double amount, {
  DateTime? when,
}) {
  final asOfDay = RecurringExpense.dayOf(money.asOf);
  final target = when == null ? asOfDay : RecurringExpense.dayOf(when);

  double incomeBy(DateTime date) {
    var total = 0.0;
    for (final entry in money.expectedInflows) {
      if (!RecurringExpense.dayOf(entry.dueDate).isAfter(date)) {
        total += entry.amount;
      }
    }
    return total;
  }

  double availableOn(DateTime date) =>
      money.budgetRemaining - money.committedOut + incomeBy(date);

  DateTime? safeFrom;
  if (availableOn(target) < amount) {
    // Only an incoming payment can change the answer, so the candidate
    // dates are exactly the dates money arrives.
    final dates =
        money.expectedInflows
            .map((entry) => RecurringExpense.dayOf(entry.dueDate))
            .where((date) => date.isAfter(target))
            .toList()
          ..sort();
    for (final date in dates) {
      if (availableOn(date) >= amount) {
        safeFrom = date;
        break;
      }
    }
  }

  return Affordability(
    amount: amount,
    when: target,
    budgetRemaining: money.budgetRemaining,
    obligations: money.committedOut,
    incomeCountedByThen: incomeBy(target),
    safeFromDate: safeFrom,
  );
}

/// One proposed budget change: a subcategory or a tag, to a rupee figure or
/// by a percentage.
class WhatIfChange {
  const WhatIfChange.group(this.id, {this.absolute, this.percent})
    : isGroup = true;

  const WhatIfChange.tag(this.id, {this.absolute, this.percent})
    : isGroup = false;

  final String id;
  final bool isGroup;

  /// The new monthly figure in rupees.
  final double? absolute;

  /// A relative move instead: -20 means a fifth less.
  final double? percent;

  double applyTo(double current) {
    final target = absolute;
    if (target != null) return target < 0 ? 0 : target;
    final move = percent;
    if (move != null) {
      final next = current * (1 + move / 100);
      return next < 0 ? 0 : next;
    }
    return current;
  }
}

/// One line of a what-if: what this budget was, and what it would become.
class WhatIfLine {
  const WhatIfLine({
    required this.id,
    required this.name,
    required this.isGroup,
    required this.before,
    required this.after,
  });

  final String id;
  final String name;
  final bool isGroup;
  final double before;
  final double after;

  double get delta => after - before;
}

/// The rebuilt figures, and what the change costs or saves.
class WhatIf {
  const WhatIf({
    required this.lines,
    required this.monthlyBefore,
    required this.monthlyAfter,
  });

  final List<WhatIfLine> lines;
  final double monthlyBefore;
  final double monthlyAfter;

  double get monthlyDelta => monthlyAfter - monthlyBefore;

  double get annualDelta => monthlyDelta * 12;
}

/// What the monthly budget would look like after [changes].
///
/// Writes nothing. A tag change moves its own group's budget with it — if
/// Groceries goes from Rs 3,000 to Rs 2,000, Essentials drops by Rs 1,000
/// rather than quietly handing the difference to the other tags.
WhatIf calcWhatIf(MonthlyMoney money, List<WhatIfChange> changes) {
  final catalog = money.catalog;
  final groupBudgets = <String, double>{
    for (final group in catalog.groups) group.groupId: group.budget,
  };
  final tagTargets = <String, double>{
    for (final tag in catalog.tags) tag.tagId: catalog.targetForTag(tag.tagId),
  };

  final lines = <WhatIfLine>[];

  for (final change in changes) {
    if (change.isGroup) {
      final group = catalog.group(change.id);
      if (group == null) continue;
      final before = groupBudgets[change.id] ?? 0;
      final after = change.applyTo(before);
      groupBudgets[change.id] = after;
      lines.add(
        WhatIfLine(
          id: change.id,
          name: group.name,
          isGroup: true,
          before: before,
          after: after,
        ),
      );
      continue;
    }

    final tag = catalog.tag(change.id);
    if (tag == null) continue;
    final before = tagTargets[change.id] ?? 0;
    final after = change.applyTo(before);
    tagTargets[change.id] = after;

    final owner = tag.groupId;
    groupBudgets[owner] = (groupBudgets[owner] ?? 0) + (after - before);

    lines.add(
      WhatIfLine(
        id: change.id,
        name: tag.name,
        isGroup: false,
        before: before,
        after: after,
      ),
    );
  }

  return WhatIf(
    lines: lines,
    monthlyBefore: catalog.totalGroupBudget,
    monthlyAfter: groupBudgets.values.fold<double>(0, (sum, v) => sum + v),
  );
}
