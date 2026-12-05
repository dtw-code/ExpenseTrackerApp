import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/data/action_log_db.dart';
import 'package:expense_tracker/data/category_db.dart';
import 'package:expense_tracker/data/conversation_db.dart';
import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/data/recurring_expense_db.dart';
import 'package:expense_tracker/models/expense_group.dart';

/// Migration tests for the shared sqflite file.
///
/// Each test builds a database shaped like an older release, opens it through
/// [ExpenseDb] — which runs the real `onUpgrade` path — and then asserts on
/// the raw rows. Nothing here touches a device.
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory tempDir;
  late String dbPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('expense_db_migration');
    dbPath = p.join(tempDir.path, ExpenseDb.dbName);
    await ExpenseDb.instance.configure(factory: factory, path: dbPath);
  });

  tearDown(() async {
    await ExpenseDb.instance.configure();
    try {
      await tempDir.delete(recursive: true);
    } on FileSystemException {
      // Windows can hold the file briefly after close; the temp dir is
      // disposable either way.
    }
  });

  /// Builds the database at [version] and hands it to [seed] for legacy rows.
  Future<void> buildLegacy(
    int version, {
    Future<void> Function(Database db)? seed,
  }) async {
    final db = await factory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: version,
        onCreate: (db, createdVersion) async {
          await ExpenseDb.migrate(db, 0, createdVersion);
          if (createdVersion >= 5 && createdVersion < 7) {
            await _restorePreV7Recurring(db);
          }
        },
      ),
    );
    if (seed != null) {
      await seed(db);
    }
    await db.close();
  }

  /// Opens through the app's own code, running whatever upgrade is due.
  Future<Database> openUpgraded() => ExpenseDb.instance.database;

  test('a fresh database is created at the current version', () async {
    final db = await openUpgraded();

    expect(await db.getVersion(), ExpenseDb.schemaVersion);

    final groups = await db.query(CategoryDb.tableGroups);
    expect(groups, hasLength(4));

    final tags = await db.query(CategoryDb.tableTags);
    expect(tags, isNotEmpty);
    expect(tags.map((row) => row['tag_id']), contains('tag_$kSystemTagSlug'));

    // Every table the later checkpoints read from exists.
    for (final table in const [
      'expenses',
      'category_targets',
      'loans',
      RecurringExpenseDb.tableRecurring,
      CategoryDb.tableSettings,
      ActionLogDb.tableActions,
      ConversationDb.tableMessages,
    ]) {
      expect(await _tableExists(db, table), isTrue, reason: table);
    }
  });

  test('upgrading an older database gains the conversation table', () async {
    await buildLegacy(8);

    final db = await openUpgraded();

    expect(await db.getVersion(), ExpenseDb.schemaVersion);
    expect(
      await _tableExists(db, ConversationDb.tableMessages),
      isTrue,
      reason: 'v9 adds agent_messages',
    );

    // And it is usable, not merely present.
    await db.insert(ConversationDb.tableMessages, {
      'message_id': 'm1',
      'conversation_id': 'conv-1',
      'role': 'user',
      'content': 'Am I inside my budget?',
      'created_at': '2026-12-12T09:00:00.000',
    });
    final rows = await db.query(ConversationDb.tableMessages);
    expect(rows, hasLength(1));
    expect(rows.single['tool_calls_json'], isNull);
  });

  test('upgrades from v1: legacy expenses all land on a valid tag', () async {
    await buildLegacy(
      1,
      seed: (db) async {
        await _insertLegacyExpense(db, id: 'e1', category: 'food');
        await _insertLegacyExpense(db, id: 'e2', category: 'nonsense');
      },
    );

    final db = await openUpgraded();

    expect(await db.getVersion(), ExpenseDb.schemaVersion);
    expect(await _tagIdFor(db, 'e1'), 'tag_food');
    expect(await _tagIdFor(db, 'e2'), 'tag_$kSystemTagSlug');
    await _expectEveryExpenseHasAValidTag(db);
  });

  test('upgrades from v5: tags assigned, targets become group budgets, '
      'recurring rows default to expenses', () async {
    await buildLegacy(
      5,
      seed: (db) async {
        await _insertLegacyExpense(db, id: 'e1', category: 'food');
        await _insertLegacyExpense(db, id: 'e2', category: 'travel');
        await _insertLegacyExpense(db, id: 'e3', category: 'work');
        await _insertLegacyExpense(db, id: 'e4', category: '');

        await db.insert('category_targets', {
          'category': 'food',
          'target': 4000.0,
        });
        await db.insert('category_targets', {
          'category': 'travel',
          'target': 1000.0,
        });
        await db.insert('category_targets', {
          'category': 'work',
          'target': 2000.0,
        });

        await _insertPreV7Recurring(db, id: 'r1', name: 'Rent');
      },
    );

    final db = await openUpgraded();

    expect(await db.getVersion(), ExpenseDb.schemaVersion);

    expect(await _tagIdFor(db, 'e1'), 'tag_food');
    expect(await _tagIdFor(db, 'e2'), 'tag_travel');
    expect(await _tagIdFor(db, 'e3'), 'tag_work');
    expect(await _tagIdFor(db, 'e4'), 'tag_$kSystemTagSlug');
    await _expectEveryExpenseHasAValidTag(db);

    // food and travel both sit in Lifestyle, so their targets add up there;
    // work is in Growth on its own.
    expect(await _groupBudget(db, 'group_lifestyle'), 5000.0);
    expect(await _groupBudget(db, 'group_growth'), 2000.0);
    // A group with no legacy target keeps its zero default.
    expect(await _groupBudget(db, 'group_essentials'), 0.0);

    final recurring = await db.query(RecurringExpenseDb.tableRecurring);
    expect(recurring, hasLength(1));
    expect(recurring.single['is_expense'], 1);
  });

  test(
    'upgrades from v6: direction column added, taxonomy left alone',
    () async {
      await buildLegacy(
        6,
        seed: (db) async {
          // A user who had already edited the taxonomy.
          await db.update(
            CategoryDb.tableGroups,
            {'budget': 7500.0, 'name': 'Needs'},
            where: 'group_id = ?',
            whereArgs: ['group_essentials'],
          );
          await db.delete(
            CategoryDb.tableTags,
            where: 'tag_id = ?',
            whereArgs: ['tag_travel'],
          );
          await _insertPreV7Recurring(db, id: 'r1', name: 'Rent');
          await _insertPreV7Recurring(db, id: 'r2', name: 'Internet');
        },
      );

      final db = await openUpgraded();

      expect(await db.getVersion(), ExpenseDb.schemaVersion);

      final recurring = await db.query(
        RecurringExpenseDb.tableRecurring,
        orderBy: 'id ASC',
      );
      expect(recurring.map((row) => row['is_expense']), everyElement(1));

      final essentials = await db.query(
        CategoryDb.tableGroups,
        where: 'group_id = ?',
        whereArgs: ['group_essentials'],
      );
      expect(essentials.single['name'], 'Needs');
      expect(essentials.single['budget'], 7500.0);

      // Nothing re-seeded the taxonomy over the user's edits.
      expect(await db.query(CategoryDb.tableGroups), hasLength(4));
      final tags = await db.query(CategoryDb.tableTags);
      expect(tags.map((row) => row['tag_id']), isNot(contains('tag_travel')));
    },
  );

  test('opening a v7 database changes nothing', () async {
    await buildLegacy(
      7,
      seed: (db) async {
        await _insertLegacyExpense(db, id: 'e1', category: 'tag_food');
        await db.update(
          'expenses',
          {'tag_id': 'tag_food'},
          where: 'id = ?',
          whereArgs: ['e1'],
        );
        await db.insert(RecurringExpenseDb.tableRecurring, {
          'id': 'r1',
          'name': 'Stipend',
          'amount': 12000.0,
          'due_date': '2026-01-05T00:00:00.000',
          'is_pending': 1,
          'is_monthly': 1,
          'created_at': '2025-12-01T00:00:00.000',
          'is_expense': 0,
        });
      },
    );

    final db = await openUpgraded();

    expect(await db.getVersion(), ExpenseDb.schemaVersion);
    expect(await _tagIdFor(db, 'e1'), 'tag_food');

    // Income stays income: the v7 step must not rewrite existing rows.
    final recurring = await db.query(RecurringExpenseDb.tableRecurring);
    expect(recurring.single['is_expense'], 0);
  });

  test('migrate refuses a version it has no step for', () async {
    final db = await factory.openDatabase(
      p.join(tempDir.path, 'bare.db'),
      options: OpenDatabaseOptions(version: 1),
    );
    addTearDown(db.close);

    expect(
      () => ExpenseDb.migrate(
        db,
        ExpenseDb.schemaVersion,
        ExpenseDb.schemaVersion + 1,
      ),
      throwsStateError,
    );
  });
}

