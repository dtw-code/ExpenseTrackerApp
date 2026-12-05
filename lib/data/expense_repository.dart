import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/services/action_log.dart';

/// Single entry point the UI uses for expenses.
///
/// Every write goes through [ActionLog], so it lands in the audit trail in
/// the same transaction as the change itself.
class ExpenseRepository {
  ExpenseRepository({ExpenseDb? db, ActionLog? log})
    : _db = db ?? ExpenseDb.instance,
      _log = log ?? ActionLog.instance;

  final ExpenseDb _db;
  final ActionLog _log;

  Future<List<Expense>> loadMonthExpenses(DateTime month) {
    return _db.getExpensesForMonth(month);
  }

  Future<List<DateTime>> loadAvailableMonths() {
    return _db.getMonthsWithExpenses();
  }

  Future<List<Expense>> loadExpensesBetween(DateTime from, DateTime to) {
    return _db.getExpensesBetween(from, to);
  }

  Future<List<Expense>> loadAllExpenses() {
    return _db.getAllExpenses();
  }

  Future<bool> hasExpensesOnDate(DateTime date) {
    return _db.hasExpensesOnDate(date);
  }

  Future<Expense> createExpense({
    required String title,
    required double amount,
    required DateTime date,
    required String tagId,
  }) {
    // The id is minted here rather than inside the insert, because the log
    // has to know which row it is watching before the write happens.
    final expense = Expense(
      id: uuid.v4(),
      title: title.trim(),
      amount: amount,
      date: date,
      tagId: tagId,
    );

    return _log.record(
      toolName: 'create_expense',
      summary: 'Added "${expense.title}" for ${rupees(expense.amount)}',
      table: ActionLog.tableExpenses,
      ids: [expense.id],
      mutate: (txn) => _db.insertExpense(expense, executor: txn),
    );
  }

  Future<void> deleteExpense(Expense expense) {
    return _log.record(
      toolName: 'delete_expense',
      summary: 'Deleted "${expense.title}" (${rupees(expense.amount)})',
      table: ActionLog.tableExpenses,
      ids: [expense.id],
      mutate: (txn) => _db.deleteExpense(expense.id, executor: txn),
    );
  }

  Future<void> updateExpense(Expense expense) {
    return _log.record(
      toolName: 'update_expense',
      summary: 'Edited "${expense.title}"',
      table: ActionLog.tableExpenses,
      ids: [expense.id],
      mutate: (txn) => _db.updateExpense(expense, executor: txn),
    );
  }

  /// Puts a deleted expense back, for the undo snackbar.
  ///
  /// This is its own logged action rather than an undo of the delete: the
  /// snackbar predates the audit trail and still works by re-inserting. The
  /// history therefore shows both the delete and the restore, which is
  /// truthful if not yet tidy.
  Future<Expense> insertExpense(Expense expense) {
    return _log.record(
      toolName: 'restore_expense',
      summary: 'Restored "${expense.title}" (${rupees(expense.amount)})',
      table: ActionLog.tableExpenses,
      ids: [expense.id],
      mutate: (txn) => _db.insertExpense(expense, executor: txn),
    );
  }

  /// Re-tags many expenses at once.
  ///
  /// One entry covering every row, so the whole retag undoes together.
  Future<void> retagExpenses(List<Expense> expenses, String tagId) {
    if (expenses.isEmpty) return Future.value();

    final count = expenses.length;
    return _log.record(
      toolName: 'retag_expenses',
      summary: count == 1
          ? 'Re-tagged "${expenses.single.title}"'
          : 'Re-tagged $count expenses',
      table: ActionLog.tableExpenses,
      ids: [for (final expense in expenses) expense.id],
      mutate: (txn) async {
        for (final expense in expenses) {
          await _db.updateExpense(
            expense.copyWith(tagId: tagId),
            executor: txn,
          );
        }
      },
    );
  }
}
