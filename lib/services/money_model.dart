import 'package:expense_tracker/data/category_repository.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/data/recurring_expense_db.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/models/expense_group.dart';
import 'package:expense_tracker/models/monthly_money.dart';
import 'package:expense_tracker/models/recurring_expense.dart';

/// Builds the one answer to "what is the budget" and "what cash is expected".
///
/// Everything that reports money should come through here rather than adding
/// up rows itself, so the budget-versus-cash rule lives in code instead of in
/// each caller's head. See [MonthlyMoney] for the two views it hands out.
///
/// ### Deliberate asymmetry
///
/// Outflows and inflows are not treated alike, and that is the point: both
/// errors must lean the same way, so the money available is never overstated.
///
/// - **Outflows.** Every unpaid bill due on or before the end of the month
///   counts, including ones overdue from an earlier month, and a weekly bill
///   counts once for every occurrence left in the month.
/// - **Inflows.** Only recurring income still ahead of [asOf] and inside the
///   month counts, once. Income whose expected date has already passed
///   without being marked received is uncertain, so it is dropped. Loan
///   repayments never enter at all.
///
/// ### Not here yet
///
/// One-off income (freelance work, a refund) has nowhere to live. The planned
/// shape is an `income` table — `income_id`, `source`, `amount`, `date`,
/// `created_at` — whose rows for the month would be added to `expectedIn`
/// exactly where recurring income is added below. No schema change is made
/// for it yet.
///
/// Paid recurring bills never become expense rows, so [MonthlyMoney.spent]
/// does not include them. That is a known gap in the schema, not a choice
/// made here.
class MoneyModel {
  MoneyModel({
    CategoryRepository? categories,
    ExpenseRepository? expenses,
    RecurringExpenseDb? recurring,
  }) : _categories = categories ?? CategoryRepository(),
       _expenses = expenses ?? ExpenseRepository(),
       _recurring = recurring ?? RecurringExpenseDb.instance;

  final CategoryRepository _categories;
  final ExpenseRepository _expenses;
  final RecurringExpenseDb _recurring;

  /// Reads everything one month's figures need.
  ///
  /// [month] defaults to the month containing [now], and [now] to the current
  /// time. Both are injectable so a snapshot is reproducible in a test.
  Future<MonthlyMoney> load({DateTime? month, DateTime? now}) async {
    final asOf = now ?? DateTime.now();
    final target = month == null
        ? DateTime(asOf.year, asOf.month)
        : DateTime(month.year, month.month);

    final catalog = await _categories.loadCatalog();
    final expenses = await _expenses.loadMonthExpenses(target);
    final recurring = await _recurring.getAll();

    return build(
      month: target,
      asOf: asOf,
      catalog: catalog,
      expenses: expenses,
      recurring: recurring,
    );
  }

  /// The arithmetic, with the reads already done.
  ///
  /// Pure and synchronous: every figure in an answer can be reproduced from
  /// the same inputs.
  static MonthlyMoney build({
    required DateTime month,
    required DateTime asOf,
    required TagCatalog catalog,
    required List<Expense> expenses,
    required List<RecurringExpense> recurring,
  }) {
    final monthStart = DateTime(month.year, month.month);
    final monthEnd = DateTime(month.year, month.month + 1, 0);

    final budgetByGroup = <String, double>{
      for (final group in catalog.groups) group.groupId: group.budget,
    };
    final budgetByTag = <String, double>{
      for (final tag in catalog.tags) tag.tagId: catalog.targetForTag(tag.tagId),
    };

    var spent = 0.0;
    final spentByGroup = <String, double>{};
    final spentByTag = <String, double>{};
    for (final expense in expenses) {
      spent += expense.amount;
      spentByTag.update(
        expense.tagId,
        (value) => value + expense.amount,
        ifAbsent: () => expense.amount,
      );
      final groupId = catalog.groupOfTag(expense.tagId)?.groupId;
      if (groupId == null) continue;
      spentByGroup.update(
        groupId,
        (value) => value + expense.amount,
        ifAbsent: () => expense.amount,
      );
    }

    var committedOut = 0.0;
    var expectedIn = 0.0;
    final obligations = <RecurringExpense>[];
    final expectedInflows = <RecurringExpense>[];

    final today = RecurringExpense.dayOf(asOf);

    for (final entry in recurring) {
      if (!entry.isPending) continue;

      final due = RecurringExpense.dayOf(entry.dueDate);
      if (due.isAfter(monthEnd)) continue;

      if (entry.isExpense) {
        // Every certain outflow counts, overdue ones from an earlier month
        // included, and a weekly bill once per occurrence left in the month.
        final occurrences = _occurrencesThrough(entry, monthEnd);
        committedOut += entry.amount * occurrences;
        obligations.add(entry);
        continue;
      }

      // Uncertain inflows are dropped: income expected before today and not
      // marked received may never arrive, and income for a month that has
      // not started yet is not this month's money.
      if (due.isBefore(today) || due.isBefore(monthStart)) continue;

      expectedIn += entry.amount;
      expectedInflows.add(entry);
    }

    return MonthlyMoney(
      month: monthStart,
      asOf: asOf,
      catalog: catalog,
      budget: catalog.monthlyBudget,
      budgetByGroup: Map.unmodifiable(budgetByGroup),
      budgetByTag: Map.unmodifiable(budgetByTag),
      spent: spent,
      spentByGroup: Map.unmodifiable(spentByGroup),
      spentByTag: Map.unmodifiable(spentByTag),
      committedOut: committedOut,
      expectedIn: expectedIn,
      obligations: List.unmodifiable(obligations),
      expectedInflows: List.unmodifiable(expectedInflows),
    );
  }

  /// How many times this entry still falls due on or before [monthEnd].
  ///
  /// A monthly bill is once. A weekly one repeats, so counting it once would
  /// understate what the user owes.
  static int _occurrencesThrough(RecurringExpense entry, DateTime monthEnd) {
    var due = RecurringExpense.dayOf(entry.dueDate);
    if (due.isAfter(monthEnd)) return 0;
    if (entry.isMonthly) return 1;

    var count = 0;
    while (!due.isAfter(monthEnd)) {
      count++;
      due = entry.advanceFrom(due);
    }
    return count;
  }
}
