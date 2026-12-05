import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/models/expense_group.dart';
import 'package:expense_tracker/models/loan.dart';
import 'package:expense_tracker/models/monthly_money.dart';
import 'package:expense_tracker/models/recurring_expense.dart';
import 'package:expense_tracker/services/nudges/nudge.dart';
import 'package:expense_tracker/services/nudges/nudge_planner.dart';

/// What the app says first, decided without a database, a plugin or a
/// clock of its own — which is what makes a week of it testable.
void main() {
  final tags = [
    ExpenseTag(tagId: 'tag_food', groupId: 'g_ess', name: 'Food', sortOrder: 0),
    ExpenseTag(
      tagId: 'tag_fun',
      groupId: 'g_life',
      name: 'Going out',
      sortOrder: 1,
    ),
  ];
  final groups = [
    ExpenseGroup(
      groupId: 'g_ess',
      slug: 'essentials',
      name: 'Essentials',
      sortOrder: 0,
    ),
    ExpenseGroup(
      groupId: 'g_life',
      slug: 'lifestyle',
      name: 'Lifestyle',
      sortOrder: 1,
    ),
  ];
  final catalog = TagCatalog(groups: groups, tags: tags, revision: 1);

  MonthlyMoney moneyOn(
    DateTime asOf, {
    double budget = 30000,
    double spent = 12000,
    Map<String, double> budgetByGroup = const {'g_ess': 20000, 'g_life': 10000},
    Map<String, double> spentByGroup = const {'g_ess': 8000, 'g_life': 4000},
    double committedOut = 0,
    List<RecurringExpense> obligations = const [],
  }) {
    return MonthlyMoney(
      month: DateTime(asOf.year, asOf.month),
      asOf: asOf,
      catalog: catalog,
      budget: budget,
      budgetByGroup: budgetByGroup,
      budgetByTag: const {},
      spent: spent,
      spentByGroup: spentByGroup,
      spentByTag: const {},
      committedOut: committedOut,
      expectedIn: 0,
      obligations: obligations,
      expectedInflows: const [],
    );
  }

  Loan lend({
    required String name,
    required DateTime due,
    double amount = 2000,
    DateTime? returned,
  }) {
    return Loan(
      transId: '$name-${due.day}',
      personId: 'p-$name',
      personName: name,
      amount: amount,
      type: LoanType.lend,
      dueDate: due,
      createdAt: DateTime(2026, 11, 1),
      actualReturnDate: returned,
    );
  }

  List<Nudge> plan(DateTime now, {Set<NudgeKind>? enabled, NudgeData? data}) {
    return planNudges(
      now: now,
      enabled: enabled ?? NudgeKind.values.toSet(),
      data: data ?? NudgeData(money: moneyOn(now)),
    );
  }

  group('nothing happens unless it was asked for', () {
    test('no switches on means nothing planned', () {
      expect(plan(DateTime(2026, 12, 12, 9), enabled: const {}), isEmpty);
    });

    test('one switch on plans only that one', () {
      final planned = plan(
        DateTime(2026, 12, 12, 9),
        enabled: {NudgeKind.morningDigest},
      );

      expect(planned.map((n) => n.kind), [NudgeKind.morningDigest]);
    });
  });

  group('the morning summary', () {
    test('says what is left and what that is a day', () {
      final planned = plan(
        DateTime(2026, 12, 12, 9),
        enabled: {NudgeKind.morningDigest},
      ).single;

      // 30000 budget, 12000 spent, 20 days left in December from the 12th.
      expect(planned.body, contains('Rs 18000'));
      expect(planned.body, contains('20 days'));
      expect(planned.body, contains('900'));
      expect(planned.when, DateTime(2026, 12, 13, 8));
    });

    test('before 8am it is today, after it is tomorrow', () {
      DateTime whenAt(int hour) => plan(
        DateTime(2026, 12, 12, hour),
        enabled: {NudgeKind.morningDigest},
      ).single.when;

      expect(whenAt(6), DateTime(2026, 12, 13 - 1, 8));
      expect(whenAt(9), DateTime(2026, 12, 13, 8));
    });

    test('an over-committed month does not offer a daily figure', () {
      final planned = plan(
        DateTime(2026, 12, 12, 9),
        enabled: {NudgeKind.morningDigest},
        data: NudgeData(
          money: moneyOn(
            DateTime(2026, 12, 12, 9),
            spent: 29000,
            committedOut: 4000,
          ),
        ),
      ).single;

      expect(planned.body, contains('past the plan'));
      expect(planned.body, isNot(contains('a day')));
    });

    test('a bill due that morning is named', () {
      final rent = RecurringExpense.create(
        name: 'Rent',
        amount: 12000,
        dueDate: DateTime(2026, 12, 13),
        isMonthly: true,
      );

      final planned = plan(
        DateTime(2026, 12, 12, 9),
        enabled: {NudgeKind.morningDigest},
        data: NudgeData(
          money: moneyOn(DateTime(2026, 12, 12, 9), obligations: [rent]),
        ),
      ).single;

      expect(planned.body, contains('Rent is due today'));
    });
  });

  group('the weekly review', () {
    test('lands on Sunday evening and names one thing', () {
      final planned = plan(
        DateTime(2026, 12, 9, 10), // a Wednesday
        enabled: {NudgeKind.weeklyReview},
        data: NudgeData(
          money: moneyOn(DateTime(2026, 12, 9, 10)),
          thisWeekByGroup: const {'Lifestyle': 3000, 'Essentials': 2000},
          lastWeekByGroup: const {'Lifestyle': 1200, 'Essentials': 1900},
        ),
      ).single;

      expect(planned.when, DateTime(2026, 12, 13, 19));
      expect(planned.when.weekday, DateTime.sunday);
      expect(planned.title, contains('Rs 5000'));
      expect(planned.body, contains('Lifestyle'));
      expect(planned.body, contains('Rs 1800'));
    });

    test('a week with nothing spent is not worth a notification', () {
      final planned = plan(
        DateTime(2026, 12, 9, 10),
        enabled: {NudgeKind.weeklyReview},
        data: NudgeData(money: moneyOn(DateTime(2026, 12, 9, 10))),
      );

      expect(planned, isEmpty);
    });
  });

  group('loans', () {
    test('one past its date asks about that person', () {
      final planned = plan(
        DateTime(2026, 12, 23, 10),
        enabled: {NudgeKind.loanDue},
        data: NudgeData(
          money: moneyOn(DateTime(2026, 12, 23, 10)),
          openLends: [lend(name: 'Ramesh', due: DateTime(2026, 12, 22))],
        ),
      ).single;

      expect(planned.body, contains('Did Ramesh pay you back?'));
      expect(planned.body, contains('Rs 2000'));
    });

    test('two past their date are one notification, not two', () {
      // One id per kind is what keeps re-planning idempotent; this is the
      // visible consequence of that decision.
      final planned = plan(
        DateTime(2026, 12, 23, 10),
        enabled: {NudgeKind.loanDue},
        data: NudgeData(
          money: moneyOn(DateTime(2026, 12, 23, 10)),
          openLends: [
            lend(name: 'Ramesh', due: DateTime(2026, 12, 22)),
            lend(name: 'Anita', due: DateTime(2026, 12, 20), amount: 500),
          ],
        ),
      );

      expect(planned, hasLength(1));
      expect(planned.single.body, contains('2 loans'));
      expect(planned.single.body, contains('Rs 2500'));
    });

    test('a loan due today is not late yet', () {
      final planned = plan(
        DateTime(2026, 12, 22, 10),
        enabled: {NudgeKind.loanDue},
        data: NudgeData(
          money: moneyOn(DateTime(2026, 12, 22, 10)),
          openLends: [lend(name: 'Ramesh', due: DateTime(2026, 12, 22))],
        ),
      );

      expect(planned, isEmpty);
    });

    test('one already settled is not asked about', () {
      final planned = plan(
        DateTime(2026, 12, 23, 10),
        enabled: {NudgeKind.loanDue},
        data: NudgeData(
          money: moneyOn(DateTime(2026, 12, 23, 10)),
          openLends: [
            lend(
              name: 'Ramesh',
              due: DateTime(2026, 12, 20),
              returned: DateTime(2026, 12, 21),
            ),
          ],
        ),
      );

      expect(planned, isEmpty);
    });
  });

  group('budget warnings', () {
    test('a subcategory already over is named with the amount', () {
      final planned = plan(
        DateTime(2026, 12, 20, 10),
        enabled: {NudgeKind.budgetBreach},
        data: NudgeData(
          money: moneyOn(
            DateTime(2026, 12, 20, 10),
            spentByGroup: const {'g_ess': 8000, 'g_life': 11500},
          ),
        ),
      ).single;

      expect(planned.title, 'Lifestyle is over');
      expect(planned.body, contains('Rs 1500'));
    });

    test('one merely on pace is a different, softer line', () {
      // Six days in, lifestyle has used 4000 of 10000: on pace for ~20000.
      final planned = plan(
        DateTime(2026, 12, 6, 10),
        enabled: {NudgeKind.budgetBreach},
        data: NudgeData(
          money: moneyOn(
            DateTime(2026, 12, 6, 10),
            spentByGroup: const {'g_ess': 1000, 'g_life': 4000},
          ),
        ),
      ).single;

      expect(planned.title, 'Lifestyle is ahead');
      expect(planned.body, contains('At this pace'));
    });

    test('spending inside the plan says nothing at all', () {
      final planned = plan(
        DateTime(2026, 12, 20, 10),
        enabled: {NudgeKind.budgetBreach},
        data: NudgeData(
          money: moneyOn(
            DateTime(2026, 12, 20, 10),
            spentByGroup: const {'g_ess': 9000, 'g_life': 3000},
          ),
        ),
      );

      expect(planned, isEmpty);
    });
  });

  group('imports and month end', () {
    test('unfiled imports are counted', () {
      final planned = plan(
        DateTime(2026, 12, 12, 9),
        enabled: {NudgeKind.importsWaiting},
        data: NudgeData(
          money: moneyOn(DateTime(2026, 12, 12, 9)),
          unreviewedImports: 6,
        ),
      ).single;

      expect(planned.body, contains('6 imported expenses'));
      expect(planned.when, DateTime(2026, 12, 12, 18));
    });

    test('none waiting means nothing sent', () {
      expect(
        plan(DateTime(2026, 12, 12, 9), enabled: {NudgeKind.importsWaiting}),
        isEmpty,
      );
    });

    test('the month end lands on the last day', () {
      final planned = plan(
        DateTime(2026, 12, 12, 9),
        enabled: {NudgeKind.monthEnd},
      ).single;

      expect(planned.when, DateTime(2026, 12, 31, 20));
      expect(planned.body, contains('under the plan'));
    });

    test('a month over the plan says so', () {
      final planned = plan(
        DateTime(2026, 12, 12, 9),
        enabled: {NudgeKind.monthEnd},
        data: NudgeData(
          money: moneyOn(DateTime(2026, 12, 12, 9), spent: 33000),
        ),
      ).single;

      expect(planned.body, contains('over the plan'));
    });
  });

  group('a week of runs', () {
    test('every plan is in the future and one per kind', () {
      for (var day = 1; day <= 7; day++) {
        for (final hour in [7, 12, 21]) {
          final now = DateTime(2026, 12, day, hour);
          final planned = plan(
            now,
            data: NudgeData(
              money: moneyOn(now),
              openLends: [lend(name: 'Ramesh', due: DateTime(2026, 11, 30))],
              unreviewedImports: 2,
              thisWeekByGroup: const {'Lifestyle': 3000},
              lastWeekByGroup: const {'Lifestyle': 1000},
            ),
          );

          for (final nudge in planned) {
            expect(
              nudge.when.isAfter(now),
              isTrue,
              reason: '${nudge.kind.name} planned in the past on $now',
            );
          }
          expect(
            planned.map((n) => n.kind).toSet(),
            hasLength(planned.length),
            reason: 'two of one kind on $now',
          );
        }
      }
    });

    test('ids are fixed, so re-planning replaces instead of piling up', () {
      final monday = DateTime(2026, 12, 7, 9);
      final tuesday = DateTime(2026, 12, 8, 9);

      final first = {
        for (final nudge in plan(
          monday,
          data: NudgeData(money: moneyOn(monday), unreviewedImports: 1),
        ))
          nudge.kind: nudge.id,
      };
      final second = {
        for (final nudge in plan(
          tuesday,
          data: NudgeData(money: moneyOn(tuesday), unreviewedImports: 1),
        ))
          nudge.kind: nudge.id,
      };

      for (final kind in first.keys) {
        if (!second.containsKey(kind)) continue;
        expect(second[kind], first[kind], reason: kind.name);
      }
    });

    test('every id is unique and inside this layer\'s range', () {
      final ids = {for (final kind in NudgeKind.values) kind.notificationId};

      expect(ids, hasLength(NudgeKind.values.length));
      // The recurring reminders own 20000–40000.
      expect(ids.every((id) => id >= 40000 && id < 41000), isTrue);
    });
  });

  group('sending one now', () {
    test('it reads as it would, dated now', () {
      final now = DateTime(2026, 12, 12, 15, 30);

      final composed = composeNow(
        kind: NudgeKind.morningDigest,
        now: now,
        data: NudgeData(money: moneyOn(now)),
      )!;

      expect(composed.when, now);
      expect(composed.body, contains('Rs 18000'));
    });

    test('nothing to say comes back as nothing', () {
      final now = DateTime(2026, 12, 12, 15, 30);

      expect(
        composeNow(
          kind: NudgeKind.importsWaiting,
          now: now,
          data: NudgeData(money: moneyOn(now)),
        ),
        isNull,
      );
    });
  });
}
