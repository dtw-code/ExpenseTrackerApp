import 'package:flutter/material.dart';

import 'package:expense_tracker/models/expense.dart' show formatter, uuid;

/// Default gap between creation and due date when the user does not pick one.
const Duration kDefaultLoanTerm = Duration(days: 7);

/// Direction of a money transfer between the user and another person.
enum LoanType {
  /// The user took money from someone else and owes it back.
  borrow,

  /// The user gave money to someone else and expects it back.
  lend,
}

extension LoanTypeX on LoanType {
  String get label => this == LoanType.borrow ? 'Borrow' : 'Lend';

  IconData get icon => this == LoanType.borrow
      ? Icons.south_west_rounded
      : Icons.north_east_rounded;

  /// Short sentence used on cards.
  String get direction => this == LoanType.borrow ? 'You owe' : 'Owes you';

  static LoanType fromName(String? name) {
    return LoanType.values.firstWhere(
      (type) => type.name == name,
      orElse: () => LoanType.lend,
    );
  }
}

/// One borrow/lend transaction, stored in the `loans` table.
class Loan {
  Loan({
    required this.transId,
    required this.personId,
    required this.personName,
    required this.amount,
    required this.type,
    required this.dueDate,
    required this.createdAt,
    this.actualReturnDate,
  });

  final String transId;
  final String personId;
  final String personName;
  final double amount;
  final LoanType type;
  final DateTime dueDate;

  /// Null while the transaction is still pending.
  final DateTime? actualReturnDate;
  final DateTime createdAt;

  bool get isPending => actualReturnDate == null;
  bool get isCompleted => actualReturnDate != null;

  /// Pending and past its due date (day granularity).
  bool get isOverdue {
    if (!isPending) return false;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return _dayOf(dueDate).isBefore(today);
  }

  /// Whole days until the due date; negative when overdue.
  int get daysUntilDue {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return _dayOf(dueDate).difference(today).inDays;
  }

  /// Days late at settlement time; 0 when returned on or before the due date.
  int get daysLate {
    final returned = actualReturnDate;
    if (returned == null) return 0;
    final diff = _dayOf(returned).difference(_dayOf(dueDate)).inDays;
    return diff > 0 ? diff : 0;
  }

  bool get wasReturnedOnTime => isCompleted && daysLate == 0;

  String get formattedDueDate => formatter.format(dueDate);
  String get formattedCreatedAt => formatter.format(createdAt);
  String? get formattedReturnDate {
    final returned = actualReturnDate;
    return returned == null ? null : formatter.format(returned);
  }

  /// Signed amount from the user's point of view: lending is positive.
  double get signedAmount => type == LoanType.lend ? amount : -amount;

  Loan copyWith({
    String? transId,
    String? personId,
    String? personName,
    double? amount,
    LoanType? type,
    DateTime? dueDate,
    DateTime? createdAt,
    DateTime? actualReturnDate,
    bool clearActualReturnDate = false,
  }) {
    return Loan(
      transId: transId ?? this.transId,
      personId: personId ?? this.personId,
      personName: personName ?? this.personName,
      amount: amount ?? this.amount,
      type: type ?? this.type,
      dueDate: dueDate ?? this.dueDate,
      createdAt: createdAt ?? this.createdAt,
      actualReturnDate: clearActualReturnDate
          ? null
          : (actualReturnDate ?? this.actualReturnDate),
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'trans_id': transId,
      'person_id': personId,
      'person_name': personName,
      'amount': amount,
      'type': type.name,
      'due_date': dueDate.toIso8601String(),
      'actual_return_date': actualReturnDate?.toIso8601String(),
      'created_at': createdAt.toIso8601String(),
    };
  }

  static Loan fromMap(Map<String, dynamic> map) {
    final rawReturn = map['actual_return_date'] as String?;
    return Loan(
      transId: map['trans_id'] as String,
      personId: map['person_id'] as String,
      personName: map['person_name'] as String,
      amount: (map['amount'] as num).toDouble(),
      type: LoanTypeX.fromName(map['type'] as String?),
      dueDate: DateTime.parse(map['due_date'] as String),
      actualReturnDate: (rawReturn == null || rawReturn.isEmpty)
          ? null
          : DateTime.parse(rawReturn),
      createdAt: DateTime.parse(map['created_at'] as String),
    );
  }

  /// Builds a pending loan with a fresh transaction id.
  static Loan create({
    required String personId,
    required String personName,
    required double amount,
    required LoanType type,
    required DateTime dueDate,
    DateTime? createdAt,
  }) {
    return Loan(
      transId: uuid.v4(),
      personId: personId,
      personName: personName.trim(),
      amount: amount,
      type: type,
      dueDate: dueDate,
      createdAt: createdAt ?? DateTime.now(),
    );
  }

  static DateTime _dayOf(DateTime value) {
    return DateTime(value.year, value.month, value.day);
  }
}

/// Aggregated figures shown in the summary banner above the list.
class LoanSummary {
  const LoanSummary({
    required this.pendingCount,
    required this.overdueCount,
    required this.totalLent,
    required this.totalBorrowed,
  });

  final int pendingCount;
  final int overdueCount;
  final double totalLent;
  final double totalBorrowed;

  /// Positive when more is owed to the user than by the user.
  double get net => totalLent - totalBorrowed;

  bool get isEmpty => pendingCount == 0;

  factory LoanSummary.fromLoans(List<Loan> loans) {
    var pending = 0;
    var overdue = 0;
    var lent = 0.0;
    var borrowed = 0.0;

    for (final loan in loans) {
      if (!loan.isPending) continue;
      pending++;
      if (loan.isOverdue) overdue++;
      if (loan.type == LoanType.lend) {
        lent += loan.amount;
      } else {
        borrowed += loan.amount;
      }
    }

    return LoanSummary(
      pendingCount: pending,
      overdueCount: overdue,
      totalLent: lent,
      totalBorrowed: borrowed,
    );
  }

  static const LoanSummary empty = LoanSummary(
    pendingCount: 0,
    overdueCount: 0,
    totalLent: 0,
    totalBorrowed: 0,
  );
}
