import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/models/expense_group.dart';
import 'package:expense_tracker/models/monthly_money.dart';
import 'package:expense_tracker/models/recurring_expense.dart';
import 'package:expense_tracker/services/money_model.dart';

/// A fixed month to reason about: December 2026, 31 days.
final testMonth = DateTime(2026, 12);

/// Midday on the 12th, so there are 20 days left in the month.
final testAsOf = DateTime(2026, 12, 12, 9);

/// Two groups with a clean split inside each, so a wrong per-tag target is
/// obvious in a failure message.
TagCatalog testCatalog({double monthlyBudget = 9000}) {
  return TagCatalog(
    monthlyBudget: monthlyBudget,
    groups: [
      ExpenseGroup(
        groupId: 'group_essentials',
        name: 'Essentials',
        slug: 'essentials',
        sortOrder: 0,
        budget: 6000,
      ),
      ExpenseGroup(
        groupId: 'group_lifestyle',
        name: 'Lifestyle',
        slug: 'lifestyle',
        sortOrder: 1,
        budget: 3000,
      ),
    ],
    tags: [
      ExpenseTag(
        tagId: 'tag_groceries',
        groupId: 'group_essentials',
        name: 'Groceries',
        sortOrder: 0,
        sharePercent: 50,
      ),
      ExpenseTag(
        tagId: 'tag_transport',
        groupId: 'group_essentials',
        name: 'Transport',
        sortOrder: 1,
        sharePercent: 50,
      ),
      ExpenseTag(
        tagId: 'tag_food',
        groupId: 'group_lifestyle',
        name: 'Food & Dining',
        sortOrder: 0,
        sharePercent: 100,
      ),
    ],
  );
}

MonthlyMoney testMoney({
  List<Expense> expenses = const [],
  List<RecurringExpense> recurring = const [],
  DateTime? asOf,
  double monthlyBudget = 9000,
}) {
  return MoneyModel.build(
    month: testMonth,
    asOf: asOf ?? testAsOf,
    catalog: testCatalog(monthlyBudget: monthlyBudget),
    expenses: expenses,
    recurring: recurring,
  );
}

Expense testExpense({
  required int day,
  required double amount,
  String tagId = 'tag_food',
}) {
  return Expense(
    id: 'e$day-$amount-$tagId',
    title: 'Expense on the $day',
    amount: amount,
    date: DateTime(2026, 12, day),
    tagId: tagId,
  );
}

RecurringExpense testBill({
  required int day,
  required double amount,
  bool isPending = true,
  bool isMonthly = true,
}) {
  return _testRecurring(
    date: DateTime(2026, 12, day),
    amount: amount,
    isPending: isPending,
    isMonthly: isMonthly,
    isExpense: true,
  );
}

RecurringExpense testIncome({
  required int day,
  required double amount,
  bool isPending = true,
  bool isMonthly = true,
}) {
  return _testRecurring(
    date: DateTime(2026, 12, day),
    amount: amount,
    isPending: isPending,
    isMonthly: isMonthly,
    isExpense: false,
  );
}

RecurringExpense _testRecurring({
  required DateTime date,
  required double amount,
  required bool isPending,
  required bool isMonthly,
  required bool isExpense,
}) {
  return RecurringExpense(
    id: '${isExpense ? 'bill' : 'income'}-${date.day}-$amount',
    name: isExpense ? 'A bill' : 'Some income',
    amount: amount,
    dueDate: date,
    isPending: isPending,
    isMonthly: isMonthly,
    isExpense: isExpense,
    createdAt: DateTime(2026, 11, 1),
  );
}
