import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/data/category_db.dart';
import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/data/loan_repository.dart';
import 'package:expense_tracker/data/recurring_expense_db.dart';
import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/models/recurring_expense.dart';
import 'package:expense_tracker/services/calculators/budget_calculators.dart';
import 'package:expense_tracker/services/money_model.dart';

/// Loans are a separate book. This file is the standing proof: the budget
/// figures are taken, a loan is created, settled and deleted, and every
/// figure is compared again. Any coupling between the two books — now or
/// introduced later — fails here.
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  final month = DateTime(2026, 12);
  final asOf = DateTime(2026, 12, 12, 9);

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('loans_stay_out');
    await ExpenseDb.instance.configure(
      factory: factory,
      path: p.join(tempDir.path, ExpenseDb.dbName),
    );

    await CategoryDb.instance.setMonthlyBudget(9000);
    await ExpenseRepository().createExpense(
      title: 'Rice and dal',
      amount: 1200,
      date: DateTime(2026, 12, 3),
      tagId: 'tag_groceries',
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
  });

  tearDown(() async {
    await ExpenseDb.instance.configure();
    try {
      await tempDir.delete(recursive: true);
    } on FileSystemException {
      // Windows may still hold the file; the temp dir is disposable.
    }
  });

  /// Every budget figure the calculators produce, flattened for comparison.
  Future<Map<String, Object?>> budgetFigures() async {
    final money = await MoneyModel().load(month: month, now: asOf);
    final safe = calcSafeToSpend(money);
    final essentials = calcSafeToSpend(money, groupId: 'group_essentials');
    final affordable = calcAffordability(money, 3000);
    final later = calcAffordability(
      money,
      25000,
      when: DateTime(2026, 12, 29),
    );

    return {
      'budget': money.budget,
      'spent': money.spent,
      'committedOut': money.committedOut,
      'expectedIn': money.expectedIn,
      'budgetRemaining': money.budgetRemaining,
      'cashRemaining': money.cashRemaining,
      'safe.available': safe.available,
      'safe.perDay': safe.perDay,
      'safe.daysRemaining': safe.daysRemaining,
      'essentials.available': essentials.available,
      'essentials.perDay': essentials.perDay,
      'afford.available': affordable.available,
      'afford.fits': affordable.fits,
      'afford.slack': affordable.slack,
      'afford.shortfall': affordable.shortfall,
      'afford.obligations': affordable.obligations,
      'afford.income': affordable.incomeCountedByThen,
      'afford.disclosure': affordable.disclosure,
      'later.available': later.available,
      'later.fits': later.fits,
      'later.safeFrom': later.safeFromDate,
    };
  }

  test('a loan, settled and deleted, moves no budget figure', () async {
    final repository = LoanRepository();
    final before = await budgetFigures();

    // Money lent out: a real outflow, and still not the budget's business.
    final lent = await repository.createLoan(
      personName: 'Rahul',
      amount: 3000,
      type: LoanType.lend,
      dueDate: DateTime(2026, 12, 18),
    );
    expect(await budgetFigures(), before, reason: 'after lending');

    // Money borrowed: not income either.
    final borrowed = await repository.createLoan(
      personName: 'Meera',
      amount: 2500,
      type: LoanType.borrow,
      dueDate: DateTime(2026, 12, 22),
    );
    expect(await budgetFigures(), before, reason: 'after borrowing');

    // Repayment received: not income.
    await repository.markComplete(lent, returnedOn: DateTime(2026, 12, 15));
    expect(await budgetFigures(), before, reason: 'after being repaid');

    // Repaying what was borrowed: not an expense.
    await repository.markComplete(
      borrowed,
      returnedOn: DateTime(2026, 12, 16),
    );
    expect(await budgetFigures(), before, reason: 'after repaying');

    await repository.deleteLoan(lent);
    await repository.deleteLoan(borrowed);
    expect(await budgetFigures(), before, reason: 'after deleting both');
  });

  test('an unpaid lend never shows up as money the user can spend', () async {
    final before = await budgetFigures();

    await LoanRepository().createLoan(
      personName: 'Rahul',
      amount: 50000,
      type: LoanType.lend,
      dueDate: DateTime(2026, 12, 14),
    );

    final after = await budgetFigures();
    expect(after, before);

    // And the affordability answer says nothing about the Rs 50,000 that is
    // owed — not as a figure, and not as a reason the verdict might change.
    final money = await MoneyModel().load(month: month, now: asOf);
    final verdict = calcAffordability(money, 25000);
    expect(verdict.fits, isFalse);
    expect(verdict.disclosure, isNot(contains('owe')));
    expect(verdict.disclosure, isNot(contains('Rahul')));
  });
}
