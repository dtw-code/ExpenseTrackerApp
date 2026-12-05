import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/data/action_log_db.dart';
import 'package:expense_tracker/data/category_db.dart';
import 'package:expense_tracker/data/category_repository.dart';
import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/data/loan_db.dart';
import 'package:expense_tracker/data/loan_repository.dart';
import 'package:expense_tracker/data/recurring_expense_db.dart';
import 'package:expense_tracker/models/agent_action.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/models/recurring_expense.dart';
import 'package:expense_tracker/services/action_log.dart';

void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory tempDir;
  late ActionLog log;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('action_log');
    await ExpenseDb.instance.configure(
      factory: factory,
      path: p.join(tempDir.path, ExpenseDb.dbName),
    );
    log = ActionLog.instance;
  });

  tearDown(() async {
    await ExpenseDb.instance.configure();
    try {
      await tempDir.delete(recursive: true);
    } on FileSystemException {
      // Windows may still hold the file; the temp dir is disposable.
    }
  });

  Future<List<AgentAction>> history() => log.recent();

  Future<Map<String, Object?>?> rowById(
    String table,
    String idColumn,
    String id,
  ) async {
    final db = await ExpenseDb.instance.database;
    final rows = await db.query(
      table,
      where: '$idColumn = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  group('the table arrives with the schema', () {
    test('a fresh database is current and has agent_actions', () async {
      final db = await ExpenseDb.instance.database;
      // The table arrived at version 8; later versions must keep it.
      expect(await db.getVersion(), ExpenseDb.schemaVersion);
      expect(ExpenseDb.schemaVersion, greaterThanOrEqualTo(8));

      final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name = ?",
        [ActionLogDb.tableActions],
      );
      expect(tables, isNotEmpty);
    });

    test('upgrading a version 7 database adds it', () async {
      await ExpenseDb.instance.close();
      final path = p.join(tempDir.path, 'legacy.db');
      final legacy = await factory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 7,
          onCreate: (db, version) => ExpenseDb.migrate(db, 0, version),
        ),
      );
      await legacy.close();

      await ExpenseDb.instance.configure(factory: factory, path: path);
      final db = await ExpenseDb.instance.database;

      expect(await db.getVersion(), ExpenseDb.schemaVersion);
      expect(await log.recent(), isEmpty);
    });
  });

  group('one entry per write', () {
    test('creating an expense logs a create that undo removes', () async {
      final repository = ExpenseRepository();
      final expense = await repository.createExpense(
        title: 'Chai',
        amount: 60,
        date: DateTime(2026, 12, 3),
        tagId: 'tag_food',
      );

      final entries = await history();
      expect(entries, hasLength(1));
      final action = entries.single;
      expect(action.toolName, 'create_expense');
      expect(action.actor, ActionActor.user);
      expect(action.kind, ActionKind.create);
      expect(action.targetIds, [expense.id]);
      expect(action.summary, 'Added "Chai" for Rs 60');
      expect(action.before, isNull);
      expect(action.after!.single['title'], 'Chai');

      final result = await log.undo(action.actionId);
      expect(result.ok, isTrue);
      expect(await rowById('expenses', 'id', expense.id), isNull);
      expect((await log.byId(action.actionId))!.isUndone, isTrue);
    });

    test('editing an expense logs an update that undo reverses', () async {
      final repository = ExpenseRepository();
      final expense = await repository.createExpense(
        title: 'Chai',
        amount: 60,
        date: DateTime(2026, 12, 3),
        tagId: 'tag_food',
      );

      await repository.updateExpense(
        expense.copyWith(title: 'Chai and samosa', amount: 95),
      );

      final action = (await history()).first;
      expect(action.toolName, 'update_expense');
      expect(action.kind, ActionKind.update);
      expect(action.before!.single['amount'], 60);
      expect(action.after!.single['amount'], 95);

      expect((await log.undo(action.actionId)).ok, isTrue);
      final row = await rowById('expenses', 'id', expense.id);
      expect(row!['title'], 'Chai');
      expect(row['amount'], 60);
    });

    test('deleting an expense logs a delete that undo re-inserts', () async {
      final repository = ExpenseRepository();
      final expense = await repository.createExpense(
        title: 'Chai',
        amount: 60,
        date: DateTime(2026, 12, 3),
        tagId: 'tag_food',
      );
      await repository.deleteExpense(expense);

      final action = (await history()).first;
      expect(action.toolName, 'delete_expense');
      expect(action.kind, ActionKind.delete);
      expect(await rowById('expenses', 'id', expense.id), isNull);

      expect((await log.undo(action.actionId)).ok, isTrue);
      final row = await rowById('expenses', 'id', expense.id);
      expect(row!['title'], 'Chai');
      expect(row['tag_id'], 'tag_food');
    });

    test('a bulk retag is one entry covering every row', () async {
      final repository = ExpenseRepository();
      final first = await repository.createExpense(
        title: 'Bus',
        amount: 20,
        date: DateTime(2026, 12, 3),
        tagId: 'tag_other',
      );
      final second = await repository.createExpense(
        title: 'Auto',
        amount: 40,
        date: DateTime(2026, 12, 4),
        tagId: 'tag_other',
      );

      await repository.retagExpenses([first, second], 'tag_transport');

      final action = (await history()).first;
      expect(action.toolName, 'retag_expenses');
      expect(action.summary, 'Re-tagged 2 expenses');
      expect(action.targetIds, containsAll([first.id, second.id]));
      expect(
        action.after!.every((row) => row['tag_id'] == 'tag_transport'),
        isTrue,
      );

      expect((await log.undo(action.actionId)).ok, isTrue);
      expect(
        (await rowById('expenses', 'id', first.id))!['tag_id'],
        'tag_other',
      );
      expect(
        (await rowById('expenses', 'id', second.id))!['tag_id'],
        'tag_other',
      );
    });

    test('a recurring write logs against its own table', () async {
      final entry = RecurringExpense(
        id: 'r1',
        name: 'Hostel rent',
        amount: 5500,
        dueDate: DateTime(2026, 12, 20),
        isPending: true,
        isMonthly: true,
        createdAt: DateTime(2026, 11, 1),
      );

      await log.record(
        toolName: 'create_recurring',
        summary: 'Added bill "Hostel rent" for ${rupees(5500)}',
        table: ActionLog.tableRecurring,
        ids: [entry.id],
        mutate: (txn) =>
            RecurringExpenseDb.instance.insert(entry, executor: txn),
      );

      final action = (await history()).single;
      expect(action.targetTable, RecurringExpenseDb.tableRecurring);
      expect(action.summary, 'Added bill "Hostel rent" for Rs 5500');

      expect((await log.undo(action.actionId)).ok, isTrue);
      expect(
        await rowById(RecurringExpenseDb.tableRecurring, 'id', 'r1'),
        isNull,
      );
    });
  });

  group('composite actions', () {
    test('a new loan logs person, loan and score under one batch', () async {
      final loan = await LoanRepository().createLoan(
        personName: 'Rahul',
        amount: 3000,
        type: LoanType.lend,
        dueDate: DateTime(2026, 12, 18),
      );

      final entries = await history();
      expect(entries, hasLength(3));
      expect(
        entries.map((entry) => entry.toolName),
        containsAll(['create_person', 'create_loan', 'recompute_credit_score']),
      );

      final batchIds = entries.map((entry) => entry.batchId).toSet();
      expect(batchIds, hasLength(1));
      expect(batchIds.single, isNotNull);

      // Undoing any one of them reverses the whole thing.
      final result = await log.undo(
        entries.firstWhere((entry) => entry.toolName == 'create_loan').actionId,
      );
      expect(result.ok, isTrue);
      expect(result.entriesReversed, 3);

      expect(
        await rowById(LoanDb.tableLoans, 'trans_id', loan.transId),
        isNull,
      );
      expect(
        await rowById(LoanDb.tablePeople, 'person_id', loan.personId),
        isNull,
      );
      expect((await history()).every((entry) => entry.isUndone), isTrue);
    });

    test('settling a loan restores both the loan and the score', () async {
      final repository = LoanRepository();
      final loan = await repository.createLoan(
        personName: 'Rahul',
        amount: 3000,
        type: LoanType.lend,
        // Overdue, so settling it late moves the credit score.
        dueDate: DateTime(2020, 1, 1),
      );

      final before = (await rowById(
        LoanDb.tablePeople,
        'person_id',
        loan.personId,
      ))!['credit_score'];

      await repository.markComplete(loan, returnedOn: DateTime(2026, 12, 5));

      final after = (await rowById(
        LoanDb.tablePeople,
        'person_id',
        loan.personId,
      ))!['credit_score'];
      expect(after, isNot(before));

      final settle = (await history()).firstWhere(
        (entry) => entry.toolName == 'settle_loan',
      );
      expect((await log.undo(settle.actionId)).ok, isTrue);

      final row = (await rowById(LoanDb.tableLoans, 'trans_id', loan.transId))!;
      expect(row['actual_return_date'], isNull);
      expect(
        (await rowById(
          LoanDb.tablePeople,
          'person_id',
          loan.personId,
        ))!['credit_score'],
        before,
      );
    });

    test('deleting a tag and reshuffling its budget undo together', () async {
      final repository = CategoryRepository();
      final catalog = await repository.loadCatalog();
      final growth = catalog.groups.firstWhere(
        (group) => group.slug == 'growth',
      );
      final work = catalog
          .tagsIn(growth.groupId)
          .firstWhere((tag) => tag.slug == 'work');
      final education = catalog
          .tagsIn(growth.groupId)
          .firstWhere((tag) => tag.slug == 'education');

      await repository.deleteTag(catalog, work);

      final entries = await history();
      expect(entries, hasLength(2));
      expect(entries.map((entry) => entry.batchId).toSet(), hasLength(1));

      final afterDelete = await repository.loadCatalog();
      expect(afterDelete.tag(work.tagId), isNull);
      expect(afterDelete.tag(education.tagId)!.sharePercent, 100);

      expect((await log.undo(entries.first.actionId)).ok, isTrue);

      final restored = await repository.loadCatalog();
      expect(restored.tag(work.tagId)!.sharePercent, work.sharePercent);
      expect(
        restored.tag(education.tagId)!.sharePercent,
        education.sharePercent,
      );
    });

    test('a budget change is logged against app_settings', () async {
      final repository = CategoryRepository();
      await repository.setMonthlyBudget(9000);
      await repository.setMonthlyBudget(12000);

      final entries = await history();
      expect(entries.first.summary, 'Monthly budget set to Rs 12000');
      expect(entries.first.targetTable, CategoryDb.tableSettings);

      expect((await log.undo(entries.first.actionId)).ok, isTrue);
      expect(await CategoryDb.instance.getMonthlyBudget(), 9000);
    });
  });

  group('undo refuses what it cannot safely reverse', () {
    test('a stale action is refused and nothing moves', () async {
      final repository = ExpenseRepository();
      final expense = await repository.createExpense(
        title: 'Chai',
        amount: 60,
        date: DateTime(2026, 12, 3),
        tagId: 'tag_food',
      );
      final create = (await history()).single;

      // Someone edits the row afterwards.
      await repository.updateExpense(expense.copyWith(amount: 95));

      final result = await log.undo(create.actionId);
      expect(result.ok, isFalse);
      expect(result.refusal, contains('changed after the action'));

      // The row is untouched and the entry still stands.
      expect((await rowById('expenses', 'id', expense.id))!['amount'], 95);
      expect((await log.byId(create.actionId))!.isUndone, isFalse);
    });

    test('undoing twice is refused', () async {
      final repository = ExpenseRepository();
      final expense = await repository.createExpense(
        title: 'Chai',
        amount: 60,
        date: DateTime(2026, 12, 3),
        tagId: 'tag_food',
      );
      final action = (await history()).single;

      expect((await log.undo(action.actionId)).ok, isTrue);
      final second = await log.undo(action.actionId);
      expect(second.ok, isFalse);
      expect(second.refusal, contains('already been undone'));
      expect(await rowById('expenses', 'id', expense.id), isNull);
    });

    test('an unknown action is refused', () async {
      final result = await log.undo('not-an-action');
      expect(result.ok, isFalse);
      expect(result.refusal, contains('no longer recorded'));
    });

    test('a batch is refused as a whole when one entry is stale', () async {
      final repository = LoanRepository();
      final loan = await repository.createLoan(
        personName: 'Rahul',
        amount: 3000,
        type: LoanType.lend,
        dueDate: DateTime(2026, 12, 18),
      );

      // Change the loan row behind the log's back.
      final db = await ExpenseDb.instance.database;
      await db.update(
        LoanDb.tableLoans,
        {'amount': 4000.0},
        where: 'trans_id = ?',
        whereArgs: [loan.transId],
      );

      final create = (await history()).firstWhere(
        (entry) => entry.toolName == 'create_loan',
      );
      final result = await log.undo(create.actionId);
      expect(result.ok, isFalse);

      // Not one row of the batch was reversed.
      expect(
        await rowById(LoanDb.tablePeople, 'person_id', loan.personId),
        isNotNull,
      );
      expect((await history()).every((entry) => !entry.isUndone), isTrue);
    });
  });

  group('what stays out of the history', () {
    test('reads log nothing', () async {
      final repository = ExpenseRepository();
      await repository.loadMonthExpenses(DateTime(2026, 12));
      await repository.loadAvailableMonths();
      await CategoryRepository().loadCatalog();

      expect(await history(), isEmpty);
    });

    test(
      'the taxonomy revision bump is part of its action, not its own',
      () async {
        await CategoryRepository().setMonthlyBudget(9000);

        final entries = await history();
        expect(entries, hasLength(1));
        // The counter moved all the same.
        expect(await CategoryDb.instance.getTaxonomyRevision(), greaterThan(0));
      },
    );
  });

  group('the log survives a crash in the middle', () {
    test('a failed mutation writes neither the change nor the entry', () async {
      final expense = Expense(
        id: 'e1',
        title: 'Chai',
        amount: 60,
        date: DateTime(2026, 12, 3),
        tagId: 'tag_food',
      );

      await expectLater(
        log.record(
          toolName: 'create_expense',
          summary: 'Added "Chai"',
          table: ActionLog.tableExpenses,
          ids: [expense.id],
          mutate: (txn) async {
            await ExpenseDb.instance.insertExpense(expense, executor: txn);
            throw StateError('something went wrong after the write');
          },
        ),
        throwsStateError,
      );

      expect(await rowById('expenses', 'id', 'e1'), isNull);
      expect(await history(), isEmpty);
    });
  });
}
