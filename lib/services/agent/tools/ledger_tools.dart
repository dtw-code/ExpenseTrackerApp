/// Read tools over the two standing ledgers: recurring bills and income, and
/// borrow/lend transactions with people.
///
/// These go to `RecurringExpenseDb` and `LoanDb` rather than to their
/// repositories, deliberately. `RecurringExpenseRepository.loadBoard`
/// reschedules notifications and `LoanRepository.loadBoard` recomputes
/// credit scores; a read tool must not write, and must not touch a plugin.
library;

import 'package:expense_tracker/data/loan_db.dart';
import 'package:expense_tracker/data/recurring_expense_db.dart';
import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/models/person.dart';
import 'package:expense_tracker/models/recurring_expense.dart';
import 'package:expense_tracker/services/agent/agent_tool.dart';
import 'package:expense_tracker/services/agent/tools/expense_tools.dart'
    show isoDay, money;
import 'package:expense_tracker/services/calculators/cost_calculators.dart';
import 'package:expense_tracker/services/calculators/settlement_calculator.dart';

class LedgerToolDeps {
  LedgerToolDeps({
    RecurringExpenseDb? recurring,
    LoanDb? loans,
    DateTime Function()? clock,
  }) : recurring = recurring ?? RecurringExpenseDb.instance,
       loans = loans ?? LoanDb.instance,
       now = clock ?? DateTime.now;

  final RecurringExpenseDb recurring;
  final LoanDb loans;
  final DateTime Function() now;
}

/// Whole days from [from] to [to], ignoring the time of day.
int daysBetween(DateTime from, DateTime to) {
  return DateTime(
    to.year,
    to.month,
    to.day,
  ).difference(DateTime(from.year, from.month, from.day)).inDays;
}

Map<String, Object?> recurringJson(RecurringExpense bill, DateTime now) {
  final dueIn = daysBetween(now, bill.dueDate);
  return {
    'id': bill.id,
    'name': bill.name,
    'amount': money(bill.amount),
    'direction': bill.isExpense ? 'expense' : 'income',
    'cycle': bill.isMonthly ? 'monthly' : 'weekly',
    'next_due': isoDay(bill.dueDate),
    'days_until_due': dueIn,
    'pending': bill.isPending,
    'overdue': bill.isPending && dueIn < 0,
    'last_paid': bill.lastPaidDate == null ? null : isoDay(bill.lastPaidDate!),
  };
}

Map<String, Object?> loanJson(Loan loan, DateTime now) {
  final dueIn = daysBetween(now, loan.dueDate);
  return {
    'id': loan.transId,
    'person_id': loan.personId,
    'person_name': loan.personName,
    'amount': money(loan.amount),
    'type': loan.type.name,
    'direction': loan.type == LoanType.lend ? 'owed_to_user' : 'owed_by_user',
    'due_date': isoDay(loan.dueDate),
    'created_at': isoDay(loan.createdAt),
    'pending': loan.isPending,
    'days_until_due': loan.isPending ? dueIn : null,
    'days_overdue': loan.isPending && dueIn < 0 ? -dueIn : 0,
    'settled_on': loan.actualReturnDate == null
        ? null
        : isoDay(loan.actualReturnDate!),
    'days_late': loan.daysLate,
  };
}

class GetRecurringTool extends AgentTool {
  const GetRecurringTool(this.deps);

  final LedgerToolDeps deps;

  @override
  String get name => 'get_recurring';

  @override
  String get description =>
      'Recurring bills and recurring income: amount, cycle, next due date, '
      'last settled date and whether it is overdue.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'status': stringProp(
        'Which ones to return. Default all.',
        values: const ['pending', 'paid', 'all'],
      ),
      'direction': stringProp(
        'Limit to bills or to income. Default both.',
        values: const ['expense', 'income', 'all'],
      ),
    },
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final status = args.oneOf('status', const [
      'pending',
      'paid',
      'all',
    ], fallback: 'all');
    final direction = args.oneOf('direction', const [
      'expense',
      'income',
      'all',
    ], fallback: 'all');
    final now = deps.now();

    final all = await deps.recurring.getAll();
    final rows = [
      for (final bill in all)
        if ((status == 'all' ||
                (status == 'pending' ? bill.isPending : !bill.isPending)) &&
            (direction == 'all' ||
                (direction == 'expense' ? bill.isExpense : !bill.isExpense)))
          bill,
    ];

    var committed = 0.0;
    var expected = 0.0;
    for (final bill in rows) {
      if (!bill.isPending) continue;
      if (bill.isExpense) {
        committed += bill.amount;
      } else {
        expected += bill.amount;
      }
    }

    return ToolResult.ok({
      'status': status,
      'direction': direction,
      'count': rows.length,
      'pending_outgoing_total': money(committed),
      'pending_incoming_total': money(expected),
      'recurring': [for (final bill in rows) recurringJson(bill, now)],
    });
  }
}

