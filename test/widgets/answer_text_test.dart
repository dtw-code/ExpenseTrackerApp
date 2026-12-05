import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:expense_tracker/widgets/chat/answer_text.dart';

/// The formatting a model actually emits, and the half-finished states it
/// passes through while streaming.
void main() {
  group('inline markers', () {
    test('bold is the figure the answer is about', () {
      expect(answerSpans('You have **Rs 1,615** left'), const [
        AnswerSpan('You have '),
        AnswerSpan('Rs 1,615', bold: true),
        AnswerSpan(' left'),
      ]);
    });

    test('italic, with either marker', () {
      expect(answerSpans('that is *roughly* right'), const [
        AnswerSpan('that is '),
        AnswerSpan('roughly', italic: true),
        AnswerSpan(' right'),
      ]);
      expect(answerSpans('that is _roughly_ right'), const [
        AnswerSpan('that is '),
        AnswerSpan('roughly', italic: true),
        AnswerSpan(' right'),
      ]);
    });

    test('bold and italic together', () {
      expect(answerSpans('**Rs 60** on *chai*'), const [
        AnswerSpan('Rs 60', bold: true),
        AnswerSpan(' on '),
        AnswerSpan('chai', italic: true),
      ]);
    });

    test('inline code, inside which nothing else is markup', () {
      expect(answerSpans('call `calc_safe_to_spend` first'), const [
        AnswerSpan('call '),
        AnswerSpan('calc_safe_to_spend', code: true),
        AnswerSpan(' first'),
      ]);
      expect(answerSpans('`a **b** c`'), const [
        AnswerSpan('a **b** c', code: true),
      ]);
    });

    test('an underscore inside a word is part of the word', () {
      // tag_food and get_budget_status are everywhere in this app's
      // answers; italicising half of one would be worse than useless.
      expect(answerSpans('use tag_food not tag_travel'), const [
        AnswerSpan('use tag_food not tag_travel'),
      ]);
    });

    test('plain text with no markers comes back as one span', () {
      expect(answerSpans('Rs 4,000 on food.'), const [
        AnswerSpan('Rs 4,000 on food.'),
      ]);
    });
  });

  group('while it is still arriving', () {
    test('an unclosed bold styles the rest rather than showing asterisks', () {
      expect(answerSpans('You have **Rs 1,6'), const [
        AnswerSpan('You have '),
        AnswerSpan('Rs 1,6', bold: true),
      ]);
    });

    test('the marker alone renders nothing at all', () {
      expect(answerSpans('You have **'), const [AnswerSpan('You have ')]);
    });

    test('an unclosed backtick is code so far', () {
      expect(answerSpans('call `calc_saf'), const [
        AnswerSpan('call '),
        AnswerSpan('calc_saf', code: true),
      ]);
    });

    test('every prefix of a formatted line parses', () {
      const answer = 'You have **Rs 1,615** left, about *Rs 59* a day.';
      for (var i = 1; i <= answer.length; i++) {
        expect(
          () => answerSpans(answer.substring(0, i)),
          returnsNormally,
          reason: 'failed at "${answer.substring(0, i)}"',
        );
      }
    });
  });

  group('lines', () {
    test('a dash list becomes bullets', () {
      final lines = answerLines('Three things:\n- Rent\n- Food\n- Travel');

      expect(lines, hasLength(4));
      expect(lines.first.kind, AnswerLineKind.paragraph);
      expect(lines[1].kind, AnswerLineKind.bullet);
      expect(lines[1].spans.single.text, 'Rent');
    });

    test('an asterisk list becomes bullets, not italics', () {
      final lines = answerLines('* Rent\n* Food');

      expect(lines.every((line) => line.kind == AnswerLineKind.bullet), isTrue);
      expect(lines.first.spans.single, const AnswerSpan('Rent'));
    });

    test('a numbered list keeps the numbers the model wrote', () {
      final lines = answerLines('1. Rent\n2. Food\n2. Travel');

      expect(lines.map((line) => line.marker), ['1', '2', '2']);
      expect(lines.every((l) => l.kind == AnswerLineKind.numbered), isTrue);
    });

    test('a heading is read as a bold line', () {
      final lines = answerLines('## Where it went');

      expect(lines.single.kind, AnswerLineKind.paragraph);
      expect(lines.single.spans.single.bold, isTrue);
      expect(lines.single.spans.single.text, 'Where it went');
    });

    test('a blank line is a paragraph break', () {
      final lines = answerLines('First.\n\nSecond.');

      expect(lines, hasLength(3));
      expect(lines[1].isBlank, isTrue);
    });
  });

  group('on screen', () {
    Future<void> show(WidgetTester tester, String text) {
      return tester.pumpWidget(
        MaterialApp(home: Scaffold(body: AnswerText(text))),
      );
    }

    testWidgets('the asterisks are gone and the figure is bold', (
      tester,
    ) async {
      await show(tester, 'You have **Rs 1,615** left.');

      expect(find.textContaining('**'), findsNothing);

      final rendered = tester.widget<Text>(find.byType(Text).first);
      final spans = (rendered.textSpan! as TextSpan).children!;
      final bold = spans.whereType<TextSpan>().where(
        (span) => span.style?.fontWeight == FontWeight.w700,
      );
      expect(bold.single.text, 'Rs 1,615');
    });

    testWidgets('a list is laid out as one', (tester) async {
      await show(tester, 'Due soon:\n- Rent\n- Netflix');

      expect(find.text('•'), findsNWidgets(2));
      expect(find.textContaining('- Rent'), findsNothing);
    });

    testWidgets('a half-arrived answer renders without throwing', (
      tester,
    ) async {
      await show(tester, 'You have **Rs 1,6');
      expect(tester.takeException(), isNull);
    });
  });
}
