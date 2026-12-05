/// Settling up: who is owed what once everything is netted off, and the
/// fewest transfers that clear it.
///
/// This is the loan ledger's own arithmetic, and the one calculator that
/// reads loans. It touches no budget figure and no budget figure depends on
/// it — the two books stay apart.
library;

import 'package:expense_tracker/models/loan.dart';

/// Where one person stands once their pending transactions are netted.
class PersonPosition {
  const PersonPosition({
    required this.personId,
    required this.personName,
    required this.lent,
    required this.borrowed,
    required this.transactions,
  });

  final String personId;
  final String personName;

  /// Pending money the user gave this person.
  final double lent;

  /// Pending money the user took from them.
  final double borrowed;

  /// How many pending transactions were netted into this.
  final int transactions;

  /// Positive when they owe the user, negative when the user owes them.
  double get net => lent - borrowed;

  bool get isSettled => net == 0;
  bool get owesUser => net > 0;
}

/// One payment that would clear part of the position.
class SettlementTransfer {
  const SettlementTransfer({
    required this.personId,
    required this.personName,
    required this.amount,
    required this.toUser,
  });

  final String personId;
  final String personName;

  /// Always positive; [toUser] carries the direction.
  final double amount;

  /// True when they pay the user, false when the user pays them.
  final bool toUser;
}

/// Everyone's netted position, and how to clear it.
class Settlement {
  const Settlement({required this.positions, required this.transfers});

  /// Largest absolute position first, so the conversation starts where the
  /// money is.
  final List<PersonPosition> positions;

  /// One transfer per person with a non-zero position — netting per person
  /// is as far as this can go, because a debt to one friend cannot be paid
  /// by another friend's debt to you.
  final List<SettlementTransfer> transfers;

  /// Total still owed to the user.
  double get owedToUser => positions
      .where((position) => position.net > 0)
      .fold<double>(0, (sum, position) => sum + position.net);

  /// Total the user still owes.
  double get owedByUser => positions
      .where((position) => position.net < 0)
      .fold<double>(0, (sum, position) => sum - position.net);

  /// What the user is up or down across everyone.
  double get netPosition => owedToUser - owedByUser;

  bool get isClear => transfers.isEmpty;
}

/// Nets every pending transaction per person and lists what would clear it.
///
/// Settled transactions are ignored: they are history, not a position.
/// Passing [personIds] narrows it to those people.
Settlement calcSettlement(
  List<Loan> loans, {
  List<String>? personIds,
}) {
  final wanted = personIds?.toSet();

  final lent = <String, double>{};
  final borrowed = <String, double>{};
  final counts = <String, int>{};
  final names = <String, String>{};

  for (final loan in loans) {
    if (!loan.isPending) continue;
    if (wanted != null && !wanted.contains(loan.personId)) continue;

    names[loan.personId] = loan.personName;
    counts.update(loan.personId, (value) => value + 1, ifAbsent: () => 1);

    if (loan.type == LoanType.lend) {
      lent.update(
        loan.personId,
        (value) => value + loan.amount,
        ifAbsent: () => loan.amount,
      );
    } else {
      borrowed.update(
        loan.personId,
        (value) => value + loan.amount,
        ifAbsent: () => loan.amount,
      );
    }
  }

  final positions = [
    for (final personId in names.keys)
      PersonPosition(
        personId: personId,
        personName: names[personId]!,
        lent: lent[personId] ?? 0,
        borrowed: borrowed[personId] ?? 0,
        transactions: counts[personId] ?? 0,
      ),
  ]..sort((a, b) => b.net.abs().compareTo(a.net.abs()));

  final transfers = [
    for (final position in positions)
      if (!position.isSettled)
        SettlementTransfer(
          personId: position.personId,
          personName: position.personName,
          amount: position.net.abs(),
          toUser: position.owesUser,
        ),
  ];

  return Settlement(positions: positions, transfers: transfers);
}