class GetLoansTool extends AgentTool {
  const GetLoansTool(this.deps);

  final LedgerToolDeps deps;

  @override
  String get name => 'get_loans';

  @override
  String get description =>
      'Borrow and lend transactions with due dates, days overdue and '
      'settled dates. Loans are a separate book: they never enter a budget '
      'figure.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'status': stringProp(
        'Which ones to return. Default pending.',
        values: const ['pending', 'settled', 'all'],
      ),
      'person_id': stringProp('Limit to one person.'),
      'month': stringProp('Only transactions created in this month, YYYY-MM.'),
    },
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final status = args.oneOf('status', const [
      'pending',
      'settled',
      'all',
    ], fallback: 'pending');
    final personId = args.optionalString('person_id');
    final month = args.optionalMonth('month');
    final now = deps.now();

    if (personId != null) {
      final people = await deps.loans.getPeople();
      if (!people.any((person) => person.personId == personId)) {
        return ToolResult.failure(
          ToolError.notFound(
            'No person with id "$personId".',
            field: 'person_id',
          ),
        );
      }
    }

    final rows = await deps.loans.getLoans(
      pendingOnly: switch (status) {
        'pending' => true,
        'settled' => false,
        _ => null,
      },
      personId: personId,
      month: month,
    );

    var owedToUser = 0.0;
    var owedByUser = 0.0;
    for (final loan in rows) {
      if (!loan.isPending) continue;
      if (loan.type == LoanType.lend) {
        owedToUser += loan.amount;
      } else {
        owedByUser += loan.amount;
      }
    }

    return ToolResult.ok({
      'status': status,
      'count': rows.length,
      'pending_owed_to_user': money(owedToUser),
      'pending_owed_by_user': money(owedByUser),
      'loans': [for (final loan in rows) loanJson(loan, now)],
    });
  }
}

class GetPeopleTool extends AgentTool {
  const GetPeopleTool(this.deps);

  final LedgerToolDeps deps;

  @override
  String get name => 'get_people';

  @override
  String get description =>
      'People in the loan ledger with their credit score and what is still '
      'outstanding either way.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema();

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final people = await deps.loans.getPeople();
    final loans = await deps.loans.getLoans();

    final byPerson = <String, List<Loan>>{};
    for (final loan in loans) {
      byPerson.putIfAbsent(loan.personId, () => []).add(loan);
    }

    final rows = [
      for (final person in people)
        _personJson(person, byPerson[person.personId] ?? const []),
    ];
    rows.sort(
      (a, b) => (b['outstanding_net']! as double).abs().compareTo(
        (a['outstanding_net']! as double).abs(),
      ),
    );

    return ToolResult.ok({'count': rows.length, 'people': rows});
  }

  Map<String, Object?> _personJson(Person person, List<Loan> loans) {
    var lent = 0.0;
    var borrowed = 0.0;
    var pending = 0;
    var overdue = 0;
    final now = deps.now();
    for (final loan in loans) {
      if (!loan.isPending) continue;
      pending++;
      if (daysBetween(now, loan.dueDate) < 0) overdue++;
      if (loan.type == LoanType.lend) {
        lent += loan.amount;
      } else {
        borrowed += loan.amount;
      }
    }
    return {
      'person_id': person.personId,
      'name': person.name,
      'credit_score': person.creditScore,
      'transactions': loans.length,
      'pending_count': pending,
      'overdue_count': overdue,
      'owed_to_user': money(lent),
      'owed_by_user': money(borrowed),
      'outstanding_net': money(lent - borrowed),
    };
  }
}

class GetPersonHistoryTool extends AgentTool {
  const GetPersonHistoryTool(this.deps);

  final LedgerToolDeps deps;

  @override
  String get name => 'get_person_history';