/// Puts `recurring_expenses` back into its pre-version-7 shape.
///
/// `RecurringExpenseDb.createTables` now includes `is_expense`, so a database
/// built from today's code does not reproduce what version 5 and 6 installs
/// actually had on disk — and the version 7 step would never run.
Future<void> _restorePreV7Recurring(Database db) async {
  await db.execute('DROP TABLE IF EXISTS ${RecurringExpenseDb.tableRecurring}');
  await db.execute('''
    CREATE TABLE ${RecurringExpenseDb.tableRecurring} (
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
}

Future<void> _insertPreV7Recurring(
  Database db, {
  required String id,
  required String name,
  double amount = 1500,
}) async {
  await db.insert(RecurringExpenseDb.tableRecurring, {
    'id': id,
    'name': name,
    'amount': amount,
    'due_date': '2026-01-05T00:00:00.000',
    'is_pending': 1,
    'is_monthly': 1,
    'created_at': '2025-12-01T00:00:00.000',
  });
}

Future<void> _insertLegacyExpense(
  Database db, {
  required String id,
  required String category,
  double amount = 250,
}) async {
  await db.insert('expenses', {
    'id': id,
    'title': 'Legacy $id',
    'amount': amount,
    'date': '2025-12-01T00:00:00.000',
    'category': category,
  });
}

Future<String?> _tagIdFor(Database db, String expenseId) async {
  final rows = await db.query(
    'expenses',
    columns: const ['tag_id'],
    where: 'id = ?',
    whereArgs: [expenseId],
  );
  return rows.single['tag_id'] as String?;
}

Future<double> _groupBudget(Database db, String groupId) async {
  final rows = await db.query(
    CategoryDb.tableGroups,
    columns: const ['budget'],
    where: 'group_id = ?',
    whereArgs: [groupId],
  );
  return (rows.single['budget'] as num).toDouble();
}

/// No expense may be left pointing at nothing, or at a tag that is gone.
Future<void> _expectEveryExpenseHasAValidTag(Database db) async {
  final orphans = await db.rawQuery('''
    SELECT e.id
    FROM expenses e
    LEFT JOIN ${CategoryDb.tableTags} t ON t.tag_id = e.tag_id
    WHERE e.tag_id IS NULL OR t.tag_id IS NULL
  ''');
  expect(orphans, isEmpty);
}

Future<bool> _tableExists(Database db, String table) async {
  final rows = await db.rawQuery(
    "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
    [table],
  );
  return rows.isNotEmpty;
}
