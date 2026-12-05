/// Every tool the agent can call, in one place.
///
/// The registry owns the dependencies the tools share, so a test can hand
/// the whole set a fixed clock or an in-memory database by building one
/// registry. [definitions] is what goes to the API; [invoke] is how a tool
/// call comes back.
library;

import 'package:expense_tracker/data/action_log_db.dart';
import 'package:expense_tracker/data/recurring_expense_db.dart';
import 'package:expense_tracker/services/agent/agent_tool.dart';
import 'package:expense_tracker/services/agent/tools/calc_tools.dart';
import 'package:expense_tracker/services/agent/tools/expense_tools.dart';
import 'package:expense_tracker/services/agent/tools/ledger_tools.dart';
import 'package:expense_tracker/services/agent/tools/standing_tools.dart';
import 'package:expense_tracker/services/agent/tools/write_tools.dart';
import 'package:expense_tracker/services/agent/write_gate.dart';

class ToolRegistry {
  ToolRegistry({
    ExpenseToolDeps? expenses,
    LedgerToolDeps? ledger,
    WriteToolDeps? writes,
    WriteGate? gate,
  }) : expenses = expenses ?? ExpenseToolDeps(),
       ledger = ledger ?? LedgerToolDeps(),
       writes = writes ?? WriteToolDeps(gate: gate ?? WriteGate()) {
    final tools = <AgentTool>[
      // Standing context.
      GetSnapshotTool(this.expenses, this.ledger),
      GetTaxonomyTool(this.expenses),

      // Expenses.
      QueryExpensesTool(this.expenses),
      AggregateExpensesTool(this.expenses),
      GetBudgetStatusTool(this.expenses),
      GetTrendsTool(this.expenses),
      GetMonthsWithDataTool(this.expenses),
      GetUnreviewedImportsTool(this.expenses),
      GetDuplicateCandidatesTool(this.expenses),
      GetAnomaliesTool(this.expenses),

      // Ledgers.
      GetRecurringTool(this.ledger),
      GetLoansTool(this.ledger),
      GetPeopleTool(this.ledger),
      GetPersonHistoryTool(this.ledger),
      GetObligationsCalendarTool(this.ledger),
      GetSubscriptionAuditTool(this.ledger, loadHistory: _recurringAmounts),

      // Calculations.
      CalcSafeToSpendTool(this.expenses),
      CalcAffordabilityTool(this.expenses),
      CalcWhatIfTool(this.expenses),
      CalcAnnualiseTool(),
      CalcRepeatPurchaseCostTool(this.expenses),
      CalcBreakEvenTool(),
      CalcSavingsPlanTool(this.expenses),
      CalcGoalComparisonTool(this.expenses),
      CalcSettlementTool(this.ledger),

      // Writes. Registering one does not switch writing on: the runner
      // refuses ToolKind.write unless it was built to allow it, so this
      // list growing is not the decision.
      CreateExpenseTool(this.writes),
      CreateRecurringTool(this.writes),
      CreateLoanTool(this.writes),
      MarkRecurringPaidTool(this.writes),
      MarkLoanSettledTool(this.writes),

      // The composites: one card that stands for several writes, undone as
      // the one thing the user agreed to.
      RetagExpensesTool(this.writes),
      SplitExpenseTool(this.writes),
      MergePeopleTool(this.writes),
    ];

    for (final tool in tools) {
      assert(!_byName.containsKey(tool.name), 'Duplicate tool ${tool.name}');
      _byName[tool.name] = tool;
    }
  }

  final ExpenseToolDeps expenses;
  final LedgerToolDeps ledger;
  final WriteToolDeps writes;

  /// Where a write waits for the user to agree to it.
  WriteGate get gate => writes.gate;

  final Map<String, AgentTool> _byName = {};

  List<AgentTool> get tools => _byName.values.toList();

  AgentTool? tool(String name) => _byName[name];

  List<String> get names => _byName.keys.toList();

  List<AgentTool> ofKind(ToolKind kind) => [
    for (final tool in tools)
      if (tool.kind == kind) tool,
  ];

  /// The full tool-definition list for the API.
  List<Map<String, Object?>> definitions() => [
    for (final tool in tools) tool.definition(),
  ];

  /// Runs one tool call. An unknown name comes back as a result, not an
  /// exception: a model that invents a name has to be able to read why.
  Future<ToolResult> invoke(String name, [Map<String, Object?>? args]) async {
    final tool = _byName[name];
    if (tool == null) {
      return ToolResult.failure(
        ToolError.unknownTool(
          'No tool named "$name". Available: ${names.join(', ')}.',
        ),
      );
    }
    return tool.invoke(args);
  }
}

/// Past amounts of every recurring bill, read out of the audit trail.
///
/// `get_subscription_audit` needs them to flag a price change, and the
/// trail is the only record of what a bill used to cost. Reading them here
/// keeps the tool itself free of the action log.
Future<Map<String, List<double>>> _recurringAmounts() async {
  final past = <String, List<double>>{};
  for (final action in await ActionLogDb.instance.recent(limit: 500)) {
    if (action.targetTable != RecurringExpenseDb.tableRecurring) continue;
    final before = action.before;
    if (before == null) continue;
    for (final row in before) {
      final id = row['id'];
      final amount = row['amount'];
      if (id is! String || amount is! num) continue;
      past.putIfAbsent(id, () => []).add(amount.toDouble());
    }
  }
  // recent() is newest first, so each list arrives latest-first. Flip it,
  // because what matters is the earliest amount on record.
  for (final amounts in past.values) {
    final oldestFirst = amounts.reversed.toList();
    amounts
      ..clear()
      ..addAll(oldestFirst);
  }
  return past;
}
