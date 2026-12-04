import 'package:expense_tracker/models/expense_group.dart';
import 'package:expense_tracker/models/recurring_expense.dart';

/// Everything known about one month's money, in one immutable value.
///
/// Two rules are built into this type rather than left to whoever writes a
/// prompt or a widget:
///
/// 1. **Budget is the yardstick.** Monitoring — the dashboard, charts,
///    targets, "am I overspending" — reads [budget] and [spent] and nothing
///    else. Income never raises the budget.
/// 2. **Cash is only for feasibility.** "Can I afford X", "when can I buy Y"
///    may look at [expectedIn] and [committedOut], and whenever they do, the
///    answer has to say so.
///
/// The two are not reachable from the same accessor: [forMonitoring] and
/// [forFeasibility] hand out different views, so a caller cannot pick up a
/// cash figure while meaning to report a budget one.
class MonthlyMoney {
  const MonthlyMoney({
    required this.month,
    required this.asOf,
    required this.catalog,
    required this.budget,
    required this.budgetByGroup,
    required this.budgetByTag,
    required this.spent,
    required this.spentByGroup,
    required this.spentByTag,
    required this.committedOut,
    required this.expectedIn,
    required this.obligations,
    required this.expectedInflows,
  });

  /// First day of the month this snapshot describes.
  final DateTime month;

  /// The moment the snapshot was taken. Everything "still due" or "still
  /// expected" is relative to this, not to `DateTime.now()`, so a snapshot is
  /// reproducible.
  final DateTime asOf;

  /// Groups, tags and the overall budget as they stand. Carried along so a
  /// caller can label a figure without a second read.
  final TagCatalog catalog;

  /// The user's declared overall monthly budget (`app_settings`).
  ///
  /// **Authoritative for all monitoring.** Note this is the overall figure,
  /// which the per-group budgets need not add up to; [budgetAllocated] is
  /// their sum.
  final double budget;

  /// Monthly budget per group, keyed by `group_id`.
  final Map<String, double> budgetByGroup;

  /// Derived rupee target per tag: its share of its group's budget.
  final Map<String, double> budgetByTag;

  /// Actual expenses recorded in this month.
  final double spent;
  final Map<String, double> spentByGroup;
  final Map<String, double> spentByTag;

  /// Recurring **bills** still unpaid and due on or before the end of this
  /// month, including any left over from an earlier month.
  final double committedOut;

  /// Recurring **income** still expected within this month.
  ///
  /// Never includes loan repayments: money owed to the user is disclosed by
  /// the caller, never counted here.
  final double expectedIn;

  /// The entries behind [committedOut], for an answer that has to name them.
  final List<RecurringExpense> obligations;

  /// The entries behind [expectedIn].
  final List<RecurringExpense> expectedInflows;

  /// Sum of the per-group budgets. Differs from [budget] when the user has
  /// not finished allocating.
  double get budgetAllocated => catalog.totalGroupBudget;

  /// What is left of the plan. Negative means over budget.
  double get budgetRemaining => budget - spent;

  /// Spendable money, obligations taken off and expected income added on.
  ///
  /// The app records no account balance, so the budget envelope is the only
  /// anchor available: this is what remains of the month's plan once the
  /// bills still due are set aside and the income still expected is counted.
  /// It is a feasibility ceiling, not a bank balance, and it is deliberately
  /// conservative — every certain outflow is in, uncertain inflows are not.
  double get cashRemaining => budgetRemaining - committedOut + expectedIn;

  bool get isOverBudget => spent > budget;

  /// Whole days left in the month, counting today.
  int get daysRemaining {
    final lastDay = DateTime(month.year, month.month + 1, 0);
    final today = DateTime(asOf.year, asOf.month, asOf.day);
    if (today.isAfter(lastDay)) return 0;
    if (today.isBefore(month)) return lastDay.day;
    return lastDay.day - today.day + 1;
  }

