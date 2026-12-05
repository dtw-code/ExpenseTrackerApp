import 'package:sqflite/sqflite.dart';

import 'package:expense_tracker/data/expense_db.dart';
import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/models/person.dart';

/// Data access for the borrow/lend feature.
///
/// The two tables (`people`, `loans`) live inside the same local sqflite file
/// as the expense tables (`expense_tracker.db`) so a single connection and a
/// single migration path serve the whole app, while the queries themselves are
/// kept in this separate store. Schema creation is owned here and invoked by
/// [ExpenseDb] during migration to database version 4.
class LoanDb {
  LoanDb._internal();

  static final LoanDb instance = LoanDb._internal();

  static const tablePeople = 'people';
  static const tableLoans = 'loans';

  Future<Database> get _database => ExpenseDb.instance.database;

  /// Creates the people/loans tables and their indexes.
  static Future<void> createTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $tablePeople (
        person_id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        name_key TEXT NOT NULL UNIQUE,
        credit_score INTEGER NOT NULL DEFAULT $kDefaultCreditScore
      )
    ''');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS $tableLoans (
        trans_id TEXT PRIMARY KEY,
        person_id TEXT NOT NULL,
        person_name TEXT NOT NULL,
        amount REAL NOT NULL,
        type TEXT NOT NULL,
        due_date TEXT NOT NULL,
        actual_return_date TEXT,
        created_at TEXT NOT NULL,
        FOREIGN KEY (person_id) REFERENCES $tablePeople(person_id)
      )
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_loans_person
      ON $tableLoans(person_id)
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_loans_pending
      ON $tableLoans(actual_return_date, due_date)
    ''');

    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_loans_created
      ON $tableLoans(created_at)
    ''');
  }

  // ---------------------------------------------------------------- people

  Future<List<Person>> getPeople() async {
    final db = await _database;
    final rows = await db.query(
      tablePeople,
      orderBy: 'name COLLATE NOCASE ASC',
    );
    return rows.map(Person.fromMap).toList();
  }

  Future<Person?> findPersonByName(
    String name, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await _database;
    final rows = await db.query(
      tablePeople,
      where: 'name_key = ?',
      whereArgs: [Person.normalizeName(name)],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return Person.fromMap(rows.first);
  }

  /// Inserts a person row as given.
  ///
  /// Separate from [ensurePerson] so a caller that needs the id before the
  /// write — the audit trail does — can mint the [Person] itself.
  Future<void> insertPerson(Person person, {DatabaseExecutor? executor}) async {
    final db = executor ?? await _database;
    await db.insert(
      tablePeople,
      person.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Returns the stored person with this name, creating one if needed.
  Future<Person> ensurePerson(String name, {DatabaseExecutor? executor}) async {
    final existing = await findPersonByName(name, executor: executor);
    if (existing != null) return existing;

    final db = executor ?? await _database;
    final person = Person.create(name);
    await db.insert(
      tablePeople,
      person.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return person;
  }

  Future<void> updatePerson(Person person, {DatabaseExecutor? executor}) async {
    final db = executor ?? await _database;
    await db.update(
      tablePeople,
      person.toMap(),
      where: 'person_id = ?',
      whereArgs: [person.personId],
    );
  }

  /// Removes one person. The caller is responsible for their loans: a
  /// person deleted out from under a loan would leave a row pointing at
  /// nobody, which no screen can render.
  Future<void> deletePerson(
    String personId, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await _database;
    await db.delete(tablePeople, where: 'person_id = ?', whereArgs: [personId]);
  }

  /// Removes people who no longer have any transaction on record.
  Future<void> deleteOrphanPeople() async {
    final db = await _database;
    await db.execute('''
      DELETE FROM $tablePeople
      WHERE person_id NOT IN (SELECT person_id FROM $tableLoans)
    ''');
  }

  // ----------------------------------------------------------------- loans

  Future<List<Loan>> getLoans({
    bool? pendingOnly,
    String? personId,
    DateTime? month,
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await _database;

    final clauses = <String>[];
    final args = <Object?>[];

    if (pendingOnly == true) {
      clauses.add('actual_return_date IS NULL');
    } else if (pendingOnly == false) {
      clauses.add('actual_return_date IS NOT NULL');
    }

    if (personId != null) {
      clauses.add('person_id = ?');
      args.add(personId);
    }

    if (month != null) {
      final start = DateTime(month.year, month.month, 1);
      final end = DateTime(month.year, month.month + 1, 1);
      clauses.add('created_at >= ? AND created_at < ?');
      args
        ..add(start.toIso8601String())
        ..add(end.toIso8601String());
    }

    final rows = await db.query(
      tableLoans,
      where: clauses.isEmpty ? null : clauses.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'due_date ASC, created_at DESC',
    );

    return rows.map(Loan.fromMap).toList();
  }

  Future<List<Loan>> getLoansForPerson(
    String personId, {
    DatabaseExecutor? executor,
  }) {
    return getLoans(personId: personId, executor: executor);
  }

  /// Months (first day, by creation date) that have at least one transaction.
  Future<List<DateTime>> getMonthsWithLoans() async {
    final db = await _database;
    final rows = await db.rawQuery('''
      SELECT substr(created_at, 1, 7) AS ym
      FROM $tableLoans
      GROUP BY ym
      ORDER BY ym DESC
    ''');

    return rows
        .map((row) {
          final ym = row['ym'] as String?;
          if (ym == null || ym.length != 7) return null;
          final parts = ym.split('-');
          final year = int.tryParse(parts[0]);
          final month = int.tryParse(parts[1]);
          if (year == null || month == null) return null;
          return DateTime(year, month);
        })
        .whereType<DateTime>()
        .toList();
  }

  /// [executor] lets the audit trail run this inside its transaction.
  Future<void> insertLoan(Loan loan, {DatabaseExecutor? executor}) async {
    final db = executor ?? await _database;
    await db.insert(
      tableLoans,
      loan.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<void> updateLoan(Loan loan, {DatabaseExecutor? executor}) async {
    final db = executor ?? await _database;
    await db.update(
      tableLoans,
      loan.toMap(),
      where: 'trans_id = ?',
      whereArgs: [loan.transId],
    );
  }

  Future<void> deleteLoan(String transId, {DatabaseExecutor? executor}) async {
    final db = executor ?? await _database;
    await db.delete(tableLoans, where: 'trans_id = ?', whereArgs: [transId]);
  }

  // --------------------------------------------------------- credit scores

  /// Recomputes and stores the credit score of one person.
  ///
  /// Only `lend` transactions count: they are the ones where the other person
  /// had to pay the user back, so they say something about that person's
  /// reliability. Returning on or before the due date adds points, settling
  /// late or running past the due date while still pending removes them.
  /// A score is derived from the loans, never set by hand, so this is
  /// housekeeping rather than an action of its own: it runs inside the
  /// transaction of whatever loan write caused it and gets no history entry.
  Future<Person?> recomputeCreditScore(
    String personId, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await _database;
    final rows = await db.query(
      tablePeople,
      where: 'person_id = ?',
      whereArgs: [personId],
      limit: 1,
    );
    if (rows.isEmpty) return null;

    final person = Person.fromMap(rows.first);
    final loans = await getLoansForPerson(personId, executor: db);
    final updated = person.copyWith(creditScore: scoreFor(loans));

    await updatePerson(updated, executor: db);
    return updated;
  }

  Future<void> recomputeAllCreditScores() async {
    final people = await getPeople();
    for (final person in people) {
      await recomputeCreditScore(person.personId);
    }
  }

  /// Pure scoring rule, kept separate so it is easy to test and tweak.
  static int scoreFor(List<Loan> loans) {
    var score = kDefaultCreditScore;

    for (final loan in loans) {
      if (loan.type != LoanType.lend) continue;

      if (loan.isCompleted) {
        if (loan.wasReturnedOnTime) {
          score += 5;
        } else {
          score -= 5 + _cappedDays(loan.daysLate);
        }
      } else if (loan.isOverdue) {
        score -= _cappedDays(-loan.daysUntilDue);
      }
    }

    return Person.clampScore(score);
  }

  static int _cappedDays(int days) {
    if (days <= 0) return 0;
    return days > 15 ? 15 : days;
  }
}
