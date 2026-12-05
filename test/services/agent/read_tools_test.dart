import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/data/category_repository.dart';
import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/data/loan_db.dart';
import 'package:expense_tracker/data/recurring_expense_db.dart';
import 'package:expense_tracker/models/expense.dart';
import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/models/person.dart';
import 'package:expense_tracker/models/recurring_expense.dart';
import 'package:expense_tracker/services/agent/tool_registry.dart';
import 'package:expense_tracker/services/agent/tools/expense_tools.dart';
import 'package:expense_tracker/services/agent/tools/ledger_tools.dart';

/// Midday on 12 December 2026: 20 days left in a 31-day month, so a pace or
/// per-day figure that drifts shows up as a round number going wrong.
final fixedNow = DateTime(2026, 12, 12, 12);

void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory tempDir;
  late ToolRegistry registry;
  late ExpenseRepository expenses;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('agent_tools');
    await ExpenseDb.instance.configure(
      factory: factory,
      path: p.join(tempDir.path, ExpenseDb.dbName),
    );
    registry = ToolRegistry(
      expenses: ExpenseToolDeps(clock: () => fixedNow),
      ledger: LedgerToolDeps(clock: () => fixedNow),
    );
    expenses = ExpenseRepository();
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
    expect(result.ok, isTrue, reason: '$name failed: ${result.error?.message}');
    return result.data;
  }

  Future<Map<String, Object?>> failing(
    String name, [
    Map<String, Object?>? args,
  ]) async {
    final result = await registry.invoke(name, args);
    expect(result.ok, isFalse, reason: '$name was expected to fail');
    return result.toJson()['error']! as Map<String, Object?>;
  }

  Future<void> seedBudgets() async {
    final categories = CategoryRepository();
    final catalog = await categories.loadCatalog();
    await categories.setMonthlyBudget(9000);
    for (final group in catalog.groups) {
      await categories.setGroupBudget(group, switch (group.slug) {
        'essentials' => 6000.0,
        'lifestyle' => 3000.0,
        _ => 0.0,
      });
    }
  }

  Future<void> seedExpenses() async {
    Future<void> add(int day, double amount, String tagId, String title) {
      return expenses.createExpense(
        title: title,
        amount: amount,
        date: DateTime(2026, 12, day, 10),
        tagId: tagId,
      );
    }

    await add(2, 1200, 'tag_groceries', 'Big Bazaar');
    await add(5, 800, 'tag_groceries', 'Vegetables');
    await add(5, 300, 'tag_transport', 'Auto');
    await add(8, 1500, 'tag_food', 'Dinner out');
    await add(11, 250, 'tag_food', 'Chai and samosa');
    // Last month, so a range that stops at 30 November must not see December.
    await expenses.createExpense(
      title: 'November rent',
      amount: 11000,
      date: DateTime(2026, 11, 1, 10),
      tagId: 'tag_housing',
    );
  }

  group('get_taxonomy', () {
    test('returns groups, tags, shares and rupee targets', () async {
      await seedBudgets();
      final data = await call('get_taxonomy');

      expect(data['monthly_budget'], 9000);
      final groups = data['groups']! as List;
      final essentials =
          groups.firstWhere(
                (group) => (group as Map)['group_id'] == 'group_essentials',
              )
              as Map<String, Object?>;
      expect(essentials['budget'], 6000);

      final groceries =
          (essentials['tags']! as List).firstWhere(
                (tag) => (tag as Map)['tag_id'] == 'tag_groceries',
              )
              as Map<String, Object?>;
      // 30% of the 6000 Essentials budget.
      expect(groceries['share_percent'], 30);
      expect(groceries['target'], 1800);
    });

    test('a known revision that still matches skips the payload', () async {
      final first = await call('get_taxonomy');
      final revision = first['revision']! as int;

      final again = await call('get_taxonomy', {'known_revision': revision});
      expect(again['unchanged'], isTrue);
      expect(again['revision'], revision);
      expect(again.containsKey('groups'), isFalse);

      // Any taxonomy change invalidates it.
      await CategoryRepository().setMonthlyBudget(5000);
      final third = await call('get_taxonomy', {'known_revision': revision});
      expect(third['unchanged'], isNull);
      expect(third['groups'], isNotEmpty);
    });
  });

  group('query_expenses', () {
    setUp(seedExpenses);

    test('a range includes both ends and nothing outside', () async {
      final data = await call('query_expenses', {
        'from': '2026-12-01',
        'to': '2026-12-11',
      });
      expect(data['total_count'], 5);
      expect(data['total_amount'], 4050);

      final november = await call('query_expenses', {
        'from': '2026-11-01',
        'to': '2026-11-30',
      });
      expect(november['total_count'], 1);
    });

    test('newest first', () async {
      final data = await call('query_expenses', {
        'from': '2026-12-01',
        'to': '2026-12-31',
      });
      final rows = (data['expenses']! as List).cast<Map<String, Object?>>();
      expect(rows.first['date'], '2026-12-11');
      expect(rows.last['date'], '2026-12-02');
    });

    test('filters by tag, by subcategory, by text and by amount', () async {
      final byTag = await call('query_expenses', {
        'from': '2026-12-01',
        'to': '2026-12-31',
        'tag_ids': ['tag_groceries'],
      });
      expect(byTag['total_count'], 2);
      expect(byTag['total_amount'], 2000);

      final byGroup = await call('query_expenses', {
        'from': '2026-12-01',
        'to': '2026-12-31',
        'group_ids': ['group_lifestyle'],
      });
      expect(byGroup['total_count'], 2);

      final byText = await call('query_expenses', {
        'from': '2026-12-01',
        'to': '2026-12-31',
        'text': 'chai',
      });
      expect(byText['total_count'], 1);

      final byAmount = await call('query_expenses', {
        'from': '2026-12-01',
        'to': '2026-12-31',
        'min_amount': 800,
        'max_amount': 1200,
      });
      expect(byAmount['total_count'], 2);
    });

    test('the count is of everything matched, not of the page', () async {
      final data = await call('query_expenses', {
        'from': '2026-12-01',
        'to': '2026-12-31',
        'limit': 2,
        'offset': 1,
      });
      expect(data['total_count'], 5);
      expect(data['returned'], 2);
      expect(data['total_amount'], 4050);
      final rows = (data['expenses']! as List).cast<Map<String, Object?>>();
      expect(rows.first['date'], '2026-12-08');
    });

    test(
      'each row carries the tag and group name, so no second lookup',
      () async {
        final data = await call('query_expenses', {
          'from': '2026-12-11',
          'to': '2026-12-11',
        });
        final row = (data['expenses']! as List).first as Map<String, Object?>;
        expect(row['tag_name'], 'Food & Dining');
        expect(row['group_name'], 'Lifestyle');
      },
    );

    test('a backwards range and an unknown tag are refused by name', () async {
      final backwards = await failing('query_expenses', {
        'from': '2026-12-31',
        'to': '2026-12-01',
      });
      expect(backwards['field'], 'to');

      final unknown = await failing('query_expenses', {
        'from': '2026-12-01',
        'to': '2026-12-31',
        'tag_ids': ['tag_yacht'],
      });
      expect(unknown['code'], 'not_found');
      expect(unknown['field'], 'tag_ids');
    });
  });

  group('aggregate_expenses', () {
    setUp(seedExpenses);

    test('by tag, largest first, with count and average', () async {
      final data = await call('aggregate_expenses', {
        'from': '2026-12-01',
        'to': '2026-12-31',
        'group_by': 'tag',
      });
      final buckets = (data['buckets']! as List).cast<Map<String, Object?>>();
      expect(buckets.first['key'], 'tag_groceries');
      expect(buckets.first['total'], 2000);
      expect(buckets.first['count'], 2);
      expect(buckets.first['average'], 1000);
      expect(data['total'], 4050);
    });

    test('by subcategory', () async {
      final data = await call('aggregate_expenses', {
        'from': '2026-12-01',
        'to': '2026-12-31',
        'group_by': 'group',
      });
      final buckets = (data['buckets']! as List).cast<Map<String, Object?>>();
      final essentials = buckets.firstWhere(
        (bucket) => bucket['key'] == 'group_essentials',
      );
      expect(essentials['total'], 2300);
    });

    test('time buckets read in order, not by size', () async {
      final data = await call('aggregate_expenses', {
        'from': '2026-11-01',
        'to': '2026-12-31',
        'group_by': 'month',
      });
      final buckets = (data['buckets']! as List).cast<Map<String, Object?>>();
      expect(buckets.map((bucket) => bucket['key']), ['2026-11', '2026-12']);
    });

    test('limit keeps the largest buckets', () async {
      final data = await call('aggregate_expenses', {
        'from': '2026-12-01',
        'to': '2026-12-31',
        'group_by': 'tag',
        'limit': 1,
      });
      expect(data['buckets'], hasLength(1));
      // The total still describes the whole range.
      expect(data['total'], 4050);
    });
  });

  group('get_budget_status', () {
    setUp(() async {
      await seedBudgets();
      await seedExpenses();
    });

    test(
      'overall budget, spend and pace against the day of the month',
      () async {
        final data = await call('get_budget_status', {'month': '2026-12'});
        final overall = data['overall']! as Map<String, Object?>;

        expect(data['day_of_month'], 12);
        expect(data['days_in_month'], 31);
        expect(overall['budget'], 9000);
        expect(overall['spent'], 4050);
        expect(overall['remaining'], 4950);
        expect(overall['percent_used'], 45);
        // 12 of 31 days gone.
        expect(overall['expected_percent_by_now'], 38.71);
        expect(overall['pace'], 'on_pace');
      },
    );

    test(
      'a line spending fast is called over budget and projected over',
      () async {
        // 2600 more on Food, so Lifestyle is at 4350 of 3000.
        await expenses.createExpense(
          title: 'Birthday dinner',
          amount: 2600,
          date: DateTime(2026, 12, 10),
          tagId: 'tag_food',
        );

        final data = await call('get_budget_status', {'month': '2026-12'});
        final groups = (data['groups']! as List).cast<Map<String, Object?>>();
        final lifestyle = groups.firstWhere(
          (group) => group['id'] == 'group_lifestyle',
        );

        expect(lifestyle['spent'], 4350);
        expect(lifestyle['pace'], 'over_budget');
        expect(lifestyle['projected_over_budget'], isTrue);
        // Already past it, so the crossing date is in the past, not null.
        expect(lifestyle['forecast_crossing_date'], isNotNull);
      },
    );

    test('a line with no budget says so instead of dividing by zero', () async {
      final data = await call('get_budget_status', {'month': '2026-12'});
      final groups = (data['groups']! as List).cast<Map<String, Object?>>();
      final growth = groups.firstWhere(
        (group) => group['id'] == 'group_growth',
      );

      expect(growth['budget'], 0);
      expect(growth['percent_used'], isNull);
      expect(growth['pace'], 'no_budget');
      expect(growth['forecast_crossing_date'], isNull);
    });

    test(
      'a budget not reached this month has no forecast crossing date',
      () async {
        final data = await call('get_budget_status', {'month': '2026-12'});
        final groups = (data['groups']! as List).cast<Map<String, Object?>>();
        final essentials = groups.firstWhere(
          (group) => group['id'] == 'group_essentials',
        );

        // 2300 by the 12th is ~192/day; 6000 is reached on the 32nd, which is
        // outside the month, so there is nothing to forecast.
        expect(essentials['forecast_crossing_date'], isNull);
        // 2300 of 6000 against 38.7% of the month gone: inside the slack, so
        // no trend is claimed either way.
        expect(essentials['pace'], 'on_pace');
      },
    );

    test('tags sit under their own subcategory', () async {
      final data = await call('get_budget_status', {'month': '2026-12'});
      final groups = (data['groups']! as List).cast<Map<String, Object?>>();
      final essentials = groups.firstWhere(
        (group) => group['id'] == 'group_essentials',
      );
      final tags = (essentials['tags']! as List).cast<Map<String, Object?>>();
      final groceries = tags.firstWhere((tag) => tag['id'] == 'tag_groceries');

      expect(groceries['budget'], 1800);
      expect(groceries['spent'], 2000);
      expect(groceries['pace'], 'over_budget');
    });
  });

  group('get_trends and get_months_with_data', () {
    setUp(seedExpenses);

    test('monthly buckets carry a running total', () async {
      final data = await call('get_trends', {
        'from': '2026-11-01',
        'to': '2026-12-31',
        'granularity': 'month',
      });
      final points = (data['points']! as List).cast<Map<String, Object?>>();
      expect(points.first['bucket'], '2026-11');
      expect(points.first['running_total'], 11000);
      expect(points.last['running_total'], 15050);
      expect(data['total'], 15050);
    });

    test('daily buckets exist only for days that have an expense', () async {
      final data = await call('get_trends', {
        'from': '2026-12-01',
        'to': '2026-12-31',
        'granularity': 'day',
      });
      final points = (data['points']! as List).cast<Map<String, Object?>>();
      expect(points.map((point) => point['bucket']), [
        '2026-12-02',
        '2026-12-05',
        '2026-12-08',
        '2026-12-11',
      ]);
      // The 5th has two expenses, summed into one bucket.
      expect(points[1]['total'], 1100);
    });

    test('months with data are newest first', () async {
      final data = await call('get_months_with_data');
      expect(data['months'], ['2026-12', '2026-11']);
    });
  });

  group('the three things worth a look', () {
    test(
      'unreviewed imports are the auto-imported ones still on Other',
      () async {
        await expenses.insertExpense(
          Expense(
            id: 'imported-1',
            title: 'HDFC debit 450',
            amount: 450,
            date: DateTime(2026, 12, 9),
            tagId: 'tag_other',
            sourceType: 'sms',
          ),
        );
        // Auto-imported but already filed: not waiting for anyone.
        await expenses.insertExpense(
          Expense(
            id: 'imported-2',
            title: 'Swiggy 320',
            amount: 320,
            date: DateTime(2026, 12, 9),
            tagId: 'tag_food',
            sourceType: 'sms',
          ),
        );
        // Typed by hand onto Other: a choice, not a backlog.
        await expenses.createExpense(
          title: 'Misc',
          amount: 100,
          date: DateTime(2026, 12, 9),
          tagId: 'tag_other',
        );

        final data = await call('get_unreviewed_imports');
        expect(data['count'], 1);
        expect(data['system_tag_id'], 'tag_other');
        final rows = (data['expenses']! as List).cast<Map<String, Object?>>();
        expect(rows.single['id'], 'imported-1');
        expect(rows.single['source'], 'sms');
      },
    );

    test(
      'same-amount expenses close together are grouped as candidates',
      () async {
        await expenses.createExpense(
          title: 'Metro',
          amount: 60,
          date: DateTime(2026, 12, 9, 9),
          tagId: 'tag_transport',
        );
        await expenses.createExpense(
          title: 'Metro',
          amount: 60,
          date: DateTime(2026, 12, 9, 10),
          tagId: 'tag_transport',
        );
        // Same amount, a week apart: a habit, not a double entry.
        await expenses.createExpense(
          title: 'Metro',
          amount: 60,
          date: DateTime(2026, 12, 2, 9),
          tagId: 'tag_transport',
        );

        final data = await call('get_duplicate_candidates', {
          'from': '2026-12-01',
          'to': '2026-12-31',
          'window_minutes': 120,
        });
        expect(data['group_count'], 1);
        final group = (data['groups']! as List).single as Map<String, Object?>;
        expect(group['amount'], 60);
        expect(group['count'], 2);
      },
    );

    test('nothing to report comes back empty, not as an error', () async {
      final data = await call('get_duplicate_candidates', {
        'from': '2026-12-01',
        'to': '2026-12-31',
      });
      expect(data['group_count'], 0);
      expect(data['groups'], isEmpty);
    });

    test(
      'an expense far above its tag average is flagged with how far',
      () async {
        for (final day in [2, 4, 6, 8]) {
          await expenses.createExpense(
            title: 'Chai',
            amount: 50,
            date: DateTime(2026, 12, day),
            tagId: 'tag_food',
          );
        }
        await expenses.createExpense(
          title: 'Anniversary dinner',
          amount: 4000,
          date: DateTime(2026, 12, 10),
          tagId: 'tag_food',
        );

        final data = await call('get_anomalies', {
          'from': '2026-12-01',
          'to': '2026-12-31',
        });
        final large = (data['large_expenses']! as List)
            .cast<Map<String, Object?>>();
        expect(large, hasLength(1));
        expect(large.single['title'], 'Anniversary dinner');
        expect(large.single['times_average'], greaterThan(3));
      },
    );

    test('two expenses on a tag cannot establish what usual means', () async {
      await expenses.createExpense(
        title: 'Small',
        amount: 10,
        date: DateTime(2026, 12, 2),
        tagId: 'tag_leisure',
      );
      await expenses.createExpense(
        title: 'Huge',
        amount: 9000,
        date: DateTime(2026, 12, 3),
        tagId: 'tag_leisure',
      );

      final data = await call('get_anomalies', {
        'from': '2026-12-01',
        'to': '2026-12-31',
      });
      expect(data['large_expenses'], isEmpty);
    });
  });

  group('the recurring ledger', () {
    setUp(() async {
      final db = RecurringExpenseDb.instance;
      await db.insert(
        RecurringExpense.create(
          name: 'Rent',
          amount: 12000,
          dueDate: DateTime(2026, 12, 20),
          isMonthly: true,
        ),
      );
      await db.insert(
        RecurringExpense.create(
          name: 'Netflix',
          amount: 199,
          dueDate: DateTime(2026, 12, 5),
          isMonthly: true,
        ),
      );
      await db.insert(
        RecurringExpense.create(
          name: 'Salary',
          amount: 40000,
          dueDate: DateTime(2026, 12, 31),
          isMonthly: true,
          isExpense: false,
        ),
      );
      await db.insert(
        RecurringExpense.create(
          name: 'Milk',
          amount: 70,
          dueDate: DateTime(2026, 12, 14),
          isMonthly: false,
        ),
      );
    });

    test('bills carry cycle, next due date and an overdue flag', () async {
      final data = await call('get_recurring');
      expect(data['count'], 4);
      expect(data['pending_outgoing_total'], 12269);
      expect(data['pending_incoming_total'], 40000);

      final rows = (data['recurring']! as List).cast<Map<String, Object?>>();
      final netflix = rows.firstWhere((row) => row['name'] == 'Netflix');
      expect(netflix['overdue'], isTrue);
      expect(netflix['days_until_due'], -7);
      expect(netflix['cycle'], 'monthly');

      final milk = rows.firstWhere((row) => row['name'] == 'Milk');
      expect(milk['cycle'], 'weekly');
      expect(milk['days_until_due'], 2);
    });

    test('direction splits bills from income', () async {
      final income = await call('get_recurring', {'direction': 'income'});
      expect(income['count'], 1);
      expect(((income['recurring']! as List).single as Map)['name'], 'Salary');
    });

    test(
      'the audit annualises every bill and ranks it by yearly cost',
      () async {
        final data = await call('get_subscription_audit');
        final rows = (data['subscriptions']! as List)
            .cast<Map<String, Object?>>();

        // Income is not a subscription.
        expect(rows.map((row) => row['name']), isNot(contains('Salary')));
        expect(rows.first['name'], 'Rent');
        expect(rows.first['per_year'], 144000);

        final milk = rows.firstWhere((row) => row['name'] == 'Milk');
        // Weekly, so the yearly figure is 52 weeks, not 12 lots of 4.
        expect(milk['per_year'], 3640);
      },
    );

    test(
      'the obligations calendar lists bills and loans in one dated list',
      () async {
        final loans = LoanDb.instance;
        final person = Person.create('Rahul');
        await loans.insertPerson(person);
        await loans.insertLoan(
          Loan.create(
            personId: person.personId,
            personName: person.name,
            amount: 2000,
            type: LoanType.lend,
            dueDate: DateTime(2026, 12, 18),
            createdAt: DateTime(2026, 12, 1),
          ),
        );

        final data = await call('get_obligations_calendar', {
          'from': '2026-12-12',
          'to': '2026-12-31',
        });
        final entries = (data['entries']! as List).cast<Map<String, Object?>>();

        // Dated order.
        final dates = entries.map((entry) => entry['date']! as String).toList();
        expect(dates, equals([...dates]..sort()));

        // The loan is there, and is in no total.
        final loan = entries.firstWhere(
          (entry) => entry['kind'] == 'loan_incoming',
        );
        expect(loan['counts_toward_total'], isFalse);
        expect(loan['amount'], 2000);

        // Rent, three weekly Milk dates (14th, 21st, 28th), and Netflix,
        // which is overdue and still owed.
        expect(data['bills_total'], 12000 + 70 * 3 + 199);
        expect(data['expected_income_total'], 40000);
        expect(data['note'], contains('not part of any total'));
      },
    );

    test('an overdue bill is reported once, on its own date', () async {
      final data = await call('get_obligations_calendar', {
        'from': '2026-12-12',
        'to': '2026-12-31',
      });
      final entries = (data['entries']! as List).cast<Map<String, Object?>>();
      final netflix = entries
          .where((entry) => entry['name'] == 'Netflix')
          .toList();

      expect(netflix, hasLength(1));
      expect(netflix.single['date'], '2026-12-05');
      expect(netflix.single['overdue'], isTrue);
    });
  });

  group('the loan ledger', () {
    late Person rahul;
    late Person meera;

    setUp(() async {
      final loans = LoanDb.instance;
      rahul = Person.create('Rahul');
      meera = Person.create('Meera');
      await loans.insertPerson(rahul);
      await loans.insertPerson(meera);

      // Rahul: lent 3000, settled on time; still owes 2000.
      await loans.insertLoan(
        Loan(
          transId: 'loan-1',
          personId: rahul.personId,
          personName: rahul.name,
          amount: 3000,
          type: LoanType.lend,
          dueDate: DateTime(2026, 11, 20),
          createdAt: DateTime(2026, 11, 10),
          actualReturnDate: DateTime(2026, 11, 19),
        ),
      );
      await loans.insertLoan(
        Loan(
          transId: 'loan-2',
          personId: rahul.personId,
          personName: rahul.name,
          amount: 2000,
          type: LoanType.lend,
          dueDate: DateTime(2026, 12, 8),
          createdAt: DateTime(2026, 12, 1),
        ),
      );
      // Meera: the user owes her 500, not yet due.
      await loans.insertLoan(
        Loan(
          transId: 'loan-3',
          personId: meera.personId,
          personName: meera.name,
          amount: 500,
          type: LoanType.borrow,
          dueDate: DateTime(2026, 12, 25),
          createdAt: DateTime(2026, 12, 2),
        ),
      );
    });

    test('pending loans carry days overdue and both directions', () async {
      final data = await call('get_loans');
      expect(data['count'], 2);
      expect(data['pending_owed_to_user'], 2000);
      expect(data['pending_owed_by_user'], 500);

      final rows = (data['loans']! as List).cast<Map<String, Object?>>();
      final overdue = rows.firstWhere((row) => row['id'] == 'loan-2');
      expect(overdue['days_overdue'], 4);
      expect(overdue['direction'], 'owed_to_user');
    });

    test('status settled shows only what is closed', () async {
      final data = await call('get_loans', {'status': 'settled'});
      expect(data['count'], 1);
      final row = (data['loans']! as List).single as Map<String, Object?>;
      expect(row['id'], 'loan-1');
      expect(row['settled_on'], '2026-11-19');
      expect(row['days_late'], 0);
    });

    test(
      'an unknown person is refused rather than returning nothing',
      () async {
        final error = await failing('get_loans', {'person_id': 'nobody'});
        expect(error['code'], 'not_found');
        expect(error['field'], 'person_id');
      },
    );

    test('people carry outstanding totals and overdue counts', () async {
      final data = await call('get_people');
      final rows = (data['people']! as List).cast<Map<String, Object?>>();

      final forRahul = rows.firstWhere((row) => row['name'] == 'Rahul');
      expect(forRahul['transactions'], 2);
      expect(forRahul['pending_count'], 1);
      expect(forRahul['overdue_count'], 1);
      expect(forRahul['outstanding_net'], 2000);

      final forMeera = rows.firstWhere((row) => row['name'] == 'Meera');
      expect(forMeera['outstanding_net'], -500);
      expect(forMeera['overdue_count'], 0);
    });

    test(
      'a person history says what each transaction did to the score',
      () async {
        final data = await call('get_person_history', {
          'person_id': rahul.personId,
        });
        expect(data['transactions'], 2);
        expect(data['repaid_on_time'], 1);
        expect(data['open_and_overdue'], 1);

        final history = (data['history']! as List).cast<Map<String, Object?>>();
        expect(
          history.firstWhere((row) => row['id'] == 'loan-1')['score_effect'],
          'repaid_on_time',
        );
        expect(
          history.firstWhere((row) => row['id'] == 'loan-2')['score_effect'],
          'open_and_overdue',
        );
      },
    );

    test(
      'settlement nets per person and clears with one transfer each',
      () async {
        final data = await call('calc_settlement');
        expect(data['owed_to_user'], 2000);
        expect(data['owed_by_user'], 500);
        expect(data['net_position'], 1500);

        final transfers = (data['transfers']! as List)
            .cast<Map<String, Object?>>();
        expect(transfers, hasLength(2));
        expect(
          transfers.firstWhere((t) => t['person_name'] == 'Rahul')['direction'],
          'they_pay_user',
        );
        expect(
          transfers.firstWhere((t) => t['person_name'] == 'Meera')['direction'],
          'user_pays_them',
        );
      },
    );
  });

  group('get_snapshot', () {
    test('opens with budget, cash, loans and what needs a look', () async {
      await seedBudgets();
      await seedExpenses();
      await RecurringExpenseDb.instance.insert(
        RecurringExpense.create(
          name: 'Rent',
          amount: 12000,
          dueDate: DateTime(2026, 12, 20),
          isMonthly: true,
        ),
      );
      final person = Person.create('Rahul');
      await LoanDb.instance.insertPerson(person);
      await LoanDb.instance.insertLoan(
        Loan.create(
          personId: person.personId,
          personName: person.name,
          amount: 2000,
          type: LoanType.lend,
          dueDate: DateTime(2026, 12, 8),
          createdAt: DateTime(2026, 12, 1),
        ),
      );
      await expenses.insertExpense(
        Expense(
          id: 'imported-1',
          title: 'HDFC debit 450',
          amount: 450,
          date: DateTime(2026, 12, 9),
          tagId: 'tag_other',
          sourceType: 'sms',
        ),
      );

      final data = await call('get_snapshot');

      expect(data['today'], '2026-12-12');
      expect(data['month'], '2026-12');
      expect(data['taxonomy_revision'], isA<int>());

      final budget = data['budget']! as Map<String, Object?>;
      expect(budget['budget'], 9000);
      expect(budget['spent'], 4500);
      expect(budget['days_remaining'], 20);

      // Cash counts the bill still due; the budget figure does not.
      final cash = data['cash']! as Map<String, Object?>;
      expect(cash['committed_out'], 12000);
      expect(cash['must_disclose'], isTrue);

      final loans = data['loans']! as Map<String, Object?>;
      expect(loans['pending_count'], 1);
      expect(loans['owed_to_user'], 2000);
      expect(loans['overdue_count'], 1);
      expect(loans['note'], contains('separate book'));

      final attention = data['attention']! as Map<String, Object?>;
      expect(attention['unreviewed_imports'], 1);
      expect(attention['overdue_loans'], 1);

      final topTags = (data['top_tags']! as List).cast<Map<String, Object?>>();
      expect(topTags, isNotEmpty);
      expect(topTags.length, lessThanOrEqualTo(5));
      expect(topTags.first['name'], 'Groceries');

      expect(data['next_obligations'], hasLength(1));
      expect(data['daily_average'], isA<Map<String, Object?>>());
    });

    test('an empty database answers with zeroes, not an error', () async {
      final data = await call('get_snapshot');
      final budget = data['budget']! as Map<String, Object?>;
      expect(budget['spent'], 0);
      expect(budget['percent_used'], isNull);
      expect(data['top_tags'], isEmpty);
      expect((data['loans']! as Map)['pending_count'], 0);
    });

    test('stays well under a second with a few thousand expenses', () async {
      await seedBudgets();

      // 3,000 expenses spread over a year, written in one transaction: the
      // point of the test is the read, not the seeding.
      final db = await ExpenseDb.instance.database;
      await db.transaction((txn) async {
        for (var i = 0; i < 3000; i++) {
          await txn.insert(
            'expenses',
            Expense(
              id: 'bulk-$i',
              title: 'Expense $i',
              amount: 100 + i % 500,
              date: DateTime(2026, 12, 1).subtract(Duration(days: i % 365)),
              tagId: i % 2 == 0 ? 'tag_groceries' : 'tag_food',
            ).toMap(),
          );
        }
      });

      final stopwatch = Stopwatch()..start();
      final data = await call('get_snapshot');
      stopwatch.stop();

      expect(data['budget'], isNotNull);
      expect(
        stopwatch.elapsedMilliseconds,
        lessThan(1000),
        reason: 'get_snapshot took ${stopwatch.elapsedMilliseconds} ms',
      );
    });
  });
}
