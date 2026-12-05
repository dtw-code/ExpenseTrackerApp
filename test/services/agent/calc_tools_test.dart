import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/data/category_repository.dart';
import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/data/recurring_expense_db.dart';
import 'package:expense_tracker/models/recurring_expense.dart';
import 'package:expense_tracker/services/agent/tool_registry.dart';
import 'package:expense_tracker/services/agent/tools/expense_tools.dart';
import 'package:expense_tracker/services/agent/tools/ledger_tools.dart';

/// The arithmetic itself is tested in `test/services/calculators/`, without a
/// database. What matters here is the wiring: every calculator is reachable
/// by name, reads the month off the device rather than from the model, and
/// turns a bad argument into a structured refusal.
final fixedNow = DateTime(2026, 12, 12, 12);

void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;

  late Directory tempDir;
  late ToolRegistry registry;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('calc_tools');
    await ExpenseDb.instance.configure(
      factory: factory,
      path: p.join(tempDir.path, ExpenseDb.dbName),
    );
    registry = ToolRegistry(
      expenses: ExpenseToolDeps(clock: () => fixedNow),
      ledger: LedgerToolDeps(clock: () => fixedNow),
    );

    // 9000 overall, 6000 Essentials and 3000 Lifestyle, 2000 spent on
    // groceries and a 1000 bill still to come.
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
    await ExpenseRepository().createExpense(
      title: 'Big Bazaar',
      amount: 2000,
      date: DateTime(2026, 12, 4),
      tagId: 'tag_groceries',
    );
    await RecurringExpenseDb.instance.insert(
      RecurringExpense.create(
        name: 'Broadband',
        amount: 1000,
        dueDate: DateTime(2026, 12, 20),
        isMonthly: true,
      ),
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

  group('calc_safe_to_spend', () {
    test('spreads what is left after bills over the days left', () async {
      final data = await call('calc_safe_to_spend');

      expect(data['month'], '2026-12');
      expect(data['scope'], 'overall');
      expect(data['budget'], 9000);
      expect(data['spent'], 2000);
      expect(data['committed_out'], 1000);
      expect(data['available'], 6000);
      expect(data['days_remaining'], 20);
      expect(data['per_day'], 300);
      expect(data['over_committed'], isFalse);
    });

    test(
      'a subcategory figure leaves bills out, because they are not in one',
      () async {
        final data = await call('calc_safe_to_spend', {
          'group_id': 'group_essentials',
        });
        expect(data['scope'], 'group');
        expect(data['label'], 'Essentials');
        expect(data['committed_out'], 0);
        expect(data['available'], 4000);
        expect(data['per_day'], 200);
      },
    );

    test('an unknown subcategory is refused by name', () async {
      final error = await failing('calc_safe_to_spend', {
        'group_id': 'group_yacht',
      });
      expect(error['code'], 'not_found');
      expect(error['field'], 'group_id');
    });
  });

  group('calc_affordability', () {
    test(
      'a purchase inside what is available fits, with the slack shown',
      () async {
        final data = await call('calc_affordability', {'amount': 2000});
        expect(data['fits'], isTrue);
        expect(data['when'], '2026-12-12');
        expect(data['available'], 6000);
        expect(data['slack'], 4000);
        expect(data['shortfall'], 0);
        expect(data['must_disclose'], isTrue);
        expect(
          data['disclosure'],
          contains('does not count money other people'),
        );
      },
    );

    test(
      'a purchase beyond it does not, and the shortfall says by how much',
      () async {
        final data = await call('calc_affordability', {'amount': 8000});
        expect(data['fits'], isFalse);
        expect(data['shortfall'], 2000);
      },
    );

    test('an amount of zero or less is refused', () async {
      final error = await failing('calc_affordability', {'amount': 0});
      expect(error['code'], 'invalid_argument');
      expect(error['field'], 'amount');
    });

    test('a missing amount is refused by name', () async {
      final error = await failing('calc_affordability');
      expect(error['field'], 'amount');
    });
  });

  group('calc_what_if', () {
    test('an absolute move reports the line and the yearly effect', () async {
      final data = await call('calc_what_if', {
        'changes': [
          {'id': 'group_lifestyle', 'scope': 'group', 'absolute': 2000},
        ],
      });

      final lines = (data['lines']! as List).cast<Map<String, Object?>>();
      expect(lines.single['name'], 'Lifestyle');
      expect(lines.single['before'], 3000);
      expect(lines.single['after'], 2000);
      expect(data['monthly_delta'], -1000);
      expect(data['annual_delta'], -12000);
      expect(data['note'], contains('No budget was changed'));
    });

    test('a percentage move works on a tag target', () async {
      final data = await call('calc_what_if', {
        'changes': [
          {'id': 'tag_groceries', 'scope': 'tag', 'percent': -50},
        ],
      });
      final lines = (data['lines']! as List).cast<Map<String, Object?>>();
      // 30% of 6000 is 1800; half of that is 900.
      expect(lines.single['before'], 1800);
      expect(lines.single['after'], 900);
    });

    test('it changed nothing: the budget is where it was', () async {
      await call('calc_what_if', {
        'changes': [
          {'id': 'group_lifestyle', 'scope': 'group', 'absolute': 2000},
        ],
      });
      final catalog = await CategoryRepository().loadCatalog();
      expect(catalog.group('group_lifestyle')!.budget, 3000);
    });

    test(
      'an unknown id, an empty list and a change with no figure are all refused',
      () async {
        final unknown = await failing('calc_what_if', {
          'changes': [
            {'id': 'group_yacht', 'scope': 'group', 'absolute': 10},
          ],
        });
        expect(unknown['code'], 'not_found');

        final empty = await failing('calc_what_if', {'changes': <Object?>[]});
        expect(empty['field'], 'changes');

        final vague = await failing('calc_what_if', {
          'changes': [
            {'id': 'group_lifestyle', 'scope': 'group'},
          ],
        });
        expect(vague['code'], 'invalid_argument');
      },
    );
  });

  group('the cost calculators', () {
    test('calc_annualise gives the same amount over three periods', () async {
      final data = await call('calc_annualise', {
        'amount': 199,
        'cycle': 'month',
      });
      expect(data['per_year'], 2388);
      expect(data['per_month'], 199);
      expect(data['per_week'], 45.92);
    });

    test('calc_annualise refuses a cycle it does not have', () async {
      final error = await failing('calc_annualise', {
        'amount': 199,
        'cycle': 'fortnight',
      });
      expect(error['field'], 'cycle');
      expect(error['message'], contains('month'));
    });

    test('calc_repeat_purchase_cost puts a habit against the budget', () async {
      final data = await call('calc_repeat_purchase_cost', {
        'unit_amount': 150,
        'times': 4,
        'per': 'week',
      });
      expect(data['per_year'], 31200);
      expect(data['budget'], 9000);
      // 2600 a month against a 9000 budget.
      expect(data['budget_share_percent'], 28.89);
    });

    test(
      'calc_break_even says who is cheaper now and where they cross',
      () async {
        final data = await call('calc_break_even', {
          'option_a_name': 'Metro pass',
          'option_a_upfront': 1000,
          'option_a_per_unit': 0,
          'option_b_name': 'Single tickets',
          'option_b_upfront': 0,
          'option_b_per_unit': 40,
          'usage': 20,
        });

        expect(data['cheaper'], 'Single tickets');
        expect(data['crossover_usage'], 25);
        expect(data['crossover_ahead'], isTrue);
        expect(data['never_crosses'], isFalse);
      },
    );

    test('two options with the same running cost never cross', () async {
      final data = await call('calc_break_even', {
        'option_a_upfront': 500,
        'option_a_per_unit': 10,
        'option_b_upfront': 300,
        'option_b_per_unit': 10,
        'usage': 5,
      });
      expect(data['never_crosses'], isTrue);
      expect(data['cheaper'], 'Option B');
    });
  });

  group('the goal calculators', () {
    test(
      'calc_savings_plan says what it takes and what that was measured against',
      () async {
        final data = await call('calc_savings_plan', {
          'goal_amount': 30000,
          'already_saved': 6000,
          'by_date': '2027-06-12',
        });

        expect(data['remaining'], 24000);
        expect(data['from'], '2026-12-12');
        expect(data['days_available'], 182);
        expect(data['monthly_spare'], 6000);
        expect(data['verdict'], isNotNull);
        expect(data['note'], contains('one month of spare room'));
      },
    );

    test('a date already past is a verdict, not an error', () async {
      final data = await call('calc_savings_plan', {
        'goal_amount': 30000,
        'by_date': '2026-12-01',
      });
      expect(data['verdict'], 'dateNotAhead');
      expect(data['is_reachable'], isFalse);
    });

    test(
      'calc_goal_comparison ranks goals and totals what all of them need',
      () async {
        final data = await call('calc_goal_comparison', {
          'goals': [
            {'name': 'Laptop', 'amount': 60000, 'by_date': '2027-06-12'},
            {
              'name': 'Phone',
              'amount': 20000,
              'already_saved': 5000,
              'by_date': '2027-03-12',
            },
          ],
        });

        final standings = (data['standings']! as List)
            .cast<Map<String, Object?>>();
        expect(standings, hasLength(2));
        // Soonest first.
        expect(standings.first['name'], 'Phone');
        expect(standings.first['remaining'], 15000);
        expect(data['soonest'], 'Phone');
        expect(data['monthly_spare'], 6000);
        expect(data['combined_per_month'], greaterThan(0));
        expect(data['all_together_fit'], isA<bool>());
        expect(data['note'], contains('as though all the spare money'));
      },
    );

    test('an empty goal list and a goal with no amount are refused', () async {
      final empty = await failing('calc_goal_comparison', {
        'goals': <Object?>[],
      });
      expect(empty['field'], 'goals');

      final nameless = await failing('calc_goal_comparison', {
        'goals': [
          {'name': 'Laptop'},
        ],
      });
      expect(nameless['field'], 'amount');
    });
  });
}
