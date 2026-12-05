import 'package:sqflite/sqflite.dart';

import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/models/recurring_expense.dart';

/// Data access for recurring bills (rent, utilities, subscriptions).
///
/// Covers both directions: a row is an outgoing bill when `is_expense` is 1
/// and incoming money (salary, stipend, rent received) when it is 0.
///
/// The `recurring_expenses` table lives in the shared local sqflite file
/// (`expense_tracker.db`); schema creation is owned here and invoked by
/// [ExpenseDb] at database version 5, with the direction column added at
/// version 7.
class RecurringExpenseDb {
  RecurringExpenseDb._internal();

  static final RecurringExpenseDb instance = RecurringExpenseDb._internal();

  static const tableRecurring = 'recurring_expenses';

  Future<Database> get _database => ExpenseDb.instance.database;

  static Future<void> createTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $tableRecurring (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        amount REAL NOT NULL,
        due_date TEXT NOT NULL,
        is_pending INTEGER NOT NULL DEFAULT 1,
        is_monthly INTEGER NOT NULL DEFAULT 1,
        created_at TEXT NOT NULL,
        last_paid_date TEXT,
        is_expense INTEGER NOT NULL DEFAULT 1
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_recurring_due
      ON $tableRecurring(is_pending, due_date)
    ''');
  }

  /// Adds the direction column to a table created before version 7.
  /// Existing rows were all bills, which is what the default records.
  static Future<void> addDirectionColumn(Database db) async {
    final info = await db.rawQuery('PRAGMA table_info($tableRecurring)');
    final exists = info.any((row) => row['name'] == 'is_expense');
    if (exists) return;

    await db.execute(
      'ALTER TABLE $tableRecurring ADD COLUMN is_expense INTEGER NOT NULL '
      'DEFAULT 1',
    );
  }

  Future<List<RecurringExpense>> getAll() async {
    final db = await _database;
    final rows = await db.query(tableRecurring, orderBy: 'due_date ASC');
    return rows.map(RecurringExpense.fromMap).toList();
  }

  Future<List<RecurringExpense>> getPending() async {
    final db = await _database;
    final rows = await db.query(
      tableRecurring,
      where: 'is_pending = 1',
      orderBy: 'due_date ASC',
    );
    return rows.map(RecurringExpense.fromMap).toList();
  }

  /// [executor] lets the audit trail run this inside its transaction.
  Future<void> insert(
    RecurringExpense entry, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await _database;
    await db.insert(
      tableRecurring,
      entry.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> update(
    RecurringExpense entry, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await _database;
    await db.update(
      tableRecurring,
      entry.toMap(),
      where: 'id = ?',
      whereArgs: [entry.id],
    );
  }

  Future<void> delete(String id, {DatabaseExecutor? executor}) async {
    final db = executor ?? await _database;
    await db.delete(tableRecurring, where: 'id = ?', whereArgs: [id]);
  }
}
