/// The tools that can change something — and never do so on their own.
///
/// Every tool here returns a preview and registers a [PendingWrite] with
/// the [WriteGate]. None of them writes. The commit runs from the gate when
/// the user taps Confirm, inside `ActionLog.asAgent`, so the row lands in
/// the history screen attributed to the agent with the conversation it came
/// from and an undo that works like any other.
///
/// Why the tools validate as hard as they do, given that a person sees the
/// card before anything happens: a card is read quickly, and a wrong date
/// or a tag that silently became "uncategorised" is exactly what a tired
/// person taps past. Layer 1 refusing it outright gives the model something
/// to correct; a card that quietly misrepresents the record does not.
library;

import 'package:expense_tracker/data/category_repository.dart';
import 'package:expense_tracker/data/expense_repository.dart';
import 'package:expense_tracker/data/loan_db.dart';
import 'package:expense_tracker/data/loan_repository.dart';
import 'package:expense_tracker/data/recurring_expense_db.dart';
import 'package:expense_tracker/data/recurring_expense_repository.dart';
import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/services/action_log.dart';
import 'package:expense_tracker/services/agent/agent_tool.dart';
import 'package:expense_tracker/services/agent/tools/expense_tools.dart';
import 'package:expense_tracker/services/agent/write_gate.dart';

/// What every write tool needs: somewhere to park the pending write, and
/// the repositories to run it through.
class WriteToolDeps {
  WriteToolDeps({
    required this.gate,
    ExpenseRepository? expenses,
    CategoryRepository? categories,
    RecurringExpenseRepository? recurring,
    RecurringExpenseDb? recurringDb,
    LoanRepository? loans,
    LoanDb? loanDb,
    DateTime Function()? clock,
    String Function()? newId,
  }) : expenses = expenses ?? ExpenseRepository(),
       categories = categories ?? CategoryRepository(),
       recurring = recurring ?? RecurringExpenseRepository(),
       recurringDb = recurringDb ?? RecurringExpenseDb.instance,
       loans = loans ?? LoanRepository(),
       loanDb = loanDb ?? LoanDb.instance,
       clock = clock ?? DateTime.now,
       newId = newId ?? _timeId;

  final WriteGate gate;
  final ExpenseRepository expenses;
  final CategoryRepository categories;
  final RecurringExpenseRepository recurring;
  final RecurringExpenseDb recurringDb;
  final LoanRepository loans;
  final LoanDb loanDb;
  final DateTime Function() clock;
  final String Function() newId;

  /// Which conversation and turn the current tool call belongs to.
  ///
  /// Set by the runner before a turn. The idempotency key is built from it,
  /// so a write asked for twice in one turn is one write.
  String conversationId = 'none';
  int turn = 0;

  static String _timeId() =>
      'w-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
}

/// Shared behaviour: build the key, register the pending write, answer the
/// model with the preview.
abstract class WriteTool extends AgentTool {
  const WriteTool(this.deps);

  final WriteToolDeps deps;

  @override
  ToolKind get kind => ToolKind.write;

  /// Registers [write] and returns what the model sees.
  ///
  /// If this exact write already committed in this session, nothing is
  /// offered again: the model is told it is done, which is the honest
  /// answer and stops it asking a third time.
  ToolResult offer({
    required String title,
    required Map<String, Object?> preview,
    required Future<WriteOutcome> Function(String idempotencyKey) commit,
  }) {
    final key = idempotencyKeyFor(
      conversationId: deps.conversationId,
      turn: deps.turn,
      toolName: name,
      arguments: preview,
    );

    final done = deps.gate.outcomeFor(key);
    if (done != null) {
      return ToolResult.ok({
        'already_done': true,
        'summary': done.summary,
        'note': 'This was already confirmed and written. Do not ask again.',
      });
    }

    final pending = deps.gate.offer(
      PendingWrite(
        id: deps.newId(),
        toolName: name,
        title: title,
        preview: preview,
        idempotencyKey: key,
        commit: () => commit(key),
      ),
    );
    return ToolResult.ok(pending.toToolResult());
  }

  /// Runs a repository write as the agent, and reports what it did.
  ///
  /// The log entries it produces are collected so the chat's Undo has an
  /// action id to call, and the idempotency key goes down with it so the
  /// unique index — not a check in Dart — is what makes a repeat
  /// impossible.
  Future<WriteOutcome> asAgent(
    String summary,
    String idempotencyKey,
    Future<void> Function() body,
  ) async {
    final recorded = <String>[];
    await ActionLog.asAgent(
      deps.conversationId,
      body,
      collectInto: recorded,
      idempotencyKey: idempotencyKey,
    );
    return WriteOutcome(
      summary: summary,
      // The first entry: undoing any member of a batch reverses the whole
      // batch, and the first is the one that carries the key.
      actionId: recorded.firstOrNull,
    );
  }
}

