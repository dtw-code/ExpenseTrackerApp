import 'package:expense_tracker/data/loan_db.dart';
import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/models/person.dart';
import 'package:expense_tracker/services/action_log.dart';

/// Filter state for the borrow/lend screen.
class LoanFilter {
  const LoanFilter({
    this.status = LoanStatusFilter.pending,
    this.personId,
    this.month,
  });

  final LoanStatusFilter status;
  final String? personId;
  final DateTime? month;

  /// True while the screen shows its default view (pending only, no filters).
  bool get isDefault =>
      status == LoanStatusFilter.pending && personId == null && month == null;

  bool get hasPersonOrMonth => personId != null || month != null;

  LoanFilter copyWith({
    LoanStatusFilter? status,
    String? personId,
    DateTime? month,
    bool clearPerson = false,
    bool clearMonth = false,
  }) {
    return LoanFilter(
      status: status ?? this.status,
      personId: clearPerson ? null : (personId ?? this.personId),
      month: clearMonth ? null : (month ?? this.month),
    );
  }

  bool? get pendingOnly {
    switch (status) {
      case LoanStatusFilter.pending:
        return true;
      case LoanStatusFilter.completed:
        return false;
      case LoanStatusFilter.all:
        return null;
    }
  }
}

enum LoanStatusFilter { pending, completed, all }

/// Everything the borrow/lend screen needs for one render.
class LoanBoardData {
  const LoanBoardData({
    required this.loans,
    required this.summary,
    required this.people,
    required this.months,
    required this.hasAnyPending,
  });

  final List<Loan> loans;
  final LoanSummary summary;
  final List<Person> people;
  final List<DateTime> months;

  /// Independent of the active filter, used for the empty-state decision.
  final bool hasAnyPending;

  static const LoanBoardData empty = LoanBoardData(
    loans: [],
    summary: LoanSummary.empty,
    people: [],
    months: [],
    hasAnyPending: false,
  );
}

/// Single entry point the UI uses for people and borrow/lend transactions.
class LoanRepository {
  LoanRepository({LoanDb? db, ActionLog? log})
    : _db = db ?? LoanDb.instance,
      _log = log ?? ActionLog.instance;

  final LoanDb _db;
  final ActionLog _log;

  Future<LoanBoardData> loadBoard(LoanFilter filter) async {
    // Overdue pending items shift scores, so refresh them before reading.
    await _db.recomputeAllCreditScores();

    final loans = await _db.getLoans(
      pendingOnly: filter.pendingOnly,
      personId: filter.personId,
      month: filter.month,
    );

    final pending = await _db.getLoans(pendingOnly: true);
    final people = await _db.getPeople();
    final months = await _db.getMonthsWithLoans();

    return LoanBoardData(
      loans: loans,
      summary: LoanSummary.fromLoans(pending),
      people: people,
      months: months,
      hasAnyPending: pending.isNotEmpty,
    );
  }

  Future<List<Person>> loadPeople() => _db.getPeople();

  Future<Person?> findPerson(String name) => _db.findPersonByName(name);

  /// Creates a transaction, registering the person on first use.
  ///
  /// Three rows can move here — the person, the loan, and the person's
  /// recomputed score — so the writes share one batch and undo together.
  Future<Loan> createLoan({
    required String personName,
    required double amount,
    required LoanType type,
    required DateTime dueDate,
  }) {
    return _log.batch(() async {
      // Inside a batch the read has to use the open transaction.
      final existing = await _db.findPersonByName(
        personName,
        executor: ActionLog.currentExecutor,
      );
      final person = existing ?? Person.create(personName);

      if (existing == null) {
        await _log.record(
          toolName: 'create_person',
          summary: 'Added ${person.name} to people',
          table: ActionLog.tablePeople,
          ids: [person.personId],
          mutate: (txn) => _db.insertPerson(person, executor: txn),
        );
      }

      final loan = Loan.create(
        personId: person.personId,
        personName: person.name,
        amount: amount,
        type: type,
        dueDate: dueDate,
      );

      await _log.record(
        toolName: 'create_loan',
        summary: type == LoanType.lend
            ? 'Lent ${rupees(amount)} to ${person.name}'
            : 'Borrowed ${rupees(amount)} from ${person.name}',
        table: ActionLog.tableLoans,
        ids: [loan.transId],
        mutate: (txn) => _db.insertLoan(loan, executor: txn),
      );

      await _rescore(person.personId, person.name);
      return loan;
    });
  }

