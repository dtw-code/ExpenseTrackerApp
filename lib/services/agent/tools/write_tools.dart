/// The tools that can change something.
///
/// Each one builds a [PendingWrite] and hands it to the [WriteGate], which
/// decides from [approvalFor] whether it runs now or waits for the user's
/// tap. Either way the commit runs inside `ActionLog.asAgent`, so the row
/// lands in the history screen attributed to the agent, with the
/// conversation it came from and an undo that works like any other.
///
/// Why the tools validate as hard as they do: for a write that runs at
/// once, this is the only thing between a model's guess and the user's
/// records, so a date it could not parse has to be a refusal the model can
/// read and correct rather than a row quietly dated today. For a write
/// that waits, the card is read quickly, and a wrong date or a tag that
/// silently became "uncategorised" is exactly what a tired person taps
/// past. Both cases want the same answer: refuse it here.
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
    ActionLog? log,
    DateTime Function()? clock,
    String Function()? newId,
  }) : expenses = expenses ?? ExpenseRepository(),
       categories = categories ?? CategoryRepository(),
       recurring = recurring ?? RecurringExpenseRepository(),
       recurringDb = recurringDb ?? RecurringExpenseDb.instance,
       loans = loans ?? LoanRepository(),
       loanDb = loanDb ?? LoanDb.instance,
       log = log ?? ActionLog.instance,
       clock = clock ?? DateTime.now,
       newId = newId ?? _timeId;

  final WriteGate gate;
  final ExpenseRepository expenses;
  final CategoryRepository categories;
  final RecurringExpenseRepository recurring;
  final RecurringExpenseDb recurringDb;
  final LoanRepository loans;
  final LoanDb loanDb;

  /// Only the composites need this: a write made of several writes has to
  /// ask for one batch, so it undoes as the one thing it was.
  final ActionLog log;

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

  /// Hands [write] to the gate and returns what the model sees.
  ///
  /// Two shapes of answer, and the model is told which it got rather than
  /// left to assume: `saved: true` for a write that ran, and
  /// `requires_confirmation: true` for one now sitting on a card. The
  /// difference matters because the model has to describe it to the user,
  /// and saying "added it" about a card that is still waiting is a lie
  /// about somebody's money.
  ///
  /// If this exact write already happened in this session, nothing is
  /// offered again: the model is told it is done, which is the honest
  /// answer and stops it asking a third time.
  Future<ToolResult> offer({
    required String title,
    required Map<String, Object?> preview,
    required Future<WriteOutcome> Function(String idempotencyKey) commit,
  }) async {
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
        'note': 'This was already written. Do not ask again.',
      });
    }

    final write = PendingWrite(
      id: deps.newId(),
      toolName: name,
      title: title,
      preview: preview,
      idempotencyKey: key,
      commit: () => commit(key),
    );

    if (approvalFor(name) == WriteApproval.direct) {
      final outcome = await deps.gate.runDirectly(write);
      return ToolResult.ok({
        'saved': true,
        'summary': outcome.summary,
        'record': preview,
        'note':
            'This is written. Tell the user in one line what was recorded. '
            'They can undo it from the chat or from the history screen.',
      });
    }

    return ToolResult.ok(deps.gate.offer(write).toToolResult());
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
      'Record an expense the user has made. Saves it straight away and '
      'tells you what was recorded; the user can undo it. Use the tag ids '
      'from get_taxonomy, never a tag name.';

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'title': stringProp('What it was for, in the user\'s own words.'),
      'amount': numberProp('What it cost, in rupees.'),
      'tag_id': stringProp('The tag it belongs to, from get_taxonomy.'),
      'date': stringProp('The day it happened, YYYY-MM-DD. Defaults to today.'),
    },
    required: ['title', 'amount', 'tag_id'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final title = args.requireString('title');
    final amount = args.requireDouble('amount');
    final tagId = args.requireString('tag_id');
    final now = deps.clock();
    final date =
        args.optionalDate('date') ?? DateTime(now.year, now.month, now.day);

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
      'Saves it straight away and tells you what was recorded; the user '
      'can undo it.';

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
    final kind = args.oneOf('kind', const [
      'expense',
      'income',
    ], fallback: 'expense');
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
      'book and never touch a budget. Saves it straight away and tells you '
      'what was recorded; the user can undo it.';

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'person_name': stringProp(
        'Who it is with. An unknown name creates a new person.',
      ),
      'amount': numberProp('How much, in rupees.'),
      'direction': {
        'type': 'string',
        'description':
            'lend if the user gave the money, borrow if they took '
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
    properties: {'recurring_id': stringProp('The id from get_recurring.')},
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

/// Files a batch of expenses under one tag.
///
/// The triage flow: `get_unreviewed_imports` hands the model a pile of bank
/// alerts sitting on the fallback tag, and this files them. One card for
/// the whole batch, listing every expense on it, because the alternative —
/// ten cards, or one card saying "10 expenses" — is either unusable or
/// untrustworthy.
class RetagExpensesTool extends WriteTool {
  const RetagExpensesTool(super.deps);

  @override
  String get name => 'retag_expenses';

  @override
  String get description =>
      'Move one or many expenses onto a different tag, in a single step. '
      'Use the ids from get_unreviewed_imports or query_expenses and a tag '
      'id from get_taxonomy. Shows the user every expense it would re-tag '
      'and waits for them to confirm; nothing is written by this call.';

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'expense_ids': stringListProp('The expenses to re-tag, by id.'),
      'tag_id': stringProp('The tag to move them to, from get_taxonomy.'),
    },
    required: ['expense_ids', 'tag_id'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final ids = args.stringList('expense_ids');
    final tagId = args.requireString('tag_id');

    if (ids.isEmpty) {
      throw ToolArgumentException(
        ToolError.invalidArgument(
          'Name at least one expense to re-tag.',
          field: 'expense_ids',
        ),
      );
    }

    final catalog = await deps.categories.loadCatalog();
    final tag = catalog.tag(tagId);
    if (tag == null) {
      throw ToolArgumentException(
        ToolError.notFound('No tag with id "$tagId".', field: 'tag_id'),
      );
    }

    final all = await deps.expenses.loadAllExpenses();
    final byId = {for (final expense in all) expense.id: expense};

    // An id that is not there refuses the whole call. Re-tagging nine of ten
    // and saying nothing about the tenth leaves the user believing the job
    // is done.
    final missing = [
      for (final id in ids)
        if (!byId.containsKey(id)) id,
    ];
    if (missing.isNotEmpty) {
      throw ToolArgumentException(
        ToolError.notFound(
          'No expense with id "${missing.first}"'
          '${missing.length > 1 ? ' (and ${missing.length - 1} more)' : ''}.',
          field: 'expense_ids',
        ),
      );
    }

    final chosen = [for (final id in ids) byId[id]!];
    final moving = [
      for (final expense in chosen)
        if (expense.tagId != tagId) expense,
    ];
    if (moving.isEmpty) {
      return ToolResult.ok({
        'already_done': true,
        'summary': chosen.length == 1
            ? '"${chosen.single.title}" is already tagged ${tag.name}.'
            : 'All ${chosen.length} are already tagged ${tag.name}.',
      });
    }

    return offer(
      title: moving.length == 1
          ? 'Re-tag an expense'
          : 'Re-tag ${moving.length} expenses',
      preview: {
        'tag_id': tagId,
        'new_tag': tag.name,
        'count': moving.length,
        'expenses': [
          for (final expense in moving)
            '${isoDay(expense.date)} · ${expense.title} · '
                '${rupees(expense.amount)}',
        ],
      },
      commit: (key) => asAgent(
        moving.length == 1
            ? 'Re-tagged "${moving.single.title}" as ${tag.name}'
            : 'Re-tagged ${moving.length} expenses as ${tag.name}',
        key,
        () => deps.expenses.retagExpenses(moving, tagId),
      ),
    );
  }
}

/// Splits a bill: the user's own share as an expense, everyone else's as a
/// loan they owe.
///
/// Only the user's share is an expense. Paying ₹3,000 for a table of three
/// and recording ₹3,000 against the budget would overstate the month by the
/// ₹2,000 that was never theirs to spend; that ₹2,000 is a loan and lives
/// in the other book. The card says so, because someone who paid ₹3,000 and
/// sees ₹1,000 on a card will otherwise think it is wrong.
class SplitExpenseTool extends WriteTool {
  const SplitExpenseTool(super.deps);

  @override
  String get name => 'split_expense';

  @override
  String get description =>
      'Record a bill the user paid and is owed part of back. Writes their '
      'own share as an expense and each other person\'s share as money lent '
      'to them. Only the user\'s share counts against the budget. Saves the '
      'whole split straight away as one undoable step, and tells you what '
      'was recorded — say plainly that only their own share is an '
      'expense.';

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'title': stringProp('What the bill was for.'),
      'total_amount': numberProp('The whole bill the user paid, in rupees.'),
      'tag_id': stringProp('The tag for the user\'s share, from get_taxonomy.'),
      'shares': objectListProp(
        'What each other person owes. The rest is the user\'s own share.',
        properties: {
          'person_name': stringProp('Who owes it.'),
          'amount': numberProp('How much they owe, in rupees.'),
        },
        required: ['person_name', 'amount'],
      ),
      'date': stringProp('The day of the bill, YYYY-MM-DD. Defaults today.'),
      'due_date': stringProp(
        'When the others should pay back, YYYY-MM-DD. Defaults to 30 days '
        'after the bill.',
      ),
    },
    required: ['title', 'total_amount', 'tag_id', 'shares'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final title = args.requireString('title');
    final total = args.requireDouble('total_amount');
    final tagId = args.requireString('tag_id');
    final now = deps.clock();
    final date =
        args.optionalDate('date') ?? DateTime(now.year, now.month, now.day);
    final dueDate =
        args.optionalDate('due_date') ?? date.add(const Duration(days: 30));

    if (total <= 0) {
      throw ToolArgumentException(
        ToolError.invalidArgument(
          'A bill has to be more than zero.',
          field: 'total_amount',
        ),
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

    final catalog = await deps.categories.loadCatalog();
    final tag = catalog.tag(tagId);
    if (tag == null) {
      throw ToolArgumentException(
        ToolError.notFound('No tag with id "$tagId".', field: 'tag_id'),
      );
    }

    final rows = args.objectList('shares');
    if (rows.isEmpty) {
      throw ToolArgumentException(
        ToolError.invalidArgument(
          'A split needs at least one other person. For a bill the user '
          'paid alone, use create_expense.',
          field: 'shares',
        ),
      );
    }

    final shares = <({String name, double amount})>[];
    for (final row in rows) {
      final share = ToolArgs(row);
      final name = share.requireString('person_name');
      final amount = share.requireDouble('amount');
      if (amount <= 0) {
        throw ToolArgumentException(
          ToolError.invalidArgument(
            'Everyone\'s share has to be more than zero; $name\'s is not.',
            field: 'shares',
          ),
        );
      }
      shares.add((name: name, amount: amount));
    }

    final owed = shares.fold<double>(0, (sum, share) => sum + share.amount);
    final ownShare = money(total - owed);
    if (ownShare <= 0) {
      throw ToolArgumentException(
        ToolError.invalidArgument(
          'The shares come to ${rupees(owed)} of a ${rupees(total)} bill, so '
          'nothing is left as the user\'s own. If they paid for other '
          'people only, record it with create_loan instead.',
          field: 'shares',
        ),
      );
    }

    return offer(
      title: 'Split a bill',
      preview: {
        'title': title,
        'total_paid': money(total),
        'your_share': ownShare,
        'tag_name': tag.name,
        'date': isoDay(date),
        'owed_to_you': [
          for (final share in shares) '${share.name} · ${rupees(share.amount)}',
        ],
        'owed_back_by': isoDay(dueDate),
        'note':
            'Only your share counts against the budget. The rest is '
            'recorded as money lent.',
      },
      commit: (key) => asAgent(
        'Split "$title": ${rupees(ownShare)} yours, '
        '${rupees(owed)} lent',
        key,
        // One batch, so the expense and every loan undo as the one thing
        // they were. createLoan opens a batch of its own and joins this one.
        () => deps.log.batch(() async {
          await deps.expenses.createExpense(
            title: title,
            amount: ownShare,
            date: date,
            tagId: tagId,
          );
          for (final share in shares) {
            await deps.loans.createLoan(
              personName: share.name,
              amount: share.amount,
              type: LoanType.lend,
              dueDate: dueDate,
            );
          }
        }),
      ),
    );
  }
}

/// Folds one person's records into another's.
///
/// Two rows for one person happen easily — "Ramesh" typed once and
/// "ramesh k" the next — and until they are merged every figure about that
/// person is split across two names. This is the only write in the agent's
/// hands that removes a row, so the card says which name disappears and how
/// many records move.
class MergePeopleTool extends WriteTool {
  const MergePeopleTool(super.deps);

  @override
  String get name => 'merge_people';

  @override
  String get description =>
      'Fold a duplicate person into another, moving all their loans across '
      'and removing the duplicate. Use ids from get_people. Shows the user '
      'what moves and what disappears, and waits for them to confirm; '
      'nothing is written by this call.';

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'keep_person_id': stringProp('The person to keep, from get_people.'),
      'remove_person_id': stringProp(
        'The duplicate to fold in and remove, from get_people.',
      ),
    },
    required: ['keep_person_id', 'remove_person_id'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final keepId = args.requireString('keep_person_id');
    final removeId = args.requireString('remove_person_id');

    if (keepId == removeId) {
      throw ToolArgumentException(
        ToolError.invalidArgument(
          'Those are the same person.',
          field: 'remove_person_id',
        ),
      );
    }

    final people = await deps.loanDb.getPeople();
    final keep = people.where((p) => p.personId == keepId).firstOrNull;
    final remove = people.where((p) => p.personId == removeId).firstOrNull;
    if (keep == null) {
      throw ToolArgumentException(
        ToolError.notFound(
          'No person with id "$keepId".',
          field: 'keep_person_id',
        ),
      );
    }
    if (remove == null) {
      throw ToolArgumentException(
        ToolError.notFound(
          'No person with id "$removeId".',
          field: 'remove_person_id',
        ),
      );
    }

    final moving = await deps.loanDb.getLoansForPerson(removeId);
    final pending = moving.where((loan) => loan.isPending).length;

    return offer(
      title: 'Merge two people',
      preview: {
        'keeping': keep.name,
        'removing': remove.name,
        'records_moving': moving.length,
        'still_open': pending,
        'note':
            'The records move to ${keep.name}; ${remove.name} is removed '
            'from people. Their credit score is worked out again from the '
            'merged history.',
      },
      commit: (key) => asAgent(
        'Merged ${remove.name} into ${keep.name}',
        key,
        () => deps.loans.mergePeople(keep: keep, duplicate: remove),
      ),
    );
  }
}
