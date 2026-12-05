import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/data/category_db.dart';
import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/data/loan_db.dart';
import 'package:expense_tracker/data/recurring_expense_db.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/models/expense_group.dart';
import 'package:expense_tracker/models/monthly_money.dart';
import 'package:expense_tracker/models/recurring_expense.dart';
import 'package:expense_tracker/services/money_model.dart';

/// A fixed month to reason about: December 2026, 31 days.
final _month = DateTime(2026, 12);
final _midMonth = DateTime(2026, 12, 12, 9);

void main() {
  group('budget stays the yardstick', () {
    test('monitoring is identical with and without recurring income', () {
      final withoutIncome = _build(recurring: [_bill(day: 5, amount: 5500)]);
      final withIncome = _build(
        recurring: [
          _bill(day: 5, amount: 5500),
          _income(day: 28, amount: 20000),
        ],
      );

      expect(_monitoringDigest(withIncome), _monitoringDigest(withoutIncome));

      // And the cash view is where the difference shows up instead.
      expect(
        withIncome.forFeasibility().cashRemaining,
        withoutIncome.forFeasibility().cashRemaining + 20000,
      );
    });

    test('monitoring reports budget against spend, per group and tag', () {
      final money = _build(
        expenses: [
          _expense(day: 2, amount: 1200, tagId: 'tag_groceries'),
          _expense(day: 3, amount: 300, tagId: 'tag_groceries'),
          _expense(day: 4, amount: 800, tagId: 'tag_food'),
        ],
        recurring: [_income(day: 28, amount: 20000)],
      );

      final view = money.forMonitoring();
      expect(view.budget, 9000);
      expect(view.spent, 2300);
      expect(view.remaining, 6700);
      expect(view.isOverBudget, isFalse);

      final essentials = view.groups.firstWhere(
        (group) => group.group.groupId == 'group_essentials',
      );
      expect(essentials.budget, 6000);
      expect(essentials.spent, 1500);
      expect(essentials.remaining, 4500);

      final groceries = essentials.tags.firstWhere(
        (tag) => tag.tag.tagId == 'tag_groceries',
      );
      // 50% of the Essentials budget.
      expect(groceries.budget, 3000);
      expect(groceries.spent, 1500);

      final lifestyle = view.groups.firstWhere(
        (group) => group.group.groupId == 'group_lifestyle',
      );
      expect(lifestyle.spent, 800);
    });

    test('spending past the budget shows as over budget', () {
      final money = _build(
        expenses: [_expense(day: 2, amount: 9900, tagId: 'tag_food')],
      );

      expect(money.forMonitoring().isOverBudget, isTrue);
      expect(money.forMonitoring().remaining, -900);
    });
  });

  group('the cash view', () {
    test('sets obligations aside and counts expected income', () {
      final money = _build(
        expenses: [_expense(day: 2, amount: 1000, tagId: 'tag_food')],
        recurring: [
          _bill(day: 20, amount: 5500),
          _income(day: 28, amount: 20000),
        ],
      );

      final view = money.forFeasibility();
      expect(view.budgetRemaining, 8000);
      expect(view.committedOut, 5500);
      expect(view.expectedIn, 20000);
      expect(view.cashRemaining, 22500);
      expect(view.countedIncome, isTrue);
      expect(view.mustDisclose, isTrue);
      expect(view.disclosure, contains('20000'));
      // Loans are a separate book, so the disclosure says nothing about
      // them either way.
      expect(view.disclosure, isNot(contains('owe')));
    });

    test('with no income it is the budget left after the bills', () {
      final money = _build(
        expenses: [_expense(day: 2, amount: 1000, tagId: 'tag_food')],
        recurring: [_bill(day: 20, amount: 5500)],
      );

      final view = money.forFeasibility();
      expect(view.expectedIn, 0);
      expect(view.cashRemaining, 2500);
      expect(view.countedIncome, isFalse);
      // Silence is not an option even when there is nothing to add.
      expect(view.mustDisclose, isTrue);
      expect(view.disclosure, contains('No expected income'));
    });

    test('committed outgo larger than the budget goes negative', () {
      final money = _build(
        expenses: [_expense(day: 2, amount: 1000, tagId: 'tag_food')],
        recurring: [_bill(day: 20, amount: 12000)],
      );

      final view = money.forFeasibility();
      expect(view.budgetRemaining, 8000);
      expect(view.cashRemaining, -4000);
      // The plan is not broken yet, only the cash is.
      expect(money.forMonitoring().isOverBudget, isFalse);
    });

    test('a bill already paid is not set aside twice', () {
      final money = _build(
        recurring: [_bill(day: 5, amount: 5500, isPending: false)],
      );

      expect(money.forFeasibility().committedOut, 0);
    });
  });

  group('what counts and what does not', () {
    test('an overdue bill still counts; overdue income does not', () {
      final money = _build(
        recurring: [
          _bill(day: 2, amount: 1500),
          _income(day: 1, amount: 9000),
        ],
      );

      // Both dates are behind as-of (the 12th).
      expect(money.committedOut, 1500);
      expect(money.expectedIn, 0);
      expect(money.obligations, hasLength(1));
      expect(money.expectedInflows, isEmpty);
    });

    test('a bill left over from an earlier month still counts', () {
      final money = _build(
        recurring: [_bill(date: DateTime(2026, 11, 20), amount: 800)],
      );

      expect(money.committedOut, 800);
    });

    test('a weekly bill counts every occurrence left in the month', () {
      // The 14th, 21st and 28th of December are all inside the month.
      final money = _build(
        recurring: [_bill(day: 14, amount: 300, isMonthly: false)],
      );

      expect(money.committedOut, 900);
    });

    test('weekly income counts once, not every occurrence', () {
      final money = _build(
        recurring: [_income(day: 14, amount: 300, isMonthly: false)],
      );

      expect(money.expectedIn, 300);
    });

    test('money due next month is left out of both figures', () {
      final money = _build(
        recurring: [
          _bill(date: DateTime(2027, 1, 5), amount: 5500),
          _income(date: DateTime(2027, 1, 1), amount: 20000),
        ],
      );

      expect(money.committedOut, 0);
      expect(money.expectedIn, 0);
    });

    test('mid-month leaves the right number of days', () {
      expect(_build().daysRemaining, 20);
      expect(_build(asOf: DateTime(2026, 12, 1, 8)).daysRemaining, 31);
      expect(_build(asOf: DateTime(2026, 12, 31, 23)).daysRemaining, 1);
      // A month already over has no days left to plan.
      expect(_build(asOf: DateTime(2027, 1, 4)).daysRemaining, 0);
    });
  });

  group('against a real database', () {
    sqfliteFfiInit();
    final factory = databaseFactoryFfi;
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('money_model');
      await ExpenseDb.instance.configure(
        factory: factory,
        path: p.join(tempDir.path, ExpenseDb.dbName),
      );
    });

    tearDown(() async {
      await ExpenseDb.instance.configure();
      try {
        await tempDir.delete(recursive: true);
      } on FileSystemException {
        // Windows may still hold the file; the temp dir is disposable.
      }
    });

    test('loads budget, spend and both directions of recurring money',
        () async {
      final db = await ExpenseDb.instance.database;
      await CategoryDb.instance.setMonthlyBudget(9000);

      final groups = await CategoryDb.instance.getGroups();
      final essentials = groups.firstWhere(
        (group) => group.slug == 'essentials',
      );
      await CategoryDb.instance.upsertGroup(
        essentials.copyWith(budget: 6000),
      );

      await ExpenseDb.instance.insertExpense(
        Expense(
          id: 'e1',
          title: 'Rice and dal',
          amount: 1200,
          date: DateTime(2026, 12, 3),
          tagId: 'tag_groceries',
        ),
      );
      // Last month's spending must not leak into this month's figures.
      await ExpenseDb.instance.insertExpense(
        Expense(
          id: 'e0',
          title: 'November dinner',
          amount: 700,
          date: DateTime(2026, 11, 28),
          tagId: 'tag_food',
        ),
      );

      await RecurringExpenseDb.instance.insert(
        RecurringExpense(
          id: 'r1',
          name: 'Hostel rent',
          amount: 5500,
          dueDate: DateTime(2026, 12, 20),
          isPending: true,
          isMonthly: true,
          createdAt: DateTime(2026, 11, 1),
        ),
      );
      await RecurringExpenseDb.instance.insert(
        RecurringExpense(
          id: 'r2',
          name: 'Stipend',
          amount: 20000,
          dueDate: DateTime(2026, 12, 28),
          isPending: true,
          isMonthly: true,
          isExpense: false,
          createdAt: DateTime(2026, 11, 1),
        ),
      );

      // A loan the user is owed. It must reach neither figure.
      await db.insert(LoanDb.tablePeople, {
        'person_id': 'p1',
        'name': 'Rahul',
        'name_key': 'rahul',
      });
      await db.insert(LoanDb.tableLoans, {
        'trans_id': 'l1',
        'person_id': 'p1',
        'person_name': 'Rahul',
        'amount': 3000.0,
        'type': 'lend',
        'due_date': DateTime(2026, 12, 18).toIso8601String(),
        'created_at': DateTime(2026, 12, 1).toIso8601String(),
      });

      final money = await MoneyModel().load(
        month: _month,
        now: _midMonth,
      );

      expect(money.budget, 9000);
      expect(money.spent, 1200);
      expect(money.spentByGroup['group_essentials'], 1200);
      expect(money.budgetByGroup['group_essentials'], 6000);
      expect(money.committedOut, 5500);
      expect(money.expectedIn, 20000);
      expect(money.forFeasibility().cashRemaining, 22300);

      // The Rs 3,000 Rahul owes is nowhere in the totals.
      expect(money.expectedInflows.map((entry) => entry.id), ['r2']);
    });
  });
}

