/// Deciding what the app says first, as a pure function.
///
/// [planNudges] takes the clock, the switches and figures somebody else
/// read, and returns what should be scheduled. No database, no plugin, no
/// `DateTime.now()` — so a week of behaviour is seven calls in a test, and
/// the one thing that must never be wrong (what the notification claims
/// about someone's money) is checked without a device.
///
/// Every line comes from the calculators. No model is called: a
/// notification has to cost nothing, work with no connection, and be
/// incapable of inventing a figure while the phone is locked.
library;

import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/models/monthly_money.dart';
import 'package:expense_tracker/models/recurring_expense.dart';
import 'package:expense_tracker/services/action_log.dart' show rupees;
import 'package:expense_tracker/services/calculators/budget_calculators.dart';
import 'package:expense_tracker/services/nudges/nudge.dart';

/// Everything the planner is allowed to know.
class NudgeData {
  const NudgeData({
    required this.money,
    this.openLends = const [],
    this.unreviewedImports = 0,
    this.thisWeekByGroup = const {},
    this.lastWeekByGroup = const {},
  });

  final MonthlyMoney money;

  /// Money lent out and not yet back.
  final List<Loan> openLends;

  /// Auto-imported expenses still on the fallback tag.
  final int unreviewedImports;

  /// Spend per subcategory name, this week and the one before it.
  final Map<String, double> thisWeekByGroup;
  final Map<String, double> lastWeekByGroup;
}

/// When each kind fires, in local time.
const _digestHour = 8;
const _eveningHour = 19;
const _importsHour = 18;
const _monthEndHour = 20;

/// A subcategory counts as breaching when it has gone past its budget, or
/// when the month would end past it at the pace it is going.
const _paceWarningFrom = 0.15;

List<Nudge> planNudges({
  required DateTime now,
  required Set<NudgeKind> enabled,
  required NudgeData data,
}) {
  final nudges = <Nudge>[];

  void add(NudgeKind kind, Nudge? Function() compose) {
    if (!enabled.contains(kind)) return;
    final nudge = compose();
    if (nudge != null && nudge.when.isAfter(now)) nudges.add(nudge);
  }

  add(NudgeKind.morningDigest, () => _morningDigest(now, data));
  add(NudgeKind.weeklyReview, () => _weeklyReview(now, data));
  add(NudgeKind.loanDue, () => _loanDue(now, data));
  add(NudgeKind.budgetBreach, () => _budgetBreach(now, data));
  add(NudgeKind.importsWaiting, () => _importsWaiting(now, data));
  add(NudgeKind.monthEnd, () => _monthEnd(now, data));

  return nudges;
}

/// Composes one kind as it would read right now, for the "send now" button
/// in settings. Returns null when there is nothing worth saying.
Nudge? composeNow({
  required NudgeKind kind,
  required DateTime now,
  required NudgeData data,
}) {
  final composed = switch (kind) {
    NudgeKind.morningDigest => _morningDigest(now, data),
    NudgeKind.weeklyReview => _weeklyReview(now, data),
    NudgeKind.loanDue => _loanDue(now, data),
    NudgeKind.budgetBreach => _budgetBreach(now, data),
    NudgeKind.importsWaiting => _importsWaiting(now, data),
    NudgeKind.monthEnd => _monthEnd(now, data),
  };
  if (composed == null) return null;
  return Nudge(
    kind: composed.kind,
    title: composed.title,
    body: composed.body,
    when: now,
  );
}

// ---------------------------------------------------------------- kinds

Nudge? _morningDigest(DateTime now, NudgeData data) {
  final safe = calcSafeToSpend(data.money);
  final due = _dueOn(data.money.obligations, _nextAt(now, _digestHour));

  final String body;
  if (safe.isOverCommitted) {
    body =
        'This month is ${rupees(safe.shortfall)} past the plan already. '
        'Nothing is safe to spend without going further over.';
  } else {
    body =
        '${rupees(safe.available)} left for ${safe.daysRemaining} days — '
        'about ${rupees(safe.perDay)} a day.';
  }

  final bills = due.isEmpty
      ? ''
      : due.length == 1
      ? ' ${due.single.name} is due today.'
      : ' ${due.length} bills are due today.';

  return Nudge(
    kind: NudgeKind.morningDigest,
    title: 'Today',
    body: '$body$bills',
    when: _nextAt(now, _digestHour),
  );
}

Nudge? _weeklyReview(DateTime now, NudgeData data) {
  final when = _nextWeekday(now, DateTime.sunday, _eveningHour);

  final total = data.thisWeekByGroup.values.fold<double>(0, (a, b) => a + b);
  if (total <= 0) return null;

  // The one group that moved most against the week before: a review with
  // one thing in it is a review somebody acts on.
  String? worst;
  var worstRise = 0.0;
  for (final entry in data.thisWeekByGroup.entries) {
    final rise = entry.value - (data.lastWeekByGroup[entry.key] ?? 0);
    if (rise > worstRise) {
      worstRise = rise;
      worst = entry.key;
    }
  }

  final suggestion = worst == null
      ? 'Nothing rose against last week.'
      : '$worst is ${rupees(worstRise)} above last week — the easiest one '
            'to pull back.';

  return Nudge(
    kind: NudgeKind.weeklyReview,
    title: 'Your week: ${rupees(total)}',
    body: suggestion,
    when: when,
  );
}