  @override
  String get description =>
      'Every transaction with one person, settled and pending, and what each '
      'one did to their credit score: repaid on time, repaid late, or still '
      'open and overdue.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {'person_id': stringProp('Who to look up.')},
    required: ['person_id'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final personId = args.requireString('person_id');
    final people = await deps.loans.getPeople();
    final person = people
        .where((candidate) => candidate.personId == personId)
        .firstOrNull;
    if (person == null) {
      return ToolResult.failure(
        ToolError.notFound(
          'No person with id "$personId".',
          field: 'person_id',
        ),
      );
    }

    final loans = await deps.loans.getLoansForPerson(personId);
    final now = deps.now();

    var onTime = 0;
    var late = 0;
    var openOverdue = 0;
    final rows = <Map<String, Object?>>[];
    for (final loan in loans) {
      final overdue = loan.isPending && daysBetween(now, loan.dueDate) < 0;
      final String effect;
      if (loan.isCompleted && loan.daysLate == 0) {
        onTime++;
        effect = 'repaid_on_time';
      } else if (loan.isCompleted) {
        late++;
        effect = 'repaid_${loan.daysLate}_days_late';
      } else if (overdue) {
        openOverdue++;
        effect = 'open_and_overdue';
      } else {
        effect = 'open';
      }
      rows.add({...loanJson(loan, now), 'score_effect': effect});
    }
    rows.sort(
      (a, b) =>
          (b['created_at']! as String).compareTo(a['created_at']! as String),
    );

    // The score is recomputed from this same history by LoanDb.scoreFor, so
    // the breakdown explains the stored number rather than second-guessing it.
    return ToolResult.ok({
      'person_id': person.personId,
      'name': person.name,
      'credit_score': person.creditScore,
      'score_from_history': LoanDb.scoreFor(loans),
      'transactions': rows.length,
      'repaid_on_time': onTime,
      'repaid_late': late,
      'open_and_overdue': openOverdue,
      'history': rows,
    });
  }
}

class GetObligationsCalendarTool extends AgentTool {
  const GetObligationsCalendarTool(this.deps);

  final LedgerToolDeps deps;

  @override
  String get name => 'get_obligations_calendar';

  @override
  String get description =>
      'Everything already committed in a date range, in one dated list: '
      'pending bills, expected income, and loan due dates. The running '
      'total covers bills only. Loan rows are there for awareness and are '
      'never summed into a budget figure.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'from': stringProp('First day to include, YYYY-MM-DD.'),
      'to': stringProp('Last day to include, YYYY-MM-DD.'),
    },
    required: ['from', 'to'],
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final from = args.requireDate('from');
    final to = args.requireDate('to');
    if (to.isBefore(from)) {
      return const ToolResult.failure(
        ToolError.invalidArgument('"to" is before "from".', field: 'to'),
      );
    }
    final now = deps.now();

    final entries = <Map<String, Object?>>[];

    for (final bill in await deps.recurring.getAll()) {
      if (!bill.isPending) continue;
      for (final due in _occurrencesIn(bill, from, to)) {
        entries.add({
          'date': isoDay(due),
          'kind': bill.isExpense ? 'bill' : 'income',
          'id': bill.id,
          'name': bill.name,
          'amount': money(bill.amount),
          'cycle': bill.isMonthly ? 'monthly' : 'weekly',
          'counts_toward_total': bill.isExpense,
          'overdue': daysBetween(now, due) < 0,
        });
      }
    }

    for (final loan in await deps.loans.getLoans(pendingOnly: true)) {
      final due = RecurringExpense.dayOf(loan.dueDate);
      if (due.isBefore(from) || due.isAfter(to)) continue;
      entries.add({
        'date': isoDay(due),
        'kind': loan.type == LoanType.lend ? 'loan_incoming' : 'loan_outgoing',
        'id': loan.transId,
        'name': loan.personName,
        'amount': money(loan.amount),
        'counts_toward_total': false,
        'overdue': daysBetween(now, due) < 0,
      });
    }

    entries.sort(
      (a, b) => (a['date']! as String).compareTo(b['date']! as String),
    );

    var running = 0.0;
    var expectedIn = 0.0;
    for (final entry in entries) {
      if (entry['kind'] == 'bill') {
        running += entry['amount']! as double;
        entry['running_bill_total'] = money(running);
      } else if (entry['kind'] == 'income') {
        expectedIn += entry['amount']! as double;
      }
    }

    return ToolResult.ok({
      'from': isoDay(from),
      'to': isoDay(to),
      'count': entries.length,
      'bills_total': money(running),
      'expected_income_total': money(expectedIn),
      'note':
          'bills_total covers pending bills only. Loan rows are listed for '
          'awareness and are not part of any total here.',
      'entries': entries,
    });
  }

  /// Every due date a pending bill has inside the window. A monthly bill
  /// lands on its day of the month; a weekly one on its weekday. The stored
  /// due date is the next one, so earlier occurrences are not invented.
  List<DateTime> _occurrencesIn(
    RecurringExpense bill,
    DateTime from,
    DateTime to,
  ) {
    final occurrences = <DateTime>[];
    var due = RecurringExpense.dayOf(bill.dueDate);

    // An overdue bill is still owed once: report it on its own date.
    if (due.isBefore(from)) {
      if (!bill.isPending) return occurrences;
      occurrences.add(due);
      while (due.isBefore(from)) {
        due = _next(bill, due);
      }
    }

    while (!due.isAfter(to)) {
      occurrences.add(due);
      due = _next(bill, due);
    }
    return occurrences;
  }

  DateTime _next(RecurringExpense bill, DateTime from) {
    if (!bill.isMonthly) return from.add(const Duration(days: 7));
    final month = from.month + 1;
    final lastDay = DateTime(from.year, month + 1, 0).day;
    return DateTime(from.year, month, from.day.clamp(1, lastDay));
  }
}

