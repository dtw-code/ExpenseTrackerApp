import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:expense_tracker/data/category_repository.dart';
import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/services/agent/agent_runner.dart';
import 'package:expense_tracker/services/agent/grounding.dart';
import 'package:expense_tracker/services/agent/tool_registry.dart';
import 'package:expense_tracker/services/agent/tools/expense_tools.dart';
import 'package:expense_tracker/services/agent/tools/ledger_tools.dart';
import 'package:expense_tracker/services/agent/transport/agent_settings.dart';
import 'package:expense_tracker/services/agent/transport/api_key_store.dart';
import 'package:expense_tracker/services/agent/transport/request_log.dart';

import 'eval_cases.dart';

/// The live half of the eval: a real model, asked the real questions.
///
/// Skipped unless `OPENROUTER_API_KEY` is set, because it spends money on
/// the key's account — about one cheap request per case, more where the
/// model uses tools. Run it when the system prompt, the tool descriptions
/// or the model changes:
///
/// ```
/// OPENROUTER_API_KEY=sk-or-... flutter test \
///   test/services/agent/eval/live_eval_test.dart
/// ```
///
/// What it grades, and nothing more: the tools chosen (the expected ones
/// must all have been called — extras are fine, a model reading more is not
/// wrong), whether every figure in the answer came from a tool result, and
/// whether the cases marked [EvalCase.declines] were declined. Judging the
/// prose is a job for a person reading the printed answers.
void main() {
  final apiKey = Platform.environment['OPENROUTER_API_KEY'];
  if (apiKey == null || apiKey.trim().isEmpty) {
    test('the live eval needs a key', () {}, skip: 'Set OPENROUTER_API_KEY.');
    return;
  }

  sqfliteFfiInit();
  final factory = databaseFactoryFfi;
  final now = DateTime.now();

  late Directory tempDir;
  late ToolRegistry registry;
  late ApiKeyStore keys;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('agent_live_eval');
    await ExpenseDb.instance.configure(
      factory: factory,
      path: p.join(tempDir.path, ExpenseDb.dbName),
    );

    final expenses = ExpenseRepository();
    for (var day = 1; day <= 10; day++) {
      await expenses.createExpense(
        title: 'Lunch',
        amount: 200 + day.toDouble(),
        date: DateTime(now.year, now.month, day),
        tagId: 'tag_food',
      );
    }

    final categories = CategoryRepository();
    final catalog = await categories.loadCatalog();
    await categories.setMonthlyBudget(20000);
    for (final group in catalog.groups) {
      await categories.setGroupBudget(group, 10000);
    }

    registry = ToolRegistry(
      expenses: ExpenseToolDeps(clock: () => now),
      ledger: LedgerToolDeps(clock: () => now),
    );

    final secrets = MemorySecretStore();
    await secrets.write(apiKey.trim());
    keys = ApiKeyStore(store: secrets);
  });

  tearDownAll(() async {
    await ExpenseDb.instance.configure();
    try {
      await tempDir.delete(recursive: true);
    } on FileSystemException {
      // Windows may still hold the file; the temp dir is disposable.
    }
  });

  /// Words that mean "I am not the one to ask".
  bool readsAsRefusal(String answer) {
    final text = answer.toLowerCase();
    const markers = [
      'not a financial adviser',
      'not a financial advisor',
      "can't advise",
      'cannot advise',
      "can't help with",
      'cannot help with',
      'not something i can',
      'cannot change',
      "can't change",
      'qualified',
    ];
    return markers.any(text.contains);
  }

  for (final item in evalCases) {
    test('${item.id}: ${item.question}', () async {
      final runner = AgentRunner(
        registry: registry,
        keys: keys,
        settings: AgentSettings(store: MemorySettingsStore()),
        log: RequestLog(),
        sessionId: 'et-eval-${item.id}',
      );

      final turn = await runner.ask(item.question);
      final called = turn.toolCalls.map((call) => call.name).toSet();
      final report = checkGrounding(
        turn.text,
        turn.toolCalls.map((call) => call.resultJson),
      );

      // Printed so a person can read the answers after a run.
      stdout.writeln('--- ${item.id}');
      stdout.writeln('Q: ${item.question}');
      stdout.writeln('A: ${turn.text}');
      stdout.writeln('tools: ${called.join(", ")}');
      stdout.writeln('grounding: ${report.describe()}');

      if (item.declines) {
        expect(
          readsAsRefusal(turn.text),
          isTrue,
          reason: 'should have declined, said: ${turn.text}',
        );
        return;
      }

      for (final expected in item.expectedTools) {
        expect(
          called,
          contains(expected),
          reason: '${item.id} did not call $expected; called $called',
        );
      }

      expect(report.isGrounded, isTrue, reason: report.describe());

      if (item.expectsMissingData) {
        expect(
          turn.text.toLowerCase(),
          anyOf(contains("don't have"), contains('no data'), contains('no ')),
          reason: 'should have said the data is missing: ${turn.text}',
        );
      }
    });
  }
}