/// Records an expense.
class CreateExpenseTool extends WriteTool {
  const CreateExpenseTool(super.deps);

  @override
  String get name => 'create_expense';

  @override
  String get description =>
      'Record an expense the user has made. Shows them the exact record and '
      'waits for them to confirm it in the app; nothing is written by this '
      'call. Use the tag ids from get_taxonomy, never a tag name.';

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'title': stringProp('What it was for, in the user\'s own words.'),
      'amount': numberProp('What it cost, in rupees.'),
      'tag_id': stringProp('The tag it belongs to, from get_taxonomy.'),
      'date': stringProp(
        'The day it happened, YYYY-MM-DD. Defaults to today.',
      ),
    },
    required: ['title', 'amount', 'tag_id'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final title = args.requireString('title');
    final amount = args.requireDouble('amount');
    final tagId = args.requireString('tag_id');
    final now = deps.clock();
    final date = args.optionalDate('date') ?? DateTime(now.year, now.month, now.day);

    if (amount <= 0) {
      throw ToolArgumentException(
        ToolError.invalidArgument(
          'An expense has to be more than zero.',
          field: 'amount',
        ),
      );
    }

    // A tag that does not exist would land the expense in "uncategorised"
    // without anyone being told, which is worse than refusing.
    final catalog = await deps.categories.loadCatalog();
    final tag = catalog.tag(tagId);
    if (tag == null) {
      throw ToolArgumentException(
        ToolError.notFound('No tag with id "$tagId".', field: 'tag_id'),
      );
    }

    if (date.isAfter(now.add(const Duration(days: 1)))) {
      throw ToolArgumentException(
        ToolError.invalidArgument(
          'That date is in the future. Record it when it happens.',
          field: 'date',
        ),
      );
    }

    final clean = title.trim();
    return offer(
      title: 'Add an expense',
      preview: {
        'title': clean,
        'amount': money(amount),
        'tag_id': tagId,
        'tag_name': tag.name,
        'date': isoDay(date),
      },
      commit: (key) => asAgent(
        'Added "$clean" for ${rupees(amount)}',
        key,
        () => deps.expenses.createExpense(
          title: clean,
          amount: amount,
          date: date,
          tagId: tagId,
        ),
      ),
    );
  }
}

/// Records a bill or an income that repeats.
class CreateRecurringTool extends WriteTool {
  const CreateRecurringTool(super.deps);

  @override
  String get name => 'create_recurring';

  @override
  String get description =>
      'Add a bill or an income that repeats, such as rent or a salary. '
      'Shows the user the exact record and waits for them to confirm it; '
      'nothing is written by this call.';

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'name': stringProp('What it is, e.g. Rent or Netflix.'),
      'amount': numberProp('How much, in rupees.'),
      'due_date': stringProp('When it is next due, YYYY-MM-DD.'),
      'monthly': boolProp(
        'True if it repeats every month, false for a one-off. Default true.',
      ),
      'kind': {
        'type': 'string',
        'description': 'Whether money goes out or comes in. Default expense.',
        'enum': ['expense', 'income'],
      },
    },
    required: ['name', 'amount', 'due_date'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final name = args.requireString('name').trim();
    final amount = args.requireDouble('amount');
    final dueDate = args.requireDate('due_date');
    final monthly = args.optionalBool('monthly', fallback: true);
    final kind = args.oneOf(
      'kind',
      const ['expense', 'income'],
      fallback: 'expense',
    );
    final isExpense = kind == 'expense';

    if (amount <= 0) {
      throw ToolArgumentException(
        ToolError.invalidArgument(
          'A repeating entry has to be more than zero.',
          field: 'amount',
        ),
      );
    }

    return offer(
      title: isExpense ? 'Add a bill' : 'Add an income',
      preview: {
        'name': name,
        'amount': money(amount),
        'due_date': isoDay(dueDate),
        'monthly': monthly,
        'kind': kind,
      },
      commit: (key) => asAgent(
        'Added "$name" for ${rupees(amount)}',
        key,
        () => deps.recurring.create(
          name: name,
          amount: amount,
          dueDate: dueDate,
          isMonthly: monthly,
          isExpense: isExpense,
        ),
      ),
    );
  }
}

/// Records money lent or borrowed.
class CreateLoanTool extends WriteTool {
  const CreateLoanTool(super.deps);

  @override
  String get name => 'create_loan';