/// Past amounts per bill id, oldest first.
typedef AmountHistory = Future<Map<String, List<double>>> Function();

class GetSubscriptionAuditTool extends AgentTool {
  const GetSubscriptionAuditTool(this.deps, {this.loadHistory});

  final LedgerToolDeps deps;

  /// Where past amounts come from, used to flag a price change. The
  /// registry reads them out of the audit trail; without it the audit still
  /// works, it just flags nothing.
  final AmountHistory? loadHistory;

  @override
  String get name => 'get_subscription_audit';

  @override
  String get description =>
      'Every recurring bill annualised and ranked by yearly cost, with any '
      'amount change recorded in the audit trail flagged. Says what each '
      'one costs a year; it does not say which to cancel.';

  @override
  ToolKind get kind => ToolKind.read;

  @override
  Map<String, Object?> get schema => toolSchema();

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final now = deps.now();
    final history = loadHistory == null
        ? const <String, List<double>>{}
        : await loadHistory!();
    final bills = [
      for (final bill in await deps.recurring.getAll())
        if (bill.isExpense) bill,
    ];

    final rows = <Map<String, Object?>>[];
    var perYear = 0.0;
    for (final bill in bills) {
      final cost = calcAnnualise(
        bill.amount,
        bill.isMonthly ? SpendCycle.month : SpendCycle.week,
      );
      perYear += cost.perYear;

      final past = history[bill.id] ?? const <double>[];
      final changed = past.isNotEmpty && past.first != bill.amount;
      rows.add({
        ...recurringJson(bill, now),
        'per_week': money(cost.perWeek),
        'per_month': money(cost.perMonth),
        'per_year': money(cost.perYear),
        'amount_changed': changed,
        if (changed) 'previous_amounts': [for (final old in past) money(old)],
        if (changed) 'first_recorded_amount': money(past.first),
      });
    }

    rows.sort(
      (a, b) => (b['per_year']! as double).compareTo(a['per_year']! as double),
    );

    return ToolResult.ok({
      'count': rows.length,
      'total_per_year': money(perYear),
      'total_per_month': money(perYear / 12),
      'subscriptions': rows,
    });
  }
}

/// Settling up between people. The one calculator that reads loans, and it
/// touches no budget figure.
class CalcSettlementTool extends AgentTool {
  const CalcSettlementTool(this.deps);

  final LedgerToolDeps deps;

  @override
  String get name => 'calc_settlement';

  @override
  String get description =>
      'Nets every pending transaction per person and lists the transfers '
      'that would clear it. Loan ledger only: no budget figure changes.';

  @override
  ToolKind get kind => ToolKind.calculation;

  @override
  Map<String, Object?> get schema => toolSchema(
    properties: {
      'person_ids': stringListProp('Limit to these people. Default everyone.'),
    },
  );

  @override
  Future<ToolResult> run(ToolArgs args) async {
    final personIds = args.stringList('person_ids');
    final loans = await deps.loans.getLoans(pendingOnly: true);
    final settlement = calcSettlement(
      loans,
      personIds: personIds.isEmpty ? null : personIds,
    );

    return ToolResult.ok({
      'owed_to_user': money(settlement.owedToUser),
      'owed_by_user': money(settlement.owedByUser),
      'net_position': money(settlement.netPosition),
      'is_clear': settlement.isClear,
      'positions': [
        for (final position in settlement.positions)
          {
            'person_id': position.personId,
            'person_name': position.personName,
            'lent': money(position.lent),
            'borrowed': money(position.borrowed),
            'net': money(position.net),
            'transactions': position.transactions,
          },
      ],
      'transfers': [
        for (final transfer in settlement.transfers)
          {
            'person_id': transfer.personId,
            'person_name': transfer.personName,
            'amount': money(transfer.amount),
            'direction': transfer.toUser ? 'they_pay_user' : 'user_pays_them',
          },
      ],
    });
  }
}
