import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/data/action_log_db.dart';
import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/data/loan_db.dart';
import 'package:expense_tracker/data/recurring_expense_db.dart';
import 'package:expense_tracker/models/agent_action.dart';
import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/models/person.dart';
import 'package:expense_tracker/models/recurring_expense.dart';
import 'package:expense_tracker/services/action_log.dart';
import 'package:expense_tracker/services/agent/agent_tool.dart';
import 'package:expense_tracker/services/agent/tool_registry.dart';
import 'package:expense_tracker/services/agent/tools/expense_tools.dart';
import 'package:expense_tracker/services/agent/tools/ledger_tools.dart';
import 'package:expense_tracker/services/agent/tools/write_tools.dart';
import 'package:expense_tracker/services/agent/write_gate.dart';

/// The agent recording things: what it may write on its own, and what it
/// may only propose.
///
/// Built for C8, when everything waited for a tap. The split came later:
/// a write that only adds runs at once and is undoable, a write that
/// changes or removes an existing record still waits. Both halves are
/// here, and `write_gate.dart` says why the line is where it is.
void main() {
  // Recording a bill re-schedules its reminder, which reaches for the
  // notification plugin. Nothing here is testing notifications, so the
  // channels are answered with nothing rather than left to assert.
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final channel in const [
    'dexterous.com/flutter/local_notifications',
    'flutter_timezone',
  ]) {
    messenger.setMockMethodCallHandler(MethodChannel(channel), (call) async {
      switch (call.method) {
        case 'getLocalTimezone':
          return 'UTC';
        case 'initialize':
        case 'requestNotificationsPermission':
        case 'requestExactAlarmsPermission':
        case 'areNotificationsEnabled':
        case 'canScheduleExactNotifications':
          return true;
        default:
          // Anything that reads a list of scheduled notifications; a void
          // call ignores it.
          return <dynamic>[];
      }
    });
  }

  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  final now = DateTime(2026, 12, 12, 12);

  late Directory tempDir;
  late ToolRegistry registry;
  late WriteGate gate;
  late int idCounter;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('write_tools');
    await ExpenseDb.instance.configure(
      factory: factory,
      path: p.join(tempDir.path, ExpenseDb.dbName),
    );
    gate = WriteGate();
    idCounter = 0;
    registry = ToolRegistry(
      expenses: ExpenseToolDeps(clock: () => now),
      ledger: LedgerToolDeps(clock: () => now),
      writes: WriteToolDeps(
        gate: gate,
        clock: () => now,
        newId: () => 'w${++idCounter}',
      )..conversationId = 'conv-1',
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

  Future<Map<String, Object?>> call(
    String name, [
    Map<String, Object?>? args,
  ]) async {
    final result = await registry.invoke(name, args);
    expect(result.ok, isTrue, reason: '$name: ${result.error}');
    return result.data;
  }

  Future<ToolError> failing(String name, [Map<String, Object?>? args]) async {
    final result = await registry.invoke(name, args);
    expect(result.ok, isFalse, reason: '$name was expected to fail');
    return result.error!;
  }

  Future<List<AgentAction>> actions() => ActionLogDb.instance.recent();

  Future<int> expenseCount() async {
    final db = await ExpenseDb.instance.database;
    final rows = await db.query('expenses');
    return rows.length;
  }

  group('adding runs when the model asks', () {
    test('it is written, logged and attributed to the agent', () async {
      final data = await call('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
      });

      expect(data['saved'], isTrue);
      expect(data['summary'], contains('Chai'));
      expect(await expenseCount(), 1);
      expect(gate.pending, isEmpty, reason: 'no card for an addition');

      final logged = (await actions()).single;
      expect(logged.actor, ActionActor.agent);
      expect(logged.conversationId, 'conv-1');
      expect(logged.toolName, 'create_expense');
      expect(logged.idempotencyKey, isNotNull);
    });

    test('the result carries the record, field by field', () async {
      final data = await call('create_expense', {
        'title': '  Chai  ',
        'amount': 60.5,
        'tag_id': 'tag_food',
        'date': '2026-12-10',
      });

      // The model has to tell the user what was recorded, so it is given
      // the record rather than left to repeat its own arguments back.
      final record = (data['record']! as Map).cast<String, Object?>();
      expect(record['title'], 'Chai');
      expect(record['amount'], 60.5);
      expect(record['tag_id'], 'tag_food');
      expect(record['tag_name'], isNotNull);
      expect(record['date'], '2026-12-10');
      expect(data['note'], contains('undo'));
    });

    test('the chat has an Undo for it the moment it lands', () async {
      await call('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
      });

      // This is the whole reason it is safe to skip the card: the gate
      // publishes what ran, and the chat offers to put it back.
      final outcome = gate.lastOutcome;
      expect(outcome, isNotNull);
      expect(outcome!.summary, contains('Chai'));
      expect(outcome.actionId, isNotNull);
    });

    test('it undoes through the same undo the history screen uses', () async {
      await call('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
      });

      final undo = await ActionLog.instance.undo(gate.lastOutcome!.actionId!);

      expect(undo.ok, isTrue, reason: undo.refusal);
      expect(await expenseCount(), 0);
    });
  });

  group('a pile of records still waits for the user', () {
    /// A bulk re-tag: it reaches rows the user is not looking at, so it is
    /// the kind that asks first.
    Future<List<String>> seedTwo() async {
      final ids = <String>[];
      for (final day in [6, 7]) {
        final expense = await ExpenseRepository().createExpense(
          title: 'UPI debit $day',
          amount: 400 + day.toDouble(),
          date: DateTime(2026, 12, day),
          tagId: 'tag_food',
        );
        ids.add(expense.id);
      }
      return ids;
    }

    Future<String> tagOf(String id) async {
      final all = await ExpenseRepository().loadAllExpenses();
      return all.firstWhere((expense) => expense.id == id).tagId;
    }

    test('calling it changes nothing and says so', () async {
      final ids = await seedTwo();

      final data = await call('retag_expenses', {
        'expense_ids': ids,
        'tag_id': 'tag_travel',
      });

      expect(data['requires_confirmation'], isTrue);
      expect(data['confirmation_id'], 'w1');
      expect((data['preview']! as Map)['count'], 2);
      expect(data['note'], contains('cannot confirm it yourself'));

      expect(await tagOf(ids.first), 'tag_food');
      expect(gate.pending, hasLength(1));
    });

    test('there is no argument that makes it write', () async {
      // The hole this design exists to close: a model that sends the flag
      // itself must still not be able to commit.
      final ids = await seedTwo();

      await call('retag_expenses', {
        'expense_ids': ids,
        'tag_id': 'tag_travel',
        'confirm': true,
        'skip_confirmation': true,
      });

      expect(await tagOf(ids.first), 'tag_food');
      expect(gate.pending, hasLength(1));
    });

    test('a cancelled write leaves nothing behind', () async {
      final ids = await seedTwo();
      final data = await call('retag_expenses', {
        'expense_ids': ids,
        'tag_id': 'tag_travel',
      });

      gate.cancel(data['confirmation_id']! as String);

      expect(gate.pending, isEmpty);
      expect(await tagOf(ids.first), 'tag_food');
    });

    test(
      'committing twice is impossible, because the first consumes it',
      () async {
        final ids = await seedTwo();
        final data = await call('retag_expenses', {
          'expense_ids': ids,
          'tag_id': 'tag_travel',
        });
        final id = data['confirmation_id']! as String;

        await gate.commit(id);

        expect(() => gate.commit(id), throwsStateError);
        expect(await tagOf(ids.first), 'tag_travel');
      },
    );
  });

  group('asking twice', () {
    test('the same write twice in one turn happens once', () async {
      await call('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
      });
      final second = await call('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
      });

      // Now that the write runs on the first call, this is the thing that
      // keeps a model repeating itself from charging somebody twice.
      expect(second['already_done'], isTrue);
      expect(await expenseCount(), 1);
    });

    test('a different amount is a different write', () async {
      await call('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
      });
      await call('create_expense', {
        'title': 'Chai',
        'amount': 70,
        'tag_id': 'tag_food',
      });

      expect(await expenseCount(), 2);
    });

    test('asking again in a later turn is told it is done', () async {
      await call('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
      });

      final again = await call('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
      });

      expect(again['already_done'], isTrue);
      expect(again['summary'], contains('Chai'));
      expect(await expenseCount(), 1, reason: 'one record, not two');
    });

    test(
      'the database refuses a repeat even with the gate forgotten',
      () async {
        // The gate is memory; a restart empties it. The unique index is what
        // holds afterwards.
        final key = idempotencyKeyFor(
          conversationId: 'conv-1',
          turn: 1,
          toolName: 'create_expense',
          arguments: const {'title': 'Chai'},
        );

        Future<void> write() => ActionLog.asAgent(
          'conv-1',
          () => ExpenseRepository().createExpense(
            title: 'Chai',
            amount: 60,
            date: now,
            tagId: 'tag_food',
          ),
          idempotencyKey: key,
        );

        await write();
        await expectLater(write(), throwsA(isA<Object>()));

        expect(await expenseCount(), 1, reason: 'the second was rolled back');
      },
    );
  });

  group('what a write tool refuses before anyone sees a card', () {
    test('an unknown tag, because the record would quietly be wrong', () async {
      final error = await failing('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_nonsense',
      });

      expect(error.code, 'not_found');
      expect(error.field, 'tag_id');
      expect(gate.pending, isEmpty);
    });

    test('an amount of zero or less', () async {
      expect(
        (await failing('create_expense', {
          'title': 'Chai',
          'amount': 0,
          'tag_id': 'tag_food',
        })).field,
        'amount',
      );
      expect(
        (await failing('create_expense', {
          'title': 'Chai',
          'amount': -5,
          'tag_id': 'tag_food',
        })).field,
        'amount',
      );
    });

    test('a date in the future', () async {
      final error = await failing('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
        'date': '2027-01-01',
      });
      expect(error.field, 'date');
    });

    test('a missing required argument', () async {
      final error = await failing('create_expense', {'title': 'Chai'});
      expect(error.code, 'invalid_argument');
    });
  });

  group('the other writes', () {
    test('a bill is written as soon as it is asked for', () async {
      final data = await call('create_recurring', {
        'name': 'Netflix',
        'amount': 199,
        'due_date': '2026-12-20',
      });

      expect(data['saved'], isTrue);
      expect((data['record']! as Map)['monthly'], isTrue);

      final saved = await RecurringExpenseDb.instance.getAll();
      expect(saved.single.name, 'Netflix');
      expect((await actions()).first.actor, ActionActor.agent);
    });

    test('a loan says whether the person is new', () async {
      final data = await call('create_loan', {
        'person_name': 'Ramesh',
        'amount': 2000,
        'direction': 'lend',
        'due_date': '2026-12-22',
      });

      expect(data['saved'], isTrue);
      expect((data['record']! as Map)['new_person'], isTrue);

      final loans = await LoanDb.instance.getLoans();
      expect(loans.single.personName, 'Ramesh');
      expect(loans.single.type, LoanType.lend);
    });

    test('marking a bill paid needs an id that exists', () async {
      final error = await failing('mark_recurring_paid', {
        'recurring_id': 'nope',
      });
      expect(error.code, 'not_found');
      expect(error.field, 'recurring_id');
    });

    test('marking a bill paid changes it there and then', () async {
      final entry = RecurringExpense.create(
        name: 'Rent',
        amount: 12000,
        dueDate: DateTime(2026, 12, 20),
        isMonthly: true,
      );
      await RecurringExpenseDb.instance.insert(entry);

      final data = await call('mark_recurring_paid', {
        'recurring_id': entry.id,
      });

      expect(data['saved'], isTrue);
      expect((data['record']! as Map)['name'], 'Rent');
      expect(gate.pending, isEmpty);

      final saved = await RecurringExpenseDb.instance.getAll();
      expect(saved.single.isPending, isFalse);
    });

    test('and it goes back, which is why it needs no card', () async {
      final entry = RecurringExpense.create(
        name: 'Rent',
        amount: 12000,
        dueDate: DateTime(2026, 12, 20),
        isMonthly: true,
      );
      await RecurringExpenseDb.instance.insert(entry);
      await call('mark_recurring_paid', {'recurring_id': entry.id});

      final undo = await ActionLog.instance.undo(gate.lastOutcome!.actionId!);

      expect(undo.ok, isTrue, reason: undo.refusal);
      final saved = await RecurringExpenseDb.instance.getAll();
      expect(saved.single.isPending, isTrue);
      expect(saved.single.dueDate, entry.dueDate);
    });

    test('a bill already paid is not offered again', () async {
      final entry = RecurringExpense.create(
        name: 'Rent',
        amount: 12000,
        dueDate: DateTime(2026, 12, 20),
        isMonthly: true,
      );
      await RecurringExpenseDb.instance.insert(entry);
      await call('mark_recurring_paid', {'recurring_id': entry.id});

      final again = await call('mark_recurring_paid', {
        'recurring_id': entry.id,
      });

      expect(again['already_done'], isTrue);
      expect(gate.pending, isEmpty);
    });

    test('settling a loan changes it there and then', () async {
      final person = Person.create('Ramesh');
      await LoanDb.instance.insertPerson(person);
      final loan = Loan.create(
        personId: person.personId,
        personName: person.name,
        amount: 2000,
        type: LoanType.lend,
        dueDate: DateTime(2026, 12, 22),
        createdAt: DateTime(2026, 11, 20),
      );
      await LoanDb.instance.insertLoan(loan);

      final data = await call('mark_loan_settled', {'loan_id': loan.transId});

      expect(data['saved'], isTrue);
      expect((data['record']! as Map)['person_name'], 'Ramesh');

      final saved = await LoanDb.instance.getLoans();
      expect(saved.single.isPending, isFalse);
    });
  });

  group('the composites', () {
    Future<List<String>> seedImports(int count) async {
      final ids = <String>[];
      for (var i = 0; i < count; i++) {
        final expense = await ExpenseRepository().createExpense(
          title: 'UPI debit ${i + 1}',
          amount: 100.0 + i,
          date: DateTime(2026, 12, 1 + i),
          tagId: 'tag_travel',
        );
        ids.add(expense.id);
      }
      return ids;
    }

    group('re-tagging in bulk', () {
      test('the card lists every expense, not a count of them', () async {
        final ids = await seedImports(10);

        final data = await call('retag_expenses', {
          'expense_ids': ids,
          'tag_id': 'tag_food',
        });

        final preview = (data['preview']! as Map).cast<String, Object?>();
        expect(preview['count'], 10);
        expect(preview['expenses'], hasLength(10));
        expect(preview['expenses'], everyElement(contains('UPI debit')));
        expect(preview['new_tag'], isNotNull);
      });

      test('ten of them take one card and one confirmation', () async {
        final ids = await seedImports(10);

        final data = await call('retag_expenses', {
          'expense_ids': ids,
          'tag_id': 'tag_food',
        });
        expect(gate.pending, hasLength(1));

        await gate.commit(data['confirmation_id']! as String);

        final db = await ExpenseDb.instance.database;
        final rows = await db.query(
          'expenses',
          where: 'tag_id = ?',
          whereArgs: ['tag_food'],
        );
        expect(rows, hasLength(10));
      });

      test('one bad id refuses the whole call', () async {
        final ids = await seedImports(3);

        final error = await failing('retag_expenses', {
          'expense_ids': [...ids, 'not-an-id'],
          'tag_id': 'tag_food',
        });

        expect(error.code, 'not_found');
        expect(error.field, 'expense_ids');
        expect(gate.pending, isEmpty);

        final db = await ExpenseDb.instance.database;
        final moved = await db.query(
          'expenses',
          where: 'tag_id = ?',
          whereArgs: ['tag_food'],
        );
        expect(moved, isEmpty, reason: 'not even the good three');
      });

      test('expenses already on the tag are not offered again', () async {
        final ids = await seedImports(2);

        final again = await call('retag_expenses', {
          'expense_ids': ids,
          'tag_id': 'tag_travel',
        });

        expect(again['already_done'], isTrue);
        expect(gate.pending, isEmpty);
      });

      test('the whole re-tag undoes as one', () async {
        final ids = await seedImports(5);
        final data = await call('retag_expenses', {
          'expense_ids': ids,
          'tag_id': 'tag_food',
        });
        final outcome = await gate.commit(data['confirmation_id']! as String);

        final undo = await ActionLog.instance.undo(outcome.actionId!);

        expect(undo.ok, isTrue, reason: undo.refusal);
        final db = await ExpenseDb.instance.database;
        final back = await db.query(
          'expenses',
          where: 'tag_id = ?',
          whereArgs: ['tag_travel'],
        );
        expect(back, hasLength(5));
      });
    });

    group('splitting a bill', () {
      Future<Map<String, Object?>> splitOfThree() => call('split_expense', {
        'title': 'Biryani',
        'total_amount': 3000,
        'tag_id': 'tag_food',
        'date': '2026-12-10',
        'shares': [
          {'person_name': 'Ramesh', 'amount': 1000},
          {'person_name': 'Anita', 'amount': 1000},
        ],
      });

      test('only the user\'s share is the expense', () async {
        final data = await splitOfThree();

        final record = (data['record']! as Map).cast<String, Object?>();
        expect(record['total_paid'], 3000);
        expect(record['your_share'], 1000);
        expect(record['owed_to_you'], hasLength(2));
        expect(record['note'], contains('Only your share'));
      });

      test('it writes one expense and two loans, under one batch', () async {
        await splitOfThree();

        final db = await ExpenseDb.instance.database;
        final expenses = await db.query('expenses');
        expect(expenses, hasLength(1));
        expect(expenses.single['amount'], 1000);

        final loans = await LoanDb.instance.getLoans();
        expect(loans, hasLength(2));
        expect(loans.every((loan) => loan.type == LoanType.lend), isTrue);
        expect(loans.map((loan) => loan.amount), everyElement(1000));

        final logged = await actions();
        final batches = logged.map((entry) => entry.batchId).toSet();
        expect(batches, hasLength(1));
        expect(batches.single, isNotNull);
        expect(logged.every((e) => e.actor == ActionActor.agent), isTrue);
      });

      test('one undo puts the whole split back', () async {
        await splitOfThree();

        final undo = await ActionLog.instance.undo(gate.lastOutcome!.actionId!);

        expect(undo.ok, isTrue, reason: undo.refusal);
        expect(await expenseCount(), 0);
        expect(await LoanDb.instance.getLoans(), isEmpty);
      });

      test('shares that eat the whole bill are refused', () async {
        final error = await failing('split_expense', {
          'title': 'Biryani',
          'total_amount': 2000,
          'tag_id': 'tag_food',
          'shares': [
            {'person_name': 'Ramesh', 'amount': 1000},
            {'person_name': 'Anita', 'amount': 1000},
          ],
        });

        expect(error.field, 'shares');
        expect(error.message, contains('create_loan'));
      });

      test('a split with nobody else in it is refused', () async {
        final error = await failing('split_expense', {
          'title': 'Biryani',
          'total_amount': 2000,
          'tag_id': 'tag_food',
          'shares': <Object?>[],
        });

        expect(error.message, contains('create_expense'));
      });

      test('a share of zero is refused', () async {
        final error = await failing('split_expense', {
          'title': 'Biryani',
          'total_amount': 2000,
          'tag_id': 'tag_food',
          'shares': [
            {'person_name': 'Ramesh', 'amount': 0},
          ],
        });

        expect(error.field, 'shares');
      });
    });

    group('merging two people', () {
      Future<(Person, Person)> twoRameshes() async {
        final keep = Person.create('Ramesh');
        final duplicate = Person.create('ramesh k');
        await LoanDb.instance.insertPerson(keep);
        await LoanDb.instance.insertPerson(duplicate);
        await LoanDb.instance.insertLoan(
          Loan.create(
            personId: duplicate.personId,
            personName: duplicate.name,
            amount: 2000,
            type: LoanType.lend,
            dueDate: DateTime(2026, 12, 22),
            createdAt: DateTime(2026, 11, 20),
          ),
        );
        return (keep, duplicate);
      }

      test('the card names what disappears', () async {
        final (keep, duplicate) = await twoRameshes();

        final data = await call('merge_people', {
          'keep_person_id': keep.personId,
          'remove_person_id': duplicate.personId,
        });

        final preview = (data['preview']! as Map).cast<String, Object?>();
        expect(preview['keeping'], 'Ramesh');
        expect(preview['removing'], 'ramesh k');
        expect(preview['records_moving'], 1);
        expect(preview['still_open'], 1);
      });

      test('confirming moves the loans and removes the duplicate', () async {
        final (keep, duplicate) = await twoRameshes();
        final data = await call('merge_people', {
          'keep_person_id': keep.personId,
          'remove_person_id': duplicate.personId,
        });

        await gate.commit(data['confirmation_id']! as String);

        final people = await LoanDb.instance.getPeople();
        expect(people.map((p) => p.name), ['Ramesh']);
        final loans = await LoanDb.instance.getLoans();
        expect(loans.single.personId, keep.personId);
        expect(loans.single.personName, 'Ramesh');
      });

      test('the merge undoes as one', () async {
        final (keep, duplicate) = await twoRameshes();
        final data = await call('merge_people', {
          'keep_person_id': keep.personId,
          'remove_person_id': duplicate.personId,
        });
        final outcome = await gate.commit(data['confirmation_id']! as String);

        final undo = await ActionLog.instance.undo(outcome.actionId!);

        expect(undo.ok, isTrue, reason: undo.refusal);
        final people = await LoanDb.instance.getPeople();
        expect(people.map((p) => p.name), containsAll(['Ramesh', 'ramesh k']));
        final loans = await LoanDb.instance.getLoans();
        expect(loans.single.personId, duplicate.personId);
      });

      test('merging somebody into themselves is refused', () async {
        final (keep, _) = await twoRameshes();

        final error = await failing('merge_people', {
          'keep_person_id': keep.personId,
          'remove_person_id': keep.personId,
        });

        expect(error.code, 'invalid_argument');
      });

      test('an unknown person is refused', () async {
        final (keep, _) = await twoRameshes();

        final error = await failing('merge_people', {
          'keep_person_id': keep.personId,
          'remove_person_id': 'nobody',
        });

        expect(error.code, 'not_found');
        expect(error.field, 'remove_person_id');
      });
    });
  });

  group('which writes need a tap', () {
    test('every write tool is in one class or the other', () {
      final writes = [
        for (final tool in registry.tools)
          if (tool.kind == ToolKind.write) tool.name,
      ];
      expect(writes, hasLength(8));

      final direct = writes
          .where((name) => approvalFor(name) == WriteApproval.direct)
          .toSet();
      final confirmed = writes
          .where((name) => approvalFor(name) == WriteApproval.confirmed)
          .toSet();

      expect(direct, hasLength(6));
      expect(confirmed, hasLength(2));
      expect(direct.intersection(confirmed), isEmpty);
    });

    test('one record the user named runs on its own', () {
      expect(writesThatRunAtOnce, {
        'create_expense',
        'create_recurring',
        'create_loan',
        'split_expense',
        'mark_recurring_paid',
        'mark_loan_settled',
      });
    });

    test('anything reaching rows the user cannot see waits', () {
      for (final name in const ['retag_expenses', 'merge_people']) {
        expect(approvalFor(name), WriteApproval.confirmed, reason: name);
      }
    });

    test('a write tool nobody classified waits', () {
      // The default has to be this way round: a write added later and
      // forgotten asks the user, rather than writing on its own.
      expect(approvalFor('delete_everything'), WriteApproval.confirmed);
      expect(approvalFor(''), WriteApproval.confirmed);
    });
  });

  test('a user write is still the user\'s', () async {
    // Outside the agent zone nothing changes: the app\'s own screens write
    // as the person using them.
    await ExpenseRepository().createExpense(
      title: 'Bus',
      amount: 30,
      date: now,
      tagId: 'tag_travel',
    );

    final logged = (await actions()).single;
    expect(logged.actor, ActionActor.user);
    expect(logged.conversationId, isNull);
    expect(logged.idempotencyKey, isNull);
  });
}
