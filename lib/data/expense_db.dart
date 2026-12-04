import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'package:expense_tracker/data/loan_db.dart';
import 'package:expense_tracker/data/recurring_expense_db.dart';
import 'package:expense_tracker/models/expense.dart';

class ExpenseDb {
  ExpenseDb._internal();

  static final ExpenseDb instance = ExpenseDb._internal();

  static const _dbName = 'expense_tracker.db';
  static const _dbVersion = 5;
  static const _tableExpenses = 'expenses';
  static const _tableTargets = 'category_targets';

  Database? _db;

  Future<Database> get database async {
    if (_db != null) {
      return _db!;
    }
    _db = await _openDb();
    return _db!;
  }

  Future<Database> _openDb() async {
    final dbPath = await getDatabasesPath();
    final path = p.join(dbPath, _dbName);

    return openDatabase(
      path,
      version: _dbVersion,
      onCreate: (db, version) async {
        await _createV1(db);
        await _createV2(db);
        await _createV3(db);
        await _createV4(db);
        await _createV5(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 1) {
          await _createV1(db);
        }
        if (oldVersion < 2) {
          await _createV2(db);
        }
        if (oldVersion < 3) {
          await _createV3(db);
        }
        if (oldVersion < 4) {
          await _createV4(db);
        }
        if (oldVersion < 5) {
          await _createV5(db);
        }
      },
    );
  }

  Future<void> _createV1(Database db) async {
    await db.execute('''
      CREATE TABLE $_tableExpenses (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        amount REAL NOT NULL,
        date TEXT NOT NULL,
        category TEXT NOT NULL
      )
    ''');
  }

  Future<void> _createV2(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_tableTargets (
        category TEXT PRIMARY KEY,
        target REAL NOT NULL
      )
    ''');
  }

  Future<void> _createV3(Database db) async {
    await _addExpenseColumnIfMissing(db, 'source_type', 'TEXT');
    await _addExpenseColumnIfMissing(db, 'source_sender', 'TEXT');
    await _addExpenseColumnIfMissing(db, 'source_ref', 'TEXT');
    await _addExpenseColumnIfMissing(db, 'source_sms_ts', 'INTEGER');
    await _addExpenseColumnIfMissing(db, 'source_fingerprint', 'TEXT');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_expenses_sms_dedup
      ON $_tableExpenses(source_type, source_sender, source_sms_ts, amount)
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_expenses_source_fingerprint
      ON $_tableExpenses(source_fingerprint)
    ''');
  }

  // Feature: borrow/lend tables. Schema owned by LoanDb.
  Future<void> _createV4(Database db) async {
    await LoanDb.createTables(db);
  }

  // Feature: recurring bills table. Schema owned by RecurringExpenseDb.
  Future<void> _createV5(Database db) async {
    await RecurringExpenseDb.createTables(db);
  }

  Future<void> _addExpenseColumnIfMissing(
    Database db,
    String column,
    String definition,
  ) async {
    final result = await db.rawQuery('PRAGMA table_info($_tableExpenses)');
    final alreadyExists = result.any((row) => row['name'] == column);
    if (alreadyExists) return;

    await db.execute(
      'ALTER TABLE $_tableExpenses ADD COLUMN $column $definition',
    );
  }

  Future<List<Expense>> getExpensesForMonth(DateTime month) async {
    final db = await database;
    final start = DateTime(month.year, month.month, 1);
    final end = DateTime(month.year, month.month + 1, 1);

    final startIso = start.toIso8601String();
    final endIso = end.toIso8601String();

    final result = await db.query(
      _tableExpenses,
      where: 'date >= ? AND date < ?',
      whereArgs: [startIso, endIso],
      orderBy: 'date ASC',
    );

    return result.map(Expense.fromMap).toList();
  }

  Future<List<Expense>> getAllExpenses() async {
    final db = await database;
    final result = await db.query(_tableExpenses, orderBy: 'date ASC');
    return result.map(Expense.fromMap).toList();
  }

  Future<bool> hasExpensesOnDate(DateTime date) async {
    final db = await database;
    final start = DateTime(date.year, date.month, date.day);
    final end = start.add(const Duration(days: 1));

    final result = await db.query(
      _tableExpenses,
      columns: const ['id'],
      where: 'date >= ? AND date < ?',
      whereArgs: [start.toIso8601String(), end.toIso8601String()],
      limit: 1,
    );

    return result.isNotEmpty;
  }

  Future<List<DateTime>> getMonthsWithExpenses() async {
    final db = await database;
    final result = await db.rawQuery('''
      SELECT substr(date, 1, 7) AS ym
      FROM $_tableExpenses
      GROUP BY ym
      ORDER BY ym DESC
    ''');

    return result
        .map((row) {
          final ym = row['ym'] as String?;
          if (ym == null || ym.length != 7) return null;
          final parts = ym.split('-');
          final year = int.tryParse(parts[0]);
          final month = int.tryParse(parts[1]);
          if (year == null || month == null) return null;
          return DateTime(year, month);
        })
        .whereType<DateTime>()
        .toList();
  }

  Future<Expense> insertExpense(Expense expense) async {
    final db = await database;
    final withId = expense.id.isEmpty
        ? expense.copyWith(id: uuid.v4())
        : expense;

    await db.insert(
      _tableExpenses,
      withId.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );

    return withId;
  }

  Future<void> deleteExpense(String id) async {
    final db = await database;
    await db.delete(_tableExpenses, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> updateExpense(Expense expense) async {
    final db = await database;
    await db.update(
      _tableExpenses,
      expense.toMap(),
      where: 'id = ?',
      whereArgs: [expense.id],
    );
  }

  Future<Map<Category, double>> getCategoryTargets() async {
    final db = await database;
    final result = await db.query(_tableTargets);
    final map = <Category, double>{};
    for (final row in result) {
      final name = row['category'] as String?;
      final target = row['target'] as num?;
      if (name == null || target == null) continue;
      final category = Category.values.firstWhere(
        (c) => c.name == name,
        orElse: () => Category.leisure,
      );
      map[category] = target.toDouble();
    }
    return map;
  }

  Future<void> upsertCategoryTargets(Map<Category, double> targets) async {
    final db = await database;
    final batch = db.batch();
    targets.forEach((category, target) {
      batch.insert(_tableTargets, {
        'category': category.name,
        'target': target,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
    await batch.commit(noResult: true);
  }
}
