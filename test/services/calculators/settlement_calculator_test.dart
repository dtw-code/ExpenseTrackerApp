import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/services/calculators/settlement_calculator.dart';

Loan loan({
  required String person,
  required double amount,
  required LoanType type,
  bool settled = false,
}) {
  return Loan(
    transId: '$person-$amount-${type.name}-$settled',
    personId: 'p_$person',
    personName: person,
    amount: amount,
    type: type,
    dueDate: DateTime(2026, 12, 18),
    createdAt: DateTime(2026, 12, 1),
    actualReturnDate: settled ? DateTime(2026, 12, 10) : null,
  );
}

void main() {
  test('nets what each person owes in both directions', () {
    final settlement = calcSettlement([
      loan(person: 'Rahul', amount: 3000, type: LoanType.lend),
      loan(person: 'Rahul', amount: 1200, type: LoanType.borrow),
    ]);

    final rahul = settlement.positions.single;
    expect(rahul.lent, 3000);
    expect(rahul.borrowed, 1200);
    expect(rahul.net, 1800);
    expect(rahul.owesUser, isTrue);
    expect(rahul.transactions, 2);

    expect(settlement.transfers.single.amount, 1800);
    expect(settlement.transfers.single.toUser, isTrue);
  });

  test('a person the user owes goes the other way', () {
    final settlement = calcSettlement([
      loan(person: 'Meera', amount: 2000, type: LoanType.borrow),
    ]);

    expect(settlement.positions.single.net, -2000);
    expect(settlement.transfers.single.toUser, isFalse);
    expect(settlement.owedByUser, 2000);
    expect(settlement.owedToUser, 0);
    expect(settlement.netPosition, -2000);
  });

  test('settled transactions are history, not a position', () {
    final settlement = calcSettlement([
      loan(person: 'Rahul', amount: 3000, type: LoanType.lend, settled: true),
    ]);

    expect(settlement.positions, isEmpty);
    expect(settlement.transfers, isEmpty);
    expect(settlement.isClear, isTrue);
  });

  test('someone who nets to zero needs no transfer', () {
    final settlement = calcSettlement([
      loan(person: 'Rahul', amount: 1500, type: LoanType.lend),
      loan(person: 'Rahul', amount: 1500, type: LoanType.borrow),
    ]);

    expect(settlement.positions.single.isSettled, isTrue);
    expect(settlement.transfers, isEmpty);
    expect(settlement.isClear, isTrue);
  });

  test('the biggest position comes first', () {
    final settlement = calcSettlement([
      loan(person: 'Small', amount: 200, type: LoanType.lend),
      loan(person: 'Big', amount: 9000, type: LoanType.borrow),
      loan(person: 'Middle', amount: 1500, type: LoanType.lend),
    ]);

    expect(
      settlement.positions.map((position) => position.personName),
      ['Big', 'Middle', 'Small'],
    );
    expect(settlement.owedToUser, 1700);
    expect(settlement.owedByUser, 9000);
    expect(settlement.netPosition, -7300);
  });

  test('a person filter narrows it', () {
    final settlement = calcSettlement(
      [
        loan(person: 'Rahul', amount: 3000, type: LoanType.lend),
        loan(person: 'Meera', amount: 2000, type: LoanType.borrow),
      ],
      personIds: ['p_Rahul'],
    );

    expect(settlement.positions.single.personName, 'Rahul');
    expect(settlement.owedByUser, 0);
  });

  test('no loans is a clear slate', () {
    final settlement = calcSettlement(const []);
    expect(settlement.positions, isEmpty);
    expect(settlement.isClear, isTrue);
    expect(settlement.netPosition, 0);
  });
}