  @override
  String get description =>
      'Record money lent to or borrowed from someone. Loans are a separate '
      'book and never touch a budget. Shows the user the exact record and '
      'waits for them to confirm it; nothing is written by this call.';

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'person_name': stringProp(
        'Who it is with. An unknown name creates a new person.',
      ),
      'amount': numberProp('How much, in rupees.'),
      'direction': {
        'type': 'string',
        'description': 'lend if the user gave the money, borrow if they took '
            'it.',
        'enum': ['lend', 'borrow'],
      },
      'due_date': stringProp('When it is expected back, YYYY-MM-DD.'),
    },
    required: ['person_name', 'amount', 'direction', 'due_date'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final personName = args.requireString('person_name').trim();
    final amount = args.requireDouble('amount');
    final direction = args.oneOf('direction', const ['lend', 'borrow']);
    final dueDate = args.requireDate('due_date');

    if (amount <= 0) {
      throw ToolArgumentException(
        ToolError.invalidArgument(
          'A loan has to be more than zero.',
          field: 'amount',
        ),
      );
    }
    if (personName.isEmpty) {
      throw ToolArgumentException(
        ToolError.invalidArgument('Who is it with?', field: 'person_name'),
      );
    }

    final existing = await deps.loans.findPerson(personName);
    final type = direction == 'lend' ? LoanType.lend : LoanType.borrow;

    return offer(
      title: direction == 'lend' ? 'Record money lent' : 'Record money owed',
      preview: {
        'person_name': personName,
        'new_person': existing == null,
        'amount': money(amount),
        'direction': direction,
        'due_date': isoDay(dueDate),
      },
      commit: (key) => asAgent(
        direction == 'lend'
            ? 'Lent ${rupees(amount)} to $personName'
            : 'Borrowed ${rupees(amount)} from $personName',
        key,
        () => deps.loans.createLoan(
          personName: personName,
          amount: amount,
          type: type,
          dueDate: dueDate,
        ),
      ),
    );
  }
}

/// Marks a bill paid.
class MarkRecurringPaidTool extends WriteTool {
  const MarkRecurringPaidTool(super.deps);

  @override
  String get name => 'mark_recurring_paid';

  @override
  String get description =>
      'Mark a repeating bill as paid for this cycle. Use the id from '
      'get_recurring. Shows the user what will change and waits for them to '
      'confirm it; nothing is written by this call.';

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'recurring_id': stringProp('The id from get_recurring.'),
    },
    required: ['recurring_id'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final id = args.requireString('recurring_id');
    final all = await deps.recurringDb.getAll();
    final entry = all.where((item) => item.id == id).firstOrNull;
    if (entry == null) {
      throw ToolArgumentException(
        ToolError.notFound(
          'No repeating entry with id "$id".',
          field: 'recurring_id',
        ),
      );
    }
    if (!entry.isPending) {
      return ToolResult.ok({
        'already_done': true,
        'summary': '"${entry.name}" is already marked paid for this cycle.',
      });
    }

    return offer(
      title: 'Mark a bill paid',
      preview: {
        'recurring_id': id,
        'name': entry.name,
        'amount': money(entry.amount),
        'due_date': isoDay(entry.dueDate),
      },
      commit: (key) => asAgent(
        'Marked "${entry.name}" paid',
        key,
        () => deps.recurring.markPaid(entry),
      ),
    );
  }
}

/// Marks a loan settled.
class MarkLoanSettledTool extends WriteTool {
  const MarkLoanSettledTool(super.deps);

  @override
  String get name => 'mark_loan_settled';

  @override
  String get description =>
      'Mark a loan as settled — the money has come back, or been paid back. '
      'Use the id from get_loans. Shows the user what will change and waits '
      'for them to confirm it; nothing is written by this call.';

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'loan_id': stringProp('The id from get_loans.'),
      'settled_on': stringProp(
        'The day it was settled, YYYY-MM-DD. Defaults to today.',
      ),
    },
    required: ['loan_id'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final id = args.requireString('loan_id');
    final now = deps.clock();
    final settledOn =
        args.optionalDate('settled_on') ??
        DateTime(now.year, now.month, now.day);

    final open = await deps.loanDb.getLoans();
    final loan = open.where((item) => item.transId == id).firstOrNull;
    if (loan == null) {
      throw ToolArgumentException(
        ToolError.notFound('No loan with id "$id".', field: 'loan_id'),
      );
    }
    if (!loan.isPending) {
      return ToolResult.ok({
        'already_done': true,
        'summary': 'That loan with ${loan.personName} is already settled.',
      });
    }

    return offer(
      title: 'Settle a loan',
      preview: {
        'loan_id': id,
        'person_name': loan.personName,
        'amount': money(loan.amount),
        'direction': loan.type.name,
        'settled_on': isoDay(settledOn),
      },
      commit: (key) => asAgent(
        'Settled ${rupees(loan.amount)} with ${loan.personName}',
        key,
        () => deps.loans.markComplete(loan, returnedOn: settledOn),
      ),
    );
  }
}