  /// Settles a transaction and refreshes the person's credit score.
  Future<Loan> markComplete(Loan loan, {DateTime? returnedOn}) {
    return _log.batch(() async {
      final settled = loan.copyWith(
        actualReturnDate: returnedOn ?? DateTime.now(),
      );
      await _log.record(
        toolName: 'settle_loan',
        summary: '${rupees(loan.amount)} with ${loan.personName} settled',
        table: ActionLog.tableLoans,
        ids: [loan.transId],
        mutate: (txn) => _db.updateLoan(settled, executor: txn),
      );
      await _rescore(loan.personId, loan.personName);
      return settled;
    });
  }

  /// Puts a settled transaction back into the pending list.
  Future<Loan> markPending(Loan loan) {
    return _log.batch(() async {
      final reopened = loan.copyWith(clearActualReturnDate: true);
      await _log.record(
        toolName: 'unsettle_loan',
        summary: '${rupees(loan.amount)} with ${loan.personName} reopened',
        table: ActionLog.tableLoans,
        ids: [loan.transId],
        mutate: (txn) => _db.updateLoan(reopened, executor: txn),
      );
      await _rescore(loan.personId, loan.personName);
      return reopened;
    });
  }

  Future<void> deleteLoan(Loan loan) {
    return _log.batch(() async {
      await _log.record(
        toolName: 'delete_loan',
        summary: 'Deleted ${rupees(loan.amount)} with ${loan.personName}',
        table: ActionLog.tableLoans,
        ids: [loan.transId],
        mutate: (txn) => _db.deleteLoan(loan.transId, executor: txn),
      );
      await _rescore(loan.personId, loan.personName);
    });
  }

  /// Re-inserts a deleted transaction, for the undo snackbar.
  Future<void> restoreLoan(Loan loan) {
    return _log.batch(() async {
      await _log.record(
        toolName: 'restore_loan',
        summary: 'Restored ${rupees(loan.amount)} with ${loan.personName}',
        table: ActionLog.tableLoans,
        ids: [loan.transId],
        mutate: (txn) => _db.insertLoan(loan, executor: txn),
      );
      await _rescore(loan.personId, loan.personName);
    });
  }

  /// Moves every loan from [duplicate] onto [keep] and removes the
  /// duplicate, as one batch.
  ///
  /// Two rows for one person happen easily — "Ramesh" typed once and
  /// "ramesh k" the next time — and until they are merged, every figure
  /// about that person is split across two names. The loans themselves do
  /// not change apart from who they point at, and the surviving person's
  /// score is recomputed from the merged history, because a score carried
  /// over from one half would describe a history that is no longer theirs.
  ///
  /// Returns how many loans moved.
  Future<int> mergePeople({required Person keep, required Person duplicate}) {
    if (keep.personId == duplicate.personId) {
      throw ArgumentError('Cannot merge a person into themselves');
    }

    return _log.batch(() async {
      // Inside a batch the read has to use the open transaction.
      final loans = await _db.getLoansForPerson(
        duplicate.personId,
        executor: ActionLog.currentExecutor,
      );

      if (loans.isNotEmpty) {
        await _log.record(
          toolName: 'merge_people',
          summary: loans.length == 1
              ? 'Moved one record from ${duplicate.name} to ${keep.name}'
              : 'Moved ${loans.length} records from ${duplicate.name} to '
                    '${keep.name}',
          table: ActionLog.tableLoans,
          ids: [for (final loan in loans) loan.transId],
          mutate: (txn) async {
            for (final loan in loans) {
              await _db.updateLoan(
                loan.copyWith(personId: keep.personId, personName: keep.name),
                executor: txn,
              );
            }
          },
        );
      }

      await _log.record(
        toolName: 'delete_person',
        summary: 'Removed ${duplicate.name} from people',
        table: ActionLog.tablePeople,
        ids: [duplicate.personId],
        mutate: (txn) => _db.deletePerson(duplicate.personId, executor: txn),
      );

      await _rescore(keep.personId, keep.name);
      return loans.length;
    });
  }

  /// A score is derived from the loans, but it is still a stored row, so it
  /// is logged inside the caller's batch — otherwise an undo would put the
  /// loan back and leave the score describing a history that no longer
  /// exists.
  Future<void> _rescore(String personId, String personName) {
    return _log.record(
      toolName: 'recompute_credit_score',
      summary: "Updated $personName's credit score",
      table: ActionLog.tablePeople,
      ids: [personId],
      mutate: (txn) => _db.recomputeCreditScore(personId, executor: txn),
    );
  }
}
