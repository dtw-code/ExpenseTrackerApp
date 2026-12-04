import 'package:expense_tracker/data/loan_db.dart';
import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/models/person.dart';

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
  LoanRepository({LoanDb? db}) : _db = db ?? LoanDb.instance;

  final LoanDb _db;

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
  Future<Loan> createLoan({
    required String personName,
    required double amount,
    required LoanType type,
    required DateTime dueDate,
  }) async {
    final person = await _db.ensurePerson(personName);
    final loan = Loan.create(
      personId: person.personId,
      personName: person.name,
      amount: amount,
      type: type,
      dueDate: dueDate,
    );

    await _db.insertLoan(loan);
    await _db.recomputeCreditScore(person.personId);
    return loan;
  }

  /// Settles a transaction and refreshes the person's credit score.
  Future<Loan> markComplete(Loan loan, {DateTime? returnedOn}) async {
    final settled = loan.copyWith(
      actualReturnDate: returnedOn ?? DateTime.now(),
    );
    await _db.updateLoan(settled);
    await _db.recomputeCreditScore(loan.personId);
    return settled;
  }

  /// Puts a settled transaction back into the pending list.
  Future<Loan> markPending(Loan loan) async {
    final reopened = loan.copyWith(clearActualReturnDate: true);
    await _db.updateLoan(reopened);
    await _db.recomputeCreditScore(loan.personId);
    return reopened;
  }

  Future<void> deleteLoan(Loan loan) async {
    await _db.deleteLoan(loan.transId);
    await _db.recomputeCreditScore(loan.personId);
  }

  /// Re-inserts a deleted transaction (undo support).
  Future<void> restoreLoan(Loan loan) async {
    await _db.insertLoan(loan);
    await _db.recomputeCreditScore(loan.personId);
  }
}
