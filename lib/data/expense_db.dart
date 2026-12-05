import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'package:expense_tracker/data/action_log_db.dart';
import 'package:expense_tracker/data/category_db.dart';
import 'package:expense_tracker/data/conversation_db.dart';
import 'package:expense_tracker/data/loan_db.dart';
import 'package:expense_tracker/data/recurring_expense_db.dart';
import 'package:expense_tracker/models/expense.dart';

class ExpenseDb {
  ExpenseDb._internal();

  static final ExpenseDb instance = ExpenseDb._internal();

  static const dbName = 'expense_tracker.db';

  /// The schema version the code expects. Every bump needs a matching step
  /// in [_applyVersion] and a case in the migration tests.
  static const schemaVersion = 10;

  static const _tableExpenses = 'expenses';
  static const _tableTargets = 'category_targets';

  Database? _db;
  DatabaseFactory? _factoryOverride;
  String? _pathOverride;

  Future<Database> get database async {
    if (_db != null) {
      return _db!;
    }
    _db = await _openDb();
    return _db!;
  }

  /// Points the singleton at a different sqflite implementation and file.
  ///
  /// Exists so migrations can be exercised off-device: a test installs the
  /// FFI factory and a temp-directory path, and everything layered on
  /// [ExpenseDb.instance] — [CategoryDb], [LoanDb], [RecurringExpenseDb] —
  /// follows it there. Passing nulls restores the on-device defaults.
  ///
  /// Must be called before anything touches [database]; it closes an open
  /// handle so the next access reopens against the new location.
  Future<void> configure({DatabaseFactory? factory, String? path}) async {
    await close();
    _factoryOverride = factory;
    _pathOverride = path;
  }

  /// Releases the open handle, if any. The next [database] access reopens.
  Future<void> close() async {
    final db = _db;
    _db = null;
    await db?.close();
  }

  Future<Database> _openDb() async {
    final factory = _factoryOverride ?? databaseFactory;
    final path = _pathOverride ?? p.join(await getDatabasesPath(), dbName);

    return factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: schemaVersion,
        onCreate: (db, version) => migrate(db, 0, version),
        onUpgrade: (db, oldVersion, newVersion) =>
            migrate(db, oldVersion, newVersion),
      ),
    );
  }

  /// Runs every schema step in `(fromVersion, toVersion]`, in order.
  ///
  /// A fresh database is just the degenerate case of `fromVersion == 0`, so
  /// create and upgrade cannot drift apart. Tests use it directly to build a
  /// database shaped like an older release.
  static Future<void> migrate(
    Database db,
    int fromVersion,
    int toVersion,
  ) async {
    for (var version = fromVersion + 1; version <= toVersion; version++) {
      await _applyVersion(db, version);
    }
  }

  static Future<void> _applyVersion(Database db, int version) async {
    switch (version) {
      case 1:
        await _createV1(db);
      case 2:
        await _createV2(db);
      case 3:
        await _createV3(db);
      case 4:
        await _createV4(db);
      case 5:
        await _createV5(db);
      case 6:
        await _createV6(db);
      case 7:
        await _createV7(db);
      case 8:
        await _createV8(db);
      case 9:
        await _createV9(db);
      case 10:
        await _createV10(db);
      default:
        throw StateError('No migration step for schema version $version');
    }
  }

  static Future<void> _createV1(Database db) async {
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

  static Future<void> _createV2(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_tableTargets (
        category TEXT PRIMARY KEY,
        target REAL NOT NULL
      )
    ''');
  }

  static Future<void> _createV3(Database db) async {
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
  static Future<void> _createV4(Database db) async {
    await LoanDb.createTables(db);
  }

  // Feature: recurring bills table. Schema owned by RecurringExpenseDb.
  static Future<void> _createV5(Database db) async {
    await RecurringExpenseDb.createTables(db);
  }

  // Feature: group/tag taxonomy and app settings. Schema owned by CategoryDb.
  static Future<void> _createV6(Database db) async {
    await CategoryDb.createTables(db);
  }

  // Feature: recurring rows can be income as well as bills.
  static Future<void> _createV7(Database db) async {
    await RecurringExpenseDb.addDirectionColumn(db);
  }

  // Feature: the agent's audit trail. Schema owned by ActionLogDb.
  static Future<void> _createV8(Database db) async {
    await ActionLogDb.createTables(db);
  }

  static Future<void> _createV9(Database db) async {
    await ConversationDb.createTables(db);
  }

  static Future<void> _createV10(Database db) async {
    await ActionLogDb.addIdempotency(db);
  }

  static Future<void> _addExpenseColumnIfMissing(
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

  /// Expenses between two days, both ends included.
  ///
  /// The agent's read tools work in date ranges rather than whole months,
  /// so this is their entry point.
  Future<List<Expense>> getExpensesBetween(DateTime from, DateTime to) async {
    final db = await database;
    final start = DateTime(from.year, from.month, from.day);
    final end = DateTime(
      to.year,
      to.month,
      to.day,
    ).add(const Duration(days: 1));

    final result = await db.query(
      _tableExpenses,
      where: 'date >= ? AND date < ?',
      whereArgs: [start.toIso8601String(), end.toIso8601String()],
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

  /// Inserts, or replaces by id.
  ///
  /// [executor] lets a caller run this inside its own transaction — the
  /// audit trail passes the transaction it is writing its log entry in, so
  /// the write and the record of it cannot come apart.
  Future<Expense> insertExpense(
    Expense expense, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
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

  Future<void> deleteExpense(String id, {DatabaseExecutor? executor}) async {
    final db = executor ?? await database;
    await db.delete(_tableExpenses, where: 'id = ?', whereArgs: [id]);
  }

  Future<void> updateExpense(
    Expense expense, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    await db.update(
      _tableExpenses,
      expense.toMap(),
      where: 'id = ?',
      whereArgs: [expense.id],
    );
  }
}
