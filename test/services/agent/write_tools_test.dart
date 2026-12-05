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

/// C8: the agent can record things, and only with somebody's say-so.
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

  group('a write tool does not write', () {
    test('calling it changes nothing and says so', () async {
      final data = await call('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
      });

      expect(data['requires_confirmation'], isTrue);
      expect(data['confirmation_id'], 'w1');
      expect((data['preview']! as Map)['amount'], 60);
      expect(data['note'], contains('cannot confirm it yourself'));

      expect(await expenseCount(), 0, reason: 'nothing may be written yet');
      expect(await actions(), isEmpty);
      expect(gate.pending, hasLength(1));
    });

    test('there is no argument that makes it write', () async {
      // The hole this design exists to close: a model that sends the flag
      // itself must still not be able to commit.
      await call('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
        'confirm': true,
      });

      expect(await expenseCount(), 0);
      expect(gate.pending, hasLength(1));
    });

    test('the preview carries every field that will be written', () async {
      final data = await call('create_expense', {
        'title': '  Chai  ',
        'amount': 60.5,
        'tag_id': 'tag_food',
        'date': '2026-12-10',
      });

      final preview = (data['preview']! as Map).cast<String, Object?>();
      expect(preview['title'], 'Chai');
      expect(preview['amount'], 60.5);
      expect(preview['tag_id'], 'tag_food');
      expect(preview['tag_name'], isNotNull);
      expect(preview['date'], '2026-12-10');
    });
  });

  group('committing', () {
    test('a confirmed expense is written, logged and attributed', () async {
      final data = await call('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
      });

      final outcome = await gate.commit(data['confirmation_id']! as String);

      expect(await expenseCount(), 1);
      expect(outcome.summary, contains('Chai'));
      expect(outcome.actionId, isNotNull);

      final logged = (await actions()).single;
      expect(logged.actor, ActionActor.agent);
      expect(logged.conversationId, 'conv-1');
      expect(logged.toolName, 'create_expense');
      expect(logged.idempotencyKey, isNotNull);
    });

    test('it undoes through the same undo the history screen uses', () async {
      final data = await call('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
      });
      final outcome = await gate.commit(data['confirmation_id']! as String);

      final undo = await ActionLog.instance.undo(outcome.actionId!);

      expect(undo.ok, isTrue, reason: undo.refusal);
      expect(await expenseCount(), 0);
    });

    test('a cancelled write leaves nothing behind', () async {
      final data = await call('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
      });

      gate.cancel(data['confirmation_id']! as String);

      expect(gate.pending, isEmpty);
      expect(await expenseCount(), 0);
      expect(await actions(), isEmpty);
    });

    test(
      'committing twice is impossible, because the first consumes it',
      () async {
        final data = await call('create_expense', {
          'title': 'Chai',
          'amount': 60,
          'tag_id': 'tag_food',
        });
        final id = data['confirmation_id']! as String;

        await gate.commit(id);

        expect(() => gate.commit(id), throwsStateError);
        expect(await expenseCount(), 1);
      },
    );
  });

  group('asking twice', () {
    test('the same write in one turn is one card', () async {
      final first = await call('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
      });
      final second = await call('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
      });

      expect(second['confirmation_id'], first['confirmation_id']);
      expect(gate.pending, hasLength(1));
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

      expect(gate.pending, hasLength(2));
    });

    test('asking again after it committed is told it is done', () async {
      final first = await call('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
      });
      await gate.commit(first['confirmation_id']! as String);

      final again = await call('create_expense', {
        'title': 'Chai',
        'amount': 60,
        'tag_id': 'tag_food',
      });

      expect(again['already_done'], isTrue);
      expect(gate.pending, isEmpty);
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
    test('a bill is previewed and written', () async {
      final data = await call('create_recurring', {
        'name': 'Netflix',
        'amount': 199,
        'due_date': '2026-12-20',
      });
      expect((data['preview']! as Map)['monthly'], isTrue);

      await gate.commit(data['confirmation_id']! as String);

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

      expect((data['preview']! as Map)['new_person'], isTrue);
      await gate.commit(data['confirmation_id']! as String);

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

    test('marking a bill paid changes it, once confirmed', () async {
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
      expect((data['preview']! as Map)['name'], 'Rent');

      await gate.commit(data['confirmation_id']! as String);

      final saved = await RecurringExpenseDb.instance.getAll();
      expect(saved.single.isPending, isFalse);
    });

    test('a bill already paid is not offered again', () async {
      final entry = RecurringExpense.create(
        name: 'Rent',
        amount: 12000,
        dueDate: DateTime(2026, 12, 20),
        isMonthly: true,
      );
      await RecurringExpenseDb.instance.insert(entry);
      final first = await call('mark_recurring_paid', {
        'recurring_id': entry.id,
      });
      await gate.commit(first['confirmation_id']! as String);

      final again = await call('mark_recurring_paid', {
        'recurring_id': entry.id,
      });

      expect(again['already_done'], isTrue);
      expect(gate.pending, isEmpty);
    });

    test('settling a loan changes it, once confirmed', () async {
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
      expect((data['preview']! as Map)['person_name'], 'Ramesh');

      await gate.commit(data['confirmation_id']! as String);

      final saved = await LoanDb.instance.getLoans();
      expect(saved.single.isPending, isFalse);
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
