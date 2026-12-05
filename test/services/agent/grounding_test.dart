import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/services/agent/grounding.dart';

void main() {
  const budgetResult = '''
{"ok":true,"month":"2026-12","budget":20000,"spent":8450.5,
 "remaining":11549.5,"pace":"on_pace","days_left":19}
''';

  group('a figure that came from a tool', () {
    test('an exact amount is grounded', () {
      final report = checkGrounding(
        'You have spent ₹8,450.50 of your ₹20,000 budget.',
        const [budgetResult],
      );
      expect(report.isGrounded, isTrue, reason: report.describe());
    });

    test('rounding for readability is still grounded', () {
      final report = checkGrounding(
        'About ₹8,451 spent, with ₹11,550 left.',
        const [budgetResult],
      );
      expect(report.isGrounded, isTrue, reason: report.describe());
    });

    test('a figure nested deep in a result is found', () {
      final report = checkGrounding('Milk costs ₹3,640 a year.', const [
        '{"ok":true,"items":[{"name":"Milk","per_year":3640}]}',
      ]);
      expect(report.isGrounded, isTrue, reason: report.describe());
    });

    test('a figure inside a string in a result counts', () {
      final report = checkGrounding('Rent is due in 5 days.', const [
        '{"ok":true,"next":"5 days"}',
      ]);
      expect(report.isGrounded, isTrue, reason: report.describe());
    });
  });

  group('a figure the model made up', () {
    test('arithmetic the model did itself is caught', () {
      // 8450.50 / 19 is a plausible daily figure and appears nowhere.
      final report = checkGrounding(
        'That is ₹444 a day for the rest of the month.',
        const [budgetResult],
      );
      expect(report.isGrounded, isFalse);
      expect(report.ungrounded.single.text, '444');
      expect(report.describe(), contains('444'));
    });

    test('a percentage worked out in the answer is caught', () {
      final report = checkGrounding('You have used 42% of the budget.', const [
        budgetResult,
      ]);
      expect(report.isGrounded, isFalse);
    });

    test('no tool results at all means every figure is ungrounded', () {
      final report = checkGrounding('You spent ₹1,200.', const []);
      expect(report.ungrounded, hasLength(1));
    });

    test('the near miss is not waved through', () {
      final report = checkGrounding('₹8,500 spent.', const [budgetResult]);
      expect(report.isGrounded, isFalse);
    });
  });

  group('what is deliberately not treated as a figure', () {
    test('an ISO date is exempt', () {
      final report = checkGrounding('Nothing since 2026-11-30.', const [
        '{"ok":true,"last":"2026-11-30"}',
      ]);
      expect(report.ungrounded, isEmpty);
      expect(report.exempt, isNotEmpty);
    });

    test('a day beside a month name is exempt', () {
      final report = checkGrounding('Rent is due on 5 December.', const [
        '{"ok":true}',
      ]);
      expect(report.isGrounded, isTrue, reason: report.describe());
    });

    test('an ordinal is exempt', () {
      final report = checkGrounding('It lands on the 15th.', const [
        '{"ok":true}',
      ]);
      expect(report.isGrounded, isTrue, reason: report.describe());
    });

    test('a bare year is exempt, but a rupee amount that size is not', () {
      expect(
        checkGrounding('Since 2025 you have tracked this.', const [
          '{"ok":true}',
        ]).isGrounded,
        isTrue,
      );
      expect(
        checkGrounding('You spent ₹2,025 on it.', const [
          '{"ok":true}',
        ]).isGrounded,
        isFalse,
      );
    });

    test('an answer with no figures at all passes', () {
      final report = checkGrounding(
        "I don't have that — no expenses are recorded for November.",
        const ['{"ok":true,"months":[]}'],
      );
      expect(report.isGrounded, isTrue);
      expect(report.figures, isEmpty);
      expect(report.describe(), contains('grounded'));
    });
  });

  group('results that are not well-formed', () {
    test('a non-JSON result is scraped rather than ignored', () {
      final report = checkGrounding('Total ₹1,234.', const ['total 1234']);
      expect(report.isGrounded, isTrue, reason: report.describe());
    });

    test('an empty result string does not throw', () {
      expect(
        () => checkGrounding('Nothing here.', const ['', '   ']),
        returnsNormally,
      );
    });
  });

  test('figures are reported with where they were found', () {
    final answer = 'Spent ₹8,450.50, left ₹999.';
    final report = checkGrounding(answer, const [budgetResult]);

    expect(report.figures, hasLength(2));
    expect(report.ungrounded.single.text, '999');
    expect(
      answer.substring(report.ungrounded.single.offset).startsWith('999'),
      isTrue,
    );
  });
}