// --------------------------------------------------------------- fixtures

/// Two groups with a clean 50/50 split inside each, so a wrong tag target is
/// obvious in a failure message.
TagCatalog _catalog({double monthlyBudget = 9000}) {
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

MonthlyMoney _build({
  List<Expense> expenses = const [],
  List<RecurringExpense> recurring = const [],
  DateTime? asOf,
  double monthlyBudget = 9000,
}) {
  return MoneyModel.build(
    month: _month,
    asOf: asOf ?? _midMonth,
    catalog: _catalog(monthlyBudget: monthlyBudget),
    expenses: expenses,
    recurring: recurring,
  );
}

Expense _expense({
  required int day,
  required double amount,
  required String tagId,
}) {
  return Expense(
    id: 'e$day-$amount',
    title: 'Expense on the $day',
    amount: amount,
    date: DateTime(2026, 12, day),
    tagId: tagId,
  );
}

RecurringExpense _bill({
  int? day,
  DateTime? date,
  required double amount,
  bool isPending = true,
  bool isMonthly = true,
}) {
  return _recurring(
    date: date ?? DateTime(2026, 12, day!),
    amount: amount,
    isPending: isPending,
    isMonthly: isMonthly,
    isExpense: true,
  );
}

RecurringExpense _income({
  int? day,
  DateTime? date,
  required double amount,
  bool isPending = true,
  bool isMonthly = true,
}) {
  return _recurring(
    date: date ?? DateTime(2026, 12, day!),
    amount: amount,
    isPending: isPending,
    isMonthly: isMonthly,
    isExpense: false,
  );
}

RecurringExpense _recurring({
  required DateTime date,
  required double amount,
  required bool isPending,
  required bool isMonthly,
  required bool isExpense,
}) {
  return RecurringExpense(
    id: '${isExpense ? 'bill' : 'income'}-${date.toIso8601String()}-$amount',
    name: isExpense ? 'A bill' : 'Some income',
    amount: amount,
    dueDate: date,
    isPending: isPending,
    isMonthly: isMonthly,
    isExpense: isExpense,
    createdAt: DateTime(2026, 11, 1),
  );
}

/// Everything the monitoring view exposes, flattened, so two of them can be
/// compared in one assertion.
Map<String, Object> _monitoringDigest(MonthlyMoney money) {
  final view = money.forMonitoring();
  return {
    'budget': view.budget,
    'spent': view.spent,
    'remaining': view.remaining,
    'overBudget': view.isOverBudget,
    for (final group in view.groups) ...{
      '${group.group.groupId}.budget': group.budget,
      '${group.group.groupId}.spent': group.spent,
      for (final tag in group.tags) ...{
        '${tag.tag.tagId}.budget': tag.budget,
        '${tag.tag.tagId}.spent': tag.spent,
      },
    },
  };
}