  /// Budget figures only. Nothing here moves when income is recorded.
  MonitoringView forMonitoring() {
    return MonitoringView._(
      month: month,
      budget: budget,
      spent: spent,
      groups: [
        for (final group in catalog.groups)
          GroupMonitoring._(
            group: group,
            budget: budgetByGroup[group.groupId] ?? 0,
            spent: spentByGroup[group.groupId] ?? 0,
            tags: [
              for (final tag in catalog.tagsIn(group.groupId))
                TagMonitoring._(
                  tag: tag,
                  budget: budgetByTag[tag.tagId] ?? 0,
                  spent: spentByTag[tag.tagId] ?? 0,
                ),
            ],
          ),
      ],
    );
  }

  /// The cash view, for "can I afford it" questions only.
  ///
  /// Carries [FeasibilityView.mustDisclose], which the UI and the agent are
  /// required to surface: an answer built on this view has to say that it
  /// counted expected income.
  FeasibilityView forFeasibility() {
    return FeasibilityView._(
      month: month,
      asOf: asOf,
      budgetRemaining: budgetRemaining,
      committedOut: committedOut,
      expectedIn: expectedIn,
      cashRemaining: cashRemaining,
      daysRemaining: daysRemaining,
      obligations: obligations,
      expectedInflows: expectedInflows,
    );
  }
}

/// Budget-versus-spend for the month. No income, no obligations, no cash.
class MonitoringView {
  const MonitoringView._({
    required this.month,
    required this.budget,
    required this.spent,
    required this.groups,
  });

  final DateTime month;
  final double budget;
  final double spent;
  final List<GroupMonitoring> groups;

  double get remaining => budget - spent;

  /// Share of the budget used, 0 when no budget is set.
  double get usedFraction => budget <= 0 ? 0 : spent / budget;

  bool get isOverBudget => spent > budget;
}

class GroupMonitoring {
  const GroupMonitoring._({
    required this.group,
    required this.budget,
    required this.spent,
    required this.tags,
  });

  final ExpenseGroup group;
  final double budget;
  final double spent;
  final List<TagMonitoring> tags;

  String get name => group.name;
  double get remaining => budget - spent;
  bool get isOverBudget => spent > budget;
}

class TagMonitoring {
  const TagMonitoring._({
    required this.tag,
    required this.budget,
    required this.spent,
  });

  final ExpenseTag tag;
  final double budget;
  final double spent;

  String get name => tag.name;
  double get remaining => budget - spent;
  bool get isOverBudget => spent > budget;
}

/// The cash view. Everything here is for feasibility questions, and every
/// answer built on it has to say that it used income.
class FeasibilityView {
  const FeasibilityView._({
    required this.month,
    required this.asOf,
    required this.budgetRemaining,
    required this.committedOut,
    required this.expectedIn,
    required this.cashRemaining,
    required this.daysRemaining,
    required this.obligations,
    required this.expectedInflows,
  });

  final DateTime month;
  final DateTime asOf;
  final double budgetRemaining;
  final double committedOut;
  final double expectedIn;
  final double cashRemaining;
  final int daysRemaining;
  final List<RecurringExpense> obligations;
  final List<RecurringExpense> expectedInflows;

  /// Always true. It is a constant rather than a condition on purpose: the
  /// same question must get the same answer every time, so income is never
  /// consulted quietly, not even when there is none to count.
  bool get mustDisclose => true;

  /// Whether any income was actually added in.
  bool get countedIncome => expectedIn > 0;

  /// One sentence the caller is expected to pass through to the user.
  String get disclosure {
    final parts = <String>[
      'This is a cash estimate against your budget, not a bank balance.',
      if (committedOut > 0)
        'Rs ${_money(committedOut)} of bills still due this month is set '
            'aside.',
      if (countedIncome)
        'Rs ${_money(expectedIn)} of expected income is counted.'
      else
        'No expected income was counted.',
      'Money people owe you is never counted here.',
    ];
    return parts.join(' ');
  }

  static String _money(double value) => value.toStringAsFixed(0);
}
