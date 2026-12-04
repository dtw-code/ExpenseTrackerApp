import 'package:sqflite/sqflite.dart';

import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/models/recurring_expense.dart';

/// Data access for recurring bills (rent, utilities, subscriptions).
///
/// The `recurring_expenses` table lives in the shared local sqflite file
/// (`expense_tracker.db`); schema creation is owned here and invoked by
/// [ExpenseDb] during the migration to database version 5.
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
        last_paid_date TEXT
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_recurring_due
      ON $tableRecurring(is_pending, due_date)
    ''');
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

  Future<void> insert(RecurringExpense entry) async {
    final db = await _database;
    await db.insert(
      tableRecurring,
      entry.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> update(RecurringExpense entry) async {
    final db = await _database;
    await db.update(
      tableRecurring,
      entry.toMap(),
      where: 'id = ?',
      whereArgs: [entry.id],
    );
  }

  Future<void> delete(String id) async {
    final db = await _database;
    await db.delete(tableRecurring, where: 'id = ?', whereArgs: [id]);
  }
}