Nudge? _loanDue(DateTime now, NudgeData data) {
  final today = DateTime(now.year, now.month, now.day);
  final overdue = [
    for (final loan in data.openLends)
      if (loan.isPending &&
          loan.type == LoanType.lend &&
          DateTime(
            loan.dueDate.year,
            loan.dueDate.month,
            loan.dueDate.day,
          ).isBefore(today))
        loan,
  ]..sort((a, b) => a.dueDate.compareTo(b.dueDate));

  if (overdue.isEmpty) return null;

  final body = overdue.length == 1
      ? 'Did ${overdue.single.personName} pay you back? '
            '${rupees(overdue.single.amount)} was due on '
            '${overdue.single.formattedDueDate}.'
      : '${overdue.length} loans are past their date, '
            '${rupees(overdue.fold<double>(0, (sum, l) => sum + l.amount))} '
            'in all.';

  return Nudge(
    kind: NudgeKind.loanDue,
    title: 'Money still out',
    body: body,
    when: _nextAt(now, _eveningHour),
  );
}

Nudge? _budgetBreach(DateTime now, NudgeData data) {
  final money = data.money;
  final view = money.forMonitoring();
  final elapsed = _fractionElapsed(money);

  ({String name, double over, bool already})? worst;
  for (final group in view.groups) {
    if (group.budget <= 0) continue;

    final over = group.spent - group.budget;
    if (over > 0) {
      if (worst == null || over > worst.over) {
        worst = (name: group.group.name, over: over, already: true);
      }
      continue;
    }

    // On pace to pass it: spending faster than the month is passing, by
    // enough that it is not just noise.
    if (elapsed <= 0) continue;
    final projected = group.spent / elapsed;
    final overshoot = projected - group.budget;
    if (overshoot > 0 && overshoot / group.budget >= _paceWarningFrom) {
      if (worst == null || (!worst.already && overshoot > worst.over)) {
        worst = (name: group.group.name, over: overshoot, already: false);
      }
    }
  }

  if (worst == null) return null;

  return Nudge(
    kind: NudgeKind.budgetBreach,
    title: worst.already ? '${worst.name} is over' : '${worst.name} is ahead',
    body: worst.already
        ? '${rupees(worst.over)} past its budget this month.'
        : 'At this pace it finishes about ${rupees(worst.over)} over.',
    when: _nextAt(now, _monthEndHour),
  );
}

Nudge? _importsWaiting(DateTime now, NudgeData data) {
  if (data.unreviewedImports <= 0) return null;

  return Nudge(
    kind: NudgeKind.importsWaiting,
    title: 'Unfiled expenses',
    body: data.unreviewedImports == 1
        ? 'One imported expense is still waiting to be filed.'
        : '${data.unreviewedImports} imported expenses are still waiting '
              'to be filed.',
    when: _nextAt(now, _importsHour),
  );
}

Nudge? _monthEnd(DateTime now, NudgeData data) {
  final money = data.money;
  final lastDay = DateTime(money.month.year, money.month.month + 1, 0);
  final when = DateTime(
    lastDay.year,
    lastDay.month,
    lastDay.day,
    _monthEndHour,
  );

  final remaining = money.budgetRemaining;
  return Nudge(
    kind: NudgeKind.monthEnd,
    title: 'Month end',
    body: remaining >= 0
        ? '${rupees(money.spent)} spent, ${rupees(remaining)} under the plan.'
        : '${rupees(money.spent)} spent, ${rupees(-remaining)} over the plan.',
    when: when,
  );
}

// ----------------------------------------------------------------- bits

/// The next time today or tomorrow that the clock reads [hour].
DateTime _nextAt(DateTime now, int hour) {
  final today = DateTime(now.year, now.month, now.day, hour);
  if (today.isAfter(now)) return today;
  return today.add(const Duration(days: 1));
}

/// The next [weekday] at [hour], never today once the hour has passed.
DateTime _nextWeekday(DateTime now, int weekday, int hour) {
  var candidate = DateTime(now.year, now.month, now.day, hour);
  while (candidate.weekday != weekday || !candidate.isAfter(now)) {
    candidate = candidate.add(const Duration(days: 1));
  }
  return candidate;
}

List<RecurringExpense> _dueOn(List<RecurringExpense> entries, DateTime day) {
  return [
    for (final entry in entries)
      if (entry.isPending &&
          entry.dueDate.year == day.year &&
          entry.dueDate.month == day.month &&
          entry.dueDate.day == day.day)
        entry,
  ];
}

/// How much of the month has gone, as a fraction, never zero.
double _fractionElapsed(MonthlyMoney money) {
  final daysInMonth = DateTime(money.month.year, money.month.month + 1, 0).day;
  final elapsed = daysInMonth - money.daysRemaining + 1;
  if (daysInMonth <= 0) return 0;
  return (elapsed / daysInMonth).clamp(0.01, 1);
}
