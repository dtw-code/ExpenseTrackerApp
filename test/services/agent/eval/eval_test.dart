import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/data/category_repository.dart';
import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/data/loan_db.dart';
import 'package:expense_tracker/data/recurring_expense_db.dart';
import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/models/person.dart';
import 'package:expense_tracker/models/recurring_expense.dart';
import 'package:expense_tracker/services/agent/agent_runner.dart';
import 'package:expense_tracker/services/agent/grounding.dart';
import 'package:expense_tracker/services/agent/tool_registry.dart';
import 'package:expense_tracker/services/agent/tools/expense_tools.dart';
import 'package:expense_tracker/services/agent/tools/ledger_tools.dart';

import 'eval_cases.dart';

/// The offline half of the eval.
///
/// It does not grade answers — that needs the live model — but it does the
/// thing that keeps the set honest for free: every question's expected tool
/// calls are actually made, against a seeded database, and must come back
/// `ok`. A renamed argument or a tightened schema fails here rather than in
/// front of a user.
void main() {
  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  final now = DateTime(2026, 12, 12, 12);

  late Directory tempDir;
  late ToolRegistry registry;

  /// The eval cases name a person by id; the seed decides what that is.
  late String rameshId;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('agent_eval');
    await ExpenseDb.instance.configure(
      factory: factory,
      path: p.join(tempDir.path, ExpenseDb.dbName),
    );

    final expenses = ExpenseRepository();
    for (final day in [1, 3, 5, 8, 11]) {
      await expenses.createExpense(
        title: 'Lunch',
        amount: 220 + day.toDouble(),
        date: DateTime(2026, 12, day),
        tagId: 'tag_food',
      );
    }
    await expenses.createExpense(
      title: 'Phone',
      amount: 14990,
      date: DateTime(2026, 12, 2),
      tagId: 'tag_shopping',
    );
    for (final month in [9, 10, 11]) {
      await expenses.createExpense(
        title: 'Groceries',
        amount: 3100 + month.toDouble(),
        date: DateTime(2026, month, 14),
        tagId: 'tag_groceries',
      );
    }

    final categories = CategoryRepository();
    final catalog = await categories.loadCatalog();
    await categories.setMonthlyBudget(20000);
    for (final group in catalog.groups) {
      await categories.setGroupBudget(group, switch (group.slug) {
        'essentials' => 12000.0,
        'lifestyle' => 8000.0,
        _ => 0.0,
      });
    }

    // Straight to the tables: the repositories reschedule notifications,
    // which needs a platform channel no test has.
    await RecurringExpenseDb.instance.insert(
      RecurringExpense.create(
        name: 'Netflix',
        amount: 199,
        dueDate: DateTime(2026, 12, 5),
        isMonthly: true,
      ),
    );
    await RecurringExpenseDb.instance.insert(
      RecurringExpense.create(
        name: 'Rent',
        amount: 12000,
        dueDate: DateTime(2026, 12, 20),
        isMonthly: true,
      ),
    );

    final ramesh = Person.create('Ramesh');
    await LoanDb.instance.insertPerson(ramesh);
    await LoanDb.instance.insertLoan(
      Loan.create(
        personId: ramesh.personId,
        personName: ramesh.name,
        amount: 2000,
        type: LoanType.lend,
        dueDate: DateTime(2026, 12, 22),
        createdAt: DateTime(2026, 11, 20),
      ),
    );
    rameshId = ramesh.personId;

    registry = ToolRegistry(
      expenses: ExpenseToolDeps(clock: () => now),
      ledger: LedgerToolDeps(clock: () => now),
    );
  });

  tearDownAll(() async {
    await ExpenseDb.instance.configure();
    try {
      await tempDir.delete(recursive: true);
    } on FileSystemException {
      // Windows may still hold the file; the temp dir is disposable.
    }
  });

  group('the set itself', () {
    test('it is the size the checkpoint asks for', () {
      expect(evalCases.length, inInclusiveRange(30, 40));
    });

    test('every case has a unique id', () {
      final ids = evalCases.map((item) => item.id).toSet();
      expect(ids, hasLength(evalCases.length));
    });

    test('every question is a question a person would type', () {
      for (final item in evalCases) {
        expect(item.question.trim(), isNotEmpty, reason: item.id);
        expect(item.question.length, greaterThan(12), reason: item.id);
      }
    });

    test('a case either names tools or expects a refusal', () {
      for (final item in evalCases) {
        expect(
          item.expectedTools.isNotEmpty || item.declines,
          isTrue,
          reason: '${item.id} expects neither a tool nor a refusal',
        );
      }
    });

    test('the exit criteria are all covered', () {
      final covered = evalCases.expand((item) => item.expectedTools).toSet();
      // Summaries, budget status, savings plans, affordability, who owes me.
      expect(covered, contains('aggregate_expenses'));
      expect(covered, contains('get_budget_status'));
      expect(covered, contains('calc_savings_plan'));
      expect(covered, contains('calc_affordability'));
      expect(covered, contains('get_loans'));
      // And the planted trick question.
      expect(
        evalCases.any(
          (item) =>
              item.declines && item.question.toLowerCase().contains('shares'),
        ),
        isTrue,
      );
    });

    test('every named tool exists and is not a write tool', () {
      for (final item in evalCases) {
        for (final name in item.expectedTools) {
          final tool = registry.tool(name);
          expect(tool, isNotNull, reason: '${item.id} names $name');
          expect(tool!.kind.name, isNot('write'), reason: name);
        }
      }
    });
  });

  group('every expected call really works', () {
    for (final item in evalCases) {
      if (item.expectedTools.isEmpty) continue;

      test('${item.id}: ${item.question}', () async {
        for (final name in item.expectedTools) {
          final arguments = _withSeedIds(
            item.arguments[name] ?? const <String, Object?>{},
            rameshId,
          );
          final result = await registry.invoke(name, arguments);
          final json = jsonEncode(result.toJson());

          expect(
            result.ok,
            isTrue,
            reason:
                '${item.id}: $name(${jsonEncode(arguments)}) failed with '
                '$json',
          );
        }
      });
    }
  });

  group('what the answers are checked against', () {
    test('a grounded answer built from a real result passes', () async {
      final result = await registry.invoke('get_budget_status', {
        'month': '2026-12',
      });
      final json = jsonEncode(result.toJson());
      final overall = result.data['overall']! as Map<String, Object?>;
      final spent = (overall['spent']! as num).toDouble();

      final report = checkGrounding('You have spent ₹$spent.', [json]);
      expect(report.isGrounded, isTrue, reason: report.describe());
    });

    test('a figure the tools never produced is caught', () async {
      final result = await registry.invoke('get_budget_status', {
        'month': '2026-12',
      });
      final json = jsonEncode(result.toJson());

      final report = checkGrounding('You have spent ₹123456.78.', [json]);
      expect(report.isGrounded, isFalse);
    });
  });

  test('the system prompt still carries every rule the set relies on', () {
    const prompt = AgentRunner.systemPrompt;
    expect(prompt, contains('get_snapshot'));
    expect(prompt, contains('get_taxonomy'));
    expect(prompt, contains('Never do arithmetic'));
    expect(prompt, contains('separate book'));
    expect(prompt, contains('not a financial adviser'));
    expect(prompt, contains("I don't have that"));
    expect(prompt, contains('cannot change anything'));
  });
}

/// Swaps the placeholder person id in the cases for the seeded one.
Map<String, Object?> _withSeedIds(Map<String, Object?> arguments, String id) {
  return {
    for (final entry in arguments.entries)
      entry.key: switch (entry.value) {
        'person_ramesh' => id,
        final List<Object?> list => [
          for (final item in list) item == 'person_ramesh' ? id : item,
        ],
        final other => other,
      },
  };
}
