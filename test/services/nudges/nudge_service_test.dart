import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/data/category_repository.dart';
import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/data/loan_db.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/models/person.dart';
import 'package:expense_tracker/services/agent/transport/agent_settings.dart';
import 'package:expense_tracker/services/nudges/nudge.dart';
import 'package:expense_tracker/services/nudges/nudge_service.dart';

/// The half that touches a database: what it reads, and that nothing is
/// sent until somebody turns it on.
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  final now = DateTime(2026, 12, 12, 9);

  late Directory tempDir;
  late RecordedNudgeDelivery delivery;
  late NudgeSettings settings;
  late NudgeService service;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('nudges');
    await ExpenseDb.instance.configure(
      factory: factory,
      path: p.join(tempDir.path, ExpenseDb.dbName),
    );
    delivery = RecordedNudgeDelivery();
    settings = NudgeSettings(store: MemorySettingsStore());
    service = NudgeService(
      settings: settings,
      delivery: delivery,
      clock: () => now,
    );

    await CategoryRepository().setMonthlyBudget(30000);
  });

  tearDown(() async {
    await ExpenseDb.instance.configure();
    try {
      await tempDir.delete(recursive: true);
    } on FileSystemException {
      // Windows may still hold the file; the temp dir is disposable.
    }
  });

  group('off until asked', () {
    test('every kind starts off', () async {
      for (final kind in NudgeKind.values) {
        expect(await settings.isOn(kind), isFalse, reason: kind.name);
      }
      expect(await settings.enabled(), isEmpty);
    });

    test('a sync with nothing on schedules nothing', () async {
      final planned = await service.sync();

      expect(planned, isEmpty);
      expect(delivery.scheduled, isEmpty);
      // It still clears what it owns, so turning everything off actually
      // stops the ones already scheduled.
      expect(delivery.cancellations, 1);
    });

    test('turning one on schedules that one', () async {
      await settings.setOn(NudgeKind.morningDigest, true);

      final planned = await service.sync();

      expect(planned.map((nudge) => nudge.kind), [NudgeKind.morningDigest]);
      expect(delivery.scheduled.single.id, 40001);
    });

    test('turning it off again leaves nothing scheduled', () async {
      await settings.setOn(NudgeKind.morningDigest, true);
      await service.sync();

      await settings.setOn(NudgeKind.morningDigest, false);
      await service.sync();

      expect(delivery.scheduled, isEmpty);
    });

    test('syncing twice does not pile up', () async {
      await settings.setOn(NudgeKind.morningDigest, true);
      await settings.setOn(NudgeKind.monthEnd, true);

      await service.sync();
      await service.sync();

      expect(delivery.scheduled, hasLength(2));
      expect(delivery.scheduled.map((nudge) => nudge.id).toSet(), hasLength(2));
    });
  });

  group('what it reads', () {
    test('unfiled imports are counted from the fallback tag', () async {
      final catalog = await CategoryRepository().loadCatalog();
      final systemTagId = catalog.systemTag!.tagId;
      final expenses = ExpenseRepository();

      await expenses.insertExpense(
        Expense(
          id: 'import-1',
          title: 'UPI debit',
          amount: 410,
          date: DateTime(2026, 12, 6),
          tagId: systemTagId,
          sourceType: 'sms',
        ),
      );
      await expenses.createExpense(
        title: 'Lunch',
        amount: 220,
        date: DateTime(2026, 12, 6),
        tagId: 'tag_food',
      );

      final data = await service.readData(now);

      expect(data.unreviewedImports, 1, reason: 'the typed one is filed');
    });

    test('only money lent out and still open is carried', () async {
      final ramesh = Person.create('Ramesh');
      await LoanDb.instance.insertPerson(ramesh);
      await LoanDb.instance.insertLoan(
        Loan.create(
          personId: ramesh.personId,
          personName: ramesh.name,
          amount: 2000,
          type: LoanType.lend,
          dueDate: DateTime(2026, 12, 1),
          createdAt: DateTime(2026, 11, 20),
        ),
      );
      await LoanDb.instance.insertLoan(
        Loan.create(
          personId: ramesh.personId,
          personName: ramesh.name,
          amount: 500,
          type: LoanType.borrow,
          dueDate: DateTime(2026, 12, 2),
          createdAt: DateTime(2026, 11, 20),
        ),
      );

      final data = await service.readData(now);

      expect(data.openLends, hasLength(1));
      expect(data.openLends.single.type, LoanType.lend);
    });

    test('the two weeks are split at Monday', () async {
      final expenses = ExpenseRepository();
      // 12 Dec 2026 is a Saturday, so this week began on the 7th.
      await expenses.createExpense(
        title: 'This week',
        amount: 300,
        date: DateTime(2026, 12, 8),
        tagId: 'tag_food',
      );
      await expenses.createExpense(
        title: 'Last week',
        amount: 100,
        date: DateTime(2026, 12, 3),
        tagId: 'tag_food',
      );

      final data = await service.readData(now);

      expect(data.thisWeekByGroup.values.fold<double>(0, (a, b) => a + b), 300);
      expect(data.lastWeekByGroup.values.fold<double>(0, (a, b) => a + b), 100);
    });

    test('a loan past its date becomes the question it should', () async {
      final ramesh = Person.create('Ramesh');
      await LoanDb.instance.insertPerson(ramesh);
      await LoanDb.instance.insertLoan(
        Loan.create(
          personId: ramesh.personId,
          personName: ramesh.name,
          amount: 2000,
          type: LoanType.lend,
          dueDate: DateTime(2026, 12, 1),
          createdAt: DateTime(2026, 11, 20),
        ),
      );
      await settings.setOn(NudgeKind.loanDue, true);

      final planned = await service.sync();

      expect(planned.single.body, contains('Did Ramesh pay you back?'));
    });
  });

  group('sending one now', () {
    test('it goes out with the text it would have had', () async {
      final sent = await service.fireNow(NudgeKind.morningDigest);

      expect(sent, isNotNull);
      expect(delivery.shown.single.body, sent!.body);
      expect(sent.body, contains('Rs 30000'));
    });

    test('it does not need the switch to be on', () async {
      // The point of the button is to see what it would say before
      // agreeing to receive it.
      expect(await settings.isOn(NudgeKind.morningDigest), isFalse);
      expect(await service.fireNow(NudgeKind.morningDigest), isNotNull);
    });

    test('nothing to say sends nothing', () async {
      final sent = await service.fireNow(NudgeKind.importsWaiting);

      expect(sent, isNull);
      expect(delivery.shown, isEmpty);
    });
  });
}
